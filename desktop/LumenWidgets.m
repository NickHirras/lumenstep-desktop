// SPDX-License-Identifier: GPL-2.0-or-later
// LumenWidgets: standalone native GNUstep AppKit / LumenKit Wayland widget host
// (per-widget BOTTOM / OVERLAY layer surfaces) + Browse & Create My Widget Studio.
#define _GNU_SOURCE
#import "../kit/LumenUtility.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenSidebar.inc"
#import "../kit/LumenIcons.h"
#import "../kit/LumenChart.h"
#import "../kit/LumenChoice.h"
#import "../kit/LumenMenu.h"
#import "../kit/LumenPhoto.h"
#import "../kit/LumenScroll.inc"
#import "../kit/LumenProgress.inc"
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

static CGFloat wNum(NSArray *list, NSUInteger index) {
    id value = index < [list count] ? [list objectAtIndex:index] : nil;
    return [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : 0.0;
}

// Strokes the unit-square drawing the broker sends with a symbol, such as a weather condition.
// widgets.py paints previews from the same description. Angles are degrees and grow clockwise.
static void wDrawGlyph(NSArray *glyph, NSRect r, NSColor *color) {
    CGFloat size = MIN(NSWidth(r), NSHeight(r)), x = NSMinX(r), y = NSMinY(r);
    [NSGraphicsContext saveGraphicsState];
    [color set];
    for (NSArray *op in glyph) {
        if (![op isKindOfClass:[NSArray class]] || [op count] < 3) continue;
        NSString *kind = [[op objectAtIndex:0] description];
        NSBezierPath *path = [NSBezierPath bezierPath];
        [path setLineWidth:MAX(1.5, size * 0.075)];
        [path setLineCapStyle:NSRoundLineCapStyle];
        [path setLineJoinStyle:NSRoundLineJoinStyle];
        if ([kind isEqualToString:@"c"] || [kind isEqualToString:@"d"]) {
            CGFloat rad = wNum(op, 3) * size;
            [path appendBezierPathWithOvalInRect:NSMakeRect(x + wNum(op, 1) * size - rad, y + wNum(op, 2) * size - rad,
                                                            rad * 2, rad * 2)];
            if ([kind isEqualToString:@"d"]) [path fill];
            else [path stroke];
        } else if ([kind isEqualToString:@"l"]) {
            [path moveToPoint:NSMakePoint(x + wNum(op, 1) * size, y + wNum(op, 2) * size)];
            [path lineToPoint:NSMakePoint(x + wNum(op, 3) * size, y + wNum(op, 4) * size)];
            [path stroke];
        } else if ([kind isEqualToString:@"p"]) {
            NSArray *segments = [op objectAtIndex:2];
            if (![segments isKindOfClass:[NSArray class]]) continue;
            for (NSArray *seg in segments) {
                if (![seg isKindOfClass:[NSArray class]] || [seg count] < 3) continue;
                NSString *step = [[seg objectAtIndex:0] description];
                NSPoint at = NSMakePoint(x + wNum(seg, 1) * size, y + wNum(seg, 2) * size);
                if ([step isEqualToString:@"a"]) {
                    // This view is flipped, so a growing angle already turns clockwise on screen.
                    [path appendBezierPathWithArcWithCenter:at radius:wNum(seg, 3) * size
                                                 startAngle:wNum(seg, 4) endAngle:wNum(seg, 5)
                                                  clockwise:(wNum(seg, 5) < wNum(seg, 4))];
                } else if ([step isEqualToString:@"m"]) {
                    [path moveToPoint:at];
                } else {
                    [path lineToPoint:at];
                }
            }
            if (wNum(op, 1) != 0) [path closePath];
            [path stroke];
        }
    }
    [NSGraphicsContext restoreGraphicsState];
}

// Small decode cache for base64 app icons sent by the broker.
static NSImage *wDecodeIconB64(NSString *b64) {
    static NSMutableDictionary *cache = nil;
    if (![b64 isKindOfClass:[NSString class]] || ![b64 length]) return nil;
    NSString *key = [b64 length] > 96
        ? [NSString stringWithFormat:@"%lu:%@:%@", (unsigned long)[b64 length],
           [b64 substringToIndex:32], [b64 substringFromIndex:[b64 length] - 32]]
        : b64;
    id hit = [cache objectForKey:key];
    if (!hit) {
        if (!cache) cache = [NSMutableDictionary new];
        if ([cache count] >= 128) [cache removeAllObjects];
        NSData *data = [[[NSData alloc] initWithBase64EncodedString:b64 options:0] autorelease];
        hit = data ? ([[[NSImage alloc] initWithData:data] autorelease] ?: (id)[NSNull null]) : (id)[NSNull null];
        [cache setObject:hit forKey:key];
    }
    return [hit isKindOfClass:[NSImage class]] ? hit : nil;
}

static void wDrawRoundedMonogram(NSString *title, NSRect r, LMPalette pal) {
    NSBezierPath *tile = [NSBezierPath bezierPathWithRoundedRect:r xRadius:11 yRadius:11];
    [LMRawColor(pal.accentSoft) setFill];
    [tile fill];
    [LMRawColor(pal.accentBorder) setStroke];
    [tile setLineWidth:1.0];
    [tile stroke];
    NSString *letter = [title length] ? [[title substringToIndex:1] uppercaseString] : @"A";
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(MAX(10, NSHeight(r) * 0.45), 600), NSFontAttributeName,
        LMRawColor(pal.accentText), NSForegroundColorAttributeName, nil];
    NSSize sz = [letter sizeWithAttributes:attrs];
    [letter drawAtPoint:NSMakePoint(round(NSMidX(r) - sz.width * 0.5), round(NSMidY(r) - sz.height * 0.5))
         withAttributes:attrs];
}

static void wDrawPillLabel(NSString *text, CGFloat centerX, CGFloat topY, CGFloat maxWidth, LMPalette pal) {
    if (![text length] || maxWidth <= 8) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(10.5, 500), NSFontAttributeName,
        LMRawColor(pal.ink), NSForegroundColorAttributeName, nil];
    NSString *fit = LMFit(text, maxWidth - 8.0, attrs);
    NSSize sz = [fit sizeWithAttributes:attrs];
    CGFloat pw = MIN(maxWidth, ceil(sz.width) + 8.0);
    CGFloat ph = 16.0;
    NSRect pill = NSMakeRect(round(centerX - pw * 0.5), round(topY), pw, ph);
    NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:ph * 0.5 yRadius:ph * 0.5];
    [[LMRawColor(pal.controlBg) colorWithAlphaComponent:0.84] setFill];
    [bp fill];
    [[LMRawColor(pal.border) colorWithAlphaComponent:0.45] setStroke];
    [bp setLineWidth:0.75];
    [bp stroke];
    [fit drawAtPoint:NSMakePoint(round(NSMidX(pill) - sz.width * 0.5), round(NSMidY(pill) - sz.height * 0.5))
      withAttributes:attrs];
}

static void wDrawClockFace(NSDictionary *node, LMPalette pal) {
    NSRect fr = wFrame(node);
    CGFloat x = fr.origin.x, y = fr.origin.y, w = fr.size.width, h = fr.size.height;
    NSString *style = wStr(node, @"style");
    if (![style length]) style = @"scallop";
    NSColor *accent = wToneColor(wStr(node, @"tone"), pal);
    NSColor *ink = LMRawColor(pal.ink);
    NSColor *muted = LMRawColor(pal.muted);

    if ([style isEqualToString:@"stacked"]) {
        CGFloat cx = x + w * 0.5, mid = y + h * 0.5;
        NSString *ht = wStr(node, @"hourText"); if (![ht length]) ht = @"12";
        NSString *mt = wStr(node, @"minuteText"); if (![mt length]) mt = @"00";
        CGFloat dsize = MAX(24.0, MIN(52.0, h * 0.38));
        wDrawTabular(ht, cx, mid - dsize * 0.44, w, 0.5, dsize, 600, ink);
        wDrawTabular(mt, cx, mid + dsize * 0.44, w, 0.5, dsize, 600, accent);
        NSString *dateLbl = wStr(node, @"dateLabel");
        if ([dateLbl length]) {
            wDrawTabular(dateLbl, x + w - 2.0, y + 8.0, w * 0.6, 1.0, 11.0, 500, muted);
        }
        return;
    }

    CGFloat cx = x + w * 0.5, cy = y + h * 0.5;
    CGFloat rad = MAX(20.0, MIN(w, h) * 0.46);
    if ([style isEqualToString:@"scallop"]) {
        NSBezierPath *face = [NSBezierPath bezierPath];
        const int steps = 96;
        for (int i = 0; i <= steps; i++) {
            double ang = ((double)i / (double)steps) * (2.0 * M_PI);
            double r = rad * (0.93 + 0.07 * cos(12.0 * ang));
            NSPoint pt = NSMakePoint(cx + r * cos(ang), cy + r * sin(ang));
            if (i == 0) [face moveToPoint:pt];
            else [face lineToPoint:pt];
        }
        [face closePath];
        [[accent colorWithAlphaComponent:0.16] setFill];
        [face fill];
        [[accent colorWithAlphaComponent:0.45] setStroke];
        [face setLineWidth:1.2];
        [face stroke];
    } else {
        NSBezierPath *disc = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - rad, cy - rad, rad * 2, rad * 2)];
        [LMRawColor(pal.controlBg) setFill];
        [disc fill];
        [LMRawColor(pal.outline) setStroke];
        [disc setLineWidth:1.4];
        [disc stroke];
        for (int idx = 0; idx < 12; idx++) {
            double ang = idx * (2.0 * M_PI / 12.0) - M_PI * 0.5;
            BOOL major = (idx % 3 == 0);
            double rIn = rad * (major ? 0.76 : 0.84);
            NSBezierPath *tick = [NSBezierPath bezierPath];
            [tick moveToPoint:NSMakePoint(cx + rIn * cos(ang), cy + rIn * sin(ang))];
            [tick lineToPoint:NSMakePoint(cx + rad * 0.92 * cos(ang), cy + rad * 0.92 * sin(ang))];
            [(major ? ink : muted) setStroke];
            [tick setLineWidth:(major ? 2.0 : 1.2)];
            [tick stroke];
        }
    }

    double hourVal = fmod([node objectForKey:@"hour"] ? wDouble(node, @"hour") : 10.0, 12.0) +
                     ([node objectForKey:@"minute"] ? wDouble(node, @"minute") : 10.0) / 60.0;
    double minVal = [node objectForKey:@"minute"] ? wDouble(node, @"minute") : 10.0;
    double hAng = hourVal * (2.0 * M_PI / 12.0) - M_PI * 0.5;
    double mAng = minVal * (2.0 * M_PI / 60.0) - M_PI * 0.5;

    BOOL isScallop = [style isEqualToString:@"scallop"];
    NSBezierPath *hHand = [NSBezierPath bezierPath];
    [hHand moveToPoint:NSMakePoint(cx, cy)];
    [hHand lineToPoint:NSMakePoint(cx + rad * 0.50 * cos(hAng), cy + rad * 0.50 * sin(hAng))];
    [hHand setLineCapStyle:NSRoundLineCapStyle];
    [hHand setLineWidth:(isScallop ? MAX(3.0, rad * 0.11) : MAX(2.2, rad * 0.07))];
    [ink setStroke];
    [hHand stroke];

    NSBezierPath *mHand = [NSBezierPath bezierPath];
    [mHand moveToPoint:NSMakePoint(cx, cy)];
    [mHand lineToPoint:NSMakePoint(cx + rad * 0.72 * cos(mAng), cy + rad * 0.72 * sin(mAng))];
    [mHand setLineCapStyle:NSRoundLineCapStyle];
    [mHand setLineWidth:(isScallop ? MAX(2.4, rad * 0.08) : MAX(1.8, rad * 0.05))];
    [accent setStroke];
    [mHand stroke];

    id secObj = [node objectForKey:@"second"];
    if ([secObj isKindOfClass:[NSNumber class]]) {
        double secVal = [secObj doubleValue];
        double sAng = secVal * (2.0 * M_PI / 60.0) - M_PI * 0.5;
        NSBezierPath *sHand = [NSBezierPath bezierPath];
        [sHand moveToPoint:NSMakePoint(cx - rad * 0.22 * cos(sAng), cy - rad * 0.22 * sin(sAng))];
        [sHand lineToPoint:NSMakePoint(cx + rad * 0.78 * cos(sAng), cy + rad * 0.78 * sin(sAng))];
        [sHand setLineCapStyle:NSRoundLineCapStyle];
        [sHand setLineWidth:1.2];
        [accent setStroke];
        [sHand stroke];
    }

    CGFloat capR = MAX(3.0, rad * 0.08);
    [ink setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - capR, cy - capR, capR * 2, capR * 2)] fill];
}

static void wDrawCalendarGrid(NSDictionary *node, LMPalette pal) {
    NSRect fr = wFrame(node);
    CGFloat x = fr.origin.x, y = fr.origin.y, w = fr.size.width, h = fr.size.height;
    wDrawTabular(wStr(node, @"monthTitle"), x, y + 8.0, w, 0.0, 12.0, 600, LMRawColor(pal.ink));
    NSArray *weekdays = wArr(node, @"weekdays");
    if ([weekdays count] < 7) weekdays = [NSArray arrayWithObjects:@"Su", @"Mo", @"Tu", @"We", @"Th", @"Fr", @"Sa", nil];
    CGFloat colW = w / 7.0;
    for (NSUInteger c = 0; c < 7; c++) {
        wDrawTabular([[weekdays objectAtIndex:c] description], x + (c + 0.5) * colW, y + 24.0, colW, 0.5,
                     10.0, 400, LMRawColor(pal.muted));
    }
    NSArray *cells = wArr(node, @"cells");
    CGFloat rowTop = y + 34.0;
    CGFloat rowH = MAX(14.0, (h - 34.0) / 6.0);
    NSUInteger limit = MIN([cells count], 42);
    for (NSUInteger idx = 0; idx < limit; idx++) {
        NSDictionary *cell = [cells objectAtIndex:idx];
        if (![cell isKindOfClass:[NSDictionary class]]) continue;
        NSUInteger rIdx = idx / 7, cIdx = idx % 7;
        CGFloat cx = x + (cIdx + 0.5) * colW;
        CGFloat cy = rowTop + (rIdx + 0.5) * rowH;
        BOOL isToday = wBool(cell, @"isToday");
        BOOL inMonth = [cell objectForKey:@"inMonth"] ? wBool(cell, @"inMonth") : YES;
        if (isToday) {
            CGFloat rad = MIN(colW, rowH) * 0.44;
            [LMRawColor(pal.accentFill) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - rad, cy - rad, rad * 2, rad * 2)] fill];
        }
        NSColor *dayCol = isToday ? LMRawColor(pal.onAccent) : (inMonth ? LMRawColor(pal.ink) : LMRawColor(pal.muted));
        wDrawTabular(wStr(cell, @"day"), cx, cy, colW, 0.5, 10.5, isToday ? 600 : 400, dayCol);
        if (wBool(cell, @"hasEvents") && !isToday) {
            [LMRawColor(pal.accentText) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 1.8, cy + rowH * 0.36 - 1.8, 3.6, 3.6)] fill];
        }
    }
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

@interface WidgetBrokerClient : NSObject <RunLoopEvents> {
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

@class WidgetCardView, WidgetDragPreviewWindow, WidgetLayerWindow, WidgetGroupPopoverWindow, WidgetWorkspaceStripWindow, StudioRootView;

@interface NSView (WidgetStudioMotion)
- (BOOL)advancePreviewSpringsAt:(NSTimeInterval)now;
@end

@interface WidgetAppController : NSObject {
@public
    NSDictionary *latestState;
    NSMutableDictionary *surfaceWindows; // key -> WidgetLayerWindow
    NSWindow *peekBarWindow;
    LMWindow *studioWindow;
    NSTimer *socketTimer;
    NSTimer *motionTimer;        // 60 Hz only while at least one spring is moving
    BOOL currentPeekMode;
    NSString *selectedCategory;
    NSString *searchQuery;
    NSWindow *snapGhostWindow;   // BOTTOM, click-through, shown only while a card is dragged
    NSSize snapGhostSize;
    NSString *snapGhostOutput;
    WidgetCardView *draggedCard; // the card holding the pointer, until its drop is settled
    WidgetDragPreviewWindow *dragPreview;         // click-through copy that follows the pointer
    WidgetDragPreviewWindow *retiringDragPreview; // stays on the last display until the next one paints
    NSString *dragLastSentKey;
    NSPoint dragLastPointerLocal;
    NSString *chosenPlacement;   // display picked in the studio, or nil to follow the display in use
    NSMutableDictionary *wallpaperDropWindows; // output -> TOP window, only while an eligible drag is in flight
    NSArray *reportedOutputs;    // connectors the broker last heard about
    BOOL quitDeferred;
    WidgetGroupPopoverWindow *groupPopoverWindow;
    NSString *focusGroupNameID;
    WidgetWorkspaceStripWindow *workspaceStripWindow;
    NSString *workspaceStripOutput;
    NSInteger workspaceHoverSlot; // -1 none, 0..N-1 desk, count == +New
    NSTimeInterval workspaceHoverStart;
    BOOL workspaceHoverSwitched;
    int edgeDwellDir;             // -1 left, 0 none, +1 right
    NSTimeInterval edgeDwellStart;
    NSTimeInterval edgeDwellLastFire;
}
- (void)applyBrokerState:(NSDictionary *)state;
- (void)openCardMenuAt:(NSPoint)point output:(NSString *)output;
- (void)quitForIdle;
- (void)openStudioInMode:(NSString *)mode widgetID:(NSString *)wid;
- (void)beginCardDrag:(WidgetCardView *)card;
- (void)moveCardDragToOutput:(NSString *)output x:(int)x y:(int)y snap:(NSPoint)snap pointerLocal:(NSPoint)ptr global:(NSPoint)global;
- (void)dragPreviewPainted:(WidgetDragPreviewWindow *)preview;
- (void)endCardDrag;
- (void)ensureMotionTimer;
- (void)requestRenameForGroup:(NSString *)groupID;
- (NSInteger)workspaceDropTargetForGlobal:(NSPoint)global output:(NSString *)output;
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
        [[NSRunLoop currentRunLoop] removeEvent:(void *)(intptr_t)sockFD type:ET_RDESC
                                        forMode:NSDefaultRunLoopMode all:YES];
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
    // The socket says when there is something to read, so cards at rest wake nothing.
    [[NSRunLoop currentRunLoop] addEvent:(void *)(intptr_t)fd type:ET_RDESC watcher:self
                                 forMode:NSDefaultRunLoopMode];
    return YES;
}
- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode {
    [self pollIncoming];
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
        // Upright and no larger than the largest card on a dense display. A damaged file is no picture.
        hit = LMPhotoMake([NSData dataWithContentsOfFile:path], 1600, NULL) ?: (id)[NSNull null];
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
    NSTextField *pairedTextField;
    NSString *pairedStateKey;
    BOOL clearPairedOnSubmit;
}
@end
@implementation WidgetActionButton
- (void)dealloc {
    [widgetID release];
    [actionName release];
    [actionArgs release];
    [pairedStateKey release];
    [super dealloc];
}
@end

static NSColor *wBlendColors(NSColor *a, NSColor *b, CGFloat t) {
    CGFloat f = MAX(0.0, MIN(1.0, t));
    NSColor *ca = [a colorUsingColorSpaceName:NSCalibratedRGBColorSpace] ?: a;
    NSColor *cb = [b colorUsingColorSpaceName:NSCalibratedRGBColorSpace] ?: b;
    return [NSColor colorWithCalibratedRed:[ca redComponent] * (1.0 - f) + [cb redComponent] * f
                                     green:[ca greenComponent] * (1.0 - f) + [cb greenComponent] * f
                                      blue:[ca blueComponent] * (1.0 - f) + [cb blueComponent] * f
                                     alpha:[ca alphaComponent] * (1.0 - f) + [cb alphaComponent] * f];
}

@interface WidgetToggleControl : NSControl {
@public
    NSString *widgetID;
    NSString *actionName;
    NSDictionary *actionArgs;
    NSString *label;
    NSString *toggleStyle;
    id toggleTarget;
    SEL toggleAction;
    BOOL checked;
    BOOL hovered;
    BOOL pressed;
    LMSpring thumbSpring;
    BOOL springInitialized;
    NSTrackingRectTag trackingTag;
}
- (void)setCheckedState:(BOOL)state animated:(BOOL)anim;
- (BOOL)advanceSpringAt:(NSTimeInterval)now;
@end

@implementation WidgetToggleControl
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        toggleStyle = [@"switch" copy];
        thumbSpring = (LMSpring){.value = 0.0, .destination = 0.0, .spec = LMSpringSpatialFast, .quantum = 0.005};
    }
    return self;
}
- (void)dealloc {
    if (trackingTag && [self window]) [self removeTrackingRect:trackingTag];
    [widgetID release];
    [actionName release];
    [actionArgs release];
    [label release];
    [toggleStyle release];
    [super dealloc];
}
- (void)setCheckedState:(BOOL)state animated:(BOOL)anim {
    checked = state;
    double target = state ? 1.0 : 0.0;
    if (!springInitialized) {
        thumbSpring = (LMSpring){.value = target, .destination = target, .spec = LMSpringSpatialFast, .quantum = 0.005};
        springInitialized = YES;
    } else if (fabs(thumbSpring.destination - target) > 0.001) {
        LMSpringTargetSpec(&thumbSpring, target, LMMotionNow(), LMSpringSpatialFast, !anim || LMReducedMotion());
        if (anim && !LMReducedMotion()) [(WidgetAppController *)[NSApp delegate] ensureMotionTimer];
    }
    [self setNeedsDisplay:YES];
}
- (BOOL)advanceSpringAt:(NSTimeInterval)now {
    if (!springInitialized) return NO;
    BOOL moving = LMSpringAdvance(&thumbSpring, now);
    if (moving) [self setNeedsDisplay:YES];
    return moving;
}
- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow && trackingTag) {
        [self removeTrackingRect:trackingTag];
        trackingTag = 0;
    }
    [super viewWillMoveToWindow:newWindow];
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (trackingTag) { [self removeTrackingRect:trackingTag]; trackingTag = 0; }
    if ([self window] && !NSIsEmptyRect([self bounds])) {
        trackingTag = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
    }
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (trackingTag) { [self removeTrackingRect:trackingTag]; trackingTag = 0; }
    if ([self window] && !NSIsEmptyRect([self bounds])) {
        trackingTag = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
    }
}
- (void)mouseEntered:(NSEvent *)event { (void)event; hovered = YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)event { (void)event; hovered = NO; [self setNeedsDisplay:YES]; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return [super becomeFirstResponder]; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return [super resignFirstResponder]; }
- (void)setTarget:(id)t { toggleTarget = t; }
- (id)target { return toggleTarget; }
- (void)setAction:(SEL)a { toggleAction = a; }
- (SEL)action { return toggleAction; }
- (void)triggerToggle {
    [self setCheckedState:!checked animated:YES];
    if (toggleTarget && toggleAction) {
        [NSApp sendAction:toggleAction to:toggleTarget from:self];
    }
}
- (void)mouseDown:(NSEvent *)event {
    (void)event;
    pressed = YES;
    [self setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    BOOL inside = NSPointInRect(pt, [self bounds]);
    pressed = NO;
    if (inside) [self triggerToggle];
    else [self setNeedsDisplay:YES];
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    if ([chars isEqualToString:@" "] || [chars isEqualToString:@"\r"] || [chars isEqualToString:@"\n"]) {
        [self triggerToggle];
        return;
    }
    [super keyDown:event];
}
- (NSString *)accessibilityRole { return NSAccessibilityCheckBoxRole; }
- (NSString *)accessibilityLabel { return [label length] ? label : @"Toggle"; }
- (id)accessibilityValue { return [NSNumber numberWithBool:checked]; }
- (BOOL)accessibilityPerformPress { [self triggerToggle]; return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    LMPalette pal = LMPaletteCurrent();
    NSRect b = [self bounds];
    double p = MAX(0.0, MIN(1.0, thumbSpring.value));
    BOOL focused = ([[self window] isKeyWindow] && [[self window] firstResponder] == self);

    if ([toggleStyle isEqualToString:@"pill"]) {
        NSRect face = NSInsetRect(b, 1.5, 1.5);
        CGFloat r = MIN((CGFloat)LMRadiusButton, NSHeight(face) * 0.5);
        NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:face xRadius:r yRadius:r];
        NSColor *bg = wBlendColors(LMRawColor(pal.buttonBg), LMRawColor(pal.accentFill), p);
        [bg setFill];
        [pill fill];
        [LMRawColor(focused ? pal.accentFocus : (checked ? pal.accentBorder : pal.buttonBorder)) setStroke];
        [pill setLineWidth:(focused ? LMStrokeFocus : 1.0)];
        [pill stroke];
        NSColor *ink = wBlendColors(LMRawColor(pal.ink), LMRawColor(pal.onAccent), p);
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(12.5, 500), NSFontAttributeName, ink, NSForegroundColorAttributeName, nil];
        NSString *text = LMFit(label ?: @"", MAX(12, NSWidth(face) - 16), attrs);
        NSSize sz = [text sizeWithAttributes:attrs];
        [text drawAtPoint:NSMakePoint(round(NSMidX(face) - sz.width * 0.5), round(NSMidY(face) - sz.height * 0.5))
           withAttributes:attrs];
        return;
    }

    CGFloat swW = MIN((CGFloat)LMSizeSwitchWidth, NSWidth(b));
    CGFloat swH = MIN((CGFloat)LMSizeSwitchHeight, NSHeight(b));
    BOOL hasLabel = [label length] > 0 && NSWidth(b) > swW + 16.0;
    CGFloat swX = hasLabel ? (NSMaxX(b) - swW - 2.0) : round((NSWidth(b) - swW) * 0.5);
    CGFloat swY = round((NSHeight(b) - swH) * 0.5);
    NSRect track = NSMakeRect(swX, swY, swW, swH);

    if (hasLabel) {
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(12.5, 500), NSFontAttributeName,
            LMRawColor(pal.ink), NSForegroundColorAttributeName, nil];
        CGFloat maxLW = MAX(16.0, swX - 8.0);
        NSString *fit = LMFit(label, maxLW, attrs);
        NSSize lsz = [fit sizeWithAttributes:attrs];
        [fit drawAtPoint:NSMakePoint(2.0, round(NSMidY(b) - lsz.height * 0.5)) withAttributes:attrs];
    }

    CGFloat trR = swH * 0.5;
    NSBezierPath *trackPath = [NSBezierPath bezierPathWithRoundedRect:track xRadius:trR yRadius:trR];
    [wBlendColors(wTrackColor(pal), LMRawColor(pal.accentFill), p) setFill];
    [trackPath fill];
    if (hovered && !pressed) {
        [[LMRawColor(pal.ink) colorWithAlphaComponent:0.06] setFill];
        [trackPath fill];
    }
    if (focused) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(track, -2.0, -2.0)
                                                           xRadius:trR + 2.0 yRadius:trR + 2.0];
        [LMRawColor(pal.accentFocus) setStroke];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }

    CGFloat pad = 3.0;
    CGFloat knobD = MAX(10.0, swH - pad * 2.0);
    CGFloat stretch = pressed ? 3.0 : 0.0;
    CGFloat travel = MAX(0.0, swW - pad * 2.0 - knobD - stretch);
    CGFloat kx = swX + pad + travel * p;
    NSRect knob = NSMakeRect(kx, swY + pad, knobD + stretch, knobD);
    NSBezierPath *knobPath = [NSBezierPath bezierPathWithRoundedRect:knob xRadius:knobD * 0.5 yRadius:knobD * 0.5];
    [[NSColor whiteColor] setFill];
    [knobPath fill];
}
@end

@interface WidgetInlineTextField : NSTextField {
@public
    NSString *widgetID;
    NSString *actionName;
    NSDictionary *actionArgs;
    NSString *stateKey;
    BOOL clearOnSubmit;
    BOOL isDraft;
    NSInteger maxLength;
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

// A key for the widget's data source. What is typed is hidden, sent once to the broker for the
// keyring and never shown again: the field comes back empty and says the key is saved.
@interface WidgetSecretField : NSSecureTextField {
@public
    NSString *widgetID;
    NSString *settingKey;
    BOOL isDraft;
}
@end
@implementation WidgetSecretField
- (void)dealloc {
    [widgetID release];
    [settingKey release];
    [super dealloc];
}
// A secure field draws only its dots, so the hint is drawn here while the field is empty and idle.
- (void)drawRect:(NSRect)rect {
    [super drawRect:rect];
    NSString *hint = [[self cell] placeholderString];
    if (![hint length] || [[self stringValue] length] || [self currentEditor]) return;
    NSMutableParagraphStyle *style = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [style setLineBreakMode:NSLineBreakByTruncatingTail];
    // The cell keeps a fixed-pitch font for its dots. The hint reads like the other fields on the card.
    NSFont *font = LMFontWeight([[self font] pointSize], 400);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:font, NSFontAttributeName,
        LMRawColor(LMPaletteCurrent().muted), NSForegroundColorAttributeName, style, NSParagraphStyleAttributeName, nil];
    NSRect inside = [[self cell] titleRectForBounds:[self bounds]];
    CGFloat lineH = ceil([hint sizeWithAttributes:attrs].height);
    [hint drawInRect:NSMakeRect(NSMinX(inside), floor(NSMidY(inside) - lineH / 2), NSWidth(inside), lineH) withAttributes:attrs];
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
    BOOL isAppHovering;
    BOOL isAppPressed;
    NSTrackingRectTag hoverTracking;
    NSPoint dragGrabOffset;      // where the pointer holds the card
    NSPoint dragStartGlobal;
    NSString *dragTargetOutput;
    NSPoint dragTargetSnap;
    NSPoint dragCurrentPos;
    NSString *dropAction;
    NSDictionary *dropArgs;
    WidgetApertureOverlayView *apertureOverlay;
    unsigned int formPaletteKey;  // the palette and size the settings form was built for
    NSSize formSize;
    LMSpring morphSpring;
    BOOL morphInitialized;
    NSString *lastCarouselKey;
    NSInteger lastCarouselPage;
    LMSpring carouselOffsetSpring;
    LMSpring carouselAlphaSpring;
    BOOL carouselSpringInitialized;
    NSPoint menuPoint;            // where the menu opened, for the lists it leads to
    BOOL menuFromKeyboard;
}
- (NSString *)itemKind;
- (NSMenuItem *)addTo:(NSMenu *)menu title:(NSString *)title action:(SEL)action value:(id)value on:(BOOL)on;
- (void)addList:(NSMenu *)list to:(NSMenu *)menu;
- (void)openMenu:(NSMenu *)menu at:(NSPoint)point fromKeyboard:(BOOL)keyboard;
- (BOOL)isLauncherTile;
- (void)configureWithModel:(NSDictionary *)model draft:(BOOL)draft peek:(BOOL)peek;
- (void)setCardLifted:(BOOL)lifted;
- (BOOL)advanceCardSpringsAt:(NSTimeInterval)now;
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
    int renderedX, renderedY;
    LMSpring springX, springY;
    BOOL springsReady;
    BOOL keyboardEnabled;   // Quick Peek, or a card showing its back: a click may give it the keyboard.
    BOOL tempInlineKeyboard; // An inline textInput field is actively editing.
    BOOL surfaceClosed; // The compositor closed it, usually because its display left.
}
- (id)initForWidget:(NSDictionary *)model layer:(unsigned)layer peek:(BOOL)peek;
- (void)updatePositionX:(int)x y:(int)y keyboard:(BOOL)kb;
- (void)updatePositionX:(int)x y:(int)y keyboard:(BOOL)kb animated:(BOOL)animated;
- (void)setInlineKeyboard:(BOOL)on;
- (void)seedSpringX:(double)x y:(double)y;
- (BOOL)advanceSpringsAt:(NSTimeInterval)now;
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

    // 2. The rim: shaded at the top, catching the light at the bottom, each fading out down the sides.
    [plate setLineWidth:1.0];
    NSBezierPath *lip = [NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(card, 0.0, 0.9)
                                                        xRadius:LMRadiusWindow
                                                        yRadius:LMRadiusWindow];
    NSColor *catchlight = dark
        ? [NSColor colorWithCalibratedRed:0.86 green:0.92 blue:1.0 alpha:0.30]
        : [NSColor colorWithCalibratedWhite:1.0 alpha:0.50];
    [lip setLineWidth:1.0];
    CGFloat height = NSHeight(bounds);
    const int bands = 14;
    for (int i = 0; i < bands; i++) {
        CGFloat from = i ? round(height * (0.2 + 0.6 * (i - 1) / (bands - 2))) : 0.0;
        CGFloat to = i < bands - 1 ? round(height * (0.2 + 0.6 * i / (bands - 2))) : height;
        CGFloat light = (CGFloat)i / (bands - 1);
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(NSMakeRect(0, from, NSWidth(bounds), to - from));
        [[umbra colorWithAlphaComponent:(dark ? 0.72 : 0.36) * (1.0 - light)] setStroke];
        [plate stroke];
        [[catchlight colorWithAlphaComponent:[catchlight alphaComponent] * light] setStroke];
        [lip stroke];
        [NSGraphicsContext restoreGraphicsState];
    }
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
    if (hoverTracking) {
        [self removeTrackingRect:hoverTracking];
        hoverTracking = 0;
    }
    [widgetModel release];
    [dropAction release];
    [dropArgs release];
    [apertureOverlay release];
    [dragTargetOutput release];
    [lastCarouselKey release];
    [super dealloc];
}

- (NSString *)itemKind {
    NSString *k = wStr(widgetModel, @"kind");
    return [k length] ? k : @"widget";
}

- (BOOL)isLauncherTile {
    NSString *k = [self itemKind];
    return [k isEqualToString:@"app"] || [k isEqualToString:@"group"];
}

- (void)refreshHoverTracking {
    if (hoverTracking) {
        [self removeTrackingRect:hoverTracking];
        hoverTracking = 0;
    }
    if (!isPreviewDraft && [self isLauncherTile] && [self window] && !NSIsEmptyRect([self bounds])) {
        hoverTracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
    }
}

- (void)resetCursorRects {
    [super resetCursorRects];
    [self refreshHoverTracking];
}

- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow && hoverTracking) {
        [self removeTrackingRect:hoverTracking];
        hoverTracking = 0;
    }
    [super viewWillMoveToWindow:newWindow];
}

- (void)mouseEntered:(NSEvent *)event {
    (void)event;
    if ([self isLauncherTile]) {
        isAppHovering = YES;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseExited:(NSEvent *)event {
    (void)event;
    if (isAppHovering) {
        isAppHovering = NO;
        isAppPressed = NO;
        [self setNeedsDisplay:YES];
    }
}

- (void)setCardLifted:(BOOL)lifted {
    cardLifted = lifted;
    for (NSView *view in [self subviews]) [view setHidden:lifted];
    [self setNeedsDisplay:YES];
}

- (NSString *)accessibilityRole {
    return [self isLauncherTile] ? NSAccessibilityButtonRole : NSAccessibilityGroupRole;
}

- (NSString *)accessibilityLabel {
    NSString *kind = [self itemKind];
    if ([kind isEqualToString:@"app"]) {
        NSString *t = wStr(widgetModel, @"app_title");
        return [t length] ? t : wStr(widgetModel, @"name");
    }
    if ([kind isEqualToString:@"group"]) {
        NSString *gn = wStr(widgetModel, @"group_name");
        NSUInteger n = [wArr(widgetModel, @"group_items") count];
        if ([gn length]) return [NSString stringWithFormat:@"%@, app group, %lu apps", gn, (unsigned long)n];
        return [NSString stringWithFormat:@"App group, %lu apps", (unsigned long)n];
    }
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
    // The broker republishes whole snapshots, every minute at least. A settings form that has not
    // changed keeps its fields, so a place being typed on the back of a card is not wiped.
    LMPalette now = LMPaletteCurrent();
    unsigned int paletteKey = now.windowBg ^ (now.accentFill << 1) ^ (now.ink << 2);
    BOOL sameCard = widgetModel && isPreviewDraft == draft && isQuickPeek == peek
        && formPaletteKey == paletteKey && NSEqualSizes(formSize, [self bounds].size)
        && [model isEqual:widgetModel];
    if (sameCard) return;
    BOOL sameForm = widgetModel && wBool(model, @"flipped") && wBool(widgetModel, @"flipped")
        && isPreviewDraft == draft && isQuickPeek == peek && formPaletteKey == paletteKey
        && NSEqualSizes(formSize, [self bounds].size)
        && [wSub(model, @"settings_schema") isEqual:wSub(widgetModel, @"settings_schema")]
        && [wSub(model, @"settings_values") isEqual:wSub(widgetModel, @"settings_values")]
        && [wSub(model, @"settings_hints") isEqual:wSub(widgetModel, @"settings_hints")];
    [widgetModel autorelease];
    widgetModel = [model retain];
    formPaletteKey = paletteKey;
    formSize = [self bounds].size;
    if (sameForm) {
        [self setNeedsDisplay:YES];
        return;
    }
    // Keep live inline text fields intact across broker refreshes while focused.
    for (NSView *sv in [self subviews]) {
        if ([sv isKindOfClass:[WidgetInlineTextField class]] && [(NSTextField *)sv currentEditor] != nil) {
            [self setNeedsDisplay:YES];
            return;
        }
    }
    isPreviewDraft = draft;
    isQuickPeek = peek;
    [dropAction release]; dropAction = nil;
    [dropArgs release]; dropArgs = nil;

    NSArray *existing = [[[self subviews] copy] autorelease];
    for (NSView *sv in existing) [sv removeFromSuperview];

    LMPalette pal = LMPaletteCurrent();
    NSString *modelWID = wStr(model, @"widget_id");
    NSString *wid = (draft && ![modelWID hasPrefix:@"__preview__:"]) ? @"__draft__" : modelWID;

    if ([self isLauncherTile]) {
        double targetBloom = wBool(model, @"is_merge_target") ? 1.0 : 0.0;
        if (!morphInitialized) {
            morphSpring = (LMSpring){.value = targetBloom, .destination = targetBloom, .spec = LMSpringSpatialFast, .quantum = 0.005};
            morphInitialized = YES;
        } else if (fabs(morphSpring.destination - targetBloom) > 0.001) {
            LMSpringTargetSpec(&morphSpring, targetBloom, LMMotionNow(), LMSpringSpatialFast, LMReducedMotion());
            if (!LMReducedMotion()) [(WidgetAppController *)[NSApp delegate] ensureMotionTimer];
        }
        [self refreshHoverTracking];
        [self setNeedsDisplay:YES];
        return;
    }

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
        NSDictionary *hints = wSub(model, @"settings_hints");
        CGFloat fy = 90;
        if (h < 200) fy = 74;
        // A key comes first, so the field a card asks for is there at every size. A draft has no Edit
        // button under the form and uses that room for another row.
        BOOL editRow = !draft && h >= 168;
        NSMutableArray *keys = [NSMutableArray array];
        for (NSString *skey in [[schema allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
            BOOL secret = [wStr(wSub(schema, skey), @"type") isEqualToString:@"secret"];
            NSUInteger at = 0;
            while (secret && at < [keys count]
                   && [wStr(wSub(schema, [keys objectAtIndex:at]), @"type") isEqualToString:@"secret"]) at++;
            [keys insertObject:skey atIndex:(secret ? at : [keys count])];
        }
        for (NSString *skey in keys) {
            if (fy + 30 > h - (editRow ? 46 : 12)) break;
            NSDictionary *spec = wSub(schema, skey);
            NSString *lbl = wStr(spec, @"label");
            if (![lbl length]) lbl = skey;
            CGFloat lw = MIN(108, floor((w - 28) * 0.42));
            NSTextField *cap = [[[NSTextField alloc] initWithFrame:NSMakeRect(14, fy + 5, lw, 18)] autorelease];
            [cap setEditable:NO]; [cap setSelectable:NO];
            [cap setBezeled:NO];
            [cap setDrawsBackground:NO];
            [cap setFont:LMFontWeight(12, 500)];
            [cap setTextColor:LMRawColor(pal.muted)];
            [cap setStringValue:lbl];
            [self addSubview:cap];

            NSRect fieldFrame = NSMakeRect(14 + lw + 6, fy, w - 28 - lw - 6, 26);
            NSString *hint = wStr(hints, skey);
            NSTextField *fld = nil;
            if ([wStr(spec, @"type") isEqualToString:@"secret"]) {
                WidgetSecretField *secret = [[[WidgetSecretField alloc] initWithFrame:fieldFrame] autorelease];
                secret->widgetID = [wid copy];
                secret->settingKey = [skey copy];
                secret->isDraft = draft;
                if (wBool(vals, skey)) hint = @"Saved. Type to replace";
                fld = secret;
            } else {
                WidgetSettingField *plain = [[[WidgetSettingField alloc] initWithFrame:fieldFrame] autorelease];
                plain->widgetID = [wid copy];
                plain->settingKey = [skey copy];
                plain->isDraft = draft;
                id curVal = [vals objectForKey:skey];
                [plain setStringValue:curVal ? [curVal description] : @""];
                fld = plain;
            }
            [fld setFont:LMFontWeight(12.5, 400)];
            if ([hint length]) [[fld cell] setPlaceholderString:hint];
            [fld setToolTip:lbl];
            [fld setTarget:self];
            [fld setAction:@selector(commitSettingField:)];
            [[fld cell] setSendsActionOnEndEditing:YES];    // leaving the field keeps what was typed
            [self addSubview:fld];
            fy += 30;
        }

        if (editRow) {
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
        NSString *accLbl = wStr(node, @"accessibilityLabel");
        if (![accLbl length]) accLbl = wStr(node, @"fullLabel");
        if (![accLbl length]) accLbl = lbl;
        if (![accLbl length]) accLbl = wStr(node, @"id");
        [btn configure:accLbl label:lbl selected:NO palette:pal];
        if ([ntype isEqualToString:@"button"] && wBool(node, @"selected")) {
            [btn setPrimary:YES];
        } else {
            NSString *style = wStr(node, @"style");
            if ([style isEqualToString:@"primary"]) [btn setPrimary:YES];
            else if ([style isEqualToString:@"outlined"]) [btn setOutlined:YES];
            else [btn setTonal:YES];
        }
        NSString *ic = wStr(node, @"icon");
        if ([ic length] && ![lbl hasPrefix:@"+"]) [btn setIcon:wSymbolToIcon(ic)];
        [btn setTarget:self];
        [btn setAction:@selector(invokeNodeButton:)];
        [self addSubview:btn];
        return;
    }
    if ([ntype isEqualToString:@"switch"] || [ntype isEqualToString:@"toggle"]) {
        BOOL checked = wBool(node, @"checked");
        NSString *lbl = wStr(node, @"label");
        NSString *tstyle = wStr(node, @"style");
        if (![tstyle length]) tstyle = @"switch";
        WidgetToggleControl *tog = [[[WidgetToggleControl alloc] initWithFrame:fr] autorelease];
        tog->widgetID = [wid copy];
        tog->actionName = [wStr(node, @"action") copy];
        tog->actionArgs = [wSub(node, @"args") retain];
        tog->label = [lbl copy];
        [tog->toggleStyle release];
        tog->toggleStyle = [tstyle copy];
        [tog setCheckedState:checked animated:NO];
        [tog setTarget:self];
        [tog setAction:@selector(invokeNodeToggle:)];
        [self addSubview:tog];
        return;
    }
    if ([ntype isEqualToString:@"textInput"]) {
        double fieldW = wDouble(node, @"fieldW");
        double submitW = wDouble(node, @"submitW");
        NSRect inputFr = (fieldW > 0) ? NSMakeRect(fr.origin.x, fr.origin.y, fieldW, fr.size.height) : fr;
        NSString *sKey = wStr(node, @"stateKey");
        if (![sKey length]) sKey = wStr(node, @"key");
        WidgetInlineTextField *fld = [[[WidgetInlineTextField alloc] initWithFrame:inputFr] autorelease];
        fld->widgetID = [wid copy];
        fld->actionName = [wStr(node, @"action") copy];
        fld->actionArgs = [wSub(node, @"args") retain];
        fld->stateKey = [sKey copy];
        fld->clearOnSubmit = wBool(node, @"clearOnSubmit");
        fld->isDraft = isPreviewDraft;
        fld->maxLength = MAX(1, wInt(node, @"maxLength") > 0 ? wInt(node, @"maxLength") : 160);
        [fld setDrawsBackground:NO];
        [fld setBezeled:NO];
        [fld setBordered:NO];
        [fld setFocusRingType:NSFocusRingTypeNone];
        [fld setFont:LMFontWeight(12.5, 400)];
        [fld setTextColor:LMRawColor(pal.ink)];
        NSString *val = wStr(node, @"value");
        if ([val length]) [fld setStringValue:val];
        NSString *ph = wStr(node, @"placeholder");
        if ([ph length]) [[fld cell] setPlaceholderString:ph];
        [fld setToolTip:[ph length] ? ph : @"Text input"];
        [fld setTarget:self];
        [fld setAction:@selector(invokeInlineText:)];
        [self addSubview:fld];

        NSString *subLbl = wStr(node, @"submitLabel");
        if (submitW > 0 && [subLbl length]) {
            NSRect sRect = NSMakeRect(NSMaxX(inputFr) + 6.0, fr.origin.y, submitW, fr.size.height);
            WidgetActionButton *sbtn = [[[WidgetActionButton alloc] initWithFrame:sRect] autorelease];
            sbtn->widgetID = [wid copy];
            sbtn->actionName = [wStr(node, @"action") copy];
            sbtn->actionArgs = [wSub(node, @"args") retain];
            sbtn->pairedTextField = fld;
            sbtn->pairedStateKey = [sKey copy];
            sbtn->clearPairedOnSubmit = wBool(node, @"clearOnSubmit");
            [sbtn configure:subLbl label:subLbl selected:NO palette:pal];
            [sbtn setPrimary:YES];
            [sbtn setTarget:self];
            [sbtn setAction:@selector(invokeNodeButton:)];
            [self addSubview:sbtn];
        }
        return;
    }
    if ([ntype isEqualToString:@"carousel"]) {
        NSString *pkey = wStr(node, @"stateKey");
        if (![pkey length]) pkey = @"page";
        NSInteger pidx = wInt(node, @"pageIndex");
        if (!carouselSpringInitialized) {
            lastCarouselKey = [pkey copy];
            lastCarouselPage = pidx;
            carouselOffsetSpring = (LMSpring){.value = 0.0, .destination = 0.0, .spec = LMSpringSpatialFast, .quantum = 0.25};
            carouselAlphaSpring = (LMSpring){.value = 1.0, .destination = 1.0, .spec = LMSpringEffectsFast, .quantum = 0.01};
            carouselSpringInitialized = YES;
        } else if ([lastCarouselKey isEqualToString:pkey] && lastCarouselPage != pidx) {
            CGFloat dir = pidx > lastCarouselPage ? 16.0 : -16.0;
            lastCarouselPage = pidx;
            if (LMReducedMotion()) {
                carouselOffsetSpring.value = carouselOffsetSpring.destination = 0.0;
                carouselAlphaSpring.value = carouselAlphaSpring.destination = 1.0;
            } else {
                NSTimeInterval now = LMMotionNow();
                carouselOffsetSpring = (LMSpring){.value = dir, .destination = 0.0, .spec = LMSpringSpatialFast, .quantum = 0.25};
                carouselAlphaSpring = (LMSpring){.value = 0.35, .destination = 1.0, .spec = LMSpringEffectsFast, .quantum = 0.01};
                LMSpringTargetSpec(&carouselOffsetSpring, 0.0, now, LMSpringSpatialFast, NO);
                LMSpringTargetSpec(&carouselAlphaSpring, 1.0, now, LMSpringEffectsFast, NO);
                [(WidgetAppController *)[NSApp delegate] ensureMotionTimer];
            }
        } else {
            [lastCarouselKey release];
            lastCarouselKey = [pkey copy];
            lastCarouselPage = pidx;
        }
        // Children contain [*header_nodes, body_node]; recurse normally so buttons mount directly.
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
    NSMutableDictionary *args = [NSMutableDictionary dictionaryWithDictionary:(b->actionArgs ?: [NSDictionary dictionary])];
    if (b->pairedTextField) {
        NSString *txt = [[b->pairedTextField stringValue] copy];
        [args setObject:(txt ?: @"") forKey:@"text"];
        if ([b->pairedStateKey length]) [args setObject:b->pairedStateKey forKey:@"key"];
        if (b->clearPairedOnSubmit) [b->pairedTextField setStringValue:@""];
        [txt release];
        if ([[self window] isKindOfClass:[WidgetLayerWindow class]]) {
            [(WidgetLayerWindow *)[self window] setInlineKeyboard:NO];
        }
    }
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_action", @"op",
        b->widgetID ?: @"", @"widget_id",
        b->actionName ?: @"state.noop", @"action",
        args, @"args",
        nil]];
}

- (void)invokeNodeToggle:(id)sender {
    if (![sender isKindOfClass:[WidgetToggleControl class]]) return;
    WidgetToggleControl *t = (WidgetToggleControl *)sender;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_action", @"op",
        t->widgetID ?: @"", @"widget_id",
        t->actionName ?: @"state.toggle", @"action",
        t->actionArgs ?: [NSDictionary dictionary], @"args",
        nil]];
}

- (void)invokeInlineText:(id)sender {
    if (![sender isKindOfClass:[WidgetInlineTextField class]]) return;
    WidgetInlineTextField *f = (WidgetInlineTextField *)sender;
    NSString *txt = [[f stringValue] copy] ?: @"";
    if ((NSInteger)[txt length] > f->maxLength && f->maxLength > 0) {
        NSString *trimmed = [txt substringToIndex:(NSUInteger)f->maxLength];
        [txt release];
        txt = [trimmed copy];
    }
    NSMutableDictionary *args = [NSMutableDictionary dictionaryWithDictionary:(f->actionArgs ?: [NSDictionary dictionary])];
    [args setObject:txt forKey:@"text"];
    if ([f->stateKey length]) [args setObject:f->stateKey forKey:@"key"];
    if (f->clearOnSubmit) [f setStringValue:@""];
    [txt release];
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_action", @"op",
        f->widgetID ?: @"", @"widget_id",
        f->actionName ?: @"state.set_text", @"action",
        args, @"args",
        nil]];
    if ([[self window] isKindOfClass:[WidgetLayerWindow class]]) {
        [(WidgetLayerWindow *)[self window] setInlineKeyboard:NO];
    }
}

- (void)commitSettingField:(id)sender {
    NSString *wid = nil, *key = nil;
    BOOL draft = NO;
    if ([sender isKindOfClass:[WidgetSecretField class]]) {
        WidgetSecretField *f = (WidgetSecretField *)sender;
        if (![[f stringValue] length]) return;      // an empty field keeps the saved key
        wid = f->widgetID; key = f->settingKey; draft = f->isDraft;
    } else if ([sender isKindOfClass:[WidgetSettingField class]]) {
        WidgetSettingField *f = (WidgetSettingField *)sender;
        wid = f->widgetID; key = f->settingKey; draft = f->isDraft;
    } else {
        return;
    }
    NSString *val = [[[sender stringValue] copy] autorelease] ?: @"";
    if ([sender isKindOfClass:[WidgetSecretField class]]) {
        [sender setStringValue:@""];    // it is not kept on screen
    } else {
        // Leaving a field sends this too. A value that did not change is not a reason to read the source again.
        id kept = [wSub(widgetModel, @"settings_values") objectForKey:key];
        if ([val isEqualToString:(kept ? [kept description] : @"")]) return;
    }
    if (draft) {
        [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"draft_setting", @"op",
            key ?: @"", @"key",
            val, @"value",
            nil]];
    } else {
        [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"widget_setting", @"op",
            wid ?: @"", @"widget_id",
            key ?: @"", @"key",
            val, @"value",
            nil]];
    }
}

- (void)flipCard:(id)sender {
    // A field on this card that is still being typed in is saved first.
    id editing = [[self window] firstResponder];
    if (editing != self && [editing isKindOfClass:[NSView class]] && [(NSView *)editing isDescendantOf:self]
        && ![[self window] makeFirstResponder:self])    // the card keeps the keys in Quick Peek
        [[self window] makeFirstResponder:nil];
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

// Its widget.json and source.py open in Files. Saved edits appear on the card at once.
- (void)revealWidgetFiles:(id)sender {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_reveal_files", @"op",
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

- (void)setVisibilityFromMenu:(NSMenuItem *)item {
    NSString *v = [item representedObject];
    if (![v length]) return;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_scope", @"op",
        wStr(widgetModel, @"widget_id"), @"widget_id",
        v, @"visibility",
        nil]];
}

- (void)bindToScene:(NSMenuItem *)item {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_scope", @"op",
        wStr(widgetModel, @"widget_id"), @"widget_id",
        [item representedObject], @"scene",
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

- (void)addAppToDock:(id)sender {
    (void)sender;
    NSString *did = wStr(widgetModel, @"desktop_id");
    if (![did length]) return;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"pin_app_to_dock", @"op",
        did, @"desktop_id",
        nil]];
}

- (void)openGroupPopover:(id)sender {
    (void)sender;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"activate_item", @"op",
        wStr(widgetModel, @"widget_id"), @"widget_id",
        nil]];
}

- (void)renameGroupFromMenu:(id)sender {
    (void)sender;
    NSString *wid = wStr(widgetModel, @"widget_id");
    [(WidgetAppController *)[NSApp delegate] requestRenameForGroup:wid];
    if (![wStr(((WidgetAppController *)[NSApp delegate])->latestState, @"expanded_group_id") isEqualToString:wid]) {
        [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"activate_item", @"op", wid, @"widget_id", nil]];
    }
}

- (void)ungroupApps:(id)sender {
    (void)sender;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"group_ungroup", @"op",
        wStr(widgetModel, @"widget_id"), @"widget_id",
        nil]];
}

- (void)setWorkspaceFromMenu:(NSMenuItem *)item {
    id val = [item representedObject];
    if (!val) return;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_set_workspace", @"op",
        wStr(widgetModel, @"widget_id"), @"widget_id",
        val, @"workspace",
        nil]];
}

- (void)appendDisplaysToMenu:(NSMenu *)menu {
    NSString *current = wStr(widgetModel, @"output");
    for (NSDictionary *display in wArr([WidgetBrokerClient shared]->delegate->latestState, @"outputs")) {
        NSString *name = wStr(display, @"name");
        [self addTo:menu title:wStr(display, @"label") action:@selector(moveToDisplay:) value:name
                 on:[name isEqualToString:current]];
    }
}

- (void)appendWorkspacesToMenu:(NSMenu *)menu {
    NSArray *workspaces = wArr([WidgetBrokerClient shared]->delegate->latestState, @"workspaces");
    NSInteger current = [widgetModel objectForKey:@"workspace"] ? wInt(widgetModel, @"workspace") : -1;
    [self addTo:menu title:@"All Workspaces" action:@selector(setWorkspaceFromMenu:)
          value:[NSNumber numberWithInteger:-1] on:current == -1];
    for (NSDictionary *ws in workspaces) {
        NSInteger index = wInt(ws, @"index");
        NSString *name = wStr(ws, @"name");
        if (![name length]) name = [NSString stringWithFormat:@"Workspace %ld", (long)(index + 1)];
        [self addTo:menu title:name action:@selector(setWorkspaceFromMenu:)
              value:[NSNumber numberWithInteger:index] on:current == index];
    }
    if ([workspaces count] < 8)
        [self addTo:menu title:@"New Workspace" action:@selector(setWorkspaceFromMenu:) value:@"new" on:NO];
}

- (void)addPlaceListsTo:(NSMenu *)menu {
    NSMenu *workspaces = [[[NSMenu alloc] initWithTitle:@"Workspace"] autorelease];
    [self appendWorkspacesToMenu:workspaces];
    [self addList:workspaces to:menu];
    NSMenu *displays = [[[NSMenu alloc] initWithTitle:@"Display"] autorelease];
    [self appendDisplaysToMenu:displays];
    if ([displays numberOfItems] >= 2) [self addList:displays to:menu];
}

- (NSMenu *)buildContextMenu {
    if (isPreviewDraft) return nil;
    NSString *kind = [self itemKind];
    if ([kind isEqualToString:@"app"]) {
        NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"App"] autorelease];
        NSMenuItem *openItem = [[[NSMenuItem alloc] initWithTitle:@"Open"
                                                           action:@selector(openGroupPopover:)
                                                    keyEquivalent:@""] autorelease];
        [openItem setTarget:self];
        [menu addItem:openItem];
        NSMenuItem *dockItem = [[[NSMenuItem alloc] initWithTitle:@"Add to Dock"
                                                           action:@selector(addAppToDock:)
                                                    keyEquivalent:@""] autorelease];
        [dockItem setTarget:self];
        [menu addItem:dockItem];
        [menu addItem:[NSMenuItem separatorItem]];
        [self addPlaceListsTo:menu];
        [menu addItem:[NSMenuItem separatorItem]];
        NSMenuItem *remItem = [[[NSMenuItem alloc] initWithTitle:@"Remove from Desktop"
                                                          action:@selector(removeWidget:)
                                                   keyEquivalent:@""] autorelease];
        [remItem setTarget:self];
        [menu addItem:remItem];
        return menu;
    }
    if ([kind isEqualToString:@"group"]) {
        NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"App Group"] autorelease];
        NSMenuItem *openItem = [[[NSMenuItem alloc] initWithTitle:@"Open Group"
                                                           action:@selector(openGroupPopover:)
                                                    keyEquivalent:@""] autorelease];
        [openItem setTarget:self];
        [menu addItem:openItem];
        NSMenuItem *renItem = [[[NSMenuItem alloc] initWithTitle:@"Rename Group…"
                                                          action:@selector(renameGroupFromMenu:)
                                                   keyEquivalent:@""] autorelease];
        [renItem setTarget:self];
        [menu addItem:renItem];
        NSMenuItem *ungItem = [[[NSMenuItem alloc] initWithTitle:@"Ungroup Apps"
                                                          action:@selector(ungroupApps:)
                                                   keyEquivalent:@""] autorelease];
        [ungItem setTarget:self];
        [menu addItem:ungItem];
        [menu addItem:[NSMenuItem separatorItem]];
        [self addPlaceListsTo:menu];
        [menu addItem:[NSMenuItem separatorItem]];
        NSMenuItem *remItem = [[[NSMenuItem alloc] initWithTitle:@"Remove Group from Desktop"
                                                          action:@selector(removeWidget:)
                                                   keyEquivalent:@""] autorelease];
        [remItem setTarget:self];
        [menu addItem:remItem];
        return menu;
    }
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Widget"] autorelease];
    BOOL flipped = wBool(widgetModel, @"flipped");
    // A card has the keyboard only in Quick Peek, so that is the only place its menu names shortcuts.
    NSMenuItem *flipItem = [[[NSMenuItem alloc] initWithTitle:(flipped ? @"Show Widget Front" : @"Flip for Info & Settings")
                                                       action:@selector(flipCard:)
                                                keyEquivalent:(isQuickPeek ? @"i" : @"")] autorelease];
    [flipItem setTarget:self];
    [menu addItem:flipItem];

    NSMenuItem *editItem = [[[NSMenuItem alloc] initWithTitle:@"Edit Widget…"
                                                       action:@selector(openInStudio:)
                                                keyEquivalent:(isQuickPeek ? @"e" : @"")] autorelease];
    [editItem setTarget:self];
    [menu addItem:editItem];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenu *sizeMenu = [[[NSMenu alloc] initWithTitle:@"Size"] autorelease];
    NSString *curSz = wStr(widgetModel, @"size");
    struct { NSString *id; NSString *label; } sizes[] = {
        { @"small", @"Small" }, { @"medium", @"Medium" }, { @"large", @"Large" }, { @"wide", @"Wide" },
    };
    for (int i = 0; i < 4; i++)
        [self addTo:sizeMenu title:sizes[i].label action:@selector(resizeToMenuSize:) value:sizes[i].id
                 on:[curSz isEqualToString:sizes[i].id]];
    [self addList:sizeMenu to:menu];

    NSMenu *placeMenu = [[[NSMenu alloc] initWithTitle:@"Show On"] autorelease];
    NSString *curVis = wStr(widgetModel, @"visibility");
    if (![curVis length]) curVis = @"desktop";
    BOOL isPriv = wBool(widgetModel, @"private");
    NSArray *allowedVis = wArr(widgetModel, @"allowed_visibilities");
    struct { NSString *id; NSString *label; } visItems[] = {
        { @"desktop", @"Desktop" }, { @"lock_screen", @"Lock Screen" }, { @"both", @"Desktop and Lock Screen" },
    };
    for (int i = 0; i < 3; i++) {
        NSMenuItem *vi = [self addTo:placeMenu title:visItems[i].label action:@selector(setVisibilityFromMenu:)
                               value:visItems[i].id on:[curVis isEqualToString:visItems[i].id]];
        BOOL blocked = (isPriv && ![visItems[i].id isEqualToString:@"desktop"])
            || ([allowedVis count] && ![allowedVis containsObject:visItems[i].id]);
        [vi setEnabled:!blocked];
    }
    [self addList:placeMenu to:menu];

    [self addPlaceListsTo:menu];

    NSMenu *whenMenu = [[[NSMenu alloc] initWithTitle:@"When to Show"] autorelease];
    NSString *scene = wStr(widgetModel, @"scene"), *moment = wStr(widgetModel, @"moment");
    NSString *active = wStr([WidgetBrokerClient shared]->delegate->latestState, @"active_scene");
    BOOL external = [moment isEqualToString:@"external_display"];
    [self addTo:whenMenu title:@"Always" action:@selector(showInAllScenes:) value:nil on:![scene length] && !external];
    if ([scene length] || [active length]) {
        NSString *name = [scene length] ? scene : active;
        [self addTo:whenMenu title:[NSString stringWithFormat:@"Only in the Scene “%@”", name]
             action:@selector(bindToScene:) value:name on:[scene length] > 0];
    }
    [self addTo:whenMenu title:@"Only with an External Display" action:@selector(setMomentFromMenu:)
          value:@"external_display" on:external];
    [self addList:whenMenu to:menu];

    [menu addItem:[NSMenuItem separatorItem]];
    [self addTo:menu title:@"Duplicate" action:@selector(duplicateWidget:) value:nil on:NO];
    [self addTo:menu title:@"Export Widget…" action:@selector(exportWidget:) value:nil on:NO];
    [self addTo:menu title:@"Show Widget Files" action:@selector(revealWidgetFiles:) value:nil on:NO];
    [menu addItem:[NSMenuItem separatorItem]];
    [self addTo:menu title:@"Remove from Desktop" action:@selector(removeWidget:) value:nil on:NO];
    return menu;
}

- (NSMenuItem *)addTo:(NSMenu *)menu title:(NSString *)title action:(SEL)action value:(id)value on:(BOOL)on {
    NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""] autorelease];
    [item setTarget:self];
    [item setRepresentedObject:value];
    [item setState:on ? NSOnState : NSOffState];
    [menu addItem:item];
    return item;
}

// A command that opens a list of its own in the menu's place. It says what is chosen now.
- (void)addList:(NSMenu *)list to:(NSMenu *)menu {
    NSString *title = [list title];
    for (NSMenuItem *item in [list itemArray])
        if ([item state] == NSOnState) {
            // “All Workspaces” needs no “Workspace:” before it.
            title = [[item title] rangeOfString:title].location != NSNotFound ? [item title]
                : [NSString stringWithFormat:@"%@: %@", title, [item title]];
            break;
        }
    [self addTo:menu title:[title stringByAppendingString:@"  ›"] action:@selector(openList:) value:list on:NO];
}

- (void)openList:(NSMenuItem *)item {
    // The menu that this was chosen from is still closing.
    [self performSelector:@selector(openListMenu:) withObject:[item representedObject] afterDelay:0];
}
- (void)openListMenu:(NSMenu *)list {
    [self openMenu:list at:menuPoint fromKeyboard:menuFromKeyboard];
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    return [self buildContextMenu];
}

- (void)openContextMenuAt:(NSPoint)point fromKeyboard:(BOOL)keyboard {
    menuPoint = point;
    menuFromKeyboard = keyboard;
    [self openMenu:[self buildContextMenu] at:point fromKeyboard:keyboard];
}

- (void)openMenu:(NSMenu *)menu at:(NSPoint)point fromKeyboard:(BOOL)keyboard {
    if (![[self window] isKindOfClass:[WidgetLayerWindow class]]) return;
    WidgetLayerWindow *lw = (WidgetLayerWindow *)[self window];
    WidgetAppController *app = (WidgetAppController *)[NSApp delegate];
    [WidgetMenuWindow openMenu:menu forCard:self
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
    if (isQuickPeek && (key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey)) {
        NSDictionary *tree = wSub(widgetModel, @"tree");
        if ([wStr(tree, @"type") isEqualToString:@"carousel"]) {
            NSInteger count = MAX(1, wInt(tree, @"pageCount"));
            NSInteger delta = (key == NSRightArrowFunctionKey) ? 1 : -1;
            NSString *pkey = wStr(tree, @"stateKey");
            if (![pkey length]) pkey = @"page";
            [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
                @"widget_action", @"op",
                wStr(widgetModel, @"widget_id"), @"widget_id",
                @"state.page", @"action",
                [NSDictionary dictionaryWithObjectsAndKeys:
                    pkey, @"key",
                    [NSNumber numberWithInteger:count], @"count",
                    [NSNumber numberWithInteger:delta], @"delta", nil], @"args",
                nil]];
            return;
        }
    }
    [super keyDown:event];
}

- (BOOL)advanceCardSpringsAt:(NSTimeInterval)now {
    BOOL moving = NO;
    if (morphInitialized && LMSpringAdvance(&morphSpring, now)) {
        moving = YES;
        [self setNeedsDisplay:YES];
    }
    if (carouselSpringInitialized) {
        BOOL mo = LMSpringAdvance(&carouselOffsetSpring, now);
        BOOL ma = LMSpringAdvance(&carouselAlphaSpring, now);
        if (mo || ma) {
            moving = YES;
            [self setNeedsDisplay:YES];
        }
    }
    for (NSView *sv in [self subviews]) {
        if ([sv isKindOfClass:[WidgetToggleControl class]]) {
            moving |= [(WidgetToggleControl *)sv advanceSpringAt:now];
        }
    }
    return moving;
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
    if ([self isLauncherTile]) {
        isAppPressed = YES;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseDragged:(NSEvent *)event {
    if (isPreviewDraft || ![[self window] isKindOfClass:[WidgetLayerWindow class]]) return;
    WidgetLayerWindow *lw = (WidgetLayerWindow *)[self window];
    WidgetAppController *app = (WidgetAppController *)[NSApp delegate];
    NSPoint pointer = [self globalPointForEvent:event window:lw];
    if (!draggingCard) {
        if (hypot(pointer.x - dragStartGlobal.x, pointer.y - dragStartGlobal.y) < LMDragThreshold) return;
        isAppPressed = NO;
        [app beginCardDrag:self];
    }
    // A display the broker cannot place in the desktop keeps the card to itself.
    NSDictionary *display = [self dragSourceDisplay:lw];
    if (wDisplayNamed(app->latestState, lw->outputName))
        display = wDisplayContainingGlobalPoint(app->latestState, pointer.x, pointer.y, display);
    NSString *output = wStr(display, @"name");
    NSString *useOut = [output length] ? output : lw->outputName;
    NSSize size = [lw frame].size;
    int x = (int)round(pointer.x - wDouble(display, @"x") - dragGrabOffset.x);
    int y = (int)round(pointer.y - wDouble(display, @"y") - dragGrabOffset.y);
    x = MAX(8, MIN((int)(wDouble(display, @"width") - size.width) - 8, x));
    y = MAX(LMSizePanel + 8, MIN((int)(wDouble(display, @"height") - size.height) - 8, y));
    NSPoint ptrLocal = NSMakePoint(pointer.x - wDouble(display, @"x"), pointer.y - wDouble(display, @"y"));
    [dragTargetOutput autorelease];
    dragTargetOutput = [useOut copy];
    dragCurrentPos = NSMakePoint(x, y);
    dragTargetSnap = wSnapGridCoord(x, y, size, display);
    [app moveCardDragToOutput:dragTargetOutput x:x y:y snap:dragTargetSnap pointerLocal:ptrLocal global:pointer];
}

- (void)mouseUp:(NSEvent *)event {
    (void)event;
    if (isAppPressed) {
        isAppPressed = NO;
        [self setNeedsDisplay:YES];
    }
    if (!draggingCard) {
        if (!isPreviewDraft && [self isLauncherTile]) {
            [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
                @"activate_item", @"op",
                wStr(widgetModel, @"widget_id"), @"widget_id",
                nil]];
        }
        return;
    }
    WidgetLayerWindow *lw = (WidgetLayerWindow *)[self window];
    WidgetAppController *app = (WidgetAppController *)[NSApp delegate];
    draggingCard = NO;
    NSPoint pointer = [self globalPointForEvent:event window:lw];
    NSInteger wsSlot = [app workspaceDropTargetForGlobal:pointer output:dragTargetOutput];
    NSArray *wsList = wArr(app->latestState, @"workspaces");
    id dropWorkspace = nil;
    if (wsSlot >= 0) {
        if (wsSlot < (NSInteger)[wsList count]) {
            dropWorkspace = [NSNumber numberWithInteger:wInt([wsList objectAtIndex:wsSlot], @"index")];
        } else if ([wsList count] < 8) {
            dropWorkspace = @"new";
        }
    }
    NSDictionary *dockTarget = wSub(app->latestState, @"drag_dock_target");
    NSString *dockZone = dockTarget ? wStr(dockTarget, @"zone") : @"";
    NSString *dropZone = [dockZone isEqualToString:@"trash"] ? @"trash"
        : ([dockZone length] && [[self itemKind] isEqualToString:@"app"] ? @"dock" : @"");

    int x = (int)dragTargetSnap.x, y = (int)dragTargetSnap.y;
    if (![wLiveOutputs() containsObject:dragTargetOutput]) { // That display left before the release.
        [app endCardDrag];
        [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"widget_drag_end" forKey:@"op"]];
        return;
    }
    if ([dropZone length] || dropWorkspace != nil) {
        [app endCardDrag];
    } else if ([dragTargetOutput isEqualToString:lw->outputName]) {
        [lw seedSpringX:dragCurrentPos.x y:dragCurrentPos.y];
        [lw updatePositionX:x y:y keyboard:lw->keyboardEnabled animated:YES];
        [app endCardDrag];
    } else {
        // Hold the preview in its new cell until the broker's state builds the card there.
        [app moveCardDragToOutput:dragTargetOutput x:x y:y snap:dragTargetSnap
                     pointerLocal:NSMakePoint(-100, -100) global:pointer];
        [app performSelector:@selector(endCardDrag) withObject:nil afterDelay:1.0];
    }
    NSMutableDictionary *op = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"widget_move", @"op",
        wStr(widgetModel, @"widget_id"), @"widget_id",
        [NSNumber numberWithInt:x], @"x",
        [NSNumber numberWithInt:y], @"y",
        dragTargetOutput ?: lw->outputName, @"output",
        nil];
    if ([dropZone length]) [op setObject:dropZone forKey:@"drop_zone"];
    if (dropWorkspace != nil) [op setObject:dropWorkspace forKey:@"workspace"];
    [[WidgetBrokerClient shared] sendOp:op];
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
    NSColor *wellRaw = LMRawColor(dark ? LMPaletteDarkWidgetWell : LMPaletteLightWidgetWell);
    NSColor *wellBase = [wellRaw colorUsingColorSpaceName:NSCalibratedRGBColorSpace] ?: wellRaw;
    return winCol ? ([wellBase blendedColorWithFraction:0.16 ofColor:winCol] ?: wellBase) : wellBase;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    LMPalette pal = LMPaletteCurrent();
    NSRect bounds = [self bounds];
    NSString *kind = [self itemKind];
    if ([kind isEqualToString:@"app"] || [kind isEqualToString:@"group"]) {
        if (cardLifted) {
            NSBezierPath *ph = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(13, 4, 46, 46) xRadius:13 yRadius:13];
            [[LMRawColor(pal.windowBg) colorWithAlphaComponent:0.22] setFill];
            [ph fill];
            return;
        }
        double bloom = morphInitialized ? MAX(0.0, MIN(1.0, morphSpring.value)) : (wBool(widgetModel, @"is_merge_target") ? 1.0 : 0.0);
        if (dragHovering) bloom = MAX(bloom, 0.7);
        double liftY = (isAppHovering && !isAppPressed && !draggingCard) ? -1.5 : 0.0;
        double scale = isAppPressed ? 0.94 : 1.0;

        [NSGraphicsContext saveGraphicsState];
        NSAffineTransform *tx = [NSAffineTransform transform];
        [tx translateXBy:36.0 yBy:27.0 + liftY];
        [tx scaleBy:scale];
        [tx translateXBy:-36.0 yBy:-27.0];
        [tx concat];

        if ([kind isEqualToString:@"app"]) {
            if (bloom > 0.02) {
                CGFloat ws = 46.0 + 4.0 * bloom;
                CGFloat rx = 13.0 + 3.0 * bloom;
                NSRect haloR = NSMakeRect(36.0 - ws * 0.5, 27.0 - ws * 0.5, ws, ws);
                NSBezierPath *halo = [NSBezierPath bezierPathWithRoundedRect:haloR xRadius:rx yRadius:rx];
                [[LMRawColor(pal.accentSoft) colorWithAlphaComponent:0.55 * bloom] setFill];
                [halo fill];
                [[LMRawColor(pal.accentFocus) colorWithAlphaComponent:bloom] setStroke];
                [halo setLineWidth:1.8];
                [halo stroke];
            }
            NSRect iconR = NSMakeRect(36.0 - LMSizeDesktopIcon * 0.5, 27.0 - LMSizeDesktopIcon * 0.5,
                                      LMSizeDesktopIcon, LMSizeDesktopIcon);
            NSImage *img = wDecodeIconB64(wStr(widgetModel, @"app_icon"));
            if (img) {
                [img drawInRect:iconR fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0
                 respectFlipped:YES hints:nil];
            } else {
                wDrawRoundedMonogram(wStr(widgetModel, @"app_title"), iconR, pal);
            }
        } else {
            CGFloat ws = 46.0 + 4.0 * bloom;
            CGFloat rx = 13.0 + 3.0 * bloom;
            NSRect wellR = NSMakeRect(36.0 - ws * 0.5, 27.0 - ws * 0.5, ws, ws);
            NSBezierPath *well = [NSBezierPath bezierPathWithRoundedRect:wellR xRadius:rx yRadius:rx];
            [[LMRawColor(pal.controlBg) colorWithAlphaComponent:(0.72 + 0.16 * bloom)] setFill];
            [well fill];
            if (bloom > 0.02) {
                [[LMRawColor(pal.accentFocus) colorWithAlphaComponent:bloom] setStroke];
                [well setLineWidth:1.8];
            } else {
                [[LMRawColor(pal.border) colorWithAlphaComponent:0.75] setStroke];
                [well setLineWidth:1.0];
            }
            [well stroke];

            NSArray *items = wArr(widgetModel, @"group_items");
            NSUInteger count = MIN([items count], 4);
            CGFloat mini = LMSizeDesktopGroupMini;
            CGFloat gap = 3.0;
            CGFloat cluster = mini * 2.0 + gap;
            CGFloat ox = 36.0 - cluster * 0.5;
            CGFloat oy = 27.0 - cluster * 0.5;
            for (NSUInteger i = 0; i < count; i++) {
                NSDictionary *it = [items objectAtIndex:i];
                CGFloat ix = ox + (i % 2) * (mini + gap);
                CGFloat iy = oy + (i / 2) * (mini + gap);
                NSRect mr = NSMakeRect(ix, iy, mini, mini);
                NSImage *mi = wDecodeIconB64(wStr(it, @"icon"));
                if (mi) {
                    [mi drawInRect:mr fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0
                     respectFlipped:YES hints:nil];
                } else {
                    wDrawRoundedMonogram(wStr(it, @"title"), mr, pal);
                }
            }
        }
        [NSGraphicsContext restoreGraphicsState];

        NSString *label = [kind isEqualToString:@"group"] ? wStr(widgetModel, @"group_name") : wStr(widgetModel, @"app_title");
        if (![label length] && [kind isEqualToString:@"app"]) label = wStr(widgetModel, @"name");
        if ([label length]) {
            wDrawPillLabel(label, 36.0, 52.0, NSWidth(bounds) - 2.0, pal);
        }
        return;
    }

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
    if ([ntype isEqualToString:@"spacer"] || [ntype isEqualToString:@"button"] ||
        [ntype isEqualToString:@"switch"] || [ntype isEqualToString:@"toggle"] ||
        [ntype isEqualToString:@"textInput"]) {
        return; // Mounted as real native child controls!
    }
    if ([ntype isEqualToString:@"carousel"]) {
        NSArray *kids = wArr(node, @"children");
        NSUInteger kCount = [kids count];
        // Draw header nodes (all except the last body child) stationary.
        for (NSUInteger i = 0; i + 1 < kCount; i++) {
            [self drawPrimitiveNode:[kids objectAtIndex:i] palette:pal];
        }
        NSDictionary *bfDict = wSub(node, @"bodyFrame");
        NSRect bodyClip = bfDict ? NSMakeRect(wDouble(bfDict, @"x"), wDouble(bfDict, @"y"),
                                              wDouble(bfDict, @"w"), wDouble(bfDict, @"h")) : wFrame(node);
        NSString *cStyle = wStr(node, @"controls");
        NSInteger pIdx = wInt(node, @"pageIndex");
        NSInteger pCount = MAX(1, wInt(node, @"pageCount"));
        if ([cStyle isEqualToString:@"dots"] && pCount > 1) {
            CGFloat dotGap = 10.0;
            CGFloat dotY = bodyClip.origin.y - 6.0;
            CGFloat startX = NSMidX(bodyClip) - (pCount - 1) * dotGap * 0.5;
            for (NSInteger di = 0; di < pCount; di++) {
                CGFloat r = (di == pIdx) ? 3.5 : 2.5;
                NSColor *dc = (di == pIdx) ? LMRawColor(pal.accentFill) : wTrackColor(pal);
                [dc setFill];
                [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(startX + di * dotGap - r, dotY - r, r * 2, r * 2)] fill];
            }
        }
        if (kCount > 0) {
            [NSGraphicsContext saveGraphicsState];
            [NSBezierPath clipRect:bodyClip];
            if (carouselSpringInitialized && fabs(carouselOffsetSpring.value) > 0.1) {
                NSAffineTransform *tx = [NSAffineTransform transform];
                [tx translateXBy:carouselOffsetSpring.value yBy:0.0];
                [tx concat];
            }
            [self drawPrimitiveNode:[kids lastObject] palette:pal];
            [NSGraphicsContext restoreGraphicsState];
        }
        return;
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
        // The layout estimates widths. One line is fitted again with the real font, so text that is
        // a little too wide ends in an ellipsis instead of wrapping out of sight.
        NSString *shown = wStr(node, @"text"), *whole = wStr(node, @"fullText");
        CGFloat tw = MAX(8, NSMaxX(fr) - tx);
        if (wInt(node, @"maxLines") <= 1 && [whole length] && [whole rangeOfString:@"\n"].location == NSNotFound)
            shown = LMFit(whole, tw, attrs);
        [shown drawInRect:NSMakeRect(tx, fr.origin.y, tw, fr.size.height + 4) withAttributes:attrs];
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
        NSArray *glyph = wArr(node, @"glyph");
        if ([glyph count]) wDrawGlyph(glyph, ir, fg);
        else wDrawCustomSymbol(wStr(node, @"name"), ir, fg, rtl);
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
            [NSGraphicsContext saveGraphicsState];
            [[NSBezierPath bezierPathWithRoundedRect:tr xRadius:3 yRadius:3] addClip];
            [wTrackColor(pal) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:tr xRadius:3 yRadius:3] fill];
            if (frac > 0.0) {
                NSRect fillR = NSMakeRect(fr.origin.x, ty, MAX(6.0, fr.size.width * frac), 6.0);
                [fg setFill];
                [[NSBezierPath bezierPathWithRoundedRect:fillR xRadius:3 yRadius:3] fill];
            }
            [NSGraphicsContext restoreGraphicsState];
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

    if ([ntype isEqualToString:@"clockFace"]) {
        wDrawClockFace(node, pal);
        return;
    }

    if ([ntype isEqualToString:@"calendarGrid"]) {
        wDrawCalendarGrid(node, pal);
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
                NSArray *glyph = wArr(row, @"glyph");
                CGFloat lead = [glyph count] ? 22.0 : 0.0;   // LIST_ICON_SLOT in widgets.py
                if (lead > 0) wDrawGlyph(glyph, NSMakeRect(fr.origin.x + 8, ry + 4, 16, 16), LMRawColor(pal.accentText));
                [wStr(row, @"title") drawInRect:NSMakeRect(fr.origin.x + 8 + lead, ry + 4,
                                                           MAX(16, fr.size.width - dw - 16 - lead), 17)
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
    CGFloat w = MAX(LMSizeDesktopCell, wDouble(model, @"width"));
    CGFloat h = MAX(LMSizeDesktopCell, wDouble(model, @"height"));
    NSRect rect = NSMakeRect(0, 0, w, h);

    if ((self = [super initWithContentRect:rect styleMask:NSBorderlessWindowMask backing:NSBackingStoreBuffered defer:NO])) {
        widgetID = [wStr(model, @"widget_id") copy];
        outputName = [chosenOut copy];
        layerRole = layer;
        posX = renderedX = (int)wInt(model, @"x");
        posY = renderedY = (int)wInt(model, @"y");
        springX = (LMSpring){.value = posX, .destination = posX, .spec = LMSpringSpatialDefault, .quantum = 0.25};
        springY = (LMSpring){.value = posY, .destination = posY, .spec = LMSpringSpatialDefault, .quantum = 0.25};
        springsReady = YES;
        keyboardEnabled = peek || wBool(model, @"flipped");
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
        [server desktopKeyboard:(keyboardEnabled ? 2 : 0) forWindow:[self windowNumber] top:posY left:posX];
    }
    return self;
}

- (void)dealloc {
    [widgetID release];
    [outputName release];
    [super dealloc];
}

- (void)updatePositionX:(int)x y:(int)y keyboard:(BOOL)kb {
    [self updatePositionX:x y:y keyboard:kb animated:NO];
}

- (void)seedSpringX:(double)x y:(double)y {
    springX = (LMSpring){.value = x, .destination = x, .velocity = 0, .spec = LMSpringSpatialDefault, .quantum = 0.25};
    springY = (LMSpring){.value = y, .destination = y, .velocity = 0, .spec = LMSpringSpatialDefault, .quantum = 0.25};
    renderedX = (int)llround(x);
    renderedY = (int)llround(y);
    springsReady = YES;
    [GSCurrentServer() desktopKeyboard:((keyboardEnabled || tempInlineKeyboard) ? 2 : 0) forWindow:[self windowNumber] top:renderedY left:renderedX];
}

- (void)setInlineKeyboard:(BOOL)on {
    if (tempInlineKeyboard == on) return;
    tempInlineKeyboard = on;
    BOOL active = keyboardEnabled || tempInlineKeyboard;
    [GSCurrentServer() desktopKeyboard:(active ? 2 : 0) forWindow:[self windowNumber] top:renderedY left:renderedX];
    if (active) [self makeKeyWindow];
}

- (void)updatePositionX:(int)x y:(int)y keyboard:(BOOL)kb animated:(BOOL)animated {
    BOOL kbChanged = (keyboardEnabled != kb);
    posX = x;
    posY = y;
    keyboardEnabled = kb;
    BOOL instant = !animated || !springsReady || LMReducedMotion();
    if (instant) {
        springX = (LMSpring){.value = x, .destination = x, .spec = LMSpringSpatialDefault, .quantum = 0.25};
        springY = (LMSpring){.value = y, .destination = y, .spec = LMSpringSpatialDefault, .quantum = 0.25};
        springsReady = YES;
        if (renderedX != x || renderedY != y || kbChanged) {
            renderedX = x;
            renderedY = y;
            [GSCurrentServer() desktopKeyboard:(kb ? 2 : 0) forWindow:[self windowNumber] top:posY left:posX];
        }
        return;
    }
    NSTimeInterval now = LMMotionNow();
    LMSpringTargetSpec(&springX, x, now, LMSpringSpatialDefault, NO);
    LMSpringTargetSpec(&springY, y, now, LMSpringSpatialDefault, NO);
    if (kbChanged) {
        [GSCurrentServer() desktopKeyboard:(kb ? 2 : 0) forWindow:[self windowNumber] top:renderedY left:renderedX];
    }
    [(WidgetAppController *)[NSApp delegate] ensureMotionTimer];
}

- (BOOL)advanceSpringsAt:(NSTimeInterval)now {
    BOOL moving = NO;
    if (springsReady) {
        BOOL mx = LMSpringAdvance(&springX, now);
        BOOL my = LMSpringAdvance(&springY, now);
        int nx = (int)llround(springX.value);
        int ny = (int)llround(springY.value);
        if (nx != renderedX || ny != renderedY) {
            renderedX = nx;
            renderedY = ny;
            [GSCurrentServer() desktopKeyboard:((keyboardEnabled || tempInlineKeyboard) ? 2 : 0) forWindow:[self windowNumber] top:ny left:nx];
        }
        moving |= mx || my;
    }
    WidgetCardView *cv = (WidgetCardView *)[self contentView];
    if ([cv isKindOfClass:[WidgetCardView class]]) {
        moving |= [cv advanceCardSpringsAt:now];
    }
    return moving;
}

// Secondary click means the card everywhere on it, including over its buttons and fields.
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSRightMouseDown) {
        [(WidgetCardView *)[self contentView] rightMouseDown:event];
        return;
    }
    // The keyboard went to another window or card. What was being typed here is saved, not lost.
    if ([event type] == NSAppKitDefined && [event subtype] == GSAppKitWindowFocusOut
        && [[self firstResponder] isKindOfClass:[NSText class]]
        && ![self makeFirstResponder:[self contentView]])   // the card keeps the keys in Quick Peek
        [self makeFirstResponder:nil];
    [super sendEvent:event];
}

- (void)layerClosed {
    surfaceClosed = YES;
    [super layerClosed];
}

- (BOOL)canBecomeKeyWindow { return keyboardEnabled || tempInlineKeyboard; }
- (BOOL)canBecomeMainWindow { return NO; }

- (void)layerEnteredOutput:(NSString *)name {
    [outputName autorelease];
    outputName = [name copy];
}
@end

// ============================================================================
// Expanded App Group Popover (`LMWLayerOverlay`) & Workspace Drop Strip
// ============================================================================

@interface WidgetWorkspaceStripView : NSView {
@public
    NSArray *workspaces;
    NSInteger activeIndex;
    NSInteger hoverSlot; // -1 none, 0..N-1 desk, count == +New
}
@end
@implementation WidgetWorkspaceStripView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)dealloc { [workspaces release]; [super dealloc]; }

+ (CGFloat)pillWidth { return 86.0; }
+ (CGFloat)pillGap { return 6.0; }
+ (CGFloat)stripHeight { return 42.0; }
+ (CGFloat)stripWidthForCount:(NSUInteger)count {
    NSUInteger slots = count + (count < 8 ? 1 : 0);
    return 12.0 + slots * [self pillWidth] + MAX(0, (NSInteger)slots - 1) * [self pillGap];
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    LMPalette pal = LMPaletteCurrent();
    NSRect outer = NSInsetRect([self bounds], 0.5, 0.5);
    NSBezierPath *bar = [NSBezierPath bezierPathWithRoundedRect:outer xRadius:21 yRadius:21];
    [[LMRawColor(pal.headerBg) colorWithAlphaComponent:0.95] setFill];
    [bar fill];
    [LMRawColor(pal.border) setStroke];
    [bar setLineWidth:1.0];
    [bar stroke];

    NSUInteger count = [workspaces count];
    NSUInteger slots = count + (count < 8 ? 1 : 0);
    CGFloat pw = [WidgetWorkspaceStripView pillWidth];
    CGFloat gap = [WidgetWorkspaceStripView pillGap];
    for (NSUInteger i = 0; i < slots; i++) {
        BOOL isNew = (i == count);
        NSInteger wsIdx = isNew ? -2 : wInt([workspaces objectAtIndex:i], @"index");
        BOOL isActive = (!isNew && wsIdx == activeIndex);
        BOOL isHover = ((NSInteger)i == hoverSlot);
        NSRect pill = NSMakeRect(6.0 + i * (pw + gap), 6.0, pw, 30.0);
        NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:15 yRadius:15];
        if (isHover) {
            [LMRawColor(pal.accentFill) setFill];
            [bp fill];
        } else if (isActive) {
            [LMRawColor(pal.accentSoft) setFill];
            [bp fill];
        } else {
            [[LMRawColor(pal.controlBg) colorWithAlphaComponent:0.55] setFill];
            [bp fill];
        }
        NSString *title = isNew ? @"+ New" : wStr([workspaces objectAtIndex:i], @"name");
        if (![title length]) title = [NSString stringWithFormat:@"Workspace %lu", (unsigned long)(i + 1)];
        NSColor *fg = isHover ? LMRawColor(pal.onAccent) : (isActive ? LMRawColor(pal.accentText) : LMRawColor(pal.ink));
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(12.0, (isHover || isActive) ? 600 : 500), NSFontAttributeName,
            fg, NSForegroundColorAttributeName, nil];
        NSString *fit = LMFit(title, pw - 12.0, attrs);
        NSSize sz = [fit sizeWithAttributes:attrs];
        [fit drawAtPoint:NSMakePoint(round(NSMidX(pill) - sz.width * 0.5), round(NSMidY(pill) - sz.height * 0.5))
          withAttributes:attrs];
    }
}
@end

@interface WidgetWorkspaceStripWindow : WidgetSurfaceWindow {
@public
    NSString *outputName;
    WidgetWorkspaceStripView *stripView;
}
@end
@implementation WidgetWorkspaceStripWindow
- (void)dealloc { [outputName release]; [super dealloc]; }
@end

@class WidgetGroupPopoverCardView;

@interface WidgetGroupMemberTileView : NSView {
@public
    WidgetGroupPopoverCardView *owner;
    NSString *groupID;
    NSString *desktopID;
    NSString *title;
    NSString *iconB64;
    NSInteger index;
    BOOL hovering;
    BOOL pressed;
    BOOL dragging;
    NSPoint dragStart;
    NSPoint dragCur;
}
@end

@interface WidgetGroupPopoverCardView : NSView <NSTextFieldDelegate> {
@public
    WidgetGroupPopoverWindow *popoverWindow;
    NSString *groupID;
    NSString *outputName;
    NSArray *items;
    NSTextField *nameField;
    NSInteger cols;
    BOOL draggingMember;
}
- (void)configureGroup:(NSDictionary *)groupModel output:(NSString *)output focusName:(BOOL)focusName;
- (void)memberDragFinished:(WidgetGroupMemberTileView *)tile atWindowPoint:(NSPoint)wp;
@end

@interface WidgetGroupPopoverWindow : WidgetSurfaceWindow {
@public
    NSString *groupID;
    NSString *outputName;
    WidgetGroupPopoverCardView *cardView;
}
- (void)dismissPopover;
@end

@interface WidgetGroupBackdropView : NSView {
@public
    WidgetGroupPopoverWindow *popover;
}
@end
@implementation WidgetGroupBackdropView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)drawRect:(NSRect)dirtyRect {
    [[NSColor clearColor] setFill];
    NSRectFillUsingOperation(dirtyRect, NSCompositeCopy);
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (popover && popover->cardView && !NSPointInRect(p, [popover->cardView frame])) {
        [popover dismissPopover];
        return;
    }
    [super mouseDown:event];
}
- (void)rightMouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (popover && popover->cardView && !NSPointInRect(p, [popover->cardView frame])) {
        [popover dismissPopover];
        return;
    }
}
- (void)otherMouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (popover && popover->cardView && !NSPointInRect(p, [popover->cardView frame])) {
        [popover dismissPopover];
        return;
    }
}
- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    if ([event keyCode] == 53 || ([chars length] && [chars characterAtIndex:0] == 27)) {
        [popover dismissPopover];
        return;
    }
    [super keyDown:event];
}
@end

@implementation WidgetGroupMemberTileView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)dealloc { [groupID release]; [desktopID release]; [title release]; [iconB64 release]; [super dealloc]; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    LMPalette pal = LMPaletteCurrent();
    if (hovering || pressed) {
        NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds], 2, 2) xRadius:10 yRadius:10];
        [[LMRawColor(pal.accentSoft) colorWithAlphaComponent:(pressed ? 0.65 : 0.40)] setFill];
        [bg fill];
    }
    NSRect iconR = NSMakeRect(36.0 - LMSizeDesktopIcon * 0.5, 6.0, LMSizeDesktopIcon, LMSizeDesktopIcon);
    NSImage *img = wDecodeIconB64(iconB64);
    if (img) {
        [img drawInRect:iconR fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0
         respectFlipped:YES hints:nil];
    } else {
        wDrawRoundedMonogram(title, iconR, pal);
    }
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(11.5, 500), NSFontAttributeName,
        LMRawColor(pal.ink), NSForegroundColorAttributeName, nil];
    NSString *fit = LMFit(title ?: @"", NSWidth([self bounds]) - 4.0, attrs);
    NSSize sz = [fit sizeWithAttributes:attrs];
    [fit drawAtPoint:NSMakePoint(round(NSMidX([self bounds]) - sz.width * 0.5), 54.0) withAttributes:attrs];
}

- (void)mouseDown:(NSEvent *)event {
    dragging = NO;
    pressed = YES;
    dragStart = [event locationInWindow];
    dragCur = dragStart;
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event {
    dragCur = [event locationInWindow];
    if (!dragging && hypot(dragCur.x - dragStart.x, dragCur.y - dragStart.y) >= LMDragThreshold) {
        dragging = YES;
        pressed = NO;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseUp:(NSEvent *)event {
    NSPoint wp = [event locationInWindow];
    pressed = NO;
    [self setNeedsDisplay:YES];
    if (dragging) {
        dragging = NO;
        [owner memberDragFinished:self atWindowPoint:wp];
        return;
    }
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"launch_app", @"op",
        desktopID ?: @"", @"desktop_id",
        [NSNumber numberWithBool:YES], @"close_group",
        nil]];
}

- (void)menuOpen:(id)sender {
    (void)sender;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"launch_app", @"op",
        desktopID ?: @"", @"desktop_id",
        [NSNumber numberWithBool:YES], @"close_group",
        nil]];
}

- (void)menuAddToDock:(id)sender {
    (void)sender;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"pin_app_to_dock", @"op",
        desktopID ?: @"", @"desktop_id",
        nil]];
}

- (void)menuMoveToDesktop:(id)sender {
    (void)sender;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"group_extract_app", @"op",
        groupID ?: @"", @"widget_id",
        [NSNumber numberWithInteger:index], @"index",
        [NSNumber numberWithBool:YES], @"place",
        nil]];
}

- (void)menuRemoveFromGroup:(id)sender {
    (void)sender;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"group_extract_app", @"op",
        groupID ?: @"", @"widget_id",
        [NSNumber numberWithInteger:index], @"index",
        [NSNumber numberWithBool:NO], @"place",
        nil]];
}

- (void)rightMouseDown:(NSEvent *)event {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Group App"] autorelease];
    NSMenuItem *openIt = [[[NSMenuItem alloc] initWithTitle:@"Open" action:@selector(menuOpen:) keyEquivalent:@""] autorelease];
    [openIt setTarget:self]; [menu addItem:openIt];
    NSMenuItem *dockIt = [[[NSMenuItem alloc] initWithTitle:@"Add to Dock" action:@selector(menuAddToDock:) keyEquivalent:@""] autorelease];
    [dockIt setTarget:self]; [menu addItem:dockIt];
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *deskIt = [[[NSMenuItem alloc] initWithTitle:@"Move to Desktop" action:@selector(menuMoveToDesktop:) keyEquivalent:@""] autorelease];
    [deskIt setTarget:self]; [menu addItem:deskIt];
    NSMenuItem *remIt = [[[NSMenuItem alloc] initWithTitle:@"Remove from Group" action:@selector(menuRemoveFromGroup:) keyEquivalent:@""] autorelease];
    [remIt setTarget:self]; [menu addItem:remIt];
    WidgetAppController *app = (WidgetAppController *)[NSApp delegate];
    NSPoint local = [event locationInWindow];
    NSPoint topPt = NSMakePoint(local.x, NSHeight([[self window] frame]) - local.y);
    [WidgetMenuWindow openMenu:menu forCard:self
                       display:wMenuDisplay(app->latestState, owner->outputName) output:owner->outputName
                            at:topPt fromKeyboard:NO];
}
@end

@implementation WidgetGroupPopoverCardView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)dealloc { [groupID release]; [outputName release]; [items release]; [nameField release]; [super dealloc]; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    LMPalette pal = LMPaletteCurrent();
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds], 0.5, 0.5) xRadius:20 yRadius:20];
    [[LMRawColor(pal.controlBg) colorWithAlphaComponent:0.96] setFill];
    [plate fill];
    [LMRawColor(pal.border) setStroke];
    [plate setLineWidth:1.0];
    [plate stroke];
}

- (void)commitName:(id)sender {
    (void)sender;
    NSString *nm = [nameField stringValue] ?: @"";
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"group_rename", @"op",
        groupID ?: @"", @"widget_id",
        nm, @"name",
        nil]];
}

- (void)controlTextDidEndEditing:(NSNotification *)note {
    (void)note;
    [self commitName:nameField];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)commandSelector {
    (void)control; (void)textView;
    if (sel_isEqual(commandSelector, @selector(cancelOperation:))) {
        [popoverWindow dismissPopover];
        return YES;
    }
    if (sel_isEqual(commandSelector, @selector(insertNewline:))) {
        [self commitName:nameField];
        [[self window] makeFirstResponder:[self superview]];
        return YES;
    }
    return NO;
}

- (void)configureGroup:(NSDictionary *)groupModel output:(NSString *)output focusName:(BOOL)focusName {
    [groupID release]; groupID = [wStr(groupModel, @"widget_id") copy];
    [outputName release]; outputName = [output copy];
    [items release]; items = [wArr(groupModel, @"group_items") retain];
    NSUInteger count = [items count];
    cols = (NSInteger)MIN(4, MAX(3, ceil(sqrt(MAX(1.0, (double)count)))));
    CGFloat pad = 16.0, tileW = 72.0, tileH = 74.0, gap = 8.0, headerH = 42.0;
    NSInteger rows = MAX(1, (NSInteger)((count + cols - 1) / cols));
    CGFloat cardW = pad * 2 + cols * tileW + (cols - 1) * gap;
    CGFloat cardH = pad + headerH + 8.0 + rows * tileH + MAX(0, rows - 1) * gap + pad;

    NSArray *existing = [[[self subviews] copy] autorelease];
    for (NSView *sv in existing) {
        if (sv != nameField) [sv removeFromSuperview];
    }
    if (!nameField) {
        nameField = [[NSTextField alloc] initWithFrame:NSMakeRect(pad, pad, cardW - pad * 2, 32.0)];
        [nameField setFont:LMFontWeight(15.0, 600)];
        [nameField setAlignment:NSCenterTextAlignment];
        [nameField setDrawsBackground:NO];
        [nameField setBackgroundColor:[NSColor clearColor]];
        [nameField setBezeled:NO];
        [nameField setDelegate:self];
        [nameField setTarget:self];
        [nameField setAction:@selector(commitName:)];
        [[nameField cell] setPlaceholderString:@"Group Name"];
        [self addSubview:nameField];
    }
    [nameField setFrame:NSMakeRect(pad, pad, cardW - pad * 2, 32.0)];
    [nameField setTextColor:LMRawColor(LMPaletteCurrent().ink)];
    if ([[self window] firstResponder] != nameField && [[self window] firstResponder] != [nameField currentEditor]) {
        [nameField setStringValue:wStr(groupModel, @"group_name")];
    }

    CGFloat gy0 = pad + headerH + 8.0;
    for (NSUInteger i = 0; i < count; i++) {
        NSDictionary *it = [items objectAtIndex:i];
        NSInteger r = (NSInteger)(i / (NSUInteger)cols);
        NSInteger c = (NSInteger)(i % (NSUInteger)cols);
        WidgetGroupMemberTileView *tv = [[[WidgetGroupMemberTileView alloc]
            initWithFrame:NSMakeRect(pad + c * (tileW + gap), gy0 + r * (tileH + gap), tileW, tileH)] autorelease];
        tv->owner = self;
        tv->groupID = [groupID copy];
        tv->desktopID = [wStr(it, @"desktop_id") copy];
        tv->title = [wStr(it, @"title") copy];
        tv->iconB64 = [wStr(it, @"icon") copy];
        tv->index = (NSInteger)i;
        [self addSubview:tv];
    }
    [self setFrameSize:NSMakeSize(cardW, cardH)];
    [self setNeedsDisplay:YES];
    if (focusName) {
        [[self window] makeFirstResponder:nameField];
    }
}

- (void)memberDragFinished:(WidgetGroupMemberTileView *)tile atWindowPoint:(NSPoint)wp {
    NSPoint localInCard = [self convertPoint:wp fromView:nil];
    if (NSPointInRect(localInCard, [self bounds])) {
        CGFloat pad = 16.0, tileW = 72.0, tileH = 74.0, gap = 8.0, gy0 = pad + 42.0 + 8.0;
        NSInteger c = MAX(0, MIN(cols - 1, (NSInteger)((localInCard.x - pad) / (tileW + gap))));
        NSInteger r = MAX(0, (NSInteger)((localInCard.y - gy0) / (tileH + gap)));
        NSInteger targetIdx = MAX(0, MIN((NSInteger)[items count] - 1, r * cols + c));
        if (targetIdx != tile->index) {
            [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
                @"group_reorder", @"op",
                groupID ?: @"", @"widget_id",
                [NSNumber numberWithInteger:tile->index], @"from",
                [NSNumber numberWithInteger:targetIdx], @"to",
                nil]];
        }
        return;
    }
    // Dragged outside the popover: extract onto the desktop at the release point.
    CGFloat winH = NSHeight([[self window] frame]);
    int dx = (int)round(wp.x - 36.0);
    int dy = (int)round((winH - wp.y) - 36.0);
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"group_extract_app", @"op",
        groupID ?: @"", @"widget_id",
        [NSNumber numberWithInteger:tile->index], @"index",
        [NSNumber numberWithInt:dx], @"x",
        [NSNumber numberWithInt:dy], @"y",
        outputName ?: @"", @"output",
        [NSNumber numberWithBool:YES], @"place",
        nil]];
    [popoverWindow dismissPopover];
}
@end

@implementation WidgetGroupPopoverWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (void)dealloc { [groupID release]; [outputName release]; [cardView release]; [super dealloc]; }
- (void)dismissPopover {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"group_close" forKey:@"op"]];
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
    [@"Your Widgets" drawAtPoint:NSMakePoint(38, 12) withAttributes:attrs];
}
@end

// ============================================================================
// Widget Studio ("Browse Widgets" & "Create My Widget" AI Studio)
// ============================================================================

@interface CatalogCardButton : LMBarButton {
@public
    NSString *templateID;
    NSString *previewSize;
    BOOL customizeMode;
}
@end
@implementation CatalogCardButton
- (void)dealloc { [templateID release]; [previewSize release]; [super dealloc]; }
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


// ============================================================================
// Create My Widget: the conversation on the left, the draft on the right
// ============================================================================

static CGFloat wWrappedHeight(NSString *text, NSFont *font, CGFloat width) {
    NSDictionary *attributes = [NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName];
    NSRect rect = [text boundingRectWithSize:NSMakeSize(MAX(1, width), CGFLOAT_MAX)
                                     options:NSStringDrawingUsesLineFragmentOrigin attributes:attributes];
    return ceil(NSHeight(rect));
}

static NSTextField *wLabel(NSString *text, CGFloat size, int weight, NSColor *color) {
    NSTextField *label = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [label setEditable:NO];
    [label setSelectable:NO];       // a caption is not a stop for Tab
    [label setBezeled:NO];
    [label setDrawsBackground:NO];
    [label setFont:LMFontWeight(size, weight)];
    [label setTextColor:color];
    [label setStringValue:text ?: @""];
    return label;
}

// One part of the conversation: what the owner asked, what came back, a note, a problem,
// or the facts about the current draft.
typedef enum { ChatRequest = 0, ChatAnswer, ChatNote, ChatProblem, ChatFacts } ChatTone;

static const CGFloat ChatPad = 12.0;

@interface ChatRowView : NSView {
@public
    NSString *text, *caption;   // caption: who answered, or the details of a problem
    ChatTone tone;
}
+ (ChatRowView *)rowWithText:(NSString *)text caption:(NSString *)caption tone:(ChatTone)tone width:(CGFloat)width;
@end

@implementation ChatRowView
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [text release]; [caption release]; [super dealloc]; }

+ (NSFont *)fontForTone:(ChatTone)tone {
    return LMFontWeight(tone == ChatNote || tone == ChatFacts ? 12.5 : 13.5, tone == ChatRequest ? 500 : 400);
}

// A request sits in a bubble on the trailing side. Facts sit in a box. The rest is plain text.
+ (CGFloat)textWidthForTone:(ChatTone)tone width:(CGFloat)width {
    if (tone == ChatRequest) return floor(width * 0.84) - 2 * ChatPad;
    if (tone == ChatFacts) return width - 2 * ChatPad;
    return width - (tone == ChatProblem ? ChatPad : 2);
}

+ (ChatRowView *)rowWithText:(NSString *)text caption:(NSString *)caption tone:(ChatTone)tone width:(CGFloat)width {
    CGFloat tw = [self textWidthForTone:tone width:width];
    CGFloat h = wWrappedHeight(text, [self fontForTone:tone], tw);
    if ([caption length]) h += 4 + wWrappedHeight(caption, LMFontWeight(11.5, tone == ChatFacts ? 600 : 400), tw);
    if (tone == ChatRequest) h += 16;
    if (tone == ChatFacts) h += 2 * ChatPad;
    ChatRowView *row = [[[ChatRowView alloc] initWithFrame:NSMakeRect(0, 0, width, h)] autorelease];
    row->text = [text copy];
    row->caption = [caption copy];
    row->tone = tone;
    return row;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    LMPalette pal = LMPaletteCurrent();
    CGFloat width = NSWidth([self bounds]), height = NSHeight([self bounds]);
    CGFloat tw = [ChatRowView textWidthForTone:tone width:width];
    NSFont *font = [ChatRowView fontForTone:tone];
    BOOL quiet = tone == ChatNote || tone == ChatFacts;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName, LMRawColor(quiet ? pal.mutedStrong : pal.ink), NSForegroundColorAttributeName, nil];
    NSDictionary *small = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(11.5, tone == ChatFacts ? 600 : 400), NSFontAttributeName,
        LMRawColor(pal.muted), NSForegroundColorAttributeName, nil];
    CGFloat th = wWrappedHeight(text, font, tw), x = 1, y = 0;
    if (tone == ChatRequest) {
        CGFloat bubbleW = MIN(tw, ceil([text sizeWithAttributes:attrs].width) + 2) + 2 * ChatPad;
        NSRect bubble = NSMakeRect(width - bubbleW, 0, bubbleW, height);
        [LMRawColor(pal.accentSoft) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:bubble xRadius:12 yRadius:12] fill];
        x = NSMinX(bubble) + ChatPad;
        y = 8;
        tw = bubbleW - 2 * ChatPad;
    } else if (tone == ChatProblem) {
        [LMRawColor(pal.critical) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, 1, 3, height - 2) xRadius:1.5 yRadius:1.5] fill];
        x = ChatPad;
    } else if (tone == ChatFacts) {
        NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds], 0.5, 0.5) xRadius:10 yRadius:10];
        [LMRawColor(pal.controlBg) setFill];
        [box fill];
        [LMRawColor(pal.border) setStroke];
        [box stroke];
        x = ChatPad;
        y = ChatPad;
        if ([caption length]) {     // its heading comes first
            CGFloat ch = wWrappedHeight(caption, [small objectForKey:NSFontAttributeName], tw);
            [caption drawInRect:NSMakeRect(x, y, tw, ch) withAttributes:small];
            [text drawInRect:NSMakeRect(x, y + ch + 4, tw, th) withAttributes:attrs];
            return;
        }
    }
    [text drawInRect:NSMakeRect(x, y, tw, th) withAttributes:attrs];
    if ([caption length]) [caption drawInRect:NSMakeRect(x, y + th + 4, tw, height - th - 4) withAttributes:small];
}

- (BOOL)accessibilityIsIgnored { return NO; }
- (NSString *)accessibilityRole { return NSAccessibilityStaticTextRole; }
- (NSString *)accessibilityLabel {
    return [caption length] ? [NSString stringWithFormat:@"%@. %@", text, caption] : text;
}
@end

@interface CreatePaneView : NSView {
@public
    WidgetAppController *controller;
    NSScrollView *chatScroll;
    NSTextField *promptField, *statusLabel;
    LMBarButton *sendBtn, *startOverBtn, *stopBtn;
    LMProgress *progress;
    FlippedCardBox *stageBox;
    LMSegments *sizeSegments;
    LMBarButton *flipBtn, *undoBtn, *redoBtn, *codeBtn, *commitBtn;
    NSScrollView *cardScroll;
    WidgetCardView *cardView;
    LMLoadingIndicator *previewLoader;
    NSTextField *previewStatus, *stageTitle, *stageHint;
    NSScrollView *codeScroll;
    NSTextView *codeText;
    NSArray *chatKey;       // what the conversation was last built from
    BOOL showingCode, wasWorking;
}
- (id)initWithFrame:(NSRect)frame controller:(WidgetAppController *)ctrl;
- (void)applyState:(NSDictionary *)state;
- (void)linkKeyViewsThen:(NSView *)onward;
- (void)focusPrompt;
- (void)undoDraft:(id)sender;
- (void)redoDraft:(id)sender;
@end

@implementation CreatePaneView
- (BOOL)isFlipped { return YES; }

- (LMBarButton *)button:(NSString *)name label:(NSString *)label action:(SEL)action {
    LMBarButton *button = [[LMBarButton alloc] initWithFrame:NSZeroRect];
    [button configure:name label:label selected:NO palette:LMPaletteCurrent()];
    [button setTarget:self];
    [button setAction:action];
    return button;
}

- (id)initWithFrame:(NSRect)frame controller:(WidgetAppController *)ctrl {
    if ((self = [super initWithFrame:frame])) {
        controller = ctrl;
        LMPalette pal = LMPaletteCurrent();

        // Its scroller is set with the conversation. Hiding it automatically lets AppKit add a horizontal one
        // while the window narrows, and the two then take turns until the stack runs out.
        chatScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
        [chatScroll setBorderType:NSNoBorder];
        [chatScroll setDrawsBackground:NO];
        [self addSubview:chatScroll];

        statusLabel = [wLabel(@"", 12.5, 400, LMRawColor(pal.muted)) retain];
        [self addSubview:statusLabel];
        progress = [[LMProgress alloc] initWithFrame:NSZeroRect];
        [progress setActive:NO];
        [self addSubview:progress];
        stopBtn = [self button:@"Stop Writing This Widget" label:@"Stop" action:@selector(stopDraft:)];
        [stopBtn setOutlined:YES];
        [self addSubview:stopBtn];

        // The field lives as long as the window, so what is being typed survives every update.
        promptField = [[NSTextField alloc] initWithFrame:NSZeroRect];
        [promptField setFont:LMFontWeight(13.5, 400)];
        [promptField setTarget:self];
        [promptField setAction:@selector(submitPrompt:)];
        [self addSubview:promptField];
        sendBtn = [self button:@"Create from Description" label:@"Create" action:@selector(submitPrompt:)];
        [sendBtn setPrimary:YES];
        [self addSubview:sendBtn];
        startOverBtn = [self button:@"Start Over with an Empty Draft" label:@"Start Over" action:@selector(startOver:)];
        [startOverBtn setOutlined:YES];
        [self addSubview:startOverBtn];

        stageBox = [[FlippedCardBox alloc] initWithFrame:NSZeroRect];
        stageBox->sidebarTone = YES;
        stageBox->radius = 14.0;
        [self addSubview:stageBox];

        stageTitle = [wLabel(@"Your widget appears here", 15, 600, LMRawColor(pal.ink)) retain];
        [stageTitle setAlignment:NSCenterTextAlignment];
        [stageBox addSubview:stageTitle];
        stageHint = [wLabel(@"Nothing goes on your desktop until you choose Add to Desktop.", 12.5, 400,
                            LMRawColor(pal.muted)) retain];
        [stageHint setAlignment:NSCenterTextAlignment];
        [stageBox addSubview:stageHint];

        sizeSegments = [[LMSegments alloc] initWithFrame:NSMakeRect(16, 14, 264, 32)
                                                  labels:[NSArray arrayWithObjects:@"Small", @"Medium", @"Large", @"Wide", nil]
                                                  target:self
                                                  action:@selector(draftSizeChanged:)];
        [stageBox addSubview:sizeSegments];
        flipBtn = [self button:@"Settings for This Widget" label:@"Settings" action:@selector(flipDraft:)];
        [flipBtn setTonal:YES];
        [stageBox addSubview:flipBtn];

        cardScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
        [cardScroll setDrawsBackground:NO];
        [cardScroll setBorderType:NSNoBorder];
        [stageBox addSubview:cardScroll];

        previewLoader = [[LMLoadingIndicator alloc] initWithFrame:NSZeroRect];
        [previewLoader setLabel:@"Getting live data"];
        [previewLoader setActive:NO];
        [stageBox addSubview:previewLoader];
        previewStatus = [wLabel(@"", 12, 400, LMRawColor(pal.muted)) retain];
        [stageBox addSubview:previewStatus];

        codeScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
        [codeScroll setHasVerticalScroller:YES];
        [codeScroll setBorderType:NSNoBorder];
        codeText = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 200, 200)];
        [codeText setEditable:NO];
        [codeText setSelectable:YES];
        [codeText setRichText:NO];
        [codeText setFont:LMCodeFont(12, NO)];
        [codeText setVerticallyResizable:YES];
        [codeText setHorizontallyResizable:NO];
        [[codeText textContainer] setWidthTracksTextView:NO];
        [codeText setMinSize:NSMakeSize(0, 0)];
        [codeText setMaxSize:NSMakeSize(1e7, 1e7)];
        [codeText setTextContainerInset:NSMakeSize(8, 8)];
        [codeScroll setDocumentView:codeText];
        [codeScroll setHidden:YES];
        [stageBox addSubview:codeScroll];

        undoBtn = [self button:@"Undo Last Change" label:@"Undo" action:@selector(undoDraft:)];
        [undoBtn setOutlined:YES];
        [stageBox addSubview:undoBtn];
        redoBtn = [self button:@"Redo Last Change" label:@"Redo" action:@selector(redoDraft:)];
        [redoBtn setOutlined:YES];
        [stageBox addSubview:redoBtn];
        codeBtn = [self button:@"View Code for This Widget" label:@"View Code" action:@selector(toggleCode:)];
        [codeBtn setOutlined:YES];
        [stageBox addSubview:codeBtn];
        commitBtn = [self button:@"Add to Desktop" label:@"Add to Desktop" action:@selector(commitDraft:)];
        [commitBtn setPrimary:YES];
        [stageBox addSubview:commitBtn];
    }
    return self;
}

- (void)dealloc {
    for (id view in [NSArray arrayWithObjects:chatScroll, promptField, statusLabel, sendBtn, startOverBtn, stopBtn,
                     progress, stageBox, sizeSegments, flipBtn, undoBtn, redoBtn, codeBtn, commitBtn, cardScroll,
                     previewLoader, previewStatus, stageTitle, stageHint, codeScroll, codeText, nil]) [view release];
    [cardView release];
    [chatKey release];
    [super dealloc];
}

- (void)send:(NSString *)op {
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:op forKey:@"op"]];
}

- (void)focusPrompt {
    [[self window] makeFirstResponder:promptField];
}

// Tab follows reading order: the request and its buttons, then the draft from its sizes down to Add to
// Desktop, then `onward`. The window's own loop arrives at the line under the conversation.
- (void)linkKeyViewsThen:(NSView *)onward {
    NSMutableArray *stops = [NSMutableArray arrayWithObjects:statusLabel, promptField, sendBtn, startOverBtn, stopBtn, nil];
    [stops addObjectsFromArray:[sizeSegments subviews]];
    [stops addObject:flipBtn];
    for (NSView *view in [cardView subviews])
        if ([view isKindOfClass:[NSControl class]]) [stops addObject:view];
    [stops addObjectsFromArray:[NSArray arrayWithObjects:undoBtn, redoBtn, codeBtn, commitBtn, nil]];
    if (onward) [stops addObject:onward];
    for (NSUInteger i = 0; i + 1 < [stops count]; i++)
        [[stops objectAtIndex:i] setNextKeyView:[stops objectAtIndex:i + 1]];
}

// An idea fills the request and waits. Nothing is sent until the owner chooses Create.
- (void)useIdea:(LMBarButton *)sender {
    [promptField setStringValue:[sender command] ?: @""];
    [self focusPrompt];
    NSText *editor = [promptField currentEditor];
    [editor setSelectedRange:NSMakeRange([[editor string] length], 0)];
}

- (void)submitPrompt:(id)sender {
    NSString *request = [[promptField stringValue]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![request length] || wBool(wSub(controller->latestState, @"draft"), @"working")) {
        [self focusPrompt];
        return;
    }
    [promptField setStringValue:@""];
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"draft_prompt", @"op", request, @"prompt", nil]];
    [self focusPrompt];
}

- (void)stopDraft:(id)sender { [self send:@"draft_cancel"]; }
- (void)undoDraft:(id)sender { [self send:@"draft_undo"]; }
- (void)redoDraft:(id)sender { [self send:@"draft_redo"]; }
- (void)flipDraft:(id)sender { [self send:@"draft_flip"]; }

- (void)startOver:(id)sender {
    showingCode = NO;
    [promptField setStringValue:@""];
    [self send:@"draft_reset"];
    [self focusPrompt];
}

- (void)toggleCode:(id)sender {
    showingCode = !showingCode;
    [self applyState:controller->latestState];
}

- (void)draftSizeChanged:(id)sender {
    NSInteger idx = [sizeSegments selectedIndex];
    NSString *sz = (idx == 0 ? @"small" : (idx == 1 ? @"medium" : (idx == 2 ? @"large" : @"wide")));
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"draft_size", @"op", sz, @"size", nil]];
}

- (void)commitDraft:(id)sender {
    // An edited widget stays on its own display.
    BOOL editing = [wStr(wSub(controller->latestState, @"draft"), @"editing_id") length] > 0;
    showingCode = NO;
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"draft_commit", @"op", editing ? @"" : [controller placementOutput], @"output", nil]];
}

// Rebuilt only when what it shows changes, and then it follows the newest line.
- (void)buildConversation:(NSDictionary *)draft width:(CGFloat)width palette:(LMPalette)pal {
    NSArray *messages = wArr(draft, @"messages");
    NSArray *ideas = wArr(draft, @"ideas");
    NSArray *facts = wArr(draft, @"facts");
    CGFloat clipH = NSHeight([chatScroll frame]);
    NSArray *key = [NSArray arrayWithObjects:messages, ideas, facts, wStr(draft, @"name"),
                    [NSNumber numberWithDouble:width], [NSNumber numberWithDouble:clipH],
                    [NSNumber numberWithUnsignedInt:pal.windowBg ^ pal.accentSoft], nil];
    if ([key isEqual:chatKey]) return;
    [chatKey release];
    chatKey = [key retain];

    CGFloat rowW = width - 14;      // leave the scroller its lane
    FlippedContainerView *doc = [[[FlippedContainerView alloc] initWithFrame:NSMakeRect(0, 0, width, 10)] autorelease];
    CGFloat y = 4;
    if (![messages count] && wBool(draft, @"empty")) {
        NSTextField *title = wLabel(@"What would you like on your desktop?", 17, 600, LMRawColor(pal.ink));
        [title setFrame:NSMakeRect(0, y, rowW, 24)];
        [doc addSubview:title];
        y += 30;
        ChatRowView *lead = [ChatRowView rowWithText:@"Describe it in your own words, or start from an idea. You can change it afterwards."
                                             caption:nil tone:ChatNote width:rowW];
        [lead setFrameOrigin:NSMakePoint(0, y)];
        [doc addSubview:lead];
        y += NSHeight([lead frame]) + 14;
        CGFloat x = 0;
        for (NSDictionary *idea in ideas) {
            LMBarButton *chip = [[[LMBarButton alloc] initWithFrame:NSMakeRect(0, 0, 120, 30)] autorelease];
            [chip configure:wStr(idea, @"prompt") label:wStr(idea, @"label") selected:NO palette:pal];
            [chip setToolTip:wStr(idea, @"prompt")];
            [chip setTonal:YES];
            [chip setTarget:self];
            [chip setAction:@selector(useIdea:)];
            CGFloat chipW = MIN(rowW, MAX(72, ceil([chip fittingSize].width)));
            if (x > 0 && x + chipW > rowW) {
                x = 0;
                y += 36;
            }
            [chip setFrame:NSMakeRect(x, y, chipW, 30)];
            [doc addSubview:chip];
            x += chipW + 8;
        }
        if ([ideas count]) y += 36;
    }
    for (NSDictionary *message in messages) {
        NSString *role = wStr(message, @"role");
        ChatTone tone = [role isEqualToString:@"user"] ? ChatRequest
            : [role isEqualToString:@"error"] ? ChatProblem
            : [role isEqualToString:@"note"] ? ChatNote : ChatAnswer;
        NSString *caption = tone == ChatProblem ? wStr(message, @"detail") : (tone == ChatAnswer ? wStr(message, @"stamp") : nil);
        ChatRowView *row = [ChatRowView rowWithText:wStr(message, @"text") caption:caption tone:tone width:rowW];
        [row setFrameOrigin:NSMakePoint(0, y)];
        [doc addSubview:row];
        y += NSHeight([row frame]) + 14;
    }
    if ([facts count]) {
        ChatRowView *about = [ChatRowView rowWithText:[facts componentsJoinedByString:@"\n"]
                                              caption:[@"About " stringByAppendingString:wStr(draft, @"name")]
                                                 tone:ChatFacts width:rowW];
        [about setFrameOrigin:NSMakePoint(0, y)];
        [doc addSubview:about];
        y += NSHeight([about frame]) + 8;
    }
    [doc setFrameSize:NSMakeSize(width, MAX(y, clipH))];
    [chatScroll setHasVerticalScroller:(y > clipH)];
    [chatScroll setDocumentView:doc];
    [[chatScroll contentView] scrollToPoint:NSMakePoint(0, MAX(0, y - clipH))];
    [chatScroll reflectScrolledClipView:[chatScroll contentView]];
}

- (void)applyState:(NSDictionary *)state {
    if (!state) return;
    LMPalette pal = LMPaletteCurrent();
    NSDictionary *draft = wSub(state, @"draft");
    BOOL empty = wBool(draft, @"empty"), working = wBool(draft, @"working");
    BOOL valid = wBool(wSub(draft, @"validation"), @"valid");
    NSString *agent = wStr(draft, @"agent");
    CGFloat W = NSWidth([self bounds]), H = NSHeight([self bounds]);
    CGFloat leftW = MAX(300, floor((W - 20) * 0.44));
    CGFloat stageX = leftW + 20, stageW = MAX(280, W - stageX);
    BOOL compact = stageW < 430;
    if (empty) showingCode = NO;

    // ---- Left: the conversation, a status strip that is always there, and the request field.
    CGFloat stripH = 46, composerY = H - 74, stripY = composerY - stripH - 6;
    [chatScroll setFrame:NSMakeRect(0, 0, leftW, MAX(60, stripY - 8))];
    [self buildConversation:draft width:leftW - [NSScroller scrollerWidth] - 2 palette:pal];

    [stopBtn configure:@"Stop Writing This Widget" label:@"Stop" selected:NO palette:pal];
    [stopBtn setOutlined:YES];
    [stopBtn setHidden:!working];
    [stopBtn setFrame:NSMakeRect(leftW - 64, stripY + 6, 64, 32)];
    if (working) {
        NSString *phase = wStr(draft, @"phase");
        [statusLabel setStringValue:phase];
        [statusLabel setTextColor:LMRawColor(pal.ink)];
        [statusLabel setFont:LMFontWeight(13, 500)];
        [statusLabel setFrame:NSMakeRect(0, stripY + 2, leftW - 76, 18)];
        [progress setFrame:NSMakeRect(0, stripY + 26, leftW - 76, LMSizeProgressHeight)];
        [progress setCompleted:0 total:0 label:phase];
        if (!wasWorking) [progress setWorkingDelayed:YES];
    } else {
        if (wasWorking) [progress setActive:NO];
        NSString *about;
        if (empty) about = [agent length]
            ? [NSString stringWithFormat:@"Ready-made widgets appear at once. Anything else is written for you by %@.", agent]
            : @"No assistant is connected, so only ready-made widgets can be made here. Connect one in System Settings → Actions & AI.";
        else about = [agent length]
            ? [NSString stringWithFormat:@"Describe a change and %@ makes it, or add the widget as it is.", agent]
            : @"Change its name, size, units or place here, or add it as it is. Other changes need an assistant from System Settings → Actions & AI.";
        [statusLabel setStringValue:about];
        [statusLabel setTextColor:LMRawColor(pal.muted)];
        [statusLabel setFont:LMFontWeight(12, 400)];
        [statusLabel setFrame:NSMakeRect(0, stripY + 4, leftW, 36)];
    }
    wasWorking = working;

    [promptField setFrame:NSMakeRect(0, composerY, leftW, 34)];
    [[promptField cell] setPlaceholderString:(empty ? @"Describe your widget…" : @"Describe a change…")];
    [sendBtn configure:(empty ? @"Create from Description" : @"Update from Description") label:(empty ? @"Create" : @"Update")
              selected:NO palette:pal];
    [sendBtn setPrimary:YES];
    [sendBtn setEnabled:!working];
    [sendBtn setFrame:NSMakeRect(0, composerY + 42, 96, 32)];
    [startOverBtn configure:@"Start Over with an Empty Draft" label:@"Start Over" selected:NO palette:pal];
    [startOverBtn setOutlined:YES];
    [startOverBtn setHidden:(empty && ![wArr(draft, @"messages") count])];
    [startOverBtn setFrame:NSMakeRect(104, composerY + 42, 104, 32)];

    // ---- Right: the draft.
    [stageBox setFrame:NSMakeRect(stageX, 0, stageW, H)];
    [stageBox setNeedsDisplay:YES];
    CGFloat areaY = 58, bottomY = H - 48, areaH = MAX(60, bottomY - 34 - areaY);
    [stageTitle setHidden:!empty];
    [stageHint setHidden:!empty];
    [stageTitle setTextColor:LMRawColor(pal.ink)];
    [stageHint setTextColor:LMRawColor(pal.muted)];
    [stageTitle setFrame:NSMakeRect(16, floor(H * 0.5) - 30, stageW - 32, 22)];
    [stageHint setFrame:NSMakeRect(24, floor(H * 0.5), stageW - 48, 36)];
    for (NSView *view in [NSArray arrayWithObjects:sizeSegments, flipBtn, undoBtn, redoBtn, codeBtn, commitBtn, nil])
        [view setHidden:empty];
    [cardScroll setHidden:(empty || showingCode)];
    [codeScroll setHidden:!showingCode];
    [sizeSegments setHidden:(empty || showingCode)];
    [flipBtn setHidden:(empty || showingCode)];
    if (empty) {
        [previewLoader setActive:NO];
        [previewStatus setHidden:YES];
        [cardView removeFromSuperview];
        [cardView release];
        cardView = nil;
        return;
    }

    NSString *size = wStr(draft, @"size");
    [sizeSegments setFrame:NSMakeRect(16, 14, MIN(264, stageW - 32 - 104), 32)];
    NSInteger szIdx = [size isEqualToString:@"small"] ? 0 : ([size isEqualToString:@"medium"] ? 1 : ([size isEqualToString:@"large"] ? 2 : 3));
    [sizeSegments setSelectedIndex:szIdx];
    BOOL flipped = wBool(draft, @"flipped");
    [flipBtn configure:(flipped ? @"Front of This Widget" : @"Settings for This Widget")
                 label:(flipped ? @"Front" : @"Settings") selected:flipped palette:pal];
    [flipBtn setTonal:YES];
    [flipBtn setFrame:NSMakeRect(stageW - 16 - 96, 14, 96, 32)];

    CGFloat cw = MAX(168, wDouble(draft, @"width")), ch = MAX(168, wDouble(draft, @"height"));
    NSRect area = NSMakeRect(8, areaY, stageW - 16, areaH);
    if (showingCode) {
        NSDictionary *code = wSub(draft, @"code");
        NSString *source = wStr(code, @"source");
        NSString *listing = [NSString stringWithFormat:@"widget.json\n\n%@%@", wStr(code, @"manifest"),
            [source length] ? [@"\n\n\nsource.py\n\n" stringByAppendingString:source] : @""];
        if (![[codeText string] isEqualToString:listing]) {
            [codeText setString:listing];
            // A long address breaks between characters, so none of it is ever out of sight.
            NSMutableParagraphStyle *wrap = [[[NSMutableParagraphStyle alloc] init] autorelease];
            [wrap setLineBreakMode:NSLineBreakByCharWrapping];
            [[codeText textStorage] addAttribute:NSParagraphStyleAttributeName value:wrap
                                           range:NSMakeRange(0, [listing length])];
        }
        [codeText setBackgroundColor:LMRawColor(pal.controlBg)];
        [codeText setTextColor:LMRawColor(pal.ink)];
        [codeScroll setFrame:NSMakeRect(12, 14, stageW - 24, bottomY - 34 - 14)];
        // The text is exactly as wide as what can be seen, so wrapping happens inside the view.
        CGFloat codeW = [codeScroll contentSize].width;
        if (fabs(NSWidth([codeText frame]) - codeW) > 0.5) {
            [codeText setFrameSize:NSMakeSize(codeW, NSHeight([codeText frame]))];
            [[codeText textContainer] setContainerSize:NSMakeSize(codeW - 16, 1e7)];
            [codeText sizeToFit];
        }
    } else {
        // A card taller than the window scrolls inside the stage. It never covers the buttons.
        [cardScroll setFrame:area];
        BOOL scrolls = ch > NSHeight(area);
        [cardScroll setHasVerticalScroller:scrolls];
        [cardScroll setHasHorizontalScroller:(cw > NSWidth(area))];
        NSSize clip = [cardScroll contentSize];
        NSRect cardFrame = NSMakeRect(MAX(0, floor((clip.width - cw) * 0.5)), MAX(0, floor((clip.height - ch) * 0.5)), cw, ch);
        if (!cardView || !NSEqualSizes([cardView frame].size, cardFrame.size)) {
            [cardView release];
            cardView = [[WidgetCardView alloc] initWithFrame:cardFrame];
            FlippedContainerView *holder = [[[FlippedContainerView alloc] initWithFrame:NSZeroRect] autorelease];
            [holder addSubview:cardView];
            [cardScroll setDocumentView:holder];
        }
        [[cardView superview] setFrameSize:NSMakeSize(MAX(clip.width, cw), MAX(clip.height, ch))];
        [cardView setFrame:cardFrame];
        [cardView configureWithModel:draft draft:YES peek:NO];
        [cardView setNeedsDisplay:YES];
    }

    // Under the preview: whether it is live, or how to change the files by hand.
    BOOL loading = wBool(draft, @"loading") && !showingCode;
    NSString *status = showingCode
        ? @"To edit these, add the widget and choose Show Widget Files from its menu."
        : loading ? @"Getting live data…"
        : !valid ? @"This draft has a layout problem. Describe a change, or start over."
        : wBool(draft, @"live") ? @"Live preview" : @"";
    CGFloat statusY = bottomY - 30;
    [previewLoader setFrame:NSMakeRect(16, statusY, LMSizeLoading, LMSizeLoading)];
    if (loading != [previewLoader isWorking]) {
        if (loading) [previewLoader setWorkingDelayed:YES];
        else [previewLoader setActive:NO];
    }
    [previewStatus setHidden:NO];
    [previewStatus setStringValue:status];
    [previewStatus setTextColor:LMRawColor(!valid && !showingCode ? pal.critical : pal.muted)];
    [previewStatus setFrame:NSMakeRect(loading ? 16 + LMSizeLoading + 8 : 16, statusY + 2, stageW - 32 - (loading ? 28 : 0), 18)];

    CGFloat step = compact ? 52 : 60;
    // Configured on every pass so each button follows a change of appearance.
    [undoBtn configure:@"Undo Last Change" label:@"Undo" selected:NO palette:pal];
    [redoBtn configure:@"Redo Last Change" label:@"Redo" selected:NO palette:pal];
    [undoBtn setOutlined:YES];
    [redoBtn setOutlined:YES];
    [undoBtn setEnabled:(wBool(draft, @"can_undo") && !working)];
    [redoBtn setEnabled:(wBool(draft, @"can_redo") && !working)];
    [undoBtn setFrame:NSMakeRect(16, bottomY, step, 32)];
    [redoBtn setFrame:NSMakeRect(16 + step + 4, bottomY, step, 32)];
    [codeBtn configure:(showingCode ? @"Preview This Widget" : @"View Code for This Widget")
                 label:(showingCode ? @"Preview" : (compact ? @"Code" : @"View Code")) selected:showingCode palette:pal];
    [codeBtn setOutlined:YES];
    [codeBtn setFrame:NSMakeRect(16 + 2 * step + 12, bottomY, compact ? 72 : 96, 32)];
    BOOL editing = [wStr(draft, @"editing_id") length] > 0;
    CGFloat commitW = compact ? 132 : 150;
    [commitBtn configure:(editing ? @"Update Widget on Desktop" : @"Add to Desktop")
                   label:(editing ? @"Update Widget" : @"Add to Desktop") selected:NO palette:pal];
    [commitBtn setPrimary:YES];
    [commitBtn setEnabled:(valid && !working)];
    [commitBtn setFrame:NSMakeRect(stageW - 16 - commitW, bottomY, commitW, 32)];
}
@end

@implementation WidgetInlineTextField
- (void)dealloc {
    [widgetID release];
    [actionName release];
    [actionArgs release];
    [stateKey release];
    [super dealloc];
}
- (void)mouseDown:(NSEvent *)event {
    if ([[self window] isKindOfClass:[WidgetLayerWindow class]]) {
        [(WidgetLayerWindow *)[self window] setInlineKeyboard:YES];
    }
    [super mouseDown:event];
}
- (void)textDidEndEditing:(NSNotification *)note {
    [super textDidEndEditing:note];
    if ([[self window] isKindOfClass:[WidgetLayerWindow class]]) {
        [(WidgetLayerWindow *)[self window] setInlineKeyboard:NO];
    }
}
- (void)cancelOperation:(id)sender {
    (void)sender;
    [[self window] makeFirstResponder:nil];
    if ([[self window] isKindOfClass:[WidgetLayerWindow class]]) {
        [(WidgetLayerWindow *)[self window] setInlineKeyboard:NO];
    }
}
- (void)drawRect:(NSRect)dirtyRect {
    LMPalette pal = LMPaletteCurrent();
    BOOL focused = ([self currentEditor] != nil) || ([[self window] isKeyWindow] && [[self window] firstResponder] == self);
    NSRect face = NSInsetRect([self bounds], 1.0, 1.0);
    CGFloat r = MIN((CGFloat)LMRadiusField, NSHeight(face) * 0.5);
    NSBezierPath *well = [NSBezierPath bezierPathWithRoundedRect:face xRadius:r yRadius:r];
    [LMRawColor(focused ? pal.canvas : pal.fieldBg) setFill];
    [well fill];
    [LMRawColor(focused ? pal.accentFocus : pal.fieldBorder) setStroke];
    [well setLineWidth:(focused ? LMStrokeFocus : 1.0)];
    [well stroke];
    [super drawRect:dirtyRect];
}
@end

@interface CatalogRowBox : FlippedCardBox {
@public
    NSString *templateID;
    NSTextField *titleLabel, *descriptionLabel;
    CatalogCardButton *addButton;
    BOOL selected;
    id clickTarget;
    SEL clickAction;
}
@end
@implementation CatalogRowBox
- (void)dealloc {
    [templateID release];
    [super dealloc];
}
- (NSView *)hitTest:(NSPoint)point {
    NSView *hit = [super hitTest:point];
    return hit == titleLabel || hit == descriptionLabel ? self : hit;
}
- (void)mouseDown:(NSEvent *)event {
    (void)event;
    if (clickTarget && clickAction) [NSApp sendAction:clickAction to:clickTarget from:self];
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    LMPalette pal = LMPaletteCurrent();
    NSRect r = NSInsetRect([self bounds], 0.5, 0.5);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius];
    if (selected) {
        [LMRawColor(pal.accentSoft) setFill];
        [p fill];
        [LMRawColor(pal.accentFocus) setStroke];
        [p setLineWidth:1.5];
        [p stroke];
    } else {
        [LMRawColor(pal.controlBg) setFill];
        [p fill];
        [LMRawColor(pal.border) setStroke];
        [p setLineWidth:1.0];
        [p stroke];
    }
}
@end

@interface BrowseSearchPillView : NSView {
@public
    NSTextField *field;
}
@end
@implementation BrowseSearchPillView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    LMPalette pal = LMPaletteCurrent();
    BOOL focused = field && (([field currentEditor] != nil)
        || ([[self window] isKeyWindow] && [[self window] firstResponder] == field));
    NSRect b = [self bounds];
    NSRect face = NSInsetRect(b, 1.0, 1.0);
    CGFloat r = NSHeight(face) * 0.5;
    NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:face xRadius:r yRadius:r];
    [LMRawColor(focused ? pal.canvas : pal.fieldBg) setFill];
    [pill fill];
    [LMRawColor(focused ? pal.accentFocus : pal.fieldBorder) setStroke];
    [pill setLineWidth:(focused ? LMStrokeFocus : 1.0)];
    [pill stroke];
    LMDrawIcon(LMIconSearch, NSMakeRect(10, round((NSHeight(b) - 15.0) * 0.5), 15.0, 15.0),
               LMRawColor(pal.muted), NO);
}
@end

@interface StudioRootView : NSView <NSTextFieldDelegate, LMSidebarOwner> {
@public
    WidgetAppController *controller;
    LMSegments *modeSegments;
    LMBarButton *headerCreateBtn;
    NSTextField *placementLabel;
    PlacementChoice *placementChoice;
    NSView *browseFilterBar;
    LMBarButton *browseToggle;
    LMPane browsePage;
    BOOL compactBrowse;
    NSString *forwardTemplateID;
    LMSegments *browseCategorySegments;
    BrowseSearchPillView *searchPillView;
    NSTextField *searchField;
    LMBarButton *clearSearchBtn;
    NSTextField *matchCountLabel;
    NSScrollView *leftScroll;
    NSView *rightStage;
    FlippedCardBox *browsePreviewStage;
    NSTextField *browseTitleLabel;
    NSTextField *browseMetaLabel;
    NSTextField *browseDescLabel;
    LMSegments *browseSizeSegments;
    NSArray *browseSizeKeys;
    NSTextField *browseSingleSizeLabel;
    NSTextField *browseAddedLabel;
    NSString *addedTemplateID;    // the design last added from here, while it is still shown
    NSUInteger countBeforeAdding;
    NSScrollView *browseCardScroll;
    WidgetCardView *browseCardView;
    CatalogCardButton *browseCustomizeBtn;
    CatalogCardButton *browseAddBtn;
    NSString *selectedTemplateID;
    NSString *selectedPreviewSize;
    NSArray *lastFilteredIDs;
    CreatePaneView *createPane;
    NSArray *bodyKey;        // what Browse or On My Desktop was last built from
    NSInteger shownMode;
}
- (void)rebuildWithState:(NSDictionary *)state;
- (BOOL)advancePreviewSpringsAt:(NSTimeInterval)now;
- (void)clearSearch:(id)sender;
- (void)linkHeaderAndTabsForMode:(NSInteger)modeIdx to:(NSView *)firstStop;
@end

static NSString *wSizeText(NSString *sz) {
    return [sz capitalizedString] ?: @"";
}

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
        [placementLabel setEditable:NO]; [placementLabel setSelectable:NO]; [placementLabel setBezeled:NO]; [placementLabel setDrawsBackground:NO];
        [placementLabel setFont:LMFontWeight(13, 400)];
        [placementLabel setStringValue:@"Place on"];
        [self addSubview:placementLabel];
        placementChoice = [[PlacementChoice alloc] initWithFrame:NSZeroRect pullsDown:NO];
        [placementChoice setToolTip:@"Place new widgets on"];
        [placementChoice setTarget:self];
        [placementChoice setAction:@selector(placementChanged:)];
        [self addSubview:placementChoice];

        // Persistent Browse filter bar (survives rebuildWithState so searchField never drops focus).
        browseFilterBar = [[FlippedContainerView alloc] initWithFrame:NSZeroRect];
        browsePage = LMList;
        browseToggle = [[LMBarButton alloc] initWithFrame:NSZeroRect];
        [browseToggle setTarget:self];
        [browseToggle setAction:@selector(toggleCatalog:)];
        [browseFilterBar addSubview:browseToggle];
        browseCategorySegments = [[LMSegments alloc]
            initWithFrame:NSMakeRect(0, 0, 500, 32)
                   labels:[NSArray arrayWithObjects:@"All", @"Time & Weather", @"Productivity", @"System & Media", @"Utilities & AI", nil]
                   target:self
                   action:@selector(categorySegmentChanged:)];
        [browseCategorySegments setEqualWidths:NO];
        [browseFilterBar addSubview:browseCategorySegments];

        searchPillView = [[BrowseSearchPillView alloc] initWithFrame:NSMakeRect(0, 0, 220, 32)];
        searchField = [[NSTextField alloc] initWithFrame:NSMakeRect(30, 5, 182, 22)];
        [searchField setDrawsBackground:NO];
        [searchField setBezeled:NO];
        [searchField setBordered:NO];
        [searchField setFocusRingType:NSFocusRingTypeNone];
        [searchField setFont:LMFontWeight(13, 400)];
        [searchField setDelegate:self];
        [searchField setTarget:self];
        [searchField setAction:@selector(searchChanged:)];
        if ([searchField respondsToSelector:@selector(cell)] && [[searchField cell] respondsToSelector:@selector(setPlaceholderString:)]) {
            [[searchField cell] setPlaceholderString:@"Search widgets…"];
        }
        [searchField setToolTip:@"Search widgets (Ctrl+F)"];
        searchPillView->field = searchField;
        [searchPillView addSubview:searchField];
        [browseFilterBar addSubview:searchPillView];

        clearSearchBtn = [[LMBarButton alloc] initWithFrame:NSMakeRect(0, 0, 28, 28)];
        [clearSearchBtn configure:@"Clear Search" label:@"×" selected:NO palette:LMPaletteCurrent()];
        [clearSearchBtn setTarget:self];
        [clearSearchBtn setAction:@selector(clearSearch:)];
        [clearSearchBtn setHidden:YES];
        [browseFilterBar addSubview:clearSearchBtn];

        matchCountLabel = [wLabel(@"", 12, 400, LMRawColor(LMPaletteCurrent().muted)) retain];
        [matchCountLabel setAlignment:NSRightTextAlignment];
        [browseFilterBar addSubview:matchCountLabel];
        [self addSubview:browseFilterBar];

        leftScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(24, LMSizeHeader + 54, 340, NSHeight(frame) - LMSizeHeader - 74)];
        [leftScroll setHasVerticalScroller:YES];
        [leftScroll setDrawsBackground:NO];
        [leftScroll setBorderType:NSNoBorder];
        [self addSubview:leftScroll];

        rightStage = [[FlippedContainerView alloc] initWithFrame:NSMakeRect(380, LMSizeHeader + 54, NSWidth(frame) - 404, NSHeight(frame) - LMSizeHeader - 74)];
        [self addSubview:rightStage];

        browsePreviewStage = [[FlippedCardBox alloc] initWithFrame:NSZeroRect];
        browsePreviewStage->sidebarTone = YES;
        browsePreviewStage->radius = 12.0;
        [browsePreviewStage setHidden:YES];
        [self addSubview:browsePreviewStage];

        browseTitleLabel = [wLabel(@"", 16, 600, LMRawColor(LMPaletteCurrent().ink)) retain];
        [browsePreviewStage addSubview:browseTitleLabel];
        browseMetaLabel = [wLabel(@"", 12, 500, LMRawColor(LMPaletteCurrent().accentText)) retain];
        [browsePreviewStage addSubview:browseMetaLabel];
        browseDescLabel = [wLabel(@"", 13, 400, LMRawColor(LMPaletteCurrent().muted)) retain];
        [browsePreviewStage addSubview:browseDescLabel];
        browseSingleSizeLabel = [wLabel(@"", 12, 500, LMRawColor(LMPaletteCurrent().muted)) retain];
        [browsePreviewStage addSubview:browseSingleSizeLabel];

        browseAddedLabel = [wLabel(@"Added to your desktop", 12, 500, LMRawColor(LMPaletteCurrent().muted)) retain];
        [browseAddedLabel setHidden:YES];
        [browsePreviewStage addSubview:browseAddedLabel];

        browseCardScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
        [browseCardScroll setDrawsBackground:NO];
        [browseCardScroll setBorderType:NSNoBorder];
        [browsePreviewStage addSubview:browseCardScroll];

        browseCustomizeBtn = [[CatalogCardButton alloc] initWithFrame:NSZeroRect];
        browseCustomizeBtn->customizeMode = YES;
        [browseCustomizeBtn configure:@"Customize Widget" label:@"Customize…" selected:NO palette:LMPaletteCurrent()];
        [browseCustomizeBtn setOutlined:YES];
        [browseCustomizeBtn setTarget:self];
        [browseCustomizeBtn setAction:@selector(placeOrCustomizeTemplate:)];
        [browsePreviewStage addSubview:browseCustomizeBtn];

        browseAddBtn = [[CatalogCardButton alloc] initWithFrame:NSZeroRect];
        browseAddBtn->customizeMode = NO;
        [browseAddBtn configure:@"Add to Desktop" label:@"Add to Desktop" selected:NO palette:LMPaletteCurrent()];
        [browseAddBtn setPrimary:YES];
        [browseAddBtn setTarget:self];
        [browseAddBtn setAction:@selector(placeOrCustomizeTemplate:)];
        [browsePreviewStage addSubview:browseAddBtn];

        createPane = [[CreatePaneView alloc] initWithFrame:NSZeroRect controller:ctrl];
        [createPane setHidden:YES];
        [self addSubview:createPane];
        shownMode = -1;
    }
    return self;
}

- (void)dealloc {
    [modeSegments release];
    [headerCreateBtn release];
    [placementLabel release];
    [placementChoice release];
    [browseFilterBar release];
    [browseToggle release];
    [forwardTemplateID release];
    [browseCategorySegments release];
    [searchPillView release];
    [searchField release];
    [clearSearchBtn release];
    [matchCountLabel release];
    [leftScroll release];
    [rightStage release];
    [browsePreviewStage release];
    [browseTitleLabel release];
    [browseMetaLabel release];
    [browseDescLabel release];
    [browseSizeSegments release];
    [browseSizeKeys release];
    [browseSingleSizeLabel release];
    [browseAddedLabel release];
    [addedTemplateID release];
    [browseCardScroll release];
    [browseCardView release];
    [browseCustomizeBtn release];
    [browseAddBtn release];
    [selectedTemplateID release];
    [selectedPreviewSize release];
    [lastFilteredIDs release];
    [createPane release];
    [bodyKey release];
    [super dealloc];
}

- (BOOL)advancePreviewSpringsAt:(NSTimeInterval)now {
    BOOL moving = NO;
    if (browseCardView) moving |= [browseCardView advanceCardSpringsAt:now];
    if (createPane && createPane->cardView) moving |= [createPane->cardView advanceCardSpringsAt:now];
    return moving;
}

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (shownMode == 0 && ([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask))) {
        NSString *chars = [[event charactersIgnoringModifiers] lowercaseString];
        if ([chars isEqualToString:@"f"] || ([chars length] && [chars characterAtIndex:0] == 6)) {
            [[self window] makeFirstResponder:searchField];
            [searchPillView setNeedsDisplay:YES];
            return YES;
        }
    }
    return [super performKeyEquivalent:event];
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

- (void)sidebarShowPage:(LMPane)pane {
    browsePage = pane;
}

- (void)layoutCatalog {
    // A divider drag changes the available pane widths without changing the broker snapshot.
    [bodyKey release];
    bodyKey = nil;
    [self rebuildWithState:controller->latestState];
}

- (void)toggleCatalog:(id)sender {
    if (compactBrowse) {
        [forwardTemplateID release];
        forwardTemplateID = browsePage == LMDetail ? [selectedTemplateID copy] : nil;
    }
    LMSidebarToggle(self);
    if (compactBrowse) [[self window] makeFirstResponder:browseToggle];
}

- (id)lumenNavigationIdentity { return selectedTemplateID; }

- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    if (shownMode != 0 || !compactBrowse || ![browseToggle isEnabled]) return nil;
    if (direction == -1 && ![browsePreviewStage isHidden] && [leftScroll isHidden])
        return @"Widgets";
    if (direction == 1 && ![leftScroll isHidden] && [browsePreviewStage isHidden] &&
        [forwardTemplateID isEqual:selectedTemplateID])
        return @"Preview Widget";
    return nil;
}

- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    [self toggleCatalog:nil];
}

- (void)categorySegmentChanged:(id)sender {
    browsePage = LMList;
    [forwardTemplateID release]; forwardTemplateID = nil;
    (void)sender;
    static NSString *const catIDs[5] = { @"all", @"time_weather", @"productivity", @"system_media", @"utilities_ai" };
    NSInteger idx = [browseCategorySegments selectedIndex];
    if (idx < 0 || idx >= 5) idx = 0;
    [controller->selectedCategory autorelease];
    controller->selectedCategory = [catIDs[idx] copy];
    [self rebuildWithState:controller->latestState];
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

- (void)controlTextDidBeginEditing:(NSNotification *)note {
    if ([note object] == searchField) [searchPillView setNeedsDisplay:YES];
}

- (void)controlTextDidEndEditing:(NSNotification *)note {
    if ([note object] == searchField) [searchPillView setNeedsDisplay:YES];
}

- (void)controlTextDidChange:(NSNotification *)note {
    if ([note object] == searchField) {
        [forwardTemplateID release]; forwardTemplateID = nil;
        browsePage = LMList;
        [controller->searchQuery autorelease];
        controller->searchQuery = [[searchField stringValue] copy];
        [searchPillView setNeedsDisplay:YES];
        [self rebuildWithState:controller->latestState];
    }
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)cmd {
    (void)textView;
    if (control != searchField) return NO;
    if (sel_isEqual(cmd, @selector(cancelOperation:))) {
        [self clearSearch:nil];
        return YES;
    }
    if (sel_isEqual(cmd, @selector(insertNewline:)) && [lastFilteredIDs count]) {
        browsePage = LMDetail;
        [self layoutCatalog];
        NSView *first = browseSizeSegments && ![browseSizeSegments isHidden]
            ? (NSView *)[browseSizeSegments selectedButton] : browseCustomizeBtn;
        [[self window] makeFirstResponder:first];
        return YES;
    }
    if (sel_isEqual(cmd, @selector(moveDown:)) || sel_isEqual(cmd, @selector(moveUp:))) {
        browsePage = LMList;
        if ([lastFilteredIDs count]) {
            NSUInteger cur = selectedTemplateID ? [lastFilteredIDs indexOfObject:selectedTemplateID] : NSNotFound;
            NSInteger nextIdx = (cur == NSNotFound) ? 0
                : ((NSInteger)cur + (sel_isEqual(cmd, @selector(moveDown:)) ? 1 : -1) + (NSInteger)[lastFilteredIDs count]) % (NSInteger)[lastFilteredIDs count];
            [selectedTemplateID release];
            selectedTemplateID = [[lastFilteredIDs objectAtIndex:(NSUInteger)nextIdx] copy];
            [selectedPreviewSize release];
            selectedPreviewSize = nil;
            [self rebuildWithState:controller->latestState];
            if (![leftScroll isHidden]) {
                NSView *doc = [leftScroll documentView];
                [doc scrollRectToVisible:[[[doc subviews] objectAtIndex:(NSUInteger)nextIdx] frame]];
            }
        }
        return YES;
    }
    return NO;
}

- (void)clearSearch:(id)sender {
    (void)sender;
    [forwardTemplateID release]; forwardTemplateID = nil;
    browsePage = LMList;
    [controller->searchQuery release];
    controller->searchQuery = [@"" copy];
    [searchField setStringValue:@""];
    [self rebuildWithState:controller->latestState];
    [[self window] makeFirstResponder:searchField];
}

- (void)createFromSearch:(id)sender {
    (void)sender;
    NSString *q = [[controller->searchQuery copy] autorelease] ?: @"";
    [self jumpToCreate:nil];
    if ([q length] && createPane && createPane->promptField) {
        [createPane->promptField setStringValue:q];
    }
}

- (void)selectCatalogRow:(CatalogRowBox *)sender {
    if (![sender isKindOfClass:[CatalogRowBox class]] || ![sender->templateID length]) return;
    if (![sender->templateID isEqualToString:selectedTemplateID]) {
        [selectedTemplateID release];
        selectedTemplateID = [sender->templateID copy];
        [selectedPreviewSize release];
        selectedPreviewSize = nil;
    }
    [forwardTemplateID release]; forwardTemplateID = nil;
    // Even the already selected row opens its preview on a single page.
    browsePage = LMDetail;
    [self rebuildWithState:controller->latestState];
    // A pointer click on the row otherwise leaves the search editor active.
    if (compactBrowse) [[self window] makeFirstResponder:browseToggle];
}

- (void)browseSizeChanged:(id)sender {
    (void)sender;
    NSInteger idx = [browseSizeSegments selectedIndex];
    if (idx < 0 || idx >= (NSInteger)[browseSizeKeys count]) return;
    [selectedPreviewSize release];
    browsePage = LMDetail;
    selectedPreviewSize = [[browseSizeKeys objectAtIndex:(NSUInteger)idx] copy];
    [self rebuildWithState:controller->latestState];
}

- (NSUInteger)placedCount {
    return [wArr([WidgetBrokerClient shared]->delegate->latestState, @"widgets") count];
}

- (void)placeOrCustomizeTemplate:(CatalogCardButton *)sender {
    NSMutableDictionary *op = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"place_template", @"op",
        sender->templateID ?: @"", @"template_id",
        [NSNumber numberWithBool:sender->customizeMode], @"customize_first",
        [controller placementOutput], @"output",
        nil];
    if ([sender->previewSize length]) [op setObject:sender->previewSize forKey:@"size"];
    [addedTemplateID release];
    addedTemplateID = sender->customizeMode ? nil : [sender->templateID copy];
    countBeforeAdding = [self placedCount];
    [[WidgetBrokerClient shared] sendOp:op];
}

// The desktop is behind this window, so the window says that the widget is there.
- (BOOL)justAdded:(NSString *)templateID {
    if (![addedTemplateID isEqualToString:templateID]) return NO;
    return [self placedCount] > countBeforeAdding;
}

// Edit > Undo and Redo act on the draft.
- (void)undo:(id)sender {
    if (shownMode == 1) [createPane undoDraft:sender];
}

- (void)redo:(id)sender {
    if (shownMode == 1) [createPane redoDraft:sender];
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

static NSInteger wCompareHeaderButtons(id a, id b, void *ctx) {
    (void)ctx;
    NSInteger ta = [(NSButton *)a tag], tb = [(NSButton *)b tag];
    return ta < tb ? NSOrderedAscending : (ta > tb ? NSOrderedDescending : NSOrderedSame);
}

// Explicit Tab loop across mode tabs, optional header controls, LumenHeader buttons and body.
// Avoids recalculateKeyViewLoop outside NSKeyDown, where LMHeaderButton.canBecomeKeyView is NO.
- (void)linkHeaderAndTabsForMode:(NSInteger)modeIdx to:(NSView *)firstStop {
    NSMutableArray *tail = [NSMutableArray arrayWithObjects:
        [modeSegments buttonAtIndex:0],
        [modeSegments buttonAtIndex:1],
        [modeSegments buttonAtIndex:2], nil];
    if (modeIdx != 1 && headerCreateBtn) [tail addObject:headerCreateBtn];
    if (placementChoice) [tail addObject:placementChoice];
    Class hdrCls = LMHeaderClass();
    if (hdrCls) {
        for (NSView *sv in [self subviews]) {
            if (![sv isKindOfClass:hdrCls]) continue;
            NSMutableArray *hdrBtns = [NSMutableArray array];
            for (NSView *hv in [sv subviews]) {
                if ([hv isKindOfClass:[NSButton class]]) [hdrBtns addObject:hv];
            }
            [hdrBtns sortUsingFunction:wCompareHeaderButtons context:NULL];
            [tail addObjectsFromArray:hdrBtns];
            break;
        }
    }
    if (firstStop) [tail addObject:firstStop];
    for (NSUInteger i = 0; i + 1 < [tail count]; i++) {
        [[tail objectAtIndex:i] setNextKeyView:[tail objectAtIndex:i + 1]];
    }
}

- (void)linkBrowseStops:(NSMutableArray *)stops {
    [stops addObject:[modeSegments buttonAtIndex:0]];
    for (NSUInteger i = 0; i + 1 < [stops count]; i++)
        [[stops objectAtIndex:i] setNextKeyView:[stops objectAtIndex:i + 1]];
    [self linkHeaderAndTabsForMode:0 to:[stops firstObject]];
}

- (void)rebuildWithState:(NSDictionary *)state {
    if (!state) return;
    LMPalette pal = LMPaletteCurrent();
    NSRect b = [self bounds];
    NSString *mode = wStr(state, @"studio_mode");
    NSInteger modeIdx = [mode isEqualToString:@"create"] ? 1 : ([mode isEqualToString:@"installed"] ? 2 : 0);
    [modeSegments setSelectedIndex:modeIdx];
    [self layoutHeaderForMode:modeIdx state:state];

    CGFloat bodyY = LMSizeHeader + 54;
    CGFloat bodyH = MAX(240, NSHeight(b) - bodyY - 20);
    BOOL entered = shownMode != modeIdx;
    shownMode = modeIdx;
    [createPane setHidden:(modeIdx != 1)];
    [browseFilterBar setHidden:(modeIdx != 0)];
    if (modeIdx != 0) {
        LMSidebarSuspend(self);
        [leftScroll setHidden:YES];
        [browsePreviewStage setHidden:YES];
    }
    [rightStage setHidden:(modeIdx != 2)];
    // Give Tab a visible starting point if a draft replaces a focused setting.
    if (entered) {
        NSView *start = modeIdx == 0 ? searchField : modeIdx == 1 ? createPane->promptField
            : (NSView *)[modeSegments buttonAtIndex:2];
        [[self window] setInitialFirstResponder:start];
    }

    if (modeIdx == 1) {
        // Create keeps its views between updates. See CreatePaneView.
        [bodyKey release];
        bodyKey = nil;
        [createPane setFrame:NSMakeRect(24, bodyY, NSWidth(b) - 48, bodyH)];
        [createPane applyState:state];
        [createPane linkKeyViewsThen:[modeSegments buttonAtIndex:0]];
        [self linkHeaderAndTabsForMode:1 to:createPane->statusLabel];
        if (entered) [createPane focusPrompt];
        [self setNeedsDisplay:YES];
        return;
    }

    // The broker republishes whole snapshots. Browse and On My Desktop are rebuilt only when
    // something they show has changed, so a search being typed is not wiped by a clock tick.
    NSArray *key = [NSArray arrayWithObjects:
        [NSNumber numberWithInteger:modeIdx], NSStringFromRect(b), [NSNumber numberWithInt:browsePage],
        [NSNumber numberWithUnsignedInt:pal.windowBg ^ (pal.accentFill << 1)],
        controller->selectedCategory ?: @"", controller->searchQuery ?: @"",
        selectedTemplateID ?: @"", selectedPreviewSize ?: @"",
        [NSNumber numberWithBool:[self justAdded:selectedTemplateID]], wArr(state, @"outputs"), [NSNumber numberWithBool:wBool(state, @"can_undo_remove")],
        modeIdx == 0 ? (id)wArr(state, @"catalog") : (id)wArr(state, @"widgets"),
        modeIdx == 0 ? (id)wArr(state, @"categories") : (id)@"", nil];
    if ([key isEqual:bodyKey]) return;
    [bodyKey release];
    bodyKey = [key retain];

    if (modeIdx == 0) {
        // ==================== BROWSE WIDGETS (Master-Detail) ====================
        CGFloat contentW = NSWidth(b) - 48;
        BOOL rtl = LMViewIsRTL(self);
        // Leave room for the live card's scroll controls and the divider at the studio minimum.
        LMColumnOptions options = { .hasList = YES, .page = browsePage, .rtl = rtl,
            .detailMin = LMLayoutDetailMin + LMSizeTouchTarget };
        NSRect body = NSMakeRect(LMSpace6, bodyY, contentW, bodyH);
        BOOL single = LMSinglePage(body, options, NO) || NSHeight(b) > NSWidth(b);
        compactBrowse = single;
        if (!single && LMSidebarPreferences(self).listHidden) options.page = LMDetail;
        BOOL wideBar = contentW >= 860 && !single;
        CGFloat barH = wideBar ? 38 : 76;
        [browseFilterBar setFrame:NSMakeRect(24, bodyY, contentW, barH)];
        NSString *selCat = [controller->selectedCategory length] ? controller->selectedCategory : @"all";
        NSInteger catIdx = [selCat isEqualToString:@"time_weather"] ? 1
            : ([selCat isEqualToString:@"productivity"] ? 2
            : ([selCat isEqualToString:@"system_media"] ? 3
            : ([selCat isEqualToString:@"utilities_ai"] ? 4 : 0)));
        [browseCategorySegments setSelectedIndex:catIdx];
        [searchField setTextColor:LMRawColor(pal.ink)];
        [searchPillView setNeedsDisplay:YES];
        NSString *qRaw = controller->searchQuery ?: @"";
        if (![searchField currentEditor] && ![[searchField stringValue] isEqualToString:qRaw]) {
            [searchField setStringValue:qRaw];
        }
        [clearSearchBtn setHidden:![qRaw length]];
        [clearSearchBtn configure:@"Clear Search" label:@"×" selected:NO palette:pal];
        [clearSearchBtn setTonal:NO];

        NSArray *catalog = wArr(state, @"catalog");
        NSMutableArray *filtered = [NSMutableArray array];
        NSMutableArray *fIDs = [NSMutableArray array];
        NSString *q = [[qRaw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
        for (NSDictionary *item in catalog) {
            if (![selCat isEqualToString:@"all"] && ![wStr(item, @"category") isEqualToString:selCat]) continue;
            if ([q length]) {
                NSArray *kws = wArr(item, @"keywords");
                NSString *kwStr = [kws count] ? [kws componentsJoinedByString:@" "] : @"";
                NSString *hay = [[NSString stringWithFormat:@"%@ %@ %@ %@ %@",
                    wStr(item, @"name"), wStr(item, @"description"), wStr(item, @"prompt_card"),
                    wStr(item, @"category_label"), kwStr] lowercaseString];
                if ([hay rangeOfString:q].location == NSNotFound) continue;
            }
            [filtered addObject:item];
            [fIDs addObject:wStr(item, @"template_id")];
        }
        BOOL sameRows = [lastFilteredIDs isEqual:fIDs];
        NSPoint listOrigin = sameRows ? [[leftScroll contentView] bounds].origin : NSZeroPoint;
        [lastFilteredIDs release];
        lastFilteredIDs = [fIDs copy];
        [matchCountLabel setStringValue:[NSString stringWithFormat:@"%lu %@",
            (unsigned long)[filtered count], [filtered count] == 1 ? @"widget" : @"widgets"]];
        [matchCountLabel setTextColor:LMRawColor(pal.muted)];

        // Maintain selected template within filtered set.
        NSDictionary *selectedItem = nil;
        for (NSDictionary *item in filtered) {
            if ([wStr(item, @"template_id") isEqualToString:selectedTemplateID]) {
                selectedItem = item;
                break;
            }
        }
        if (!selectedItem && [filtered count]) {
            selectedItem = [filtered objectAtIndex:0];
            [selectedTemplateID release];
            selectedTemplateID = [wStr(selectedItem, @"template_id") copy];
            [selectedPreviewSize release];
            selectedPreviewSize = nil;
        }

        CGFloat splitY = bodyY + barH + 10;
        CGFloat splitH = MAX(180, bodyH - barH - 10);
        BOOL widePreview = [selectedPreviewSize isEqualToString:@"wide"] || (selectedItem && [wStr(selectedItem, @"preferred_size") isEqualToString:@"wide"] && !selectedPreviewSize);
        if (widePreview) options.listWidth = LMLayoutListMin;
        NSRect work = NSMakeRect(LMSpace6, splitY, contentW, splitH);
        LMLayout layout = { .list = work };
        if (selectedItem) layout = LMSidebarColumns(self, self, @selector(layoutCatalog), work, options);
        else LMSidebarSuspend(self);
        BOOL showList = !NSIsEmptyRect(layout.list);
        BOOL showPreview = !NSIsEmptyRect(layout.detail);
        if (showList && showPreview) {
            layout.list.size.width -= LMSpace2;
            layout.detail.size.width -= LMSpace2;
            if (rtl) layout.list.origin.x += LMSpace2;
            else layout.detail.origin.x += LMSpace2;
        }
        NSString *action = single ? (showList ? @"Preview Widget" : @"Back to Widgets")
                                  : (showList ? @"Hide Widget List" : @"Show Widget List");
        [browseToggle configure:action label:single ? action : @"" selected:!single && showList palette:pal];
        [browseToggle setIcon:single ? (showList ? LMIconForward : LMIconBack) : LMIconSidebarLeading];
        CGFloat toggleW = [browseToggle fittingSize].width;
        CGFloat lead = toggleW + LMSpace2;
        CGFloat segMinW = [browseCategorySegments minimumSingleLineWidth];
        CGFloat searchW = wideBar ? MIN(280, MAX(180, contentW - lead - segMinW - 140)) : MAX(180, contentW - 108);
        CGFloat segW = wideBar ? MIN(segMinW + 12, contentW - lead - searchW - 132) : contentW - lead;
        CGFloat searchY = wideBar ? 2 : 40;
        NSRect bar = [browseFilterBar bounds];
        NSRect search = NSMakeRect(wideBar ? contentW - searchW - 104 : 0, searchY, searchW, LMSizeTarget);
        [browseToggle setFrame:LMLogicalRect(bar, NSMakeRect(0, 2, toggleW, LMSizeTarget), rtl)];
        [browseCategorySegments setFrame:LMLogicalRect(bar, NSMakeRect(lead, 2, segW, LMSizeTarget), rtl)];
        [searchPillView setFrame:LMLogicalRect(bar, search, rtl)];
        [clearSearchBtn setFrame:LMLogicalRect(bar, NSMakeRect(NSMaxX(search) + 4, searchY + 2, 28, 28), rtl)];
        [matchCountLabel setFrame:LMLogicalRect(bar, NSMakeRect(contentW - 72, searchY + 7, 72, 18), rtl)];
        [searchField setFrame:NSMakeRect(30, 5, MAX(40, searchW - 38), 22)];
        [browseToggle setEnabled:selectedItem != nil];
        NSResponder *focus = [[self window] firstResponder];
        if (entered || ([focus isKindOfClass:[NSView class]] &&
            ((!showPreview && [(NSView *)focus isDescendantOf:browsePreviewStage]) ||
             (!showList && [(NSView *)focus isDescendantOf:leftScroll]))))
            [[self window] makeFirstResponder:searchField];
        [leftScroll setHidden:!showList];
        [browsePreviewStage setHidden:!showPreview];
        if (showList) [leftScroll setFrame:layout.list];
        if (showPreview) [browsePreviewStage setFrame:layout.detail];
        CGFloat stageW = NSWidth(layout.detail);

        // ---- Left master list ----
        CGFloat rowH = 76;
        CGFloat rowGap = 8;
        CGFloat totalH = [filtered count] ? ([filtered count] * (rowH + rowGap) - rowGap) : 140;
        BOOL needsScroll = totalH > splitH;
        [leftScroll setHasVerticalScroller:needsScroll];
        CGFloat clipW = MAX(220, [leftScroll contentSize].width);
        CGFloat rowW = clipW - (needsScroll ? 12 : 0);
        // Keep the rows and their Add controls alive throughout a divider drag.
        BOOL reuse = sameRows && [filtered count];
        NSView *listDoc = reuse ? [leftScroll documentView] : [[[FlippedContainerView alloc] initWithFrame:NSZeroRect] autorelease];
        [listDoc setFrameSize:NSMakeSize(clipW, MAX(splitH, totalH + 4))];
        if (![filtered count]) {
            NSTextField *empty = wLabel([q length]
                ? [NSString stringWithFormat:@"No widgets match “%@”.", qRaw]
                : @"No widgets in this category yet.",
                14, 600, LMRawColor(pal.ink));
            [empty setFrame:NSMakeRect(12, 24, rowW - 24, 24)];
            [listDoc addSubview:empty];
            if ([q length]) {
                LMBarButton *clrBtn = [[[LMBarButton alloc] initWithFrame:NSMakeRect(12, 60, 112, 32)] autorelease];
                [clrBtn configure:@"Clear Search" label:@"Clear Search" selected:NO palette:pal];
                [clrBtn setTonal:YES];
                [clrBtn setTarget:self];
                [clrBtn setAction:@selector(clearSearch:)];
                [listDoc addSubview:clrBtn];

                LMBarButton *mkBtn = [[[LMBarButton alloc] initWithFrame:NSMakeRect(132, 60, MIN(rowW - 144, 180), 32)] autorelease];
                NSString *mkLbl = LMFit([NSString stringWithFormat:@"Create “%@”…", qRaw], MIN(rowW - 160, 164),
                    [NSDictionary dictionaryWithObject:LMFontWeight(13, 600) forKey:NSFontAttributeName]);
                [mkBtn configure:@"Create Widget from Search" label:mkLbl selected:NO palette:pal];
                [mkBtn setPrimary:YES];
                [mkBtn setTarget:self];
                [mkBtn setAction:@selector(createFromSearch:)];
                [listDoc addSubview:mkBtn];
            }
        } else {
            NSUInteger index = 0;
            for (NSDictionary *item in filtered) {
                NSString *tid = wStr(item, @"template_id");
                BOOL isSel = [tid isEqualToString:selectedTemplateID];
                CatalogRowBox *box;
                if (reuse) {
                    box = [[listDoc subviews] objectAtIndex:index];
                } else {
                    box = [[[CatalogRowBox alloc] initWithFrame:NSZeroRect] autorelease];
                    box->radius = 12.0;
                    box->templateID = [tid copy];
                    box->clickTarget = self;
                    box->clickAction = @selector(selectCatalogRow:);
                    box->titleLabel = wLabel(@"", 14, 600, LMRawColor(pal.ink));
                    [[box->titleLabel cell] setLineBreakMode:NSLineBreakByTruncatingTail];
                    [box addSubview:box->titleLabel];
                    box->descriptionLabel = wLabel(@"", 12, 400, LMRawColor(pal.muted));
                    [[box->descriptionLabel cell] setWraps:YES];
                    [[box->descriptionLabel cell] setLineBreakMode:NSLineBreakByWordWrapping];
                    [box addSubview:box->descriptionLabel];
                    box->addButton = [[[CatalogCardButton alloc] initWithFrame:NSZeroRect] autorelease];
                    box->addButton->templateID = [tid copy];
                    [box->addButton setTarget:self];
                    [box->addButton setAction:@selector(placeOrCustomizeTemplate:)];
                    [box addSubview:box->addButton];
                    [listDoc addSubview:box];
                }
                [box setFrame:NSMakeRect(0, index++ * (rowH + rowGap), rowW, rowH)];
                box->selected = isSel;
                [box setNeedsDisplay:YES];
                CGFloat addW = 64;
                CGFloat addX = rowW - 12 - addW;
                CGFloat textW = MAX(100, addX - 14 - 8);
                [box->titleLabel setStringValue:wStr(item, @"name")];
                [box->titleLabel setTextColor:LMRawColor(pal.ink)];
                [box->titleLabel setFrame:NSMakeRect(14, 10, textW, 20)];
                [box->descriptionLabel setStringValue:wStr(item, @"description")];
                [box->descriptionLabel setTextColor:LMRawColor(pal.muted)];
                [box->descriptionLabel setFrame:NSMakeRect(14, 32, textW, 34)];

                CatalogCardButton *addBtn = box->addButton;
                [addBtn setFrame:NSMakeRect(addX, 22, addW, 32)];
                [addBtn->previewSize release];
                addBtn->previewSize = [wStr(item, @"preferred_size") copy];
                [addBtn configure:[@"Add " stringByAppendingString:wStr(item, @"name")] label:@"Add" selected:NO palette:pal];
                [addBtn setPrimary:isSel];
                [addBtn setTonal:!isSel];
            }
        }
        if (!reuse) [leftScroll setDocumentView:listDoc];
        [[leftScroll contentView] scrollToPoint:listOrigin];
        [leftScroll reflectScrolledClipView:[leftScroll contentView]];

        // ---- Right live interactive detail preview ----
        NSMutableArray *browseStops = [NSMutableArray array];
        if (selectedItem) [browseStops addObject:browseToggle];
        [browseStops addObject:[browseCategorySegments selectedButton]];
        [browseStops addObject:searchField];
        if (![clearSearchBtn isHidden]) [browseStops addObject:clearSearchBtn];
        if (!showPreview) {
            [self linkBrowseStops:browseStops];
            return;
        }

        [browseAddedLabel setHidden:![self justAdded:selectedTemplateID]];
        NSString *selName = wStr(selectedItem, @"name");
        NSString *selTID = wStr(selectedItem, @"template_id");
        NSArray *sizes = wArr(selectedItem, @"sizes");
        if (![sizes count]) sizes = [NSArray arrayWithObject:@"small"];
        NSString *prefSz = wStr(selectedItem, @"preferred_size");
        if (!selectedPreviewSize || ![sizes containsObject:selectedPreviewSize]) {
            [selectedPreviewSize release];
            selectedPreviewSize = [[sizes containsObject:prefSz] ? prefSz : [sizes objectAtIndex:0] copy];
        }

        [browseTitleLabel setStringValue:selName];
        [browseTitleLabel setTextColor:LMRawColor(pal.ink)];
        [browseTitleLabel setFrame:NSMakeRect(20, 16, stageW - 40, 24)];

        NSString *metaLine = wStr(selectedItem, @"category_label");
        if ([wStr(selectedItem, @"visibility") isEqualToString:@"lock_screen"])
            metaLine = [metaLine stringByAppendingString:@"  ·  For the lock screen"];
        else if ([wStr(selectedItem, @"visibility") isEqualToString:@"both"] ||
                 [wArr(selectedItem, @"allowed_visibilities") containsObject:@"lock_screen"])
            metaLine = [metaLine stringByAppendingString:@"  ·  Can be on the lock screen too"];
        [browseMetaLabel setStringValue:metaLine];
        [browseMetaLabel setTextColor:LMRawColor(pal.accentText)];
        [browseMetaLabel setFrame:NSMakeRect(20, 40, stageW - 40, 18)];

        [browseDescLabel setStringValue:wStr(selectedItem, @"description")];
        [browseDescLabel setTextColor:LMRawColor(pal.muted)];
        [browseDescLabel setFrame:NSMakeRect(20, 62, stageW - 40, 34)];

        if ([sizes count] >= 2) {
            [browseSingleSizeLabel setHidden:YES];
            if (![browseSizeKeys isEqual:sizes] || !browseSizeSegments) {
                [browseSizeSegments removeFromSuperview];
                [browseSizeSegments release];
                [browseSizeKeys release];
                browseSizeKeys = [sizes copy];
                NSMutableArray *labels = [NSMutableArray array];
                for (NSString *sz in sizes) [labels addObject:wSizeText(sz)];
                browseSizeSegments = [[LMSegments alloc] initWithFrame:NSMakeRect(20, 102, stageW - 40, 32)
                                                                labels:labels
                                                                target:self
                                                                action:@selector(browseSizeChanged:)];
                [browseSizeSegments setEqualWidths:NO];
                [browsePreviewStage addSubview:browseSizeSegments];
            } else {
                for (NSUInteger si = 0; si < [sizes count]; si++) {
                    [[browseSizeSegments buttonAtIndex:(NSInteger)si] setTitle:wSizeText([sizes objectAtIndex:si])];
                }
                [browseSizeSegments resizeSubviewsWithOldSize:[browseSizeSegments bounds].size];
            }
            [browseSizeSegments setHidden:NO];
            [browseSizeSegments setFrame:NSMakeRect(20, 102, MIN(stageW - 40, MAX(220, [browseSizeSegments minimumSingleLineWidth] + 16)), 32)];
            [browseSizeSegments setSelectedIndex:(NSInteger)[sizes indexOfObject:selectedPreviewSize]];
        } else {
            [browseSizeSegments setHidden:YES];
            [browseSingleSizeLabel setHidden:NO];
            [browseSingleSizeLabel setStringValue:wSizeText([sizes objectAtIndex:0])];
            [browseSingleSizeLabel setTextColor:LMRawColor(pal.muted)];
            [browseSingleSizeLabel setFrame:NSMakeRect(20, 108, stageW - 40, 20)];
        }

        // Live interactive preview card
        NSDictionary *previews = wSub(selectedItem, @"previews");
        NSDictionary *pData = wSub(previews, selectedPreviewSize);
        CGFloat cw = MAX(168, wDouble(pData, @"width"));
        CGFloat ch = MAX(168, wDouble(pData, @"height"));
        CGFloat cardAreaY = 144;
        CGFloat footerY = splitH - 52;
        CGFloat cardAreaH = MAX(LMSizeTouchTarget, footerY - cardAreaY - LMSpace2);
        [browseCardScroll setFrame:NSMakeRect(12, cardAreaY, stageW - 24, cardAreaH)];
        [browseCardScroll setHasVerticalScroller:(ch > cardAreaH)];
        [browseCardScroll setHasHorizontalScroller:(cw > stageW - 24)];
        NSSize clip = [browseCardScroll contentSize];
        CGFloat docW = MAX(clip.width, cw + 16);
        CGFloat docH = MAX(clip.height, ch + 16);
        NSRect cardFrame = NSMakeRect(MAX(8, floor((docW - cw) * 0.5)), MAX(8, floor((docH - ch) * 0.5)), cw, ch);
        if (!browseCardView || !NSEqualSizes([browseCardView frame].size, cardFrame.size)) {
            [browseCardView release];
            browseCardView = [[WidgetCardView alloc] initWithFrame:cardFrame];
            FlippedContainerView *holder = [[[FlippedContainerView alloc] initWithFrame:NSMakeRect(0, 0, docW, docH)] autorelease];
            [holder addSubview:browseCardView];
            [browseCardScroll setDocumentView:holder];
            [[browseCardScroll contentView] scrollToPoint:NSZeroPoint];
            [browseCardScroll reflectScrolledClipView:[browseCardScroll contentView]];
        }
        [[browseCardView superview] setFrameSize:NSMakeSize(docW, docH)];
        [browseCardView setFrame:cardFrame];
        NSDictionary *cardModel = [NSDictionary dictionaryWithObjectsAndKeys:
            [@"__preview__:" stringByAppendingString:selTID], @"widget_id",
            selName, @"name",
            selectedPreviewSize, @"size",
            [NSNumber numberWithDouble:cw], @"width",
            [NSNumber numberWithDouble:ch], @"height",
            wSub(pData, @"tree") ?: [NSDictionary dictionary], @"tree",
            nil];
        [browseCardView configureWithModel:cardModel draft:YES peek:NO];
        [browseCardView setNeedsDisplay:YES];

        // Footer actions
        CGFloat addW = 148, custW = 112;
        [browseAddBtn->templateID release];
        browseAddBtn->templateID = [selTID copy];
        [browseAddBtn->previewSize release];
        browseAddBtn->previewSize = [selectedPreviewSize copy];
        [browseAddBtn configure:[@"Add " stringByAppendingString:selName] label:@"Add to Desktop" selected:NO palette:pal];
        [browseAddBtn setPrimary:YES];
        [browseAddBtn setFrame:NSMakeRect(stageW - 20 - addW, footerY, addW, 34)];

        [browseCustomizeBtn->templateID release];
        browseCustomizeBtn->templateID = [selTID copy];
        [browseCustomizeBtn->previewSize release];
        browseCustomizeBtn->previewSize = [selectedPreviewSize copy];
        [browseCustomizeBtn configure:[@"Customize " stringByAppendingString:selName] label:@"Customize…" selected:NO palette:pal];
        [browseCustomizeBtn setOutlined:YES];
        [browseCustomizeBtn setFrame:NSMakeRect(stageW - 20 - addW - 8 - custW, footerY, custW, 34)];
        [browseAddedLabel setTextColor:LMRawColor(pal.muted)];
        [browseAddedLabel setFrame:NSMakeRect(20, footerY + 8, stageW - 40 - addW - custW - 16, 18)];

        if (browseSizeSegments && ![browseSizeSegments isHidden])
            [browseStops addObject:[browseSizeSegments selectedButton]];
        if (browseCardView) {
            for (NSView *cv in [browseCardView subviews]) {
                if ([cv isKindOfClass:[NSControl class]]) [browseStops addObject:cv];
            }
        }
        [browseStops addObject:browseCustomizeBtn];
        [browseStops addObject:browseAddBtn];
        [self linkBrowseStops:browseStops];

    } else {
        NSArray *rightSubs = [[[rightStage subviews] copy] autorelease];
        for (NSView *sv in rightSubs) [sv removeFromSuperview];
        // ==================== ON MY DESKTOP (INSTALLED) ====================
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
            [empty setEditable:NO]; [empty setSelectable:NO]; [empty setBezeled:NO]; [empty setDrawsBackground:NO];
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
                [nm setEditable:NO]; [nm setSelectable:NO]; [nm setBezeled:NO]; [nm setDrawsBackground:NO];
                [nm setFont:LMFontWeight(15, 600)];
                [nm setTextColor:LMRawColor(pal.ink)];
                NSString *szDisp = wStr(wm, @"size_label");
                if (![szDisp length]) szDisp = wStr(wm, @"size");
                NSString *visDisp = wStr(wm, @"visibility_label");
                if (![visDisp length]) visDisp = @"Desktop Only";
                [nm setStringValue:[NSString stringWithFormat:@"%@  ·  %@  ·  %@", name, szDisp, visDisp]];
                [row addSubview:nm];

                NSDictionary *prov = wSub(wm, @"provenance");
                NSTextField *pr = [[[NSTextField alloc] initWithFrame:NSMakeRect(20, 38, textW, 20)] autorelease];
                [pr setEditable:NO]; [pr setSelectable:NO]; [pr setBezeled:NO]; [pr setDrawsBackground:NO];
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
        [self linkHeaderAndTabsForMode:2 to:[modeSegments buttonAtIndex:0]];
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
    [[widgetMenu addItemWithTitle:@"Find Widget…" action:@selector(menuFindWidget:) keyEquivalent:@"f"] setTarget:self];
    [[widgetMenu addItemWithTitle:@"Import Widget Bundle…" action:@selector(importWidgetBundle:) keyEquivalent:@"o"] setTarget:self];
    [widgetMenu addItem:[NSMenuItem separatorItem]];
    [[widgetMenu addItemWithTitle:@"Toggle Quick Peek" action:@selector(menuTogglePeek:) keyEquivalent:@"p"] setTarget:self];

    [WidgetBrokerClient shared]->delegate = self;
    reportedOutputs = [wLiveOutputs() copy];
    [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"hello", @"op", reportedOutputs, @"outputs", nil]];
    // For displays that come and go, and for a service that restarts.
    socketTimer = [[NSTimer scheduledTimerWithTimeInterval:0.5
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
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [motionTimer invalidate];
    [motionTimer release];
    motionTimer = nil;
    [socketTimer invalidate];
    [socketTimer release];
    socketTimer = nil;
    [WidgetBrokerClient shared]->delegate = nil;
    [[WidgetBrokerClient shared] disconnect];
    [NSApp terminate:nil];
}

- (void)applicationWillTerminate:(NSNotification *)note {
    (void)note;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [motionTimer invalidate];
    [motionTimer release];
    motionTimer = nil;
    [socketTimer invalidate];
    [socketTimer release];
    socketTimer = nil;
    [WidgetBrokerClient shared]->delegate = nil;
    [[WidgetBrokerClient shared] disconnect];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [motionTimer invalidate];
    [motionTimer release];
    [socketTimer invalidate];
    [socketTimer release];
    [latestState release];
    [surfaceWindows release];
    [peekBarWindow release];
    [studioWindow release];
    [selectedCategory release];
    [searchQuery release];
    [snapGhostWindow release];
    [snapGhostOutput release];
    [dragPreview release];
    [retiringDragPreview release];
    [dragLastSentKey release];
    [chosenPlacement release];
    [wallpaperDropWindows release];
    [reportedOutputs release];
    [groupPopoverWindow release];
    [focusGroupNameID release];
    [workspaceStripWindow release];
    [workspaceStripOutput release];
    [super dealloc];
}

- (void)ensureMotionTimer {
    if (motionTimer || LMReducedMotion()) return;
    motionTimer = [[NSTimer scheduledTimerWithTimeInterval:(1.0 / 60.0)
                                                    target:self
                                                  selector:@selector(tickMotion:)
                                                  userInfo:nil
                                                   repeats:YES] retain];
}

- (void)tickMotion:(NSTimer *)t {
    (void)t;
    NSTimeInterval now = LMMotionNow();
    BOOL moving = NO;
    for (WidgetLayerWindow *lw in [surfaceWindows allValues]) {
        moving |= [lw advanceSpringsAt:now];
    }
    if (studioWindow && [[studioWindow contentView] respondsToSelector:@selector(advancePreviewSpringsAt:)]) {
        moving |= [[studioWindow contentView] advancePreviewSpringsAt:now];
    }
    if (!moving) {
        [motionTimer invalidate];
        [motionTimer release];
        motionTimer = nil;
    }
}

- (void)requestRenameForGroup:(NSString *)groupID {
    [focusGroupNameID release];
    focusGroupNameID = [groupID copy];
}

- (void)menuBrowse:(id)sender { [self openStudioInMode:@"browse" widgetID:@""]; }
- (void)menuCreate:(id)sender { [self openStudioInMode:@"create" widgetID:@""]; }
- (void)menuInstalled:(id)sender { [self openStudioInMode:@"installed" widgetID:@""]; }
- (void)menuFindWidget:(id)sender {
    (void)sender;
    if (!studioWindow || ![studioWindow isVisible]) {
        [self openStudioInMode:@"browse" widgetID:@""];
    } else if (![wStr(latestState, @"studio_mode") isEqualToString:@"browse"]) {
        [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"studio_mode", @"op", @"browse", @"mode", nil]];
    }
    if (studioWindow && [[studioWindow contentView] isKindOfClass:[StudioRootView class]]) {
        StudioRootView *root = (StudioRootView *)[studioWindow contentView];
        [studioWindow makeFirstResponder:root->searchField];
        [root->searchPillView setNeedsDisplay:YES];
    }
}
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
    workspaceHoverSlot = -1;
    workspaceHoverSwitched = NO;
    edgeDwellDir = 0;
    dragLastPointerLocal = NSMakePoint(-1e6, -1e6);
}

- (NSRect)workspaceStripRectForOutput:(NSString *)output count:(NSUInteger)count {
    NSDictionary *display = wMenuDisplay(latestState, output);
    CGFloat dw = wDouble(display, @"width");
    CGFloat sw = [WidgetWorkspaceStripView stripWidthForCount:count];
    CGFloat sh = [WidgetWorkspaceStripView stripHeight];
    return NSMakeRect(floor((dw - sw) * 0.5), LMSizePanel + 10.0, sw, sh);
}

- (NSInteger)workspaceDropTargetForGlobal:(NSPoint)global output:(NSString *)output {
    NSArray *wsList = wArr(latestState, @"workspaces");
    if (![wsList count] || ![output length]) return -1;
    NSDictionary *display = wDisplayNamed(latestState, output) ?: wMenuDisplay(latestState, output);
    CGFloat lx = global.x - wDouble(display, @"x");
    CGFloat ly = global.y - wDouble(display, @"y");
    NSRect sr = [self workspaceStripRectForOutput:output count:[wsList count]];
    if (!NSPointInRect(NSMakePoint(lx, ly), NSInsetRect(sr, -4, -6))) return -1;
    CGFloat pw = [WidgetWorkspaceStripView pillWidth];
    CGFloat gap = [WidgetWorkspaceStripView pillGap];
    NSInteger slots = (NSInteger)[wsList count] + ([wsList count] < 8 ? 1 : 0);
    CGFloat relX = lx - sr.origin.x - 6.0;
    if (relX < 0) return -1;
    NSInteger slot = (NSInteger)(relX / (pw + gap));
    return (slot >= 0 && slot < slots) ? slot : -1;
}

- (void)hideWorkspaceDropStrip {
    [self closeDragSurface:(NSWindow **)&workspaceStripWindow];
    [workspaceStripOutput release];
    workspaceStripOutput = nil;
    workspaceHoverSlot = -1;
    workspaceHoverSwitched = NO;
    edgeDwellDir = 0;
}

- (void)updateWorkspaceDropStripForOutput:(NSString *)output global:(NSPoint)global {
    NSArray *wsList = wArr(latestState, @"workspaces");
    if (![wsList count] || ![output length]) {
        [self hideWorkspaceDropStrip];
        return;
    }
    NSRect sr = [self workspaceStripRectForOutput:output count:[wsList count]];
    if (workspaceStripWindow && (![workspaceStripOutput isEqualToString:output] ||
        fabs(NSWidth([workspaceStripWindow frame]) - sr.size.width) > 1.0)) {
        [self hideWorkspaceDropStrip];
    }
    if (!workspaceStripWindow) {
        WidgetWorkspaceStripView *sv = [[[WidgetWorkspaceStripView alloc]
            initWithFrame:NSMakeRect(0, 0, sr.size.width, sr.size.height)] autorelease];
        sv->workspaces = [wsList retain];
        sv->activeIndex = wInt(latestState, @"active_workspace");
        sv->hoverSlot = -1;
        WidgetWorkspaceStripWindow *win = [self newDragSurface:[WidgetWorkspaceStripWindow class] content:sv
                                                        output:output layer:LMWLayerOverlay
                                                     namespace:@"lumenstep-widget-ws-strip"
                                                             x:(int)sr.origin.x y:(int)sr.origin.y];
        if (win) {
            win->outputName = [output copy];
            win->stripView = sv;
            workspaceStripWindow = win;
            workspaceStripOutput = [output copy];
        }
    }
    NSInteger slot = [self workspaceDropTargetForGlobal:global output:output];
    if (workspaceStripWindow && workspaceStripWindow->stripView) {
        WidgetWorkspaceStripView *sv = workspaceStripWindow->stripView;
        [sv->workspaces release];
        sv->workspaces = [wsList retain];
        sv->activeIndex = wInt(latestState, @"active_workspace");
        if (sv->hoverSlot != slot) {
            sv->hoverSlot = slot;
            [sv setNeedsDisplay:YES];
        }
    }
    NSTimeInterval now = LMMotionNow();
    if (slot != workspaceHoverSlot) {
        workspaceHoverSlot = slot;
        workspaceHoverStart = now;
        workspaceHoverSwitched = NO;
    } else if (slot >= 0 && slot < (NSInteger)[wsList count] && !workspaceHoverSwitched && now - workspaceHoverStart >= 0.45) {
        NSInteger targetWs = wInt([wsList objectAtIndex:slot], @"index");
        if (targetWs != wInt(latestState, @"active_workspace")) {
            [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
                @"workspace_switch", @"op",
                [NSNumber numberWithInteger:targetWs], @"index",
                nil]];
        }
        workspaceHoverSwitched = YES;
    }
    // Check non-seam outer left/right edges for 500 ms workspace flip dwell.
    NSDictionary *display = wDisplayNamed(latestState, output) ?: wMenuDisplay(latestState, output);
    CGFloat lx = global.x - wDouble(display, @"x");
    CGFloat dw = wDouble(display, @"width");
    int dir = 0;
    if (lx <= 16.0) {
        BOOL hasNeighbor = NO;
        for (NSDictionary *other in wArr(latestState, @"outputs")) {
            if (![wStr(other, @"name") isEqualToString:output] && wDouble(other, @"x") + wDouble(other, @"width") <= wDouble(display, @"x") + 8.0) {
                hasNeighbor = YES; break;
            }
        }
        if (!hasNeighbor) dir = -1;
    } else if (lx >= dw - 16.0) {
        BOOL hasNeighbor = NO;
        for (NSDictionary *other in wArr(latestState, @"outputs")) {
            if (![wStr(other, @"name") isEqualToString:output] && wDouble(other, @"x") >= wDouble(display, @"x") + dw - 8.0) {
                hasNeighbor = YES; break;
            }
        }
        if (!hasNeighbor) dir = 1;
    }
    if (dir != edgeDwellDir) {
        edgeDwellDir = dir;
        edgeDwellStart = now;
    } else if (dir != 0 && now - edgeDwellStart >= 0.50 && now - edgeDwellLastFire >= 0.60) {
        edgeDwellLastFire = now;
        [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"workspace_switch", @"op",
            [NSNumber numberWithInt:dir], @"delta",
            nil]];
    }
}

- (void)moveCardDragToOutput:(NSString *)output x:(int)x y:(int)y snap:(NSPoint)snap pointerLocal:(NSPoint)ptr global:(NSPoint)global {
    WidgetLayerWindow *source = (WidgetLayerWindow *)[draggedCard window];
    NSSize size = [source frame].size;
    BOOL peek = source->layerRole == LMWLayerOverlay;
    BOOL overDock = wSub(latestState, @"drag_dock_target") != nil;
    if (overDock) {
        [self hideSnapGhost];
    } else {
        // The ghost comes first, so the card stays above it when both share a layer.
        [self updateSnapGhostOutput:output size:size layer:source->layerRole x:(int)snap.x y:(int)snap.y];
    }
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

    if (ptr.x >= 0 && ptr.y >= 0 && hypot(ptr.x - dragLastPointerLocal.x, ptr.y - dragLastPointerLocal.y) >= 4.0) {
        dragLastPointerLocal = ptr;
        [[WidgetBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"widget_drag_move", @"op",
            wStr(draggedCard->widgetModel, @"widget_id"), @"widget_id",
            output ?: @"", @"output",
            [NSNumber numberWithInt:x], @"x",
            [NSNumber numberWithInt:y], @"y",
            [NSNumber numberWithDouble:ptr.x], @"pointer_x",
            [NSNumber numberWithDouble:ptr.y], @"pointer_y",
            nil]];
    }
    [self updateWorkspaceDropStripForOutput:output global:global];
}

- (void)dragPreviewPainted:(WidgetDragPreviewWindow *)preview {
    if (!preview || preview != dragPreview) return;
    [self closeDragSurface:(NSWindow **)&retiringDragPreview];
    if (draggedCard && !draggedCard->cardLifted) [draggedCard setCardLifted:YES];
}

- (void)endCardDrag {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(endCardDrag) object:nil];
    [self hideWorkspaceDropStrip];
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

- (void)reconcileGroupPopover:(NSDictionary *)state {
    NSString *expandedID = wBool(state, @"locked") ? @"" : wStr(state, @"expanded_group_id");
    NSDictionary *groupModel = nil;
    if ([expandedID length]) {
        for (NSDictionary *wm in wArr(state, @"widgets")) {
            if ([wStr(wm, @"widget_id") isEqualToString:expandedID] &&
                [wStr(wm, @"kind") isEqualToString:@"group"] &&
                !wBool(wm, @"parked") && wBool(wm, @"visible")) {
                groupModel = wm;
                break;
            }
        }
    }
    if (!groupModel) {
        if (groupPopoverWindow) {
            WidgetGroupPopoverWindow *old = groupPopoverWindow;
            groupPopoverWindow = nil;
            [old orderOut:nil];
            [old close];
            [old autorelease];
        }
        return;
    }
    NSString *output = wStr(groupModel, @"output");
    if (![wLiveOutputs() containsObject:output]) return;
    NSDictionary *display = wMenuDisplay(state, output);
    CGFloat dw = wDouble(display, @"width"), dh = wDouble(display, @"height");
    BOOL focusName = [focusGroupNameID isEqualToString:expandedID];
    if (focusName) {
        [focusGroupNameID release];
        focusGroupNameID = nil;
    }
    if (groupPopoverWindow && ![groupPopoverWindow->outputName isEqualToString:output]) {
        WidgetGroupPopoverWindow *old = groupPopoverWindow;
        groupPopoverWindow = nil;
        [old orderOut:nil];
        [old close];
        [old autorelease];
    }
    if (!groupPopoverWindow) {
        NSRect full = NSMakeRect(0, 0, dw, dh);
        WidgetGroupPopoverWindow *pw = [[WidgetGroupPopoverWindow alloc] initWithContentRect:full
                                                                                   styleMask:NSBorderlessWindowMask
                                                                                     backing:NSBackingStoreBuffered
                                                                                       defer:NO];
        pw->groupID = [expandedID copy];
        pw->outputName = [output copy];
        [pw setReleasedWhenClosed:NO];
        [pw setOpaque:NO];
        [pw setBackgroundColor:[NSColor clearColor]];
        WidgetGroupBackdropView *bg = [[[WidgetGroupBackdropView alloc] initWithFrame:full] autorelease];
        bg->popover = pw;
        WidgetGroupPopoverCardView *cv = [[WidgetGroupPopoverCardView alloc] initWithFrame:NSMakeRect(0, 0, 280, 180)];
        cv->popoverWindow = pw;
        pw->cardView = cv;
        [cv configureGroup:groupModel output:output focusName:focusName];
        NSSize initSize = [cv frame].size;
        CGFloat igx = wDouble(groupModel, @"x"), igy = wDouble(groupModel, @"y");
        CGFloat ipx = MAX(24.0, MIN(dw - initSize.width - 24.0, igx - initSize.width * 0.5 + 36.0));
        CGFloat ipy = igy + 78.0;
        if (ipy + initSize.height > dh - 84.0) ipy = MAX(LMSizePanel + 12.0, igy - initSize.height - 8.0);
        [cv setFrameOrigin:NSMakePoint(round(ipx), round(ipy))];
        [bg addSubview:cv];
        [pw setContentView:bg];
        GSDisplayServer *server = GSCurrentServer();
        if (![server setDesktopLayer:LMWLayerOverlay forWindow:[pw windowNumber] output:output
                           namespace:@"lumenstep-widget-group" anchors:LMWAnchorTopLeft size:full.size
                                zone:-1 bottom:0 clickThrough:NO]) {
            [pw close];
            [pw release];
            return;
        }
        [pw orderFront:nil];
        [server desktopKeyboard:1 forWindow:[pw windowNumber] top:0 left:0];
        groupPopoverWindow = pw;
    }
    [groupPopoverWindow->cardView configureGroup:groupModel output:output focusName:focusName];
    NSSize cs = [groupPopoverWindow->cardView frame].size;
    CGFloat gx = wDouble(groupModel, @"x"), gy = wDouble(groupModel, @"y");
    CGFloat px = MAX(24.0, MIN(dw - cs.width - 24.0, gx - cs.width * 0.5 + 36.0));
    CGFloat py = gy + 78.0;
    if (py + cs.height > dh - 84.0) {
        py = MAX(LMSizePanel + 12.0, gy - cs.height - 8.0);
    }
    [groupPopoverWindow->cardView setFrameOrigin:NSMakePoint(round(px), round(py))];
    [[groupPopoverWindow contentView] setNeedsDisplay:YES];
}

- (void)applyBrokerState:(NSDictionary *)state {
    [latestState autorelease];
    latestState = [state retain];
    // This news comes over a socket, not as an input event, so tell assistive tools the screen changed.
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAccessibilityCollectionChangedNotification object:nil];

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
        CGFloat w = MAX(LMSizeDesktopCell, wDouble(wm, @"width"));
        CGFloat h = MAX(LMSizeDesktopCell, wDouble(wm, @"height"));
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
                // The front of a card at rest is passive and never has the keyboard. Its back is a
                // small form: a click on it may take the keyboard, as a click on any window does.
                BOOL keys = peek || wBool(wm, @"flipped");
                BOOL isSelfDragged = (draggedCard != nil && [existing contentView] == draggedCard && draggedCard->draggingCard);
                if (!isSelfDragged && (existing->posX != nx || existing->posY != ny || existing->keyboardEnabled != keys)) {
                    [existing updatePositionX:nx y:ny keyboard:keys animated:!layerChanged];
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

    [self reconcileGroupPopover:state];
    [self updateWallpaperDrop:state];
    if (draggedCard && draggedCard->draggingCard) {
        if (wSub(state, @"drag_dock_target") != nil) [self hideSnapGhost];
    }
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
