// SPDX-License-Identifier: GPL-2.0-or-later
// The panel reserves its 36 points on each output. Menus use one temporary
// transparent input layer so an outside click dismisses the entire cascade.
#import "../kit/LumenTypeToFind.h"

@class PanelView;
@interface NativePanel : NSObject {
    NSMutableDictionary *bars;
    LayerWindow *popup;
    NSDictionary *model;
@public
    BOOL systemOpen;
}
- (void)open:(NSDictionary *)item on:(NSString *)name;
- (PanelView *)menuView;
- (PanelView *)barForOutput:(NSString *)name;
- (void)setSystemOpen:(BOOL)open;
- (void)close;
- (void)syncOutputs:(NSDictionary *)walls;
- (void)receive:(NSDictionary *)message;
@end

static void panelAction(NSDictionary *item, NSString *event) {
    if (![item objectForKey:@"id"] || number(item, @"disabled")) return;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"panelAction", @"kind", event, @"event",
               [item objectForKey:@"id"], @"id", nil]);
}

// Draw the four-point logo even on fonts without dingbats, rotating 90 deg
// clockwise when the system menu opens and counterclockwise as it closes.
static void panelStar(CGFloat x, NSColor *ink, double progress) {
    NSBezierPath *star = [NSBezierPath bezierPath];
    [star moveToPoint:NSMakePoint(0, -8)];
    [star curveToPoint:NSMakePoint(8, 0) controlPoint1:NSMakePoint(1, -2)
         controlPoint2:NSMakePoint(2, -1)];
    [star curveToPoint:NSMakePoint(0, 8) controlPoint1:NSMakePoint(2, 1)
         controlPoint2:NSMakePoint(1, 2)];
    [star curveToPoint:NSMakePoint(-8, 0) controlPoint1:NSMakePoint(-1, 2)
         controlPoint2:NSMakePoint(-2, 1)];
    [star curveToPoint:NSMakePoint(0, -8) controlPoint1:NSMakePoint(-2, -1)
         controlPoint2:NSMakePoint(-1, -2)];
    [star closePath];
    NSAffineTransform *xf = [NSAffineTransform transform];
    [xf translateXBy:x yBy:18.0];
    if (fabs(progress) > 1e-4) {
        double bloom = 1.0 + 0.14 * sin(lmClamp01(progress) * M_PI);
        [xf rotateByRadians:progress * (M_PI * 0.5)];
        [xf scaleBy:(CGFloat)bloom];
    }
    [star transformUsingAffineTransform:xf];
    [ink setFill];
    [star fill];
}

static void drawPrivacyMicIcon(CGFloat cx, CGFloat cy, CGFloat size, BOOL muted, NSColor *strokeColor) {
    CGFloat s = size / 14.0;
    [strokeColor setStroke];
    NSBezierPath *cap = [NSBezierPath bezierPathWithRoundedRect:
        NSMakeRect(cx - 2.3 * s, cy - 5.5 * s, 4.6 * s, 7.2 * s)
        xRadius:2.3 * s yRadius:2.3 * s];
    [cap setLineWidth:1.5 * MAX(0.8, s)];
    [cap setLineCapStyle:NSRoundLineCapStyle];
    [cap setLineJoinStyle:NSRoundLineJoinStyle];
    [cap stroke];

    NSBezierPath *cradle = [NSBezierPath bezierPath];
    [cradle setLineWidth:1.5 * MAX(0.8, s)];
    [cradle setLineCapStyle:NSRoundLineCapStyle];
    [cradle appendBezierPathWithArcWithCenter:NSMakePoint(cx, cy - 0.5 * s)
                                       radius:4.3 * s
                                   startAngle:20.0
                                     endAngle:160.0
                                    clockwise:NO];
    [cradle moveToPoint:NSMakePoint(cx, cy + 3.8 * s)];
    [cradle lineToPoint:NSMakePoint(cx, cy + 5.6 * s)];
    [cradle moveToPoint:NSMakePoint(cx - 2.5 * s, cy + 5.6 * s)];
    [cradle lineToPoint:NSMakePoint(cx + 2.5 * s, cy + 5.6 * s)];
    if (muted) {
        [cradle moveToPoint:NSMakePoint(cx - 5.2 * s, cy - 5.0 * s)];
        [cradle lineToPoint:NSMakePoint(cx + 5.2 * s, cy + 5.0 * s)];
    }
    [cradle stroke];
}

static void drawPrivacyCameraIcon(CGFloat cx, CGFloat cy, CGFloat size, NSColor *strokeColor) {
    CGFloat s = size / 14.0;
    [strokeColor setStroke];
    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:
        NSMakeRect(cx - 5.8 * s, cy - 3.7 * s, 8.2 * s, 7.4 * s)
        xRadius:1.8 * s yRadius:1.8 * s];
    [body setLineWidth:1.5 * MAX(0.8, s)];
    [body setLineCapStyle:NSRoundLineCapStyle];
    [body setLineJoinStyle:NSRoundLineJoinStyle];
    [body stroke];

    NSBezierPath *lens = [NSBezierPath bezierPath];
    [lens setLineWidth:1.5 * MAX(0.8, s)];
    [lens setLineCapStyle:NSRoundLineCapStyle];
    [lens setLineJoinStyle:NSRoundLineJoinStyle];
    [lens moveToPoint:NSMakePoint(cx + 2.4 * s, cy - 1.6 * s)];
    [lens lineToPoint:NSMakePoint(cx + 5.8 * s, cy - 3.4 * s)];
    [lens lineToPoint:NSMakePoint(cx + 5.8 * s, cy + 3.4 * s)];
    [lens lineToPoint:NSMakePoint(cx + 2.4 * s, cy + 1.6 * s)];
    [lens closePath];
    [lens stroke];
}

static void drawPrivacyScreenIcon(CGFloat cx, CGFloat cy, CGFloat size, NSColor *strokeColor) {
    CGFloat s = size / 14.0;
    [strokeColor setStroke];
    NSBezierPath *frame = [NSBezierPath bezierPathWithRoundedRect:
        NSMakeRect(cx - 5.8 * s, cy - 4.6 * s, 11.6 * s, 7.4 * s)
        xRadius:1.5 * s yRadius:1.5 * s];
    [frame setLineWidth:1.5 * MAX(0.8, s)];
    [frame setLineCapStyle:NSRoundLineCapStyle];
    [frame setLineJoinStyle:NSRoundLineJoinStyle];
    [frame stroke];

    NSBezierPath *detail = [NSBezierPath bezierPath];
    [detail setLineWidth:1.5 * MAX(0.8, s)];
    [detail setLineCapStyle:NSRoundLineCapStyle];
    [detail setLineJoinStyle:NSRoundLineJoinStyle];
    [detail moveToPoint:NSMakePoint(cx, cy + 2.8 * s)];
    [detail lineToPoint:NSMakePoint(cx, cy + 5.0 * s)];
    [detail moveToPoint:NSMakePoint(cx - 3.0 * s, cy + 5.0 * s)];
    [detail lineToPoint:NSMakePoint(cx + 3.0 * s, cy + 5.0 * s)];
    [detail moveToPoint:NSMakePoint(cx - 2.1 * s, cy + 0.2 * s)];
    [detail lineToPoint:NSMakePoint(cx, cy - 1.9 * s)];
    [detail lineToPoint:NSMakePoint(cx + 2.1 * s, cy + 0.2 * s)];
    [detail stroke];
}

static void drawPrivacyCapIcon(NSString *cap, CGFloat cx, CGFloat cy, CGFloat size, BOOL muted, NSColor *strokeColor) {
    if ([cap isEqual:@"mic"]) drawPrivacyMicIcon(cx, cy, size, muted, strokeColor);
    else if ([cap isEqual:@"camera"]) drawPrivacyCameraIcon(cx, cy, size, strokeColor);
    else if ([cap isEqual:@"screen"]) drawPrivacyScreenIcon(cx, cy, size, strokeColor);
}

static void drawStatusSpeakerIcon(CGFloat cx, CGFloat cy, CGFloat size, int volume, BOOL muted, NSColor *color) {
    CGFloat s = size / 16.0;
    [NSGraphicsContext saveGraphicsState];
    [color setFill];
    [color setStroke];
    NSBezierPath *body = [NSBezierPath bezierPath];
    [body moveToPoint:NSMakePoint(cx - 5.6 * s, cy - 2.2 * s)];
    [body lineToPoint:NSMakePoint(cx - 3.0 * s, cy - 2.2 * s)];
    [body lineToPoint:NSMakePoint(cx - 0.2 * s, cy - 4.8 * s)];
    [body lineToPoint:NSMakePoint(cx - 0.2 * s, cy + 4.8 * s)];
    [body lineToPoint:NSMakePoint(cx - 3.0 * s, cy + 2.2 * s)];
    [body lineToPoint:NSMakePoint(cx - 5.6 * s, cy + 2.2 * s)];
    [body closePath];
    [body fill];
    if (muted) {
        NSBezierPath *xPath = [NSBezierPath bezierPath];
        [xPath setLineWidth:MAX(1.2, 1.45 * s)];
        [xPath setLineCapStyle:NSRoundLineCapStyle];
        [xPath moveToPoint:NSMakePoint(cx + 2.0 * s, cy - 2.2 * s)];
        [xPath lineToPoint:NSMakePoint(cx + 6.0 * s, cy + 2.2 * s)];
        [xPath moveToPoint:NSMakePoint(cx + 6.0 * s, cy - 2.2 * s)];
        [xPath lineToPoint:NSMakePoint(cx + 2.0 * s, cy + 2.2 * s)];
        [xPath stroke];
    } else {
        int arcs = volume <= 0 ? 0 : (volume < 50 ? 1 : 2);
        for (int i = 0; i < arcs; ++i) {
            NSBezierPath *wave = [NSBezierPath bezierPath];
            [wave setLineWidth:MAX(1.15, 1.4 * s)];
            [wave setLineCapStyle:NSRoundLineCapStyle];
            [wave appendBezierPathWithArcWithCenter:NSMakePoint(cx + 0.3 * s, cy)
                                             radius:(3.0 + i * 2.5) * s
                                         startAngle:-48 endAngle:48 clockwise:NO];
            [wave stroke];
        }
    }
    [NSGraphicsContext restoreGraphicsState];
}

static void drawStatusAirplaneIcon(CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    CGFloat s = size / 16.0;
    [NSGraphicsContext saveGraphicsState];
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint(cx - 1.0 * s, cy - 6.0 * s)];
    [p lineToPoint:NSMakePoint(cx + 1.0 * s, cy - 6.0 * s)];
    [p lineToPoint:NSMakePoint(cx + 1.2 * s, cy - 1.6 * s)];
    [p lineToPoint:NSMakePoint(cx + 6.0 * s, cy + 1.2 * s)];
    [p lineToPoint:NSMakePoint(cx + 6.0 * s, cy + 2.8 * s)];
    [p lineToPoint:NSMakePoint(cx + 1.2 * s, cy + 1.3 * s)];
    [p lineToPoint:NSMakePoint(cx + 1.0 * s, cy + 4.2 * s)];
    [p lineToPoint:NSMakePoint(cx + 2.6 * s, cy + 5.4 * s)];
    [p lineToPoint:NSMakePoint(cx + 2.6 * s, cy + 6.5 * s)];
    [p lineToPoint:NSMakePoint(cx, cy + 5.7 * s)];
    [p lineToPoint:NSMakePoint(cx - 2.6 * s, cy + 6.5 * s)];
    [p lineToPoint:NSMakePoint(cx - 2.6 * s, cy + 5.4 * s)];
    [p lineToPoint:NSMakePoint(cx - 1.0 * s, cy + 4.2 * s)];
    [p lineToPoint:NSMakePoint(cx - 1.2 * s, cy + 1.3 * s)];
    [p lineToPoint:NSMakePoint(cx - 6.0 * s, cy + 2.8 * s)];
    [p lineToPoint:NSMakePoint(cx - 6.0 * s, cy + 1.2 * s)];
    [p lineToPoint:NSMakePoint(cx - 1.2 * s, cy - 1.6 * s)];
    [p closePath];
    [color setFill];
    [p fill];
    [NSGraphicsContext restoreGraphicsState];
}

static void drawStatusMoonIcon(CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    CGFloat s = size / 16.0;
    CGFloat r1 = 5.4 * s;
    CGFloat ox = cx + 0.12 * r1;
    CGFloat oy = cy - 0.05 * r1;
    double a0 = -80.0 * M_PI / 180.0;
    double a1 = -330.0 * M_PI / 180.0;
    CGFloat ix = ox + 0.42 * r1 * cos(-25.0 * M_PI / 180.0);
    CGFloat iy = oy + 0.42 * r1 * sin(-25.0 * M_PI / 180.0);
    NSPoint ptA = NSMakePoint(ox + r1 * cos(a0), oy + r1 * sin(a0));
    NSPoint ptB = NSMakePoint(ox + r1 * cos(a1), oy + r1 * sin(a1));
    CGFloat r2 = hypot(ptB.x - ix, ptB.y - iy);
    double ia0 = atan2(ptB.y - iy, ptB.x - ix);
    double ia1 = atan2(ptA.y - iy, ptA.x - ix);
    if (ia1 <= ia0) ia1 += 2.0 * M_PI;
    [NSGraphicsContext saveGraphicsState];
    NSBezierPath *p = [NSBezierPath bezierPath];
    const int outerSteps = 24;
    for (int i = 0; i <= outerSteps; ++i) {
        double a = a0 + (a1 - a0) * ((double)i / outerSteps);
        NSPoint pt = NSMakePoint(ox + r1 * cos(a), oy + r1 * sin(a));
        if (i == 0) [p moveToPoint:pt];
        else [p lineToPoint:pt];
    }
    const int innerSteps = 20;
    for (int i = 1; i <= innerSteps; ++i) {
        double a = ia0 + (ia1 - ia0) * ((double)i / innerSteps);
        [p lineToPoint:NSMakePoint(ix + r2 * cos(a), iy + r2 * sin(a))];
    }
    [p closePath];
    [color setFill];
    [p fill];
    [NSGraphicsContext restoreGraphicsState];
}

static void drawStatusBatteryGlyph(NSRect box, int percent, BOOL charging, BOOL saver,
                                   BOOL keepAwake, BOOL keepUnlocked, NSColor *ink, BOOL darkPanel) {
    CGFloat bodyW = NSWidth(box) - 3.0;
    CGFloat bodyH = NSHeight(box);
    NSRect body = NSMakeRect(NSMinX(box), NSMinY(box), bodyW, bodyH);
    NSRect nub = NSMakeRect(NSMaxX(body) + 0.8, NSMidY(body) - 2.0, 2.0, 4.0);
    [[ink colorWithAlphaComponent:0.55] setStroke];
    NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(body, 0.5, 0.5) xRadius:2.4 yRadius:2.4];
    [outline setLineWidth:1.1];
    [outline stroke];
    [[ink colorWithAlphaComponent:0.55] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:nub xRadius:0.8 yRadius:0.8] fill];
    NSColor *fillColor = ink;
    if (charging) {
        fillColor = LMRawColor(darkPanel ? LMPaletteDarkSuccess : LMPaletteLightSuccess);
    } else if (percent <= LMPowerCriticalPercent) {
        fillColor = LMRawColor(darkPanel ? LMPaletteDarkDanger : LMPaletteLightDanger);
    } else if (percent <= LMPowerLowPercent || saver) {
        fillColor = LMRawColor(darkPanel ? LMPaletteDarkWarning : LMPaletteLightWarning);
    }
    int clamped = MAX(0, MIN(100, percent));
    if (clamped > 0) {
        CGFloat maxW = MAX(2.0, bodyW - 4.0);
        CGFloat fw = MAX(2.0, round(maxW * (clamped / 100.0)));
        NSRect fillRect = NSMakeRect(NSMinX(body) + 2.0, NSMinY(body) + 2.0, fw, MAX(2.0, bodyH - 4.0));
        [fillColor setFill];
        [[NSBezierPath bezierPathWithRoundedRect:fillRect xRadius:1.2 yRadius:1.2] fill];
    }
    if (charging) {
        CGFloat bx = NSMidX(body), by = NSMidY(body);
        NSBezierPath *bolt = [NSBezierPath bezierPath];
        [bolt moveToPoint:NSMakePoint(bx + 0.9, by - 3.6)];
        [bolt lineToPoint:NSMakePoint(bx - 1.9, by + 0.3)];
        [bolt lineToPoint:NSMakePoint(bx + 0.1, by + 0.3)];
        [bolt lineToPoint:NSMakePoint(bx - 0.9, by + 3.6)];
        [bolt lineToPoint:NSMakePoint(bx + 1.9, by - 0.3)];
        [bolt lineToPoint:NSMakePoint(bx - 0.1, by - 0.3)];
        [bolt closePath];
        [[NSColor whiteColor] setFill];
        [bolt fill];
    } else if (keepUnlocked || keepAwake) {
        NSColor *dotColor = keepUnlocked
            ? LMRawColor(darkPanel ? LMPaletteDarkWarning : LMPaletteLightWarning)
            : LMRawColor(darkPanel ? LMPaletteDarkSuccess : LMPaletteLightSuccess);
        [dotColor setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMaxX(body) - 1.5, NSMinY(body) - 1.8, 4.4, 4.4)] fill];
    }
}

static void drawActivityPlayIcon(CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    CGFloat halfH = size * 0.46;
    NSBezierPath *tri = [NSBezierPath bezierPath];
    [tri moveToPoint:NSMakePoint(cx - size * 0.28, cy - halfH)];
    [tri lineToPoint:NSMakePoint(cx + size * 0.40, cy)];
    [tri lineToPoint:NSMakePoint(cx - size * 0.28, cy + halfH)];
    [tri closePath];
    [color setFill];
    [tri fill];
}

static void drawActivityGearIcon(CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    double outerR = size * 0.48, innerR = size * 0.34, holeR = size * 0.16;
    const int teeth = 6;
    const double step = (2.0 * M_PI) / teeth;
    NSBezierPath *gear = [NSBezierPath bezierPath];
    [gear setWindingRule:NSEvenOddWindingRule];
    for (int i = 0; i < teeth; i++) {
        double a0 = i * step;
        double fracs[4] = {0.0, 0.22, 0.48, 0.70};
        double rads[4] = {innerR, outerR, outerR, innerR};
        for (int j = 0; j < 4; j++) {
            double ang = a0 + fracs[j] * step - M_PI_2;
            NSPoint pt = NSMakePoint(cx + rads[j] * cos(ang), cy + rads[j] * sin(ang));
            if (i == 0 && j == 0) [gear moveToPoint:pt];
            else [gear lineToPoint:pt];
        }
    }
    [gear closePath];
    [gear appendBezierPathWithOvalInRect:NSMakeRect(cx - holeR, cy - holeR, holeR * 2.0, holeR * 2.0)];
    [color setFill];
    [gear fill];
}

static void drawActivityProgressRing(CGFloat cx, CGFloat cy, CGFloat radius, double progress,
                                     NSColor *trackColor, NSColor *arcColor, NSColor *dotColor) {
    double p = MAX(0.0, MIN(1.0, progress));
    NSBezierPath *track = [NSBezierPath bezierPathWithOvalInRect:
        NSMakeRect(cx - radius, cy - radius, radius * 2.0, radius * 2.0)];
    [track setLineWidth:1.8];
    [trackColor setStroke];
    [track stroke];
    if (p > 0.005) {
        // PanelView is flipped (y increases downward): theta = -pi/2 + sweep goes clockwise from 12 o'clock.
        NSBezierPath *arc = [NSBezierPath bezierPath];
        int segs = MAX(8, (int)ceil(p * 32.0));
        for (int s = 0; s <= segs; s++) {
            double ang = -M_PI_2 + ((double)s / (double)segs) * (p * 2.0 * M_PI);
            NSPoint pt = NSMakePoint(cx + radius * cos(ang), cy + radius * sin(ang));
            if (s == 0) [arc moveToPoint:pt];
            else [arc lineToPoint:pt];
        }
        [arc setLineWidth:1.8];
        [arc setLineCapStyle:NSRoundLineCapStyle];
        [arcColor setStroke];
        [arc stroke];
    }
    [dotColor setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 1.7, cy - 1.7, 3.4, 3.4)] fill];
}

static NSDictionary *panelOverflow(NSArray *items, int index) {
    if (index >= [items count]) return nil;
    NSMutableArray *rows = [NSMutableArray array];
    for (; index<[items count]; ++index) {
        NSDictionary *item = [items objectAtIndex:index];
        if ([item objectForKey:@"id"]) [rows addObject:item];
    }
    if (![rows count]) return nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:@"overflow",@"id", @"…",@"title",
            rows,@"children", [[rows objectAtIndex:0] objectForKey:@"id"],@"first", nil];
}

@interface PanelHint : NSView {
    NSAttributedString *label;
}
@end
@implementation PanelHint
- (id)initWithText:(NSString *)text maxWidth:(CGFloat)width {
    NSAttributedString *content = [[[NSAttributedString alloc] initWithString:text
        attributes:shellFont(13,NO,[NSColor whiteColor])] autorelease];
    CGFloat available = MAX(1, MIN(width,450) - 2*LMSpace3);
    CGFloat wrapWidth = MIN(available, ceil([content size].width) + 2);
    NSRect layout = [content boundingRectWithSize:NSMakeSize(wrapWidth,CGFLOAT_MAX)
        options:NSStringDrawingUsesLineFragmentOrigin];
    self = [super initWithFrame:NSMakeRect(0,0,wrapWidth + 2*LMSpace3,
        MAX(30, ceil(NSHeight(layout)) + 2*LMSpace2))];
    label = [content retain];
    return self;
}
- (void)drawRect:(NSRect)dirty {
    NSRect box = NSInsetRect([self bounds], 0.5, 0.5);
    NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:box xRadius:8 yRadius:8];
    [[LMRawColor(0x132043) colorWithAlphaComponent:.97] setFill];
    [pill fill];
    [[[NSColor whiteColor] colorWithAlphaComponent:.20] setStroke];
    [pill setLineWidth:1.0];
    [pill stroke];
    [label drawInRect:NSInsetRect([self bounds],LMSpace3,LMSpace2)];
}
- (void)dealloc { [label release]; [super dealloc]; }
@end

// Draw the same controls as the destination, without mapping an interactive
// menu, changing focus, or exposing notification text before release.
@protocol PanelPullContent <NSObject>
- (void)drawCard;
@end
static id<PanelPullContent> calendarPullCard(NSDictionary *message, NSRect *frame);
static id<PanelPullContent> quickPullCard(NSDictionary *message, NSRect *frame);

@interface PanelPull : NSView {
    id<PanelPullContent> content;
    NSImage *history;
    NSRect card;
    CGFloat distance;
}
- (id)initWithSnapshot:(NSDictionary *)message;
- (NSPoint)anchor;
- (void)track:(CGFloat)value;
@end

@implementation PanelPull
- (BOOL)isFlipped { return YES; }
- (id)initWithSnapshot:(NSDictionary *)message {
    self = [super initWithFrame:NSZeroRect];
    if ([message objectForKey:@"data"]) {
        history = [[NSImage alloc] initWithData:[message objectForKey:@"data"]];
        CGFloat w = number(message, @"width");
        card = NSMakeRect(number(message, @"screenWidth") - w - LMSpace2, LMSizePanel + LMSpace2,
                          w, number(message, @"height"));
    } else if ([[message objectForKey:@"key"] isEqual:@"clock"]) {
        content = [calendarPullCard(message, &card) retain];
    } else {
        content = [quickPullCard(message, &card) retain];
    }
    [self setFrameSize:card.size];
    return self;
}
- (NSPoint)anchor { return card.origin; }
- (void)track:(CGFloat)value {
    value = MIN(NSHeight(card), floor(value));
    if (distance == value) return;
    distance = value;
    LMRedrawAtFrame(self);
}
- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    if (distance <= 0) return;
    CGFloat w = NSWidth(card), r = MIN(LMRadiusOverlay, distance / 2);
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, 0, w, distance) xRadius:r yRadius:r] addClip];
    if (content) {
        NSAffineTransform *translation = [NSAffineTransform transform];
        [translation translateXBy:-NSMinX(card) yBy:-NSMinY(card)];
        [translation concat];
        [content drawCard];
    } else {
        [history drawInRect:[self bounds] fromRect:NSZeroRect operation:NSCompositeSourceOver
                   fraction:1 respectFlipped:YES hints:nil];
    }
    [NSGraphicsContext restoreGraphicsState];
    LMPalette pal = LMPaletteCurrent();
    BOOL ready = distance >= LMSizeDragMin;
    CGFloat grip = ready ? LMSizeTouchTarget : LMSizeTarget;
    NSRect bar = NSMakeRect((w - grip) / 2, distance - LMSpace2, grip, LMSpace1);
    shellRound(NSInsetRect(bar, -1, -1), LMColorSurfaceBg());
    shellRound(bar, LMRawColor(ready ? pal.accentText : pal.muted));
}
- (void)dealloc { [content release]; [history release]; [super dealloc]; }
@end

// The layer handles pointer dispatch itself. Expose the same targets and
// current frames to the AppKit accessibility bridge.
@interface PanelButton : NSView {
    NSString *label;
    BOOL pullEnabled;
}
- (void)setLabel:(NSString *)value;
- (void)setPullEnabled:(BOOL)value;
@end
@implementation PanelButton
- (BOOL)isFlipped { return YES; }
- (void)setPullEnabled:(BOOL)value { pullEnabled = value; }
- (BOOL)lumenAcceptsMultiTouch { return pullEnabled; }
- (void)setLabel:(NSString *)value {
    if ([label isEqual:value] || (!label && !value)) return;
    [label release];
    label = [value copy];
    [[NSNotificationCenter defaultCenter]
        postNotificationName:LMAccessibilityCollectionChangedNotification object:self];
}
- (NSString *)accessibilityLabel { return label; }
- (BOOL)accessibilityPerformPress {
    [[self superview] performSelector:@selector(activateButton:) withObject:self];
    return YES;
}
- (void)dealloc { [label release]; [super dealloc]; }
@end

@interface PanelStatus : NSView {
    NSString *text;
}
- (void)setText:(NSString *)value;
@end
@implementation PanelStatus
- (void)lumenAccessibilityStatus {}
- (void)setText:(NSString *)value {
    if ([text isEqual:value] || (!text && !value)) return;
    [text release];
    text = [value copy];
}
- (NSString *)accessibilityLabel { return text; }
- (void)dealloc { [text release]; [super dealloc]; }
@end

@interface PanelView : NSView {
    PanelStatus *status;
    PanelButton *bell, *star, *camera, *demoMode, *showPrivate, *captureMic, *captureCam, *capturePause, *clipboardButton, *castButton, *bluetooth, *network, *sound, *battery, *quickButton, *clockButton, *workspaceButton, *privacyButton, *activityButton, *oskButton;
    int lastGap;
    NativePanel *owner;
    NSDictionary *state;
    NSMutableArray *hits, *path, *offsets, *menuColumns;
    NSString *selection, *pulsedKey, *lastCueText;
    NSMutableDictionary *icons;
    LayerWindow *tip, *pull;
    PanelButton *pullButton;
    NSPoint pullStart;
    NSUInteger contacts;
    BOOL pullMoved;
    CGFloat pullDistance;
    NSNumber *pullRequest;
    LMSpring starSpring, bellSwing, indicatorPulse, wsSlide, privReveal, activityReveal;
    NSTimeInterval animRequested;
    BOOL popup, keyboardSelection, starReady, wsSlideReady, privRevealReady, activityRevealReady;
}
- (id)initFor:(NativePanel *)panel menu:(NSDictionary *)item;
- (void)update:(NSDictionary *)model;
- (void)syncPopupState;
- (void)ringBell;
- (void)pulseIndicator:(NSString *)key;
- (void)dismiss;
- (void)beginPull:(PanelButton *)button at:(NSPoint)point;
- (void)trackPull:(NSPoint)point release:(BOOL)release;
- (void)cancelPull;
@end

@implementation PanelButton (Touch)
- (void)lumenTouchDown:(int)tid point:(NSPoint)p time:(NSTimeInterval)time {
    PanelView *bar = (PanelView *)[self superview];
    [bar beginPull:self at:[self convertPoint:p toView:bar]];
}
- (void)lumenTouchMoved:(int)tid point:(NSPoint)p time:(NSTimeInterval)time {
    PanelView *bar = (PanelView *)[self superview];
    [bar trackPull:[self convertPoint:p toView:bar] release:NO];
}
- (void)lumenTouchUp:(int)tid point:(NSPoint)p time:(NSTimeInterval)time {
    PanelView *bar = (PanelView *)[self superview];
    [bar trackPull:[self convertPoint:p toView:bar] release:YES];
}
- (void)lumenTouchCancelled { [(PanelView *)[self superview] cancelPull]; }
@end

// Only the temporary layer owns the keyboard. The permanent bar remains
// available to assistive technology through its individual buttons.
@interface PanelMenu : PanelView <LMAccessibleCollection> {
    LMTypeToFind find;
    BOOL fromBar, indicators;
    NSString *heading, *indicator;
    NSArray *rows;
}
- (void)focusBar;
- (BOOL)reveal:(NSArray *)keys;
@end

static NSString *panelKey(NSDictionary *item) {
    return [item objectForKey:@"id"] ?: [item objectForKey:@"key"];
}

@implementation PanelView
- (id)initFor:(NativePanel *)panel menu:(NSDictionary *)item {
    self = [super initWithFrame:NSMakeRect(0, 0, 2, 36)];
    owner = panel;
    hits = [NSMutableArray new];
    path = [NSMutableArray new];
    offsets = [NSMutableArray new];
    menuColumns = [NSMutableArray new];
    icons = [NSMutableDictionary new];
    popup = [self isKindOfClass:[PanelMenu class]];
    if (item) {
        [path addObject:item];
        [offsets addObject:[NSNumber numberWithInt:0]];
        panelAction(item, @"opened");
    }
    if (!popup) {
        star = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        [star setLabel:@"LumenStep system menu"];
        bell = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        [bell setPullEnabled:YES];
        [self addSubview:star];
        [self addSubview:bell];
        camera = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        demoMode = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        [self addSubview:demoMode];
        showPrivate = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        [self addSubview:showPrivate];
        captureMic = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        captureCam = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        capturePause = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        clipboardButton = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        [self addSubview:camera];
        [self addSubview:captureMic];
        [self addSubview:captureCam];
        [self addSubview:capturePause];
        [self addSubview:clipboardButton];
        castButton = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        bluetooth = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        network = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        sound = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        battery = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        quickButton = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        [quickButton setPullEnabled:YES];
        [quickButton setLabel:@"Quick Settings"];
        [quickButton setHidden:YES];
        clockButton = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        [clockButton setPullEnabled:YES];
        [clockButton setLabel:@"Date and time, open calendar"];
        workspaceButton = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        [workspaceButton setHidden:YES];
        privacyButton = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        [privacyButton setHidden:YES];
        activityButton = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        [activityButton setHidden:YES];
        oskButton = [[[PanelButton alloc] initWithFrame:NSZeroRect] autorelease];
        [oskButton setLabel:@"On-Screen Keyboard"];
        [oskButton setHidden:YES];
        [self addSubview:oskButton];
        [self addSubview:castButton];
        [self addSubview:bluetooth];
        [self addSubview:network];
        [self addSubview:sound];
        [self addSubview:battery];
        [self addSubview:quickButton];
        [self addSubview:clockButton];
        [self addSubview:workspaceButton];
        [self addSubview:privacyButton];
        [self addSubview:activityButton];
        status = [[[PanelStatus alloc] initWithFrame:NSZeroRect] autorelease];
        [self addSubview:status];
    }
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)lumenAccessibilityPanel {}
- (void)trim:(int)depth {
    while ([path count] > depth) {
        panelAction([path lastObject], @"closed");
        [path removeLastObject];
        [offsets removeLastObject];
    }
}
- (void)dismiss { [self trim:0]; }
- (void)hideHint {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showHint) object:nil];
    [tip close];
    [tip release];
    tip = nil;
}
- (BOOL)indicatorOpen:(NSString *)key {
    if ([key isEqual:@"notifications"] || [key isEqual:@"activity"])
        return number(state, @"activityOpen");
    if ([key isEqual:@"clock"]) return number(state, @"calendarOpen");
    if ([key isEqual:@"quickSettings"])
        return number(state, @"quickSettingsOpen");
    NSString *output = [(LayerWindow *)[self window] output];
    return key && [output isEqual:[[state objectForKey:@"openOutputs"] objectForKey:key]];
}
- (void)showHint {
    if (![[self window] isVisible]) return;
    for (NSDictionary *hit in hits) {
        NSDictionary *item = [hit objectForKey:@"item"];
        if (![[item objectForKey:@"key"] isEqual:selection]) continue;
        NSString *text = [item objectForKey:@"hint"] ?: [item objectForKey:@"title"];
        NSString *itemKey = [item objectForKey:@"key"];
        if ([self indicatorOpen:itemKey]) return;
        if (![text isKindOfClass:[NSString class]] || ![text length]) return;
        CGFloat width = [self bounds].size.width;
        PanelHint *hint = [[PanelHint alloc] initWithText:text maxWidth:width-8];
        CGFloat left = NSMidX([[hit objectForKey:@"rect"] rectValue])-[hint bounds].size.width/2;
        tip = [[LayerWindow alloc] initOn:[(LayerWindow *)[self window] output] view:hint
            role:@"lumenstep-tooltip" layer:Overlay anchors:5 zone:-1 bottom:0];
        [tip setTop:42 left:MAX(4,MIN(width-[hint bounds].size.width-4,left)) keyboardOnDemand:NO];
        [hint release];
        break;
    }
}
- (void)syncPopupState {
    [self setNeedsDisplay:YES];
}
- (void)ringBell {
    if (popup || LMReducedMotion()) return;
    NSTimeInterval now = LMMotionNow();
    bellSwing.destination = 0.0;
    bellSwing.velocity = 11.0;
    bellSwing.spec = (LMSpringSpec){34.0, 0.42};
    bellSwing.quantum = 0.006;
    bellSwing.updated = now;
    bellSwing.end = now + 1.5;
    [self setNeedsDisplay:YES];
}
- (void)pulseIndicator:(NSString *)key {
    if (popup || ![key length] || LMReducedMotion()) return;
    [pulsedKey release];
    pulsedKey = [key copy];
    indicatorPulse.value = 1.0;
    indicatorPulse.velocity = 0.0;
    LMSpringTargetSpec(&indicatorPulse, 0.0, LMMotionNow(), LMSpringSpatialFast, NO);
    [self setNeedsDisplay:YES];
}
- (void)update:(NSDictionary *)model {
    NSString *incomingCue = [model objectForKey:@"cueText"];
    if (!popup && [incomingCue isKindOfClass:[NSString class]] && [incomingCue length] &&
        ![incomingCue isEqual:lastCueText]) {
        [self ringBell];
    }
    [lastCueText release];
    lastCueText = [incomingCue isKindOfClass:[NSString class]] ? [incomingCue copy] : nil;
    [state release];
    state = [model retain];
    if ([icons count] > 48) [icons removeAllObjects];
    // Rebind open submenus by ID on asynchronous layout/property updates.
    NSArray *rows = [state objectForKey:@"items"];
    for (int i=0; i<[path count]; ++i) {
        NSDictionary *old = [path objectAtIndex:i], *next = nil;
        if ([old objectForKey:@"tray"]) {
            next = [NSDictionary dictionaryWithObjectsAndKeys:[state objectForKey:@"trayKey"], @"tray",
                    [state objectForKey:@"tray"], @"children", nil];
        } else if ([old objectForKey:@"first"]) {
            for (int index=0; index<[rows count]; ++index) {
                if ([[[rows objectAtIndex:index] objectForKey:@"id"] isEqual:[old objectForKey:@"first"]]) {
                    next = panelOverflow(rows,index);
                    break;
                }
            }
        } else {
            for (NSDictionary *row in rows) {
                if ([[row objectForKey:@"id"] isEqual:[old objectForKey:@"id"]]) { next = row; break; }
            }
        }
        if (!next || number(next, @"disabled") || ![next objectForKey:@"children"]) { [self trim:i]; break; }
        [path replaceObjectAtIndex:i withObject:next];
        rows = [next objectForKey:@"children"];
    }
    [self setNeedsDisplay:YES];
}
- (NSColor *)color:(NSString *)name { return rgba([[state objectForKey:@"colors"] objectForKey:name]); }
- (void)addHit:(NSDictionary *)item rect:(NSRect)r depth:(int)d {
    [hits addObject:[NSDictionary dictionaryWithObjectsAndKeys:item, @"item",
        [NSValue valueWithRect:r], @"rect", [NSNumber numberWithInt:d], @"depth", nil]];
}
- (NSDictionary *)hitAt:(NSPoint)point {
    for (NSDictionary *hit in [hits reverseObjectEnumerator])
        if (NSPointInRect(point, [[hit objectForKey:@"rect"] rectValue])) return hit;
    return nil;
}
- (NSDictionary *)hit:(NSEvent *)event {
    return [self hitAt:[self convertPoint:[event locationInWindow] fromView:nil]];
}
- (BOOL)highlight:(NSDictionary *)item depth:(int)d {
    NSString *key = [item objectForKey:@"id"] ?: [item objectForKey:@"key"];
    return [key isEqual:selection] || (d < [path count] && [[path objectAtIndex:d] isEqual:item]);
}
- (CGFloat)drawBar {
    CGFloat width = [self bounds].size.width;
    BOOL compact = width <= 1152;
    NSTimeInterval now = LMMotionNow();
    double starDest = (owner && owner->systemOpen) ? 1.0 : 0.0;
    if (!starReady || starSpring.destination != starDest) {
        LMSpringTargetSpatial(&starSpring, starDest, now, LMSpringSpatialSlow, 0.003,
            !starReady || LMReducedMotion());
        starReady = YES;
    }
    // Allocating the full-screen menu overlay on HiDPI outputs can span a
    // couple of frames; cap the step so the clockwise opening turn is
    // never skipped straight to its 90-deg resting symmetry.
    if (starSpring.end && now - starSpring.updated > 1.0 / 30.0)
        starSpring.updated = now - 1.0 / 60.0;
    BOOL moving = LMSpringAdvance(&starSpring, now);
    moving |= LMSpringAdvance(&bellSwing, now);
    moving |= LMSpringAdvance(&indicatorPulse, now);
    if (moving) LMRequestFrame(self, &animRequested);
    [[self color:@"panel"] setFill];
    NSRectFillUsingOperation(NSMakeRect(0,0,width,36), NSCompositeCopy);
    NSColor *ink = [self color:@"panel_fg"];
    NSColor *hover = [NSColor colorWithCalibratedWhite:1 alpha:.19];
    NSDictionary *normal = shellFont(13, NO, ink);
    NSString *clock = [state objectForKey:compact ? @"shortClock" : @"clock"];
    CGFloat clockW = ceil([clock sizeWithAttributes:normal].width);
    CGFloat textX = width - (compact ? 11 : 21) - clockW;
    CGFloat end = textX - 7;
    NSRect clockRect = NSMakeRect(textX - 5, 0, clockW + 10, 36);
    NSDictionary *clockItem = [NSDictionary dictionaryWithObjectsAndKeys:
        @"clock", @"key", nil];
    [self addHit:clockItem rect:clockRect depth:0];
    [clockButton setFrame:clockRect];
    [clockButton setLabel:@"Date and time, open calendar"];
    if ([self highlight:clockItem depth:0] || number(state, @"calendarOpen"))
        shellRound(NSInsetRect(clockRect, 0, 2), hover);
    shellText(clock, NSMakeRect(textX, 0, width - textX, 36), normal);
    CGFloat reserved = LMSizeControl;
    BOOL hasQuick = NO;
    NSDictionary *qs = [state objectForKey:@"quickSettings"];
    if ([qs isKindOfClass:[NSDictionary class]] && number(qs, @"visible")) {
        BOOL darkPanel = NO;
        NSArray *pVals = [[state objectForKey:@"colors"] objectForKey:@"panel"];
        if ([pVals count] >= 3) {
            double lum = ([[pVals objectAtIndex:0] doubleValue]
                        + [[pVals objectAtIndex:1] doubleValue]
                        + [[pVals objectAtIndex:2] doubleValue]) / 3.0;
            darkPanel = lum < 128.0;
        }
        BOOL btConn = number(qs, @"bluetoothConnected");
        BOOL quietOn = number(qs, @"quietActive");
        BOOL hasBat = number(qs, @"hasBattery");
        int batPct = MAX(0, MIN(100, number(qs, @"batteryPercent")));
        NSString *pctText = (hasBat && !compact) ? [NSString stringWithFormat:@"%d%%", batPct] : @"";
        NSDictionary *pctFont = shellFont(11.5, YES, ink);
        CGFloat pctW = [pctText length] ? (ceil(LMMeasureTabularString(pctText, pctFont).width) + 4.0) : 0.0;
        CGFloat contentW = 16.0; // network
        if (btConn) contentW += 16.0;
        if (quietOn) contentW += 16.0;
        contentW += 18.0; // sound
        if (hasBat) contentW += 22.0 + pctW;
        CGFloat pillW = 9.0 + contentW + 9.0;
        if (end - pillW - 4.0 >= reserved) {
            hasQuick = YES;
            end -= pillW + 4.0;
            NSRect hitRect = NSMakeRect(end, 0, pillW, 36);
            NSRect pillRect = NSMakeRect(end + 0.5, 6.0, pillW - 1.0, 24.0);
            NSString *accLabel = [qs objectForKey:@"accessibleLabel"] ?: @"Quick Settings";
            NSDictionary *qsItem = [NSDictionary dictionaryWithObjectsAndKeys:
                @"quickSettings", @"key",
                [qs objectForKey:@"hint"] ?: accLabel, @"hint", nil];
            [self addHit:qsItem rect:hitRect depth:0];
            [quickButton setFrame:hitRect];
            [quickButton setLabel:accLabel];

            BOOL qsOpen = [self indicatorOpen:@"quickSettings"];
            BOOL qsHover = [self highlight:qsItem depth:0];
            NSBezierPath *pillPath = [NSBezierPath bezierPathWithRoundedRect:pillRect
                                                                     xRadius:12.0 yRadius:12.0];
            [[ink colorWithAlphaComponent:qsOpen ? 0.26 : (qsHover ? 0.20 : (darkPanel ? 0.14 : 0.09))] setFill];
            [pillPath fill];
            [[ink colorWithAlphaComponent:qsOpen ? 0.34 : (darkPanel ? 0.20 : 0.16)] setStroke];
            [pillPath setLineWidth:1.0];
            [pillPath stroke];

            CGFloat gx = end + 9.0;
            CGFloat gy = 18.0;
            NSString *netKind = [qs objectForKey:@"networkKind"] ?: @"offline";
            if ([netKind isEqual:@"airplane"]) {
                drawStatusAirplaneIcon(gx + 7.5, gy, 13.0, ink);
            } else if ([netKind isEqual:@"ethernet"]) {
                connDrawEthernet(gx + 7.5, gy, 13.0, ink);
            } else if ([netKind isEqual:@"wifi"]) {
                connDrawWifiSignal(number(qs, @"networkBars"), NO, gx + 7.5, gy, 13.5, ink,
                                   [ink colorWithAlphaComponent:0.32]);
            } else {
                connDrawWifiSignal(0, NO, gx + 7.5, gy, 13.5, ink,
                                   [ink colorWithAlphaComponent:0.32]);
            }
            gx += 16.0;
            if (btConn) {
                drawBluetoothRune(gx + 6.5, gy, 0.85, ink);
                gx += 16.0;
            }
            if (quietOn) {
                drawStatusMoonIcon(gx + 6.5, gy, 12.0, ink);
                gx += 16.0;
            }
            drawStatusSpeakerIcon(gx + 7.5, gy, 15.0, number(qs, @"volume"), number(qs, @"muted"), ink);
            gx += 18.0;
            if (hasBat) {
                drawStatusBatteryGlyph(NSMakeRect(gx, gy - 5.0, 19.0, 10.0), batPct,
                                       number(qs, @"charging"), number(qs, @"batterySaver"),
                                       number(qs, @"keepAwake"), number(qs, @"keepUnlocked"),
                                       ink, darkPanel);
                gx += 22.0;
                if ([pctText length]) {
                    CGFloat th = LMMeasureTabularString(pctText, pctFont).height;
                    LMDrawTabularString(pctText, NSMakePoint(round(gx), round(gy - th * 0.5)), pctFont);
                }
            }
            end -= 2.0;
        }
    }
    BOOL hasDemo = NO, hasShowPrivate = NO, hasCamera = NO, hasCaptureMic = NO, hasCaptureCam = NO, hasCapturePause = NO, hasClipboard = NO;
    BOOL hasCast = NO, hasBluetooth = NO, hasNetwork = NO, hasSound = NO, hasBell = NO, hasBattery = NO, hasOsk = NO;
    NSDictionary *oskInfo = [state objectForKey:@"oskButton"];
    if (oskInfo && number(oskInfo, @"visible")) {
        CGFloat ow = 30.0;
        if (end - ow >= reserved) {
            hasOsk = YES;
            end -= ow;
            NSRect oRect = NSMakeRect(end, 0, ow, LMSizePanel);
            NSDictionary *oItem = [NSDictionary dictionaryWithObjectsAndKeys:
                @"osk", @"key", @"On-Screen Keyboard", @"hint", nil];
            [self addHit:oItem rect:oRect depth:0];
            [oskButton setFrame:oRect];
            if (number(oskInfo, @"active") || [self highlight:oItem depth:0]) {
                shellRound(NSInsetRect(oRect, 2, 4), number(oskInfo, @"active") ? [ink colorWithAlphaComponent:0.20] : hover);
            }
            LMDrawIcon(LMIconKeyboard, NSMakeRect(end + 6.0, 9.0, 18.0, 18.0), ink, NO);
            end -= 2.0;
        }
    }
    for (NSDictionary *item in [[state objectForKey:@"indicators"] reverseObjectEnumerator]) {
        BOOL shown = [[item objectForKey:@"key"] isEqual:@"demoMode"];
        // Tray icons are optional. Leave room for the hardware privacy pill.
        if ((shown || [[item objectForKey:@"key"] isEqual:@"showPrivate"]) &&
            number([state objectForKey:@"privacy"], @"visible"))
            reserved = 60 + (compact ? 68 : 168) + 6;
        if (shown) {
            NSString *label = [item objectForKey:compact ? @"short" : @"title"];
            NSDictionary *font = shellFont(LMTypeCaptionSize, YES, LMRawColor(LMPaletteLightWarning));
            CGFloat total = ceil([label sizeWithAttributes:font].width) + 2 * LMSpace3;
            end -= total;
            NSRect rect = NSMakeRect(end, 0, total, LMSizePanel);
            [self addHit:item rect:rect depth:0];
            hasDemo = YES;
            [demoMode setFrame:rect];
            [demoMode setLabel:[item objectForKey:@"title"]];
            NSRect pill = NSInsetRect(rect, LMSpace1, LMSpace1);
            shellRound(pill, LMRawColor(LMPaletteDarkWarning));
            if ([self highlight:item depth:0]) shellRound(pill, hover);
            shellText(label, NSInsetRect(rect, LMSpace3, 0), font);
            continue;
        }
        int size = number(item, @"size") ?: 18;
        NSString *title = [item objectForKey:@"text"];
        BOOL tabularTitle = [[item objectForKey:@"key"] isEqual:@"capture"] && [title length] > 0;
        CGFloat titleW = [title length]
            ? (tabularTitle ? ceil(LMMeasureTabularString(title, normal).width)
                            : ceil([title sizeWithAttributes:normal].width))
            : 0;
        CGFloat total = size+(compact ? 10 : 20)+([title length] ? titleW+5 : 0);
        if (number(item,@"width")) total = number(item,@"width");
        if (end-total < reserved) break;
        end -= total;
        NSRect rect = NSMakeRect(end,0,total,36);
        [self addHit:item rect:rect depth:0];
        NSString *key = [item objectForKey:@"key"];
        if ([self highlight:item depth:0] || [self indicatorOpen:key]) shellRound(NSInsetRect(rect,0,2),hover);
        NSString *data = [item objectForKey:@"image"];
        if (!data) continue;
        NSImage *icon = [icons objectForKey:data];
        if (!icon) {
            NSData *png = [[NSData alloc] initWithBase64EncodedString:data options:0];
            icon = LMPhotoMake(png, 128, NULL);
            [png release];
            if (icon) [icons setObject:icon forKey:data];
        }
        PanelButton *button = [key isEqual:@"notifications"] ? bell :
            [key isEqual:@"cast"] ? castButton :
            [key isEqual:@"bluetooth"] ? bluetooth :
            [key isEqual:@"network"] ? network : [key isEqual:@"sound"] ? sound :
            [key isEqual:@"battery"] ? battery :
            [key isEqual:@"capture"] ? camera :
            [key isEqual:@"showPrivate"] ? showPrivate :
            [key isEqual:@"captureMic"] ? captureMic :
            [key isEqual:@"captureCam"] ? captureCam :
            [key isEqual:@"capturePause"] ? capturePause :
            [key isEqual:@"clipboard"] ? clipboardButton : nil;
        if (button) {
            hasCamera |= button == camera;
            hasShowPrivate |= button == showPrivate;
            hasCaptureMic |= button == captureMic;
            hasCaptureCam |= button == captureCam;
            hasCapturePause |= button == capturePause;
            hasClipboard |= button == clipboardButton;
            hasCast |= button == castButton;
            hasBluetooth |= button == bluetooth;
            hasNetwork |= button == network;
            hasSound |= button == sound;
            hasBell |= button == bell;
            hasBattery |= button == battery;
            [button setFrame:rect];
            [button setLabel:[item objectForKey:@"title"]];
        }
        NSRect image = NSMakeRect(end+(number(item,@"width") ? (total-size)/2 : (compact ? 5 : 10)), (36-size)/2, size, size);
        BOOL swingBell = [key isEqual:@"notifications"] && fabs(bellSwing.value) > 1e-4 && !LMReducedMotion();
        BOOL pulseInd = pulsedKey && [key isEqual:pulsedKey] && fabs(indicatorPulse.value) > 1e-4 && !LMReducedMotion();
        if (swingBell || pulseInd) {
            [NSGraphicsContext saveGraphicsState];
            NSAffineTransform *xf = [NSAffineTransform transform];
            if (swingBell) {
                CGFloat px = NSMidX(image), py = NSMinY(image) + 2.0;
                [xf translateXBy:px yBy:py];
                [xf rotateByRadians:bellSwing.value * 0.24];
                [xf translateXBy:-px yBy:-py];
            } else {
                CGFloat px = NSMidX(image), py = NSMidY(image);
                CGFloat sc = 1.0 - 0.11 * indicatorPulse.value;
                [xf translateXBy:px yBy:py];
                [xf scaleBy:sc];
                [xf translateXBy:-px yBy:-py];
            }
            [xf concat];
            [icon drawInRect:image fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1
                respectFlipped:YES hints:nil];
            [NSGraphicsContext restoreGraphicsState];
        } else {
            [icon drawInRect:image fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1
                respectFlipped:YES hints:nil];
        }
        if (tabularTitle) {
            NSRect tr = NSMakeRect(NSMaxX(image)+5, 0, MAX(0, total-size-5), 36);
            NSString *fit = LMFitTabular(title, tr.size.width, normal);
            CGFloat th = LMMeasureTabularString(fit, normal).height;
            LMDrawTabularString(fit, NSMakePoint(round(tr.origin.x), round(NSMidY(tr) - th / 2)), normal);
        } else {
            shellText(title,NSMakeRect(NSMaxX(image)+5,0,total-size,36),normal);
        }
    }
    BOOL hasPrivacy = NO;
    NSDictionary *priv = [state objectForKey:@"privacy"];
    if (priv && number(priv, @"visible")) {
        NSArray *caps = [priv objectForKey:@"caps"];
        int capCount = (int)MIN(3, [caps count]);
        NSString *privMode = [priv objectForKey:@"mode"] ?: @"hidden";
        BOOL isActive = [privMode isEqual:@"active"];
        NSString *privText = compact ? @"" : ([priv objectForKey:@"pillText"] ?: @"");
        NSDictionary *privFont = shellFont(12, YES, isActive ? [NSColor whiteColor] : ink);
        CGFloat iconW = capCount * 16.0 + MAX(0, capCount - 1) * 2.0;
        CGFloat textW = [privText length] ? (ceil([privText sizeWithAttributes:privFont].width) + 6.0) : 0.0;
        CGFloat pillW = MAX(34.0, MIN(168.0, 8.0 + iconW + textW + 8.0));
        if (capCount > 0 && end - pillW - 6.0 >= 60.0) {
            hasPrivacy = YES;
            end -= pillW + 4.0;
            NSRect hitRect = NSMakeRect(end, 0, pillW, 36);
            NSRect pillRect = NSMakeRect(end + 0.5, 6.0, pillW - 1.0, 24.0);
            NSString *accLabel = [priv objectForKey:@"accessibleLabel"] ?: @"Privacy indicator";
            NSDictionary *privItem = [NSDictionary dictionaryWithObjectsAndKeys:
                @"privacy", @"key",
                accLabel, @"hint", nil];
            [self addHit:privItem rect:hitRect depth:0];
            [privacyButton setFrame:hitRect];
            [privacyButton setLabel:accLabel];

            NSTimeInterval now = LMMotionNow();
            BOOL instant = !privRevealReady || LMReducedMotion() || number(priv, @"reducedMotion");
            if (!privRevealReady || privReveal.destination != 1.0 || instant) {
                LMSpringTargetSpatial(&privReveal, 1.0, now,
                    LMSpringSpatialFast, 0.005, instant);
                if (!instant && !privRevealReady) {
                    privReveal.value = 0.88;
                    privReveal.velocity = 0.0;
                }
                privRevealReady = YES;
            }
            if (LMSpringAdvance(&privReveal, now)) LMRequestFrame(self, &animRequested);

            BOOL privOpen = number(state, @"privacyOpen");
            BOOL privHover = [self highlight:privItem depth:0];
            NSColor *greenFill = LMRawColor(LMPaletteLightSuccess);
            NSColor *greenBorder = LMRawColor(LMPaletteDarkSuccess);
            NSColor *contentColor = isActive ? [NSColor whiteColor] : [ink colorWithAlphaComponent:0.94];

            [NSGraphicsContext saveGraphicsState];
            double sv = instant ? 1.0 : MAX(0.86, MIN(1.06, privReveal.value));
            if (fabs(sv - 1.0) > 1e-3) {
                NSAffineTransform *xf = [NSAffineTransform transform];
                [xf translateXBy:NSMidX(pillRect) yBy:NSMidY(pillRect)];
                [xf scaleBy:(CGFloat)sv];
                [xf translateXBy:-NSMidX(pillRect) yBy:-NSMidY(pillRect)];
                [xf concat];
            }
            NSBezierPath *pillPath = [NSBezierPath bezierPathWithRoundedRect:pillRect
                                                                     xRadius:12.0 yRadius:12.0];
            if (isActive) {
                [[greenFill colorWithAlphaComponent:(privHover || privOpen) ? 1.0 : 0.96] setFill];
                [pillPath fill];
                [[greenBorder colorWithAlphaComponent:privOpen ? 0.90 : 0.60] setStroke];
                [pillPath setLineWidth:privOpen ? 1.3 : 1.0];
                [pillPath stroke];
            } else {
                [[ink colorWithAlphaComponent:privOpen ? 0.20 : (privHover ? 0.16 : 0.10)] setFill];
                [pillPath fill];
                [[greenBorder colorWithAlphaComponent:privOpen ? 0.88 : 0.72] setStroke];
                [pillPath setLineWidth:1.2];
                [pillPath stroke];
            }
            BOOL micMuted = number(priv, @"micMuted") && isActive;
            CGFloat ix = end + 8.0;
            for (int ci = 0; ci < capCount; ++ci) {
                NSString *cap = [caps objectAtIndex:ci];
                drawPrivacyCapIcon(cap, ix + 7.5, 18.0, 13.0, [cap isEqual:@"mic"] && micMuted, contentColor);
                ix += 18.0;
            }
            if ([privText length]) {
                shellText(privText, NSMakeRect(ix + 2.0, 0, MAX(12.0, end + pillW - ix - 8.0), 36), privFont);
            }
            [NSGraphicsContext restoreGraphicsState];
            end -= 4.0;
        }
    }
    if (!hasPrivacy && privRevealReady) {
        privRevealReady = NO;
        privReveal.value = 0.0;
        privReveal.end = 0.0;
    }
    BOOL hasActivity = NO;
    NSDictionary *act = [state objectForKey:@"activity"];
    if (act && number(act, @"visible")) {
        NSString *actKind = [act objectForKey:@"kind"] ?: @"job";
        NSString *prefix = compact ? ([act objectForKey:@"compactText"] ?: @"")
                                   : ([act objectForKey:@"text"] ?: @"");
        NSString *suffix = compact ? @"" : ([act objectForKey:@"suffix"] ?: @"");
        NSDictionary *actFont = shellFont(12, YES, [ink colorWithAlphaComponent:0.98]);
        CGFloat suffixW = [suffix length] ? ceil([suffix sizeWithAttributes:actFont].width) : 0.0;
        CGFloat prefixW = [prefix length] ? ceil([prefix sizeWithAttributes:actFont].width) : 0.0;
        CGFloat maxPillW = compact ? 116.0 : 216.0;
        CGFloat pillW = MAX(compact ? 44.0 : 64.0, MIN(maxPillW, 8.0 + 18.0 + 6.0 + prefixW + suffixW + 10.0));
        if (end - pillW - 6.0 >= 60.0) {
            hasActivity = YES;
            end -= pillW + 4.0;
            NSRect hitRect = NSMakeRect(end, 0, pillW, 36);
            NSRect pillRect = NSMakeRect(end + 0.5, 6.0, pillW - 1.0, 24.0);
            NSString *accLabel = [act objectForKey:@"accessibleLabel"] ?: @"Live activity";
            NSDictionary *actItem = [NSDictionary dictionaryWithObjectsAndKeys:
                @"activity", @"key",
                accLabel, @"hint", nil];
            [self addHit:actItem rect:hitRect depth:0];
            [activityButton setFrame:hitRect];
            [activityButton setLabel:accLabel];

            NSTimeInterval now = LMMotionNow();
            BOOL instant = !activityRevealReady || LMReducedMotion() || number(act, @"reducedMotion");
            if (!activityRevealReady || activityReveal.destination != 1.0 || instant) {
                LMSpringTargetSpatial(&activityReveal, 1.0, now,
                    LMSpringSpatialFast, 0.005, instant);
                if (!instant && !activityRevealReady) {
                    activityReveal.value = 0.88;
                    activityReveal.velocity = 0.0;
                }
                activityRevealReady = YES;
            }
            if (LMSpringAdvance(&activityReveal, now)) LMRequestFrame(self, &animRequested);

            BOOL actOpen = number(state, @"activityOpen");
            BOOL actHover = [self highlight:actItem depth:0];
            NSColor *accentColor = [self color:@"accent"];
            BOOL darkPanel = NO;
            NSArray *pVals = [[state objectForKey:@"colors"] objectForKey:@"panel"];
            if ([pVals count] >= 3) {
                double lum = ([[pVals objectAtIndex:0] doubleValue]
                            + [[pVals objectAtIndex:1] doubleValue]
                            + [[pVals objectAtIndex:2] doubleValue]) / 3.0;
                darkPanel = lum < 128.0;
            }
            double baseAlpha = darkPanel ? 0.28 : 0.18;
            double fillAlpha = actOpen ? (baseAlpha + 0.14) : (actHover ? (baseAlpha + 0.08) : baseAlpha);

            [NSGraphicsContext saveGraphicsState];
            double sv = instant ? 1.0 : MAX(0.88, MIN(1.05, activityReveal.value));
            if (fabs(sv - 1.0) > 1e-3) {
                NSAffineTransform *xf = [NSAffineTransform transform];
                [xf translateXBy:NSMidX(pillRect) yBy:NSMidY(pillRect)];
                [xf scaleBy:(CGFloat)sv];
                [xf translateXBy:-NSMidX(pillRect) yBy:-NSMidY(pillRect)];
                [xf concat];
            }
            NSBezierPath *pillPath = [NSBezierPath bezierPathWithRoundedRect:pillRect
                                                                     xRadius:12.0 yRadius:12.0];
            [[accentColor colorWithAlphaComponent:MIN(0.55, fillAlpha)] setFill];
            [pillPath fill];
            [[accentColor colorWithAlphaComponent:actOpen ? 0.78 : (darkPanel ? 0.58 : 0.52)] setStroke];
            [pillPath setLineWidth:actOpen ? 1.2 : 1.0];
            [pillPath stroke];

            CGFloat cx = end + 14.5, cy = 18.0;
            id progObj = [act objectForKey:@"progress"];
            if ([actKind isEqualToString:@"progress"] && [progObj isKindOfClass:[NSNumber class]]) {
                drawActivityProgressRing(cx, cy, 5.5, [progObj doubleValue],
                    [ink colorWithAlphaComponent:0.24], accentColor, [ink colorWithAlphaComponent:0.92]);
            } else if ([actKind isEqualToString:@"playback"]) {
                drawActivityPlayIcon(cx, cy, 9.5, [ink colorWithAlphaComponent:0.95]);
            } else {
                drawActivityGearIcon(cx, cy, 10.5, [ink colorWithAlphaComponent:0.95]);
            }

            CGFloat tx = end + 25.0;
            CGFloat avail = MAX(8.0, end + pillW - tx - 9.0);
            CGFloat prefixAvail = MAX(8.0, avail - suffixW);
            shellText(prefix, NSMakeRect(tx, 0, prefixAvail, 36), actFont);
            if ([suffix length]) {
                CGFloat shownPW = ceil([LMFit(prefix, prefixAvail, actFont) sizeWithAttributes:actFont].width);
                shellText(suffix, NSMakeRect(tx + MIN(prefixAvail, shownPW), 0, suffixW + 2.0, 36), actFont);
            }
            [NSGraphicsContext restoreGraphicsState];
            end -= 4.0;
        }
    }
    if (!hasActivity && activityRevealReady) {
        activityRevealReady = NO;
        activityReveal.value = 0.0;
        activityReveal.end = 0.0;
    }
    BOOL hasWorkspaces = NO;
    NSDictionary *ws = [state objectForKey:@"workspaces"];
    if (ws && number(ws, @"visible") && number(ws, @"count") > 1) {
        int wsCount = number(ws, @"count");
        int wsActive = MAX(0, MIN(wsCount - 1, number(ws, @"active")));
        NSString *wsText = compact
            ? [NSString stringWithFormat:@"%d/%d", wsActive + 1, wsCount]
            : ([ws objectForKey:@"name"] ?: [NSString stringWithFormat:@"Workspace %d", wsActive + 1]);
        NSDictionary *wsFont = shellFont(12, YES, ink);
        CGFloat textAvail = MIN(96.0, ceil([wsText sizeWithAttributes:wsFont].width));
        CGFloat dotsW = wsCount * 9.0 + 5.0;
        CGFloat pillW = MAX(60.0, MIN(192.0, 9.0 + dotsW + 8.0 + textAvail + 10.0));
        if (end - pillW - 6.0 >= 60.0) {
            hasWorkspaces = YES;
            end -= pillW + 4.0;
            NSRect hitRect = NSMakeRect(end, 0, pillW, 36);
            NSRect pillRect = NSMakeRect(end + 0.5, 5.5, pillW - 1.0, 25.0);
            NSString *shortcut = [[ws objectForKey:@"shortcuts"] firstObject];
            NSString *hint = shortcut ? [NSString stringWithFormat:@"Workspaces (%@)", shortcut] : @"Workspaces";
            NSDictionary *wsItem = [NSDictionary dictionaryWithObjectsAndKeys:
                @"workspaces", @"key", hint, @"hint", nil];
            [self addHit:wsItem rect:hitRect depth:0];
            [workspaceButton setFrame:hitRect];
            NSString *spoken = [ws objectForKey:@"accessibleLabel"] ?: @"Workspaces";
            [workspaceButton setLabel:shortcut ? [NSString stringWithFormat:@"%@, %@", spoken, shortcut] : spoken];

            NSTimeInterval now = LMMotionNow();
            BOOL instant = !wsSlideReady || LMReducedMotion() || number(ws, @"reducedMotion");
            if (!wsSlideReady || wsSlide.destination != (double)wsActive || instant) {
                LMSpringTargetSpatial(&wsSlide, (double)wsActive, now,
                    LMSpringSpatialDefault, 0.005, instant);
                wsSlideReady = YES;
            }
            if (LMSpringAdvance(&wsSlide, now)) LMRequestFrame(self, &animRequested);

            BOOL wsOpen = number(state, @"workspacesOpen");
            BOOL wsHover = [self highlight:wsItem depth:0];
            NSBezierPath *pillPath = [NSBezierPath bezierPathWithRoundedRect:pillRect
                                                                     xRadius:LMRadiusControl
                                                                     yRadius:LMRadiusControl];
            [[ink colorWithAlphaComponent:wsOpen ? 0.24 : (wsHover ? 0.19 : 0.11)] setFill];
            [pillPath fill];
            [[ink colorWithAlphaComponent:wsOpen ? 0.30 : 0.18] setStroke];
            [pillPath setLineWidth:1.0];
            [pillPath stroke];

            double pos = (LMReducedMotion() || number(ws, @"reducedMotion"))
                ? (double)wsActive : MAX(0.0, MIN((double)(wsCount - 1), wsSlide.value));
            CGFloat dotX = end + 9.0;
            CGFloat dotY = 15.5;
            for (int wi = 0; wi < wsCount; ++wi) {
                double proximity = MAX(0.0, 1.0 - fabs(pos - (double)wi));
                CGFloat dw = (CGFloat)(5.0 + 9.0 * proximity);
                [[ink colorWithAlphaComponent:0.42 + 0.58 * proximity] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(dotX, dotY, dw, 5.0)
                                                 xRadius:2.5 yRadius:2.5] fill];
                dotX += dw + 4.0;
            }
            CGFloat labelX = dotX + 4.0;
            shellText(wsText, NSMakeRect(labelX, 0, MAX(12.0, end + pillW - labelX - 8.0), 36), wsFont);
            end -= 4.0;
        }
    }
    BOOL visibilityChanged = ([demoMode isHidden] == hasDemo) || ([showPrivate isHidden] == hasShowPrivate) ||
        ([camera isHidden] == hasCamera) ||
        ([captureMic isHidden] == hasCaptureMic) ||
        ([captureCam isHidden] == hasCaptureCam) ||
        ([capturePause isHidden] == hasCapturePause) ||
        ([clipboardButton isHidden] == hasClipboard) ||
        ([castButton isHidden] == hasCast) ||
        ([bluetooth isHidden] == hasBluetooth) ||
        ([sound isHidden] == hasSound) || ([bell isHidden] == hasBell) ||
        ([network isHidden] == hasNetwork) || ([battery isHidden] == hasBattery) ||
        ([quickButton isHidden] == hasQuick) ||
        ([workspaceButton isHidden] == hasWorkspaces) ||
        ([privacyButton isHidden] == hasPrivacy) ||
        ([activityButton isHidden] == hasActivity);
    [sound setHidden:!hasSound];
    [bell setHidden:!hasBell];
    [demoMode setHidden:!hasDemo];
    [showPrivate setHidden:!hasShowPrivate];
    [camera setHidden:!hasCamera];
    [captureMic setHidden:!hasCaptureMic];
    [captureCam setHidden:!hasCaptureCam];
    [capturePause setHidden:!hasCapturePause];
    [clipboardButton setHidden:!hasClipboard];
    [castButton setHidden:!hasCast];
    [bluetooth setHidden:!hasBluetooth];
    [network setHidden:!hasNetwork]; [battery setHidden:!hasBattery];
    [quickButton setHidden:!hasQuick];
    if (!hasQuick) [quickButton setFrame:NSZeroRect];
    [workspaceButton setHidden:!hasWorkspaces];
    if (!hasWorkspaces) [workspaceButton setFrame:NSZeroRect];
    [privacyButton setHidden:!hasPrivacy];
    if (!hasPrivacy) [privacyButton setFrame:NSZeroRect];
    [activityButton setHidden:!hasActivity];
    if (!hasActivity) [activityButton setFrame:NSZeroRect];
    [oskButton setHidden:!hasOsk];
    if (!hasOsk) [oskButton setFrame:NSZeroRect];
    if (visibilityChanged)
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LMAccessibilityCollectionChangedNotification object:self];
    CGFloat x = compact ? 5 : 14;
    NSArray *items = [state objectForKey:@"items"];
    for (int i=0; i<[items count]; ++i) {
        NSDictionary *item = [items objectAtIndex:i];
        BOOL logo = [[item objectForKey:@"id"] isEqual:@"system"];
        NSString *title = [item objectForKey:@"title"];
        NSDictionary *font = shellFont(logo ? 15 : 13, number(item,@"bold"), ink);
        CGFloat pad = compact ? 5 : 10;
        if (logo && end < 400) title = @"";
        CGFloat inset = logo ? ([title length] ? 18 : 16) : 0;
        CGFloat w = MIN(185, ceil([title sizeWithAttributes:font].width))+2*pad+inset;
        BOOL overflow = !logo && x+w+(i+1<[items count] ? 30 : 0)>end;
        if (overflow) {
            item = panelOverflow(items,i);
            if (!item) break;
            title = [item objectForKey:@"title"];
            w = 30;
            pad = 8;
        }
        NSRect rect = NSMakeRect(x,0,w,36);
        [self addHit:item rect:rect depth:0];
        if ([self highlight:item depth:0])
            shellRound(NSInsetRect(rect,0,2),hover);
        if (logo) [star setFrame:rect];
        if (logo) panelStar(x+pad+8, ink, LMReducedMotion() ? (owner && owner->systemOpen ? 1.0 : 0.0) : starSpring.value);
        shellText(title, NSMakeRect(x+pad+inset,0,w-2*pad-inset,36),font);
        if (overflow) break;
        x += w + (logo ? 4 : 0);
    }
    NSString *output = [(LayerWindow *)[self window] output];
    int gap = MAX(0, floor(end-x));
    if (gap != lastGap && output) {
        lastGap = gap;
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"panelGap", @"kind",
            output, @"output", [NSNumber numberWithInt:gap], @"width", nil]);
    }
    int cue = number(state, @"cueWidth");
    if (cue && gap >= cue+2*LMSizeHeaderInset && [output isEqual:[state objectForKey:@"cueOutput"]]) {
        NSRect cueRect = NSMakeRect(end-cue-LMSizeHeaderInset, 0, cue, LMSizePanel);
        [status setFrame:cueRect];
        [status setText:[state objectForKey:@"cueText"]];
        [shellImage([state objectForKey:@"cue"]) drawInRect:NSMakeRect(end-cue-LMSizeHeaderInset, (36-LMSizeControl)/2, cue, LMSizeControl)
            fromRect:NSZeroRect operation:NSCompositeSourceOver
            fraction:[[state objectForKey:@"cueAlpha"] doubleValue] respectFlipped:YES hints:nil];
        NSDictionary *cueItem = [NSDictionary dictionaryWithObjectsAndKeys:
            @"notificationCue", @"key",
            [state objectForKey:@"cueText"] ?: @"Notifications", @"title", nil];
        [self addHit:cueItem rect:cueRect depth:0];
    } else {
        [status setText:nil];
    }
    return 0;
}
- (void)drawRect:(NSRect)rect {
    NSRectFillUsingOperation(rect, NSCompositeClear);
    [hits removeAllObjects];
    [menuColumns removeAllObjects];
    if (!state) return;
    CGFloat x = [self drawBar], y = 36;
    NSSize size = [self bounds].size;
    if (![path count] || size.height < 80) return;
    NSDictionary *font = shellFont(14, NO, [self color:@"menu_fg"]);
    NSDictionary *small = shellFont(12, NO, [self color:@"menu_accel"]);
    // Size the open columns together so a child under More can fit beside
    // its parent even if the heading is in the middle of a narrow panel.
    NSUInteger depth = [path count];
    NSSize columns[depth];
    for (int d=1; d<=depth; ++d) {
        NSArray *rows = [[path objectAtIndex:d-1] objectForKey:@"children"];
        CGFloat w = 196, h = 12;
        for (NSDictionary *row in rows) {
            h += number(row,@"separator") ? 11 : 30;
            NSString *title = [row objectForKey:@"title"] ?: @"";
            NSString *shortcut = [row objectForKey:@"shortcut"] ?: @"";
            CGFloat width = [title sizeWithAttributes:font].width
                + [shortcut sizeWithAttributes:small].width + 74;
            w = MAX(w,ceil(width));
        }
        columns[d-1] = NSMakeSize(MIN(MIN(480, size.width-4), w), h);
    }
    for (int d=1; d<=depth; ++d) {
        NSArray *rows = [[path objectAtIndex:d-1] objectForKey:@"children"];
        CGFloat w = columns[d-1].width, h = columns[d-1].height;
        BOOL left = LMViewIsRTL(self);
        if (d < depth) {
            CGFloat available = size.width - 4;
            CGFloat child = columns[d].width;
            if (w + child > available) {
                w = MAX(available - child, MIN(w, floor(available/2)));
                columns[d].width = child = available - w;
            }
            if (left ? x < child+2 : x+w+child > size.width-2) {
                if ((left ? size.width-x-w : x) >= child+2) left = !left;
                else x = left ? child+2 : size.width-2-w-child;
            }
        }
        x = MAX(2,MIN(x,size.width-w-2));
        y = MAX(36,MIN(y,size.height-h-3));
        CGFloat height = MIN(h,size.height-y-3);
        NSRect box = NSMakeRect(x,y,w,height);
        [menuColumns addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSValue valueWithRect:box], @"rect", [NSNumber numberWithDouble:h-height], @"limit", nil]];
        NSBezierPath *menuPlate = [NSBezierPath bezierPathWithRoundedRect:box xRadius:9 yRadius:9];
        [NSGraphicsContext saveGraphicsState];
        NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
        [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:0.20]];
        [shadow setShadowOffset:NSMakeSize(0, -3)];
        [shadow setShadowBlurRadius:10];
        [shadow set];
        [[self color:@"menu_bg"] setFill];
        [menuPlate fill];
        [NSGraphicsContext restoreGraphicsState];
        [[self color:@"menu_border"] setStroke];
        [menuPlate setLineWidth:1.0];
        [menuPlate stroke];
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(NSInsetRect(box,4,4));
        CGFloat offset = [[offsets objectAtIndex:d-1] doubleValue];
        if (keyboardSelection) {
            NSString *visible = d == depth ? selection : panelKey([path objectAtIndex:d]);
            CGFloat top = 6;
            for (NSDictionary *row in rows) {
                if ([[row objectForKey:@"id"] isEqual:visible]) {
                    if (top < offset + 6) offset = top - 6;
                    if (top + 36 > offset + height) offset = top + 36 - height;
                    break;
                }
                top += number(row,@"separator") ? 11 : 30;
            }
        }
        offset = MAX(0,MIN(offset, h-height));
        [offsets replaceObjectAtIndex:d-1 withObject:[NSNumber numberWithDouble:offset]];
        CGFloat top = y+6-offset, nextY = y;
        for (NSDictionary *row in rows) {
            if (number(row,@"separator")) {
                [[self color:@"menu_border"] setFill];
                NSRectFill(NSMakeRect(x+10,top+5,w-20,1));
                top += 11;
                continue;
            }
            NSRect r = NSMakeRect(x+5,top,w-10,30);
            top += 30;
            [self addHit:row rect:NSIntersectionRect(r,box) depth:d];
            if (!NSIntersectsRect(r,box)) continue;
            BOOL active = [self highlight:row depth:d] && !number(row,@"disabled");
            if (active) {
                shellRound(r,[self color:@"accent"]);
                nextY = NSMinY(r)-6;
            }
            NSColor *ink = [self color:active ? @"accent_fg" :
                (number(row,@"disabled") && !number(row,@"status") ? @"fg_disabled" : @"menu_fg")];
            NSString *accel = [row objectForKey:@"shortcut"];
            CGFloat aw = [accel length] ? MIN(w*.45,ceil([accel sizeWithAttributes:small].width)+2) : 0;
            shellText([row objectForKey:@"title"],NSMakeRect(x+29,r.origin.y,w-58-aw,30),shellFont(14,NO,ink));
            shellText(accel,NSMakeRect(x+w-aw-16,r.origin.y,aw,30),active ? shellFont(12,NO,ink) : small);
            if ([row objectForKey:@"children"])
                shellText(left ? @"‹" : @"›", NSMakeRect(x+w-23,r.origin.y-1,16,30),shellFont(19, YES, ink));
            int checked = number(row,@"checked");
            if (checked) {
                // Drawn, because the typeface has no check mark or dot.
                NSRect mark = NSMakeRect(x+10,r.origin.y+9,12,12);
                if (checked < 0) shellText(@"−",NSMakeRect(x+10,r.origin.y,18,30),shellFont(14,YES,ink));
                else if ([[row objectForKey:@"toggle"] isEqual:@"radio"]) {
                    [ink setFill];
                    [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(mark,3,3)] fill];
                } else LMDrawIcon(LMIconCheck,mark,ink,NO);
            }
        }
        [NSGraphicsContext restoreGraphicsState];
        if (d < depth) x += left ? 1-columns[d].width : w-1;
        y = nextY;
    }
}
- (void)select:(NSString *)key {
    if ([key isEqual:selection] || (!key && !selection)) return;
    [self hideHint];
    [selection release];
    selection = [key copy];
    [self setNeedsDisplay:YES];
}
- (void)expand:(NSDictionary *)item depth:(int)depth {
    if (depth > [path count] || number(item,@"disabled")) return;
    if (depth < [path count] && [[path objectAtIndex:depth] isEqual:item]) return;
    [self trim:depth];
    if ([item objectForKey:@"children"]) {
        [path addObject:item];
        [offsets addObject:[NSNumber numberWithInt:0]];
        panelAction(item,@"opened");
    }
    [self setNeedsDisplay:YES];
}
- (void)hover:(NSDictionary *)hit {
    keyboardSelection = NO;
    NSDictionary *item = [hit objectForKey:@"item"];
    if (!popup && [item objectForKey:@"key"] && ![[item objectForKey:@"key"] isEqual:selection]) {
        [self select:[item objectForKey:@"key"]];
        [self performSelector:@selector(showHint) withObject:nil afterDelay:.45];
        return;
    }
    [self select:[item objectForKey:@"id"] ?: [item objectForKey:@"key"]];
    if ([path count] && (number(hit,@"depth") || [item objectForKey:@"children"]))
        [self expand:item depth:number(hit,@"depth")];
}
- (void)mouseMoved:(NSEvent *)event {
    // Mapping the overlay under a stationary pointer is not movement.
    if (popup && [event type] == NSMouseEntered) return;
    [self hover:[self hit:event]];
}
- (void)mouseExited:(NSEvent *)event { if (!keyboardSelection) [self select:nil]; }
- (void)pressHit:(NSDictionary *)hit button:(int)button pullHeight:(CGFloat)height {
    [self hideHint];
    keyboardSelection = NO;
    NSDictionary *item = [hit objectForKey:@"item"];
    NSString *output = [(LayerWindow *)[self window] output];
    if ([item objectForKey:@"key"]) {
        NSString *indKey = [item objectForKey:@"key"];
        if (!popup) {
            if (([indKey isEqual:@"notifications"] || [indKey isEqual:@"notificationCue"]) && button == 1) [self ringBell];
            else [self pulseIndicator:indKey];
        }
        NSRect r = [[hit objectForKey:@"rect"] rectValue];
        if (popup) [owner close];
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"panelIndicator", @"kind", output, @"output",
            [item objectForKey:@"key"], @"key", [NSNumber numberWithInt:button], @"button",
            [NSNumber numberWithInt:NSMidX(r)], @"x", [NSNumber numberWithInt:36], @"y",
            [NSNumber numberWithInt:height], @"pullHeight", nil]);
    } else if (number(item,@"disabled")) {
        return;
    } else if ([item objectForKey:@"children"]) {
        if (!popup) [owner open:item on:output];
        else if (number(hit,@"depth") || ![path count] ||
                 ![panelKey([path firstObject]) isEqual:panelKey(item)])
            [self expand:item depth:number(hit,@"depth")];
        else [owner close];
    } else {
        panelAction(item,@"clicked");
        if (popup) [owner close];
    }
}
- (void)pressHit:(NSDictionary *)hit button:(int)button {
    [self pressHit:hit button:button pullHeight:0];
}
- (void)activateButton:(PanelButton *)button {
    NSRect frame = [button frame];
    [self pressHit:[self hitAt:NSMakePoint(NSMidX(frame), NSMidY(frame))] button:1];
}
- (void)hidePull {
    [pullRequest release];
    pullRequest = nil;
    [pull close];
    [pull release];
    pull = nil;
}
- (void)cancelPull {
    contacts = 0;
    pullButton = nil;
    [self hidePull];
}
- (void)beginPull:(PanelButton *)button at:(NSPoint)point {
    [self hideHint];
    if (++contacts > 1) {
        pullButton = nil;
        [self hidePull];
        return;
    }
    pullButton = button;
    pullStart = point;
    pullMoved = NO;
}
- (void)trackPull:(NSPoint)point release:(BOOL)release {
    if (release && contacts) --contacts;
    if (!pullButton) return;
    CGFloat dx = point.x - pullStart.x, dy = point.y - pullStart.y;
    if (hypot(dx, dy) >= LMNavigationSlop) pullMoved = YES;
    NSString *key = pullButton == bell ? @"notifications" :
                    pullButton == clockButton ? @"clock" : @"quickSettings";
    NSDictionary *hit = [self hitAt:pullStart];
    // A clock change or a newly arrived indicator can move the target.
    if (![[[hit objectForKey:@"item"] objectForKey:@"key"] isEqual:key] ||
        (pullMoved && (dy < 0 || fabs(dx) * LMNavigationDominance > MAX(dy, LMNavigationSlop)))) {
        pullButton = nil;
        [self hidePull];
        return;
    }
    if (release) {
        BOOL activate = pullMoved ? dy >= LMSizeDragMin && ![self indicatorOpen:key]
                                  : NSPointInRect(point, [pullButton frame]);
        CGFloat height = pull ? MIN(dy, NSHeight([[pull contentView] bounds])) : 0;
        [self cancelPull];
        if (activate) [self pressHit:hit button:1 pullHeight:height];
        return;
    }
    if (!pullMoved || [self indicatorOpen:key]) return;
    if (dy < LMNavigationSlop) {
        [self hidePull];
        return;
    }
    pullDistance = dy;
    if (!pullRequest) {
        static NSUInteger serial;
        pullRequest = [[NSNumber alloc] initWithUnsignedInteger:++serial];
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"panelPull", @"kind", key, @"key",
            pullRequest, @"request", [(LayerWindow *)[self window] output], @"output",
            [NSNumber numberWithInt:NSMidX([pullButton frame])], @"x", nil]);
    }
    [(PanelPull *)[pull contentView] track:dy];
}
- (void)receivePull:(NSDictionary *)message {
    if (!pullButton || pull || ![pullRequest isEqual:[message objectForKey:@"request"]]) return;
    PanelPull *view = [[PanelPull alloc] initWithSnapshot:message];
    [view track:pullDistance];
    pull = [[LayerWindow alloc] initOn:[message objectForKey:@"output"] view:view
        role:@"lumenstep-panel-pull" layer:Overlay anchors:TopEdge|LeftEdge zone:-1 bottom:0];
    NSPoint anchor = [view anchor];
    [pull setTop:anchor.y left:anchor.x keyboardOnDemand:NO];
    [view release];
}
- (void)mouseDown:(NSEvent *)event { [self pressHit:[self hit:event] button:1]; }
- (void)rightMouseDown:(NSEvent *)event { [self pressHit:[self hit:event] button:3]; }
- (void)otherMouseDown:(NSEvent *)event { [self pressHit:[self hit:event] button:2]; }
// During a held click Wayland keeps sending events to the original bar,
// even outside its bounds. Both views share the same top-left origin.
- (void)mouseDragged:(NSEvent *)event {
    PanelView *menu = [owner menuView];
    [menu hover:[menu hitAt:[self convertPoint:[event locationInWindow] fromView:nil]]];
}
- (void)mouseUp:(NSEvent *)event {
    PanelView *menu = [owner menuView];
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!popup && point.y > 36) [menu pressHit:[menu hitAt:point] button:1];
}
- (NSUInteger)menuColumnAtPoint:(NSPoint)point {
    [self displayIfNeeded];
    for (NSUInteger d = MIN([path count], [menuColumns count]); d > 0; --d)
        if (NSPointInRect(point, [[[menuColumns objectAtIndex:d-1] objectForKey:@"rect"] rectValue])) return d;
    return 0;
}
- (NSUInteger)lumenTouchScrollAxes {
    if (!popup) return 0;
    [self displayIfNeeded];
    for (NSDictionary *column in menuColumns)
        if ([[column objectForKey:@"limit"] doubleValue] > 0) return 1;
    return 0;
}
- (BOOL)lumenDefersTouchClick { return popup; }
- (BOOL)lumenCanScrollMomentumAtPoint:(NSPoint)point {
    NSUInteger d = [self menuColumnAtPoint:[self convertPoint:point fromView:nil]];
    return d && [[[menuColumns objectAtIndex:d-1] objectForKey:@"limit"] doubleValue] > 0;
}
- (void)scrollWheel:(NSEvent *)event {
    keyboardSelection = NO;
    if (!popup) {
        if ([[[self hit:event] objectForKey:@"item"] objectForKey:@"key"])
            [self pressHit:[self hit:event] button:[event deltaY]>0 ? 4 : 5];
        return;
    }
    NSUInteger d = [self menuColumnAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
    if (!d) return;
    CGFloat limit = [[[menuColumns objectAtIndex:d-1] objectForKey:@"limit"] doubleValue];
    if (limit <= 0) return;
    LMTrackFingerScroll(self,event);
    CGFloat delta = LMScrollIsPrecise(event) ? [event lumenSurfaceDeltaY] :
                    ([event deltaY] > 0 ? 60 : [event deltaY] < 0 ? -60 : 0);
    if (!delta) return;
    [self trim:d];
    [self select:nil];
    CGFloat value = [[offsets objectAtIndex:d-1] doubleValue]-delta;
    [offsets replaceObjectAtIndex:d-1 withObject:[NSNumber numberWithDouble:MAX(0,MIN(limit,value))]];
    [self setNeedsDisplay:YES];
}
- (void)dealloc {
    [self hidePull];
    [self hideHint];
    [selection release];
    [pulsedKey release];
    [lastCueText release];
    [state release];
    [path release];
    [hits release];
    [icons release];
    [offsets release];
    [menuColumns release];
    [super dealloc];
}
@end

static NSString *panelTitle(NSDictionary *item) {
    NSString *key = panelKey(item);
    if ([key isEqual:@"system"]) return @"LumenStep system menu";
    if ([key isEqual:@"overflow"]) return @"More";
    if ([key isEqual:@"clock"]) return @"Date and time, open calendar";
    if ([key isEqual:@"quickSettings"]) return @"Quick Settings";
    return [item objectForKey:@"title"] ?: [item objectForKey:@"hint"];
}

static NSString *panelFindTitle(id items, NSInteger index) {
    NSDictionary *item = [items objectAtIndex:index];
    return number(item, @"disabled") ? nil : panelTitle(item);
}

static NSInteger panelIndex(NSArray *items, NSString *key) {
    if (key) for (NSUInteger i = 0; i < [items count]; i++)
        if ([key isEqual:panelKey([items objectAtIndex:i])]) return i;
    return -1;
}

@implementation PanelMenu
- (BOOL)acceptsFirstResponder { return YES; }
- (void)dealloc {
    LMTypeToFindReset(&find);
    [rows release];
    [heading release];
    [indicator release];
    [super dealloc];
}
- (PanelView *)bar {
    return [owner barForOutput:[(LayerWindow *)[self window] output]];
}
// Use the actual bar's geometry, including More and any transient indicators.
// The bar lays out status controls from the clock back toward the menus.
- (NSArray *)barItems:(BOOL)statusArea {
    PanelView *bar = [self bar];
    NSMutableArray *items = [NSMutableArray array];
    if (!bar) return items;
    [bar displayIfNeeded];
    for (NSDictionary *hit in bar->hits) {
        NSDictionary *item = [hit objectForKey:@"item"];
        if (statusArea) {
            if ([item objectForKey:@"key"] && ![[item objectForKey:@"key"] isEqual:@"notificationCue"])
                [items insertObject:item atIndex:0];
        } else if ([item objectForKey:@"id"]) [items addObject:item];
    }
    return items;
}
- (NSArray *)items {
    if (![path count]) return [self barItems:indicators];
    if (!rows) {
        NSMutableArray *items = [NSMutableArray array];
        for (NSDictionary *row in [[path lastObject] objectForKey:@"children"])
            if ([row objectForKey:@"id"]) [items addObject:row];
        rows = [items copy];
    }
    return rows;
}
- (void)trim:(int)depth {
    [rows release];
    rows = nil;
    [super trim:depth];
    if (!depth) [owner setSystemOpen:NO];
}
- (void)expand:(NSDictionary *)item depth:(int)depth {
    [super expand:item depth:depth];
    if (!depth) [owner setSystemOpen:[panelKey([path firstObject]) isEqual:@"system"]];
}
- (void)focusBar {
    fromBar = keyboardSelection = YES;
    NSArray *items = [self barItems:NO];
    for (NSDictionary *item in items) {
        if (!number(item, @"disabled") && ![panelKey(item) isEqual:@"system"]) {
            [self select:panelKey(item)];
            return;
        }
    }
    [self select:@"system"];
}
- (BOOL)reveal:(NSArray *)keys {
    if (![keys count]) return NO;
    // Only the bar knows which headings fit on this output. Resolve every
    // level before opening anything, including the synthetic More menu.
    NSArray *items = [self barItems:NO];
    NSMutableArray *parents = [NSMutableArray array];
    if (panelIndex(items, [keys firstObject]) < 0) {
        NSInteger more = panelIndex(items, @"overflow");
        if (more < 0) return NO;
        [parents addObject:[items objectAtIndex:more]];
        items = [[parents lastObject] objectForKey:@"children"];
    }
    for (NSString *key in keys) {
        NSInteger i = panelIndex(items, key);
        if (i < 0) return NO;
        NSDictionary *item = [items objectAtIndex:i];
        if (number(item, @"disabled")) return NO;
        [parents addObject:item];
        items = [item objectForKey:@"children"];
    }
    if (items) return NO;
    [parents removeLastObject];
    for (NSDictionary *parent in parents) [self expand:parent depth:[path count]];
    [self select:[keys lastObject]];
    return YES;
}
- (CGFloat)drawBar {
    PanelView *bar = [self bar];
    if (!bar) return 0;
    [bar displayIfNeeded];
    [hits addObjectsFromArray:bar->hits];
    NSDictionary *root = [path firstObject];
    NSString *key = root ? ([root objectForKey:@"tray"] ?: panelKey(root)) : selection;
    for (NSDictionary *hit in hits) {
        if (![key isEqual:panelKey([hit objectForKey:@"item"])]) continue;
        NSRect rect = [[hit objectForKey:@"rect"] rectValue];
        NSColor *ink = [self color:@"panel_fg"];
        shellRound(NSInsetRect(rect, 0, LMStrokeFocusGap), [ink colorWithAlphaComponent:.19]);
        if (!root && keyboardSelection) {
            NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:
                NSInsetRect(rect, LMStrokeFocus, LMStrokeFocusGap + LMStrokeFocus/2)
                xRadius:LMRadiusControl yRadius:LMRadiusControl];
            [ink setStroke];
            [ring setLineWidth:LMStrokeFocus];
            [ring stroke];
        }
        return NSMinX(rect);
    }
    return 0;
}
- (void)drawRect:(NSRect)rect {
    [super drawRect:rect];
    LMAccessibilityCollectionDidChange(self);
}
- (void)hover:(NSDictionary *)hit {
    if (![hit objectForKey:@"item"] && keyboardSelection && ![path count]) return;
    LMTypeToFindReset(&find);
    if (![path count]) indicators = [[hit objectForKey:@"item"] objectForKey:@"key"] != nil;
    [super hover:hit];
}
- (void)update:(NSDictionary *)model {
    NSUInteger depth = [path count];
    [rows release];
    rows = nil;
    [super update:model];
    if (depth && ![path count]) { [owner close]; return; }
    if (!depth && keyboardSelection && selection && panelIndex([self items], selection) < 0) {
        // Never transfer an imminent Return to a neighbor of a vanished control.
        [owner close];
        return;
    }
    if ([path count] && selection) {
        NSArray *items = [self items];
        NSInteger i = panelIndex(items, selection);
        if (i < 0 || number([items objectAtIndex:i], @"disabled")) [self select:nil];
    }
}
- (void)moveIn:(NSArray *)items from:(NSInteger)i step:(int)step {
    NSInteger count = [items count];
    for (NSInteger n = 0; n < count; n++) {
        i = (i + step + count) % count;
        NSDictionary *item = [items objectAtIndex:i];
        if (!number(item, @"disabled")) { [self select:panelKey(item)]; return; }
    }
    [self select:nil];
}
- (void)switchRegion:(BOOL)back {
    NSString *key = [path count] ? panelKey([path firstObject]) : selection;
    NSString **place = indicators ? &indicator : &heading;
    [*place release];
    *place = [key copy];
    [self trim:0];
    indicators = !indicators;
    fromBar = YES;
    NSArray *items = [self items];
    NSString *saved = indicators ? indicator : heading;
    NSInteger i = panelIndex(items, saved);
    if (i >= 0 && !number([items objectAtIndex:i], @"disabled")) [self select:saved];
    else [self moveIn:items from:back ? 0 : -1 step:back ? -1 : 1];
    [self setNeedsDisplay:YES];
}
- (void)moveBar:(int)step {
    NSDictionary *root = [path firstObject];
    if ([root objectForKey:@"tray"]) return;
    NSArray *items = [self barItems:NO];
    NSInteger count = [items count], i = panelIndex(items, panelKey(root));
    if (i < 0) return;
    for (NSInteger n = 1; n < count; n++) {
        i = (i + count + step) % count;
        NSDictionary *item = [items objectAtIndex:i];
        if (number(item, @"disabled") || ![item objectForKey:@"children"]) continue;
        [self expand:item depth:0];
        [self moveIn:[self items] from:-1 step:1];
        return;
    }
}
- (void)choose:(NSDictionary *)item last:(BOOL)last {
    if (!item || number(item, @"disabled")) return;
    if ([item objectForKey:@"key"]) {
        PanelView *bar = [self bar];
        if (bar) for (NSDictionary *hit in bar->hits) {
            if ([panelKey(item) isEqual:panelKey([hit objectForKey:@"item"])]) {
                [self pressHit:hit button:number(item, @"trayMenu") ? 3 : 1];
                return;
            }
        }
    } else if ([item objectForKey:@"children"]) {
        [self expand:item depth:[path count]];
        [self moveIn:[self items] from:last ? 0 : -1 step:last ? -1 : 1];
    } else {
        panelAction(item, @"clicked");
        [owner close];
    }
}
- (void)keyDown:(NSEvent *)event {
    NSString *text = [event charactersIgnoringModifiers];
    if (![text length]) return;
    unichar key = [text characterAtIndex:0];
    keyboardSelection = YES;
    NSUInteger depth = [path count];
    NSArray *items = [self items];
    NSInteger i = panelIndex(items, selection);
    NSDictionary *item = i < 0 ? nil : [items objectAtIndex:i];
    // Keep the existing Super+F10, L, Return session shortcut.
    if (!fromBar && (key == 'l' || key == 'L') && depth == 1 &&
        [panelKey([path firstObject]) isEqual:@"system"] && !find.typed) {
        for (NSDictionary *row in items) {
            NSString *title = [[row objectForKey:@"title"] lowercaseString];
            if (!number(row, @"disabled") && ([title hasPrefix:@"log out"] ||
                                             [title hasPrefix:@"end nested session"])) {
                [self select:panelKey(row)];
                return;
            }
        }
    }
    BOOL used;
    NSInteger match = LMTypeToFindKey(&find, event, i, [items count], panelFindTitle, items, &used);
    if (used) {
        if (match >= 0 && match != i) [self select:panelKey([items objectAtIndex:match])];
        return;
    }
    LMTypeToFindReset(&find);
    BOOL rtl = LMViewIsRTL(self);
    BOOL forward = key == (rtl ? NSLeftArrowFunctionKey : NSRightArrowFunctionKey);
    BOOL back = key == (rtl ? NSRightArrowFunctionKey : NSLeftArrowFunctionKey);
    if (key == 27 || (back && depth > 1)) {
        if (depth > 1 || (depth && fromBar)) {
            [self select:panelKey([path lastObject])];
            [self trim:depth-1];
            [self setNeedsDisplay:YES];
        } else [owner close];
    } else if (key == '\t' || key == NSBackTabCharacter) {
        if (![[path firstObject] objectForKey:@"tray"])
            [self switchRegion:key == NSBackTabCharacter || ([event modifierFlags] & NSShiftKeyMask)];
    } else if (key == NSHomeFunctionKey || key == NSEndFunctionKey) {
        BOOL first = key == NSHomeFunctionKey;
        [self moveIn:items from:first ? -1 : 0 step:first ? 1 : -1];
    } else if (forward || back) {
        if (!depth) [self moveIn:items from:i < 0 && back ? 0 : i step:back ? -1 : 1];
        else if (forward && [item objectForKey:@"children"]) [self choose:item last:NO];
        else [self moveBar:back ? -1 : 1];
    } else if (key == NSDownArrowFunctionKey || key == NSUpArrowFunctionKey) {
        BOOL up = key == NSUpArrowFunctionKey;
        if (!depth && [item objectForKey:@"children"]) [self choose:item last:up];
        else [self moveIn:items from:i < 0 && up ? 0 : i step:up ? -1 : 1];
    } else if ((key == 13 || key == 10 || key == ' ') && ![event isARepeat]) {
        [self choose:item last:NO];
    }
}

// The bridge asks about the currently navigable level, including disabled
// rows. Resolve all requests against live identities, just like Return.
- (NSString *)accessibilityLabel {
    return [path count] ? panelTitle([path lastObject]) ?: @"Menu" :
        indicators ? @"Status controls" : @"Menu bar";
}
- (NSArray *)lumenAccessibilityItemIDs {
    NSMutableArray *ids = [NSMutableArray array];
    for (NSDictionary *item in [self items]) [ids addObject:panelKey(item)];
    return ids;
}
- (NSDictionary *)itemAt:(NSUInteger)i {
    NSArray *items = [self items];
    return i < [items count] ? [items objectAtIndex:i] : nil;
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    NSDictionary *item = [self itemAt:i];
    NSString *name = panelTitle(item), *shortcut = [item objectForKey:@"shortcut"];
    return [shortcut length] ? [NSString stringWithFormat:@"%@, %@", name, shortcut] : name;
}
- (NSMenuItem *)lumenAccessibilityMenuItemAtIndex:(NSUInteger)i {
    NSDictionary *item = [self itemAt:i];
    if (!item) return nil;
    NSMenuItem *command = [[[NSMenuItem alloc] initWithTitle:panelTitle(item) ?: @""
        action:NULL keyEquivalent:@""] autorelease];
    if ([item objectForKey:@"children"]) [command setSubmenu:[[[NSMenu alloc] initWithTitle:@""] autorelease]];
    [command setEnabled:!number(item, @"disabled")];
    [command setState:number(item, @"checked")];
    return command;
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i {
    NSString *key = panelKey([self itemAt:i]);
    for (NSDictionary *hit in hits)
        if (number(hit, @"depth") == [path count] && [key isEqual:panelKey([hit objectForKey:@"item"])])
            return [[hit objectForKey:@"rect"] rectValue];
    return NSZeroRect;
}
- (NSUInteger)lumenAccessibilityFocusIndex {
    NSInteger i = panelIndex([self items], selection);
    return i < 0 ? NSNotFound : i;
}
- (NSIndexSet *)lumenAccessibilitySelection {
    NSUInteger i = [self lumenAccessibilityFocusIndex];
    return i == NSNotFound ? [NSIndexSet indexSet] : [NSIndexSet indexSetWithIndex:i];
}
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    return [indexes count] == 1 && [self lumenAccessibilityFocusAtIndex:[indexes firstIndex]];
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    NSDictionary *item = [self itemAt:i];
    if (!item || number(item, @"disabled")) return NO;
    keyboardSelection = YES;
    LMTypeToFindReset(&find);
    [self select:panelKey(item)];
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (![self lumenAccessibilityFocusAtIndex:i]) return NO;
    [self choose:[self itemAt:i] last:NO];
    return YES;
}
@end

@implementation NativePanel
- (PanelView *)barForOutput:(NSString *)name { return [[bars objectForKey:name] contentView]; }
- (PanelView *)menuView { return (PanelView *)[popup contentView]; }
- (id)init {
    self = [super init];
    bars = [NSMutableDictionary new];
    return self;
}
- (void)hideHints {
    for (LayerWindow *bar in [bars allValues]) [(PanelView *)[bar contentView] hideHint];
}
- (void)setSystemOpen:(BOOL)open {
    if (systemOpen == open) return;
    systemOpen = open;
    for (LayerWindow *b in [bars allValues]) [(PanelView *)[b contentView] syncPopupState];
}
- (void)close {
    [self hideHints];
    for (LayerWindow *bar in [bars allValues]) [(PanelView *)[bar contentView] cancelPull];
    if (!popup) return;
    [(PanelView *)[popup contentView] dismiss];
    [popup setKeyboardActive:NO];
    [popup close];
    [popup autorelease];
    popup = nil;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"panelPopup",@"kind",
        [NSNumber numberWithBool:NO], @"active", nil]);
}
- (void)open:(NSDictionary *)item on:(NSString *)name {
    [self close];
    LayerWindow *bar = [bars objectForKey:name];
    if (!bar || ![[GSCurrentServer() desktopOutputs] containsObject:name]) return;
    [self setSystemOpen:[[item objectForKey:@"id"] isEqual:@"system"]];
    [(PanelView *)[bar contentView] select:nil];
    PanelMenu *view = [[PanelMenu alloc] initFor:self menu:item];
    [view update:model];
    popup = [[LayerWindow alloc] initOn:name view:view role:@"lumenstep-menu"
        layer:Overlay anchors:AllEdges zone:-1 bottom:0];
    [view release];
    if (!popup) return;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"panelPopup",@"kind",
        [NSNumber numberWithBool:YES], @"active", name, @"output", nil]);
    if (!item) [(PanelMenu *)[popup contentView] focusBar];
    [popup setAcceptsMouseMovedEvents:YES];
    [popup setKeyboardActive:YES];
}
- (void)syncOutputs:(NSDictionary *)walls {
    for (NSString *name in [bars allKeys]) {
        if ([walls objectForKey:name]) continue;
        if ([[popup output] isEqual:name]) [self close];
        [[bars objectForKey:name] close];
        [bars removeObjectForKey:name];
    }
    for (NSString *name in walls) {
        if ([bars objectForKey:name]) continue;
        PanelView *view = [[PanelView alloc] initFor:self menu:nil];
        [view update:model];
        LayerWindow *window = [[LayerWindow alloc] initOn:name view:view role:@"lumenstep-panel"
            layer:Top anchors:13 zone:36 bottom:0];
        if (window) {
            [window setAcceptsMouseMovedEvents:YES];
            [bars setObject:window forKey:name];
            [window release];
        }
        [view release];
    }
}
- (void)receive:(NSDictionary *)message {
    if ([[message objectForKey:@"kind"] isEqual:@"panelPull"]) {
        [[self barForOutput:[message objectForKey:@"output"]] receivePull:message];
        return;
    }
    if ([[message objectForKey:@"kind"] isEqual:@"panelReveal"]) {
        if (popup || number(message, @"epoch") != number(model, @"epoch")) return;
        [self open:nil on:[message objectForKey:@"output"]];
        if (![(PanelMenu *)[popup contentView] reveal:[message objectForKey:@"path"]]) [self close];
        return;
    }
    if ([[message objectForKey:@"kind"] isEqual:@"panelMenu"]) {
        if (popup) [self close];
        else [self open:nil on:[message objectForKey:@"output"]];
        return;
    }
    if ([[message objectForKey:@"kind"] isEqual:@"panelFocus"]) {
        NSArray *items = [model objectForKey:@"items"];
        if ([items count]) [self open:[items objectAtIndex:0] on:[message objectForKey:@"output"]];
        return;
    }
    if ([[message objectForKey:@"kind"] isEqual:@"panelTray"]) {
        [self open:[NSDictionary dictionaryWithObject:[message objectForKey:@"key"] forKey:@"tray"]
                on:[message objectForKey:@"output"]];
        return;
    }
    if (number(message,@"epoch") != number(model,@"epoch")) [self close];
    [model release];
    model = [message retain];
    for (LayerWindow *bar in [bars allValues]) [(PanelView *)[bar contentView] update:model];
    [(PanelView *)[popup contentView] update:model];
}
- (void)dealloc {
    [bars release];
    [model release];
    [super dealloc];
}
@end

// Dynamic Virtual Desktops (Workspaces) Temporary-plane popover for the AppKit shell.
@interface WorkspaceControls : NSObject {
    LayerWindow *window;
    int serial;
}
- (void)receive:(NSDictionary *)message;
- (void)close:(NSString *)action;
- (void)syncOutputs:(NSDictionary *)walls;
@end

@interface WorkspaceCard : NSView {
    WorkspaceControls *owner;
    NSDictionary *state;
    NSRect card, addRect;
    NSRect rowRects[8], editRects[8], removeRects[8];
    int focusedRow, hoveredRow, renamingIndex;
    NSMutableString *draftName;
    LMSpring revealSpring;
    NSTimeInterval animRequested;
    BOOL revealReady;
}
- (id)initWithWorkspaceOwner:(WorkspaceControls *)controls;
- (void)update:(NSDictionary *)message;
@end

@implementation WorkspaceControls
- (void)close:(NSString *)action {
    if (!window) return;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"workspaceControls", @"kind",
        action, @"action",
        [NSNumber numberWithInt:serial], @"serial", nil]);
    [window setKeyboardActive:NO];
    [window close];
    [window autorelease];
    window = nil;
}
- (void)syncOutputs:(NSDictionary *)walls {
    if (window && ![walls objectForKey:[window output]]) [self close:@"dismiss"];
}
- (void)receive:(NSDictionary *)message {
    int next = number(message, @"serial");
    if (!number(message, @"present")) { [self close:@"dismiss"]; return; }
    if (window && serial == next) {
        [(WorkspaceCard *)[window contentView] update:message];
        return;
    }
    [self close:@"dismiss"];
    serial = next;
    NSString *output = [message objectForKey:@"output"];
    if (![[GSCurrentServer() desktopOutputs] containsObject:output]) return;
    WorkspaceCard *view = [[WorkspaceCard alloc] initWithWorkspaceOwner:self];
    [view update:message];
    window = [[LayerWindow alloc] initOn:output view:view role:@"lumenstep-menu"
        layer:Overlay anchors:AllEdges zone:-1 bottom:0];
    [window setKeyboardActive:YES];
    [window makeKeyWindow];
    [window setAcceptsMouseMovedEvents:YES];
    [window makeFirstResponder:view];
    [view release];
}
@end

@implementation WorkspaceCard
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (NSString *)accessibilityLabel { return @"Workspaces"; }

- (id)initWithWorkspaceOwner:(WorkspaceControls *)controls {
    self = [super initWithFrame:NSMakeRect(0, 0, 2, 2)];
    owner = controls;
    focusedRow = 0;
    hoveredRow = -1;
    renamingIndex = -1;
    draftName = [NSMutableString new];
    return self;
}

- (void)sendAction:(NSString *)action index:(int)idx name:(NSString *)name {
    NSMutableDictionary *msg = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"workspaceControls", @"kind",
        action, @"action",
        [NSNumber numberWithInt:number(state, @"serial")], @"serial",
        [NSNumber numberWithInt:idx], @"index", nil];
    if (name) [msg setObject:name forKey:@"name"];
    sendEvent(msg);
}

- (void)place {
    NSArray *items = [state objectForKey:@"workspaces"];
    int count = (int)MIN(8, [items count]);
    CGFloat w = MIN(300, MAX(240, NSWidth([self bounds]) - 24));
    CGFloat anchor = [state objectForKey:@"x"] ? number(state, @"x") : (NSWidth([self bounds]) - w / 2 - 12);
    CGFloat x = MAX(12, MIN(NSWidth([self bounds]) - w - 12, round(anchor - w / 2)));
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    CGFloat slide = reduced ? 0.0 : (CGFloat)((1.0 - revealSpring.value) * -8.0);
    CGFloat y = LMSizePanel + 6 + slide;
    CGFloat inner = w - 24;
    CGFloat top = y + 12 + 24;
    BOOL canRemove = count > 1;
    for (int i = 0; i < count; ++i) {
        rowRects[i] = NSMakeRect(x + 12, top, inner, 34);
        CGFloat right = NSMaxX(rowRects[i]) - 4;
        if (canRemove) {
            removeRects[i] = NSMakeRect(right - 26, top + 4, 26, 26);
            right -= 28;
        } else {
            removeRects[i] = NSZeroRect;
        }
        editRects[i] = NSMakeRect(right - 26, top + 4, 26, 26);
        top += 38;
    }
    top += 9;
    NSString *shortcut = [[state objectForKey:@"createShortcuts"] firstObject];
    CGFloat labelWidth = [@"+ New Workspace" sizeWithAttributes:shellFont(13, YES, LMColorInk())].width;
    CGFloat hintWidth = [shortcut sizeWithAttributes:shellFont(11, NO, LMColorInk())].width;
    CGFloat height = shortcut && labelWidth + hintWidth + 32 > inner ? 48 : 32;
    addRect = NSMakeRect(x + 12, top, inner, height);
    top += height + 12;
    card = NSMakeRect(x, y, w, top - y);
}

- (void)resizeSubviewsWithOldSize:(NSSize)size { [self place]; }

- (void)update:(NSDictionary *)message {
    int prevRename = renamingIndex;
    [state release];
    state = [message retain];
    NSArray *items = [state objectForKey:@"workspaces"];
    int count = (int)MIN(8, [items count]);
    if (prevRename >= count) renamingIndex = -1;
    int reqFocus = number(state, @"focusedRow");
    if (!revealReady) {
        focusedRow = MAX(0, MIN(count, reqFocus));
        BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
        LMSpringTargetSpatial(&revealSpring, 1.0, LMMotionNow(),
            LMSpringSpatialDefault, 0.004, reduced);
        if (!reduced) {
            revealSpring.value = 0.0;
            revealSpring.velocity = 0.0;
        }
        revealReady = YES;
    } else {
        focusedRow = MAX(0, MIN(count, focusedRow));
    }
    [self place];
    [self setNeedsDisplay:YES];
}

- (BOOL)consumeLayerEvent:(NSEvent *)event {
    NSEventType type = [event type];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    NSArray *items = [state objectForKey:@"workspaces"];
    int count = (int)MIN(8, [items count]);
    BOOL canCreate = number(state, @"canCreate");
    BOOL canRemove = count > 1;

    if (type == NSLeftMouseDown || type == NSRightMouseDown) {
        if (!NSPointInRect(pt, card)) {
            [owner close:@"dismiss"];
            return YES;
        }
        if (type == NSRightMouseDown) return YES;
        for (int i = 0; i < count; ++i) {
            if (canRemove && NSPointInRect(pt, removeRects[i])) {
                renamingIndex = -1;
                [self sendAction:@"remove" index:i name:nil];
                return YES;
            }
            if (NSPointInRect(pt, editRects[i])) {
                renamingIndex = i;
                focusedRow = i;
                [draftName setString:[[items objectAtIndex:i] objectForKey:@"name"] ?: @""];
                [self setNeedsDisplay:YES];
                return YES;
            }
            if (NSPointInRect(pt, rowRects[i])) {
                if (renamingIndex != i) {
                    renamingIndex = -1;
                    [self sendAction:@"switch" index:i name:nil];
                    [owner close:@"dismiss"];
                }
                return YES;
            }
        }
        if (canCreate && NSPointInRect(pt, addRect)) {
            renamingIndex = -1;
            [self sendAction:@"create" index:count name:nil];
            return YES;
        }
        return YES;
    }
    if (type == NSMouseMoved) {
        int nextHover = -1;
        for (int i = 0; i < count; ++i) {
            if (NSPointInRect(pt, rowRects[i])) { nextHover = i; break; }
        }
        if (nextHover == -1 && canCreate && NSPointInRect(pt, addRect)) nextHover = count;
        if (nextHover != hoveredRow) {
            hoveredRow = nextHover;
            [self setNeedsDisplay:YES];
        }
        return YES;
    }
    if (type == NSKeyDown) {
        NSString *chars = [event characters];
        NSString *raw = [event charactersIgnoringModifiers];
        if (![raw length]) return NO;
        unichar key = [raw characterAtIndex:0];
        if (renamingIndex >= 0) {
            if (key == 27) {
                renamingIndex = -1;
                [self setNeedsDisplay:YES];
                return YES;
            }
            if (key == 13 || key == 10 || key == NSEnterCharacter) {
                NSString *clean = [draftName stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
                int target = renamingIndex;
                renamingIndex = -1;
                if ([clean length]) [self sendAction:@"rename" index:target name:clean];
                [self setNeedsDisplay:YES];
                return YES;
            }
            if (key == 0x7f || key == NSBackspaceCharacter || key == NSDeleteCharacter) {
                if ([draftName length] > 0)
                    [draftName deleteCharactersInRange:[draftName rangeOfComposedCharacterSequenceAtIndex:[draftName length] - 1]];
                [self setNeedsDisplay:YES];
                return YES;
            }
            if ([chars length] > 0 && [draftName length] + [chars length] <= 32) {
                unichar ch = [chars characterAtIndex:0];
                if (ch >= 0x20 && ch != 0x7f) {
                    [draftName appendString:chars];
                    [self setNeedsDisplay:YES];
                }
            }
            return YES;
        }
        if (key == 27) {
            [owner close:@"dismiss"];
            return YES;
        }
        int maxRow = canCreate ? count : count - 1;
        if (key == NSDownArrowFunctionKey) {
            focusedRow = (focusedRow + 1) % (maxRow + 1);
            [self setNeedsDisplay:YES];
            return YES;
        }
        if (key == NSUpArrowFunctionKey) {
            focusedRow = (focusedRow + maxRow) % (maxRow + 1);
            [self setNeedsDisplay:YES];
            return YES;
        }
        if (key == 13 || key == 10 || key == NSEnterCharacter) {
            if (focusedRow == count && canCreate) {
                [self sendAction:@"create" index:count name:nil];
            } else if (focusedRow < count) {
                [self sendAction:@"switch" index:focusedRow name:nil];
                [owner close:@"dismiss"];
            }
            return YES;
        }
        if ((key == NSF2FunctionKey || key == 'r' || key == 'R') && focusedRow < count) {
            renamingIndex = focusedRow;
            [draftName setString:[[items objectAtIndex:focusedRow] objectForKey:@"name"] ?: @""];
            [self setNeedsDisplay:YES];
            return YES;
        }
        if ((key == NSDeleteFunctionKey || key == 0x7f) && canRemove && focusedRow < count) {
            [self sendAction:@"remove" index:focusedRow name:nil];
            return YES;
        }
        if (key >= '1' && key <= '8') {
            int target = key - '1';
            if (target < count) {
                [self sendAction:@"switch" index:target name:nil];
                [owner close:@"dismiss"];
                return YES;
            }
        }
    }
    return NO;
}

- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    if (!state) return;
    NSTimeInterval now = LMMotionNow();
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    if (reduced) {
        revealSpring.value = 1.0;
        revealSpring.end = 0.0;
    } else if (LMSpringAdvance(&revealSpring, now)) {
        LMRequestFrame(self, &animRequested);
    }
    [self place];
    double alpha = reduced ? 1.0 : lmClamp01(revealSpring.value);
    LMPalette pal = LMPaletteCurrent();

    [NSGraphicsContext saveGraphicsState];
    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:card
                                                         xRadius:LMRadiusOverlay
                                                         yRadius:LMRadiusOverlay];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
    [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:(pal.dark ? 0.42 : 0.18) * alpha]];
    [shadow setShadowOffset:NSMakeSize(0, -12)];
    [shadow setShadowBlurRadius:32];
    [shadow set];
    [[LMColorSurfaceBg() colorWithAlphaComponent:alpha] setFill];
    [body fill];
    [NSGraphicsContext restoreGraphicsState];
    [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setStroke];
    [body setLineWidth:LMStrokeRule];
    [body stroke];

    NSColor *ink = [LMRawColor(pal.ink) colorWithAlphaComponent:alpha];
    NSColor *muted = [LMRawColor(pal.muted) colorWithAlphaComponent:alpha];
    NSColor *accentSoft = [LMRawColor(pal.accentSoft) colorWithAlphaComponent:alpha];
    NSColor *accentBorder = [LMRawColor(pal.accentBorder) colorWithAlphaComponent:alpha];
    NSColor *accentFill = [LMRawColor(pal.accentFill) colorWithAlphaComponent:alpha];
    NSColor *accentText = [LMRawColor(pal.accentText) colorWithAlphaComponent:alpha];
    NSColor *hoverFill = [ink colorWithAlphaComponent:(pal.dark ? 0.09 : 0.06) * alpha];

    // Header
    CGFloat left = NSMinX(card) + 12;
    CGFloat inner = NSWidth(card) - 24;
    CGFloat hy = NSMinY(card) + 10;
    shellText(@"Workspaces", NSMakeRect(left, hy, inner - 60, 22), shellFont(13, YES, ink));
    NSString *meta = [NSString stringWithFormat:@"%d of %d",
        number(state, @"count"), number(state, @"max") ?: 8];
    CGFloat mw = ceil([meta sizeWithAttributes:shellFont(12, NO, muted)].width);
    shellText(meta, NSMakeRect(left + inner - mw, hy, mw + 2, 22), shellFont(12, NO, muted));

    // Rows
    NSArray *items = [state objectForKey:@"workspaces"];
    int count = (int)MIN(8, [items count]);
    BOOL canRemove = count > 1;
    for (int i = 0; i < count; ++i) {
        NSDictionary *ws = [items objectAtIndex:i];
        NSRect r = rowRects[i];
        BOOL active = number(ws, @"active");
        BOOL focused = (i == focusedRow);
        BOOL hovered = (i == hoveredRow);
        NSBezierPath *rp = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5)
                                                           xRadius:LMRadiusControl yRadius:LMRadiusControl];
        if (active) {
            [accentSoft setFill];
            [rp fill];
            [accentBorder setStroke];
            [rp setLineWidth:1.0];
            [rp stroke];
        } else if (hovered) {
            [hoverFill setFill];
            [rp fill];
        }
        if (focused && !active) {
            [accentBorder setStroke];
            [rp setLineWidth:2.0];
            [rp stroke];
        }

        // Ordinal chip
        NSRect ord = NSMakeRect(NSMinX(r) + 6, NSMinY(r) + 6, 22, 22);
        NSBezierPath *op = [NSBezierPath bezierPathWithRoundedRect:ord xRadius:6 yRadius:6];
        [(active ? accentFill : hoverFill) setFill];
        [op fill];
        NSString *ordText = [NSString stringWithFormat:@"%d", i + 1];
        NSDictionary *ordFont = shellFont(11, YES, active ? [NSColor whiteColor] : muted);
        NSSize os = [ordText sizeWithAttributes:ordFont];
        [ordText drawAtPoint:NSMakePoint(round(NSMidX(ord) - os.width / 2),
                                         round(NSMidY(ord) - os.height / 2))
              withAttributes:ordFont];

        CGFloat nameX = NSMaxX(ord) + 8;
        CGFloat nameRight = NSMinX(editRects[i]) - 4;
        if (renamingIndex == i) {
            NSRect field = NSMakeRect(nameX, NSMinY(r) + 4, MAX(40, nameRight - nameX), 26);
            NSBezierPath *fp = [NSBezierPath bezierPathWithRoundedRect:field xRadius:6 yRadius:6];
            [LMColorSurfaceBg() setFill];
            [fp fill];
            [accentBorder setStroke];
            [fp setLineWidth:1.5];
            [fp stroke];
            NSString *shown = [draftName stringByAppendingString:@"|"];
            shellText(shown, NSInsetRect(field, 6, 0), shellFont(13, NO, ink));
        } else {
            int wc = number(ws, @"windows");
            NSString *badge = wc == 0 ? @"Empty" : [NSString stringWithFormat:@"%d", wc];
            NSDictionary *bf = shellFont(11, NO, muted);
            CGFloat bw = ceil([badge sizeWithAttributes:bf].width) + 12;
            NSRect br = NSMakeRect(nameRight - bw, NSMinY(r) + 8, bw, 18);
            [[ink colorWithAlphaComponent:(pal.dark ? 0.14 : 0.08) * alpha] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:br xRadius:6 yRadius:6] fill];
            NSSize bs = [badge sizeWithAttributes:bf];
            [badge drawAtPoint:NSMakePoint(round(NSMidX(br) - bs.width / 2),
                                           round(NSMidY(br) - bs.height / 2))
                withAttributes:bf];
            shellText([ws objectForKey:@"name"] ?: @"",
                NSMakeRect(nameX, NSMinY(r), MAX(20, NSMinX(br) - nameX - 6), 34),
                shellFont(13, YES, active ? accentText : ink));
        }

        // A drawn pencil. No font of the desktop has the character for one.
        NSBezierPath *pencil = [NSBezierPath bezierPath];
        NSPoint at = NSMakePoint(round(NSMidX(editRects[i])), round(NSMidY(editRects[i])));
        [pencil moveToPoint:NSMakePoint(at.x - 5, at.y + 5)];
        [pencil lineToPoint:NSMakePoint(at.x - 4, at.y + 1)];
        [pencil lineToPoint:NSMakePoint(at.x + 2, at.y - 5)];
        [pencil lineToPoint:NSMakePoint(at.x + 5, at.y - 2)];
        [pencil lineToPoint:NSMakePoint(at.x - 1, at.y + 4)];
        [pencil closePath];
        [muted setFill];
        [pencil fill];

        // Remove button glyph
        if (canRemove) {
            NSRect rr = removeRects[i];
            NSDictionary *rf = shellFont(14, NO, muted);
            NSSize rs = [@"×" sizeWithAttributes:rf];
            [@"×" drawAtPoint:NSMakePoint(round(NSMidX(rr) - rs.width / 2),
                                          round(NSMidY(rr) - rs.height / 2))
               withAttributes:rf];
        }
    }

    // Divider
    [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setFill];
    NSRectFill(NSMakeRect(left, NSMinY(addRect) - 6, inner, 1));

    // + New Workspace button
    BOOL canCreate = number(state, @"canCreate");
    NSBezierPath *ap = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(addRect, 0.5, 0.5)
                                                       xRadius:LMRadiusControl yRadius:LMRadiusControl];
    if (hoveredRow == count && canCreate) {
        [hoverFill setFill];
        [ap fill];
    }
    [(focusedRow == count ? accentBorder : [LMRawColor(pal.border) colorWithAlphaComponent:alpha]) setStroke];
    [ap setLineWidth:(focusedRow == count ? 2.0 : 1.0)];
    [ap stroke];
    NSColor *addInk = [ink colorWithAlphaComponent:canCreate ? alpha : alpha * 0.46];
    NSString *addHint = [[state objectForKey:@"createShortcuts"] firstObject];
    BOOL stacked = NSHeight(addRect) > 32;
    NSDictionary *hintFont = shellFont(11, NO, muted);
    CGFloat hintW = ceil([addHint sizeWithAttributes:hintFont].width) + 2;
    shellText(@"+ New Workspace", NSMakeRect(NSMinX(addRect) + 10, NSMinY(addRect), inner - 20, stacked ? 26 : 32),
              shellFont(13, YES, addInk));
    if (stacked)
        shellText(addHint, NSMakeRect(NSMinX(addRect) + 10, NSMinY(addRect) + 22, inner - 20, 20), hintFont);
    else
        shellText(addHint, NSMakeRect(NSMaxX(addRect) - hintW - 10, NSMinY(addRect), hintW, 32), hintFont);

    [NSGraphicsContext restoreGraphicsState];
}

- (void)dealloc {
    [draftName release];
    [state release];
    [super dealloc];
}
@end

// Hardware Privacy Indicator Temporary-plane popover for the AppKit shell.
@interface PrivacyControls : NSObject {
    LayerWindow *window;
    int serial;
}
- (void)receive:(NSDictionary *)message;
- (void)close:(NSString *)action;
- (void)syncOutputs:(NSDictionary *)walls;
@end

@interface PrivacyCard : NSView {
    PrivacyControls *owner;
    NSDictionary *state;
    NSRect card, bannerRect;
    NSRect actionRects[4];
    NSString *actionNames[4];
    NSString *actionLabels[4];
    int actionCount;
    int focusedAction, hoveredAction;
    LMSpring revealSpring;
    NSTimeInterval animRequested;
    BOOL revealReady;
}
- (id)initWithPrivacyOwner:(PrivacyControls *)controls;
- (void)update:(NSDictionary *)message;
@end

@implementation PrivacyControls
- (void)close:(NSString *)action {
    if (!window) return;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"privacyControls", @"kind",
        action, @"action",
        [NSNumber numberWithInt:serial], @"serial", nil]);
    [window setKeyboardActive:NO];
    [window close];
    [window autorelease];
    window = nil;
}
- (void)syncOutputs:(NSDictionary *)walls {
    if (window && ![walls objectForKey:[window output]]) [self close:@"dismiss"];
}
- (void)receive:(NSDictionary *)message {
    int next = number(message, @"serial");
    if (!number(message, @"present")) { [self close:@"dismiss"]; return; }
    if (window && serial == next) {
        [(PrivacyCard *)[window contentView] update:message];
        return;
    }
    [self close:@"dismiss"];
    serial = next;
    NSString *output = [message objectForKey:@"output"];
    if (![[GSCurrentServer() desktopOutputs] containsObject:output]) return;
    PrivacyCard *view = [[PrivacyCard alloc] initWithPrivacyOwner:self];
    [view update:message];
    window = [[LayerWindow alloc] initOn:output view:view role:@"lumenstep-menu"
        layer:Overlay anchors:AllEdges zone:-1 bottom:0];
    [window setKeyboardActive:YES];
    [window makeKeyWindow];
    [window setAcceptsMouseMovedEvents:YES];
    [window makeFirstResponder:view];
    [view release];
}
@end

@implementation PrivacyCard
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (NSString *)accessibilityLabel { return @"Hardware Privacy"; }

- (id)initWithPrivacyOwner:(PrivacyControls *)controls {
    self = [super initWithFrame:NSMakeRect(0, 0, 2, 2)];
    owner = controls;
    focusedAction = 0;
    hoveredAction = -1;
    return self;
}

- (void)sendAction:(NSString *)action {
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:
        @"privacyControls", @"kind",
        action, @"action",
        [NSNumber numberWithInt:number(state, @"serial")], @"serial", nil]);
}

- (void)rebuildActions {
    actionCount = 0;
    BOOL micMuted = number(state, @"micMuted");
    actionNames[actionCount] = @"toggleMicMute";
    actionLabels[actionCount] = micMuted ? @"Unmute Microphone" : @"Mute Microphone";
    actionCount++;
    if (number(state, @"canStopSharing")) {
        actionNames[actionCount] = @"stopSharing";
        actionLabels[actionCount] = @"Stop Sharing";
        actionCount++;
    }
    NSString *content = [state objectForKey:@"privateContent"];
    if ([content length]) {
        actionNames[actionCount] = @"togglePrivate";
        actionLabels[actionCount] = [content isEqual:@"shown"] ? @"Hide Private Content" : @"Show Private Content";
        actionCount++;
    }
    actionNames[actionCount] = @"openSettings";
    actionLabels[actionCount] = @"Sound & Media Settings…";
    actionCount++;
    if (focusedAction >= actionCount) focusedAction = actionCount - 1;
    if (focusedAction < 0) focusedAction = 0;
}

- (void)place {
    [self rebuildActions];
    CGFloat w = MIN(LMSizePopover, MAX(240, NSWidth([self bounds]) - 24));
    CGFloat anchor = [state objectForKey:@"x"] ? number(state, @"x") : (NSWidth([self bounds]) - w / 2 - 12);
    CGFloat x = MAX(12, MIN(NSWidth([self bounds]) - w - 12, round(anchor - w / 2)));
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    CGFloat slide = reduced ? 0.0 : (CGFloat)((1.0 - revealSpring.value) * -8.0);
    CGFloat y = LMSizePanel + 6 + slide;
    CGFloat inner = w - 24;
    CGFloat top = y + 12 + 28;
    BOOL sharing = number(state, @"screenSharing");
    if (sharing) {
        bannerRect = NSMakeRect(x + 12, top, inner, 40);
        top += 48;
    } else {
        bannerRect = NSZeroRect;
    }
    NSArray *activeApps = [state objectForKey:@"activeApps"];
    NSArray *recentApps = [state objectForKey:@"recentApps"];
    if ([activeApps count]) {
        top += 20 + [activeApps count] * 30 + 6;
    }
    if ([recentApps count]) {
        top += 20 + [recentApps count] * 34 + 6;
    }
    if (![activeApps count] && ![recentApps count]) {
        top += 34;
    }
    top += 9;
    for (int i = 0; i < actionCount; ++i) {
        actionRects[i] = NSMakeRect(x + 12, top, inner, 32);
        top += 38;
    }
    top += 6;
    card = NSMakeRect(x, y, w, top - y);
}

- (void)resizeSubviewsWithOldSize:(NSSize)size { [self place]; }

- (void)update:(NSDictionary *)message {
    [state release];
    state = [message retain];
    if (!revealReady) {
        BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
        LMSpringTargetSpatial(&revealSpring, 1.0, LMMotionNow(),
            LMSpringSpatialFast, 0.004, reduced);
        if (!reduced) {
            revealSpring.value = 0.0;
            revealSpring.velocity = 0.0;
        }
        revealReady = YES;
    }
    [self place];
    [self setNeedsDisplay:YES];
}

- (BOOL)consumeLayerEvent:(NSEvent *)event {
    NSEventType type = [event type];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    if (type == NSLeftMouseDown || type == NSRightMouseDown) {
        if (!NSPointInRect(pt, card)) {
            [owner close:@"dismiss"];
            return YES;
        }
        if (type == NSRightMouseDown) return YES;
        for (int i = 0; i < actionCount; ++i) {
            if (NSPointInRect(pt, actionRects[i])) {
                focusedAction = i;
                [self sendAction:actionNames[i]];
                return YES;
            }
        }
        return YES;
    }
    if (type == NSMouseMoved) {
        int nextHover = -1;
        for (int i = 0; i < actionCount; ++i) {
            if (NSPointInRect(pt, actionRects[i])) { nextHover = i; break; }
        }
        if (nextHover != hoveredAction) {
            hoveredAction = nextHover;
            [self setNeedsDisplay:YES];
        }
        return YES;
    }
    if (type == NSKeyDown) {
        NSString *raw = [event charactersIgnoringModifiers];
        if (![raw length]) return NO;
        unichar key = [raw characterAtIndex:0];
        if (key == 27) {
            [owner close:@"dismiss"];
            return YES;
        }
        if (key == NSDownArrowFunctionKey || key == '\t') {
            if (actionCount > 0) focusedAction = (focusedAction + 1) % actionCount;
            [self setNeedsDisplay:YES];
            return YES;
        }
        if (key == NSUpArrowFunctionKey || key == NSBackTabCharacter) {
            if (actionCount > 0) focusedAction = (focusedAction + actionCount - 1) % actionCount;
            [self setNeedsDisplay:YES];
            return YES;
        }
        if (key == 13 || key == 10 || key == NSEnterCharacter || key == ' ') {
            if (focusedAction >= 0 && focusedAction < actionCount) {
                [self sendAction:actionNames[focusedAction]];
            }
            return YES;
        }
    }
    return NO;
}

- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty, NSCompositeClear);
    if (!state) return;
    NSTimeInterval now = LMMotionNow();
    BOOL reduced = LMReducedMotion() || number(state, @"reducedMotion");
    if (reduced) {
        revealSpring.value = 1.0;
        revealSpring.end = 0.0;
    } else if (LMSpringAdvance(&revealSpring, now)) {
        LMRequestFrame(self, &animRequested);
    }
    [self place];
    double alpha = reduced ? 1.0 : lmClamp01(revealSpring.value);
    LMPalette pal = LMPaletteCurrent();

    [NSGraphicsContext saveGraphicsState];
    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:card
                                                         xRadius:LMRadiusOverlay
                                                         yRadius:LMRadiusOverlay];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
    [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:(pal.dark ? 0.42 : 0.22) * alpha]];
    [shadow setShadowOffset:NSMakeSize(0, -12)];
    [shadow setShadowBlurRadius:32];
    [shadow set];
    [[LMColorSurfaceBg() colorWithAlphaComponent:alpha] setFill];
    [body fill];
    [NSGraphicsContext restoreGraphicsState];
    [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setStroke];
    [body setLineWidth:LMStrokeRule];
    [body stroke];

    NSColor *ink = [LMRawColor(pal.ink) colorWithAlphaComponent:alpha];
    NSColor *muted = [LMRawColor(pal.muted) colorWithAlphaComponent:alpha];
    NSColor *succ = [LMRawColor(pal.dark ? LMPaletteDarkSuccess : LMPaletteLightSuccess) colorWithAlphaComponent:alpha];
    NSColor *succBg = [succ colorWithAlphaComponent:(pal.dark ? 0.16 : 0.11) * alpha];
    NSColor *accentBorder = [LMRawColor(pal.accentBorder) colorWithAlphaComponent:alpha];
    NSColor *hoverFill = [ink colorWithAlphaComponent:(pal.dark ? 0.09 : 0.06) * alpha];
    NSColor *tonalBg = [ink colorWithAlphaComponent:(pal.dark ? 0.10 : 0.06) * alpha];

    CGFloat left = NSMinX(card) + 12;
    CGFloat inner = NSWidth(card) - 24;
    CGFloat top = NSMinY(card) + 12;

    // Header + status badge
    BOOL sharing = number(state, @"screenSharing");
    NSString *mode = [state objectForKey:@"mode"] ?: @"hidden";
    BOOL isActive = [mode isEqual:@"active"];
    NSString *badgeText = sharing ? @"Sharing" : (isActive ? @"Active" : ([mode isEqual:@"recent"] ? @"Recently used" : @"Idle"));
    NSDictionary *badgeFont = shellFont(11, YES, isActive ? succ : muted);
    CGFloat bw = ceil([badgeText sizeWithAttributes:badgeFont].width) + 16;
    NSRect badgeRect = NSMakeRect(left + inner - bw, top + 1, bw, 20);
    NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:badgeRect xRadius:10 yRadius:10];
    [(isActive ? succBg : tonalBg) setFill];
    [bp fill];
    [(isActive ? succ : [LMRawColor(pal.border) colorWithAlphaComponent:alpha]) setStroke];
    [bp setLineWidth:1.0];
    [bp stroke];
    NSSize bs = [badgeText sizeWithAttributes:badgeFont];
    [badgeText drawAtPoint:NSMakePoint(round(NSMidX(badgeRect) - bs.width / 2),
                                       round(NSMidY(badgeRect) - bs.height / 2))
            withAttributes:badgeFont];
    shellText(@"Hardware Privacy", NSMakeRect(left, top, MAX(60, inner - bw - 8), 22),
              shellFont(13, YES, ink));
    top += 28;

    // Screen-sharing DND banner
    if (sharing) {
        NSBezierPath *bnp = [NSBezierPath bezierPathWithRoundedRect:bannerRect xRadius:8 yRadius:8];
        [succBg setFill];
        [bnp fill];
        [succ setStroke];
        [bnp setLineWidth:1.0];
        [bnp stroke];
        BOOL shown = [[state objectForKey:@"privateContent"] isEqual:@"shown"];
        shellText(shown ? @"Private content is shown." : @"Do Not Disturb active while sharing.",
                  NSMakeRect(NSMinX(bannerRect) + 8, NSMinY(bannerRect) + 4, NSWidth(bannerRect) - 16, 16),
                  shellFont(11, YES, ink));
        shellText(shown ? @"Anyone who sees this screen can read it." : @"Notification cues and previews are suppressed.",
                  NSMakeRect(NSMinX(bannerRect) + 8, NSMinY(bannerRect) + 20, NSWidth(bannerRect) - 16, 16),
                  shellFont(11, NO, muted));
        top += 48;
    }

    NSArray *activeApps = [state objectForKey:@"activeApps"];
    if ([activeApps count]) {
        shellText(@"ACTIVE NOW", NSMakeRect(left, top, inner, 16), shellFont(11, YES, muted));
        top += 20;
        for (NSDictionary *app in activeApps) {
            NSArray *capLabels = [app objectForKey:@"capLabels"];
            CGFloat chipRight = left + inner;
            for (NSString *cl in [capLabels reverseObjectEnumerator]) {
                NSDictionary *cf = shellFont(11, YES, succ);
                CGFloat cw = ceil([cl sizeWithAttributes:cf].width) + 12;
                NSRect cr = NSMakeRect(chipRight - cw, top + 3, cw, 20);
                [succBg setFill];
                [[NSBezierPath bezierPathWithRoundedRect:cr xRadius:6 yRadius:6] fill];
                NSSize cs = [cl sizeWithAttributes:cf];
                [cl drawAtPoint:NSMakePoint(round(NSMidX(cr) - cs.width / 2),
                                            round(NSMidY(cr) - cs.height / 2))
                 withAttributes:cf];
                chipRight -= cw + 4;
            }
            shellText([app objectForKey:@"appName"] ?: @"Application",
                      NSMakeRect(left, top, MAX(40, chipRight - left - 6), 26),
                      shellFont(13, YES, ink));
            top += 30;
        }
        top += 6;
    }

    NSArray *recentApps = [state objectForKey:@"recentApps"];
    if ([recentApps count]) {
        shellText(@"RECENTLY USED", NSMakeRect(left, top, inner, 16), shellFont(11, YES, muted));
        top += 20;
        for (NSDictionary *app in recentApps) {
            NSArray *capLabels = [app objectForKey:@"capLabels"];
            CGFloat chipRight = left + inner;
            for (NSString *cl in [capLabels reverseObjectEnumerator]) {
                NSDictionary *cf = shellFont(11, YES, muted);
                CGFloat cw = ceil([cl sizeWithAttributes:cf].width) + 12;
                NSRect cr = NSMakeRect(chipRight - cw, top + 6, cw, 20);
                [tonalBg setFill];
                [[NSBezierPath bezierPathWithRoundedRect:cr xRadius:6 yRadius:6] fill];
                NSSize cs = [cl sizeWithAttributes:cf];
                [cl drawAtPoint:NSMakePoint(round(NSMidX(cr) - cs.width / 2),
                                            round(NSMidY(cr) - cs.height / 2))
                 withAttributes:cf];
                chipRight -= cw + 4;
            }
            shellText([app objectForKey:@"appName"] ?: @"Application",
                      NSMakeRect(left, top, MAX(40, chipRight - left - 6), 18),
                      shellFont(13, YES, ink));
            int sec = number(app, @"secondsAgo");
            NSString *ago = sec < 1 ? @"Used just now" : [NSString stringWithFormat:@"Used %ds ago", sec];
            shellText(ago, NSMakeRect(left, top + 17, MAX(40, chipRight - left - 6), 15),
                      shellFont(11, NO, muted));
            top += 34;
        }
        top += 6;
    }

    if (![activeApps count] && ![recentApps count]) {
        shellText(@"No apps are using your mic, camera, or screen.",
                  NSMakeRect(left, top, inner, 26), shellFont(12, NO, muted));
        top += 34;
    }

    // Divider
    [[LMRawColor(pal.border) colorWithAlphaComponent:alpha] setFill];
    NSRectFill(NSMakeRect(left, top + 2, inner, 1));
    top += 9;

    // Action buttons
    for (int i = 0; i < actionCount; ++i) {
        NSRect ar = actionRects[i];
        BOOL isHover = (i == hoveredAction);
        BOOL isFocus = (i == focusedAction);
        NSBezierPath *ap = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(ar, 0.5, 0.5)
                                                           xRadius:LMRadiusControl yRadius:LMRadiusControl];
        if (isHover) {
            [hoverFill setFill];
            [ap fill];
        }
        [(isFocus ? accentBorder : [LMRawColor(pal.border) colorWithAlphaComponent:alpha]) setStroke];
        [ap setLineWidth:isFocus ? 2.0 : 1.0];
        [ap stroke];
        NSDictionary *af = shellFont(13, YES, ink);
        NSSize as = [actionLabels[i] sizeWithAttributes:af];
        [actionLabels[i] drawAtPoint:NSMakePoint(round(NSMidX(ar) - as.width / 2),
                                                 round(NSMidY(ar) - as.height / 2))
                      withAttributes:af];
    }

    [NSGraphicsContext restoreGraphicsState];
}

- (void)dealloc {
    [state release];
    [super dealloc];
}
@end
