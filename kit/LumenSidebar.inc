// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenPaneDivider.inc"
#import "LumenMenu.h"

// One controller per workspace. The host retains the controller and both
// grips as subviews. The app owns the active page, focus and selection.
@protocol LMSidebarOwner
- (void)sidebarShowPage:(LMPane)page;
@end

@class LMSidebar;
@interface LMSidebarGrip : LMPaneDivider {
    LMSidebar *controller;
}
- (void)connect:(LMSidebar *)sidebar;
@end

@interface LMSidebar : NSView <LMPaneDividerOwner> {
@public
    LMPanePreferences prefs;
    BOOL initialized, active;
@private
    id owner;
    SEL arrange;
    NSString *key;
    LMColumnOptions options;
    LMLayout layout;
    NSRect work;
    LMSidebarGrip *navigation, *list;
    LMPanePreferences snapshot;
    BOOL resizing, single;
    LMPane resizingPane;
    CGFloat startWidth, maximum;
}
- (LMLayout)layoutFor:(id)target action:(SEL)action bounds:(NSRect)b options:(LMColumnOptions)o;
- (void)toggle:(LMPane)which;
- (void)suspend;
- (void)reset;
@end

static inline LMSidebar *LMSidebarFor(NSView *host, BOOL create) {
    for (NSView *child in [host subviews])
        if ([child isKindOfClass:[LMSidebar class]]) return (LMSidebar *)child;
    if (!create) return nil;
    LMSidebar *bar = [[[LMSidebar alloc] initWithFrame:NSZeroRect] autorelease];
    [host addSubview:bar];
    return bar;
}
static inline void LMSidebarSeed(NSView *host,LMPanePreferences value) {
    LMSidebar *bar = LMSidebarFor(host,YES);
    if (bar && !bar->initialized) bar->prefs=value;
}
static inline LMPanePreferences LMSidebarPreferences(NSView *host) {
    LMSidebar *bar = LMSidebarFor(host,NO);
    return bar ? bar->prefs : (LMPanePreferences){0};
}
static inline void LMSidebarSuspend(NSView *host) { [LMSidebarFor(host,NO) suspend]; }
static inline void LMSidebarToggle(NSView *host) { [LMSidebarFor(host,NO) toggle:LMDetail]; }
static inline LMLayout LMSidebarColumns(NSView *host,id owner,SEL arrange,NSRect work,LMColumnOptions o) {
    if (!host) return LMColumns(work,o);
    return [LMSidebarFor(host,YES) layoutFor:owner action:arrange bounds:work options:o];
}

@implementation LMSidebarGrip
- (void)connect:(LMSidebar *)sidebar { controller=sidebar; }
- (id<LMPaneDividerOwner>)resizeOwner { return controller; }
- (void)toggleFold { [controller toggle:pane]; }
- (BOOL)accessibilityPerformPress { [controller toggle:pane]; return YES; }
- (NSString *)accessibilityLabel {
    if (!folded) return [super accessibilityLabel];
    return pane==LMNavigation ? @"Show navigation pane" : @"Show list pane";
}
- (NSString *)accessibilityHelp { return @"Press to fold or reopen this pane. Drag to resize."; }
- (NSRect)buttonRect {
    NSRect b=[self bounds];
    return NSMakeRect(0,floor((NSHeight(b)-LMSizeTouchTarget)/2),NSWidth(b),LMSizeTouchTarget);
}
- (void)placeAt:(CGFloat)x inBounds:(NSRect)b rtl:(BOOL)rightToLeft visible:(BOOL)visible {
    NSRect r=NSMakeRect(x-LMSizeTarget/2,NSMinY(b),LMSizeTarget,NSHeight(b));
    [self placeFrame:visible ? NSIntersectionRect(b,r) : NSZeroRect folded:NO rtl:rightToLeft];
}
- (void)placeFoldedInBounds:(NSRect)b rtl:(BOOL)rightToLeft {
    NSRect r=NSMakeRect(NSMinX(b),floor(NSMidY(b)-LMSizeTouchTarget/2),LMSpace4,LMSizeTouchTarget);
    [self placeFrame:LMLogicalRect(b,r,rightToLeft) folded:YES rtl:rightToLeft];
}
- (NSView *)hitTest:(NSPoint)p {
    if (![super hitTest:p]) return nil;
    NSPoint local=[self convertPoint:p fromView:[self superview]];
    return fabs(local.x-NSMidX([self bounds]))<=LMSizeDividerHit/2 || NSPointInRect(local,[self buttonRect]) ? self : nil;
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (![self isHidden]) [self addCursorRect:[self buttonRect] cursor:[NSCursor pointingHandCursor]];
}
- (void)drawRect:(NSRect)dirty {
    NSRect b=[self bounds];
    if (!folded) {
        [LMColorBorder() setFill];
        NSRectFill(NSMakeRect(NSMidX(b)-(rtl?0:LMStrokeRule),0,LMStrokeRule,NSHeight(b)));
    }
    CGFloat mid=NSMidX(b),y=NSMidY(b);
    NSRect tab=NSInsetRect([self buttonRect],folded ? LMStrokeRule : LMSpace2,LMSpace1);
    NSBezierPath *cap=[NSBezierPath bezierPathWithRoundedRect:tab xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [(hover||dragging ? LMColorAccentSoft() : LMColorSurfaceBg()) setFill]; [cap fill];
    [(hover||dragging ? LMColorAccentText() : LMColorBorder()) setStroke]; [cap stroke];
    CGFloat d=(folded!=rtl ? 1 : -1)*LMSpace1/2;
    NSBezierPath *arrow=[NSBezierPath bezierPath];
    [arrow moveToPoint:NSMakePoint(mid-d,y-LMSpace1)];
    [arrow lineToPoint:NSMakePoint(mid+d,y)]; [arrow lineToPoint:NSMakePoint(mid-d,y+LMSpace1)];
    [arrow setLineWidth:LMStrokeFocus]; [arrow setLineJoinStyle:NSRoundLineJoinStyle];
    [LMColorAccentText() setStroke]; [arrow stroke];
}
@end

#ifndef LM_SIDEBAR_CUSTOM_MENU
static LMSidebar *LMActiveSidebar(NSView *root) {
    if (!root || [root isHidden]) return nil;
    if ([root isKindOfClass:[LMSidebar class]] && ((LMSidebar *)root)->active) return (LMSidebar *)root;
    for (NSView *child in [root subviews]) {
        LMSidebar *bar=LMActiveSidebar(child);
        if (bar) return bar;
    }
    return nil;
}
static BOOL LMSidebarKeyTaken(NSMenu *menu) {
    for (NSMenuItem *item in [menu itemArray])
        if ([[item keyEquivalent] isEqual:@"b"] || LMSidebarKeyTaken([item submenu])) return YES;
    return NO;
}
#endif

@implementation LMSidebar
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [key release]; [super dealloc];
}
#ifndef LM_SIDEBAR_CUSTOM_MENU
+ (LMSidebar *)keySidebar {
    NSWindow *window=[NSApp keyWindow];
    return LMWindowHasActiveSheet(window) ? nil : LMActiveSidebar([window contentView]);
}
+ (void)toggleWorkspaceSidebar:(id)sender { [[self keySidebar] toggle:LMDetail]; }
+ (void)resetWorkspaceSidebar:(id)sender { [[self keySidebar] reset]; }
+ (BOOL)validateMenuItem:(id)item { return [self keySidebar]!=nil; }
- (void)installMenu:(NSNotification *)note {
    NSMenu *menu=[NSApp mainMenu];
    if (!menu || ![self window]) return;
    NSMenu *view=[[menu itemWithTitle:@"View"] submenu];
    if (!view) view=LMSubmenu(menu,@"View");
    if ([view itemWithTitle:@"Toggle Sidebar"]) return;
    NSString *shortcut=LMSidebarKeyTaken(menu) ? @"" : @"b";
    [[view addItemWithTitle:@"Toggle Sidebar" action:@selector(toggleWorkspaceSidebar:) keyEquivalent:shortcut] setTarget:[LMSidebar class]];
    [[view addItemWithTitle:@"Reset Sidebar" action:@selector(resetWorkspaceSidebar:) keyEquivalent:@""] setTarget:[LMSidebar class]];
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    NSNotificationCenter *center=[NSNotificationCenter defaultCenter];
    [center removeObserver:self];
    if ([self window]) {
        [center addObserver:self selector:@selector(installMenu:) name:NSWindowDidBecomeKeyNotification object:[self window]];
        [self installMenu:nil];
    }
}
#endif
- (void)save {
    NSDictionary *state=[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithDouble:prefs.navigationWidth],@"navigationWidth",
        [NSNumber numberWithDouble:prefs.listWidth],@"listWidth",
        [NSNumber numberWithBool:prefs.navigationHidden],@"navigationHidden",
        [NSNumber numberWithBool:prefs.listHidden],@"listHidden",nil];
    [[NSUserDefaults standardUserDefaults] setObject:state forKey:key];
}
- (void)reset {
    if (!active || resizing) return;
    prefs=(LMPanePreferences){0};
    [self save]; [owner performSelector:arrange];
}
- (void)toggle:(LMPane)which {
    if (!active || resizing) return;
    LMPane page=LMDetail;
    if (single) {
        if (options.page==LMDetail) page=options.hasList ? LMList : LMNavigation;
    } else {
        if (which==LMDetail) {
            // A mode can borrow one pane from a three-column layout.
            // Leave the preference for the absent pane alone.
            if (!options.hasList) prefs.navigationHidden=!prefs.navigationHidden;
            else if (!options.hasNavigation) prefs.listHidden=!prefs.listHidden;
            else if (prefs.navigationHidden || prefs.listHidden) prefs.navigationHidden=prefs.listHidden=NO;
            else prefs.listHidden=YES;
        } else if (which==LMNavigation) prefs.navigationHidden=!prefs.navigationHidden;
        else prefs.listHidden=!prefs.listHidden;
        [self save];
    }
    [owner sidebarShowPage:page];
    [owner performSelector:arrange];
}
- (void)resizePane:(LMPane)pane by:(CGFloat)delta finished:(BOOL)finished {
    if (!active || (resizing && pane!=resizingPane)) return;
    BOOL nav=pane==LMNavigation;
    BOOL wasResizing=resizing;
    if (!resizing) {
        if (finished || delta) return;
        resizing=YES; resizingPane=pane; snapshot=prefs;
        startWidth=NSWidth(nav ? layout.navigation : layout.list);
        maximum=NSWidth(work)-MAX(options.detailMin,LMLayoutDetailMin);
        if (layout.inspectorMode==LMInspectorDocked) maximum-=NSWidth(layout.inspector);
        maximum-=NSWidth(nav ? layout.list : layout.navigation);
    }
    CGFloat minimum=nav ? MAX(options.navigationMin,LMLayoutNavigationMin) : MAX(options.listMin,LMLayoutListMin);
    CGFloat limit=nav ? LMLayoutNavigationMax : LMLayoutListMax;
    LMPanePreferences next=LMResizePane(snapshot,pane,startWidth,delta,minimum,MIN(limit,maximum));
    if (finished) resizing=NO;
    BOOL fold=(next.navigationHidden!=prefs.navigationHidden || next.listHidden!=prefs.listHidden);
    prefs=next;
    if (fold) [owner sidebarShowPage:LMDetail];
    if (finished && delta) [self save];
    if (wasResizing) [owner performSelector:arrange];
}
- (void)stopResize {
    if (!resizing) return;
    prefs=snapshot;
    resizing=NO;
    [(resizingPane==LMNavigation ? navigation : list) cancelOperation:self];
}
- (void)suspend {
    active=NO;
    [self stopResize];
    [navigation setHidden:YES]; [list setHidden:YES];
}
- (LMLayout)layoutFor:(id)target action:(SEL)action bounds:(NSRect)b options:(LMColumnOptions)o {
    if (!NSEqualRects(b,work) || options.rtl!=o.rtl) [self stopResize];
    owner=target; arrange=action; work=b;
    if (!initialized) {
        initialized=YES;
        key=[[NSString alloc] initWithFormat:@"LumenSidebar.%@",NSStringFromClass([owner class])];
        NSDictionary *saved=[[NSUserDefaults standardUserDefaults] dictionaryForKey:key];
        if (saved) {
            prefs.navigationWidth=[[saved objectForKey:@"navigationWidth"] doubleValue];
            prefs.listWidth=[[saved objectForKey:@"listWidth"] doubleValue];
            prefs.navigationHidden=[[saved objectForKey:@"navigationHidden"] boolValue];
            prefs.listHidden=[[saved objectForKey:@"listHidden"] boolValue];
        } else if (prefs.navigationWidth || prefs.listWidth || prefs.navigationHidden || prefs.listHidden) {
            [self save];
        }
        if (o.hasList ? prefs.listHidden : (o.hasNavigation && prefs.navigationHidden)) {
            o.page=LMDetail;
            [owner sidebarShowPage:LMDetail];
        }
        NSView *host=[self superview];
        navigation=[[[LMSidebarGrip alloc] initWithOwner:host pane:LMNavigation] autorelease];
        list=[[[LMSidebarGrip alloc] initWithOwner:host pane:LMList] autorelease];
        [navigation connect:self]; [list connect:self];
    }
    BOOL wasSingle=single;
    NSRect bounds=[[self superview] bounds];
    single=LMSinglePage(b,o,NO) || NSHeight(bounds)>NSWidth(bounds);
    BOOL folded=o.hasList ? prefs.listHidden : prefs.navigationHidden;
    // Returning from the compact stack restores an intentional fold.
    // Back must still be able to open that stack in an already wide window.
    if (wasSingle && !single && folded && o.page!=LMDetail) {
        o.page=LMDetail;
        [owner sidebarShowPage:LMDetail];
    }
    options=o;
    LMColumnOptions adjusted=o;
    if (single || (folded && o.page!=LMDetail)) adjusted.detailMin=MAX(o.detailMin,NSWidth(b));
    layout=LMAdaptiveColumns(b,adjusted,prefs,NO);
    LMLayout result=layout;
    if (o.page==LMNavigation && o.hasNavigation && NSIsEmptyRect(layout.navigation) && !NSIsEmptyRect(layout.list)) {
        result.navigation=layout.list;
        result.list=NSZeroRect;
    }
    active=(o.hasList || o.hasNavigation) && !NSIsEmptyRect(b) && layout.inspectorMode!=LMInspectorPage;
    BOOL split=active && !single;
    BOOL canShowNav=NSWidth(b)>=MAX(o.navigationMin,LMLayoutNavigationMin)+MAX(o.detailMin,LMLayoutDetailMin)
        +(o.hasList ? MAX(o.listMin,LMLayoutListMin) : 0);
    if (split && prefs.navigationHidden && o.hasNavigation && canShowNav && (!o.hasList || !folded))
        [navigation placeFoldedInBounds:b rtl:o.rtl];
    else [navigation placeAt:o.rtl ? NSMinX(layout.navigation) : NSMaxX(layout.navigation)
                    inBounds:b rtl:o.rtl visible:split && !NSIsEmptyRect(layout.navigation) && !NSIsEmptyRect(layout.detail)];
    if (split && o.hasList && prefs.listHidden) [list placeFoldedInBounds:b rtl:o.rtl];
    else [list placeAt:o.rtl ? NSMinX(layout.list) : NSMaxX(layout.list)
             inBounds:b rtl:o.rtl visible:split && !NSIsEmptyRect(layout.list) && !NSIsEmptyRect(layout.detail)];
    return result;
}
@end
