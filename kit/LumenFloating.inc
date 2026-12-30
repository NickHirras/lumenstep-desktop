// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenFloating.h"
#import "LumenBar.inc"

@interface LMFloatingMenuEntry : NSObject {
@public
    NSString *title;
    NSInteger icon;
    id target;
    SEL action;
    NSMenuItem *backingItem;
}
@end

@implementation LMFloatingMenuEntry
- (void)dealloc {
    [title release];
    [backingItem release];
    [super dealloc];
}
@end

@interface LMFloatingAction (LMMenuPrivate)
- (void)lmOverlayDidDismiss:(LMFloatingMenuOverlay *)overlay;
- (NSArray *)lmMenuEntries;
@end

@interface LMFloatingMenuOverlay : NSView <LMAccessibleCollection> {
@public
    LMFloatingAction *owner;
    NSArray *entries;
    NSArray *itemIDs;
    NSMutableArray *itemRects;
    NSInteger highlight;
    LMTypeToFind find;
}
- (void)presentFrom:(LMFloatingAction *)source entries:(NSArray *)items;
- (void)computeGeometry;
- (void)dismiss:(BOOL)restoreFocus;
@end

static NSString *lmFloatingTitle(id owner, NSInteger index) {
    return ((LMFloatingMenuEntry *)[(NSArray *)owner objectAtIndex:index])->title;
}

@implementation LMFloatingMenuOverlay
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)lumenBlocksScrollMomentum { return YES; }
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [owner release];
    [entries release];
    [itemIDs release];
    [itemRects release];
    LMTypeToFindReset(&find);
    [super dealloc];
}
- (void)presentFrom:(LMFloatingAction *)source entries:(NSArray *)items {
    NSWindow *win = [source window];
    NSView *root = [win contentView];
    if (!win || !root || ![items count]) return;
    owner = [source retain];
    entries = [items copy];
    itemRects = [NSMutableArray new];
    NSMutableArray *backing = [NSMutableArray arrayWithCapacity:[entries count]];
    for (LMFloatingMenuEntry *e in entries) [backing addObject:e->backingItem];
    itemIDs = [LMAccessibilityMenuItemIDs(backing) copy];
    highlight = (NSInteger)[entries count] - 1;
    [self setFrame:[root bounds]];
    [root addSubview:self];
    LMWindowRefreshOccludedTracking(win);
    [self computeGeometry];
    [win makeFirstResponder:self];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(onWindowChange:) name:NSWindowDidResizeNotification object:win];
    [nc addObserver:self selector:@selector(onWindowChange:) name:NSWindowDidResignKeyNotification object:win];
    [nc addObserver:self selector:@selector(onWindowChange:) name:NSWindowWillCloseNotification object:win];
    LMAccessibilityCollectionDidChange(self);
}
- (void)onWindowChange:(NSNotification *)note {
    (void)note;
    [self dismiss:NO];
}
- (void)computeGeometry {
    [itemRects removeAllObjects];
    if (!owner || ![owner superview]) return;
    NSRect anchor = [self convertRect:[owner bounds] fromView:owner];
    BOOL rtl = LMViewIsRTL(owner);
    CGFloat rowH = 40.0, gap = 8.0;
    CGFloat cursorY = NSMinY(anchor) - gap;
    NSFont *font = LMFontWeight(LMTypeActionSize, LMTypeSemiBoldWeight);
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName];
    for (NSInteger i = (NSInteger)[entries count] - 1; i >= 0; i--) {
        LMFloatingMenuEntry *e = [entries objectAtIndex:(NSUInteger)i];
        CGFloat iconW = (e->icon >= 0) ? (LMSizeIcon + LMSpace2) : 0.0;
        CGFloat textW = ceil([e->title sizeWithAttributes:attrs].width);
        CGFloat pillW = MIN(MAX(112.0, iconW + textW + 2.0 * LMSpace4), MAX(112.0, NSWidth([self bounds]) - 24.0));
        cursorY -= rowH;
        CGFloat x = rtl ? NSMinX(anchor) : (NSMaxX(anchor) - pillW);
        x = MAX(12.0, MIN(x, NSWidth([self bounds]) - pillW - 12.0));
        NSRect r = NSMakeRect(round(x), MAX(8.0, round(cursorY)), round(pillW), rowH);
        [itemRects insertObject:[NSValue valueWithRect:r] atIndex:0];
        cursorY -= gap;
    }
}
- (void)dismiss:(BOOL)restoreFocus {
    LMFloatingAction *src = [[owner retain] autorelease];
    [[self retain] autorelease];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    NSWindow *win = [self window];
    [self removeFromSuperview];
    [src lmOverlayDidDismiss:self];
    if (restoreFocus && win && src && [src window] == win) {
        [win makeFirstResponder:src];
    }
}
- (void)activateIndex:(NSInteger)idx {
    if (idx < 0 || idx >= (NSInteger)[entries count]) return;
    LMFloatingMenuEntry *e = [[[entries objectAtIndex:(NSUInteger)idx] retain] autorelease];
    [self dismiss:YES];
    if (e->action) [NSApp sendAction:e->action to:e->target from:owner];
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    LMPalette p = LMPaletteCurrent();
    [[LMRawColor(0x000000) colorWithAlphaComponent:p.dark ? 0.22 : 0.08] setFill];
    NSRectFillUsingOperation([self bounds], NSCompositeSourceOver);
    BOOL rtl = LMViewIsRTL(owner ?: (NSView *)self);
    NSFont *font = LMFontWeight(LMTypeActionSize, LMTypeSemiBoldWeight);
    for (NSUInteger i = 0; i < [entries count] && i < [itemRects count]; i++) {
        LMFloatingMenuEntry *e = [entries objectAtIndex:i];
        NSRect r = [[itemRects objectAtIndex:i] rectValue];
        BOOL hot = ((NSInteger)i == highlight);
        CGFloat rad = NSHeight(r) * 0.5;
        [[[NSColor blackColor] colorWithAlphaComponent:p.dark ? 0.30 : 0.12] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(r, 0, 3) xRadius:rad yRadius:rad] fill];
        NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:r xRadius:rad yRadius:rad];
        [LMRawColor(hot ? p.accentFill : p.accentSoft) setFill];
        [pill fill];
        [LMRawColor(hot ? p.accentFill : p.accentBorder) setStroke];
        [pill setLineWidth:hot ? LMStrokeFocus : LMStrokeRule];
        [pill stroke];
        unsigned fg = hot ? p.onAccent : p.accentText;
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            font, NSFontAttributeName, LMRawColor(fg), NSForegroundColorAttributeName, nil];
        CGFloat lead = LMSpace4;
        if (e->icon >= 0) {
            NSRect ir = LMLogicalRect(r, NSMakeRect(NSMinX(r) + lead, round(NSMidY(r) - LMSizeIcon * 0.5), LMSizeIcon, LMSizeIcon), rtl);
            LMDrawIcon((LMIcon)e->icon, ir, LMRawColor(fg), rtl);
            lead += LMSizeIcon + LMSpace2;
        }
        NSString *fit = LMFit(e->title, MAX(0.0, NSWidth(r) - lead - LMSpace3), attrs);
        NSSize sz = [fit sizeWithAttributes:attrs];
        NSRect tr = LMLogicalRect(r, NSMakeRect(NSMinX(r) + lead, round(NSMidY(r) - sz.height * 0.5), sz.width, sz.height), rtl);
        [fit drawAtPoint:tr.origin withAttributes:attrs];
    }
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSUInteger i = 0; i < [itemRects count]; i++) {
        if (NSPointInRect(pt, [[itemRects objectAtIndex:i] rectValue])) {
            highlight = (NSInteger)i;
            [self activateIndex:highlight];
            return;
        }
    }
    [self dismiss:YES];
}
- (void)rightMouseDown:(NSEvent *)event { (void)event; [self dismiss:YES]; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; [self dismiss:YES]; }
- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)mouseMoved:(NSEvent *)event { (void)event; }
- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    unichar c = [s length] ? [s characterAtIndex:0] : 0;
    NSInteger n = (NSInteger)[entries count];
    if (!n) { [self dismiss:YES]; return; }
    if (c == 27) { [self dismiss:YES]; return; }
    BOOL typed;
    NSInteger found = LMTypeToFindKey(&find, event, highlight, n, lmFloatingTitle, entries, &typed);
    if (typed) {
        [self lumenAccessibilityFocusAtIndex:(NSUInteger)found];
        return;
    }
    LMTypeToFindReset(&find);
    if (c == '\r' || c == '\n' || c == ' ') {
        if (![event isARepeat]) [self activateIndex:highlight];
        return;
    }
    if (c == NSUpArrowFunctionKey) highlight = (highlight - 1 + n) % n;
    else if (c == NSDownArrowFunctionKey) highlight = (highlight + 1) % n;
    else if (c == NSHomeFunctionKey) highlight = 0;
    else if (c == NSEndFunctionKey) highlight = n - 1;
    else return;
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (NSString *)accessibilityLabel { return [owner accessibilityLabel] ?: @"Actions"; }
- (NSView *)lumenAccessibilityMenuOwner { return owner; }
- (NSArray *)lumenAccessibilityItemIDs { return itemIDs; }
- (NSMenuItem *)lumenAccessibilityMenuItemAtIndex:(NSUInteger)i {
    return ((LMFloatingMenuEntry *)[entries objectAtIndex:i])->backingItem;
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    return ((LMFloatingMenuEntry *)[entries objectAtIndex:i])->title;
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i {
    return i < [itemRects count] ? [[itemRects objectAtIndex:i] rectValue] : NSZeroRect;
}
- (NSUInteger)lumenAccessibilityFocusIndex {
    return (highlight >= 0 && highlight < (NSInteger)[entries count]) ? (NSUInteger)highlight : NSNotFound;
}
- (NSIndexSet *)lumenAccessibilitySelection {
    NSUInteger idx = [self lumenAccessibilityFocusIndex];
    return idx == NSNotFound ? [NSIndexSet indexSet] : [NSIndexSet indexSetWithIndex:idx];
}
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    return [indexes count] == 1 && [self lumenAccessibilityFocusAtIndex:[indexes firstIndex]];
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (i >= [entries count]) return NO;
    highlight = (NSInteger)i;
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (![self lumenAccessibilityFocusAtIndex:i]) return NO;
    [self activateIndex:(NSInteger)i];
    return YES;
}
@end

@implementation LMFloatingAction
+ (CGFloat)recommendedScrollBottomInset {
    return (CGFloat)LMSizeFab + 2.0 * (CGFloat)LMSpace4;
}
- (id)initWithFrame:(NSRect)frame {
    return [self initWithFrame:frame title:@"" icon:LMIconPlus target:nil action:NULL];
}
- (id)initWithFrame:(NSRect)frame title:(NSString *)title icon:(NSInteger)symbol target:(id)target action:(SEL)action {
    if ((self = [super initWithFrame:frame])) {
        fabIcon = symbol;
        menuEntries = [NSMutableArray new];
        [self setBordered:NO];
        [self setButtonType:NSMomentaryChangeButton];
        [self setFont:LMFontWeight(LMTypeActionSize, LMTypeSemiBoldWeight)];
        [self setTitle:title ?: @""];
        if ([title length]) [self setToolTip:title];
        [self setTarget:target];
        [self setAction:action];
        if (NSIsEmptyRect(frame)) [self setFrameSize:[self fittingSize]];
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(lmAppearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (activeOverlay) [activeOverlay dismiss:NO];
    if (tracking) { [self removeTrackingRect:tracking]; tracking = 0; }
    [menuEntries release];
    [actionCommand release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return [self isEnabled]; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { held = NO; [self setNeedsDisplay:YES]; return YES; }
- (void)lmAppearanceChanged:(NSNotification *)note { (void)note; [self setNeedsDisplay:YES]; }
- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow) {
        if (activeOverlay) [activeOverlay dismiss:NO];
        if (tracking) { [self removeTrackingRect:tracking]; tracking = 0; }
    }
    [super viewWillMoveToWindow:newWindow];
}
- (void)refreshTrackingRect {
    if (tracking) { [self removeTrackingRect:tracking]; tracking = 0; }
    if ([self window] && !NSIsEmptyRect([self bounds]))
        tracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)setFrame:(NSRect)frame { [super setFrame:frame]; if (tracking) [self refreshTrackingRect]; }
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; if (tracking) [self refreshTrackingRect]; }
- (void)resetCursorRects { [super resetCursorRects]; [self refreshTrackingRect]; hover = NO; }
- (void)mouseEntered:(NSEvent *)event { (void)event; hover = YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)event { (void)event; hover = NO; [self setNeedsDisplay:YES]; }
- (void)setCommand:(NSString *)name {
    if ([actionCommand isEqual:name]) return;
    [actionCommand release];
    actionCommand = [name copy];
    if ([name length]) [self setToolTip:name];
}
- (NSString *)command { return actionCommand; }
- (void)setIcon:(NSInteger)symbol { fabIcon = symbol; [self setNeedsDisplay:YES]; }
- (NSInteger)icon { return fabIcon; }
- (void)setTonal:(BOOL)flag { tonalStyle = flag; [self setNeedsDisplay:YES]; }
- (BOOL)isTonal { return tonalStyle; }
- (void)setCollapsed:(BOOL)flag {
    [self setCollapsed:flag animated:YES];
}
- (void)setCollapsed:(BOOL)flag animated:(BOOL)animated {
    if (collapsed == flag && !collapseSpring.end) return;
    collapsed = flag;
    BOOL instant = !animated || LMReducedMotion() || ![self window];
    LMSpringTargetSpec(&collapseSpring, flag ? 1.0 : 0.0, LMMotionNow(), LMSpringSpatialDefault, instant);
    [self setNeedsDisplay:YES];
}
- (BOOL)isCollapsed { return collapsed; }
- (double)collapseProgress {
    return (collapseSpring.end || collapseSpring.updated > 0) ? collapseSpring.value : (collapsed ? 1.0 : 0.0);
}
- (void)addMenuItemWithTitle:(NSString *)itemTitle icon:(NSInteger)symbol target:(id)itemTarget action:(SEL)itemAction {
    if (![itemTitle length]) return;
    LMFloatingMenuEntry *e = [[[LMFloatingMenuEntry alloc] init] autorelease];
    e->title = [itemTitle copy];
    e->icon = symbol;
    e->target = itemTarget;
    e->action = itemAction;
    e->backingItem = [[NSMenuItem alloc] initWithTitle:itemTitle action:itemAction keyEquivalent:@""];
    [e->backingItem setTarget:itemTarget];
    [menuEntries addObject:e];
}
- (void)clearMenuItems {
    if (activeOverlay) [activeOverlay dismiss:NO];
    [menuEntries removeAllObjects];
}
- (NSUInteger)menuItemCount { return [menuEntries count]; }
- (NSArray *)lmMenuEntries { return menuEntries; }
- (BOOL)isMenuOpen { return menuOpenState && activeOverlay != nil; }
- (BOOL)accessibilityExpanded { return [self isMenuOpen]; }
- (BOOL)openMenu {
    if (![self isEnabled] || ![menuEntries count] || [self isHiddenOrHasHiddenAncestor] || ![self window])
        return NO;
    if (activeOverlay) return YES;
    menuOpenState = YES;
    LMSpringTargetSpec(&menuSpring, 1.0, LMMotionNow(), LMSpringSpatialFast, LMReducedMotion());
    LMFloatingMenuOverlay *ov = [[[LMFloatingMenuOverlay alloc] initWithFrame:NSZeroRect] autorelease];
    activeOverlay = ov;
    [ov presentFrom:self entries:menuEntries];
    [self setNeedsDisplay:YES];
    return YES;
}
- (void)closeMenu {
    if (activeOverlay) [activeOverlay dismiss:YES];
}
- (void)lmOverlayDidDismiss:(LMFloatingMenuOverlay *)overlay {
    if (activeOverlay == overlay) activeOverlay = nil;
    menuOpenState = NO;
    LMSpringTargetSpec(&menuSpring, 0.0, LMMotionNow(), LMSpringSpatialFast, LMReducedMotion());
    [self setNeedsDisplay:YES];
}
- (NSSize)expandedFittingSize {
    CGFloat h = (CGFloat)LMSizeFab;
    NSString *t = [self title] ?: @"";
    if (![t length] || [menuEntries count] > 0) return NSMakeSize(h, h);
    CGFloat pt = [[self font] pointSize] > 0 ? [[self font] pointSize] : (CGFloat)LMTypeActionSize;
    CGFloat textW = LMStableTextWidth(t, pt, LMTypeSemiBoldWeight);
    CGFloat iconW = (fabIcon >= 0) ? (LMSizeIcon + LMSpace2) : 0.0;
    return NSMakeSize(MAX(h, ceil(iconW + textW + 2.0 * LMSpace4)), h);
}
- (NSSize)fittingSize {
    NSSize exp = [self expandedFittingSize];
    double c = lmClamp01([self collapseProgress]);
    CGFloat w = round(exp.width + ((CGFloat)LMSizeFab - exp.width) * c);
    return NSMakeSize(MAX((CGFloat)LMSizeFab, w), exp.height);
}
- (void)anchorInBounds:(NSRect)stageBounds inset:(CGFloat)inset rtl:(BOOL)rtl {
    CGFloat pad = inset > 0 ? inset : (CGFloat)LMSizeFabInset;
    NSSize sz = [self fittingSize];
    BOOL flipped = ![self superview] || [[self superview] isFlipped];
    CGFloat y = flipped ? (NSMaxY(stageBounds) - pad - sz.height) : (NSMinY(stageBounds) + pad);
    NSRect logical = NSMakeRect(NSMaxX(stageBounds) - pad - sz.width, y, sz.width, sz.height);
    [self setFrame:LMLogicalRect(stageBounds, logical, rtl)];
}
- (NSString *)accessibilityRole { return NSAccessibilityButtonRole; }
- (NSString *)accessibilityLabel {
    return [self toolTip] ?: actionCommand ?: ([[self title] length] ? [self title] : @"Create");
}
- (BOOL)accessibilityPerformPress {
    if (![self isEnabled] || [self isHiddenOrHasHiddenAncestor]) return NO;
    LMControlActivate(&motion, self);
    if ([menuEntries count] > 0) {
        if ([self isMenuOpen]) [self closeMenu];
        else [self openMenu];
        return YES;
    }
    return [self sendAction:[self action] to:[self target]];
}
- (void)mouseDown:(NSEvent *)event {
    if (![self isEnabled]) return;
    if ([menuEntries count] > 0) {
        [self accessibilityPerformPress];
        return;
    }
    [super mouseDown:event];
}
- (void)keyDown:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    if ([key isEqual:@" "]) { held = YES; [self setNeedsDisplay:YES]; }
    else if ([key isEqual:@"\r"] || [key isEqual:@"\003"]) {
        if (![event isARepeat]) [self accessibilityPerformPress];
    } else [super keyDown:event];
}
- (void)keyUp:(NSEvent *)event {
    if (held && [[event charactersIgnoringModifiers] isEqual:@" "]) {
        held = NO;
        [self accessibilityPerformPress];
    } else [super keyUp:event];
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    LMPalette p = LMPaletteCurrent();
    BOOL enabled = [self isEnabled];
    NSTimeInterval now = LMMotionNow();
    LMControlUpdate(&motion, self, enabled, hover, held || [[self cell] isHighlighted], menuOpenState);
    BOOL anim = LMSpringAdvance(&collapseSpring, now);
    anim |= LMSpringAdvance(&menuSpring, now);
    if (anim) LMRequestFrame(self, &collapseFrameReq);

    NSRect box = [self bounds];
    NSRect face = NSInsetRect(box, LMStrokeFocus, LMStrokeFocus);
    CGFloat press = MAX(0.0, motion.press.value);
    CGFloat radius = LMInterpolateRadius(LMRadiusFab, LMRadiusFabPressed, press);
    radius = MIN(radius, MIN(NSWidth(face), NSHeight(face)) * 0.5);

    if (enabled) {
        [[[NSColor blackColor] colorWithAlphaComponent:p.dark ? 0.34 : 0.14] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(face, 0, 3) xRadius:radius yRadius:radius] fill];
        [[[NSColor blackColor] colorWithAlphaComponent:p.dark ? 0.16 : 0.06] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(NSInsetRect(face, -1, -1), 0, 6)
            xRadius:radius + 1 yRadius:radius + 1] fill];
    }

    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    unsigned fg = p.onAccent;
    if (!enabled) {
        [LMRawColor(p.disabledButtonBg) setFill]; [path fill];
        [LMRawColor(p.disabledButtonBorder) setStroke]; [path setLineWidth:LMStrokeRule]; [path stroke];
        fg = p.disabledText;
    } else if (tonalStyle) {
        [LMRawColor(p.accentSoft) setFill]; [path fill];
        if (motion.wash.value > 0.0) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:motion.wash.value] setFill]; [path fill];
        }
        [LMRawColor(p.accentBorder) setStroke]; [path setLineWidth:LMStrokeRule]; [path stroke];
        fg = p.accentText;
    } else {
        [LMRawColor(p.accentFill) setFill]; [path fill];
        if (motion.wash.value > 0.0) {
            [[[NSColor blackColor] colorWithAlphaComponent:motion.wash.value] setFill]; [path fill];
        }
        if (LMContrastRatio(p.accentFill, p.controlBg) < 3.0) {
            [LMRawColor(p.outline) setStroke]; [path setLineWidth:LMStrokeRule]; [path stroke];
        }
        fg = p.onAccent;
    }

    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        NSRect ringRect = NSInsetRect(box, 1.0, 1.0);
        NSBezierPath *ringPath = [NSBezierPath bezierPathWithRoundedRect:ringRect xRadius:radius + 1 yRadius:radius + 1];
        [LMRawColor(tonalStyle ? p.accentFocus : p.ink) setStroke];
        [ringPath setLineWidth:LMStrokeFocus];
        [ringPath stroke];
    }

    BOOL rtl = LMViewIsRTL(self);
    CGFloat iconScale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * press);
    double symState = (menuSpring.end || menuSpring.updated > 0) ? menuSpring.value : (menuOpenState ? 1.0 : 0.0);
    double c = lmClamp01([self collapseProgress]);
    NSString *title = ([menuEntries count] > 0) ? @"" : ([self title] ?: @"");
    if (![title length] || c >= 0.96 || NSWidth(face) <= LMSizeFab + 6.0) {
        if (fabIcon >= 0) {
            CGFloat side = LMSizeIcon * iconScale;
            NSRect ir = NSMakeRect(round(NSMidX(face) - side * 0.5), round(NSMidY(face) - side * 0.5), side, side);
            LMDrawAnimatedIcon((LMIcon)fabIcon, ir, LMRawColor(fg), rtl, symState, 0.0);
        }
        return;
    }

    CGFloat alpha = (CGFloat)lmClamp01(1.0 - c * 1.35);
    NSFont *font = [self font] ?: LMFontWeight(LMTypeActionSize, LMTypeSemiBoldWeight);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName,
        [LMRawColor(fg) colorWithAlphaComponent:alpha], NSForegroundColorAttributeName, nil];
    CGFloat iconReserve = (fabIcon >= 0) ? (LMSizeIcon + LMSpace2) : 0.0;
    CGFloat availW = MAX(0.0, NSWidth(face) - 2.0 * LMSpace3 - iconReserve);
    NSString *fit = LMFit(title, availW, attrs);
    NSSize sz = [fit sizeWithAttributes:attrs];
    CGFloat totalW = iconReserve + sz.width;
    CGFloat startX = round(NSMidX(face) - totalW * 0.5);
    if (fabIcon >= 0) {
        NSRect slot = LMLogicalRect(face, NSMakeRect(startX, round(NSMidY(face) - LMSizeIcon * 0.5), LMSizeIcon, LMSizeIcon), rtl);
        CGFloat inset = LMSizeIcon * (1.0 - iconScale) * 0.5;
        LMDrawAnimatedIcon((LMIcon)fabIcon, NSInsetRect(slot, inset, inset), LMRawColor(fg), rtl, symState, 0.0);
    }
    NSRect lr = LMLogicalRect(face, NSMakeRect(startX + iconReserve, round(NSMidY(face) - sz.height * 0.5), sz.width, sz.height), rtl);
    [fit drawAtPoint:lr.origin withAttributes:attrs];
}
@end

// ============================================================================
// LMFloatingBar
// ============================================================================

@interface LMFloatingBarRule : NSView
@end
@implementation LMFloatingBarRule
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.border) setFill];
    NSRectFill([self bounds]);
}
@end

@interface LMFloatingBarButton : LMBarButton {
@public
    LMFloatingBar *barOwner; // non-owning
    BOOL toggleItem;
}
@end

@implementation LMFloatingBarButton
- (BOOL)lmDrawsSelectedStroke { return YES; }
- (BOOL)sendAction:(SEL)theAction to:(id)theTarget {
    if (toggleItem && [self isEnabled]) {
        BOOL next = !marked;
        [self setState:next ? NSOnState : NSOffState];
        [self configure:([self command] ?: [self title] ?: @"")
                  label:([self title] ?: @"") selected:next palette:LMPaletteCurrent()];
    }
    return [super sendAction:theAction to:theTarget];
}
- (void)keyDown:(NSEvent *)event {
    if (!barOwner) { [super keyDown:event]; return; }
    NSString *s = [event charactersIgnoringModifiers];
    unichar c = [s length] ? [s characterAtIndex:0] : 0;
    NSArray *focusable = [barOwner accessibilityChildren];
    NSUInteger count = [focusable count];
    NSUInteger idx = [focusable indexOfObjectIdenticalTo:self];
    if (!count || idx == NSNotFound) { [super keyDown:event]; return; }
    if (c == NSHomeFunctionKey) {
        [[self window] makeFirstResponder:[focusable objectAtIndex:0]];
        return;
    }
    if (c == NSEndFunctionKey) {
        [[self window] makeFirstResponder:[focusable objectAtIndex:count - 1]];
        return;
    }
    BOOL vert = [barOwner isVertical];
    BOOL rtl = LMViewIsRTL(barOwner);
    NSInteger delta = 0;
    if (!vert) {
        if (c == NSLeftArrowFunctionKey) delta = rtl ? 1 : -1;
        else if (c == NSRightArrowFunctionKey) delta = rtl ? -1 : 1;
    } else {
        if (c == NSUpArrowFunctionKey) delta = -1;
        else if (c == NSDownArrowFunctionKey) delta = 1;
    }
    if (!delta) { [super keyDown:event]; return; }
    NSInteger next = ((NSInteger)idx + delta + (NSInteger)count) % (NSInteger)count;
    [[self window] makeFirstResponder:[focusable objectAtIndex:(NSUInteger)next]];
}
@end

@implementation LMFloatingBar
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        entries = [NSMutableArray new];
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(lmAppearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    for (NSView *v in entries) {
        if ([v isKindOfClass:[LMFloatingBarButton class]]) ((LMFloatingBarButton *)v)->barOwner = nil;
    }
    [entries release];
    [barLabel release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (void)lmAppearanceChanged:(NSNotification *)note { (void)note; [self refreshAppearance]; }
- (void)setVertical:(BOOL)flag {
    if (verticalOrientation == flag) return;
    verticalOrientation = flag;
    [self layoutItems];
    [self setNeedsDisplay:YES];
}
- (BOOL)isVertical { return verticalOrientation; }
- (void)setVibrant:(BOOL)flag {
    if (vibrantStyle == flag) return;
    vibrantStyle = flag;
    [self refreshAppearance];
}
- (BOOL)isVibrant { return vibrantStyle; }
- (void)setBarLabel:(NSString *)label {
    if ([barLabel isEqual:label]) return;
    [barLabel release];
    barLabel = [label copy];
}
- (NSString *)barLabel { return barLabel; }
- (LMBarButton *)lmAddButtonWithTitle:(NSString *)title icon:(NSInteger)symbol command:(NSString *)cmd
                               toggle:(BOOL)toggle selected:(BOOL)selected target:(id)itemTarget action:(SEL)itemAction {
    LMFloatingBarButton *btn = [[[LMFloatingBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    btn->barOwner = self;
    btn->toggleItem = toggle;
    [btn setTitle:title ?: @""];
    if (symbol >= 0) [btn setIcon:symbol];
    [btn setTonal:NO];
    [btn setOutlined:NO];
    [btn setTarget:itemTarget];
    [btn setAction:itemAction];
    if (toggle && selected) [btn setState:NSOnState];
    [btn configure:(cmd ?: title ?: @"Action") label:(title ?: @"") selected:(toggle && selected) palette:LMPaletteCurrent()];
    [entries addObject:btn];
    [self addSubview:btn];
    [self layoutItems];
    return btn;
}
- (LMBarButton *)addItemWithTitle:(NSString *)title icon:(NSInteger)symbol command:(NSString *)command target:(id)itemTarget action:(SEL)itemAction {
    return [self lmAddButtonWithTitle:title icon:symbol command:command toggle:NO selected:NO target:itemTarget action:itemAction];
}
- (LMBarButton *)addToggleWithTitle:(NSString *)title icon:(NSInteger)symbol command:(NSString *)command selected:(BOOL)selected target:(id)itemTarget action:(SEL)itemAction {
    return [self lmAddButtonWithTitle:title icon:symbol command:command toggle:YES selected:selected target:itemTarget action:itemAction];
}
- (void)addSeparator {
    LMFloatingBarRule *rule = [[[LMFloatingBarRule alloc] initWithFrame:NSZeroRect] autorelease];
    [entries addObject:rule];
    [self addSubview:rule];
    [self layoutItems];
}
- (void)addControl:(NSView *)control {
    if (!control) return;
    [entries addObject:control];
    [self addSubview:control];
    [self layoutItems];
}
- (NSUInteger)itemCount { return [entries count]; }
- (NSArray *)controls { return [[entries copy] autorelease]; }
- (void)refreshAppearance {
    LMPalette p = LMPaletteCurrent();
    for (NSView *v in entries) {
        if ([v isKindOfClass:[LMBarButton class]]) {
            LMBarButton *b = (LMBarButton *)v;
            [b configure:([b command] ?: [b title] ?: @"") label:([b title] ?: @"") selected:[b accessibilitySelected] palette:p];
        } else if ([v isKindOfClass:[LMSplitButton class]]) [(LMSplitButton *)v refreshAppearance];
        else if ([v isKindOfClass:[LMButtonGroup class]]) [(LMButtonGroup *)v refreshAppearance];
        [v setNeedsDisplay:YES];
    }
    [self setNeedsDisplay:YES];
}
- (void)setTouchTargets:(BOOL)flag {
    if (touchTargets == flag) return;
    touchTargets = flag;
    [self layoutItems];
}
- (NSSize)lmMeasureChild:(NSView *)v {
    if ([v isKindOfClass:[LMFloatingBarRule class]])
        return verticalOrientation ? NSMakeSize(20.0, 1.0) : NSMakeSize(1.0, 20.0);
    if ([v isKindOfClass:[LMBarButton class]]) {
        NSSize s = [(LMBarButton *)v fittingSize];
        CGFloat target = touchTargets ? LMSizeTouchTarget : LMSizeTarget;
        return NSMakeSize(MAX(target, s.width), target);
    }
    if ([v respondsToSelector:@selector(fittingSize)])
        return [(id)v fittingSize];
    return [v frame].size;
}
- (NSSize)fittingSize {
    CGFloat pad = 6.0, gap = 4.0;
    CGFloat mainAxis = 2.0 * pad, crossAxis = (CGFloat)LMSizeFloatingBar;
    NSUInteger vis = 0;
    for (NSView *v in entries) {
        if ([v isHidden]) continue;
        NSSize s = [self lmMeasureChild:v];
        if (vis > 0) mainAxis += gap;
        mainAxis += verticalOrientation ? s.height : s.width;
        CGFloat c = (verticalOrientation ? s.width : s.height) + 2.0 * pad;
        if (c > crossAxis) crossAxis = c;
        vis++;
    }
    return verticalOrientation ? NSMakeSize(crossAxis, MAX(crossAxis, mainAxis))
                               : NSMakeSize(MAX(crossAxis, mainAxis), crossAxis);
}
- (void)layoutItems {
    NSRect b = [self bounds];
    if (NSIsEmptyRect(b)) return;
    BOOL rtl = LMViewIsRTL(self);
    CGFloat pad = 6.0, gap = 4.0;
    CGFloat cursor = pad;
    for (NSView *v in entries) {
        if ([v isHidden]) continue;
        NSSize s = [self lmMeasureChild:v];
        if (verticalOrientation) {
            NSRect r = NSMakeRect(round((NSWidth(b) - s.width) * 0.5), round(cursor), s.width, s.height);
            [v setFrame:r];
            cursor += s.height + gap;
        } else {
            NSRect logical = NSMakeRect(round(cursor), round((NSHeight(b) - s.height) * 0.5), s.width, s.height);
            [v setFrame:LMLogicalRect(b, logical, rtl)];
            cursor += s.width + gap;
        }
    }
}
- (void)setFrame:(NSRect)frame { [super setFrame:frame]; [self layoutItems]; }
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; [self layoutItems]; }
- (void)resizeSubviewsWithOldSize:(NSSize)old { [super resizeSubviewsWithOldSize:old]; [self layoutItems]; }
- (void)placeInBounds:(NSRect)stageBounds inset:(CGFloat)inset {
    CGFloat pad = inset > 0 ? inset : (CGFloat)LMSpace4;
    NSSize sz = [self fittingSize];
    BOOL flipped = ![self superview] || [[self superview] isFlipped];
    if (verticalOrientation) {
        BOOL rtl = LMViewIsRTL(self);
        NSRect logical = NSMakeRect(NSMaxX(stageBounds) - pad - sz.width,
                                    round(NSMidY(stageBounds) - sz.height * 0.5),
                                    sz.width, MIN(sz.height, MAX(44.0, NSHeight(stageBounds) - 2.0 * pad)));
        [self setFrame:LMLogicalRect(stageBounds, logical, rtl)];
    } else {
        CGFloat w = MIN(sz.width, MAX(44.0, NSWidth(stageBounds) - 2.0 * pad));
        CGFloat y = flipped ? round(NSMaxY(stageBounds) - pad - sz.height) : round(NSMinY(stageBounds) + pad);
        [self setFrame:NSMakeRect(round(NSMidX(stageBounds) - w * 0.5), y, w, sz.height)];
    }
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    LMPalette p = LMPaletteCurrent();
    NSRect box = NSInsetRect([self bounds], 0.5, 0.5);
    CGFloat rad = MIN((CGFloat)LMRadiusFloatingBar, MIN(NSWidth(box), NSHeight(box)) * 0.5);
    [[[NSColor blackColor] colorWithAlphaComponent:p.dark ? 0.30 : 0.11] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(box, 0, 3) xRadius:rad yRadius:rad] fill];
    NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:box xRadius:rad yRadius:rad];
    [LMRawColor(vibrantStyle ? p.accentSoft : p.controlBg) setFill];
    [pill fill];
    [LMRawColor(vibrantStyle ? p.accentBorder : p.border) setStroke];
    [pill setLineWidth:LMStrokeRule];
    [pill stroke];
}
- (NSString *)accessibilityRole { return NSAccessibilityToolbarRole; }
- (void)mouseDown:(NSEvent *)event { (void)event; }
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }
- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)mouseMoved:(NSEvent *)event { (void)event; }
- (NSString *)accessibilityLabel { return [barLabel length] ? barLabel : @"Contextual tools"; }
- (NSArray *)accessibilityChildren {
    NSMutableArray *children = [NSMutableArray array];
    for (NSView *v in entries) {
        if ([v isHidden] || [v isKindOfClass:[LMFloatingBarRule class]]) continue;
        if ([v isKindOfClass:[NSControl class]] && ![(NSControl *)v isEnabled]) continue;
        [children addObject:v];
    }
    return children;
}
@end
