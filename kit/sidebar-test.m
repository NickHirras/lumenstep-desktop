// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenBar.inc>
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

static NSEvent *pointer(NSEventType type, LMPaneDivider *grip, CGFloat x, int clicks) {
    return [NSEvent mouseEventWithType:type location:NSMakePoint(x,380)
        modifierFlags:0 timestamp:0 windowNumber:[[grip window] windowNumber] context:nil
        eventNumber:1 clickCount:clicks pressure:1];
}

static void pen(LMPaneDivider *grip, NSString *phase, CGFloat x) {
    [grip lumenPen:phase point:NSMakePoint(x,380) pressure:1 tilt:NSZeroPoint eraser:NO time:0];
}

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
    assert(LMSidebarHeaderButtons(host,@"Mail",@"Folders",@"Messages")>0);
    LMButtonGroup *buttons=LMSidebarButtonGroup(host);
    LMBarButton *folders=[buttons buttonAtIndex:0], *messages=[buttons buttonAtIndex:1];
    assert([[folders command] isEqual:@"Hide Folders"] && [[messages command] isEqual:@"Hide Messages"]);
    assert(NSWidth([folders frame])==LMSizeTouchTarget && NSWidth([messages frame])==LMSizeTouchTarget);
    [folders performClick:nil];
    assert(NSIsEmptyRect(host->panes.navigation) && !NSIsEmptyRect(host->panes.list));
    LMSidebarHeaderButtons(host,@"Mail",@"Folders",@"Messages");
    assert([[folders command] isEqual:@"Show Folders"]);
    [folders performClick:nil];
    assert(NSWidth(host->panes.navigation)==240);
    NSMenu *view=[[[NSApp mainMenu] itemWithTitle:@"View"] submenu];
    assert([[[view itemWithTitle:@"Toggle Sidebar"] keyEquivalent] isEqual:@"b"]);
    LMSidebarGrip *grip=[host gripAt:240];
    [grip beginAt:240 touch:NO finger:0];
    [grip sendX:80 finished:NO];
    assert(NSWidth(host->panes.navigation)==LMLayoutNavigationMin);
    assert(NSMinX(host->panes.navigation)<0 && NSMaxX(host->panes.navigation)>80);
    assert(NSMaxX(host->panes.navigation)==NSMinX(host->panes.list));
    assert(!LMSidebarPreferences(host).navigationHidden);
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
    // The Mail scrollbar's thumb passes 12 units from the divider at mid-height.
    NSPoint thumb=[host convertPoint:NSMakePoint(265-12,380) toView:[host superview]];
    assert([host hitTest:thumb]!=grip);
    [grip mouseDown:pointer(NSLeftMouseDown,grip,265,1)];
    [grip mouseUp:pointer(NSLeftMouseUp,grip,265,1)];
    assert(NSWidth(host->panes.navigation)==265);
    NSPoint center=NSMakePoint(NSMidX([grip bounds]),NSMidY([grip bounds]));
    [grip lumenTouchDown:1 point:center time:0];
    [grip lumenTouchUp:1 point:center time:1];
    assert(NSWidth(host->panes.navigation)==265);
    [grip lumenTouchDown:1 point:center time:2];
    [grip lumenTouchDown:2 point:center time:3];
    [grip lumenTouchUp:2 point:NSMakePoint(center.x+50,center.y) time:4];
    [grip lumenTouchMoved:1 point:NSMakePoint(center.x+10,center.y) time:5];
    assert(NSWidth(host->panes.navigation)==275);
    [grip lumenTouchCancelled];
    assert(NSWidth(host->panes.navigation)==265);
    pen(grip,@"enter",265);
    pen(grip,@"down",265);
    pen(grip,@"move",295);
    assert(NSWidth(host->panes.navigation)==295);
    pen(grip,@"cancel",295);
    assert(NSWidth(host->panes.navigation)==265);
    pen(grip,@"down",265);
    pen(grip,@"move",295);
    pen(grip,@"up",265);
    assert(NSWidth(host->panes.navigation)==265);
    [grip mouseDown:pointer(NSLeftMouseDown,grip,265,2)];
    [grip mouseUp:pointer(NSLeftMouseUp,grip,265,2)];
    assert(NSIsEmptyRect(host->panes.navigation));
    grip=[host gripAt:4];
    [grip beginAt:4 touch:NO finger:0];
    [grip sendX:14 finished:NO];
    assert(NSMinX(host->panes.list)>0 && NSMinX(host->panes.list)<30);
    [grip sendX:4 finished:YES];
    [[host gripAt:4] accessibilityPerformPress];
    assert(NSWidth(host->panes.navigation)==265);
    grip=[host gripAt:NSMaxX(host->panes.list)];
    [grip beginAt:585 touch:NO finger:0];
    [grip sendX:64 finished:NO];
    assert(NSMinX(host->panes.detail)==64);
    [grip sendX:390 finished:YES];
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
    [grip sendX:14 finished:NO];
    assert(NSMinX(host->panes.detail)>0 && NSMinX(host->panes.detail)<50);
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
    LMSidebarHeaderButtons(host,@"Fonts",nil,@"Font List");
    assert([folders isHidden] && NSWidth([buttons frame])==LMSizeTouchTarget);
    assert(NSEqualRects([messages frame],[buttons bounds]));
    // Motion must stop at the target even if an action reverses mid-flight.
    [window orderFront:nil];
    LMPaneSlide *slide=LMSlideFor(host);
    LMSidebarToggle(host);
    if (!LMReducedMotion()) {
        assert(slide->clock);
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.06]];
        assert(NSMaxX(host->panes.detail)>820 && NSMaxX(host->panes.detail)<1200);
    }
    LMSidebarToggle(host);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.7]];
    assert(!slide->clock && NSWidth(host->panes.list)==LMLayoutListInitial);
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    LMSidebarToggle(host);
    assert(!slide->clock && NSIsEmptyRect(host->panes.list));
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];
    [window orderOut:nil];
    LMSidebarSuspend(host);
    assert([grip isHidden] && [buttons isHidden]);
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:key];
    [window release];
    [pool drain];
    puts("Adaptive sidebar gestures, cancellation, rotation, mirroring and reset passed");
    return 0;
}
