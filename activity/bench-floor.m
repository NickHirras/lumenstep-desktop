// SPDX-License-Identifier: GPL-2.0-or-later
// A window with the kit's header and nothing in it, started as Activity
// Monitor is. activity/bench measures it beside the monitor: no app that
// wears the theme can cost less, so what the monitor costs above this is its
// own. It also stands in front of the monitor to cover it. With -Menu YES it
// has a menu as long as the monitor's, to tell what the menu bar costs.
#import "../kit/LumenKit.h"
#import "../kit/LumenMenu.h"
#import "../kit/LumenUtility.inc"

@interface LAFloor : NSView
@end
@implementation LAFloor
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty {
    [LMRawColor(LMPaletteCurrent().canvas) setFill];
    NSRectFill(dirty);
}
@end

@interface LAFloorDelegate : NSObject
@end
@implementation LAFloorDelegate
- (void)choose:(id)sender {}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (sel_isEqual([item action],@selector(choose:))) [item setState:[item tag] == 1];
    return [item tag] != 2;
}
- (void)add:(int)count to:(NSMenu *)menu {
    for (int i=0;i<count;i++) {
        NSMenuItem *item = [menu addItemWithTitle:[NSString stringWithFormat:@"Command %d",i+1]
            action:@selector(choose:) keyEquivalent:@""];
        [item setTarget:self];
        [item setTag:i];
    }
}
// Each menu of the monitor's -installMenu, with as many commands.
- (void)installMenu {
    NSMenu *view = LMUtilityMenu(@"Empty Window",@"View",YES);
    NSMenu *edit = [[[NSApp mainMenu] itemAtIndex:1] submenu];
    [edit addItem:[NSMenuItem separatorItem]];
    [self add:2 to:edit];
    int parts[] = {4,4,3,2}, inside[] = {3,9,2,3,4};
    for (int i=0;i<4;i++) {
        if (i) [view addItem:[NSMenuItem separatorItem]];
        [self add:parts[i] to:view];
    }
    for (int i=0;i<5;i++) [self add:inside[i] to:LMSubmenu(view,[NSString stringWithFormat:@"Choices %d",i+1])];
    NSMenu *process = LMSubmenu([NSApp mainMenu],@"Process");
    [self add:5 to:process];
    [process addItem:[NSMenuItem separatorItem]];
    [process addItem:[NSMenuItem separatorItem]];
    [self add:4 to:LMSubmenu(process,@"Priority")];
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [[LMLifetime shared] handleTerminationOnMainThread];
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"Menu"]) [self installMenu];
    NSRect bounds = NSMakeRect(0,0,1180,740);
    LMUtilityWindow *window = [[LMUtilityWindow alloc] initWithContentRect:bounds styleMask:NSTitledWindowMask |
        NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Empty Window"];
    LAFloor *view = [[[LAFloor alloc] initWithFrame:bounds] autorelease];
    [view setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [window setContentView:view];
    [LMHeaderClass() attachTo:view title:@"Empty Window"];
    [window makeKeyAndOrderFront:nil];
}
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    setenv("LUMEN_APP_ID","org.lumenstep.activity.floor",0);
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [NSApplication sharedApplication];
    [NSApp setDelegate:[LAFloorDelegate new]];
    [NSApp run];
    [pool drain];
    return 0;
}
