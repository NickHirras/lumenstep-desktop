// SPDX-License-Identifier: GPL-2.0-or-later
#import "LCBoardView.h"
#import "LCPieceArt.h"
#import "../kit/LumenKit.h"
#include <math.h>
#include <string.h>

typedef struct {
    int lightSq;
    int darkSq;
    int frameOuter;
    int frameInner;
    int lightCoord;
    int darkCoord;
    int lastMoveLight;
    int lastMoveDark;
} LCBoardPalette;

static LCBoardPalette paletteForTheme(LCBoardTheme theme, BOOL dark) {
    switch (theme) {
        case LCBoardThemeWalnut: {
            if (dark) {
                LCBoardPalette p = {
                    0xdccab0, 0x8c6445, 0x3b3027, 0x5c4839,
                    0x5e3f27, 0xf2e6d0, 0xcab56a, 0xa5843c
                };
                return p;
            }
            LCBoardPalette p = {
                0xf2e6d0, 0x9b6e4a, 0xc7b194, 0x80583a,
                0x8b603e, 0xf2e6d0, 0xe8d47b, 0xc6a64c
            };
            return p;
        }
        case LCBoardThemeSage: {
            if (dark) {
                LCBoardPalette p = {
                    0xd2d8c8, 0x6a8a6c, 0x2c392e, 0x475c4a,
                    0x3c573e, 0xeeefe3, 0xb5c66e, 0x7f9c4a
                };
                return p;
            }
            LCBoardPalette p = {
                0xeeefe3, 0x6f9171, 0xbdcebe, 0x557357,
                0x5a7a5c, 0xeeefe3, 0xd8e37c, 0x9cb956
            };
            return p;
        }
        case LCBoardThemeSlate:
        default: {
            if (dark) {
                LCBoardPalette p = {
                    0xcbd5e4, 0x6f87ab, 0x30394a, 0x4b5870,
                    0x3a4d6b, 0xe8effa, 0x9eb8e6, 0x4e73b3
                };
                return p;
            }
            LCBoardPalette p = {
                0xedf2f8, 0x6d84a8, 0xcfd9e8, 0x566c8e,
                0x566b8d, 0xedf2f8, 0xd8e5ff, 0x4b74be
            };
            return p;
        }
    }
}

static NSColor *lcAlpha(int hex, CGFloat a) {
    return [NSColor colorWithCalibratedRed:((hex >> 16) & 255) / 255.0
                                     green:((hex >> 8) & 255) / 255.0
                                      blue:(hex & 255) / 255.0
                                     alpha:a];
}

static const LCPieceType kPromoPieces[4] = {
    LCPieceQueen, LCPieceRook, LCPieceBishop, LCPieceKnight
};

@implementation LCBoardView

+ (NSString *)displayNameForTheme:(LCBoardTheme)theme {
    switch (theme) {
        case LCBoardThemeSlate:  return @"Lumen Slate";
        case LCBoardThemeWalnut: return @"Warm Walnut";
        case LCBoardThemeSage:   return @"Tournament Sage";
    }
    return @"Lumen Slate";
}

- (id)initWithFrame:(NSRect)frame delegate:(id<LCBoardViewDelegate>)aDelegate {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    delegate = aDelegate;
    memset(&displayedPosition, 0, sizeof(displayedPosition));
    flipped = NO;
    showCoordinates = YES;
    showLegalMoves = YES;
    interactionEnabled = YES;
    boardTheme = LCBoardThemeSlate;
    selectedSquare = -1;
    lastMoveFrom = -1;
    lastMoveTo = -1;
    checkSquare = -1;
    hintFrom = -1;
    hintTo = -1;
    dragFromSquare = -1;
    hoverSquare = -1;
    promoFromSq = -1;
    promoToSq = -1;
    promoHoverIdx = -1;
    legalTargets = [[NSMutableArray alloc] init];
    return self;
}

- (void)dealloc {
    [legalTargets release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (void)setPosition:(LCPosition)pos
       lastMoveFrom:(int)lmFrom
         lastMoveTo:(int)lmTo
        checkSquare:(int)chkSq {
    displayedPosition = pos;
    lastMoveFrom = lmFrom;
    lastMoveTo = lmTo;
    checkSquare = chkSq;
    [self clearSelection];
    [self cancelPromotion];
    [self clearHint];
    [self setNeedsDisplay:YES];
}

- (void)clearSelection {
    selectedSquare = -1;
    [legalTargets removeAllObjects];
    dragging = NO;
    dragMoved = NO;
    dragFromSquare = -1;
    dragPiece = 0;
    hoverSquare = -1;
}

- (void)clearHint {
    if (hintFrom >= 0 || hintTo >= 0) {
        hintFrom = -1;
        hintTo = -1;
        [self setNeedsDisplay:YES];
    }
}

- (void)setHintFrom:(int)fromSq to:(int)toSq {
    hintFrom = fromSq;
    hintTo = toSq;
    [self setNeedsDisplay:YES];
}

- (void)cancelPromotion {
    if (promotionPending) {
        promotionPending = NO;
        promoFromSq = -1;
        promoToSq = -1;
        promoHoverIdx = -1;
        [self setNeedsDisplay:YES];
    }
}

- (BOOL)isPromotionPending { return promotionPending; }

- (BOOL)isFlippedBoard { return flipped; }
- (void)setFlippedBoard:(BOOL)f {
    if (flipped != f) {
        flipped = f;
        [self setNeedsDisplay:YES];
    }
}

- (BOOL)showCoordinates { return showCoordinates; }
- (void)setShowCoordinates:(BOOL)show {
    if (showCoordinates != show) {
        showCoordinates = show;
        [self setNeedsDisplay:YES];
    }
}

- (BOOL)showLegalMoves { return showLegalMoves; }
- (void)setShowLegalMoves:(BOOL)show {
    if (showLegalMoves != show) {
        showLegalMoves = show;
        [self setNeedsDisplay:YES];
    }
}

- (BOOL)interactionEnabled { return interactionEnabled; }
- (void)setInteractionEnabled:(BOOL)enabled {
    interactionEnabled = enabled;
    if (!enabled) {
        [self clearSelection];
        [self cancelPromotion];
    }
    [self setNeedsDisplay:YES];
}

- (LCBoardTheme)boardTheme { return boardTheme; }
- (void)setBoardTheme:(LCBoardTheme)theme {
    if (boardTheme != theme) {
        boardTheme = theme;
        [self setNeedsDisplay:YES];
    }
}

- (NSRect)boardRect {
    NSRect b = [self bounds];
    CGFloat pad = 8.0;
    CGFloat availW = MAX(64.0, NSWidth(b) - pad * 2.0);
    CGFloat availH = MAX(64.0, NSHeight(b) - pad * 2.0);
    CGFloat rawSide = floor(MIN(availW, availH) / 8.0) * 8.0;
    CGFloat ox = floor(NSMinX(b) + (NSWidth(b) - rawSide) * 0.5);
    CGFloat oy = floor(NSMinY(b) + (NSHeight(b) - rawSide) * 0.5);
    return NSMakeRect(ox, oy, rawSide, rawSide);
}

- (void)square:(int)sq toCol:(int *)outCol row:(int *)outRow {
    int f = LCSquareFile(sq);
    int r = LCSquareRank(sq);
    if (flipped) {
        *outCol = 7 - f;
        *outRow = r;
    } else {
        *outCol = f;
        *outRow = 7 - r;
    }
}

- (NSRect)rectForSquare:(int)sq {
    if (sq < 0 || sq > 63) return NSZeroRect;
    NSRect br = [self boardRect];
    CGFloat sqS = NSWidth(br) / 8.0;
    int col = 0, row = 0;
    [self square:sq toCol:&col row:&row];
    return NSMakeRect(NSMinX(br) + col * sqS, NSMinY(br) + row * sqS, sqS, sqS);
}

- (int)squareAtPoint:(NSPoint)pt {
    NSRect br = [self boardRect];
    if (!NSPointInRect(pt, br)) return -1;
    CGFloat sqS = NSWidth(br) / 8.0;
    int col = (int)floor((pt.x - NSMinX(br)) / sqS);
    int row = (int)floor((pt.y - NSMinY(br)) / sqS);
    if (col < 0 || col > 7 || row < 0 || row > 7) return -1;
    int file = flipped ? (7 - col) : col;
    int rank = flipped ? row : (7 - row);
    return LCSquareMake(file, rank);
}

- (NSRect)promotionOverlayRect {
    if (!promotionPending || promoToSq < 0) return NSZeroRect;
    NSRect br = [self boardRect];
    CGFloat sqS = NSWidth(br) / 8.0;
    int col = 0, row = 0;
    [self square:promoToSq toCol:&col row:&row];
    CGFloat x = NSMinX(br) + col * sqS;
    CGFloat y = (row <= 3) ? (NSMinY(br) + row * sqS) : (NSMinY(br) + (row - 3) * sqS);
    return NSMakeRect(x, y, sqS, sqS * 4.0);
}

- (int)promotionIndexAtPoint:(NSPoint)pt {
    NSRect ov = [self promotionOverlayRect];
    if (!NSPointInRect(pt, ov)) return -1;
    CGFloat sqS = NSWidth(ov);
    int col = 0, row = 0;
    [self square:promoToSq toCol:&col row:&row];
    int slot = (int)floor((pt.y - NSMinY(ov)) / sqS);
    if (slot < 0 || slot > 3) return -1;
    return (row <= 3) ? slot : (3 - slot);
}

- (BOOL)isSquareLegalTarget:(int)sq {
    for (NSNumber *num in legalTargets) {
        if ([num intValue] == sq) return YES;
    }
    return NO;
}

- (void)drawHintArrowInBoardRect:(NSRect)br {
    if (hintFrom < 0 || hintTo < 0) return;
    NSRect rf = [self rectForSquare:hintFrom];
    NSRect rt = [self rectForSquare:hintTo];
    NSPoint p1 = NSMakePoint(NSMidX(rf), NSMidY(rf));
    NSPoint p2 = NSMakePoint(NSMidX(rt), NSMidY(rt));
    CGFloat dx = p2.x - p1.x;
    CGFloat dy = p2.y - p1.y;
    CGFloat dist = hypot(dx, dy);
    if (dist < 1.0) return;

    CGFloat ux = dx / dist, uy = dy / dist;
    CGFloat sqS = NSWidth(br) / 8.0;
    CGFloat headLen = sqS * 0.34;
    CGFloat headW = sqS * 0.24;
    CGFloat shaftW = sqS * 0.13;

    NSPoint start = NSMakePoint(p1.x + ux * sqS * 0.16, p1.y + uy * sqS * 0.16);
    NSPoint tip = NSMakePoint(p2.x - ux * sqS * 0.10, p2.y - uy * sqS * 0.10);
    NSPoint neck = NSMakePoint(tip.x - ux * headLen, tip.y - uy * headLen);
    CGFloat px = -uy, py = ux;

    NSBezierPath *arrow = [NSBezierPath bezierPath];
    [arrow moveToPoint:NSMakePoint(start.x + px * shaftW * 0.5, start.y + py * shaftW * 0.5)];
    [arrow lineToPoint:NSMakePoint(neck.x + px * shaftW * 0.5, neck.y + py * shaftW * 0.5)];
    [arrow lineToPoint:NSMakePoint(neck.x + px * headW, neck.y + py * headW)];
    [arrow lineToPoint:tip];
    [arrow lineToPoint:NSMakePoint(neck.x - px * headW, neck.y - py * headW)];
    [arrow lineToPoint:NSMakePoint(neck.x - px * shaftW * 0.5, neck.y - py * shaftW * 0.5)];
    [arrow lineToPoint:NSMakePoint(start.x - px * shaftW * 0.5, start.y - py * shaftW * 0.5)];
    [arrow closePath];

    [lcAlpha(0x168f5c, 0.78) setFill];
    [arrow fill];
    [lcAlpha(0x0c5b3a, 0.90) setStroke];
    [arrow setLineWidth:1.4];
    [arrow stroke];
}

- (void)drawRect:(NSRect)dirtyRect {
    NSRect br = [self boardRect];
    CGFloat sqS = NSWidth(br) / 8.0;
    LCBoardPalette pal = paletteForTheme(boardTheme, LMIsDark());

    // Subtle board frame & drop shadow
    NSRect shadowR = NSOffsetRect(NSInsetRect(br, -5.0, -5.0), 0.0, 2.0);
    [lcAlpha(0x182338, 0.10) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:shadowR xRadius:11.0 yRadius:11.0] fill];

    NSRect frameR = NSInsetRect(br, -5.0, -5.0);
    [LMRawColor((unsigned int)pal.frameOuter) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:frameR xRadius:10.0 yRadius:10.0] fill];
    NSBezierPath *frameStroke = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(frameR, 0.5, 0.5)
                                                                xRadius:9.5 yRadius:9.5];
    [lcAlpha(pal.frameInner, 0.55) setStroke];
    [frameStroke setLineWidth:1.0];
    [frameStroke stroke];

    // Clip squares inside gently rounded board corners
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:br xRadius:6.0 yRadius:6.0] addClip];

    // Draw 64 squares
    for (int rank = 0; rank < 8; rank++) {
        for (int file = 0; file < 8; file++) {
            int sq = LCSquareMake(file, rank);
            NSRect r = [self rectForSquare:sq];
            BOOL isLight = ((file + rank) & 1) == 1;

            int baseHex = isLight ? pal.lightSq : pal.darkSq;
            if (sq == lastMoveFrom || sq == lastMoveTo) {
                baseHex = isLight ? pal.lastMoveLight : pal.lastMoveDark;
            }
            [LMRawColor((unsigned int)baseHex) setFill];
            NSRectFill(r);

            // Hint source/dest soft tint
            if (sq == hintFrom || sq == hintTo) {
                [lcAlpha(0x1da86a, 0.25) setFill];
                NSRectFill(r);
            }

            // Selected square accent
            if (sq == selectedSquare) {
                [lcAlpha(0x2266e3, 0.34) setFill];
                NSRectFill(r);
                NSBezierPath *selBox = [NSBezierPath bezierPathWithRect:NSInsetRect(r, 1.5, 1.5)];
                [lcAlpha(0x2266e3, 0.85) setStroke];
                [selBox setLineWidth:2.5];
                [selBox stroke];
            }

            // Drag hover highlight on legal target
            if (dragging && sq == hoverSquare && [self isSquareLegalTarget:sq]) {
                [lcAlpha(0x2266e3, 0.28) setFill];
                NSRectFill(r);
                NSBezierPath *hovBox = [NSBezierPath bezierPathWithRect:NSInsetRect(r, 2.0, 2.0)];
                [lcAlpha(0xffffff, 0.80) setStroke];
                [hovBox setLineWidth:2.5];
                [hovBox stroke];
            }

            // King in check vivid crimson glow
            if (sq == checkSquare) {
                NSRect inner = NSInsetRect(r, 2.0, 2.0);
                [lcAlpha(0xe02840, 0.34) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:inner xRadius:sqS * 0.22 yRadius:sqS * 0.22] fill];
                NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 2.5, 2.5)
                                                                     xRadius:sqS * 0.20 yRadius:sqS * 0.20];
                [lcAlpha(0xc91d35, 0.88) setStroke];
                [ring setLineWidth:2.6];
                [ring stroke];
            }

            // Coordinates along left edge (ranks) and bottom edge (files)
            if (showCoordinates) {
                int col = 0, row = 0;
                [self square:sq toCol:&col row:&row];
                CGFloat fontSize = MAX(9.5, MIN(12.0, sqS * 0.165));
                NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(fontSize, YES), NSFontAttributeName,
                    LMRawColor((unsigned int)(isLight ? pal.lightCoord : pal.darkCoord)), NSForegroundColorAttributeName,
                    nil];
                if (col == 0) {
                    NSString *rLabel = [NSString stringWithFormat:@"%d", rank + 1];
                    [rLabel drawAtPoint:NSMakePoint(NSMinX(r) + 3.5, NSMinY(r) + 2.0) withAttributes:attrs];
                }
                if (row == 7) {
                    NSString *fLabel = [NSString stringWithFormat:@"%c", (char)('a' + file)];
                    NSSize sz = [fLabel sizeWithAttributes:attrs];
                    [fLabel drawAtPoint:NSMakePoint(NSMaxX(r) - sz.width - 3.5, NSMaxY(r) - sz.height - 1.0)
                         withAttributes:attrs];
                }
            }
        }
    }

    // Draw pieces (except the piece currently being dragged)
    for (int sq = 0; sq < 64; sq++) {
        int8_t p = displayedPosition.board[sq];
        if (p == 0) continue;
        if (dragging && dragMoved && sq == dragFromSquare) {
            // Draw faint ghost on origin square
            NSRect r = NSInsetRect([self rectForSquare:sq], sqS * 0.05, sqS * 0.05);
            LCDrawChessPiece(LCPieceTypeOf(p), LCPieceColorOf(p), r, NO, 0.26);
            continue;
        }
        NSRect r = NSInsetRect([self rectForSquare:sq], sqS * 0.05, sqS * 0.05);
        LCDrawChessPiece(LCPieceTypeOf(p), LCPieceColorOf(p), r, YES, 1.0);
    }

    // Legal move indicators
    if (showLegalMoves && selectedSquare >= 0 && [legalTargets count] > 0) {
        for (NSNumber *num in legalTargets) {
            int tsq = [num intValue];
            NSRect tr = [self rectForSquare:tsq];
            int8_t occ = displayedPosition.board[tsq];
            if (occ != 0) {
                // Capture ring around enemy piece
                NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(tr, sqS * 0.07, sqS * 0.07)];
                [lcAlpha(0x162944, 0.30) setStroke];
                [ring setLineWidth:MAX(3.5, sqS * 0.075)];
                [ring stroke];
            } else {
                // Soft dot in center of empty square
                CGFloat d = sqS * 0.28;
                NSRect dotR = NSMakeRect(NSMidX(tr) - d * 0.5, NSMidY(tr) - d * 0.5, d, d);
                [lcAlpha(0x162944, 0.26) setFill];
                [[NSBezierPath bezierPathWithOvalInRect:dotR] fill];
            }
        }
    }

    // Hint arrow
    if (hintFrom >= 0 && hintTo >= 0) {
        [self drawHintArrowInBoardRect:br];
    }

    // Promotion picker overlay
    if (promotionPending) {
        // Subtle dim scrim over the board
        [lcAlpha(0x111827, 0.32) setFill];
        NSRectFill(br);

        NSRect ov = [self promotionOverlayRect];
        int col = 0, row = 0;
        [self square:promoToSq toCol:&col row:&row];

        // Drop shadow & crisp white card
        [lcAlpha(0x0b1220, 0.32) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(NSInsetRect(ov, -3.0, -3.0), 0.0, 3.0)
                                         xRadius:10.0 yRadius:10.0] fill];
        LMFill(ov, 0xffffff, 8.0);
        NSBezierPath *border = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(ov, 0.5, 0.5)
                                                               xRadius:7.5 yRadius:7.5];
        [LMColor(0x2266e3) setStroke];
        [border setLineWidth:2.0];
        [border stroke];

        for (int i = 0; i < 4; i++) {
            int slot = (row <= 3) ? i : (3 - i);
            NSRect cell = NSMakeRect(NSMinX(ov), NSMinY(ov) + slot * sqS, sqS, sqS);
            if (i == promoHoverIdx) {
                LMFill(NSInsetRect(cell, 3.0, 3.0), 0xe3edff, 6.0);
            }
            if (slot > 0) {
                LMLine(NSMinX(cell) + 8.0, NSMinY(cell), NSMaxX(cell) - 8.0, NSMinY(cell), 0xe4eaf3, 1.0);
            }
            LCDrawChessPiece(kPromoPieces[i], promoColor, NSInsetRect(cell, sqS * 0.08, sqS * 0.08), YES, 1.0);
        }
    }

    [NSGraphicsContext restoreGraphicsState];

    // Inner hairline on board edge
    NSBezierPath *innerEdge = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(br, 0.5, 0.5)
                                                              xRadius:5.5 yRadius:5.5];
    [lcAlpha(pal.frameInner, 0.55) setStroke];
    [innerEdge setLineWidth:1.0];
    [innerEdge stroke];

    // Dragged piece drawn lifted above everything
    if (dragging && dragMoved && dragPiece != 0) {
        CGFloat dragSize = sqS * 1.06;
        NSRect dr = NSMakeRect(dragCurrentPoint.x - dragSize * 0.5,
                               dragCurrentPoint.y - dragSize * 0.5,
                               dragSize, dragSize);
        LCDrawChessPiece(LCPieceTypeOf(dragPiece), LCPieceColorOf(dragPiece), dr, YES, 0.96);
    }
}

// ============================================================================
// Mouse & Keyboard Interaction
// ============================================================================

- (void)attemptMoveFrom:(int)fromSq to:(int)toSq {
    if (![self isSquareLegalTarget:toSq]) return;
    if ([delegate boardView:self isPromotionFrom:fromSq to:toSq]) {
        promotionPending = YES;
        promoFromSq = fromSq;
        promoToSq = toSq;
        promoColor = LCPieceColorOf(displayedPosition.board[fromSq]);
        promoHoverIdx = 0;
        [self clearSelection];
        [self setNeedsDisplay:YES];
        return;
    }
    [self clearSelection];
    [delegate boardView:self didCommitMoveFrom:fromSq to:toSq promotion:LCPieceNone];
}

- (void)selectSquare:(int)sq {
    selectedSquare = sq;
    [legalTargets removeAllObjects];
    NSArray *targets = [delegate boardView:self legalTargetsFromSquare:sq];
    if (targets) [legalTargets addObjectsFromArray:targets];
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];

    if (promotionPending) {
        int idx = [self promotionIndexAtPoint:pt];
        if (idx >= 0 && idx < 4) {
            int f = promoFromSq, t = promoToSq;
            LCPieceType choice = kPromoPieces[idx];
            [self cancelPromotion];
            [delegate boardView:self didCommitMoveFrom:f to:t promotion:choice];
        } else {
            [self cancelPromotion];
        }
        return;
    }

    if (!interactionEnabled) return;

    int sq = [self squareAtPoint:pt];
    if (sq < 0) {
        [self clearSelection];
        [self setNeedsDisplay:YES];
        return;
    }

    // If a piece is already selected and user clicks a legal destination square, move immediately
    if (selectedSquare >= 0 && [self isSquareLegalTarget:sq]) {
        [self attemptMoveFrom:selectedSquare to:sq];
        return;
    }

    // Otherwise check if the clicked square has a selectable piece for the active side
    if ([delegate boardView:self canSelectSquare:sq]) {
        [self selectSquare:sq];
        dragging = YES;
        dragMoved = NO;
        dragFromSquare = sq;
        dragPiece = displayedPosition.board[sq];
        dragStartPoint = pt;
        dragCurrentPoint = pt;
        hoverSquare = sq;
        [self setNeedsDisplay:YES];
    } else {
        [self clearSelection];
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseDragged:(NSEvent *)event {
    if (!dragging || !interactionEnabled) return;
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    dragCurrentPoint = pt;
    if (!dragMoved && hypot(pt.x - dragStartPoint.x, pt.y - dragStartPoint.y) >= 4.0) {
        dragMoved = YES;
    }
    hoverSquare = [self squareAtPoint:pt];
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event {
    if (!dragging) return;
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    int dropSq = [self squareAtPoint:pt];
    BOOL wasDragged = dragMoved;
    int fromSq = dragFromSquare;
    dragging = NO;
    dragMoved = NO;
    dragFromSquare = -1;
    dragPiece = 0;
    hoverSquare = -1;

    if (wasDragged && dropSq >= 0 && dropSq != fromSq && [self isSquareLegalTarget:dropSq]) {
        [self attemptMoveFrom:fromSq to:dropSq];
    } else {
        [self setNeedsDisplay:YES];
    }
}

- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    if (promotionPending && [chars length] > 0) {
        unichar ch = [chars characterAtIndex:0];
        LCPieceType choice = LCPieceNone;
        if (ch == 27) { // Escape
            [self cancelPromotion];
            return;
        } else if (ch == 'q' || ch == 'Q' || ch == '\r' || ch == '\n') {
            choice = LCPieceQueen;
        } else if (ch == 'r' || ch == 'R') {
            choice = LCPieceRook;
        } else if (ch == 'b' || ch == 'B') {
            choice = LCPieceBishop;
        } else if (ch == 'n' || ch == 'N') {
            choice = LCPieceKnight;
        }
        if (choice != LCPieceNone) {
            int f = promoFromSq, t = promoToSq;
            [self cancelPromotion];
            [delegate boardView:self didCommitMoveFrom:f to:t promotion:choice];
            return;
        }
    }
    [super keyDown:event];
}

@end
