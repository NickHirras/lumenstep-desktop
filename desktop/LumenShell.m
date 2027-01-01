// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenKit.h"
#import "../kit/LumenMotion.h"
#import "../kit/LumenScroll.h"
#import "../kit/LumenIcons.h"
#import "../kit/LumenArchive.h"
#import "../kit/LumenPhoto.h"
#import <GNUstepGUI/GSDisplayServer.h>
#include <errno.h>
#include <poll.h>
#include <sys/socket.h>
#include <time.h>

// The inherited socket carries events only. App identifiers are opaque keys
// resolved by the service, never commands supplied by the view.
static void sendEvent(NSDictionary *event) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:event options:0 error:NULL];
    if (!json) exit(1);
    NSMutableData *packet = [NSMutableData dataWithCapacity:[json length] + 1];
    [packet appendData:json];
    [packet appendBytes:"\n" length:1];
    const uint8_t *buf = [packet bytes];
    size_t remaining = [packet length];
    while (remaining > 0) {
        ssize_t sent = send(0, buf, remaining, MSG_NOSIGNAL | MSG_DONTWAIT);
        if (sent < 0) {
            if (errno == EINTR) continue;
            // A long list of dropped files can fill the socket. The service reads on
            // a thread of its own, so it has room again at once unless it is gone.
            struct pollfd ready = {.fd = 0, .events = POLLOUT};
            if (errno == EAGAIN && poll(&ready, 1, 2000) > 0) continue;
            exit(1);
        }
        if (sent == 0) exit(1);
        buf += sent;
        remaining -= (size_t)sent;
    }
}

// The service sends the whole Dock and every result again when one thing in
// them changes, and the panel draws its cue on each frame of its motion.
// Decode a picture once, no larger than it is shown on a dense display. One
// that cannot be read, or that would fill the memory, is drawn as nothing.
static NSImage *shellImage(NSString *encoded) {
    static NSMutableDictionary *cache;
    if (![encoded isKindOfClass:[NSString class]]) encoded = @"";
    NSImage *image = [cache objectForKey:encoded];
    if (image) return image;
    NSData *data = [[NSData alloc] initWithBase64EncodedString:encoded options:0];
    image = [LMPhotoMake(data, 512, NULL) retain];
    if (!image) image = [[NSImage alloc] initWithSize:NSMakeSize(1, 1)];
    [data release];
    if (!cache) cache = [NSMutableDictionary new];
    if ([cache count] >= 256) [cache removeAllObjects];
    [cache setObject:image forKey:encoded];
    [image release];
    return image;
}

static int number(NSDictionary *message, NSString *key) {
    return [[message objectForKey:key] intValue];
}

@interface GSDisplayServer (DesktopLayers)
- (NSArray *)desktopOutputs;
- (int)desktopBufferScaleForWindow:(int)win size:(NSSize)size;
- (void)desktopKeyboard:(unsigned)mode forWindow:(int)win top:(int)top left:(int)left;
- (void)setDesktopMarginTop:(int)top right:(int)right bottom:(int)bottom left:(int)left
                       zone:(int)zone forWindow:(int)win;
- (BOOL)setDesktopLayer:(unsigned)layer forWindow:(int)win output:(NSString *)name
              namespace:(NSString *)space anchors:(unsigned)anchors
                   size:(NSSize)size zone:(int)zone bottom:(int)margin
           clickThrough:(BOOL)pass;
@end

enum { Background = 0, Top = 2, Overlay = 3 };
enum { TopEdge = 1, BottomEdge = 2, LeftEdge = 4, RightEdge = 8, AllEdges = 15 };

@interface NSView (LayerControls)
- (BOOL)consumeLayerEvent:(NSEvent *)event;
@end

@interface LayerWindow : NSWindow {
    NSString *output;
    NSSize configured;
    int bufferScale;
    BOOL keyboard;
}
- (id)initOn:(NSString *)name view:(NSView *)view role:(NSString *)role
       layer:(unsigned)layer anchors:(unsigned)anchors zone:(int)zone bottom:(int)margin;
- (NSString *)output;
- (int)bufferScale;
- (void)refreshBufferScale;
- (void)setKeyboardActive:(BOOL)active;
- (void)setTop:(int)top left:(int)left keyboardOnDemand:(BOOL)onDemand;
- (void)setTop:(int)top right:(int)right left:(int)left;
@end

@implementation LayerWindow
- (id)initOn:(NSString *)name view:(NSView *)view role:(NSString *)role
       layer:(unsigned)layer anchors:(unsigned)anchors zone:(int)zone bottom:(int)margin {
    GSDisplayServer *server = GSCurrentServer();
    if (![server respondsToSelector:@selector(desktopOutputs)]) exit(1);
    NSArray *live = [server desktopOutputs];
    if (!live) exit(1);
    // An output can vanish during a DPMS/sleep modeset before deferred output
    // synchronization runs. Skip layer creation instead of aborting the shell.
    if (![live count] || (name && ![live containsObject:name])) {
        [self release];
        return nil;
    }
    self = [super initWithContentRect:[view frame] styleMask:NSBorderlessWindowMask
                             backing:NSBackingStoreBuffered defer:NO];
    if (!self) return nil;
    output = [name copy];
    [self setReleasedWhenClosed:NO];
    [self setOpaque:NO];
    [self setBackgroundColor:[NSColor clearColor]];
    [self setContentView:view];
    NSSize size = anchors == AllEdges ? NSZeroSize : [view bounds].size;
    if ((anchors & (LeftEdge | RightEdge)) == (LeftEdge | RightEdge)) size.width = 0;
    if ((anchors & (TopEdge | BottomEdge)) == (TopEdge | BottomEdge)) size.height = 0;
    BOOL passive = [role isEqual:@"lumenstep-background"] || [role isEqual:@"lumenstep-identify"] ||
                   [role isEqual:@"lumenstep-tooltip"] || [role isEqual:@"lumenstep-osd"] ||
                   [role isEqual:@"lumenstep-panel-pull"] || [role isEqual:@"lumenstep-tablet-pull"];
    if (![server setDesktopLayer:layer forWindow:[self windowNumber] output:name
          namespace:role anchors:anchors size:size zone:zone bottom:margin
          clickThrough:passive]) {
        NSArray *current = [server desktopOutputs];
        if (current && (![current count] || (name && ![current containsObject:name]))) {
            [self close];
            [self release];
            return nil;
        }
        NSLog(@"Cannot assign %@ on %@", role, name);
        exit(1);
    }
    [self orderFront:nil];
    return self;
}
- (NSString *)output { return output; }
- (void)setKeyboardActive:(BOOL)active {
    keyboard = active;
    // Layer events go directly to the view. Keep AppKit's focus in sync so
    // the AT-SPI bridge can follow the active descendant of a drawn grid.
    NSView *view = [self contentView];
    if (active && [view respondsToSelector:@selector(lumenAccessibilityFocusIndex)] &&
        [view acceptsFirstResponder]) [self makeFirstResponder:view];
    [GSCurrentServer() desktopKeyboard:active forWindow:[self windowNumber] top:-1 left:0];
}
- (void)setTop:(int)top left:(int)left keyboardOnDemand:(BOOL)onDemand {
    keyboard = onDemand;
    [GSCurrentServer() desktopKeyboard:onDemand ? 2 : 0 forWindow:[self windowNumber] top:top left:left];
}
- (void)setTop:(int)top right:(int)right left:(int)left {
    // A zone below -1 keeps the one the layer has.
    [GSCurrentServer() setDesktopMarginTop:top right:right bottom:0 left:left zone:-2 forWindow:[self windowNumber]];
}
- (void)sendEvent:(NSEvent *)event {
    // Each layer owns a single custom view. Avoid AppKit changing the key
    // window when a non-activating panel receives a pointer event.
    NSView *view = [self contentView];
    if ([view respondsToSelector:@selector(consumeLayerEvent:)]) {
        if (![view consumeLayerEvent:event]) [super sendEvent:event];
        return;
    }
    switch ([event type]) {
        case NSKeyDown: if (keyboard) [view keyDown:event]; return;
        case NSKeyUp: return;
        case NSLeftMouseDown: [view mouseDown:event]; return;
        case NSLeftMouseUp: [view mouseUp:event]; return;
        case NSLeftMouseDragged: [view mouseDragged:event]; return;
        case NSRightMouseDown: [view rightMouseDown:event]; return;
        case NSRightMouseUp: [view rightMouseUp:event]; return;
        case NSOtherMouseDown: [view otherMouseDown:event]; return;
        case NSOtherMouseUp: [view otherMouseUp:event]; return;
        case NSScrollWheel: [view scrollWheel:event]; return;
        case NSMouseEntered:
        case NSMouseMoved: [view mouseMoved:event]; return;
        case NSMouseExited: [view mouseExited:event]; return;
        default: [super sendEvent:event];
    }
}
- (BOOL)canBecomeKeyWindow { return keyboard; }
- (BOOL)canBecomeMainWindow { return NO; }
- (int)bufferScale { return bufferScale; }
- (void)layerConfigured:(NSSize)size {
    GSDisplayServer *server = GSCurrentServer();
    int scale = [server respondsToSelector:@selector(desktopBufferScaleForWindow:size:)]
        ? [server desktopBufferScaleForWindow:[self windowNumber] size:size] : 1;
    if (NSEqualSizes(configured, size) && bufferScale == scale) return;
    configured = size;
    BOOL newScale = MAX(1,bufferScale) != scale;
    bufferScale = scale;
    if (!NSEqualSizes([self frame].size, size)) {
        [self setContentSize:size];
    } else if (newScale) {
        // A panel or dock can keep its point size across a scale change.
        // In that case AppKit won't rebuild its Cairo backing store for us.
        [server setWindowdevice:[self windowNumber] forContext:[self graphicsContext]];
        [[self graphicsContext] GSReplaceGState:[self gState]];
    }
    [self display];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LayerConfigured" object:self];
}
- (void)refreshBufferScale {
    if ([self isVisible] && configured.width > 0) [self layerConfigured:configured];
}
- (void)layerEnteredOutput:(NSString *)name {
    [output release];
    output = [name copy];
    [self performSelector:@selector(refreshBufferScale) withObject:nil afterDelay:0];
}
- (void)layerClosed {
    [self performSelector:@selector(close) withObject:nil afterDelay:0];
}
- (void)dealloc {
    [output release];
    [super dealloc];
}
@end

// Compose only the two wallpaper images. Windows and their input regions
// stay live. Never capture another client's surface, even momentarily.
@interface Wallpaper : NSView {
    NSImage *image, *outgoing;
    NSString *effect;
    NSPoint focus;
    LMMotion transition;
}
- (void)setImage:(NSImage *)value reveal:(NSDictionary *)reveal;
@end
@implementation Wallpaper
- (void)finishReveal {
    [outgoing release];
    outgoing = nil;
    [effect release];
    effect = nil;
}
- (void)setImage:(NSImage *)value reveal:(NSDictionary *)reveal {
    // A rapid second choice lands immediately instead of queuing animation
    // or keeping a third full-sized bitmap for an intermediate composite.
    NSString *kind = [reveal objectForKey:@"effect"];
    BOOL animate = image && !outgoing && [kind length] && !LMReducedMotion();
    [self finishReveal];
    if (animate) {
        outgoing = image;
        effect = [kind copy];
        focus = NSMakePoint([[reveal objectForKey:@"x"] doubleValue],
                            1 - [[reveal objectForKey:@"y"] doubleValue]);
        transition.value = 0;
        LMMotionStart(&transition, 1, LMMotionWallpaperReveal, NO);
    } else {
        [image release];
    }
    image = [value retain];
    [self setNeedsDisplay:YES];
}
- (void)paintReveal:(CGFloat)t {
    NSRect area = [self bounds], incoming = area;
    CGFloat w = NSWidth(area), h = NSHeight(area);
    [outgoing drawInRect:area fromRect:NSZeroRect operation:NSCompositeCopy fraction:1];
    if (t <= 0) return;
    [NSGraphicsContext saveGraphicsState];
    CGFloat opacity = 1;
    if ([effect isEqual:@"light"]) {
        CGFloat x = focus.x*w, y = focus.y*h;
        CGFloat r = t*hypot(MAX(x,w-x), MAX(y,h-y));
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x-r,y-r,2*r,2*r)] addClip];
    } else if ([effect isEqual:@"iris"]) {
        // An aperture opening from the middle of the display.
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect((1-t)*w/2,(1-t)*h/2,t*w,t*h)
            xRadius:t*(1-t)*h/2 yRadius:t*(1-t)*h/2] addClip];
    } else if ([effect isEqual:@"curtain"]) {
        NSRectClip(NSMakeRect(0,0,t*w,h));
    } else if ([effect isEqual:@"horizon"]) {
        NSRectClip(NSMakeRect(0,0,w,t*h));
    } else {
        opacity = t;
        if ([effect isEqual:@"drift"]) {
            CGFloat travel = w * .035 * (1-t);
            incoming = NSOffsetRect(NSInsetRect(area,-travel,-travel*h/w),travel,0);
        }
    }
    [image drawInRect:incoming fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:opacity];
    [NSGraphicsContext restoreGraphicsState];
}
- (void)drawRect:(NSRect)rect {
    if (outgoing && !LMReducedMotion() && LMMotionTick(&transition)) {
        [self paintReveal:transition.value];
        NSTimeInterval requested;
        LMRequestFrame(self, &requested);
        return;
    }
    if (outgoing) [self finishReveal];
    if (image) [image drawInRect:[self bounds] fromRect:NSZeroRect operation:NSCompositeCopy fraction:1];
    else {
        [LMRawColor(0x122768) set];
        NSRectFill(rect);
    }
}
- (void)dealloc {
    [self finishReveal];
    [image release];
    [super dealloc];
}
@end

static void centered(NSString *text, NSRect bounds, CGFloat size) {
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(size, YES), NSFontAttributeName, [NSColor whiteColor], NSForegroundColorAttributeName, nil];
    NSSize measured = [text sizeWithAttributes:attrs];
    [text drawAtPoint:NSMakePoint(round(NSMidX(bounds)-measured.width/2),
                                   round(NSMidY(bounds)-measured.height/2)) withAttributes:attrs];
}

@interface DisplayBadge : NSView {
    NSNumber *index;
}
- (id)initWithNumber:(NSNumber *)value;
@end
@implementation DisplayBadge
- (id)initWithNumber:(NSNumber *)value {
    self = [super initWithFrame:NSMakeRect(0,0,190,124)];
    index = [value retain];
    return self;
}
- (void)drawRect:(NSRect)rect {
    [[LMRawColor(0x0e1d3a) colorWithAlphaComponent:.91] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:[self bounds] xRadius:18 yRadius:18] fill];
    centered([index stringValue], NSMakeRect(0,39,190,74), 54);
    centered([(LayerWindow *)[self window] output], NSMakeRect(0,15,190,26), 15);
}
- (void)dealloc {
    [index release];
    [super dealloc];
}
@end

static NSColor *rgba(NSArray *values) {
    return [NSColor colorWithCalibratedRed:[[values objectAtIndex:0] doubleValue]/255
        green:[[values objectAtIndex:1] doubleValue]/255 blue:[[values objectAtIndex:2] doubleValue]/255
        alpha:[[values objectAtIndex:3] doubleValue]];
}

// The settings bridge sends a Pango family, not a PostScript face name.
// Keep LumenKit's exact weights and optical cuts for the desktop default.
static NSFont *overlayFont(NSDictionary *state, CGFloat size, BOOL bold) {
    NSString *family = [state objectForKey:@"font"];
    if ([family length] && ![family isEqual:@"Google Sans Flex"]) {
        NSFont *font = [[NSFontManager sharedFontManager] fontWithFamily:family
            traits:bold ? NSBoldFontMask : 0 weight:bold ? 9 : 5 size:size];
        if (font) return font;
    }
    return LMFont(size, bold);
}

static NSDictionary *shellFont(int size, BOOL bold, NSColor *ink) {
    return [NSDictionary dictionaryWithObjectsAndKeys:LMFont(size, bold), NSFontAttributeName,
            ink, NSForegroundColorAttributeName, nil];
}

static void shellText(NSString *s, NSRect r, NSDictionary *font) {
    if (![s length]) return;
    [LMFit(s, r.size.width, font) drawAtPoint:NSMakePoint(round(r.origin.x),
        round(NSMidY(r)-[s sizeWithAttributes:font].height/2)) withAttributes:font];
}

static void shellRound(NSRect r, NSColor *fill) {
    [fill setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:6 yRadius:6] fill];
}

@interface MediaPill : NSView {
    NSDictionary *state;
    NSImage *icon;
}
- (id)initWithState:(NSDictionary *)message;
@end
@implementation MediaPill
- (id)initWithState:(NSDictionary *)message {
    self = [super initWithFrame:NSMakeRect(0,0,284,74)];
    state = [message retain];
    icon = [LMPhotoMake([message objectForKey:@"data"], 128, NULL) retain];
    return self;
}
- (void)drawRect:(NSRect)rect {
    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds],.5,.5)
                                                         xRadius:23 yRadius:23];
    [[rgba([state objectForKey:@"surface"]) colorWithAlphaComponent:.95] setFill];
    [body fill];
    [rgba([state objectForKey:@"border"]) setStroke];
    [body stroke];
    [icon drawInRect:NSMakeRect(18,21,32,32) fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1];
    NSColor *ink = rgba([state objectForKey:@"ink"]);
    NSColor *muted = rgba([state objectForKey:@"muted"]);
    NSDictionary *small = [NSDictionary dictionaryWithObjectsAndKeys:
        overlayFont(state, 12, NO), NSFontAttributeName,
        muted, NSForegroundColorAttributeName, nil];
    NSDictionary *bold = [NSDictionary dictionaryWithObjectsAndKeys:
        overlayFont(state, 13, YES), NSFontAttributeName, ink, NSForegroundColorAttributeName, nil];
    NSString *value = [state objectForKey:@"value"];
    CGFloat w = ceil([value sizeWithAttributes:small].width);
    [value drawAtPoint:NSMakePoint(266-w,41) withAttributes:small];
    [LMFit([state objectForKey:@"title"], 194-w, bold) drawAtPoint:NSMakePoint(64,40) withAttributes:bold];
    NSNumber *level = [state objectForKey:@"level"];
    if ((id)level == [NSNull null]) {
        [LMFit([state objectForKey:@"subtitle"], 202, small) drawAtPoint:NSMakePoint(64,16) withAttributes:small];
    } else {
        NSRect track = NSMakeRect(64,19,202,7);
        [[ink colorWithAlphaComponent:.14] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:track xRadius:3.5 yRadius:3.5] fill];
        if ([level doubleValue] > 0) {
            track.size.width = MAX(7, round(202*MIN(1, [level doubleValue])));
            [rgba([state objectForKey:@"accent"]) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:track xRadius:3.5 yRadius:3.5] fill];
        }
    }
}
- (void)dealloc {
    [state release];
    [icon release];
    [super dealloc];
}
@end

@interface DockTip : NSView {
    NSString *title;
    CGFloat center;
    BOOL dark;
}
- (id)initWithTitle:(NSString *)text center:(CGFloat)x width:(CGFloat)width;
- (id)initWithTitle:(NSString *)text center:(CGFloat)x width:(CGFloat)width dark:(BOOL)isDark;
@end
@implementation DockTip
- (id)initWithTitle:(NSString *)text center:(CGFloat)x width:(CGFloat)width dark:(BOOL)isDark {
    self = [super initWithFrame:NSMakeRect(0,0,width,40)];
    title = [text copy];
    center = x;
    dark = isDark;
    return self;
}
- (id)initWithTitle:(NSString *)text center:(CGFloat)x width:(CGFloat)width {
    return [self initWithTitle:text center:x width:width dark:LMIsDark()];
}
- (void)drawRect:(NSRect)rect {
    NSRectFillUsingOperation(rect, NSCompositeClear);
    LMAppearance app = LMAppearanceCurrent();
    app.dark = dark;
    LMPalette p = LMPaletteForAppearance(app);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(13, YES), NSFontAttributeName, LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
    CGFloat available = self.bounds.size.width;
    NSString *label = LMFit(title, MIN(280, MAX(24, available - 36)), attrs);
    CGFloat width = ceil([label sizeWithAttributes:attrs].width) + 24;
    CGFloat left = MAX(6, MIN(available - width - 6, round(center - width / 2)));
    NSRect box = NSMakeRect(left + 0.5, 6.5, MAX(12, width - 1.0), 29.0);
    NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:box xRadius:10 yRadius:10];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
    [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:dark ? 0.34 : 0.18]];
    [shadow setShadowOffset:NSMakeSize(0, -2)];
    [shadow setShadowBlurRadius:6];
    [shadow set];
    [[LMRawColor(p.controlBg) colorWithAlphaComponent:0.96] setFill];
    [pill fill];
    [NSGraphicsContext restoreGraphicsState];
    [LMRawColor(p.border) setStroke];
    [pill setLineWidth:1.0];
    [pill stroke];
    NSSize measured = [label sizeWithAttributes:attrs];
    [label drawAtPoint:NSMakePoint(round(NSMidX(box) - measured.width / 2),
                                   round(NSMidY(box) - measured.height / 2))
        withAttributes:attrs];
}
- (void)dealloc {
    [title release];
    [super dealloc];
}
@end

// GNUstep's systemUptime reports whole seconds. Animations need subsecond
// elapsed time independent of wall-clock adjustments.
static double animationTime(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return now.tv_sec + now.tv_nsec * 1e-9;
}

#import "../kit/LumenAccessibleCollection.h"
#import "../kit/LumenMeter.inc"
#include "NativeLevel.inc"
#include "NativeDock.inc"
#include "NativeControls.inc"
#include "NativePowerControls.inc"
#include "NativeConnectivity.inc"
#include "NativePanel.inc"
#include "NativeCalendar.inc"
#include "NativeQuickSettings.inc"
// IME preedit belongs to the view. Only complete commits reach search.
static BOOL appendSearchText(NSMutableString *query, NSString *text, NSUInteger limit) {
    if (![text length] || [query length] + [text length] > limit ||
        [text rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location != NSNotFound)
        return NO;
    [query appendString:text];
    return YES;
}
// Draw the end of a long query and keep the IME's uncommitted range distinct.
// GNUstep's string drawing does not substitute a face for missing glyphs.
static void drawSearchText(NSString *query, NSString *marked, NSRect box, NSDictionary *attrs) {
    NSString *text = [marked length] ? [query stringByAppendingString:marked] : query;
    NSMutableAttributedString *line = [[[NSMutableAttributedString alloc]
        initWithString:text attributes:attrs] autorelease];
    NSFont *base = [attrs objectForKey:NSFontAttributeName];
    NSCharacterSet *coverage = [base coveredCharacterSet];
    NSFont *fallback = nil;
    for (NSUInteger i = 0; i < [text length];) {
        NSRange range = [text rangeOfComposedCharacterSequenceAtIndex:i];
        unichar ch = [text characterAtIndex:i];
        if (![coverage characterIsMember:ch]) {
            if (![[fallback coveredCharacterSet] characterIsMember:ch]) {
                fallback = nil;
                for (NSString *name in [NSArray arrayWithObjects:@"DejaVuSans", @"NotoSansCJKsc-Regular",
                        @"NotoSansCJKjp-Regular", @"NotoSansCJKkr-Regular", @"DroidSansFallback", nil]) {
                    NSFont *face = [NSFont fontWithName:name size:[base pointSize]];
                    if ([[face coveredCharacterSet] characterIsMember:ch]) { fallback = face; break; }
                }
            }
            if (fallback) [line addAttribute:NSFontAttributeName value:fallback range:range];
        }
        i = NSMaxRange(range);
    }
    if ([marked length])
        [line addAttribute:NSUnderlineStyleAttributeName value:[NSNumber numberWithInt:1] range:NSMakeRange([query length], [marked length])];
    NSSize size = [line size];
    CGFloat x = round(MIN(NSMinX(box), NSMaxX(box)-size.width-2));
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(box);
    [line drawAtPoint:NSMakePoint(x, round(NSMidY(box)-size.height/2))];
    [[attrs objectForKey:NSForegroundColorAttributeName] setFill];
    NSRectFill(NSMakeRect(round(x+size.width), round(NSMidY(box)-[base pointSize]/2), 1, [base pointSize]));
    [NSGraphicsContext restoreGraphicsState];
}
#include "NativeLauncher.inc"
#include "NativeDialogs.inc"
#include "NativeTablet.inc"
#include "NativeOSK.inc"

@interface Shell : NSObject {
    NativeLauncher *launcher;
    DockContextMenu *dockMenu;
    DockStackController *dockStack;
    PairRenameController *pairRename;
    NativePanel *panel;
    NativeControls *controls;
    PowerControls *power;
    CalendarControls *calendar;
    CastControls *casting;
    BluetoothControls *bluetooth;
    NetworkControls *network;
    QuickSettingsControls *quickSettings;
    WorkspaceControls *workspaces;
    PrivacyControls *privacy;
    DictationPillController *dictation;
    CaptionsBarController *captions;
    OSKController *osk;
    NativeDialogs *dialogs;
    NSMutableDictionary *walls, *docks, *dockHandles, *badges;
    NSDictionary *dockState;
    LayerWindow *osd, *tabletHandle, *navigationPull;
}
@end
@implementation Shell
- (int)tabletClearance:(NSString *)name {
    return name && [name isEqual:[tabletHandle output]] ? TabletHandleHeight : 0;
}
- (int)dockBottomMargin:(NSString *)name {
    // A docked keyboard already reserves the handle below its keys.
    NSDictionary *layout = [[dockState objectForKey:@"layouts"] objectForKey:name];
    if (number(layout, @"keyboard")) return LMSizeDockMargin;
    return MAX(LMSizeDockMargin, [self tabletClearance:name]);
}
- (NSSize)keyboardRoom:(NSString *)name {
    LayerWindow *wall = [walls objectForKey:name];
    if (!wall) return NSZeroSize;
    NSSize size = [wall frame].size;
    size.height -= LMSizePanel + [self tabletClearance:name];
    LayerWindow *dock = [docks objectForKey:name];
    Dock *bar = (Dock *)[dock contentView];
    if (bar && ![bar dodge]) {
        if ([bar edge] == DockBottom)
            size.height -= NSHeight([dock frame]) + [self dockBottomMargin:name] - [self tabletClearance:name];
        else size.width -= NSWidth([dock frame]);
    }
    return size;
}
- (void)showDockHandle:(NSString *)name model:(NSDictionary *)model {
    LayerWindow *current = [dockHandles objectForKey:name];
    BOOL visible = number(model, @"handle");
    DockEdge edge = dockEdge(model);
    int bottom = edge == DockBottom ? [self tabletClearance:name] : 0;
    if (visible && current && [(DockHandle *)[current contentView] edge] == edge) {
        [(DockHandle *)[current contentView] updateAppearance:model];
        return;
    }
    [current close];
    [dockHandles removeObjectForKey:name];
    if (!visible) return;
    DockHandle *view = [[DockHandle alloc] initWithState:model];
    LayerWindow *handle = [[LayerWindow alloc] initOn:name view:view role:@"lumenstep-dock-handle"
        layer:Overlay anchors:edge == DockBottom ? BottomEdge : edge == DockLeft ? LeftEdge : RightEdge
        zone:0 bottom:bottom];
    if (handle) {
        [dockHandles setObject:handle forKey:name];
        LMAccessibilityCollectionDidChange(view);
        [handle release];
    }
    [view release];
}
- (void)showDock:(NSString *)name {
    if (!dockState) return;
    LayerWindow *wall = [walls objectForKey:name];
    if (!wall || [wall frame].size.width < 3) return;
    NSDictionary *layout = [[dockState objectForKey:@"layouts"] objectForKey:name];
    if (!layout) return;
    NSMutableDictionary *model = [NSMutableDictionary dictionaryWithDictionary:dockState];
    [model removeObjectForKey:@"layouts"];
    [model addEntriesFromDictionary:layout];
    Dock *view = [[Dock alloc] initWithState:model];
    DockEdge edge = [view edge];
    BOOL dodge = number(model, @"dodge");
    BOOL handle = number(model, @"handle");
    BOOL appsOnly = number(model, @"appsOnly");
    // labwc adds the bottom margin to the positive exclusive zone. At a side, zero
    // reserves nothing and still leaves the panel its room.
    int zone = edge == DockBottom ? (dodge ? (handle ? 0 : -1) : appsOnly ? 0 : NSHeight([view frame]))
                                 : (dodge ? 0 : NSWidth([view frame]));
    LayerWindow *current = [docks objectForKey:name];
    int bottom = edge == DockBottom ? [self dockBottomMargin:name] : 0;
    // The compositor decides how long a Dock at a side is.
    if (current && edge != DockBottom)
        [view setFrameSize:NSMakeSize(NSWidth([view frame]), NSHeight([current frame]))];
    if (current && NSEqualSizes([current frame].size, [view frame].size) &&
        [(Dock *)[current contentView] dodge] == dodge && [(Dock *)[current contentView] appsOnly] == appsOnly &&
        (!![dockHandles objectForKey:name] == handle) && [(Dock *)[current contentView] edge] == edge) {
        if (edge == DockBottom)
            [GSCurrentServer() setDesktopMarginTop:0 right:0 bottom:bottom left:0 zone:-2
                forWindow:[current windowNumber]];
        [self showDockHandle:name model:model];
        [view continueMotionFrom:(Dock *)[current contentView]];
        [current setContentView:view];
        [current display];
        LMAccessibilityCollectionDidChange(view);
        [view release];
        return;
    }
    if (![[GSCurrentServer() desktopOutputs] containsObject:name]) {
        [view release];
        return;
    }
    if (current && [(Dock *)[current contentView] edge] == edge)
        [view continueMotionFrom:(Dock *)[current contentView]];
    [current close];
    [docks removeObjectForKey:name];
    LayerWindow *dock = [[LayerWindow alloc] initOn:name view:view role:@"lumenstep-dock"
        layer:dodge ? Overlay : Top
        anchors:edge == DockBottom ? BottomEdge : TopEdge | BottomEdge | (edge == DockLeft ? LeftEdge : RightEdge)
        zone:zone bottom:bottom];
    if (dock) {
        [dock setAcceptsMouseMovedEvents:YES];
        [docks setObject:dock forKey:name];
        LMAccessibilityCollectionDidChange(view);
        [dock release];
    }
    [self showDockHandle:name model:model];
    [osk updateRoom:[self keyboardRoom:name] onOutput:name];
    [view release];
}
- (void)updateTabletClearance:(NSString *)name {
    LayerWindow *dock = [docks objectForKey:name];
    if (dock && [(Dock *)[dock contentView] edge] == DockBottom)
        [GSCurrentServer() setDesktopMarginTop:0 right:0 bottom:[self dockBottomMargin:name]
            left:0 zone:-2 forWindow:[dock windowNumber]];
    LayerWindow *handle = [dockHandles objectForKey:name];
    if (handle && [(DockHandle *)[handle contentView] edge] == DockBottom)
        [GSCurrentServer() setDesktopMarginTop:0 right:0 bottom:[self tabletClearance:name]
            left:0 zone:-2 forWindow:[handle windowNumber]];
    [osk updateRoom:[self keyboardRoom:name] onOutput:name];
}
- (void)showTabletHandle:(NSString *)name {
    NSString *previous = [[[tabletHandle output] retain] autorelease];
    if ([previous isEqual:name]) return;
    [(TabletHandle *)[tabletHandle contentView] endPull];
    [tabletHandle close];
    [tabletHandle release];
    tabletHandle = nil;
    if ([name length] && [walls objectForKey:name]) {
        TabletHandle *view = [[TabletHandle alloc] init];
        tabletHandle = [[LayerWindow alloc] initOn:name view:view role:@"lumenstep-tablet-navigation"
            layer:Overlay anchors:BottomEdge zone:-1 bottom:0];
        if (tabletHandle) LMAccessibilityCollectionDidChange(view);
        [view release];
    }
    [osk setTabletClearance:tabletHandle ? TabletHandleHeight : 0 onOutput:[tabletHandle output]];
    if (previous) [self updateTabletClearance:previous];
    if (tabletHandle) [self updateTabletClearance:name];
}
- (void)configured:(NSNotification *)note {
    LayerWindow *window = [note object];
    if ([[window contentView] isKindOfClass:[Dock class]]) {
        // A docked keyboard also takes room from a Dock at a side; slots scale down and scroll cleanly.
        if ([(Dock *)[window contentView] edge] != DockBottom)
            sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"launcherDockRoom", @"kind", [window output], @"output",
                [NSNumber numberWithInt:NSHeight([window frame])], @"length", nil]);
        return;
    }
    if (![[window contentView] isKindOfClass:[Wallpaper class]]) return;
    NSSize size = [window frame].size;
    [osk updateRoom:[self keyboardRoom:[window output]] onOutput:[window output]];
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"size", @"kind", [window output], @"output",
        [NSNumber numberWithInt:[window bufferScale]], @"scale",
        [NSNumber numberWithInt:size.width], @"width", [NSNumber numberWithInt:size.height], @"height", nil]);
    [self performSelector:@selector(showDock:) withObject:[window output] afterDelay:0];
}
- (void)syncOutputs {
    NSArray *outputs = [GSCurrentServer() desktopOutputs];
    if (tabletHandle && ![outputs containsObject:[tabletHandle output]]) [self showTabletHandle:nil];
    for (NSString *name in [walls allKeys]) {
        if (![outputs containsObject:name]) {
            for (NSMutableDictionary *table in [NSArray arrayWithObjects:walls, docks, dockHandles, badges, nil]) {
                [[table objectForKey:name] close];
                [table removeObjectForKey:name];
            }
            sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"removed", @"kind", name, @"output", nil]);
        }
    }
    for (NSString *name in outputs) {
        if ([walls objectForKey:name]) continue;
        Wallpaper *wall = [[Wallpaper alloc] initWithFrame:NSMakeRect(0,0,2,2)];
        LayerWindow *win = [[LayerWindow alloc] initOn:name view:wall role:@"lumenstep-background"
                                                layer:Background anchors:AllEdges zone:-1 bottom:0];
        if (win) {
            [walls setObject:win forKey:name];
            [win release];
        }
        [wall release];
    }
    for (NSWindow *window in [NSApp windows])
        if ([window isKindOfClass:[LayerWindow class]]) [(LayerWindow *)window refreshBufferScale];
    [launcher syncOutputs:walls];
    [dockMenu syncOutputs:walls];
    [dockStack syncOutputs:walls];
    [pairRename syncOutputs:walls];
    [panel syncOutputs:walls];
    [controls syncOutputs:walls];
    [power syncOutputs:walls];
    [calendar syncOutputs:walls];
    [bluetooth syncOutputs:walls];
    [network syncOutputs:walls];
    [quickSettings syncOutputs:walls];
    [casting syncOutputs:walls];
    [workspaces syncOutputs:walls];
    [privacy syncOutputs:walls];
    [dictation syncOutputs:walls];
    [captions syncOutputs:walls];
    [dialogs syncOutputs:walls];
}
- (void)outputsChanged:(NSNotification *)note {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(syncOutputs) object:nil];
    [self performSelector:@selector(syncOutputs) withObject:nil afterDelay:0];
}
- (void)hideBadges {
    for (LayerWindow *badge in [badges allValues]) [badge close];
    [badges removeAllObjects];
}
- (void)identify:(NSDictionary *)numbers {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideBadges) object:nil];
    [self hideBadges];
    for (NSString *name in walls) {
        NSNumber *value = [numbers objectForKey:name];
        if (!value) continue;
        DisplayBadge *badge = [[DisplayBadge alloc] initWithNumber:value];
        LayerWindow *win = [[LayerWindow alloc] initOn:name view:badge role:@"lumenstep-identify"
            layer:Overlay anchors:0 zone:-1 bottom:0];
        if (win) {
            [badges setObject:win forKey:name];
            [win release];
        }
        [badge release];
    }
    if ([badges count])
        [self performSelector:@selector(hideBadges) withObject:nil afterDelay:3];
}
- (void)hideOSD {
    [osd close];
    [osd release];
    osd = nil;
}
- (void)showOSD:(NSDictionary *)message {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideOSD) object:nil];
    MediaPill *view = [[MediaPill alloc] initWithState:message];
    if (osd && [osd isVisible]) {
        [osd setContentView:view];
        [osd display];
    } else {
        [self hideOSD];
        osd = [[LayerWindow alloc] initOn:nil view:view role:@"lumenstep-osd"
            layer:Overlay anchors:BottomEdge zone:-1 bottom:104];
    }
    [view release];
    if (osd)
        [self performSelector:@selector(hideOSD) withObject:nil afterDelay:number(message, @"timeout")/1000.0];
}
- (void)receive:(NSDictionary *)message {
    NSString *kind = [message objectForKey:@"kind"];
    if ([kind isEqual:@"ping"]) {
        sendEvent([NSDictionary dictionaryWithObject:@"pong" forKey:@"kind"]);
    } else if ([kind isEqual:@"dockStack"]) {
        if (number(message, @"present")) {
            [launcher close];
            [dockMenu close];
            for (LayerWindow *dock in [docks allValues]) [(Dock *)[dock contentView] releaseFocus];
            [panel close];
            [controls close:@"dismiss"];
            [power close:@"dismiss"];
            [calendar close:@"dismiss"];
            [bluetooth close:@"dismiss"];
            [network close:@"dismiss"];
            [quickSettings close:@"dismiss"];
            [workspaces close:@"dismiss"];
            [privacy close:@"dismiss"];
        }
        [dockStack receive:message];
    } else if ([kind isEqual:@"launcherMenu"]) {
        if (number(message, @"show")) {
            [launcher close];
            [dockStack close:YES];
            for (LayerWindow *dock in [docks allValues]) [(Dock *)[dock contentView] releaseFocus];
        }
        [dockMenu receive:message];
    } else if ([kind isEqual:@"launcherPairRename"]) {
        if (number(message, @"show")) {
            [launcher close];
            [dockMenu close];
            [dockStack close:YES];
            for (LayerWindow *dock in [docks allValues]) [(Dock *)[dock contentView] releaseFocus];
        }
        [pairRename receive:message];
    } else if ([kind isEqual:@"launcherHide"]) {
        [launcher close];
        [dockMenu close];
        [pairRename close];
    } else if ([kind hasPrefix:@"launcher"]) {
        if (number(message, @"show")) {
            [dockMenu close];
            [dockStack close:YES];
            for (LayerWindow *dock in [docks allValues]) [(Dock *)[dock contentView] releaseFocus];
        }
        [launcher receive:message];
    } else if ([kind isEqual:@"panelDismiss"]) {
        [dockMenu close];
        [dockStack close:YES];
        [pairRename close];
        [panel close];
        [controls close:@"dismiss"];
        [power close:@"dismiss"];
        [calendar close:@"dismiss"];
        [casting close:@"dismiss"];
        [bluetooth close:@"dismiss"];
        [network close:@"dismiss"];
        [quickSettings close:@"dismiss"];
        [workspaces close:@"dismiss"];
        [privacy close:@"dismiss"];
    } else if ([kind hasPrefix:@"panel"]) {
        [panel receive:message];
    } else if ([kind isEqual:@"quickSettingsControls"]) {
        if (number(message, @"present")) {
            [panel close];
            [controls close:@"dismiss"];
            [power close:@"dismiss"];
            [calendar close:@"dismiss"];
            [casting close:@"dismiss"];
            [bluetooth close:@"dismiss"];
            [network close:@"dismiss"];
            [workspaces close:@"dismiss"];
            [privacy close:@"dismiss"];
        }
        if (!quickSettings) quickSettings = [QuickSettingsControls new];
        [quickSettings receive:message];
    } else if ([kind isEqual:@"powerControls"]) {
        if (number(message, @"present")) {
            [panel close];
            [controls close:@"dismiss"];
            [calendar close:@"dismiss"];
            [casting close:@"dismiss"];
            [bluetooth close:@"dismiss"];
            [network close:@"dismiss"];
            [quickSettings close:@"dismiss"];
            [workspaces close:@"dismiss"];
            [privacy close:@"dismiss"];
        }
        if (!power) power = [PowerControls new];
        [power receive:message];
    } else if ([kind isEqual:@"calendarControls"]) {
        if (number(message, @"present")) {
            [panel close];
            [controls close:@"dismiss"];
            [power close:@"dismiss"];
            [casting close:@"dismiss"];
            [bluetooth close:@"dismiss"];
            [network close:@"dismiss"];
            [quickSettings close:@"dismiss"];
            [workspaces close:@"dismiss"];
            [privacy close:@"dismiss"];
        }
        if (!calendar) calendar = [CalendarControls new];
        [calendar receive:message];
    } else if ([kind isEqual:@"castingControls"]) {
        if (number(message, @"present")) {
            [panel close];
            [controls close:@"dismiss"];
            [power close:@"dismiss"];
            [calendar close:@"dismiss"];
            [bluetooth close:@"dismiss"];
            [network close:@"dismiss"];
            [quickSettings close:@"dismiss"];
            [workspaces close:@"dismiss"];
            [privacy close:@"dismiss"];
        }
        if (!casting) casting = [CastControls new];
        [casting receive:message];
    } else if ([kind isEqual:@"bluetoothControls"]) {
        if (number(message, @"present")) {
            [panel close];
            [controls close:@"dismiss"];
            [power close:@"dismiss"];
            [calendar close:@"dismiss"];
            [casting close:@"dismiss"];
            [network close:@"dismiss"];
            [quickSettings close:@"dismiss"];
            [workspaces close:@"dismiss"];
            [privacy close:@"dismiss"];
        }
        if (!bluetooth) bluetooth = [BluetoothControls new];
        [bluetooth receive:message];
    } else if ([kind isEqual:@"networkControls"]) {
        if (number(message, @"present")) {
            [panel close];
            [controls close:@"dismiss"];
            [power close:@"dismiss"];
            [calendar close:@"dismiss"];
            [casting close:@"dismiss"];
            [bluetooth close:@"dismiss"];
            [quickSettings close:@"dismiss"];
            [workspaces close:@"dismiss"];
            [privacy close:@"dismiss"];
        }
        if (!network) network = [NetworkControls new];
        [network receive:message];
    } else if ([kind isEqual:@"workspaceControls"]) {
        if (number(message, @"present")) {
            [panel close];
            [controls close:@"dismiss"];
            [power close:@"dismiss"];
            [calendar close:@"dismiss"];
            [casting close:@"dismiss"];
            [bluetooth close:@"dismiss"];
            [network close:@"dismiss"];
            [quickSettings close:@"dismiss"];
            [privacy close:@"dismiss"];
        }
        if (!workspaces) workspaces = [WorkspaceControls new];
        [workspaces receive:message];
    } else if ([kind isEqual:@"privacyControls"]) {
        if (number(message, @"present")) {
            [panel close];
            [controls close:@"dismiss"];
            [power close:@"dismiss"];
            [calendar close:@"dismiss"];
            [casting close:@"dismiss"];
            [bluetooth close:@"dismiss"];
            [network close:@"dismiss"];
            [quickSettings close:@"dismiss"];
            [workspaces close:@"dismiss"];
        }
        if (!privacy) privacy = [PrivacyControls new];
        [privacy receive:message];
    } else if ([kind isEqual:@"dictationPill"]) {
        if (!dictation) dictation = [DictationPillController new];
        [dictation receive:message];
    } else if ([kind isEqual:@"captionsBar"]) {
        if (!captions) captions = [CaptionsBarController new];
        [captions receive:message];
    } else if ([kind isEqual:@"navigationPull"]) {
        NSString *output = [message objectForKey:@"output"];
        if (![output isEqual:[navigationPull output]]) {
            [navigationPull close];
            [navigationPull release];
            navigationPull = nil;
        }
        if (output && !navigationPull)
            navigationPull = [TabletPull newOn:output bottom:LMSizeDockSlot + LMSizeDockMargin];
        [dialogs setOverviewNavigating:navigationPull != nil];
        TabletPull *pull = (TabletPull *)[navigationPull contentView];
        if ([message objectForKey:@"rows"]) [pull load:message];
        CGFloat distance = [[message objectForKey:@"distance"] doubleValue];
        int level = number(message, @"level");
        TabletAction action = level == 1 ? TabletWindows : level == 2 ? TabletOverview : TabletHome;
        CGFloat rise = MIN(distance, LMNavigationDistance);
        if (number(message, @"down")) rise = LMNavigationDistance - rise;
        [pull track:action dx:0 dy:rise armed:number(message, @"armed")];
    } else if ([kind isEqual:@"tabletPull"]) {
        [(TabletHandle *)[tabletHandle contentView] receivePull:message];
    } else if ([kind isEqual:@"tabletHandle"]) {
        [self showTabletHandle:[message objectForKey:@"output"]];
    } else if ([kind isEqual:@"oskState"]) {
        if (!osk) osk = [OSKController new];
        NSString *output = [message objectForKey:@"output"] ?: @"";
        [osk setTabletClearance:[self tabletClearance:output] onOutput:output];
        [osk receive:message room:[self keyboardRoom:output]];
    } else if ([kind isEqual:@"mediaControls"] || [kind isEqual:@"controlCapture"]) {
        if (![message objectForKey:@"peak"]) {
            [panel hideHints];
            [power close:@"dismiss"];
            [calendar close:@"dismiss"];
            [casting close:@"dismiss"];
            [bluetooth close:@"dismiss"];
            [network close:@"dismiss"];
            [quickSettings close:@"dismiss"];
            [workspaces close:@"dismiss"];
            [privacy close:@"dismiss"];
        }
        [controls receive:message];
    } else if ([kind hasPrefix:@"dialog"]) {
        [dialogs receive:message];
    } else if ([kind isEqual:@"wallpaper"]) {
        LayerWindow *wall = [walls objectForKey:[message objectForKey:@"output"]];
        if (!wall || (number(message, @"scale") && number(message, @"scale") != [wall bufferScale]) ||
            !NSEqualSizes([wall frame].size,
                NSMakeSize(number(message, @"width"), number(message, @"height")))) return;
        NSImage *image = [[NSImage alloc] initWithData:[message objectForKey:@"data"]];
        if (!image) exit(1);
        [(Wallpaper *)[wall contentView] setImage:image reveal:[message objectForKey:@"reveal"]];
        [image release];
    } else if ([kind isEqual:@"dockFocus"]) {
        for (LayerWindow *other in [docks allValues]) [(Dock *)[other contentView] releaseFocus];
        [launcher close];
        [dockMenu close];
        [dockStack close:YES];
        sendEvent([NSDictionary dictionaryWithObject:@"launcherClosed" forKey:@"kind"]);
        LayerWindow *dock = [docks objectForKey:[message objectForKey:@"output"]];
        [(Dock *)[dock contentView] focusSlot:0];
    } else if ([kind isEqual:@"dockDropHighlight"]) {
        NSString *target = [message objectForKey:@"target"] ?: @"";
        NSString *outName = [message objectForKey:@"output"] ?: @"";
        for (NSString *name in docks) {
            LayerWindow *dock = [docks objectForKey:name];
            NSString *use = (![outName length] || [name isEqual:outName]) ? target : @"";
            [(Dock *)[dock contentView] setExternalDropHighlight:use];
        }
    } else if ([kind isEqual:@"dock"]) {
        [dockState release];
        dockState = [message retain];
        for (NSString *name in walls) [self showDock:name];
    } else if ([kind isEqual:@"osd"]) {
        [self showOSD:message];
    } else if ([kind isEqual:@"identify"]) {
        [self identify:[message objectForKey:@"numbers"]];
    }
}
// JSON lines followed by exactly 'length' bytes of artwork. Keep framing
// and blocking I/O off AppKit's event thread. EOF means the owner exited.
- (void)listen {
    char *line = NULL;
    size_t capacity = 0;
    ssize_t n;
    while ((n = getline(&line, &capacity, stdin)) > 0) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        NSData *json = [NSData dataWithBytesNoCopy:line length:n freeWhenDone:NO];
        NSMutableDictionary *message = [NSJSONSerialization JSONObjectWithData:json
            options:NSJSONReadingMutableContainers error:NULL];
        int length = number(message, @"length");
        if (!message || length < 0 || length > 192*1024*1024) exit(1);
        if (length) {
            NSMutableData *data = [NSMutableData dataWithLength:length];
            if (fread([data mutableBytes], 1, length, stdin) != length) exit(1);
            [message setObject:data forKey:@"data"];
        }
        [self performSelectorOnMainThread:@selector(receive:) withObject:message waitUntilDone:YES];
        [pool drain];
    }
    _exit(0);
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    if (![GSCurrentServer() respondsToSelector:@selector(desktopOutputs)] ||
        ![[GSCurrentServer() desktopOutputs] count]) exit(1);
    launcher = [NativeLauncher new];
    dockMenu = [DockContextMenu new];
    dockStack = [DockStackController new];
    pairRename = [PairRenameController new];
    panel = [NativePanel new];
    controls = [NativeControls new];
    dialogs = [NativeDialogs new];
    walls = [NSMutableDictionary new];
    docks = [NSMutableDictionary new];
    dockHandles = [NSMutableDictionary new];
    badges = [NSMutableDictionary new];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(outputsChanged:)
        name:@"GSDesktopOutputsChanged" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(configured:)
        name:@"LayerConfigured" object:nil];
    [self syncOutputs];
    [NSThread detachNewThreadSelector:@selector(listen) toTarget:self withObject:nil];
}
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    setenv("LUMEN_LAYER_CLIENT", "1", 1);
    [NSApplication sharedApplication];
    Shell *shell = [Shell new];
    [NSApp setDelegate:shell];
    [NSApp run];
    [shell release];
    [pool drain];
    return 0;
}
