// SPDX-License-Identifier: GPL-2.0-or-later
// LumenWidgets: standalone native GNUstep AppKit / LumenKit Wayland widget host
// (per-widget BOTTOM / OVERLAY layer surfaces) + Browse & Create My Widget Studio.
#define _GNU_SOURCE
#import "../kit/LumenUtility.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenIcons.h"
#import "../kit/LumenChart.h"
#import "../kit/LumenChoice.h"
#import "../kit/LumenMenu.h"
#import "../kit/LumenScroll.inc"
#import <GNUstepGUI/GSDisplayServer.h>
#import <GNUstepGUI/GSTheme.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

@interface GSDisplayServer (DesktopLayers)
- (NSArray *)desktopOutputs;
- (int)desktopBufferScaleForWindow:(int)win size:(NSSize)size;
- (void)desktopKeyboard:(unsigned)mode forWindow:(int)win top:(int)top left:(int)left;
- (BOOL)setDesktopLayer:(unsigned)layer forWindow:(int)win output:(NSString *)name
              namespace:(NSString *)space anchors:(unsigned)anchors
                   size:(NSSize)size zone:(int)zone bottom:(int)margin
           clickThrough:(BOOL)pass;
@end

enum {
    LMWLayerBackground = 0,
    LMWLayerBottom = 1,
    LMWLayerTop = 2,
    LMWLayerOverlay = 3,
    LMWAnchorTopLeft = 5, // TOP (1) | LEFT (4)
};

static NSString *wStr(NSDictionary *d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return @"";
    id v = [d objectForKey:key];
    if ([v isKindOfClass:[NSString class]]) return (NSString *)v;
    if ([v respondsToSelector:@selector(stringValue)]) return [v stringValue];
    return @"";
}

static BOOL wBool(NSDictionary *d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return NO;
    id v = [d objectForKey:key];
    return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : NO;
}

static NSInteger wInt(NSDictionary *d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return 0;
    id v = [d objectForKey:key];
    return [v respondsToSelector:@selector(integerValue)] ? [v integerValue] : 0;
}

static double wDouble(NSDictionary *d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return 0.0;
    id v = [d objectForKey:key];
    return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : 0.0;
}

static NSArray *wArr(NSDictionary *d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return [NSArray array];
    id v = [d objectForKey:key];
    return [v isKindOfClass:[NSArray class]] ? (NSArray *)v : [NSArray array];
}

static NSDictionary *wSub(NSDictionary *d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return nil;
    id v = [d objectForKey:key];
    return [v isKindOfClass:[NSDictionary class]] ? (NSDictionary *)v : nil;
}

static NSRect wFrame(NSDictionary *node) {
    NSDictionary *fr = wSub(node, @"frame");
    if (!fr) return NSZeroRect;
    return NSMakeRect(wDouble(fr, @"x"), wDouble(fr, @"y"), wDouble(fr, @"w"), wDouble(fr, @"h"));
}

static NSColor *wToneColor(NSString *tone, LMPalette pal) {
    if ([tone isEqualToString:@"secondary"]) return LMRawColor(pal.muted);
    if ([tone isEqualToString:@"accent"]) return LMRawColor(pal.accentText);
    if ([tone isEqualToString:@"success"]) return LMRawColor(pal.success);
    if ([tone isEqualToString:@"warning"]) return LMRawColor(pal.warning);
    if ([tone isEqualToString:@"danger"]) return LMRawColor(pal.critical);
    return LMRawColor(pal.ink);
}

// Tabular text centered on midY and fitted to maxWidth. align: 0 left, 0.5 center, 1 right of x.
static void wDrawTabular(NSString *text, CGFloat x, CGFloat midY, CGFloat maxWidth, CGFloat align,
                         CGFloat fontSize, int weight, NSColor *color) {
    if (![text length] || maxWidth <= 0) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(fontSize, weight), NSFontAttributeName, color, NSForegroundColorAttributeName, nil];
    text = LMFitTabular(text, maxWidth, attrs);
    NSSize size = LMMeasureTabularString(text, attrs);
    LMDrawTabularString(text, NSMakePoint(x - align * size.width, midY - size.height / 2), attrs);
}

// The shared track is lighter than the recessed light card and disappears on it. Blend toward
// the outline instead. Matches 'track' in _palette_colors in widgets.py.
static NSColor *wTrackColor(LMPalette pal) {
    return pal.dark ? LMRawColor(pal.border) : [LMRawColor(pal.outline) colorWithAlphaComponent:0.40];
}

// Degrees run clockwise from 3 o'clock in a flipped view, as in the solver and in Cairo.
static void wStrokeBand(NSPoint center, CGFloat radius, CGFloat start, CGFloat sweep, CGFloat width, NSColor *color) {
    NSBezierPath *band = sweep >= 360.0
        ? [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(center.x - radius, center.y - radius, radius * 2, radius * 2)]
        : [NSBezierPath bezierPath];
    if (sweep < 360.0)
        [band appendBezierPathWithArcWithCenter:center radius:radius startAngle:start endAngle:start + sweep clockwise:NO];
    [band setLineWidth:width];
    [band setLineCapStyle:NSRoundLineCapStyle];
    [color setStroke];
    [band stroke];
}

static LMIcon wSymbolToIcon(NSString *sym) {
    if ([sym isEqualToString:@"folder"]) return LMIconFolder;
    if ([sym isEqualToString:@"plus"]) return LMIconPlus;
    if ([sym isEqualToString:@"minus"]) return LMIconMinus;
    if ([sym isEqualToString:@"refresh"]) return LMIconRefresh;
    if ([sym isEqualToString:@"check"]) return LMIconCheck;
    if ([sym isEqualToString:@"play"]) return LMIconPlay;
    if ([sym isEqualToString:@"pause"]) return LMIconStop;
    if ([sym isEqualToString:@"bookmark"] || [sym isEqualToString:@"pin"]) return LMIconPin;
    if ([sym isEqualToString:@"disk"]) return LMIconDrive;
    if ([sym isEqualToString:@"drop"]) return LMIconDown;
    if ([sym isEqualToString:@"list"] || [sym isEqualToString:@"calendar"]) return LMIconList;
    if ([sym isEqualToString:@"chart"]) return LMIconSliders;
    if ([sym isEqualToString:@"mail"] || [sym isEqualToString:@"document"]) return LMIconDocument;
    return LMIconInfo;
}

static void wDrawCustomSymbol(NSString *sym, NSRect r, NSColor *color, BOOL rtl) {
    if ([sym isEqualToString:@"star"] || [sym isEqualToString:@"sparkle"]) {
        [NSGraphicsContext saveGraphicsState];
        [color setFill];
        CGFloat cx = NSMidX(r), cy = NSMidY(r), rad = MIN(NSWidth(r), NSHeight(r)) * 0.44;
        CGFloat k = rad * 0.22;
        NSBezierPath *p = [NSBezierPath bezierPath];
        [p moveToPoint:NSMakePoint(cx, cy - rad)];
        [p curveToPoint:NSMakePoint(cx + rad, cy) controlPoint1:NSMakePoint(cx + k, cy - k) controlPoint2:NSMakePoint(cx + k, cy - k)];
        [p curveToPoint:NSMakePoint(cx, cy + rad) controlPoint1:NSMakePoint(cx + k, cy + k) controlPoint2:NSMakePoint(cx + k, cy + k)];
        [p curveToPoint:NSMakePoint(cx - rad, cy) controlPoint1:NSMakePoint(cx - k, cy + k) controlPoint2:NSMakePoint(cx - k, cy + k)];
        [p curveToPoint:NSMakePoint(cx, cy - rad) controlPoint1:NSMakePoint(cx - k, cy - k) controlPoint2:NSMakePoint(cx - k, cy - k)];
        [p closePath];
        [p fill];
        [NSGraphicsContext restoreGraphicsState];
        return;
    }
    if ([sym isEqualToString:@"music"]) {
        [NSGraphicsContext saveGraphicsState];
        [color setStroke];
        [color setFill];
        CGFloat x0 = NSMinX(r), y0 = NSMinY(r), s = MIN(NSWidth(r), NSHeight(r)) / 32.0;
        NSBezierPath *stems = [NSBezierPath bezierPath];
        [stems moveToPoint:NSMakePoint(x0 + 13 * s, y0 + 22 * s)];
        [stems lineToPoint:NSMakePoint(x0 + 13 * s, y0 + 10 * s)];
        [stems lineToPoint:NSMakePoint(x0 + 24 * s, y0 + 7 * s)];
        [stems lineToPoint:NSMakePoint(x0 + 24 * s, y0 + 19 * s)];
        [stems setLineWidth:MAX(1.5, 2.0 * s)];
        [stems setLineJoinStyle:NSRoundLineJoinStyle];
        [stems stroke];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x0 + 7 * s, y0 + 19 * s, 6 * s, 5 * s)] fill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x0 + 18 * s, y0 + 16 * s, 6 * s, 5 * s)] fill];
        [NSGraphicsContext restoreGraphicsState];
        return;
    }
    if ([sym isEqualToString:@"sun"] || [sym isEqualToString:@"clock"]) {
        [NSGraphicsContext saveGraphicsState];
        [color setStroke];
        CGFloat cx = NSMidX(r), cy = NSMidY(r), rad = MIN(NSWidth(r), NSHeight(r)) * 0.34;
        NSBezierPath *p = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - rad, cy - rad, rad * 2, rad * 2)];
        if ([sym isEqualToString:@"clock"]) {
            [p moveToPoint:NSMakePoint(cx, cy)];
            [p lineToPoint:NSMakePoint(cx, cy - rad * 0.65)];
            [p moveToPoint:NSMakePoint(cx, cy)];
            [p lineToPoint:NSMakePoint(cx + rad * 0.55, cy)];
        }
        [p setLineWidth:1.7];
        [p stroke];
        [NSGraphicsContext restoreGraphicsState];
        return;
    }
    if ([sym isEqualToString:@"moon"] || [sym isEqualToString:@"heart"] || [sym isEqualToString:@"trophy"] || [sym isEqualToString:@"bolt"] || [sym isEqualToString:@"person"]) {
        [NSGraphicsContext saveGraphicsState];
        [color setStroke];
        CGFloat cx = NSMidX(r), cy = NSMidY(r), rad = MIN(NSWidth(r), NSHeight(r)) * 0.35;
        NSBezierPath *p = [NSBezierPath bezierPath];
        if ([sym isEqualToString:@"person"]) {
            [p appendBezierPathWithOvalInRect:NSMakeRect(cx - rad * 0.55, cy - rad * 0.95, rad * 1.1, rad * 1.1)];
            [p moveToPoint:NSMakePoint(cx - rad, cy + rad * 0.95)];
            [p curveToPoint:NSMakePoint(cx + rad, cy + rad * 0.95)
              controlPoint1:NSMakePoint(cx - rad * 0.8, cy + rad * 0.15)
              controlPoint2:NSMakePoint(cx + rad * 0.8, cy + rad * 0.15)];
        } else if ([sym isEqualToString:@"bolt"]) {
            [p moveToPoint:NSMakePoint(cx + 2, cy - rad)];
            [p lineToPoint:NSMakePoint(cx - rad * 0.7, cy + 1)];
            [p lineToPoint:NSMakePoint(cx + 1, cy + 1)];
            [p lineToPoint:NSMakePoint(cx - 2, cy + rad)];
            [p lineToPoint:NSMakePoint(cx + rad * 0.7, cy - 1)];
            [p lineToPoint:NSMakePoint(cx - 1, cy - 1)];
            [p closePath];
        } else {
            [p appendBezierPathWithOvalInRect:NSMakeRect(cx - rad, cy - rad, rad * 2, rad * 2)];
        }
        [p setLineWidth:1.7];
        [p stroke];
        [NSGraphicsContext restoreGraphicsState];
        return;
    }
    LMDrawIcon(wSymbolToIcon(sym), r, color, rtl);
}

@class WidgetAppController;

// ============================================================================
// UNIX Socket Client to widgets.py ($XDG_RUNTIME_DIR/lumen-widgets.sock)
// ============================================================================

// Mirrors WidgetBroker.snap_position in widgets.py: a 24-unit grid anchored at the left
// gap and below the panel reservation, ending at the last whole cell above the dock on
// this display. The drag ghost and the released card therefore land on the same cell.
static NSPoint wSnapGridCoord(int rawX, int rawY, NSSize card, NSDictionary *display) {
    const double gap = LMSizeWidgetGap;
    const double minX = gap;
    const double minY = LMSizePanel + gap;
    double sx = minX + round((fmax(minX, rawX) - minX) / gap) * gap;
    double sy = minY + round((fmax(minY, rawY) - minY) / gap) * gap;
    if (display) {
        const double dock = 72; // DOCK_RESERVATION in widgets.py
        double spanX = fmax(0, wDouble(display, @"width") - card.width - gap - minX);
        double spanY = fmax(0, wDouble(display, @"height") - dock - card.height - gap - minY);
        sx = fmin(sx, minX + floor(spanX / gap) * gap);
        sy = fmin(sy, minY + floor(spanY / gap) * gap);
    }
    return NSMakePoint(sx, sy);
}

static NSDictionary *wDisplayNamed(NSDictionary *state, NSString *name) {
    for (NSDictionary *display in wArr(state, @"outputs"))
        if ([wStr(display, @"name") isEqualToString:name]) return display;
    return nil;
}

// A card's display, or a usable size when the broker and the compositor name connectors differently.
static NSDictionary *wMenuDisplay(NSDictionary *state, NSString *name) {
    NSDictionary *display = wDisplayNamed(state, name);
    if (!display) {
        NSArray *displays = wArr(state, @"outputs");
        display = [displays count] ? [displays objectAtIndex:0] : nil;
    }
    if (wDouble(display, @"width") > 0 && wDouble(display, @"height") > 0) return display;
    NSSize size = [[NSScreen mainScreen] frame].size;
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithDouble:size.width > 0 ? size.width : 1440], @"width",
        [NSNumber numberWithDouble:size.height > 0 ? size.height : 900], @"height", nil];
}

// Every connected display except the one holding this widget.
static NSArray *wOtherDisplays(NSDictionary *state, NSString *wid) {
    NSString *current = nil;
    for (NSDictionary *widget in wArr(state, @"widgets"))
        if ([wStr(widget, @"widget_id") isEqualToString:wid]) current = wStr(widget, @"output");
    NSMutableArray *others = [NSMutableArray array];
    for (NSDictionary *display in wArr(state, @"outputs"))
        if (current && ![wStr(display, @"name") isEqualToString:current]) [others addObject:display];
    return others;
}

// Connectors that can hold a layer surface right now. Empty while every display is off.
static NSArray *wLiveOutputs(void) {
    GSDisplayServer *server = GSCurrentServer();
    if (![server respondsToSelector:@selector(desktopOutputs)]) return [NSArray array];
    return [server desktopOutputs] ?: [NSArray array];
}

// The live display under a point in the shared desktop space. Between displays of different
// sizes there are gaps the pointer can cross, where the nearest display wins.
static NSDictionary *wDisplayContainingGlobalPoint(NSDictionary *state, CGFloat gx, CGFloat gy, NSDictionary *fallback) {
    NSArray *live = wLiveOutputs();
    NSDictionary *nearest = fallback;
    double best = HUGE_VAL;
    for (NSDictionary *display in wArr(state, @"outputs")) {
        double x = wDouble(display, @"x"), y = wDouble(display, @"y");
        double w = wDouble(display, @"width"), h = wDouble(display, @"height");
        if (w <= 0 || h <= 0 || ![live containsObject:wStr(display, @"name")]) continue;
        if (gx >= x && gx < x + w && gy >= y && gy < y + h) return display;
        double distance = hypot(fmax(fmax(x - gx, gx - (x + w)), 0), fmax(fmax(y - gy, gy - (y + h)), 0));
        if (distance < best) {
            best = distance;
            nearest = display;
        }
    }
    return nearest;
}

// File-name stem for an exported `.lumenwidget`: path separators and control characters
// become hyphens and leading dots are removed so the bundle can never hide or escape.
static NSString *wSafeFileStem(NSString *name) {
    NSString *base = [name length] ? name : @"Widget";
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@"/\\:*?\"<>|\r\n\t"];
    NSString *clean = [[base componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@"-"];
    clean = [clean stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while ([clean hasPrefix:@"."]) clean = [clean substringFromIndex:1];
    return [clean length] ? clean : @"Widget";
}

@interface WidgetBrokerClient : NSObject {
@public
    int sockFD;
    NSMutableData *rxBuf;
    WidgetAppController *delegate;
}
+ (WidgetBrokerClient *)shared;
- (BOOL)ensureConnected;
- (void)disconnect;
- (void)sendOp:(NSDictionary *)payload;
- (void)pollIncoming;
@end

@class WidgetCardView, WidgetDragPreviewWindow, WidgetLayerWindow;

@interface WidgetAppController : NSObject {
@public
    NSDictionary *latestState;
    NSMutableDictionary *surfaceWindows; // key -> WidgetLayerWindow
    NSWindow *peekBarWindow;
    LMWindow *studioWindow;
    NSTimer *socketTimer;
    BOOL currentPeekMode;
    NSString *selectedCategory;
    NSString *searchQuery;
    NSWindow *snapGhostWindow;   // BOTTOM, click-through, shown only while a card is dragged
    NSSize snapGhostSize;
    NSString *snapGhostOutput;
    WidgetCardView *draggedCard; // the card holding the pointer, until its drop is settled
    WidgetDragPreviewWindow *dragPreview;         // click-through copy that follows the pointer
    WidgetDragPreviewWindow *retiringDragPreview; // stays on the last display until the next one paints
    NSString *chosenPlacement;   // display picked in the studio, or nil to follow the display in use
    NSMutableDictionary *wallpaperDropWindows; // output -> TOP window, only while an eligible drag is in flight
    NSArray *reportedOutputs;    // connectors the broker last heard about
    BOOL quitDeferred;
}
- (void)applyBrokerState:(NSDictionary *)state;
- (void)openCardMenuAt:(NSPoint)point output:(NSString *)output;
- (void)quitForIdle;
- (void)openStudioInMode:(NSString *)mode widgetID:(NSString *)wid;
- (void)beginCardDrag:(WidgetCardView *)card;
- (void)moveCardDragToOutput:(NSString *)output x:(int)x y:(int)y snap:(NSPoint)snap;
- (void)dragPreviewPainted:(WidgetDragPreviewWindow *)preview;
- (void)endCardDrag;
- (NSString *)placementOutput;
- (void)updateWallpaperDrop:(NSDictionary *)state;
- (void)commitWallpaperDrop:(NSArray *)paths forOutput:(NSString *)output;
- (void)reportOutputs;
@end

@implementation WidgetBrokerClient
+ (WidgetBrokerClient *)shared {
    static WidgetBrokerClient *inst = nil;
    if (!inst) inst = [WidgetBrokerClient new];
    return inst;
}
- (id)init {
    if ((self = [super init])) {
        sockFD = -1;
        rxBuf = [NSMutableData new];
    }
    return self;
}
- (NSString *)socketPath {
    const char *ov = getenv("LUMEN_WIDGETS_SOCKET");
    if (ov && ov[0]) return [NSString stringWithUTF8String:ov];
    const char *run = getenv("LUMEN_RUN");
    if (!run || !run[0]) run = getenv("XDG_RUNTIME_DIR");
    if (run && run[0]) {
        return [[NSString stringWithUTF8String:run] stringByAppendingPathComponent:@"lumen-widgets.sock"];
    }
    return [NSString stringWithFormat:@"/tmp/lumen-runtime-%d/lumen-widgets.sock", (int)getuid()];
}
- (void)disconnect {
    if (sockFD >= 0) {
        close(sockFD);
        sockFD = -1;
    }
    [rxBuf setLength:0];
}
- (BOOL)ensureConnected {
    if (sockFD >= 0) return YES;
    NSString *path = [self socketPath];
    const char *cpath = [path fileSystemRepresentation];
    if (!cpath || strlen(cpath) >= sizeof(((struct sockaddr_un *)0)->sun_path)) return NO;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return NO;
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, cpath, sizeof(addr.sun_path) - 1);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return NO;
    }
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    sockFD = fd;
    [rxBuf setLength:0];
    return YES;
}
- (void)sendOp:(NSDictionary *)payload {
    if (![self ensureConnected]) return;
    NSError *err = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:&err];
    if (!json) return;
    NSMutableData *pkt = [NSMutableData dataWithData:json];
    [pkt appendBytes:"\n" length:1];
    const uint8_t *bytes = [pkt bytes];
    NSUInteger rem = [pkt length];
    while (rem > 0) {
        ssize_t n = send(sockFD, bytes, rem, MSG_NOSIGNAL);
        if (n < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) break;
            [self disconnect];
            return;
        }
        bytes += n;
        rem -= (NSUInteger)n;
    }
}
- (void)pollIncoming {
    if (![self ensureConnected]) return;
    uint8_t tmp[16384];
    for (;;) {
        ssize_t n = recv(sockFD, tmp, sizeof(tmp), MSG_DONTWAIT);
        if (n > 0) {
            [rxBuf appendBytes:tmp length:(NSUInteger)n];
        } else if (n == 0) {
            [self disconnect];
            break;
        } else {
            if (errno == EINTR) continue;
            if (errno != EAGAIN && errno != EWOULDBLOCK) [self disconnect];
            break;
        }
    }
    while ([rxBuf length] > 0) {
        const uint8_t *b = [rxBuf bytes];
        NSUInteger len = [rxBuf length];
        NSUInteger nl = NSNotFound;
        for (NSUInteger i = 0; i < len; i++) {
            if (b[i] == '\n') { nl = i; break; }
        }
        if (nl == NSNotFound) break;
        NSData *line = [NSData dataWithBytes:b length:nl];
        [rxBuf replaceBytesInRange:NSMakeRange(0, nl + 1) withBytes:NULL length:0];
        if (![line length]) continue;
        NSDictionary *msg = [NSJSONSerialization JSONObjectWithData:line options:0 error:NULL];
        if ([msg isKindOfClass:[NSDictionary class]]) {
            NSString *op = wStr(msg, @"op");
            if ([op isEqualToString:@"quit_idle"]) {
                [delegate quitForIdle];
                return;
            }
            if ([op isEqualToString:@"state"]) {
                [delegate applyBrokerState:msg];
            }
        }
    }
}
@end

static void wSendMoveToDisplay(NSString *wid, NSString *output) {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_set_output", @"op",
        wid ?: @"", @"widget_id",
        output ?: @"", @"output",
        nil]];
}

// Small decode cache for `image` primitives, keyed so a rewritten file reloads.
static NSImage *wCachedImage(NSString *path) {
    static NSMutableDictionary *cache = nil;
    struct stat info;
    if (![path hasPrefix:@"/"] || stat([path fileSystemRepresentation], &info) != 0 ||
        !S_ISREG(info.st_mode) || info.st_size <= 0 || info.st_size > 32 * 1024 * 1024 ||
        ![[NSFileManager defaultManager] isReadableFileAtPath:path]) return nil;
    NSString *key = [NSString stringWithFormat:@"%lld.%ld:%lld:%@", (long long)info.st_mtim.tv_sec,
        (long)info.st_mtim.tv_nsec, (long long)info.st_size, path];
    id hit = [cache objectForKey:key];
    if (!hit) {
        if (!cache) cache = [NSMutableDictionary new];
        if ([cache count] >= 16) [cache removeAllObjects];
        hit = [[[NSImage alloc] initWithContentsOfFile:path] autorelease];
        if (!hit) hit = [NSNull null];
        [cache setObject:hit forKey:key];
    }
    return [hit isKindOfClass:[NSImage class]] ? hit : nil;
}

// ============================================================================
// Flipped Native Widget Card View (Front Declarative Tree + Back Provenance/Form)
// ============================================================================

@interface WidgetActionButton : LMBarButton {
@public
    NSString *widgetID;
    NSString *actionName;
    NSDictionary *actionArgs;
}
@end
@implementation WidgetActionButton
- (void)dealloc {
    [widgetID release];
    [actionName release];
    [actionArgs release];
    [super dealloc];
}
@end

// Its "+ Create" title is read out as "plus create". Announce where it leads instead.
@interface CreateWidgetButton : LMBarButton
@end
@implementation CreateWidgetButton
- (NSString *)accessibilityLabel { return @"Create My Widget"; }
@end

@interface WidgetSettingField : NSTextField {
@public
    NSString *widgetID;
    NSString *settingKey;
    BOOL isDraft;
}
@end
@implementation WidgetSettingField
- (void)dealloc {
    [widgetID release];
    [settingKey release];
    [super dealloc];
}
@end

@class WidgetApertureOverlayView;

@interface WidgetCardView : NSView {
@public
    NSDictionary *widgetModel;
    BOOL isPreviewDraft;
    BOOL isQuickPeek;
    BOOL dragHovering;
    BOOL draggingCard;
    BOOL cardLifted;             // the drag preview shows this card; leave a faint placeholder here
    NSPoint dragGrabOffset;      // where the pointer holds the card
    NSPoint dragStartGlobal;
    NSString *dragTargetOutput;
    NSPoint dragTargetSnap;
    NSString *dropAction;
    NSDictionary *dropArgs;
    WidgetApertureOverlayView *apertureOverlay;
}
- (void)configureWithModel:(NSDictionary *)model draft:(BOOL)draft peek:(BOOL)peek;
- (void)setCardLifted:(BOOL)lifted;
- (void)collectAccessibleTextFromNode:(NSDictionary *)node into:(NSMutableArray *)parts;
- (void)mountInteractiveControlsFromNode:(NSDictionary *)node widgetID:(NSString *)wid palette:(LMPalette)pal;
- (void)drawBackFaceInRect:(NSRect)bounds palette:(LMPalette)pal;
- (void)drawPrimitiveNode:(NSDictionary *)node palette:(LMPalette)pal;
@end

// All layer-shell surfaces need the configure callback, including transient overlays.
@interface WidgetSurfaceWindow : NSWindow {
    NSSize configuredSize;
    int bufferScale;
}
@end
@implementation WidgetSurfaceWindow
- (BOOL)canBecomeMainWindow { return NO; }
- (void)layerConfigured:(NSSize)size {
    GSDisplayServer *server = GSCurrentServer();
    int scale = [server respondsToSelector:@selector(desktopBufferScaleForWindow:size:)]
        ? [server desktopBufferScaleForWindow:[self windowNumber] size:size] : 1;
    if (NSEqualSizes(configuredSize, size) && bufferScale == scale) return;
    configuredSize = size;
    BOOL changedScale = MAX(1, bufferScale) != scale;
    bufferScale = scale;
    if (!NSEqualSizes([self frame].size, size)) {
        [self setContentSize:size];
    } else if (changedScale) {
        [server setWindowdevice:[self windowNumber] forContext:[self graphicsContext]];
        [[self graphicsContext] GSReplaceGState:[self gState]];
    }
    [self display];
}

- (void)layerClosed {
    [self performSelector:@selector(close) withObject:nil afterDelay:0];
}
@end

// Tells the controller once its first frame is on screen, so a card never blinks out between surfaces.
@interface WidgetDragPreviewWindow : WidgetSurfaceWindow {
@public
    NSString *outputName;
    int posX, posY;
}
@end
@implementation WidgetDragPreviewWindow
- (void)dealloc { [outputName release]; [super dealloc]; }
- (void)layerConfigured:(NSSize)size {
    [super layerConfigured:size];
    [(WidgetAppController *)[NSApp delegate] dragPreviewPainted:self];
}
@end

@interface WidgetLayerWindow : WidgetSurfaceWindow {
@public
    NSString *widgetID;
    NSString *outputName;
    unsigned layerRole;
    int posX, posY;
    BOOL keyboardEnabled;
    BOOL surfaceClosed; // The compositor closed it, usually because its display left.
}
- (id)initForWidget:(NSDictionary *)model layer:(unsigned)layer peek:(BOOL)peek;
- (void)updatePositionX:(int)x y:(int)y keyboard:(BOOL)kb;
@end

// Menus are drawn inside a window by the theme, and a card is smaller than its own menu.
// This transparent OVERLAY surface spans the card's display while the menu is open, so the
// menu has room and a click anywhere else dismisses it.
@interface WidgetMenuWindow : WidgetSurfaceWindow {
@public
    NSString *outputName;
}
+ (void)openMenu:(NSMenu *)menu forCard:(NSView *)card display:(NSDictionary *)display output:(NSString *)output
              at:(NSPoint)point fromKeyboard:(BOOL)keyboard;
@end

@interface GSTheme (LumenDocumentMenu)
- (void)lumenOpenDocumentMenu:(NSMenu *)menu from:(NSView *)source;
@end

// Holds focus for the menu window, and marks the menu's origin. The theme reports dismissal through lumenMenuSetOpen:.
@interface WidgetMenuAnchorView : NSView {
@public
    NSView *card; // Retained: menu items target it and a state update may drop its window.
}
@end
@implementation WidgetMenuAnchorView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)dealloc { [card release]; [super dealloc]; }
- (void)lumenMenuSetOpen:(BOOL)open {
    if (open) return;
    // Unmap now: the chosen command may run a modal panel. Free it after this event.
    NSWindow *window = [self window];
    [window orderOut:nil];
    [window performSelector:@selector(close) withObject:nil afterDelay:0
                    inModes:[NSArray arrayWithObjects:NSDefaultRunLoopMode, NSModalPanelRunLoopMode, nil]];
}
@end

@implementation WidgetMenuWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (void)dealloc { [outputName release]; [super dealloc]; }
// The theme has already closed the menu by now. Pass the click on, so a secondary click
// on another card opens that card's menu instead of only closing this one.
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSRightMouseDown) {
        NSPoint p = [event locationInWindow];
        [(WidgetAppController *)[NSApp delegate] openCardMenuAt:NSMakePoint(p.x, NSHeight([self frame]) - p.y)
                                                         output:outputName];
        return;
    }
    [super sendEvent:event];
}
+ (void)openMenu:(NSMenu *)menu forCard:(NSView *)card display:(NSDictionary *)display output:(NSString *)output
              at:(NSPoint)point fromKeyboard:(BOOL)keyboard {
    GSTheme *theme = [GSTheme theme];
    if (![menu numberOfItems] || !display || ![theme respondsToSelector:@selector(lumenOpenDocumentMenu:from:)]) return;
    NSRect rect = NSMakeRect(0, 0, wDouble(display, @"width"), wDouble(display, @"height"));
    WidgetMenuWindow *window = [[self alloc] initWithContentRect:rect styleMask:NSBorderlessWindowMask
                                                         backing:NSBackingStoreBuffered defer:NO];
    window->outputName = [output copy];
    [window setReleasedWhenClosed:YES];
    [window setOpaque:NO];
    [window setBackgroundColor:[NSColor clearColor]];
    WidgetMenuAnchorView *root = [[[WidgetMenuAnchorView alloc] initWithFrame:rect] autorelease];
    [window setContentView:root];
    // The theme opens the menu four units below the source view.
    WidgetMenuAnchorView *anchor = [[[WidgetMenuAnchorView alloc] initWithFrame:
        NSMakeRect(point.x, point.y - 5, 1, 1)] autorelease];
    anchor->card = [card retain];
    [root addSubview:anchor];
    GSDisplayServer *server = GSCurrentServer();
    if (![server setDesktopLayer:LMWLayerOverlay forWindow:[window windowNumber] output:output
                       namespace:@"lumenstep-widget-menu" anchors:LMWAnchorTopLeft size:rect.size
                            zone:-1 bottom:0 clickThrough:NO]) {
        [window close];
        return;
    }
    [window orderFront:nil];
    [server desktopKeyboard:1 forWindow:[window windowNumber] top:0 left:0];
    // The theme preselects the first command when the anchor has focus, and dismisses the menu
    // if focus moves. Settle it now, before the surface becomes key and AppKit picks a view.
    [window makeFirstResponder:keyboard ? anchor : root];
    [theme lumenOpenDocumentMenu:menu from:anchor];
}
@end

@interface WidgetApertureOverlayView : NSView {
@public
    WidgetCardView *owner;
}
@end
@implementation WidgetApertureOverlayView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (BOOL)accessibilityIsIgnored { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (!owner || owner->isQuickPeek || owner->draggingCard) return;
    LMPalette pal = LMPaletteCurrent();
    BOOL dark = (((pal.windowBg >> 16) & 0xff) + ((pal.windowBg >> 8) & 0xff) + (pal.windowBg & 0xff)) < 384;
    NSRect bounds = [self bounds];
    NSRect card = NSMakeRect(0.75, 0.75, NSWidth(bounds) - 1.5, NSHeight(bounds) - 2.0);
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:card
                                                          xRadius:LMRadiusWindow
                                                          yRadius:LMRadiusWindow];

    // 1. Directional overhead inset shadow cast over widget face & child controls
    [NSGraphicsContext saveGraphicsState];
    [plate addClip];
    NSColor *umbra = dark
        ? [NSColor colorWithCalibratedRed:0.004 green:0.012 blue:0.039 alpha:1.0]
        : [NSColor colorWithCalibratedRed:0.020 green:0.043 blue:0.110 alpha:1.0];
    const int kSteps = 10;
    const CGFloat baseStepAlpha = dark ? 0.082 : 0.046;
    NSRect outer = NSInsetRect(card, -32.0, -32.0);
    for (int k = 0; k < kSteps; k++) {
        CGFloat t = ((CGFloat)k + 1.0) / (CGFloat)kSteps; // 0.1 .. 1.0
        CGFloat rTop = 0.9 + 13.6 * (t * t);
        CGFloat rSide = 0.4 + 4.4 * (t * t);
        CGFloat rBot = 0.35 + 1.45 * (t * t);
        NSRect hole = NSMakeRect(card.origin.x + rSide,
                                 card.origin.y + rTop,
                                 MAX(4.0, card.size.width - 2.0 * rSide),
                                 MAX(4.0, card.size.height - rTop - rBot));
        CGFloat hRad = MAX(3.0, LMRadiusWindow - rSide * 0.55);
        NSBezierPath *ring = [NSBezierPath bezierPathWithRect:outer];
        [ring setWindingRule:NSEvenOddWindingRule];
        [ring appendBezierPath:[NSBezierPath bezierPathWithRoundedRect:hole xRadius:hRad yRadius:hRad]];
        CGFloat wgt = (k < 2) ? 1.45 : (1.15 - 0.55 * t);
        [[umbra colorWithAlphaComponent:(baseStepAlpha * wgt)] setFill];
        [ring fill];
    }
    if (owner->dragHovering) {
        NSBezierPath *focusInner = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(card, 1.0, 1.0)
                                                                   xRadius:MAX(2.0, LMRadiusWindow - 1.0)
                                                                   yRadius:MAX(2.0, LMRadiusWindow - 1.0)];
        [LMRawColor(pal.accentFocus) setStroke];
        [focusInner setLineWidth:2.0];
        [focusInner stroke];
    }
    [NSGraphicsContext restoreGraphicsState];

    // 2. Top outer shaded cut edge (y = 0 .. midY)
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSMakeRect(0, 0, NSWidth(bounds), NSMidY(card)));
    [[umbra colorWithAlphaComponent:(dark ? 0.72 : 0.36)] setStroke];
    [plate setLineWidth:1.0];
    [plate stroke];
    [NSGraphicsContext restoreGraphicsState];

    // 3. 1px bottom-lip grazing catchlight outside the lower cut rim (y = midY .. H)
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSMakeRect(0, NSMidY(card), NSWidth(bounds), NSHeight(bounds) - NSMidY(card)));
    NSBezierPath *lip = [NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(card, 0.0, 0.9)
                                                        xRadius:LMRadiusWindow
                                                        yRadius:LMRadiusWindow];
    NSColor *catchlight = dark
        ? [NSColor colorWithCalibratedRed:0.86 green:0.92 blue:1.0 alpha:0.30]
        : [NSColor colorWithCalibratedWhite:1.0 alpha:0.50];
    [catchlight setStroke];
    [lip setLineWidth:1.0];
    [lip stroke];
    [NSGraphicsContext restoreGraphicsState];
}
@end

@implementation WidgetCardView
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return !isPreviewDraft; }
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (BOOL)acceptsFirstResponder { return isQuickPeek || isPreviewDraft; }

- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self registerForDraggedTypes:[NSArray arrayWithObjects:NSFilenamesPboardType, NSStringPboardType, nil]];
    }
    return self;
}

- (void)dealloc {
    [widgetModel release];
    [dropAction release];
    [dropArgs release];
    [apertureOverlay release];
    [dragTargetOutput release];
    [super dealloc];
}

- (void)setCardLifted:(BOOL)lifted {
    cardLifted = lifted;
    for (NSView *view in [self subviews]) [view setHidden:lifted];
    [self setNeedsDisplay:YES];
}

- (NSString *)accessibilityRole {
    return NSAccessibilityGroupRole;
}

- (NSString *)accessibilityLabel {
    NSString *name = wStr(widgetModel, @"name");
    NSMutableArray *parts = [NSMutableArray array];
    if ([name length]) [parts addObject:[NSString stringWithFormat:@"%@ widget", name]];
    if (wBool(widgetModel, @"flipped")) {
        NSDictionary *prov = wSub(widgetModel, @"provenance");
        if (prov) {
            [parts addObject:wStr(prov, @"reads")];
            [parts addObject:wStr(prov, @"network")];
        }
    } else {
        [self collectAccessibleTextFromNode:wSub(widgetModel, @"tree") into:parts];
    }
    return [parts componentsJoinedByString:@", "];
}

- (void)collectAccessibleTextFromNode:(NSDictionary *)node into:(NSMutableArray *)parts {
    if (!node) return;
    NSString *t = wStr(node, @"type");
    if ([t isEqualToString:@"text"] || [t isEqualToString:@"number"] || [t isEqualToString:@"countdown"]) {
        NSString *txt = wStr(node, @"fullText");
        if (![txt length]) txt = wStr(node, @"text");
        if ([txt length]) [parts addObject:txt];
    } else if ([t isEqualToString:@"gauge"]) {
        // "<label>: <value> <unit> (<sublabel>)"
        NSString *label = wStr(node, @"fullLabel"), *unit = wStr(node, @"fullUnit"), *sub = wStr(node, @"fullSublabel");
        NSMutableString *line = [NSMutableString string];
        if ([label length]) [line appendFormat:@"%@: ", label];
        NSString *value = wStr(node, @"fullValue");
        [line appendString:[value isEqualToString:@"—"] ? @"No reading" : value];
        if ([unit length]) [line appendFormat:@" %@", unit];
        if ([sub length]) [line appendFormat:@" (%@)", sub];
        [parts addObject:line];
    } else if ([t isEqualToString:@"sparkline"]) {
        // "<label>: <current> (<delta>)"
        NSString *label = wStr(node, @"fullLabel"), *cur = wStr(node, @"fullCurrent"), *delta = wStr(node, @"fullDelta");
        NSMutableString *line = [NSMutableString stringWithString:label];
        if ([cur length]) [line appendFormat:@"%@%@", [line length] ? @": " : @"", cur];
        if ([delta length]) [line appendFormat:@"%@(%@)", [line length] ? @" " : @"", delta];
        if ([line length]) [parts addObject:line];
    }
    for (NSDictionary *c in wArr(node, @"children")) {
        [self collectAccessibleTextFromNode:c into:parts];
    }
}

- (void)configureWithModel:(NSDictionary *)model draft:(BOOL)draft peek:(BOOL)peek {
    [widgetModel autorelease];
    widgetModel = [model retain];
    isPreviewDraft = draft;
    isQuickPeek = peek;
    [dropAction release]; dropAction = nil;
    [dropArgs release]; dropArgs = nil;

    NSArray *existing = [[[self subviews] copy] autorelease];
    for (NSView *sv in existing) [sv removeFromSuperview];

    LMPalette pal = LMPaletteCurrent();
    NSString *wid = draft ? @"__draft__" : wStr(model, @"widget_id");

    if (wBool(model, @"flipped")) {
        // Back face: Provenance + Auto-generated LMForm settings + Edit + Done
        CGFloat w = NSWidth([self bounds]);
        CGFloat h = NSHeight([self bounds]);
        LMBarButton *doneBtn = [[[LMBarButton alloc] initWithFrame:NSMakeRect(w - 66, 10, 54, 28)] autorelease];
        [doneBtn configure:@"Show Widget Front" label:@"Done" selected:NO palette:pal];
        [doneBtn setTonal:YES];
        [doneBtn setTarget:self];
        [doneBtn setAction:@selector(flipCard:)];
        [self addSubview:doneBtn];

        NSDictionary *schema = wSub(model, @"settings_schema");
        NSDictionary *vals = wSub(model, @"settings_values");
        CGFloat fy = 90;
        if (h < 200) fy = 74;
        NSArray *keys = [[schema allKeys] sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *skey in keys) {
            if (fy + 30 > h - 46) break;
            NSDictionary *spec = wSub(schema, skey);
            NSString *lbl = wStr(spec, @"label");
            if (![lbl length]) lbl = skey;
            CGFloat lw = MIN(108, floor((w - 28) * 0.42));
            NSTextField *cap = [[[NSTextField alloc] initWithFrame:NSMakeRect(14, fy + 5, lw, 18)] autorelease];
            [cap setEditable:NO];
            [cap setBezeled:NO];
            [cap setDrawsBackground:NO];
            [cap setFont:LMFontWeight(12, 500)];
            [cap setTextColor:LMRawColor(pal.muted)];
            [cap setStringValue:lbl];
            [self addSubview:cap];

            WidgetSettingField *fld = [[[WidgetSettingField alloc] initWithFrame:NSMakeRect(14 + lw + 6, fy, w - 28 - lw - 6, 26)] autorelease];
            fld->widgetID = [wid copy];
            fld->settingKey = [skey copy];
            fld->isDraft = draft;
            [fld setFont:LMFontWeight(12.5, 400)];
            id curVal = [vals objectForKey:skey];
            [fld setStringValue:curVal ? [curVal description] : @""];
            [fld setTarget:self];
            [fld setAction:@selector(commitSettingField:)];
            [self addSubview:fld];
            fy += 30;
        }

        if (!draft && h >= 168) {
            LMBarButton *editBtn = [[[LMBarButton alloc] initWithFrame:NSMakeRect(14, h - 38, MIN(148, w - 28), 28)] autorelease];
            [editBtn configure:@"Edit in Create My Widget" label:@"Edit in Studio…" selected:NO palette:pal];
            [editBtn setOutlined:YES];
            [editBtn setTarget:self];
            [editBtn setAction:@selector(openInStudio:)];
            [self addSubview:editBtn];
        }
    } else {
        // Front face: mount real accessible LMBarButton child controls for buttons & switches!
        [self mountInteractiveControlsFromNode:wSub(model, @"tree") widgetID:wid palette:pal];

        if (!draft && wBool(model, @"completed")) {
            CGFloat w = NSWidth([self bounds]);
            LMBarButton *retireBtn = [[[LMBarButton alloc] initWithFrame:NSMakeRect(w - 76, 10, 64, 28)] autorelease];
            [retireBtn configure:@"Remove Finished Widget" label:@"Retire" selected:NO palette:pal];
            [retireBtn setPrimary:YES];
            [retireBtn setTarget:self];
            [retireBtn setAction:@selector(retireCompletedWidget:)];
            [self addSubview:retireBtn];
        }
    }
    if (!peek) {
        if (!apertureOverlay) {
            apertureOverlay = [[WidgetApertureOverlayView alloc] initWithFrame:[self bounds]];
            apertureOverlay->owner = self;
            [apertureOverlay setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        } else {
            [apertureOverlay setFrame:[self bounds]];
        }
        [self addSubview:apertureOverlay];
    }
    [self setCardLifted:cardLifted];
}

- (void)mountInteractiveControlsFromNode:(NSDictionary *)node widgetID:(NSString *)wid palette:(LMPalette)pal {
    if (!node) return;
    NSString *ntype = wStr(node, @"type");
    NSRect fr = wFrame(node);
    if ([ntype isEqualToString:@"button"]) {
        WidgetActionButton *btn = [[[WidgetActionButton alloc] initWithFrame:fr] autorelease];
        btn->widgetID = [wid copy];
        btn->actionName = [wStr(node, @"action") copy];
        btn->actionArgs = [wSub(node, @"args") retain];
        NSString *lbl = wStr(node, @"label");
        [btn configure:wStr(node, @"id") label:lbl selected:NO palette:pal];
        NSString *style = wStr(node, @"style");
        if ([style isEqualToString:@"primary"]) [btn setPrimary:YES];
        else if ([style isEqualToString:@"outlined"]) [btn setOutlined:YES];
        else [btn setTonal:YES];
        NSString *ic = wStr(node, @"icon");
        if ([ic length] && ![lbl hasPrefix:@"+"]) [btn setIcon:wSymbolToIcon(ic)];
        [btn setTarget:self];
        [btn setAction:@selector(invokeNodeButton:)];
        [self addSubview:btn];
        return;
    }
    if ([ntype isEqualToString:@"switch"]) {
        BOOL checked = wBool(node, @"checked");
        NSString *lbl = wStr(node, @"label");
        NSString *disp = [NSString stringWithFormat:@"%@  %@", checked ? @"●" : @"○", lbl];
        WidgetActionButton *btn = [[[WidgetActionButton alloc] initWithFrame:fr] autorelease];
        btn->widgetID = [wid copy];
        btn->actionName = [wStr(node, @"action") copy];
        btn->actionArgs = [wSub(node, @"args") retain];
        [btn configure:wStr(node, @"id") label:disp selected:checked palette:pal];
        [btn setTonal:checked];
        [btn setOutlined:!checked];
        [btn setTarget:self];
        [btn setAction:@selector(invokeNodeButton:)];
        [self addSubview:btn];
        return;
    }
    if ([ntype isEqualToString:@"dropTarget"]) {
        if (!dropAction) {
            dropAction = [wStr(node, @"action") copy];
            dropArgs = [wSub(node, @"args") retain];
        }
    }
    for (NSDictionary *c in wArr(node, @"children")) {
        [self mountInteractiveControlsFromNode:c widgetID:wid palette:pal];
    }
}

- (void)invokeNodeButton:(id)sender {
    if (![sender isKindOfClass:[WidgetActionButton class]]) return;
    WidgetActionButton *b = (WidgetActionButton *)sender;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_action", @"op",
        b->widgetID ?: @"", @"widget_id",
        b->actionName ?: @"state.noop", @"action",
        b->actionArgs ?: [NSDictionary dictionary], @"args",
        nil]];
}

- (void)commitSettingField:(id)sender {
    if (![sender isKindOfClass:[WidgetSettingField class]]) return;
    WidgetSettingField *f = (WidgetSettingField *)sender;
    NSString *val = [f stringValue] ?: @"";
    if (f->isDraft) {
        [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"draft_setting", @"op",
            f->settingKey ?: @"", @"key",
            val, @"value",
            nil]];
    } else {
        [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"widget_setting", @"op",
            f->widgetID ?: @"", @"widget_id",
            f->settingKey ?: @"", @"key",
            val, @"value",
            nil]];
    }
}

- (void)flipCard:(id)sender {
    if (isPreviewDraft) {
        [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"draft_flip" forKey:@"op"]];
    } else {
        [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"widget_flip", @"op",
            wStr(widgetModel, @"widget_id"), @"widget_id",
            nil]];
    }
}

- (void)openInStudio:(id)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"studio_open", @"op",
        @"create", @"mode",
        wStr(widgetModel, @"widget_id"), @"widget_id",
        nil]];
}

- (void)retireCompletedWidget:(id)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_remove", @"op",
        wStr(widgetModel, @"widget_id"), @"widget_id",
        nil]];
}

- (void)resizeToMenuSize:(NSMenuItem *)item {
    NSString *sz = [item representedObject];
    if (![sz length]) return;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_resize", @"op",
        wStr(widgetModel, @"widget_id"), @"widget_id",
        sz, @"size",
        nil]];
}

- (void)moveToDisplay:(NSMenuItem *)item {
    wSendMoveToDisplay(wStr(widgetModel, @"widget_id"), [item representedObject]);
}

- (void)setMomentFromMenu:(NSMenuItem *)item {
    NSString *m = [item representedObject];
    if (![m length]) return;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_scope", @"op",
        wStr(widgetModel, @"widget_id"), @"widget_id",
        m, @"moment",
        nil]];
}

- (void)bindToActiveScene:(id)sender {
    NSString *sc = wStr([[WidgetBrokerClient shared]->delegate->latestState retain], @"active_scene");
    [[WidgetBrokerClient shared]->delegate->latestState release];
    if (![sc length]) sc = @"Writing";
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_scope", @"op",
        wStr(widgetModel, @"widget_id"), @"widget_id",
        sc, @"scene",
        nil]];
}

- (void)showInAllScenes:(id)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_scope", @"op",
        wStr(widgetModel, @"widget_id"), @"widget_id",
        @"", @"scene",
        @"always", @"moment",
        nil]];
}

- (void)duplicateWidget:(id)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_duplicate", @"op",
        wStr(widgetModel, @"widget_id"), @"widget_id",
        nil]];
}

- (void)removeWidget:(id)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_remove", @"op",
        wStr(widgetModel, @"widget_id"), @"widget_id",
        nil]];
}

// Writes a shareable `.lumenwidget` bundle. The broker strips every grant before writing,
// so the recipient always opens it as a zero-grant preview in Create My Widget.
- (void)exportWidget:(id)sender {
    NSString *wid = wStr(widgetModel, @"widget_id");
    if (![wid length]) return;
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setAllowedFileTypes:[NSArray arrayWithObject:@"lumenwidget"]];
    [panel setRequiredFileType:@"lumenwidget"];
    [panel setNameFieldStringValue:[wSafeFileStem(wStr(widgetModel, @"name")) stringByAppendingPathExtension:@"lumenwidget"]];
    if ([panel runModal] != NSOKButton) return;
    NSString *dest = [[panel URL] path];
    if (![dest length]) return;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_export", @"op",
        wid, @"widget_id",
        dest, @"dest_path",
        nil]];
}

- (NSMenu *)buildContextMenu {
    if (isPreviewDraft) return nil;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Widget"] autorelease];
    BOOL flipped = wBool(widgetModel, @"flipped");
    NSMenuItem *flipItem = [[[NSMenuItem alloc] initWithTitle:(flipped ? @"Show Widget Front" : @"Flip for Info & Settings")
                                                       action:@selector(flipCard:)
                                                keyEquivalent:@"i"] autorelease];
    [flipItem setTarget:self];
    [menu addItem:flipItem];

    NSMenuItem *editItem = [[[NSMenuItem alloc] initWithTitle:@"Edit Widget…"
                                                       action:@selector(openInStudio:)
                                                keyEquivalent:@"e"] autorelease];
    [editItem setTarget:self];
    [menu addItem:editItem];

    [menu addItem:[NSMenuItem separatorItem]];

    NSString *curSz = wStr(widgetModel, @"size");
    struct { NSString *id; NSString *label; } sizes[] = {
        { @"small", @"Size: Small (168×168)" },
        { @"wide",  @"Size: Wide (360×168)" },
        { @"large", @"Size: Large (360×360)" },
    };
    for (int i = 0; i < 3; i++) {
        NSMenuItem *si = [[[NSMenuItem alloc] initWithTitle:sizes[i].label
                                                     action:@selector(resizeToMenuSize:)
                                              keyEquivalent:@""] autorelease];
        [si setTarget:self];
        [si setRepresentedObject:sizes[i].id];
        [si setState:[curSz isEqualToString:sizes[i].id] ? NSOnState : NSOffState];
        [menu addItem:si];
    }

    [menu addItem:[NSMenuItem separatorItem]];

    NSArray *displays = wArr([WidgetBrokerClient shared]->delegate->latestState, @"outputs");
    if ([displays count] >= 2) {
        NSString *current = wStr(widgetModel, @"output");
        for (NSDictionary *display in displays) {
            NSString *name = wStr(display, @"name");
            BOOL here = [name isEqualToString:current];
            NSString *title = [NSString stringWithFormat:(here ? @"Display: %@" : @"Move to %@"), wStr(display, @"label")];
            NSMenuItem *di = [[[NSMenuItem alloc] initWithTitle:title
                                                         action:@selector(moveToDisplay:)
                                                  keyEquivalent:@""] autorelease];
            [di setTarget:self];
            [di setRepresentedObject:name];
            [di setState:here ? NSOnState : NSOffState];
            [menu addItem:di];
        }
        [menu addItem:[NSMenuItem separatorItem]];
    }

    NSMenuItem *allSc = [[[NSMenuItem alloc] initWithTitle:@"Show in All Scenes"
                                                    action:@selector(showInAllScenes:)
                                             keyEquivalent:@""] autorelease];
    [allSc setTarget:self];
    [menu addItem:allSc];

    NSMenuItem *curSc = [[[NSMenuItem alloc] initWithTitle:@"Pin to Active Scene"
                                                    action:@selector(bindToActiveScene:)
                                             keyEquivalent:@""] autorelease];
    [curSc setTarget:self];
    [menu addItem:curSc];

    NSMenuItem *extMon = [[[NSMenuItem alloc] initWithTitle:@"Only on External Display"
                                                     action:@selector(setMomentFromMenu:)
                                              keyEquivalent:@""] autorelease];
    [extMon setTarget:self];
    [extMon setRepresentedObject:@"external_display"];
    [menu addItem:extMon];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *exportItem = [[[NSMenuItem alloc] initWithTitle:@"Export Widget…"
                                                         action:@selector(exportWidget:)
                                                  keyEquivalent:@""] autorelease];
    [exportItem setTarget:self];
    [menu addItem:exportItem];

    NSMenuItem *dupItem = [[[NSMenuItem alloc] initWithTitle:@"Duplicate"
                                                      action:@selector(duplicateWidget:)
                                               keyEquivalent:@""] autorelease];
    [dupItem setTarget:self];
    [menu addItem:dupItem];

    NSMenuItem *remItem = [[[NSMenuItem alloc] initWithTitle:@"Remove from Desktop"
                                                      action:@selector(removeWidget:)
                                               keyEquivalent:@""] autorelease];
    [remItem setTarget:self];
    [menu addItem:remItem];
    return menu;
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    return [self buildContextMenu];
}

- (void)openContextMenuAt:(NSPoint)point fromKeyboard:(BOOL)keyboard {
    if (![[self window] isKindOfClass:[WidgetLayerWindow class]]) return;
    WidgetLayerWindow *lw = (WidgetLayerWindow *)[self window];
    WidgetAppController *app = (WidgetAppController *)[NSApp delegate];
    [WidgetMenuWindow openMenu:[self buildContextMenu] forCard:self
                       display:wMenuDisplay(app->latestState, lw->outputName) output:lw->outputName
                            at:NSMakePoint(lw->posX + point.x, lw->posY + point.y) fromKeyboard:keyboard];
}

- (void)rightMouseDown:(NSEvent *)event {
    [self openContextMenuAt:[self convertPoint:[event locationInWindow] fromView:nil] fromKeyboard:NO];
}

- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    if ([event keyCode] == 53 || ([chars length] && [chars characterAtIndex:0] == 27)) {
        if (isQuickPeek) {
            [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"peek_close" forKey:@"op"]];
            return;
        }
    }
    unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
    if (key == NSMenuFunctionKey || (key == NSF10FunctionKey && ([event modifierFlags] & NSShiftKeyMask))) {
        [self openContextMenuAt:NSMakePoint(LMSpace4, LMSpace4) fromKeyboard:YES];
        return;
    }
    if ([chars isEqualToString:@"i"] || [chars isEqualToString:@"I"]) {
        [self flipCard:nil];
        return;
    }
    if ([chars isEqualToString:@"e"] || [chars isEqualToString:@"E"]) {
        [self openInStudio:nil];
        return;
    }
    [super keyDown:event];
}

// Drag to reposition, on this display or any other. This surface holds the pointer grab, so it must
// stay mapped until release. It also stays still: the compositor reports motion relative to it, and
// moving it would count motion already in flight twice. A click-through preview follows the pointer.
- (NSDictionary *)dragSourceDisplay:(WidgetLayerWindow *)lw {
    NSDictionary *state = ((WidgetAppController *)[NSApp delegate])->latestState;
    return wDisplayNamed(state, lw->outputName) ?: wMenuDisplay(nil, lw->outputName);
}

- (NSPoint)globalPointForEvent:(NSEvent *)event window:(WidgetLayerWindow *)lw {
    NSPoint local = [self convertPoint:[event locationInWindow] fromView:nil];
    NSDictionary *display = [self dragSourceDisplay:lw];
    return NSMakePoint(wDouble(display, @"x") + lw->posX + local.x, wDouble(display, @"y") + lw->posY + local.y);
}

- (void)mouseDown:(NSEvent *)event {
    if (isPreviewDraft || ![[self window] isKindOfClass:[WidgetLayerWindow class]]) {
        [super mouseDown:event];
        return;
    }
    [(WidgetAppController *)[NSApp delegate] endCardDrag];
    dragGrabOffset = [self convertPoint:[event locationInWindow] fromView:nil];
    dragStartGlobal = [self globalPointForEvent:event window:(WidgetLayerWindow *)[self window]];
}

- (void)mouseDragged:(NSEvent *)event {
    if (isPreviewDraft || ![[self window] isKindOfClass:[WidgetLayerWindow class]]) return;
    WidgetLayerWindow *lw = (WidgetLayerWindow *)[self window];
    WidgetAppController *app = (WidgetAppController *)[NSApp delegate];
    NSPoint pointer = [self globalPointForEvent:event window:lw];
    if (!draggingCard) {
        if (hypot(pointer.x - dragStartGlobal.x, pointer.y - dragStartGlobal.y) < LMDragThreshold) return;
        [app beginCardDrag:self];
    }
    // A display the broker cannot place in the desktop keeps the card to itself.
    NSDictionary *display = [self dragSourceDisplay:lw];
    if (wDisplayNamed(app->latestState, lw->outputName))
        display = wDisplayContainingGlobalPoint(app->latestState, pointer.x, pointer.y, display);
    NSString *output = wStr(display, @"name");
    NSSize size = [lw frame].size;
    int x = (int)round(pointer.x - wDouble(display, @"x") - dragGrabOffset.x);
    int y = (int)round(pointer.y - wDouble(display, @"y") - dragGrabOffset.y);
    x = MAX(8, MIN((int)(wDouble(display, @"width") - size.width) - 8, x));
    y = MAX(LMSizePanel + 8, MIN((int)(wDouble(display, @"height") - size.height) - 8, y));
    [dragTargetOutput autorelease];
    dragTargetOutput = [([output length] ? output : lw->outputName) copy];
    dragTargetSnap = wSnapGridCoord(x, y, size, display);
    [app moveCardDragToOutput:dragTargetOutput x:x y:y snap:dragTargetSnap];
}

- (void)mouseUp:(NSEvent *)event {
    if (!draggingCard) return;
    WidgetLayerWindow *lw = (WidgetLayerWindow *)[self window];
    WidgetAppController *app = (WidgetAppController *)[NSApp delegate];
    draggingCard = NO;
    int x = (int)dragTargetSnap.x, y = (int)dragTargetSnap.y;
    if (![wLiveOutputs() containsObject:dragTargetOutput]) { // That display left before the release.
        [app endCardDrag];
        return;
    }
    if ([dragTargetOutput isEqualToString:lw->outputName]) {
        [lw updatePositionX:x y:y keyboard:lw->keyboardEnabled];
        [app endCardDrag];
    } else {
        // Hold the preview in its new cell until the broker's state builds the card there.
        [app moveCardDragToOutput:dragTargetOutput x:x y:y snap:dragTargetSnap];
        [app performSelector:@selector(endCardDrag) withObject:nil afterDelay:1.0];
    }
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_move", @"op",
        wStr(widgetModel, @"widget_id"), @"widget_id",
        [NSNumber numberWithInt:x], @"x",
        [NSNumber numberWithInt:y], @"y",
        dragTargetOutput, @"output",
        nil]];
}

// Wayland Bi-Directional Drag-and-Drop
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    dragHovering = YES;
    [self setNeedsDisplay:YES];
    [apertureOverlay setNeedsDisplay:YES];
    return NSDragOperationCopy;
}

- (void)draggingExited:(id<NSDraggingInfo>)sender {
    dragHovering = NO;
    [self setNeedsDisplay:YES];
    [apertureOverlay setNeedsDisplay:YES];
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    dragHovering = NO;
    [self setNeedsDisplay:YES];
    [apertureOverlay setNeedsDisplay:YES];
    NSPasteboard *pb = [sender draggingPasteboard];
    NSArray *files = [pb propertyListForType:NSFilenamesPboardType];
    NSString *txt = [pb stringForType:NSStringPboardType];
    NSString *wid = isPreviewDraft ? @"__draft__" : wStr(widgetModel, @"widget_id");
    NSString *act = [dropAction length] ? dropAction : @"files.drop_copy";
    NSMutableDictionary *op = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"widget_action", @"op",
        wid, @"widget_id",
        act, @"action",
        dropArgs ?: [NSDictionary dictionary], @"args",
        nil];
    if ([files isKindOfClass:[NSArray class]] && [files count]) {
        [op setObject:files forKey:@"dropped_paths"];
    }
    if ([txt length]) {
        [op setObject:txt forKey:@"dropped_text"];
    }
    [[WidgetBrokerClient shared] sendOp:op];
    return YES;
}

- (NSColor *)cardFillForPalette:(LMPalette)pal {
    if (isQuickPeek || draggingCard) return [LMRawColor(pal.controlBg) colorWithAlphaComponent:0.98];
    // Variant B — Milled Wallpaper Aperture (Z - 1): 4.5% cooler matte substrate
    // blended subtly with pal.windowBg so user surface tints carry into the well.
    BOOL dark = (((pal.windowBg >> 16) & 0xff) + ((pal.windowBg >> 8) & 0xff) + (pal.windowBg & 0xff)) < 384;
    NSColor *winCol = [LMRawColor(pal.windowBg) colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
    NSColor *wellBase = dark
        ? [NSColor colorWithCalibratedRed:0.086 green:0.110 blue:0.161 alpha:1.0]  // #161C29
        : [NSColor colorWithCalibratedRed:0.918 green:0.933 blue:0.965 alpha:1.0]; // #EAEEF6
    return winCol ? ([wellBase blendedColorWithFraction:0.16 ofColor:winCol] ?: wellBase) : wellBase;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    LMPalette pal = LMPaletteCurrent();
    NSRect bounds = [self bounds];
    BOOL recessed = !isQuickPeek && !draggingCard;
    NSRect card = recessed
        ? NSMakeRect(0.75, 0.75, NSWidth(bounds) - 1.5, NSHeight(bounds) - 2.0)
        : NSInsetRect(bounds, 0.5, 0.5);
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:card xRadius:LMRadiusWindow yRadius:LMRadiusWindow];

    if (cardLifted) {
        [[LMRawColor(pal.windowBg) colorWithAlphaComponent:0.25] setFill];
        [plate fill];
        return;
    }
    if (recessed) {
        // Use [plate fill] directly (never NSGradient drawInRect:, which ignores Bezier
        // corner clipping in GNUstep and leaks square corners outside the rounded aperture).
        [[self cardFillForPalette:pal] setFill];
        [plate fill];
    } else {
        // Lifted state (Super+W Quick Peek or actively dragged card -> Z + 1 raised surface)
        [[self cardFillForPalette:pal] setFill];
        [plate fill];
        if (dragHovering || (isQuickPeek && [[self window] firstResponder] == self)) {
            [LMRawColor(pal.accentFocus) setStroke];
            [plate setLineWidth:2.0];
            [plate stroke];
        } else {
            [LMRawColor(pal.border) setStroke];
            [plate setLineWidth:1.0];
            [plate stroke];
        }
    }

    if (wBool(widgetModel, @"flipped")) {
        [self drawBackFaceInRect:bounds palette:pal];
        return;
    }

    NSDictionary *tree = wSub(widgetModel, @"tree");
    if (tree) {
        [self drawPrimitiveNode:tree palette:pal];
    }

    if (wBool(widgetModel, @"completed") && !isPreviewDraft) {
        NSDictionary *badgeAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(11, 600), NSFontAttributeName,
            LMRawColor(pal.success), NSForegroundColorAttributeName, nil];
        // The badge and Retire take the place of the card's first line.
        [[self cardFillForPalette:pal] setFill];
        NSRectFill(NSMakeRect(8, 8, NSWidth(bounds) - 16, 26));
        [@"✓ Completed" drawAtPoint:NSMakePoint(14, 16) withAttributes:badgeAttrs];
    }
}

- (void)drawBackFaceInRect:(NSRect)bounds palette:(LMPalette)pal {
    NSString *title = wStr(widgetModel, @"name");
    NSDictionary *titleAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(14, 600), NSFontAttributeName,
        LMRawColor(pal.ink), NSForegroundColorAttributeName, nil];
    [title drawInRect:NSMakeRect(14, 14, NSWidth(bounds) - 88, 20) withAttributes:titleAttrs];

    NSDictionary *prov = wSub(widgetModel, @"provenance");
    NSDictionary *metaAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(11.5, 400), NSFontAttributeName,
        LMRawColor(pal.muted), NSForegroundColorAttributeName, nil];
    NSString *line1 = [NSString stringWithFormat:@"%@  %@", wStr(prov, @"reads"), wStr(prov, @"network")];
    NSString *line2 = [NSString stringWithFormat:@"%@ · %@", wStr(prov, @"wakes"), wStr(prov, @"updated")];
    [line1 drawInRect:NSMakeRect(14, 38, NSWidth(bounds) - 28, 32) withAttributes:metaAttrs];
    if (NSHeight(bounds) >= 200) {
        [line2 drawInRect:NSMakeRect(14, 70, NSWidth(bounds) - 28, 16) withAttributes:metaAttrs];
    }
    NSString *err = wStr(prov, @"error");
    if ([err length]) {
        NSDictionary *errAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(11, 500), NSFontAttributeName,
            LMRawColor(pal.critical), NSForegroundColorAttributeName, nil];
        [err drawInRect:NSMakeRect(14, NSHeight(bounds) - 22, NSWidth(bounds) - 28, 16) withAttributes:errAttrs];
    }
}

- (void)drawPrimitiveNode:(NSDictionary *)node palette:(LMPalette)pal {
    NSString *ntype = wStr(node, @"type");
    if ([ntype isEqualToString:@"column"] || [ntype isEqualToString:@"row"] ||
        [ntype isEqualToString:@"grid"] || [ntype isEqualToString:@"stack"]) {
        for (NSDictionary *c in wArr(node, @"children")) {
            [self drawPrimitiveNode:c palette:pal];
        }
        return;
    }
    if ([ntype isEqualToString:@"spacer"] || [ntype isEqualToString:@"button"] || [ntype isEqualToString:@"switch"]) {
        return; // Mounted as real LMBarButton subviews!
    }

    NSRect fr = wFrame(node);
    NSColor *fg = wToneColor(wStr(node, @"tone"), pal);
    BOOL rtl = NO;

    if ([ntype isEqualToString:@"text"]) {
        int fsize = (int)MAX(11, wInt(node, @"fontSize"));
        int weight = (int)MAX(400, wInt(node, @"weight"));
        NSString *icon = wStr(node, @"icon");
        CGFloat tx = fr.origin.x;
        if ([icon length]) {
            wDrawCustomSymbol(icon, NSMakeRect(fr.origin.x, fr.origin.y + 1, 16, 16), LMRawColor(pal.accentText), rtl);
            tx += 21.0;
        }
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(fsize, weight), NSFontAttributeName,
            fg, NSForegroundColorAttributeName, nil];
        [wStr(node, @"text") drawInRect:NSMakeRect(tx, fr.origin.y, MAX(8, NSMaxX(fr) - tx), fr.size.height + 4)
                         withAttributes:attrs];
        return;
    }

    if ([ntype isEqualToString:@"number"] || [ntype isEqualToString:@"countdown"]) {
        int fsize = (int)MAX(12, wInt(node, @"fontSize"));
        int weight = (int)MAX(500, wInt(node, @"weight"));
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(fsize, weight), NSFontAttributeName,
            fg, NSForegroundColorAttributeName, nil];
        LMDrawTabularString(wStr(node, @"text"), NSMakePoint(fr.origin.x, fr.origin.y), attrs);
        NSString *meridiem = wStr(node, @"meridiem");
        if ([meridiem length]) {
            // AM or PM beside big clock digits, on their baseline.
            NSFont *big = [attrs objectForKey:NSFontAttributeName], *small = LMFontWeight(wDouble(node, @"meridiemSize"), weight);
            NSDictionary *smallAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                small, NSFontAttributeName, fg, NSForegroundColorAttributeName, nil];
            CGFloat mx = fr.origin.x + LMMeasureTabularString(wStr(node, @"text"), attrs).width + wDouble(node, @"meridiemGap");
            [meridiem drawAtPoint:NSMakePoint(mx, fr.origin.y + [big ascender] - [small ascender]) withAttributes:smallAttrs];
        }
        NSString *sub = wStr(node, @"label");
        if ([sub length]) {
            NSDictionary *subAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFontWeight(11.5, 400), NSFontAttributeName,
                LMRawColor(pal.muted), NSForegroundColorAttributeName, nil];
            [sub drawInRect:NSMakeRect(fr.origin.x, fr.origin.y + fsize + 4, fr.size.width, 16) withAttributes:subAttrs];
        }
        return;
    }

    if ([ntype isEqualToString:@"image"]) {
        CGFloat rad = [node objectForKey:@"radius"] ? wDouble(node, @"radius") : 8.0;
        NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:fr xRadius:rad yRadius:rad];
        NSImage *img = wCachedImage(wStr(node, @"path"));
        NSSize isz = [img size];
        [NSGraphicsContext saveGraphicsState];
        if (isz.width > 0 && isz.height > 0 && fr.size.width > 0 && fr.size.height > 0) {
            // Aspect fill: take the centered crop matching the frame's shape.
            CGFloat scale = MAX(fr.size.width / isz.width, fr.size.height / isz.height);
            NSSize crop = NSMakeSize(fr.size.width / scale, fr.size.height / scale);
            NSRect src = NSMakeRect((isz.width - crop.width) / 2, (isz.height - crop.height) / 2,
                                    crop.width, crop.height);
            [plate addClip];
            [img drawInRect:fr fromRect:src operation:NSCompositeSourceOver fraction:1.0
             respectFlipped:YES hints:nil];
        } else {
            [LMRawColor(pal.surfaceAltBg) setFill];
            [plate fill];
            [LMRawColor(pal.border) setStroke];
            [plate setLineWidth:1.0];
            [plate stroke];
            NSString *icon = wStr(node, @"fallbackIcon");
            CGFloat sz = MIN(24, MIN(fr.size.width, fr.size.height) * 0.6);
            if ([icon length])
                wDrawCustomSymbol(icon, NSMakeRect(NSMidX(fr) - sz / 2, NSMidY(fr) - sz / 2, sz, sz),
                                  LMRawColor(pal.muted), rtl);
        }
        [NSGraphicsContext restoreGraphicsState];
        return;
    }

    if ([ntype isEqualToString:@"symbol"]) {
        CGFloat sz = MAX(16, wDouble(node, @"size"));
        NSRect ir = NSMakeRect(fr.origin.x, fr.origin.y, MIN(sz, fr.size.width), MIN(sz, fr.size.height));
        wDrawCustomSymbol(wStr(node, @"name"), ir, fg, rtl);
        return;
    }

    if ([ntype isEqualToString:@"progress"]) {
        double frac = MAX(0.0, MIN(1.0, wDouble(node, @"fraction")));
        NSString *style = wStr(node, @"style");
        if ([style isEqualToString:@"circular"]) {
            CGFloat rad = MIN(fr.size.width, fr.size.height) * 0.38;
            NSPoint c = NSMakePoint(NSMidX(fr), NSMidY(fr));
            NSBezierPath *bg = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x - rad, c.y - rad, rad * 2, rad * 2)];
            [wTrackColor(pal) setStroke];
            [bg setLineWidth:3.5];
            [bg stroke];
            if (frac > 0.005) {
                NSBezierPath *arc = [NSBezierPath bezierPath];
                [arc appendBezierPathWithArcWithCenter:c radius:rad startAngle:-90 endAngle:(-90 + 360.0 * frac) clockwise:NO];
                [fg setStroke];
                [arc setLineWidth:3.5];
                [arc setLineCapStyle:NSRoundLineCapStyle];
                [arc stroke];
            }
        } else {
            NSString *lbl = wStr(node, @"label");
            CGFloat ty = fr.origin.y + ([lbl length] ? 17.0 : 4.0);
            if ([lbl length]) {
                NSDictionary *la = [NSDictionary dictionaryWithObjectsAndKeys:
                    LMFontWeight(11.5, 400), NSFontAttributeName,
                    LMRawColor(pal.muted), NSForegroundColorAttributeName, nil];
                [lbl drawInRect:NSMakeRect(fr.origin.x, fr.origin.y, fr.size.width - 42, 15) withAttributes:la];
                LMDrawTabularString(wStr(node, @"percentText"), NSMakePoint(NSMaxX(fr) - 36, fr.origin.y), la);
            }
            NSRect tr = NSMakeRect(fr.origin.x, ty, fr.size.width, 6.0);
            [[NSBezierPath bezierPathWithRoundedRect:tr xRadius:3 yRadius:3] setClip];
            [wTrackColor(pal) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:tr xRadius:3 yRadius:3] fill];
            if (frac > 0.0) {
                NSRect fillR = NSMakeRect(fr.origin.x, ty, MAX(6.0, fr.size.width * frac), 6.0);
                [fg setFill];
                [[NSBezierPath bezierPathWithRoundedRect:fillR xRadius:3 yRadius:3] fill];
            }
            [[NSBezierPath bezierPathWithRect:[self bounds]] setClip];
        }
        return;
    }

    if ([ntype isEqualToString:@"gauge"]) {
        // The solver supplies all geometry, so this matches _paint_gauge_cairo in widgets.py.
        NSDictionary *dial = wSub(node, @"dial");
        NSPoint c = NSMakePoint(wDouble(dial, @"cx"), wDouble(dial, @"cy"));
        CGFloat rad = wDouble(dial, @"radius"), stroke = wDouble(dial, @"stroke");
        CGFloat start = wDouble(dial, @"start"), active = wDouble(dial, @"active");
        [NSGraphicsContext saveGraphicsState];
        wStrokeBand(c, rad, start, wDouble(dial, @"sweep"), stroke, wTrackColor(pal));
        if (active > 0) wStrokeBand(c, rad, start, active, stroke, fg);
        if ([dial objectForKey:@"targetAngle"]) {
            double angle = wDouble(dial, @"targetAngle") * M_PI / 180.0;
            CGFloat inner = rad - stroke / 2 - 1.5, outer = rad + stroke / 2 + 1.5;
            NSBezierPath *tick = [NSBezierPath bezierPath];
            [tick moveToPoint:NSMakePoint(c.x + inner * cos(angle), c.y + inner * sin(angle))];
            [tick lineToPoint:NSMakePoint(c.x + outer * cos(angle), c.y + outer * sin(angle))];
            // A card-colored gap keeps the ink tick crisp over both the track and the active band.
            [[self cardFillForPalette:pal] setStroke];
            [tick setLineWidth:6.0];
            [tick stroke];
            [LMRawColor(pal.ink) setStroke];
            [tick setLineWidth:2.0];
            [tick stroke];
        }
        [NSGraphicsContext restoreGraphicsState];
        NSColor *muted = LMRawColor(pal.muted);
        CGFloat valueW = wDouble(node, @"valueW");
        wDrawTabular(wStr(node, @"value"), c.x, wDouble(node, @"valueY"), valueW, 0.5,
                     wDouble(node, @"valueFontSize"), 600, wBool(node, @"hasData") ? LMRawColor(pal.ink) : muted);
        wDrawTabular(wStr(node, @"unit"), c.x, wDouble(node, @"unitY"), valueW, 0.5, 11, 400, muted);
        wDrawTabular(wStr(node, @"label"), c.x, wDouble(node, @"labelY"), fr.size.width, 0.5, 11.5, 400, muted);
        wDrawTabular(wStr(node, @"sublabel"), c.x, wDouble(node, @"sublabelY"), fr.size.width, 0.5, 11.5, 400, muted);
        return;
    }

    if ([ntype isEqualToString:@"sparkline"]) {
        NSDictionary *lb = wSub(node, @"labelBox"), *db = wSub(node, @"deltaBox"), *cb = wSub(node, @"currentBox");
        CGFloat mid = fr.origin.y + 7.5;
        wDrawTabular(wStr(node, @"label"), wDouble(lb, @"x"), mid, wDouble(lb, @"w"), 0, 11.5, 400, LMRawColor(pal.muted));
        wDrawTabular(wStr(node, @"delta"), wDouble(db, @"x") + wDouble(db, @"w"), mid, wDouble(db, @"w"), 1, 11.5, 500,
                     wToneColor(wStr(node, @"deltaTone"), pal));
        wDrawTabular(wStr(node, @"current"), wDouble(cb, @"x") + wDouble(cb, @"w"), mid, wDouble(cb, @"w"), 1, 12, 600,
                     LMRawColor(pal.ink));

        NSString *style = wStr(node, @"style");
        if ([style isEqualToString:@"bars"]) {
            for (NSDictionary *bar in wArr(node, @"bars")) {
                NSRect br = NSMakeRect(wDouble(bar, @"x"), wDouble(bar, @"y"), wDouble(bar, @"w"), wDouble(bar, @"h"));
                CGFloat radius = MIN(2.5, MIN(NSWidth(br), NSHeight(br)) / 2);
                [(wBool(bar, @"latest") ? fg : [fg colorWithAlphaComponent:0.48]) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:br xRadius:radius yRadius:radius] fill];
            }
            return;
        }
        NSArray *rawVals = wArr(node, @"values");
        double vals[32], low = wDouble(node, @"low"), high = wDouble(node, @"high");
        NSUInteger count = MIN([rawVals count], 32);
        for (NSUInteger i = 0; i < count; i++) {
            id item = [rawVals objectAtIndex:i];
            vals[i] = item == [NSNull null] ? NAN : [item doubleValue] - low;
        }
        NSDictionary *pr = wSub(node, @"plot");
        NSRect plot = NSMakeRect(wDouble(pr, @"x"), wDouble(pr, @"y"), wDouble(pr, @"w"), wDouble(pr, @"h"));
        LMChartDraw(plot, vals, count, count, high - low, fg, ![style isEqualToString:@"line"]);
        return;
    }

    if ([ntype isEqualToString:@"list"]) {
        NSArray *rows = wArr(node, @"rows");
        if (![rows count]) {
            NSDictionary *ea = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFontWeight(12.5, 400), NSFontAttributeName,
                LMRawColor(pal.muted), NSForegroundColorAttributeName, nil];
            [wStr(node, @"emptyText") drawInRect:NSMakeRect(fr.origin.x, fr.origin.y + 2, fr.size.width, 18) withAttributes:ea];
        } else {
            CGFloat ry = fr.origin.y;
            NSDictionary *ta = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFontWeight(13, 500), NSFontAttributeName,
                LMRawColor(pal.ink), NSForegroundColorAttributeName, nil];
            NSDictionary *da = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFontWeight(11.5, 400), NSFontAttributeName,
                LMRawColor(pal.muted), NSForegroundColorAttributeName, nil];
            for (NSDictionary *row in rows) {
                NSRect rowBg = NSMakeRect(fr.origin.x, ry, fr.size.width, 24);
                [[LMRawColor(pal.surfaceAltBg) colorWithAlphaComponent:0.65] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:rowBg xRadius:6 yRadius:6] fill];
                NSString *det = wStr(row, @"detail");
                CGFloat dw = [det length] ? ceil(LMMeasureTabularString(det, da).width) + 8.0 : 0.0;  // right-aligned
                [wStr(row, @"title") drawInRect:NSMakeRect(fr.origin.x + 8, ry + 4, MAX(16, fr.size.width - dw - 16), 17)
                                 withAttributes:ta];
                if ([det length]) {
                    LMDrawTabularString(det, NSMakePoint(NSMaxX(fr) - dw, ry + 5), da);
                }
                ry += 28.0;
            }
        }
        return;
    }

    if ([ntype isEqualToString:@"dropTarget"]) {
        NSBezierPath *well = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(fr, 0.5, 0.5) xRadius:8 yRadius:8];
        [[LMRawColor(pal.accentSoft) colorWithAlphaComponent:(dragHovering ? 0.45 : 0.18)] setFill];
        [well fill];
        CGFloat dash[2] = { 4.0, 3.0 };
        [well setLineDash:dash count:2 phase:0];
        [LMRawColor(dragHovering ? pal.accentFocus : pal.outline) setStroke];
        [well setLineWidth:1.0];
        [well stroke];
        wDrawCustomSymbol(@"drop", NSMakeRect(fr.origin.x + 10, NSMidY(fr) - 8, 16, 16), LMRawColor(pal.accentText), rtl);
        NSDictionary *da = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(12, 500), NSFontAttributeName,
            LMRawColor(pal.muted), NSForegroundColorAttributeName, nil];
        [wStr(node, @"label") drawInRect:NSMakeRect(fr.origin.x + 30, NSMidY(fr) - 8, MAX(16, fr.size.width - 38), 16)
                          withAttributes:da];
        return;
    }
}
@end

// ============================================================================
// Per-Widget Wayland Layer-Shell Window (`BOTTOM` at rest, `OVERLAY` in Peek)
// ============================================================================

@implementation WidgetLayerWindow
- (id)initForWidget:(NSDictionary *)model layer:(unsigned)layer peek:(BOOL)peek {
    GSDisplayServer *server = GSCurrentServer();
    NSArray *outputs = wLiveOutputs();
    // A bay never spills onto another display while the broker catches up with an undock.
    NSString *chosenOut = wStr(model, @"output");
    if (![chosenOut length] && [outputs count]) chosenOut = [outputs objectAtIndex:0];
    if (![outputs containsObject:chosenOut]) {
        [self release];
        return nil;
    }
    CGFloat w = MAX(120, wDouble(model, @"width"));
    CGFloat h = MAX(80, wDouble(model, @"height"));
    NSRect rect = NSMakeRect(0, 0, w, h);

    if ((self = [super initWithContentRect:rect styleMask:NSBorderlessWindowMask backing:NSBackingStoreBuffered defer:NO])) {
        widgetID = [wStr(model, @"widget_id") copy];
        outputName = [chosenOut copy];
        layerRole = layer;
        posX = (int)wInt(model, @"x");
        posY = (int)wInt(model, @"y");
        keyboardEnabled = peek;
        [self setReleasedWhenClosed:NO];
        [self setOpaque:NO];
        [self setBackgroundColor:[NSColor clearColor]];

        WidgetCardView *card = [[[WidgetCardView alloc] initWithFrame:rect] autorelease];
        [card configureWithModel:model draft:NO peek:peek];
        [self setContentView:card];

        if (![server setDesktopLayer:layer
                           forWindow:[self windowNumber]
                              output:chosenOut
                           namespace:@"lumenstep-widget"
                             anchors:LMWAnchorTopLeft
                                size:rect.size
                                zone:-1
                              bottom:0
                        clickThrough:NO]) {
            [self close];
            [self release];
            return nil;
        }
        [self orderFront:nil];
        [server desktopKeyboard:(peek ? 2 : 0) forWindow:[self windowNumber] top:posY left:posX];
    }
    return self;
}

- (void)dealloc {
    [widgetID release];
    [outputName release];
    [super dealloc];
}

- (void)updatePositionX:(int)x y:(int)y keyboard:(BOOL)kb {
    posX = x;
    posY = y;
    keyboardEnabled = kb;
    [GSCurrentServer() desktopKeyboard:(kb ? 2 : 0) forWindow:[self windowNumber] top:posY left:posX];
}

// Secondary click means the card everywhere on it, including over its buttons and fields.
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSRightMouseDown) {
        [(WidgetCardView *)[self contentView] rightMouseDown:event];
        return;
    }
    [super sendEvent:event];
}

- (void)layerClosed {
    surfaceClosed = YES;
    [super layerClosed];
}

- (BOOL)canBecomeKeyWindow { return keyboardEnabled || wBool(((WidgetCardView *)[self contentView])->widgetModel, @"flipped"); }
- (BOOL)canBecomeMainWindow { return NO; }

- (void)layerEnteredOutput:(NSString *)name {
    [outputName autorelease];
    outputName = [name copy];
}
@end

// ============================================================================
// Quick Peek Floating Top Pill (`Super+W`)
// ============================================================================

@interface FlippedCardBox : NSView {
@public
    BOOL sidebarTone;
    CGFloat radius;
}
@end
@implementation FlippedCardBox
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    LMPalette pal = LMPaletteCurrent();
    NSRect r = NSInsetRect([self bounds], 0.5, 0.5);
    CGFloat rad = radius > 0 ? radius : 12.0;
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:rad yRadius:rad];
    [LMRawColor(sidebarTone ? pal.sidebarBg : pal.controlBg) setFill];
    [p fill];
    [LMRawColor(pal.border) setStroke];
    [p setLineWidth:1.0];
    [p stroke];
}
@end

@interface FlippedContainerView : NSView
@end
@implementation FlippedContainerView
- (BOOL)isFlipped { return YES; }
@end

// Snap ghost: a 10% accent wash with a 1.5-unit dashed accent outline marking the grid
// cell a dragged card will land on. It is click-through and never takes keyboard focus.
@interface WidgetSnapGhostView : NSView
@end
@implementation WidgetSnapGhostView
- (BOOL)isOpaque { return NO; }
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    LMPalette pal = LMPaletteCurrent();
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds], 0.75, 0.75)
                                                          xRadius:LMRadiusWindow yRadius:LMRadiusWindow];
    [[LMRawColor(pal.accentFill) colorWithAlphaComponent:0.10] setFill];
    [shape fill];
    CGFloat dash[2] = { 6.0, 4.0 };
    [shape setLineDash:dash count:2 phase:0];
    [shape setLineWidth:1.5];
    [[LMRawColor(pal.accentFocus) colorWithAlphaComponent:0.65] setStroke];
    [shape stroke];
}
@end

// Drop-to-pin target. It exists only while the broker reports an eligible drag,
// so idle wallpaper keeps no surface above it.
@interface WallpaperDropZoneView : NSView {
@public
    WidgetAppController *controller;
    NSString *outputName;
    NSArray *dragPaths; // Broker's copy, for drags whose pasteboard arrives empty.
    BOOL hovering;
}
@end
@implementation WallpaperDropZoneView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)dealloc { [outputName release]; [dragPaths release]; [super dealloc]; }
- (NSString *)accessibilityRole { return NSAccessibilityButtonRole; }
- (NSString *)accessibilityLabel { return @"Drop to Keep on Desktop"; }
- (void)setHovering:(BOOL)value {
    hovering = value;
    [self setNeedsDisplay:YES];
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    (void)sender;
    [self setHovering:YES];
    return NSDragOperationCopy;
}
- (void)draggingExited:(id<NSDraggingInfo>)sender {
    (void)sender;
    [self setHovering:NO];
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    id files = [[sender draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    NSArray *paths = [files isKindOfClass:[NSArray class]] && [files count] ? files : dragPaths;
    [self setHovering:NO];
    if (![paths count]) return NO;
    [controller commitWallpaperDrop:paths forOutput:outputName];
    return YES;
}
- (void)mouseUp:(NSEvent *)event {
    (void)event;
    if ([dragPaths count]) [controller commitWallpaperDrop:dragPaths forOutput:outputName];
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    LMPalette pal = LMPaletteCurrent();
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds], 1, 1)
                                                         xRadius:LMRadiusWindow yRadius:LMRadiusWindow];
    [[LMRawColor(pal.controlBg) colorWithAlphaComponent:0.96] setFill];
    [card fill];
    if (hovering) {
        [[LMRawColor(pal.accentSoft) colorWithAlphaComponent:0.45] setFill];
        [card fill];
        [card setLineWidth:2.0];
    } else {
        CGFloat dash[2] = { 6.0, 4.0 };
        [card setLineDash:dash count:2 phase:0];
        [card setLineWidth:1.5];
    }
    [LMRawColor(pal.accentFocus) setStroke];
    [card stroke];

    [[LMRawColor(pal.accentSoft) colorWithAlphaComponent:0.65] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(16, 16, 32, 32)] fill];
    LMDrawIcon(LMIconPlus, NSMakeRect(24, 24, 16, 16), LMRawColor(pal.accentText), NO);

    NSDictionary *title = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(13, 600), NSFontAttributeName,
        LMRawColor(pal.ink), NSForegroundColorAttributeName, nil];
    NSDictionary *caption = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(11, 400), NSFontAttributeName,
        LMRawColor(pal.muted), NSForegroundColorAttributeName, nil];
    CGFloat width = NSWidth([self bounds]) - 68;
    [@"Drop to Keep on Desktop" drawInRect:NSMakeRect(60, 14, width, 18) withAttributes:title];
    [@"Folder, note, calendar, contact or .lumenwidget" drawInRect:NSMakeRect(60, 34, width, 16)
                                                   withAttributes:caption];
}
@end

@interface QuickPeekBarView : NSView
@end
@implementation QuickPeekBarView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    LMPalette pal = LMPaletteCurrent();
    NSRect r = NSInsetRect([self bounds], 0.5, 0.5);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:20 yRadius:20];
    [[LMRawColor(pal.headerBg) colorWithAlphaComponent:0.96] setFill];
    [p fill];
    [LMRawColor(pal.accentBorder) setStroke];
    [p setLineWidth:1.0];
    [p stroke];

    wDrawCustomSymbol(@"star", NSMakeRect(16, 13, 16, 16), LMRawColor(pal.accentText), NO);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(13, 600), NSFontAttributeName,
        LMRawColor(pal.ink), NSForegroundColorAttributeName, nil];
    [@"Widgets Peek" drawAtPoint:NSMakePoint(38, 12) withAttributes:attrs];
}
@end

// ============================================================================
// Widget Studio ("Browse Widgets" & "Create My Widget" AI Studio)
// ============================================================================

@interface CatalogCardButton : LMBarButton {
@public
    NSString *templateID;
    BOOL customizeMode;
}
@end
@implementation CatalogCardButton
- (void)dealloc { [templateID release]; [super dealloc]; }
@end

// Opens with Space, Return or Down. Tab still moves on.
@interface PlacementChoice : LMChoice
@end
@implementation PlacementChoice
- (NSString *)accessibilityLabel { return @"Place new widgets on"; }
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
    if (key == NSTabCharacter) [[self window] selectKeyViewFollowingView:self];
    else if (key == NSBackTabCharacter) [[self window] selectKeyViewPrecedingView:self];
    else if (key == ' ' || key == '\r' || key == NSDownArrowFunctionKey) [super keyDown:event];
    else [[self nextResponder] keyDown:event];
}
@end

@interface StudioRootView : NSView {
@public
    WidgetAppController *controller;
    LMSegments *modeSegments;
    LMBarButton *headerCreateBtn;
    NSTextField *placementLabel;
    PlacementChoice *placementChoice;
    NSScrollView *leftScroll;
    NSView *leftDoc;
    NSView *rightStage;
    NSTextField *searchField;
    NSTextField *promptField;
    LMBarButton *generateBtn;
    LMBarButton *undoBtn;
    LMBarButton *redoBtn;
    LMSegments *sizeSegments;
    LMBarButton *flipDraftBtn;
    LMBarButton *commitDraftBtn;
    WidgetCardView *draftCardView;
}
- (void)rebuildWithState:(NSDictionary *)state;
@end

@implementation StudioRootView
- (BOOL)isFlipped { return YES; }

- (id)initWithFrame:(NSRect)frame controller:(WidgetAppController *)ctrl {
    if ((self = [super initWithFrame:frame])) {
        controller = ctrl;
        [self registerForDraggedTypes:[NSArray arrayWithObjects:NSFilenamesPboardType, nil]];

        modeSegments = [[LMSegments alloc] initWithFrame:NSMakeRect(24, LMSizeHeader + 10, 468, 32)
                                                  labels:[NSArray arrayWithObjects:@"Browse Widgets", @"Create My Widget", @"On My Desktop", nil]
                                                  target:self
                                                  action:@selector(modeChanged:)];
        [self addSubview:modeSegments];

        headerCreateBtn = [[CreateWidgetButton alloc] initWithFrame:NSMakeRect(NSWidth(frame) - 136, LMSizeHeader + 10, 112, 32)];
        [headerCreateBtn configure:@"Create My Widget" label:@"+ Create" selected:NO palette:LMPaletteCurrent()];
        [headerCreateBtn setPrimary:YES];
        [headerCreateBtn setTarget:self];
        [headerCreateBtn setAction:@selector(jumpToCreate:)];
        [self addSubview:headerCreateBtn];

        placementLabel = [[NSTextField alloc] initWithFrame:NSZeroRect];
        [placementLabel setEditable:NO]; [placementLabel setBezeled:NO]; [placementLabel setDrawsBackground:NO];
        [placementLabel setFont:LMFontWeight(13, 400)];
        [placementLabel setStringValue:@"Place on"];
        [self addSubview:placementLabel];
        placementChoice = [[PlacementChoice alloc] initWithFrame:NSZeroRect pullsDown:NO];
        [placementChoice setToolTip:@"Place new widgets on"];
        [placementChoice setTarget:self];
        [placementChoice setAction:@selector(placementChanged:)];
        [self addSubview:placementChoice];

        leftScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(24, LMSizeHeader + 54, 420, NSHeight(frame) - LMSizeHeader - 74)];
        [leftScroll setHasVerticalScroller:YES];
        [leftScroll setDrawsBackground:NO];
        [self addSubview:leftScroll];

        rightStage = [[FlippedContainerView alloc] initWithFrame:NSMakeRect(460, LMSizeHeader + 54, NSWidth(frame) - 484, NSHeight(frame) - LMSizeHeader - 74)];
        [self addSubview:rightStage];
    }
    return self;
}

- (void)dealloc {
    [modeSegments release];
    [headerCreateBtn release];
    [placementLabel release];
    [placementChoice release];
    [leftScroll release];
    [rightStage release];
    [searchField release];
    [promptField release];
    [generateBtn release];
    [undoBtn release];
    [redoBtn release];
    [sizeSegments release];
    [flipDraftBtn release];
    [commitDraftBtn release];
    [draftCardView release];
    [super dealloc];
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return NSDragOperationCopy;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray *files = [[sender draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    if ([files isKindOfClass:[NSArray class]] && [files count]) {
        [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"drop_bind", @"op",
            files, @"paths",
            [NSNumber numberWithBool:YES], @"place",
            [controller placementOutput], @"output",
            nil]];
        return YES;
    }
    return NO;
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    if (controller && controller->latestState) {
        [self rebuildWithState:controller->latestState];
    }
}

- (void)modeChanged:(id)sender {
    NSInteger idx = [modeSegments selectedIndex];
    NSString *mode = idx == 1 ? @"create" : (idx == 2 ? @"installed" : @"browse");
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"studio_mode", @"op", mode, @"mode", nil]];
}

- (void)jumpToCreate:(id)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"studio_mode", @"op", @"create", @"mode", nil]];
}

- (void)placementChanged:(id)sender {
    NSArray *displays = wArr(controller->latestState, @"outputs");
    NSInteger index = [placementChoice indexOfSelectedItem];
    if (index < 0 || index >= (NSInteger)[displays count]) return;
    [controller->chosenPlacement autorelease];
    controller->chosenPlacement = [wStr([displays objectAtIndex:index], @"name") copy];
}

// Browse and a new draft can add a widget, so with two or more displays they say where it will go.
- (void)layoutHeaderForMode:(NSInteger)modeIdx state:(NSDictionary *)state {
    NSArray *displays = wArr(state, @"outputs");
    BOOL editing = modeIdx == 1 && [wStr(wSub(state, @"draft"), @"editing_id") length];
    BOOL choose = [displays count] >= 2 && modeIdx != 2 && !editing;
    CGFloat width = NSWidth([self bounds]), y = LMSizeHeader + 10;
    BOOL compact = width < 880;
    CGFloat createW = choose && compact ? 92 : 112;
    [headerCreateBtn setHidden:(modeIdx == 1)];
    [headerCreateBtn setFrame:NSMakeRect(width - 24 - createW, y, createW, 32)];
    [placementChoice setHidden:!choose];
    [placementLabel setHidden:(!choose || compact)];
    if (!choose) return;

    CGFloat right = modeIdx == 1 ? width - 24 : width - 24 - createW - LMSpace2;
    CGFloat choiceW = MIN(184, right - NSMaxX([modeSegments frame]) - LMSpace2);
    [placementChoice setFrame:NSMakeRect(right - choiceW, y, choiceW, 32)];
    [placementLabel setTextColor:LMRawColor(LMPaletteCurrent().muted)];
    [placementLabel setFrame:NSMakeRect(right - choiceW - 60, y + 7, 58, 18)];
    if ([placementChoice accessibilityExpanded]) return; // Leave an open list alone.
    [placementChoice removeAllItems];
    NSString *current = [controller placementOutput];
    for (NSDictionary *display in displays) {
        [placementChoice addItemWithTitle:wStr(display, @"label")];
        if ([wStr(display, @"name") isEqualToString:current])
            [placementChoice selectItemAtIndex:[placementChoice numberOfItems] - 1];
    }
}

- (void)selectCategoryButton:(LMBarButton *)sender {
    [controller->selectedCategory autorelease];
    controller->selectedCategory = [[sender command] copy];
    [self rebuildWithState:controller->latestState];
}

- (void)searchChanged:(NSTextField *)sender {
    [controller->searchQuery autorelease];
    controller->searchQuery = [[sender stringValue] copy];
    [self rebuildWithState:controller->latestState];
}

- (void)placeOrCustomizeTemplate:(CatalogCardButton *)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"place_template", @"op",
        sender->templateID ?: @"", @"template_id",
        [NSNumber numberWithBool:sender->customizeMode], @"customize_first",
        [controller placementOutput], @"output",
        nil]];
}

- (void)useStarterPrompt:(LMBarButton *)sender {
    NSString *p = [sender command];
    if (![p length]) return;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"draft_prompt", @"op",
        p, @"prompt",
        [NSNumber numberWithBool:NO], @"refine",
        nil]];
}

- (void)submitCreatePrompt:(id)sender {
    NSString *txt = [promptField stringValue];
    if (![txt length]) return;
    NSArray *msgs = wArr(wSub(controller->latestState, @"draft"), @"messages");
    BOOL isRefine = [msgs count] > 0;
    [promptField setStringValue:@""];
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"draft_prompt", @"op",
        txt, @"prompt",
        [NSNumber numberWithBool:isRefine], @"refine",
        nil]];
}

- (void)submitFreshPrompt:(id)sender {
    NSString *txt = [promptField stringValue];
    if (![txt length]) return;
    [promptField setStringValue:@""];
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"draft_prompt", @"op",
        txt, @"prompt",
        [NSNumber numberWithBool:NO], @"refine",
        nil]];
}

- (void)undoDraft:(id)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"draft_undo" forKey:@"op"]];
}

- (void)redoDraft:(id)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"draft_redo" forKey:@"op"]];
}

- (void)undo:(id)sender {
    [self undoDraft:sender];
}

- (void)redo:(id)sender {
    [self redoDraft:sender];
}

- (void)draftSizeChanged:(id)sender {
    NSInteger idx = [sizeSegments selectedIndex];
    NSString *sz = idx == 0 ? @"small" : (idx == 2 ? @"large" : @"wide");
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"draft_size", @"op", sz, @"size", nil]];
}

- (void)flipDraft:(id)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"draft_flip" forKey:@"op"]];
}

- (void)commitDraft:(id)sender {
    // An edited widget stays on its own display.
    BOOL editing = [wStr(wSub(controller->latestState, @"draft"), @"editing_id") length] > 0;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"draft_commit", @"op",
        editing ? @"" : [controller placementOutput], @"output",
        nil]];
}

- (void)editPlacedWidget:(LMBarButton *)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"studio_open", @"op",
        @"create", @"mode",
        [sender command] ?: @"", @"widget_id",
        nil]];
}

- (void)flipPlacedWidget:(LMBarButton *)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_flip", @"op",
        [sender command] ?: @"", @"widget_id",
        nil]];
}

- (void)removePlacedWidget:(LMBarButton *)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_remove", @"op",
        [sender command] ?: @"", @"widget_id",
        nil]];
}

// An empty output asks the broker for the display that is showing this window.
- (void)bringPlacedWidgetHere:(LMBarButton *)sender {
    wSendMoveToDisplay([sender command], @"");
}

- (void)movePlacedWidgetFromMenu:(NSMenuItem *)item {
    NSArray *move = [item representedObject];
    wSendMoveToDisplay([move objectAtIndex:0], [move objectAtIndex:1]);
}

// One other display: move there. More: ask which.
- (void)movePlacedWidget:(LMBarButton *)sender {
    NSString *wid = [sender command];
    NSArray *others = wOtherDisplays(controller->latestState, wid);
    if ([others count] < 2) {
        if ([others count]) wSendMoveToDisplay(wid, wStr([others objectAtIndex:0], @"name"));
        return;
    }
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Move to Display"] autorelease];
    for (NSDictionary *display in others) {
        NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:wStr(display, @"label")
                                                       action:@selector(movePlacedWidgetFromMenu:)
                                                keyEquivalent:@""] autorelease];
        [item setTarget:self];
        [item setRepresentedObject:[NSArray arrayWithObjects:wid, wStr(display, @"name"), nil]];
        [menu addItem:item];
    }
    [sender showMenu:menu];
}

- (void)undoRemovePlaced:(id)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"undo_remove" forKey:@"op"]];
}

- (void)rebuildWithState:(NSDictionary *)state {
    if (!state) return;
    LMPalette pal = LMPaletteCurrent();
    NSRect b = [self bounds];
    NSString *mode = wStr(state, @"studio_mode");
    NSInteger modeIdx = [mode isEqualToString:@"create"] ? 1 : ([mode isEqualToString:@"installed"] ? 2 : 0);
    [modeSegments setSelectedIndex:modeIdx];
    [self layoutHeaderForMode:modeIdx state:state];

    NSArray *rightSubs = [[[rightStage subviews] copy] autorelease];
    for (NSView *sv in rightSubs) [sv removeFromSuperview];

    CGFloat bodyY = LMSizeHeader + 54;
    CGFloat bodyH = MAX(240, NSHeight(b) - bodyY - 20);

    if (modeIdx == 0) {
        // ==================== BROWSE WIDGETS ====================
        CGFloat catW = 196;
        [leftScroll setFrame:NSMakeRect(24, bodyY, catW, bodyH)];
        [rightStage setFrame:NSMakeRect(24 + catW + 16, bodyY, NSWidth(b) - catW - 64, bodyH)];

        NSArray *cats = wArr(state, @"categories");
        CGFloat catsContentH = [cats count] * 36 + 12;
        [leftScroll setHasVerticalScroller:(catsContentH > bodyH)];
        CGFloat catClipW = MAX(140, [leftScroll contentSize].width - (catsContentH > bodyH ? 8 : 0));
        FlippedContainerView *catView = [[[FlippedContainerView alloc] initWithFrame:NSMakeRect(0, 0, catClipW, MAX(bodyH, catsContentH))] autorelease];
        CGFloat cy = 4;
        NSString *selCat = [controller->selectedCategory length] ? controller->selectedCategory : @"all";
        for (NSDictionary *cat in cats) {
            NSString *cid = wStr(cat, @"id");
            BOOL active = [cid isEqualToString:selCat];
            LMBarButton *cb = [[[LMBarButton alloc] initWithFrame:NSMakeRect(0, cy, catClipW - 4, 32)] autorelease];
            [cb configure:cid label:wStr(cat, @"label") selected:active palette:pal];
            [cb setToolTip:wStr(cat, @"label")];
            [cb setTonal:active];
            [cb setTarget:self];
            [cb setAction:@selector(selectCategoryButton:)];
            [catView addSubview:cb];
            cy += 36;
        }
        [leftScroll setDocumentView:catView];

        CGFloat rw = NSWidth([rightStage bounds]);
        [searchField release];
        searchField = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, MIN(320, rw - 16), 32)];
        [searchField setFont:LMFontWeight(13.5, 400)];
        [searchField setStringValue:(controller->searchQuery ?: @"")];
        if ([searchField respondsToSelector:@selector(cell)] && [[searchField cell] respondsToSelector:@selector(setPlaceholderString:)]) {
            [[searchField cell] setPlaceholderString:@"Search templates or drop a folder / file…"];
        }
        [searchField setTarget:self];
        [searchField setAction:@selector(searchChanged:)];
        [rightStage addSubview:searchField];

        CGFloat gridH = MAX(120, bodyH - 42);
        NSScrollView *gridScroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(0, 42, rw, gridH)] autorelease];
        [gridScroll setDrawsBackground:NO];

        NSArray *catalog = wArr(state, @"catalog");
        NSMutableArray *filtered = [NSMutableArray array];
        NSString *q = [(controller->searchQuery ?: @"") lowercaseString];
        for (NSDictionary *item in catalog) {
            if (![selCat isEqualToString:@"all"] && ![wStr(item, @"category") isEqualToString:selCat]) continue;
            if ([q length]) {
                NSString *hay = [[NSString stringWithFormat:@"%@ %@ %@",
                    wStr(item, @"name"), wStr(item, @"description"), wStr(item, @"prompt_card")] lowercaseString];
                if ([hay rangeOfString:q].location == NSNotFound) continue;
            }
            [filtered addObject:item];
        }

        CGFloat cardH = 108;
        CGFloat cardsTotalH = [filtered count] * (cardH + 12);
        BOOL gridNeedsScroll = cardsTotalH > gridH;
        [gridScroll setHasVerticalScroller:gridNeedsScroll];
        CGFloat gridClipW = MAX(280, [gridScroll contentSize].width);
        CGFloat boxW = gridClipW - (gridNeedsScroll ? 12 : 0);
        CGFloat docH = MAX(gridH, cardsTotalH + 4);
        FlippedContainerView *cardsDoc = [[[FlippedContainerView alloc] initWithFrame:NSMakeRect(0, 0, gridClipW, docH)] autorelease];
        CGFloat iy = 0;
        for (NSDictionary *item in filtered) {
            FlippedCardBox *box = [[[FlippedCardBox alloc] initWithFrame:NSMakeRect(0, iy, boxW, cardH)] autorelease];
            box->radius = 12.0;

            CGFloat addW = 98, custW = 96;
            CGFloat addX = boxW - 18 - addW;
            CGFloat custX = addX - 8 - custW;
            CGFloat copyW = MAX(120, custX - 18 - 12);

            NSTextField *tLbl = [[[NSTextField alloc] initWithFrame:NSMakeRect(18, 12, copyW, 22)] autorelease];
            [tLbl setEditable:NO]; [tLbl setBezeled:NO]; [tLbl setDrawsBackground:NO];
            [tLbl setFont:LMFontWeight(15, 600)];
            [tLbl setTextColor:LMRawColor(pal.ink)];
            [tLbl setStringValue:wStr(item, @"name")];
            [box addSubview:tLbl];

            NSTextField *dLbl = [[[NSTextField alloc] initWithFrame:NSMakeRect(18, 36, copyW, 20)] autorelease];
            [dLbl setEditable:NO]; [dLbl setBezeled:NO]; [dLbl setDrawsBackground:NO];
            [dLbl setFont:LMFontWeight(13, 400)];
            [dLbl setTextColor:LMRawColor(pal.muted)];
            [dLbl setStringValue:wStr(item, @"description")];
            [box addSubview:dLbl];

            NSTextField *pLbl = [[[NSTextField alloc] initWithFrame:NSMakeRect(18, 62, boxW - 36, 34)] autorelease];
            [pLbl setEditable:NO]; [pLbl setBezeled:NO]; [pLbl setDrawsBackground:NO];
            [pLbl setFont:LMFontWeight(12, 500)];
            [pLbl setTextColor:LMRawColor(pal.accentText)];
            [pLbl setStringValue:[NSString stringWithFormat:@"Prompt: “%@”", wStr(item, @"prompt_card")]];
            [box addSubview:pLbl];

            NSString *tid = wStr(item, @"template_id");
            CatalogCardButton *custBtn = [[[CatalogCardButton alloc] initWithFrame:NSMakeRect(custX, 14, custW, 32)] autorelease];
            custBtn->templateID = [tid copy];
            custBtn->customizeMode = YES;
            [custBtn configure:[@"Customize " stringByAppendingString:wStr(item, @"name")] label:@"Customize…" selected:NO palette:pal];
            [custBtn setOutlined:YES];
            [custBtn setTarget:self];
            [custBtn setAction:@selector(placeOrCustomizeTemplate:)];
            [box addSubview:custBtn];

            CatalogCardButton *addBtn = [[[CatalogCardButton alloc] initWithFrame:NSMakeRect(addX, 14, addW, 32)] autorelease];
            addBtn->templateID = [tid copy];
            addBtn->customizeMode = NO;
            [addBtn configure:[@"Add " stringByAppendingString:wStr(item, @"name")] label:@"Add" selected:NO palette:pal];
            [addBtn setPrimary:YES];
            [addBtn setTarget:self];
            [addBtn setAction:@selector(placeOrCustomizeTemplate:)];
            [box addSubview:addBtn];

            [cardsDoc addSubview:box];
            iy += cardH + 12;
        }
        [gridScroll setDocumentView:cardsDoc];
        [rightStage addSubview:gridScroll];

    } else if (modeIdx == 1) {
        // ==================== CREATE MY WIDGET STUDIO ====================
        CGFloat leftW = MAX(360, floor((NSWidth(b) - 64) * 0.46));
        [leftScroll setFrame:NSMakeRect(24, bodyY, leftW, bodyH - 92)];
        [rightStage setFrame:NSMakeRect(24, bodyY, NSWidth(b) - 48, bodyH)];

        NSDictionary *draft = wSub(state, @"draft");
        NSArray *msgs = wArr(draft, @"messages");

        // Left conversation + starter prompt chips inside leftScroll
        NSArray *starters = [NSArray arrayWithObjects:
            @"Show me the next soccer game for Arsenal",
            @"Track daily espresso cups with +1 and 7-day trend",
            @"Countdown to Kyoto Trip in 14 days",
            @"Show Tokyo time and daylight sky",
            @"Watch Downloads folder with Keep Both drop zone",
            nil];

        CGFloat ldocH = MAX(bodyH - 96, 220 + [msgs count] * 48);
        FlippedContainerView *chatDoc = [[[FlippedContainerView alloc] initWithFrame:NSMakeRect(0, 0, leftW - 18, ldocH)] autorelease];
        CGFloat ly = 4;

        NSTextField *hdr = [[[NSTextField alloc] initWithFrame:NSMakeRect(0, ly, leftW - 20, 20)] autorelease];
        [hdr setEditable:NO]; [hdr setBezeled:NO]; [hdr setDrawsBackground:NO];
        [hdr setFont:LMFontWeight(13, 600)];
        [hdr setTextColor:LMRawColor(pal.muted)];
        [hdr setStringValue:@"Try a prompt card or describe your own below:"];
        [chatDoc addSubview:hdr];
        ly += 26;

        for (NSString *sp in starters) {
            LMBarButton *chip = [[[LMBarButton alloc] initWithFrame:NSMakeRect(0, ly, leftW - 20, 30)] autorelease];
            [chip configure:sp label:sp selected:NO palette:pal];
            [chip setTonal:YES];
            [chip setTarget:self];
            [chip setAction:@selector(useStarterPrompt:)];
            [chatDoc addSubview:chip];
            ly += 34;
        }

        ly += 8;
        for (NSDictionary *m in msgs) {
            BOOL isUser = [wStr(m, @"role") isEqualToString:@"user"];
            NSTextField *ml = [[[NSTextField alloc] initWithFrame:NSMakeRect(0, ly, leftW - 20, 42)] autorelease];
            [ml setEditable:NO]; [ml setBezeled:NO]; [ml setDrawsBackground:NO];
            [ml setFont:LMFontWeight(12.5, isUser ? 600 : 400)];
            [ml setTextColor:LMRawColor(isUser ? pal.ink : pal.accentText)];
            NSString *prefix = isUser ? @"You: " : [NSString stringWithFormat:@"Studio (%@): ", wStr(m, @"stamp")];
            [ml setStringValue:[prefix stringByAppendingString:wStr(m, @"text")]];
            [chatDoc addSubview:ml];
            ly += 44;
        }
        [leftScroll setDocumentView:chatDoc];

        // Bottom composer on Left column (inside rightStage coordinate space)
        CGFloat compY = bodyH - 82;
        [promptField release];
        promptField = [[NSTextField alloc] initWithFrame:NSMakeRect(0, compY, leftW, 34)];
        [promptField setFont:LMFontWeight(13.5, 400)];
        if ([promptField respondsToSelector:@selector(cell)] && [[promptField cell] respondsToSelector:@selector(setPlaceholderString:)]) {
            [[promptField cell] setPlaceholderString:([msgs count] ? @"Describe a follow-up edit (e.g. show days, add reset)…" : @"Describe your widget…")];
        }
        [promptField setTarget:self];
        [promptField setAction:@selector(submitCreatePrompt:)];
        [rightStage addSubview:promptField];

        [generateBtn release];
        generateBtn = [[LMBarButton alloc] initWithFrame:NSMakeRect(0, compY + 42, 118, 32)];
        [generateBtn configure:@"Create or refine this draft" label:([msgs count] ? @"Refine Widget" : @"Create Preview") selected:NO palette:pal];
        [generateBtn setPrimary:YES];
        [generateBtn setTarget:self];
        [generateBtn setAction:@selector(submitCreatePrompt:)];
        [rightStage addSubview:generateBtn];

        LMBarButton *newBtn = [[[LMBarButton alloc] initWithFrame:NSMakeRect(126, compY + 42, 92, 32)] autorelease];
        [newBtn configure:@"Start a new draft" label:@"New Draft" selected:NO palette:pal];
        [newBtn setOutlined:YES];
        [newBtn setTarget:self];
        [newBtn setAction:@selector(submitFreshPrompt:)];
        [rightStage addSubview:newBtn];

        [undoBtn release];
        undoBtn = [[LMBarButton alloc] initWithFrame:NSMakeRect(leftW - 116, compY + 42, 54, 32)];
        [undoBtn configure:@"Undo draft change" label:@"Undo" selected:NO palette:pal];
        [undoBtn setOutlined:YES];
        [undoBtn setEnabled:wBool(draft, @"can_undo")];
        [undoBtn setTarget:self];
        [undoBtn setAction:@selector(undoDraft:)];
        [rightStage addSubview:undoBtn];

        [redoBtn release];
        redoBtn = [[LMBarButton alloc] initWithFrame:NSMakeRect(leftW - 56, compY + 42, 56, 32)];
        [redoBtn configure:@"Redo draft change" label:@"Redo" selected:NO palette:pal];
        [redoBtn setOutlined:YES];
        [redoBtn setEnabled:wBool(draft, @"can_redo")];
        [redoBtn setTarget:self];
        [redoBtn setAction:@selector(redoDraft:)];
        [rightStage addSubview:redoBtn];

        // Right Interactive Preview Stage
        CGFloat stageX = leftW + 20;
        CGFloat stageW = MAX(380, NSWidth([rightStage bounds]) - stageX);

        FlippedCardBox *stageBox = [[[FlippedCardBox alloc] initWithFrame:NSMakeRect(stageX, 0, stageW, bodyH - 8)] autorelease];
        stageBox->sidebarTone = YES;
        stageBox->radius = 14.0;

        [sizeSegments release];
        sizeSegments = [[LMSegments alloc] initWithFrame:NSMakeRect(16, 14, 210, 32)
                                                  labels:[NSArray arrayWithObjects:@"Small", @"Wide", @"Large", nil]
                                                  target:self
                                                  action:@selector(draftSizeChanged:)];
        NSString *dsz = wStr(draft, @"size");
        [sizeSegments setSelectedIndex:([dsz isEqualToString:@"small"] ? 0 : ([dsz isEqualToString:@"large"] ? 2 : 1))];
        [stageBox addSubview:sizeSegments];

        [flipDraftBtn release];
        flipDraftBtn = [[LMBarButton alloc] initWithFrame:NSMakeRect(stageW - 146, 14, 130, 32)];
        [flipDraftBtn configure:@"Flip the preview" label:(wBool(draft, @"flipped") ? @"Show Front" : @"Flip · Info & Form") selected:wBool(draft, @"flipped") palette:pal];
        [flipDraftBtn setTonal:YES];
        [flipDraftBtn setTarget:self];
        [flipDraftBtn setAction:@selector(flipDraft:)];
        [stageBox addSubview:flipDraftBtn];

        NSDictionary *val = wSub(draft, @"validation");
        BOOL vOK = wBool(val, @"valid");
        NSTextField *vBadge = [[[NSTextField alloc] initWithFrame:NSMakeRect(16, 54, stageW - 32, 18)] autorelease];
        [vBadge setEditable:NO]; [vBadge setBezeled:NO]; [vBadge setDrawsBackground:NO];
        [vBadge setFont:LMFontWeight(12, 600)];
        [vBadge setTextColor:LMRawColor(vOK ? pal.success : pal.critical)];
        [vBadge setStringValue:(vOK
            ? [NSString stringWithFormat:@"✓ 12/12 Layout & Contrast Cells Verified · %@", wStr(draft, @"stamp")]
            : @"Validation issue detected — inspect back face")];
        [stageBox addSubview:vBadge];

        CGFloat cw = MAX(168, wDouble(draft, @"width"));
        CGFloat ch = MAX(168, wDouble(draft, @"height"));
        CGFloat cx = floor((stageW - cw) * 0.5);
        CGFloat cy = MAX(80, floor((bodyH - 72 - ch) * 0.5));
        [draftCardView release];
        draftCardView = [[WidgetCardView alloc] initWithFrame:NSMakeRect(cx, cy, cw, ch)];
        [draftCardView configureWithModel:draft draft:YES peek:NO];
        [stageBox addSubview:draftCardView];

        NSString *editID = wStr(draft, @"editing_id");
        [commitDraftBtn release];
        commitDraftBtn = [[LMBarButton alloc] initWithFrame:NSMakeRect(stageW - 178, bodyH - 52, 162, 34)];
        [commitDraftBtn configure:@"Save to your desktop" label:([editID length] ? @"Update Widget" : @"Add to Desktop") selected:NO palette:pal];
        [commitDraftBtn setPrimary:YES];
        [commitDraftBtn setEnabled:vOK];
        [commitDraftBtn setTarget:self];
        [commitDraftBtn setAction:@selector(commitDraft:)];
        [stageBox addSubview:commitDraftBtn];

        [rightStage addSubview:stageBox];

    } else {
        // ==================== ON MY DESKTOP (INSTALLED) ====================
        [leftScroll setFrame:NSZeroRect];
        [rightStage setFrame:NSMakeRect(24, bodyY, NSWidth(b) - 48, bodyH)];
        CGFloat rw = NSWidth([rightStage bounds]);

        NSArray *placed = wArr(state, @"widgets");
        BOOL hasUndoBar = wBool(state, @"can_undo_remove");
        if (hasUndoBar) {
            LMBarButton *undoRem = [[[LMBarButton alloc] initWithFrame:NSMakeRect(rw - 148, 0, 148, 32)] autorelease];
            [undoRem configure:@"Restore the last removed widget" label:@"Undo Remove" selected:NO palette:pal];
            [undoRem setTonal:YES];
            [undoRem setTarget:self];
            [undoRem setAction:@selector(undoRemovePlaced:)];
            [rightStage addSubview:undoRem];
        }

        CGFloat listY = hasUndoBar ? 40 : 4;
        CGFloat listH = MAX(120, bodyH - listY);
        NSScrollView *listScroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(0, listY, rw, listH)] autorelease];
        CGFloat rowsTotalH = [placed count] * 86;
        BOOL listNeedsScroll = rowsTotalH > listH;
        [listScroll setHasVerticalScroller:listNeedsScroll];
        [listScroll setDrawsBackground:NO];

        CGFloat listClipW = MAX(320, [listScroll contentSize].width);
        CGFloat rowW = listClipW - (listNeedsScroll ? 12 : 0);
        CGFloat docH = MAX(listH, rowsTotalH + 4);
        FlippedContainerView *listDoc = [[[FlippedContainerView alloc] initWithFrame:NSMakeRect(0, 0, listClipW, docH)] autorelease];
        if (![placed count]) {
            NSTextField *empty = [[[NSTextField alloc] initWithFrame:NSMakeRect(12, 24, rowW - 24, 24)] autorelease];
            [empty setEditable:NO]; [empty setBezeled:NO]; [empty setDrawsBackground:NO];
            [empty setFont:LMFontWeight(14, 500)];
            [empty setTextColor:LMRawColor(pal.muted)];
            [empty setStringValue:@"No widgets placed on your desktop yet. Browse templates or click + Create."];
            [listDoc addSubview:empty];
        } else {
            CGFloat py = 0;
            for (NSDictionary *wm in placed) {
                FlippedCardBox *row = [[[FlippedCardBox alloc] initWithFrame:NSMakeRect(0, py, rowW, 76)] autorelease];
                row->radius = 12.0;

                NSString *wid = wStr(wm, @"widget_id");
                NSString *name = wStr(wm, @"name");
                BOOL parked = wBool(wm, @"parked");
                NSArray *others = parked ? nil : wOtherDisplays(state, wid);

                CGFloat rmW = 86, edW = 82, flW = parked ? 100 : 72;
                CGFloat rmX = rowW - 20 - rmW;
                CGFloat edX = rmX - 8 - edW;
                CGFloat flX = edX - 8 - flW;
                CGFloat leadBtnX = flX;

                if ([others count]) {
                    NSString *other = wStr([others objectAtIndex:0], @"label");
                    BOOL several = [others count] > 1;
                    LMBarButton *moveBtn = [[[LMBarButton alloc] initWithFrame:NSMakeRect(0, 22, 100, 32)] autorelease];
                    [moveBtn configure:wid label:(several ? @"Move to…" : [@"Move to " stringByAppendingString:other])
                              selected:NO palette:pal];
                    [moveBtn setToolTip:(several ? [NSString stringWithFormat:@"Move %@ to Another Display", name]
                                                 : [NSString stringWithFormat:@"Move %@ to %@", name, other])];
                    [moveBtn setTonal:YES];
                    [moveBtn setTarget:self];
                    [moveBtn setAction:@selector(movePlacedWidget:)];
                    CGFloat moveW = MIN(MAX(96, [moveBtn fittingSize].width), MAX(96, MIN(200, rowW - 500)));
                    leadBtnX = flX - 8 - moveW;
                    [moveBtn setFrame:NSMakeRect(leadBtnX, 22, moveW, 32)];
                    [row addSubview:moveBtn];
                }
                CGFloat textW = MAX(120, leadBtnX - 20 - 12);
                NSTextField *nm = [[[NSTextField alloc] initWithFrame:NSMakeRect(20, 12, textW, 22)] autorelease];
                [nm setEditable:NO]; [nm setBezeled:NO]; [nm setDrawsBackground:NO];
                [nm setFont:LMFontWeight(15, 600)];
                [nm setTextColor:LMRawColor(pal.ink)];
                [nm setStringValue:[NSString stringWithFormat:@"%@  (%@)", name, wStr(wm, @"size")]];
                [row addSubview:nm];

                NSDictionary *prov = wSub(wm, @"provenance");
                NSTextField *pr = [[[NSTextField alloc] initWithFrame:NSMakeRect(20, 38, textW, 20)] autorelease];
                [pr setEditable:NO]; [pr setBezeled:NO]; [pr setDrawsBackground:NO];
                [pr setFont:LMFontWeight(12, 400)];
                [pr setTextColor:LMRawColor(pal.muted)];
                NSString *display = wStr(wm, @"display_label");
                NSString *detail = [NSString stringWithFormat:@"%@  %@", wStr(prov, @"reads"), wStr(prov, @"network")];
                if (parked) detail = @"Parked · Display disconnected";
                else if ([display length]) detail = [NSString stringWithFormat:@"%@ · %@", display, detail];
                [pr setStringValue:detail];
                [row addSubview:pr];

                // A parked card has no visible face to flip, so its slot offers the way back.
                LMBarButton *flBtn = [[[LMBarButton alloc] initWithFrame:NSMakeRect(flX, 22, flW, 32)] autorelease];
                [flBtn configure:wid label:(parked ? @"Bring Here" : @"Flip")
                        selected:(!parked && wBool(wm, @"flipped")) palette:pal];
                // LMBarButton reads its command, here a widget id, to screen readers without a tooltip.
                [flBtn setToolTip:[NSString stringWithFormat:(parked ? @"Bring %@ Here" : @"Flip %@"), name]];
                [flBtn setTonal:YES];
                [flBtn setTarget:self];
                [flBtn setAction:(parked ? @selector(bringPlacedWidgetHere:) : @selector(flipPlacedWidget:))];
                [row addSubview:flBtn];

                LMBarButton *edBtn = [[[LMBarButton alloc] initWithFrame:NSMakeRect(edX, 22, edW, 32)] autorelease];
                [edBtn configure:wid label:@"Edit…" selected:NO palette:pal];
                [edBtn setToolTip:[NSString stringWithFormat:@"Edit %@", name]];
                [edBtn setOutlined:YES];
                [edBtn setTarget:self];
                [edBtn setAction:@selector(editPlacedWidget:)];
                [row addSubview:edBtn];

                LMBarButton *rmBtn = [[[LMBarButton alloc] initWithFrame:NSMakeRect(rmX, 22, rmW, 32)] autorelease];
                [rmBtn configure:wid label:@"Remove" selected:NO palette:pal];
                [rmBtn setToolTip:[NSString stringWithFormat:@"Remove %@", name]];
                [rmBtn setDestructive:YES];
                [rmBtn setOutlined:YES];
                [rmBtn setTarget:self];
                [rmBtn setAction:@selector(removePlacedWidget:)];
                [row addSubview:rmBtn];

                [listDoc addSubview:row];
                py += 86;
            }
        }
        [listScroll setDocumentView:listDoc];
        [rightStage addSubview:listScroll];
    }

    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    [LMRawColor(LMPaletteCurrent().windowBg) setFill];
    NSRectFill([self bounds]);
}
@end

// ============================================================================
// Application Controller & Surface Reconciler
// ============================================================================

@implementation WidgetAppController
- (id)init {
    if ((self = [super init])) {
        surfaceWindows = [NSMutableDictionary new];
        wallpaperDropWindows = [NSMutableDictionary new];
        selectedCategory = [@"all" retain];
        searchQuery = [@"" retain];
    }
    return self;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSString *accPath = getenv("LUMEN_INSTALLED")
        ? @"/usr/lib/lumenstep/opt/LumenAccessibility.bundle"
        : @"/opt/LumenAccessibility.bundle";
    if (!getenv("NO_AT_BRIDGE") && [[NSFileManager defaultManager] fileExistsAtPath:accPath]) {
        [[NSBundle bundleWithPath:accPath] load];
    }
    NSString *menuPath = getenv("LUMEN_INSTALLED")
        ? @"/usr/lib/lumenstep/opt/LumenMenus.bundle"
        : @"/opt/LumenMenus.bundle";
    if ([[NSFileManager defaultManager] fileExistsAtPath:menuPath]) {
        [[NSBundle bundleWithPath:menuPath] load];
    }

    NSString *procName = [[NSProcessInfo processInfo] processName] ?: @"LumenWidgets";
    NSMenu *widgetMenu = LMUtilityMenu(procName, @"Widget", YES);
    [[widgetMenu addItemWithTitle:@"Browse Widgets" action:@selector(menuBrowse:) keyEquivalent:@"1"] setTarget:self];
    [[widgetMenu addItemWithTitle:@"Create My Widget…" action:@selector(menuCreate:) keyEquivalent:@"n"] setTarget:self];
    [[widgetMenu addItemWithTitle:@"On My Desktop" action:@selector(menuInstalled:) keyEquivalent:@"3"] setTarget:self];
    [[widgetMenu addItemWithTitle:@"Import Widget Bundle…" action:@selector(importWidgetBundle:) keyEquivalent:@"o"] setTarget:self];
    [widgetMenu addItem:[NSMenuItem separatorItem]];
    [[widgetMenu addItemWithTitle:@"Toggle Quick Peek" action:@selector(menuTogglePeek:) keyEquivalent:@"p"] setTarget:self];

    [WidgetBrokerClient shared]->delegate = self;
    reportedOutputs = [wLiveOutputs() copy];
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"hello", @"op", reportedOutputs, @"outputs", nil]];
    socketTimer = [[NSTimer scheduledTimerWithTimeInterval:0.06
                                                    target:self
                                                  selector:@selector(tickSocket:)
                                                  userInfo:nil
                                                   repeats:YES] retain];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(appearanceChanged:)
                                                 name:LMAppearanceDidChangeNotification
                                               object:nil];
}

- (void)tickSocket:(NSTimer *)t {
    [self reportOutputs];
    [[WidgetBrokerClient shared] pollIncoming];
}

// The reply is a fresh state, which also rebuilds surfaces lost to a brief disconnect.
- (void)reportOutputs {
    NSArray *live = wLiveOutputs();
    if ([live isEqualToArray:reportedOutputs]) return;
    [reportedOutputs release];
    reportedOutputs = [live copy];
    if (![live count]) return; // Every display is asleep. Report them when they wake.
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"outputs_changed", @"op", live, @"outputs", nil]];
}

- (void)appearanceChanged:(NSNotification *)n {
    if (latestState) [self applyBrokerState:latestState];
}

- (void)quitForIdle {
    // A drag keeps the host alive; applyBrokerState: finishes the exit if nothing was dropped.
    if ([wallpaperDropWindows count]) {
        quitDeferred = YES;
        return;
    }
    [socketTimer invalidate];
    [NSApp terminate:nil];
}

- (void)menuBrowse:(id)sender { [self openStudioInMode:@"browse" widgetID:@""]; }
- (void)menuCreate:(id)sender { [self openStudioInMode:@"create" widgetID:@""]; }
- (void)menuInstalled:(id)sender { [self openStudioInMode:@"installed" widgetID:@""]; }
- (void)menuTogglePeek:(id)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"peek_toggle" forKey:@"op"]];
}

- (void)openStudioInMode:(NSString *)mode widgetID:(NSString *)wid {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"studio_open", @"op",
        mode ?: @"browse", @"mode",
        wid ?: @"", @"widget_id",
        nil]];
}

// Opens a `.lumenwidget` bundle as a zero-grant preview in Create My Widget.
- (void)importWidgetBundle:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setAllowedFileTypes:[NSArray arrayWithObject:@"lumenwidget"]];
    [panel setAllowsMultipleSelection:NO];
    [panel setCanChooseDirectories:NO];
    if ([panel runModal] != NSOKButton || ![[panel filenames] count]) return;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_import_preview", @"op",
        [[panel filenames] objectAtIndex:0], @"path",
        [NSNumber numberWithBool:YES], @"raise_studio",
        nil]];
}

// A click-through surface for drag feedback. It never takes the pointer or the keyboard.
- (id)newDragSurface:(Class)windowClass content:(NSView *)content output:(NSString *)output
               layer:(unsigned)layer namespace:(NSString *)space x:(int)x y:(int)y {
    GSDisplayServer *server = GSCurrentServer();
    if (![output length] || ![server respondsToSelector:@selector(desktopOutputs)]) return nil;
    NSRect rect = [content frame];
    NSWindow *window = [[windowClass alloc] initWithContentRect:rect styleMask:NSBorderlessWindowMask
                                                        backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setOpaque:NO];
    [window setBackgroundColor:[NSColor clearColor]];
    [window setContentView:content];
    if (![server setDesktopLayer:layer forWindow:[window windowNumber] output:output namespace:space
                         anchors:LMWAnchorTopLeft size:rect.size zone:-1 bottom:0 clickThrough:YES]) {
        [window close];
        [window release];
        return nil;
    }
    [window orderFront:nil];
    [server desktopKeyboard:0 forWindow:[window windowNumber] top:y left:x];
    return window;
}

// Closing a surface dispatches pending configures, which can come back here: forget the window first.
- (void)closeDragSurface:(NSWindow **)slot {
    NSWindow *window = *slot;
    *slot = nil;
    [window orderOut:nil];
    [window close];
    [window autorelease]; // This may run inside the window's own configure callback.
}

- (void)hideSnapGhost {
    [self closeDragSurface:&snapGhostWindow];
    [snapGhostOutput release];
    snapGhostOutput = nil;
}

// Drag ghost: created lazily on the target display, reused while the display and size match.
- (void)updateSnapGhostOutput:(NSString *)output size:(NSSize)size layer:(unsigned)layer x:(int)x y:(int)y {
    if (snapGhostWindow && (!NSEqualSizes(snapGhostSize, size) || ![snapGhostOutput isEqualToString:output])) {
        [self hideSnapGhost];
    }
    if (!snapGhostWindow) {
        WidgetSnapGhostView *view = [[[WidgetSnapGhostView alloc]
            initWithFrame:NSMakeRect(0, 0, size.width, size.height)] autorelease];
        snapGhostWindow = [self newDragSurface:[WidgetSurfaceWindow class] content:view output:output
                                         layer:layer namespace:@"lumenstep-widget-ghost" x:x y:y];
        snapGhostSize = size;
        if (snapGhostWindow) snapGhostOutput = [output copy];
        return;
    }
    [GSCurrentServer() desktopKeyboard:0 forWindow:[snapGhostWindow windowNumber] top:y left:x];
}

- (void)beginCardDrag:(WidgetCardView *)card {
    [self endCardDrag];
    draggedCard = [card retain];
    card->draggingCard = YES;
}

- (void)moveCardDragToOutput:(NSString *)output x:(int)x y:(int)y snap:(NSPoint)snap {
    WidgetLayerWindow *source = (WidgetLayerWindow *)[draggedCard window];
    NSSize size = [source frame].size;
    BOOL peek = source->layerRole == LMWLayerOverlay;
    // The ghost comes first, so the card stays above it when both share a layer.
    [self updateSnapGhostOutput:output size:size layer:source->layerRole x:(int)snap.x y:(int)snap.y];
    if (dragPreview && [dragPreview->outputName isEqualToString:output]) {
        if (dragPreview->posX != x || dragPreview->posY != y)
            [GSCurrentServer() desktopKeyboard:0 forWindow:[dragPreview windowNumber] top:y left:x];
    } else {
        WidgetCardView *copy = [[[WidgetCardView alloc]
            initWithFrame:NSMakeRect(0, 0, size.width, size.height)] autorelease];
        copy->draggingCard = YES;
        [copy configureWithModel:draggedCard->widgetModel draft:NO peek:draggedCard->isQuickPeek];
        WidgetDragPreviewWindow *next = [self newDragSurface:[WidgetDragPreviewWindow class] content:copy output:output
                                                       layer:peek ? LMWLayerOverlay : LMWLayerTop
                                                   namespace:@"lumenstep-widget-drag" x:x y:y];
        if (!next) return;
        next->outputName = [output copy];
        [self closeDragSurface:(NSWindow **)&retiringDragPreview];
        retiringDragPreview = dragPreview;
        dragPreview = next;
    }
    dragPreview->posX = x;
    dragPreview->posY = y;
}

- (void)dragPreviewPainted:(WidgetDragPreviewWindow *)preview {
    if (!preview || preview != dragPreview) return;
    [self closeDragSurface:(NSWindow **)&retiringDragPreview];
    if (draggedCard && !draggedCard->cardLifted) [draggedCard setCardLifted:YES];
}

- (void)endCardDrag {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(endCardDrag) object:nil];
    if (!draggedCard) return;
    // Paint the card before its preview goes.
    WidgetCardView *card = [draggedCard autorelease];
    draggedCard = nil;
    card->draggingCard = NO;
    [card setCardLifted:NO];
    [card display];
    [self hideSnapGhost];
    [self closeDragSurface:(NSWindow **)&dragPreview];
    [self closeDragSurface:(NSWindow **)&retiringDragPreview];
}

// Where the studio adds widgets: the display picked there while it is connected, or the one in use.
- (NSString *)placementOutput {
    return wDisplayNamed(latestState, chosenPlacement) ? chosenPlacement : wStr(latestState, @"placement_output");
}

- (NSWindow *)newWallpaperDropWindowOnOutput:(NSString *)output {
    GSDisplayServer *server = GSCurrentServer();
    NSRect rect = NSMakeRect(0, 0, 360, 64);
    NSWindow *zone = [[WidgetSurfaceWindow alloc] initWithContentRect:rect styleMask:NSBorderlessWindowMask
                                                   backing:NSBackingStoreBuffered defer:NO];
    [zone setReleasedWhenClosed:NO];
    [zone setOpaque:NO];
    [zone setBackgroundColor:[NSColor clearColor]];
    WallpaperDropZoneView *view = [[[WallpaperDropZoneView alloc] initWithFrame:rect] autorelease];
    view->controller = self;
    view->outputName = [output copy];
    [view registerForDraggedTypes:[NSArray arrayWithObjects:NSFilenamesPboardType, NSStringPboardType, nil]];
    [zone setContentView:view];
    if (![server setDesktopLayer:LMWLayerTop
                       forWindow:[zone windowNumber]
                          output:output
                       namespace:@"lumenstep-widget-drop"
                         anchors:1 /* TOP centered */
                            size:rect.size
                            zone:-1
                          bottom:0
                    clickThrough:NO]) {
        [zone close];
        [zone release];
        return nil;
    }
    [zone orderFront:nil];
    [server desktopKeyboard:0 forWindow:[zone windowNumber] top:(LMSizePanel + 14) left:0];
    return zone;
}

// One target per display while a drag is in flight, so a drop pins where the pointer is.
- (void)updateWallpaperDrop:(NSDictionary *)state {
    BOOL active = wBool(state, @"wallpaper_drop_active") && !wBool(state, @"locked");
    NSArray *outputs = active ? wLiveOutputs() : [NSArray array];
    for (NSString *output in [wallpaperDropWindows allKeys]) {
        NSWindow *zone = [wallpaperDropWindows objectForKey:output];
        if ([outputs containsObject:output] && [zone isVisible]) continue;
        [zone orderOut:nil];
        [zone close];
        [[zone retain] autorelease];
        [wallpaperDropWindows removeObjectForKey:output];
    }
    for (NSString *output in outputs) {
        NSWindow *zone = [wallpaperDropWindows objectForKey:output];
        if (!zone) {
            zone = [[self newWallpaperDropWindowOnOutput:output] autorelease];
            if (!zone) continue;
            [wallpaperDropWindows setObject:zone forKey:output];
        }
        WallpaperDropZoneView *view = (WallpaperDropZoneView *)[zone contentView];
        [view->dragPaths autorelease];
        view->dragPaths = [wArr(state, @"wallpaper_drop_paths") copy];
        [view setNeedsDisplay:YES];
    }
}

- (void)commitWallpaperDrop:(NSArray *)paths forOutput:(NSString *)output {
    NSString *first = [paths objectAtIndex:0];
    if ([[[first pathExtension] lowercaseString] isEqualToString:@"lumenwidget"]) {
        [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"widget_import_preview", @"op",
            first, @"path",
            [NSNumber numberWithBool:YES], @"raise_studio",
            nil]];
    } else {
        [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"drop_bind", @"op",
            paths, @"paths",
            [NSNumber numberWithBool:YES], @"place",
            output ?: @"", @"output",
            nil]];
    }
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"wallpaper_drop_wake", @"op",
        [NSNumber numberWithBool:NO], @"active",
        nil]];
}

- (void)closePeekAction:(id)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"peek_close" forKey:@"op"]];
}

- (void)peekBrowseAction:(id)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"peek_close" forKey:@"op"]];
    [self openStudioInMode:@"browse" widgetID:@""];
}

- (void)peekCreateAction:(id)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"peek_close" forKey:@"op"]];
    [self openStudioInMode:@"create" widgetID:@""];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app {
    (void)app;
    return NO;
}

- (BOOL)windowShouldClose:(id)sender {
    if (sender == studioWindow) {
        [studioWindow orderOut:nil];
        [chosenPlacement release];
        chosenPlacement = nil;
        [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"studio_close" forKey:@"op"]];
        return NO;
    }
    return YES;
}

- (void)windowWillClose:(NSNotification *)note {
    (void)note;
}

- (void)ensurePeekBarVisible:(BOOL)show {
    if (!show) {
        if (peekBarWindow) {
            [peekBarWindow close];
            [peekBarWindow release];
            peekBarWindow = nil;
        }
        return;
    }
    if (peekBarWindow) return;
    GSDisplayServer *server = GSCurrentServer();
    if (![server respondsToSelector:@selector(desktopOutputs)]) return;
    NSArray *outputs = [server desktopOutputs];
    if (!outputs || ![outputs count]) return;

    NSRect r = NSMakeRect(0, 0, 444, 42);
    NSWindow *bar = [[WidgetSurfaceWindow alloc] initWithContentRect:r styleMask:NSBorderlessWindowMask backing:NSBackingStoreBuffered defer:NO];
    [bar setReleasedWhenClosed:NO];
    [bar setOpaque:NO];
    [bar setBackgroundColor:[NSColor clearColor]];

    QuickPeekBarView *bv = [[[QuickPeekBarView alloc] initWithFrame:r] autorelease];
    LMPalette pal = LMPaletteCurrent();

    LMBarButton *browseBtn = [[[LMBarButton alloc] initWithFrame:NSMakeRect(150, 5, 118, 32)] autorelease];
    [browseBtn configure:@"Browse Widgets" label:@"Browse Widgets" selected:NO palette:pal];
    [browseBtn setOutlined:YES];
    [browseBtn setTarget:self];
    [browseBtn setAction:@selector(peekBrowseAction:)];
    [bv addSubview:browseBtn];

    LMBarButton *createBtn = [[[CreateWidgetButton alloc] initWithFrame:NSMakeRect(274, 5, 92, 32)] autorelease];
    [createBtn configure:@"Create My Widget" label:@"+ Create" selected:NO palette:pal];
    [createBtn setPrimary:YES];
    [createBtn setTarget:self];
    [createBtn setAction:@selector(peekCreateAction:)];
    [bv addSubview:createBtn];

    LMBarButton *doneBtn = [[[LMBarButton alloc] initWithFrame:NSMakeRect(372, 5, 64, 32)] autorelease];
    [doneBtn configure:@"Close Quick Peek" label:@"Done" selected:NO palette:pal];
    [doneBtn setOutlined:YES];
    [doneBtn setTarget:self];
    [doneBtn setAction:@selector(closePeekAction:)];
    [bv addSubview:doneBtn];

    [bar setContentView:bv];
    if ([server setDesktopLayer:LMWLayerOverlay
                      forWindow:[bar windowNumber]
                         output:[outputs objectAtIndex:0]
                      namespace:@"lumenstep-widget-peek"
                        anchors:1 /* TOP centered */
                           size:r.size
                           zone:-1
                         bottom:0
                   clickThrough:NO]) {
        [bar orderFront:nil];
        [server desktopKeyboard:2 forWindow:[bar windowNumber] top:(LMSizePanel + 10) left:0];
        peekBarWindow = bar;
    } else {
        [bar close];
        [bar release];
    }
}

- (void)openCardMenuAt:(NSPoint)point output:(NSString *)output {
    for (WidgetLayerWindow *window in [surfaceWindows allValues]) {
        NSRect card = NSMakeRect(window->posX, window->posY, NSWidth([window frame]), NSHeight([window frame]));
        if ([window->outputName isEqualToString:output] && NSPointInRect(point, card)) {
            [(WidgetCardView *)[window contentView]
                openContextMenuAt:NSMakePoint(point.x - window->posX, point.y - window->posY) fromKeyboard:NO];
            return;
        }
    }
}

- (void)closeCardWindow:(WidgetLayerWindow *)window {
    // Closing the surface that holds the pointer ends its drag: no release will follow.
    if (draggedCard && [window contentView] == draggedCard && draggedCard->draggingCard) [self endCardDrag];
    [[window retain] autorelease];
    [surfaceWindows removeObjectForKey:window->widgetID];
    [window updatePositionX:window->posX y:window->posY keyboard:NO];
    [window close];
}

- (void)applyBrokerState:(NSDictionary *)state {
    [latestState autorelease];
    latestState = [state retain];

    BOOL peek = wBool(state, @"quick_peek");
    unsigned desiredLayer = peek ? LMWLayerOverlay : LMWLayerBottom;
    BOOL layerChanged = (peek != currentPeekMode);
    currentPeekMode = peek;

    [self ensurePeekBarVisible:peek];

    NSArray *widgets = wArr(state, @"widgets");
    NSMutableSet *keepIDs = [NSMutableSet set];
    NSUInteger placedCount = 0;

    for (NSDictionary *wm in widgets) {
        if (wBool(wm, @"parked")) continue; // Its display is away; the bay waits in the broker.
        placedCount++;
        if (!wBool(wm, @"visible")) continue;
        // When occluded and NOT in Quick Peek, freeze painting/updates completely!
        NSString *wid = wStr(wm, @"widget_id");
        if (![wid length]) continue;
        [keepIDs addObject:wid];

        WidgetLayerWindow *existing = [surfaceWindows objectForKey:wid];
        CGFloat w = MAX(120, wDouble(wm, @"width"));
        CGFloat h = MAX(80, wDouble(wm, @"height"));
        int nx = (int)wInt(wm, @"x");
        int ny = (int)wInt(wm, @"y");

        BOOL sizeMismatch = existing && (fabs(NSWidth([existing frame]) - w) > 1.0 || fabs(NSHeight([existing frame]) - h) > 1.0);
        NSString *output = wStr(wm, @"output");
        BOOL displayChanged = existing && (existing->surfaceClosed ||
            ([output length] && ![output isEqualToString:existing->outputName]));
        if (existing && (layerChanged || sizeMismatch || displayChanged || existing->layerRole != desiredLayer)) {
            [self closeCardWindow:existing];
            existing = nil;
        }

        if (!existing) {
            WidgetLayerWindow *created = [[[WidgetLayerWindow alloc] initForWidget:wm layer:desiredLayer peek:peek] autorelease];
            if (created) {
                [surfaceWindows setObject:created forKey:wid];
                if (peek) [created makeFirstResponder:[created contentView]];
            }
        } else {
            if (!wBool(wm, @"occluded") || peek) {
                if (existing->posX != nx || existing->posY != ny || existing->keyboardEnabled != peek) {
                    [existing updatePositionX:nx y:ny keyboard:peek];
                }
                WidgetCardView *cv = (WidgetCardView *)[existing contentView];
                [cv configureWithModel:wm draft:NO peek:peek];
            }
        }
    }

    NSArray *allCurrent = [[[surfaceWindows allKeys] copy] autorelease];
    for (NSString *k in allCurrent) {
        if (![keepIDs containsObject:k]) {
            [self closeCardWindow:[surfaceWindows objectForKey:k]];
        }
    }
    // A card dropped on another display has its surface there now. Give that one a moment to paint.
    if (draggedCard && !draggedCard->draggingCard) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(endCardDrag) object:nil];
        [self performSelector:@selector(endCardDrag) withObject:nil afterDelay:0.05];
    }

    // Reconcile Widget Studio window
    BOOL wantStudio = wBool(state, @"studio_open");
    if (wantStudio) {
        if (!studioWindow) {
            NSRect sr = NSMakeRect(140, 90, LMSizeWidgetStudioWidth, LMSizeWidgetStudioHeight);
            studioWindow = [[LMWindow alloc] initWithContentRect:sr
                                                       styleMask:(NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask)
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
            [studioWindow setReleasedWhenClosed:NO];
            [studioWindow setMinSize:NSMakeSize(760, 520)];
            [studioWindow setTitle:@"Widgets"];
            [studioWindow setDelegate:self];
            StudioRootView *root = [[[StudioRootView alloc] initWithFrame:NSMakeRect(0, 0, sr.size.width, sr.size.height) controller:self] autorelease];
            [root setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
            [studioWindow setContentView:root];
            Class hdr = LMHeaderClass();
            if (hdr) [hdr attachTo:root title:@"Widgets"];
            [root rebuildWithState:state];
            [studioWindow makeKeyAndOrderFront:nil];
        } else {
            StudioRootView *root = (StudioRootView *)[studioWindow contentView];
            [root rebuildWithState:state];
            if (![studioWindow isVisible] || wBool(state, @"raise_studio")) {
                [studioWindow makeKeyAndOrderFront:nil];
            }
        }
    } else if (studioWindow && [studioWindow isVisible]) {
        [studioWindow orderOut:nil];
    }

    [self updateWallpaperDrop:state];
    if (quitDeferred && ![wallpaperDropWindows count]) {
        quitDeferred = NO;
        if (!placedCount && !wantStudio && !peek) [self quitForIdle];
    }
}
@end

int main(int argc, const char *argv[]) {
    signal(SIGPIPE, SIG_IGN);
    setenv("LUMEN_LAYER_CLIENT", "1", 1);
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    WidgetAppController *ctrl = [[WidgetAppController new] autorelease];
    [NSApp setDelegate:ctrl];
    [NSApp run];
    [pool drain];
    return 0;
}
