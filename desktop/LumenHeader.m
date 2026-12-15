// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenKit.h"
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

@interface LumenHeader : NSView {
    BOOL hover;
    BOOL menuHover;
    NSTrackingRectTag controlsTag;
    NSTrackingRectTag menuTag;
    NSInteger pressed;
    NSMenu *commands;
    NSString *title;
    CGFloat menuX, caretX;
}
@end

@implementation LumenHeader
+ (void)attachTo:(NSView *)surface title:(NSString *)name menuX:(CGFloat)x {
    NSWindow *window = [surface window];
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
    LumenHeader *bar = [[[self alloc] initWithFrame:NSMakeRect(0, 0, NSWidth([surface bounds]), 59)] autorelease];
    [bar setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    bar->title = [name copy];
    bar->menuX = x;
    bar->caretX = 96 + ceil([name sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(13, YES)
        forKey:NSFontAttributeName]].width);
    if ([NSApp mainMenu] && ![GSCurrentServer() respondsToSelector:@selector(moveToplevel:)]) {
        bar->commands = [[NSApp mainMenu] retain];
        [window setMenu:nil];
    }
    [surface addSubview:bar positioned:NSWindowBelow relativeTo:nil];
    bar->controlsTag = [bar addTrackingRect:NSMakeRect(9, 18, 72, 24) owner:bar userData:(void *)1 assumeInside:NO];
    bar->menuTag = [bar addTrackingRect:NSMakeRect(x - 12, 18, 24, 24) owner:bar userData:(void *)2 assumeInside:NO];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:bar selector:@selector(focus:) name:NSWindowDidBecomeKeyNotification object:window];
    [center addObserver:bar selector:@selector(focus:) name:NSWindowDidResignKeyNotification object:window];
    [center addObserver:bar selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [center addObserver:bar selector:@selector(appearanceChanged:) name:@"GSThemeDidActivateNotification" object:nil];
    [center addObserver:bar selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [title release];
    [commands release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (NSView *)hitTest:(NSPoint)p {
    NSView *parent = [self superview];
    if ([parent respondsToSelector:@selector(ownsHeaderPoint:)] && [parent ownsHeaderPoint:p]) return nil;
    return [super hitTest:p];
}
- (void)focus:(NSNotification *)note {
    if (![[self window] isKeyWindow]) {
        hover = NO;
        menuHover = NO;
    }
    [self setNeedsDisplay:YES];
}
- (void)appearanceChanged:(NSNotification *)note {
    [self setNeedsDisplay:YES];
}
- (void)mouseEntered:(NSEvent *)event {
    if ([event trackingNumber] == menuTag) menuHover = YES;
    else hover = YES;
    [self setNeedsDisplay:YES];
}
- (void)mouseExited:(NSEvent *)event {
    if ([event trackingNumber] == menuTag) menuHover = NO;
    else hover = NO;
    [self setNeedsDisplay:YES];
}

static void drawTrafficLight(CGFloat cx, CGFloat cy, int kind, BOOL maximized,
                             BOOL active, BOOL hovered, const LMPalette *p) {
    static const unsigned int fills[3] = { 0xff6159, 0xffbe35, 0x32c858 };
    static const unsigned int edges[3] = { 0xdf4b43, 0xe3a31a, 0x21ad46 };
    static const unsigned int marks[3] = { 0x781710, 0x784500, 0x075725 };
    unsigned int fill = fills[kind], edge = edges[kind];
    if (!active && !hovered) {
        fill = p->dark ? p->border : 0xcbd0d9;
        edge = p->dark ? p->borderStrong : 0xbdc2cb;
    }
    NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 6.6, cy - 6.6, 13.2, 13.2)];
    [LMRawColor(fill) setFill];
    [dot fill];
    [LMRawColor(edge) setStroke];
    [dot setLineWidth:0.8];
    [dot stroke];
    if (!hovered) return;

    [LMRawColor(marks[kind]) setStroke];
    [LMRawColor(marks[kind]) setFill];
    if (kind == 0) {
        NSBezierPath *x = [NSBezierPath bezierPath];
        [x setLineWidth:1.6];
        [x setLineCapStyle:NSRoundLineCapStyle];
        [x moveToPoint:NSMakePoint(cx - 2.7, cy - 2.7)];
        [x lineToPoint:NSMakePoint(cx + 2.7, cy + 2.7)];
        [x moveToPoint:NSMakePoint(cx - 2.7, cy + 2.7)];
        [x lineToPoint:NSMakePoint(cx + 2.7, cy - 2.7)];
        [x stroke];
    } else if (kind == 1) {
        NSBezierPath *m = [NSBezierPath bezierPath];
        [m setLineWidth:1.6];
        [m setLineCapStyle:NSRoundLineCapStyle];
        [m moveToPoint:NSMakePoint(cx - 3.5, cy)];
        [m lineToPoint:NSMakePoint(cx + 3.5, cy)];
        [m stroke];
    } else if (!maximized) {
        for (int s = -1; s <= 1; s += 2) {
            NSBezierPath *tri = [NSBezierPath bezierPath];
            [tri moveToPoint:NSMakePoint(cx + s * (-3.4), cy + s * (-3.4))];
            [tri lineToPoint:NSMakePoint(cx + s * 1.6, cy + s * (-3.4))];
            [tri lineToPoint:NSMakePoint(cx + s * (-3.4), cy + s * 1.6)];
            [tri closePath];
            [tri fill];
        }
    } else {
        for (int s = -1; s <= 1; s += 2) {
            NSBezierPath *tri = [NSBezierPath bezierPath];
            [tri moveToPoint:NSMakePoint(cx + s * (-0.7), cy + s * (-0.7))];
            [tri lineToPoint:NSMakePoint(cx + s * (-0.7), cy + s * (-4.5))];
            [tri lineToPoint:NSMakePoint(cx + s * (-4.5), cy + s * (-0.7))];
            [tri closePath];
            [tri fill];
        }
    }
}

static void drawMenuButton(CGFloat cx, CGFloat cy, BOOL active, BOOL hovered, const LMPalette *p) {
    if (hovered) {
        unsigned int pillBg = p->dark ? p->surfaceAltBg : 0xdfe5ed;
        [LMRawColor(pillBg) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 11.0, cy - 11.0, 22.0, 22.0)] fill];
    }
    unsigned int dotColor = (active || hovered)
        ? (p->dark ? p->mutedStrong : 0x465061)
        : (p->dark ? p->disabledText : 0x8c94a1);
    [LMRawColor(dotColor) setFill];
    for (int k = -1; k <= 1; k++) {
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx + k * 5.0 - 1.55, cy - 1.55, 3.1, 3.1)] fill];
    }
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    BOOL key = [[self window] isKeyWindow];
    BOOL maximized = NO;
    if ([[self window] screen]) {
        maximized = NSWidth([[self window] frame]) >= NSWidth([[[self window] screen] frame]) - 2;
    }
    for (int i = 0; i < 3; i++) {
        drawTrafficLight(9 + 24 * i + 12, 30, i, maximized, key, hover, &p);
    }
    drawMenuButton(menuX, 30, key, menuHover, &p);

    if ([title length] > 0 && menuX - 99 >= 1) {
        unsigned int titleHex = key ? p.headerInk : p.muted;
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(13, YES), NSFontAttributeName,
            LMRawColor(titleHex), NSForegroundColorAttributeName, nil];
        [LMFit(title, menuX - 99, attrs) drawInRect:NSMakeRect(91, 21, menuX - 99, 19) withAttributes:attrs];
    }
    if (commands) {
        CGFloat dy = [[self window] menu] ? -1.5 : 1.5;
        unsigned int caretHex = key ? (p.dark ? p.mutedStrong : 0x637287) : p.disabledText;
        NSBezierPath *caret = [NSBezierPath bezierPath];
        [caret setLineWidth:1.4];
        [caret setLineCapStyle:NSRoundLineCapStyle];
        [caret moveToPoint:NSMakePoint(caretX, 30 - dy)];
        [caret lineToPoint:NSMakePoint(caretX + 3, 30 + dy)];
        [caret lineToPoint:NSMakePoint(caretX + 6, 30 - dy)];
        [LMRawColor(caretHex) setStroke];
        [caret stroke];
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
- (NSInteger)button:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (p.y < 17 || p.y > 43) return 0;
    if (p.x >= 9 && p.x < 81) return 1 + (int)(p.x - 9) / 24;
    if (fabs(p.x - menuX) < 12) return 4;
    return commands && p.x >= 86 && p.x <= caretX + 10 ? 5 : 0;
}
- (void)mouseDown:(NSEvent *)event {
    pressed = [self button:event];
    if (pressed == 4 && [GSCurrentServer() respondsToSelector:@selector(showWindowMenu:atPoint:)]) {
        pressed = -1;
        [GSCurrentServer() showWindowMenu:(int)[[self window] windowNumber] atPoint:[event locationInWindow]];
    }
    if (!pressed && [event clickCount] == 2) [self requestMove:NO];
}
- (void)mouseDragged:(NSEvent *)event {
    if (!pressed) { pressed = -1; [self requestMove:YES]; }
}
- (void)mouseUp:(NSEvent *)event {
    if (pressed != [self button:event]) return;
    // A geometry change can move the tracking rectangle away from a stationary pointer.
    if (pressed == 2 || pressed == 3) { hover = NO; [self setNeedsDisplay:YES]; }
    if (pressed == 5) {
        NSWindow *window = [self window];
        [window setMenu:[window menu] ? nil : commands];
        [self setNeedsDisplay:YES];
        return;
    }
    switch (pressed) {
        case 1: [[self window] performClose:self]; break;
        case 2:
            // Let the compositor keep the live surface for dock restoration.
            if ([GSCurrentServer() respondsToSelector:@selector(moveToplevel:)])
                [GSCurrentServer() miniwindow:(int)[[self window] windowNumber]];
            else [[self window] miniaturize:self];
            break;
        case 3: [self requestMove:NO]; break;
        case 4: [NSTask launchedTaskWithLaunchPath:@"/usr/bin/wtype"
            arguments:[NSArray arrayWithObjects:@"-k", @"F13", nil]]; break;
    }
}
@end
