// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenPaneDivider.inc"
#import "LumenMenu.h"
#import "LumenBar.h"
#import "LumenIcons.h"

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
    LMButtonGroup *paneButtons; // retained by the work surface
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
- (void)pressPaneButton:(LMBarButton *)sender;
- (BOOL)offersPane:(LMPane)which;
- (BOOL)showsPane:(LMPane)which;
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

static inline LMButtonGroup *LMSidebarButtonGroup(NSView *host) {
    LMSidebar *bar=LMSidebarFor(host,NO);
    return bar ? bar->paneButtons : nil;
}

// Place after LMSidebarColumns, inside the workspace's own toolbar. Supply
// only the names of panes to expose here. Narrow page stacks keep their Back
// controls. Return the group width so adjacent controls can reserve it.
static inline CGFloat LMSidebarButtons(NSView *host, CGFloat leading, CGFloat y, CGFloat side,
                                       NSString *navigationName, NSString *listName) {
    LMSidebar *bar=LMSidebarFor(host,NO);
    if (!bar) return 0;
    BOOL nav=navigationName && [bar offersPane:LMNavigation];
    BOOL items=listName && [bar offersPane:LMList];
    if (!nav && !items) {
        [bar->paneButtons setHidden:YES];
        return 0;
    }
    LMButtonGroup *buttons=bar->paneButtons;
    if (!buttons) {
        buttons=[[[LMButtonGroup alloc] initWithFrame:NSZeroRect labels:nil target:nil action:NULL] autorelease];
        bar->paneButtons=buttons;
        [buttons setGroupLabel:@"Panes"];
        [buttons setTonal:YES];
        for (NSInteger i=0;i<2;i++)
            [buttons addItemWithTitle:@"" icon:i ? LMIconList : LMIconSidebarLeading
                              command:@"" target:bar action:@selector(pressPaneButton:)];
        [host addSubview:buttons];
    }
    [buttons setTouchTarget:side>=LMSizeTouchTarget];
    BOOL changed=NO;
    for (NSInteger i=0;i<2;i++) {
        LMBarButton *button=[buttons buttonAtIndex:i];
        BOOL show=i ? items : nav;
        if ([button isHidden]==show) { [button setHidden:!show]; changed=YES; }
        if (!show) continue;
        BOOL open=[bar showsPane:i ? LMList : LMNavigation];
        NSString *name=i ? listName : navigationName;
        NSString *command=[(open ? @"Hide " : @"Show ") stringByAppendingString:name];
        if ([button state]!=(open ? NSOnState : NSOffState)) [button setState:open ? NSOnState : NSOffState];
        [button setIcon:i && navigationName ? LMIconList : LMIconSidebarLeading];
        [button configure:command label:@"" selected:open palette:LMPaletteCurrent()];
    }
    CGFloat width=nav && items ? 2*side+LMSizeGroupGap : side;
    NSRect frame=LMLogicalRect([host bounds],NSMakeRect(leading,y,width,side),LMViewIsRTL(host));
    if (changed || !NSEqualRects(frame,[buttons frame])) [buttons setFrame:frame];
    if ([buttons isHidden]) [buttons setHidden:NO];
    return width;
}

// Unified headers reserve the app menu, measured title and a gap before the
// pane controls. Return the earliest safe start for another leading action.
static inline CGFloat LMSidebarHeaderButtons(NSView *host, NSString *title,
                                             NSString *navigationName, NSString *listName) {
    CGFloat x=LMHeaderLeadingInset()+ceil([LMFont(LMTypeActionSize,YES) widthOfString:title])+LMSpace3;
    CGFloat width=LMSidebarButtons(host,x,floor((LMSizeHeader-LMSizeTouchTarget)/2),
                                   LMSizeTouchTarget,navigationName,listName);
    return width ? x+width+LMSpace2 : 0;
}

@implementation LMSidebarGrip
- (void)connect:(LMSidebar *)sidebar { controller=sidebar; }
- (id<LMPaneDividerOwner>)resizeOwner { return controller; }
- (void)toggleFold { [controller toggle:pane]; }
- (void)drawRect:(NSRect)dirty {
    if (!folded) {
        NSRect b=[self bounds];
        [LMColorBorder() setFill];
        NSRectFill(NSMakeRect(NSMidX(b)-(rtl?0:LMStrokeRule),0,LMStrokeRule,NSHeight(b)));
    }
    [super drawRect:dirty];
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
- (BOOL)offersPane:(LMPane)which {
    if (!active || single || NSIsEmptyRect(layout.detail)) return NO;
    if (which==LMList) return options.hasList;
    CGFloat required=MAX(options.navigationMin,LMLayoutNavigationMin)+MAX(options.detailMin,LMLayoutDetailMin);
    if (options.hasList) required+=MAX(options.listMin,LMLayoutListMin);
    return options.hasNavigation && NSWidth(work)>=required;
}
- (BOOL)showsPane:(LMPane)which {
    return !NSIsEmptyRect(which==LMNavigation ? layout.navigation : layout.list);
}
- (void)pressPaneButton:(LMBarButton *)sender {
    [self toggle:[sender tag]==0 ? LMNavigation : LMList];
}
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
        } else if (which==LMNavigation) {
            if (options.hasList && prefs.listHidden) prefs.navigationHidden=prefs.listHidden=NO;
            else prefs.navigationHidden=!prefs.navigationHidden;
        } else prefs.listHidden=!prefs.listHidden;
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
    LMPanePreferences next=LMTrackPane([self superview],owner,arrange,snapshot,pane,startWidth,delta,minimum,MIN(limit,maximum),finished);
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
    LMSlideFor([self superview])->trackingPane=NO;
    resizing=NO;
    [(resizingPane==LMNavigation ? navigation : list) cancelOperation:self];
}
- (void)suspend {
    [paneButtons setHidden:YES];
    active=NO;
    [self stopResize];
    LMPaneSlide *slide=LMSlideFor([self superview]);
    [slide stop]; slide->ready=NO;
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
    layout=LMAnimatedColumns([self superview],owner,arrange,b,adjusted,prefs,NO);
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
