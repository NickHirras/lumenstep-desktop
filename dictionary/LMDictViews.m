// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMDictViews.h"
#include <math.h>

static const CGFloat kDictSidebarW  = 272.0;
static const CGFloat kDictHeaderH   = 59.0;
static const CGFloat kDictStandH    = 50.0;
static const CGFloat kDictBannerH   = 76.0;
static const CGFloat kDictFooterH   = 32.0;
static const CGFloat kDictRowH      = 38.0;

enum {
    LMDictCtrlNone = -1,
    LMDictCtrlBack = 0,
    LMDictCtrlForward,
    LMDictCtrlTabSearch,
    LMDictCtrlTabHistory,
    LMDictCtrlTabFavorites,
    LMDictCtrlClearHistory,
    LMDictCtrlFavoriteBtn,
    LMDictCtrlCopyBtn,
    LMDictCtrlRandomBtn,
    LMDictCtrlFilterBase = 100
};

static void drawRoundedStroke(NSRect r, int hex, CGFloat radius, CGFloat width) {
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5)
                                                         xRadius:radius
                                                         yRadius:radius];
    [path setLineWidth:width];
    [LMColor(hex) setStroke];
    [path stroke];
}

static void drawCenterLabelColor(NSString *text, NSRect r, CGFloat size, BOOL bold, NSColor *color) {
    if (![text length]) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(size, bold), NSFontAttributeName,
        color, NSForegroundColorAttributeName,
        nil];
    NSString *fit = LMFit(text, NSWidth(r) - 6.0, attrs);
    NSSize sz = [fit sizeWithAttributes:attrs];
    CGFloat x = NSMidX(r) - sz.width * 0.5;
    CGFloat y = NSMidY(r) - sz.height * 0.5;
    [fit drawAtPoint:NSMakePoint(floor(x), floor(y)) withAttributes:attrs];
}

static void drawCenterLabel(NSString *text, NSRect r, CGFloat size, BOOL bold, int hex) {
    drawCenterLabelColor(text, r, size, bold, LMColor(hex));
}

// ============================================================================
// LMDictSearchFieldCell & LMDictFieldEditor (Dark Mode + Always-visible placeholder)
// ============================================================================

@interface LMDictSearchFieldCell : NSSearchFieldCell {
    NSString *dictPlaceholder;
}
- (void)setDictPlaceholder:(NSString *)text;
@end

@implementation LMDictSearchFieldCell
- (void)dealloc {
    [dictPlaceholder release];
    [super dealloc];
}
- (void)setDictPlaceholder:(NSString *)text {
    [dictPlaceholder release];
    dictPlaceholder = [text copy];
    [super setPlaceholderString:nil];
}
- (NSString *)placeholderString {
    return dictPlaceholder ?: [super placeholderString];
}
- (void)drawInteriorWithFrame:(NSRect)cellFrame inView:(NSView *)controlView {
    [super drawInteriorWithFrame:cellFrame inView:controlView];
    if ([dictPlaceholder length] && [[self stringValue] length] == 0) {
        BOOL editing = [controlView isKindOfClass:[NSControl class]] &&
                       ([(NSControl *)controlView currentEditor] != nil);
        if (!editing) {
            NSRect tr = [self titleRectForBounds:cellFrame];
            if (NSWidth(tr) < 12.0) tr = NSInsetRect(cellFrame, 26.0, 2.0);
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                [self font] ?: LMFont(13.0, NO), NSFontAttributeName,
                LMColorMuted(), NSForegroundColorAttributeName, nil];
            NSString *fit = LMFit(dictPlaceholder, MAX(1.0, NSWidth(tr) - 4.0), attrs);
            NSSize sz = [fit sizeWithAttributes:attrs];
            CGFloat ty = NSMinY(tr) + floor((NSHeight(tr) - sz.height) * 0.5);
            [fit drawAtPoint:NSMakePoint(NSMinX(tr) + 2.0, ty) withAttributes:attrs];
        }
    }
}
@end

@interface LMDictFieldEditor : NSTextView {
    NSString *placeholderText;
}
- (void)setPlaceholderText:(NSString *)text;
- (void)applyThemeColors;
@end

@implementation LMDictFieldEditor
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
            [self font] ?: LMFont(13.0, NO), NSFontAttributeName,
            LMColorMuted(), NSForegroundColorAttributeName, nil];
        NSString *fit = LMFit(placeholderText, MAX(1.0, NSWidth(b) - inset.width * 2.0 - 6.0), attrs);
        NSSize sz = [fit sizeWithAttributes:attrs];
        CGFloat ty = floor((NSHeight(b) - sz.height) * 0.5);
        [fit drawAtPoint:NSMakePoint(inset.width + 3.0, MAX(inset.height, ty)) withAttributes:attrs];
    }
}
@end

static void drawVectorStar(NSPoint center, CGFloat outerR, BOOL filled, int fillHex, int strokeHex) {
    NSBezierPath *star = [NSBezierPath bezierPath];
    CGFloat innerR = outerR * 0.44;
    for (int i = 0; i < 10; i++) {
        CGFloat angle = -M_PI * 0.5 + (CGFloat)i * (M_PI / 5.0);
        CGFloat rad = (i % 2 == 0) ? outerR : innerR;
        NSPoint pt = NSMakePoint(center.x + cos(angle) * rad, center.y + sin(angle) * rad);
        if (i == 0) [star moveToPoint:pt];
        else [star lineToPoint:pt];
    }
    [star closePath];
    if (filled) {
        [LMColor(fillHex) setFill];
        [star fill];
    }
    [star setLineWidth:1.2];
    [LMColor(strokeHex) setStroke];
    [star stroke];
}

// ============================================================================
// LMDictSurfaceView
// ============================================================================

@implementation LMDictSurfaceView

- (id)initWithFrame:(NSRect)frame controller:(LMDictController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    hoveredRow = -1;
    hoveredCtrl = LMDictCtrlNone;
    listScroll = 0.0;
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (CGFloat)headerHeight {
    return LMHeaderClass() ? kDictHeaderH : kDictStandH;
}

- (void)resetListScroll {
    listScroll = 0.0;
}

- (NSArray *)filterButtonsSpec {
    NSMutableArray *list = [NSMutableArray array];
    [list addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"all", @"id", @"All", @"label", nil]];
    NSArray *dbs = [[controller store] databases];
    NSUInteger maxShow = MIN([dbs count], (NSUInteger)3);
    for (NSUInteger i = 0; i < maxShow; i++) {
        LMDictDatabase *db = [dbs objectAtIndex:i];
        NSString *lbl = [[db dictId] isEqualToString:@"wn"] ? @"WordNet" :
                        ([[db dictId] isEqualToString:@"gcide"] ? @"GCIDE" : [db shortBadge]);
        [list addObject:[NSDictionary dictionaryWithObjectsAndKeys:[db dictId], @"id", lbl, @"label", nil]];
    }
    return list;
}

- (NSRect)rectForControl:(NSInteger)ctrl {
    NSRect b = [self bounds];
    CGFloat hh = [self headerHeight];
    CGFloat hy = floor((hh - 28.0) * 0.5);
    CGFloat mainX = kDictSidebarW;
    CGFloat mainW = NSWidth(b) - mainX;

    switch (ctrl) {
        case LMDictCtrlBack:
            return NSMakeRect(mainX + 14.0, hy, 28.0, 28.0);
        case LMDictCtrlForward:
            return NSMakeRect(mainX + 46.0, hy, 28.0, 28.0);
        case LMDictCtrlTabSearch:
            return NSMakeRect(13.0, hh + 12.0, 78.0, 26.0);
        case LMDictCtrlTabHistory:
            return NSMakeRect(93.0, hh + 12.0, 82.0, 26.0);
        case LMDictCtrlTabFavorites:
            return NSMakeRect(177.0, hh + 12.0, 82.0, 26.0);
        case LMDictCtrlClearHistory:
            if ([controller activeTab] != LMDictTabHistory) return NSZeroRect;
            return NSMakeRect(kDictSidebarW - 60.0, hh + 48.0, 48.0, 20.0);
        case LMDictCtrlRandomBtn:
            return NSMakeRect(NSWidth(b) - 86.0, hh + 22.0, 70.0, 30.0);
        case LMDictCtrlCopyBtn:
            return NSMakeRect(NSWidth(b) - 154.0, hh + 22.0, 62.0, 30.0);
        case LMDictCtrlFavoriteBtn:
            return NSMakeRect(NSWidth(b) - 246.0, hh + 22.0, 86.0, 30.0);
        default:
            break;
    }

    if (ctrl >= LMDictCtrlFilterBase) {
        NSArray *specs = [self filterButtonsSpec];
        NSInteger idx = ctrl - LMDictCtrlFilterBase;
        if (idx >= 0 && (NSUInteger)idx < [specs count]) {
            // Right-aligned filter pills in the top header
            CGFloat totalW = 0.0;
            CGFloat widths[4] = { 38.0, 66.0, 56.0, 60.0 };
            for (NSUInteger i = 0; i < [specs count] && i < 4; i++) {
                NSString *lbl = [[specs objectAtIndex:i] objectForKey:@"label"];
                widths[i] = MAX(36.0, ceil([lbl sizeWithAttributes:
                    [NSDictionary dictionaryWithObject:LMFont(11.5, YES) forKey:NSFontAttributeName]].width) + 16.0);
                totalW += widths[i] + (i > 0 ? 4.0 : 0.0);
            }
            CGFloat startX = NSWidth(b) - 16.0 - totalW;
            if (startX < mainX + 260.0) return NSZeroRect;
            CGFloat x = startX;
            for (NSInteger i = 0; i < idx; i++) x += widths[i] + 4.0;
            return NSMakeRect(floor(x), hy + 2.0, widths[idx], 24.0);
        }
    }
    (void)mainW;
    return NSZeroRect;
}

- (NSRect)searchFieldRect {
    NSRect b = [self bounds];
    CGFloat hh = [self headerHeight];
    CGFloat hy = floor((hh - 30.0) * 0.5);
    CGFloat left = kDictSidebarW + 84.0;
    NSRect firstFilter = [self rectForControl:LMDictCtrlFilterBase];
    CGFloat right = NSIsEmptyRect(firstFilter) ? (NSWidth(b) - 18.0) : (NSMinX(firstFilter) - 14.0);
    CGFloat w = MAX(140.0, right - left);
    return NSMakeRect(left, hy, w, 30.0); // LumenTheme centers text in fields of 30 or more.
}

- (NSRect)sidebarListRect {
    NSRect b = [self bounds];
    CGFloat hh = [self headerHeight];
    CGFloat top = hh + 48.0;
    if ([controller activeTab] == LMDictTabHistory) top += 26.0;
    return NSMakeRect(8.0, top, kDictSidebarW - 16.0, MAX(40.0, NSHeight(b) - top - kDictFooterH - 6.0));
}

- (NSRect)readerScrollRect {
    NSRect b = [self bounds];
    CGFloat top = [self headerHeight] + kDictBannerH;
    return NSMakeRect(kDictSidebarW, top, NSWidth(b) - kDictSidebarW, MAX(80.0, NSHeight(b) - top));
}

- (void)layoutChildViews {
    [[controller searchField] setFrame:[self searchFieldRect]];
    [[controller scrollView] setFrame:[self readerScrollRect]];
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [self layoutChildViews];
}

- (BOOL)ownsHeaderPoint:(NSPoint)point {
    if (NSPointInRect(point, [self rectForControl:LMDictCtrlBack]) ||
        NSPointInRect(point, [self rectForControl:LMDictCtrlForward]) ||
        NSPointInRect(point, [self searchFieldRect])) {
        return YES;
    }
    NSArray *specs = [self filterButtonsSpec];
    for (NSUInteger i = 0; i < [specs count]; i++) {
        if (NSPointInRect(point, [self rectForControl:LMDictCtrlFilterBase + (NSInteger)i])) return YES;
    }
    return NO;
}

- (NSInteger)hitControlAt:(NSPoint)p {
    for (NSInteger c = LMDictCtrlBack; c <= LMDictCtrlRandomBtn; c++) {
        NSRect r = [self rectForControl:c];
        if (!NSIsEmptyRect(r) && NSPointInRect(p, r)) return c;
    }
    NSArray *specs = [self filterButtonsSpec];
    for (NSUInteger i = 0; i < [specs count]; i++) {
        NSRect r = [self rectForControl:LMDictCtrlFilterBase + (NSInteger)i];
        if (!NSIsEmptyRect(r) && NSPointInRect(p, r)) return LMDictCtrlFilterBase + (NSInteger)i;
    }
    return LMDictCtrlNone;
}

- (NSInteger)hitSidebarRowAt:(NSPoint)p {
    NSRect lr = [self sidebarListRect];
    if (!NSPointInRect(p, lr)) return -1;
    NSArray *items = [controller visibleSidebarItems];
    CGFloat relY = p.y - NSMinY(lr) + listScroll;
    if (relY < 0) return -1;
    NSInteger row = (NSInteger)(relY / kDictRowH);
    if (row >= 0 && (NSUInteger)row < [items count]) return row;
    return -1;
}

- (void)drawPill:(NSRect)r label:(NSString *)label active:(BOOL)active hovered:(BOOL)hovered accent:(BOOL)accent {
    int fill = active ? (accent ? 0x4263eb : 0xffffff) : (hovered ? 0xe7ecf7 : 0xf1f4fa);
    int fg = active ? (accent ? 0xffffff : 0x1e293b) : 0x475569;
    LMFill(r, fill, 7.0);
    if (active && !accent) drawRoundedStroke(r, 0xd4dce9, 7.0, 1.0);
    else if (!active) drawRoundedStroke(r, hovered ? 0xcad4e4 : 0xe2e7f0, 7.0, 1.0);
    drawCenterLabel(label, r, 11.5, active || accent, fg);
}

- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = [self bounds];
    CGFloat hh = [self headerHeight];
    LMDictStore *st = [controller store];
    LMDictHistory *hist = [controller history];

    // Canvas
    LMFill(b, 0xffffff, 0);

    // Left Sidebar
    LMFill(NSMakeRect(0, 0, kDictSidebarW, NSHeight(b)), 0xf2f5fb, 0);
    LMLine(kDictSidebarW - 0.5, 0, kDictSidebarW - 0.5, NSHeight(b), 0xdfe5f0, 1.0);

    if (!LMHeaderClass()) {
        LMLabel(@"Dictionary", 16.0, 14.0, kDictSidebarW - 32.0, 15.0, YES, 0x202b43);
    }

    // Sidebar Segmented Tabs
    NSRect tabTrack = NSMakeRect(10.0, hh + 9.0, kDictSidebarW - 20.0, 32.0);
    LMFill(tabTrack, 0xe6ebf5, 9.0);
    NSUInteger favCount = [[hist favorites] count];
    NSString *favLabel = favCount > 0 ? [NSString stringWithFormat:@"Saved (%lu)", (unsigned long)favCount] : @"Favorites";
    [self drawPill:[self rectForControl:LMDictCtrlTabSearch] label:@"Search"
            active:([controller activeTab] == LMDictTabSearch)
           hovered:(hoveredCtrl == LMDictCtrlTabSearch) accent:NO];
    [self drawPill:[self rectForControl:LMDictCtrlTabHistory] label:@"History"
            active:([controller activeTab] == LMDictTabHistory)
           hovered:(hoveredCtrl == LMDictCtrlTabHistory) accent:NO];
    [self drawPill:[self rectForControl:LMDictCtrlTabFavorites] label:favLabel
            active:([controller activeTab] == LMDictTabFavorites)
           hovered:(hoveredCtrl == LMDictCtrlTabFavorites) accent:NO];

    if ([controller activeTab] == LMDictTabHistory) {
        LMLabel(@"RECENT LOOKUPS", 16.0, hh + 52.0, 150.0, 10.5, YES, 0x7b889c);
        if ([[hist recentWords] count] > 0) {
            [self drawPill:[self rectForControl:LMDictCtrlClearHistory] label:@"Clear"
                    active:NO hovered:(hoveredCtrl == LMDictCtrlClearHistory) accent:NO];
        }
    }

    // Sidebar Word List
    NSRect lr = [self sidebarListRect];
    NSArray *items = [controller visibleSidebarItems];
    if ([items count] == 0) {
        NSString *emptyTitle = ([controller activeTab] == LMDictTabFavorites) ? @"No favorites yet" :
                               (([controller activeTab] == LMDictTabHistory) ? @"No history yet" : @"No matching words");
        NSString *emptySub = ([controller activeTab] == LMDictTabFavorites)
            ? @"Click Save on any definition to bookmark it here."
            : (([controller activeTab] == LMDictTabHistory)
                ? @"Words you look up will appear here."
                : @"Try a shorter prefix or another spelling.");
        LMLabel(emptyTitle, NSMinX(lr) + 10.0, NSMinY(lr) + 14.0, NSWidth(lr) - 20.0, 12.5, YES, 0x64748b);
        LMLabel(emptySub, NSMinX(lr) + 10.0, NSMinY(lr) + 34.0, NSWidth(lr) - 20.0, 11.5, NO, 0x8b97ab);
    } else {
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(lr);
        for (NSUInteger i = 0; i < [items count]; i++) {
            CGFloat ry = NSMinY(lr) + (CGFloat)i * kDictRowH - listScroll;
            if (ry + kDictRowH < NSMinY(lr)) continue;
            if (ry > NSMaxY(lr)) break;

            id obj = [items objectAtIndex:i];
            NSString *word = [obj isKindOfClass:[LMDictSearchHit class]] ? [(LMDictSearchHit *)obj headword] : (NSString *)obj;
            NSArray *badges = [obj isKindOfClass:[LMDictSearchHit class]] ? [(LMDictSearchHit *)obj badges] : nil;

            BOOL selected = ([controller currentWord] &&
                             [word caseInsensitiveCompare:[controller currentWord]] == NSOrderedSame);
            BOOL hov = (hoveredRow == (NSInteger)i);

            NSRect rowR = NSMakeRect(NSMinX(lr) + 2.0, ry + 2.0, NSWidth(lr) - 4.0, kDictRowH - 4.0);
            if (selected) {
                LMFill(rowR, 0x4263eb, 8.0);
            } else if (hov) {
                LMFill(rowR, 0xe7edf8, 8.0);
            }

            // Right-side badge or favorite star
            CGFloat rightPad = 10.0;
            BOOL isFav = [hist isFavorite:word];
            if (isFav) {
                drawVectorStar(NSMakePoint(NSMaxX(rowR) - 14.0, NSMidY(rowR)), 5.5,
                               YES, selected ? 0xfde047 : 0xf59e0b, selected ? 0xfde047 : 0xd97706);
                rightPad += 18.0;
            }
            if ([badges count] > 0) {
                NSString *bText = [badges componentsJoinedByString:@"·"];
                NSDictionary *ba = [NSDictionary dictionaryWithObject:LMFont(9.5, YES) forKey:NSFontAttributeName];
                CGFloat bw = ceil([bText sizeWithAttributes:ba].width) + 10.0;
                NSRect pill = NSMakeRect(NSMaxX(rowR) - rightPad - bw, NSMidY(rowR) - 8.5, bw, 17.0);
                BOOL dark = LMIsDark();
                NSColor *pillBg = selected ? LMRawColor(0x3553d6) : (dark ? LMRawColor(0x2d3546) : LMRawColor(0xe4eaf6));
                [pillBg setFill];
                [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:5.0 yRadius:5.0] fill];
                drawCenterLabelColor(bText, pill, 9.5, YES,
                                     selected ? LMRawColor(0xeef2ff) : (dark ? LMRawColor(0xc5d0e4) : LMRawColor(0x52627e)));
                rightPad += bw + 6.0;
            }

            LMLabel(word, NSMinX(rowR) + 10.0, NSMinY(rowR) + 8.0,
                    NSWidth(rowR) - rightPad - 14.0, 13.0, selected, selected ? 0xffffff : 0x202b43);
        }
        [NSGraphicsContext restoreGraphicsState];
    }

    // Sidebar Offline Status Footer
    NSRect footer = NSMakeRect(0, NSHeight(b) - kDictFooterH, kDictSidebarW - 1.0, kDictFooterH);
    LMFill(footer, 0xebeff7, 0);
    LMLine(0, NSMinY(footer), kDictSidebarW - 1.0, NSMinY(footer), 0xdfe5f0, 1.0);
    // Green offline indicator dot
    LMFill(NSMakeRect(14.0, NSMinY(footer) + 12.0, 8.0, 8.0), [st usingFallbackOnly] ? 0xd97706 : 0x16a34a, 4.0);
    NSString *statusText = [st usingFallbackOnly]
        ? [NSString stringWithFormat:@"Offline sample · %lu words", (unsigned long)[st totalEntryCount]]
        : [NSString stringWithFormat:@"Offline · %lu dicts · %lu entries",
            (unsigned long)[[st databases] count], (unsigned long)[st totalEntryCount]];
    LMLabel(statusText, 28.0, NSMinY(footer) + 9.0, kDictSidebarW - 38.0, 10.5, YES, 0x52627e);

    // Top Unified Main Toolbar
    LMFill(NSMakeRect(kDictSidebarW, 0, NSWidth(b) - kDictSidebarW, hh), 0xffffff, 0);
    LMLine(kDictSidebarW, hh - 0.5, NSWidth(b), hh - 0.5, 0xe2e7f0, 1.0);

    // Back / Forward vector chevron buttons
    NSRect backR = [self rectForControl:LMDictCtrlBack];
    NSRect fwdR = [self rectForControl:LMDictCtrlForward];
    BOOL canBack = [hist canGoBack];
    BOOL canFwd = [hist canGoForward];
    LMFill(backR, (hoveredCtrl == LMDictCtrlBack && canBack) ? 0xe8eeff : 0xf4f6fb, 7.0);
    drawRoundedStroke(backR, 0xdfe5f0, 7.0, 1.0);
    int bCol = canBack ? 0x334155 : 0xb0bac9;
    LMLine(NSMidX(backR) + 2.5, NSMidY(backR) - 5.0, NSMidX(backR) - 2.5, NSMidY(backR), bCol, 1.6);
    LMLine(NSMidX(backR) - 2.5, NSMidY(backR), NSMidX(backR) + 2.5, NSMidY(backR) + 5.0, bCol, 1.6);

    LMFill(fwdR, (hoveredCtrl == LMDictCtrlForward && canFwd) ? 0xe8eeff : 0xf4f6fb, 7.0);
    drawRoundedStroke(fwdR, 0xdfe5f0, 7.0, 1.0);
    int fCol = canFwd ? 0x334155 : 0xb0bac9;
    LMLine(NSMidX(fwdR) - 2.5, NSMidY(fwdR) - 5.0, NSMidX(fwdR) + 2.5, NSMidY(fwdR), fCol, 1.6);
    LMLine(NSMidX(fwdR) + 2.5, NSMidY(fwdR), NSMidX(fwdR) - 2.5, NSMidY(fwdR) + 5.0, fCol, 1.6);

    // Dictionary Filter Pills in Top Header
    NSArray *specs = [self filterButtonsSpec];
    NSRect firstF = [self rectForControl:LMDictCtrlFilterBase];
    NSRect lastF = [self rectForControl:LMDictCtrlFilterBase + (NSInteger)[specs count] - 1];
    if (!NSIsEmptyRect(firstF) && !NSIsEmptyRect(lastF)) {
        NSRect track = NSMakeRect(NSMinX(firstF) - 3.0, NSMinY(firstF) - 2.0,
                                  NSMaxX(lastF) - NSMinX(firstF) + 6.0, NSHeight(firstF) + 4.0);
        LMFill(track, 0xedf1f8, 9.0);
        for (NSUInteger i = 0; i < [specs count]; i++) {
            NSDictionary *sp = [specs objectAtIndex:i];
            NSString *did = [sp objectForKey:@"id"];
            NSString *lbl = [sp objectForKey:@"label"];
            BOOL active = [[controller filterDictId] isEqualToString:did];
            [self drawPill:[self rectForControl:LMDictCtrlFilterBase + (NSInteger)i]
                     label:lbl active:active
                   hovered:(hoveredCtrl == LMDictCtrlFilterBase + (NSInteger)i)
                    accent:YES];
        }
    }

    // Entry Header Banner (between toolbar and reading pane)
    NSRect banner = NSMakeRect(kDictSidebarW, hh, NSWidth(b) - kDictSidebarW, kDictBannerH);
    LMFill(banner, 0xfafbfe, 0);
    LMLine(kDictSidebarW, NSMaxY(banner) - 0.5, NSWidth(b), NSMaxY(banner) - 0.5, 0xe5eaf3, 1.0);

    NSString *curW = [controller currentWord];
    NSString *titleText = [curW length] ? curW : @"Dictionary";
    LMLabel(titleText, kDictSidebarW + 24.0, hh + 14.0, NSWidth(banner) - 280.0, 24.0, YES, 0x1e293b);

    NSArray *defs = [controller currentDefinitions];
    NSString *subText = nil;
    if ([controller statusToast]) {
        subText = [controller statusToast];
    } else if ([defs count] > 0) {
        NSMutableArray *srcNames = [NSMutableArray array];
        for (LMDictDefinition *d in defs) {
            if (![srcNames containsObject:[d dictName]]) [srcNames addObject:[d dictName]];
        }
        subText = [NSString stringWithFormat:@"%lu %@ · %@",
            (unsigned long)[defs count],
            [defs count] == 1 ? @"entry" : @"entries",
            [srcNames componentsJoinedByString:@" · "]];
    } else if ([curW length]) {
        subText = @"No local entry found";
    } else {
        subText = @"Offline local reference";
    }
    LMLabel(subText, kDictSidebarW + 24.0, hh + 48.0, NSWidth(banner) - 280.0, 11.5,
            [controller statusToast] != nil,
            [controller statusToast] ? 0x3451c7 : 0x64748b);

    // Banner Action Buttons: Favorite (with vector star), Copy, Random
    BOOL isFav = [curW length] ? [hist isFavorite:curW] : NO;
    NSRect favBtn = [self rectForControl:LMDictCtrlFavoriteBtn];
    LMFill(favBtn, isFav ? 0xfef3c7 : (hoveredCtrl == LMDictCtrlFavoriteBtn ? 0xe7ecf7 : 0xffffff), 8.0);
    drawRoundedStroke(favBtn, isFav ? 0xf59e0b : 0xd4dce9, 8.0, 1.0);
    drawVectorStar(NSMakePoint(NSMinX(favBtn) + 17.0, NSMidY(favBtn)), 5.8,
                   isFav, 0xf59e0b, isFav ? 0xd97706 : 0x64748b);
    LMLabel(isFav ? @"Saved" : @"Save", NSMinX(favBtn) + 29.0, NSMinY(favBtn) + 7.5,
            NSWidth(favBtn) - 34.0, 12.0, YES, isFav ? 0xb45309 : 0x334155);

    [self drawPill:[self rectForControl:LMDictCtrlCopyBtn] label:@"Copy"
            active:NO hovered:(hoveredCtrl == LMDictCtrlCopyBtn) accent:NO];
    [self drawPill:[self rectForControl:LMDictCtrlRandomBtn] label:@"Random"
            active:NO hovered:(hoveredCtrl == LMDictCtrlRandomBtn) accent:NO];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];

    NSInteger ctrl = [self hitControlAt:p];
    if (ctrl != LMDictCtrlNone) {
        switch (ctrl) {
            case LMDictCtrlBack:         [controller goBack:self]; break;
            case LMDictCtrlForward:      [controller goForward:self]; break;
            case LMDictCtrlTabSearch:    [controller setActiveTab:LMDictTabSearch]; break;
            case LMDictCtrlTabHistory:   [controller setActiveTab:LMDictTabHistory]; break;
            case LMDictCtrlTabFavorites: [controller setActiveTab:LMDictTabFavorites]; break;
            case LMDictCtrlClearHistory: [controller clearHistory:self]; break;
            case LMDictCtrlFavoriteBtn:  [controller toggleFavoriteCurrent:self]; break;
            case LMDictCtrlCopyBtn:      [controller copyDefinition:self]; break;
            case LMDictCtrlRandomBtn:    [controller openRandomWord:self]; break;
            default:
                if (ctrl >= LMDictCtrlFilterBase) {
                    NSArray *specs = [self filterButtonsSpec];
                    NSInteger idx = ctrl - LMDictCtrlFilterBase;
                    if (idx >= 0 && (NSUInteger)idx < [specs count]) {
                        [controller setFilterDictId:[[specs objectAtIndex:(NSUInteger)idx] objectForKey:@"id"]];
                    }
                }
                break;
        }
        [self setNeedsDisplay:YES];
        return;
    }

    NSInteger row = [self hitSidebarRowAt:p];
    if (row >= 0) {
        // Check if clicking the star icon on the right edge in Favorites tab
        if ([controller activeTab] == LMDictTabFavorites) {
            NSRect lr = [self sidebarListRect];
            if (p.x >= NSMaxX(lr) - 28.0) {
                NSArray *items = [controller visibleSidebarItems];
                if ((NSUInteger)row < [items count]) {
                    [controller toggleFavoriteWord:[items objectAtIndex:(NSUInteger)row]];
                    [self setNeedsDisplay:YES];
                    return;
                }
            }
        }
        [controller selectSidebarRow:row];
        [self setNeedsDisplay:YES];
        return;
    }
}

- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger r = [self hitSidebarRowAt:p];
    NSInteger c = [self hitControlAt:p];
    if (r != hoveredRow || c != hoveredCtrl) {
        hoveredRow = r;
        hoveredCtrl = c;
        [self setNeedsDisplay:YES];
    }
}

- (void)scrollWheel:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSRect lr = [self sidebarListRect];
    if (NSPointInRect(p, lr)) {
        CGFloat contentH = (CGFloat)[[controller visibleSidebarItems] count] * kDictRowH;
        CGFloat maxScroll = MAX(0.0, contentH - NSHeight(lr));
        listScroll -= [event deltaY] * 28.0;
        if (listScroll < 0.0) listScroll = 0.0;
        if (listScroll > maxScroll) listScroll = maxScroll;
        [self setNeedsDisplay:YES];
    }
}

@end

// ============================================================================
// LMDictController
// ============================================================================

@interface LMDictController (Private)
- (void)applyAppearanceColors;
- (void)renderCurrentDefinitions;
@end

@implementation LMDictController

- (id)init {
    self = [super init];
    if (!self) return nil;
    store = [[LMDictStore alloc] init];
    [store loadDefaultDictionaries];
    history = [[LMDictHistory alloc] init];
    activeTab = LMDictTabSearch;
    filterDictId = [@"all" copy];
    currentWord = nil;
    currentDefinitions = [[NSArray array] retain];
    searchHits = [[NSArray array] retain];
    selectedRow = -1;
    readerFontSize = 14.0;
    statusToast = nil;
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [toastTimer invalidate];
    [toastTimer release];
    [fieldEditor release];
    [window release];
    [surface release];
    [searchField release];
    [scrollView release];
    [textView release];
    [store release];
    [history release];
    [filterDictId release];
    [currentWord release];
    [currentDefinitions release];
    [searchHits release];
    [statusToast release];
    [super dealloc];
}

- (void)showWindow {
    NSRect frame = NSMakeRect(100, 90, 980, 650);
    NSUInteger mask = NSTitledWindowMask | NSClosableWindowMask |
                      NSMiniaturizableWindowMask | NSResizableWindowMask;
    window = [[NSWindow alloc] initWithContentRect:frame
                                         styleMask:mask
                                           backing:NSBackingStoreBuffered
                                             defer:NO];
    [window setTitle:@"Dictionary"];
    [window setMinSize:NSMakeSize(740, 500)];
    [window setAcceptsMouseMovedEvents:YES];
    [window setDelegate:(id)self];

    fieldEditor = [[LMDictFieldEditor alloc] initWithFrame:NSZeroRect];
    [fieldEditor setFieldEditor:YES];

    surface = [[LMDictSurfaceView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)
                                            controller:self];
    [surface setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [window setContentView:surface];

    // Native AppKit Search Input Field
    searchField = [[NSSearchField alloc] initWithFrame:[surface searchFieldRect]];
    LMDictSearchFieldCell *sfCell = [[[LMDictSearchFieldCell alloc] initTextCell:@""] autorelease];
    [sfCell setEditable:YES];
    [sfCell setSelectable:YES];
    [sfCell setScrollable:YES];
    [sfCell setBezeled:YES];
    [sfCell setBezelStyle:NSTextFieldRoundedBezel];
    // Typing only filters the sidebar. The action opens a definition, so keep it for Return.
    [sfCell setSendsWholeSearchString:YES];
    [sfCell setDictPlaceholder:@"Look up a word…"];
    [searchField setCell:sfCell];
    [searchField setFont:LMFont(13.0, NO)];
    [searchField setDrawsBackground:YES];
    [searchField setBackgroundColor:LMColorSurfaceBg()];
    [searchField setTextColor:LMColorInk()];
    [searchField setDelegate:(id)self];
    [searchField setTarget:self];
    [searchField setAction:@selector(searchFieldSubmitted:)];
    [surface addSubview:searchField];

    // Native AppKit Scrollable Rich Definition Reader
    NSRect sr = [surface readerScrollRect];
    scrollView = [[NSScrollView alloc] initWithFrame:sr];
    [scrollView setHasVerticalScroller:YES];
    [scrollView setHasHorizontalScroller:NO];
    [scrollView setBorderType:NSNoBorder];
    [scrollView setDrawsBackground:YES];
    [scrollView setBackgroundColor:LMColorSurfaceBg()];
    [[scrollView contentView] setDrawsBackground:YES];
    [[scrollView contentView] setBackgroundColor:LMColorSurfaceBg()];
    [scrollView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];

    NSSize contentSz = [scrollView contentSize];
    textView = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, contentSz.width, contentSz.height)];
    [textView setMinSize:NSMakeSize(0.0, contentSz.height)];
    [textView setMaxSize:NSMakeSize(1e7, 1e7)];
    [textView setVerticallyResizable:YES];
    [textView setHorizontallyResizable:NO];
    [textView setAutoresizingMask:NSViewWidthSizable];
    [[textView textContainer] setContainerSize:NSMakeSize(contentSz.width, 1e7)];
    [[textView textContainer] setWidthTracksTextView:YES];
    [textView setTextContainerInset:NSMakeSize(24.0, 18.0)];
    [textView setEditable:NO];
    [textView setSelectable:YES];
    [textView setRichText:YES];
    [textView setDrawsBackground:YES];
    [textView setBackgroundColor:LMColorSurfaceBg()];
    [textView setTextColor:LMColorInk()];
    [textView setInsertionPointColor:LMColorInk()];
    [textView setDelegate:(id)self];

    [scrollView setDocumentView:textView];
    [surface addSubview:scrollView];

    if (LMHeaderClass()) {
        [LMHeaderClass() attachTo:surface title:@"Dictionary" menuX:252.0];
    }

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(appearanceChanged:)
                                                 name:LMAppearanceDidChangeNotification
                                               object:nil];

    [self applyAppearanceColors];

    // Seed initial search hits with featured words and open "luminous" cleanly
    [self lookupWord:@"luminous" recordHistory:YES];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:searchField];

    NSLog(@"LumenDictionary ready (%lu dicts, %lu entries)",
          (unsigned long)[[store databases] count],
          (unsigned long)[store totalEntryCount]);
}

- (NSWindow *)window { return window; }
- (LMDictStore *)store { return store; }
- (LMDictHistory *)history { return history; }
- (LMDictSidebarTab)activeTab { return activeTab; }
- (NSString *)filterDictId { return filterDictId; }
- (NSString *)currentWord { return currentWord; }
- (NSArray *)currentDefinitions { return currentDefinitions; }
- (NSInteger)selectedRow { return selectedRow; }
- (NSString *)statusToast { return statusToast; }
- (NSSearchField *)searchField { return searchField; }
- (NSScrollView *)scrollView { return scrollView; }

- (void)flashToast:(NSString *)msg {
    [toastTimer invalidate];
    [toastTimer release];
    toastTimer = nil;
    [statusToast release];
    statusToast = [msg copy];
    toastTimer = [[NSTimer scheduledTimerWithTimeInterval:1.8
                                                   target:self
                                                 selector:@selector(clearToast:)
                                                 userInfo:nil
                                                  repeats:NO] retain];
    [surface setNeedsDisplay:YES];
}

- (void)clearToast:(NSTimer *)t {
    [toastTimer release];
    toastTimer = nil;
    [statusToast release];
    statusToast = nil;
    [surface setNeedsDisplay:YES];
}

- (NSArray *)visibleSidebarItems {
    if (activeTab == LMDictTabHistory) return [history recentWords];
    if (activeTab == LMDictTabFavorites) return [history favorites];
    if ([searchHits count] > 0) return searchHits;
    NSString *q = [[searchField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([q length] > 0) return [NSArray array];
    return [store featuredWords];
}

- (void)renderCurrentDefinitions {
    NSAttributedString *as = nil;
    if ([currentWord length]) {
        as = [LMDictFormatter formatDefinitions:currentDefinitions
                                        forWord:currentWord
                                   baseFontSize:readerFontSize
                              usingFallbackOnly:[store usingFallbackOnly]];
    } else {
        as = [LMDictFormatter formatWelcomeWithFeatured:[store featuredWords]
                                              dictCount:[[store databases] count]
                                             entryCount:[store totalEntryCount]
                                           baseFontSize:readerFontSize
                                      usingFallbackOnly:[store usingFallbackOnly]];
    }
    [[textView textStorage] setAttributedString:as];
    [textView scrollRangeToVisible:NSMakeRange(0, 0)];
    [surface setNeedsDisplay:YES];
}

- (void)lookupWord:(NSString *)word recordHistory:(BOOL)record {
    NSString *trimmed = [word stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![trimmed length]) return;

    NSArray *defs = [store lookupWord:trimmed filterDictId:filterDictId];
    // If filtered dict has no exact match, try exact match across all dicts or top search hit
    NSString *resolvedWord = trimmed;
    if ([defs count] == 0 && ![filterDictId isEqualToString:@"all"]) {
        // Keep empty for strict filter, unless user hasn't picked a filter
    } else if ([defs count] == 0) {
        NSArray *hits = [store searchQuery:trimmed filterDictId:filterDictId limit:20];
        if ([hits count] > 0) {
            resolvedWord = [[hits objectAtIndex:0] headword];
            defs = [store lookupWord:resolvedWord filterDictId:filterDictId];
        }
    }

    if ([defs count] > 0) {
        resolvedWord = [[defs objectAtIndex:0] headword];
    }

    [currentWord release];
    currentWord = [resolvedWord copy];
    [currentDefinitions release];
    currentDefinitions = [defs retain];

    if (record) {
        [history recordVisit:currentWord];
    }

    NSLog(@"LumenDictionary lookup: %@ (%lu entries)", currentWord, (unsigned long)[currentDefinitions count]);
    [self renderCurrentDefinitions];
}

- (void)performSearchForQuery:(NSString *)query {
    NSString *trimmed = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [searchHits release];
    if ([trimmed length] > 0) {
        searchHits = [[store searchQuery:trimmed filterDictId:filterDictId limit:80] retain];
        activeTab = LMDictTabSearch;
    } else {
        searchHits = [[NSArray array] retain];
    }
    [surface resetListScroll];
    [surface setNeedsDisplay:YES];
}

- (void)selectSidebarRow:(NSInteger)row {
    NSArray *items = [self visibleSidebarItems];
    if (row < 0 || (NSUInteger)row >= [items count]) return;
    selectedRow = row;
    id obj = [items objectAtIndex:(NSUInteger)row];
    NSString *word = [obj isKindOfClass:[LMDictSearchHit class]] ? [(LMDictSearchHit *)obj headword] : (NSString *)obj;
    [self lookupWord:word recordHistory:YES];
}

- (void)setActiveTab:(LMDictSidebarTab)tab {
    activeTab = tab;
    [surface resetListScroll];
    [surface setNeedsDisplay:YES];
}

- (void)setFilterDictId:(NSString *)dictId {
    if (![dictId length]) dictId = @"all";
    if (![filterDictId isEqualToString:dictId]) {
        [filterDictId release];
        filterDictId = [dictId copy];
        NSString *q = [searchField stringValue];
        if ([q length]) [self performSearchForQuery:q];
        if ([currentWord length]) [self lookupWord:currentWord recordHistory:NO];
        NSLog(@"LumenDictionary filter: %@", filterDictId);
    }
    [surface setNeedsDisplay:YES];
}

// ============================================================================
// NSTextField & NSTextView Delegate Callbacks
// ============================================================================

- (void)applyAppearanceColors {
    NSColor *surfaceBg = LMColorSurfaceBg();
    NSColor *ink = LMColorInk();
    NSColor *accentText = LMColorAccentText();
    NSColor *selBg = LMColorAccentSoft();

    if (searchField) {
        [searchField setDrawsBackground:YES];
        [searchField setBackgroundColor:surfaceBg];
        [searchField setTextColor:ink];
        [searchField setNeedsDisplay:YES];
    }
    if (fieldEditor) {
        [(LMDictFieldEditor *)fieldEditor applyThemeColors];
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
    if (scrollView) {
        [scrollView setDrawsBackground:YES];
        [scrollView setBackgroundColor:surfaceBg];
        [[scrollView contentView] setDrawsBackground:YES];
        [[scrollView contentView] setBackgroundColor:surfaceBg];
        [scrollView setNeedsDisplay:YES];
    }
    if (textView) {
        [textView setDrawsBackground:YES];
        [textView setBackgroundColor:surfaceBg];
        [textView setTextColor:ink];
        [textView setInsertionPointColor:ink];
        NSDictionary *linkAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            accentText, NSForegroundColorAttributeName,
            [NSNumber numberWithInt:NSUnderlineStyleSingle], NSUnderlineStyleAttributeName,
            [NSCursor pointingHandCursor], NSCursorAttributeName,
            nil];
        [textView setLinkTextAttributes:linkAttrs];
        NSDictionary *selAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            selBg, NSBackgroundColorAttributeName,
            LMIsDark() ? LMRawColor(0xffffff) : ink, NSForegroundColorAttributeName,
            nil];
        [textView setSelectedTextAttributes:selAttrs];
        [textView setNeedsDisplay:YES];
    }
    [surface setNeedsDisplay:YES];
    [window setViewsNeedDisplay:YES];
}

- (void)appearanceChanged:(NSNotification *)note {
    [self applyAppearanceColors];
    [self renderCurrentDefinitions];
}

- (id)windowWillReturnFieldEditor:(NSWindow *)sender toObject:(id)anObject {
    if (anObject == searchField) {
        LMDictFieldEditor *ed = (LMDictFieldEditor *)fieldEditor;
        [ed setFont:LMFont(13.0, NO)];
        [ed setPlaceholderText:@"Look up a word…"];
        [ed applyThemeColors];
        return ed;
    }
    return nil;
}

- (void)controlTextDidBeginEditing:(NSNotification *)note {
    if ([note object] == searchField) {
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
}

- (void)controlTextDidChange:(NSNotification *)note {
    if ([note object] == searchField) {
        // With sendsWholeSearchString the cell keeps the last submitted text until Return.
        // Sync it so the sidebar, filters and clear button follow the typing.
        NSText *ed = [searchField currentEditor];
        if (ed) [[searchField cell] setStringValue:[[[ed string] copy] autorelease]];
        [self performSearchForQuery:[searchField stringValue]];
        [[searchField currentEditor] setNeedsDisplay:YES];
    }
}

- (void)searchFieldSubmitted:(id)sender {
    NSString *q = [[searchField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [self performSearchForQuery:q];
    if (![q length]) {
        // The clear button empties the cell but not an active editor.
        [[searchField currentEditor] setString:@""];
        return;
    }
    [self lookupWord:q recordHistory:YES];
}

- (BOOL)textView:(NSTextView *)tv clickedOnLink:(id)link atIndex:(NSUInteger)charIndex {
    NSString *s = [link isKindOfClass:[NSURL class]] ? [(NSURL *)link absoluteString] : [link description];
    if ([s hasPrefix:@"lumen-dict://"]) {
        NSString *word = [s substringFromIndex:13];
        if ([word length]) {
            [searchField setStringValue:word];
            [self performSearchForQuery:word];
            [self lookupWord:word recordHistory:YES];
            return YES;
        }
    }
    return NO;
}

// ============================================================================
// Menu & Toolbar Actions
// ============================================================================

- (void)focusSearch:(id)sender {
    [window makeFirstResponder:searchField];
    [searchField selectText:sender];
}

- (void)openRandomWord:(id)sender {
    NSString *w = [store randomWordFromDictId:filterDictId];
    if ([w length]) {
        [searchField setStringValue:w];
        [self performSearchForQuery:w];
        [self lookupWord:w recordHistory:YES];
    }
}

- (void)goBack:(id)sender {
    NSString *w = [history goBack];
    if ([w length]) {
        [self lookupWord:w recordHistory:NO];
    }
}

- (void)goForward:(id)sender {
    NSString *w = [history goForward];
    if ([w length]) {
        [self lookupWord:w recordHistory:NO];
    }
}

- (void)toggleFavoriteCurrent:(id)sender {
    if (![currentWord length]) return;
    [self toggleFavoriteWord:currentWord];
}

- (void)toggleFavoriteWord:(NSString *)word {
    BOOL added = [history toggleFavorite:word];
    NSLog(@"LumenDictionary favorite %@: %@", added ? @"added" : @"removed", word);
    [self flashToast:added ? [NSString stringWithFormat:@"Saved \"%@\" to Favorites", word]
                           : [NSString stringWithFormat:@"Removed \"%@\" from Favorites", word]];
}

- (void)clearHistory:(id)sender {
    [history clearHistory];
    [self flashToast:@"History cleared"];
}

- (void)copyDefinition:(id)sender {
    NSString *text = [LMDictFormatter plainTextForDefinitions:currentDefinitions word:currentWord];
    if (![text length]) return;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:text forType:NSStringPboardType];
    NSLog(@"LumenDictionary copied definition: %@", currentWord);
    [self flashToast:[NSString stringWithFormat:@"Copied \"%@\"", currentWord ?: @""]];
}

- (void)copyHeadword:(id)sender {
    if (![currentWord length]) return;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:currentWord forType:NSStringPboardType];
    NSLog(@"LumenDictionary copied headword: %@", currentWord);
    [self flashToast:[NSString stringWithFormat:@"Copied headword \"%@\"", currentWord]];
}

- (void)zoomIn:(id)sender {
    if (readerFontSize < 24.0) {
        readerFontSize += 1.5;
        [self renderCurrentDefinitions];
    }
}

- (void)zoomOut:(id)sender {
    if (readerFontSize > 11.0) {
        readerFontSize -= 1.5;
        [self renderCurrentDefinitions];
    }
}

- (void)zoomReset:(id)sender {
    readerFontSize = 14.0;
    [self renderCurrentDefinitions];
}

- (void)selectSearchTab:(id)sender    { [self setActiveTab:LMDictTabSearch]; }
- (void)selectHistoryTab:(id)sender   { [self setActiveTab:LMDictTabHistory]; }
- (void)selectFavoritesTab:(id)sender { [self setActiveTab:LMDictTabFavorites]; }
- (void)selectFilterAll:(id)sender    { [self setFilterDictId:@"all"]; }

- (void)selectFilterMenuItem:(NSMenuItem *)sender {
    NSString *did = [sender representedObject];
    if ([did length]) [self setFilterDictId:did];
}

- (void)showAbout:(id)sender {
    NSRunInformationalAlertPanel(
        @"Lumen Dictionary",
        @"Offline dictionary for LumenStep, modernizing GNUstep Étoilé DictionaryReader.\n\n"
        @"Reads local Debian RFC 2229 DICT databases (WordNet 3.0, GCIDE) directly "
        @"with dictzip random access, live search, clickable cross-references, "
        @"history navigation, and persistent favorites.\n\n"
        @"Combined work licensed under GPL-2.0-only.",
        @"OK", nil, nil);
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL act = [item action];
    if (act == @selector(goBack:)) return [history canGoBack];
    if (act == @selector(goForward:)) return [history canGoForward];
    if (act == @selector(selectSearchTab:))
        [item setState:(activeTab == LMDictTabSearch) ? NSOnState : NSOffState];
    else if (act == @selector(selectHistoryTab:))
        [item setState:(activeTab == LMDictTabHistory) ? NSOnState : NSOffState];
    else if (act == @selector(selectFavoritesTab:))
        [item setState:(activeTab == LMDictTabFavorites) ? NSOnState : NSOffState];
    else if (act == @selector(selectFilterAll:))
        [item setState:[filterDictId isEqualToString:@"all"] ? NSOnState : NSOffState];
    else if (act == @selector(selectFilterMenuItem:))
        [item setState:[filterDictId isEqualToString:[item representedObject]] ? NSOnState : NSOffState];
    else if (act == @selector(toggleFavoriteCurrent:))
        [item setState:([currentWord length] && [history isFavorite:currentWord]) ? NSOnState : NSOffState];
    return YES;
}

@end
