// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenTabSidebar.inc>
#include <assert.h>

@interface Host : NSObject <LMTabSidebarDelegate> {
@public NSInteger chosen, closed;
}
@end
@implementation Host
- (void)newTab:(id)sender {}
- (void)selectTabID:(NSInteger)key { chosen = key; }
- (void)closeTabID:(NSInteger)key { closed = key; }
- (void)tabSidebarLayoutChanged:(LMTabSidebar *)sidebar {}
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    Host *host = [Host new];
    LMTabSidebar *tabs = [[LMTabSidebar alloc] initWithOwner:host];
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,900,600)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [[win contentView] addSubview:tabs];
    NSArray *keys = [NSArray arrayWithObjects:[NSNumber numberWithInt:81],[NSNumber numberWithInt:42],nil];
    [tabs setIDs:keys titles:[NSArray arrayWithObjects:@"Same",@"Same",nil] selected:42];
    NSRect wide = NSMakeRect(0,0,900,600), small = NSMakeRect(0,0,320,400);
    assert(NSWidth([tabs layoutIn:wide minimumPage:400]) == 900-LMSizeHeader);
    [tabs focusSelection];
    assert([tabs isExpanded] && [(NSButton *)[win firstResponder] tag]==42);
    [tabs step:1]; assert(host->chosen==81);
    [win makeFirstResponder:nil]; [tabs dismiss];
    assert(![tabs isExpanded]);
    [tabs togglePin:nil];
    assert(NSWidth([tabs layoutIn:wide minimumPage:400]) == 900-LMLayoutNavigationInitial);
    assert(NSWidth([tabs layoutIn:small minimumPage:400]) == 320-LMSizeHeader);
    assert([tabs isPinned] && !host->closed);
    [tabs togglePin:nil];
    [tabs mouseEntered:nil]; [tabs mouseExited:nil];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.4]];
    assert(![tabs isExpanded]);
    [tabs release]; [win close]; [host release]; [pool drain];
    return 0;
}
