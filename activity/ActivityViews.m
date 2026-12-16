// SPDX-License-Identifier: GPL-2.0-or-later
#import "ActivityViews.h"
#import <GNUstepGUI/GSTheme.h>
#include <errno.h>
#include <math.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static const CGFloat kHeaderDesktopH = 59.0;
static const CGFloat kHeaderStandaloneH = 52.0;
static const CGFloat kOverviewMetricsH = 196.0;
static const CGFloat kTableToolbarH = 42.0;
static const CGFloat kTableHeaderH = 30.0;
static const CGFloat kProcessRowH = 30.0;
static const CGFloat kInspectorW = 308.0;
static const CGFloat kBannerH = 34.0;

static const int kInk = 0x1e2636;
static const int kMuted = 0x5c687e;
static const int kSubtle = 0x7a869b;
static const int kBlue = 0x2266e3;
static const int kBlueDark = 0x1850ba;
static const int kBlueSoft = 0xe3edff;
static const int kBlueBorder = 0xa7c2fa;
static const int kAmber = 0xe0821d;
static const int kAmberSoft = 0xfef3e2;
static const int kPurple = 0x7c4dff;
static const int kGreen = 0x1a8255;
static const int kGreenSoft = 0xe3f6ed;
static const int kRed = 0xc93549;
static const int kRedSoft = 0xfdecee;
static const int kRedBorder = 0xf1b6bf;
static const int kRedDark = 0xa62436;
static const int kCanvasBg = 0xf6f8fc;
static const int kHeaderBg = 0xf4f6fb;
static const int kStripeBg = 0xf9fbfe;
static const int kWhite = 0xffffff;
static const int kHair = 0xdbe2ee;
static const int kHairSoft = 0xe9eef6;
static const int kTrack = 0xe6ecf5;

static CGFloat laHeaderHeight(void) {
    return LMHeaderClass() ? kHeaderDesktopH : kHeaderStandaloneH;
}

static NSColor *colorAlpha(int hex, CGFloat alpha) {
    return [NSColor colorWithCalibratedRed:((hex >> 16) & 255) / 255.0
                                     green:((hex >> 8) & 255) / 255.0
                                      blue:(hex & 255) / 255.0
                                     alpha:alpha];
}

static void drawStrokeRect(NSRect r, CGFloat radius, int hex, CGFloat width) {
    if (NSIsEmptyRect(r)) return;
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5)
                                                      xRadius:radius
                                                      yRadius:radius];
    [p setLineWidth:width];
    [LMColor(hex) setStroke];
    [p stroke];
}

static void drawArcStroke(CGFloat cx, CGFloat cy, CGFloat radius,
                          double startFrac, double endFrac,
                          CGFloat lineWidth, int hex) {
    if (endFrac <= startFrac + 0.0005) return;
    if (endFrac > 1.0) endFrac = 1.0;
    double a0 = -M_PI / 2.0 + startFrac * 2.0 * M_PI;
    double a1 = -M_PI / 2.0 + endFrac * 2.0 * M_PI;
    int steps = MAX(4, (int)ceil((a1 - a0) * 32.0));
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:lineWidth];
    [p setLineCapStyle:NSButtLineCapStyle];
    for (int i = 0; i <= steps; i++) {
        double a = a0 + (a1 - a0) * ((double)i / (double)steps);
        NSPoint pt = NSMakePoint(cx + (CGFloat)cos(a) * radius, cy + (CGFloat)sin(a) * radius);
        if (i == 0) [p moveToPoint:pt];
        else [p lineToPoint:pt];
    }
    [LMColor(hex) setStroke];
    [p stroke];
}

// TimeMon-inspired multi-segment live CPU ring gauge
static void drawTimeMonRing(NSPoint center, CGFloat radius, CGFloat thickness,
                            double userPct, double sysPct, double ioPct, double totalPct) {
    drawArcStroke(center.x, center.y, radius, 0.0, 1.0, thickness, kTrack);
    double u = MAX(0.0, MIN(100.0, userPct)) / 100.0;
    double s = MAX(0.0, MIN(100.0 - userPct, sysPct)) / 100.0;
    double io = MAX(0.0, MIN(100.0 - userPct - sysPct, ioPct)) / 100.0;

    drawArcStroke(center.x, center.y, radius, 0.0, u, thickness, kBlue);
    drawArcStroke(center.x, center.y, radius, u, u + s, thickness, kAmber);
    drawArcStroke(center.x, center.y, radius, u + s, u + s + io, thickness, kPurple);

    NSString *pctStr = [NSString stringWithFormat:@"%.1f%%", totalPct];
    NSDictionary *pAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(radius >= 44.0 ? 17.5 : 14.5, YES), NSFontAttributeName,
        LMColor(kInk), NSForegroundColorAttributeName, nil];
    NSSize ps = [pctStr sizeWithAttributes:pAttrs];
    [pctStr drawAtPoint:NSMakePoint(center.x - ps.width / 2.0, center.y - ps.height / 2.0 - 5.0)
         withAttributes:pAttrs];

    NSString *sub = @"CPU";
    NSDictionary *sAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(10.0, YES), NSFontAttributeName,
        LMColor(kSubtle), NSForegroundColorAttributeName, nil];
    NSSize ss = [sub sizeWithAttributes:sAttrs];
    [sub drawAtPoint:NSMakePoint(center.x - ss.width / 2.0, center.y + 8.0)
      withAttributes:sAttrs];
}

static void drawAreaSeries(NSRect rect, const double *vals, NSUInteger count,
                           int lineHex, CGFloat fillAlpha, BOOL fillArea) {
    if (count == 0 || NSWidth(rect) < 10.0 || NSHeight(rect) < 10.0) return;

    CGFloat dx = NSWidth(rect) / (CGFloat)(LA_HISTORY_MAX - 1);
    NSUInteger offset = (count < LA_HISTORY_MAX) ? (LA_HISTORY_MAX - count) : 0;

    NSBezierPath *line = [NSBezierPath bezierPath];
    [line setLineWidth:1.75];
    [line setLineJoinStyle:NSRoundLineJoinStyle];
    [line setLineCapStyle:NSRoundLineCapStyle];

    NSBezierPath *area = [NSBezierPath bezierPath];
    CGFloat firstX = NSMinX(rect) + (CGFloat)offset * dx;
    CGFloat lastX = firstX;

    for (NSUInteger i = 0; i < count; i++) {
        double v = MAX(0.0, MIN(100.0, vals[i]));
        CGFloat x = NSMinX(rect) + (CGFloat)(offset + i) * dx;
        CGFloat y = NSMaxY(rect) - (CGFloat)(v / 100.0) * NSHeight(rect);
        if (i == 0) {
            [line moveToPoint:NSMakePoint(x, y)];
            [area moveToPoint:NSMakePoint(x, NSMaxY(rect))];
            [area lineToPoint:NSMakePoint(x, y)];
        } else {
            [line lineToPoint:NSMakePoint(x, y)];
            [area lineToPoint:NSMakePoint(x, y)];
        }
        lastX = x;
    }

    if (count == 1) {
        CGFloat v = (CGFloat)MAX(0.0, MIN(100.0, vals[0]));
        CGFloat y = NSMaxY(rect) - (v / 100.0) * NSHeight(rect);
        [line moveToPoint:NSMakePoint(NSMinX(rect), y)];
        [line lineToPoint:NSMakePoint(NSMaxX(rect), y)];
        [area moveToPoint:NSMakePoint(NSMinX(rect), NSMaxY(rect))];
        [area lineToPoint:NSMakePoint(NSMinX(rect), y)];
        [area lineToPoint:NSMakePoint(NSMaxX(rect), y)];
        [area lineToPoint:NSMakePoint(NSMaxX(rect), NSMaxY(rect))];
        [area closePath];
    } else {
        [area lineToPoint:NSMakePoint(lastX, NSMaxY(rect))];
        [area closePath];
    }

    if (fillArea) {
        [colorAlpha(lineHex, fillAlpha) setFill];
        [area fill];
    }
    [LMColor(lineHex) setStroke];
    [line stroke];
}

static void drawChartFrame(NSRect rect, BOOL showLabels) {
    LMFill(rect, kStripeBg, 8.0);
    drawStrokeRect(rect, 8.0, kHairSoft, 1.0);
    for (int g = 1; g <= 3; g++) {
        CGFloat gy = NSMinY(rect) + NSHeight(rect) * ((CGFloat)g / 4.0);
        LMLine(NSMinX(rect) + 1.0, gy, NSMaxX(rect) - 1.0, gy, kHairSoft, 1.0);
    }
    if (showLabels) {
        LMLabel(@"100%", NSMinX(rect) + 6.0, NSMinY(rect) + 3.0, 36.0, 9.5, YES, kSubtle);
        LMLabel(@"50%", NSMinX(rect) + 6.0, NSMidY(rect) - 6.0, 32.0, 9.5, YES, kSubtle);
        LMLabel(@"0%", NSMinX(rect) + 6.0, NSMaxY(rect) - 14.0, 28.0, 9.5, YES, kSubtle);
    }
}

static void drawDotLegend(CGFloat x, CGFloat y, int dotHex, NSString *label) {
    NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x, y + 3.0, 7.0, 7.0)];
    [LMColor(dotHex) setFill];
    [dot fill];
    LMLabel(label, x + 11.0, y, 118.0, 11.0, NO, kMuted);
}

static void drawRefreshGlyph(CGFloat x, CGFloat y, int hex) {
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:1.45];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [p appendBezierPathWithArcWithCenter:NSMakePoint(x + 8.0, y + 8.0)
                                  radius:4.8
                              startAngle:35
                                endAngle:315
                               clockwise:NO];
    [p moveToPoint:NSMakePoint(x + 11.4, y + 3.3)];
    [p lineToPoint:NSMakePoint(x + 12.8, y + 6.2)];
    [p lineToPoint:NSMakePoint(x + 9.6, y + 6.0)];
    [LMColor(hex) setStroke];
    [p stroke];
}

static void drawInspectorGlyph(CGFloat x, CGFloat y, int hex) {
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:1.4];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [p appendBezierPathWithRoundedRect:NSMakeRect(x + 2.0, y + 3.0, 12.0, 10.0) xRadius:2.0 yRadius:2.0];
    [p moveToPoint:NSMakePoint(x + 9.5, y + 3.0)];
    [p lineToPoint:NSMakePoint(x + 9.5, y + 13.0)];
    [LMColor(hex) setStroke];
    [p stroke];
}

static void drawRightAlignedColor(NSString *text, NSRect rect, CGFloat size, BOOL bold, NSColor *color) {
    if (![text length] || NSWidth(rect) < 4.0) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(size, bold), NSFontAttributeName,
        color, NSForegroundColorAttributeName, nil];
    NSString *fit = LMFit(text, NSWidth(rect), attrs);
    NSSize ts = [fit sizeWithAttributes:attrs];
    [fit drawAtPoint:NSMakePoint(NSMaxX(rect) - ts.width, NSMinY(rect)) withAttributes:attrs];
}

static void drawRightAligned(NSString *text, NSRect rect, CGFloat size, BOOL bold, int hex) {
    drawRightAlignedColor(text, rect, size, bold, LMColor(hex));
}

static void drawLabelColor(NSString *text, CGFloat x, CGFloat y, CGFloat width,
                           CGFloat size, BOOL bold, NSColor *color) {
    if (![text length] || width < 1.0) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(size, bold), NSFontAttributeName,
        color, NSForegroundColorAttributeName, nil];
    [LMFit(text, width, attrs) drawInRect:NSMakeRect(x, y, width, size + 6.0) withAttributes:attrs];
}

// ============================================================================
// LASearchFieldCell & LAFieldEditor (Themed placeholder & Dark Mode caret)
// ============================================================================

@interface LASearchFieldCell : NSSearchFieldCell {
    NSString *laPlaceholder;
}
- (void)setLAPlaceholder:(NSString *)text;
@end

@implementation LASearchFieldCell
- (void)dealloc {
    [laPlaceholder release];
    [super dealloc];
}
- (void)setLAPlaceholder:(NSString *)text {
    [laPlaceholder release];
    laPlaceholder = [text copy];
    [super setPlaceholderString:nil];
}
- (NSString *)placeholderString {
    return laPlaceholder ?: [super placeholderString];
}
- (void)drawInteriorWithFrame:(NSRect)cellFrame inView:(NSView *)controlView {
    [super drawInteriorWithFrame:cellFrame inView:controlView];
    if ([laPlaceholder length] && [[self stringValue] length] == 0) {
        BOOL editing = [controlView isKindOfClass:[NSControl class]] &&
                       ([(NSControl *)controlView currentEditor] != nil);
        if (!editing) {
            NSRect tr = [self searchTextRectForBounds:cellFrame];
            if (NSWidth(tr) < 12.0) tr = NSInsetRect(cellFrame, 26.0, 2.0);
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                [self font] ?: LMFont(12.5, NO), NSFontAttributeName,
                LMColorMuted(), NSForegroundColorAttributeName, nil];
            NSString *fit = LMFit(laPlaceholder, MAX(1.0, NSWidth(tr) - 4.0), attrs);
            NSSize sz = [fit sizeWithAttributes:attrs];
            CGFloat ty = NSMinY(tr) + floor((NSHeight(tr) - sz.height) * 0.5);
            [fit drawAtPoint:NSMakePoint(NSMinX(tr) + 2.0, ty) withAttributes:attrs];
        }
    }
}
@end

@interface LAFieldEditor : NSTextView {
    NSString *placeholderText;
}
- (void)setPlaceholderText:(NSString *)text;
- (void)applyThemeColors;
@end

@implementation LAFieldEditor
- (void)dealloc {
    [placeholderText release];
    [super dealloc];
}
- (void)setPlaceholderText:(NSString *)text {
    [placeholderText release];
    placeholderText = [text copy];
    [self setNeedsDisplay:YES];
}
- (void)applyThemeColors {
    NSColor *ink = LMColorInk();
    NSColor *bg = LMColorSurfaceBg();
    [self setDrawsBackground:YES];
    [self setBackgroundColor:bg];
    [self setTextColor:ink];
    [self setInsertionPointColor:ink];
    NSMutableDictionary *typing = [NSMutableDictionary dictionaryWithDictionary:[self typingAttributes] ?: [NSDictionary dictionary]];
    [typing setObject:ink forKey:NSForegroundColorAttributeName];
    [self setTypingAttributes:typing];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    if ([placeholderText length] && [[self string] length] == 0) {
        NSRect b = [self bounds];
        NSSize inset = [self textContainerInset];
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            [self font] ?: LMFont(12.5, NO), NSFontAttributeName,
            LMColorMuted(), NSForegroundColorAttributeName, nil];
        NSString *fit = LMFit(placeholderText, MAX(1.0, NSWidth(b) - inset.width * 2.0 - 6.0), attrs);
        NSSize sz = [fit sizeWithAttributes:attrs];
        CGFloat ty = floor((NSHeight(b) - sz.height) * 0.5);
        [fit drawAtPoint:NSMakePoint(inset.width + 3.0, MAX(inset.height, ty)) withAttributes:attrs];
    }
}
@end

// Column layout helper shared by header and process rows
typedef struct {
    CGFloat x;
    CGFloat w;
    BOOL rightAlign;
    LASortColumn sortCol;
    const char *title;
} LAColSpec;

static int computeTableColumns(CGFloat totalW, LAColSpec out[7]) {
    CGFloat pidW = 60.0;
    CGFloat userW = 86.0;
    CGFloat stateW = 76.0;
    CGFloat cpuW = 84.0;
    CGFloat memW = 88.0;
    CGFloat thrW = 54.0;
    CGFloat timeW = 72.0;
    CGFloat fixedW = pidW + userW + stateW + cpuW + memW + thrW + timeW + 24.0;
    CGFloat nameW = MAX(140.0, totalW - fixedW);

    CGFloat x = 12.0;
    out[0] = (LAColSpec){x, nameW, NO, LASortByName, "Process"}; x += nameW;
    out[1] = (LAColSpec){x, pidW, YES, LASortByPID, "PID"}; x += pidW + 14.0;
    out[2] = (LAColSpec){x, userW - 6.0, NO, LASortByUser, "User"}; x += userW - 6.0;
    out[3] = (LAColSpec){x, cpuW, YES, LASortByCPU, "CPU %"}; x += cpuW + 8.0;
    out[4] = (LAColSpec){x, memW, YES, LASortByMemory, "Memory"}; x += memW + 8.0;
    out[5] = (LAColSpec){x, thrW, YES, LASortByThreads, "Thr"}; x += thrW + 8.0;
    out[6] = (LAColSpec){x, timeW, YES, LASortByCPUTime, "CPU Time"};
    return 7;
}

// ============================================================================
// LAActivityWindow (keyboard shortcuts & process list navigation)
// ============================================================================

@interface LAActivityWindow : NSWindow {
    LAActivityController *controller;
}
- (void)setLAController:(LAActivityController *)ctrl;
@end

@implementation LAActivityWindow
- (void)setLAController:(LAActivityController *)ctrl { controller = ctrl; }
- (void)keyDown:(NSEvent *)event {
    NSUInteger mods = [event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask);
    NSString *chars = [event charactersIgnoringModifiers];
    BOOL editingText = [[self firstResponder] isKindOfClass:[NSTextView class]];

    if (!editingText && [chars length] == 1 && mods == 0) {
        unichar c = [chars characterAtIndex:0];
        if (c == NSUpArrowFunctionKey) { [controller selectRelativeProcess:-1]; return; }
        if (c == NSDownArrowFunctionKey) { [controller selectRelativeProcess:1]; return; }
        if (c == ' ') { [controller togglePause:self]; return; }
    }
    if ((mods & NSCommandKeyMask) || (mods & NSControlKeyMask)) {
        NSString *lower = [chars lowercaseString];
        BOOL shift = (([event modifierFlags] & NSShiftKeyMask) != 0);
        if ([lower isEqualToString:@"f"]) { [controller focusSearch:self]; return; }
        if ([lower isEqualToString:@"r"]) { [controller refreshNow:self]; return; }
        if ([lower isEqualToString:@"p"]) { [controller togglePause:self]; return; }
        if ([lower isEqualToString:@"i"]) { [controller toggleInspector:self]; return; }
        if ([lower isEqualToString:@"k"]) {
            if (shift) [controller requestForceQuitSelectedProcess:self];
            else [controller requestQuitSelectedProcess:self];
            return;
        }
        if ([lower isEqualToString:@"1"]) { [controller selectViewMode:LAViewOverview]; return; }
        if ([lower isEqualToString:@"2"]) { [controller selectViewMode:LAViewProcesses]; return; }
        if ([lower isEqualToString:@"3"]) { [controller selectViewMode:LAViewResources]; return; }
    }
    [super keyDown:event];
}
@end

// ============================================================================
// LAActivitySurfaceView (Unified Header, Overview Cards, Table Header, Inspector)
// ============================================================================

@interface LAInspectorView : NSView {
    LAActivityController *controller;
    NSRect copySummaryRect;
    NSRect quitBtnRect;
    NSRect forceQuitBtnRect;
}
- (id)initWithController:(LAActivityController *)ctrl;
@end

@implementation LAInspectorView
- (id)initWithController:(LAActivityController *)ctrl {
    if ((self = [super initWithFrame:NSZeroRect])) controller = ctrl;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSIsEmptyRect(copySummaryRect) && NSPointInRect(p, copySummaryRect)) {
        [controller copySelectedProcessSummary:self];
    } else if (!NSIsEmptyRect(quitBtnRect) && NSPointInRect(p, quitBtnRect)) {
        [controller requestQuitSelectedProcess:self];
    } else if (!NSIsEmptyRect(forceQuitBtnRect) && NSPointInRect(p, forceQuitBtnRect)) {
        [controller requestForceQuitSelectedProcess:self];
    }
}
- (void)drawRect:(NSRect)dirty {
    CGFloat ix = 0, topY = 0, h = NSHeight([self bounds]);
    CGFloat width = NSWidth([self bounds]);
    NSRect r = NSMakeRect(ix, topY, width, h);
    LMFill(r, kWhite, 0);
    LMLine(ix + 0.5, topY, ix + 0.5, topY + h, kHair, 1.0);

    LAProcessEntry *p = [controller selectedProcess];
    LAProcessDetail *d = [controller selectedDetail];
    copySummaryRect = NSZeroRect;
    quitBtnRect = NSZeroRect;
    forceQuitBtnRect = NSZeroRect;

    CGFloat x = ix + 16.0;
    CGFloat cw = width - 32.0;
    CGFloat y = topY + 14.0;

    LMLabel(@"PROCESS INSPECTOR", x, y, 160.0, 10.5, YES, kSubtle);
    if (!p) {
        LMLabel(@"Select a process to inspect its live /proc metrics.", x, y + 32.0, cw, 12.5, NO, kMuted);
        return;
    }

    copySummaryRect = NSMakeRect(ix + width - 96.0, topY + 10.0, 80.0, 24.0);
    LMFill(copySummaryRect, kHeaderBg, 6.0);
    drawStrokeRect(copySummaryRect, 6.0, kHair, 1.0);
    LMLabel(@"Copy Info", NSMinX(copySummaryRect) + 12.0, NSMinY(copySummaryRect) + 4.5, 62.0, 11.0, YES, kInk);

    y += 26.0;
    LMLabel([p name], x, y, cw, 16.0, YES, kInk);
    y += 24.0;

    // State + PID + User pills
    int stateBg = ([p stateChar] == 'R') ? kGreenSoft : ([p stateChar] == 'D' ? kAmberSoft : kBlueSoft);
    int stateFg = ([p stateChar] == 'R') ? kGreen : ([p stateChar] == 'D' ? kAmber : (LMIsDark() ? kWhite : kBlueDark));
    NSString *stTxt = [p stateLabel];
    NSDictionary *stAttrs = [NSDictionary dictionaryWithObject:LMFont(11.0, YES) forKey:NSFontAttributeName];
    CGFloat stW = ceil([stTxt sizeWithAttributes:stAttrs].width) + 16.0;
    LMFill(NSMakeRect(x, y, stW, 21.0), stateBg, 10.5);
    LMLabel(stTxt, x + 8.0, y + 3.0, stW - 12.0, 11.0, YES, stateFg);

    LMLabel([NSString stringWithFormat:@"PID %d · PPID %d · %@", [p pid], [p ppid], [p user]],
            x + stW + 8.0, y + 3.0, cw - stW - 8.0, 11.5, NO, kMuted);
    y += 32.0;

    // 2x2 Key Metric Tiles
    CGFloat tileW = (cw - 8.0) / 2.0;
    NSArray *mTitles = [NSArray arrayWithObjects:@"CPU Share", @"Resident RAM", @"Virtual Size", @"Threads / FDs", nil];
    NSString *fdStr = (d && [d openFDs] >= 0) ? [NSString stringWithFormat:@"%ld FDs", (long)[d openFDs]] : @"— FDs";
    NSArray *mVals = [NSArray arrayWithObjects:
        [NSString stringWithFormat:@"%.1f%%", [p cpuPercent]],
        [LAProcSampler formatBytes:[p rssBytes]],
        [LAProcSampler formatBytes:[p vsizeBytes]],
        [NSString stringWithFormat:@"%ld · %@", (long)[p threads], fdStr], nil];
    static const int mColors[4] = {kBlue, kGreen, kInk, kInk};

    for (int i = 0; i < 4; i++) {
        CGFloat tx = x + (i % 2) * (tileW + 8.0);
        CGFloat ty = y + (i / 2) * 52.0;
        NSRect tr = NSMakeRect(tx, ty, tileW, 44.0);
        LMFill(tr, kStripeBg, 8.0);
        drawStrokeRect(tr, 8.0, kHairSoft, 1.0);
        LMLabel([mTitles objectAtIndex:i], tx + 10.0, ty + 6.0, tileW - 16.0, 10.0, YES, kSubtle);
        LMLabel([mVals objectAtIndex:i], tx + 10.0, ty + 21.0, tileW - 16.0, 13.0, YES, mColors[i]);
    }
    y += 114.0;

    // Detailed rows
    NSArray *dKeys = [NSArray arrayWithObjects:@"CPU Time", @"Nice / Swap", @"I/O Read / Wr", @"Ctx Switches", @"Executable", @"Working Dir", nil];
    NSString *ioStr = (d && [d hasIOStats])
        ? [NSString stringWithFormat:@"%@ / %@",
            [LAProcSampler formatBytes:[d ioReadBytes]],
            [LAProcSampler formatBytes:[d ioWriteBytes]]]
        : @"Unavailable";
    NSString *ctxStr = d
        ? [NSString stringWithFormat:@"%llu / %llu", [d voluntarySwitches], [d nonVoluntarySwitches]]
        : @"—";
    NSArray *dVals = [NSArray arrayWithObjects:
        [p formattedCPUTime],
        [NSString stringWithFormat:@"%ld · %@", (long)[p niceValue], [LAProcSampler formatBytes:[p swapBytes]]],
        ioStr,
        ctxStr,
        ([d exePath] && [[d exePath] length]) ? [d exePath] : @"Unavailable",
        ([d cwdPath] && [[d cwdPath] length]) ? [d cwdPath] : @"Unavailable", nil];

    for (NSUInteger i = 0; i < [dKeys count]; i++) {
        LMLabel([dKeys objectAtIndex:i], x, y, 86.0, 11.0, YES, kMuted);
        LMLabel([dVals objectAtIndex:i], x + 88.0, y, cw - 88.0, 11.5, NO, kInk);
        LMLine(x, y + 20.0, x + cw, y + 20.0, kHairSoft, 1.0);
        y += 25.0;
    }

    // Command line box
    y += 4.0;
    LMLabel(@"COMMAND LINE", x, y, cw, 10.0, YES, kSubtle);
    y += 16.0;
    CGFloat cmdH = MAX(42.0, MIN(92.0, topY + h - y - 50.0));
    if (cmdH >= 36.0) {
        NSRect cmdR = NSMakeRect(x, y, cw, cmdH);
        LMFill(cmdR, kStripeBg, 8.0);
        drawStrokeRect(cmdR, 8.0, kHairSoft, 1.0);
        NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
        [ps setLineBreakMode:NSLineBreakByCharWrapping];
        [ps setLineSpacing:2.0];
        NSDictionary *ca = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(11.0, NO), NSFontAttributeName,
            LMColor(kInk), NSForegroundColorAttributeName,
            ps, NSParagraphStyleAttributeName, nil];
        [[p commandLine] drawInRect:NSInsetRect(cmdR, 8.0, 6.0) withAttributes:ca];
    }

    // Process control actions anchored at bottom of inspector
    BOOL canSignal = [controller canSignalProcess:p reason:NULL];
    CGFloat btnY = topY + h - 40.0;
    CGFloat btnH = 30.0;
    CGFloat gap = 8.0;
    CGFloat quitW = floor((cw - gap) * 0.44);
    CGFloat forceW = cw - gap - quitW;

    quitBtnRect = NSMakeRect(x, btnY, quitW, btnH);
    LMFill(quitBtnRect, canSignal ? kWhite : kStripeBg, 7.0);
    drawStrokeRect(quitBtnRect, 7.0, canSignal ? kHair : kHairSoft, 1.0);
    {
        NSDictionary *qa = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(11.5, YES), NSFontAttributeName,
            LMColor(canSignal ? kInk : kSubtle), NSForegroundColorAttributeName, nil];
        NSString *qt = @"Quit";
        NSSize qs = [qt sizeWithAttributes:qa];
        [qt drawAtPoint:NSMakePoint(NSMidX(quitBtnRect) - qs.width / 2.0,
                                    NSMidY(quitBtnRect) - qs.height / 2.0 - 0.5)
         withAttributes:qa];
    }

    forceQuitBtnRect = NSMakeRect(x + quitW + gap, btnY, forceW, btnH);
    LMFill(forceQuitBtnRect, canSignal ? kRed : kStripeBg, 7.0);
    drawStrokeRect(forceQuitBtnRect, 7.0, canSignal ? kRedDark : kHairSoft, 1.0);
    {
        NSDictionary *fa = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(11.5, YES), NSFontAttributeName,
            LMColor(canSignal ? kWhite : kSubtle), NSForegroundColorAttributeName, nil];
        NSString *ft = @"Force Quit";
        NSSize fs = [ft sizeWithAttributes:fa];
        [ft drawAtPoint:NSMakePoint(NSMidX(forceQuitBtnRect) - fs.width / 2.0,
                                    NSMidY(forceQuitBtnRect) - fs.height / 2.0 - 0.5)
         withAttributes:fa];
    }
}

@end

@interface LAActivitySurfaceView : NSView {
    LAActivityController *controller;
    NSRect segRect;
    NSRect pauseBtnRect;
    NSRect inspectorBtnRect;
    NSRect refreshBtnRect;
    NSRect scopeRects[3];
    NSRect tableHeaderRect;
    NSRect dismissBannerRect;
}
- (id)initWithFrame:(NSRect)frame controller:(LAActivityController *)ctrl;
- (CGFloat)tableTopY;
- (CGFloat)tableWidth;
@end

@implementation LAActivitySurfaceView

- (id)initWithFrame:(NSRect)frame controller:(LAActivityController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [controller layoutMainWindow];
}

- (void)computeHeaderGeometry {
    CGFloat w = NSWidth([self bounds]);
    CGFloat hh = laHeaderHeight();
    CGFloat by = floor((hh - 30.0) / 2.0);
    refreshBtnRect = NSMakeRect(w - 44.0, by, 30.0, 30.0);
    inspectorBtnRect = NSMakeRect(w - 82.0, by, 30.0, 30.0);
    pauseBtnRect = NSMakeRect(w - 172.0, by, 82.0, 30.0);
    CGFloat segW = 246.0;
    segRect = NSMakeRect(NSMinX(pauseBtnRect) - segW - 10.0, by, segW, 30.0);
}

- (BOOL)ownsHeaderPoint:(NSPoint)p {
    [self computeHeaderGeometry];
    return NSPointInRect(p, segRect) ||
           NSPointInRect(p, pauseBtnRect) ||
           NSPointInRect(p, inspectorBtnRect) ||
           NSPointInRect(p, refreshBtnRect);
}

- (CGFloat)tableTopY {
    CGFloat hh = laHeaderHeight();
    CGFloat bannerOff = [[controller bannerText] length] ? kBannerH : 0.0;
    if ([controller viewMode] == LAViewOverview) {
        return hh + bannerOff + kOverviewMetricsH + kTableToolbarH + kTableHeaderH;
    }
    return hh + bannerOff + kTableToolbarH + kTableHeaderH;
}

- (CGFloat)tableWidth {
    CGFloat w = NSWidth([self bounds]);
    BOOL showInsp = [controller isInspectorVisible] && w >= 860.0;
    return showInsp ? (w - kInspectorW) : w;
}

- (void)drawOverviewCardsAtY:(CGFloat)topY width:(CGFloat)w {
    LAProcSampler *s = [controller sampler];
    CGFloat pad = 16.0;
    CGFloat gap = 14.0;
    CGFloat cardH = kOverviewMetricsH - 20.0;
    CGFloat innerW = w - pad * 2.0 - gap * 2.0;
    CGFloat cpuW = floor(innerW * 0.39);
    CGFloat memW = floor(innerW * 0.35);
    CGFloat sysW = innerW - cpuW - memW;

    // 1. CPU Card (TimeMon Ring + Live Stacked Chart)
    NSRect cpuCard = NSMakeRect(pad, topY + 12.0, cpuW, cardH);
    LMFill(cpuCard, kWhite, 12.0);
    drawStrokeRect(cpuCard, 12.0, kHair, 1.0);
    LMLabel(@"CPU ACTIVITY", NSMinX(cpuCard) + 16.0, NSMinY(cpuCard) + 12.0, 140.0, 10.5, YES, kSubtle);
    drawRightAligned([NSString stringWithFormat:@"%lu cores", (unsigned long)[s coreCount]],
                     NSMakeRect(NSMaxX(cpuCard) - 90.0, NSMinY(cpuCard) + 11.0, 74.0, 16.0), 10.5, YES, kMuted);

    NSPoint ringCenter = NSMakePoint(NSMinX(cpuCard) + 62.0, NSMinY(cpuCard) + 84.0);
    drawTimeMonRing(ringCenter, 39.0, 10.0,
                    [s cpuUserPercent], [s cpuSystemPercent], [s cpuIOWaitPercent], [s cpuTotalPercent]);

    NSRect chartR = NSMakeRect(NSMinX(cpuCard) + 118.0, NSMinY(cpuCard) + 34.0,
                               MAX(80.0, NSWidth(cpuCard) - 134.0), 84.0);
    drawChartFrame(chartR, NO);
    drawAreaSeries(chartR, [s historyCpuTotal], [s historyCount], kBlue, 0.16, YES);
    drawAreaSeries(chartR, [s historyCpuSys], [s historyCount], kAmber, 0.22, YES);
    drawAreaSeries(chartR, [s historyCpuIO], [s historyCount], kPurple, 0.22, NO);

    CGFloat legY = NSMaxY(cpuCard) - 27.0;
    drawDotLegend(NSMinX(cpuCard) + 16.0, legY, kBlue,
                  [NSString stringWithFormat:@"User %.1f%%", [s cpuUserPercent]]);
    drawDotLegend(NSMinX(cpuCard) + 112.0, legY, kAmber,
                  [NSString stringWithFormat:@"Sys %.1f%%", [s cpuSystemPercent]]);
    if (NSWidth(cpuCard) >= 310.0) {
        drawDotLegend(NSMinX(cpuCard) + 202.0, legY, kPurple,
                      [NSString stringWithFormat:@"I/O %.1f%%", [s cpuIOWaitPercent]]);
    }

    // 2. Memory Card
    NSRect memCard = NSMakeRect(NSMaxX(cpuCard) + gap, topY + 12.0, memW, cardH);
    LMFill(memCard, kWhite, 12.0);
    drawStrokeRect(memCard, 12.0, kHair, 1.0);
    LMLabel(@"MEMORY & SWAP", NSMinX(memCard) + 16.0, NSMinY(memCard) + 12.0, 140.0, 10.5, YES, kSubtle);
    drawRightAligned([NSString stringWithFormat:@"%.1f%%", [s memUsedPercent]],
                     NSMakeRect(NSMaxX(memCard) - 76.0, NSMinY(memCard) + 10.0, 60.0, 18.0), 13.0, YES, kGreen);

    NSString *memReadout = [NSString stringWithFormat:@"%@ / %@",
        [LAProcSampler formatBytes:[s memUsedBytes]],
        [LAProcSampler formatBytes:[s memTotalBytes]]];
    LMLabel(memReadout, NSMinX(memCard) + 16.0, NSMinY(memCard) + 30.0, NSWidth(memCard) - 32.0, 13.5, YES, kInk);

    // Segmented RAM bar (Used + Buffers/Cache)
    NSRect barR = NSMakeRect(NSMinX(memCard) + 16.0, NSMinY(memCard) + 54.0, NSWidth(memCard) - 32.0, 10.0);
    LMFill(barR, kTrack, 5.0);
    if ([s memTotalBytes] > 0) {
        CGFloat usedW = NSWidth(barR) * (CGFloat)((double)[s memUsedBytes] / (double)[s memTotalBytes]);
        unsigned long long cacheTotal = [s memCachedBytes] + [s memBuffersBytes] + [s memReclaimableBytes];
        CGFloat cacheW = NSWidth(barR) * (CGFloat)((double)cacheTotal / (double)[s memTotalBytes]);
        if (usedW + cacheW > NSWidth(barR)) cacheW = MAX(0.0, NSWidth(barR) - usedW);
        if (cacheW > 1.0) {
            LMFill(NSMakeRect(NSMinX(barR) + usedW, NSMinY(barR), cacheW, NSHeight(barR)), 0x9bc4f7, 4.0);
        }
        if (usedW > 1.0) {
            LMFill(NSMakeRect(NSMinX(barR), NSMinY(barR), MAX(6.0, usedW), NSHeight(barR)), kGreen, 5.0);
        }
    }

    NSRect memChartR = NSMakeRect(NSMinX(memCard) + 16.0, NSMinY(memCard) + 72.0, NSWidth(memCard) - 32.0, 62.0);
    drawChartFrame(memChartR, NO);
    drawAreaSeries(memChartR, [s historyMemPercent], [s historyCount], kGreen, 0.18, YES);

    unsigned long long cached = [s memCachedBytes] + [s memBuffersBytes];
    NSString *memSub = [NSString stringWithFormat:@"Cache %@ · Swap %@ / %@",
        [LAProcSampler formatBytes:cached],
        [LAProcSampler formatBytes:[s swapUsedBytes]],
        [LAProcSampler formatBytes:[s swapTotalBytes]]];
    LMLabel(memSub, NSMinX(memCard) + 16.0, NSMaxY(memCard) - 27.0, NSWidth(memCard) - 32.0, 11.0, NO, kMuted);

    // 3. System & Tasks Card
    NSRect sysCard = NSMakeRect(NSMaxX(memCard) + gap, topY + 12.0, sysW, cardH);
    LMFill(sysCard, kWhite, 12.0);
    drawStrokeRect(sysCard, 12.0, kHair, 1.0);
    LMLabel(@"SYSTEM & TASKS", NSMinX(sysCard) + 16.0, NSMinY(sysCard) + 12.0, 140.0, 10.5, YES, kSubtle);

    CGFloat sx = NSMinX(sysCard) + 16.0;
    CGFloat sw = NSWidth(sysCard) - 32.0;
    CGFloat sy = NSMinY(sysCard) + 34.0;

    NSArray *sKeys = [NSArray arrayWithObjects:@"Tasks", @"Load Avg", @"Uptime", @"Host", @"Kernel", nil];
    NSArray *sVals = [NSArray arrayWithObjects:
        [NSString stringWithFormat:@"%lu (%lu run · %lu thr)",
            (unsigned long)[s totalProcesses], (unsigned long)[s runningProcesses], (unsigned long)[s totalThreads]],
        [NSString stringWithFormat:@"%.2f  %.2f  %.2f", [s load1], [s load5], [s load15]],
        [LAProcSampler formatUptime:[s uptimeSeconds]],
        [s hostname] ?: @"localhost",
        [s kernelRelease] ?: @"Linux", nil];

    for (NSUInteger i = 0; i < [sKeys count]; i++) {
        LMLabel([sKeys objectAtIndex:i], sx, sy, 66.0, 11.0, YES, kMuted);
        LMLabel([sVals objectAtIndex:i], sx + 68.0, sy, MAX(40.0, sw - 68.0), 11.5, (i == 0), kInk);
        sy += 26.0;
    }
}

- (void)drawRect:(NSRect)dirty {
    [self computeHeaderGeometry];
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    CGFloat hh = laHeaderHeight();

    LMFill(b, kCanvasBg, 0);
    LMFill(NSMakeRect(0, 0, w, hh), kHeaderBg, 0);
    LMLine(0, hh - 0.5, w, hh - 0.5, kHair, 1.0);

    // Standalone app branding
    if (!LMHeaderClass()) {
        NSRect badge = NSMakeRect(14.0, floor((hh - 28.0) / 2.0), 28.0, 28.0);
        LMFill(badge, kBlue, 8.0);
        // Heartbeat / pulse line inside badge
        NSBezierPath *pulse = [NSBezierPath bezierPath];
        [pulse setLineWidth:1.8];
        [pulse setLineCapStyle:NSRoundLineCapStyle];
        [pulse setLineJoinStyle:NSRoundLineJoinStyle];
        CGFloat bx = NSMinX(badge), by = NSMinY(badge);
        [pulse moveToPoint:NSMakePoint(bx + 5.0, by + 15.0)];
        [pulse lineToPoint:NSMakePoint(bx + 10.0, by + 15.0)];
        [pulse lineToPoint:NSMakePoint(bx + 13.0, by + 8.0)];
        [pulse lineToPoint:NSMakePoint(bx + 16.5, by + 20.5)];
        [pulse lineToPoint:NSMakePoint(bx + 19.5, by + 14.0)];
        [pulse lineToPoint:NSMakePoint(bx + 23.0, by + 14.0)];
        [LMColor(kWhite) setStroke];
        [pulse stroke];
        LMLabel(@"Activity Monitor", 50.0, floor((hh - 18.0) / 2.0), 140.0, 14.5, YES, kInk);
    }

    // Header Segmented Tabs: Overview | Processes | Resources
    LMFill(segRect, 0xe8edf6, 8.0);
    drawStrokeRect(segRect, 8.0, kHair, 1.0);
    static NSString *const tabTitles[3] = {@"Overview", @"Processes", @"Resources"};
    CGFloat segW = NSWidth(segRect) / 3.0;
    LAViewMode activeMode = [controller viewMode];
    for (int i = 0; i < 3; i++) {
        NSRect tr = NSMakeRect(NSMinX(segRect) + i * segW + 2.0,
                               NSMinY(segRect) + 2.0,
                               segW - 4.0,
                               NSHeight(segRect) - 4.0);
        BOOL sel = ((int)activeMode == i);
        if (sel) {
            LMFill(tr, kWhite, 6.0);
            drawStrokeRect(tr, 6.0, 0xd0d9ea, 1.0);
        }
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(12.0, sel), NSFontAttributeName,
            LMColor(sel ? kBlue : kMuted), NSForegroundColorAttributeName, nil];
        NSSize ts = [tabTitles[i] sizeWithAttributes:attrs];
        [tabTitles[i] drawAtPoint:NSMakePoint(NSMidX(tr) - ts.width / 2.0,
                                              NSMidY(tr) - ts.height / 2.0 - 0.5)
                   withAttributes:attrs];
    }

    // Live / Paused Toggle Pill
    BOOL isPaused = [controller isPaused];
    LMFill(pauseBtnRect, isPaused ? kAmberSoft : kGreenSoft, 8.0);
    drawStrokeRect(pauseBtnRect, 8.0, isPaused ? 0xf2cfa0 : 0xb3e2ca, 1.0);
    NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:
        NSMakeRect(NSMinX(pauseBtnRect) + 11.0, NSMidY(pauseBtnRect) - 3.5, 7.0, 7.0)];
    [LMColor(isPaused ? kAmber : kGreen) setFill];
    [dot fill];
    LMLabel(isPaused ? @"Paused" : @"Live",
            NSMinX(pauseBtnRect) + 24.0, NSMinY(pauseBtnRect) + 7.0, 52.0, 12.0, YES,
            isPaused ? kAmber : kGreen);

    // Inspector Toggle Button
    BOOL inspOn = [controller isInspectorVisible];
    LMFill(inspectorBtnRect, inspOn ? kBlueSoft : kWhite, 8.0);
    drawStrokeRect(inspectorBtnRect, 8.0, inspOn ? kBlueBorder : kHair, 1.0);
    drawInspectorGlyph(NSMinX(inspectorBtnRect) + 7.0, NSMinY(inspectorBtnRect) + 7.0,
                       inspOn ? (LMIsDark() ? kWhite : kBlue) : kMuted);

    // Refresh Button
    LMFill(refreshBtnRect, kWhite, 8.0);
    drawStrokeRect(refreshBtnRect, 8.0, kHair, 1.0);
    drawRefreshGlyph(NSMinX(refreshBtnRect) + 7.0, NSMinY(refreshBtnRect) + 7.0, kMuted);

    // Optional Banner
    CGFloat contentTop = hh;
    dismissBannerRect = NSZeroRect;
    NSString *banner = [controller bannerText];
    if ([banner length]) {
        BOOL isErr = [controller bannerIsError];
        int bgHex = isErr ? kRedSoft : kGreenSoft;
        int lineHex = isErr ? kRedBorder : 0xb8e6cf;
        int fgHex = isErr ? kRed : kGreen;
        NSRect br = NSMakeRect(0, hh, w, kBannerH);
        LMFill(br, bgHex, 0);
        LMLine(0, NSMaxY(br) - 0.5, w, NSMaxY(br) - 0.5, lineHex, 1.0);
        LMLabel(banner, 16.0, hh + 8.5, w - 104.0, 12.0, YES, fgHex);
        dismissBannerRect = NSMakeRect(w - 78.0, hh + 4.0, 64.0, 25.0);
        LMFill(dismissBannerRect, kWhite, 6.0);
        drawStrokeRect(dismissBannerRect, 6.0, lineHex, 1.0);
        LMLabel(@"Dismiss", NSMinX(dismissBannerRect) + 10.0, NSMinY(dismissBannerRect) + 4.5, 48.0, 11.0, YES, fgHex);
        contentTop += kBannerH;
    }

    if (activeMode == LAViewResources) {
        return; // Resources scroll view owns the stage below header
    }

    // Overview Top Metrics Row
    CGFloat tableAreaTop = contentTop;
    if (activeMode == LAViewOverview) {
        [self drawOverviewCardsAtY:contentTop width:w];
        tableAreaTop += kOverviewMetricsH;
    }

    CGFloat tw = [self tableWidth];

    // Table Toolbar (Scope filter pills + process count)
    NSRect tbR = NSMakeRect(0, tableAreaTop, tw, kTableToolbarH);
    LMFill(tbR, kCanvasBg, 0);
    LMLine(0, tableAreaTop + 0.5, tw, tableAreaTop + 0.5, kHairSoft, 1.0);

    static NSString *const scopeLabels[3] = {@"All Processes", @"My Processes", @"Active"};
    LAProcessScope curScope = [controller scopeFilter];
    CGFloat sx = 16.0;
    for (int i = 0; i < 3; i++) {
        NSDictionary *sa = [NSDictionary dictionaryWithObject:LMFont(11.5, YES) forKey:NSFontAttributeName];
        CGFloat sw = ceil([scopeLabels[i] sizeWithAttributes:sa].width) + 22.0;
        scopeRects[i] = NSMakeRect(sx, tableAreaTop + 8.0, sw, 26.0);
        BOOL sel = ((int)curScope == i);
        LMFill(scopeRects[i], sel ? kBlueSoft : kWhite, 13.0);
        drawStrokeRect(scopeRects[i], 13.0, sel ? kBlueBorder : kHair, 1.0);
        LMLabel(scopeLabels[i], sx + 11.0, tableAreaTop + 13.0, sw - 18.0, 11.5, YES,
                sel ? (LMIsDark() ? kWhite : kBlueDark) : kMuted);
        sx += sw + 8.0;
    }

    NSString *countStr = [NSString stringWithFormat:@"%lu of %lu processes · %.1fs interval",
        (unsigned long)[[controller visibleProcesses] count],
        (unsigned long)[[controller sampler] totalProcesses],
        [controller refreshInterval]];
    drawRightAligned(countStr, NSMakeRect(sx + 8.0, tableAreaTop + 13.0, MAX(60.0, tw - sx - 24.0), 18.0),
                     11.5, NO, kMuted);

    // Table Column Header Bar
    CGFloat hdrY = tableAreaTop + kTableToolbarH;
    tableHeaderRect = NSMakeRect(0, hdrY, tw, kTableHeaderH);
    LMFill(tableHeaderRect, kHeaderBg, 0);
    LMLine(0, hdrY + 0.5, tw, hdrY + 0.5, kHair, 1.0);
    LMLine(0, hdrY + kTableHeaderH - 0.5, tw, hdrY + kTableHeaderH - 0.5, kHair, 1.0);

    LAColSpec cols[7];
    int nCols = computeTableColumns(tw, cols);
    LASortColumn activeSort = [controller sortColumn];
    BOOL asc = [controller sortAscending];

    for (int i = 0; i < nCols; i++) {
        NSString *lbl = [NSString stringWithUTF8String:cols[i].title];
        BOOL isSort = (cols[i].sortCol == activeSort);
        if (isSort) {
            lbl = [lbl stringByAppendingString:(asc ? @" ▲" : @" ▼")];
        }
        NSRect cr = NSMakeRect(cols[i].x, hdrY + 7.0, cols[i].w, 18.0);
        if (cols[i].rightAlign) {
            drawRightAligned(lbl, cr, 11.0, YES, isSort ? kBlue : kMuted);
        } else {
            LMLabel(lbl, NSMinX(cr), NSMinY(cr), NSWidth(cr), 11.0, YES, isSort ? kBlue : kMuted);
        }
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    [self computeHeaderGeometry];

    if (NSPointInRect(p, segRect)) {
        CGFloat idx = floor((p.x - NSMinX(segRect)) / (NSWidth(segRect) / 3.0));
        if (idx >= 0 && idx < 3) [controller selectViewMode:(LAViewMode)(int)idx];
        return;
    }
    if (NSPointInRect(p, pauseBtnRect)) { [controller togglePause:self]; return; }
    if (NSPointInRect(p, inspectorBtnRect)) { [controller toggleInspector:self]; return; }
    if (NSPointInRect(p, refreshBtnRect)) { [controller refreshNow:self]; return; }
    if (!NSIsEmptyRect(dismissBannerRect) && NSPointInRect(p, dismissBannerRect)) {
        [controller dismissBanner:self];
        return;
    }
    if ([controller viewMode] != LAViewResources) {
        for (int i = 0; i < 3; i++) {
            if (NSPointInRect(p, scopeRects[i])) {
                [controller selectScopeFilter:(LAProcessScope)i];
                return;
            }
        }
        if (NSPointInRect(p, tableHeaderRect)) {
            LAColSpec cols[7];
            int nCols = computeTableColumns([self tableWidth], cols);
            for (int i = 0; i < nCols; i++) {
                if (p.x >= cols[i].x && p.x <= cols[i].x + cols[i].w + 8.0) {
                    [controller toggleSortByColumn:cols[i].sortCol];
                    return;
                }
            }
        }
    }
    [super mouseDown:event];
}

@end

// ============================================================================
// LAProcessTableView (Scrollable live /proc process rows)
// ============================================================================

@interface LAProcessTableView : NSView {
    LAActivityController *controller;
}
- (id)initWithFrame:(NSRect)frame controller:(LAActivityController *)ctrl;
- (void)syncHeightForWidth:(CGFloat)width;
@end

@implementation LAProcessTableView

- (id)initWithFrame:(NSRect)frame controller:(LAActivityController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)syncHeightForWidth:(CGFloat)width {
    NSUInteger n = [[controller visibleProcesses] count];
    CGFloat minH = [self superview] ? NSHeight([[self superview] bounds]) : 200.0;
    CGFloat h = MAX(minH, (CGFloat)n * kProcessRowH + 8.0);
    NSRect cur = [self frame];
    if (fabs(NSWidth(cur) - width) > 0.5 || fabs(NSHeight(cur) - h) > 0.5) {
        [self setFrame:NSMakeRect(0, 0, width, h)];
    }
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    LMFill(b, kWhite, 0);

    NSArray *procs = [controller visibleProcesses];
    if ([procs count] == 0) {
        LMLabel(@"No matching processes", 20.0, 24.0, w - 40.0, 14.0, YES, kInk);
        LMLabel(@"Adjust your filter text or process scope above.", 20.0, 46.0, w - 40.0, 12.0, NO, kMuted);
        return;
    }

    LAColSpec cols[7];
    computeTableColumns(w, cols);
    int selPid = [controller selectedPID];
    BOOL dark = LMIsDark();

    NSInteger firstRow = MAX(0, (NSInteger)floor(NSMinY(dirty) / kProcessRowH) - 1);
    NSInteger lastRow = MIN((NSInteger)[procs count] - 1, (NSInteger)ceil(NSMaxY(dirty) / kProcessRowH) + 1);

    for (NSInteger i = firstRow; i <= lastRow; i++) {
        LAProcessEntry *p = [procs objectAtIndex:(NSUInteger)i];
        BOOL sel = ([p pid] == selPid);
        NSRect rowR = NSMakeRect(0, i * kProcessRowH, w, kProcessRowH);
        if (sel) {
            LMFill(NSInsetRect(rowR, 4.0, 1.5), kBlueSoft, 6.0);
            drawStrokeRect(NSInsetRect(rowR, 4.0, 1.5), 6.0, kBlueBorder, 1.0);
        } else if (i % 2 == 1) {
            LMFill(rowR, kStripeBg, 0);
        }

        CGFloat ty = NSMinY(rowR) + 7.5;
        NSColor *inkColor = sel ? (dark ? LMRawColor(0xffffff) : LMColor(kBlueDark)) : LMColorInk();
        NSColor *mutColor = sel ? (dark ? LMRawColor(0xe2eaff) : LMColor(kBlue)) : LMColorMuted();

        // State dot + Process name
        int dotHex = ([p stateChar] == 'R') ? kGreen :
                     (([p stateChar] == 'D') ? kAmber :
                     (([p stateChar] == 'Z' || [p stateChar] == 'T') ? kRed : 0x9aa8bf));
        NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:
            NSMakeRect(cols[0].x + 2.0, NSMidY(rowR) - 3.5, 7.0, 7.0)];
        if (sel && dark && dotHex == 0x9aa8bf) [LMRawColor(0xd0dcf5) setFill];
        else [LMColor(dotHex) setFill];
        [dot fill];

        drawLabelColor([p name], cols[0].x + 15.0, ty, cols[0].w - 18.0, 12.0,
                       sel || ([p stateChar] == 'R'), inkColor);
        drawRightAlignedColor([NSString stringWithFormat:@"%d", [p pid]],
                              NSMakeRect(cols[1].x, ty, cols[1].w, 18.0), 11.5, NO, mutColor);
        drawLabelColor([p user], cols[2].x, ty, cols[2].w - 4.0, 11.5, NO, mutColor);

        // CPU % with subtle micro-bar
        if ([p cpuPercent] >= 0.2) {
            CGFloat barMax = MIN(42.0, cols[3].w - 38.0);
            CGFloat barW = MAX(2.0, barMax * (CGFloat)MIN(1.0, [p cpuPercent] / 100.0));
            if (sel && dark) {
                [([p cpuPercent] >= 40.0 ? LMRawColor(0xfcd34d) : LMRawColor(0xdbeafe)) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cols[3].x, NSMidY(rowR) - 3.0, barW, 6.0)
                                                 xRadius:3.0 yRadius:3.0] fill];
            } else {
                LMFill(NSMakeRect(cols[3].x, NSMidY(rowR) - 3.0, barW, 6.0),
                       [p cpuPercent] >= 40.0 ? kAmber : kBlue, 3.0);
            }
        }
        NSColor *cpuColor = inkColor;
        if ([p cpuPercent] >= 40.0) {
            cpuColor = (sel && dark) ? LMRawColor(0xfcd34d) : LMColor(kAmber);
        } else if ([p cpuPercent] >= 5.0) {
            cpuColor = (sel && dark) ? LMRawColor(0xffffff) : LMColor(kBlue);
        }
        drawRightAlignedColor([NSString stringWithFormat:@"%.1f%%", [p cpuPercent]],
                              NSMakeRect(cols[3].x, ty, cols[3].w, 18.0), 11.5,
                              sel || ([p cpuPercent] >= 5.0), cpuColor);

        drawRightAlignedColor([LAProcSampler formatBytes:[p rssBytes]],
                              NSMakeRect(cols[4].x, ty, cols[4].w, 18.0), 11.5, NO, inkColor);
        drawRightAlignedColor([NSString stringWithFormat:@"%ld", (long)[p threads]],
                              NSMakeRect(cols[5].x, ty, cols[5].w, 18.0), 11.5, NO, mutColor);
        drawRightAlignedColor([p formattedCPUTime],
                              NSMakeRect(cols[6].x, ty, cols[6].w, 18.0), 11.5, NO, mutColor);
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = (NSInteger)floor(p.y / kProcessRowH);
    NSArray *procs = [controller visibleProcesses];
    if (idx < 0 || idx >= (NSInteger)[procs count]) return;
    LAProcessEntry *entry = [procs objectAtIndex:(NSUInteger)idx];
    [controller selectProcessPID:[entry pid]];
}

@end

// ============================================================================
// LAResourcesStageView (Detailed CPU, Per-Core Grid & Memory/Swap Charts)
// ============================================================================

@interface LAResourcesStageView : NSView {
    LAActivityController *controller;
}
- (id)initWithFrame:(NSRect)frame controller:(LAActivityController *)ctrl;
- (void)syncHeightForWidth:(CGFloat)width;
@end

@implementation LAResourcesStageView

- (id)initWithFrame:(NSRect)frame controller:(LAActivityController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)syncHeightForWidth:(CGFloat)width {
    LAProcSampler *s = [controller sampler];
    NSUInteger cores = MAX((NSUInteger)1, [s coreCount]);
    NSUInteger cols = (width >= 900.0) ? 4 : 2;
    NSUInteger rows = (cores + cols - 1) / cols;
    CGFloat coreCardH = 56.0 + (CGFloat)rows * 40.0;
    CGFloat needed = 20.0 + 240.0 + 16.0 + coreCardH + 16.0 + 250.0 + 24.0;
    CGFloat minH = [self superview] ? NSHeight([[self superview] bounds]) : 400.0;
    CGFloat h = MAX(minH, needed);
    NSRect cur = [self frame];
    if (fabs(NSWidth(cur) - width) > 0.5 || fabs(NSHeight(cur) - h) > 0.5) {
        [self setFrame:NSMakeRect(0, 0, width, h)];
    }
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    LMFill(b, kCanvasBg, 0);

    LAProcSampler *s = [controller sampler];
    CGFloat pad = 20.0;
    CGFloat cardW = w - pad * 2.0;

    // 1. CPU History + TimeMon Breakdown Card
    NSRect cpuCard = NSMakeRect(pad, pad, cardW, 240.0);
    LMFill(cpuCard, kWhite, 12.0);
    drawStrokeRect(cpuCard, 12.0, kHair, 1.0);
    LMLabel(@"CPU UTILIZATION HISTORY", pad + 18.0, pad + 14.0, 220.0, 11.0, YES, kSubtle);
    LMLabel([s cpuModel], pad + 18.0, pad + 32.0, cardW - 220.0, 13.0, YES, kInk);

    NSPoint rc = NSMakePoint(pad + 82.0, pad + 132.0);
    drawTimeMonRing(rc, 50.0, 12.0,
                    [s cpuUserPercent], [s cpuSystemPercent], [s cpuIOWaitPercent], [s cpuTotalPercent]);

    NSRect cpuChart = NSMakeRect(pad + 160.0, pad + 58.0, MAX(180.0, cardW - 180.0), 136.0);
    drawChartFrame(cpuChart, YES);
    drawAreaSeries(cpuChart, [s historyCpuTotal], [s historyCount], kBlue, 0.16, YES);
    drawAreaSeries(cpuChart, [s historyCpuSys], [s historyCount], kAmber, 0.22, YES);
    drawAreaSeries(cpuChart, [s historyCpuIO], [s historyCount], kPurple, 0.22, NO);

    CGFloat ly = NSMaxY(cpuCard) - 28.0;
    drawDotLegend(pad + 160.0, ly, kBlue, [NSString stringWithFormat:@"User %.1f%%", [s cpuUserPercent]]);
    drawDotLegend(pad + 275.0, ly, kAmber, [NSString stringWithFormat:@"System %.1f%%", [s cpuSystemPercent]]);
    drawDotLegend(pad + 400.0, ly, kPurple, [NSString stringWithFormat:@"I/O Wait %.1f%%", [s cpuIOWaitPercent]]);
    drawDotLegend(pad + 530.0, ly, kTrack, [NSString stringWithFormat:@"Idle %.1f%%", [s cpuIdlePercent]]);

    // 2. Per-Core Utilization Grid
    NSUInteger cores = MAX((NSUInteger)1, [s coreCount]);
    NSUInteger cols = (w >= 900.0) ? 4 : 2;
    NSUInteger rows = (cores + cols - 1) / cols;
    CGFloat coreY = NSMaxY(cpuCard) + 16.0;
    CGFloat coreCardH = 56.0 + (CGFloat)rows * 40.0;
    NSRect coreCard = NSMakeRect(pad, coreY, cardW, coreCardH);
    LMFill(coreCard, kWhite, 12.0);
    drawStrokeRect(coreCard, 12.0, kHair, 1.0);
    LMLabel([NSString stringWithFormat:@"LOGICAL CORES (%lu)", (unsigned long)cores],
            pad + 18.0, coreY + 14.0, 220.0, 11.0, YES, kSubtle);

    CGFloat cellGap = 14.0;
    CGFloat cellW = (cardW - 36.0 - cellGap * (CGFloat)(cols - 1)) / (CGFloat)cols;
    for (NSUInteger i = 0; i < cores; i++) {
        NSUInteger c = i % cols;
        NSUInteger r = i / cols;
        CGFloat cx = pad + 18.0 + (CGFloat)c * (cellW + cellGap);
        CGFloat cy = coreY + 42.0 + (CGFloat)r * 40.0;
        double pct = [s corePercentAtIndex:i];
        LMLabel([NSString stringWithFormat:@"CPU %lu", (unsigned long)i], cx, cy, 60.0, 11.5, YES, kInk);
        drawRightAligned([NSString stringWithFormat:@"%.1f%%", pct],
                         NSMakeRect(cx + cellW - 56.0, cy, 56.0, 16.0), 11.5, YES,
                         pct >= 75.0 ? kAmber : kBlue);
        NSRect bar = NSMakeRect(cx, cy + 20.0, cellW, 8.0);
        LMFill(bar, kTrack, 4.0);
        CGFloat fillW = cellW * (CGFloat)(MAX(0.0, MIN(100.0, pct)) / 100.0);
        if (fillW > 1.0) {
            LMFill(NSMakeRect(cx, cy + 20.0, MAX(4.0, fillW), 8.0),
                   pct >= 75.0 ? kAmber : kBlue, 4.0);
        }
    }

    // 3. Memory & Swap Detailed Card
    CGFloat memY = NSMaxY(coreCard) + 16.0;
    NSRect memCard = NSMakeRect(pad, memY, cardW, 250.0);
    LMFill(memCard, kWhite, 12.0);
    drawStrokeRect(memCard, 12.0, kHair, 1.0);
    LMLabel(@"MEMORY & SWAP BREAKDOWN", pad + 18.0, memY + 14.0, 220.0, 11.0, YES, kSubtle);

    CGFloat leftW = floor((cardW - 54.0) * 0.56);
    NSRect memChart = NSMakeRect(pad + 18.0, memY + 42.0, leftW, 160.0);
    drawChartFrame(memChart, YES);
    drawAreaSeries(memChart, [s historyMemPercent], [s historyCount], kGreen, 0.18, YES);
    drawAreaSeries(memChart, [s historySwapPercent], [s historyCount], kPurple, 0.12, NO);

    drawDotLegend(pad + 18.0, NSMaxY(memCard) - 28.0, kGreen,
                  [NSString stringWithFormat:@"RAM %.1f%%", [s memUsedPercent]]);
    drawDotLegend(pad + 140.0, NSMaxY(memCard) - 28.0, kPurple,
                  [NSString stringWithFormat:@"Swap %.1f%%", [s swapUsedPercent]]);

    CGFloat rx = NSMaxX(memChart) + 22.0;
    CGFloat rw = cardW - leftW - 58.0;
    CGFloat ry = memY + 42.0;
    NSArray *mKeys = [NSArray arrayWithObjects:
        @"Total Memory", @"Used (Active)", @"Available", @"Page Cache",
        @"Buffers", @"Slab Reclaimable", @"Swap Used / Total", nil];
    NSArray *mVals = [NSArray arrayWithObjects:
        [LAProcSampler formatBytes:[s memTotalBytes]],
        [LAProcSampler formatBytes:[s memUsedBytes]],
        [LAProcSampler formatBytes:[s memAvailableBytes]],
        [LAProcSampler formatBytes:[s memCachedBytes]],
        [LAProcSampler formatBytes:[s memBuffersBytes]],
        [LAProcSampler formatBytes:[s memReclaimableBytes]],
        [NSString stringWithFormat:@"%@ / %@",
            [LAProcSampler formatBytes:[s swapUsedBytes]],
            [LAProcSampler formatBytes:[s swapTotalBytes]]], nil];

    for (NSUInteger i = 0; i < [mKeys count]; i++) {
        LMLabel([mKeys objectAtIndex:i], rx, ry, 128.0, 11.5, YES, kMuted);
        drawRightAligned([mVals objectAtIndex:i], NSMakeRect(rx + 128.0, ry, MAX(60.0, rw - 128.0), 18.0),
                         12.0, (i == 1), kInk);
        if (i + 1 < [mKeys count]) {
            LMLine(rx, ry + 21.0, rx + rw, ry + 21.0, kHairSoft, 1.0);
        }
        ry += 27.0;
    }
}

@end

// ============================================================================
// LAActivityController
// ============================================================================

@interface LAActivityController (Private)
- (void)rebuildProcessList;
- (void)applyAppearanceColors;
@end

@implementation LAActivityController

- (id)init {
    self = [super init];
    if (!self) return nil;
    viewMode = LAViewOverview;
    scopeFilter = LAFilterAll;
    sortColumn = LASortByCPU;
    sortAscending = NO;
    inspectorVisible = YES;
    refreshInterval = 1.0;
    searchQuery = [@"" copy];
    visibleProcesses = [[NSArray alloc] init];
    selectedPID = -1;
    return self;
}

- (void)dealloc {
    [refreshTimer invalidate];
    [refreshTimer release];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [fieldEditor release];
    [sampler release];
    [window release];
    [searchQuery release];
    [visibleProcesses release];
    [selectedDetail release];
    [bannerText release];
    [startupView release];
    [super dealloc];
}

- (void)parseLaunchArguments {
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    for (NSUInteger i = 1; i + 1 < [args count]; i++) {
        NSString *arg = [args objectAtIndex:i];
        NSString *val = [args objectAtIndex:i + 1];
        if ([arg isEqualToString:@"-View"]) {
            [startupView release];
            startupView = [[val lowercaseString] copy];
            i++;
        } else if ([arg isEqualToString:@"-Interval"]) {
            double sec = [val doubleValue];
            if (sec >= 0.25 && sec <= 10.0) refreshInterval = sec;
            i++;
        }
    }
}

- (void)loadLumenTheme {
    GSTheme *current = [GSTheme theme];
    if (current && [NSStringFromClass([current class]) isEqualToString:@"LumenTheme"]) {
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *bundleParent = [[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent];
    NSString *grandParent = [bundleParent stringByDeletingLastPathComponent];
    NSArray *candidates = [NSArray arrayWithObjects:
        [[NSUserDefaults standardUserDefaults] stringForKey:@"GSTheme"] ?: @"",
        @"/work/build/Lumen.theme",
        @"/theme/Lumen.theme",
        [bundleParent stringByAppendingPathComponent:@"Lumen.theme"],
        [grandParent stringByAppendingPathComponent:@"Lumen.theme"],
        nil];
    for (NSString *path in candidates) {
        if (![path length] || ![fm fileExistsAtPath:path]) continue;
        GSTheme *t = [GSTheme loadThemeNamed:path];
        if (t && [NSStringFromClass([t class]) isEqualToString:@"LumenTheme"]) {
            [GSTheme setTheme:t];
            break;
        }
    }
}

- (NSMenuItem *)addMenuItem:(NSMenu *)menu
                      title:(NSString *)title
                     action:(SEL)action
                     target:(id)target
                        key:(NSString *)key {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:key ?: @""];
    if (target) [item setTarget:target];
    return item;
}

- (void)installMainMenu {
    NSMenu *mainMenu = [[[NSMenu alloc] initWithTitle:@"Activity Monitor"] autorelease];

    NSMenu *appMenu = [[[NSMenu alloc] initWithTitle:@"Activity Monitor"] autorelease];
    [[mainMenu addItemWithTitle:@"Activity Monitor" action:NULL keyEquivalent:@""] setSubmenu:appMenu];
    [self addMenuItem:appMenu title:@"Refresh Now" action:@selector(refreshNow:) target:self key:@"r"];
    [self addMenuItem:appMenu title:@"Pause / Resume Live Updates" action:@selector(togglePause:) target:self key:@"p"];
    [appMenu addItem:[NSMenuItem separatorItem]];

    NSMenu *freqMenu = [[[NSMenu alloc] initWithTitle:@"Update Frequency"] autorelease];
    [[appMenu addItemWithTitle:@"Update Frequency" action:NULL keyEquivalent:@""] setSubmenu:freqMenu];
    NSMenuItem *f1 = [self addMenuItem:freqMenu title:@"Fast (0.5 s)" action:@selector(menuSetFrequency:) target:self key:@""];
    [f1 setTag:500];
    NSMenuItem *f2 = [self addMenuItem:freqMenu title:@"Normal (1.0 s)" action:@selector(menuSetFrequency:) target:self key:@""];
    [f2 setTag:1000];
    NSMenuItem *f3 = [self addMenuItem:freqMenu title:@"Relaxed (2.0 s)" action:@selector(menuSetFrequency:) target:self key:@""];
    [f3 setTag:2000];
    NSMenuItem *f4 = [self addMenuItem:freqMenu title:@"Slow (5.0 s)" action:@selector(menuSetFrequency:) target:self key:@""];
    [f4 setTag:5000];

    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:appMenu title:@"Quit Activity Monitor" action:@selector(terminate:) target:NSApp key:@"q"];

    NSMenu *editMenu = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [[mainMenu addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""] setSubmenu:editMenu];
    [self addMenuItem:editMenu title:@"Filter Processes…" action:@selector(focusSearch:) target:self key:@"f"];
    [self addMenuItem:editMenu title:@"Clear Filter" action:@selector(clearFilter:) target:self key:@""];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:editMenu title:@"Copy Process Summary" action:@selector(copySelectedProcessSummary:) target:self key:@""];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];

    NSMenu *procMenu = [[[NSMenu alloc] initWithTitle:@"Process"] autorelease];
    [[mainMenu addItemWithTitle:@"Process" action:NULL keyEquivalent:@""] setSubmenu:procMenu];
    [self addMenuItem:procMenu title:@"Quit Process…" action:@selector(requestQuitSelectedProcess:) target:self key:@"k"];
    [self addMenuItem:procMenu title:@"Force Quit Process…" action:@selector(requestForceQuitSelectedProcess:) target:self key:@""];

    NSMenu *viewMenu = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    [[mainMenu addItemWithTitle:@"View" action:NULL keyEquivalent:@""] setSubmenu:viewMenu];
    NSMenuItem *v1 = [self addMenuItem:viewMenu title:@"Overview" action:@selector(menuSelectView:) target:self key:@"1"];
    [v1 setTag:LAViewOverview];
    NSMenuItem *v2 = [self addMenuItem:viewMenu title:@"Processes" action:@selector(menuSelectView:) target:self key:@"2"];
    [v2 setTag:LAViewProcesses];
    NSMenuItem *v3 = [self addMenuItem:viewMenu title:@"Resources" action:@selector(menuSelectView:) target:self key:@"3"];
    [v3 setTag:LAViewResources];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:viewMenu title:@"Toggle Process Inspector" action:@selector(toggleInspector:) target:self key:@"i"];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *s1 = [self addMenuItem:viewMenu title:@"Sort by CPU %" action:@selector(menuSortColumn:) target:self key:@""];
    [s1 setTag:LASortByCPU];
    NSMenuItem *s2 = [self addMenuItem:viewMenu title:@"Sort by Memory" action:@selector(menuSortColumn:) target:self key:@""];
    [s2 setTag:LASortByMemory];
    NSMenuItem *s3 = [self addMenuItem:viewMenu title:@"Sort by PID" action:@selector(menuSortColumn:) target:self key:@""];
    [s3 setTag:LASortByPID];
    NSMenuItem *s4 = [self addMenuItem:viewMenu title:@"Sort by Name" action:@selector(menuSortColumn:) target:self key:@""];
    [s4 setTag:LASortByName];

    NSMenu *filterMenu = [[[NSMenu alloc] initWithTitle:@"Filter"] autorelease];
    [[mainMenu addItemWithTitle:@"Filter" action:NULL keyEquivalent:@""] setSubmenu:filterMenu];
    NSMenuItem *sc1 = [self addMenuItem:filterMenu title:@"All Processes" action:@selector(menuSelectScope:) target:self key:@""];
    [sc1 setTag:LAFilterAll];
    NSMenuItem *sc2 = [self addMenuItem:filterMenu title:@"My Processes" action:@selector(menuSelectScope:) target:self key:@""];
    [sc2 setTag:LAFilterMine];
    NSMenuItem *sc3 = [self addMenuItem:filterMenu title:@"Active Only" action:@selector(menuSelectScope:) target:self key:@""];
    [sc3 setTag:LAFilterActive];

    [NSApp setMainMenu:mainMenu];
}

- (void)rescheduleTimer {
    [refreshTimer invalidate];
    [refreshTimer release];
    refreshTimer = [[NSTimer scheduledTimerWithTimeInterval:refreshInterval
                                                     target:self
                                                   selector:@selector(timerTick:)
                                                   userInfo:nil
                                                    repeats:YES] retain];
}

- (void)startApplication {
    [self parseLaunchArguments];
    [self loadLumenTheme];
    if (getenv("LUMEN_DESKTOP") || getenv("LUMEN_ACTIVITY_MENU")) {
        [self installMainMenu];
    }

    sampler = [[LAProcSampler alloc] init];

    NSRect frame = NSMakeRect(0, 0, 1180, 740);
    LAActivityWindow *w = [[LAActivityWindow alloc] initWithContentRect:frame
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
          backing:NSBackingStoreBuffered
            defer:NO];
    [w setLAController:self];
    [w setDelegate:(id)self];
    [w setReleasedWhenClosed:NO];
    [w setMinSize:NSMakeSize(900, 500)];
    [w setTitle:@"Activity Monitor"];
    window = w;

    fieldEditor = [[LAFieldEditor alloc] initWithFrame:NSZeroRect];
    [fieldEditor setFieldEditor:YES];

    surface = [[[LAActivitySurfaceView alloc] initWithFrame:frame controller:self] autorelease];
    [window setContentView:surface];

    // Header Search Field
    searchField = [[[NSSearchField alloc] initWithFrame:NSMakeRect(260, 14, 220, 30)] autorelease];
    LASearchFieldCell *sfCell = [[[LASearchFieldCell alloc] initTextCell:@""] autorelease];
    [sfCell setEditable:YES];
    [sfCell setSelectable:YES];
    [sfCell setScrollable:YES];
    [sfCell setBezeled:YES];
    [sfCell setBezelStyle:NSTextFieldRoundedBezel];
    [sfCell setLAPlaceholder:@"Filter processes…"];
    [searchField setCell:sfCell];
    [searchField setFont:LMFont(12.5, NO)];
    [searchField setTarget:self];
    [searchField setAction:@selector(searchSubmitted:)];
    [surface addSubview:searchField];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(searchTextChanged:)
                                                 name:NSControlTextDidChangeNotification
                                               object:searchField];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(searchBeganEditing:)
                                                 name:NSControlTextDidBeginEditingNotification
                                               object:searchField];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(appearanceChanged:)
                                                 name:LMAppearanceDidChangeNotification
                                               object:nil];

    inspectorScroll = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [inspectorScroll setBorderType:NSNoBorder];
    [inspectorScroll setHasVerticalScroller:YES];
    [inspectorScroll setDrawsBackground:YES];
    [inspectorScroll setBackgroundColor:LMColorSurfaceBg()];
    [[inspectorScroll contentView] setDrawsBackground:YES];
    [[inspectorScroll contentView] setBackgroundColor:LMColorSurfaceBg()];
    [inspectorScroll setDocumentView:[[[LAInspectorView alloc] initWithController:self] autorelease]];
    [surface addSubview:inspectorScroll];

    // Process Table ScrollView
    processScroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(0, 320, 860, 400)] autorelease];
    [processScroll setBorderType:NSNoBorder];
    [processScroll setHasVerticalScroller:YES];
    [processScroll setHasHorizontalScroller:NO];
    [processScroll setAutohidesScrollers:NO];
    [processScroll setDrawsBackground:YES];
    [processScroll setBackgroundColor:LMColorSurfaceBg()];
    [[processScroll contentView] setDrawsBackground:YES];
    [[processScroll contentView] setBackgroundColor:LMColorSurfaceBg()];
    processTable = [[[LAProcessTableView alloc] initWithFrame:NSMakeRect(0, 0, 844, 400) controller:self] autorelease];
    [processScroll setDocumentView:processTable];
    [surface addSubview:processScroll];

    // Resources View ScrollView
    resourcesScroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(0, 59, 1180, 680)] autorelease];
    [resourcesScroll setBorderType:NSNoBorder];
    [resourcesScroll setHasVerticalScroller:YES];
    [resourcesScroll setHasHorizontalScroller:NO];
    [resourcesScroll setAutohidesScrollers:NO];
    [resourcesScroll setDrawsBackground:YES];
    [resourcesScroll setBackgroundColor:LMColorWindowBg()];
    [[resourcesScroll contentView] setDrawsBackground:YES];
    [[resourcesScroll contentView] setBackgroundColor:LMColorWindowBg()];
    resourcesView = [[[LAResourcesStageView alloc] initWithFrame:NSMakeRect(0, 0, 1164, 680) controller:self] autorelease];
    [resourcesScroll setDocumentView:resourcesView];
    [resourcesScroll setHidden:YES];
    [surface addSubview:resourcesScroll];

    // Attach unified desktop header below our controls
    if (LMHeaderClass()) {
        [LMHeaderClass() attachTo:surface title:@"Activity Monitor" menuX:232];
    }

    if ([startupView isEqualToString:@"processes"]) viewMode = LAViewProcesses;
    else if ([startupView isEqualToString:@"resources"]) viewMode = LAViewResources;

    [self applyAppearanceColors];
    [self rebuildProcessList];
    [self layoutMainWindow];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];

    [self rescheduleTimer];
    // Trigger an early second sample after 250ms so CPU% deltas are live immediately
    [self performSelector:@selector(refreshNow:) withObject:nil afterDelay:0.25];

    NSLog(@"LumenActivity: ready procs=%lu cores=%lu memTotal=%@",
          (unsigned long)[sampler totalProcesses],
          (unsigned long)[sampler coreCount],
          [LAProcSampler formatBytes:[sampler memTotalBytes]]);
}

- (void)layoutMainWindow {
    if (!surface || !searchField || !processScroll || !resourcesScroll || !processTable || !resourcesView) return;
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    CGFloat hh = laHeaderHeight();

    CGFloat leftMin = LMHeaderClass() ? 256.0 : 196.0;
    CGFloat rightBound = w - 172.0 - 246.0 - 20.0;
    CGFloat searchW = MAX(140.0, MIN(240.0, rightBound - leftMin));
    CGFloat searchX = MAX(leftMin, rightBound - searchW);
    [searchField setFrame:NSMakeRect(searchX, floor((hh - 30.0) / 2.0), searchW, 30.0)];

    CGFloat bannerOff = [bannerText length] ? kBannerH : 0.0;
    BOOL showRes = (viewMode == LAViewResources);
    [resourcesScroll setHidden:!showRes];
    [processScroll setHidden:showRes];
    [inspectorScroll setHidden:showRes || [surface tableWidth] >= w];
    [searchField setHidden:showRes];

    if (showRes) {
        [resourcesScroll setFrame:NSMakeRect(0, hh + bannerOff, w, MAX(120.0, h - hh - bannerOff))];
        [resourcesView syncHeightForWidth:MAX(400.0, NSWidth([resourcesScroll bounds]) - 16.0)];
    } else {
        CGFloat topY = [surface tableTopY];
        CGFloat tw = [surface tableWidth];
        [processScroll setFrame:NSMakeRect(0, topY, tw, MAX(100.0, h - topY))];
        CGFloat inspectorY = topY - kTableToolbarH - kTableHeaderH;
        CGFloat height = MAX(1, h - inspectorY);
        [inspectorScroll setFrame:NSMakeRect(tw, inspectorY, kInspectorW, height)];
        [inspectorScroll setHasVerticalScroller:height < 478];
        [[inspectorScroll documentView] setFrameSize:NSMakeSize([inspectorScroll contentSize].width, MAX(height, 478))];
        [processTable syncHeightForWidth:MAX(420.0, NSWidth([processScroll bounds]) - 16.0)];
    }

    [[inspectorScroll documentView] setNeedsDisplay:YES];
    [surface setNeedsDisplay:YES];
}

// ============================================================================
// Accessors & Updates
// ============================================================================

- (LAProcSampler *)sampler { return sampler; }
- (LAViewMode)viewMode { return viewMode; }
- (LAProcessScope)scopeFilter { return scopeFilter; }
- (LASortColumn)sortColumn { return sortColumn; }
- (BOOL)sortAscending { return sortAscending; }
- (BOOL)isPaused { return paused; }
- (BOOL)isInspectorVisible { return inspectorVisible; }
- (NSTimeInterval)refreshInterval { return refreshInterval; }
- (NSArray *)visibleProcesses { return visibleProcesses; }
- (int)selectedPID { return selectedPID; }
- (LAProcessDetail *)selectedDetail { return selectedDetail; }
- (NSString *)bannerText { return bannerText; }
- (BOOL)bannerIsError { return bannerIsError; }

- (BOOL)canSignalProcess:(LAProcessEntry *)entry reason:(NSString **)reasonOut {
    if (!entry) {
        if (reasonOut) *reasonOut = @"No process selected.";
        return NO;
    }
    int pid = [entry pid];
    if (pid <= 1) {
        if (reasonOut) *reasonOut = @"System init process cannot be terminated.";
        return NO;
    }
    if (pid == (int)getpid()) {
        if (reasonOut) *reasonOut = @"Use Activity Monitor → Quit to close this window.";
        return NO;
    }
    unsigned int myUid = [sampler currentUid];
    if (myUid != 0 && [entry uid] != myUid) {
        if (reasonOut) *reasonOut = [NSString stringWithFormat:@"Cannot signal %@ (PID %d): owned by %@.",
                                     [entry name], pid, [entry user]];
        return NO;
    }
    return YES;
}

- (void)showBanner:(NSString *)text isError:(BOOL)isError {
    [bannerText release];
    bannerText = [text copy];
    bannerIsError = isError;
    [self layoutMainWindow];
}

- (LAProcessEntry *)selectedProcess {
    for (LAProcessEntry *p in visibleProcesses) {
        if ([p pid] == selectedPID) return p;
    }
    for (LAProcessEntry *p in [sampler processes]) {
        if ([p pid] == selectedPID) return p;
    }
    return nil;
}

- (void)refreshSelectedDetail {
    [selectedDetail release];
    selectedDetail = (selectedPID > 0) ? [[sampler inspectDetailForPID:selectedPID] retain] : nil;
}

- (void)rebuildProcessList {
    NSArray *next = [sampler filteredProcessesWithScope:scopeFilter
                                                  query:searchQuery
                                                 sortBy:sortColumn
                                              ascending:sortAscending];
    [visibleProcesses release];
    visibleProcesses = [next retain];

    BOOL foundSelected = NO;
    for (LAProcessEntry *p in visibleProcesses) {
        if ([p pid] == selectedPID) {
            foundSelected = YES;
            break;
        }
    }
    if (!foundSelected && [visibleProcesses count] > 0) {
        selectedPID = [[visibleProcesses objectAtIndex:0] pid];
    }
    [self refreshSelectedDetail];

    [processTable syncHeightForWidth:MAX(420.0, NSWidth([processScroll bounds]) - 16.0)];
    [resourcesView syncHeightForWidth:MAX(400.0, NSWidth([resourcesScroll bounds]) - 16.0)];
    [[inspectorScroll documentView] setNeedsDisplay:YES];
    [surface setNeedsDisplay:YES];
}

- (void)timerTick:(NSTimer *)timer {
    if (paused) return;
    [self refreshNow:nil];
}

- (void)refreshNow:(id)sender {
    [sampler sampleNow];
    [self rebuildProcessList];
    if ([sampler sampleCount] <= 5 || ([sampler sampleCount] % 10) == 0) {
        NSLog(@"LumenActivity: sample=%lu cpu=%.1f%% mem=%.1f%% procs=%lu",
              (unsigned long)[sampler sampleCount],
              [sampler cpuTotalPercent],
              [sampler memUsedPercent],
              (unsigned long)[sampler totalProcesses]);
    }
}

- (void)selectViewMode:(LAViewMode)mode {
    viewMode = mode;
    [self layoutMainWindow];
    NSLog(@"LumenActivity: view=%d", (int)mode);
}

- (void)selectScopeFilter:(LAProcessScope)scope {
    scopeFilter = scope;
    [self rebuildProcessList];
    NSLog(@"LumenActivity: scope=%d visible=%lu", (int)scope, (unsigned long)[visibleProcesses count]);
}

- (void)toggleSortByColumn:(LASortColumn)column {
    if (sortColumn == column) {
        sortAscending = !sortAscending;
    } else {
        sortColumn = column;
        sortAscending = (column == LASortByName || column == LASortByUser || column == LASortByPID);
    }
    [self rebuildProcessList];
    NSLog(@"LumenActivity: sort=%d asc=%@", (int)sortColumn, sortAscending ? @"YES" : @"NO");
}

- (void)selectSortColumn:(LASortColumn)column ascending:(BOOL)asc {
    sortColumn = column;
    sortAscending = asc;
    [self rebuildProcessList];
}

- (void)selectProcessPID:(int)pid {
    selectedPID = pid;
    [self refreshSelectedDetail];
    [processTable setNeedsDisplay:YES];
    [[inspectorScroll documentView] setNeedsDisplay:YES];
    [surface setNeedsDisplay:YES];
    LAProcessEntry *p = [self selectedProcess];
    NSLog(@"LumenActivity: selected pid=%d name=%@", pid, [p name] ?: @"?");
}

- (void)selectRelativeProcess:(NSInteger)delta {
    if ([visibleProcesses count] == 0) return;
    NSInteger idx = 0;
    for (NSUInteger i = 0; i < [visibleProcesses count]; i++) {
        if ([[visibleProcesses objectAtIndex:i] pid] == selectedPID) {
            idx = (NSInteger)i;
            break;
        }
    }
    NSInteger next = idx + delta;
    if (next < 0) next = 0;
    if (next >= (NSInteger)[visibleProcesses count]) next = (NSInteger)[visibleProcesses count] - 1;
    LAProcessEntry *target = [visibleProcesses objectAtIndex:(NSUInteger)next];
    [self selectProcessPID:[target pid]];
    [processTable scrollRectToVisible:NSMakeRect(0, next * kProcessRowH, 10, kProcessRowH)];
}

- (void)toggleInspector:(id)sender {
    inspectorVisible = !inspectorVisible;
    [self layoutMainWindow];
    NSLog(@"LumenActivity: inspector=%@", inspectorVisible ? @"YES" : @"NO");
}

- (void)togglePause:(id)sender {
    paused = !paused;
    [[inspectorScroll documentView] setNeedsDisplay:YES];
    [surface setNeedsDisplay:YES];
    NSLog(@"LumenActivity: paused=%@", paused ? @"YES" : @"NO");
}

- (void)setUpdateInterval:(NSTimeInterval)seconds {
    refreshInterval = seconds;
    [self rescheduleTimer];
    [[inspectorScroll documentView] setNeedsDisplay:YES];
    [surface setNeedsDisplay:YES];
}

- (void)focusSearch:(id)sender {
    if (viewMode == LAViewResources) {
        [self selectViewMode:LAViewProcesses];
    }
    [window makeFirstResponder:searchField];
}

- (void)clearFilter:(id)sender {
    [searchQuery release];
    searchQuery = [@"" copy];
    [searchField setStringValue:@""];
    [self rebuildProcessList];
}

- (void)copySelectedProcessSummary:(id)sender {
    LAProcessEntry *p = [self selectedProcess];
    if (!p) return;
    NSString *summary = [NSString stringWithFormat:
        @"%@ (PID %d, PPID %d, User %@, State %@, CPU %.1f%%, RSS %@, Threads %ld): %@",
        [p name], [p pid], [p ppid], [p user], [p stateLabel],
        [p cpuPercent], [LAProcSampler formatBytes:[p rssBytes]],
        (long)[p threads], [p commandLine]];
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:summary forType:NSStringPboardType];
    [self showBanner:[NSString stringWithFormat:@"Copied summary for %@ (PID %d).", [p name], [p pid]] isError:NO];
}

- (void)confirmAndSignalSelectedProcess:(int)sig {
    LAProcessEntry *p = [self selectedProcess];
    NSString *reason = nil;
    if (![self canSignalProcess:p reason:&reason]) {
        NSLog(@"LumenActivity: signal-blocked pid=%d reason=%@", p ? [p pid] : -1, reason ?: @"protected");
        [self showBanner:(reason ?: @"Selected process cannot be terminated.") isError:YES];
        return;
    }

    int pid = [p pid];
    NSString *name = [[p name] copy];
    BOOL force = (sig == SIGKILL);

    NSAlert *alert = [[[NSAlert alloc] init] autorelease];
    [alert setAlertStyle:force ? NSCriticalAlertStyle : NSWarningAlertStyle];
    [alert setMessageText:[NSString stringWithFormat:@"%@ \"%@\" (PID %d)?",
                           force ? @"Force Quit" : @"Quit", name, pid]];
    [alert setInformativeText:force
        ? @"Terminates the process immediately (SIGKILL). Any unsaved changes will be lost."
        : @"Asks the process to exit cleanly (SIGTERM) so it can save open work."];

    BOOL confirmed = NO;
    if (force) {
        [alert addButtonWithTitle:@"Cancel"];
        [alert addButtonWithTitle:@"Force Quit"];
        confirmed = ([alert runModal] == NSAlertSecondButtonReturn);
    } else {
        [alert addButtonWithTitle:@"Quit"];
        [alert addButtonWithTitle:@"Cancel"];
        confirmed = ([alert runModal] == NSAlertFirstButtonReturn);
    }

    if (!confirmed) {
        NSLog(@"LumenActivity: signal-cancelled signal=%s pid=%d name=%@",
              force ? "SIGKILL" : "SIGTERM", pid, name);
        [name release];
        return;
    }

    if (kill((pid_t)pid, sig) == 0) {
        NSLog(@"LumenActivity: signal=%s pid=%d name=%@ ok=YES",
              force ? "SIGKILL" : "SIGTERM", pid, name);
        [self showBanner:[NSString stringWithFormat:@"%@ %@ (PID %d).",
                          force ? @"Force quit" : @"Sent Quit signal to", name, pid]
                 isError:NO];
        [self performSelector:@selector(refreshNow:) withObject:nil afterDelay:0.2];
    } else {
        int err = errno;
        NSLog(@"LumenActivity: signal=%s pid=%d name=%@ ok=NO errno=%d",
              force ? "SIGKILL" : "SIGTERM", pid, name, err);
        NSString *msg = (err == ESRCH)
            ? [NSString stringWithFormat:@"Process %@ (PID %d) has already exited.", name, pid]
            : (err == EPERM)
                ? [NSString stringWithFormat:@"Permission denied: cannot signal %@ (PID %d).", name, pid]
                : [NSString stringWithFormat:@"Failed to signal %@ (PID %d): %s.", name, pid, strerror(err)];
        [self showBanner:msg isError:YES];
        [self performSelector:@selector(refreshNow:) withObject:nil afterDelay:0.15];
    }
    [name release];
}

- (void)requestQuitSelectedProcess:(id)sender {
    [self confirmAndSignalSelectedProcess:SIGTERM];
}

- (void)requestForceQuitSelectedProcess:(id)sender {
    [self confirmAndSignalSelectedProcess:SIGKILL];
}

- (void)dismissBanner:(id)sender {
    [bannerText release];
    bannerText = nil;
    bannerIsError = NO;
    [self layoutMainWindow];
}

- (void)applyAppearanceColors {
    NSColor *ink = LMColorInk();
    NSColor *surfaceBg = LMColorSurfaceBg();
    NSColor *windowBg = LMColorWindowBg();

    if (searchField) {
        [searchField setDrawsBackground:YES];
        [searchField setBackgroundColor:surfaceBg];
        [searchField setTextColor:ink];
        [searchField setNeedsDisplay:YES];
    }
    if (fieldEditor) {
        [(LAFieldEditor *)fieldEditor applyThemeColors];
    }
    NSText *ed = [searchField currentEditor];
    if ([ed isKindOfClass:[NSTextView class]]) {
        NSTextView *tv = (NSTextView *)ed;
        [tv setDrawsBackground:YES];
        [tv setBackgroundColor:surfaceBg];
        [tv setTextColor:ink];
        [tv setInsertionPointColor:ink];
        [tv setNeedsDisplay:YES];
    }
    if (inspectorScroll) {
        [inspectorScroll setBackgroundColor:surfaceBg];
        [[inspectorScroll contentView] setBackgroundColor:surfaceBg];
    }
    if (processScroll) {
        [processScroll setBackgroundColor:surfaceBg];
        [[processScroll contentView] setBackgroundColor:surfaceBg];
    }
    if (resourcesScroll) {
        [resourcesScroll setBackgroundColor:windowBg];
        [[resourcesScroll contentView] setBackgroundColor:windowBg];
    }
    [surface setNeedsDisplay:YES];
    [processTable setNeedsDisplay:YES];
    [resourcesView setNeedsDisplay:YES];
    [[inspectorScroll documentView] setNeedsDisplay:YES];
    [window setViewsNeedDisplay:YES];
}

- (void)appearanceChanged:(NSNotification *)note {
    [self applyAppearanceColors];
}

- (id)windowWillReturnFieldEditor:(NSWindow *)sender toObject:(id)anObject {
    if (anObject == searchField) {
        LAFieldEditor *ed = (LAFieldEditor *)fieldEditor;
        [ed setFont:LMFont(12.5, NO)];
        [ed setPlaceholderText:@"Filter processes…"];
        [ed applyThemeColors];
        return ed;
    }
    return nil;
}

- (void)searchBeganEditing:(NSNotification *)note {
    NSText *ed = [searchField currentEditor];
    if ([ed isKindOfClass:[NSTextView class]]) {
        NSTextView *tv = (NSTextView *)ed;
        [tv setDrawsBackground:YES];
        [tv setBackgroundColor:LMColorSurfaceBg()];
        [tv setTextColor:LMColorInk()];
        [tv setInsertionPointColor:LMColorInk()];
        [tv setNeedsDisplay:YES];
    }
}

- (void)searchTextChanged:(NSNotification *)note {
    [searchQuery release];
    searchQuery = [[searchField stringValue] copy];
    [self rebuildProcessList];
    NSLog(@"LumenActivity: filter='%@' visible=%lu", searchQuery, (unsigned long)[visibleProcesses count]);
}

- (void)searchSubmitted:(id)sender {
    [searchQuery release];
    searchQuery = [[searchField stringValue] copy];
    [self rebuildProcessList];
}

- (void)menuSelectView:(NSMenuItem *)sender {
    [self selectViewMode:(LAViewMode)[sender tag]];
}

- (void)menuSelectScope:(NSMenuItem *)sender {
    [self selectScopeFilter:(LAProcessScope)[sender tag]];
}

- (void)menuSortColumn:(NSMenuItem *)sender {
    [self toggleSortByColumn:(LASortColumn)[sender tag]];
}

- (void)menuSetFrequency:(NSMenuItem *)sender {
    [self setUpdateInterval:(double)[sender tag] / 1000.0];
}

@end
