// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenBar.h"
#import "../kit/LumenTabStrip.h"
#import "../kit/LumenIcons.h"
#import "../kit/LumenLayout.h"
#import "../kit/LumenAccessibleCollection.h"

static CGFloat ltScale(void) {
    return MAX(1, MIN(2, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
}
static CGFloat ltControl(void) {
    return MAX(LMSizeTarget, ceil(LMTypeActionHeight * ltScale()) + LMSpace2);
}
static CGFloat ltBarHeight(void) { return ltControl() + 2 * LMSpace2; }

@interface LMBarButton (LTAccessiblePress)
- (BOOL)accessibilityPerformPress;
@end

@interface LMBarMark (LTIntrospection)
- (BOOL)ltIsAnimating;
- (NSRect)ltPresentedRect;
- (NSRect)ltDestinationRect;
@end

@implementation LMBarMark (LTIntrospection)
- (BOOL)ltIsAnimating { return [self isAnimating]; }
- (NSRect)ltPresentedRect { return [self presentedRect]; }
- (NSRect)ltDestinationRect { return [self destinationRect]; }
@end

@interface LTTool : LMBarButton {
@public
    NSInteger icon;
}
- (unsigned)resolvedIconHex;
- (CGFloat)currentIconScale;
@end

@implementation LTTool
- (unsigned)resolvedIconHex {
    if (![self isEnabled]) return palette.disabledText;
    if (primary) return palette.onAccent;
    if (marked) return palette.accentText;
    return palette.ink;
}
- (CGFloat)currentIconScale {
    if (LMReducedMotion()) return 1.0;
    CGFloat press = MAX(0.0, motion.press.value);
    return 1.0 - LMSpringCompression * press;
}
@end

static LTTool *ltMakeTool(Class cls, NSView *host, id owner, SEL action, NSString *name, NSString *text, NSInteger icon) {
    LTTool *button = [[[cls alloc] initWithFrame:NSZeroRect] autorelease];
    button->icon = icon;
    [button setIcon:icon];
    [button setTarget:owner];
    [button setAction:action];
    [button configure:name label:text selected:NO palette:LMPaletteCurrent()];
    [host addSubview:button];
    return button;
}

static LTTool *ltTool(NSView *host, id owner, SEL action, NSString *name, NSString *text, NSInteger icon) {
    return ltMakeTool([LTTool class], host, owner, action, name, text, icon);
}

// New Tab, with its other kinds on Shift+F10 and a right click.
@interface LTNewTabTool : LTTool
@end

@implementation LTNewTabTool
- (NSMenu *)menuForEvent:(NSEvent *)event {
    (void)event;
    LTWindowController *ctrl = [self target];
    if ([ctrl isReviewing]) return nil;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"New Tab"] autorelease];
    [[menu addItemWithTitle:@"New Tab" action:@selector(newTab:) keyEquivalent:@""] setTarget:ctrl];
    if ([[ctrl delegate] respondsToSelector:@selector(addContainersToMenu:)])
        [[ctrl delegate] addContainersToMenu:menu];
    return menu;
}
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event { return [self menuForEvent:event]; }
@end

typedef enum {
    LTTabStatusRunning = 0,
    LTTabStatusElevated = 1,
    LTTabStatusExited = 2,
    LTTabStatusContainer = 3,
    LTTabStatusRemote = 4
} LTTabStatusKind;

@class LTTabButton;

@interface LTTabStripView : NSView {
    LTWindowController *controller;
    NSMutableDictionary *buttons;
    LMTabScrollView *tabScroll;
    LMTabDocumentView *docView;
    LMPillMark *mark;
    LTTool *add;
    LMTabOverflowButton *allTabs;
    LTTool *zoom, *split, *search, *more;
    BOOL toolsInHeader;
    BOOL separateRow;
    BOOL windowActive;
    NSInteger drop;
    NSInteger hoveredIndex;
    LTTerminalTab *draggingTab;
    LTTerminalTab *lastActiveTab;
    NSUInteger lastTabCount;
    BOOL lastFilterState;
    CGFloat stride;
    CGFloat tabWidth;
    BOOL rtl;
    CGFloat previousWidth;
    NSString *filter;
}
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl;
- (LTWindowController *)controller;
- (LMTabScrollView *)tabScrollView;
- (LMTabOverflowButton *)allTabsButton;
- (LMPillMark *)selectionMark;
- (NSInteger)dropTargetIndex;
- (void)previewDropAtIndex:(NSInteger)slot;
- (void)tabButton:(LTTabButton *)button hovered:(BOOL)isHovered;
- (CGFloat)pinnedStripTrailingWidthForCount:(NSUInteger)count;
- (CGFloat)preferredHeaderToolsWidthForWindowWidth:(CGFloat)windowWidth inHeader:(BOOL)inHeader;
- (void)layoutHeaderToolsInSurface:(NSView *)host windowWidth:(CGFloat)windowWidth inHeader:(BOOL)inHeader;
- (void)refreshWithSeparateRow:(BOOL)isSeparate windowActive:(BOOL)isActive;
- (void)refresh;
- (void)dragTab:(LTTerminalTab *)item event:(NSEvent *)event;
- (void)setFilter:(NSString *)query;
- (BOOL)matchesFilter:(NSString *)query;
- (NSArray *)visibleTabs;
- (NSMenu *)buildAllTabsMenu;
- (NSMenu *)buildMoreMenu;
@end

@interface LTTabButton : LMBarButton {
@public
    LTTerminalTab *item;
    LMTabCloseButton *close;
    LTTabStripView *stripOwner;
    BOOL pointerDown;
    BOOL dragging;
    BOOL detaching;
    LTTabStatusKind lastStatus;
    BOOL statusInitialized;
    LMSpring statusPop;
    NSTimeInterval statusRequested;
}
- (void)setPointerDown:(BOOL)down dragging:(BOOL)isDragging;
- (void)setDetaching:(BOOL)flag;
- (BOOL)ltIsAnimating;
- (LTTabStatusKind)currentStatusKind;
@end

@implementation LTTabButton
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self setDrawsSelectedBackground:NO];
    }
    return self;
}
- (void)dealloc {
    if (close && [close ownerTab] == self) [close setOwnerTab:nil];
    close = nil;
    [item release];
    [super dealloc];
}
- (void)lumenClearTabCloseReference:(id)sender {
    if (close == sender) close = nil;
}
- (BOOL)lumenIsTabSlotHovered {
    return hover || dragging;
}
- (BOOL)isCombinedSlotHovered {
    return hover || dragging || (close && [close isCloseHovered]);
}
- (void)lumenTabCloseStateDidChange {
    [self setNeedsDisplay:YES];
    [stripOwner tabButton:self hovered:[self isCombinedSlotHovered]];
}
- (LTTabStatusKind)currentStatusKind {
    if ([item hasExited]) return LTTabStatusExited;
    // Elevated matters more. The label still names the remote host or container.
    if ([item isElevated]) return LTTabStatusElevated;
    if ([item remoteName]) return LTTabStatusRemote;
    if ([item containerName]) return LTTabStatusContainer;
    return LTTabStatusRunning;
}
- (void)setPointerDown:(BOOL)down dragging:(BOOL)isDragging {
    if (pointerDown == down && dragging == isDragging) return;
    pointerDown = down;
    dragging = isDragging;
    if (close) [close setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}
- (void)setDetaching:(BOOL)flag {
    if (detaching == flag) return;
    detaching = flag;
    [self setNeedsDisplay:YES];
}
- (BOOL)ltIsAnimating {
    return motion.press.end != 0 || motion.wash.end != 0 || motion.thumb.end != 0 || statusPop.end != 0;
}
- (BOOL)becomeFirstResponder {
    BOOL ok = [super becomeFirstResponder];
    if (ok && close) [close setNeedsDisplay:YES];
    return ok;
}
- (BOOL)resignFirstResponder {
    BOOL ok = [super resignFirstResponder];
    if (close) [close setNeedsDisplay:YES];
    return ok;
}
- (void)mouseEntered:(NSEvent *)event {
    [super mouseEntered:event];
    if (close) [close setNeedsDisplay:YES];
    [stripOwner tabButton:self hovered:[self isCombinedSlotHovered]];
}
- (void)mouseExited:(NSEvent *)event {
    [super mouseExited:event];
    if (close) [close setNeedsDisplay:YES];
    [stripOwner tabButton:self hovered:[self isCombinedSlotHovered]];
}
- (void)mouseDown:(NSEvent *)event {
    [stripOwner dragTab:item event:event];
}
- (void)otherMouseDown:(NSEvent *)event {
    if ([event buttonNumber] == 2) [close accessibilityPerformPress];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    (void)event;
    if (!stripOwner) return nil;
    LTWindowController *ctrl = [stripOwner controller];
    if (!ctrl || [ctrl isReviewing]) return nil;
    NSArray *tabs = [ctrl tabs];
    NSUInteger idx = [tabs indexOfObjectIdenticalTo:item];
    if (idx == NSNotFound) return nil;

    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Tab"] autorelease];
    NSMenuItem *newItem = [[[NSMenuItem alloc] initWithTitle:@"New Tab"
                                                      action:@selector(newTab:)
                                               keyEquivalent:@""] autorelease];
    [newItem setTarget:ctrl];
    [menu addItem:newItem];
    if ([[ctrl delegate] respondsToSelector:@selector(addContainersToMenu:)])
        [[ctrl delegate] addContainersToMenu:menu];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *leftItem = [[[NSMenuItem alloc] initWithTitle:@"Move Tab Left"
                                                       action:@selector(contextMoveLeft:)
                                                keyEquivalent:@""] autorelease];
    [leftItem setTarget:self];
    [leftItem setEnabled:(idx > 0)];
    [menu addItem:leftItem];

    NSMenuItem *rightItem = [[[NSMenuItem alloc] initWithTitle:@"Move Tab Right"
                                                        action:@selector(contextMoveRight:)
                                                 keyEquivalent:@""] autorelease];
    [rightItem setTarget:self];
    [rightItem setEnabled:(idx + 1 < [tabs count])];
    [menu addItem:rightItem];

    NSMenuItem *detachItem = [[[NSMenuItem alloc] initWithTitle:@"Move Tab to New Window"
                                                         action:@selector(contextDetachTab:)
                                                  keyEquivalent:@""] autorelease];
    [detachItem setTarget:self];
    [detachItem setEnabled:([tabs count] > 1 &&
        [[ctrl delegate] respondsToSelector:@selector(detachTerminalTab:fromController:)])];
    [menu addItem:detachItem];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *closeItem = [[[NSMenuItem alloc] initWithTitle:@"Close Tab"
                                                        action:@selector(contextCloseTab:)
                                                 keyEquivalent:@""] autorelease];
    [closeItem setTarget:self];
    [closeItem setEnabled:YES];
    [menu addItem:closeItem];
    return menu;
}
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event {
    return [self menuForEvent:event];
}
- (void)contextMoveLeft:(id)sender {
    (void)sender;
    LTWindowController *ctrl = [stripOwner controller];
    NSUInteger idx = [[ctrl tabs] indexOfObjectIdenticalTo:item];
    if (idx != NSNotFound && idx > 0) [ctrl moveTab:item toIndex:(NSInteger)idx - 1];
}
- (void)contextMoveRight:(id)sender {
    (void)sender;
    LTWindowController *ctrl = [stripOwner controller];
    NSUInteger idx = [[ctrl tabs] indexOfObjectIdenticalTo:item];
    if (idx != NSNotFound && idx + 1 < [[ctrl tabs] count]) [ctrl moveTab:item toIndex:(NSInteger)idx + 1];
}
- (void)contextDetachTab:(id)sender {
    (void)sender;
    LTWindowController *ctrl = [stripOwner controller];
    id del = [ctrl delegate];
    if ([del respondsToSelector:@selector(detachTerminalTab:fromController:)]) {
        [del detachTerminalTab:item fromController:ctrl];
    }
}
- (void)contextCloseTab:(id)sender {
    (void)sender;
    LTWindowController *ctrl = [stripOwner controller];
    NSUInteger idx = [[ctrl tabs] indexOfObjectIdenticalTo:item];
    if (idx != NSNotFound) [ctrl requestCloseTabAtIndex:(NSInteger)idx];
}
- (void)drawRect:(NSRect)region {
    (void)region;
    NSRect box = [self bounds];
    if (detaching) {
        NSRect pill = NSInsetRect(box, 1.0, 2.0);
        NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:pill
                                                             xRadius:LMRadiusControlSelected
                                                             yRadius:LMRadiusControlSelected];
        [LMRawColor(palette.accentSoft) setFill];
        [path fill];
        [LMRawColor(palette.accentBorder) setStroke];
        [path setLineWidth:LMStrokeRule];
        [path stroke];
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont([[self font] pointSize], YES), NSFontAttributeName,
            LMRawColor(palette.accentText), NSForegroundColorAttributeName, nil];
        NSString *label = LMFit(@"New Window", MAX(0, NSWidth(pill) - LMSpace2), attrs);
        NSSize sz = [label sizeWithAttributes:attrs];
        [label drawAtPoint:NSMakePoint(round(NSMidX(pill) - sz.width * 0.5),
                                       round(NSMidY(pill) - sz.height * 0.5))
            withAttributes:attrs];
        return;
    }

    BOOL isRTL = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    BOOL down = held || pointerDown || [[self cell] isHighlighted];
    LMControlUpdate(&motion, self, [self isEnabled], [self isCombinedSlotHovered], down, marked);

    LTTabStatusKind statusKind = [self currentStatusKind];
    NSTimeInterval now = LMMotionNow();
    if (!statusInitialized) {
        lastStatus = statusKind;
        statusInitialized = YES;
    } else if (statusKind != lastStatus) {
        lastStatus = statusKind;
        if (!LMReducedMotion()) {
            statusPop.value = 1.0;
            statusPop.velocity = 0.0;
            LMSpringTargetSpec(&statusPop, 0.0, now, LMSpringSpatialFast, NO);
        } else {
            statusPop = (LMSpring){.value = 0.0, .destination = 0.0, .spec = LMSpringSpatialFast};
        }
    }
    if (LMSpringAdvance(&statusPop, now)) {
        LMRequestFrame(self, &statusRequested);
    }

    // Active tonal capsule + bottom accent bar are painted by LMPillMark beneath
    // both the tab label and its close button so the active tab reads as one unit.
    NSRect face = NSInsetRect(box, 1.0, 2.0);
    CGFloat press = MAX(0.0, motion.press.value);
    CGFloat baseRadius = marked ? LMRadiusControlSelected : LMRadiusControl;
    CGFloat activeRadius = marked ? LMRadiusControl : LMRadiusControlPressed;
    CGFloat radius = LMInterpolateRadius(baseRadius, activeRadius, press);
    NSBezierPath *facePath = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    if (dragging || (!marked && motion.wash.value > 0.0) || (marked && down && motion.wash.value > 0.0)) {
        CGFloat wash = dragging ? MAX(motion.wash.value, LMOpacityHover * 1.5) : motion.wash.value;
        if (wash > 0.0) {
            [[LMRawColor(palette.ink) colorWithAlphaComponent:wash] setFill];
            [facePath fill];
        }
    }
    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        [LMRawColor(palette.accentText) setStroke];
        [facePath setLineWidth:LMStrokeFocus];
        [facePath stroke];
    }

    // Expressive status indicator: green circle (running), globe (remote host), box
    // (in a container), red rounded square (elevated), open ring (exited), with active
    // tonal halo and press physics.
    CGFloat leadSlot = 18.0;
    CGFloat trailPad = round((CGFloat)LMSpace3 * ltScale());
    BOOL hasClose = close && ![close isHidden];
    CGFloat fullCloseReserve = hasClose ? (MAX(LMSizeTarget, NSHeight(box)) + 2.0) : trailPad;
    CGFloat reveal = hasClose ? [close closeRevealProgress] : 0.0;
    CGFloat closeReserve = LMInterpolateRadius(trailPad, fullCloseReserve, reveal);
    CGFloat restingReserve = (marked && hasClose) ? fullCloseReserve : trailPad;
    CGFloat restingWidth = MAX(0.0, NSWidth(box) - leadSlot - restingReserve - 1.0);
    NSRect statusSlot = LMLogicalRect(box, NSMakeRect(0, 0, leadSlot, NSHeight(box)), isRTL);
    CGFloat cx = round(NSMinX(statusSlot) + (isRTL ? leadSlot - 9.5 : 9.5));
    CGFloat cy = round(NSMidY(box) - 0.5);
    CGFloat glyphScale = LMReducedMotion()
        ? 1.0
        : (1.0 - LMSpringCompression * press + 0.16 * MAX(0.0, statusPop.value));
    CGFloat haloProgress = LMReducedMotion()
        ? ((marked || statusKind == LTTabStatusElevated) ? 1.0 : 0.0)
        : MAX(statusKind == LTTabStatusElevated ? 1.0 : 0.0, MIN(1.0, MAX(0.0, motion.thumb.value)));

    unsigned dotHex = (statusKind == LTTabStatusExited)
        ? (marked ? palette.mutedStrong : palette.outline)
        : ((statusKind == LTTabStatusElevated) ? palette.critical : palette.success);

    if (statusKind != LTTabStatusExited && statusKind != LTTabStatusContainer &&
        statusKind != LTTabStatusRemote && haloProgress > 0.01) {
        CGFloat haloSize = 13.0 * glyphScale;
        NSRect haloRect = NSMakeRect(cx - haloSize * 0.5, cy - haloSize * 0.5, haloSize, haloSize);
        CGFloat haloAlpha = (statusKind == LTTabStatusElevated ? 0.20 : 0.16) * haloProgress;
        [[LMRawColor(dotHex) colorWithAlphaComponent:haloAlpha] setFill];
        if (statusKind == LTTabStatusElevated) {
            [[NSBezierPath bezierPathWithRoundedRect:haloRect xRadius:3.5 yRadius:3.5] fill];
        } else {
            [[NSBezierPath bezierPathWithOvalInRect:haloRect] fill];
        }
    }

    CGFloat d = 7.0 * glyphScale;
    NSRect dot = NSMakeRect(cx - d * 0.5, cy - d * 0.5, d, d);
    if (statusKind == LTTabStatusExited) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(dot, 0.5, 0.5)];
        [ring setLineWidth:1.5];
        [LMRawColor(dotHex) setStroke];
        [ring stroke];
    } else if (statusKind == LTTabStatusRemote) {
        CGFloat side = 13.0 * glyphScale;
        LMDrawIcon(LMIconGlobe, NSMakeRect(cx - side * 0.5, cy - side * 0.5, side, side),
                   LMRawColor(palette.accentText), isRTL);
    } else if (statusKind == LTTabStatusContainer) {
        // As large as the halo of the other marks.
        CGFloat side = 13.0 * glyphScale;
        LMDrawIcon(LMIconPackage, NSMakeRect(cx - side * 0.5, cy - side * 0.5, side, side),
                   LMRawColor(marked ? palette.accentText : palette.mutedStrong), isRTL);
    } else if (statusKind == LTTabStatusElevated) {
        [LMRawColor(dotHex) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:dot xRadius:2.0 yRadius:2.0] fill];
    } else {
        [LMRawColor(dotHex) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
    }

    unsigned ink = ![self isEnabled] ? palette.disabledText : (marked ? palette.accentText : palette.mutedStrong);
    NSRect textRect = LMLogicalRect(box,
        NSMakeRect(leadSlot, 0, MAX(0, NSWidth(box) - leadSlot - closeReserve), NSHeight(box)), isRTL);
    NSFont *font = marked ? LMFont([[self font] pointSize], YES) : [self font];
    NSColor *inkColor = LMRawColor(ink);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName,
        inkColor, NSForegroundColorAttributeName, nil];
    NSString *compactTitle = [[self title] stringByReplacingOccurrencesOfString:@"  " withString:@" "];
    LMDrawTabLabel(compactTitle, textRect, restingWidth, attrs, inkColor, isRTL);
}
@end

@implementation LTTabStripView
- (NSView *)hitTest:(NSPoint)point {
    return LMHeaderStripHit(self, [super hitTest:point]);
}
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl {
    if (!(self = [super initWithFrame:frame])) return nil;
    controller = ctrl;
    drop = -1;
    hoveredIndex = -1;
    windowActive = YES;
    buttons = [NSMutableDictionary new];

    tabScroll = [[[LMTabScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    docView = (LMTabDocumentView *)[tabScroll documentView];
    [self addSubview:tabScroll];

    mark = [[[LMPillMark alloc] initWithFrame:NSZeroRect] autorelease];
    [docView addSubview:mark positioned:NSWindowBelow relativeTo:nil];

    add = ltMakeTool([LTNewTabTool class], self, ctrl, @selector(newTab:), @"New Tab", @"", LMIconPlus);
    [add setTonal:YES];
    allTabs = [[[LMTabOverflowButton alloc] initWithFrame:NSZeroRect] autorelease];
    [allTabs setTarget:self];
    [allTabs setAction:@selector(openAllTabsMenu:)];
    [self addSubview:allTabs];

    zoom = ltTool(self, ctrl, @selector(zoomReset:), @"Reset Zoom", @"", -1);
    [zoom setOutlined:YES];
    split = ltTool(self, ctrl, @selector(splitRight:), @"Split Right", @"", LMIconColumns);
    search = ltTool(self, ctrl, @selector(toggleFindBar:), @"Find in Pane", @"", LMIconSearch);
    more = ltTool(self, self, @selector(openMoreMenu:), @"More Actions", @"", LMIconEllipsis);
    return self;
}
- (void)dealloc { [buttons release]; [filter release]; [super dealloc]; }
- (LTWindowController *)controller { return controller; }
- (LMTabScrollView *)tabScrollView { return tabScroll; }
- (LMTabOverflowButton *)allTabsButton { return allTabs; }
- (LMPillMark *)selectionMark { return mark; }
- (NSInteger)dropTargetIndex { return drop; }
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return separateRow; }
- (void)drawRect:(NSRect)region {
    if (!separateRow) return;
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.sidebarBg) setFill];
    NSRectFill(region);
    NSRect b = [self bounds];
    if (NSHeight(b) >= LMStrokeRule) {
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(0, NSMaxY(b) - LMStrokeRule, NSWidth(b), LMStrokeRule));
    }
}
- (BOOL)isZoomed {
    return fabs([controller fontSize] - LTBaseSize()) >= 0.5;
}
- (BOOL)canSplitActivePaneRight {
    if ([controller isReviewing]) return NO;
    LTTerminalView *activeView = [controller activeTerminalView];
    return !activeView || NSWidth([activeView frame]) >= LMLayoutCompactMin;
}
- (CGFloat)zoomPillWidthForScale:(CGFloat)scale {
    NSString *label = [NSString stringWithFormat:@"%.0f%%", 100.0 * [controller fontSize] / LTBaseSize()];
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(LMTypeCaptionSize * scale, YES)
                                                      forKey:NSFontAttributeName];
    CGFloat w = ceil([label sizeWithAttributes:attrs].width) + 2.0 * LMSpace2;
    return MAX(ltControl(), w);
}
- (CGFloat)pinnedStripTrailingWidthForCount:(NSUInteger)count {
    CGFloat scale = ltScale();
    CGFloat side = ltControl();
    CGFloat gap = LMSpace1;
    CGFloat leadGap = (count > 0) ? (CGFloat)LMSpace3 : 0.0;
    CGFloat total = leadGap + side + gap; // breathing room + New Tab (+)
    if (count > 1 || filter != nil) {
        CGFloat allW = [allTabs preferredWidthForScale:scale];
        total += MAX(side, allW) + gap;
    }
    return total;
}
- (CGFloat)preferredHeaderToolsWidthForWindowWidth:(CGFloat)windowWidth inHeader:(BOOL)inHeader {
    if (!inHeader) return 0.0;
    CGFloat scale = ltScale();
    CGFloat side = ltControl();
    CGFloat gap = LMSpace1;
    CGFloat width = side; // More Actions (...)
    if (windowWidth >= 400.0 * scale) width += gap + side; // Find
    if (windowWidth >= 520.0 * scale) width += gap + side; // Split Right
    if ([self isZoomed] && windowWidth >= 580.0 * scale) width += gap + [self zoomPillWidthForScale:scale];
    return width + gap;
}
- (void)moveTool:(LTTool *)tool toHost:(NSView *)host {
    if ([tool superview] == host) return;
    [tool retain];
    [tool removeFromSuperview];
    NSView *overlay = nil;
    Class menuCls = NSClassFromString(@"LTContextMenuView");
    Class reviewCls = NSClassFromString(@"LMReview");
    Class printCls = NSClassFromString(@"LMPrintSheet");
    for (NSView *sub in [host subviews]) {
        if ([sub isHidden]) continue;
        if ((menuCls && [sub isKindOfClass:menuCls]) ||
            (reviewCls && [sub isKindOfClass:reviewCls]) ||
            (printCls && [sub isKindOfClass:printCls]) ||
            ([sub respondsToSelector:@selector(accessibilityRole)] &&
             [[(id)sub accessibilityRole] isEqual:NSAccessibilitySheetRole])) {
            overlay = sub;
            break;
        }
    }
    if (overlay) [host addSubview:tool positioned:NSWindowBelow relativeTo:overlay];
    else [host addSubview:tool];
    [tool release];
}
- (void)layoutHeaderToolsInSurface:(NSView *)host windowWidth:(CGFloat)windowWidth inHeader:(BOOL)inHeader {
    toolsInHeader = inHeader;
    CGFloat scale = ltScale();
    CGFloat side = ltControl();
    CGFloat gap = LMSpace1;
    LMPalette colors = LMPaletteCurrent();
    BOOL showZoom = [self isZoomed] && (windowWidth >= 580.0 * scale);
    BOOL showSplit = (windowWidth >= 520.0 * scale);
    BOOL showSearch = (windowWidth >= 400.0 * scale);
    NSString *zoomLabel = [NSString stringWithFormat:@"%.0f%%", 100.0 * [controller fontSize] / LTBaseSize()];
    [zoom setFont:LMFont(LMTypeCaptionSize * scale, YES)];
    [zoom configure:@"Reset Zoom" label:zoomLabel selected:NO palette:colors];
    [split setFont:LMFont(LMTypeLabelSize * scale, NO)];
    [split setEnabled:[self canSplitActivePaneRight]];
    [split configure:@"Split Right" label:@"" selected:NO palette:colors];
    [search setFont:LMFont(LMTypeLabelSize * scale, NO)];
    [search configure:@"Find in Pane" label:@"" selected:([controller isFindVisible] && !filter) palette:colors];
    [more setFont:LMFont(LMTypeLabelSize * scale, NO)];
    [more configure:@"More Actions" label:@"" selected:NO palette:colors];

    if (!inHeader) {
        [self moveTool:zoom toHost:self];
        [self moveTool:split toHost:self];
        [self moveTool:search toHost:self];
        [self moveTool:more toHost:self];
        return;
    }

    [self moveTool:zoom toHost:host];
    [self moveTool:split toHost:host];
    [self moveTool:search toHost:host];
    [self moveTool:more toHost:host];

    BOOL isRTL = [host userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    NSRect hb = [host bounds];
    CGFloat end = windowWidth - (LMHeaderControlsInset() + LMSizeDragMin) - LMSpace1;
    CGFloat y = floor((LMSizeHeader - side) * 0.5);

    [more setHidden:NO];
    end -= side;
    [more setFrame:LMLogicalRect(hb, NSMakeRect(end, y, side, side), isRTL)];
    end -= gap;

    [search setHidden:!showSearch];
    if (showSearch) {
        end -= side;
        [search setFrame:LMLogicalRect(hb, NSMakeRect(end, y, side, side), isRTL)];
        end -= gap;
    }

    [split setHidden:!showSplit];
    if (showSplit) {
        end -= side;
        [split setFrame:LMLogicalRect(hb, NSMakeRect(end, y, side, side), isRTL)];
        end -= gap;
    }

    [zoom setHidden:!showZoom];
    if (showZoom) {
        CGFloat zw = [self zoomPillWidthForScale:scale];
        end -= zw;
        [zoom setFrame:LMLogicalRect(hb, NSMakeRect(end, y, zw, side), isRTL)];
    }
}
- (void)open:(LTTabButton *)sender {
    NSUInteger index = [[controller tabs] indexOfObjectIdenticalTo:sender->item];
    if (index == NSNotFound) return;
    [controller selectTabAtIndex:(NSInteger)index];
}
- (void)closeTab:(id)sender {
    for (LTTabButton *button in [buttons allValues]) {
        if (button->close == sender) {
            [controller requestCloseTabAtIndex:(NSInteger)[[controller tabs] indexOfObjectIdenticalTo:button->item]];
            return;
        }
    }
}
- (void)selectTabFromMenu:(NSMenuItem *)sender {
    LTTerminalTab *tab = [sender representedObject];
    NSUInteger index = [[controller tabs] indexOfObjectIdenticalTo:tab];
    if (index != NSNotFound) [controller selectTabAtIndex:(NSInteger)index];
}
- (NSMenu *)buildAllTabsMenu {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Tabs"] autorelease];
    NSMenuItem *searchItem = [menu addItemWithTitle:@"Search Tabs…" action:@selector(searchTabs:) keyEquivalent:@""];
    [searchItem setTarget:controller];
    NSMenuItem *newItem = [menu addItemWithTitle:@"New Tab" action:@selector(newTab:) keyEquivalent:@""];
    [newItem setTarget:controller];
    NSArray *tabs = [controller tabs];
    if ([tabs count] > 0) {
        [menu addItem:[NSMenuItem separatorItem]];
        LTTerminalTab *active = [controller activeTab];
        for (LTTerminalTab *item in tabs) {
            NSMenuItem *entry = [menu addItemWithTitle:[item displayTitle]
                                                action:@selector(selectTabFromMenu:)
                                         keyEquivalent:@""];
            [entry setTarget:self];
            [entry setRepresentedObject:item];
            [entry setState:(item == active) ? NSOnState : NSOffState];
        }
    }
    return menu;
}
- (void)openAllTabsMenu:(id)sender {
    (void)sender;
    if ([controller isReviewing]) return;
    [allTabs showMenu:[self buildAllTabsMenu]];
}
- (NSMenu *)buildMoreMenu {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Actions"] autorelease];
    BOOL reviewing = [controller isReviewing];
    NSArray *panes = [[controller activeTab] allTerminalViews];
    LTTerminalView *activeView = [controller activeTerminalView];
    NSRect paneFrame = activeView ? [activeView frame] : NSZeroRect;
    id del = [controller delegate];

    NSMenuItem *splitR = [menu addItemWithTitle:@"Split Right" action:@selector(splitRight:) keyEquivalent:@""];
    [splitR setTarget:controller];
    [splitR setEnabled:(!reviewing && NSWidth(paneFrame) >= LMLayoutCompactMin)];
    NSMenuItem *splitB = [menu addItemWithTitle:@"Split Below" action:@selector(splitBelow:) keyEquivalent:@""];
    [splitB setTarget:controller];
    [splitB setEnabled:(!reviewing && NSHeight(paneFrame) >= 5 * LMSizeRow)];
    NSMenuItem *nextP = [menu addItemWithTitle:@"Next Pane" action:@selector(nextPane:) keyEquivalent:@""];
    [nextP setTarget:controller];
    [nextP setEnabled:(!reviewing && [panes count] > 1)];
    NSMenuItem *closeP = [menu addItemWithTitle:@"Close Pane" action:@selector(closePane:) keyEquivalent:@""];
    [closeP setTarget:controller];
    [closeP setEnabled:!reviewing];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *findItem = [menu addItemWithTitle:@"Find in Pane…" action:@selector(toggleFindBar:) keyEquivalent:@""];
    [findItem setTarget:controller];
    [findItem setEnabled:!reviewing];
    [findItem setState:([controller isFindVisible] && !filter) ? NSOnState : NSOffState];
    NSMenuItem *tabsItem = [menu addItemWithTitle:@"Search Tabs…" action:@selector(searchTabs:) keyEquivalent:@""];
    [tabsItem setTarget:controller];
    [tabsItem setEnabled:!reviewing];
    [tabsItem setState:([controller isFindVisible] && filter != nil) ? NSOnState : NSOffState];
    NSMenuItem *confirmPaste = [menu addItemWithTitle:@"Confirm Multiline Paste"
                                               action:@selector(toggleConfirmMultilinePaste:)
                                        keyEquivalent:@""];
    [confirmPaste setTarget:controller];
    [confirmPaste setEnabled:!reviewing];
    [confirmPaste setState:[[NSUserDefaults standardUserDefaults] boolForKey:LTConfirmMultilinePasteKey] ? NSOnState : NSOffState];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *zIn = [menu addItemWithTitle:@"Zoom In" action:@selector(zoomIn:) keyEquivalent:@""];
    [zIn setTarget:controller];
    [zIn setEnabled:!reviewing];
    NSMenuItem *zOut = [menu addItemWithTitle:@"Zoom Out" action:@selector(zoomOut:) keyEquivalent:@""];
    [zOut setTarget:controller];
    [zOut setEnabled:!reviewing];
    NSString *resetTitle = [NSString stringWithFormat:@"Reset Zoom (%.0f%%)",
        100.0 * [controller fontSize] / LTBaseSize()];
    NSMenuItem *zReset = [menu addItemWithTitle:resetTitle action:@selector(zoomReset:) keyEquivalent:@""];
    [zReset setTarget:controller];
    [zReset setEnabled:(!reviewing && [self isZoomed])];

    if (del && ([del respondsToSelector:@selector(showSessions:)] ||
                [del respondsToSelector:@selector(saveWorkspace:)] ||
                [del respondsToSelector:@selector(openWorkspace:)])) {
        [menu addItem:[NSMenuItem separatorItem]];
        if ([del respondsToSelector:@selector(showSessions:)]) {
            NSMenuItem *s = [menu addItemWithTitle:@"Running Sessions…" action:@selector(showSessions:) keyEquivalent:@""];
            [s setTarget:del];
        }
        if ([del respondsToSelector:@selector(saveWorkspace:)]) {
            NSMenuItem *s = [menu addItemWithTitle:@"Save Workspace…" action:@selector(saveWorkspace:) keyEquivalent:@""];
            [s setTarget:del];
        }
        if ([del respondsToSelector:@selector(openWorkspace:)]) {
            NSMenuItem *s = [menu addItemWithTitle:@"Open Workspace…" action:@selector(openWorkspace:) keyEquivalent:@""];
            [s setTarget:del];
        }
    }
    return menu;
}
- (void)openMoreMenu:(id)sender {
    (void)sender;
    if ([controller isReviewing]) return;
    [more showMenu:[self buildMoreMenu]];
}
- (void)tabButton:(LTTabButton *)button hovered:(BOOL)isHovered {
    NSArray *tabs = [self visibleTabs];
    NSUInteger idx = [tabs indexOfObjectIdenticalTo:button->item];
    NSInteger next = (isHovered && idx != NSNotFound) ? (NSInteger)idx : ((idx != NSNotFound && hoveredIndex == (NSInteger)idx) ? -1 : hoveredIndex);
    if (hoveredIndex == next) return;
    hoveredIndex = next;
    LTTerminalTab *activeObj = [controller activeTab];
    NSUInteger activeIdx = [tabs indexOfObjectIdenticalTo:activeObj];
    NSInteger active = (activeIdx == NSNotFound) ? -1 : (NSInteger)activeIdx;
    [docView setDividerSlots:[tabs count] stride:stride gap:LMSpace1
                 activeIndex:active hoveredIndex:hoveredIndex dropIndex:drop
                         rtl:rtl palette:LMPaletteCurrent()];
}
- (void)previewDropAtIndex:(NSInteger)slot {
    NSInteger count = (NSInteger)[[controller tabs] count];
    NSInteger normalized = (slot >= 0 && slot < count && !filter) ? slot : -1;
    if (drop == normalized) return;
    drop = normalized;
    [self refresh];
}
- (void)setFilter:(NSString *)query {
    [filter release];
    filter = [query copy];
    [self refresh];
}
- (BOOL)matchesFilter:(NSString *)query { return [filter isEqual:query]; }
- (NSArray *)visibleTabs {
    if (![filter length]) return [controller tabs];
    NSMutableArray *matches = [NSMutableArray array];
    for (LTTerminalTab *item in [controller tabs]) {
        if ([[item displayTitle] rangeOfString:filter options:NSCaseInsensitiveSearch].location != NSNotFound) {
            [matches addObject:item];
        }
    }
    return matches;
}
- (void)refresh {
    [self refreshWithSeparateRow:separateRow windowActive:windowActive];
}
- (void)refreshWithSeparateRow:(BOOL)isSeparate windowActive:(BOOL)isActive {
    separateRow = isSeparate;
    windowActive = isActive;
    NSRect b = [self bounds];
    rtl = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    CGFloat scale = ltScale();
    CGFloat side = ltControl();
    CGFloat gap = LMSpace1;
    CGFloat barH = NSHeight(b) > 0 ? NSHeight(b) : ltBarHeight();
    CGFloat tabY = floor((barH - side) * 0.5);
    CGFloat padLead = separateRow ? LMSpace2 : 0.0;
    CGFloat padTrail = separateRow ? LMSpace2 : 0.0;
    LMPalette colors = LMPaletteCurrent();

    [tabScroll setScrollTextScale:scale];
    [tabScroll setRTL:rtl];
    if (separateRow) {
        [tabScroll setFadeSurfaceColor:LMRawColor(colors.sidebarBg)];
    } else {
        unsigned hdr = LMMixHex(colors.headerBg, colors.accent, windowActive ? LMOpacityHeaderTint : 0.0);
        [tabScroll setFadeSurfaceColor:LMRawColor(hdr)];
    }

    // Keep Split Right enablement in sync across pane resizes and review sheets.
    [split setEnabled:[self canSplitActivePaneRight]];

    // Inline utility tools when not hosted in Row 1 (standalone X11 or ultra-narrow width)
    CGFloat rightEdge = NSWidth(b) - padTrail;
    if (!toolsInHeader) {
        CGFloat winW = NSWidth(b);
        BOOL showZoom = [self isZoomed] && (winW >= 580.0 * scale);
        BOOL showSplit = (winW >= 520.0 * scale);
        BOOL showSearch = (winW >= 400.0 * scale);
        NSString *zoomLabel = [NSString stringWithFormat:@"%.0f%%", 100.0 * [controller fontSize] / LTBaseSize()];

        [more setHidden:NO];
        rightEdge -= side;
        [more setFrame:LMLogicalRect(b, NSMakeRect(rightEdge, tabY, side, side), rtl)];
        [more setFont:LMFont(LMTypeLabelSize * scale, NO)];
        [more configure:@"More Actions" label:@"" selected:NO palette:colors];
        rightEdge -= gap;

        [search setHidden:!showSearch];
        if (showSearch) {
            rightEdge -= side;
            [search setFrame:LMLogicalRect(b, NSMakeRect(rightEdge, tabY, side, side), rtl)];
            [search setFont:LMFont(LMTypeLabelSize * scale, NO)];
            [search configure:@"Find in Pane" label:@"" selected:([controller isFindVisible] && !filter) palette:colors];
            rightEdge -= gap;
        }

        [split setHidden:!showSplit];
        if (showSplit) {
            rightEdge -= side;
            [split setFrame:LMLogicalRect(b, NSMakeRect(rightEdge, tabY, side, side), rtl)];
            [split setFont:LMFont(LMTypeLabelSize * scale, NO)];
            [split configure:@"Split Right" label:@"" selected:NO palette:colors];
            rightEdge -= gap;
        }

        [zoom setHidden:!showZoom];
        if (showZoom) {
            CGFloat zw = [self zoomPillWidthForScale:scale];
            rightEdge -= zw;
            [zoom setFrame:LMLogicalRect(b, NSMakeRect(rightEdge, tabY, zw, side), rtl)];
            [zoom setFont:LMFont(LMTypeCaptionSize * scale, YES)];
            [zoom configure:@"Reset Zoom" label:zoomLabel selected:NO palette:colors];
            rightEdge -= gap;
        }
    }

    NSArray *tabs = [self visibleTabs];
    NSInteger count = (NSInteger)[tabs count];
    NSUInteger totalTabs = [[controller tabs] count];
    LTTerminalTab *activeObj = [controller activeTab];
    NSUInteger activeIdx = [tabs indexOfObjectIdenticalTo:activeObj];
    NSInteger active = (activeIdx == NSNotFound) ? -1 : (NSInteger)activeIdx;

    BOOL showAll = (totalTabs > 1) || (filter != nil);
    CGFloat stripActionGap = (count > 0 ? (CGFloat)LMSpace3 : 0.0);
    CGFloat fixedTail = side + stripActionGap;
    CGFloat allReserve = 0.0;
    if (showAll) {
        [allTabs configureTabCount:totalTabs overflowing:NO active:(filter != nil) palette:colors textScale:scale];
        allReserve = side + gap;
    }

    CGFloat avail = MAX(0.0, rightEdge - padLead - fixedTail - allReserve);
    LMTabStripMetrics m = LMTabStripMeasure(avail, (NSUInteger)count, scale);
    if (showAll && m.overflows) {
        [allTabs configureTabCount:totalTabs overflowing:YES active:(filter != nil) palette:colors textScale:scale];
        CGFloat badgeW = [allTabs preferredWidthForScale:scale];
        allReserve = badgeW + gap;
        avail = MAX(0.0, rightEdge - padLead - fixedTail - allReserve);
        m = LMTabStripMeasure(avail, (NSUInteger)count, scale);
    }

    tabWidth = m.tabWidth;
    stride = m.stride;

    NSRect scrollFrame = LMLogicalRect(b, NSMakeRect(padLead, 0.0, m.viewportWidth, barH), rtl);
    [tabScroll setFrame:scrollFrame];
    CGFloat docW = MAX(m.viewportWidth, m.contentWidth);
    [docView setFrameSize:NSMakeSize(docW, barH)];
    NSRect docBounds = [docView bounds];

    CGFloat afterScroll = padLead + m.viewportWidth + stripActionGap;
    [add setHidden:NO];
    [add setFont:LMFont(LMTypeLabelSize * scale, NO)];
    [add configure:@"New Tab" label:@"" selected:NO palette:colors];
    [add setFrame:LMLogicalRect(b, NSMakeRect(afterScroll, tabY, side, side), rtl)];

    [allTabs setHidden:!showAll];
    if (showAll) {
        CGFloat allW = m.overflows ? [allTabs preferredWidthForScale:scale] : side;
        CGFloat allX = MIN(rightEdge - allW, afterScroll + side + gap);
        [allTabs setFrame:LMLogicalRect(b, NSMakeRect(allX, tabY, allW, side), rtl)];
    }

    for (NSNumber *key in [buttons allKeys]) {
        LTTabButton *button = [buttons objectForKey:key];
        NSUInteger visIdx = [tabs indexOfObjectIdenticalTo:button->item];
        if (![[controller tabs] containsObject:button->item]) {
            [button->close removeFromSuperview];
            [button removeFromSuperview];
            [buttons removeObjectForKey:key];
        } else if (visIdx == NSNotFound) {
            [button setHidden:YES];
            [button->close setHidden:YES];
        }
    }

    BOOL sameWidth = (previousWidth > 0 && fabs(previousWidth - NSWidth(b)) < 0.5);
    NSInteger targetSlot = (drop >= 0 && drop < count) ? drop : active;
    [docView setDividerSlots:(NSUInteger)count stride:stride gap:m.gap
                 activeIndex:active hoveredIndex:hoveredIndex dropIndex:drop
                         rtl:rtl palette:colors];

    [mark setFrame:docBounds];
    [mark setHidden:(targetSlot < 0 || targetSlot >= count)];

    NSRect targetRect = NSZeroRect;
    NSRect activeRect = NSZeroRect;
    BOOL addedTab = NO, renamed = NO;
    for (NSInteger i = 0; i < count; i++) {
        LTTerminalTab *item = [tabs objectAtIndex:(NSUInteger)i];
        NSNumber *key = [NSNumber numberWithUnsignedInteger:[item tabNumber]];
        LTTabButton *button = [buttons objectForKey:key];
        if (!button) {
            button = [[[LTTabButton alloc] initWithFrame:NSZeroRect] autorelease];
            button->item = [item retain];
            button->stripOwner = self;
            [button setTarget:self];
            [button setAction:@selector(open:)];
            [button setTabDirty:NO];
            [docView addSubview:button];
            button->close = [[[LMTabCloseButton alloc] initWithFrame:NSZeroRect] autorelease];
            [button->close setOwnerTab:button];
            [button->close setTarget:self];
            [button->close setAction:@selector(closeTab:)];
            [docView addSubview:button->close];
            [buttons setObject:button forKey:key];
            addedTab = YES;
        }
        [button setHidden:NO];
        [button->close setHidden:NO];
        CGFloat x = (CGFloat)i * stride;
        NSRect slotRect = LMLogicalRect(docBounds, NSMakeRect(x, tabY, tabWidth, side), rtl);
        NSRect closeRect = LMLogicalRect(docBounds, NSMakeRect(x + MAX(0.0, tabWidth - side - 2.0), tabY, side, side), rtl);
        [button setFrame:slotRect];
        [button->close setFrame:closeRect];
        [button->close setTabActive:(i == active)];
        [button->close setTextScale:scale];
        [button setFont:LMFont(LMTypeLabelSize * scale, NO)];
        NSString *status = [item hasExited] ? @"exited" : [item isElevated] ? @"elevated" : @"running";
        if (![item hasExited] && [item remoteName]) status = [NSString stringWithFormat:@"%@on %@",
            [item isElevated] ? @"elevated, " : @"", [item remoteName]];
        else if (![item hasExited] && [item containerName]) status = [NSString stringWithFormat:@"%@in container %@",
            [item isElevated] ? @"elevated, " : @"", [item containerName]];
        NSString *name = [NSString stringWithFormat:@"%@, %@, tab %ld of %ld", [item displayTitle],
            status, (long)i + 1, (long)count];
        renamed = renamed || ![name isEqual:[button command]];
        [button configure:name label:[item displayTitle] selected:(i == active) palette:colors];
        [button->close configure:[@"Close " stringByAppendingString:[item displayTitle]] label:@"" selected:NO palette:colors];
        if (i == active) activeRect = slotRect;
        if (i == targetSlot) {
            targetRect = slotRect;
            [mark selectRect:slotRect palette:colors animated:sameWidth];
        }
    }
    if (addedTab) {
        [mark retain];
        [mark removeFromSuperview];
        [docView addSubview:mark positioned:NSWindowBelow relativeTo:nil];
        [mark release];
    }

    [tabScroll clampScrollOffset];
    BOOL filterActive = (filter != nil);
    BOOL shouldReveal = (activeObj != lastActiveTab) || (totalTabs != lastTabCount) ||
                        (filterActive != lastFilterState) || !sameWidth || (drop >= 0);
    if (shouldReveal) {
        NSRect reveal = (drop >= 0 && !NSIsEmptyRect(targetRect)) ? targetRect : activeRect;
        if (!NSIsEmptyRect(reveal)) {
            BOOL animReveal = sameWidth && ((activeObj != lastActiveTab) || (totalTabs != lastTabCount));
            [tabScroll revealRect:reveal animated:animReveal];
        }
    }
    lastActiveTab = activeObj;
    lastTabCount = totalTabs;
    lastFilterState = filterActive;
    if (NSWidth(b) > 0) previousWidth = NSWidth(b);
    [self setNeedsDisplay:YES];
    // A program changes what a tab is without an event, after which a screen reader looks by itself.
    if (renamed) [[NSNotificationCenter defaultCenter]
        postNotificationName:LMAccessibilityCollectionChangedNotification object:self];
}
- (void)dragTab:(LTTerminalTab *)item event:(NSEvent *)event {
    NSPoint startWin = [event locationInWindow];
    NSPoint startInStrip = [self convertPoint:startWin fromView:nil];
    LTTabButton *dragButton = [buttons objectForKey:[NSNumber numberWithUnsignedInteger:[item tabNumber]]];
    draggingTab = item;
    [dragButton setPointerDown:YES dragging:NO];
    [dragButton setDetaching:NO];
    [[self window] displayIfNeeded];

    BOOL draggingNow = NO;
    BOOL detachingNow = NO;
    NSTimeInterval lastTick = LMMotionNow();
    id del = [controller delegate];
    BOOL canDetach = (!filter && [[controller tabs] count] > 1 &&
                      [del respondsToSelector:@selector(detachTerminalTab:fromController:)]);

    while (YES) {
        BOOL animating = !LMReducedMotion() && ([mark isAnimating] || [dragButton ltIsAnimating] || [tabScroll isScrollAnimating]);
        BOOL edgeScroll = draggingNow && !detachingNow && [tabScroll isOverflowing];
        NSDate *limit = (animating || edgeScroll)
            ? [NSDate dateWithTimeIntervalSinceNow:1.0 / 60.0]
            : [NSDate distantFuture];
        NSEvent *next = [[self window] nextEventMatchingMask:NSLeftMouseDraggedMask | NSLeftMouseUpMask | NSKeyDownMask
                                                   untilDate:limit
                                                      inMode:NSEventTrackingRunLoopMode
                                                     dequeue:YES];
        NSTimeInterval now = LMMotionNow();
        NSTimeInterval dt = now - lastTick;
        lastTick = now;

        if (!next) {
            if (edgeScroll) {
                NSPoint curWin = [[self window] mouseLocationOutsideOfEventStream];
                NSPoint ptInScroll = [tabScroll convertPoint:curWin fromView:nil];
                if (fabs([tabScroll autoscrollForDragPoint:ptInScroll elapsed:dt]) > 0.1) {
                    NSPoint ptInDoc = [docView convertPoint:curWin fromView:nil];
                    CGFloat x = rtl ? NSWidth([docView bounds]) - ptInDoc.x : ptInDoc.x;
                    NSInteger cand = (NSInteger)floor(x / MAX(1.0, stride));
                    if (cand < 0 || cand >= (NSInteger)[[controller tabs] count]) cand = -1;
                    [self previewDropAtIndex:cand];
                }
            }
            if (animating) {
                [mark setNeedsDisplay:YES];
                [dragButton setNeedsDisplay:YES];
                [[self window] displayIfNeeded];
            }
            continue;
        }
        if ([next type] == NSKeyDown) {
            if ([[next charactersIgnoringModifiers] isEqual:@"\033"]) {
                detachingNow = NO;
                [dragButton setDetaching:NO];
                [self previewDropAtIndex:-1];
                break;
            }
            continue;
        }
        NSPoint curWin = [next locationInWindow];
        NSPoint ptInStrip = [self convertPoint:curWin fromView:nil];
        NSPoint ptInScroll = [tabScroll convertPoint:curWin fromView:nil];
        NSPoint ptInDoc = [docView convertPoint:curWin fromView:nil];
        CGFloat dist = hypot(curWin.x - startWin.x, curWin.y - startWin.y);
        if (!filter && (draggingNow || dist >= LMDragThreshold)) {
            draggingNow = YES;
            [dragButton setPointerDown:YES dragging:YES];
            detachingNow = canDetach && (fabs(ptInStrip.y - startInStrip.y) > LMSizeHeader);
            [dragButton setDetaching:detachingNow];
            if (detachingNow) {
                [self previewDropAtIndex:-1];
            } else {
                [tabScroll autoscrollForDragPoint:ptInScroll elapsed:dt];
                CGFloat x = rtl ? NSWidth([docView bounds]) - ptInDoc.x : ptInDoc.x;
                NSInteger cand = (NSInteger)floor(x / MAX(1.0, stride));
                if (cand < 0 || cand >= (NSInteger)[[controller tabs] count] ||
                    !NSPointInRect(ptInStrip, NSInsetRect([self bounds], 0, -LMSizeHeader))) {
                    cand = -1;
                }
                [self previewDropAtIndex:cand];
            }
            [[self window] displayIfNeeded];
        }
        if ([next type] == NSLeftMouseUp) {
            if (detachingNow && canDetach) {
                detachingNow = NO;
                [dragButton setDetaching:NO];
                drop = -1;
                [dragButton setPointerDown:NO dragging:NO];
                draggingTab = nil;
                [del detachTerminalTab:item fromController:controller];
                return;
            } else if (drop >= 0) {
                NSInteger destination = drop;
                drop = -1;
                [controller moveTab:item toIndex:destination];
            } else if (!draggingNow && NSPointInRect(ptInStrip, [self bounds]) && dist < LMDragThreshold) {
                [dragButton setPointerDown:NO dragging:NO];
                [dragButton accessibilityPerformPress];
            }
            break;
        }
    }
    draggingTab = nil;
    [dragButton setDetaching:NO];
    [dragButton setPointerDown:NO dragging:NO];
    if (drop != -1) {
        drop = -1;
        [self refresh];
    } else {
        [self setNeedsDisplay:YES];
    }
}
@end

@interface LTFindBarView : NSView {
    LTWindowController *controller;
    LMBarField *queryField;
    NSTextField *status;
    LTTool *prev, *next, *close;
    BOOL searchingTabs;
}
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl;
- (NSTextField *)queryField;
- (NSString *)queryText;
- (void)focusQueryField;
- (void)layoutControls;
- (void)setTabSearch:(BOOL)flag;
- (BOOL)searchingTabs;
- (void)updateStatus:(NSString *)message;
@end

@implementation LTFindBarView
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl {
    if (!(self = [super initWithFrame:frame])) return nil;
    controller = ctrl;
    queryField = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [queryField setDelegate:(id)self];
    [queryField setTarget:self];
    [queryField setAction:@selector(submit:)];
    [self addSubview:queryField];
    status = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [status setBezeled:NO];
    [status setEditable:NO];
    [status setSelectable:NO];
    [status setDrawsBackground:NO];
    [self addSubview:status];
    prev = ltTool(self, ctrl, @selector(findPrevious:), @"Previous Match", @"", LMIconUp);
    next = ltTool(self, ctrl, @selector(findNext:), @"Next Match", @"", LMIconDown);
    close = ltTool(self, ctrl, @selector(hideFindBar:), @"Close Find", @"", LMIconClose);
    [self setTabSearch:NO];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)region {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.headerBg) setFill];
    NSRectFill(region);
    NSRect b = [self bounds];
    if (NSHeight(b) >= LMStrokeRule) {
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(0, NSMaxY(b) - LMStrokeRule, NSWidth(b), LMStrokeRule));
    }
}
- (NSTextField *)queryField { return queryField; }
- (NSString *)queryText { return [queryField stringValue] ?: @""; }
- (BOOL)searchingTabs { return searchingTabs; }
- (void)setTabSearch:(BOOL)flag {
    if (flag != searchingTabs) [queryField setStringValue:@""];
    searchingTabs = flag;
    NSString *name = flag ? @"Search Tabs" : @"Find in Pane";
    [queryField setToolTip:name];
    [[queryField cell] setPlaceholderString:name];
}
- (void)focusQueryField { [queryField selectText:self]; }
- (void)layoutControls {
    NSRect b = [self bounds];
    CGFloat side = ltControl(), gap = LMSpace2, end = NSWidth(b) - gap;
    BOOL rtl = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    LMPalette p = LMPaletteCurrent();
    for (LTTool *button in [NSArray arrayWithObjects:close, next, prev, nil]) {
        end -= side;
        [button setFrame:LMLogicalRect(b, NSMakeRect(end, gap, side, side), rtl)];
        [button setFont:LMFont(LMTypeLabelSize * ltScale(), NO)];
        [button configure:[button command] label:[button title] selected:NO palette:p];
        end -= gap;
    }
    CGFloat size = ltScale() * LMTypeLabelSize;
    CGFloat label = ceil(size * 7.5);
    BOOL wrap = NSHeight(b) > ltBarHeight() + LMSpace1;
    [status setFont:LMFont(size, NO)];
    [status setTextColor:LMRawColor(p.mutedStrong)];
    [status setAlignment:rtl ? NSLeftTextAlignment : NSRightTextAlignment];
    [status setFrame:LMLogicalRect(b,
        NSMakeRect(wrap ? gap : end - label,
                   wrap ? ltBarHeight() : gap + (side - size * 1.5) / 2,
                   wrap ? MAX(0, NSWidth(b) - 2 * gap) : label,
                   ceil(size * 1.5)),
        rtl)];
    [queryField setFont:LMFont(size, NO)];
    [queryField setTextColor:LMRawColor(p.ink)];
    [queryField setBackgroundColor:LMRawColor(p.canvas)];
    NSText *editor = [queryField currentEditor];
    if (editor) {
        [editor setTextColor:LMRawColor(p.ink)];
        [editor setBackgroundColor:LMRawColor(p.canvas)];
        if ([editor isKindOfClass:[NSTextView class]]) {
            [(NSTextView *)editor setInsertionPointColor:LMRawColor(p.accentText)];
        }
    }
    [queryField setFrame:LMLogicalRect(b, NSMakeRect(gap, gap, MAX(0, end - gap - (wrap ? 0 : label + gap)), side), rtl)];
    [self setNeedsDisplay:YES];
}
- (void)updateStatus:(NSString *)message {
    if (![[status stringValue] isEqual:message]) {
        [status setStringValue:message];
        NSAccessibilityPostNotificationWithUserInfo(status, NSAccessibilityAnnouncementRequestedNotification,
            [NSDictionary dictionaryWithObject:message forKey:NSAccessibilityAnnouncementKey]);
    }
}
- (void)controlTextDidChange:(NSNotification *)note {
    (void)note;
    [controller performFindWithText:[self queryText] backwards:NO];
}
- (void)submit:(id)sender {
    (void)sender;
    if (searchingTabs) [controller acceptTabResult];
    else [controller performFindWithText:[self queryText] backwards:([[NSApp currentEvent] modifierFlags] & NSShiftKeyMask) != 0];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)cmd {
    (void)textView;
    if (sel_isEqual(cmd, @selector(cancelOperation:))) [controller hideFindBar:self];
    else if (sel_isEqual(cmd, @selector(insertNewline:))) [self submit:control];
    else if (sel_isEqual(cmd, @selector(moveUp:))) [controller findPrevious:self];
    else if (sel_isEqual(cmd, @selector(moveDown:))) [controller findNext:self];
    else return NO;
    return YES;
}
@end
