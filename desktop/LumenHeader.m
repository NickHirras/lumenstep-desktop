// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenKit.h"
#import "../kit/LumenMotion.h"
#import "../kit/LumenViewport.h"
#import <GNUstepGUI/GSDisplayServer.h>
#include <X11/Xlib.h>
#include <X11/Xatom.h>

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

enum { Minimize, Maximize, Title, Close, ButtonCount };
enum { ChevronWidth = LMSpace4 };

@interface LMHeaderButton : NSButton {
    NSTrackingRectTag tracking;
    BOOL hover, armed, spaceDown;
    LMControlMotion motion;
}
@end

@interface LumenHeader : NSView {
    LMHeaderButton *buttons[ButtonCount];
    NSString *name;
    NSMenu *commands;
    CGFloat legacyMenuX;
    BOOL moving, maximized, modified, rtl;
}
- (BOOL)rightToLeft;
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

static void glyph(NSInteger kind, BOOL restore, NSPoint center) {
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path setLineWidth:LMStrokeIcon];
    [path setLineCapStyle:NSRoundLineCapStyle];
    [path setLineJoinStyle:NSRoundLineJoinStyle];
    CGFloat x = center.x - LMSizeIcon/2, y = center.y - LMSizeIcon/2;
    if (kind == Minimize || kind == Title) {
        [path moveToPoint:NSMakePoint(x+5, y+7)];
        [path lineToPoint:NSMakePoint(x+10, y+12)];
        [path lineToPoint:NSMakePoint(x+15, y+7)];
        if (kind == Minimize) {
            [path moveToPoint:NSMakePoint(x+4, y+16)];
            [path lineToPoint:NSMakePoint(x+16, y+16)];
        }
    } else if (kind == Maximize) {
        [path moveToPoint:NSMakePoint(x+(restore ? 9 : 4), y+(restore ? 4 : 9))];
        [path lineToPoint:NSMakePoint(x+(restore ? 9 : 4), y+(restore ? 9 : 4))];
        [path lineToPoint:NSMakePoint(x+(restore ? 4 : 9), y+(restore ? 9 : 4))];
        [path moveToPoint:NSMakePoint(x+(restore ? 16 : 11), y+(restore ? 11 : 16))];
        [path lineToPoint:NSMakePoint(x+(restore ? 11 : 16), y+(restore ? 11 : 16))];
        [path lineToPoint:NSMakePoint(x+(restore ? 11 : 16), y+(restore ? 16 : 11))];
    } else {
        [path moveToPoint:NSMakePoint(x+5, y+5)];
        [path lineToPoint:NSMakePoint(x+15, y+15)];
        [path moveToPoint:NSMakePoint(x+15, y+5)];
        [path lineToPoint:NSMakePoint(x+5, y+15)];
    }
    [path stroke];
}

@implementation LMHeaderButton
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
// Leave the initial key view to the application, especially when Return
// submits an edit. Once visible the header participates in keyboard focus.
- (BOOL)acceptsFirstResponder { return [self isEnabled]; }
- (BOOL)canBecomeKeyView { return [[NSApp currentEvent] type] == NSKeyDown && [super canBecomeKeyView]; }
- (NSString *)accessibilityLabel { return [self toolTip]; }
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
    BOOL active = activeHeader([self window]), pressed = armed || spaceDown;
    NSColor *ink = LMRawColor(p.dark ? LMPaletteDarkInk : LMPaletteLightInk);
    NSColor *color = active ? ink : LMRawColor(p.dark ? LMPaletteDarkSecondary : LMPaletteLightSecondary);
    LMControlUpdate(&motion,self,[self isEnabled],hover,pressed,NO);
    if (![self isEnabled]) color = [ink colorWithAlphaComponent:LMOpacityDisabledInk];
    else if (motion.wash.value) {
        if (kind == Close) color = LMRawColor(p.dark ? LMPaletteDarkDanger : LMPaletteLightDanger);
        [[(kind == Close ? color : ink) colorWithAlphaComponent:motion.wash.value] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    }
    [color setStroke];
    NSPoint center = NSMakePoint(NSMidX(r), NSMidY(r));
    if (kind == Title) {
        BOOL rtl = [(LumenHeader *)[self superview] rightToLeft];
        BOOL modified = [[self window] isDocumentEdited];
        CGFloat dot = modified ? LMSpace3 : 0;
        NSDictionary *style = titleStyle(color);
        NSString *label = fitTitle([self title], NSWidth(r)-ChevronWidth-dot, style);
        NSSize size = [label sizeWithAttributes:style];
        CGFloat x = rtl ? NSWidth(r)-dot-size.width : dot;
        if (modified) {
            [color setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(rtl ? NSWidth(r)-8 : 2, center.y-3, 6, 6)] fill];
        }
        [label drawAtPoint:NSMakePoint(x, floor(center.y-size.height/2)) withAttributes:style];
        if (active) {
            [LMColorAccent() setFill];
            NSRectFill(NSMakeRect(x, NSHeight(r)-LMSpace1, ceil(size.width), LMStrokeFocus));
        }
        center.x = rtl ? ChevronWidth/2 : NSWidth(r)-ChevronWidth/2;
    }
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *transform = [NSAffineTransform transform];
    [transform translateXBy:center.x yBy:center.y];
    [transform scaleBy:1 - LMSpringCompression * motion.press.value];
    [transform translateXBy:-center.x yBy:-center.y];
    [transform concat];
    glyph(kind, kind == Maximize && [[self title] isEqual:@"Restore"], center);
    [NSGraphicsContext restoreGraphicsState];
}
@end

@implementation LumenHeader
+ (void)attachTo:(NSView *)surface title:(NSString *)name {
    [self attachTo:surface title:name menuX:0];
}
+ (void)attachTo:(NSView *)surface title:(NSString *)name menuX:(CGFloat)x {
    NSWindow *window = [surface window];
    if (!window || ([window respondsToSelector:@selector(sheetParent)] && [window sheetParent])) return;
    NSSize min=[window contentMinSize];
    if (!(window.styleMask & NSResizableWindowMask) && min.width<100)
        min=[[window contentView] bounds].size;
    if (min.width>100 && min.height>100 && ![[window contentView] isKindOfClass:[LMViewport class]]) {
        NSView *root=[[window contentView] retain];
        NSResponder *focus=[[window firstResponder] retain];
        [window setContentView:nil];
        [window setContentView:[[[LMViewport alloc] initWithSurface:root minimum:min limit:0] autorelease]];
        [window makeFirstResponder:focus];
        [focus release]; [root release];
    }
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
    if ([NSApp mainMenu] && ![GSCurrentServer() respondsToSelector:@selector(moveToplevel:)]) {
        bar->commands = [[NSApp mainMenu] retain];
        [window setMenu:nil];
    }
    [surface addSubview:bar positioned:NSWindowBelow relativeTo:nil];
    NSString *labels[] = {@"Minimize", @"Maximize", bar->name, @"Close"};
    NSUInteger masks[] = {NSMiniaturizableWindowMask, NSResizableWindowMask, 0, NSClosableWindowMask};
    for (NSInteger i = 0; i < ButtonCount; i++) {
        LMHeaderButton *b = [[[LMHeaderButton alloc] initWithFrame:NSZeroRect] autorelease];
        bar->buttons[i] = b;
        [b setTag:i];
        [b setTitle:labels[i]];
        [b setToolTip:labels[i]];
        [b setBordered:NO];
        [b setTarget:bar];
        [b setAction:@selector(activate:)];
        [b setEnabled:!masks[i] || (window.styleMask & masks[i]) != 0];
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
    [commands release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [self layoutButtons];
}
- (BOOL)rightToLeft { return rtl; }
- (NSString *)displayTitle {
    if (!legacyMenuX && [[self window] respondsToSelector:@selector(lumenDocumentTitle)]) {
        NSString *title = [[self window] performSelector:@selector(lumenDocumentTitle)];
        if ([title length]) return title;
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
    CGFloat end = legacyMenuX ? MIN(width-inset, legacyMenuX+LMSpace3) : width-inset;
    CGFloat start = inset + 2*side + LMSpace2, close = end-side;
    rtl = !legacyMenuX && [[self superview] userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    maximized = [win screen] && NSWidth([win frame]) >= NSWidth([[win screen] frame])-2;
    modified = [win isDocumentEdited];
    NSString *title = [self displayTitle];
    NSString *sizeAction = maximized ? @"Restore" : @"Maximize";
    if (![[buttons[Maximize] title] isEqual:sizeAction]) {
        [buttons[Maximize] setTitle:sizeAction];
        [buttons[Maximize] setToolTip:sizeAction];
    }
    if (![[buttons[Title] title] isEqual:title]) [buttons[Title] setTitle:title];
    NSString *help = modified ? [title stringByAppendingString:@" (Modified)"] : title;
    if (![[buttons[Title] toolTip] isEqual:help]) [buttons[Title] setToolTip:help];
    CGFloat desired = ceil([title sizeWithAttributes:titleStyle(LMColorInk())].width) + ChevronWidth
        + (modified ? LMSpace3 : 0);
    CGFloat available = close-start-(legacyMenuX ? LMSpace2 : LMSpace4 + LMSizeDragMin);
    CGFloat label = MAX(0, MIN(MAX(side, desired), available));
    NSRect frames[] = {NSMakeRect(inset, y, side, side), NSMakeRect(inset+side, y, side, side),
        NSMakeRect(start, y, label, side), NSMakeRect(close, y, side, side)};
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
    if (modified != [win isDocumentEdited] || ![[buttons[Title] title] isEqual:[self displayTitle]])
        [self layoutButtons];
}
- (NSRect)target:(LMHeaderButton *)button {
    NSRect r = [button frame];
    if (maximized && (button == buttons[Minimize] || (button == buttons[Close] && !legacyMenuX))) {
        r.size.height = NSMaxY(r);
        r.origin.y = 0;
        if ((button == buttons[Minimize]) != rtl) r.origin.x = 0;
        r.size.width += LMSizeHeaderInset;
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
    if (!legacyMenuX) {
        [LMColorHeaderBg() setFill];
        NSRectFill([self bounds]);
        [LMColorBorder() setFill];
        NSRectFill(NSMakeRect(0, LMSizeHeader-LMStrokeRule, NSWidth([self bounds]), LMStrokeRule));
    }
    if (!activeHeader([self window])) return;
    for (NSInteger i = 0; i < ButtonCount; i++) {
        if ([[self window] firstResponder] != buttons[i]) continue;
        CGFloat d = LMStrokeFocusGap + LMStrokeFocus/2;
        NSRect ring = NSInsetRect([buttons[i] frame], -d, -d);
        NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:ring
            xRadius:LMRadiusControl+d yRadius:LMRadiusControl+d];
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
- (void)showMenu:(NSEvent *)event {
    if ([GSCurrentServer() respondsToSelector:@selector(showWindowMenu:atPoint:)]) {
        NSRect title = [buttons[Title] frame];
        NSPoint anchor = NSMakePoint(NSMinX(title), NSHeight([self bounds]));
        NSPoint point = event.type == NSRightMouseDown ? event.locationInWindow
            : [self convertPoint:anchor toView:nil];
        [GSCurrentServer() showWindowMenu:(int)[[self window] windowNumber] atPoint:point];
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
        case Close: [win performClose:self]; break;
        case Minimize:
            // Let the compositor keep the live surface for dock restoration.
            if ([GSCurrentServer() respondsToSelector:@selector(moveToplevel:)])
                [GSCurrentServer() miniwindow:(int)[win windowNumber]];
            else [win miniaturize:self];
            break;
        case Maximize: [self requestMove:NO]; break;
        case Title: [self showMenu:[NSApp currentEvent]]; break;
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
