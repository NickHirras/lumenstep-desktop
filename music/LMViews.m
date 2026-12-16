// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMViews.h"
#import <GNUstepGUI/GSTheme.h>
#include <math.h>
#include <stdlib.h>

static const CGFloat kSidebarW = 224.0;
static const CGFloat kHeaderH = 60.0;
static const CGFloat kTransportH = 78.0;
static const CGFloat kInspectorW = 276.0;

static const int kInk = 0x1e2636;
static const int kMuted = 0x636e82;
static const int kBlue = 0x2266e3;
static const int kBlueDark = 0x1850ba;
static const int kBlueSoft = 0xe3edff;
static const int kRowInk = 0x475569; // Secondary text on a highlighted row
static const int kSidebarBg = 0xf2f5fb;
static const int kCanvasBg = 0xf6f8fc;
static const int kWhite = 0xffffff;
static const int kHair = 0xe2e7f0;
static const int kGreen = 0x1a8255;
static const int kGreenSoft = 0xe3f6ed;
static const int kAmber = 0xb45309;
static const int kAmberSoft = 0xfef3c7;
static const int kRed = 0xc93549;

// Accent-tinted highlight over the table card. Returns a resolved color.
static unsigned int rowHighlight(BOOL current) {
    LMPalette p = LMPaletteCurrent();
    double amount = p.dark ? (current ? 0.26 : 0.16) : (current ? 0.10 : 0.06);
    return LMMixHex(p.controlBg, p.accentFill, amount);
}

static void strokePath(NSBezierPath *p, int hex, CGFloat width) {
    [p setLineWidth:width];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [LMColor(hex) setStroke];
    [p stroke];
}

static void drawOutlineRect(NSRect r, int fillHex, int strokeHex, CGFloat radius) {
    if (fillHex >= 0) LMFill(r, fillHex, radius);
    if (strokeHex >= 0) {
        NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5)
                                                          xRadius:radius yRadius:radius];
        strokePath(p, strokeHex, 1.0);
    }
}

// Procedural harmonious album artwork (crisp vector cover art keyed to album name)
static void drawAlbumArtwork(NSRect r, NSString *albumKey, CGFloat radius) {
    static const int palettes[6][3] = {
        { 0x1e3a8a, 0x3b82f6, 0x93c5fd }, // Deep Nordic Blue
        { 0x0f766e, 0x14b8a6, 0x99f6e4 }, // Coastal Teal
        { 0x4338ca, 0x6366f1, 0xc7d2fe }, // Dusk Indigo
        { 0x9a3412, 0xea580c, 0xfed7aa }, // Warm Amber
        { 0x166534, 0x22c55e, 0xbbf7d0 }, // Forest Cedar
        { 0x701a75, 0xc026d3, 0xf5d0fe }  // Twilight Plum
    };
    NSUInteger hash = 5381;
    NSString *key = albumKey ?: @"Lumen";
    for (NSUInteger i = 0; i < [key length]; i++) {
        hash = ((hash << 5) + hash) + [key characterAtIndex:i];
    }
    const int *pal = palettes[hash % 6];

    [NSGraphicsContext saveGraphicsState];
    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius];
    [clip addClip];

    // Base fill
    [LMColor(pal[0]) setFill];
    NSRectFill(r);

    // Layered soft geometric wave / disc bands
    CGFloat w = NSWidth(r), h = NSHeight(r);
    CGFloat x = NSMinX(r), y = NSMinY(r);

    [[LMColor(pal[1]) colorWithAlphaComponent:0.72] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x - w * 0.2, y + h * 0.25, w * 1.15, h * 0.95)] fill];

    [[LMColor(pal[2]) colorWithAlphaComponent:0.42] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x + w * 0.22, y - h * 0.25, w * 0.95, h * 0.85)] fill];

    // Vinyl / acoustic groove rings
    CGFloat cx = x + w * 0.5, cy = y + h * 0.5;
    CGFloat rad = MIN(w, h) * 0.28;
    NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - rad, cy - rad, rad * 2, rad * 2)];
    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.35] setStroke];
    [ring setLineWidth:MAX(1.2, w * 0.025)];
    [ring stroke];

    CGFloat inner = MAX(2.5, rad * 0.28);
    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.85] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - inner, cy - inner, inner * 2, inner * 2)] fill];

    [NSGraphicsContext restoreGraphicsState];
}

// ============================================================================
// Crisp Vector Glyphs
// ============================================================================

typedef enum {
    MGNote = 0,
    MGAlbums,
    MGArtist,
    MGQueue,
    MGPlaylist,
    MGPlay,
    MGPause,
    MGPrev,
    MGNext,
    MGShuffle,
    MGRepeat,
    MGVolume,
    MGMute,
    MGFolder,
    MGPlus,
    MGInfo,
    MGHeart,
    MGSort,
    MGExport
} MusicGlyph;

// LMFill maps surfaces, so dark ink hexes stay dark there. Icon parts need the
// foreground mapping used by the strokes and triangles.
static void fillInk(NSRect r, int hex, CGFloat radius) {
    [LMColor(hex) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
}

static void drawGlyph(MusicGlyph g, NSRect r, int hex) {
    CGFloat cx = NSMidX(r), cy = NSMidY(r);
    CGFloat s = MIN(NSWidth(r), NSHeight(r));
    NSBezierPath *p = [NSBezierPath bezierPath];

    switch (g) {
        case MGPlay: {
            [p moveToPoint:NSMakePoint(cx - s * 0.26, cy - s * 0.34)];
            [p lineToPoint:NSMakePoint(cx + s * 0.36, cy)];
            [p lineToPoint:NSMakePoint(cx - s * 0.26, cy + s * 0.34)];
            [p closePath];
            [LMColor(hex) setFill];
            [p fill];
            return;
        }
        case MGPause: {
            CGFloat bw = s * 0.22, bh = s * 0.64, gap = s * 0.16;
            fillInk(NSMakeRect(cx - gap * 0.5 - bw, cy - bh * 0.5, bw, bh), hex, 1.5);
            fillInk(NSMakeRect(cx + gap * 0.5, cy - bh * 0.5, bw, bh), hex, 1.5);
            return;
        }
        case MGPrev: {
            fillInk(NSMakeRect(cx - s * 0.34, cy - s * 0.30, s * 0.12, s * 0.60), hex, 1.0);
            [p moveToPoint:NSMakePoint(cx + s * 0.32, cy - s * 0.30)];
            [p lineToPoint:NSMakePoint(cx - s * 0.16, cy)];
            [p lineToPoint:NSMakePoint(cx + s * 0.32, cy + s * 0.30)];
            [p closePath];
            [LMColor(hex) setFill];
            [p fill];
            return;
        }
        case MGNext: {
            fillInk(NSMakeRect(cx + s * 0.22, cy - s * 0.30, s * 0.12, s * 0.60), hex, 1.0);
            [p moveToPoint:NSMakePoint(cx - s * 0.32, cy - s * 0.30)];
            [p lineToPoint:NSMakePoint(cx + s * 0.16, cy)];
            [p lineToPoint:NSMakePoint(cx - s * 0.32, cy + s * 0.30)];
            [p closePath];
            [LMColor(hex) setFill];
            [p fill];
            return;
        }
        case MGNote: {
            [p moveToPoint:NSMakePoint(cx - 2, cy + 4)];
            [p lineToPoint:NSMakePoint(cx - 2, cy - 5)];
            [p lineToPoint:NSMakePoint(cx + 5, cy - 6.5)];
            [p lineToPoint:NSMakePoint(cx + 5, cy + 2.5)];
            strokePath(p, hex, 1.6);
            [LMColor(hex) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 6, cy + 2, 4.5, 3.6)] fill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx + 1, cy + 0.5, 4.5, 3.6)] fill];
            return;
        }
        case MGAlbums: {
            NSBezierPath *o = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 6, cy - 6, 12, 12)];
            strokePath(o, hex, 1.5);
            [LMColor(hex) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 2, cy - 2, 4, 4)] fill];
            return;
        }
        case MGArtist: {
            NSBezierPath *head = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 3, cy - 6, 6, 6)];
            strokePath(head, hex, 1.5);
            [p moveToPoint:NSMakePoint(cx - 6, cy + 6)];
            [p curveToPoint:NSMakePoint(cx + 6, cy + 6)
              controlPoint1:NSMakePoint(cx - 4, cy + 1)
              controlPoint2:NSMakePoint(cx + 4, cy + 1)];
            strokePath(p, hex, 1.5);
            return;
        }
        case MGQueue:
        case MGPlaylist: {
            for (int i = -1; i <= 1; i++) {
                LMLine(cx - 6, cy + i * 4.0, cx + 6, cy + i * 4.0, hex, 1.6);
            }
            return;
        }
        case MGShuffle: {
            [p moveToPoint:NSMakePoint(cx - 6, cy - 4)];
            [p lineToPoint:NSMakePoint(cx - 2, cy - 4)];
            [p lineToPoint:NSMakePoint(cx + 2, cy + 4)];
            [p lineToPoint:NSMakePoint(cx + 6, cy + 4)];
            [p moveToPoint:NSMakePoint(cx - 6, cy + 4)];
            [p lineToPoint:NSMakePoint(cx - 2, cy + 4)];
            [p lineToPoint:NSMakePoint(cx + 2, cy - 4)];
            [p lineToPoint:NSMakePoint(cx + 6, cy - 4)];
            strokePath(p, hex, 1.5);
            return;
        }
        case MGRepeat: {
            NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 6, cy - 4.5, 12, 9)
                                                                xRadius:3 yRadius:3];
            strokePath(box, hex, 1.5);
            LMLine(cx + 3, cy - 7, cx + 6, cy - 4.5, hex, 1.5);
            return;
        }
        case MGVolume:
        case MGMute: {
            [p moveToPoint:NSMakePoint(cx - 6, cy - 2.5)];
            [p lineToPoint:NSMakePoint(cx - 2.5, cy - 2.5)];
            [p lineToPoint:NSMakePoint(cx + 1, cy - 5.5)];
            [p lineToPoint:NSMakePoint(cx + 1, cy + 5.5)];
            [p lineToPoint:NSMakePoint(cx - 2.5, cy + 2.5)];
            [p lineToPoint:NSMakePoint(cx - 6, cy + 2.5)];
            [p closePath];
            [LMColor(hex) setFill];
            [p fill];
            if (g == MGVolume) {
                NSBezierPath *arc = [NSBezierPath bezierPath];
                [arc moveToPoint:NSMakePoint(cx + 3.5, cy - 3.5)];
                [arc curveToPoint:NSMakePoint(cx + 3.5, cy + 3.5)
                    controlPoint1:NSMakePoint(cx + 6.5, cy - 1.5)
                    controlPoint2:NSMakePoint(cx + 6.5, cy + 1.5)];
                strokePath(arc, hex, 1.5);
            } else {
                LMLine(cx + 3, cy - 3, cx + 7, cy + 3, hex, 1.6);
                LMLine(cx + 7, cy - 3, cx + 3, cy + 3, hex, 1.6);
            }
            return;
        }
        case MGFolder: {
            NSBezierPath *f = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 6.5, cy - 4, 13, 9)
                                                              xRadius:2 yRadius:2];
            strokePath(f, hex, 1.4);
            LMLine(cx - 6, cy - 5.5, cx - 1, cy - 5.5, hex, 1.6);
            return;
        }
        case MGPlus: {
            LMLine(cx - 5, cy, cx + 5, cy, hex, 1.8);
            LMLine(cx, cy - 5, cx, cy + 5, hex, 1.8);
            return;
        }
        case MGInfo: {
            NSBezierPath *c = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 6, cy - 6, 12, 12)];
            strokePath(c, hex, 1.5);
            LMLine(cx, cy - 1, cx, cy + 3.5, hex, 1.6);
            fillInk(NSMakeRect(cx - 1, cy - 4, 2, 2), hex, 1.0);
            return;
        }
        case MGHeart: {
            [p moveToPoint:NSMakePoint(cx, cy + 5)];
            [p curveToPoint:NSMakePoint(cx - 5.5, cy - 1.5)
              controlPoint1:NSMakePoint(cx - 5, cy + 2)
              controlPoint2:NSMakePoint(cx - 6.5, cy - 0.5)];
            [p curveToPoint:NSMakePoint(cx, cy - 2.5)
              controlPoint1:NSMakePoint(cx - 4.5, cy - 5)
              controlPoint2:NSMakePoint(cx - 1, cy - 5)];
            [p curveToPoint:NSMakePoint(cx + 5.5, cy - 1.5)
              controlPoint1:NSMakePoint(cx + 1, cy - 5)
              controlPoint2:NSMakePoint(cx + 4.5, cy - 5)];
            [p curveToPoint:NSMakePoint(cx, cy + 5)
              controlPoint1:NSMakePoint(cx + 6.5, cy - 0.5)
              controlPoint2:NSMakePoint(cx + 5, cy + 2)];
            strokePath(p, hex, 1.4);
            return;
        }
        case MGSort: {
            LMLine(cx - 5, cy - 3.5, cx + 5, cy - 3.5, hex, 1.5);
            LMLine(cx - 5, cy, cx + 2.5, cy, hex, 1.5);
            LMLine(cx - 5, cy + 3.5, cx, cy + 3.5, hex, 1.5);
            return;
        }
        case MGExport: {
            LMLine(cx, cy + 3, cx, cy - 5.5, hex, 1.6);
            LMLine(cx - 3.5, cy - 2.5, cx, cy - 5.5, hex, 1.6);
            LMLine(cx + 3.5, cy - 2.5, cx, cy - 5.5, hex, 1.6);
            LMLine(cx - 5.5, cy + 5, cx + 5.5, cy + 5, hex, 1.6);
            return;
        }
    }
}

// ============================================================================
// Reusable Pill Button
// ============================================================================

@interface LMPillButton : NSView {
    NSString *label;
    MusicGlyph glyph;
    BOOL hasGlyph;
    BOOL primary;
    BOOL circular;
    BOOL toggled;
    BOOL pressed;
    id target;
    SEL action;
}
- (id)initWithFrame:(NSRect)f label:(NSString *)lbl glyph:(MusicGlyph)g hasGlyph:(BOOL)hg
            primary:(BOOL)prim target:(id)t action:(SEL)a;
- (void)setCircular:(BOOL)c;
- (void)setToggled:(BOOL)t;
- (void)setGlyph:(MusicGlyph)g;
- (void)setLabel:(NSString *)lbl;
@end

@implementation LMPillButton
- (id)initWithFrame:(NSRect)f label:(NSString *)lbl glyph:(MusicGlyph)g hasGlyph:(BOOL)hg
            primary:(BOOL)prim target:(id)t action:(SEL)a {
    self = [super initWithFrame:f];
    if (!self) return nil;
    label = [lbl copy];
    glyph = g;
    hasGlyph = hg;
    primary = prim;
    target = t;
    action = a;
    return self;
}
- (void)dealloc { [label release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)setCircular:(BOOL)c { circular = c; [self setNeedsDisplay:YES]; }
- (void)setToggled:(BOOL)t { toggled = t; [self setNeedsDisplay:YES]; }
- (void)setGlyph:(MusicGlyph)g { glyph = g; hasGlyph = YES; [self setNeedsDisplay:YES]; }
- (void)setLabel:(NSString *)lbl { [label release]; label = [lbl copy]; [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat radius = circular ? NSHeight(b) * 0.5 : 8.0;
    int bg = kWhite, border = kHair, fg = kInk;
    if (primary) {
        bg = pressed ? kBlueDark : kBlue;
        border = -1;
        fg = kWhite;
    } else if (toggled) {
        bg = kBlueSoft;
        border = 0xbfd4fc;
        fg = kBlue;
    } else if (pressed) {
        bg = 0xe9eef8;
        border = 0xc5d0e6;
    }
    drawOutlineRect(b, bg, border, radius);

    if (hasGlyph && ![label length]) {
        drawGlyph(glyph, NSInsetRect(b, 6, 6), fg);
    } else if (hasGlyph) {
        drawGlyph(glyph, NSMakeRect(10, (NSHeight(b) - 16) * 0.5, 16, 16), fg);
        LMLabel(label, 30, (NSHeight(b) - 17) * 0.5, NSWidth(b) - 38, 12.5, YES, fg);
    } else if ([label length]) {
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(12.5, YES), NSFontAttributeName, LMColor(fg), NSForegroundColorAttributeName, nil];
        NSSize sz = [label sizeWithAttributes:attrs];
        LMLabel(label, MAX(8, (NSWidth(b) - sz.width) * 0.5), (NSHeight(b) - 17) * 0.5,
                NSWidth(b) - 16, 12.5, YES, fg);
    }
}

- (void)mouseDown:(NSEvent *)e { pressed = YES; [self setNeedsDisplay:YES]; }
- (void)mouseUp:(NSEvent *)e {
    BOOL was = pressed;
    pressed = NO;
    [self setNeedsDisplay:YES];
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    if (was && NSPointInRect(p, [self bounds]) && target && action) {
        [target performSelector:action withObject:self];
    }
}
@end

// ============================================================================
// Surface View (Header hit-test aware for LumenHeader drag/maximize)
// ============================================================================

@interface LMSurfaceView : NSView {
    LMMusicController *controller;
}
- (id)initWithFrame:(NSRect)f controller:(LMMusicController *)ctrl;
@end

@implementation LMSurfaceView
- (id)initWithFrame:(NSRect)f controller:(LMMusicController *)ctrl {
    self = [super initWithFrame:f];
    if (!self) return nil;
    controller = ctrl;
    return self;
}
- (BOOL)isFlipped { return YES; }

- (BOOL)ownsHeaderPoint:(NSPoint)point {
    // Allow header subviews (search field, buttons) on the right side to receive clicks
    for (NSView *sub in [self subviews]) {
        if ([sub isHidden]) continue;
        if ([NSStringFromClass([sub class]) isEqualToString:@"LumenHeader"]) continue;
        if (NSPointInRect(point, [sub frame]) && NSMinY([sub frame]) < kHeaderH) {
            return YES;
        }
    }
    return NO;
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    LMFill(b, kCanvasBg, 0);
    // Top unified header bar strip
    LMFill(NSMakeRect(0, 0, NSWidth(b), kHeaderH), kWhite, 0);
    // Sidebar background behind header-left seamlessly
    LMFill(NSMakeRect(0, 0, kSidebarW, NSHeight(b) - kTransportH), kSidebarBg, 0);
    // Hairlines
    LMLine(kSidebarW, 0, kSidebarW, NSHeight(b) - kTransportH, kHair, 1.0);
    LMLine(kSidebarW, kHeaderH, NSWidth(b), kHeaderH, kHair, 1.0);

    // Standalone app title fallback when LumenHeader is not active
    if (!LMHeaderClass()) {
        drawGlyph(MGNote, NSMakeRect(16, 20, 18, 18), kBlue);
        LMLabel(@"Music", 40, 20, 140, 14, YES, kInk);
    }

    // Subtle status toast in header center-left when present
    NSString *toast = [controller statusToast];
    if ([toast length]) {
        CGFloat tx = kSidebarW + 18;
        CGFloat tw = MIN(310, NSWidth(b) - kSidebarW - 430);
        if (tw > 120) {
            drawOutlineRect(NSMakeRect(tx, 16, tw, 28), kBlueSoft, 0xc7dbff, 14);
            LMLabel(toast, tx + 12, 22, tw - 24, 11.5, YES, kBlue);
        }
    }
}
@end

// ============================================================================
// Sidebar View
// ============================================================================

// The engine keeps the raw driver name for logs.
static NSString *friendlyOutputName(NSString *driver) {
    if (![driver length]) return @"Ready";
    if ([driver rangeOfString:@"null" options:NSCaseInsensitiveSearch].location != NSNotFound) return @"System Output";
    return driver;
}

@interface LMSidebarView : NSView {
    LMMusicController *controller;
}
- (id)initWithFrame:(NSRect)f controller:(LMMusicController *)ctrl;
@end

@implementation LMSidebarView
- (id)initWithFrame:(NSRect)f controller:(LMMusicController *)ctrl {
    self = [super initWithFrame:f];
    if (!self) return nil;
    controller = ctrl;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (CGFloat)libraryTopY { return 72.0; }
- (CGFloat)playlistsHeaderY { return [self libraryTopY] + 4 * 34.0 + 22.0; }

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);

    CGFloat y = [self libraryTopY];
    LMLabel(@"LIBRARY", 18, y - 18, 160, 10.5, YES, kMuted);

    NSArray *libTitles = [NSArray arrayWithObjects:@"All Songs", @"Albums", @"Artists", @"Up Next", nil];
    MusicGlyph libGlyphs[4] = { MGNote, MGAlbums, MGArtist, MGQueue };
    LMViewSection secs[4] = { LMViewAllSongs, LMViewAlbums, LMViewArtists, LMViewQueue };
    NSUInteger counts[4] = {
        [[[controller library] allTracks] count],
        [[[controller library] albumGroupsFromTracks:nil] count],
        [[[controller library] artistGroupsFromTracks:nil] count],
        [[controller playbackQueue] count]
    };

    for (int i = 0; i < 4; i++) {
        BOOL active = ([controller activeSection] == secs[i]);
        NSRect row = NSMakeRect(10, y + i * 34.0, w - 20, 30);
        if (active) {
            LMFill(row, kBlueSoft, 8.0);
        }
        int fg = active ? kBlue : kInk;
        drawGlyph(libGlyphs[i], NSMakeRect(20, NSMinY(row) + 7, 16, 16), active ? kBlue : kMuted);
        LMLabel([libTitles objectAtIndex:i], 44, NSMinY(row) + 7, w - 92, 13, active, fg);
        NSString *cnt = [NSString stringWithFormat:@"%lu", (unsigned long)counts[i]];
        LMLabel(cnt, w - 42, NSMinY(row) + 8, 26, 11.5, YES, active ? kBlue : kMuted);
    }

    // Playlists section
    CGFloat py = [self playlistsHeaderY];
    LMLabel(@"PLAYLISTS", 18, py, 140, 10.5, YES, kMuted);
    // Small "+" button at right of PLAYLISTS header
    NSRect addR = NSMakeRect(w - 34, py - 3, 20, 20);
    drawOutlineRect(addR, kWhite, kHair, 6.0);
    drawGlyph(MGPlus, NSInsetRect(addR, 4, 4), kBlue);

    NSArray *pls = [[controller library] playlists];
    CGFloat listY = py + 24.0;
    for (NSUInteger i = 0; i < [pls count]; i++) {
        LMPlaylist *pl = [pls objectAtIndex:i];
        CGFloat ry = listY + i * 34.0;
        if (ry + 34 > h - 82) break;
        BOOL active = ([controller activeSection] == LMViewPlaylist && [controller activePlaylist] == pl);
        NSRect row = NSMakeRect(10, ry, w - 20, 30);
        if (active) LMFill(row, kBlueSoft, 8.0);
        int fg = active ? kBlue : kInk;
        drawGlyph(MGPlaylist, NSMakeRect(20, ry + 7, 16, 16), active ? kBlue : kMuted);
        LMLabel([pl name], 44, ry + 7, w - 90, 12.5, active, fg);
        NSString *cnt = [NSString stringWithFormat:@"%lu", (unsigned long)[[pl tracks] count]];
        LMLabel(cnt, w - 42, ry + 8, 26, 11.5, YES, active ? kBlue : kMuted);
    }

    // Bottom Audio Engine & Library Info Card
    NSRect card = NSMakeRect(12, h - 74, w - 24, 62);
    drawOutlineRect(card, kWhite, kHair, 10.0);
    LMAudioEngine *eng = [controller engine];
    BOOL isNull = [eng isUsingNullFallback];
    int dotColor = [eng isPlaying] ? kGreen : (isNull ? kAmber : kBlue);
    LMFill(NSMakeRect(22, NSMinY(card) + 14, 8, 8), dotColor, 4.0);
    LMLabel(@"AUDIO OUTPUT", 36, NSMinY(card) + 10, w - 60, 10, YES, kMuted);
    LMLabel(friendlyOutputName([eng activeDriverName]), 22, NSMinY(card) + 25, w - 44, 12, YES, kInk);
    double totalSec = 0;
    for (LMTrack *t in [[controller library] allTracks]) totalSec += [t duration];
    NSString *summary = [NSString stringWithFormat:@"%lu tracks • %@",
        (unsigned long)[[[controller library] allTracks] count], LMFormatDuration(totalSec)];
    LMLabel(summary, 22, NSMinY(card) + 42, w - 44, 11, NO, kMuted);
}

- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    CGFloat w = NSWidth([self bounds]);
    CGFloat y = [self libraryTopY];
    LMViewSection secs[4] = { LMViewAllSongs, LMViewAlbums, LMViewArtists, LMViewQueue };
    for (int i = 0; i < 4; i++) {
        NSRect row = NSMakeRect(10, y + i * 34.0, w - 20, 30);
        if (NSPointInRect(p, row)) {
            [controller selectSection:secs[i]];
            return;
        }
    }

    CGFloat py = [self playlistsHeaderY];
    NSRect addR = NSMakeRect(w - 38, py - 6, 28, 26);
    if (NSPointInRect(p, addR)) {
        [controller showNewPlaylistPrompt:self];
        return;
    }

    NSArray *pls = [[controller library] playlists];
    CGFloat listY = py + 24.0;
    for (NSUInteger i = 0; i < [pls count]; i++) {
        NSRect row = NSMakeRect(10, listY + i * 34.0, w - 20, 30);
        if (NSPointInRect(p, row)) {
            [controller selectPlaylist:[pls objectAtIndex:i]];
            return;
        }
    }
}
@end

// ============================================================================
// Main Stage View (Hero Card + Track Table / Albums Grid / Artists Grid)
// ============================================================================

@interface LMStageView : NSView {
    LMMusicController *controller;
}
- (id)initWithFrame:(NSRect)f controller:(LMMusicController *)ctrl;
- (CGFloat)preferredHeightForWidth:(CGFloat)w;
@end

@implementation LMStageView
- (id)initWithFrame:(NSRect)f controller:(LMMusicController *)ctrl {
    self = [super initWithFrame:f];
    if (!self) return nil;
    controller = ctrl;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (BOOL)showingTrackTable {
    LMViewSection sec = [controller activeSection];
    if (sec == LMViewAlbums && ![[controller selectedAlbumFilter] length]) return NO;
    if (sec == LMViewArtists && ![[controller selectedArtistFilter] length]) return NO;
    return YES;
}

- (CGFloat)preferredHeightForWidth:(CGFloat)w {
    if ([self showingTrackTable]) {
        NSArray *tracks = [controller visibleTracks];
        return MAX(520.0, 176.0 + 34.0 + [tracks count] * 46.0 + 36.0);
    }
    if ([controller activeSection] == LMViewAlbums) {
        NSArray *albums = [[controller library] albumGroupsFromTracks:[controller visibleTracks]];
        NSInteger cols = MAX(2, (NSInteger)((w - 48) / 202.0));
        NSInteger rows = ([albums count] + cols - 1) / cols;
        return MAX(520.0, 74.0 + rows * 252.0 + 36.0);
    }
    NSArray *artists = [[controller library] artistGroupsFromTracks:[controller visibleTracks]];
    NSInteger cols = MAX(2, (NSInteger)((w - 48) / 236.0));
    NSInteger rows = ([artists count] + cols - 1) / cols;
    return MAX(520.0, 74.0 + rows * 114.0 + 36.0);
}

- (NSRect)heroPlayBtnRect { return NSMakeRect(160, 108, 96, 32); }
- (NSRect)heroShuffleBtnRect { return NSMakeRect(266, 108, 98, 32); }
- (NSRect)heroThirdBtnRect { return NSMakeRect(374, 108, 118, 32); }
- (NSRect)backPillRect { return NSMakeRect(24, 16, 102, 26); }

- (void)drawFormatPill:(NSString *)fmt atRect:(NSRect)r {
    int bg = kBlueSoft, fg = kBlue;
    if ([fmt isEqualToString:@"OGG"] || [fmt isEqualToString:@"OPUS"]) {
        bg = kGreenSoft; fg = kGreen;
    } else if ([fmt isEqualToString:@"WAV"] || [fmt isEqualToString:@"AIFF"]) {
        bg = 0xebeff7; fg = 0x475569;
    } else if ([fmt isEqualToString:@"MP3"]) {
        bg = kAmberSoft; fg = kAmber;
    }
    LMFill(r, bg, 6.0);
    LMPalette p = LMPaletteCurrent();
    if (p.dark && fg == kBlue) {
        // accentText is tuned for cards, not for the accent-tinted badge.
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(10.5, YES), NSFontAttributeName,
            LMRawColor(LMAccentForSurfaceText(p.accent, p.accentSoft, YES)), NSForegroundColorAttributeName, nil];
        [LMFit(fmt ?: @"AUDIO", NSWidth(r) - 10, attrs)
            drawInRect:NSMakeRect(NSMinX(r) + 7, NSMinY(r) + 3, NSWidth(r) - 10, 16.5) withAttributes:attrs];
        return;
    }
    LMLabel(fmt ?: @"AUDIO", NSMinX(r) + 7, NSMinY(r) + 3, NSWidth(r) - 10, 10.5, YES, fg);
}

- (void)drawHeroCardWidth:(CGFloat)w tracks:(NSArray *)tracks {
    BOOL hasBack = ([[controller selectedAlbumFilter] length] > 0
                    || [[controller selectedArtistFilter] length] > 0);
    CGFloat topY = hasBack ? 50.0 : 20.0;
    if (hasBack) {
        NSRect br = [self backPillRect];
        drawOutlineRect(br, kWhite, kHair, 7.0);
        LMLabel(@"← Back", NSMinX(br) + 14, NSMinY(br) + 5, 80, 12, YES, kBlue);
    }

    NSRect card = NSMakeRect(24, topY, w - 48, 134);
    drawOutlineRect(card, kWhite, kHair, 14.0);

    NSString *title = @"All Songs";
    NSString *subtitle = @"Local Music Library";
    NSString *artKey = @"Northern Lights";
    if ([[controller selectedAlbumFilter] length]) {
        title = [controller selectedAlbumFilter];
        artKey = title;
        LMTrack *first = [tracks count] ? [tracks objectAtIndex:0] : nil;
        subtitle = first ? [NSString stringWithFormat:@"%@ • %ld",
            [first artist], (long)[first year]] : @"Album";
    } else if ([[controller selectedArtistFilter] length]) {
        title = [controller selectedArtistFilter];
        artKey = title;
        subtitle = @"Artist";
    } else if ([controller activeSection] == LMViewQueue) {
        title = @"Up Next Queue";
        subtitle = @"Active playback sequence";
        artKey = [[controller engine] currentTrack] ? [[[controller engine] currentTrack] album] : @"Queue";
    } else if ([controller activeSection] == LMViewPlaylist && [controller activePlaylist]) {
        title = [[controller activePlaylist] name];
        artKey = title;
        subtitle = @"Saved Playlist (M3U / PLS)";
    } else if ([[controller engine] currentTrack]) {
        artKey = [[[controller engine] currentTrack] album];
    }

    double totalSec = 0;
    for (LMTrack *t in tracks) totalSec += [t duration];
    NSString *stats = [NSString stringWithFormat:@"%@  •  %lu %@  •  %@",
        subtitle, (unsigned long)[tracks count],
        [tracks count] == 1 ? @"track" : @"tracks",
        LMFormatDuration(totalSec)];

    drawAlbumArtwork(NSMakeRect(42, topY + 18, 98, 98), artKey, 12.0);
    LMLabel(title, 160, topY + 22, w - 210, 22, YES, kInk);
    LMLabel(stats, 160, topY + 54, w - 210, 12.5, NO, kMuted);

    // Hero buttons
    CGFloat btnY = topY + 88;
    NSRect playR = NSMakeRect(160, btnY, 96, 32);
    LMFill(playR, kBlue, 8.0);
    drawGlyph(MGPlay, NSMakeRect(NSMinX(playR) + 12, btnY + 8, 16, 16), kWhite);
    LMLabel(@"Play All", NSMinX(playR) + 33, btnY + 8, 58, 12.5, YES, kWhite);

    NSRect shufR = NSMakeRect(266, btnY, 98, 32);
    drawOutlineRect(shufR, kWhite, kHair, 8.0);
    drawGlyph(MGShuffle, NSMakeRect(NSMinX(shufR) + 10, btnY + 8, 16, 16), kInk);
    LMLabel(@"Shuffle", NSMinX(shufR) + 32, btnY + 8, 60, 12.5, YES, kInk);

    NSRect thirdR = NSMakeRect(374, btnY, 134, 32);
    drawOutlineRect(thirdR, kWhite, kHair, 8.0);
    if ([controller activeSection] == LMViewPlaylist && [controller activePlaylist]) {
        drawGlyph(MGExport, NSMakeRect(NSMinX(thirdR) + 10, btnY + 8, 16, 16), kInk);
        LMLabel(@"Export M3U", NSMinX(thirdR) + 32, btnY + 8, 96, 12.5, YES, kInk);
    } else {
        NSString *sortNames[] = { @"Sort: Album", @"Sort: Title", @"Sort: Artist", @"Sort: Time" };
        drawGlyph(MGSort, NSMakeRect(NSMinX(thirdR) + 10, btnY + 8, 16, 16), kInk);
        LMLabel(sortNames[[controller sortMode]], NSMinX(thirdR) + 32, btnY + 8, 96, 12.5, YES, kInk);
    }
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    LMFill(b, kCanvasBg, 0);

    if ([self showingTrackTable]) {
        NSArray *tracks = [controller visibleTracks];
        BOOL hasBack = ([[controller selectedAlbumFilter] length] > 0
                        || [[controller selectedArtistFilter] length] > 0);
        [self drawHeroCardWidth:w tracks:tracks];

        CGFloat tableY = (hasBack ? 50.0 : 20.0) + 152.0;
        NSRect container = NSMakeRect(24, tableY, w - 48, MAX(80, 34.0 + [tracks count] * 46.0));
        drawOutlineRect(container, kWhite, kHair, 12.0);

        // Column headers
        CGFloat colNum = 40;
        CGFloat colTitle = 76;
        CGFloat colTime = w - 82;
        CGFloat colAct = w - 134;
        CGFloat colFmt = w - 196;
        CGFloat colAlbum = MAX(colTitle + 180, (colTitle + colFmt) * 0.54);

        LMLabel(@"#", colNum, tableY + 10, 24, 10.5, YES, kMuted);
        LMLabel(@"TITLE & ARTIST", colTitle, tableY + 10, colAlbum - colTitle - 10, 10.5, YES, kMuted);
        LMLabel(@"ALBUM", colAlbum, tableY + 10, colFmt - colAlbum - 10, 10.5, YES, kMuted);
        LMLabel(@"FORMAT", colFmt, tableY + 10, 56, 10.5, YES, kMuted);
        LMLabel(@"TIME", colTime, tableY + 10, 44, 10.5, YES, kMuted);
        LMLine(24, tableY + 33, w - 24, tableY + 33, kHair, 1.0);

        if (![tracks count]) {
            LMLabel(@"No matching tracks in this view. Click + Folder to import audio files.",
                    48, tableY + 52, w - 96, 13, NO, kMuted);
            return;
        }

        LMTrack *playing = [[controller engine] currentTrack];
        BOOL isPlaying = [[controller engine] isPlaying];
        LMTrack *selected = [controller selectedTrack];
        NSUInteger tick = [controller animTick];

        for (NSUInteger i = 0; i < [tracks count]; i++) {
            LMTrack *t = [tracks objectAtIndex:i];
            CGFloat ry = tableY + 34.0 + i * 46.0;
            NSRect rowR = NSMakeRect(25, ry, w - 50, 46);
            BOOL isCurrent = (t == playing);
            BOOL isSel = (t == selected);

            BOOL lit = isCurrent || isSel;
            int secondary = lit ? kRowInk : kMuted;

            if (lit) {
                [LMRawColor(rowHighlight(isCurrent)) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(26, ry + 1, w - 52, 44)
                                                 xRadius:6.0 yRadius:6.0] fill];
            }
            if (i + 1 < [tracks count]) {
                LMLine(40, ry + 45.5, w - 40, ry + 45.5, 0xf0f3f8, 1.0);
            }

            // Track # or live playing bars
            if (isCurrent && isPlaying) {
                CGFloat lvl = MAX(0.25f, [[controller engine] rmsLevel] * 2.4f);
                for (int bar = 0; bar < 3; bar++) {
                    CGFloat phase = 0.5 + 0.5 * sin((double)(tick + bar * 2) * 0.7);
                    CGFloat bh = 5.0 + MIN(12.0, 12.0 * lvl * (0.4 + 0.6 * phase));
                    [LMColorAccentText() setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(colNum + bar * 4.5, ry + 29 - bh, 3.0, bh)
                                                     xRadius:1.2 yRadius:1.2] fill];
                }
            } else {
                NSString *num = [t trackNumber] > 0
                    ? [NSString stringWithFormat:@"%ld", (long)[t trackNumber]]
                    : [NSString stringWithFormat:@"%lu", (unsigned long)(i + 1)];
                LMLabel(num, colNum, ry + 14, 28, 12, isCurrent, isCurrent ? kInk : secondary);
            }

            // Title & artist
            LMLabel([t title], colTitle, ry + 7, colAlbum - colTitle - 14, 13, YES, kInk);
            LMLabel([t artist], colTitle, ry + 24, colAlbum - colTitle - 14, 11.5, NO, secondary);

            // Album
            LMLabel([t album], colAlbum, ry + 14, colFmt - colAlbum - 12, 12, NO, secondary);

            // Format pill
            [self drawFormatPill:[t format] atRect:NSMakeRect(colFmt, ry + 13, 46, 20)];

            // Quick favorite & add-to-playlist buttons
            drawGlyph(MGHeart, NSMakeRect(colAct, ry + 15, 16, 16), [t isFavorite] ? kRed : (lit ? kRowInk : 0xb0bacb));
            drawGlyph(MGPlus, NSMakeRect(colAct + 24, ry + 15, 16, 16), secondary);

            // Duration
            LMLabel([t formattedDuration], colTime, ry + 14, 48, 12, NO, isCurrent ? kInk : secondary);
            (void)rowR;
        }
        return;
    }

    if ([controller activeSection] == LMViewAlbums) {
        LMLabel(@"Albums", 26, 22, 300, 20, YES, kInk);
        NSArray *albums = [[controller library] albumGroupsFromTracks:[controller visibleTracks]];
        LMLabel([NSString stringWithFormat:@"%lu albums in library", (unsigned long)[albums count]],
                26, 48, 300, 12, NO, kMuted);
        NSInteger cols = MAX(2, (NSInteger)((w - 48) / 202.0));
        CGFloat cardW = MIN(204.0, (w - 48.0 - (cols - 1) * 16.0) / cols);
        for (NSUInteger i = 0; i < [albums count]; i++) {
            LMAlbumGroup *g = [albums objectAtIndex:i];
            NSInteger col = i % cols, row = i / cols;
            CGFloat cx = 24 + col * (cardW + 16);
            CGFloat cy = 78 + row * 248;
            NSRect cr = NSMakeRect(cx, cy, cardW, 232);
            drawOutlineRect(cr, kWhite, kHair, 12.0);
            drawAlbumArtwork(NSMakeRect(cx + 12, cy + 12, cardW - 24, cardW - 52), [g album], 10.0);
            CGFloat ty = cy + (cardW - 32);
            LMLabel([g album], cx + 12, ty, cardW - 24, 13, YES, kInk);
            LMLabel([g artist], cx + 12, ty + 18, cardW - 24, 11.5, NO, kMuted);
            NSString *meta = [NSString stringWithFormat:@"%ld • %lu tracks",
                (long)([g year] ?: 2025), (unsigned long)[[g tracks] count]];
            LMLabel(meta, cx + 12, ty + 35, cardW - 24, 10.5, NO, kMuted);
        }
        return;
    }

    // Artists Grid
    LMLabel(@"Artists", 26, 22, 300, 20, YES, kInk);
    NSArray *artists = [[controller library] artistGroupsFromTracks:[controller visibleTracks]];
    LMLabel([NSString stringWithFormat:@"%lu artists in library", (unsigned long)[artists count]],
            26, 48, 300, 12, NO, kMuted);
    NSInteger cols = MAX(2, (NSInteger)((w - 48) / 236.0));
    CGFloat cardW = MIN(260.0, (w - 48.0 - (cols - 1) * 16.0) / cols);
    for (NSUInteger i = 0; i < [artists count]; i++) {
        LMArtistGroup *g = [artists objectAtIndex:i];
        NSInteger col = i % cols, row = i / cols;
        CGFloat cx = 24 + col * (cardW + 16);
        CGFloat cy = 78 + row * 108;
        NSRect cr = NSMakeRect(cx, cy, cardW, 92);
        drawOutlineRect(cr, kWhite, kHair, 12.0);
        drawAlbumArtwork(NSMakeRect(cx + 14, cy + 16, 60, 60), [g artist], 30.0);
        LMLabel([g artist], cx + 86, cy + 24, cardW - 98, 14, YES, kInk);
        NSString *meta = [NSString stringWithFormat:@"%lu %@ • %lu tracks",
            (unsigned long)[g albumCount], [g albumCount] == 1 ? @"album" : @"albums",
            (unsigned long)[[g tracks] count]];
        LMLabel(meta, cx + 86, cy + 46, cardW - 98, 12, NO, kMuted);
    }
}

- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    CGFloat w = NSWidth([self bounds]);

    if ([self showingTrackTable]) {
        BOOL hasBack = ([[controller selectedAlbumFilter] length] > 0
                        || [[controller selectedArtistFilter] length] > 0);
        if (hasBack && NSPointInRect(p, [self backPillRect])) {
            [controller clearDrilldown];
            return;
        }
        CGFloat topY = hasBack ? 50.0 : 20.0;
        CGFloat btnY = topY + 88;
        if (NSPointInRect(p, NSMakeRect(160, btnY, 96, 32))) {
            [controller playAllVisible:self];
            return;
        }
        if (NSPointInRect(p, NSMakeRect(266, btnY, 98, 32))) {
            [controller shuffleAllVisible:self];
            return;
        }
        if (NSPointInRect(p, NSMakeRect(374, btnY, 134, 32))) {
            if ([controller activeSection] == LMViewPlaylist && [controller activePlaylist]) {
                [controller exportActivePlaylistM3U:self];
            } else {
                [controller cycleSortMode:self];
            }
            return;
        }

        CGFloat tableY = topY + 152.0;
        NSArray *tracks = [controller visibleTracks];
        CGFloat colAct = w - 134;
        if (p.y >= tableY + 34.0 && p.x >= 24 && p.x <= w - 24) {
            NSInteger idx = (NSInteger)((p.y - (tableY + 34.0)) / 46.0);
            if (idx >= 0 && (NSUInteger)idx < [tracks count]) {
                LMTrack *t = [tracks objectAtIndex:(NSUInteger)idx];
                if (p.x >= colAct - 4 && p.x <= colAct + 20) {
                    [controller toggleFavoriteTrack:t];
                    return;
                }
                if (p.x >= colAct + 20 && p.x <= colAct + 44) {
                    [controller addTrackToActiveOrFirstPlaylist:t];
                    return;
                }
                [controller selectTrack:t];
                if ([e clickCount] >= 2) {
                    [controller playTrack:t inContext:tracks];
                }
            }
        }
        return;
    }

    if ([controller activeSection] == LMViewAlbums) {
        NSArray *albums = [[controller library] albumGroupsFromTracks:[controller visibleTracks]];
        NSInteger cols = MAX(2, (NSInteger)((w - 48) / 202.0));
        CGFloat cardW = MIN(204.0, (w - 48.0 - (cols - 1) * 16.0) / cols);
        for (NSUInteger i = 0; i < [albums count]; i++) {
            NSInteger col = i % cols, row = i / cols;
            NSRect cr = NSMakeRect(24 + col * (cardW + 16), 78 + row * 248, cardW, 232);
            if (NSPointInRect(p, cr)) {
                [controller openAlbum:[[albums objectAtIndex:i] album]];
                return;
            }
        }
        return;
    }

    NSArray *artists = [[controller library] artistGroupsFromTracks:[controller visibleTracks]];
    NSInteger cols = MAX(2, (NSInteger)((w - 48) / 236.0));
    CGFloat cardW = MIN(260.0, (w - 48.0 - (cols - 1) * 16.0) / cols);
    for (NSUInteger i = 0; i < [artists count]; i++) {
        NSInteger col = i % cols, row = i / cols;
        NSRect cr = NSMakeRect(24 + col * (cardW + 16), 78 + row * 108, cardW, 92);
        if (NSPointInRect(p, cr)) {
            [controller openArtist:[[artists objectAtIndex:i] artist]];
            return;
        }
    }
}
@end

// ============================================================================
// Track Metadata Inspector View
// ============================================================================

@interface LMInspectorView : NSView {
    LMMusicController *controller;
}
- (id)initWithFrame:(NSRect)f controller:(LMMusicController *)ctrl;
@end

@implementation LMInspectorView
- (id)initWithFrame:(NSRect)f controller:(LMMusicController *)ctrl {
    self = [super initWithFrame:f];
    if (!self) return nil;
    controller = ctrl;
    return self;
}
- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    LMFill(b, kWhite, 0);
    LMLine(0, 0, 0, NSHeight(b), kHair, 1.0);

    LMLabel(@"Track Inspector", 18, 16, w - 36, 14, YES, kInk);
    LMTrack *t = [controller selectedTrack] ?: [[controller engine] currentTrack];
    if (!t) {
        LMLabel(@"Select a track to inspect or edit TagLib metadata.", 18, 48, w - 36, 12, NO, kMuted);
        return;
    }

    drawAlbumArtwork(NSMakeRect(18, 44, 62, 62), [t album], 10.0);
    LMLabel([t title], 92, 48, w - 108, 13, YES, kInk);
    LMLabel([t artist], 92, 66, w - 108, 11.5, NO, kMuted);
    NSString *tech = [NSString stringWithFormat:@"%@ • %.1f kHz • %ld ch",
        [t format], [t sampleRate] / 1000.0, (long)[t channels]];
    LMLabel(tech, 92, 85, w - 108, 10.5, YES, kBlue);

    NSString *fileMeta = [NSString stringWithFormat:@"%@  •  %ld kbps  •  %@",
        [t formattedDuration], (long)[t bitrate], [t formattedFileSize]];
    LMLabel(fileMeta, 18, 116, w - 36, 11, NO, kMuted);
    LMLine(18, 138, w - 18, 138, kHair, 1.0);

    LMLabel(@"TITLE", 18, 148, w - 36, 10, YES, kMuted);
    LMLabel(@"ARTIST", 18, 196, w - 36, 10, YES, kMuted);
    LMLabel(@"ALBUM", 18, 244, w - 36, 10, YES, kMuted);
    LMLabel(@"GENRE", 18, 292, w - 36, 10, YES, kMuted);
    LMLabel(@"YEAR", 18, 340, 100, 10, YES, kMuted);
    LMLabel(@"TRACK #", 142, 340, 100, 10, YES, kMuted);

    NSString *status = [controller inspectorStatus];
    if ([status length]) {
        LMLabel(status, 18, 434, w - 36, 11, YES, kGreen);
    }

    LMLabel(@"FILE", 18, 464, w - 36, 10, YES, kMuted);
    LMLabel([[t path] lastPathComponent], 18, 480, w - 36, 11, NO, kMuted);
}
@end

// ============================================================================
// Docked Transport Bar View (Now Playing + Scrubber + Volume + Level Meter)
// ============================================================================

@interface LMTransportView : NSView {
    LMMusicController *controller;
    BOOL draggingSeek;
    BOOL draggingVol;
}
- (id)initWithFrame:(NSRect)f controller:(LMMusicController *)ctrl;
@end

@implementation LMTransportView
- (id)initWithFrame:(NSRect)f controller:(LMMusicController *)ctrl {
    self = [super initWithFrame:f];
    if (!self) return nil;
    controller = ctrl;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (NSRect)seekTrackRect {
    CGFloat w = NSWidth([self bounds]);
    CGFloat cx = w * 0.5;
    CGFloat sw = MIN(360.0, MAX(180.0, w - 580.0));
    return NSMakeRect(cx - sw * 0.5, 53, sw, 6);
}

- (NSRect)volTrackRect {
    CGFloat w = NSWidth([self bounds]);
    return NSMakeRect(w - 176, 36, 86, 6);
}

- (NSRect)shuffleBtnRect { return NSMakeRect(NSWidth([self bounds]) * 0.5 - 98, 12, 28, 28); }
- (NSRect)prevBtnRect    { return NSMakeRect(NSWidth([self bounds]) * 0.5 - 62, 12, 28, 28); }
- (NSRect)playBtnRect    { return NSMakeRect(NSWidth([self bounds]) * 0.5 - 18, 8, 36, 36); }
- (NSRect)nextBtnRect    { return NSMakeRect(NSWidth([self bounds]) * 0.5 + 34, 12, 28, 28); }
- (NSRect)repeatBtnRect  { return NSMakeRect(NSWidth([self bounds]) * 0.5 + 70, 12, 28, 28); }
- (NSRect)muteBtnRect    { return NSMakeRect(NSWidth([self bounds]) - 210, 25, 28, 28); }
- (NSRect)inspBtnRect    { return NSMakeRect(NSWidth([self bounds]) - 46, 25, 30, 28); }

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    LMFill(b, kWhite, 0);
    LMLine(0, 0, w, 0, kHair, 1.0);

    LMAudioEngine *eng = [controller engine];
    LMTrack *t = [eng currentTrack];

    // Left: Now playing thumbnail & text
    if (t) {
        drawAlbumArtwork(NSMakeRect(16, 16, 46, 46), [t album], 8.0);
        LMLabel([t title], 74, 19, 190, 13, YES, kInk);
        LMLabel([NSString stringWithFormat:@"%@ — %@", [t artist], [t album]],
                74, 38, 190, 11.5, NO, kMuted);
    } else {
        drawOutlineRect(NSMakeRect(16, 16, 46, 46), kSidebarBg, kHair, 8.0);
        drawGlyph(MGNote, NSMakeRect(30, 30, 18, 18), kMuted);
        LMLabel(@"Not Playing", 74, 21, 180, 13, YES, kMuted);
        LMLabel(@"Select any track to start", 74, 39, 180, 11.5, NO, kMuted);
    }

    // Center row 1: Transport buttons
    BOOL shuf = [controller isShuffleEnabled];
    if (shuf) LMFill([self shuffleBtnRect], kBlueSoft, 7.0);
    drawGlyph(MGShuffle, NSInsetRect([self shuffleBtnRect], 6, 6), shuf ? kBlue : kMuted);

    drawGlyph(MGPrev, NSInsetRect([self prevBtnRect], 6, 6), kInk);

    NSRect pr = [self playBtnRect];
    LMFill(pr, kBlue, 18.0);
    drawGlyph([eng isPlaying] ? MGPause : MGPlay, NSInsetRect(pr, 9, 9), kWhite);

    drawGlyph(MGNext, NSInsetRect([self nextBtnRect], 6, 6), kInk);

    LMRepeatMode rep = [controller repeatMode];
    if (rep != LMRepeatOff) LMFill([self repeatBtnRect], kBlueSoft, 7.0);
    drawGlyph(MGRepeat, NSInsetRect([self repeatBtnRect], 6, 6), rep != LMRepeatOff ? kBlue : kMuted);
    if (rep == LMRepeatOne) {
        LMLabel(@"1", NSMaxX([self repeatBtnRect]) - 8, NSMinY([self repeatBtnRect]) + 1, 10, 8.5, YES, kBlue);
    }

    // Center row 2: Seek Scrubber + elapsed/total time
    NSRect sr = [self seekTrackRect];
    double pos = [eng positionSeconds];
    double dur = [eng durationSeconds];
    double frac = (dur > 0.01) ? MIN(1.0, MAX(0.0, pos / dur)) : 0.0;

    LMLabel(LMFormatDuration(pos), NSMinX(sr) - 42, 48, 38, 11, NO, kMuted);
    LMFill(sr, 0xe5eaf3, 3.0);
    CGFloat fillW = NSWidth(sr) * frac;
    if (fillW > 1.0) {
        LMFill(NSMakeRect(NSMinX(sr), NSMinY(sr), fillW, NSHeight(sr)), kBlue, 3.0);
    }
    CGFloat knobX = NSMinX(sr) + fillW;
    drawOutlineRect(NSMakeRect(knobX - 6, NSMidY(sr) - 6, 12, 12), kWhite, kBlue, 6.0);
    LMLabel(LMFormatDuration(dur), NSMaxX(sr) + 8, 48, 42, 11, NO, kMuted);

    // Subtle real-time audio level meter next to duration
    CGFloat meterX = NSMaxX(sr) + 52;
    if (meterX + 26 < NSMinX([self muteBtnRect])) {
        float lvl = [eng isPlaying] ? MIN(1.0f, [eng peakLevel] * 1.4f) : 0.0f;
        for (int i = 0; i < 4; i++) {
            BOOL lit = (lvl >= (i + 1) * 0.20f);
            CGFloat mh = 5.0 + i * 2.5;
            LMFill(NSMakeRect(meterX + i * 5.0, 60 - mh, 3.2, mh),
                   lit ? (i == 3 ? kGreen : kBlue) : 0xe2e7f0, 1.2);
        }
    }

    // Right: Mute + Volume Slider + Inspector toggle
    BOOL muted = [eng isMuted];
    float vol = muted ? 0.0f : [eng volume];
    drawGlyph(muted ? MGMute : MGVolume, NSInsetRect([self muteBtnRect], 6, 6), muted ? kRed : kInk);

    NSRect vr = [self volTrackRect];
    LMFill(vr, 0xe5eaf3, 3.0);
    if (vol > 0.01f) {
        LMFill(NSMakeRect(NSMinX(vr), NSMinY(vr), NSWidth(vr) * vol, NSHeight(vr)), kBlue, 3.0);
    }
    CGFloat vkx = NSMinX(vr) + NSWidth(vr) * vol;
    drawOutlineRect(NSMakeRect(vkx - 5.5, NSMidY(vr) - 5.5, 11, 11), kWhite, kBlue, 5.5);
    LMLabel([NSString stringWithFormat:@"%d%%", (int)(vol * 100.0f + 0.5f)],
            NSMaxX(vr) + 8, 31, 34, 10.5, YES, kMuted);

    NSRect ir = [self inspBtnRect];
    drawOutlineRect(ir, [controller isInspectorVisible] ? kBlueSoft : kWhite,
                    [controller isInspectorVisible] ? 0xbfd4fc : kHair, 7.0);
    drawGlyph(MGInfo, NSInsetRect(ir, 6, 6), [controller isInspectorVisible] ? kBlue : kMuted);
}

- (void)applySeekAtPoint:(NSPoint)p {
    NSRect sr = [self seekTrackRect];
    double frac = (p.x - NSMinX(sr)) / MAX(1.0, NSWidth(sr));
    if (frac < 0.0) frac = 0.0;
    if (frac > 1.0) frac = 1.0;
    [controller seekToFraction:frac];
    [self setNeedsDisplay:YES];
}

- (void)applyVolumeAtPoint:(NSPoint)p {
    NSRect vr = [self volTrackRect];
    float vol = (float)((p.x - NSMinX(vr)) / MAX(1.0, NSWidth(vr)));
    if (vol < 0.0f) vol = 0.0f;
    if (vol > 1.0f) vol = 1.0f;
    [controller setVolumeLevel:vol];
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    if (NSPointInRect(p, NSInsetRect([self seekTrackRect], -8, -10))) {
        draggingSeek = YES;
        [self applySeekAtPoint:p];
        return;
    }
    if (NSPointInRect(p, NSInsetRect([self volTrackRect], -8, -10))) {
        draggingVol = YES;
        [self applyVolumeAtPoint:p];
        return;
    }
    if (NSPointInRect(p, [self playBtnRect])) { [controller togglePlayPause:self]; return; }
    if (NSPointInRect(p, [self prevBtnRect])) { [controller previousTrack:self]; return; }
    if (NSPointInRect(p, [self nextBtnRect])) { [controller nextTrack:self]; return; }
    if (NSPointInRect(p, [self shuffleBtnRect])) { [controller toggleShuffle:self]; return; }
    if (NSPointInRect(p, [self repeatBtnRect])) { [controller cycleRepeatMode:self]; return; }
    if (NSPointInRect(p, [self muteBtnRect])) { [controller toggleMute:self]; return; }
    if (NSPointInRect(p, [self inspBtnRect])) { [controller toggleInspector:self]; return; }
}

- (void)mouseDragged:(NSEvent *)e {
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    if (draggingSeek) [self applySeekAtPoint:p];
    else if (draggingVol) [self applyVolumeAtPoint:p];
}

- (void)mouseUp:(NSEvent *)e {
    draggingSeek = NO;
    draggingVol = NO;
}
@end

// ============================================================================
// Window subclass for Space play/pause & keyboard navigation
// ============================================================================

@interface LMMusicWindow : NSWindow {
    LMMusicController *musicController;
}
- (void)setMusicController:(LMMusicController *)c;
@end

@implementation LMMusicWindow
- (void)setMusicController:(LMMusicController *)c { musicController = c; }
- (void)keyDown:(NSEvent *)e {
    NSString *chars = [e charactersIgnoringModifiers];
    id first = [self firstResponder];
    BOOL editingText = [first isKindOfClass:[NSText class]] || [first isKindOfClass:[NSTextView class]];
    if (!editingText && [chars isEqualToString:@" "]) {
        [musicController togglePlayPause:self];
        return;
    }
    [super keyDown:e];
}
@end

// ============================================================================
// LMMusicController
// ============================================================================

@implementation LMMusicController

- (id)init {
    self = [super init];
    if (!self) return nil;
    NSString *dataDir = nil;
    const char *envData = getenv("LUMEN_MUSIC_DATA_DIR");
    if (envData && envData[0]) {
        dataDir = [NSString stringWithUTF8String:envData];
    } else {
        dataDir = [NSHomeDirectory() stringByAppendingPathComponent:@".local/share/lumen-music"];
    }
    library = [[LMLibraryStore alloc] initWithDataDirectory:dataDir];
    engine = [[LMAudioEngine alloc] init];
    [engine setDelegate:self];
    playbackQueue = [[NSMutableArray alloc] init];
    queueIndex = -1;
    searchQuery = [@"" copy];
    return self;
}

- (void)dealloc {
    [self shutdown];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [library release];
    [engine release];
    [playbackQueue release];
    [selectedTrack release];
    [activePlaylist release];
    [selectedAlbumFilter release];
    [selectedArtistFilter release];
    [searchQuery release];
    [inspectorStatus release];
    [statusToast release];
    [window release];
    [super dealloc];
}

- (void)shutdown {
    if (uiTimer) {
        [uiTimer invalidate];
        [uiTimer release];
        uiTimer = nil;
    }
    [engine shutdown];
}

- (NSTextField *)makeInspectorFieldFrame:(NSRect)r {
    NSTextField *f = [[[NSTextField alloc] initWithFrame:r] autorelease];
    [f setFont:LMFont(12.5, NO)];
    [f setTextColor:LMColor(kInk)];
    [f setBezeled:YES];
    [f setDrawsBackground:YES];
    [f setBackgroundColor:LMColor(kCanvasBg)];
    [inspectorView addSubview:f];
    return f;
}

- (void)startApplication {
    NSRect frame = NSMakeRect(120, 80, 1140, 720);
    LMMusicWindow *win = [[LMMusicWindow alloc]
        initWithContentRect:frame
                  styleMask:(NSTitledWindowMask | NSClosableWindowMask
                             | NSMiniaturizableWindowMask | NSResizableWindowMask)
                    backing:NSBackingStoreBuffered
                      defer:NO];
    [win setTitle:@"Music"];
    [win setMinSize:NSMakeSize(880, 560)];
    [win setDelegate:self];
    [win setMusicController:self];
    [win setReleasedWhenClosed:NO];
    window = win;

    surface = [[[LMSurfaceView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(frame), NSHeight(frame))
                                         controller:self] autorelease];
    [window setContentView:surface];

    // Sidebar
    sidebarView = [[[LMSidebarView alloc] initWithFrame:NSMakeRect(0, 0, kSidebarW, NSHeight(frame) - kTransportH)
                                             controller:self] autorelease];
    [surface addSubview:sidebarView];

    // Header controls (right side of unified header)
    searchField = [[[NSSearchField alloc] initWithFrame:NSMakeRect(620, 14, 240, 32)] autorelease];
    [searchField setFont:LMFont(12.5, NO)];
    [searchField setTextColor:LMColor(kInk)];
    [[searchField cell] setPlaceholderString:@"Search music…"];
    [searchField setTarget:self];
    [searchField setAction:@selector(searchSubmitted:)];
    [surface addSubview:searchField];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(searchTextDidChange:)
                                                 name:NSControlTextDidChangeNotification
                                               object:searchField];

    addFolderBtn = [[[LMPillButton alloc] initWithFrame:NSMakeRect(0, 14, 108, 32)
                                                  label:@"Add Folder"
                                                  glyph:MGFolder
                                               hasGlyph:YES
                                                primary:NO
                                                 target:self
                                                 action:@selector(importFolderPanel:)] autorelease];
    [addFolderBtn setAutoresizingMask:NSViewMinXMargin];
    [surface addSubview:addFolderBtn];

    newPlBtn = [[[LMPillButton alloc] initWithFrame:NSMakeRect(0, 14, 114, 32)
                                              label:@"New Playlist"
                                              glyph:MGPlus
                                           hasGlyph:YES
                                            primary:YES
                                             target:self
                                             action:@selector(showNewPlaylistPrompt:)] autorelease];
    [newPlBtn setAutoresizingMask:NSViewMinXMargin];
    [surface addSubview:newPlBtn];

    // Inline new-playlist bar (hidden until "+ New Playlist" clicked)
    newPlaylistBar = [[[NSView alloc] initWithFrame:NSMakeRect(kSidebarW, kHeaderH, 500, 44)] autorelease];
    [newPlaylistBar setHidden:YES];
    newPlaylistField = [[[NSTextField alloc] initWithFrame:NSMakeRect(24, 8, 260, 28)] autorelease];
    [newPlaylistField setFont:LMFont(12.5, NO)];
    [[newPlaylistField cell] setPlaceholderString:@"Playlist name…"];
    [newPlaylistField setTarget:self];
    [newPlaylistField setAction:@selector(confirmNewPlaylist:)];
    [newPlaylistBar addSubview:newPlaylistField];

    LMPillButton *okPlBtn = [[[LMPillButton alloc] initWithFrame:NSMakeRect(294, 7, 74, 30)
                                                           label:@"Create"
                                                           glyph:MGPlus
                                                        hasGlyph:NO
                                                         primary:YES
                                                          target:self
                                                          action:@selector(confirmNewPlaylist:)] autorelease];
    [newPlaylistBar addSubview:okPlBtn];
    LMPillButton *cancelPlBtn = [[[LMPillButton alloc] initWithFrame:NSMakeRect(376, 7, 72, 30)
                                                               label:@"Cancel"
                                                               glyph:MGPlus
                                                            hasGlyph:NO
                                                             primary:NO
                                                              target:self
                                                              action:@selector(cancelNewPlaylist:)] autorelease];
    [newPlaylistBar addSubview:cancelPlBtn];
    [surface addSubview:newPlaylistBar];

    // Main stage scroll view
    stageScroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(kSidebarW, kHeaderH, 900, 580)] autorelease];
    [stageScroll setBorderType:NSNoBorder];
    [stageScroll setHasVerticalScroller:YES];
    [stageScroll setHasHorizontalScroller:NO];
    [stageScroll setAutohidesScrollers:YES];
    [stageScroll setDrawsBackground:YES];
    [stageScroll setBackgroundColor:LMColor(kCanvasBg)];
    stageView = [[[LMStageView alloc] initWithFrame:NSMakeRect(0, 0, 880, 580) controller:self] autorelease];
    [stageScroll setDocumentView:stageView];
    [surface addSubview:stageScroll];

    // Right Metadata Inspector Drawer
    inspectorView = [[[LMInspectorView alloc] initWithFrame:NSMakeRect(0, kHeaderH, kInspectorW, 580)
                                                 controller:self] autorelease];
    inspTitleField  = [self makeInspectorFieldFrame:NSMakeRect(18, 164, kInspectorW - 36, 26)];
    inspArtistField = [self makeInspectorFieldFrame:NSMakeRect(18, 212, kInspectorW - 36, 26)];
    inspAlbumField  = [self makeInspectorFieldFrame:NSMakeRect(18, 260, kInspectorW - 36, 26)];
    inspGenreField  = [self makeInspectorFieldFrame:NSMakeRect(18, 308, kInspectorW - 36, 26)];
    inspYearField   = [self makeInspectorFieldFrame:NSMakeRect(18, 356, 112, 26)];
    inspTrackField  = [self makeInspectorFieldFrame:NSMakeRect(142, 356, kInspectorW - 160, 26)];

    LMPillButton *saveMetaBtn = [[[LMPillButton alloc] initWithFrame:NSMakeRect(18, 394, kInspectorW - 36, 32)
                                                               label:@"Save Tags"
                                                               glyph:MGInfo
                                                            hasGlyph:NO
                                                             primary:YES
                                                              target:self
                                                              action:@selector(saveInspectorMetadata:)] autorelease];
    [inspectorView addSubview:saveMetaBtn];
    [inspectorView setHidden:YES];
    [surface addSubview:inspectorView];

    // Bottom Docked Transport Bar
    transportView = [[[LMTransportView alloc] initWithFrame:NSMakeRect(0, NSHeight(frame) - kTransportH,
                                                                       NSWidth(frame), kTransportH)
                                                 controller:self] autorelease];
    [surface addSubview:transportView];

    // Attach unified LumenHeader beneath our controls
    if (LMHeaderClass()) {
        [LMHeaderClass() attachTo:surface title:@"Music" menuX:176];
    }

    [self layoutViews];
    [self loadStartupLibrary];

    [window center];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:stageView];
    [NSApp activateIgnoringOtherApps:YES];

    uiTimer = [[NSTimer scheduledTimerWithTimeInterval:0.12
                                                target:self
                                              selector:@selector(uiTick:)
                                              userInfo:nil
                                               repeats:YES] retain];

    NSLog(@"LumenMusic: ready tracks=%lu playlists=%lu driver=%@",
          (unsigned long)[[library allTracks] count],
          (unsigned long)[[library playlists] count],
          [engine activeDriverName]);
}

- (void)loadStartupLibrary {
    NSUserDefaults *defs = [NSUserDefaults standardUserDefaults];
    NSString *libPath = [defs stringForKey:@"LibraryPath"];
    if (![libPath length]) {
        const char *envLib = getenv("LUMEN_MUSIC_LIBRARY");
        if (envLib && envLib[0]) libPath = [NSString stringWithUTF8String:envLib];
    }
    if (![libPath length]) {
        NSString *homeMusic = [NSHomeDirectory() stringByAppendingPathComponent:@"Music"];
        if ([[NSFileManager defaultManager] fileExistsAtPath:homeMusic]) {
            libPath = homeMusic;
        } else if ([[NSFileManager defaultManager] fileExistsAtPath:@"/tmp/lumen-music-library"]) {
            libPath = @"/tmp/lumen-music-library";
        }
    }
    if ([libPath length]) {
        [library scanDirectory:libPath];
    }

    NSArray *all = [library allTracks];
    if ([all count] > 0) {
        [playbackQueue setArray:all];
        queueIndex = 0;
        [self selectTrack:[all objectAtIndex:0]];
        BOOL autoPlay = [defs boolForKey:@"AutoPlay"] || (getenv("LUMEN_MUSIC_AUTOPLAY") != NULL);
        [engine loadTrack:[all objectAtIndex:0] autoPlay:autoPlay error:NULL];
    }

    NSString *startView = [defs stringForKey:@"StartView"];
    if ([startView isEqualToString:@"albums"]) activeSection = LMViewAlbums;
    else if ([startView isEqualToString:@"artists"]) activeSection = LMViewArtists;
    else if ([startView isEqualToString:@"queue"]) activeSection = LMViewQueue;
    else if ([startView isEqualToString:@"inspector"]) {
        inspectorVisible = YES;
        [inspectorView setHidden:NO];
    } else if ([startView isEqualToString:@"playlist"] && [[library playlists] count] > 0) {
        activeSection = LMViewPlaylist;
        activePlaylist = [[[library playlists] objectAtIndex:0] retain];
    }

    [self layoutViews];
    [self reloadUI];
}

- (void)layoutViews {
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);

    [newPlBtn setFrame:NSMakeRect(w - 130, 14, 114, 32)];
    [addFolderBtn setFrame:NSMakeRect(w - 246, 14, 108, 32)];
    CGFloat searchW = MIN(250.0, MAX(150.0, w - kSidebarW - 310.0));
    [searchField setFrame:NSMakeRect(w - 256 - searchW, 14, searchW, 32)];

    CGFloat bodyH = MAX(100.0, h - kTransportH);
    [sidebarView setFrame:NSMakeRect(0, 0, kSidebarW, bodyH)];
    [transportView setFrame:NSMakeRect(0, bodyH, w, kTransportH)];

    CGFloat inspW = inspectorVisible ? kInspectorW : 0.0;
    CGFloat stageW = MAX(240.0, w - kSidebarW - inspW);
    CGFloat barH = newPlaylistBarVisible ? 44.0 : 0.0;
    [newPlaylistBar setFrame:NSMakeRect(kSidebarW, kHeaderH, stageW, 44.0)];
    [stageScroll setFrame:NSMakeRect(kSidebarW, kHeaderH + barH, stageW, MAX(100.0, bodyH - kHeaderH - barH))];

    CGFloat contentW = NSWidth([[stageScroll contentView] bounds]);
    CGFloat docW = MAX(220.0, contentW > 10.0 ? contentW : (stageW - 18.0));
    CGFloat docH = [(LMStageView *)stageView preferredHeightForWidth:docW];
    [stageView setFrame:NSMakeRect(0, 0, docW, MAX(docH, NSHeight([[stageScroll contentView] bounds])))];

    [inspectorView setFrame:NSMakeRect(w - kInspectorW, kHeaderH, kInspectorW, MAX(100.0, bodyH - kHeaderH))];
}

- (void)windowDidResize:(NSNotification *)note {
    [self layoutViews];
    [self reloadUI];
}

- (void)uiTick:(NSTimer *)timer {
    animTick++;
    [transportView setNeedsDisplay:YES];
    if ([engine isPlaying]) {
        [stageView setNeedsDisplay:YES];
    }
}

- (void)reloadUI {
    [self layoutViews];
    [surface setNeedsDisplay:YES];
    [sidebarView setNeedsDisplay:YES];
    [stageView setNeedsDisplay:YES];
    [inspectorView setNeedsDisplay:YES];
    [transportView setNeedsDisplay:YES];
}

- (void)showToast:(NSString *)msg {
    [statusToast release];
    statusToast = [msg copy];
    [surface setNeedsDisplay:YES];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(clearToast) object:nil];
    if ([msg length]) {
        [self performSelector:@selector(clearToast) withObject:nil afterDelay:3.5];
    }
}

- (void)clearToast {
    [statusToast release];
    statusToast = nil;
    [surface setNeedsDisplay:YES];
}

// ============================================================================
// Navigation & Filtering
// ============================================================================

- (void)selectSection:(LMViewSection)section {
    activeSection = section;
    [activePlaylist release]; activePlaylist = nil;
    [selectedAlbumFilter release]; selectedAlbumFilter = nil;
    [selectedArtistFilter release]; selectedArtistFilter = nil;
    [self reloadUI];
}

- (void)selectPlaylist:(LMPlaylist *)playlist {
    activeSection = LMViewPlaylist;
    [playlist retain];
    [activePlaylist release];
    activePlaylist = playlist;
    [selectedAlbumFilter release]; selectedAlbumFilter = nil;
    [selectedArtistFilter release]; selectedArtistFilter = nil;
    [self reloadUI];
}

- (void)openAlbum:(NSString *)albumName {
    [selectedAlbumFilter release];
    selectedAlbumFilter = [albumName copy];
    [selectedArtistFilter release];
    selectedArtistFilter = nil;
    [self reloadUI];
}

- (void)openArtist:(NSString *)artistName {
    [selectedArtistFilter release];
    selectedArtistFilter = [artistName copy];
    [selectedAlbumFilter release];
    selectedAlbumFilter = nil;
    [self reloadUI];
}

- (void)clearDrilldown {
    [selectedAlbumFilter release]; selectedAlbumFilter = nil;
    [selectedArtistFilter release]; selectedArtistFilter = nil;
    [self reloadUI];
}

- (void)cycleSortMode:(id)sender {
    sortMode = (LMSortMode)((sortMode + 1) % 4);
    [self reloadUI];
}

- (void)searchSubmitted:(id)sender {
    [searchQuery release];
    searchQuery = [[searchField stringValue] copy];
    [self reloadUI];
}

- (void)searchTextDidChange:(NSNotification *)note {
    [searchQuery release];
    searchQuery = [[searchField stringValue] copy];
    [self reloadUI];
}

- (NSArray *)visibleTracks {
    NSArray *source = [library allTracks];
    if (activeSection == LMViewQueue) {
        source = playbackQueue;
    } else if (activeSection == LMViewPlaylist && activePlaylist) {
        source = [activePlaylist tracks];
    }
    NSArray *list = [library tracksMatchingQuery:searchQuery source:source sortMode:sortMode];
    if ([selectedAlbumFilter length]) {
        NSMutableArray *filtered = [NSMutableArray array];
        for (LMTrack *t in list) {
            if ([[t album] isEqualToString:selectedAlbumFilter]) [filtered addObject:t];
        }
        return filtered;
    }
    if ([selectedArtistFilter length]) {
        NSMutableArray *filtered = [NSMutableArray array];
        for (LMTrack *t in list) {
            if ([[t artist] isEqualToString:selectedArtistFilter]) [filtered addObject:t];
        }
        return filtered;
    }
    return list;
}

// ============================================================================
// Playback Controls
// ============================================================================

- (void)playTrack:(LMTrack *)track inContext:(NSArray *)contextTracks {
    if (!track) return;
    if ([contextTracks count] > 0) {
        [playbackQueue setArray:contextTracks];
    } else if (![playbackQueue containsObject:track]) {
        [playbackQueue addObject:track];
    }
    NSUInteger idx = [playbackQueue indexOfObject:track];
    queueIndex = (idx != NSNotFound) ? (NSInteger)idx : 0;
    [self selectTrack:track];

    NSString *err = nil;
    if (![engine loadTrack:track autoPlay:YES error:&err]) {
        [self showToast:err ?: @"Playback error"];
    }
    [self reloadUI];
}

- (void)playAllVisible:(id)sender {
    NSArray *list = [self visibleTracks];
    if ([list count] > 0) {
        [self playTrack:[list objectAtIndex:0] inContext:list];
    }
}

- (void)shuffleAllVisible:(id)sender {
    NSArray *list = [self visibleTracks];
    if (![list count]) return;
    shuffleEnabled = YES;
    NSUInteger pick = (NSUInteger)(rand() % [list count]);
    [self playTrack:[list objectAtIndex:pick] inContext:list];
}

- (void)togglePlayPause:(id)sender {
    if (![engine currentTrack]) {
        [self playAllVisible:sender];
        return;
    }
    [engine togglePlayPause];
    [self reloadUI];
}

- (void)stopPlayback:(id)sender {
    [engine stop];
    [self reloadUI];
}

- (void)previousTrack:(id)sender {
    if ([engine positionSeconds] > 3.0) {
        [engine seekToSeconds:0.0];
        [self reloadUI];
        return;
    }
    if (![playbackQueue count]) return;
    queueIndex = (queueIndex > 0) ? (queueIndex - 1) : ((NSInteger)[playbackQueue count] - 1);
    LMTrack *t = [playbackQueue objectAtIndex:(NSUInteger)queueIndex];
    [self selectTrack:t];
    [engine loadTrack:t autoPlay:YES error:NULL];
    [self reloadUI];
}

- (void)nextTrack:(id)sender {
    if (![playbackQueue count]) return;
    if (shuffleEnabled && [playbackQueue count] > 1) {
        NSInteger next = queueIndex;
        for (int tries = 0; tries < 6 && next == queueIndex; tries++) {
            next = rand() % (NSInteger)[playbackQueue count];
        }
        queueIndex = next;
    } else if (queueIndex + 1 < (NSInteger)[playbackQueue count]) {
        queueIndex++;
    } else if (repeatMode == LMRepeatAll) {
        queueIndex = 0;
    } else {
        [engine stop];
        [self reloadUI];
        return;
    }
    LMTrack *t = [playbackQueue objectAtIndex:(NSUInteger)queueIndex];
    [self selectTrack:t];
    [engine loadTrack:t autoPlay:YES error:NULL];
    [self reloadUI];
}

- (void)seekForward:(id)sender { [engine seekByDelta:5.0]; [transportView setNeedsDisplay:YES]; }
- (void)seekBackward:(id)sender { [engine seekByDelta:-5.0]; [transportView setNeedsDisplay:YES]; }

- (void)seekToFraction:(double)fraction {
    double dur = [engine durationSeconds];
    if (dur > 0.0) {
        [engine seekToSeconds:dur * fraction];
    }
}

- (void)toggleShuffle:(id)sender {
    shuffleEnabled = !shuffleEnabled;
    [self showToast:shuffleEnabled ? @"Shuffle enabled" : @"Shuffle off"];
    [transportView setNeedsDisplay:YES];
}

- (void)cycleRepeatMode:(id)sender {
    repeatMode = (LMRepeatMode)((repeatMode + 1) % 3);
    NSString *names[] = { @"Repeat off", @"Repeat all", @"Repeat one track" };
    [self showToast:names[repeatMode]];
    [transportView setNeedsDisplay:YES];
}

- (void)setVolumeLevel:(float)vol {
    if ([engine isMuted] && vol > 0.01f) [engine setMuted:NO];
    [engine setVolume:vol];
    [transportView setNeedsDisplay:YES];
}

- (void)volumeUp:(id)sender { [self setVolumeLevel:[engine volume] + 0.1f]; }
- (void)volumeDown:(id)sender { [self setVolumeLevel:[engine volume] - 0.1f]; }
- (void)toggleMute:(id)sender {
    [engine setMuted:![engine isMuted]];
    [transportView setNeedsDisplay:YES];
}

- (void)audioEngineDidChangeState:(LMAudioEngine *)eng {
    [self reloadUI];
}

- (void)audioEngineDidFinishTrack:(LMAudioEngine *)eng {
    if (repeatMode == LMRepeatOne && [eng currentTrack]) {
        [eng seekToSeconds:0.0];
        [eng play];
        [self reloadUI];
        return;
    }
    [self nextTrack:nil];
}

- (void)audioEngine:(LMAudioEngine *)eng didEncounterError:(NSString *)message {
    [self showToast:message];
}

// ============================================================================
// Library, Playlists & File Open
// ============================================================================

- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    NSString *ext = [[filename pathExtension] lowercaseString];
    if ([ext isEqualToString:@"m3u"] || [ext isEqualToString:@"m3u8"] || [ext isEqualToString:@"pls"]) {
        LMPlaylist *pl = [library importPlaylistFile:filename];
        if (pl) {
            [self selectPlaylist:pl];
            [self showToast:[NSString stringWithFormat:@"Imported playlist \"%@\"", [pl name]]];
            return YES;
        }
        return NO;
    }
    LMTrack *t = [library importSingleFile:filename];
    if (t) {
        [self playTrack:t inContext:[library allTracks]];
        return YES;
    }
    return NO;
}

- (void)importFolderPanel:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:NO];
    [panel setCanChooseDirectories:YES];
    [panel setAllowsMultipleSelection:NO];
    [panel setTitle:@"Import Music Folder"];
    if ([panel runModal] == NSOKButton) {
        NSString *dir = [panel filename];
        NSUInteger added = [library scanDirectory:dir];
        [self showToast:[NSString stringWithFormat:@"Imported %lu tracks from %@",
            (unsigned long)added, [dir lastPathComponent]]];
        [self reloadUI];
    }
}

- (void)openAudioFilePanel:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:YES];
    [panel setTitle:@"Open Audio Files"];
    NSArray *types = [NSArray arrayWithObjects:@"flac", @"ogg", @"oga", @"opus", @"mp3", @"wav", @"aif", @"aiff", nil];
    if ([panel runModalForTypes:types] == NSOKButton) {
        LMTrack *first = nil;
        for (NSString *f in [panel filenames]) {
            LMTrack *t = [library importSingleFile:f];
            if (t && !first) first = t;
        }
        if (first) [self playTrack:first inContext:[library allTracks]];
        [self reloadUI];
    }
}

- (void)importPlaylistPanel:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setTitle:@"Import Playlist (M3U / PLS)"];
    NSArray *types = [NSArray arrayWithObjects:@"m3u", @"m3u8", @"pls", nil];
    if ([panel runModalForTypes:types] == NSOKButton) {
        LMPlaylist *pl = [library importPlaylistFile:[panel filename]];
        if (pl) {
            [self selectPlaylist:pl];
            [self showToast:[NSString stringWithFormat:@"Imported \"%@\" (%lu tracks)",
                [pl name], (unsigned long)[[pl tracks] count]]];
        }
    }
}

- (void)exportPlaylistFormatPLS:(BOOL)isPLS {
    LMPlaylist *pl = activePlaylist;
    if (!pl) {
        pl = [[[LMPlaylist alloc] initWithName:@"Lumen Queue" filePath:nil] autorelease];
        for (LMTrack *t in [self visibleTracks]) [pl addTrack:t];
    }
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setRequiredFileType:isPLS ? @"pls" : @"m3u"];
    [panel setTitle:isPLS ? @"Export PLS Playlist" : @"Export M3U Playlist"];
    if ([panel runModalForDirectory:NSHomeDirectory()
                               file:[[pl name] stringByAppendingPathExtension:isPLS ? @"pls" : @"m3u"]] == NSOKButton) {
        BOOL ok = isPLS
            ? [LMPlaylistArchiver savePlaylist:pl toPLSFile:[panel filename] relativeToBase:NO]
            : [LMPlaylistArchiver savePlaylist:pl toM3UFile:[panel filename] relativeToBase:NO];
        [self showToast:ok ? @"Playlist exported" : @"Export failed"];
    }
}

- (void)exportActivePlaylistM3U:(id)sender { [self exportPlaylistFormatPLS:NO]; }
- (void)exportActivePlaylistPLS:(id)sender { [self exportPlaylistFormatPLS:YES]; }

- (void)showNewPlaylistPrompt:(id)sender {
    newPlaylistBarVisible = YES;
    [newPlaylistBar setHidden:NO];
    [newPlaylistField setStringValue:@""];
    [self layoutViews];
    [window makeFirstResponder:newPlaylistField];
}

- (void)confirmNewPlaylist:(id)sender {
    NSString *name = [newPlaylistField stringValue];
    LMPlaylist *pl = [library createPlaylistNamed:name];
    if (selectedTrack) {
        [pl addTrack:selectedTrack];
        [library persistPlaylist:pl];
    }
    newPlaylistBarVisible = NO;
    [newPlaylistBar setHidden:YES];
    [self selectPlaylist:pl];
    [self showToast:[NSString stringWithFormat:@"Created playlist \"%@\"", [pl name]]];
}

- (void)cancelNewPlaylist:(id)sender {
    newPlaylistBarVisible = NO;
    [newPlaylistBar setHidden:YES];
    [self layoutViews];
}

- (void)addTrackToActiveOrFirstPlaylist:(LMTrack *)track {
    if (!track) return;
    LMPlaylist *targetPl = activePlaylist;
    if (!targetPl) {
        NSArray *pls = [library playlists];
        if ([pls count] > 0) targetPl = [pls objectAtIndex:0];
        else targetPl = [library createPlaylistNamed:@"Favorites"];
    }
    [targetPl addTrack:track];
    [library persistPlaylist:targetPl];
    [self showToast:[NSString stringWithFormat:@"Added to \"%@\"", [targetPl name]]];
    [sidebarView setNeedsDisplay:YES];
}

- (void)toggleFavoriteTrack:(LMTrack *)track {
    if (!track) return;
    [track setFavorite:![track isFavorite]];
    [stageView setNeedsDisplay:YES];
}

- (void)rescanLibrary:(id)sender {
    NSUInteger added = 0;
    NSArray *roots = [[[library libraryRoots] copy] autorelease];
    for (NSString *root in roots) {
        added += [library scanDirectory:root];
    }
    [self showToast:[NSString stringWithFormat:@"Library rescanned (%lu new)", (unsigned long)added]];
    [self reloadUI];
}

// ============================================================================
// Inspector
// ============================================================================

- (void)populateInspectorFields {
    LMTrack *t = selectedTrack ?: [engine currentTrack];
    [inspTitleField setStringValue:t ? ([t title] ?: @"") : @""];
    [inspArtistField setStringValue:t ? ([t artist] ?: @"") : @""];
    [inspAlbumField setStringValue:t ? ([t album] ?: @"") : @""];
    [inspGenreField setStringValue:t ? ([t genre] ?: @"") : @""];
    [inspYearField setStringValue:(t && [t year] > 0) ? [NSString stringWithFormat:@"%ld", (long)[t year]] : @""];
    [inspTrackField setStringValue:(t && [t trackNumber] > 0) ? [NSString stringWithFormat:@"%ld", (long)[t trackNumber]] : @""];
}

- (void)selectTrack:(LMTrack *)track {
    [track retain];
    [selectedTrack release];
    selectedTrack = track;
    [inspectorStatus release];
    inspectorStatus = nil;
    [self populateInspectorFields];
    [stageView setNeedsDisplay:YES];
    [inspectorView setNeedsDisplay:YES];
}

- (void)toggleInspector:(id)sender {
    inspectorVisible = !inspectorVisible;
    [inspectorView setHidden:!inspectorVisible];
    [self populateInspectorFields];
    [self reloadUI];
}

- (void)focusSearch:(id)sender {
    [window makeFirstResponder:searchField];
}

- (void)saveInspectorMetadata:(id)sender {
    LMTrack *t = selectedTrack ?: [engine currentTrack];
    if (!t) return;
    [t setTitle:[inspTitleField stringValue]];
    [t setArtist:[inspArtistField stringValue]];
    [t setAlbum:[inspAlbumField stringValue]];
    [t setGenre:[inspGenreField stringValue]];
    [t setYear:[[inspYearField stringValue] integerValue]];
    [t setTrackNumber:[[inspTrackField stringValue] integerValue]];

    NSString *err = nil;
    BOOL ok = [t saveMetadataError:&err];
    [inspectorStatus release];
    inspectorStatus = [(ok ? @"Saved tags to file via TagLib" : (err ?: @"Save failed")) copy];
    [self showToast:inspectorStatus];
    [self reloadUI];
}

// Accessors
- (LMLibraryStore *)library { return library; }
- (LMAudioEngine *)engine { return engine; }
- (LMViewSection)activeSection { return activeSection; }
- (LMPlaylist *)activePlaylist { return activePlaylist; }
- (NSString *)selectedAlbumFilter { return selectedAlbumFilter; }
- (NSString *)selectedArtistFilter { return selectedArtistFilter; }
- (LMSortMode)sortMode { return sortMode; }
- (NSArray *)playbackQueue { return playbackQueue; }
- (LMTrack *)selectedTrack { return selectedTrack; }
- (BOOL)isShuffleEnabled { return shuffleEnabled; }
- (LMRepeatMode)repeatMode { return repeatMode; }
- (BOOL)isInspectorVisible { return inspectorVisible; }
- (NSString *)inspectorStatus { return inspectorStatus; }
- (NSString *)statusToast { return statusToast; }
- (NSUInteger)animTick { return animTick; }

@end
