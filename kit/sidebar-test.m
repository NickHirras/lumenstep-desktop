// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenSidebar.inc>
#include <assert.h>

@interface Workspace : NSView <LMSidebarOwner> {
@public
    LMColumnOptions options;
    LMLayout panes;
}
@end
@implementation Workspace
- (void)sidebarShowPage:(LMPane)page { options.page=page; }
- (void)arrange { panes=LMSidebarColumns(self,self,@selector(arrange),[self bounds],options); }
- (LMSidebarGrip *)gripAt:(CGFloat)x {
    NSPoint point=[self convertPoint:NSMakePoint(x,NSMidY([self bounds])) toView:[self superview]];
    NSView *hit=[self hitTest:point];
    assert([hit isKindOfClass:[LMSidebarGrip class]]);
    return (LMSidebarGrip *)hit;
}
@end

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [NSApplication sharedApplication];
    [NSApp setMainMenu:[[[NSMenu alloc] initWithTitle:@"Test"] autorelease]];
    NSString *key=@"LumenSidebar.Workspace";
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:key];
    NSRect wide=NSMakeRect(0,0,1200,760);
    NSWindow *window=[[NSWindow alloc] initWithContentRect:wide styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    Workspace *host=[[[Workspace alloc] initWithFrame:wide] autorelease];
    [[window contentView] addSubview:host];
    host->options=(LMColumnOptions){.hasList=YES,.hasNavigation=YES,.page=LMDetail};
    LMSidebarSeed(host,(LMPanePreferences){.navigationWidth=240});
    [host arrange];
    assert([[[NSUserDefaults standardUserDefaults] dictionaryForKey:key] objectForKey:@"navigationWidth"]);
    assert(NSWidth(host->panes.navigation)==240);
    NSMenu *view=[[[NSApp mainMenu] itemWithTitle:@"View"] submenu];
    assert([[[view itemWithTitle:@"Toggle Sidebar"] keyEquivalent] isEqual:@"b"]);
    LMSidebarGrip *grip=[host gripAt:240];
    [grip beginAt:240 touch:NO finger:0];
    [grip sendX:80 finished:NO];
    assert(NSIsEmptyRect(host->panes.navigation));
    [grip sendX:240 finished:NO];
    assert(NSWidth(host->panes.navigation)==240);
    [grip sendX:265 finished:YES];
    assert(NSWidth(host->panes.navigation)==265);
    [grip beginAt:265 touch:YES finger:1];
    [grip sendX:60 finished:NO];
    [grip lumenTouchCancelled];
    assert(NSWidth(host->panes.navigation)==265);
    [grip beginAt:265 touch:NO finger:0];
    [grip sendX:292 finished:NO];
    [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidResizeNotification object:window];
    [grip sendX:310 finished:YES];
    assert(NSWidth(host->panes.navigation)==265);
    [grip beginAt:265 touch:YES finger:1];
    [grip sendX:266 finished:YES];
    assert(NSIsEmptyRect(host->panes.navigation));
    [[host gripAt:4] accessibilityPerformPress];
    assert(NSWidth(host->panes.navigation)==265);
    grip=[host gripAt:NSMaxX(host->panes.list)];
    [grip beginAt:585 touch:NO finger:0];
    [grip sendX:455 finished:YES];
    assert(NSWidth(host->panes.detail)==1200);
    [host setFrameSize:NSMakeSize(900,1440)];
    [host arrange];
    LMSidebarToggle(host);
    assert(NSWidth(host->panes.list)==900 && LMSidebarPreferences(host).listHidden);
    [host setFrame:wide];
    [host arrange];
    assert(NSWidth(host->panes.detail)==1200 && host->options.page==LMDetail);
    grip=[host gripAt:4];
    [grip beginAt:4 touch:NO finger:0];
    [grip sendX:360 finished:YES];
    assert(NSWidth(host->panes.list)==356);
    [grip beginAt:621 touch:NO finger:0];
    [grip sendX:700 finished:NO];
    [host setFrameSize:NSMakeSize(900,1440)];
    [host arrange];
    [grip sendX:740 finished:YES];
    assert(NSWidth(host->panes.detail)==900 && LMSidebarPreferences(host).listWidth==356);
    [host setFrame:wide];
    host->options.rtl=YES;
    host->options.hasNavigation=NO;
    [host arrange];
    grip=[host gripAt:844];
    [grip beginAt:844 touch:NO finger:0];
    [grip sendX:820 finished:YES];
    assert(NSWidth(host->panes.list)==380 && NSMinX(host->panes.list)==820);
    LMSidebarToggle(host);
    assert(NSIsEmptyRect(host->panes.list));
    // Switching from a channel list to a guide must leave the list folded.
    host->options.hasNavigation=YES;
    host->options.hasList=NO;
    [host arrange];
    LMSidebarToggle(host);
    assert(NSIsEmptyRect(host->panes.navigation) && LMSidebarPreferences(host).listHidden);
    LMSidebarToggle(host);
    assert(NSWidth(host->panes.navigation)==265 && LMSidebarPreferences(host).listHidden);
    host->options.hasNavigation=NO;
    host->options.hasList=YES;
    host->options.inspector=YES;
    [host arrange];
    assert(host->panes.inspectorMode==LMInspectorDocked);
    [LMSidebarFor(host,NO) reset];
    assert(NSWidth(host->panes.list)==LMLayoutListInitial);
    LMSidebarSuspend(host);
    assert([grip isHidden]);
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:key];
    [window release];
    [pool drain];
    puts("Adaptive sidebar gestures, cancellation, rotation, mirroring and reset passed");
    return 0;
}
