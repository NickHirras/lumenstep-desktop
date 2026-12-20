// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenBar.h"
#import "LumenIcons.h"
#import "LumenLayout.h"
#import <GNUstepGUI/GSTheme.h>

@interface GSTheme (LMBarMenu)
- (void)lumenOpenMenuFrom:(NSView *)source;
@end

@implementation LMBarField
- (NSString *)accessibilityLabel { return [self toolTip] ?: [[self cell] placeholderString]; }
- (void)setTextColor:(NSColor *)color {
    [super setTextColor:color];
    LMSyncTextFieldEditor(self);
}
- (void)setBackgroundColor:(NSColor *)color {
    [super setBackgroundColor:color];
    LMSyncTextFieldEditor(self);
}
- (void)setAlignment:(NSTextAlignment)mode {
    if ([self alignment] == mode) return;
    [super setAlignment:mode];
}
@end

@implementation LMBarButton
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        barIcon = -1;
        [self setBordered:NO];
        [self setButtonType:NSMomentaryChangeButton];
        [self setFont:LMFont(LMTypeActionSize,NO)];
    }
    return self;
}
- (void)dealloc {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [command release];
    [super dealloc];
}
- (void)configure:(NSString *)name label:(NSString *)label selected:(BOOL)selected palette:(LMPalette)colors {
    if (![name isEqual:command]) { [command release]; command = [name copy]; [self setToolTip:name]; }
    if (![label isEqual:[self title]]) [self setTitle:label];
    marked = selected;
    palette = colors;
    [self setNeedsDisplay:YES];
}
- (void)setPrimary:(BOOL)flag { primary = flag; [self setNeedsDisplay:YES]; }
- (void)lmClearCopyConfirm {
    copyConfirming = NO;
    LMSpringTargetSpec(&symbolPulse, 0.0, LMMotionNow(), LMSpringSpatialFast, LMReducedMotion());
    [self setNeedsDisplay:YES];
}
- (void)setIcon:(NSInteger)symbol {
    if (barIcon == symbol) return;
    if (barIcon >= 0) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(lmClearCopyConfirm) object:nil];
        copyConfirming = NO;
        symbolPulse = (LMSpring){0};
    }
    barIcon = symbol;
    [self setNeedsDisplay:YES];
}
- (NSInteger)icon { return barIcon; }
- (void)setOutlined:(BOOL)flag { barOutlined = flag; [self setNeedsDisplay:YES]; }
- (BOOL)isOutlined { return barOutlined; }
- (void)setDestructive:(BOOL)flag { barDestructive = flag; [self setNeedsDisplay:YES]; }
- (BOOL)isDestructive { return barDestructive; }
- (void)setTonal:(BOOL)flag { barTonal = flag; [self setNeedsDisplay:YES]; }
- (BOOL)isTonal { return barTonal; }
- (void)setDrawsSelectedBackground:(BOOL)flag { hideSelectedBg = !flag; [self setNeedsDisplay:YES]; }
- (BOOL)drawsSelectedBackground { return !hideSelectedBg; }
- (void)lumenMenuSetOpen:(BOOL)flag {
    if (menuOpen == flag) return;
    menuOpen = flag;
    if (!flag) hover = NO;
    [self setNeedsDisplay:YES];
}
- (BOOL)isMenuOpen { return menuOpen; }
- (void)pulseSymbol {
    if (barIcon == LMIconCopy) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(lmClearCopyConfirm) object:nil];
        copyConfirming = YES;
        LMSpringTargetSpec(&symbolPulse, 1.0, LMMotionNow(), LMSpringSpatialFast, LMReducedMotion());
        [self performSelector:@selector(lmClearCopyConfirm) withObject:nil afterDelay:0.75];
        [self setNeedsDisplay:YES];
    } else if (!LMReducedMotion()) {
        symbolPulse.value = 1.0;
        symbolPulse.velocity = 0.0;
        LMSpringTargetSpec(&symbolPulse, 0.0, LMMotionNow(), LMSpringSpatialDefault, NO);
        [self setNeedsDisplay:YES];
    }
}
- (double)symbolProgress {
    return motion.initialized ? motion.thumb.value : ((marked || menuOpen) ? 1.0 : 0.0);
}
- (double)symbolPulseProgress {
    if (LMReducedMotion()) return copyConfirming ? 1.0 : 0.0;
    return symbolPulse.value;
}
- (BOOL)lmShouldAutoPulseSymbol {
    return barIcon == LMIconRefresh || barIcon == LMIconCopy || barIcon == LMIconTrash;
}
- (BOOL)sendAction:(SEL)theAction to:(id)theTarget {
    if ([self isEnabled] && [self lmShouldAutoPulseSymbol]) [self pulseSymbol];
    return [super sendAction:theAction to:theTarget];
}
- (void)acknowledgePress {
    if ([self isEnabled] && ![self isHiddenOrHasHiddenAncestor]) {
        if ([self lmShouldAutoPulseSymbol]) [self pulseSymbol];
        LMControlActivate(&motion, self);
    }
}
- (NSString *)command { return command; }
- (void)setTabDirty:(BOOL)modified { tab = YES; dirty = modified; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return [self isEnabled]; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { held = NO; [self setNeedsDisplay:YES]; return YES; }
- (NSString *)accessibilityLabel { return [self toolTip] ?: command; }
- (BOOL)accessibilitySelected { return marked; }
- (BOOL)accessibilityPerformPress {
    if (![self isEnabled] || [self isHiddenOrHasHiddenAncestor]) return NO;
    LMControlActivate(&motion,self);
    return [self sendAction:[self action] to:[self target]];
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
- (void)refreshTrackingRect {
    if (tracking) { [self removeTrackingRect:tracking]; tracking = 0; }
    if ([self window] && !NSIsEmptyRect([self bounds]))
        tracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    if (tracking) [self refreshTrackingRect];
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    if (tracking) [self refreshTrackingRect];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    [self refreshTrackingRect];
    hover = NO;
}
- (void)mouseEntered:(NSEvent *)event { hover = YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)event { hover = NO; [self setNeedsDisplay:YES]; }
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event { return [self menu]; }
- (NSRect)lumenContextMenuAnchor { return [self bounds]; }
- (void)showMenu:(NSMenu *)menu {
    GSTheme *theme = [GSTheme theme];
    [self setMenu:menu];
    if ([theme respondsToSelector:@selector(lumenOpenMenuFrom:)]) {
        [theme lumenOpenMenuFrom:self];
    } else {
        [self lumenMenuSetOpen:YES];
        [NSMenu popUpContextMenu:menu withEvent:[NSApp currentEvent] forView:self];
        [self lumenMenuSetOpen:NO];
    }
    // The popup retains its own command list. Drop any references to old tabs.
    [self setMenu:nil];
}
- (void)drawRect:(NSRect)dirtyRect {
    NSRect box = [self bounds];
    BOOL enabled = [self isEnabled];
    BOOL activeState = marked || menuOpen;
    LMControlUpdate(&motion,self,enabled,hover,held || [[self cell] isHighlighted],activeState);
    if (LMSpringAdvance(&symbolPulse, LMMotionNow())) LMRequestFrame(self, &motion.requested);
    NSRect face = NSInsetRect(box,LMStrokeFocus,LMStrokeFocus);
    CGFloat press = MAX(0, motion.press.value);
    CGFloat baseRadius = activeState ? LMRadiusControlSelected : LMRadiusControl;
    CGFloat activeRadius = activeState ? LMRadiusControl : LMRadiusControlPressed;
    CGFloat radius = LMInterpolateRadius(baseRadius, activeRadius, press);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    BOOL fillSelected = activeState && !hideSelectedBg;
    if (primary && enabled) {
        [LMRawColor(barDestructive ? palette.critical : palette.accentFill) set]; [path fill];
        [[[NSColor blackColor] colorWithAlphaComponent:motion.wash.value] set]; [path fill];
    } else {
        if (barOutlined && !fillSelected) {
            [LMRawColor(enabled ? palette.controlBg : palette.disabledButtonBg) set]; [path fill];
        } else if (fillSelected) {
            [LMRawColor(palette.accentSoft) set]; [path fill];
        } else if (barTonal) {
            CGFloat restAlpha = palette.dark ? (enabled ? 0.08 : 0.05) : (enabled ? 0.055 : 0.035);
            [[LMRawColor(palette.ink) colorWithAlphaComponent:restAlpha] set]; [path fill];
        }
        if (motion.wash.value > 0.0) {
            unsigned washHex = barDestructive ? palette.critical : palette.ink;
            [[LMRawColor(washHex) colorWithAlphaComponent:motion.wash.value] set]; [path fill];
        }
        if (barOutlined && !fillSelected) {
            unsigned edgeHex = !enabled ? palette.disabledButtonBorder :
                (barDestructive ? LMMixHex(palette.outline, palette.critical, 0.35) : palette.outline);
            [LMRawColor(edgeHex) setStroke]; [path setLineWidth:LMStrokeRule]; [path stroke];
        }
    }
    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        if (primary) path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box,1,1)
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [LMRawColor(primary ? palette.ink : (barDestructive ? palette.critical : palette.accentText)) set];
        [path setLineWidth:LMStrokeFocus]; [path stroke];
    }
    unsigned ink = !enabled ? palette.disabledText : primary ? palette.onAccent :
        barDestructive ? palette.critical : activeState ? palette.accentText :
        tab ? palette.mutedStrong : palette.ink;
    if (tab) {
        if (dirty) {
            [LMRawColor(palette.accentText) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(LMSpace2,NSMidY(box)-3,6,6)] fill];
        }
        CGFloat lead = dirty ? LMSpace5 : LMSpace3;
        box.origin.x += lead;
        box.size.width = MAX(0,NSWidth(box)-lead-LMSpace1);
    }
    BOOL rtl = LMViewIsRTL(self);
    CGFloat iconScale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * press);
    double symState = [self symbolProgress], symPulse = [self symbolPulseProgress];
    NSString *title = [self title] ?: @"";
    if (barIcon >= 0 && ![title length]) {
        CGFloat side = LMSizeIcon * iconScale;
        NSRect iconBox = NSMakeRect(NSMidX(box)-side/2.0, NSMidY(box)-side/2.0, side, side);
        LMDrawAnimatedIcon((LMIcon)barIcon, iconBox, LMRawColor(ink), rtl, symState, symPulse);
        return;
    }
    NSFont *font = marked ? LMFont([[self font] pointSize],YES) : [self font];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:font,NSFontAttributeName,
        LMRawColor(ink),NSForegroundColorAttributeName,nil];
    CGFloat iconReserve = barIcon >= 0 ? LMSizeIcon + LMSpace2 : 0;
    NSString *s = LMFit(title,MAX(0,NSWidth(box)-iconReserve-LMSpace1),attrs);
    NSSize size = [s sizeWithAttributes:attrs];
    CGFloat totalW = iconReserve + size.width;
    CGFloat startX = tab ? NSMinX(box) : round(NSMidX(box)-totalW/2.0);
    if (barIcon >= 0) {
        NSRect slot = LMLogicalRect(box, NSMakeRect(startX, NSMidY(box)-LMSizeIcon/2.0, LMSizeIcon, LMSizeIcon), rtl);
        CGFloat inset = LMSizeIcon * (1.0 - iconScale) / 2.0;
        LMDrawAnimatedIcon((LMIcon)barIcon, NSInsetRect(slot, inset, inset), LMRawColor(ink), rtl, symState, symPulse);
        NSRect labelRect = LMLogicalRect(box, NSMakeRect(startX + iconReserve, round(NSMidY(box)-size.height/2.0), size.width, size.height), rtl);
        [s drawAtPoint:labelRect.origin withAttributes:attrs];
        return;
    }
    [s drawAtPoint:NSMakePoint(startX, round(NSMidY(box)-size.height/2.0)) withAttributes:attrs];
}
@end

@implementation LMBarMark
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (BOOL)isAnimating { return spring.left.end != 0 || spring.right.end != 0; }
- (NSRect)presentedRect {
    LMMarkAdvance(&spring, LMMotionNow());
    CGFloat start = round(spring.left.value);
    return NSMakeRect(start, NSMaxY(destination) - LMStrokeFocus,
                      MAX(0, round(spring.right.value) - start), LMStrokeFocus);
}
- (NSRect)destinationRect {
    return destination;
}
- (CGFloat)leftEdge { return spring.left.value; }
- (CGFloat)rightEdge { return spring.right.value; }
- (double)leftVelocity { return spring.left.velocity; }
- (double)rightVelocity { return spring.right.velocity; }
- (void)selectRect:(NSRect)rect color:(unsigned)color animated:(BOOL)animated {
    BOOL snap = !animated || NSIsEmptyRect(destination) || LMReducedMotion();
    destination = rect;
    ink = color;
    LMMarkEdges(&spring,NSMinX(rect),NSMaxX(rect),LMMotionNow(),snap);
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    if (LMMarkAdvance(&spring,LMMotionNow())) LMRequestFrame(self,&requested);
    [LMRawColor(ink) set];
    CGFloat start = round(spring.left.value);
    NSRectFill(NSMakeRect(start,NSMaxY(destination)-LMStrokeFocus,
                          MAX(0,round(spring.right.value)-start),LMStrokeFocus));
}
@end

@implementation LMPillMark
- (void)selectRect:(NSRect)rect palette:(LMPalette)colors animated:(BOOL)animated {
    BOOL snap = !animated || NSIsEmptyRect(destination) || LMReducedMotion();
    destination = rect;
    palette = colors;
    ink = colors.accentText;
    LMMarkEdges(&spring,NSMinX(rect),NSMaxX(rect),LMMotionNow(),snap);
    [self setNeedsDisplay:YES];
}
- (void)selectRect:(NSRect)rect color:(unsigned)color animated:(BOOL)animated {
    LMPalette colors = LMPaletteCurrent();
    colors.accentText = color;
    [self selectRect:rect palette:colors animated:animated];
}
- (NSRect)presentedRect {
    if (NSIsEmptyRect(destination)) return NSZeroRect;
    LMMarkAdvance(&spring, LMMotionNow());
    CGFloat left = round(spring.left.value);
    CGFloat right = round(spring.right.value);
    return NSInsetRect(NSMakeRect(left, NSMinY(destination), MAX(0, right-left), NSHeight(destination)), 1, 2);
}
- (void)drawRect:(NSRect)dirty {
    if (NSIsEmptyRect(destination)) return;
    if (LMMarkAdvance(&spring,LMMotionNow())) LMRequestFrame(self,&requested);
    CGFloat left = round(spring.left.value);
    CGFloat right = round(spring.right.value);
    NSRect pill = NSInsetRect(NSMakeRect(left, NSMinY(destination), MAX(0, right-left), NSHeight(destination)), 1, 2);
    if (NSWidth(pill) < 2 || NSHeight(pill) < 2) return;
    CGFloat destW = MAX(1, NSWidth(destination));
    CGFloat stretch = MAX(0, (NSWidth(pill) - destW) / destW);
    CGFloat radius = LMInterpolateRadius(LMRadiusControlSelected, LMRadiusKey, MIN(1.0, stretch * 1.4));
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:radius yRadius:radius];
    [LMRawColor(palette.accentSoft) setFill];
    [path fill];
    [LMRawColor(palette.accentBorder) setStroke];
    [path setLineWidth:LMStrokeRule];
    [path stroke];
    CGFloat cueW = MIN(LMSpace6, MAX(0, NSWidth(pill) - LMSpace3));
    if (cueW >= LMStrokeFocus) {
        NSRect cue = NSMakeRect(floor(NSMidX(pill) - cueW/2.0), NSMaxY(pill) - LMStrokeFocus, cueW, LMStrokeFocus);
        [LMRawColor(palette.accentText) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:cue xRadius:LMStrokeRule yRadius:LMStrokeRule] fill];
    }
}
@end

@implementation LMVerticalPillMark
- (void)selectVerticalRect:(NSRect)rect palette:(LMPalette)colors animated:(BOOL)animated {
    BOOL snap = !animated || NSIsEmptyRect(destination) || LMReducedMotion();
    destination = rect;
    lmMarkPalette = colors;
    ink = colors.accentText;
    LMMarkEdges(&spring, NSMinY(rect), NSMaxY(rect), LMMotionNow(), snap);
    [self setNeedsDisplay:YES];
}
- (void)syncHorizontalSpan:(NSRect)rect palette:(LMPalette)colors {
    if (NSIsEmptyRect(destination)) {
        [self selectVerticalRect:rect palette:colors animated:NO];
        return;
    }
    destination.origin.x = rect.origin.x;
    destination.size.width = rect.size.width;
    destination.size.height = rect.size.height;
    lmMarkPalette = colors;
    ink = colors.accentText;
    if (![self isAnimating]) {
        destination.origin.y = rect.origin.y;
        spring.left.value = spring.left.destination = NSMinY(rect);
        spring.right.value = spring.right.destination = NSMaxY(rect);
    }
    [self setNeedsDisplay:YES];
}
- (void)selectRect:(NSRect)rect color:(unsigned)color animated:(BOOL)animated {
    [self selectVerticalRect:rect palette:LMPaletteCurrent() animated:animated];
}
- (void)drawRect:(NSRect)dirty {
    if (NSIsEmptyRect(destination)) return;
    if (LMMarkAdvance(&spring, LMMotionNow())) LMRequestFrame(self, &requested);
    CGFloat top = MAX(0, round(spring.left.value));
    CGFloat bottom = MIN(NSHeight([self bounds]), round(spring.right.value));
    NSRect span = NSMakeRect(NSMinX(destination), top, NSWidth(destination), MAX(0, bottom - top));
    NSRect pill = NSInsetRect(span, LMStrokeFocus, LMStrokeFocus);
    if (NSWidth(pill) < 2 || NSHeight(pill) < 2) return;
    CGFloat destH = MAX(1, NSHeight(destination));
    CGFloat stretch = MAX(0, (NSHeight(span) - destH) / destH);
    CGFloat radius = LMInterpolateRadius(LMRadiusControlSelected, LMRadiusKey, MIN(1.0, stretch * 1.4));
    radius = MIN(radius, MIN(NSWidth(pill), NSHeight(pill)) * 0.5);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:radius yRadius:radius];
    [LMRawColor(lmMarkPalette.accentSoft) setFill];
    [path fill];
    [LMRawColor(lmMarkPalette.accentBorder) setStroke];
    [path setLineWidth:LMStrokeRule];
    [path stroke];
    CGFloat cueW = MIN(LMSpace6, MAX(0, NSWidth(pill) - LMSpace3));
    if (cueW >= LMStrokeFocus) {
        NSRect cue = NSMakeRect(floor(NSMidX(pill) - cueW * 0.5), NSMaxY(pill) - LMStrokeFocus,
                                cueW, LMStrokeFocus);
        [LMRawColor(lmMarkPalette.accentText) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:cue xRadius:LMStrokeRule yRadius:LMStrokeRule] fill];
    }
}
@end
