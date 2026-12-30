// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenBar.h"
#import "LumenIcons.h"
#import "LumenLayout.h"
#import <GNUstepGUI/GSTheme.h>

@interface GSTheme (LMBarMenu)
- (void)lumenOpenMenuFrom:(NSView *)source;
@end

@interface LMBarFieldCell : NSTextFieldCell
@end

@implementation LMBarFieldCell
- (NSRect)lmAdjustedTextRect:(NSRect)r inView:(NSView *)cv {
    if (![cv isKindOfClass:[LMBarField class]]) return r;
    LMBarField *f = (LMBarField *)cv;
    BOOL hasLead = [f isSearchMode] || [f leadingIcon] >= 0;
    BOOL hasClear = [f showsClearButton] && [[f stringValue] length] > 0 && [f isEditable] && [f isEnabled];
    if (!hasLead && !hasClear) return r;
    NSRect b = [f bounds];
    if (NSWidth(b) < 56.0) return r;
    BOOL rtl = LMViewIsRTL(f);
    CGFloat leadPad = hasLead ? 33.0 : (CGFloat)LMSpace3;
    CGFloat trailPad = hasClear ? 30.0 : (CGFloat)LMSpace3;
    CGFloat minLeft = NSMinX(b) + (rtl ? trailPad : leadPad);
    CGFloat maxRight = NSMaxX(b) - (rtl ? leadPad : trailPad);
    CGFloat left = MAX(NSMinX(r), minLeft);
    CGFloat right = MIN(NSMaxX(r), maxRight);
    r.origin.x = left;
    r.size.width = MAX(0.0, right - left);
    return r;
}
- (NSRect)titleRectForBounds:(NSRect)r {
    return [self lmAdjustedTextRect:[super titleRectForBounds:r] inView:[self controlView]];
}
- (NSRect)drawingRectForBounds:(NSRect)r {
    return [self lmAdjustedTextRect:[super drawingRectForBounds:r] inView:[self controlView]];
}
- (void)editWithFrame:(NSRect)r inView:(NSView *)cv editor:(NSText *)ed delegate:(id)del event:(NSEvent *)ev {
    [super editWithFrame:[self lmAdjustedTextRect:r inView:cv] inView:cv editor:ed delegate:del event:ev];
}
- (void)selectWithFrame:(NSRect)r inView:(NSView *)cv editor:(NSText *)ed delegate:(id)del start:(NSInteger)st length:(NSInteger)len {
    [super selectWithFrame:[self lmAdjustedTextRect:r inView:cv] inView:cv editor:ed delegate:del start:st length:len];
}
@end

@implementation LMBarField
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        barLeadingIcon = -1;
    }
    return self;
}
- (id)initWithCoder:(NSCoder *)coder {
    if ((self = [super initWithCoder:coder])) {
        barLeadingIcon = -1;
    }
    return self;
}
- (void)lmEnsureAdornedCell {
    NSCell *old = [self cell];
    if (!old || [old isKindOfClass:[LMBarFieldCell class]] || ![old isMemberOfClass:[NSTextFieldCell class]])
        return;
    LMBarFieldCell *next = [[[LMBarFieldCell alloc] initTextCell:[old stringValue] ?: @""] autorelease];
    [next setFont:[old font]];
    [next setEditable:[old isEditable]];
    [next setSelectable:[old isSelectable]];
    [next setBezeled:[old isBezeled]];
    [next setBordered:[old isBordered]];
    [next setScrollable:[old isScrollable]];
    [next setWraps:[old wraps]];
    [next setAlignment:[old alignment]];
    [next setTarget:[old target]];
    [next setAction:[old action]];
    if ([old respondsToSelector:@selector(placeholderString)])
        [next setPlaceholderString:[(NSTextFieldCell *)old placeholderString]];
    if ([old respondsToSelector:@selector(drawsBackground)])
        [next setDrawsBackground:[(NSTextFieldCell *)old drawsBackground]];
    if ([old respondsToSelector:@selector(backgroundColor)] && [(NSTextFieldCell *)old backgroundColor])
        [next setBackgroundColor:[(NSTextFieldCell *)old backgroundColor]];
    if ([old respondsToSelector:@selector(textColor)] && [(NSTextFieldCell *)old textColor])
        [next setTextColor:[(NSTextFieldCell *)old textColor]];
    [self setCell:next];
}
- (void)setSearchMode:(BOOL)flag {
    if (barSearchMode == flag) return;
    barSearchMode = flag;
    if (flag) {
        [self lmEnsureAdornedCell];
    }
    [self setNeedsDisplay:YES];
}
// The cell fills its frame, but the corners are round. What is behind them has
// to be drawn first, or each new border adds to the one before.
- (BOOL)isOpaque { return NO; }
- (BOOL)isSearchMode { return barSearchMode; }
- (BOOL)lmIsSearchField { return barSearchMode; }
- (void)setLeadingIcon:(NSInteger)symbol {
    if (barLeadingIcon == symbol) return;
    barLeadingIcon = symbol;
    if (symbol >= 0) [self lmEnsureAdornedCell];
    [self setNeedsDisplay:YES];
}
- (NSInteger)leadingIcon { return (barSearchMode && barLeadingIcon < 0) ? LMIconSearch : barLeadingIcon; }
- (void)setShowsClearButton:(BOOL)flag {
    if (barShowsClear == flag) return;
    barShowsClear = flag;
    if (flag) [self lmEnsureAdornedCell];
    [self setNeedsDisplay:YES];
}
- (BOOL)showsClearButton { return barShowsClear; }
- (NSRect)lmClearButtonRect {
    if (!barShowsClear || ![[self stringValue] length] || ![self isEditable] || ![self isEnabled])
        return NSZeroRect;
    NSRect b = [self bounds];
    CGFloat side = MIN(20.0, MAX(14.0, NSHeight(b) - 10.0));
    BOOL rtl = LMViewIsRTL(self);
    return LMLogicalRect(b, NSMakeRect(NSMaxX(b) - side - 7.0, round(NSMidY(b) - side * 0.5), side, side), rtl);
}
- (void)mouseDown:(NSEvent *)event {
    NSRect clearR = [self lmClearButtonRect];
    if (!NSIsEmptyRect(clearR)) {
        NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
        if (NSPointInRect(pt, NSInsetRect(clearR, -3.0, -3.0))) {
            [self setStringValue:@""];
            NSText *ed = [self currentEditor];
            if (ed) [ed setString:@""];
            [[NSNotificationCenter defaultCenter] postNotificationName:NSControlTextDidChangeNotification
                object:self userInfo:ed ? [NSDictionary dictionaryWithObject:ed forKey:@"NSFieldEditor"] : nil];
            if ([self action]) [self sendAction:[self action] to:[self target]];
            [self setNeedsDisplay:YES];
            return;
        }
    }
    [super mouseDown:event];
}
- (void)textDidChange:(NSNotification *)notification {
    [super textDidChange:notification];
    if (barShowsClear) [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSInteger iconSym = barSearchMode ? LMIconSearch : barLeadingIcon;
    NSRect clearR = [self lmClearButtonRect];
    if (iconSym < 0 && NSIsEmptyRect(clearR)) return;
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    BOOL focused = [[self window] isKeyWindow] && [self currentEditor] != nil;
    if (iconSym >= 0 && NSWidth([self bounds]) >= 48.0) {
        NSRect b = [self bounds];
        CGFloat side = 16.0;
        NSRect iconR = LMLogicalRect(b, NSMakeRect(10.0, round(NSMidY(b) - side * 0.5), side, side), rtl);
        unsigned hex = ![self isEnabled] ? p.disabledText : (focused ? p.accentText : p.muted);
        LMDrawIcon((LMIcon)iconSym, iconR, LMRawColor(hex), rtl);
    }
    if (!NSIsEmptyRect(clearR)) {
        [[LMRawColor(p.ink) colorWithAlphaComponent:p.dark ? 0.14 : 0.08] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:clearR] fill];
        LMDrawIcon(LMIconClose, NSInsetRect(clearR, 3.5, 3.5), LMRawColor(p.mutedStrong), rtl);
    }
}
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
        palette = LMPaletteCurrent();
        [self setBordered:NO];
        [self setButtonType:NSMomentaryChangeButton];
        [self setFont:LMFont(LMTypeActionSize,NO)];
    }
    return self;
}
- (void)dealloc {
    if (tracking) { [self removeTrackingRect:tracking]; tracking = 0; }
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [command release];
    [super dealloc];
}
- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow && tracking) {
        [self removeTrackingRect:tracking];
        tracking = 0;
    }
    [super viewWillMoveToWindow:newWindow];
}
- (void)configure:(NSString *)name label:(NSString *)label selected:(BOOL)selected palette:(LMPalette)colors {
    // Windows say this again at every layout, mostly with nothing new.
    BOOL same = [name isEqual:command] && [label isEqual:[self title]] && marked == selected &&
        !memcmp(&palette,&colors,sizeof(palette));
    if (same) return;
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
- (void)setStatus:(LMBarStatus)status { barStatus = status; [self setNeedsDisplay:YES]; }
- (LMBarStatus)status { return barStatus; }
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
// A key equivalent arrives here. AppKit would highlight the cell by drawing
// it directly, over this button's own face, and leave it that way.
- (void)performClick:(id)sender { [self accessibilityPerformPress]; }
- (NSString *)command { return command; }
- (void)setTabDirty:(BOOL)modified { tab = YES; dirty = modified; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return [self isEnabled]; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { held = NO; [self setNeedsDisplay:YES]; return YES; }
- (BOOL)isPressed { return held || [[self cell] isHighlighted]; }
- (double)pressProgress { return motion.initialized ? MAX(0.0, motion.press.value) : 0.0; }
- (int)effectiveFontWeight {
    if (primary || marked || menuOpen) return LMTypeSemiBoldWeight;
    if ([self isEnabled] && (hover || held || [[self cell] isHighlighted])) return LMTypeMediumWeight;
    return LMTypeRegularWeight;
}
- (NSSize)fittingSize {
    NSString *title = [self title] ?: @"";
    CGFloat pt = [[self font] pointSize] > 0 ? [[self font] pointSize] : (CGFloat)LMTypeActionSize;
    CGFloat iconW = (barIcon >= 0) ? (LMSizeIcon + ([title length] ? LMSpace2 : 0)) : 0;
    CGFloat textW = [title length] ? LMStableTextWidth(title, pt, LMTypeSemiBoldWeight) : 0;
    CGFloat pad = [title length] ? 2.0 * LMSpace3 : 0.0;
    return NSMakeSize(MAX((CGFloat)LMSizeTarget, iconW + textW + pad), (CGFloat)LMSizeTarget);
}
- (void)sizeToFit {
    [self setFrameSize:[self fittingSize]];
}
- (BOOL)lmDrawsSelectedStroke { return NO; }
- (void)lmCornerRadiiTopLeft:(CGFloat *)tl topRight:(CGFloat *)tr bottomRight:(CGFloat *)br bottomLeft:(CGFloat *)bl {
    BOOL activeState = marked || menuOpen;
    CGFloat press = MAX(0, motion.press.value);
    if (tab) {
        CGFloat baseRadius = activeState ? LMRadiusControlSelected : LMRadiusControl;
        CGFloat activeRadius = activeState ? LMRadiusControl : LMRadiusControlPressed;
        CGFloat radius = LMInterpolateRadius(baseRadius, activeRadius, press);
        *tl = *tr = *br = *bl = radius;
        return;
    }
    CGFloat faceH = MAX(0.0, NSHeight([self bounds]) - 2.0 * LMStrokeFocus);
    CGFloat pillR = faceH > 0.0 ? MIN((CGFloat)LMRadiusButton, faceH * 0.5) : (CGFloat)LMRadiusButton;
    CGFloat baseRadius = activeState ? MIN(pillR, (CGFloat)LMRadiusControlSelected) : pillR;
    CGFloat activeRadius = MIN(baseRadius, (CGFloat)LMRadiusButtonPressed);
    CGFloat radius = LMInterpolateRadius(baseRadius, activeRadius, press);
    *tl = *tr = *br = *bl = radius;
}
- (NSString *)accessibilityRole { return NSAccessibilityButtonRole; }
- (NSString *)accessibilityLabel { return [self toolTip] ?: command ?: [self title]; }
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
    if (hover) [self setNeedsDisplay:YES];  // the pointer will not be seen to leave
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
    if (palette.ink == 0 && palette.controlBg == 0 && palette.accentFill == 0)
        palette = LMPaletteCurrent();
    BOOL enabled = [self isEnabled];
    BOOL activeState = marked || menuOpen;
    LMControlUpdate(&motion,self,enabled,hover,held || [[self cell] isHighlighted],activeState);
    if (LMSpringAdvance(&symbolPulse, LMMotionNow())) LMRequestFrame(self, &motion.requested);
    NSRect face = NSInsetRect(box,LMStrokeFocus,LMStrokeFocus);
    CGFloat press = MAX(0, motion.press.value);
    CGFloat tl = LMRadiusControl, tr = LMRadiusControl, br = LMRadiusControl, bl = LMRadiusControl;
    [self lmCornerRadiiTopLeft:&tl topRight:&tr bottomRight:&br bottomLeft:&bl];
    BOOL uniform = (fabs(tl - tr) < 0.01 && fabs(tl - br) < 0.01 && fabs(tl - bl) < 0.01);
    NSBezierPath *path = uniform
        ? [NSBezierPath bezierPathWithRoundedRect:face xRadius:tl yRadius:tl]
        : LMAsymmetricRoundedRect(face, tl, tr, br, bl);
    BOOL fillSelected = activeState && !hideSelectedBg;
    // Zero for an ordinary button.
    unsigned alarm = barDestructive ? palette.critical : 0;
    if (primary) {
        if (enabled) {
            [LMRawColor(barDestructive ? palette.criticalFill : palette.accentFill) set]; [path fill];
            double darken = menuOpen ? MAX(motion.wash.value, LMOpacityPressed) : motion.wash.value;
            if (darken > 0.0) {
                [[[NSColor blackColor] colorWithAlphaComponent:darken] set]; [path fill];
            }
        } else {
            [LMRawColor(palette.disabledButtonBg) set]; [path fill];
            [LMRawColor(palette.disabledButtonBorder) setStroke]; [path setLineWidth:LMStrokeRule]; [path stroke];
        }
    } else {
        if (barOutlined && !fillSelected) {
            unsigned restBg = alarm
                ? LMMixHex(palette.controlBg, alarm, palette.dark ? 0.14 : 0.07)
                : (palette.buttonBg ? palette.buttonBg : palette.controlBg);
            [LMRawColor(enabled ? restBg : palette.disabledButtonBg) set]; [path fill];
        } else if (fillSelected) {
            [LMRawColor(palette.accentSoft) set]; [path fill];
        } else if (barTonal) {
            CGFloat restAlpha = palette.dark ? (enabled ? 0.10 : 0.05) : (enabled ? 0.065 : 0.035);
            [[LMRawColor(palette.ink) colorWithAlphaComponent:restAlpha] set]; [path fill];
        }
        if (motion.wash.value > 0.0) {
            unsigned washHex = alarm ? alarm : palette.ink;
            [[LMRawColor(washHex) colorWithAlphaComponent:motion.wash.value] set]; [path fill];
        }
        if (fillSelected && [self lmDrawsSelectedStroke]) {
            unsigned edgeHex = !enabled ? palette.disabledButtonBorder :
                (alarm ? alarm : palette.accentBorder);
            [LMRawColor(edgeHex) setStroke]; [path setLineWidth:LMStrokeRule]; [path stroke];
        } else if (barOutlined && !fillSelected) {
            unsigned baseEdge = palette.buttonBorder ? palette.buttonBorder : palette.outline;
            unsigned edgeHex = !enabled ? palette.disabledButtonBorder :
                (alarm ? LMMixHex(baseEdge, alarm, 0.45) : baseEdge);
            [LMRawColor(edgeHex) setStroke]; [path setLineWidth:LMStrokeRule]; [path stroke];
        }
    }
    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        if (primary) {
            NSRect ringRect = NSInsetRect(box, 1, 1);
            path = uniform
                ? [NSBezierPath bezierPathWithRoundedRect:ringRect xRadius:tl yRadius:tl]
                : LMAsymmetricRoundedRect(ringRect, tl, tr, br, bl);
        }
        [LMRawColor(primary ? palette.ink : (alarm ? alarm : palette.accentText)) set];
        [path setLineWidth:LMStrokeFocus]; [path stroke];
    }
    unsigned ink = !enabled ? palette.disabledText : primary ? palette.onAccent :
        alarm ? alarm : activeState ? palette.accentText :
        tab ? palette.mutedStrong : palette.ink;
    unsigned sign = ink;
    if (enabled && !primary && barStatus != LMBarStatusNone)
        sign = LMEnsureContrast(barStatus == LMBarStatusCritical ? palette.critical : palette.warning,
            palette.buttonBg ? palette.buttonBg : palette.controlBg, palette.dark, 4.5);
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
        LMDrawAnimatedIcon((LMIcon)barIcon, iconBox, LMRawColor(sign), rtl, symState, symPulse);
        return;
    }
    CGFloat pt = [[self font] pointSize] > 0 ? [[self font] pointSize] : (CGFloat)LMTypeActionSize;
    NSFont *font = LMFontWeight(pt, [self effectiveFontWeight]);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:font,NSFontAttributeName,
        LMRawColor(ink),NSForegroundColorAttributeName,nil];
    CGFloat iconReserve = barIcon >= 0 ? LMSizeIcon + LMSpace2 : 0;
    CGFloat availW = MAX(0,NSWidth(box)-iconReserve-LMSpace1);
    NSString *s = LMFit(title,availW,attrs);
    NSSize size = [s sizeWithAttributes:attrs];
    if (barIcon >= 0) {
        CGFloat stableW = MIN(availW, LMStableTextWidth(title, pt, LMTypeSemiBoldWeight));
        CGFloat slotW = MAX(size.width, stableW);
        CGFloat startX = tab ? NSMinX(box) : round(NSMidX(box)-(iconReserve+slotW)/2.0);
        CGFloat textOffset = tab ? 0.0 : round((slotW - size.width) / 2.0);
        NSRect slot = LMLogicalRect(box, NSMakeRect(startX, NSMidY(box)-LMSizeIcon/2.0, LMSizeIcon, LMSizeIcon), rtl);
        CGFloat inset = LMSizeIcon * (1.0 - iconScale) / 2.0;
        LMDrawAnimatedIcon((LMIcon)barIcon, NSInsetRect(slot, inset, inset), LMRawColor(sign), rtl, symState, symPulse);
        NSRect labelRect = LMLogicalRect(box, NSMakeRect(startX + iconReserve + textOffset, round(NSMidY(box)-size.height/2.0), size.width, size.height), rtl);
        [s drawAtPoint:labelRect.origin withAttributes:attrs];
        return;
    }
    CGFloat startX = tab ? NSMinX(box) : round(NSMidX(box)-size.width/2.0);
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
- (void)setLeadingCue:(BOOL)flag { leadingCue = flag; [self setNeedsDisplay:YES]; }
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
    if (leadingCue && NSHeight(pill) > 2*LMSpace2) {
        [LMRawColor(lmMarkPalette.accentSoft) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
        [LMRawColor(lmMarkPalette.accentText) setFill];
        NSRect cue = NSInsetRect(pill,0,LMSpace2);
        if (LMViewIsRTL(self)) cue.origin.x = NSMaxX(cue)-LMStrokeFocus;
        cue.size.width = LMStrokeFocus;
        [[NSBezierPath bezierPathWithRoundedRect:cue xRadius:LMStrokeRule yRadius:LMStrokeRule] fill];
        return;
    }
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

// ============================================================================
// LMSplitButton
// ============================================================================

@interface LMSplitSegmentButton : LMBarButton {
@public
    LMSplitButton *splitOwner; // non-owning
    BOOL isMenuSegment;
}
@end

@implementation LMSplitSegmentButton
- (void)lmCornerRadiiTopLeft:(CGFloat *)tl topRight:(CGFloat *)tr bottomRight:(CGFloat *)br bottomLeft:(CGFloat *)bl {
    BOOL rtl = LMViewIsRTL(splitOwner ?: (NSView *)self);
    CGFloat press = MAX(0.0, motion.press.value);
    CGFloat faceH = MAX(0.0, NSHeight([self bounds]) - 2.0 * LMStrokeFocus);
    CGFloat pillR = faceH > 0.0 ? MIN((CGFloat)LMRadiusButton, faceH * 0.5) : (CGFloat)LMRadiusButton;
    CGFloat pressOuterTarget = MIN(pillR, (CGFloat)LMRadiusButtonPressed);
    if (!isMenuSegment) {
        CGFloat outerR = LMInterpolateRadius(pillR, pressOuterTarget, press);
        CGFloat innerR = (CGFloat)LMRadiusGroupInner;
        if (rtl) { *tr = *br = outerR; *tl = *bl = innerR; }
        else { *tl = *bl = outerR; *tr = *br = innerR; }
    } else {
        double openT = motion.initialized ? MAX(0.0, motion.thumb.value) : (menuOpen ? 1.0 : 0.0);
        CGFloat latchedR = MIN(pillR, (CGFloat)LMRadiusControlSelected);
        CGFloat restOuter = LMInterpolateRadius(pillR, latchedR, openT);
        CGFloat restInner = LMInterpolateRadius(LMRadiusGroupInner, latchedR, openT);
        CGFloat pressOuter = LMInterpolateRadius(pressOuterTarget, LMRadiusControl, openT);
        CGFloat pressInner = LMInterpolateRadius(LMRadiusGroupInner, LMRadiusControl, openT);
        CGFloat outerR = LMInterpolateRadius(restOuter, pressOuter, press);
        CGFloat innerR = LMInterpolateRadius(restInner, pressInner, press);
        if (rtl) { *tr = *br = innerR; *tl = *bl = outerR; }
        else { *tl = *bl = innerR; *tr = *br = outerR; }
    }
}
- (BOOL)lmDrawsSelectedStroke {
    return isMenuSegment && menuOpen && !primary;
}
- (void)keyDown:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    unichar c = [key length] ? [key characterAtIndex:0] : 0;
    NSUInteger flags = [event modifierFlags];
    BOOL alt = (flags & NSAlternateKeyMask) != 0;
    BOOL mods = (flags & (NSControlKeyMask | NSCommandKeyMask | NSAlternateKeyMask)) != 0;
    BOOL rtl = LMViewIsRTL(splitOwner ?: (NSView *)self);
    if (!isMenuSegment) {
        if (c == NSF4FunctionKey || (c == NSDownArrowFunctionKey && (alt || (!mods && [splitOwner opensMenuOnDownArrow])))) {
            if (![event isARepeat]) [splitOwner openMenu:self];
            return;
        }
        BOOL towardMenu = (!rtl && c == NSRightArrowFunctionKey) || (rtl && c == NSLeftArrowFunctionKey);
        if (towardMenu && [[splitOwner menuButton] isEnabled]) {
            [[self window] makeFirstResponder:[splitOwner menuButton]];
            return;
        }
    } else {
        if (c == NSF4FunctionKey || c == NSDownArrowFunctionKey) {
            if (![event isARepeat]) [splitOwner openMenu:self];
            return;
        }
        BOOL towardPrimary = (!rtl && c == NSLeftArrowFunctionKey) || (rtl && c == NSRightArrowFunctionKey);
        if (towardPrimary && [[splitOwner primaryButton] isEnabled]) {
            [[self window] makeFirstResponder:[splitOwner primaryButton]];
            return;
        }
    }
    [super keyDown:event];
}
@end

// Separate subclass so only the disclosure trigger exposes accessibilityExpanded
// (ATK_STATE_EXPANDABLE / ATK_STATE_EXPANDED) to AT-SPI clients.
@interface LMSplitMenuButton : LMSplitSegmentButton
@end

@implementation LMSplitMenuButton
- (BOOL)accessibilityExpanded { return menuOpen; }
- (NSRect)lumenContextMenuAnchor {
    return splitOwner ? [self convertRect:[splitOwner bounds] fromView:splitOwner] : [self bounds];
}
@end

@interface LMSplitButton (LMInternal)
- (void)applyStyleAndPalette;
- (NSMenu *)lmResolveMenu;
- (void)lmTriggerMenu:(id)sender;
@end

@implementation LMSplitButton
- (id)initWithFrame:(NSRect)frame {
    return [self initWithFrame:frame title:@"" target:nil action:NULL];
}
- (id)initWithFrame:(NSRect)frame title:(NSString *)title target:(id)target action:(SEL)action {
    if (!(self = [super initWithFrame:frame])) return nil;
    outlinedStyle = YES;
    menuLabel = [@"More options" copy];

    LMSplitSegmentButton *lead = [[[LMSplitSegmentButton alloc] initWithFrame:NSZeroRect] autorelease];
    lead->splitOwner = self;
    lead->isMenuSegment = NO;
    [lead setOutlined:YES];
    [lead setTitle:title ?: @""];
    [lead setToolTip:title ?: @""];
    [lead setTarget:target];
    [lead setAction:action];
    primaryButton = [lead retain];
    [self addSubview:primaryButton];

    LMSplitMenuButton *trail = [[[LMSplitMenuButton alloc] initWithFrame:NSZeroRect] autorelease];
    trail->splitOwner = self;
    trail->isMenuSegment = YES;
    [trail setOutlined:YES];
    [trail setIcon:LMIconChevronDown];
    [trail setTitle:@""];
    [trail setToolTip:menuLabel];
    [trail setTarget:self];
    [trail setAction:@selector(lmTriggerMenu:)];
    menuButton = [trail retain];
    [self addSubview:menuButton];

    [self applyStyleAndPalette];
    [self layoutSegments];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(lmAppearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(lmAppearanceChanged:) name:@"GSThemeDidActivateNotification" object:nil];
    [nc addObserver:self selector:@selector(lmAppearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (primaryButton) ((LMSplitSegmentButton *)primaryButton)->splitOwner = nil;
    if (menuButton) ((LMSplitSegmentButton *)menuButton)->splitOwner = nil;
    [primaryButton release];
    [menuButton release];
    [attachedMenu release];
    [menuLabel release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (void)lmAppearanceChanged:(NSNotification *)note {
    if (!hasCustomPalette) [self refreshAppearance];
}
- (void)applyStyleAndPalette {
    LMPalette p = hasCustomPalette ? customPalette : LMPaletteCurrent();
    for (LMBarButton *btn in [NSArray arrayWithObjects:primaryButton, menuButton, nil]) {
        [btn setPrimary:primaryStyle];
        [btn setTonal:tonalStyle];
        [btn setOutlined:outlinedStyle];
        [btn setDestructive:destructiveStyle];
        NSString *tip = (btn == primaryButton) ? ([primaryButton command] ?: [primaryButton toolTip] ?: [primaryButton title] ?: @"")
                                               : (menuLabel ?: @"More options");
        NSString *lbl = (btn == primaryButton) ? ([primaryButton title] ?: @"") : @"";
        BOOL sel = (btn == menuButton) ? [menuButton isMenuOpen] : NO;
        [btn configure:tip label:lbl selected:sel palette:p];
    }
    [self setNeedsDisplay:YES];
}
- (LMBarButton *)primaryButton { return primaryButton; }
- (LMBarButton *)menuButton { return menuButton; }
- (void)setTitle:(NSString *)title {
    NSString *clean = title ?: @"";
    [primaryButton setTitle:clean];
    if (![primaryButton command] && [clean length]) [primaryButton setToolTip:clean];
    [primaryButton setNeedsDisplay:YES];
}
- (NSString *)title { return [primaryButton title] ?: @""; }
- (void)setPrimaryLabel:(NSString *)label {
    NSString *clean = label ?: @"";
    LMPalette p = hasCustomPalette ? customPalette : LMPaletteCurrent();
    [primaryButton configure:clean label:[primaryButton title] ?: @"" selected:NO palette:p];
}
- (void)setIcon:(NSInteger)symbol { [primaryButton setIcon:symbol]; }
- (NSInteger)icon { return [primaryButton icon]; }
- (void)setTarget:(id)target { [primaryButton setTarget:target]; }
- (void)setAction:(SEL)action { [primaryButton setAction:action]; }
- (void)setAttachedMenu:(NSMenu *)menu {
    if (attachedMenu == menu) return;
    [attachedMenu release];
    attachedMenu = [menu retain];
}
- (NSMenu *)attachedMenu { return attachedMenu; }
- (void)setMenuProvider:(id<LMSplitButtonMenuProvider>)provider { menuProvider = provider; }
- (id<LMSplitButtonMenuProvider>)menuProvider { return menuProvider; }
- (void)setMenuLabel:(NSString *)label {
    NSString *next = label ?: @"More options";
    if ([menuLabel isEqual:next]) return;
    [menuLabel release];
    menuLabel = [next copy];
    LMPalette p = hasCustomPalette ? customPalette : LMPaletteCurrent();
    [menuButton configure:menuLabel label:@"" selected:[menuButton isMenuOpen] palette:p];
}
- (NSString *)menuLabel { return menuLabel; }
- (void)setOpensMenuOnDownArrow:(BOOL)flag { opensMenuOnDownArrow = flag; }
- (BOOL)opensMenuOnDownArrow { return opensMenuOnDownArrow; }
- (void)setTouchTarget:(BOOL)touch {
    if (touchTarget == touch) return;
    touchTarget = touch;
    [self layoutSegments];
}
- (BOOL)isTouchTarget { return touchTarget; }
- (void)setPrimary:(BOOL)flag {
    primaryStyle = flag;
    if (flag) { tonalStyle = NO; outlinedStyle = NO; }
    else if (!tonalStyle && !outlinedStyle) outlinedStyle = YES;
    [self applyStyleAndPalette];
}
- (BOOL)isPrimary { return primaryStyle; }
- (void)setTonal:(BOOL)flag {
    tonalStyle = flag;
    if (flag) { primaryStyle = NO; outlinedStyle = NO; }
    else if (!primaryStyle && !outlinedStyle) outlinedStyle = YES;
    [self applyStyleAndPalette];
}
- (BOOL)isTonal { return tonalStyle; }
- (void)setOutlined:(BOOL)flag {
    outlinedStyle = flag;
    if (flag) { primaryStyle = NO; tonalStyle = NO; }
    [self applyStyleAndPalette];
}
- (BOOL)isOutlined { return outlinedStyle; }
- (void)setDestructive:(BOOL)flag { destructiveStyle = flag; [self applyStyleAndPalette]; }
- (BOOL)isDestructive { return destructiveStyle; }
- (void)setFont:(NSFont *)font {
    if (!font) return;
    [primaryButton setFont:font];
    [menuButton setFont:font];
    [primaryButton setNeedsDisplay:YES];
}
- (void)setEnabled:(BOOL)flag {
    [primaryButton setEnabled:flag];
    [menuButton setEnabled:flag];
    [self setNeedsDisplay:YES];
}
- (BOOL)isEnabled { return [primaryButton isEnabled] || [menuButton isEnabled]; }
- (void)setPrimaryEnabled:(BOOL)flag { [primaryButton setEnabled:flag]; [primaryButton setNeedsDisplay:YES]; }
- (BOOL)isPrimaryEnabled { return [primaryButton isEnabled]; }
- (void)setMenuEnabled:(BOOL)flag { [menuButton setEnabled:flag]; [menuButton setNeedsDisplay:YES]; }
- (BOOL)isMenuEnabled { return [menuButton isEnabled]; }
- (void)configure:(NSString *)name label:(NSString *)label menuLabel:(NSString *)menuName palette:(LMPalette)colors {
    hasCustomPalette = YES;
    customPalette = colors;
    if (menuName && ![menuLabel isEqual:menuName]) {
        [menuLabel release];
        menuLabel = [menuName copy];
    }
    [primaryButton configure:(name ?: label ?: @"") label:(label ?: @"") selected:NO palette:colors];
    [menuButton configure:(menuLabel ?: @"More options") label:@"" selected:[menuButton isMenuOpen] palette:colors];
    [self setNeedsDisplay:YES];
}
- (void)refreshAppearance {
    hasCustomPalette = NO;
    [self applyStyleAndPalette];
}
- (void)acknowledgePress {
    [primaryButton acknowledgePress];
}
- (NSMenu *)lmResolveMenu {
    NSMenu *menu = nil;
    if (menuProvider && [menuProvider respondsToSelector:@selector(menuForSplitButton:)])
        menu = [menuProvider menuForSplitButton:self];
    if (!menu) menu = attachedMenu;
    return menu;
}
- (void)lmTriggerMenu:(id)sender {
    [self openMenu:sender];
}
- (BOOL)openMenu:(id)sender {
    if (![menuButton isEnabled] || [self isHiddenOrHasHiddenAncestor]) return NO;
    NSMenu *menu = [self lmResolveMenu];
    if (!menu || ![menu numberOfItems]) return NO;
    [menu update];
    [menuButton showMenu:menu];
    return YES;
}
- (BOOL)isMenuOpen { return [menuButton isMenuOpen]; }
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    [self layoutSegments];
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    [self layoutSegments];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    [self layoutSegments];
}
- (void)viewDidMoveToSuperview {
    [super viewDidMoveToSuperview];
    [self layoutSegments];
}
- (void)layoutSegments {
    NSRect bounds = [self bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    CGFloat gap = (CGFloat)LMSizeGroupGap;
    CGFloat minTrigger = touchTarget ? (CGFloat)LMSizeTouchTarget : (CGFloat)LMSizeTarget;
    CGFloat triggerW = (w >= minTrigger + gap + LMSizeTarget)
        ? minTrigger
        : MIN(minTrigger, floor(MAX(0.0, w - gap) * 0.45));
    CGFloat primaryW = MAX(0.0, w - gap - triggerW);
    BOOL rtl = LMViewIsRTL(self);
    [primaryButton setFrame:LMLogicalRect(bounds, NSMakeRect(0, 0, primaryW, h), rtl)];
    [menuButton setFrame:LMLogicalRect(bounds, NSMakeRect(primaryW + gap, 0, triggerW, h), rtl)];
}
- (NSSize)fittingSize {
    CGFloat minTarget = touchTarget ? (CGFloat)LMSizeTouchTarget : (CGFloat)LMSizeTarget;
    NSString *t = [primaryButton title] ?: @"";
    CGFloat pt = [[primaryButton font] pointSize] > 0 ? [[primaryButton font] pointSize] : (CGFloat)LMTypeActionSize;
    CGFloat iconW = ([primaryButton icon] >= 0) ? (LMSizeIcon + ([t length] ? LMSpace2 : 0)) : 0;
    CGFloat textW = [t length] ? LMStableTextWidth(t, pt, LMTypeSemiBoldWeight) : 0;
    CGFloat primaryW = MAX(minTarget, iconW + textW + 2 * LMSpace3);
    return NSMakeSize(primaryW + LMSizeGroupGap + minTarget, minTarget);
}
- (NSString *)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSString *)accessibilityLabel {
    NSString *lbl = [primaryButton accessibilityLabel];
    return [lbl length] ? lbl : @"Split button";
}
- (NSArray *)accessibilityChildren {
    return [NSArray arrayWithObjects:primaryButton, menuButton, nil];
}
@end

// ============================================================================
// LMButtonGroup
// ============================================================================

@interface LMGroupButton : LMBarButton {
@public
    LMButtonGroup *groupOwner; // non-owning
    id itemTarget;             // non-owning
    SEL itemAction;
}
@end

@implementation LMGroupButton
- (void)lmCornerRadiiTopLeft:(CGFloat *)tl topRight:(CGFloat *)tr bottomRight:(CGFloat *)br bottomLeft:(CGFloat *)bl {
    NSUInteger visIndex = 0, visCount = 0;
    BOOL found = NO;
    if (groupOwner) {
        for (LMBarButton *candidate in [groupOwner buttons]) {
            if ([candidate isHidden]) continue;
            if (candidate == self) { visIndex = visCount; found = YES; }
            visCount++;
        }
    }
    if (!found || visCount <= 1) {
        [super lmCornerRadiiTopLeft:tl topRight:tr bottomRight:br bottomLeft:bl];
        return;
    }
    BOOL isLeadingCap = (visIndex == 0);
    BOOL isTrailingCap = (visIndex + 1 == visCount);
    BOOL rtl = LMViewIsRTL(groupOwner ?: (NSView *)self);
    BOOL outerLeft = rtl ? isTrailingCap : isLeadingCap;
    BOOL outerRight = rtl ? isLeadingCap : isTrailingCap;
    CGFloat faceH = MAX(0.0, NSHeight([self bounds]) - 2.0 * LMStrokeFocus);
    CGFloat pillR = faceH > 0.0 ? MIN((CGFloat)LMRadiusButton, faceH * 0.5) : (CGFloat)LMRadiusButton;
    BOOL usePill = [groupOwner pillEndcaps];
    CGFloat outerRest = usePill ? MAX((CGFloat)LMRadiusControl, pillR) : (CGFloat)LMRadiusControl;
    CGFloat outerPressed = usePill ? MIN(outerRest, (CGFloat)LMRadiusButtonPressed) : (CGFloat)LMRadiusControlPressed;
    CGFloat latchedR = MIN(outerRest > LMRadiusControlSelected ? outerRest : (CGFloat)LMRadiusControlSelected,
                           (CGFloat)LMRadiusControlSelected);
    CGFloat press = MAX(0.0, motion.press.value);
    double selT = motion.initialized ? MAX(0.0, motion.thumb.value) : (marked ? 1.0 : 0.0);

    CGFloat leftRest = outerLeft ? outerRest : (CGFloat)LMRadiusGroupInner;
    CGFloat leftBase = LMInterpolateRadius(leftRest, latchedR, selT);
    CGFloat leftPress = LMInterpolateRadius(outerLeft ? outerPressed : 3.0,
                                            (CGFloat)LMRadiusControl, selT);
    CGFloat leftR = LMInterpolateRadius(leftBase, leftPress, press);

    CGFloat rightRest = outerRight ? outerRest : (CGFloat)LMRadiusGroupInner;
    CGFloat rightBase = LMInterpolateRadius(rightRest, latchedR, selT);
    CGFloat rightPress = LMInterpolateRadius(outerRight ? outerPressed : 3.0,
                                             (CGFloat)LMRadiusControl, selT);
    CGFloat rightR = LMInterpolateRadius(rightBase, rightPress, press);

    *tl = *bl = leftR;
    *tr = *br = rightR;
}
- (BOOL)lmDrawsSelectedStroke { return YES; }
- (void)keyDown:(NSEvent *)event {
    if (!groupOwner) { [super keyDown:event]; return; }
    NSString *s = [event charactersIgnoringModifiers];
    unichar c = [s length] ? [s characterAtIndex:0] : 0;
    BOOL rtl = LMViewIsRTL(groupOwner);
    NSArray *all = [groupOwner buttons];
    NSUInteger count = [all count];
    NSUInteger current = [all indexOfObjectIdenticalTo:self];
    if (current == NSNotFound) { [super keyDown:event]; return; }
    if (c == NSHomeFunctionKey || c == NSEndFunctionKey) {
        BOOL fromEnd = (c == NSEndFunctionKey);
        for (NSUInteger i = 0; i < count; i++) {
            NSUInteger idx = fromEnd ? (count - 1 - i) : i;
            LMBarButton *btn = [all objectAtIndex:idx];
            if (![btn isHidden] && [btn isEnabled]) {
                [[self window] makeFirstResponder:btn];
                return;
            }
        }
        return;
    }
    NSInteger delta = 0;
    if (c == NSLeftArrowFunctionKey) delta = rtl ? 1 : -1;
    else if (c == NSRightArrowFunctionKey) delta = rtl ? -1 : 1;
    else if (c == NSUpArrowFunctionKey) delta = -1;
    else if (c == NSDownArrowFunctionKey) delta = 1;
    if (!delta) { [super keyDown:event]; return; }
    for (NSUInteger step = 1; step < count; step++) {
        NSInteger next = ((NSInteger)current + delta * (NSInteger)step) % (NSInteger)count;
        if (next < 0) next += (NSInteger)count;
        LMBarButton *btn = [all objectAtIndex:(NSUInteger)next];
        if (![btn isHidden] && [btn isEnabled]) {
            [[self window] makeFirstResponder:btn];
            return;
        }
    }
}
@end

@implementation LMButtonGroup
- (id)initWithFrame:(NSRect)frame {
    return [self initWithFrame:frame labels:nil target:nil action:NULL];
}
- (id)initWithFrame:(NSRect)frame labels:(NSArray *)labels target:(id)tgt action:(SEL)act {
    if (!(self = [super initWithFrame:frame])) return nil;
    items = [NSMutableArray new];
    target = tgt;
    action = act;
    outlinedStyle = YES;
    equalWidths = YES;
    pillEndcaps = YES;
    activatedIndex = -1;
    groupFont = [LMFont(LMTypeActionSize, NO) retain];
    for (NSString *label in labels) {
        [self addItemWithTitle:label icon:-1 command:label target:nil action:NULL];
    }
    [self layoutItems];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(lmAppearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(lmAppearanceChanged:) name:@"GSThemeDidActivateNotification" object:nil];
    [nc addObserver:self selector:@selector(lmAppearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    for (LMGroupButton *btn in items) btn->groupOwner = nil;
    [items release];
    [groupLabel release];
    [groupFont release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (void)lmAppearanceChanged:(NSNotification *)note {
    if (!hasCustomPalette) [self refreshAppearance];
}
- (void)applyStyleToButton:(LMGroupButton *)btn {
    LMPalette p = hasCustomPalette ? customPalette : LMPaletteCurrent();
    [btn setPrimary:primaryStyle];
    [btn setTonal:tonalStyle];
    [btn setOutlined:outlinedStyle];
    [btn setFont:groupFont];
    NSString *tip = [btn command] ?: [btn toolTip] ?: [btn title] ?: @"";
    BOOL sel = ([btn state] == NSOnState);
    [btn configure:tip label:[btn title] ?: @"" selected:sel palette:p];
}
- (LMBarButton *)addItemWithTitle:(NSString *)title icon:(NSInteger)symbol command:(NSString *)cmd target:(id)itemTarget action:(SEL)itemAction {
    LMGroupButton *btn = [[[LMGroupButton alloc] initWithFrame:NSZeroRect] autorelease];
    btn->groupOwner = self;
    btn->itemTarget = itemTarget;
    btn->itemAction = itemAction;
    [btn setTag:(NSInteger)[items count]];
    [btn setTitle:title ?: @""];
    if (symbol >= 0) [btn setIcon:symbol];
    [btn setTarget:self];
    [btn setAction:@selector(lmItemActivated:)];
    NSString *tip = cmd ?: title ?: @"";
    LMPalette p = hasCustomPalette ? customPalette : LMPaletteCurrent();
    [btn configure:tip label:title ?: @"" selected:NO palette:p];
    [items addObject:btn];
    [self addSubview:btn];
    [self applyStyleToButton:btn];
    [self layoutItems];
    return btn;
}
- (void)lmItemActivated:(id)sender {
    NSUInteger idx = [items indexOfObjectIdenticalTo:sender];
    if (idx == NSNotFound) return;
    LMGroupButton *btn = [items objectAtIndex:idx];
    if (![btn isEnabled] || [btn isHidden]) return;
    activatedIndex = (NSInteger)idx;
    if (toggleable) {
        [self setSelected:![self isSelectedAtIndex:idx] atIndex:idx];
    }
    if (btn->itemAction) {
        [NSApp sendAction:btn->itemAction to:btn->itemTarget from:btn];
    } else if (action) {
        [NSApp sendAction:action to:target from:self];
    }
}
- (NSUInteger)itemCount { return [items count]; }
- (NSArray *)buttons { return [[items copy] autorelease]; }
- (LMBarButton *)buttonAtIndex:(NSUInteger)index {
    return index < [items count] ? [items objectAtIndex:index] : nil;
}
- (NSUInteger)indexOfButton:(LMBarButton *)button {
    return [items indexOfObjectIdenticalTo:button];
}
- (NSInteger)activatedIndex { return activatedIndex; }
- (void)setToggleable:(BOOL)flag {
    toggleable = flag;
    if (!flag) {
        for (NSUInteger i = 0; i < [items count]; i++) [self setSelected:NO atIndex:i];
    }
}
- (BOOL)isToggleable { return toggleable; }
- (void)setSelected:(BOOL)selected atIndex:(NSUInteger)index {
    if (index >= [items count]) return;
    LMGroupButton *btn = [items objectAtIndex:index];
    [btn setState:selected ? NSOnState : NSOffState];
    LMPalette p = hasCustomPalette ? customPalette : LMPaletteCurrent();
    [btn configure:([btn command] ?: [btn toolTip] ?: [btn title] ?: @"")
             label:([btn title] ?: @"") selected:selected palette:p];
    [btn setNeedsDisplay:YES];
}
- (BOOL)isSelectedAtIndex:(NSUInteger)index {
    if (index >= [items count]) return NO;
    return [[items objectAtIndex:index] accessibilitySelected];
}
- (NSIndexSet *)selectedIndexes {
    NSMutableIndexSet *set = [NSMutableIndexSet indexSet];
    for (NSUInteger i = 0; i < [items count]; i++) {
        if ([self isSelectedAtIndex:i]) [set addIndex:i];
    }
    return set;
}
- (void)setEnabled:(BOOL)enabled atIndex:(NSUInteger)index {
    if (index >= [items count]) return;
    [[items objectAtIndex:index] setEnabled:enabled];
    [[items objectAtIndex:index] setNeedsDisplay:YES];
}
- (BOOL)isEnabledAtIndex:(NSUInteger)index {
    return index < [items count] && [[items objectAtIndex:index] isEnabled];
}
- (void)setEnabled:(BOOL)flag {
    for (LMBarButton *btn in items) [btn setEnabled:flag];
    [self setNeedsDisplay:YES];
}
- (BOOL)isEnabled {
    for (LMBarButton *btn in items) if ([btn isEnabled]) return YES;
    return NO;
}
- (void)setPrimary:(BOOL)flag {
    primaryStyle = flag;
    if (flag) { tonalStyle = NO; outlinedStyle = NO; }
    else if (!tonalStyle && !outlinedStyle) outlinedStyle = YES;
    for (LMGroupButton *btn in items) [self applyStyleToButton:btn];
}
- (BOOL)isPrimary { return primaryStyle; }
- (void)setTonal:(BOOL)flag {
    tonalStyle = flag;
    if (flag) { primaryStyle = NO; outlinedStyle = NO; }
    else if (!primaryStyle && !outlinedStyle) outlinedStyle = YES;
    for (LMGroupButton *btn in items) [self applyStyleToButton:btn];
}
- (BOOL)isTonal { return tonalStyle; }
- (void)setOutlined:(BOOL)flag {
    outlinedStyle = flag;
    if (flag) { primaryStyle = NO; tonalStyle = NO; }
    for (LMGroupButton *btn in items) [self applyStyleToButton:btn];
}
- (BOOL)isOutlined { return outlinedStyle; }
- (void)setEqualWidths:(BOOL)flag {
    if (equalWidths == flag) return;
    equalWidths = flag;
    [self layoutItems];
}
- (BOOL)equalWidths { return equalWidths; }
- (void)setTouchTarget:(BOOL)touch {
    if (touchTarget == touch) return;
    touchTarget = touch;
    [self layoutItems];
}
- (BOOL)isTouchTarget { return touchTarget; }
- (void)setPillEndcaps:(BOOL)pill {
    if (pillEndcaps == pill) return;
    pillEndcaps = pill;
    for (LMBarButton *btn in items) [btn setNeedsDisplay:YES];
}
- (BOOL)pillEndcaps { return pillEndcaps; }
- (void)setFont:(NSFont *)font {
    if (!font || [groupFont isEqual:font]) return;
    [groupFont release];
    groupFont = [font retain];
    for (LMGroupButton *btn in items) {
        [btn setFont:groupFont];
        [btn setNeedsDisplay:YES];
    }
}
- (void)setGroupLabel:(NSString *)label {
    if ([groupLabel isEqual:label]) return;
    [groupLabel release];
    groupLabel = [label copy];
}
- (void)setPalette:(LMPalette)colors {
    hasCustomPalette = YES;
    customPalette = colors;
    for (LMGroupButton *btn in items) [self applyStyleToButton:btn];
}
- (void)refreshAppearance {
    hasCustomPalette = NO;
    for (LMGroupButton *btn in items) [self applyStyleToButton:btn];
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    [self layoutItems];
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    [self layoutItems];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    [self layoutItems];
}
- (CGFloat)lmNaturalWidthForButton:(LMBarButton *)btn {
    CGFloat minTarget = touchTarget ? (CGFloat)LMSizeTouchTarget : (CGFloat)LMSizeTarget;
    NSString *title = [btn title] ?: @"";
    if (![title length]) return minTarget;
    NSFont *font = [btn font] ?: groupFont ?: LMFont(LMTypeActionSize, NO);
    CGFloat pt = [font pointSize] > 0 ? [font pointSize] : (CGFloat)LMTypeActionSize;
    CGFloat iconW = ([btn icon] >= 0) ? (LMSizeIcon + LMSpace2) : 0;
    CGFloat textW = LMStableTextWidth(title, pt, LMTypeSemiBoldWeight);
    return MAX(minTarget, iconW + textW + 2 * LMSpace3);
}
- (void)viewDidMoveToSuperview {
    [super viewDidMoveToSuperview];
    [self layoutItems];
}
- (void)layoutItems {
    NSMutableArray *vis = [NSMutableArray array];
    for (LMBarButton *btn in items) if (![btn isHidden]) [vis addObject:btn];
    NSUInteger count = [vis count];
    if (!count) return;
    NSRect bounds = [self bounds];
    CGFloat totalW = NSWidth(bounds), totalH = NSHeight(bounds);
    CGFloat gap = (CGFloat)LMSizeGroupGap;
    CGFloat totalGaps = (count > 1) ? (CGFloat)(count - 1) * gap : 0.0;
    CGFloat avail = MAX(0.0, totalW - totalGaps);
    BOOL rtl = LMViewIsRTL(self);
    if (equalWidths) {
        CGFloat slotW = avail / (CGFloat)count;
        for (NSUInteger i = 0; i < count; i++) {
            CGFloat x0 = round(slotW * (CGFloat)i);
            CGFloat x1 = round(slotW * (CGFloat)(i + 1));
            CGFloat x = x0 + (CGFloat)i * gap;
            NSRect logical = NSMakeRect(x, 0, MAX(0.0, x1 - x0), totalH);
            [[vis objectAtIndex:i] setFrame:LMLogicalRect(bounds, logical, rtl)];
            [[vis objectAtIndex:i] setNeedsDisplay:YES];
        }
    } else {
        CGFloat sum = 0.0;
        CGFloat *natural = malloc(sizeof(CGFloat) * count);
        if (!natural) return;
        for (NSUInteger i = 0; i < count; i++) {
            natural[i] = [self lmNaturalWidthForButton:[vis objectAtIndex:i]];
            sum += natural[i];
        }
        CGFloat scale = (sum > 0.0 && avail > 0.0) ? (avail / sum) : 0.0;
        CGFloat cursor = 0.0;
        for (NSUInteger i = 0; i < count; i++) {
            CGFloat w = (i + 1 == count)
                ? MAX(0.0, avail - cursor)
                : round(natural[i] * scale);
            CGFloat x = cursor + (CGFloat)i * gap;
            NSRect logical = NSMakeRect(x, 0, w, totalH);
            [[vis objectAtIndex:i] setFrame:LMLogicalRect(bounds, logical, rtl)];
            [[vis objectAtIndex:i] setNeedsDisplay:YES];
            cursor += w;
        }
        free(natural);
    }
}
- (NSSize)fittingSize {
    CGFloat minTarget = touchTarget ? (CGFloat)LMSizeTouchTarget : (CGFloat)LMSizeTarget;
    NSUInteger count = 0;
    CGFloat sum = 0.0, maxItem = 0.0;
    for (LMBarButton *btn in items) {
        if ([btn isHidden]) continue;
        CGFloat w = [self lmNaturalWidthForButton:btn];
        sum += w;
        if (w > maxItem) maxItem = w;
        count++;
    }
    if (!count) return NSMakeSize(0, minTarget);
    CGFloat gapTotal = (CGFloat)(count - 1) * (CGFloat)LMSizeGroupGap;
    CGFloat totalW = equalWidths ? (maxItem * (CGFloat)count + gapTotal) : (sum + gapTotal);
    return NSMakeSize(totalW, minTarget);
}
- (NSString *)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSString *)accessibilityLabel { return [groupLabel length] ? groupLabel : @"Button group"; }
- (NSArray *)accessibilityChildren {
    NSMutableArray *vis = [NSMutableArray array];
    for (LMBarButton *btn in items) if (![btn isHidden]) [vis addObject:btn];
    return vis;
}
@end
