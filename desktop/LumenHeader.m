// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenKit.h"
#import "../kit/LumenMotion.h"
#import <GNUstepGUI/GSDisplayServer.h>
#import <GNUstepGUI/GSTheme.h>
#include "app-icons.h"
#include <X11/Xlib.h>
#include <X11/Xatom.h>

@interface GSTheme (LMHeaderDocumentMenu)
- (void)lumenOpenDocumentMenu:(NSMenu *)menu from:(NSView *)source;
@end

@interface GSDisplayServer (LumenHeaders)
- (void)moveToplevel:(int)win;
- (void)toggleMaximizeToplevel:(int)win;
- (void)showWindowMenu:(int)win atPoint:(NSPoint)point;
@end

// Keep the app's own controls above this drag surface. Custom-drawn controls
// can also reserve hit regions without knowing how the window is moved.
@interface NSView (LMHeaderHitTesting)
- (BOOL)ownsHeaderPoint:(NSPoint)point;
@end

static NSInteger keyboardWindow = -1;
static BOOL activeHeader(NSWindow *window) {
    return [window isKeyWindow] && (keyboardWindow < 0 || keyboardWindow == [window windowNumber]);
}

enum { AppMenu, Minimize, Maximize, Close, ButtonCount };

// Static text for assistive clients. Pointer gestures belong to the header.
@interface LMHeaderCaption : NSTextField
@end
@implementation LMHeaderCaption
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (BOOL)acceptsFirstResponder { return NO; }
- (NSString *)accessibilityLabel { return [self toolTip]; }
@end

@interface LMHeaderButton : NSButton {
    NSTrackingRectTag tracking;
    BOOL hover, armed, spaceDown, menuOpen;
    LMControlMotion motion;
    LMSpring menuPulse;
}
- (void)lumenMenuSetOpen:(BOOL)flag;
- (void)pulseChip;
@end

@interface LumenHeader : NSView {
    LMHeaderButton *buttons[ButtonCount];
    LMHeaderCaption *caption;
    NSString *name, *title;
    LMSpring focus;
    NSTimeInterval requested;
    BOOL initialized;
    NSMenu *commands;
@public
    CGFloat legacyMenuX;
    BOOL rtl;
    const char *iconPath;
@private
    BOOL moving, maximized, modified, separateStrip;
}

- (void)layoutButtons;
- (void)activate:(LMHeaderButton *)button;
- (void)showMenu:(NSEvent *)event;
- (NSRect)target:(LMHeaderButton *)button;
@end

static NSDictionary *titleStyle(NSColor *ink) {
    return [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeActionSize, YES),
        NSFontAttributeName, ink, NSForegroundColorAttributeName, nil];
}

// Keep whole composed characters on both sides of the ellipsis. Reserve the
// extension first, then expand the stem around the middle.
static NSString *fitTitle(NSString *text, CGFloat width, NSDictionary *style) {
    if ([text sizeWithAttributes:style].width <= width) return text;
    NSString *suffix = [text pathExtension];
    if (suffix.length) suffix = [@"." stringByAppendingString:suffix];
    NSString *result = [@"…" stringByAppendingString:suffix];
    if ([result sizeWithAttributes:style].width > width) {
        result = @"…";
        suffix = @"";
    }
    NSUInteger left = 0, right = text.length - suffix.length;
    while (left < right) {
        if (left <= text.length - right)
            left = NSMaxRange([text rangeOfComposedCharacterSequenceAtIndex:left]);
        else
            right = [text rangeOfComposedCharacterSequenceAtIndex:right - 1].location;
        NSString *trial = [NSString stringWithFormat:@"%@…%@", [text substringToIndex:left],
                            [text substringFromIndex:right]];
        if ([trial sizeWithAttributes:style].width > width) break;
        result = trial;
    }
    return [result sizeWithAttributes:style].width <= width ? result : @"";
}

static void lmPathMoveTo(void *ctx, double x, double y) {
    [(NSBezierPath *)ctx moveToPoint:NSMakePoint(x, y)];
}
static void lmPathLineTo(void *ctx, double x, double y) {
    [(NSBezierPath *)ctx lineToPoint:NSMakePoint(x, y)];
}
static void lmPathCurveTo(void *ctx, double x1, double y1, double x2, double y2, double x3, double y3) {
    [(NSBezierPath *)ctx curveToPoint:NSMakePoint(x3, y3)
                        controlPoint1:NSMakePoint(x1, y1)
                        controlPoint2:NSMakePoint(x2, y2)];
}
static void lmPathClose(void *ctx) {
    [(NSBezierPath *)ctx closePath];
}

static void glyph(NSInteger kind, double restoreProgress, NSPoint center) {
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path setLineWidth:LMStrokeIcon];
    [path setLineCapStyle:NSRoundLineCapStyle];
    [path setLineJoinStyle:NSRoundLineJoinStyle];
    CGFloat x = center.x - LMSizeIcon/2, y = center.y - LMSizeIcon/2;
    if (kind == Minimize) {
        [path moveToPoint:NSMakePoint(x+5, y+7)];
        [path lineToPoint:NSMakePoint(x+10, y+12)];
        [path lineToPoint:NSMakePoint(x+15, y+7)];
        [path moveToPoint:NSMakePoint(x+4, y+16)];
        [path lineToPoint:NSMakePoint(x+16, y+16)];
    } else if (kind == Maximize) {
        CGFloat t = (CGFloat)MAX(-0.2, MIN(1.2, restoreProgress));
        CGFloat c1 = 4.0 + 5.0 * t;
        CGFloat c2 = 16.0 - 5.0 * t;
        [path moveToPoint:NSMakePoint(x+4, y+9)];
        [path lineToPoint:NSMakePoint(x+c1, y+c1)];
        [path lineToPoint:NSMakePoint(x+9, y+4)];
        [path moveToPoint:NSMakePoint(x+11, y+16)];
        [path lineToPoint:NSMakePoint(x+c2, y+c2)];
        [path lineToPoint:NSMakePoint(x+16, y+11)];
    } else {
        [path moveToPoint:NSMakePoint(x+5, y+5)];
        [path lineToPoint:NSMakePoint(x+15, y+15)];
        [path moveToPoint:NSMakePoint(x+15, y+5)];
        [path lineToPoint:NSMakePoint(x+5, y+15)];
    }
    [path stroke];
}

static NSBezierPath *LMHeaderRoundedPath(NSRect r, CGFloat tl, CGFloat tr, CGFloat br, CGFloat bl) {
    CGFloat x0 = NSMinX(r), x1 = NSMaxX(r), y0 = NSMinY(r), y1 = NSMaxY(r);
    CGFloat cap = MIN(NSWidth(r), NSHeight(r)) * 0.5;
    tl = MAX(0, MIN(cap, tl));
    tr = MAX(0, MIN(cap, tr));
    br = MAX(0, MIN(cap, br));
    bl = MAX(0, MIN(cap, bl));
    const CGFloat k = 0.55228475;
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint(x0 + tl, y0)];
    [path lineToPoint:NSMakePoint(x1 - tr, y0)];
    if (tr > 0) [path curveToPoint:NSMakePoint(x1, y0 + tr)
        controlPoint1:NSMakePoint(x1 - tr + tr * k, y0)
        controlPoint2:NSMakePoint(x1, y0 + tr - tr * k)];
    [path lineToPoint:NSMakePoint(x1, y1 - br)];
    if (br > 0) [path curveToPoint:NSMakePoint(x1 - br, y1)
        controlPoint1:NSMakePoint(x1, y1 - br + br * k)
        controlPoint2:NSMakePoint(x1 - br + br * k, y1)];
    [path lineToPoint:NSMakePoint(x0 + bl, y1)];
    if (bl > 0) [path curveToPoint:NSMakePoint(x0, y1 - bl)
        controlPoint1:NSMakePoint(x0 + bl - bl * k, y1)
        controlPoint2:NSMakePoint(x0, y1 - bl + bl * k)];
    [path lineToPoint:NSMakePoint(x0, y0 + tl)];
    if (tl > 0) [path curveToPoint:NSMakePoint(x0 + tl, y0)
        controlPoint1:NSMakePoint(x0, y0 + tl - tl * k)
        controlPoint2:NSMakePoint(x0 + tl - tl * k, y0)];
    [path closePath];
    return path;
}

@implementation LMHeaderButton
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
// Leave the initial key view to the application, especially when Return
// submits an edit. Once visible the header participates in keyboard focus.
- (BOOL)acceptsFirstResponder { return [self isEnabled]; }
- (BOOL)canBecomeKeyView { return [[NSApp currentEvent] type] == NSKeyDown && [super canBecomeKeyView]; }
- (NSString *)accessibilityLabel { return [self toolTip]; }
- (void)lumenMenuSetOpen:(BOOL)flag {
    if (menuOpen == flag) return;
    menuOpen = flag;
    if (!flag) hover = NO;
    [self setNeedsDisplay:YES];
}
- (void)pulseChip {
    if (LMReducedMotion()) return;
    menuPulse.value = 1.0;
    menuPulse.velocity = 0.0;
    LMSpringTargetSpec(&menuPulse, 0.0, LMMotionNow(), LMSpringSpatialFast, NO);
    [self setNeedsDisplay:YES];
}
- (void)cancelPress {
    armed = spaceDown = hover = NO;
    [self setNeedsDisplay:YES];
}
- (BOOL)becomeFirstResponder {
    [[self superview] setNeedsDisplay:YES];
    return YES;
}
- (BOOL)resignFirstResponder {
    spaceDown = NO;
    [[self superview] setNeedsDisplay:YES];
    return YES;
}
- (void)setFrame:(NSRect)frame {
    if (tracking && NSEqualRects(frame, [self frame])) return;
    if (tracking) [self removeTrackingRect:tracking];
    [super setFrame:frame];
    hover = NO;
    tracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)mouseEntered:(NSEvent *)event { hover = YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)event { hover = NO; [self setNeedsDisplay:YES]; }
- (BOOL)inside:(NSEvent *)event {
    LumenHeader *bar = (LumenHeader *)[self superview];
    return NSMouseInRect([bar convertPoint:event.locationInWindow fromView:nil], [bar target:self], YES);
}
- (void)mouseDown:(NSEvent *)event {
    armed = [self isEnabled] && [self inside:event];
    [self setNeedsDisplay:YES];
}
- (void)mouseDragged:(NSEvent *)event {
    if (armed && ![self inside:event]) {
        armed = NO;
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseUp:(NSEvent *)event {
    BOOL fire = armed && [self inside:event];
    armed = NO;
    [self setNeedsDisplay:YES];
    if (fire) [self sendAction:[self action] to:[self target]];
}
- (void)rightMouseDown:(NSEvent *)event {
    [(LumenHeader *)[self superview] showMenu:event];
}
- (void)keyDown:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    if ([key isEqual:@" "] || [key isEqual:@"\r"]) {
        if ([event isARepeat]) return;
        if ([key isEqual:@" "]) { spaceDown = YES; [self setNeedsDisplay:YES]; }
        else [self sendAction:[self action] to:[self target]];
    } else [super keyDown:event];
}
- (void)keyUp:(NSEvent *)event {
    if (spaceDown && [[event charactersIgnoringModifiers] isEqual:@" "]) {
        spaceDown = NO;
        [self setNeedsDisplay:YES];
        [self sendAction:[self action] to:[self target]];
    } else [super keyUp:event];
}
- (void)drawRect:(NSRect)dirty {
    NSRect r = [self bounds];
    NSInteger kind = [self tag];
    LMPalette p = LMPaletteCurrent();
    LumenHeader *bar = (LumenHeader *)[self superview];
    BOOL legacy = bar && bar->legacyMenuX > 0;
    BOOL isRTL = bar && bar->rtl && !legacy;
    BOOL active = activeHeader([self window]), pressed = armed || spaceDown;
    BOOL enabled = [self isEnabled];
    unsigned int inkHex = p.dark ? LMPaletteDarkInk : LMPaletteLightInk;
    unsigned int dangerHex = p.dark ? LMPaletteDarkDanger : LMPaletteLightDanger;
    NSColor *ink = LMRawColor(inkHex);
    NSColor *color = active ? ink : LMRawColor(p.dark ? LMPaletteDarkSecondary : LMPaletteLightSecondary);
    BOOL on = (kind == Maximize && [[self title] isEqual:@"Restore"]) || (kind == AppMenu && menuOpen);
    LMControlUpdate(&motion,self,enabled,hover,pressed,on);
    if (LMSpringAdvance(&menuPulse, LMMotionNow())) LMRequestFrame(self, &motion.requested);
    double chipState = (kind == AppMenu && !LMReducedMotion())
        ? MAX(motion.thumb.value, sin(lmClamp01(menuPulse.value) * M_PI))
        : (kind == AppMenu && menuOpen ? 1.0 : 0.0);
    if (!enabled) color = [ink colorWithAlphaComponent:LMOpacityDisabledInk];
    if (legacy) {
        if (enabled && motion.wash.value) {
            if (kind == Close) color = LMRawColor(dangerHex);
            [[(kind == Close ? color : ink) colorWithAlphaComponent:motion.wash.value] setFill];
            CGFloat radius = LMInterpolateRadius(LMRadiusControl, LMRadiusControlPressed, MAX(0, motion.press.value));
            [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
        }
    } else {
        CGFloat restAlpha = p.dark ? (active ? 0.08 : 0.055) : (active ? 0.055 : 0.04);
        if (!enabled) restAlpha *= 0.65;
        CGFloat pressT = enabled ? MAX(0.0, MIN(1.0, motion.press.value)) : 0.0;
        CGFloat hoverT = enabled ? MAX(0.0, MIN(1.0, motion.wash.value / LMOpacityHover)) : 0.0;
        NSRect pill;
        if (kind == AppMenu) {
            NSRect chip = NSInsetRect(r, 3.0, 3.0);
            CGFloat openRad = LMInterpolateRadius(8.0, 11.0, lmClamp01(chipState));
            CGFloat rad = LMInterpolateRadius(openRad, LMRadiusControlPressed, pressT);
            unsigned int chipHex = active ? p.accentText : inkHex;
            CGFloat openBoost = 0.07 * lmClamp01(chipState);
            CGFloat alpha = active
                ? ((p.dark ? 0.14 : 0.11) + 0.05 * hoverT + 0.06 * pressT + openBoost)
                : ((p.dark ? 0.06 : 0.045) + 0.04 * hoverT + 0.05 * pressT + openBoost * 0.7);
            [[LMRawColor(chipHex) colorWithAlphaComponent:alpha] setFill];
            [LMHeaderRoundedPath(chip, rad, rad, rad, rad) fill];
            color = active ? LMRawColor(p.accentText)
                           : LMRawColor(p.dark ? LMPaletteDarkSecondary : LMPaletteLightSecondary);
        } else if (kind == Close) {
            pill = NSInsetRect(r, 1.0, 1.0);
            unsigned int fillHex = LMMixHex(inkHex, dangerHex, hoverT);
            CGFloat alpha = restAlpha + (p.dark ? 0.10 : 0.085) * hoverT + 0.07 * pressT;
            [[LMRawColor(fillHex) colorWithAlphaComponent:alpha] setFill];
            CGFloat rad = LMInterpolateRadius(LMInterpolateRadius(15.0, 10.0, hoverT), 6.0, pressT);
            [LMHeaderRoundedPath(pill, rad, rad, rad, rad) fill];
            if (enabled && motion.wash.value > 0.01) color = LMRawColor(dangerHex);
        } else {
            BOOL leftOuter = (kind == Minimize) ? !isRTL : isRTL;
            pill = NSMakeRect(leftOuter ? 0.0 : 1.0, 1.0, NSWidth(r) - 1.0, NSHeight(r) - 2.0);
            CGFloat alpha = restAlpha + (enabled ? motion.wash.value : 0.0);
            [[ink colorWithAlphaComponent:alpha] setFill];
            CGFloat outerR = LMInterpolateRadius(15.0, 7.0, pressT);
            CGFloat innerR = LMInterpolateRadius(LMRadiusGroupInner, 7.0, pressT);
            CGFloat tl = leftOuter ? outerR : innerR;
            CGFloat tr = leftOuter ? innerR : outerR;
            [LMHeaderRoundedPath(pill, tl, tr, tr, tl) fill];
        }
    }
    [color setStroke];
    NSPoint center = NSMakePoint(NSMidX(r), NSMidY(r));
    if (kind == AppMenu) {
        const lm_path_sink sink = { lmPathMoveTo, lmPathLineTo, lmPathCurveTo, lmPathClose };
        NSBezierPath *path = [NSBezierPath bezierPath];
        [path setLineWidth:1.55];
        [path setLineCapStyle:NSRoundLineCapStyle];
        [path setLineJoinStyle:NSRoundLineJoinStyle];
        double scale = 0.75 * (1.0 - LMSpringCompression * motion.press.value) * (1.0 + 0.045 * chipState);
        const char *d = (bar && bar->iconPath) ? bar->iconPath : lm_resolve_app_icon_path(NULL, NULL);
        lm_app_icon_trace(d, center.x, center.y, scale, &sink, path);
        if (fabs(chipState) > 1e-4 && !LMReducedMotion()) {
            NSAffineTransform *xf = [NSAffineTransform transform];
            [xf translateXBy:center.x yBy:center.y];
            [xf rotateByRadians:-chipState * (M_PI * 9.0 / 180.0)];
            [xf translateXBy:-center.x yBy:-center.y];
            [path transformUsingAffineTransform:xf];
        }
        [path stroke];
    } else {
        [NSGraphicsContext saveGraphicsState];
        NSAffineTransform *transform = [NSAffineTransform transform];
        [transform translateXBy:center.x yBy:center.y];
        [transform scaleBy:1 - LMSpringCompression * motion.press.value];
        [transform translateXBy:-center.x yBy:-center.y];
        [transform concat];
        double restoreT = (kind == Maximize) ? motion.thumb.value : 0.0;
        glyph(kind, restoreT, center);
        [NSGraphicsContext restoreGraphicsState];
    }
}
@end

@implementation LumenHeader
+ (void)attachTo:(NSView *)surface title:(NSString *)name {
    [self attachTo:surface title:name menuX:0];
}
+ (void)attachTo:(NSView *)surface title:(NSString *)name menuX:(CGFloat)x {
    NSWindow *window = [surface window];
    if (!window || ([window respondsToSelector:@selector(sheetParent)] && [window sheetParent])) return;
    // Never wrap the window header itself inside a scrolling LMViewport: window
    // controls and drag regions must remain stationary at the top edge, while
    // Wayland min/max size constraints and content-pane scroll views own overflow.
    Display *display = [GSCurrentServer() respondsToSelector:@selector(moveToplevel:)] ? NULL : XOpenDisplay(NULL);
    if (display) {
        const char role[] = "lumen-unified";
        XChangeProperty(display, (Window)[window windowRef], XInternAtom(display, "WM_WINDOW_ROLE", False),
            XA_STRING, 8, PropModeReplace, (const unsigned char *)role, sizeof(role) - 1);
        XCloseDisplay(display);
    }
    CGFloat height = x ? 59 : LMSizeHeader;
    NSRect bounds = [surface bounds];
    CGFloat y = [surface isFlipped] ? NSMinY(bounds) : NSMaxY(bounds)-height;
    LumenHeader *bar = [[[self alloc] initWithFrame:NSMakeRect(NSMinX(bounds), y, NSWidth(bounds), height)] autorelease];
    [bar setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    bar->legacyMenuX = x;
    bar->name = [(name.length ? name : [[NSProcessInfo processInfo] processName]) copy];
    bar->iconPath = lm_resolve_app_icon_path([[[NSProcessInfo processInfo] processName] UTF8String], [bar->name UTF8String]);
    if ([NSApp mainMenu] && ![GSCurrentServer() respondsToSelector:@selector(moveToplevel:)]) {
        bar->commands = [[NSApp mainMenu] retain];
        [window setMenu:nil];
    }
    [surface addSubview:bar positioned:NSWindowBelow relativeTo:nil];
    LMHeaderCaption *label = [[[LMHeaderCaption alloc] initWithFrame:NSZeroRect] autorelease];
    bar->caption = label;
    [label setEditable:NO];
    [label setSelectable:NO];
    [label setBezeled:NO];
    [label setBordered:NO];
    [label setDrawsBackground:NO];
    [label setFont:LMFont(LMTypeActionSize,YES)];
    [surface setNeedsDisplay:YES];
    [bar addSubview:label];
    NSString *labels[] = {bar->name, @"Minimize", @"Maximize", @"Close"};
    NSUInteger masks[] = {0, NSMiniaturizableWindowMask, NSResizableWindowMask, NSClosableWindowMask};
    for (NSInteger i = 0; i < ButtonCount; i++) {
        LMHeaderButton *b = [[[LMHeaderButton alloc] initWithFrame:NSZeroRect] autorelease];
        bar->buttons[i] = b;
        [b setTag:i];
        [b setTitle:labels[i]];
        [b setToolTip:i == AppMenu ? [NSString stringWithFormat:@"%@ Menu", bar->name] : labels[i]];
        [b setBordered:NO];
        [b setTarget:bar];
        [b setAction:@selector(activate:)];
        [b setEnabled:!masks[i] || (window.styleMask & masks[i]) != 0];
        if (x > 0 && i == AppMenu) {
            [b setHidden:YES];
            [b setEnabled:NO];
        }
        [bar addSubview:b];
    }
    [bar layoutButtons];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    for (NSString *event in [NSArray arrayWithObjects:NSWindowDidBecomeKeyNotification,
            NSWindowDidResignKeyNotification, NSWindowDidResizeNotification, nil])
        [center addObserver:bar selector:@selector(refresh:) name:event object:window];
    [center addObserver:bar selector:@selector(refresh:) name:@"LumenKeyboardFocus" object:nil];
    [center addObserver:bar selector:@selector(update:) name:NSWindowDidUpdateNotification object:window];
    [center addObserver:bar selector:@selector(refresh:) name:LMAppearanceDidChangeNotification object:nil];
    [center addObserver:bar selector:@selector(refresh:) name:@"GSThemeDidActivateNotification" object:nil];
    [center addObserver:bar selector:@selector(refresh:) name:NSSystemColorsDidChangeNotification object:nil];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [name release];
    [title release];
    [commands release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [self layoutButtons];
}

- (NSString *)displayTitle {
    if (separateStrip) return name;
    if (!legacyMenuX && [[self window] respondsToSelector:@selector(lumenDocumentTitle)]) {
        NSString *object = [[self window] lumenDocumentTitle];
        if ([object length]) return object;
    }
    // GNUstep initializes representedFilename to the literal "Window".
    NSString *file = [[self window] representedFilename];
    return !legacyMenuX && [file isAbsolutePath] ? [file lastPathComponent] : name;
}
- (void)layoutButtons {
    NSWindow *win = [self window];
    CGFloat width = NSWidth([self bounds]), inset = LMSizeHeaderInset, side = LMSizeTarget;
    CGFloat y = round((NSHeight([self bounds])-side)/2);
    // Legacy surfaces only reserve through menuX+12. Reuse that slot for
    // Close and leave the rest of the 59-unit toolbar to the application.
    rtl = !legacyMenuX && [[self superview] userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    CGFloat start, closeX, minX, maxX;
    if (legacyMenuX) {
        CGFloat end = MIN(width-inset, legacyMenuX+LMSpace3);
        start = inset + 2*side + LMSpace2;
        closeX = end - side;
        minX = inset;
        maxX = inset + side;
    } else {
        start = LMHeaderLeadingInset();
        closeX = width - inset - side;
        maxX = closeX - LMSpace3 - side;
        minX = maxX - side;
    }
    maximized = [win screen] && NSWidth([win frame]) >= NSWidth([[win screen] frame])-2;
    modified = !separateStrip && [win isDocumentEdited];
    NSString *current = [self displayTitle];
    if (![title isEqual:current]) {
        [title release];
        title = [current copy];
    }
    NSString *sizeAction = maximized ? @"Restore" : @"Maximize";
    if (![[buttons[Maximize] title] isEqual:sizeAction]) {
        [buttons[Maximize] setTitle:sizeAction];
        [buttons[Maximize] setToolTip:sizeAction];
    }
    NSString *help = modified ? [title stringByAppendingString:@" (Modified)"] : title;
    if (![[caption toolTip] isEqual:help]) [caption setToolTip:help];
    CGFloat dot = modified ? LMSpace3 : 0;
    CGFloat available = MAX(0, (legacyMenuX ? closeX : minX) - start - dot - (legacyMenuX ? LMSpace2 : LMSizeDragMin));
    NSDictionary *style = titleStyle(LMColorInk());
    NSString *label = fitTitle(title,MAX(0,available-LMSpace2),style);
    CGFloat length = MIN(available,ceil([label sizeWithAttributes:style].width)+LMSpace2);
    if (![[caption stringValue] isEqual:label]) [caption setStringValue:label];
    [caption setTextColor:activeHeader(win) ? LMColorInk() : LMRawColor(LMPaletteCurrent().mutedStrong)];
    CGFloat textHeight = ceil([@"Ag" sizeWithAttributes:style].height);
    [caption setFrame:NSMakeRect(rtl ? width-start-dot-length : start+dot,
        floor((NSHeight([self bounds])-textHeight)/2),length,textHeight+LMSpace1)];
    NSRect frames[] = {legacyMenuX ? NSZeroRect : NSMakeRect(inset, y, side, side),
        NSMakeRect(minX, y, side, side), NSMakeRect(maxX, y, side, side),
        NSMakeRect(closeX, y, side, side)};
    for (NSInteger i = 0; i < ButtonCount; i++) {
        if (rtl) frames[i].origin.x = width - NSMaxX(frames[i]);
        [buttons[i] setFrame:frames[i]];
    }
    [self setNeedsDisplay:YES];
}
- (void)refresh:(NSNotification *)note {
    if ([[note name] isEqual:@"LumenKeyboardFocus"])
        keyboardWindow = [[note object] integerValue];
    if ([[note name] isEqual:NSWindowDidResignKeyNotification] || !activeHeader([self window])) {
        for (NSInteger i = 0; i < ButtonCount; i++) [buttons[i] cancelPress];
    }
    [self layoutButtons];
}
- (void)update:(NSNotification *)note {
    NSWindow *win = [self window];
    if (modified != (!separateStrip && [win isDocumentEdited]) || ![title isEqual:[self displayTitle]])
        [self layoutButtons];
}
- (NSRect)target:(LMHeaderButton *)button {
    NSRect r = [button frame];
    if (maximized) {
        if (legacyMenuX) {
            if (button == buttons[Minimize]) {
                r.size.height = NSMaxY(r);
                r.origin.y = 0;
                r.origin.x = 0;
                r.size.width += LMSizeHeaderInset;
            }
        } else {
            r.size.height = NSMaxY(r);
            r.origin.y = 0;
            if (button == buttons[Close]) {
                if (rtl) r.origin.x = 0;
                r.size.width += LMSizeHeaderInset;
            } else if (button == buttons[AppMenu]) {
                if (!rtl) r.origin.x = 0;
                r.size.width += LMSizeHeaderInset;
            }
        }
    }
    return r;
}
- (NSView *)hitTest:(NSPoint)p {
    NSView *parent = [self superview];
    if (legacyMenuX && [parent respondsToSelector:@selector(ownsHeaderPoint:)] && [parent ownsHeaderPoint:p]) return nil;
    NSView *hit = [super hitTest:p];
    if (hit == self && maximized) {
        NSPoint local = [self convertPoint:p fromView:parent];
        for (NSInteger i = 0; i < ButtonCount; i++)
            if (NSMouseInRect(local, [self target:buttons[i]], YES)) return buttons[i];
    }
    return hit;
}
- (void)drawRect:(NSRect)dirty {
    BOOL active = activeHeader([self window]);
    NSTimeInterval now = LMMotionNow();
    if (!initialized || focus.destination != (active ? 1.0 : 0.0)) {
        LMSpringTargetSpec(&focus, active ? 1.0 : 0.0, now, LMSpringEffectsDefault, !initialized || LMReducedMotion());
        initialized = YES;
    }
    if (LMSpringAdvance(&focus, now)) LMRequestFrame(self,&requested);
    CGFloat focusValue = MIN(1.0, MAX(0.0, focus.value));
    LMPalette p = LMPaletteCurrent();
    NSRect bounds = [self bounds];
    if (legacyMenuX) {
        // Preserve the app's sidebar/toolbar division underneath.
        [[LMColorAccent() colorWithAlphaComponent:focusValue*LMOpacityHeaderTint] setFill];
        NSRectFillUsingOperation(bounds, NSCompositeSourceOver);
    } else {
        [LMRawColor(LMMixHex(p.headerBg,p.accent,focusValue*LMOpacityHeaderTint)) setFill];
        NSRectFill(bounds);
    }
    [LMRawColor(LMMixHex(p.border,p.accent,focusValue*LMOpacityHeaderEdge)) setFill];
    NSRectFill(NSMakeRect(0, NSHeight(bounds)-LMStrokeRule, NSWidth(bounds), LMStrokeRule));
    if (!legacyMenuX) {
        if ([caption isHidden] && !separateStrip) {
            CGFloat leadSepX = rtl ? (NSWidth(bounds) - 44.0) : 43.0;
            [[LMRawColor(p.border) colorWithAlphaComponent:active ? 0.72 : 0.48] setFill];
            NSRectFillUsingOperation(NSMakeRect(leadSepX, round(NSMidY(bounds) - 7), 1, 14), NSCompositeSourceOver);
        }
        CGFloat sepX = rtl ? (LMSizeHeaderInset + LMSizeTarget + LMSpace3 * 0.5)
                           : (NSWidth(bounds) - LMSizeHeaderInset - LMSizeTarget - LMSpace3 * 0.5);
        [[LMRawColor(p.border) colorWithAlphaComponent:active ? 0.75 : 0.5] setFill];
        NSRectFillUsingOperation(NSMakeRect(floor(sepX), round(NSMidY(bounds) - 6), 1, 12), NSCompositeSourceOver);
    }
    if (modified && ![caption isHidden]) {
        CGFloat x = rtl ? NSMaxX([caption frame])+3 : NSMinX([caption frame])-9;
        [[caption textColor] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x,NSMidY(bounds)-3,6,6)] fill];
    }
    if (!activeHeader([self window])) return;
    for (NSInteger i = 0; i < ButtonCount; i++) {
        if ([[self window] firstResponder] != buttons[i]) continue;
        CGFloat d = LMStrokeFocusGap + LMStrokeFocus/2;
        NSRect ring;
        CGFloat rad;
        if (legacyMenuX) {
            ring = NSInsetRect([buttons[i] frame], -d, -d);
            rad = LMRadiusControl + d;
        } else if (i == AppMenu) {
            ring = NSInsetRect([buttons[i] frame], 3 - d, 3 - d);
            rad = 8.0 + d;
        } else {
            ring = NSInsetRect([buttons[i] frame], -d + 1, -d + 1);
            rad = 15.0 + d;
        }
        NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:ring xRadius:rad yRadius:rad];
        [LMColorAccent() setStroke];
        [path setLineWidth:LMStrokeFocus];
        [path stroke];
    }
}
- (void)requestMove:(BOOL)move {
    GSDisplayServer *server = GSCurrentServer();
    if ([server respondsToSelector:@selector(moveToplevel:)]) {
        int win = (int)[[self window] windowNumber];
        if (move) [server moveToplevel:win];
        else [server toggleMaximizeToplevel:win];
        return;
    }
    Display *display = XOpenDisplay(NULL);
    if (!display) return;
    Window root = DefaultRootWindow(display);
    XEvent e = {0};
    e.xclient.type = ClientMessage;
    e.xclient.window = (Window)[[self window] windowRef];
    e.xclient.format = 32;
    e.xclient.message_type = XInternAtom(display, move ? "_NET_WM_MOVERESIZE" : "_NET_WM_STATE", False);
    long *data = e.xclient.data.l;
    if (move) {
        NSPoint p = [NSEvent mouseLocation];
        data[0] = p.x; data[1] = DisplayHeight(display, DefaultScreen(display)) - p.y;
        data[2] = 8; data[3] = 1; data[4] = 1;
    } else {
        data[0] = 2;
        data[1] = XInternAtom(display, "_NET_WM_STATE_MAXIMIZED_HORZ", False);
        data[2] = XInternAtom(display, "_NET_WM_STATE_MAXIMIZED_VERT", False);
        data[3] = 1;
    }
    XSendEvent(display, root, False, SubstructureRedirectMask | SubstructureNotifyMask, &e);
    XCloseDisplay(display);
}
- (void)setHeaderStripVisible:(BOOL)visible integrated:(BOOL)integrated {
    BOOL separate = visible && !integrated;
    if ([caption isHidden] == integrated && separateStrip == separate) return;
    separateStrip = separate;
    [caption setHidden:integrated];
    [self layoutButtons];
}
- (NSMenu *)lumenDocumentMenuForEvent:(NSEvent *)event {
    NSWindow *win = [self window];
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (!separateStrip && ![caption isHidden] && NSPointInRect(p,[caption frame]) &&
        [win respondsToSelector:@selector(lumenDocumentMenu)]) return [win lumenDocumentMenu];
    return nil;
}
- (void)showMenu:(NSEvent *)event {
    if ([GSCurrentServer() respondsToSelector:@selector(showWindowMenu:atPoint:)]) {
        [GSCurrentServer() showWindowMenu:(int)[[self window] windowNumber] atPoint:event.locationInWindow];
    }
    else [NSTask launchedTaskWithLaunchPath:@"/usr/bin/wtype"
        arguments:[NSArray arrayWithObjects:@"-k", @"F13", nil]];
}
- (void)rightMouseDown:(NSEvent *)event { [self showMenu:event]; }
- (void)mouseDown:(NSEvent *)event {
    moving = NO;
    if ([event clickCount] == 2 && [buttons[Maximize] isEnabled]) {
        moving = YES;
        [self requestMove:NO];
    }
}
- (void)mouseDragged:(NSEvent *)event {
    if (!moving) { moving = YES; [self requestMove:YES]; }
}
- (void)activate:(LMHeaderButton *)button {
    if (![button isEnabled]) return;
    NSWindow *win = [self window];
    switch ([button tag]) {
        case AppMenu: {
            NSMenu *doc = (!separateStrip && [win respondsToSelector:@selector(lumenDocumentMenu)])
                ? [win lumenDocumentMenu] : nil;
            if ([doc numberOfItems] > 0 && [[GSTheme theme] respondsToSelector:@selector(lumenOpenDocumentMenu:from:)]) {
                [[GSTheme theme] lumenOpenDocumentMenu:doc from:button];
            } else {
                [button pulseChip];
                NSPoint pt = [button convertPoint:NSMakePoint(0, NSHeight([button bounds]) + 4) toView:nil];
                NSEvent *anchor = [NSEvent mouseEventWithType:NSRightMouseDown location:pt modifierFlags:0
                    timestamp:0 windowNumber:[win windowNumber] context:nil eventNumber:0 clickCount:1 pressure:1.0];
                [self showMenu:anchor];
            }
            break;
        }
        case Close: [win performClose:self]; break;
        case Minimize:
            // Let the compositor keep the live surface for dock restoration.
            if ([GSCurrentServer() respondsToSelector:@selector(moveToplevel:)])
                [GSCurrentServer() miniwindow:(int)[win windowNumber]];
            else [win miniaturize:self];
            break;
        case Maximize: [self requestMove:NO]; break;
    }
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    // XWayland still provides an optional in-window AppKit command bar.
    NSString *key = [event charactersIgnoringModifiers];
    NSUInteger modifiers = NSShiftKeyMask|NSControlKeyMask|NSAlternateKeyMask|NSCommandKeyMask;
    if (commands && !([event modifierFlags] & modifiers) && key.length && [key characterAtIndex:0] == NSF10FunctionKey) {
        NSWindow *win = [self window];
        [win setMenu:[win menu] ? nil : commands];
        return YES;
    }
    return [super performKeyEquivalent:event];
}
@end
