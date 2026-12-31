// SPDX-License-Identifier: GPL-2.0-or-later
#import "../../kit/LumenChoice.h"
#import "../../kit/LumenBar.inc"
#import "../../kit/LumenProgress.inc"
#import "GreetIPC.h"
#import "../SignInKeys.h"
#import "../../kit/LumenTouchText.h"
#include <signal.h>

// Prompts leave room for the Caps Lock badge beside their last line.
static const CGFloat PromptWidth = 250.0;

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

// The list of local accounts, opened from the trailing end of the username field.
@interface GreeterAccounts : LMChoice
@end
@implementation GreeterAccounts
- (NSRect)choiceRect { return [self convertRect:[[self superview] bounds] fromView:[self superview]]; }
- (NSView *)choiceFocus { return [self superview]; }
- (BOOL)acceptsFirstResponder { return NO; }
- (BOOL)isOpaque { return NO; }
- (NSString *)accessibilityLabel { return @"Accounts on this computer"; }
- (void)resetCursorRects { [self addCursorRect:[self bounds] cursor:[NSCursor arrowCursor]]; }
- (void)drawRect:(NSRect)dirty {
    CGFloat side = 16.0;
    LMDrawIcon(LMIconChevronDown, NSMakeRect(round(NSMidX([self bounds]) - side / 2.0),
                                             round(NSMidY([self bounds]) - side / 2.0), side, side),
               LMRawColor([self isEnabled] ? 0x536581 : 0x9aa7bd), NO);
}
@end

@interface GreeterUserCell : NSTextFieldCell
@end
@implementation GreeterUserCell
- (NSRect)drawingRectForBounds:(NSRect)bounds {
    NSRect text = [super drawingRectForBounds:bounds];
    text.size.width = MAX(0.0, NSWidth(text) - LMSizeTarget);
    return text;
}
@end

// Type any username, or press Down or the arrow to pick a local account.
@interface GreeterUserField : GreeterBarField
@end
@implementation GreeterUserField
+ (Class)cellClass { return [GreeterUserCell class]; }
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

// A status pill in the top bar that opens a menu. Focus returns to the form.
@interface GreeterPill : LMChoice {
@public
    NSString *caption;
    NSControl *form;
    BOOL keyboard, marked;
}
- (CGFloat)fittedWidth;
@end

@implementation GreeterPill
- (void)dealloc { [caption release]; [super dealloc]; }
- (NSDictionary *)attributes {
    return [NSDictionary dictionaryWithObjectsAndKeys:LMFont(12, YES), NSFontAttributeName,
        marked ? LMRawColor(0xffd89b) : [NSColor colorWithCalibratedWhite:1.0 alpha:0.94],
        NSForegroundColorAttributeName, nil];
}
- (CGFloat)fittedWidth {
    return ceil([caption sizeWithAttributes:[self attributes]].width) + (keyboard ? 46.0 : 29.0);
}
- (void)setCaption:(NSString *)text marked:(BOOL)flag {
    [caption autorelease];
    caption = [text copy];
    marked = flag;
    [self setNeedsDisplay:YES];
}
// Hang a readable list from the pill, aligned to its trailing edge.
- (NSRect)choiceRect {
    NSRect box = [self bounds];
    return NSMakeRect(NSMaxX(box) - 208.0, NSMinY(box), 208.0, NSHeight(box));
}
- (NSView *)choiceFocus { return form ?: self; }
- (BOOL)isOpaque { return NO; }
- (NSString *)accessibilityLabel { return [self toolTip]; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return [super becomeFirstResponder]; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return [super resignFirstResponder]; }
- (void)drawRect:(NSRect)dirty {
    // The control is as tall as the panel. The pill inside it is 22 units.
    NSRect box = [self bounds], pill = NSMakeRect(0.0, round(NSMidY(box)) - 11.0, NSWidth(box), 22.0);
    BOOL open = [self accessibilityExpanded];
    BOOL focus = [[self window] isKeyWindow] && [[self window] firstResponder] == self;
    [[NSColor colorWithCalibratedWhite:1.0 alpha:open ? 0.26 : 0.13] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:7.0 yRadius:7.0] fill];
    CGFloat stroke = focus ? (CGFloat)LMStrokeFocus : 1.0;
    NSBezierPath *border = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(pill, stroke / 2.0, stroke / 2.0)
                                                           xRadius:7.0 - stroke / 2.0
                                                           yRadius:7.0 - stroke / 2.0];
    [border setLineWidth:stroke];
    [(focus ? LMRawColor(0x9ec5ff) : [NSColor colorWithCalibratedWhite:1.0 alpha:0.22]) setStroke];
    [border stroke];

    NSDictionary *attrs = [self attributes];
    NSColor *ink = [attrs objectForKey:NSForegroundColorAttributeName];
    NSSize size = [caption sizeWithAttributes:attrs];
    if (keyboard) drawKeyboardGlyph(NSMakeRect(8.0, NSMinY(pill) + 6.5, 13.0, 9.0), ink);
    [caption drawAtPoint:NSMakePoint(keyboard ? 25.0 : 8.0, round(NSMidY(pill) - size.height / 2.0))
          withAttributes:attrs];
    LMDrawIcon(LMIconChevronDown, NSMakeRect(NSMaxX(pill) - 18.0, NSMinY(pill) + 5.0, 12.0, 12.0), ink, NO);
}
@end

@interface GreeterKey : LMBarButton { BOOL pressed; int finger, original; }
@end
@implementation GreeterKey
- (BOOL)lumenAcceptsMultiTouch { return YES; }
- (void)lumenTouchDown:(int)slot point:(NSPoint)p time:(NSTimeInterval)when {
    if (pressed || ![self isEnabled]) return;
    pressed = YES;
    finger = slot;
    original = [self tag];
}
- (void)lumenTouchMoved:(int)slot point:(NSPoint)p time:(NSTimeInterval)when {
    if (finger == slot && !NSPointInRect(p, [self bounds])) pressed = NO;
}
- (void)lumenTouchUp:(int)slot point:(NSPoint)p time:(NSTimeInterval)when {
    if (!pressed || slot != finger) return;
    pressed = NO;
    if (original == [self tag] && NSPointInRect(p, [self bounds]) && ![self isHiddenOrHasHiddenAncestor])
        [self performClick:nil];
}
- (void)lumenTouchCancelled { pressed = NO; }
- (BOOL)acceptsFirstResponder { return NO; }
@end

@interface GreeterKeys : NSView
@end
@implementation GreeterKeys
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    [LMRawColor(0xf7f9ff) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:[self bounds] xRadius:LMRadiusFloatingBar yRadius:LMRadiusFloatingBar] fill];
}
@end

@interface LoginView : NSView <NSTextFieldDelegate> {
    NSFileHandle *channel;
    NSMutableData *incoming;
    Phase phase;
    NSImage *wallpaper, *portrait;
    GreeterAccounts *accounts;
    GreeterPill *session, *layout;
    NSArray *layouts;
    LMBarField *user, *visible;
    NSTextField *entry;
    GreeterSecureField *secret;
    LMBarButton *submit, *cancel, *keyboard, *keyButtons[SignInCapacity];
    GreeterKeys *keyPanel;
    struct sign_in_keys keys;
    GreeterPowerButton *restart, *shutdown;
    LMLoadingIndicator *progressView;
    NSString *status, *prompt, *clockText, *pendingPower;
    NSTimeInterval deadline, confirmBy;
    CGFloat promptHeight, cardStartHeight;
    LMSpring cardSpring, bannerSpring, bannerAlpha, nudgeSpring;
    NSTimer *motionClock;
    BOOL caps, warning, checkingPower, shared, cardPresented, waiting;
    // `direct` skips the username of the only account. `opening` marks the first
    // question of that sign-in, which appears before anyone has touched the form.
    // `mustWait` is a sign-in the system refused to start until a wait is over.
    BOOL direct, opening, mustWait;
    NSTask *powerTask;
    NSArray *indicators;
}
- (void)arrange;
- (void)reset:(NSString *)message;
- (void)cancel:(id)sender;
- (void)reply:(NSDictionary *)response;
- (void)readReply;
- (void)focusEntry;
- (void)connectKeyLoop;
- (void)extendPrompt;
- (void)begin;
- (void)next:(id)sender;
@end

@implementation LoginView
- (BOOL)isFlipped { return YES; }
- (CGFloat)targetCardHeight {
    return 264.0 + promptHeight;
}
#include "Keyboard.inc"
- (NSRect)cardForHeight:(CGFloat)height {
    NSRect bounds = [self bounds];
    CGFloat top = MAX((CGFloat)LMSizePanel + 12.0, floor(NSMidY(bounds) - height / 2.0));
    if (keys.open) {
        CGFloat room = NSMinY([self keyboardFrame]) - LMSizePanel;
        top = LMSizePanel + MAX(0, floor((room - height - 56) / 2));
    }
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
- (BOOL)previewing { return [session indexOfSelectedItem] == 1; }
// Keep both pills in place while Caps Lock comes and goes on their leading side.
- (void)arrangePills {
    [session setCaption:[self previewing] ? @"Preview" : @"Session" marked:[self previewing]];
    [layout setCaption:[self activeLayoutCode] marked:NO];
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(13, YES) forKey:NSFontAttributeName];
    CGFloat right = NSWidth([self bounds]) - 32.0 - ceil([clockText ?: @"" sizeWithAttributes:attrs].width);
    CGFloat width = [layout fittedWidth];
    [layout setFrame:NSMakeRect(right - width, 0.0, width, LMSizePanel - 1.0)];
    right -= width + 8.0;
    width = [session fittedWidth];
    [session setFrame:NSMakeRect(right - width, 0.0, width, LMSizePanel - 1.0)];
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
    // The first question usually arrives at once. Say so only when it does not.
    waiting = phase != Choose && phase != Prompt &&
        (phase != Creating || [NSDate timeIntervalSinceReferenceDate] > deadline - 90.0 + LMTimeActivityDelay / 1000.0);
    if (waiting) {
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
    rightEdge = NSMinX([session frame]) - 8.0;

    if (caps && rightEdge > 260.0) {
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

    if (portrait) {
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
    NSString *subhead = [self previewing] ? @"Preview with temporary sample data" :
        phase == Choose ? @"Type your username or pick an account." : nil;
    LMDrawLabel(heading, NSMakeRect(x + 70.0, y + (subhead ? 24.0 : 36.0), 254.0, 28.0),
                LMFont(22, YES), LMRawColor(0x142340));
    if (subhead) LMDrawLabel(subhead, NSMakeRect(x + 70.0, y + 53.0, 254.0, 18.0),
                             LMFont(13, NO), LMRawColor(0x536581));

    if (phase == Choose || phase == Prompt) {
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(15, YES), NSFontAttributeName,
            LMRawColor(0x293b59), NSForegroundColorAttributeName, nil];
        [(phase == Choose ? @"Username" : prompt) drawInRect:NSMakeRect(x, y + 92.0, PromptWidth, promptHeight)
                                              withAttributes:attrs];
        if (caps) {
            NSRect capsBadge = NSMakeRect(x + 258.0, y + 70.0 + promptHeight, 118.0, 22.0);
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
    } else if (waiting) {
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
    [self arrangePills];
    [keyboard setFrame:NSMakeRect(x + 376 - LMSizeTouchTarget, y + 28, LMSizeTouchTarget, LMSizeTouchTarget)];
    [self arrangeKeyboard];
    [secret setFrame:NSMakeRect(x, y + 99.0 + promptHeight, 376.0, 40.0)];
    [visible setFrame:[secret frame]];
    [user setFrame:[secret frame]];
    [accounts setFrame:NSMakeRect(376.0 - LMSizeTarget - 4.0, 0.0, LMSizeTarget, 40.0)];

    NSRect submitFace = NSMakeRect(x + (phase == Choose ? 0.0 : 134.0), bottom,
                                   phase == Choose ? 376.0 : 242.0, 44.0);
    NSRect cancelFace = NSMakeRect(x, bottom, 122.0, 44.0);
    [submit setFrame:NSInsetRect(submitFace, -LMStrokeFocus, -LMStrokeFocus)];
    [cancel setFrame:NSInsetRect(cancelFace, -LMStrokeFocus, -LMStrokeFocus)];
    [progressView setFrame:NSMakeRect(NSMinX(visual) + 28.0, NSMinY(visual) + 122.0,
                                      LMSizeLoadingContainer, LMSizeLoadingContainer)];

    CGFloat powerY = MAX(NSMaxY(target) + 12.0,
                         MIN(NSHeight([self bounds]) - 46.0, NSMaxY(target) + 18.0));
    BOOL tight = keys.open && powerY + 36 > NSMinY([self keyboardFrame]);

    CGFloat centerX = NSMidX(target);
    NSRect restartFace = NSMakeRect(round(centerX - 134.0 - 6.0), powerY, 134.0, 34.0);
    NSRect shutdownFace = NSMakeRect(round(centerX + 6.0), powerY, 134.0, 34.0);
    if (tight && NSMinX(target) >= 134 + 2 * LMSpace3) {
        restartFace.origin = NSMakePoint(NSMinX(target) - 134 - LMSpace3, NSMidY(target) - 17);
        shutdownFace.origin = NSMakePoint(NSMaxX(target) + LMSpace3, NSMidY(target) - 17);
        tight = NO;
    }
    [restart setHidden:tight];
    [shutdown setHidden:tight];
    [restart setFrame:NSInsetRect(restartFace, -LMStrokeFocus, -LMStrokeFocus)];
    [shutdown setFrame:NSInsetRect(shutdownFace, -LMStrokeFocus, -LMStrokeFocus)];
}

- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [self syncCardHeight:NO];
    [self arrange];
    [self setNeedsDisplay:YES];
}

// Only consult the system cache for an account from the local list.
// Never interpret typed usernames as paths or load arbitrary home files.
- (void)matchAccount {
    [accounts selectItemAtIndex:[accounts indexOfItemWithTitle:[user stringValue]]];
    [portrait release]; portrait = nil;
    if ([accounts indexOfSelectedItem] >= 0) {
        NSString *path = [@"/var/lib/AccountsService/icons"
            stringByAppendingPathComponent:[accounts titleOfSelectedItem]];
        NSData *data = [NSData dataWithContentsOfFile:path];
        const unsigned char pngHeader[] = {137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82,0,0,1,0,0,0,1,0};
        // Lumen writes square 256px PNG files. Use initials for other formats.
        if ([data length] >= sizeof(pngHeader) && [data length] <= 1048576 &&
            !memcmp([data bytes], pngHeader, sizeof(pngHeader)))
            portrait = [[NSImage alloc] initWithData:data];
    }
    pendingPower = nil; [self message:nil];
}

- (void)selectAccount:(id)sender {
    [user setStringValue:[accounts titleOfSelectedItem]];
    [self matchAccount];
    [self focusEntry];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
    if (control != user || !sel_isEqual(command, @selector(moveDown:)) || [accounts isHidden]) return NO;
    [accounts mouseDown:nil];
    return YES;
}

- (void)changeSession:(id)sender {
    pendingPower = nil; [self message:nil];
    [self arrange];
    [self setNeedsDisplay:YES];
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
    if ([note object] == user) [self matchAccount];
    else if (pendingPower) { pendingPower = nil; [self message:nil]; }
    [self extendPrompt];
}

// Clear an abandoned answer after 90 seconds. The password that greets the only
// account may stay up for hours, so it counts down only while it holds text.
- (void)extendPrompt {
    if (phase == Prompt)
        deadline = opening && ![[entry stringValue] length] ? 0 : [NSDate timeIntervalSinceReferenceDate] + 90.0;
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
        || kill(pid, SIGHUP)) [self warn:@"Couldn’t change the keyboard layout."];
    else [self message:@"Keyboard changed for sign-in only."];
    [self extendPrompt];
    [self arrange];
    [self setNeedsDisplay:YES];
}

- (void)enableForm:(BOOL)enabled {
    for (int i = 0; i < SignInCapacity; i++) [keyButtons[i] setEnabled:enabled];
    for (NSControl *control in [NSArray arrayWithObjects:accounts, user, secret, visible, session, layout,
                                cancel, submit, restart, shutdown, keyboard, nil])
        [control setEnabled:enabled];
}

- (void)power:(id)sender {
    if ((phase != Choose && phase != Prompt) || powerTask) return;
    NSString *action = sender == restart ? @"Reboot" : @"PowerOff";
    checkingPower = ![action isEqual:pendingPower] || confirmBy <= [NSDate timeIntervalSinceReferenceDate];
    pendingPower = action;
    confirmBy = 0;
    [self enableForm:NO];
    [self message:checkingPower ? @"Checking who is signed in…" : @"Waiting for approval…"];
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
    [self extendPrompt];
    // A click takes the keyboard from the field. Give it back, unless Tab chose the button.
    NSResponder *holder = [[self window] firstResponder];
    if (holder != restart && holder != shutdown) [self focusEntry];
    BOOL reboot = [pendingPower isEqual:@"Reboot"];
    if (result == 10 || (checkingPower && result == 0)) {
        shared = result == 10;
        confirmBy = [NSDate timeIntervalSinceReferenceDate] + LMTimePowerConfirm / 1000.0;
        if (shared) [self warn:reboot ?
            @"Other users are signed in. Restart anyway?\nUnsaved work may be lost." :
            @"Other users are signed in. Shut down anyway?\nUnsaved work may be lost."];
        else [self message:reboot ? @"Click Restart again to confirm." : @"Click Shut Down again to confirm."];
    } else {
        pendingPower = nil;
        if (result) [self warn:reboot ? @"The computer didn’t restart. Sign in and try from there." :
                                        @"The computer didn’t shut down. Sign in and try from there."];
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
    // The start script resolves this from the system locale, as the desktop panel does.
    BOOL twelve = !strcmp(getenv("LUMEN_CLOCK_FORMAT") ?: "", "12h");
    NSString *clock = twelve ?
        [NSString stringWithFormat:@"%d:%02d %s", local.tm_hour % 12 ?: 12, local.tm_min, local.tm_hour < 12 ? "AM" : "PM"] :
        [NSString stringWithFormat:@"%02d:%02d", local.tm_hour, local.tm_min];
    return [NSString stringWithFormat:@"%s %s %d  ·  %@", days[wday], months[mon], local.tm_mday, clock];
}

- (void)tick:(NSTimer *)timer {
    if (powerTask && ![powerTask isRunning]) [self finishPower];
    if (phase != Choose && phase != Prompt) [self readReply];
    if (phase == Creating && !waiting) {
        [self syncProgress];
        if (waiting) [self setNeedsDisplay:YES];
    }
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
        [self arrangePills];
        [self setNeedsDisplay:YES];
    }
    NSTimeInterval instant = [NSDate timeIntervalSinceReferenceDate];
    if (confirmBy && instant > confirmBy) {
        confirmBy = 0;
        if (pendingPower) { pendingPower = nil; [self message:nil]; }
    }
    if (deadline && !powerTask && instant > deadline) {
        if (phase == Prompt) [self cancel:nil]; else _exit(1);
    }
}

- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    channel = connectDaemon();
    if (!channel) _exit(1);
    incoming = [NSMutableData new];
    wallpaper = [[NSImage alloc] initWithContentsOfFile:[[NSBundle mainBundle] pathForResource:@"Dusk" ofType:@"png"]];

    user = [self place:[GreeterUserField new] rect:NSZeroRect action:@selector(next:)];
    [user setDelegate:self];
    [[user cell] setPlaceholderString:@"Username"];
    [self styleInputField:user font:LMFont(16, NO) tip:@"Username"];

    accounts = [[GreeterAccounts new] autorelease];
    [accounts setTarget:self];
    [accounts setAction:@selector(selectAccount:)];
    [user addSubview:accounts];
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

    [accounts setHidden:![accounts numberOfItems]];

    session = [self place:[GreeterPill new] rect:NSZeroRect action:@selector(changeSession:)];
    [session setToolTip:@"Session"];
    [session addItemWithTitle:@"LumenStep"];
    [session addItemWithTitle:@"LumenStep (Preview)"];

    layout = [self place:[GreeterPill new] rect:NSZeroRect action:@selector(changeLayout:)];
    layout->keyboard = YES;
    [layout setToolTip:@"Keyboard layout"];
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

    keyboard = [self place:[LMBarButton new] rect:NSZeroRect action:@selector(typeKey:)];
    [keyboard setIcon:LMIconKeyboard];
    [keyboard setOutlined:YES];
    keyPanel = [[[GreeterKeys alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:keyPanel];
    for (int i = 0; i < SignInCapacity; i++) {
        GreeterKey *button = [[[GreeterKey alloc] initWithFrame:NSZeroRect] autorelease];
        [button setTarget:self];
        [button setAction:@selector(typeKey:)];
        [button setOutlined:YES];
        [keyPanel addSubview:button];
        keyButtons[i] = button;
    }

    // With one local account there is nothing to choose: go straight to its password.
    direct = [accounts numberOfItems] == 1;
    if (direct) [user setStringValue:[[accounts itemAtIndex:0] title]];
    [self matchAccount];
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

// After too many wrong passwords the system answers the next try with this
// sentence in place of a question (protection/notice, sent by PAM). It is the
// reason, so it stays up in place of advice about usernames and keyboards.
- (BOOL)tellsToWait:(NSString *)text {
    NSString *notice = [NSString stringWithContentsOfFile:@"/usr/lib/lumenstep/protection/notice"
                                                 encoding:NSUTF8StringEncoding error:NULL];
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    notice = [notice stringByTrimmingCharactersInSet:space];
    return [notice length] && [[text stringByTrimmingCharactersInSet:space] isEqualToString:notice];
}

- (void)reset:(NSString *)message {
    BOOL waited = mustWait;
    if (waited) keys.open = false;
    phase = Choose; entry = nil; deadline = 0; opening = NO; mustWait = NO; pendingPower = nil; promptHeight = 24.0;
    [prompt release]; prompt = nil;
    [secret setStringValue:@""]; [visible setStringValue:@""];
    [secret setHidden:YES]; [visible setHidden:YES]; [cancel setHidden:YES];
    [user setHidden:NO];
    [self enableForm:YES];
    [submit setHidden:NO];
    [self configureSubmitTitle:@"Continue"];
    [self syncProgress];
    [self syncCardHeight:YES];
    [self arrange];
    if ([message length]) {
        BOOL alreadyShown = warning && status && [message isEqualToString:status];
        [self setStatusText:message isWarning:YES nudge:!alreadyShown];
    } else [self message:nil];
    if (direct) [self begin]; else [self focusEntry];
    // Someone told to wait has usually just typed a password, and may type it
    // again. Continue takes the keyboard, so those keys land in no field.
    if (waited) [[self window] makeFirstResponder:submit];
}

// GNUstep creates a spatial loop when the window first appears. Retain
// the layout and session menus immediately before the active field.
- (void)connectKeyLoop {
    NSView *ring[] = {user, secret, visible, cancel, submit, restart, shutdown, keyboard, session, layout};
    for (int i = 0; i < 10; i++) [ring[i] setNextKeyView:ring[(i + 1) % 10]];
}

// The field that takes typing now. The pills hand the keyboard back to it.
- (void)focusEntry {
    session->form = layout->form = entry ?: user;
    if (phase == Choose || phase == Prompt) [[self window] makeFirstResponder:entry ?: user];
}

- (void)request:(NSDictionary *)request phase:(Phase)next {
    keys.symbols = keys.shift = false;
    phase = next; pendingPower = nil;
    [self enableForm:NO];
    deadline = [NSDate timeIntervalSinceReferenceDate] + 90.0;
    [submit setHidden:YES]; [cancel setHidden:YES];
    [self syncProgress];
    [self syncCardHeight:YES];
    [self arrange];
    [self setNeedsDisplay:YES];
    if (!sendRequest(channel, request)) _exit(1);
}

- (void)begin {
    [[self window] makeFirstResponder:nil];
    [user setHidden:YES];
    [self request:[NSDictionary dictionaryWithObjectsAndKeys:@"create_session", @"type", [user stringValue], @"username", nil]
            phase:Creating];
}

- (void)cancelOperation:(id)sender { [self cancel:sender]; }

- (void)cancel:(id)sender {
    if (phase != Prompt || powerTask) return;
    if (sender && sender != cancel) [cancel acknowledgePress];
    // The prompt can expire while a menu is open.
    LMChoiceMenu *menu = (LMChoiceMenu *)[[self window] firstResponder];
    if ([menu isKindOfClass:[LMChoiceMenu class]]) [menu finish:NO];
    [[self window] makeFirstResponder:nil];
    [entry setStringValue:@""]; [entry setHidden:YES];
    // Back leaves the opening password for the username. A later step or an
    // expired one starts that sign-in again.
    if (sender && opening) direct = NO;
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
            [self focusEntry]; return;
        }
        [self message:nil];
        [self begin];
    } else if (phase == Prompt) {
        // A stray Return at the password should not count as a failed attempt.
        if (entry == secret && ![[entry stringValue] length] && [[prompt lowercaseString] hasPrefix:@"password"]) {
            pendingPower = nil;
            [self warn:@"Enter your password to continue."];
            [self focusEntry]; return;
        }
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
    NSString *kind = [response objectForKey:@"auth_message_type"];
    NSString *text = [response objectForKey:@"auth_message"];
    BOOL said = [type isEqual:@"auth_message"] && [text isKindOfClass:[NSString class]];
    if (said && [kind isEqual:@"info"] && [self tellsToWait:text]) {
        mustWait = YES;
        [self warn:[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]];
    }
    opening = direct && phase == Creating;
    if (opening && !(said && ([kind isEqual:@"secret"] || [kind isEqual:@"visible"]))) {
        // Nobody has asked to sign in yet. An account without a password, a
        // fingerprint reader or a refusal waits for Continue at the username.
        direct = NO;
        [self request:[NSDictionary dictionaryWithObject:@"cancel_session" forKey:@"type"] phase:Cancelling];
        return;
    }
    if ([type isEqual:@"error"]) {
        if (!mustWait)
            [self warn:phase == Starting ? @"Couldn’t open the desktop. Try signing in again." :
                direct ? @"Sign-in failed. Check your keyboard layout." :
                @"Sign-in failed. Check your username and keyboard layout, then try again."];
        [self request:[NSDictionary dictionaryWithObject:@"cancel_session" forKey:@"type"] phase:Cancelling];
        return;
    }
    if ([type isEqual:@"success"]) {
        if (phase == Starting) _exit(0);
        if (phase != Creating && phase != Answering) _exit(1);
        // The session, behind the reader of the profile: a line there that sh
        // cannot read must not end the sign-in (login/greeter/session).
        NSString *reader = @"/usr/lib/lumenstep/greeter/session";
        NSArray *cmd = [session indexOfSelectedItem] == 1 ?
            [NSArray arrayWithObjects:reader, @"/usr/bin/lumenstep-session", @"--preview", nil] :
            [NSArray arrayWithObjects:reader, @"/usr/bin/lumenstep-session", nil];
        NSArray *env = [NSArray arrayWithObjects:@"XDG_SESSION_TYPE=wayland", @"XDG_CURRENT_DESKTOP=LumenStep", nil];
        [self request:[NSDictionary dictionaryWithObjectsAndKeys:@"start_session", @"type", cmd, @"cmd", env, @"env", nil]
                phase:Starting];
        return;
    }
    if (!said || (phase != Creating && phase != Answering)) _exit(1);
    if ([kind isEqual:@"info"] || [kind isEqual:@"error"]) {
        // The sentence about waiting is already up, and it stays.
        if (!mustWait) {
            if ([kind isEqual:@"error"]) [self warn:text]; else [self message:text];
        }
        [self request:[NSDictionary dictionaryWithObject:@"post_auth_message_response" forKey:@"type"] phase:Answering];
        return;
    }
    if (![kind isEqual:@"secret"] && ![kind isEqual:@"visible"]) _exit(1);
    phase = Prompt;
    entry = [kind isEqual:@"secret"] ? (NSTextField *)secret : (NSTextField *)visible;
    [prompt release];
    prompt = [[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] copy];
    if (![prompt length]) {
        [prompt release];
        prompt = [kind isEqual:@"secret"] ? @"Password" : @"Response";
    }
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(15, YES) forKey:NSFontAttributeName];
    NSRect measured = [prompt boundingRectWithSize:NSMakeSize(PromptWidth, 140)
                                           options:NSStringDrawingUsesLineFragmentOrigin
                                        attributes:attrs];
    promptHeight = MIN(140.0, MAX(24.0, ceil(measured.size.height) + 3.0));
    [self syncProgress];
    [self syncCardHeight:YES];
    [self arrange];
    [entry setStringValue:@""]; [entry setHidden:NO];
    [submit setHidden:NO]; [self configureSubmitTitle:@"Sign in"];
    [cancel setHidden:NO];
    [self enableForm:YES];
    [self extendPrompt];
    [self focusEntry];
    LMSyncTextFieldEditor(entry);
    [self setNeedsDisplay:YES];
    [[self window] display];
}
@end

@interface LoginWindow : NSWindow { BOOL openingKeys; }
@end
@implementation LoginWindow
// A first finger tap on a field also opens the keys. Keep pointer clicks
// and the shared text-selection gestures on an open form unchanged.
- (NSInteger)lumenTouchTextBegin:(NSPoint)p count:(NSInteger)count {
    openingKeys = [(LoginView *)[self contentView] wantsKeyboardAt:p];
    if (openingKeys) return 2;
    return [super lumenTouchTextBegin:p count:count];
}
- (void)lumenTouchTextEnd:(NSPoint)p cancel:(BOOL)cancelled {
    if (!openingKeys) { [super lumenTouchTextEnd:p cancel:cancelled]; return; }
    openingKeys = NO;
    LoginView *form = [self contentView];
    if (!cancelled && [form wantsKeyboardAt:p]) [form openKeyboard];
}
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    // Return must confirm an open account, session or keyboard menu first.
    if ([[self firstResponder] isKindOfClass:[LMChoiceMenu class]]) return NO;
    return [super performKeyEquivalent:event];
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
    [view connectKeyLoop];
    [view focusEntry];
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
