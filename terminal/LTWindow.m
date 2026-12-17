// SPDX-License-Identifier: GPL-2.0-or-later
#import "LTWindow.h"
#include <math.h>
#include <stdlib.h>

static NSString *ltWindowTitle(void) { return @"Lumen Terminal"; }

static const CGFloat kHeaderDesktopH = 59.0;
static const CGFloat kHeaderStandaloneH = 48.0;
static const CGFloat kTabStripH = 38.0;
static const CGFloat kFindBarH = 44.0;
static const CGFloat kExitedBannerH = 38.0;

#import "LTFontSettings.h"
static const CGFloat kMinFontSize = 9.0;
static const CGFloat kMaxFontSize = 28.0;
static const CGFloat kFontStep = 1.0;

static const int kInk = 0x1e2636;
static const int kMuted = 0x5c687e;
static const int kBlue = 0x2266e3;
static const int kBlueDark = 0x1850ba;
static const int kBlueSoft = 0xe3edff;
static const int kBlueBorder = 0x9bbaf7;
static const int kHeaderBg = 0xf4f6fb;
static const int kTabRailBg = 0xe8edf6;
static const int kTabHoverBg = 0xdce4f1;
static const int kWhite = 0xffffff;
static const int kHair = 0xdbe2ee;
static const int kHairStrong = 0xcbd4e4;
static const int kGreen = 0x1a8255;
static const int kGreenMuted = 0x5e9e80;
static const int kRed = 0xc93549;
static const int kRedMuted = 0xc46b78;
static const int kRedDark = 0xa92538;
static const int kRedSoft = 0xfdebed;
static const int kTermCanvas = 0x141820;

typedef enum {
    LTGlyphTerminal = 0,
    LTGlyphPlus,
    LTGlyphMinus,
    LTGlyphSearch,
    LTGlyphClear,
    LTGlyphClose,
    LTGlyphChevronUp,
    LTGlyphChevronDown,
    LTGlyphChevronLeft,
    LTGlyphChevronRight,
    LTGlyphRefresh,
    LTGlyphWarning
} LTGlyph;

static void drawLTGlyph(LTGlyph g, CGFloat x, CGFloat y, int hex, CGFloat width) {
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:width];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
#define M(a,b) [p moveToPoint:NSMakePoint(x+(a), y+(b))]
#define L(a,b) [p lineToPoint:NSMakePoint(x+(a), y+(b))]
#define O(a,b,c,d) [p appendBezierPathWithOvalInRect:NSMakeRect(x+(a), y+(b), (c), (d))]
#define R(a,b,c,d,r) [p appendBezierPathWithRoundedRect:NSMakeRect(x+(a), y+(b), (c), (d)) xRadius:(r) yRadius:(r)]
    switch (g) {
        case LTGlyphTerminal:
            R(1.5, 2.5, 13, 11, 2.2);
            M(4.5, 6.2); L(7.2, 8.2); L(4.5, 10.2);
            M(8.5, 10.2); L(11.5, 10.2);
            break;
        case LTGlyphPlus:
            M(8, 3.2); L(8, 12.8);
            M(3.2, 8); L(12.8, 8);
            break;
        case LTGlyphMinus:
            M(3.5, 8); L(12.5, 8);
            break;
        case LTGlyphSearch:
            O(2.2, 2.2, 8.2, 8.2);
            M(9.3, 9.3); L(13.6, 13.6);
            break;
        case LTGlyphClear:
            M(2.5, 4.2); L(13.5, 4.2);
            M(2.5, 8.0); L(10.5, 8.0);
            M(2.5, 11.8); L(8.2, 11.8);
            M(10.5, 10.0); L(13.8, 13.3);
            M(13.8, 10.0); L(10.5, 13.3);
            break;
        case LTGlyphClose:
            M(4.2, 4.2); L(11.8, 11.8);
            M(11.8, 4.2); L(4.2, 11.8);
            break;
        case LTGlyphChevronUp:
            M(3.5, 10.2); L(8.0, 5.6); L(12.5, 10.2);
            break;
        case LTGlyphChevronDown:
            M(3.5, 5.8); L(8.0, 10.4); L(12.5, 5.8);
            break;
        case LTGlyphChevronLeft:
            M(10.2, 3.5); L(5.6, 8.0); L(10.2, 12.5);
            break;
        case LTGlyphChevronRight:
            M(5.8, 3.5); L(10.4, 8.0); L(5.8, 12.5);
            break;
        case LTGlyphRefresh:
            [p appendBezierPathWithArcWithCenter:NSMakePoint(x + 8.0, y + 8.0)
                                          radius:4.8
                                      startAngle:35
                                        endAngle:315
                                       clockwise:NO];
            M(11.4, 3.3); L(12.8, 6.2); L(9.6, 6.0);
            break;
        case LTGlyphWarning:
            M(8.0, 2.0); L(14.2, 13.2); L(1.8, 13.2); [p closePath];
            M(8.0, 6.2); L(8.0, 9.4);
            M(8.0, 11.2); L(8.0, 11.4);
            break;
    }
#undef M
#undef L
#undef O
#undef R
    [LMColor(hex) setStroke];
    [p stroke];
}

static BOOL ltTestLogging(void) {
    return getenv("LUMEN_TERMINAL_TEST") != NULL;
}

static CGFloat ltHeaderHeight(void) {
    return LMHeaderClass() ? kHeaderDesktopH : kHeaderStandaloneH;
}

// ============================================================================
// LTTerminalTab
// ============================================================================

// The split hierarchy is the pane model. Its leaves, in visual order, are
// terminal views. Only the focused leaf supplies the tab title and Find target.
@interface LTPaneSplit : NSSplitView
@end

@implementation LTPaneSplit
- (BOOL)isFlipped { return YES; }
- (CGFloat)dividerThickness { return 5; }
- (void)drawDividerInRect:(NSRect)rect {
    LMFill(rect, 0x394252, 0);
    NSRect grip = [self isVertical] ? NSMakeRect(NSMidX(rect)-1, NSMidY(rect)-14, 2, 28)
                                    : NSMakeRect(NSMidX(rect)-14, NSMidY(rect)-1, 28, 2);
    LMFill(grip, 0x8793a8, 1);
}
@end

static void ltCollectPanes(NSView *node, NSMutableArray *panes) {
    if ([node isKindOfClass:[LTTerminalView class]]) [panes addObject:node];
    else for (NSView *child in [node subviews]) ltCollectPanes(child, panes);
}

// Store only geometry in the tree. The separate list of sessions makes it
// possible to recover surviving panes when a shell exited during a crash.
static NSDictionary *ltSplitLayout(NSView *node) {
    if (![node isKindOfClass:[LTPaneSplit class]]) return [NSDictionary dictionary];
    LTPaneSplit *split = (LTPaneSplit *)node;
    NSView *first = [[split subviews] objectAtIndex:0];
    NSView *second = [[split subviews] objectAtIndex:1];
    BOOL vertical = [split isVertical];
    CGFloat a = vertical ? NSWidth([first frame]) : NSHeight([first frame]);
    CGFloat b = vertical ? NSWidth([second frame]) : NSHeight([second frame]);
    NSDictionary *left = ltSplitLayout(first), *right = ltSplitLayout(second);
    NSUInteger leftCount = [[left objectForKey:@"count"] unsignedIntegerValue] ?: 1;
    NSUInteger rightCount = [[right objectForKey:@"count"] unsignedIntegerValue] ?: 1;
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:vertical], @"vertical",
        [NSNumber numberWithDouble:a + b > 0 ? a / (a + b) : 0.5], @"fraction",
        [NSNumber numberWithUnsignedInteger:leftCount + rightCount], @"count",
        left, @"first", right, @"second", nil];
}

static void ltInstallPanes(LTPaneSplit *split, NSView *first, NSView *second, CGFloat fraction) {
    NSRect a, b;
    BOOL vertical = [split isVertical];
    NSRect bounds = [split bounds];
    CGFloat size = vertical ? NSWidth(bounds) : NSHeight(bounds);
    NSDivideRect(bounds, &a, &b, floor(MAX(0, size - [split dividerThickness]) * fraction),
                 vertical ? NSMinXEdge : NSMinYEdge);
    NSDivideRect(b, &bounds, &b, [split dividerThickness], vertical ? NSMinXEdge : NSMinYEdge);
    [first setFrame:a];
    [second setFrame:b];
    [split addSubview:first];
    [split addSubview:second];
    [split adjustSubviews];
}

static NSView *ltBuildPaneTree(NSArray *panes, NSRange range, NSDictionary *tree, NSRect frame) {
    if (range.length == 1) return [panes objectAtIndex:range.location];
    if ([[tree objectForKey:@"count"] unsignedIntegerValue] != range.length) tree = nil;
    BOOL vertical = tree ? [[tree objectForKey:@"vertical"] boolValue] : NSWidth(frame) >= NSHeight(frame);
    NSDictionary *left = [tree objectForKey:@"first"];
    NSUInteger n = tree ? ([[left objectForKey:@"count"] unsignedIntegerValue] ?: 1) : range.length / 2;
    if (n >= range.length) n = range.length / 2;
    CGFloat fraction = [[tree objectForKey:@"fraction"] doubleValue];
    if (!(fraction > 0 && fraction < 1)) fraction = 0.5;
    LTPaneSplit *split = [[[LTPaneSplit alloc] initWithFrame:frame] autorelease];
    [split setVertical:vertical];
    NSView *a = ltBuildPaneTree(panes, NSMakeRange(range.location, n), left, frame);
    NSView *b = ltBuildPaneTree(panes, NSMakeRange(range.location + n, range.length - n),
                                [tree objectForKey:@"second"], frame);
    ltInstallPanes(split, a, b, fraction);
    return split;
}

@implementation LTTerminalTab

- (id)initWithView:(LTTerminalView *)view tabNumber:(NSUInteger)num {
    self = [super init];
    if (!self) return nil;
    tabNumber = num;
    [self setTerminalView:view];
    return self;
}

- (void)dealloc {
    [terminalView release];
    [title release];
    [super dealloc];
}

- (LTTerminalView *)terminalView { return terminalView; }
- (void)setTerminalView:(LTTerminalView *)view {
    [view retain];
    [terminalView release];
    terminalView = view;
    [self setTitle:[view terminalTitle]];
    exited = [view hasExited];
    elevated = [view isElevated];
}

- (NSView *)rootView {
    NSView *root = terminalView;
    while ([[root superview] isKindOfClass:[LTPaneSplit class]]) root = [root superview];
    return root;
}

- (NSArray *)allTerminalViews {
    NSMutableArray *views = [NSMutableArray array];
    ltCollectPanes([self rootView], views);
    return views;
}

- (NSString *)title { return title; }
- (void)setTitle:(NSString *)newTitle {
    NSString *clean = [newTitle stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![clean length]) {
        clean = [NSString stringWithFormat:@"Shell %lu", (unsigned long)tabNumber];
    }
    [clean retain];
    [title release];
    title = clean;
}
- (BOOL)hasExited { return exited; }
- (void)setExited:(BOOL)flag { exited = flag; }
- (BOOL)isElevated { return elevated; }
- (void)setElevated:(BOOL)flag { elevated = flag; }
- (NSUInteger)tabNumber { return tabNumber; }

@end

// ============================================================================
// LTHeaderIconButton (never steals terminal focus)
// ============================================================================

@interface LTHeaderIconButton : NSView {
    LTGlyph glyph;
    id target;
    SEL action;
    BOOL activeState;
    BOOL hovered;
    BOOL pressed;
    BOOL primaryTint;
    NSTrackingRectTag trackingTag;
}
- (id)initWithFrame:(NSRect)frame glyph:(LTGlyph)g target:(id)t action:(SEL)a;
- (void)setActiveState:(BOOL)flag;
- (void)setPrimaryTint:(BOOL)flag;
@end

@implementation LTHeaderIconButton

- (id)initWithFrame:(NSRect)frame glyph:(LTGlyph)g target:(id)t action:(SEL)a {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    glyph = g;
    target = t;
    action = a;
    trackingTag = 0;
    return self;
}

- (void)dealloc {
    if (trackingTag) [self removeTrackingRect:trackingTag];
    [super dealloc];
}

- (void)updateTrackingRect {
    if (trackingTag) {
        [self removeTrackingRect:trackingTag];
        trackingTag = 0;
    }
    if ([self window] && !NSIsEmptyRect([self bounds])) {
        trackingTag = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
    }
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self updateTrackingRect];
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self updateTrackingRect];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return NO; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (void)setActiveState:(BOOL)flag {
    if (activeState == flag) return;
    activeState = flag;
    [self setNeedsDisplay:YES];
}

- (void)setPrimaryTint:(BOOL)flag {
    primaryTint = flag;
    [self setNeedsDisplay:YES];
}

- (void)setHover:(BOOL)flag {
    if (hovered == flag) return;
    hovered = flag;
    [self setNeedsDisplay:YES];
}

- (void)mouseEntered:(NSEvent *)event { [self setHover:YES]; }
- (void)mouseExited:(NSEvent *)event { [self setHover:NO]; pressed = NO; }

- (void)mouseDown:(NSEvent *)event {
    pressed = YES;
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event {
    BOOL wasPressed = pressed;
    pressed = NO;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    hovered = NSPointInRect(p, [self bounds]);
    [self setNeedsDisplay:YES];
    if (wasPressed && hovered && target && action) {
        [target performSelector:action withObject:self];
    }
}

- (void)drawRect:(NSRect)dirty {
    NSRect r = [self bounds];
    int bg = kWhite;
    int border = kHairStrong;
    int fg = 0x3a475e;

    if (activeState) {
        bg = pressed ? 0xd2e2ff : kBlueSoft;
        border = kBlueBorder;
        fg = kBlue;
    } else if (primaryTint) {
        bg = pressed ? kBlueDark : (hovered ? 0x1d5ad2 : kBlue);
        border = 0;
        fg = kWhite;
    } else if (pressed) {
        bg = 0xe3e9f4;
        border = 0xbbc6da;
        fg = kInk;
    } else if (hovered) {
        bg = 0xf0f4fb;
        border = 0xc3cee0;
        fg = kInk;
    }

    if (border) {
        LMFill(r, border, 8.0);
        LMFill(NSInsetRect(r, 1, 1), bg, 7.0);
    } else {
        LMFill(r, bg, 8.0);
    }

    CGFloat gx = floor((NSWidth(r) - 16.0) / 2.0);
    CGFloat gy = floor((NSHeight(r) - 16.0) / 2.0);
    drawLTGlyph(glyph, gx, gy, fg, 1.55);
}

@end

// ============================================================================
// LTZoomPillView (compact segmented - | 100% | + control)
// ============================================================================

@interface LTZoomPillView : NSView {
    LTWindowController *controller;
    NSInteger hoverSegment; // -1 none, 0 out, 1 reset, 2 in
    NSInteger pressSegment;
    NSTrackingRectTag trackingTag;
}
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl;
@end

@implementation LTZoomPillView

- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    hoverSegment = -1;
    pressSegment = -1;
    trackingTag = 0;
    return self;
}

- (void)dealloc {
    if (trackingTag) [self removeTrackingRect:trackingTag];
    [super dealloc];
}

- (void)updateTrackingRect {
    if (trackingTag) {
        [self removeTrackingRect:trackingTag];
        trackingTag = 0;
    }
    if ([self window] && !NSIsEmptyRect([self bounds])) {
        trackingTag = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
    }
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self updateTrackingRect];
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self updateTrackingRect];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return NO; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (NSInteger)segmentAtPoint:(NSPoint)p {
    if (!NSPointInRect(p, [self bounds])) return -1;
    if (p.x < 26.0) return 0;
    if (p.x >= NSWidth([self bounds]) - 26.0) return 2;
    return 1;
}

- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger seg = [self segmentAtPoint:p];
    if (seg != hoverSegment) {
        hoverSegment = seg;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseExited:(NSEvent *)event {
    if (hoverSegment != -1) {
        hoverSegment = -1;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    pressSegment = [self segmentAtPoint:p];
    hoverSegment = pressSegment;
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger seg = [self segmentAtPoint:p];
    NSInteger acted = (seg == pressSegment) ? seg : -1;
    pressSegment = -1;
    hoverSegment = seg;
    [self setNeedsDisplay:YES];

    if (acted == 0) [controller zoomOut:self];
    else if (acted == 1) [controller zoomReset:self];
    else if (acted == 2) [controller zoomIn:self];
}

- (void)drawRect:(NSRect)dirty {
    NSRect r = [self bounds];
    CGFloat w = NSWidth(r);
    CGFloat h = NSHeight(r);

    LMFill(r, kHairStrong, 8.0);
    LMFill(NSInsetRect(r, 1, 1), kWhite, 7.0);

    NSRect segRects[3] = {
        NSMakeRect(1, 1, 25, h - 2),
        NSMakeRect(26, 1, w - 52, h - 2),
        NSMakeRect(w - 26, 1, 25, h - 2)
    };

    for (int i = 0; i < 3; i++) {
        if (pressSegment == i) {
            LMFill(NSInsetRect(segRects[i], 1, 1), 0xe1e8f5, 5.5);
        } else if (hoverSegment == i) {
            LMFill(NSInsetRect(segRects[i], 1, 1), 0xf0f4fb, 5.5);
        }
    }

    LMLine(26, 6, 26, h - 6, kHair, 1.0);
    LMLine(w - 26, 6, w - 26, h - 6, kHair, 1.0);

    drawLTGlyph(LTGlyphMinus, 5.5, floor((h - 16.0) / 2.0), 0x3b485f, 1.5);
    drawLTGlyph(LTGlyphPlus, w - 21.5, floor((h - 16.0) / 2.0), 0x3b485f, 1.5);

    int pct = (int)llround(([controller fontSize] / LTBaseSize()) * 100.0);
    NSString *label = [NSString stringWithFormat:@"%d%%", pct];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(11.0, YES), NSFontAttributeName,
        LMColor(pct == 100 ? kMuted : kBlue), NSForegroundColorAttributeName, nil];
    NSSize ts = [label sizeWithAttributes:attrs];
    [label drawAtPoint:NSMakePoint(26.0 + floor((w - 52.0 - ts.width) / 2.0),
                                   floor((h - ts.height) / 2.0) - 0.5)
        withAttributes:attrs];
}

@end

// ============================================================================
// LTTabStripView (Ptyxis-inspired tab strip with overflow, close & new tab)
// ============================================================================

@interface LTTabStripView : NSView {
    LTWindowController *controller;
    CGFloat scrollOffset;
    NSInteger hoverTab;
    NSInteger hoverCloseTab;
    BOOL hoverAdd;
    BOOL hoverScrollLeft;
    BOOL hoverScrollRight;
    NSTrackingRectTag trackingTag;
}
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl;
- (void)ensureActiveTabVisible;
- (void)clearHover;
@end

@implementation LTTabStripView

- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    hoverTab = -1;
    hoverCloseTab = -1;
    trackingTag = 0;
    return self;
}

- (void)dealloc {
    if (trackingTag) [self removeTrackingRect:trackingTag];
    [super dealloc];
}

- (void)updateTrackingRect {
    if (trackingTag) {
        [self removeTrackingRect:trackingTag];
        trackingTag = 0;
    }
    if ([self window] && !NSIsEmptyRect([self bounds])) {
        trackingTag = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
    }
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self updateTrackingRect];
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self updateTrackingRect];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return NO; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (void)computeMetricsCount:(NSUInteger *)outCount
                   tabWidth:(CGFloat *)outTabW
                 tabsAreaW:(CGFloat *)outAreaW
                overflowing:(BOOL *)outOverflow
                  maxScroll:(CGFloat *)outMaxScroll {
    NSUInteger count = [[controller tabs] count];
    CGFloat w = NSWidth([self bounds]);
    CGFloat leftPad = 8.0;
    CGFloat rightAddW = 36.0;
    CGFloat avail = MAX(100.0, w - leftPad - rightAddW);
    BOOL overflow = (count > 0 && count * 124.0 > avail);
    if (overflow) {
        avail = MAX(80.0, w - leftPad - rightAddW - 52.0);
    }
    CGFloat tabW = 200.0;
    if (count > 0) {
        tabW = floor(avail / (CGFloat)count);
        if (tabW > 240.0) tabW = 240.0;
        if (tabW < 124.0) tabW = 124.0;
    }
    CGFloat totalW = count * tabW;
    CGFloat maxScr = MAX(0.0, totalW - avail);
    if (scrollOffset > maxScr) scrollOffset = maxScr;
    if (scrollOffset < 0.0) scrollOffset = 0.0;

    if (outCount) *outCount = count;
    if (outTabW) *outTabW = tabW;
    if (outAreaW) *outAreaW = avail;
    if (outOverflow) *outOverflow = overflow;
    if (outMaxScroll) *outMaxScroll = maxScr;
}

- (NSRect)rectForTabAtIndex:(NSUInteger)idx tabWidth:(CGFloat)tabW {
    CGFloat x = 8.0 + idx * tabW - scrollOffset;
    return NSMakeRect(x, 4.0, tabW - 4.0, NSHeight([self bounds]) - 8.0);
}

- (NSRect)closeRectForTabRect:(NSRect)tabR {
    return NSMakeRect(NSMaxX(tabR) - 24.0, NSMinY(tabR) + floor((NSHeight(tabR) - 18.0) / 2.0), 18.0, 18.0);
}

- (NSRect)addButtonRectWithCount:(NSUInteger)count tabWidth:(CGFloat)tabW overflowing:(BOOL)overflow {
    CGFloat h = NSHeight([self bounds]);
    CGFloat y = floor((h - 26.0) / 2.0);
    if (overflow) {
        return NSMakeRect(NSWidth([self bounds]) - 34.0, y, 26.0, 26.0);
    }
    CGFloat x = 8.0 + count * tabW + 2.0;
    CGFloat maxX = NSWidth([self bounds]) - 34.0;
    if (x > maxX) x = maxX;
    return NSMakeRect(x, y, 26.0, 26.0);
}

- (NSRect)scrollLeftRect {
    CGFloat h = NSHeight([self bounds]);
    return NSMakeRect(NSWidth([self bounds]) - 84.0, floor((h - 24.0) / 2.0), 22.0, 24.0);
}

- (NSRect)scrollRightRect {
    CGFloat h = NSHeight([self bounds]);
    return NSMakeRect(NSWidth([self bounds]) - 60.0, floor((h - 24.0) / 2.0), 22.0, 24.0);
}

- (void)ensureActiveTabVisible {
    NSUInteger count;
    CGFloat tabW, areaW, maxScr;
    BOOL overflow;
    [self computeMetricsCount:&count tabWidth:&tabW tabsAreaW:&areaW overflowing:&overflow maxScroll:&maxScr];
    NSInteger active = [controller activeIndex];
    if (active < 0 || (NSUInteger)active >= count) return;
    CGFloat start = active * tabW;
    CGFloat end = start + tabW;
    if (start < scrollOffset) scrollOffset = start;
    else if (end > scrollOffset + areaW) scrollOffset = end - areaW;
    if (scrollOffset > maxScr) scrollOffset = maxScr;
    if (scrollOffset < 0.0) scrollOffset = 0.0;
    [self setNeedsDisplay:YES];
}

- (void)clearHover {
    if (hoverTab != -1 || hoverCloseTab != -1 || hoverAdd || hoverScrollLeft || hoverScrollRight) {
        hoverTab = -1;
        hoverCloseTab = -1;
        hoverAdd = NO;
        hoverScrollLeft = NO;
        hoverScrollRight = NO;
        [self setNeedsDisplay:YES];
    }
}

- (void)updateHoverAtPoint:(NSPoint)p {
    NSUInteger count;
    CGFloat tabW, areaW, maxScr;
    BOOL overflow;
    [self computeMetricsCount:&count tabWidth:&tabW tabsAreaW:&areaW overflowing:&overflow maxScroll:&maxScr];

    NSInteger newHoverTab = -1;
    NSInteger newHoverClose = -1;
    BOOL newAdd = NSPointInRect(p, [self addButtonRectWithCount:count tabWidth:tabW overflowing:overflow]);
    BOOL newLeft = overflow && NSPointInRect(p, [self scrollLeftRect]);
    BOOL newRight = overflow && NSPointInRect(p, [self scrollRightRect]);

    if (!newAdd && !newLeft && !newRight && p.x >= 8.0 && p.x <= 8.0 + areaW) {
        for (NSUInteger i = 0; i < count; i++) {
            NSRect tr = [self rectForTabAtIndex:i tabWidth:tabW];
            if (NSPointInRect(p, tr)) {
                newHoverTab = (NSInteger)i;
                if (NSPointInRect(p, [self closeRectForTabRect:tr])) {
                    newHoverClose = (NSInteger)i;
                }
                break;
            }
        }
    }

    if (newHoverTab != hoverTab || newHoverClose != hoverCloseTab ||
        newAdd != hoverAdd || newLeft != hoverScrollLeft || newRight != hoverScrollRight) {
        hoverTab = newHoverTab;
        hoverCloseTab = newHoverClose;
        hoverAdd = newAdd;
        hoverScrollLeft = newLeft;
        hoverScrollRight = newRight;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (NSPointInRect(p, [self bounds])) [self updateHoverAtPoint:p];
    else [self clearHover];
}

- (void)mouseExited:(NSEvent *)event {
    [self clearHover];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger count;
    CGFloat tabW, areaW, maxScr;
    BOOL overflow;
    [self computeMetricsCount:&count tabWidth:&tabW tabsAreaW:&areaW overflowing:&overflow maxScroll:&maxScr];

    if (NSPointInRect(p, [self addButtonRectWithCount:count tabWidth:tabW overflowing:overflow])) {
        [controller newTab:self];
        return;
    }
    if (overflow && NSPointInRect(p, [self scrollLeftRect])) {
        scrollOffset = MAX(0.0, scrollOffset - tabW);
        [self setNeedsDisplay:YES];
        return;
    }
    if (overflow && NSPointInRect(p, [self scrollRightRect])) {
        scrollOffset = MIN(maxScr, scrollOffset + tabW);
        [self setNeedsDisplay:YES];
        return;
    }

    if (p.x >= 8.0 && p.x <= 8.0 + areaW) {
        for (NSUInteger i = 0; i < count; i++) {
            NSRect tr = [self rectForTabAtIndex:i tabWidth:tabW];
            if (NSPointInRect(p, tr)) {
                if (NSPointInRect(p, [self closeRectForTabRect:tr])) {
                    [controller requestCloseTabAtIndex:(NSInteger)i];
                } else {
                    [controller selectTabAtIndex:(NSInteger)i];
                }
                return;
            }
        }
    }

    if ([event clickCount] == 2) {
        [controller newTab:self];
    }
}

- (void)otherMouseDown:(NSEvent *)event {
    if ([event buttonNumber] != 2) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger count;
    CGFloat tabW, areaW, maxScr;
    BOOL overflow;
    [self computeMetricsCount:&count tabWidth:&tabW tabsAreaW:&areaW overflowing:&overflow maxScroll:&maxScr];
    if (p.x >= 8.0 && p.x <= 8.0 + areaW) {
        for (NSUInteger i = 0; i < count; i++) {
            NSRect tr = [self rectForTabAtIndex:i tabWidth:tabW];
            if (NSPointInRect(p, tr)) {
                [controller requestCloseTabAtIndex:(NSInteger)i];
                return;
            }
        }
    }
}

- (void)scrollWheel:(NSEvent *)event {
    NSUInteger count;
    CGFloat tabW, areaW, maxScr;
    BOOL overflow;
    [self computeMetricsCount:&count tabWidth:&tabW tabsAreaW:&areaW overflowing:&overflow maxScroll:&maxScr];
    if (!overflow) return;
    CGFloat delta = ([event deltaX] != 0) ? -[event deltaX] * 18.0 : -[event deltaY] * 18.0;
    scrollOffset = MAX(0.0, MIN(maxScr, scrollOffset + delta));
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    CGFloat h = NSHeight(b);

    LMFill(b, kTabRailBg, 0);
    LMLine(0, h - 0.5, w, h - 0.5, kHairStrong, 1.0);

    NSUInteger count;
    CGFloat tabW, areaW, maxScr;
    BOOL overflow;
    [self computeMetricsCount:&count tabWidth:&tabW tabsAreaW:&areaW overflowing:&overflow maxScroll:&maxScr];

    NSArray *tabs = [controller tabs];
    NSInteger active = [controller activeIndex];

    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSMakeRect(6.0, 0.0, areaW + 4.0, h));

    for (NSUInteger i = 0; i < count; i++) {
        LTTerminalTab *tab = [tabs objectAtIndex:i];
        NSRect tr = [self rectForTabAtIndex:i tabWidth:tabW];
        if (NSMaxX(tr) < 4.0 || NSMinX(tr) > 10.0 + areaW) continue;

        BOOL isActive = ((NSInteger)i == active);
        BOOL isHovered = ((NSInteger)i == hoverTab);
        BOOL isCloseHover = ((NSInteger)i == hoverCloseTab);

        if (isActive) {
            LMFill(tr, kHairStrong, 8.0);
            LMFill(NSInsetRect(tr, 1, 1), kWhite, 7.0);
            // Signature Lumen blue accent bar at top of active tab
            CGFloat barW = MIN(34.0, NSWidth(tr) - 24.0);
            if (barW > 8.0) {
                LMFill(NSMakeRect(NSMinX(tr) + floor((NSWidth(tr) - barW) / 2.0),
                                  NSMinY(tr) + 1.0, barW, 2.5),
                       kBlue, 1.25);
            }
        } else if (isHovered) {
            LMFill(tr, kTabHoverBg, 7.0);
        } else if (i > 0 && (NSInteger)(i - 1) != active && (NSInteger)(i - 1) != hoverTab) {
            LMLine(NSMinX(tr) - 2.0, 10.0, NSMinX(tr) - 2.0, h - 10.0, 0xd0d9e7, 1.0);
        }

        // Status dot
        int dotColor;
        if ([tab hasExited]) {
            dotColor = isActive ? 0x9aa5b8 : 0xb0bac9;
        } else if ([tab isElevated]) {
            dotColor = isActive ? kRed : kRedMuted;
        } else {
            dotColor = isActive ? kGreen : kGreenMuted;
        }
        CGFloat dotY = NSMinY(tr) + floor((NSHeight(tr) - 7.0) / 2.0);
        LMFill(NSMakeRect(NSMinX(tr) + 11.0, dotY, 7.0, 7.0), dotColor, 3.5);

        // Title
        CGFloat titleX = NSMinX(tr) + 24.0;
        CGFloat rightReserve = (isActive || isHovered) ? 28.0 : 12.0;
        CGFloat titleW = MAX(10.0, NSWidth(tr) - 24.0 - rightReserve);
        CGFloat titleY = NSMinY(tr) + floor((NSHeight(tr) - 16.0) / 2.0) + 0.5;
        LMLabel([tab title], titleX, titleY, titleW, isActive ? 12.5 : 12.0,
                isActive, isActive ? kInk : 0x4b586f);

        // Close button
        if (isActive || isHovered) {
            NSRect cr = [self closeRectForTabRect:tr];
            if (isCloseHover) {
                LMFill(cr, kRedSoft, 9.0);
            }
            NSBezierPath *xp = [NSBezierPath bezierPath];
            [xp setLineWidth:1.45];
            [xp setLineCapStyle:NSRoundLineCapStyle];
            CGFloat cx = NSMidX(cr), cy = NSMidY(cr);
            [xp moveToPoint:NSMakePoint(cx - 3.2, cy - 3.2)];
            [xp lineToPoint:NSMakePoint(cx + 3.2, cy + 3.2)];
            [xp moveToPoint:NSMakePoint(cx + 3.2, cy - 3.2)];
            [xp lineToPoint:NSMakePoint(cx - 3.2, cy + 3.2)];
            [LMColor(isCloseHover ? kRed : (isActive ? 0x6f7b91 : 0x69768c)) setStroke];
            [xp stroke];
        }
    }

    [NSGraphicsContext restoreGraphicsState];

    if (overflow) {
        NSRect lr = [self scrollLeftRect];
        NSRect rr = [self scrollRightRect];
        if (hoverScrollLeft && scrollOffset > 0.0) LMFill(lr, kTabHoverBg, 6.0);
        if (hoverScrollRight && scrollOffset < maxScr) LMFill(rr, kTabHoverBg, 6.0);
        drawLTGlyph(LTGlyphChevronLeft, NSMinX(lr) + 3.0, NSMinY(lr) + 4.0,
                    scrollOffset > 0.0 ? 0x3b485f : 0xaab4c5, 1.5);
        drawLTGlyph(LTGlyphChevronRight, NSMinX(rr) + 3.0, NSMinY(rr) + 4.0,
                    scrollOffset < maxScr ? 0x3b485f : 0xaab4c5, 1.5);
    }

    // Inline + button
    NSRect addR = [self addButtonRectWithCount:count tabWidth:tabW overflowing:overflow];
    if (hoverAdd) {
        LMFill(addR, 0xd8e2f3, 7.0);
    }
    drawLTGlyph(LTGlyphPlus, NSMinX(addR) + 5.0, NSMinY(addR) + 5.0,
                hoverAdd ? kBlue : 0x4b5870, 1.55);
}

@end

// ============================================================================
// LTFindBarView (slide-down incremental & directional find bar)
// ============================================================================

@interface LTFindBarView : NSView {
    LTWindowController *controller;
    NSTextField *queryField;
    LTHeaderIconButton *prevBtn;
    LTHeaderIconButton *nextBtn;
    LTHeaderIconButton *closeBtn;
}
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl;
- (NSTextField *)queryField;
- (NSString *)queryText;
- (void)focusQueryField;
- (void)layoutControls;
@end

@implementation LTFindBarView

- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;

    queryField = [[NSTextField alloc] initWithFrame:NSMakeRect(42, 11, 240, 22)];
    [queryField setBezeled:NO];
    [queryField setBordered:NO];
    [queryField setDrawsBackground:NO];
    [queryField setFont:LMFont(12.5, NO)];
    [queryField setTextColor:LMColor(kInk)];
    [[queryField cell] setFocusRingType:NSFocusRingTypeNone];
    [[queryField cell] setPlaceholderString:@"Find in terminal…"];
    [queryField setTarget:self];
    [queryField setAction:@selector(querySubmitted:)];
    [queryField setDelegate:(id)self];
    [self addSubview:queryField];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(queryTextChanged:)
                                                 name:NSControlTextDidChangeNotification
                                               object:queryField];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(queryFocusChanged:)
                                                 name:NSControlTextDidBeginEditingNotification
                                               object:queryField];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(queryFocusChanged:)
                                                 name:NSControlTextDidEndEditingNotification
                                               object:queryField];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(appearanceDidChange:)
                                                 name:LMAppearanceDidChangeNotification
                                               object:nil];

    prevBtn = [[LTHeaderIconButton alloc] initWithFrame:NSMakeRect(0, 7, 28, 28)
                                                  glyph:LTGlyphChevronUp
                                                 target:controller
                                                 action:@selector(findPrevious:)];
    nextBtn = [[LTHeaderIconButton alloc] initWithFrame:NSMakeRect(0, 7, 28, 28)
                                                  glyph:LTGlyphChevronDown
                                                 target:controller
                                                 action:@selector(findNext:)];
    closeBtn = [[LTHeaderIconButton alloc] initWithFrame:NSMakeRect(0, 7, 28, 28)
                                                   glyph:LTGlyphClose
                                                  target:controller
                                                  action:@selector(hideFindBar:)];
    [self addSubview:prevBtn];
    [self addSubview:nextBtn];
    [self addSubview:closeBtn];

    [self layoutControls];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [queryField release];
    [prevBtn release];
    [nextBtn release];
    [closeBtn release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (NSTextField *)queryField { return queryField; }
- (NSString *)queryText { return [queryField stringValue] ?: @""; }

- (void)syncAppearance {
    NSColor *ink = LMColor(kInk);
    [queryField setTextColor:ink];
    NSText *editor = [queryField currentEditor];
    if (editor) {
        [editor setTextColor:ink];
        if ([editor respondsToSelector:@selector(setInsertionPointColor:)]) {
            [(NSTextView *)editor setInsertionPointColor:ink];
        }
    }
    [queryField setNeedsDisplay:YES];
}

- (void)appearanceDidChange:(NSNotification *)note {
    (void)note;
    [self syncAppearance];
    [self setNeedsDisplay:YES];
}

- (void)focusQueryField {
    [self syncAppearance];
    [[self window] makeFirstResponder:queryField];
    [self syncAppearance];
    NSText *editor = [queryField currentEditor];
    if (editor) [editor selectAll:nil];
    [self setNeedsDisplay:YES];
}

- (NSRect)pillRect {
    CGFloat w = NSWidth([self bounds]);
    CGFloat barW = MIN(420.0, MAX(220.0, w - 130.0));
    CGFloat startX = floor((w - (barW + 104.0)) / 2.0);
    if (startX < 14.0) startX = 14.0;
    return NSMakeRect(startX, 7.0, barW, 30.0);
}

- (void)layoutControls {
    NSRect pr = [self pillRect];
    [queryField setFrame:NSMakeRect(NSMinX(pr) + 32.0, NSMinY(pr) + 5.0, NSWidth(pr) - 150.0, 20.0)];
    CGFloat bx = NSMaxX(pr) + 8.0;
    [prevBtn setFrame:NSMakeRect(bx, 7.0, 30.0, 30.0)];
    [nextBtn setFrame:NSMakeRect(bx + 34.0, 7.0, 30.0, 30.0)];
    [closeBtn setFrame:NSMakeRect(bx + 72.0, 7.0, 30.0, 30.0)];
    [self setNeedsDisplay:YES];
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [self layoutControls];
}

- (void)queryTextChanged:(NSNotification *)note {
    NSString *q = [self queryText];
    [controller performFindWithText:q backwards:NO];
}

- (void)queryFocusChanged:(NSNotification *)note {
    [self setNeedsDisplay:YES];
}

- (void)querySubmitted:(id)sender {
    NSEvent *ev = [NSApp currentEvent];
    BOOL backwards = (ev && (([ev modifierFlags] & NSShiftKeyMask) != 0));
    [controller performFindWithText:[self queryText] backwards:backwards];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)cmd {
    if (cmd == @selector(cancelOperation:) || cmd == @selector(complete:)) {
        [controller hideFindBar:self];
        return YES;
    }
    if (cmd == @selector(insertNewline:)) {
        [self querySubmitted:control];
        return YES;
    }
    return NO;
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    LMFill(b, 0xf3f6fc, 0);
    LMLine(0, NSHeight(b) - 0.5, NSWidth(b), NSHeight(b) - 0.5, kHairStrong, 1.0);

    NSRect pr = [self pillRect];
    BOOL focused = ([queryField currentEditor] != nil);
    LMFill(pr, focused ? kBlue : kHairStrong, 8.0);
    LMFill(NSInsetRect(pr, 1, 1), kWhite, 7.0);
    if ([[self queryText] length]) {
        NSRange pos = [[controller activeTerminalView] findPosition];
        NSString *label = pos.length ? [NSString stringWithFormat:@"%lu of %lu",
            (unsigned long)pos.location, (unsigned long)pos.length] : @"No matches";
        LMLabel(label, NSMaxX(pr) - 108, NSMinY(pr) + 8, 102, 11, NO, kMuted);
    }
    drawLTGlyph(LTGlyphSearch, NSMinX(pr) + 9.0, NSMinY(pr) + 7.0,
                focused ? kBlue : kMuted, 1.5);
}

@end

// ============================================================================
// LTModalPillButton (Lumen-styled action button for banners & dialogs)
// ============================================================================

typedef enum {
    LTPillSecondary = 0,
    LTPillPrimary,
    LTPillDestructive
} LTPillStyle;

@interface LTModalPillButton : NSButton {
    LTPillStyle pillStyle;
    BOOL hasGlyph;
    LTGlyph glyphKind;
}
- (void)setPillStyle:(LTPillStyle)s;
- (void)setGlyph:(LTGlyph)g;
@end

@implementation LTModalPillButton

- (BOOL)isFlipped { return YES; }
- (void)setPillStyle:(LTPillStyle)s { pillStyle = s; [self setNeedsDisplay:YES]; }
- (void)setGlyph:(LTGlyph)g { glyphKind = g; hasGlyph = YES; [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirty {
    NSRect r = [self bounds];
    BOOL down = [[self cell] isHighlighted];
    int bg = kWhite, border = kHairStrong, fg = kInk;

    if (pillStyle == LTPillPrimary) {
        bg = down ? kBlueDark : kBlue;
        border = 0;
        fg = kWhite;
    } else if (pillStyle == LTPillDestructive) {
        bg = down ? kRedDark : kRed;
        border = 0;
        fg = kWhite;
    } else {
        bg = down ? 0xe6ecf7 : kWhite;
        border = kHairStrong;
        fg = 0x2b374e;
    }

    CGFloat rad = NSHeight(r) >= 32 ? 8.5 : 7.0;
    if (border) {
        LMFill(r, border, rad);
        LMFill(NSInsetRect(r, 1, 1), bg, MAX(1, rad - 1));
    } else {
        LMFill(r, bg, rad);
    }

    NSString *title = [self title] ?: @"";
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(12.5, YES), NSFontAttributeName,
        LMColor(fg), NSForegroundColorAttributeName, nil];
    NSSize ts = [title sizeWithAttributes:attrs];
    CGFloat contentW = ts.width + (hasGlyph ? 20.0 : 0.0);
    CGFloat sx = floor((NSWidth(r) - contentW) / 2.0);
    if (hasGlyph) {
        drawLTGlyph(glyphKind, sx, floor((NSHeight(r) - 16.0) / 2.0), fg, 1.5);
        sx += 20.0;
    }
    [title drawAtPoint:NSMakePoint(sx, floor((NSHeight(r) - ts.height) / 2.0) - 0.5)
        withAttributes:attrs];
}

@end

static LTModalPillButton *makeLTPillButton(NSView *parent, NSString *title, NSRect frame,
                                           LTPillStyle style, id target, SEL action) {
    LTModalPillButton *b = [[[LTModalPillButton alloc] initWithFrame:frame] autorelease];
    [b setTitle:title];
    [b setBordered:NO];
    [b setButtonType:NSMomentaryPushInButton];
    [b setPillStyle:style];
    [b setTarget:target];
    [b setAction:action];
    [parent addSubview:b];
    return b;
}

// ============================================================================
// LTExitedBannerView (shown when active tab's shell has exited)
// ============================================================================

@interface LTExitedBannerView : NSView {
    LTWindowController *controller;
    LTModalPillButton *restartBtn;
    LTModalPillButton *closeBtn;
}
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl;
- (void)layoutControls;
@end

@implementation LTExitedBannerView

- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;

    restartBtn = [makeLTPillButton(self, @"Restart Shell", NSMakeRect(0, 6, 122, 26),
                                   LTPillSecondary, controller, @selector(restartActiveTab:)) retain];
    [restartBtn setGlyph:LTGlyphRefresh];
    closeBtn = [makeLTPillButton(self, @"Close", NSMakeRect(0, 6, 88, 26),
                                 LTPillPrimary, controller, @selector(closePane:)) retain];
    [self layoutControls];
    return self;
}

- (void)dealloc {
    [restartBtn release];
    [closeBtn release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }

- (void)layoutControls {
    CGFloat w = NSWidth([self bounds]);
    [closeBtn setTitle:[[[controller activeTab] allTerminalViews] count] > 1 ? @"Close Pane" : @"Close Tab"];
    [closeBtn setFrame:NSMakeRect(w - 102.0, 6.0, 88.0, 26.0)];
    [restartBtn setFrame:NSMakeRect(w - 232.0, 6.0, 122.0, 26.0)];
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [self layoutControls];
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    LMFill(b, 0xecf1fa, 0);
    LMLine(0, NSHeight(b) - 0.5, NSWidth(b), NSHeight(b) - 0.5, kHairStrong, 1.0);
    LMFill(NSMakeRect(16, 15, 8, 8), 0x8e99ad, 4.0);
    LMLabel(@"Shell session has exited.", 32, 11, NSWidth(b) - 270, 12.5, YES, 0x3b475e);
}

@end

// ============================================================================
// LTTerminalHostView (dark backing frame preventing light flashes during resize)
// ============================================================================

@interface LTTerminalHostView : NSView
@end

@implementation LTTerminalHostView
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty {
    LMFill(dirty, kTermCanvas, 0);
}
@end

// ============================================================================
// LTSurfaceView (main window content view with unified header integration)
// ============================================================================

@interface LTSurfaceView : NSView {
    LTWindowController *controller;
}
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl;
@end

@implementation LTSurfaceView

- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }

- (BOOL)ownsHeaderPoint:(NSPoint)point {
    CGFloat hh = ltHeaderHeight();
    if (point.y >= hh) return YES;
    // Right-side header toolbar buttons reserve their hit region so clicks
    // never start an interactive window move.
    if (point.x >= NSWidth([self bounds]) - 226.0) return YES;
    return NO;
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [controller layoutViews];
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    CGFloat hh = ltHeaderHeight();

    LMFill(NSMakeRect(0, 0, w, hh), kHeaderBg, 0);
    LMLine(0, hh - 0.5, w, hh - 0.5, kHair, 1.0);

    // Standalone header branding when running outside LumenDesktop
    if (!LMHeaderClass()) {
        CGFloat by = floor((hh - 26.0) / 2.0);
        LMFill(NSMakeRect(14, by, 26, 26), kBlueSoft, 7.0);
        drawLTGlyph(LTGlyphTerminal, 19.0, by + 5.0, kBlue, 1.55);
        LMLabel(ltWindowTitle(), 48, floor((hh - 17.0) / 2.0) + 0.5, 130, 13.5, YES, kInk);
    }

    // Centered session title capsule (passive drag target like Ptyxis headerbar)
    CGFloat leftBound = LMHeaderClass() ? 208.0 : 182.0;
    CGFloat rightBound = w - 232.0;
    CGFloat avail = rightBound - leftBound;
    LTTerminalTab *active = [controller activeTab];
    if (active && avail >= 140.0) {
        NSUInteger count = [[controller tabs] count];
        CGFloat pillW = MIN(340.0, avail - 20.0);
        CGFloat pillH = 28.0;
        CGFloat pillX = leftBound + floor((avail - pillW) / 2.0);
        CGFloat pillY = floor((hh - pillH) / 2.0);
        NSRect pr = NSMakeRect(pillX, pillY, pillW, pillH);

        LMFill(pr, 0xdde4f0, 9.0);
        LMFill(NSInsetRect(pr, 1, 1), 0xedf1f9, 8.0);

        int dotHex = [active hasExited] ? 0x9aa5b8 : ([active isElevated] ? kRed : kGreen);
        LMFill(NSMakeRect(pillX + 10.0, pillY + 10.5, 7.0, 7.0), dotHex, 3.5);

        CGFloat badgeReserve = (count > 1) ? 46.0 : 12.0;
        CGFloat labelW = MAX(20.0, pillW - 24.0 - badgeReserve);
        LMLabel([active title], pillX + 23.0, pillY + 6.0, labelW, 12.0, YES, 0x334057);

        if (count > 1) {
            NSString *cntStr = [NSString stringWithFormat:@"%lu", (unsigned long)count];
            NSRect br = NSMakeRect(NSMaxX(pr) - 34.0, pillY + 5.0, 26.0, 18.0);
            [[LMColorInk() colorWithAlphaComponent:0.12] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:br xRadius:9 yRadius:9] fill];
            NSDictionary *ba = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(10.5, YES), NSFontAttributeName,
                LMColorInk(), NSForegroundColorAttributeName, nil];
            NSSize bs = [cntStr sizeWithAttributes:ba];
            [cntStr drawAtPoint:NSMakePoint(NSMinX(br) + floor((NSWidth(br) - bs.width) / 2.0),
                                            NSMinY(br) + floor((NSHeight(br) - bs.height) / 2.0) - 0.5)
                 withAttributes:ba];
        }
    }
}

@end

// ============================================================================
// LTConfirmWindow & LTConfirmContentView (safe close confirmation dialog)
// ============================================================================

@interface LTConfirmWindow : NSWindow {
    id confirmTarget;
    SEL confirmAction;
    SEL cancelAction;
}
- (void)setConfirmTarget:(id)t confirmAction:(SEL)cSel cancelAction:(SEL)xSel;
@end

@implementation LTConfirmWindow
- (void)setConfirmTarget:(id)t confirmAction:(SEL)cSel cancelAction:(SEL)xSel {
    confirmTarget = t;
    confirmAction = cSel;
    cancelAction = xSel;
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event characters];
    if ([chars length] > 0) {
        unichar ch = [chars characterAtIndex:0];
        if (ch == 27) {
            if (confirmTarget && cancelAction) [confirmTarget performSelector:cancelAction withObject:self];
            return;
        }
        if (ch == '\r' || ch == '\n') {
            if (confirmTarget && confirmAction) [confirmTarget performSelector:confirmAction withObject:self];
            return;
        }
    }
    [super keyDown:event];
}
@end

@interface LTConfirmContentView : NSView {
    NSString *heading;
    NSString *message;
}
- (id)initWithFrame:(NSRect)frame heading:(NSString *)h message:(NSString *)m;
@end

@implementation LTConfirmContentView
- (id)initWithFrame:(NSRect)frame heading:(NSString *)h message:(NSString *)m {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    heading = [h copy];
    message = [m copy];
    return self;
}
- (void)dealloc {
    [heading release];
    [message release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    LMFill(b, 0xf7f9fd, 0);

    // Warning badge
    LMFill(NSMakeRect(24, 24, 40, 40), kRedSoft, 11.0);
    drawLTGlyph(LTGlyphWarning, 36, 36, kRed, 1.65);

    LMLabel(heading, 78, 22, NSWidth(b) - 102, 16.0, YES, kInk);

    NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [ps setLineBreakMode:NSLineBreakByWordWrapping];
    [ps setLineSpacing:2.5];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(12.5, NO), NSFontAttributeName,
        LMColor(kMuted), NSForegroundColorAttributeName,
        ps, NSParagraphStyleAttributeName, nil];
    [message drawInRect:NSMakeRect(78, 48, NSWidth(b) - 102, 64) withAttributes:attrs];

    LMLine(0, NSHeight(b) - 62.0, NSWidth(b), NSHeight(b) - 62.0, kHair, 1.0);
}
@end

// ============================================================================
// LTWindow (NSWindow subclass routing keyboard shortcuts cleanly)
// ============================================================================

@implementation LTWindow

- (void)dealloc {
    [lastHandledKeyEvent release];
    [super dealloc];
}

// AppKit can route a shortcut through both entry points. Keep the event alive
// so a later keystroke cannot reuse its address and look like a duplicate.
- (void)rememberHandledEvent:(NSEvent *)event {
    [event retain];
    [lastHandledKeyEvent release];
    lastHandledKeyEvent = event;
}

- (BOOL)makeFirstResponder:(NSResponder *)responder {
    BOOL accepted = [super makeFirstResponder:responder];
    if (accepted && [responder isKindOfClass:[LTTerminalView class]])
        [ltController focusPane:(LTTerminalView *)responder];
    return accepted;
}

- (void)setLTController:(LTWindowController *)controller {
    ltController = controller;
}

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (ltController && event != lastHandledKeyEvent && [ltController handleKeyEquivalentEvent:event]) {
        [self rememberHandledEvent:event];
        return YES;
    }
    return [super performKeyEquivalent:event];
}

- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown && ltController && event != lastHandledKeyEvent) {
        if ([ltController handleKeyEquivalentEvent:event]) {
            [self rememberHandledEvent:event];
            return;
        }
    }
    [super sendEvent:event];
}

@end

// ============================================================================
// LTWindowController
// ============================================================================

@interface LTWindowController (Private)
- (void)buildWindow;
- (void)dismissConfirmWindow;
- (void)forceCloseTabAtIndex:(NSInteger)index;
- (void)presentConfirmationOfKind:(NSInteger)kind tabIndex:(NSInteger)index runningCount:(NSUInteger)count;
- (void)forceClosePane:(LTTerminalView *)view;
@end

@implementation LTWindowController

- (id)initWithDelegate:(id)appDelegate {
    self = [super init];
    if (!self) return nil;
    delegate = appDelegate;
    tabs = [[NSMutableArray alloc] init];
    activeIndex = -1;
    nextTabNumber = 1;
    fontSize = LTBaseSize();
    pendingCloseTabIndex = -1;

    [self buildWindow];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self dismissConfirmWindow];
    [self stopAllSessions];
    [tabs release];
    [zoomPill release];
    [findButton release];
    [clearButton release];
    [newTabButton release];
    [tabStrip release];
    [findBar release];
    [exitedBanner release];
    [terminalHost release];
    [surface release];
    [window setDelegate:nil];
    [window setLTController:nil];
    [window close];
    [window release];
    [super dealloc];
}

- (void)buildWindow {
    NSRect frame = NSMakeRect(0, 0, 980, 660);
    window = [[LTWindow alloc] initWithContentRect:frame
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
          backing:NSBackingStoreBuffered
            defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setMinSize:NSMakeSize(560, 380)];
    [window setTitle:ltWindowTitle()];
    [window setDelegate:(id)self];
    [window setLTController:self];
    [window setAcceptsMouseMovedEvents:YES];

    surface = [[LTSurfaceView alloc] initWithFrame:frame controller:self];
    [window setContentView:surface];

    // Header right-side controls
    zoomPill = [[LTZoomPillView alloc] initWithFrame:NSMakeRect(0, 14, 96, 30) controller:self];
    findButton = [[LTHeaderIconButton alloc] initWithFrame:NSMakeRect(0, 14, 30, 30)
                                                     glyph:LTGlyphSearch
                                                    target:self
                                                    action:@selector(toggleFindBar:)];
    clearButton = [[LTHeaderIconButton alloc] initWithFrame:NSMakeRect(0, 14, 30, 30)
                                                      glyph:LTGlyphClear
                                                     target:self
                                                     action:@selector(clearScrollback:)];
    newTabButton = [[LTHeaderIconButton alloc] initWithFrame:NSMakeRect(0, 14, 30, 30)
                                                       glyph:LTGlyphPlus
                                                      target:self
                                                      action:@selector(newTab:)];
    [newTabButton setPrimaryTint:YES];

    [surface addSubview:zoomPill];
    [surface addSubview:findButton];
    [surface addSubview:clearButton];
    [surface addSubview:newTabButton];

    // Ptyxis tab strip
    tabStrip = [[LTTabStripView alloc] initWithFrame:NSMakeRect(0, ltHeaderHeight(), NSWidth(frame), kTabStripH)
                                          controller:self];
    [surface addSubview:tabStrip];

    // Collapsible find bar
    findBar = [[LTFindBarView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(frame), kFindBarH)
                                        controller:self];
    [findBar setHidden:YES];
    [surface addSubview:findBar];

    // Exited session banner
    exitedBanner = [[LTExitedBannerView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(frame), kExitedBannerH)
                                                  controller:self];
    [exitedBanner setHidden:YES];
    [surface addSubview:exitedBanner];

    // Terminal host canvas
    terminalHost = [[LTTerminalHostView alloc] initWithFrame:NSMakeRect(0, 100, NSWidth(frame), 500)];
    [surface addSubview:terminalHost];

    // Attach Lumen unified header below our controls
    if (LMHeaderClass()) {
        [LMHeaderClass() attachTo:surface title:@"Terminal" menuX:188];
    }

    [self layoutViews];
}

- (void)showWindow {
    if (![tabs count]) [self newTab:nil];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    LTTerminalView *active = [self activeTerminalView];
    if (active) {
        [window makeFirstResponder:active];
    }
    NSLog(@"LumenTerminal: ready tabs=%lu", (unsigned long)[tabs count]);
}

- (LTWindow *)window { return window; }
- (NSArray *)tabs { return tabs; }
- (NSInteger)activeIndex { return activeIndex; }
- (CGFloat)fontSize { return fontSize; }
- (BOOL)isFindVisible { return findVisible; }

- (LTTerminalTab *)activeTab {
    if (activeIndex < 0 || (NSUInteger)activeIndex >= [tabs count]) return nil;
    return [tabs objectAtIndex:(NSUInteger)activeIndex];
}

- (LTTerminalView *)activeTerminalView {
    return [[self activeTab] terminalView];
}

- (NSUInteger)runningSessionCount {
    NSUInteger running = 0;
    for (LTTerminalView *view in [self allTerminalViews]) {
        if (![view hasExited]) running++;
    }
    return running;
}

- (void)layoutViews {
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b);
    CGFloat h = NSHeight(b);
    CGFloat hh = ltHeaderHeight();
    CGFloat btnY = floor((hh - 30.0) / 2.0);

    [newTabButton setFrame:NSMakeRect(w - 44.0, btnY, 30.0, 30.0)];
    [clearButton setFrame:NSMakeRect(w - 80.0, btnY, 30.0, 30.0)];
    [findButton setFrame:NSMakeRect(w - 116.0, btnY, 30.0, 30.0)];
    [zoomPill setFrame:NSMakeRect(w - 220.0, btnY, 96.0, 30.0)];

    CGFloat y = hh;
    [tabStrip setFrame:NSMakeRect(0, y, w, kTabStripH)];
    y += kTabStripH;

    if (findVisible) {
        [findBar setHidden:NO];
        [findBar setFrame:NSMakeRect(0, y, w, kFindBarH)];
        [findBar layoutControls];
        y += kFindBarH;
    } else {
        [findBar setHidden:YES];
    }

    LTTerminalTab *active = [self activeTab];
    BOOL showExited = (active != nil && [active hasExited]);
    if (showExited) {
        [exitedBanner setHidden:NO];
        [exitedBanner setFrame:NSMakeRect(0, y, w, kExitedBannerH)];
        [exitedBanner layoutControls];
        y += kExitedBannerH;
    } else {
        [exitedBanner setHidden:YES];
    }

    CGFloat termH = MAX(40.0, h - y);
    [terminalHost setFrame:NSMakeRect(0, y, w, termH)];
    NSRect hostBounds = [terminalHost bounds];
    for (LTTerminalTab *tab in tabs) {
        [[tab rootView] setFrame:hostBounds];
    }

    [surface setNeedsDisplay:YES];
    [tabStrip setNeedsDisplay:YES];
}

- (void)syncChromeAndTitle {
    LTTerminalTab *active = [self activeTab];
    if (active && [tabs count] > 0) {
        NSString *t = [active title];
        if ([window isVisible] && [t length] > 0 && ![t isEqual:ltWindowTitle()]) {
            [window setTitle:[NSString stringWithFormat:@"%@ — %@", t, ltWindowTitle()]];
        } else {
            [window setTitle:ltWindowTitle()];
        }
    } else {
        [window setTitle:ltWindowTitle()];
    }
    [self layoutViews];
    [tabStrip ensureActiveTabVisible];
    if ([delegate respondsToSelector:@selector(terminalWindowDidChangeTabs:)]) {
        [delegate terminalWindowDidChangeTabs:self];
    }
}

// ============================================================================
// Terminal View Lifecycle & Notifications
// ============================================================================

- (LTTerminalView *)createPane:(NSString *)sessionID host:(NSString *)host directory:(NSString *)cwd {
    NSRect bounds = [terminalHost bounds];
    if (NSWidth(bounds) < 40 || NSHeight(bounds) < 40) {
        bounds = NSMakeRect(0, 0, 960, 540);
    }
    LTTerminalView *view = [[[LTTerminalView alloc] initWithFrame:bounds] autorelease];
    [view setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [view setFontSize:fontSize];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(terminalTitleDidChange:) name:LTTerminalTitleDidChange object:view];
    [nc addObserver:self selector:@selector(terminalDidExit:) name:LTTerminalDidExit object:view];
    [nc addObserver:self selector:@selector(terminalElevatedDidChange:) name:LTTerminalElevatedDidChange object:view];

    [view startSession:sessionID host:host directory:cwd];
    return view;
}

- (void)terminalTitleDidChange:(NSNotification *)note {
    LTTerminalView *view = [note object];
    for (NSUInteger i = 0; i < [tabs count]; i++) {
        LTTerminalTab *tab = [tabs objectAtIndex:i];
        if ([tab terminalView] == view) {
            [tab setTitle:[view terminalTitle]];
            if (ltTestLogging()) {
                NSLog(@"LumenTerminal: title tab=%lu title=<%@>", (unsigned long)i, [tab title]);
            }
            [self syncChromeAndTitle];
            return;
        }
    }
}

- (void)terminalDidExit:(NSNotification *)note {
    LTTerminalView *view = [note object];
    for (NSUInteger i = 0; i < [tabs count]; i++) {
        LTTerminalTab *tab = [tabs objectAtIndex:i];
        if ([tab terminalView] == view) {
            [tab setExited:YES];
            [tab setElevated:NO];
            if (ltTestLogging()) {
                NSLog(@"LumenTerminal: exited tab=%lu title=<%@>", (unsigned long)i, [tab title]);
            }
            [self syncChromeAndTitle];
            return;
        }
    }
}

- (void)terminalElevatedDidChange:(NSNotification *)note {
    LTTerminalView *view = [note object];
    for (NSUInteger i = 0; i < [tabs count]; i++) {
        LTTerminalTab *tab = [tabs objectAtIndex:i];
        if ([tab terminalView] == view) {
            BOOL next = [view isElevated];
            if ([tab isElevated] != next) {
                [tab setElevated:next];
                if (ltTestLogging()) {
                    NSLog(@"LumenTerminal: elevated tab=%lu elevated=%d",
                          (unsigned long)i, next ? 1 : 0);
                }
                [tabStrip setNeedsDisplay:YES];
                if ((NSInteger)i == activeIndex) {
                    [surface setNeedsDisplay:YES];
                }
            }
            return;
        }
    }
}

// ============================================================================
// Tab Management
// ============================================================================

- (NSString *)localDirectory {
    LTTerminalView *view = [self activeTerminalView];
    return [[view sessionHost] length] ? nil : [view workingDirectory];
}

- (void)newTab:(id)sender {
    [self openSession:nil host:nil directory:[self localDirectory]];
}

- (void)openSession:(NSString *)sessionID host:(NSString *)host directory:(NSString *)cwd {
    LTTerminalView *view = [self createPane:sessionID host:host directory:cwd];
    [terminalHost addSubview:view];
    LTTerminalTab *tab = [[[LTTerminalTab alloc] initWithView:view tabNumber:nextTabNumber++] autorelease];
    [tabs addObject:tab];
    [self selectTabAtIndex:(NSInteger)([tabs count] - 1)];
    if (ltTestLogging()) {
        NSLog(@"LumenTerminal: new-tab count=%lu active=%ld",
              (unsigned long)[tabs count], (long)activeIndex);
    }
}

- (NSArray *)allTerminalViews {
    NSMutableArray *views = [NSMutableArray array];
    for (LTTerminalTab *tab in tabs) [views addObjectsFromArray:[tab allTerminalViews]];
    return views;
}

- (NSDictionary *)workspaceLayout {
    NSMutableArray *savedTabs = [NSMutableArray array];
    for (LTTerminalTab *tab in tabs) {
        NSArray *views = [tab allTerminalViews];
        NSMutableArray *panes = [NSMutableArray array];
        for (LTTerminalView *view in views) {
            [panes addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [view sessionID] ?: @"", @"id", [view sessionHost] ?: @"", @"host",
                [view workingDirectory] ?: @"", @"cwd", nil]];
        }
        [savedTabs addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            panes, @"panes", ltSplitLayout([tab rootView]), @"tree",
            [NSNumber numberWithUnsignedInteger:[views indexOfObjectIdenticalTo:[tab terminalView]]], @"active", nil]];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:savedTabs, @"tabs",
        [NSNumber numberWithInteger:activeIndex], @"active",
        [NSNumber numberWithDouble:NSWidth([surface bounds])], @"width",
        [NSNumber numberWithDouble:NSHeight([surface bounds])], @"height",
        [NSNumber numberWithDouble:fontSize], @"fontSize", nil];
}

- (void)restoreWorkspaceLayout:(NSDictionary *)layout reconnect:(BOOL)reconnect {
    if ([tabs count]) return;
    CGFloat width = [[layout objectForKey:@"width"] doubleValue];
    CGFloat height = [[layout objectForKey:@"height"] doubleValue];
    NSRect screen = [[NSScreen mainScreen] visibleFrame];
    if (width >= 560 && height >= 380)
        [window setContentSize:NSMakeSize(MIN(width, NSWidth(screen)), MIN(height, NSHeight(screen)))];
    CGFloat size = [[layout objectForKey:@"fontSize"] doubleValue];
    if (size >= kMinFontSize && size <= kMaxFontSize) fontSize = size;
    for (NSDictionary *savedTab in [layout objectForKey:@"tabs"]) {
        NSMutableArray *views = [NSMutableArray array];
        for (NSDictionary *pane in [savedTab objectForKey:@"panes"]) {
            NSString *host = [pane objectForKey:@"host"];
            NSString *sid = reconnect ? [pane objectForKey:@"id"] : nil;
            // Missing IDs in a login layout request a fresh local shell.
            NSString *cwd = [host length] ? nil : [pane objectForKey:@"cwd"];
            [views addObject:[self createPane:sid host:([sid length] && [host length] ? host : nil)
                                    directory:[cwd length] ? cwd : nil]];
        }
        if (![views count]) continue;
        NSView *root = ltBuildPaneTree(views, NSMakeRange(0, [views count]), [savedTab objectForKey:@"tree"],
                                       [terminalHost bounds]);
        [terminalHost addSubview:root];
        NSUInteger selected = MIN([[savedTab objectForKey:@"active"] unsignedIntegerValue], [views count] - 1);
        LTTerminalTab *tab = [[[LTTerminalTab alloc] initWithView:[views objectAtIndex:selected]
                                                      tabNumber:nextTabNumber++] autorelease];
        [tabs addObject:tab];
    }
    if ([tabs count]) [self selectTabAtIndex:MIN([[layout objectForKey:@"active"] unsignedIntegerValue], [tabs count]-1)];
}

- (void)focusPane:(LTTerminalView *)view {
    LTTerminalTab *tab = [self activeTab];
    if ([tab terminalView] == view || ![[tab allTerminalViews] containsObject:view]) return;
    if (findVisible) [[tab terminalView] findText:@"" backwards:NO];
    [tab setTerminalView:view];
    [self syncChromeAndTitle];
    if (findVisible) [self performFindWithText:[findBar queryText] backwards:NO];
}

- (void)splitActivePaneVertically:(BOOL)vertical {
    LTTerminalView *view = [self activeTerminalView];
    NSRect frame = [view frame];
    if (!view || (vertical ? NSWidth(frame) < 320 : NSHeight(frame) < 180)) {
        NSBeep();
        return;
    }
    LTTerminalView *fresh = [self createPane:nil host:nil directory:[self localDirectory]];
    LTPaneSplit *split = [[[LTPaneSplit alloc] initWithFrame:frame] autorelease];
    [split setVertical:vertical];
    [[view superview] replaceSubview:view with:split];
    ltInstallPanes(split, view, fresh, 0.5);
    [window makeFirstResponder:fresh];
}

- (void)splitRight:(id)sender { [self splitActivePaneVertically:YES]; }
- (void)splitBelow:(id)sender { [self splitActivePaneVertically:NO]; }

- (void)nextPane:(id)sender {
    NSArray *panes = [[self activeTab] allTerminalViews];
    if ([panes count] < 2) return;
    NSUInteger index = [panes indexOfObjectIdenticalTo:[self activeTerminalView]];
    [window makeFirstResponder:[panes objectAtIndex:(index + 1) % [panes count]]];
}

- (void)closePane:(id)sender {
    LTTerminalView *view = [self activeTerminalView];
    if (![[view superview] isKindOfClass:[LTPaneSplit class]]) {
        [self closeActiveTab:sender];
    } else if ([view hasExited]) {
        [self forceClosePane:view];
    } else {
        [self presentConfirmationOfKind:4 tabIndex:activeIndex runningCount:1];
    }
}

- (void)forceClosePane:(LTTerminalView *)view {
    NSView *split = [view superview];
    if (![split isKindOfClass:[LTPaneSplit class]]) return;
    // A confirmation panel can remain open while the user switches tabs.
    LTTerminalTab *owner = nil;
    for (LTTerminalTab *tab in tabs) {
        if ([tab terminalView] == view) { owner = tab; break; }
    }
    if (!owner) return;
    NSArray *children = [split subviews];
    NSView *other = [children objectAtIndex:([children objectAtIndex:0] == view ? 1 : 0)];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:nil object:view];
    [view stopShell];
    [other retain];
    [other removeFromSuperview];
    [other setFrame:[split frame]];
    [[split superview] replaceSubview:split with:other];
    NSView *next = other;
    while ([next isKindOfClass:[LTPaneSplit class]]) next = [[next subviews] objectAtIndex:0];
    [owner setTerminalView:(LTTerminalView *)next];
    [other release];
    [self selectTabAtIndex:activeIndex];
}

- (void)selectTabAtIndex:(NSInteger)index {
    if (index < 0 || (NSUInteger)index >= [tabs count]) return;
    activeIndex = index;
    NSRect hostBounds = [terminalHost bounds];
    for (NSUInteger i = 0; i < [tabs count]; i++) {
        NSView *v = [[tabs objectAtIndex:i] rootView];
        BOOL isActive = ((NSInteger)i == activeIndex);
        [v setFrame:hostBounds];
        [v setHidden:!isActive];
    }
    [self syncChromeAndTitle];

    if (findVisible) {
        [[self activeTerminalView] findText:@"" backwards:NO];
        [self performFindWithText:[findBar queryText] backwards:NO];
    }
    // Keep keyboard focus in the terminal unless the Find field is actively being edited
    BOOL findFocused = (findVisible && [[findBar queryField] currentEditor] != nil);
    if (!findFocused) {
        LTTerminalView *activeView = [self activeTerminalView];
        if (activeView) {
            [window makeFirstResponder:activeView];
        }
    }
    if (ltTestLogging()) {
        NSLog(@"LumenTerminal: select-tab active=%ld title=<%@>",
              (long)activeIndex, [[self activeTab] title]);
    }
}

- (void)selectPreviousTab:(id)sender {
    if ([tabs count] <= 1) return;
    NSInteger next = (activeIndex - 1 + (NSInteger)[tabs count]) % (NSInteger)[tabs count];
    [self selectTabAtIndex:next];
}

- (void)selectNextTab:(id)sender {
    if ([tabs count] <= 1) return;
    NSInteger next = (activeIndex + 1) % (NSInteger)[tabs count];
    [self selectTabAtIndex:next];
}

- (void)restartActiveTab:(id)sender {
    LTTerminalTab *tab = [self activeTab];
    if (!tab) return;
    LTTerminalView *oldView = [tab terminalView];
    LTTerminalView *fresh = [self createPane:nil host:nil directory:[self localDirectory]];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:nil object:oldView];
    [oldView stopShell];
    [fresh setFrame:[oldView frame]];
    [[oldView superview] replaceSubview:oldView with:fresh];
    [tab setTerminalView:fresh];
    [self selectTabAtIndex:activeIndex];
    if (ltTestLogging()) {
        NSLog(@"LumenTerminal: restart-tab active=%ld", (long)activeIndex);
    }
}

- (void)closeActiveTab:(id)sender {
    if (activeIndex < 0) return;
    [self requestCloseTabAtIndex:activeIndex];
}

- (void)requestCloseTabAtIndex:(NSInteger)index {
    if (index < 0 || (NSUInteger)index >= [tabs count]) return;
    LTTerminalTab *tab = [tabs objectAtIndex:(NSUInteger)index];
    NSUInteger running = 0;
    for (LTTerminalView *view in [tab allTerminalViews]) {
        if (![view hasExited]) running++;
    }
    if (running) [self presentConfirmationOfKind:1 tabIndex:index runningCount:running];
    else [self forceCloseTabAtIndex:index];
}

- (void)forceCloseTabAtIndex:(NSInteger)index {
    if (index < 0 || (NSUInteger)index >= [tabs count]) return;
    LTTerminalTab *tab = [[[tabs objectAtIndex:(NSUInteger)index] retain] autorelease];
    for (LTTerminalView *v in [tab allTerminalViews]) {
        [[NSNotificationCenter defaultCenter] removeObserver:self name:nil object:v];
        [v stopShell];
    }
    [[tab rootView] removeFromSuperview];
    [tabs removeObjectAtIndex:(NSUInteger)index];
    if (ltTestLogging()) {
        NSLog(@"LumenTerminal: closed-tab index=%ld remaining=%lu",
              (long)index, (unsigned long)[tabs count]);
    }

    if ([tabs count] == 0) {
        activeIndex = -1;
        closingConfirmed = YES;
        [window close];
        return;
    }

    if (activeIndex >= (NSInteger)[tabs count]) {
        activeIndex = (NSInteger)[tabs count] - 1;
    } else if (index < activeIndex) {
        activeIndex--;
    }
    [self selectTabAtIndex:activeIndex];
}

- (void)stopAllSessions {
    for (LTTerminalView *v in [self allTerminalViews]) {
        [[NSNotificationCenter defaultCenter] removeObserver:self name:nil object:v];
        [v stopShell];
    }
}

// ============================================================================
// Terminal Actions (Copy / Paste / Clear Scrollback / Find / Zoom)
// ============================================================================

- (void)copyFromActiveTerminal:(id)sender {
    if (findVisible && [[findBar queryField] currentEditor]) {
        [[[findBar queryField] currentEditor] copy:sender];
        return;
    }
    LTTerminalView *v = [self activeTerminalView];
    if (v) {
        [v copy:sender];
        if (ltTestLogging()) NSLog(@"LumenTerminal: copy active=%ld", (long)activeIndex);
    }
}

- (void)pasteToActiveTerminal:(id)sender {
    if (findVisible && [[findBar queryField] currentEditor]) {
        [[[findBar queryField] currentEditor] paste:sender];
        return;
    }
    LTTerminalView *v = [self activeTerminalView];
    if (v) {
        [v paste:sender];
        if (ltTestLogging()) NSLog(@"LumenTerminal: paste active=%ld", (long)activeIndex);
    }
}

- (void)clearScrollback:(id)sender {
    LTTerminalView *v = [self activeTerminalView];
    if (v) {
        [v clearScrollback:sender];
        if (ltTestLogging()) NSLog(@"LumenTerminal: clear-scrollback active=%ld", (long)activeIndex);
    }
}

- (void)toggleFindBar:(id)sender {
    if (findVisible) [self hideFindBar:sender];
    else [self showFindBar:sender];
}

- (void)showFindBar:(id)sender {
    findVisible = YES;
    [findButton setActiveState:YES];
    [self layoutViews];
    [findBar focusQueryField];
    if (ltTestLogging()) NSLog(@"LumenTerminal: find-open");
}

- (void)hideFindBar:(id)sender {
    if (!findVisible) return;
    findVisible = NO;
    [findButton setActiveState:NO];
    [self layoutViews];
    LTTerminalView *v = [self activeTerminalView];
    if (v) [window makeFirstResponder:v];
    if (ltTestLogging()) NSLog(@"LumenTerminal: find-close");
}

- (void)performFindWithText:(NSString *)text backwards:(BOOL)backwards {
    LTTerminalView *v = [self activeTerminalView];
    [v findText:text backwards:backwards];
    [findBar setNeedsDisplay:YES];
    if (ltTestLogging()) {
        NSLog(@"LumenTerminal: find text=<%@> backwards=%d", text, backwards ? 1 : 0);
    }
}

- (void)findNext:(id)sender {
    if (!findVisible) {
        [self showFindBar:sender];
        return;
    }
    [self performFindWithText:[findBar queryText] backwards:NO];
}

- (void)findPrevious:(id)sender {
    if (!findVisible) {
        [self showFindBar:sender];
        return;
    }
    [self performFindWithText:[findBar queryText] backwards:YES];
}

- (void)applyFontSize:(CGFloat)newSize {
    if (newSize < kMinFontSize) newSize = kMinFontSize;
    if (newSize > kMaxFontSize) newSize = kMaxFontSize;
    fontSize = newSize;
    for (LTTerminalView *view in [self allTerminalViews]) [view setFontSize:fontSize];
    [zoomPill setNeedsDisplay:YES];
    if (ltTestLogging()) {
        NSLog(@"LumenTerminal: zoom fontSize=%.1f", (double)fontSize);
    }
}

- (void)zoomIn:(id)sender {
    [self applyFontSize:fontSize + kFontStep];
}

- (void)zoomOut:(id)sender {
    [self applyFontSize:fontSize - kFontStep];
}

- (void)zoomReset:(id)sender {
    [self applyFontSize:LTBaseSize()];
}

// ============================================================================
// Safe Close Confirmation Dialog
// ============================================================================

- (void)dismissConfirmWindow {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(confirmKeep:) object:nil];
    if (confirmWindow) {
        [confirmWindow setDelegate:nil];
        [confirmWindow orderOut:nil];
        [confirmWindow close];
        [confirmWindow release];
        confirmWindow = nil;
    }
    rememberKeep = nil;
    [pendingViews release];
    pendingViews = nil;
    confirmKind = 0;
    pendingCloseTabIndex = -1;
}

- (NSArray *)viewsForCloseKind:(NSInteger)kind tabIndex:(NSInteger)index {
    if (kind == 3) return [delegate allTerminalViews];
    if (kind == 2) return [self allTerminalViews];
    if (index < 0 || (NSUInteger)index >= [tabs count]) return nil;
    LTTerminalTab *tab = [tabs objectAtIndex:(NSUInteger)index];
    if (kind == 1) return [tab allTerminalViews];
    return [NSArray arrayWithObject:[tab terminalView]];
}

- (void)presentConfirmationOfKind:(NSInteger)kind tabIndex:(NSInteger)index runningCount:(NSUInteger)count {
    if (confirmKind == 3 || (confirmWindow && kind != 3)) {
        [confirmWindow makeKeyAndOrderFront:nil];
        return;
    }
    [self dismissConfirmWindow];
    confirmKind = kind;
    pendingCloseTabIndex = index;
    pendingViews = [[self viewsForCloseKind:kind tabIndex:index] copy];
    BOOL resumable = [pendingViews count] > 0;
    BOOL remote = NO, local = NO;
    for (LTTerminalView *view in pendingViews) {
        if ([view hasExited]) continue;
        if (![view sessionID]) resumable = NO;
        if ([[view sessionHost] length]) remote = YES;
        else local = YES;
    }
    if (resumable && [[NSUserDefaults standardUserDefaults] boolForKey:@"LTKeepOnClose"]) {
        // Wait for applicationShouldTerminate: to return NSTerminateLater.
        [self performSelector:@selector(confirmKeep:) withObject:nil afterDelay:0];
        return;
    }

    NSString *title = kind == 1 ? @"Close Tab" : kind == 2 ? @"Close Window" :
                      kind == 3 ? @"Quit Terminal" : @"Close Pane";
    NSString *subject = count == 1 ? @"this session" :
        [NSString stringWithFormat:@"%lu sessions", (unsigned long)count];
    NSString *heading = [NSString stringWithFormat:resumable ? @"Keep %@ running?" : @"End %@?", subject];
    NSString *message = resumable
        ? @"Your work can continue in the background. Open Running Sessions to resume it later. Ending a session stops its running programs."
        : @"A session cannot run in the background. Closing will end the selected sessions and their running programs.";
    if (remote && !local) {
        heading = @"Disconnect from the remote host?";
        message = @"The remote sessions will keep running. Use Running Sessions to reconnect or end them.";
    } else if (remote) {
        message = resumable
            ? @"Remote sessions will stay open. Keep local sessions running too, or end just the local ones."
            : @"Some local sessions cannot run in the background. Closing ends local sessions and disconnects remote ones.";
    }
    NSRect wr = NSMakeRect(0, 0, 480, resumable ? 210 : 178);
    LTConfirmWindow *cw = [[LTConfirmWindow alloc] initWithContentRect:wr
        styleMask:NSTitledWindowMask | NSClosableWindowMask
          backing:NSBackingStoreBuffered defer:NO];
    [cw setReleasedWhenClosed:NO];
    [cw setTitle:title];
    [cw setDelegate:(id)self];
    [cw setConfirmTarget:self confirmAction:resumable ? @selector(confirmKeep:) : @selector(confirmDialogCancel:)
            cancelAction:@selector(confirmDialogCancel:)];
    LTConfirmContentView *cv = [[[LTConfirmContentView alloc] initWithFrame:wr heading:heading message:message] autorelease];
    [cw setContentView:cv];
    CGFloat y = NSHeight(wr) - 48;
    if (resumable) {
        rememberKeep = [[[NSButton alloc] initWithFrame:NSMakeRect(74, 108, 386, 26)] autorelease];
        [rememberKeep setButtonType:NSSwitchButton];
        [rememberKeep setFont:LMFont(12.5, NO)];
        [rememberKeep setTitle:@"Always keep sessions running when closing"];
        [cv addSubview:rememberKeep];
        makeLTPillButton(cv, remote && !local ? @"Disconnect" : @"Keep Running", NSMakeRect(330, y, 132, 34),
                         LTPillPrimary, self, @selector(confirmKeep:));
    }
    makeLTPillButton(cv, @"Cancel", NSMakeRect(resumable ? 228 : 370, y, 92, 34),
                     LTPillSecondary, self, @selector(confirmDialogCancel:));
    if (local || !resumable) {
        NSString *endTitle = remote ? @"End Local" : count == 1 ? @"End Session" : @"End Sessions";
        makeLTPillButton(cv, endTitle, NSMakeRect(18, y, 132, 34),
                         LTPillDestructive, self, @selector(confirmDialogAccept:));
    }

    confirmWindow = cw;
    NSRect pf = [window frame];
    NSRect cf = [confirmWindow frame];
    CGFloat cx = NSMinX(pf) + floor((NSWidth(pf) - NSWidth(cf)) / 2.0);
    CGFloat cy = NSMinY(pf) + floor((NSHeight(pf) - NSHeight(cf)) / 2.0);
    [confirmWindow setFrameOrigin:NSMakePoint(cx, cy)];
    [confirmWindow makeKeyAndOrderFront:nil];

    if (ltTestLogging()) {
        NSLog(@"LumenTerminal: confirm-open kind=%ld title=<%@>", (long)confirmKind, title);
    }
}

- (void)presentQuitConfirmationWithRunningCount:(NSUInteger)count {
    [self presentConfirmationOfKind:3 tabIndex:-1 runningCount:count];
}

- (void)confirmDialogCancel:(id)sender {
    NSInteger kind = confirmKind;
    [self dismissConfirmWindow];
    if (kind == 3) [delegate terminalWindowDidConfirmQuit:NO];
    [window makeKeyAndOrderFront:nil];
    LTTerminalView *active = [self activeTerminalView];
    if (active) [window makeFirstResponder:active];
}

- (void)finishCloseKeepingSessions:(BOOL)keep {
    NSInteger kind = confirmKind;
    NSInteger idx = pendingCloseTabIndex;
    NSArray *views = [self viewsForCloseKind:kind tabIndex:idx];
    // This dialog is nonmodal. Never close a replacement tab or new pane.
    if (!kind || (kind == 4 && idx != activeIndex) || ![views isEqualToArray:pendingViews]) {
        [self confirmDialogCancel:nil];
        return;
    }
    if (keep) {
        if ([rememberKeep state] == NSOnState)
            [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LTKeepOnClose"];
        if (kind == 3) [delegate detachAllSessions];
        else for (LTTerminalView *view in views) [view detachShell];
    }
    [self dismissConfirmWindow];
    if (kind == 1) {
        [self forceCloseTabAtIndex:idx];
    } else if (kind == 2) {
        closingConfirmed = YES;
        [window close];
    } else if (kind == 3) {
        [delegate terminalWindowDidConfirmQuit:YES];
    } else if (kind == 4) {
        [self forceClosePane:[views objectAtIndex:0]];
    }
}

- (void)confirmKeep:(id)sender { [self finishCloseKeepingSessions:YES]; }
- (void)confirmDialogAccept:(id)sender { [self finishCloseKeepingSessions:NO]; }

// ============================================================================
// NSWindowDelegate
// ============================================================================

- (BOOL)windowShouldClose:(id)sender {
    if (sender == confirmWindow) {
        [self confirmDialogCancel:sender];
        return NO;
    }
    if (sender != window) return YES;
    if (closingConfirmed) return YES;

    NSUInteger running = [self runningSessionCount];
    if (running == 0) {
        [self stopAllSessions];
        return YES;
    }

    [self presentConfirmationOfKind:2 tabIndex:-1 runningCount:running];
    return NO;
}

- (void)windowWillClose:(NSNotification *)note {
    if ([note object] == window) {
        [self dismissConfirmWindow];
        [self stopAllSessions];
        if ([delegate respondsToSelector:@selector(terminalWindowWillClose:)]) {
            [delegate terminalWindowWillClose:self];
        }
    }
}

- (void)windowDidBecomeKey:(NSNotification *)note {
    if ([note object] == window) {
        BOOL findFocused = (findVisible && [[findBar queryField] currentEditor] != nil);
        if (!findFocused) {
            LTTerminalView *active = [self activeTerminalView];
            if (active) [window makeFirstResponder:active];
        }
        if ([delegate respondsToSelector:@selector(terminalWindowDidChangeTabs:)]) {
            [delegate terminalWindowDidChangeTabs:self];
        }
        [surface setNeedsDisplay:YES];
    }
}

- (void)windowDidResignKey:(NSNotification *)note {
    if ([note object] == window) {
        [tabStrip clearHover];
        [surface setNeedsDisplay:YES];
    }
}

// ============================================================================
// Keyboard Shortcuts (Terminal-safe: plain Ctrl+<letter> passes to shell!)
// ============================================================================

- (unichar)normalizedCharacterForEvent:(NSEvent *)event {
    NSString *ign = [event charactersIgnoringModifiers];
    if ([ign length] > 0) {
        unichar c = [ign characterAtIndex:0];
        if (c == NSTabCharacter || c == NSBackTabCharacter || c == '\r' || c == '\n' || c == 8 || c == 27) {
            return c;
        }
        if (c >= 'A' && c <= 'Z') return (unichar)(c + ('a' - 'A'));
        if (c >= 1 && c <= 26) return (unichar)('a' + c - 1);
        return c;
    }
    NSString *chars = [event characters];
    if ([chars length] > 0) {
        unichar c = [chars characterAtIndex:0];
        if (c == NSTabCharacter || c == NSBackTabCharacter || c == '\r' || c == '\n' || c == 8 || c == 27) {
            return c;
        }
        if (c >= 'A' && c <= 'Z') return (unichar)(c + ('a' - 'A'));
        if (c >= 1 && c <= 26) return (unichar)('a' + c - 1);
        return c;
    }
    return 0;
}

- (BOOL)handleKeyEquivalentEvent:(NSEvent *)event {
    if ([event type] != NSKeyDown) return NO;

    NSUInteger flags = [event modifierFlags];
    BOOL hasCtrl = ((flags & NSCommandKeyMask) != 0) || ((flags & NSControlKeyMask) != 0);
    BOOL hasShift = ((flags & NSShiftKeyMask) != 0);
    BOOL hasAlt = ((flags & NSAlternateKeyMask) != 0);
    unichar ch = [self normalizedCharacterForEvent:event];

    BOOL findFocused = (findVisible && [[findBar queryField] currentEditor] != nil);
    BOOL contextMenuOpen = [[[window firstResponder] className] isEqualToString:@"LTContextMenuView"];
    if (contextMenuOpen && !hasCtrl && !hasAlt && !hasShift) {
        return NO;
    }

    if (!findFocused && !contextMenuOpen && ch == NSInsertFunctionKey && !hasAlt) {
        if (hasShift && !hasCtrl) {
            [self pasteToActiveTerminal:nil];
            return YES;
        }
        if (hasCtrl && !hasShift) {
            [self copyFromActiveTerminal:nil];
            return YES;
        }
    }

    // Escape dismisses Find bar
    if (ch == 27 && !hasCtrl && !hasAlt && findVisible) {
        [self hideFindBar:nil];
        return YES;
    }

    // F3 / Shift+F3 find navigation
    if (ch == NSF3FunctionKey && !hasCtrl && !hasAlt) {
        if (hasShift) [self findPrevious:nil];
        else [self findNext:nil];
        return YES;
    }

    // Alt+1..9 direct tab switch (without Ctrl)
    if (hasAlt && !hasCtrl && ch >= '1' && ch <= '9') {
        NSInteger targetIdx = (NSInteger)(ch - '1');
        if (ch == '9' && [tabs count] > 9) {
            targetIdx = (NSInteger)[tabs count] - 1;
        }
        if (targetIdx >= 0 && (NSUInteger)targetIdx < [tabs count]) {
            [self selectTabAtIndex:targetIdx];
            return YES;
        }
    }

    if (!hasCtrl) return NO;

    // Ctrl+Tab / Ctrl+Shift+Tab
    if (ch == NSTabCharacter || ch == NSBackTabCharacter) {
        if (hasShift || ch == NSBackTabCharacter) [self selectPreviousTab:nil];
        else [self selectNextTab:nil];
        return YES;
    }

    // Ctrl+PageUp / Ctrl+PageDown
    if (ch == NSPageUpFunctionKey) {
        [self selectPreviousTab:nil];
        return YES;
    }
    if (ch == NSPageDownFunctionKey) {
        [self selectNextTab:nil];
        return YES;
    }

    // Zoom: Ctrl+= / Ctrl++ / Ctrl+- / Ctrl+0
    if (ch == '=' || ch == '+') {
        [self zoomIn:nil];
        return YES;
    }
    if (ch == '-' && !hasShift) {
        [self zoomOut:nil];
        return YES;
    }
    if (ch == '0' && !hasShift) {
        [self zoomReset:nil];
        return YES;
    }

    // Ctrl+Shift+<letter> terminal app commands (plain Ctrl+<letter> MUST reach the shell!)
    if (hasShift && !hasAlt) {
        switch (ch) {
            case 'd': [self splitRight:nil]; return YES;
            case 'e': [self splitBelow:nil]; return YES;
            case 'p': [self nextPane:nil]; return YES;
            case 'x': [self closePane:nil]; return YES;
            case 'r': [delegate resumeLastSession:nil]; return YES;
            case 'm': [delegate showSessions:nil]; return YES;
            case 's': [delegate saveWorkspace:nil]; return YES;
            case 'o': [delegate openWorkspace:nil]; return YES;
            case 't': [self newTab:nil]; return YES;
            case 'w': [self closeActiveTab:nil]; return YES;
            case 'n':
                if ([delegate respondsToSelector:@selector(newWindow:)]) {
                    [delegate newWindow:nil];
                }
                return YES;
            case 'c': [self copyFromActiveTerminal:nil]; return YES;
            case 'v': [self pasteToActiveTerminal:nil]; return YES;
            case 'f': [self toggleFindBar:nil]; return YES;
            case 'k': [self clearScrollback:nil]; return YES;
            case 'q': [NSApp terminate:nil]; return YES;
            case 'g': [self findPrevious:nil]; return YES;
            default: break;
        }
    }

    // Never let GNUstep's NSMenu steal Control+<key> chords (e.g. Ctrl+C, Ctrl+X,
    // Ctrl+O, Ctrl+W, Ctrl+Shift+Arrow) from the active terminal session.
    if ((flags & NSCommandKeyMask) != 0) {
        if (!findFocused && !contextMenuOpen) {
            LTTerminalView *active = [self activeTerminalView];
            if (active) {
                [active keyDown:event];
                return YES;
            }
        }
    }

    return NO;
}

@end
