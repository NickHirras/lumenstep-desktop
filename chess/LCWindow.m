// SPDX-License-Identifier: GPL-2.0-or-later
#import "LCWindow.h"
#import "LCPieceArt.h"
#import "../kit/LumenKit.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

static const CGFloat kHeaderDesktopH = 59.0;
static const CGFloat kHeaderStandaloneH = 50.0;
static const CGFloat kSidebarW = 308.0;
static const CGFloat kPlayerStripH = 44.0;
static const CGFloat kMoveRowH = 26.0;

// LumenStep color palette
static const int kInk         = 0x1e2636;
static const int kMuted       = 0x5c687e;
static const int kSubtle      = 0x8290a6;
static const int kBlue        = 0x2266e3;
static const int kBlueDark    = 0x1850ba;
static const int kBlueSoft    = 0xe3edff;
static const int kBlueBorder  = 0x9bbaf7;
static const int kHeaderBg    = 0xf4f6fb;
static const int kStageBg     = 0xf9fafd;
static const int kSidebarBg   = 0xf3f6fb;
static const int kCardBg      = 0xffffff;
static const int kPillBg      = 0xe7ecf5;
static const int kPillHover   = 0xdce4f2;
static const int kHair        = 0xdbe2ee;
static const int kHairStrong  = 0xc9d3e4;
static const int kGreen       = 0x188454;
static const int kGreenSoft   = 0xe2f6ec;
static const int kAmber       = 0xb4690e;
static const int kAmberSoft   = 0xfdf1de;
static const int kRed         = 0xc92c42;
static const int kRedSoft     = 0xfdebed;

static CGFloat headerHeight(void) {
    return LMHeaderClass() ? kHeaderDesktopH : kHeaderStandaloneH;
}

static void drawRoundedBorder(NSRect r, CGFloat radius, int hex, CGFloat width) {
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, width * 0.5, width * 0.5)
                                                      xRadius:radius yRadius:radius];
    [LMColor(hex) setStroke];
    [p setLineWidth:width];
    [p stroke];
}

static void drawCenteredLabel(NSString *s, NSRect r, CGFloat size, BOOL bold, int hex) {
    if (![s length]) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(size, bold), NSFontAttributeName,
        LMColor(hex), NSForegroundColorAttributeName,
        nil];
    NSString *fit = LMFit(s, MAX(1.0, NSWidth(r) - 6.0), attrs);
    NSSize sz = [fit sizeWithAttributes:attrs];
    CGFloat x = NSMinX(r) + floor((NSWidth(r) - sz.width) * 0.5);
    CGFloat y = NSMinY(r) + floor((NSHeight(r) - sz.height) * 0.5);
    [fit drawAtPoint:NSMakePoint(x, y) withAttributes:attrs];
}

typedef enum {
    LCGlyphPlus = 0,
    LCGlyphUndo,
    LCGlyphHint,
    LCGlyphFlip
} LCGlyph;

static void drawHeaderGlyph(LCGlyph g, CGFloat x, CGFloat y, int hex) {
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:1.6];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    switch (g) {
        case LCGlyphPlus:
            [p moveToPoint:NSMakePoint(x + 7.0, y + 2.5)];
            [p lineToPoint:NSMakePoint(x + 7.0, y + 11.5)];
            [p moveToPoint:NSMakePoint(x + 2.5, y + 7.0)];
            [p lineToPoint:NSMakePoint(x + 11.5, y + 7.0)];
            break;
        case LCGlyphUndo:
            [p moveToPoint:NSMakePoint(x + 5.5, y + 3.0)];
            [p lineToPoint:NSMakePoint(x + 2.0, y + 6.0)];
            [p lineToPoint:NSMakePoint(x + 5.5, y + 9.0)];
            [p moveToPoint:NSMakePoint(x + 2.5, y + 6.0)];
            [p lineToPoint:NSMakePoint(x + 9.5, y + 6.0)];
            [p curveToPoint:NSMakePoint(x + 9.5, y + 11.5)
              controlPoint1:NSMakePoint(x + 12.8, y + 6.0)
              controlPoint2:NSMakePoint(x + 12.8, y + 11.5)];
            [p lineToPoint:NSMakePoint(x + 6.0, y + 11.5)];
            break;
        case LCGlyphHint:
            [p appendBezierPathWithOvalInRect:NSMakeRect(x + 3.0, y + 1.5, 8.0, 8.0)];
            [p moveToPoint:NSMakePoint(x + 5.0, y + 11.5)];
            [p lineToPoint:NSMakePoint(x + 9.0, y + 11.5)];
            [p moveToPoint:NSMakePoint(x + 5.8, y + 13.5)];
            [p lineToPoint:NSMakePoint(x + 8.2, y + 13.5)];
            break;
        case LCGlyphFlip:
            [p moveToPoint:NSMakePoint(x + 4.5, y + 2.5)];
            [p lineToPoint:NSMakePoint(x + 4.5, y + 11.5)];
            [p moveToPoint:NSMakePoint(x + 2.0, y + 5.0)];
            [p lineToPoint:NSMakePoint(x + 4.5, y + 2.2)];
            [p lineToPoint:NSMakePoint(x + 7.0, y + 5.0)];
            [p moveToPoint:NSMakePoint(x + 9.5, y + 11.5)];
            [p lineToPoint:NSMakePoint(x + 9.5, y + 2.5)];
            [p moveToPoint:NSMakePoint(x + 7.0, y + 9.0)];
            [p lineToPoint:NSMakePoint(x + 9.5, y + 11.8)];
            [p lineToPoint:NSMakePoint(x + 12.0, y + 9.0)];
            break;
    }
    [LMColor(hex) setStroke];
    [p stroke];
}

// ============================================================================
// Move History List View (inside NSScrollView)
// ============================================================================

@interface LCMoveListView : NSView {
    LCWindowController *controller;
}
- (id)initWithFrame:(NSRect)frame controller:(LCWindowController *)ctrl;
- (void)syncHeightToVisible:(CGFloat)visibleH;
@end

@interface LCWindowController (InternalUI)
- (NSInteger)activeHighlightPly;
- (BOOL)isViewingHistory;
- (BOOL)isEngineThinking;
- (NSString *)transientBannerText;
- (LCPosition)displayedPosition;
- (void)showBanner:(NSString *)msg;
- (void)syncPlayerNames;
@end

@implementation LCMoveListView

- (id)initWithFrame:(NSRect)frame controller:(LCWindowController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)syncHeightToVisible:(CGFloat)visibleH {
    NSUInteger plies = [[controller game] plyCount];
    NSUInteger rows = (plies + 1) / 2;
    CGFloat needed = MAX(visibleH, rows * kMoveRowH + 10.0);
    NSRect f = [self frame];
    if (fabs(f.size.height - needed) > 0.5) {
        f.size.height = needed;
        [self setFrame:f];
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = [self bounds];
    BOOL dark = LMIsDark();
    LMPalette pal = LMPaletteCurrent();
    [LMColorSurfaceBg() setFill];
    NSRectFill(b);

    NSArray *moves = [[controller game] moveHistory];
    NSUInteger plies = [moves count];
    if (plies == 0) {
        drawCenteredLabel(@"No moves yet — play White to begin",
                          NSMakeRect(8.0, 24.0, NSWidth(b) - 16.0, 22.0),
                          12.0, NO, kSubtle);
        return;
    }

    NSInteger activePly = [controller activeHighlightPly];
    NSUInteger rows = (plies + 1) / 2;
    CGFloat w = NSWidth(b);
    CGFloat numW = 36.0;
    CGFloat colW = floor((w - numW - 12.0) * 0.5);

    for (NSUInteger r = 0; r < rows; r++) {
        CGFloat y = 4.0 + r * kMoveRowH;
        NSRect rowR = NSMakeRect(4.0, y, w - 8.0, kMoveRowH);
        if (!NSIntersectsRect(rowR, dirtyRect)) continue;

        if ((r & 1) == 1) {
            if (dark) {
                [LMRawColor(pal.surfaceAltBg) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:rowR xRadius:5.0 yRadius:5.0] fill];
            } else {
                LMFill(rowR, 0xf7f9fd, 5.0);
            }
        }

        // Move number
        NSString *numStr = [NSString stringWithFormat:@"%lu.", (unsigned long)(r + 1)];
        LMLabel(numStr, 10.0, y + 5.0, numW - 4.0, 12.0, NO, kSubtle);

        // White ply (1-based ply = r*2 + 1)
        NSUInteger wIdx = r * 2;
        if (wIdx < plies) {
            LCMoveRecord *wRec = [moves objectAtIndex:wIdx];
            NSRect cellR = NSMakeRect(numW + 4.0, y + 2.0, colW - 4.0, kMoveRowH - 4.0);
            BOOL selected = (activePly == (NSInteger)(wIdx + 1));
            if (selected) LMFill(cellR, kBlueSoft, 5.0);
            LMLabel([wRec san], NSMinX(cellR) + 7.0, y + 4.5, NSWidth(cellR) - 10.0,
                    12.5, selected, selected ? (dark ? 0xffffff : kBlueDark) : kInk);
        }

        // Black ply (1-based ply = r*2 + 2)
        NSUInteger bIdx = r * 2 + 1;
        if (bIdx < plies) {
            LCMoveRecord *bRec = [moves objectAtIndex:bIdx];
            NSRect cellR = NSMakeRect(numW + 4.0 + colW, y + 2.0, colW - 4.0, kMoveRowH - 4.0);
            BOOL selected = (activePly == (NSInteger)(bIdx + 1));
            if (selected) LMFill(cellR, kBlueSoft, 5.0);
            LMLabel([bRec san], NSMinX(cellR) + 7.0, y + 4.5, NSWidth(cellR) - 10.0,
                    12.5, selected, selected ? (dark ? 0xffffff : kBlueDark) : kInk);
        }
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSArray *moves = [[controller game] moveHistory];
    NSUInteger plies = [moves count];
    if (plies == 0) return;

    int row = (int)floor((p.y - 4.0) / kMoveRowH);
    if (row < 0) return;

    CGFloat w = NSWidth([self bounds]);
    CGFloat numW = 36.0;
    CGFloat colW = floor((w - numW - 12.0) * 0.5);

    NSInteger clickedPly = -1;
    if (p.x >= numW && p.x < numW + 4.0 + colW) {
        clickedPly = row * 2 + 1;
    } else if (p.x >= numW + 4.0 + colW) {
        clickedPly = row * 2 + 2;
    }
    if (clickedPly >= 1 && (NSUInteger)clickedPly <= plies) {
        [controller inspectPly:clickedPly];
    }
}

@end

// ============================================================================
// Root Content View (Unified Header + Player Strips + Sidebar Controls)
// ============================================================================

typedef enum {
    LCControlNone = 0,
    LCControlModeComputer,
    LCControlModeTwoPlayer,
    LCControlHeaderNew,
    LCControlHeaderUndo,
    LCControlHeaderHint,
    LCControlHeaderFlip,
    LCControlReturnLive,
    LCControlSideWhite,
    LCControlSideBlack,
    LCControlDiffPrev,
    LCControlDiffNext,
    LCControlThemeSlate,
    LCControlThemeWalnut,
    LCControlThemeSage,
    LCControlHistFirst,
    LCControlHistPrev,
    LCControlHistNext,
    LCControlHistLast,
    LCControlFooterSave,
    LCControlFooterLoad,
    LCControlFooterFEN,
    LCControlFooterResign
} LCControlID;

@interface LCContentView : NSView {
    LCWindowController *controller;
    LCBoardView *boardView;
    NSScrollView *historyScroll;
    LCMoveListView *historyList;
    LCControlID pressedControl;
}
- (id)initWithFrame:(NSRect)frame
         controller:(LCWindowController *)ctrl
          boardView:(LCBoardView *)bv
      historyScroll:(NSScrollView *)hs
        historyList:(LCMoveListView *)hl;
- (BOOL)ownsHeaderPoint:(NSPoint)point;
- (void)layoutSubviews;
@end

@implementation LCContentView

- (id)initWithFrame:(NSRect)frame
         controller:(LCWindowController *)ctrl
          boardView:(LCBoardView *)bv
      historyScroll:(NSScrollView *)hs
        historyList:(LCMoveListView *)hl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    boardView = bv;
    historyScroll = hs;
    historyList = hl;
    pressedControl = LCControlNone;
    return self;
}

- (BOOL)isFlipped { return YES; }

// ---- Geometry Calculations ----

- (NSRect)rectForControl:(LCControlID)cid {
    NSRect b = [self bounds];
    CGFloat W = NSWidth(b);
    CGFloat H = NSHeight(b);
    CGFloat hh = headerHeight();
    CGFloat btnY = floor((hh - 30.0) * 0.5);

    CGFloat segX = LMHeaderClass() ? 196.0 : 122.0;
    CGFloat rightX = W - 16.0;

    // Sidebar geometry
    CGFloat sbX = W - kSidebarW + 16.0;
    CGFloat sbW = kSidebarW - 32.0;
    BOOL reviewing = [controller isViewingHistory];
    CGFloat statusY = hh + 14.0;
    CGFloat statusH = reviewing ? 84.0 : 56.0;

    BOOL vsComp = ([controller gameMode] == LCGameModeComputer);
    CGFloat setupY = statusY + statusH + 12.0;
    CGFloat setupH = vsComp ? 150.0 : 94.0;

    CGFloat histY = setupY + setupH + 12.0;
    CGFloat footerY = H - 44.0;

    switch (cid) {
        case LCControlModeComputer:  return NSMakeRect(segX, btnY, 106.0, 30.0);
        case LCControlModeTwoPlayer: return NSMakeRect(segX + 106.0, btnY, 96.0, 30.0);

        case LCControlHeaderFlip:    return NSMakeRect(rightX - 70.0, btnY, 70.0, 30.0);
        case LCControlHeaderHint:    return NSMakeRect(rightX - 70.0 - 8.0 - 72.0, btnY, 72.0, 30.0);
        case LCControlHeaderUndo:    return NSMakeRect(rightX - 70.0 - 8.0 - 72.0 - 8.0 - 76.0, btnY, 76.0, 30.0);
        case LCControlHeaderNew:     return NSMakeRect(rightX - 70.0 - 8.0 - 72.0 - 8.0 - 76.0 - 8.0 - 72.0, btnY, 72.0, 30.0);

        case LCControlReturnLive:
            return reviewing ? NSMakeRect(sbX + 12.0, statusY + 48.0, sbW - 24.0, 26.0) : NSZeroRect;

        case LCControlSideWhite:
            return vsComp ? NSMakeRect(sbX + 94.0, setupY + 12.0, 82.0, 26.0) : NSZeroRect;
        case LCControlSideBlack:
            return vsComp ? NSMakeRect(sbX + 180.0, setupY + 12.0, 82.0, 26.0) : NSZeroRect;

        case LCControlDiffPrev:
            return vsComp ? NSMakeRect(sbX + 94.0, setupY + 48.0, 26.0, 26.0) : NSZeroRect;
        case LCControlDiffNext:
            return vsComp ? NSMakeRect(sbX + sbW - 12.0 - 26.0, setupY + 48.0, 26.0, 26.0) : NSZeroRect;

        case LCControlThemeSlate: {
            CGFloat ty = vsComp ? (setupY + 110.0) : (setupY + 54.0);
            CGFloat tw = floor((sbW - 24.0 - 12.0) / 3.0);
            return NSMakeRect(sbX + 12.0, ty, tw, 28.0);
        }
        case LCControlThemeWalnut: {
            CGFloat ty = vsComp ? (setupY + 110.0) : (setupY + 54.0);
            CGFloat tw = floor((sbW - 24.0 - 12.0) / 3.0);
            return NSMakeRect(sbX + 12.0 + tw + 6.0, ty, tw, 28.0);
        }
        case LCControlThemeSage: {
            CGFloat ty = vsComp ? (setupY + 110.0) : (setupY + 54.0);
            CGFloat tw = floor((sbW - 24.0 - 12.0) / 3.0);
            return NSMakeRect(sbX + 12.0 + (tw + 6.0) * 2.0, ty, tw, 28.0);
        }

        case LCControlHistFirst: return NSMakeRect(sbX + sbW - 108.0, histY + 6.0, 24.0, 22.0);
        case LCControlHistPrev:  return NSMakeRect(sbX + sbW - 82.0,  histY + 6.0, 24.0, 22.0);
        case LCControlHistNext:  return NSMakeRect(sbX + sbW - 56.0,  histY + 6.0, 24.0, 22.0);
        case LCControlHistLast:  return NSMakeRect(sbX + sbW - 30.0,  histY + 6.0, 24.0, 22.0);

        case LCControlFooterSave: {
            CGFloat bw = floor((sbW - 18.0) / 4.0);
            return NSMakeRect(sbX, footerY, bw + 6.0, 30.0);
        }
        case LCControlFooterLoad: {
            CGFloat bw = floor((sbW - 18.0) / 4.0);
            return NSMakeRect(sbX + bw + 12.0, footerY, bw - 2.0, 30.0);
        }
        case LCControlFooterFEN: {
            CGFloat bw = floor((sbW - 18.0) / 4.0);
            return NSMakeRect(sbX + (bw + 6.0) * 2.0 + 4.0, footerY, bw - 4.0, 30.0);
        }
        case LCControlFooterResign: {
            CGFloat bw = floor((sbW - 18.0) / 4.0);
            CGFloat rx = sbX + (bw + 6.0) * 3.0 + 6.0;
            return NSMakeRect(rx, footerY, (sbX + sbW) - rx, 30.0);
        }

        default:
            return NSZeroRect;
    }
}

- (NSRect)stageBoardBoxRect {
    NSRect b = [self bounds];
    CGFloat W = NSWidth(b);
    CGFloat H = NSHeight(b);
    CGFloat hh = headerHeight();
    CGFloat stageW = MAX(200.0, W - kSidebarW);
    CGFloat stageH = MAX(200.0, H - hh);

    CGFloat padX = 24.0;
    CGFloat padY = 14.0;
    CGFloat availW = MAX(160.0, stageW - padX * 2.0);
    CGFloat availH = MAX(160.0, stageH - padY * 2.0 - kPlayerStripH * 2.0 - 16.0);
    CGFloat side = floor(MIN(availW, availH));
    CGFloat bx = floor((stageW - side) * 0.5);
    CGFloat totalStackH = kPlayerStripH + 8.0 + side + 8.0 + kPlayerStripH;
    CGFloat topY = hh + floor((stageH - totalStackH) * 0.5);
    return NSMakeRect(bx, topY + kPlayerStripH + 8.0, side, side);
}

- (void)layoutSubviews {
    NSRect b = [self bounds];
    CGFloat W = NSWidth(b);
    CGFloat H = NSHeight(b);
    CGFloat hh = headerHeight();

    NSRect boardBox = [self stageBoardBoxRect];
    [boardView setFrame:boardBox];

    // Sidebar Move History scroll view
    CGFloat sbX = W - kSidebarW + 16.0;
    CGFloat sbW = kSidebarW - 32.0;
    BOOL reviewing = [controller isViewingHistory];
    CGFloat statusH = reviewing ? 84.0 : 56.0;
    BOOL vsComp = ([controller gameMode] == LCGameModeComputer);
    CGFloat setupH = vsComp ? 150.0 : 94.0;
    CGFloat histY = hh + 14.0 + statusH + 12.0 + setupH + 12.0;
    CGFloat histBottom = H - 56.0;
    CGFloat histH = MAX(80.0, histBottom - histY);

    NSRect scrollR = NSMakeRect(sbX + 2.0, histY + 35.0, sbW - 4.0, MAX(40.0, histH - 38.0));
    [historyScroll setFrame:scrollR];

    CGFloat contentW = NSWidth([historyScroll contentView] ? [[historyScroll contentView] bounds] : scrollR);
    CGFloat contentH = NSHeight([historyScroll contentView] ? [[historyScroll contentView] bounds] : scrollR);
    NSRect lf = [historyList frame];
    lf.size.width = MAX(100.0, contentW);
    [historyList setFrame:lf];
    [historyList syncHeightToVisible:contentH];
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [self layoutSubviews];
}

- (LCControlID)controlAtPoint:(NSPoint)pt {
    static const LCControlID allControls[] = {
        LCControlModeComputer, LCControlModeTwoPlayer,
        LCControlHeaderNew, LCControlHeaderUndo, LCControlHeaderHint, LCControlHeaderFlip,
        LCControlReturnLive,
        LCControlSideWhite, LCControlSideBlack,
        LCControlDiffPrev, LCControlDiffNext,
        LCControlThemeSlate, LCControlThemeWalnut, LCControlThemeSage,
        LCControlHistFirst, LCControlHistPrev, LCControlHistNext, LCControlHistLast,
        LCControlFooterSave, LCControlFooterLoad, LCControlFooterFEN, LCControlFooterResign
    };
    int count = (int)(sizeof(allControls) / sizeof(allControls[0]));
    for (int i = 0; i < count; i++) {
        NSRect r = [self rectForControl:allControls[i]];
        if (!NSIsEmptyRect(r) && NSPointInRect(pt, r)) {
            return allControls[i];
        }
    }
    return LCControlNone;
}

- (BOOL)ownsHeaderPoint:(NSPoint)point {
    LCControlID cid = [self controlAtPoint:point];
    return cid == LCControlModeComputer || cid == LCControlModeTwoPlayer ||
           cid == LCControlHeaderNew || cid == LCControlHeaderUndo ||
           cid == LCControlHeaderHint || cid == LCControlHeaderFlip;
}

// ---- Drawing ----

- (void)drawHeaderPill:(LCControlID)cid title:(NSString *)title glyph:(LCGlyph)glyph enabled:(BOOL)enabled primary:(BOOL)primary {
    NSRect r = [self rectForControl:cid];
    BOOL pressed = (pressedControl == cid && enabled);
    int bg = primary ? (pressed ? kBlueDark : kBlue) : (pressed ? kPillHover : kCardBg);
    int border = primary ? kBlue : kHairStrong;
    int fg = primary ? 0xffffff : (enabled ? kInk : kSubtle);

    LMFill(r, bg, 8.0);
    if (!primary) drawRoundedBorder(r, 8.0, border, 1.0);

    drawHeaderGlyph(glyph, NSMinX(r) + 10.0, NSMinY(r) + 8.0, fg);
    LMLabel(title, NSMinX(r) + 28.0, NSMinY(r) + 7.5, NSWidth(r) - 32.0, 12.0, YES, fg);
}

- (void)drawPlayerStripAtRect:(NSRect)r color:(LCColor)side {
    BOOL vsComp = ([controller gameMode] == LCGameModeComputer);
    BOOL isCompSide = vsComp && (side != [controller humanColor]);
    LCPosition pos = [controller displayedPosition];
    BOOL isTurn = (![[controller game] isGameOver] && ![controller isViewingHistory] && pos.sideToMove == side);
    BOOL thinking = isTurn && isCompSide && [controller isEngineThinking];

    LMFill(r, kCardBg, 10.0);
    drawRoundedBorder(r, 10.0, isTurn ? kBlueBorder : kHair, isTurn ? 1.5 : 1.0);

    // Circular piece avatar badge
    NSRect badgeR = NSMakeRect(NSMinX(r) + 8.0, NSMinY(r) + 6.0, 32.0, 32.0);
    if (LMIsDark()) {
        [LMRawColor(side == LCColorWhite ? LMPaletteCurrent().surfaceAltBg : 0x9baac0) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:badgeR xRadius:16.0 yRadius:16.0] fill];
    } else {
        LMFill(badgeR, (side == LCColorWhite) ? 0xf0f4fb : 0xdfe6f2, 16.0);
    }
    drawRoundedBorder(badgeR, 16.0, kHairStrong, 1.0);
    LCDrawChessPiece(LCPieceKing, side, NSInsetRect(badgeR, 3.0, 3.0), NO, 1.0);

    // Name & subtitle
    NSString *name = nil;
    NSString *sub = nil;
    if (isCompSide) {
        name = [controller engineDisplayName];
        sub = [LCUCIEngine displayNameForDifficulty:[controller difficulty]];
    } else if (vsComp) {
        name = (side == LCColorWhite) ? @"White (You)" : @"Black (You)";
        sub = @"Human player";
    } else {
        name = (side == LCColorWhite) ? @"White" : @"Black";
        sub = @"Local 2-Player";
    }
    LMLabel(name, NSMinX(r) + 48.0, NSMinY(r) + 6.0, 175.0, 13.0, YES, kInk);
    LMLabel(sub,  NSMinX(r) + 48.0, NSMinY(r) + 23.0, 175.0, 10.5, NO, kMuted);

    // Captured pieces row (pieces captured BY this side)
    NSArray *captured = [[controller game] capturedPiecesBy:side];
    int advWhite = [[controller game] materialAdvantageForWhite];
    int adv = (side == LCColorWhite) ? advWhite : -advWhite;
    LCColor victimColor = LCOppositeColor(side);

    CGFloat capX = NSMinX(r) + 216.0;
    CGFloat maxCapX = NSMaxX(r) - 108.0;
    for (NSNumber *num in captured) {
        if (capX + 18.0 > maxCapX) break;
        LCPieceType pt = (LCPieceType)[num intValue];
        LCDrawChessPiece(pt, victimColor, NSMakeRect(capX, NSMinY(r) + 12.0, 20.0, 20.0), NO, 0.94);
        capX += 15.0;
    }
    if (adv > 0 && capX + 26.0 <= maxCapX + 12.0) {
        NSRect advR = NSMakeRect(capX + 4.0, NSMinY(r) + 13.0, 28.0, 18.0);
        LMFill(advR, 0xedf2fa, 9.0);
        drawCenteredLabel([NSString stringWithFormat:@"+%d", adv], advR, 10.5, YES, kMuted);
    }

    // Right status pill (To move / Thinking)
    if (thinking) {
        NSRect pill = NSMakeRect(NSMaxX(r) - 94.0, NSMinY(r) + 10.0, 84.0, 24.0);
        LMFill(pill, kAmberSoft, 12.0);
        drawCenteredLabel(@"Thinking…", pill, 11.0, YES, kAmber);
    } else if (isTurn) {
        NSRect pill = NSMakeRect(NSMaxX(r) - 82.0, NSMinY(r) + 10.0, 72.0, 24.0);
        LMFill(pill, kBlueSoft, 12.0);
        drawCenteredLabel(@"To Move", pill, 11.0, YES, LMIsDark() ? 0xffffff : kBlueDark);
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = [self bounds];
    CGFloat W = NSWidth(b);
    CGFloat H = NSHeight(b);
    CGFloat hh = headerHeight();

    // Base backgrounds
    LMFill(NSMakeRect(0, 0, W, hh), kHeaderBg, 0);
    LMFill(NSMakeRect(0, hh, W - kSidebarW, H - hh), kStageBg, 0);
    LMFill(NSMakeRect(W - kSidebarW, hh, kSidebarW, H - hh), kSidebarBg, 0);
    LMLine(0, hh - 0.5, W, hh - 0.5, kHair, 1.0);
    LMLine(W - kSidebarW + 0.5, hh, W - kSidebarW + 0.5, H, kHair, 1.0);

    // Standalone title if not running under LumenHeader
    if (!LMHeaderClass()) {
        LCDrawChessPiece(LCPieceKnight, LCColorBlack, NSMakeRect(14.0, floor((hh - 26.0) * 0.5), 26.0, 26.0), NO, 1.0);
        LMLabel(@"Chess", 44.0, floor((hh - 17.0) * 0.5), 72.0, 14.0, YES, kInk);
    }

    // Header Mode Segmented Control
    NSRect rComp = [self rectForControl:LCControlModeComputer];
    NSRect rTwo  = [self rectForControl:LCControlModeTwoPlayer];
    NSRect segBg = NSUnionRect(rComp, rTwo);
    LMFill(segBg, kPillBg, 9.0);
    drawRoundedBorder(segBg, 9.0, kHairStrong, 1.0);

    BOOL vsComp = ([controller gameMode] == LCGameModeComputer);
    NSRect activeSeg = NSInsetRect(vsComp ? rComp : rTwo, 2.0, 2.0);
    LMFill(activeSeg, kCardBg, 7.0);
    drawRoundedBorder(activeSeg, 7.0, kHair, 1.0);
    drawCenteredLabel(@"vs Computer", rComp, 12.0, vsComp, vsComp ? kBlueDark : kMuted);
    drawCenteredLabel(@"2 Players",   rTwo,  12.0, !vsComp, !vsComp ? kBlueDark : kMuted);

    // Header Action Buttons
    [self drawHeaderPill:LCControlHeaderNew  title:@"New"  glyph:LCGlyphPlus enabled:YES primary:NO];
    [self drawHeaderPill:LCControlHeaderUndo title:@"Undo" glyph:LCGlyphUndo enabled:[controller canUndo] primary:NO];
    [self drawHeaderPill:LCControlHeaderHint title:@"Hint" glyph:LCGlyphHint enabled:[controller canRequestHint] primary:NO];
    [self drawHeaderPill:LCControlHeaderFlip title:@"Flip" glyph:LCGlyphFlip enabled:YES primary:NO];

    // Left Stage Player Strips aligned flush with the visual board frame
    NSRect boardBox = [self stageBoardBoxRect];
    CGFloat innerBoardSide = floor((NSWidth(boardBox) - 16.0) / 8.0) * 8.0;
    CGFloat visualFrameW = innerBoardSide + 10.0;
    CGFloat stripW = MAX(visualFrameW, MIN(NSWidth(b) - kSidebarW - 32.0, 420.0));
    CGFloat stripX = floor(NSMidX(boardBox) - stripW * 0.5);
    NSRect topStrip = NSMakeRect(stripX, NSMinY(boardBox) - kPlayerStripH - 6.0, stripW, kPlayerStripH);
    NSRect botStrip = NSMakeRect(stripX, NSMaxY(boardBox) + 6.0, stripW, kPlayerStripH);

    LCColor topColor = [controller isBoardFlipped] ? LCColorWhite : LCColorBlack;
    LCColor botColor = [controller isBoardFlipped] ? LCColorBlack : LCColorWhite;
    [self drawPlayerStripAtRect:topStrip color:topColor];
    [self drawPlayerStripAtRect:botStrip color:botColor];

    // ---- Right Sidebar Cards ----
    CGFloat sbX = W - kSidebarW + 16.0;
    CGFloat sbW = kSidebarW - 32.0;

    // 1. Status Card
    BOOL reviewing = [controller isViewingHistory];
    CGFloat statusY = hh + 14.0;
    CGFloat statusH = reviewing ? 84.0 : 56.0;
    NSRect statusCard = NSMakeRect(sbX, statusY, sbW, statusH);

    LCGameStatus st = [[controller game] status];
    int statusDot = kBlue;
    int statusBg = kCardBg;
    int statusBorder = kHair;
    if (reviewing) {
        statusDot = kAmber;
        statusBorder = 0xe8c796;
    } else if (st == LCStatusCheck) {
        statusDot = kRed;
        statusBg = kRedSoft;
        statusBorder = 0xf2b5bf;
    } else if ([[controller game] isGameOver]) {
        statusDot = kGreen;
        statusBg = kGreenSoft;
        statusBorder = 0xa9dec2;
    } else if ([[controller game] sideToMove] == LCColorBlack) {
        statusDot = LMIsDark() ? 0xb9c4d8 : 0x2c3548;
    }

    LMFill(statusCard, statusBg, 10.0);
    drawRoundedBorder(statusCard, 10.0, statusBorder, 1.0);

    NSUInteger totalPlies = [[controller game] plyCount];
    int fullMove = [[controller game] position].fullmoveNumber;
    NSUInteger completedMoves = totalPlies / 2;
    NSString *moveProgress = (totalPlies == 0)
        ? @"Move 1 · Ready to play"
        : ((completedMoves == 0)
            ? [NSString stringWithFormat:@"Move %d", fullMove]
            : [NSString stringWithFormat:@"Move %d · %lu %@ played",
                fullMove, (unsigned long)completedMoves,
                (completedMoves == 1) ? @"move" : @"moves"]);

    NSString *banner = [controller transientBannerText];
    NSString *mainStatus = reviewing
        ? [NSString stringWithFormat:@"Reviewing move %ld of %lu",
            (long)(([controller activeHighlightPly] + 1) / 2),
            (unsigned long)((totalPlies + 1) / 2)]
        : [[controller game] statusText];
    NSString *subStatus = banner ?: (reviewing
        ? @"Board locked while inspecting history"
        : moveProgress);

    LMFill(NSMakeRect(sbX + 12.0, statusY + 15.0, 10.0, 10.0), statusDot, 5.0);
    LMLabel(mainStatus, sbX + 29.0, statusY + 10.0, sbW - 40.0, 13.0, YES, kInk);
    LMLabel(subStatus,  sbX + 29.0, statusY + 28.0, sbW - 40.0, 11.0, NO, banner ? kBlueDark : kMuted);

    if (reviewing) {
        NSRect retR = [self rectForControl:LCControlReturnLive];
        LMFill(retR, pressedControl == LCControlReturnLive ? kBlueDark : kBlue, 7.0);
        drawCenteredLabel(@"Return to Live Position", retR, 11.5, YES, 0xffffff);
    }

    // 2. Match Setup & Theme Card
    CGFloat setupY = statusY + statusH + 12.0;
    CGFloat setupH = vsComp ? 150.0 : 94.0;
    NSRect setupCard = NSMakeRect(sbX, setupY, sbW, setupH);
    LMFill(setupCard, kCardBg, 10.0);
    drawRoundedBorder(setupCard, 10.0, kHair, 1.0);

    if (vsComp) {
        BOOL dark = LMIsDark();
        LMPalette pal = LMPaletteCurrent();
        // Row 1: Play as White / Black
        LMLabel(@"Play as", sbX + 12.0, setupY + 17.0, 76.0, 12.0, YES, kMuted);
        NSRect rw = [self rectForControl:LCControlSideWhite];
        NSRect rb = [self rectForControl:LCControlSideBlack];
        BOOL playW = ([controller humanColor] == LCColorWhite);
        LMFill(rw, playW ? kBlueSoft : kPillBg, 7.0);
        if (playW) drawRoundedBorder(rw, 7.0, kBlueBorder, 1.0);
        drawCenteredLabel(@"White", rw, 12.0, playW, playW ? (dark ? 0xffffff : kBlueDark) : kMuted);

        LMFill(rb, !playW ? kBlueSoft : kPillBg, 7.0);
        if (!playW) drawRoundedBorder(rb, 7.0, kBlueBorder, 1.0);
        drawCenteredLabel(@"Black", rb, 12.0, !playW, !playW ? (dark ? 0xffffff : kBlueDark) : kMuted);

        // Row 2: Difficulty stepper + engine indicator
        LMLabel(@"Strength", sbX + 12.0, setupY + 53.0, 76.0, 12.0, YES, kMuted);
        NSRect dp = [self rectForControl:LCControlDiffPrev];
        NSRect dn = [self rectForControl:LCControlDiffNext];
        BOOL canPrev = ([controller difficulty] > LCDifficultyBeginner);
        BOOL canNext = ([controller difficulty] < LCDifficultyMaster);

        if (dark) {
            [LMRawColor(pal.surfaceAltBg) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:dp xRadius:6.0 yRadius:6.0] fill];
            [[NSBezierPath bezierPathWithRoundedRect:dn xRadius:6.0 yRadius:6.0] fill];
        } else {
            LMFill(dp, kPillBg, 6.0);
            LMFill(dn, kPillBg, 6.0);
        }
        drawCenteredLabel(@"−", dp, 14.0, YES, canPrev ? kInk : kSubtle);
        drawCenteredLabel(@"+", dn, 14.0, YES, canNext ? kInk : kSubtle);

        NSRect diffMid = NSMakeRect(NSMaxX(dp) + 4.0, NSMinY(dp), NSMinX(dn) - NSMaxX(dp) - 8.0, NSHeight(dp));
        if (dark) {
            [LMRawColor(pal.surfaceAltBg) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:diffMid xRadius:6.0 yRadius:6.0] fill];
        } else {
            LMFill(diffMid, 0xf6f8fc, 6.0);
        }
        drawRoundedBorder(diffMid, 6.0, kHair, 1.0);
        drawCenteredLabel([LCUCIEngine displayNameForDifficulty:[controller difficulty]],
                          diffMid, 11.0, YES, kInk);

        // Subtle engine line
        NSString *engLine = [NSString stringWithFormat:@"Engine: %@", [controller engineDisplayName]];
        LMLabel(engLine, sbX + 12.0, setupY + 84.0, sbW - 24.0, 10.5, NO, kSubtle);
        LMLine(sbX + 12.0, setupY + 102.0, sbX + sbW - 12.0, setupY + 102.0, 0xeaeff7, 1.0);
    } else {
        LMLabel(@"Local Two-Player Match", sbX + 12.0, setupY + 12.0, sbW - 24.0, 12.5, YES, kInk);
        LMLabel(@"Pass and play on one board · FIDE rules", sbX + 12.0, setupY + 30.0, sbW - 24.0, 10.5, NO, kMuted);
        LMLine(sbX + 12.0, setupY + 47.0, sbX + sbW - 12.0, setupY + 47.0, 0xeaeff7, 1.0);
    }

    // Theme Swatches Row
    LCBoardTheme curTheme = [controller boardTheme];
    BOOL darkMode = LMIsDark();
    LMPalette curPal = LMPaletteCurrent();
    struct { LCControlID cid; LCBoardTheme theme; NSString *name; int swL; int swD; } themes[3] = {
        { LCControlThemeSlate,  LCBoardThemeSlate,  @"Slate",  darkMode ? 0xcbd5e4 : 0xedf2f8, darkMode ? 0x6f87ab : 0x6d84a8 },
        { LCControlThemeWalnut, LCBoardThemeWalnut, @"Walnut", darkMode ? 0xdccab0 : 0xf2e6d0, darkMode ? 0x8c6445 : 0x9b6e4a },
        { LCControlThemeSage,   LCBoardThemeSage,   @"Sage",   darkMode ? 0xd2d8c8 : 0xeeefe3, darkMode ? 0x6a8a6c : 0x6f9171 }
    };
    for (int i = 0; i < 3; i++) {
        NSRect tr = [self rectForControl:themes[i].cid];
        BOOL sel = (curTheme == themes[i].theme);
        if (sel) {
            LMFill(tr, kBlueSoft, 7.0);
        } else if (darkMode) {
            [LMRawColor(curPal.surfaceAltBg) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:tr xRadius:7.0 yRadius:7.0] fill];
        } else {
            LMFill(tr, 0xf6f8fc, 7.0);
        }
        drawRoundedBorder(tr, 7.0, sel ? kBlueBorder : kHair, 1.0);
        // Split mini color swatch (raw palette colors so they match the board)
        NSRect sw = NSMakeRect(NSMinX(tr) + 7.0, NSMinY(tr) + 8.0, 12.0, 12.0);
        [LMRawColor((unsigned int)themes[i].swL) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(NSMinX(sw), NSMinY(sw), 6.0, 12.0) xRadius:2.0 yRadius:2.0] fill];
        [LMRawColor((unsigned int)themes[i].swD) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(NSMinX(sw) + 6.0, NSMinY(sw), 6.0, 12.0) xRadius:2.0 yRadius:2.0] fill];
        drawRoundedBorder(sw, 2.5, kHairStrong, 0.8);
        LMLabel(themes[i].name, NSMinX(tr) + 23.0, NSMinY(tr) + 7.0, NSWidth(tr) - 26.0,
                11.0, sel, sel ? (darkMode ? 0xffffff : kBlueDark) : kMuted);
    }

    // 3. Move History Card
    CGFloat histY = setupY + setupH + 12.0;
    CGFloat histBottom = H - 56.0;
    CGFloat histH = MAX(80.0, histBottom - histY);
    NSRect histCard = NSMakeRect(sbX, histY, sbW, histH);
    LMFill(histCard, kCardBg, 10.0);
    drawRoundedBorder(histCard, 10.0, kHair, 1.0);

    LMLabel(@"Move History", sbX + 12.0, histY + 9.0, 110.0, 12.0, YES, kInk);
    LMLine(sbX + 1.0, histY + 33.0, sbX + sbW - 1.0, histY + 33.0, 0xeaeff7, 1.0);

    // History step controls
    BOOL hasMoves = ([[controller game] plyCount] > 0);
    NSInteger curPly = [controller activeHighlightPly];
    BOOL canBack = hasMoves && curPly > 0;
    BOOL canFwd  = hasMoves && curPly < (NSInteger)[[controller game] plyCount];

    struct { LCControlID cid; NSString *sym; BOOL en; } steps[4] = {
        { LCControlHistFirst, @"|<", canBack },
        { LCControlHistPrev,  @"<",  canBack },
        { LCControlHistNext,  @">",  canFwd  },
        { LCControlHistLast,  @">|", canFwd  }
    };
    for (int i = 0; i < 4; i++) {
        NSRect sr = [self rectForControl:steps[i].cid];
        LMFill(sr, (pressedControl == steps[i].cid && steps[i].en) ? kPillHover : 0xf4f6fb, 5.0);
        drawCenteredLabel(steps[i].sym, sr, 10.5, YES, steps[i].en ? kInk : kSubtle);
    }

    // 4. Footer File & Match Actions
    struct { LCControlID cid; NSString *title; BOOL danger; BOOL enabled; } footers[4] = {
        { LCControlFooterSave,   @"Save…",  NO,  YES },
        { LCControlFooterLoad,   @"Load…",  NO,  YES },
        { LCControlFooterFEN,    @"FEN",    NO,  YES },
        { LCControlFooterResign, [[controller game] isGameOver] ? @"New" : @"Resign",
          ![[controller game] isGameOver], YES }
    };
    for (int i = 0; i < 4; i++) {
        NSRect fr = [self rectForControl:footers[i].cid];
        BOOL pr = (pressedControl == footers[i].cid);
        int bg = footers[i].danger ? (pr ? 0xf8d7dc : kRedSoft) : (pr ? kPillHover : kCardBg);
        int bd = footers[i].danger ? 0xefb4be : kHairStrong;
        int fg = footers[i].danger ? kRed : kInk;
        LMFill(fr, bg, 8.0);
        drawRoundedBorder(fr, 8.0, bd, 1.0);
        drawCenteredLabel(footers[i].title, fr, 11.5, YES, fg);
    }
}

// ---- Mouse Handling ----

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    pressedControl = [self controlAtPoint:pt];
    if (pressedControl != LCControlNone) {
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseUp:(NSEvent *)event {
    LCControlID prev = pressedControl;
    pressedControl = LCControlNone;
    [self setNeedsDisplay:YES];
    if (prev == LCControlNone) return;

    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    if ([self controlAtPoint:pt] != prev) return;

    switch (prev) {
        case LCControlModeComputer:  [controller setGameMode:LCGameModeComputer]; break;
        case LCControlModeTwoPlayer: [controller setGameMode:LCGameModeTwoPlayer]; break;
        case LCControlHeaderNew:     [controller newGame:self]; break;
        case LCControlHeaderUndo:    [controller undoMove:self]; break;
        case LCControlHeaderHint:    [controller requestHint:self]; break;
        case LCControlHeaderFlip:    [controller flipBoard:self]; break;
        case LCControlReturnLive:    [controller returnToLive:self]; break;
        case LCControlSideWhite:     [controller setHumanColor:LCColorWhite]; break;
        case LCControlSideBlack:     [controller setHumanColor:LCColorBlack]; break;
        case LCControlDiffPrev:
            if ([controller difficulty] > LCDifficultyBeginner) {
                [controller setDifficulty:(LCDifficulty)([controller difficulty] - 1)];
            }
            break;
        case LCControlDiffNext:
            if ([controller difficulty] < LCDifficultyMaster) {
                [controller setDifficulty:(LCDifficulty)([controller difficulty] + 1)];
            }
            break;
        case LCControlThemeSlate:    [controller setBoardTheme:LCBoardThemeSlate]; break;
        case LCControlThemeWalnut:   [controller setBoardTheme:LCBoardThemeWalnut]; break;
        case LCControlThemeSage:     [controller setBoardTheme:LCBoardThemeSage]; break;
        case LCControlHistFirst:     [controller stepHistoryFirst:self]; break;
        case LCControlHistPrev:      [controller stepHistoryPrev:self]; break;
        case LCControlHistNext:      [controller stepHistoryNext:self]; break;
        case LCControlHistLast:      [controller stepHistoryLast:self]; break;
        case LCControlFooterSave:    [controller saveGamePanel:self]; break;
        case LCControlFooterLoad:    [controller openGamePanel:self]; break;
        case LCControlFooterFEN:     [controller copyFEN:self]; break;
        case LCControlFooterResign:
            if ([[controller game] isGameOver]) [controller newGame:self];
            else [controller resignGame:self];
            break;
        default: break;
    }
}

@end

// ============================================================================
// LCWindowController
// ============================================================================

@implementation LCWindowController

- (id)initWithDelegate:(id<LCWindowControllerDelegate>)aDelegate {
    self = [super init];
    if (!self) return nil;
    delegate = aDelegate;
    game = [[LCChessGame alloc] init];
    gameMode = LCGameModeComputer;
    humanColor = LCColorWhite;
    viewingPly = -1;

    uciEngine = [[LCUCIEngine alloc] initWithDelegate:self];
    [uciEngine setDifficulty:LCDifficultyClub];
    [uciEngine start];
    [self syncPlayerNames];

    NSUInteger style = NSTitledWindowMask | NSClosableWindowMask |
                       NSMiniaturizableWindowMask | NSResizableWindowMask;
    NSRect frame = NSMakeRect(140, 80, 1040, 720);
    window = [[NSWindow alloc] initWithContentRect:frame
                                         styleMask:style
                                           backing:NSBackingStoreBuffered
                                             defer:NO];
    [window setTitle:@"Chess"];
    [window setMinSize:NSMakeSize(840, 600)];
    [window setDelegate:self];
    [window setReleasedWhenClosed:NO];

    boardView = [[LCBoardView alloc] initWithFrame:NSMakeRect(0, 0, 500, 500) delegate:self];

    historyListView = [[LCMoveListView alloc] initWithFrame:NSMakeRect(0, 0, 240, 180) controller:self];
    historyScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 260, 200)];
    [historyScroll setBorderType:NSNoBorder];
    [historyScroll setHasVerticalScroller:YES];
    [historyScroll setHasHorizontalScroller:NO];
    [historyScroll setAutohidesScrollers:NO];
    [historyScroll setDrawsBackground:YES];
    [historyScroll setBackgroundColor:LMColorSurfaceBg()];
    [[historyScroll contentView] setDrawsBackground:YES];
    [[historyScroll contentView] setBackgroundColor:LMColorSurfaceBg()];
    [historyScroll setDocumentView:historyListView];

    LCContentView *root = [[LCContentView alloc] initWithFrame:NSMakeRect(0, 0, 1040, 720)
                                                    controller:self
                                                     boardView:boardView
                                                 historyScroll:historyScroll
                                                   historyList:(LCMoveListView *)historyListView];
    [root setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [root addSubview:boardView];
    [root addSubview:historyScroll];
    surfaceView = root;

    [window setContentView:surfaceView];
    if (LMHeaderClass()) {
        [LMHeaderClass() attachTo:surfaceView title:@"Chess" menuX:166];
    }

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(appearanceChanged:)
                                                 name:LMAppearanceDidChangeNotification
                                               object:nil];

    [(LCContentView *)surfaceView layoutSubviews];
    [self refreshUI];
    return self;
}

- (void)appearanceChanged:(NSNotification *)note {
    NSColor *bg = LMColorSurfaceBg();
    [historyScroll setBackgroundColor:bg];
    [[historyScroll contentView] setBackgroundColor:bg];
    [historyScroll setNeedsDisplay:YES];
    [historyListView setNeedsDisplay:YES];
    [boardView setNeedsDisplay:YES];
    [surfaceView setNeedsDisplay:YES];
    [window setViewsNeedDisplay:YES];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self shutdown];
    [bannerTimer invalidate];
    [transientBanner release];
    [boardView release];
    [historyListView release];
    [historyScroll release];
    [surfaceView release];
    [window release];
    [uciEngine release];
    [game release];
    [super dealloc];
}

- (NSWindow *)window { return window; }

- (void)showWindow {
    [window makeKeyAndOrderFront:nil];
    fprintf(stderr, "LumenChess ready (%s, engine=%s)\n",
            gameMode == LCGameModeComputer ? "computer" : "2p",
            [[self engineDisplayName] UTF8String]);
    fflush(stderr);
}

- (void)shutdown {
    [uciEngine stopEngine];
}

- (void)syncPlayerNames {
    if (gameMode == LCGameModeComputer) {
        NSString *eng = [self engineDisplayName];
        if (humanColor == LCColorWhite) {
            [game setWhitePlayerName:@"White"];
            [game setBlackPlayerName:eng];
        } else {
            [game setWhitePlayerName:eng];
            [game setBlackPlayerName:@"Black"];
        }
    } else {
        [game setWhitePlayerName:@"White"];
        [game setBlackPlayerName:@"Black"];
    }
}

// ---- Accessors ----

- (LCChessGame *)game { return game; }
- (LCGameMode)gameMode { return gameMode; }
- (LCColor)humanColor { return humanColor; }
- (LCDifficulty)difficulty { return [uciEngine difficulty]; }
- (LCBoardTheme)boardTheme { return [boardView boardTheme]; }
- (BOOL)isBoardFlipped { return [boardView isFlippedBoard]; }
- (BOOL)showLegalMoves { return [boardView showLegalMoves]; }
- (BOOL)showCoordinates { return [boardView showCoordinates]; }
- (BOOL)canUndo { return [game canUndo]; }
- (BOOL)canRedo { return [game canRedo]; }
- (BOOL)canRequestHint { return ![game isGameOver] && ![self isViewingHistory] && !engineThinking; }
- (NSString *)engineDisplayName {
    return [uciEngine isAvailable] ? [uciEngine engineName] : @"Built-in AI";
}

- (NSInteger)activeHighlightPly {
    if (viewingPly >= 0) return viewingPly;
    return (NSInteger)[game plyCount];
}

- (BOOL)isViewingHistory {
    return viewingPly >= 0 && viewingPly < (NSInteger)[game plyCount];
}

- (BOOL)isEngineThinking { return engineThinking; }
- (NSString *)transientBannerText { return transientBanner; }

- (LCPosition)displayedPosition {
    if ([self isViewingHistory]) {
        return [game positionAtPly:(NSUInteger)viewingPly];
    }
    return [game position];
}

- (void)showBanner:(NSString *)msg {
    [bannerTimer invalidate];
    bannerTimer = nil;
    [transientBanner autorelease];
    transientBanner = [msg copy];
    if (msg) {
        bannerTimer = [NSTimer scheduledTimerWithTimeInterval:3.2
                                                       target:self
                                                     selector:@selector(clearBanner:)
                                                     userInfo:nil
                                                      repeats:NO];
    }
    [surfaceView setNeedsDisplay:YES];
}

- (void)clearBanner:(NSTimer *)timer {
    bannerTimer = nil;
    [transientBanner release];
    transientBanner = nil;
    [surfaceView setNeedsDisplay:YES];
}

- (void)scrollHistoryToLatest {
    [(LCMoveListView *)historyListView syncHeightToVisible:NSHeight([[historyScroll contentView] bounds])];
    CGFloat docH = NSHeight([historyListView frame]);
    CGFloat visH = NSHeight([[historyScroll contentView] bounds]);
    if (docH > visH) {
        [historyListView scrollPoint:NSMakePoint(0, docH - visH)];
    }
}

- (void)refreshUI {
    LCPosition pos = [self displayedPosition];
    NSInteger dispPly = [self activeHighlightPly];

    int lmFrom = -1, lmTo = -1;
    if (dispPly > 0 && (NSUInteger)dispPly <= [game plyCount]) {
        LCMoveRecord *rec = [[game moveHistory] objectAtIndex:(NSUInteger)(dispPly - 1)];
        lmFrom = [rec move].from;
        lmTo = [rec move].to;
    }

    int chkSq = -1;
    if ([LCChessGame isKingInCheck:pos.sideToMove inPosition:&pos]) {
        int8_t kingP = LCPieceMake(LCPieceKing, pos.sideToMove);
        for (int i = 0; i < 64; i++) {
            if (pos.board[i] == kingP) { chkSq = i; break; }
        }
    }

    BOOL canMoveNow = ![game isGameOver] && ![self isViewingHistory] && !engineThinking;
    if (canMoveNow && gameMode == LCGameModeComputer && [game sideToMove] != humanColor) {
        canMoveNow = NO;
    }

    [boardView setPosition:pos lastMoveFrom:lmFrom lastMoveTo:lmTo checkSquare:chkSq];
    [boardView setInteractionEnabled:canMoveNow];

    [(LCContentView *)surfaceView layoutSubviews];
    [historyListView setNeedsDisplay:YES];
    [surfaceView setNeedsDisplay:YES];

    if ([delegate respondsToSelector:@selector(chessWindowDidUpdateState:)]) {
        [delegate chessWindowDidUpdateState:self];
    }
}

// ---- Computer Engine Scheduling ----

- (void)cancelPendingEngine {
    if (engineThinking || pendingEngineTag > 0) {
        [uciEngine cancelSearch];
        engineThinking = NO;
        pendingEngineTag = 0;
    }
}

- (void)maybeTriggerComputerMove {
    if (gameMode != LCGameModeComputer) return;
    if ([game isGameOver] || [self isViewingHistory]) return;
    if ([game sideToMove] == humanColor) return;

    [self cancelPendingEngine];
    engineThinking = YES;
    [self refreshUI];

    if ([uciEngine isAvailable]) {
        pendingEngineTag = [uciEngine requestMoveForInitialFEN:[game initialFEN]
                                                      uciMoves:[game uciMovesListString]
                                                        isHint:NO];
        if (pendingEngineTag > 0) return;
    }

    // Fallback built-in alpha-beta AI scheduled after a tiny delay so UI paints smoothly
    [self performSelector:@selector(runFallbackAIMove) withObject:nil afterDelay:0.08];
}

- (void)runFallbackAIMove {
    if (!engineThinking || gameMode != LCGameModeComputer || [game isGameOver] || [game sideToMove] == humanColor) {
        engineThinking = NO;
        [self refreshUI];
        return;
    }
    LCMove best;
    int depth = [LCUCIEngine fallbackDepthForDifficulty:[uciEngine difficulty]];
    engineThinking = NO;
    if ([game computeFallbackBestMove:&best depth:depth]) {
        [game makeMoveFrom:best.from to:best.to promotion:(LCPieceType)best.promotion];
        LCMoveRecord *rec = [[game moveHistory] lastObject];
        fprintf(stderr, "Fallback AI played: %s (%s)\n",
                [[rec san] UTF8String], [[rec uci] UTF8String]);
        fflush(stderr);
    }
    [self refreshUI];
    [self scrollHistoryToLatest];
}

// ---- LCUCIEngineDelegate ----

- (void)uciEngine:(LCUCIEngine *)engine didBecomeReadyWithName:(NSString *)name {
    fprintf(stderr, "UCI engine ready: %s\n", [name UTF8String]);
    fflush(stderr);
    [self syncPlayerNames];
    [surfaceView setNeedsDisplay:YES];
}

- (void)uciEngine:(LCUCIEngine *)engine didReceiveBestMove:(NSString *)uciMove forTag:(NSInteger)tag isHint:(BOOL)isHint {
    if (tag != pendingEngineTag) return;
    pendingEngineTag = 0;
    engineThinking = NO;

    if (isHint) {
        if ([uciMove length] >= 4) {
            int f = [LCChessGame squareFromName:[uciMove substringWithRange:NSMakeRange(0, 2)]];
            int t = [LCChessGame squareFromName:[uciMove substringWithRange:NSMakeRange(2, 2)]];
            [boardView setHintFrom:f to:t];
            [self showBanner:[NSString stringWithFormat:@"Hint: %@ → %@",
                [LCChessGame squareName:f], [LCChessGame squareName:t]]];
            fprintf(stderr, "Hint suggested: %s\n", [uciMove UTF8String]);
            fflush(stderr);
        }
        [self refreshUI];
        if ([uciMove length] >= 4) {
            int f = [LCChessGame squareFromName:[uciMove substringWithRange:NSMakeRange(0, 2)]];
            int t = [LCChessGame squareFromName:[uciMove substringWithRange:NSMakeRange(2, 2)]];
            [boardView setHintFrom:f to:t];
        }
        return;
    }

    if ([game makeUCIMove:uciMove]) {
        LCMoveRecord *rec = [[game moveHistory] lastObject];
        fprintf(stderr, "Engine played: %s (%s)\n", [[rec san] UTF8String], [[rec uci] UTF8String]);
        fflush(stderr);
    } else {
        // Safety net if external engine returned an unexpected move
        LCMove fallback;
        if ([game computeFallbackBestMove:&fallback depth:2]) {
            [game makeMoveFrom:fallback.from to:fallback.to promotion:(LCPieceType)fallback.promotion];
        }
    }
    [self refreshUI];
    [self scrollHistoryToLatest];
}

- (void)uciEngineDidFail:(LCUCIEngine *)engine reason:(NSString *)reason {
    fprintf(stderr, "UCI engine fallback: %s\n", [reason UTF8String]);
    fflush(stderr);
    BOOL wasThinking = engineThinking;
    engineThinking = NO;
    pendingEngineTag = 0;
    [self syncPlayerNames];
    [self showBanner:@"Switched to Built-in AI"];
    [self refreshUI];
    if (wasThinking && gameMode == LCGameModeComputer && ![game isGameOver] && [game sideToMove] != humanColor) {
        [self maybeTriggerComputerMove];
    }
}

// ---- LCBoardViewDelegate ----

- (BOOL)boardView:(LCBoardView *)view canSelectSquare:(int)sq {
    if ([game isGameOver] || [self isViewingHistory] || engineThinking) return NO;
    if (gameMode == LCGameModeComputer && [game sideToMove] != humanColor) return NO;
    int8_t p = [game pieceAtSquare:sq];
    if (p == 0) return NO;
    return LCPieceColorOf(p) == [game sideToMove];
}

- (NSArray *)boardView:(LCBoardView *)view legalTargetsFromSquare:(int)sq {
    NSArray *moves = [game legalMovesFromSquare:sq];
    NSMutableArray *targets = [NSMutableArray array];
    for (NSValue *val in moves) {
        LCMove m;
        [val getValue:&m];
        NSNumber *num = [NSNumber numberWithInt:m.to];
        if (![targets containsObject:num]) [targets addObject:num];
    }
    return targets;
}

- (BOOL)boardView:(LCBoardView *)view isPromotionFrom:(int)fromSq to:(int)toSq {
    return [game isPromotionMoveFrom:fromSq to:toSq];
}

- (void)boardView:(LCBoardView *)view didCommitMoveFrom:(int)fromSq to:(int)toSq promotion:(LCPieceType)promo {
    if ([game makeMoveFrom:fromSq to:toSq promotion:promo]) {
        viewingPly = -1;
        LCMoveRecord *rec = [[game moveHistory] lastObject];
        fprintf(stderr, "Move committed: %s (%s)\n", [[rec san] UTF8String], [[rec uci] UTF8String]);
        fflush(stderr);
        [self refreshUI];
        [self scrollHistoryToLatest];
        [self maybeTriggerComputerMove];
    }
}

// ---- Game & View Actions ----

- (void)newGame:(id)sender {
    [self cancelPendingEngine];
    [game resetToStart];
    [self syncPlayerNames];
    viewingPly = -1;
    [self showBanner:@"New game started"];
    [self refreshUI];
    if (gameMode == LCGameModeComputer && humanColor == LCColorBlack) {
        [boardView setFlippedBoard:YES];
        [self maybeTriggerComputerMove];
    } else if (gameMode == LCGameModeComputer && humanColor == LCColorWhite) {
        [boardView setFlippedBoard:NO];
    }
}

- (void)newComputerGame:(id)sender {
    gameMode = LCGameModeComputer;
    [self newGame:sender];
}

- (void)newTwoPlayerGame:(id)sender {
    gameMode = LCGameModeTwoPlayer;
    [self newGame:sender];
}

- (void)setGameMode:(LCGameMode)mode {
    if (gameMode == mode) return;
    [self cancelPendingEngine];
    gameMode = mode;
    [self syncPlayerNames];
    [self showBanner:(mode == LCGameModeComputer ? @"Mode: vs Computer" : @"Mode: Local 2 Players")];
    [self refreshUI];
    if (mode == LCGameModeComputer) {
        [self maybeTriggerComputerMove];
    }
}

- (void)setHumanColor:(LCColor)color {
    if (humanColor == color) return;
    [self cancelPendingEngine];
    humanColor = color;
    [boardView setFlippedBoard:(color == LCColorBlack)];
    [self syncPlayerNames];
    [self showBanner:(color == LCColorWhite ? @"Playing as White" : @"Playing as Black")];
    [self refreshUI];
    [self maybeTriggerComputerMove];
}

- (void)setDifficulty:(LCDifficulty)diff {
    [uciEngine setDifficulty:diff];
    [self showBanner:[NSString stringWithFormat:@"Difficulty: %@", [LCUCIEngine displayNameForDifficulty:diff]]];
    [self refreshUI];
}

- (void)setBoardTheme:(LCBoardTheme)theme {
    [boardView setBoardTheme:theme];
    [self showBanner:[NSString stringWithFormat:@"Board theme: %@", [LCBoardView displayNameForTheme:theme]]];
    [surfaceView setNeedsDisplay:YES];
    if ([delegate respondsToSelector:@selector(chessWindowDidUpdateState:)]) {
        [delegate chessWindowDidUpdateState:self];
    }
}

- (void)undoMove:(id)sender {
    if (![game canUndo]) return;
    BOOL wasEngineTurn = engineThinking;
    [self cancelPendingEngine];
    viewingPly = -1;

    if (gameMode == LCGameModeComputer && !wasEngineTurn && [game sideToMove] == humanColor && [game plyCount] >= 2) {
        // Undo both computer's reply and human's previous move so it's human's turn again
        [game undoMove];
        [game undoMove];
    } else {
        [game undoMove];
    }
    fprintf(stderr, "Undo performed (plies=%lu)\n", (unsigned long)[game plyCount]);
    fflush(stderr);
    [self showBanner:@"Move undone"];
    [self refreshUI];
    [self scrollHistoryToLatest];
}

- (void)redoMove:(id)sender {
    if (![game canRedo]) return;
    [self cancelPendingEngine];
    viewingPly = -1;
    [game redoMove];
    if (gameMode == LCGameModeComputer && [game canRedo] && [game sideToMove] != humanColor) {
        [game redoMove];
    }
    [self showBanner:@"Move redone"];
    [self refreshUI];
    [self scrollHistoryToLatest];
}

- (void)requestHint:(id)sender {
    if (![self canRequestHint]) return;
    if ([uciEngine isAvailable]) {
        engineThinking = YES;
        pendingEngineTag = [uciEngine requestMoveForInitialFEN:[game initialFEN]
                                                      uciMoves:[game uciMovesListString]
                                                        isHint:YES];
        [self showBanner:@"Calculating hint…"];
        [surfaceView setNeedsDisplay:YES];
        return;
    }

    LCMove best;
    if ([game computeFallbackBestMove:&best depth:3]) {
        [boardView setHintFrom:best.from to:best.to];
        [self showBanner:[NSString stringWithFormat:@"Hint: %@ → %@",
            [LCChessGame squareName:best.from], [LCChessGame squareName:best.to]]];
    }
}

- (void)flipBoard:(id)sender {
    [boardView setFlippedBoard:![boardView isFlippedBoard]];
    [surfaceView setNeedsDisplay:YES];
}

- (void)toggleLegalMoves:(id)sender {
    [boardView setShowLegalMoves:![boardView showLegalMoves]];
    if ([delegate respondsToSelector:@selector(chessWindowDidUpdateState:)]) {
        [delegate chessWindowDidUpdateState:self];
    }
}

- (void)toggleCoordinates:(id)sender {
    [boardView setShowCoordinates:![boardView showCoordinates]];
    if ([delegate respondsToSelector:@selector(chessWindowDidUpdateState:)]) {
        [delegate chessWindowDidUpdateState:self];
    }
}

- (void)resignGame:(id)sender {
    if ([game isGameOver]) return;
    [self cancelPendingEngine];
    LCColor loser = (gameMode == LCGameModeComputer) ? humanColor : [game sideToMove];
    [game resignSide:loser];
    [self refreshUI];
}

- (void)offerDraw:(id)sender {
    if ([game isGameOver]) return;
    [self cancelPendingEngine];
    [game agreeDraw];
    [self refreshUI];
}

// ---- History Inspection ----

- (void)inspectPly:(NSInteger)ply {
    NSInteger maxP = (NSInteger)[game plyCount];
    if (ply < 0) ply = 0;
    if (ply >= maxP) {
        viewingPly = -1;
    } else {
        viewingPly = ply;
    }
    [self refreshUI];
}

- (void)returnToLive:(id)sender {
    viewingPly = -1;
    [self refreshUI];
    [self scrollHistoryToLatest];
}

- (void)stepHistoryFirst:(id)sender { [self inspectPly:0]; }
- (void)stepHistoryPrev:(id)sender  { [self inspectPly:[self activeHighlightPly] - 1]; }
- (void)stepHistoryNext:(id)sender  { [self inspectPly:[self activeHighlightPly] + 1]; }
- (void)stepHistoryLast:(id)sender  { [self returnToLive:sender]; }

// ---- Save / Load / FEN Clipboard ----

- (NSString *)defaultGamesDirectory {
    NSString *docs = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
    BOOL isDir = NO;
    if ([[NSFileManager defaultManager] fileExistsAtPath:docs isDirectory:&isDir] && isDir) {
        return docs;
    }
    return NSHomeDirectory();
}

- (BOOL)saveGameToFile:(NSString *)path error:(NSString **)outError {
    if (!path || [path length] == 0) return NO;
    BOOL isFEN = [[[path pathExtension] lowercaseString] isEqualToString:@"fen"];
    NSString *content = isFEN ? [[game currentFEN] stringByAppendingString:@"\n"] : [game exportPGN];
    NSError *err = nil;
    BOOL ok = [content writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err];
    if (!ok) {
        if (outError) *outError = [err localizedDescription] ?: @"Could not write file.";
        return NO;
    }
    fprintf(stderr, "Saved game to %s\n", [path UTF8String]);
    fflush(stderr);
    [self showBanner:[NSString stringWithFormat:@"Saved %@", [path lastPathComponent]]];
    return YES;
}

- (BOOL)loadGameFromFile:(NSString *)path error:(NSString **)outError {
    if (!path || [path length] == 0) return NO;
    NSError *err = nil;
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&err];
    if (!text) {
        if (outError) *outError = [err localizedDescription] ?: @"Could not read file.";
        return NO;
    }
    [self cancelPendingEngine];
    NSString *parseErr = nil;
    if (![game loadPGNOrFEN:text error:&parseErr]) {
        if (outError) *outError = parseErr ?: @"Invalid PGN or FEN file.";
        return NO;
    }
    viewingPly = -1;
    fprintf(stderr, "Loaded game from %s (plies=%lu)\n", [path UTF8String], (unsigned long)[game plyCount]);
    fflush(stderr);
    [self showBanner:[NSString stringWithFormat:@"Loaded %@", [path lastPathComponent]]];
    [self refreshUI];
    [self scrollHistoryToLatest];
    return YES;
}

- (void)saveGamePanel:(id)sender {
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setTitle:@"Save Chess Game"];
    [panel setAllowedFileTypes:[NSArray arrayWithObjects:@"pgn", @"fen", nil]];
    [panel setDirectory:[self defaultGamesDirectory]];
    if ([panel runModalForDirectory:[self defaultGamesDirectory] file:@"LumenChess.pgn"] == NSOKButton) {
        NSString *path = [panel filename];
        NSString *err = nil;
        if (![self saveGameToFile:path error:&err]) {
            [self showBanner:err ?: @"Save failed"];
        }
    }
}

- (void)openGamePanel:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Open Chess Game (PGN or FEN)"];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    NSArray *types = [NSArray arrayWithObjects:@"pgn", @"fen", @"txt", nil];
    if ([panel runModalForDirectory:[self defaultGamesDirectory] file:nil types:types] == NSOKButton) {
        NSArray *files = [panel filenames];
        if ([files count] > 0) {
            NSString *err = nil;
            if (![self loadGameFromFile:[files objectAtIndex:0] error:&err]) {
                [self showBanner:err ?: @"Load failed"];
            }
        }
    }
}

- (void)copyFEN:(id)sender {
    NSString *fen = [game currentFEN];
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:fen forType:NSStringPboardType];
    fprintf(stderr, "Copied FEN: %s\n", [fen UTF8String]);
    fflush(stderr);
    [self showBanner:@"FEN copied to clipboard"];
}

- (void)pasteFEN:(id)sender {
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    NSString *text = [pb stringForType:NSStringPboardType];
    if (!text || [text length] == 0) {
        [self showBanner:@"Clipboard has no FEN or PGN text"];
        return;
    }
    [self cancelPendingEngine];
    NSString *err = nil;
    if ([game loadPGNOrFEN:text error:&err]) {
        viewingPly = -1;
        [self showBanner:@"Loaded position from clipboard"];
        [self refreshUI];
        [self scrollHistoryToLatest];
    } else {
        [self showBanner:err ?: @"Invalid FEN/PGN in clipboard"];
    }
}

// ---- NSWindowDelegate ----

- (void)windowWillClose:(NSNotification *)note {
    [self shutdown];
}

@end
