// SPDX-License-Identifier: GPL-2.0-or-later
#import "../../kit/LumenChoice.h"
#import "../../kit/LumenBar.inc"
#import "../../kit/LumenProgress.inc"
#import "GreetIPC.h"
#include <signal.h>

typedef enum { Choose, Creating, Prompt, Answering, Starting, Cancelling } Phase;

static inline LMPalette greeterCardPalette(void) {
    return LMPaletteForAppearance(LMAppearanceDefault());
}

static void drawGreeterStar(CGFloat cx, CGFloat cy, CGFloat r, NSColor *ink) {
    NSBezierPath *star = [NSBezierPath bezierPath];
    [star moveToPoint:NSMakePoint(cx, cy - r)];
    [star curveToPoint:NSMakePoint(cx + r, cy)
         controlPoint1:NSMakePoint(cx + r * 0.125, cy - r * 0.25)
         controlPoint2:NSMakePoint(cx + r * 0.25, cy - r * 0.125)];
    [star curveToPoint:NSMakePoint(cx, cy + r)
         controlPoint1:NSMakePoint(cx + r * 0.25, cy + r * 0.125)
         controlPoint2:NSMakePoint(cx + r * 0.125, cy + r * 0.25)];
    [star curveToPoint:NSMakePoint(cx - r, cy)
         controlPoint1:NSMakePoint(cx - r * 0.125, cy + r * 0.25)
         controlPoint2:NSMakePoint(cx - r * 0.25, cy + r * 0.125)];
    [star curveToPoint:NSMakePoint(cx, cy - r)
         controlPoint1:NSMakePoint(cx - r * 0.25, cy - r * 0.125)
         controlPoint2:NSMakePoint(cx - r * 0.125, cy - r * 0.25)];
    [star closePath];
    [ink setFill];
    [star fill];
}

static void drawPowerGlyph(NSRect rect, NSColor *ink) {
    if (NSIsEmptyRect(rect)) return;
    CGFloat scale = MIN(NSWidth(rect), NSHeight(rect)) / (CGFloat)LMSizeIcon;
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path appendBezierPathWithArcWithCenter:NSMakePoint(10.0, 10.6)
                                     radius:5.8
                                 startAngle:310.0
                                   endAngle:230.0
                                  clockwise:NO];
    [path moveToPoint:NSMakePoint(10.0, 3.0)];
    [path lineToPoint:NSMakePoint(10.0, 10.2)];
    NSAffineTransform *transform = [NSAffineTransform transform];
    [transform translateXBy:NSMidX(rect) yBy:NSMidY(rect)];
    [transform scaleXBy:scale yBy:scale];
    [transform translateXBy:-LMSizeIcon / 2.0 yBy:-LMSizeIcon / 2.0];
    [path transformUsingAffineTransform:transform];
    [path setLineWidth:LMStrokeIcon * scale];
    [path setLineCapStyle:NSRoundLineCapStyle];
    [path setLineJoinStyle:NSRoundLineJoinStyle];
    [NSGraphicsContext saveGraphicsState];
    [ink setStroke];
    [path stroke];
    [NSGraphicsContext restoreGraphicsState];
}

static void drawKeyboardGlyph(NSRect rect, NSColor *ink) {
    if (NSIsEmptyRect(rect)) return;
    [NSGraphicsContext saveGraphicsState];
    NSBezierPath *frame = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:2.2 yRadius:2.2];
    [frame setLineWidth:1.25];
    [ink setStroke];
    [frame stroke];
    [ink setFill];
    CGFloat x0 = NSMinX(rect), y0 = NSMinY(rect), w = NSWidth(rect), h = NSHeight(rect);
    for (int col = 0; col < 3; col++) {
        CGFloat kx = x0 + 2.3 + col * ((w - 4.6) / 2.4);
        NSRectFillUsingOperation(NSMakeRect(kx, y0 + 2.2, 1.5, 1.5), NSCompositeSourceOver);
    }
    NSRect spacebar = NSMakeRect(x0 + 3.0, y0 + h - 3.3, MAX(3.0, w - 6.0), 1.3);
    NSRectFillUsingOperation(spacebar, NSCompositeSourceOver);
    [NSGraphicsContext restoreGraphicsState];
}

static void drawCapsGlyph(NSRect rect, NSColor *ink) {
    if (NSIsEmptyRect(rect)) return;
    [NSGraphicsContext saveGraphicsState];
    CGFloat cx = NSMidX(rect), top = NSMinY(rect) + 1.0, bottom = NSMaxY(rect) - 1.0;
    NSBezierPath *arrow = [NSBezierPath bezierPath];
    [arrow moveToPoint:NSMakePoint(cx, top)];
    [arrow lineToPoint:NSMakePoint(NSMaxX(rect) - 1.0, top + 4.8)];
    [arrow lineToPoint:NSMakePoint(cx + 1.7, top + 4.8)];
    [arrow lineToPoint:NSMakePoint(cx + 1.7, bottom - 2.6)];
    [arrow lineToPoint:NSMakePoint(cx - 1.7, bottom - 2.6)];
    [arrow lineToPoint:NSMakePoint(cx - 1.7, top + 4.8)];
    [arrow lineToPoint:NSMakePoint(NSMinX(rect) + 1.0, top + 4.8)];
    [arrow closePath];
    [arrow setLineWidth:1.2];
    [arrow setLineJoinStyle:NSRoundLineJoinStyle];
    [ink setStroke];
    [arrow stroke];
    [ink setFill];
    NSRectFillUsingOperation(NSMakeRect(cx - 2.6, bottom - 1.2, 5.2, 1.3), NSCompositeSourceOver);
    [NSGraphicsContext restoreGraphicsState];
}

static void drawFieldChrome(NSTextField *field) {
    LMPalette p = greeterCardPalette();
    BOOL enabled = [field isEnabled];
    BOOL focus = enabled && [[field window] isKeyWindow] &&
        ([field currentEditor] != nil || [[field window] firstResponder] == field);
    CGFloat stroke = focus ? (CGFloat)LMStrokeFocus : (CGFloat)LMStrokeRule;
    NSRect inset = NSInsetRect([field bounds], stroke / 2.0, stroke / 2.0);
    if (NSIsEmptyRect(inset)) return;
    CGFloat radius = MAX(1.0, (CGFloat)LMRadiusControl - stroke / 2.0);
    NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:inset xRadius:radius yRadius:radius];
    [outline setLineWidth:stroke];
    [LMRawColor(focus ? p.accentFocus : (enabled ? p.outline : p.border)) setStroke];
    [outline stroke];
}

@interface GreeterBarField : LMBarField
@end
@implementation GreeterBarField
- (void)textDidBeginEditing:(NSNotification *)note {
    [super textDidBeginEditing:note];
    LMSyncTextFieldEditor(self);
    [self setNeedsDisplay:YES];
}
- (void)textDidEndEditing:(NSNotification *)note {
    [super textDidEndEditing:note];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:[self bounds]
                                     xRadius:LMRadiusControl
                                     yRadius:LMRadiusControl] addClip];
    [super drawRect:dirty];
    [NSGraphicsContext restoreGraphicsState];
    drawFieldChrome(self);
}
@end

@interface GreeterSecureField : NSSecureTextField
@end
@implementation GreeterSecureField
- (NSString *)accessibilityLabel { return [self toolTip] ?: @"Password"; }
- (void)setTextColor:(NSColor *)color {
    [super setTextColor:color];
    LMSyncTextFieldEditor(self);
}
- (void)setBackgroundColor:(NSColor *)color {
    [super setBackgroundColor:color];
    LMSyncTextFieldEditor(self);
}
- (void)textDidBeginEditing:(NSNotification *)note {
    [super textDidBeginEditing:note];
    LMSyncTextFieldEditor(self);
    [self setNeedsDisplay:YES];
}
- (void)textDidEndEditing:(NSNotification *)note {
    [super textDidEndEditing:note];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:[self bounds]
                                     xRadius:LMRadiusControl
                                     yRadius:LMRadiusControl] addClip];
    [super drawRect:dirty];
    [NSGraphicsContext restoreGraphicsState];
    drawFieldChrome(self);
}
@end

// Tactile translucent frosted pill button over the Dusk wallpaper below the card.
@interface GreeterPowerButton : LMBarButton {
    BOOL powerGlyph;
}
- (void)setDrawsPowerGlyph:(BOOL)flag;
@end

@implementation GreeterPowerButton
- (void)setDrawsPowerGlyph:(BOOL)flag {
    powerGlyph = flag;
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirtyRect {
    NSRect box = [self bounds];
    BOOL enabled = [self isEnabled];
    LMControlUpdate(&motion, self, enabled, hover, held || [[self cell] isHighlighted], NO);
    NSRect face = NSInsetRect(box, LMStrokeFocus, LMStrokeFocus);
    CGFloat press = MAX(0.0, motion.press.value);
    CGFloat radius = LMInterpolateRadius(LMRadiusControl, LMRadiusControlPressed, press);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    [[NSColor colorWithCalibratedRed:15 / 255.0
                               green:25 / 255.0
                                blue:52 / 255.0
                               alpha:enabled ? 0.68 : 0.42] setFill];
    [path fill];
    if (motion.wash.value > 0.0) {
        [[NSColor colorWithCalibratedWhite:1.0 alpha:MIN(0.24, motion.wash.value * 1.45)] setFill];
        [path fill];
    }
    NSRect borderRect = NSInsetRect(face, 0.5, 0.5);
    NSBezierPath *borderPath = [NSBezierPath bezierPathWithRoundedRect:borderRect
                                                               xRadius:MAX(1.0, radius - 0.5)
                                                               yRadius:MAX(1.0, radius - 0.5)];
    [[NSColor colorWithCalibratedWhite:1.0
                                 alpha:enabled ? MIN(0.42, 0.20 + motion.wash.value) : 0.10] setStroke];
    [borderPath setLineWidth:LMStrokeRule];
    [borderPath stroke];

    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box, 1.0, 1.0)
                                                             xRadius:LMRadiusControl
                                                             yRadius:LMRadiusControl];
        [[LMRawColor(0x9ec5ff) colorWithAlphaComponent:0.96] setStroke];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }

    NSColor *fg = [NSColor colorWithCalibratedWhite:1.0 alpha:enabled ? 0.95 : 0.46];
    BOOL rtl = LMViewIsRTL(self);
    CGFloat iconBase = 17.0;
    CGFloat iconScale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * press);
    BOOL hasIcon = (barIcon >= 0 || powerGlyph);
    NSString *title = [self title] ?: @"";
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        [self font], NSFontAttributeName, fg, NSForegroundColorAttributeName, nil];
    CGFloat iconReserve = hasIcon ? iconBase + 7.0 : 0.0;
    NSString *fitted = LMFit(title, MAX(0.0, NSWidth(face) - iconReserve - LMSpace3), attrs);
    NSSize size = [fitted sizeWithAttributes:attrs];
    CGFloat totalW = iconReserve + size.width;
    CGFloat startX = round(NSMidX(face) - totalW / 2.0);
    if (hasIcon) {
        NSRect slot = LMLogicalRect(face,
            NSMakeRect(startX, round(NSMidY(face) - iconBase / 2.0), iconBase, iconBase), rtl);
        CGFloat inset = iconBase * (1.0 - iconScale) / 2.0;
        NSRect scaledSlot = NSInsetRect(slot, inset, inset);
        if (powerGlyph) drawPowerGlyph(scaledSlot, fg);
        else LMDrawIcon((LMIcon)barIcon, scaledSlot, fg, rtl);
    }
    NSRect labelRect = LMLogicalRect(face,
        NSMakeRect(startX + iconReserve, round(NSMidY(face) - size.height / 2.0), size.width, size.height), rtl);
    [fitted drawAtPoint:labelRect.origin withAttributes:attrs];
}
@end

@interface LoginWindow : NSWindow
@end
@implementation LoginWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    // Return must confirm an open account, session or keyboard menu first.
    if ([[self firstResponder] isKindOfClass:[LMChoiceMenu class]]) return NO;
    return [super performKeyEquivalent:event];
}
@end

@interface LoginView : NSView <NSTextFieldDelegate> {
    NSFileHandle *channel;
    NSMutableData *incoming;
    Phase phase;
    NSImage *wallpaper, *portrait;
    LMChoice *accounts, *session, *layout;
    NSArray *layouts;
    LMBarField *user, *visible;
    NSTextField *entry;
    GreeterSecureField *secret;
    LMBarButton *submit, *cancel;
    GreeterPowerButton *restart, *shutdown;
    LMLoadingIndicator *progressView;
    NSString *status, *prompt, *clockText, *pendingPower;
    NSTimeInterval deadline;
    CGFloat promptHeight, cardStartHeight;
    LMSpring cardSpring, bannerSpring, bannerAlpha, nudgeSpring;
    NSTimer *motionClock;
    BOOL caps, warning, checkingPower, shared, cardPresented;
    NSTask *powerTask;
    NSArray *indicators;
}
- (void)arrange;
- (void)reset:(NSString *)message;
- (void)cancel:(id)sender;
- (void)reply:(NSDictionary *)response;
- (void)readReply;
@end

@implementation LoginView
- (BOOL)isFlipped { return YES; }
- (CGFloat)targetCardHeight {
    return phase == Choose ? 396.0 : 292.0 + MAX(24.0, promptHeight);
}
- (NSRect)cardForHeight:(CGFloat)height {
    NSRect bounds = [self bounds];
    CGFloat top = MAX((CGFloat)LMSizePanel + 12.0, floor(NSMidY(bounds) - height / 2.0));
    return NSMakeRect(floor(NSMidX(bounds)) - 216.0, top, 432.0, height);
}
- (NSRect)targetCard {
    return [self cardForHeight:[self targetCardHeight]];
}
- (NSRect)layoutCard {
    CGFloat target = [self targetCardHeight];
    if (!cardPresented || !cardSpring.end) return [self cardForHeight:target];
    CGFloat lo = MIN(cardStartHeight, target), hi = MAX(cardStartHeight, target);
    return [self cardForHeight:MIN(hi, MAX(lo, round(cardSpring.value)))];
}
- (NSRect)card {
    CGFloat target = [self targetCardHeight];
    CGFloat height = cardPresented ? MAX(260.0, round(cardSpring.value)) : target;
    return [self cardForHeight:height];
}
- (NSString *)activeLayoutCode {
    NSInteger idx = [layout indexOfSelectedItem];
    NSString *raw = (idx >= 0 && idx < (NSInteger)[layouts count]) ? [layouts objectAtIndex:idx] : @"us";
    NSRange comma = [raw rangeOfString:@","];
    if (comma.location != NSNotFound && comma.location > 0) raw = [raw substringToIndex:comma.location];
    return [[raw length] ? raw : @"us" uppercaseString];
}
- (void)configureSubmitTitle:(NSString *)title {
    [submit configure:title label:title selected:NO palette:greeterCardPalette()];
}
- (void)stopMotion {
    [motionClock invalidate];
    motionClock = nil;
}
- (void)stepMotion:(NSTimer *)timer {
    NSTimeInterval now = LMMotionNow();
    if (LMReducedMotion()) {
        CGFloat target = [self targetCardHeight];
        LMSpringTargetSpatial(&cardSpring, target, now, LMSpringSpatialDefault, 0.25, YES);
        LMSpringTargetSpatial(&bannerSpring, 0.0, now, LMSpringSpatialDefault, 0.002, YES);
        LMSpringTargetSpec(&bannerAlpha, [status length] ? 1.0 : 0.0, now, LMSpringEffectsFast, YES);
        nudgeSpring = (LMSpring){0};
        [self stopMotion];
        [self arrange];
        [self setNeedsDisplay:YES];
        return;
    }
    BOOL cardMoving = LMSpringAdvance(&cardSpring, now);
    BOOL bannerMoving = LMSpringAdvance(&bannerSpring, now);
    BOOL alphaMoving = LMSpringAdvance(&bannerAlpha, now);
    BOOL nudgeMoving = LMSpringAdvance(&nudgeSpring, now);
    [self arrange];
    [self setNeedsDisplay:YES];
    if (!cardMoving && !bannerMoving && !alphaMoving && !nudgeMoving) [self stopMotion];
}
- (void)startMotionIfNeeded {
    if (LMReducedMotion()) { [self stopMotion]; return; }
    if (!(cardSpring.end || bannerSpring.end || bannerAlpha.end || nudgeSpring.end)) return;
    if (motionClock) return;
    motionClock = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60.0
                                                   target:self
                                                 selector:@selector(stepMotion:)
                                                 userInfo:nil
                                                  repeats:YES];
    [[NSRunLoop currentRunLoop] addTimer:motionClock forMode:NSEventTrackingRunLoopMode];
    [[NSRunLoop currentRunLoop] addTimer:motionClock forMode:NSModalPanelRunLoopMode];
}
- (void)syncCardHeight:(BOOL)animated {
    CGFloat target = [self targetCardHeight];
    BOOL instant = !cardPresented || !animated || LMReducedMotion();
    cardStartHeight = cardPresented ? round(cardSpring.value) : target;
    cardPresented = YES;
    LMSpringTargetSpatial(&cardSpring, target, LMMotionNow(), LMSpringSpatialDefault, 0.25, instant);
    [self startMotionIfNeeded];
}
- (void)syncProgress {
    BOOL active = (phase != Choose && phase != Prompt);
    if (active) {
        NSString *label = phase == Creating ? @"Preparing sign-in…" :
            phase == Starting ? @"Opening your desktop…" :
            phase == Cancelling ? @"Returning to sign-in…" : @"Checking your details…";
        [progressView setLabel:label];
        [progressView setWorking:YES];
        [progressView setActive:YES];
    } else {
        [progressView setWorking:NO];
        [progressView setActive:NO];
    }
}
- (void)setStatusText:(NSString *)text isWarning:(BOOL)isWarn nudge:(BOOL)shouldNudge {
    BOOL same = (!text && !status) || (text && status && [text isEqualToString:status]);
    BOOL changed = !same || (warning != isWarn);
    NSString *copy = [text copy];
    [status release];
    status = copy;
    warning = isWarn;
    NSTimeInterval now = LMMotionNow();
    BOOL reduced = LMReducedMotion();
    if ([status length]) {
        if (changed) {
            bannerSpring.value = reduced ? 0.0 : 1.0;
            bannerSpring.velocity = 0.0;
            LMSpringTargetSpatial(&bannerSpring, 0.0, now, LMSpringSpatialDefault, 0.002, reduced);
            bannerAlpha.value = reduced ? 1.0 : 0.0;
            bannerAlpha.velocity = 0.0;
            LMSpringTargetSpec(&bannerAlpha, 1.0, now, LMSpringEffectsFast, reduced);
        }
        if (isWarn && shouldNudge) {
            LMSpringImpulse(&nudgeSpring, -240.0, now, reduced);
        }
        [self startMotionIfNeeded];
    } else {
        bannerSpring = (LMSpring){0};
        bannerAlpha = (LMSpring){0};
        nudgeSpring = (LMSpring){0};
    }
    [self setNeedsDisplay:YES];
}
- (void)message:(NSString *)text { [self setStatusText:text isWarning:NO nudge:NO]; }
- (void)warn:(NSString *)text { [self setStatusText:text isWarning:YES nudge:YES]; }

- (void)drawTopBar:(CGFloat)w {
    NSRect bar = NSMakeRect(0, 0, w, LMSizePanel);
    [[NSColor colorWithCalibratedRed:15 / 255.0 green:25 / 255.0 blue:52 / 255.0 alpha:0.72] setFill];
    NSRectFillUsingOperation(bar, NSCompositeSourceOver);
    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.14] setFill];
    NSRectFillUsingOperation(NSMakeRect(0, LMSizePanel - 1.0, w, 1.0), NSCompositeSourceOver);

    NSColor *white = [NSColor colorWithCalibratedWhite:1.0 alpha:0.96];
    drawGreeterStar(24.0, 18.0, 7.5, white);
    NSDictionary *brandAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(15, YES), NSFontAttributeName, white, NSForegroundColorAttributeName, nil];
    NSSize brandSize = [@"LumenStep" sizeWithAttributes:brandAttrs];
    [@"LumenStep" drawAtPoint:NSMakePoint(39.0, round((LMSizePanel - brandSize.height) / 2.0))
               withAttributes:brandAttrs];

    CGFloat rightEdge = w - 20.0;
    NSString *clock = clockText ?: @"";
    NSDictionary *clockAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(13, YES), NSFontAttributeName,
        [NSColor colorWithCalibratedWhite:1.0 alpha:0.95], NSForegroundColorAttributeName, nil];
    NSSize clockSize = [clock sizeWithAttributes:clockAttrs];
    CGFloat clockX = rightEdge - ceil(clockSize.width);
    [clock drawAtPoint:NSMakePoint(clockX, round((LMSizePanel - clockSize.height) / 2.0))
        withAttributes:clockAttrs];
    rightEdge = clockX - 12.0;

    if (caps) {
        NSColor *amberInk = LMRawColor(0xffd89b);
        NSDictionary *capsAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(12, YES), NSFontAttributeName, amberInk, NSForegroundColorAttributeName, nil];
        NSString *capsLabel = @"Caps Lock";
        NSSize capsSize = [capsLabel sizeWithAttributes:capsAttrs];
        CGFloat pillW = ceil(capsSize.width) + 31.0;
        NSRect pill = NSMakeRect(rightEdge - pillW, 7.0, pillW, 22.0);
        NSBezierPath *pillPath = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:7.0 yRadius:7.0];
        [[NSColor colorWithCalibratedRed:245 / 255.0 green:165 / 255.0 blue:36 / 255.0 alpha:0.24] setFill];
        [pillPath fill];
        NSBezierPath *pillBorder = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(pill, 0.5, 0.5)
                                                                   xRadius:6.5
                                                                   yRadius:6.5];
        [[NSColor colorWithCalibratedRed:255 / 255.0 green:198 / 255.0 blue:109 / 255.0 alpha:0.50] setStroke];
        [pillBorder setLineWidth:1.0];
        [pillBorder stroke];
        drawCapsGlyph(NSMakeRect(NSMinX(pill) + 8.0, NSMinY(pill) + 5.0, 11.0, 12.0), amberInk);
        [capsLabel drawAtPoint:NSMakePoint(NSMinX(pill) + 22.0, round(NSMidY(pill) - capsSize.height / 2.0))
                withAttributes:capsAttrs];
        rightEdge = NSMinX(pill) - 8.0;
    }

    NSString *code = [self activeLayoutCode];
    NSColor *pillInk = [NSColor colorWithCalibratedWhite:1.0 alpha:0.94];
    NSDictionary *kbdAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(12, YES), NSFontAttributeName, pillInk, NSForegroundColorAttributeName, nil];
    NSSize codeSize = [code sizeWithAttributes:kbdAttrs];
    CGFloat kbdW = ceil(codeSize.width) + 33.0;
    if (rightEdge - kbdW > 160.0) {
        NSRect kbdPill = NSMakeRect(rightEdge - kbdW, 7.0, kbdW, 22.0);
        NSBezierPath *kbdPath = [NSBezierPath bezierPathWithRoundedRect:kbdPill xRadius:7.0 yRadius:7.0];
        [[NSColor colorWithCalibratedWhite:1.0 alpha:0.13] setFill];
        [kbdPath fill];
        NSBezierPath *kbdBorder = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(kbdPill, 0.5, 0.5)
                                                                  xRadius:6.5
                                                                  yRadius:6.5];
        [[NSColor colorWithCalibratedWhite:1.0 alpha:0.22] setStroke];
        [kbdBorder setLineWidth:1.0];
        [kbdBorder stroke];
        drawKeyboardGlyph(NSMakeRect(NSMinX(kbdPill) + 8.0, NSMinY(kbdPill) + 6.5, 13.0, 9.0), pillInk);
        [code drawAtPoint:NSMakePoint(NSMinX(kbdPill) + 25.0, round(NSMidY(kbdPill) - codeSize.height / 2.0))
           withAttributes:kbdAttrs];
    }
}

- (void)drawRect:(NSRect)dirty {
    NSRect bounds = [self bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    CGFloat scale = MAX(w / 1920.0, h / 1200.0);
    NSRect target = NSMakeRect((w - 1920.0 * scale) / 2.0, (h - 1200.0 * scale) / 2.0,
                               1920.0 * scale, 1200.0 * scale);
    [LMRawColor(0x152b60) setFill];
    NSRectFill(bounds);
    [wallpaper drawInRect:target
                 fromRect:NSZeroRect
                operation:NSCompositeSourceOver
                 fraction:1.0
           respectFlipped:YES
                    hints:nil];

    [self drawTopBar:w];

    NSRect card = NSOffsetRect([self card], LMReducedMotion() ? 0.0 : round(nudgeSpring.value * 0.45), 0.0);
    CGFloat x = NSMinX(card) + 28.0, y = NSMinY(card);

    for (int i = 1; i <= 10; i++) {
        [[LMRawColor(0x091530) colorWithAlphaComponent:0.026] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(NSInsetRect(card, -i, -i), 0.0, i + 2.0)
                                         xRadius:24.0 + i
                                         yRadius:24.0 + i] fill];
    }

    NSBezierPath *cardPath = [NSBezierPath bezierPathWithRoundedRect:card xRadius:24.0 yRadius:24.0];
    [LMRawColor(0xf7f9ff) setFill];
    [cardPath fill];

    // Subtle inner top highlight + crisp 1px outer card border.
    [NSGraphicsContext saveGraphicsState];
    [cardPath addClip];
    NSBezierPath *innerTop = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(card, 1.5, 1.5)
                                                             xRadius:22.5
                                                             yRadius:22.5];
    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.90] setStroke];
    [innerTop setLineWidth:1.0];
    [innerTop stroke];
    [NSGraphicsContext restoreGraphicsState];

    NSBezierPath *cardBorder = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(card, 0.5, 0.5)
                                                               xRadius:23.5
                                                               yRadius:23.5];
    [LMRawColor(0xd4dff2) setStroke];
    [cardBorder setLineWidth:1.0];
    [cardBorder stroke];

    // 56×56 squircle avatar well (rx = 18) with tonal fill or clipped portrait + 1px inner border.
    NSRect avatar = NSMakeRect(x, y + 22.0, 56.0, 56.0);
    NSBezierPath *avatarPath = [NSBezierPath bezierPathWithRoundedRect:avatar xRadius:18.0 yRadius:18.0];
    [LMRawColor(0xdceaff) setFill];
    [avatarPath fill];

    NSString *name = [user stringValue];
    NSString *initial = [name length]
        ? [[name substringWithRange:[name rangeOfComposedCharacterSequenceAtIndex:0]] uppercaseString]
        : @"L";
    NSDictionary *monogram = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(23, YES), NSFontAttributeName,
        LMRawColor(0x175db7), NSForegroundColorAttributeName, nil];
    initial = LMFit(initial, 42.0, monogram);
    NSSize monoSize = [initial sizeWithAttributes:monogram];
    [initial drawAtPoint:NSMakePoint(round(NSMidX(avatar) - monoSize.width / 2.0),
                                     round(NSMidY(avatar) - monoSize.height / 2.0))
          withAttributes:monogram];

    if (portrait && [accounts indexOfSelectedItem] > 0) {
        [NSGraphicsContext saveGraphicsState];
        [avatarPath addClip];
        [portrait drawInRect:avatar
                    fromRect:NSZeroRect
                   operation:NSCompositeSourceOver
                    fraction:1.0
              respectFlipped:YES
                       hints:nil];
        [NSGraphicsContext restoreGraphicsState];
        NSBezierPath *photoRim = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(avatar, 0.5, 0.5)
                                                                 xRadius:17.5
                                                                 yRadius:17.5];
        [[LMRawColor(0x142340) colorWithAlphaComponent:0.16] setStroke];
        [photoRim setLineWidth:1.0];
        [photoRim stroke];
    } else {
        NSBezierPath *avatarRim = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(avatar, 0.5, 0.5)
                                                                  xRadius:17.5
                                                                  yRadius:17.5];
        [LMRawColor(0xb9d3fb) setStroke];
        [avatarRim setLineWidth:1.0];
        [avatarRim stroke];
    }

    NSString *heading = (phase == Choose || ![name length]) ? @"Sign in" : name;
    NSString *subhead = phase == Choose ? @"Choose an account or type your username." : [session titleOfSelectedItem];
    LMDrawLabel(heading, NSMakeRect(x + 70.0, y + 24.0, 306.0, 28.0), LMFont(22, YES), LMRawColor(0x142340));
    LMDrawLabel(subhead, NSMakeRect(x + 70.0, y + 53.0, 306.0, 18.0), LMFont(13, NO), LMRawColor(0x536581));

    if (phase == Choose) {
        LMDrawLabel(@"Account", NSMakeRect(x, y + 103.0, 96.0, 20.0), LMFont(14, YES), LMRawColor(0x293b59));
        LMDrawLabel(@"Username", NSMakeRect(x, y + 150.0, 96.0, 20.0), LMFont(14, YES), LMRawColor(0x293b59));
        LMDrawLabel(@"Session", NSMakeRect(x, y + 197.0, 96.0, 20.0), LMFont(14, YES), LMRawColor(0x293b59));
        LMDrawLabel(@"Keyboard", NSMakeRect(x, y + 244.0, 96.0, 20.0), LMFont(14, YES), LMRawColor(0x293b59));
    } else if (phase == Prompt) {
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(15, YES), NSFontAttributeName,
            LMRawColor(0x293b59), NSForegroundColorAttributeName, nil];
        [prompt drawInRect:NSMakeRect(x, y + 92.0, 376.0, promptHeight) withAttributes:attrs];
        NSString *keyboard = [@"Keyboard · " stringByAppendingString:[layout titleOfSelectedItem] ?: @"System"];
        CGFloat kbdMax = caps ? 248.0 : 376.0;
        LMDrawLabel(keyboard, NSMakeRect(x, y + 148.0 + promptHeight, kbdMax, 18.0),
                    LMFont(13, NO), LMRawColor(0x536581));
        if (caps) {
            NSRect capsBadge = NSMakeRect(x + 258.0, y + 145.0 + promptHeight, 118.0, 22.0);
            NSBezierPath *cp = [NSBezierPath bezierPathWithRoundedRect:capsBadge xRadius:7.0 yRadius:7.0];
            [LMRawColor(0xfff3df) setFill];
            [cp fill];
            NSBezierPath *cb = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(capsBadge, 0.5, 0.5)
                                                               xRadius:6.5
                                                               yRadius:6.5];
            [LMRawColor(0xf0c98d) setStroke];
            [cb setLineWidth:1.0];
            [cb stroke];
            NSDictionary *ca = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(12, YES), NSFontAttributeName,
                LMRawColor(0x904900), NSForegroundColorAttributeName, nil];
            NSString *ct = @"Caps Lock is on";
            NSSize cs = [ct sizeWithAttributes:ca];
            [ct drawAtPoint:NSMakePoint(round(NSMidX(capsBadge) - cs.width / 2.0),
                                        round(NSMidY(capsBadge) - cs.height / 2.0))
             withAttributes:ca];
        }
    } else {
        NSString *progress = phase == Creating ? @"Preparing sign-in…" :
            phase == Starting ? @"Opening your desktop…" :
            phase == Cancelling ? @"Returning to sign-in…" : @"Checking your details…";
        LMDrawLabel(progress, NSMakeRect(x + LMSizeLoadingContainer + LMSpace3, y + 129.0,
                                         376.0 - LMSizeLoadingContainer - LMSpace3, 22.0),
                    LMFont(16, YES), LMRawColor(0x293b59));
    }

    if ([status length]) {
        CGFloat alpha = LMReducedMotion() ? 1.0 : MIN(1.0, MAX(0.0, bannerAlpha.value));
        if (alpha > 0.001) {
            CGFloat slideY = LMReducedMotion() ? 0.0 : round(LMSpace2 * bannerSpring.value);
            CGFloat nudgeX = LMReducedMotion() ? 0.0 : round(nudgeSpring.value);
            CGFloat top = NSMaxY(card) - 116.0 + slideY;
            NSRect bannerRect = NSMakeRect(NSMinX([self card]) + 28.0 + nudgeX, top, 376.0, 40.0);
            NSBezierPath *bannerPath = [NSBezierPath bezierPathWithRoundedRect:bannerRect
                                                                       xRadius:LMRadiusControl
                                                                       yRadius:LMRadiusControl];
            [[LMRawColor(warning ? 0xffe8eb : 0xe4edff) colorWithAlphaComponent:alpha] setFill];
            [bannerPath fill];
            NSBezierPath *bannerBorder = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(bannerRect, 0.5, 0.5)
                                                                         xRadius:LMRadiusControl - 0.5
                                                                         yRadius:LMRadiusControl - 0.5];
            [[LMRawColor(warning ? 0xf1b5be : 0xc3d7fb) colorWithAlphaComponent:alpha] setStroke];
            [bannerBorder setLineWidth:LMStrokeRule];
            [bannerBorder stroke];

            NSColor *fg = [LMRawColor(warning ? 0x8d2139 : 0x224d84) colorWithAlphaComponent:alpha];
            LMDrawIcon(LMIconInfo, NSMakeRect(NSMinX(bannerRect) + 10.0, top + 12.0, 16.0, 16.0),
                       fg, LMViewIsRTL(self));
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(12.5, NO), NSFontAttributeName, fg, NSForegroundColorAttributeName, nil];
            BOOL single = [status sizeWithAttributes:attrs].width <= 334.0 &&
                [status rangeOfString:@"\n"].location == NSNotFound;
            [status drawInRect:NSMakeRect(NSMinX(bannerRect) + 32.0, top + (single ? 11.0 : 3.0), 334.0, 35.0)
                withAttributes:attrs];
        }
    } else if (phase == Prompt) {
        LMDrawLabel(@"Enter to continue   ·   Esc to go back",
                    NSMakeRect(x, y + 186.0 + promptHeight, 376.0, 18.0),
                    LMFont(13, NO), LMRawColor(0x536581));
    }
}

- (id)place:(NSControl *)control rect:(NSRect)rect action:(SEL)action {
    [control setFrame:rect];
    [control setFont:LMFont(15, NO)];
    if (action) { [control setTarget:self]; [control setAction:action]; }
    [self addSubview:control];
    return [control autorelease];
}

- (void)styleInputField:(NSTextField *)field font:(NSFont *)font tip:(NSString *)tip {
    [field setBezeled:YES];
    [field setDrawsBackground:YES];
    [field setBackgroundColor:LMRawColor(0xffffff)];
    [field setTextColor:LMRawColor(LMPaletteLightInk)];
    [field setFont:font];
    [field setToolTip:tip];
    [[field cell] setScrollable:YES];
    LMSyncTextFieldEditor(field);
}

- (void)arrange {
    NSRect card = [self layoutCard];
    NSRect visual = [self card];
    NSRect target = [self targetCard];
    CGFloat x = NSMinX(card) + 28.0, y = NSMinY(card), bottom = NSMaxY(card) - 68.0;
    [accounts setFrame:NSMakeRect(x + 104.0, y + 94.0, 272.0, 37.0)];
    [user setFrame:NSMakeRect(x + 104.0, y + 141.0, 272.0, 37.0)];
    [session setFrame:NSMakeRect(x + 104.0, y + 188.0, 272.0, 37.0)];
    [layout setFrame:NSMakeRect(x + 104.0, y + 235.0, 272.0, 37.0)];
    [secret setFrame:NSMakeRect(x, y + 99.0 + promptHeight, 376.0, 40.0)];
    [visible setFrame:[secret frame]];

    NSRect submitFace = NSMakeRect(x + (phase == Choose ? 0.0 : 134.0), bottom,
                                   phase == Choose ? 376.0 : 242.0, 44.0);
    NSRect cancelFace = NSMakeRect(x, bottom, 122.0, 44.0);
    [submit setFrame:NSInsetRect(submitFace, -LMStrokeFocus, -LMStrokeFocus)];
    [cancel setFrame:NSInsetRect(cancelFace, -LMStrokeFocus, -LMStrokeFocus)];
    [progressView setFrame:NSMakeRect(NSMinX(visual) + 28.0, NSMinY(visual) + 122.0,
                                      LMSizeLoadingContainer, LMSizeLoadingContainer)];

    CGFloat powerY = MAX(NSMaxY(target) + 12.0,
                         MIN(NSHeight([self bounds]) - 46.0, NSMaxY(target) + 18.0));
    CGFloat centerX = NSMidX(target);
    NSRect restartFace = NSMakeRect(round(centerX - 134.0 - 6.0), powerY, 134.0, 34.0);
    NSRect shutdownFace = NSMakeRect(round(centerX + 6.0), powerY, 134.0, 34.0);
    [restart setFrame:NSInsetRect(restartFace, -LMStrokeFocus, -LMStrokeFocus)];
    [shutdown setFrame:NSInsetRect(shutdownFace, -LMStrokeFocus, -LMStrokeFocus)];
}

- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [self syncCardHeight:NO];
    [self arrange];
    [self setNeedsDisplay:YES];
}

- (void)selectAccount:(id)sender {
    if ([session indexOfSelectedItem] == 2) [session selectItemAtIndex:0];
    [user setStringValue:[accounts indexOfSelectedItem] ? [accounts titleOfSelectedItem] : @""];
    [portrait release]; portrait = nil;
    // Only consult the system cache for an account from the local chooser.
    // Never interpret typed usernames as paths or load arbitrary home files.
    if ([accounts indexOfSelectedItem] > 0) {
        NSString *path = [@"/var/lib/AccountsService/icons"
            stringByAppendingPathComponent:[accounts titleOfSelectedItem]];
        NSData *data = [NSData dataWithContentsOfFile:path];
        const unsigned char pngHeader[] = {137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82,0,0,1,0,0,0,1,0};
        // Lumen writes square 256px PNG files. Use initials for other formats.
        if ([data length] >= sizeof(pngHeader) && [data length] <= 1048576 &&
            !memcmp([data bytes], pngHeader, sizeof(pngHeader)))
            portrait = [[NSImage alloc] initWithData:data];
    }
    [[self window] makeFirstResponder:user];
    pendingPower = nil; [self message:nil];
}

- (void)controlTextDidBeginEditing:(NSNotification *)note {
    if ([[note object] isKindOfClass:[NSTextField class]]) {
        LMSyncTextFieldEditor([note object]);
        [[note object] setNeedsDisplay:YES];
    }
}

- (void)controlTextDidEndEditing:(NSNotification *)note {
    if ([[note object] isKindOfClass:[NSTextField class]])
        [[note object] setNeedsDisplay:YES];
}

- (void)controlTextDidChange:(NSNotification *)note {
    if ([note object] == user) {
        if ([session indexOfSelectedItem] == 2) [session selectItemAtIndex:0];
        [accounts selectItemAtIndex:0];
        pendingPower = nil; [self message:nil];
    }
    if (phase == Prompt) deadline = [NSDate timeIntervalSinceReferenceDate] + 90.0;
}

- (void)changeLayout:(id)sender {
    pendingPower = nil;
    NSInteger i = [layout indexOfSelectedItem];
    if (i < 0 || i >= (NSInteger)[layouts count]) return;
    NSString *path = [NSString stringWithFormat:@"%s/environment", getenv("LUMEN_GREETER_DIR")];
    NSString *data = [NSString stringWithFormat:@"XKB_DEFAULT_LAYOUT=%@\nXKB_DEFAULT_VARIANT=%s\n",
        [layouts objectAtIndex:i], i == 0 ? (getenv("LUMEN_SYSTEM_VARIANT") ?: "") : ""];
    int pid = atoi(getenv("LABWC_PID") ?: "0");
    if (pid <= 1 || ![data writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]
        || kill(pid, SIGHUP)) [self warn:@"Unable to change the keyboard layout."];
    else [self message:@"Keyboard changed for sign-in only."];
    [self setNeedsDisplay:YES];
}

- (void)enableForm:(BOOL)enabled {
    for (NSControl *control in [NSArray arrayWithObjects:accounts, user, session, layout, submit, restart, shutdown, nil])
        [control setEnabled:enabled];
}

- (void)power:(id)sender {
    if (phase != Choose || powerTask) return;
    NSString *action = sender == restart ? @"Reboot" : @"PowerOff";
    checkingPower = ![action isEqual:pendingPower] || deadline <= [NSDate timeIntervalSinceReferenceDate];
    pendingPower = action;
    deadline = 0;
    [self enableForm:NO];
    [self message:checkingPower ? @"Checking active sessions…" : @"Waiting for approval…"];
    @try {
        powerTask = [[NSTask launchedTaskWithLaunchPath:@"/usr/bin/python3"
            arguments:[NSArray arrayWithObjects:@"-IB", @"/usr/lib/lumenstep/greeter/power.py",
                action, checkingPower ? @"check" : (shared ? @"shared" : @"alone"), nil]] retain];
    } @catch (NSException *exception) {
        pendingPower = nil;
        [self enableForm:YES];
        [self warn:@"Unable to contact the system. Sign in and try again."];
    }
}

- (void)finishPower {
    int result = [powerTask terminationStatus];
    [powerTask release]; powerTask = nil;
    [self enableForm:YES];
    BOOL reboot = [pendingPower isEqual:@"Reboot"];
    if (result == 10 || (checkingPower && result == 0)) {
        shared = result == 10;
        deadline = [NSDate timeIntervalSinceReferenceDate] + 12.0;
        if (shared) [self warn:reboot ?
            @"Other users are signed in. Restart anyway?\nUnsaved work may be lost." :
            @"Other users are signed in. Shut down anyway?\nUnsaved work may be lost."];
        else [self message:reboot ? @"Click Restart again to confirm." : @"Click Shut Down again to confirm."];
    } else {
        pendingPower = nil;
        if (result) [self warn:@"Request denied, blocked or canceled. Sign in to check permissions and active sessions."];
        else [self message:reboot ? @"Restarting…" : @"Shutting down…"];
    }
}

static NSString *formattedGreeterClock(void) {
    static const char *const days[] = {"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"};
    static const char *const months[] = {"Jan", "Feb", "Mar", "Apr", "May", "Jun",
                                         "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"};
    time_t nowSec = time(NULL);
    struct tm local = {0};
    if (!localtime_r(&nowSec, &local)) return @"";
    int wday = (local.tm_wday >= 0 && local.tm_wday < 7) ? local.tm_wday : 0;
    int mon = (local.tm_mon >= 0 && local.tm_mon < 12) ? local.tm_mon : 0;
    return [NSString stringWithFormat:@"%s %s %d  ·  %02d:%02d",
            days[wday], months[mon], local.tm_mday, local.tm_hour, local.tm_min];
}

- (void)tick:(NSTimer *)timer {
    if (powerTask && ![powerTask isRunning]) [self finishPower];
    if (phase != Choose && phase != Prompt) [self readReply];
    NSString *now = formattedGreeterClock();
    BOOL locked = ([NSEvent modifierFlags] & NSAlphaShiftKeyMask) != 0;
    for (NSString *path in indicators) {
        if ([[NSString stringWithContentsOfFile:path encoding:NSASCIIStringEncoding error:NULL] intValue])
            locked = YES;
    }
    if (![clockText isEqual:now] || caps != locked) {
        caps = locked;
        [clockText release];
        clockText = [now copy];
        [self setNeedsDisplay:YES];
    }
    if (deadline && [NSDate timeIntervalSinceReferenceDate] > deadline) {
        if (phase == Prompt) [self cancel:nil];
        else if (phase != Choose) _exit(1);
        else if (pendingPower) { pendingPower = nil; [self message:nil]; }
    }
}

- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    channel = connectDaemon();
    if (!channel) _exit(1);
    incoming = [NSMutableData new];
    wallpaper = [[NSImage alloc] initWithContentsOfFile:[[NSBundle mainBundle] pathForResource:@"Dusk" ofType:@"png"]];

    accounts = [self place:[LMChoice new] rect:NSZeroRect action:@selector(selectAccount:)];
    [accounts addItemWithTitle:@"Other account"];
    // Local accounts only. Never read profile files from untrusted home directories.
    NSString *passwd = [NSString stringWithContentsOfFile:@"/etc/passwd" encoding:NSUTF8StringEncoding error:NULL];
    for (NSString *line in [passwd componentsSeparatedByString:@"\n"]) {
        NSArray *fields = [line componentsSeparatedByString:@":"];
        if ([fields count] != 7) continue;
        int uid = [[fields objectAtIndex:2] intValue];
        NSString *shell = [fields lastObject];
        if (uid >= 1000 && uid < 65534 && ![shell hasSuffix:@"nologin"] && ![shell hasSuffix:@"/false"])
            [accounts addItemWithTitle:[fields objectAtIndex:0]];
    }

    user = [self place:[GreeterBarField new] rect:NSZeroRect action:@selector(next:)];
    [user setDelegate:self];
    [[user cell] setPlaceholderString:@"Username"];
    [self styleInputField:user font:LMFont(15, NO) tip:@"Username"];

    session = [self place:[LMChoice new] rect:NSZeroRect action:NULL];
    [session addItemWithTitle:@"LumenStep"];
    [session addItemWithTitle:@"LumenStep (Preview)"];
    [session addItemWithTitle:@"Start fresh this time"];

    layout = [self place:[LMChoice new] rect:NSZeroRect action:@selector(changeLayout:)];
    NSString *system = [NSString stringWithUTF8String:getenv("XKB_DEFAULT_LAYOUT") ?: "us"];
    layouts = [[NSArray alloc] initWithObjects:system, @"us", @"gb", @"de", @"fr", @"es", @"it",
               @"pt", @"br", @"ca", @"se", @"ch", @"nl", @"pl", nil];
    [layout addItemWithTitle:[NSString stringWithFormat:@"System (%@)", system]];
    for (NSString *name in [@"English (US)|English (UK)|German|French|Spanish|Italian|Portuguese|Brazilian|Canadian|Swedish|Swiss|Dutch|Polish" componentsSeparatedByString:@"|"])
        [layout addItemWithTitle:name];

    secret = [self place:[GreeterSecureField new] rect:NSZeroRect action:@selector(next:)];
    visible = [self place:[GreeterBarField new] rect:NSZeroRect action:@selector(next:)];
    [self styleInputField:secret font:LMFont(18, NO) tip:@"Password"];
    [self styleInputField:visible font:LMFont(16, NO) tip:@"Verification response"];
    [secret setDelegate:self];
    [visible setDelegate:self];

    LMPalette cardPal = greeterCardPalette();
    submit = [self place:[LMBarButton new] rect:NSZeroRect action:@selector(next:)];
    [submit setPrimary:YES];
    [submit setFont:LMFont(15, YES)];
    [submit setKeyEquivalent:@"\r"];
    [submit configure:@"Continue" label:@"Continue" selected:NO palette:cardPal];

    cancel = [self place:[LMBarButton new] rect:NSZeroRect action:@selector(cancel:)];
    [cancel setOutlined:YES];
    [cancel setIcon:LMIconBack];
    [cancel setFont:LMFont(14, YES)];
    [cancel setKeyEquivalent:@"\033"];
    [cancel configure:@"Back" label:@"Back" selected:NO palette:cardPal];

    restart = [self place:[GreeterPowerButton new] rect:NSZeroRect action:@selector(power:)];
    [restart setIcon:LMIconRefresh];
    [restart setFont:LMFont(13.5, YES)];
    [restart configure:@"Restart" label:@"Restart" selected:NO palette:cardPal];

    shutdown = [self place:[GreeterPowerButton new] rect:NSZeroRect action:@selector(power:)];
    [shutdown setDrawsPowerGlyph:YES];
    [shutdown setFont:LMFont(13.5, YES)];
    [shutdown configure:@"Shut Down" label:@"Shut Down" selected:NO palette:cardPal];

    progressView = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, LMSizeLoadingContainer, LMSizeLoadingContainer)] autorelease];
    [progressView setContained:YES];
    [progressView setActive:NO];
    [self addSubview:progressView];

    [self reset:nil];
    NSMutableArray *leds = [NSMutableArray array];
    for (NSString *device in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:@"/sys/class/leds" error:NULL])
        if ([device hasSuffix:@"::capslock"])
            [leds addObject:[NSString stringWithFormat:@"/sys/class/leds/%@/brightness", device]];
    indicators = [leds copy];
    [self tick:nil];
    [NSTimer scheduledTimerWithTimeInterval:0.1 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    return self;
}

- (void)reset:(NSString *)message {
    if ([session indexOfSelectedItem] == 2) [session selectItemAtIndex:0];
    phase = Choose; entry = nil; deadline = 0; pendingPower = nil; promptHeight = 24.0;
    [prompt release]; prompt = nil;
    [secret setStringValue:@""]; [visible setStringValue:@""];
    [secret setHidden:YES]; [visible setHidden:YES]; [cancel setHidden:YES];
    for (NSControl *c in [NSArray arrayWithObjects:accounts, user, layout, session, restart, shutdown, nil])
        [c setHidden:NO];
    [submit setHidden:NO]; [submit setEnabled:YES];
    [self configureSubmitTitle:@"Continue"];
    [self syncProgress];
    [self syncCardHeight:YES];
    [self arrange];
    if ([message length]) {
        BOOL alreadyShown = warning && status && [message isEqualToString:status];
        [self setStatusText:message isWarning:YES nudge:!alreadyShown];
    } else [self message:nil];
    [[self window] makeFirstResponder:user];
}

- (void)focusUser { [[self window] makeFirstResponder:user]; }

- (void)request:(NSDictionary *)request phase:(Phase)next {
    phase = next; pendingPower = nil;
    deadline = [NSDate timeIntervalSinceReferenceDate] + 90.0;
    [submit setHidden:YES]; [cancel setHidden:YES];
    [self syncProgress];
    [self syncCardHeight:YES];
    [self arrange];
    [self setNeedsDisplay:YES];
    [submit setEnabled:NO]; [cancel setEnabled:NO];
    if (!sendRequest(channel, request)) _exit(1);
}

- (void)cancelOperation:(id)sender { [self cancel:sender]; }

- (void)cancel:(id)sender {
    if (phase != Prompt) return;
    if (sender && sender != cancel) [cancel acknowledgePress];
    [[self window] makeFirstResponder:nil];
    [entry setStringValue:@""]; [entry setHidden:YES];
    if (sender) [self message:nil]; else [self warn:@"Sign-in timed out. Please try again."];
    [self request:[NSDictionary dictionaryWithObject:@"cancel_session" forKey:@"type"] phase:Cancelling];
}

- (void)next:(id)sender {
    if (powerTask) return;
    if (sender != submit) [submit acknowledgePress];
    if (phase == Choose) {
        NSString *name = [user stringValue];
        if (![[name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length] ||
            [name length] > 256) {
            pendingPower = nil;
            [self warn:[name length] > 256 ? @"Username is too long." : @"Enter a username to continue."];
            [self focusUser]; return;
        }
        [[self window] makeFirstResponder:nil];
        for (NSControl *c in [NSArray arrayWithObjects:accounts, user, session, layout, restart, shutdown, nil])
            [c setHidden:YES];
        [self message:nil];
        [self request:[NSDictionary dictionaryWithObjectsAndKeys:@"create_session", @"type", name, @"username", nil]
                phase:Creating];
        [self arrange];
    } else if (phase == Prompt) {
        [[self window] makeFirstResponder:nil];
        [self message:nil];
        NSString *answer = [[entry stringValue] copy];
        [entry setStringValue:@""]; [entry setHidden:YES];
        [self request:[NSDictionary dictionaryWithObjectsAndKeys:@"post_auth_message_response", @"type",
                                                                 answer, @"response", nil]
                phase:Answering];
        [answer release];
    }
}

- (void)readReply {
    unsigned char bytes[4096];
    ssize_t n = recv([channel fileDescriptor], bytes, sizeof bytes, MSG_DONTWAIT);
    if (n < 0 && (errno == EAGAIN || errno == EINTR)) return;
    if (n <= 0) _exit(1);
    [incoming appendBytes:bytes length:n];
    id response = decodeReply(incoming);
    if (!response) return;
    if (response == [NSNull null]) _exit(1);
    [incoming setLength:0]; [self reply:response];
}

- (void)reply:(NSDictionary *)response {
    NSString *type = [response objectForKey:@"type"];
    if (phase == Cancelling) {
        // A failed PAM worker may already have removed the session.
        if (![type isEqual:@"success"] && ![type isEqual:@"error"]) _exit(1);
        [self reset:status]; return;
    }
    if ([type isEqual:@"error"]) {
        [self warn:phase == Starting ? @"Couldn’t open the desktop. Try signing in again." :
            @"Sign-in failed. Check your username and keyboard layout, then try again."];
        [self request:[NSDictionary dictionaryWithObject:@"cancel_session" forKey:@"type"] phase:Cancelling];
        return;
    }
    if ([type isEqual:@"success"]) {
        if (phase == Starting) _exit(0);
        if (phase != Creating && phase != Answering) _exit(1);
        NSArray *cmd = [session indexOfSelectedItem] == 1 ?
            [NSArray arrayWithObjects:@"/usr/bin/lumenstep-session", @"--preview", nil] :
            [session indexOfSelectedItem] == 2 ?
            [NSArray arrayWithObjects:@"/usr/bin/lumenstep-session", @"--start-fresh", nil] :
            [NSArray arrayWithObject:@"/usr/bin/lumenstep-session"];
        NSArray *env = [NSArray arrayWithObjects:@"XDG_SESSION_TYPE=wayland", @"XDG_CURRENT_DESKTOP=LumenStep", nil];
        [self request:[NSDictionary dictionaryWithObjectsAndKeys:@"start_session", @"type", cmd, @"cmd", env, @"env", nil]
                phase:Starting];
        return;
    }
    if (![type isEqual:@"auth_message"] || (phase != Creating && phase != Answering)) _exit(1);
    NSString *kind = [response objectForKey:@"auth_message_type"];
    NSString *text = [response objectForKey:@"auth_message"];
    if (![text isKindOfClass:[NSString class]]) _exit(1);
    if ([kind isEqual:@"info"] || [kind isEqual:@"error"]) {
        if ([kind isEqual:@"error"]) [self warn:text]; else [self message:text];
        [self request:[NSDictionary dictionaryWithObject:@"post_auth_message_response" forKey:@"type"] phase:Answering];
        return;
    }
    if (![kind isEqual:@"secret"] && ![kind isEqual:@"visible"]) _exit(1);
    phase = Prompt;
    [prompt release];
    prompt = [[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] copy];
    if (![prompt length]) {
        [prompt release];
        prompt = [kind isEqual:@"secret"] ? @"Password" : @"Response";
    }
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(15, YES) forKey:NSFontAttributeName];
    NSRect measured = [prompt boundingRectWithSize:NSMakeSize(376, 140)
                                           options:NSStringDrawingUsesLineFragmentOrigin
                                        attributes:attrs];
    promptHeight = MIN(140.0, MAX(24.0, ceil(measured.size.height) + 3.0));
    [self syncProgress];
    [self syncCardHeight:YES];
    [self arrange];
    entry = [kind isEqual:@"secret"] ? (NSTextField *)secret : (NSTextField *)visible;
    [entry setStringValue:@""]; [entry setHidden:NO];
    [submit setHidden:NO]; [self configureSubmitTitle:@"Sign in"]; [submit setEnabled:YES];
    [cancel setHidden:NO]; [cancel setEnabled:YES];
    [[self window] makeFirstResponder:entry];
    LMSyncTextFieldEditor(entry);
    [self setNeedsDisplay:YES];
    [[self window] display];
}
@end

@interface Greeter : NSObject
@end
@implementation Greeter
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSRect frame = [[NSScreen mainScreen] frame];
    LoginWindow *win = [[LoginWindow alloc] initWithContentRect:frame
                                                      styleMask:NSBorderlessWindowMask
                                                        backing:NSBackingStoreBuffered
                                                          defer:NO];
    [win setTitle:@"LumenStep"];
    LoginView *view = [[LoginView alloc] initWithFrame:frame];
    [win setContentView:view];
    [win makeKeyAndOrderFront:nil];
    [view focusUser];
}
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    [NSApp setDelegate:[Greeter new]];
    [NSApp run];
    [pool drain];
    return 0;
}
