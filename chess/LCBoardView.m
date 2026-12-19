// SPDX-License-Identifier: GPL-2.0-or-later
#import "LCBoardView.h"
#import "LCPieceArt.h"
#import "../kit/LumenKit.h"
#import "../kit/LumenSelection.h"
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

NSString *LCPieceName(int8_t piece) {
    static NSString *const names[] = {@"empty", @"pawn", @"knight", @"bishop", @"rook", @"queen", @"king"};
    if (!piece) return names[0];
    return [NSString stringWithFormat:@"%@ %@", piece > 0 ? @"White" : @"Black", names[LCPieceTypeOf(piece)]];
}

@interface LCBoardView (Private)
- (void)publishPromotion;
- (void)square:(int)sq toCol:(int *)outCol row:(int *)outRow;
@end

@implementation LCBoardView

// Both transforms are their own inverse. Keep focus in chess coordinates.
- (int)transform:(int)i { return i ^ (flipped ? 7 : 56); }

- (void)publishSquares {
    NSMutableArray *ids = [NSMutableArray arrayWithCapacity:64];
    for (int i = 0; i < 64; i++) [ids addObject:[LCChessGame squareName:[self transform:i]]];
    [squareIDs release];
    squareIDs = [ids copy];
}

- (void)changed {
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}

- (BOOL)becomeFirstResponder { [self changed]; return YES; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return YES; }

- (void)resetFocus {
    focusSquare = LCSquareMake(4, flipped ? 6 : 1);
    [self changed];
}

- (void)animateMove {
    if (suppressNextTravel) {
        suppressNextTravel = NO;
        travelX = (LMSpring){0};
        travelY = (LMSpring){0};
        [self setNeedsDisplay:YES];
        return;
    }
    if (lastMoveFrom < 0 || lastMoveTo < 0 || LMReducedMotion()) {
        travelX = (LMSpring){0};
        travelY = (LMSpring){0};
        [self setNeedsDisplay:YES];
        return;
    }
    int fromCol = 0, fromRow = 0, toCol = 0, toRow = 0;
    [self square:lastMoveFrom toCol:&fromCol row:&fromRow];
    [self square:lastMoveTo toCol:&toCol row:&toRow];
    NSTimeInterval now = LMMotionNow();
    double dx = (double)(fromCol - toCol);
    double dy = (double)(fromRow - toRow);
    travelX = (LMSpring){.value = dx, .destination = dx};
    travelY = (LMSpring){.value = dy, .destination = dy};
    LMSpringTargetSpatial(&travelX, 0.0, now, LMSpringSpatialDefault, 0.002, NO);
    LMSpringTargetSpatial(&travelY, 0.0, now, LMSpringSpatialDefault, 0.002, NO);
    [self setNeedsDisplay:YES];
}

+ (void)drawSwatch:(LCBoardTheme)theme inRect:(NSRect)r {
    LCBoardPalette pal = paletteForTheme(theme,LMIsDark());
    [NSGraphicsContext saveGraphicsState];
    NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:r xRadius:LMSpace1 yRadius:LMSpace1];
    [box addClip];
    [LMRawColor(pal.lightSq) set]; NSRectFill(r);
    [LMRawColor(pal.darkSq) set];
    NSRect tile = NSMakeRect(NSMinX(r),NSMinY(r),NSWidth(r)/2,NSHeight(r)/2);
    NSRectFill(tile); NSRectFill(NSOffsetRect(tile,NSWidth(tile),NSHeight(tile)));
    [LMRawColor(pal.frameInner) set]; [box stroke];
    [NSGraphicsContext restoreGraphicsState];
}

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
    [self publishSquares];
    focusSquare = LCSquareMake(4,1);
    pressedSquare = pressedPromotion = -1;
    showCoordinates = YES;
    showLegalMoves = YES;
    interactionEnabled = YES;
    boardTheme = LCBoardThemeSlate;
    selectedSquare = -1;
    liftedSquare = -1;
    fadingOriginSquare = -1;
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
    fadingLegalTargets = [[NSMutableArray alloc] init];
    return self;
}

- (void)dealloc {
    [squareIDs release];
    [promotionIDs release];
    [legalTargets release];
    [fadingLegalTargets release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (int)selectedSquare { return selectedSquare; }
- (int)focusedSquare { return focusSquare; }
- (BOOL)isAnimatingMove { return travelX.end != 0 || travelY.end != 0; }
- (BOOL)isAnimatingSelection { return selectionLift.end != 0; }
- (BOOL)isAnimatingLegalMoves { return legalFade.end != 0; }
- (BOOL)isAnimatingCheckPulse { return checkPulse.end != 0; }
- (double)selectionLiftValue { return selectionLift.value; }
- (double)legalMovesAlpha { return showLegalMoves ? MAX(0.0, MIN(1.0, legalFade.value)) : 0.0; }
- (double)checkPulseValue { return checkPulse.value; }

- (void)setPosition:(LCPosition)pos
       lastMoveFrom:(int)lmFrom
         lastMoveTo:(int)lmTo
        checkSquare:(int)chkSq {
    BOOL posChanged = (memcmp(&displayedPosition, &pos, sizeof(pos)) != 0);
    if (!posChanged && lmFrom == lastMoveFrom && lmTo == lastMoveTo && chkSq == checkSquare) return;
    BOOL newlyChecked = (chkSq >= 0 && (chkSq != checkSquare || posChanged));
    travelX = (LMSpring){0};
    travelY = (LMSpring){0};
    selectionLift = (LMSpring){0};
    liftedSquare = -1;
    legalFade = (LMSpring){0};
    [fadingLegalTargets removeAllObjects];
    fadingOriginSquare = -1;
    displayedPosition = pos;
    lastMoveFrom = lmFrom;
    lastMoveTo = lmTo;
    checkSquare = chkSq;
    NSTimeInterval now = LMMotionNow();
    BOOL reduced = LMReducedMotion();
    LMSpringTargetSpec(&checkGlow, chkSq >= 0 ? 1.0 : 0.0, now, LMSpringEffectsFast, reduced);
    if (newlyChecked) {
        LMSpringImpulse(&checkPulse, 14.0, now, reduced);
    } else if (chkSq < 0) {
        checkPulse = (LMSpring){0};
    }
    [self clearSelection];
    [self cancelPromotion];
    [self clearHint];
    [self setNeedsDisplay:YES];
}

- (void)clearSelection {
    NSTimeInterval now = LMMotionNow();
    BOOL reduced = LMReducedMotion();
    pressedSquare = pressedPromotion = -1;
    selectedSquare = -1;
    [legalTargets removeAllObjects];
    LMSpringTargetSpatial(&selectionLift, 0.0, now, LMSpringSpatialFast, 0.002, reduced);
    if (reduced) liftedSquare = -1;
    LMSpringTargetSpec(&legalFade, 0.0, now, LMSpringEffectsFast, reduced);
    if (reduced) {
        [fadingLegalTargets removeAllObjects];
        fadingOriginSquare = -1;
    }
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
    [self changed];
}

- (void)cancelPromotion {
    if (promotionPending) {
        promotionPending = NO;
        promoReveal = (LMSpring){0};
        focusSquare = promoFromSq;
        promoFromSq = -1;
        promoToSq = -1;
        promoHoverIdx = -1;
        [delegate promotionChanged];
        [self changed];
    }
}

- (BOOL)isPromotionPending { return promotionPending; }

- (BOOL)isFlippedBoard { return flipped; }
- (void)setFlippedBoard:(BOOL)f {
    if (flipped != f) {
        flipped = f;
        travelX = (LMSpring){0};
        travelY = (LMSpring){0};
        dragging = dragMoved = NO;
        pressedSquare = pressedPromotion = -1;
        [self publishSquares];
        [self publishPromotion];
        [self changed];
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
    [self changed];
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
    CGFloat pad = LMSpace2;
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

- (BOOL)enPassantFrom:(int)originSq to:(int)square {
    return originSq >= 0 && displayedPosition.epSquare == square &&
        LCPieceTypeOf(displayedPosition.board[originSq]) == LCPiecePawn;
}

- (BOOL)enPassant:(int)square {
    return [self enPassantFrom:selectedSquare to:square];
}

- (int)promotionSlot:(int)i {
    return [self transform:promoToSq] < 32 ? i : 3-i;
}

- (void)publishPromotion {
    if (!promotionPending) return;
    NSMutableArray *ids = [NSMutableArray array];
    for (int i = 0; i < 4; i++)
        [ids addObject:[NSString stringWithFormat:@"promotion-%d-%d-%d",promoFromSq,promoToSq,[self promotionSlot:i]]];
    [promotionIDs release];
    promotionIDs = [ids copy];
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
    LMPalette uiPal = LMPaletteCurrent();
    LCBoardPalette pal = paletteForTheme(boardTheme, uiPal.dark);
    NSTimeInterval now = LMMotionNow();
    BOOL reduced = LMReducedMotion();
    BOOL moving = NO;

    if (reduced) {
        travelX = (LMSpring){0};
        travelY = (LMSpring){0};
        LMSpringTargetSpatial(&selectionLift, selectedSquare >= 0 ? 1.0 : 0.0, now, LMSpringSpatialFast, 0.002, YES);
        if (selectedSquare < 0) liftedSquare = -1;
        LMSpringTargetSpec(&legalFade, (showLegalMoves && selectedSquare >= 0 && [legalTargets count] > 0) ? 1.0 : 0.0,
                           now, LMSpringEffectsFast, YES);
        if (selectedSquare < 0) {
            [fadingLegalTargets removeAllObjects];
            fadingOriginSquare = -1;
        }
        LMSpringTargetSpec(&checkGlow, checkSquare >= 0 ? 1.0 : 0.0, now, LMSpringEffectsFast, YES);
        checkPulse = (LMSpring){0};
        if (promotionPending) LMSpringTargetSpatial(&promoReveal, 1.0, now, LMSpringSpatialFast, 0.003, YES);
    } else {
        moving |= LMSpringAdvance(&travelX, now);
        moving |= LMSpringAdvance(&travelY, now);
        moving |= LMSpringAdvance(&selectionLift, now);
        if (!selectionLift.end && selectedSquare < 0) liftedSquare = -1;
        moving |= LMSpringAdvance(&legalFade, now);
        if (!legalFade.end && selectedSquare < 0) {
            [fadingLegalTargets removeAllObjects];
            fadingOriginSquare = -1;
        }
        moving |= LMSpringAdvance(&checkGlow, now);
        moving |= LMSpringAdvance(&checkPulse, now);
        if (promotionPending) moving |= LMSpringAdvance(&promoReveal, now);
    }

    // Subtle board frame & drop shadow harmonized with Light/Dark surfaces
    NSRect shadowR = NSOffsetRect(NSInsetRect(br, -5.0, -5.0), 0.0, 2.5);
    [lcAlpha(0x0b1220, uiPal.dark ? 0.34 : 0.12) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:shadowR xRadius:11.0 yRadius:11.0] fill];

    NSRect frameR = NSInsetRect(br, -5.0, -5.0);
    [LMRawColor((unsigned int)pal.frameOuter) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:frameR xRadius:10.0 yRadius:10.0] fill];
    NSBezierPath *frameStroke = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(frameR, 0.5, 0.5)
                                                                xRadius:9.5 yRadius:9.5];
    [lcAlpha(uiPal.dark ? uiPal.border : pal.frameInner, uiPal.dark ? 0.80 : 0.55) setStroke];
    [frameStroke setLineWidth:1.0];
    [frameStroke stroke];

    // Clip squares inside gently rounded board corners
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:br xRadius:6.0 yRadius:6.0] addClip];

    double selAmt = MAX(0.0, MIN(1.0, selectionLift.value));
    double chkAmt = MAX(0.0, MIN(1.0, checkGlow.value));
    double chkImpulse = MAX(0.0, checkPulse.value);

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

            // Selected square accent with squircle corner morph
            if ((sq == selectedSquare || (sq == liftedSquare && selectedSquare < 0)) && selAmt > 0.01) {
                [lcAlpha(uiPal.accentFill, 0.32 * selAmt) setFill];
                NSRectFill(r);
                CGFloat selRad = LMInterpolateRadius(1.5, MIN(7.0, sqS * 0.14), selAmt);
                NSBezierPath *selBox = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 1.5, 1.5)
                                                                       xRadius:selRad
                                                                       yRadius:selRad];
                [lcAlpha(uiPal.accentFill, 0.88 * selAmt) setStroke];
                [selBox setLineWidth:2.4];
                [selBox stroke];
            }

            // Drag hover highlight on legal target
            if (dragging && sq == hoverSquare && [self isSquareLegalTarget:sq]) {
                [lcAlpha(uiPal.accentFill, 0.30) setFill];
                NSRectFill(r);
                NSBezierPath *hovBox = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 2.0, 2.0)
                                                                       xRadius:MIN(6.0, sqS * 0.12)
                                                                       yRadius:MIN(6.0, sqS * 0.12)];
                [lcAlpha(0xffffff, 0.84) setStroke];
                [hovBox setLineWidth:2.5];
                [hovBox stroke];
            }

            // King in check vivid crimson glow + analytical check-impulse pulse
            if (sq == checkSquare && chkAmt > 0.01) {
                CGFloat pulseInset = MAX(0.8, 2.2 - chkImpulse * 3.2);
                NSRect inner = NSInsetRect(r, pulseInset, pulseInset);
                [lcAlpha(0xe02840, MIN(0.60, (0.34 + 0.45 * chkImpulse) * chkAmt)) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:inner xRadius:sqS * 0.22 yRadius:sqS * 0.22] fill];
                NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, pulseInset + 0.5, pulseInset + 0.5)
                                                                     xRadius:sqS * 0.20 yRadius:sqS * 0.20];
                [lcAlpha(0xc91d35, MIN(1.0, (0.86 + 0.30 * chkImpulse) * chkAmt)) setStroke];
                [ring setLineWidth:2.5 + 3.0 * chkImpulse];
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

    // Subtle legal-move destination dot/ring with LMSpringEffectsFast fade
    double fade = showLegalMoves ? MAX(0.0, MIN(1.0, legalFade.value)) : 0.0;
    NSArray *targetsToDraw = [legalTargets count] > 0 ? legalTargets : fadingLegalTargets;
    int originSq = selectedSquare >= 0 ? selectedSquare : fadingOriginSquare;
    if (fade > 0.005 && [targetsToDraw count] > 0) {
        for (NSNumber *num in targetsToDraw) {
            int tsq = [num intValue];
            if (tsq < 0 || tsq > 63) continue;
            NSRect tr = [self rectForSquare:tsq];
            BOOL isLightSq = ((LCSquareFile(tsq) + LCSquareRank(tsq)) & 1) == 1;
            int8_t occ = displayedPosition.board[tsq];
            if (occ || [self enPassantFrom:originSq to:tsq]) {
                NSRect ringRect = NSInsetRect(tr, sqS * 0.075, sqS * 0.075);
                if (!isLightSq) {
                    NSBezierPath *halo = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(ringRect, -1.0, -1.0)];
                    [lcAlpha(0xffffff, 0.22 * fade) setStroke];
                    [halo setLineWidth:1.2];
                    [halo stroke];
                }
                NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:ringRect];
                [lcAlpha(0x0f172a, (isLightSq ? 0.44 : 0.56) * fade) setStroke];
                [ring setLineWidth:MAX(3.0, sqS * 0.072)];
                [ring stroke];
            } else {
                CGFloat d = sqS * 0.25;
                NSRect dotR = NSMakeRect(NSMidX(tr) - d * 0.5, NSMidY(tr) - d * 0.5, d, d);
                [lcAlpha(0x0f172a, (isLightSq ? 0.36 : 0.48) * fade) setFill];
                [[NSBezierPath bezierPathWithOvalInRect:dotR] fill];
                if (!isLightSq) {
                    NSBezierPath *rim = [NSBezierPath bezierPathWithOvalInRect:dotR];
                    [lcAlpha(0xffffff, 0.24 * fade) setStroke];
                    [rim setLineWidth:1.0];
                    [rim stroke];
                }
            }
        }
    }

    BOOL hasTravel = (travelX.end != 0 || travelY.end != 0 ||
                      fabs(travelX.value) > 0.001 || fabs(travelY.value) > 0.001);
    BOOL hasLiftedPiece = (liftedSquare >= 0 && liftedSquare < 64 &&
                           displayedPosition.board[liftedSquare] != 0 &&
                           fabs(selectionLift.value) > 0.002 &&
                           !(dragging && dragMoved && liftedSquare == dragFromSquare) &&
                           !(hasTravel && liftedSquare == lastMoveTo));

    // Draw stationary pieces first, then lifted selected piece, then traveling piece
    for (int sq = 0; sq < 64; sq++) {
        int8_t p = displayedPosition.board[sq];
        if (p == 0 || (hasTravel && sq == lastMoveTo) || (hasLiftedPiece && sq == liftedSquare)) continue;
        if (dragging && dragMoved && sq == dragFromSquare) {
            NSRect r = NSInsetRect([self rectForSquare:sq], sqS * 0.05, sqS * 0.05);
            LCDrawChessPiece(LCPieceTypeOf(p), LCPieceColorOf(p), r, NO, 0.26);
            continue;
        }
        NSRect r = NSInsetRect([self rectForSquare:sq], sqS * 0.05, sqS * 0.05);
        LCDrawChessPiece(LCPieceTypeOf(p), LCPieceColorOf(p), r, YES, 1.0);
    }

    if (hasLiftedPiece) {
        int8_t p = displayedPosition.board[liftedSquare];
        double lift = selectionLift.value;
        NSRect sqR = [self rectForSquare:liftedSquare];
        CGFloat shadowAlpha = 0.16 * MAX(0.0, MIN(1.2, lift));
        if (shadowAlpha > 0.005) {
            NSRect dropOval = NSMakeRect(NSMidX(sqR) - sqS * 0.28, NSMaxY(sqR) - sqS * 0.20,
                                         sqS * 0.56, sqS * 0.12);
            [lcAlpha(0x0b1220, shadowAlpha) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:dropOval] fill];
        }
        NSRect baseR = NSInsetRect(sqR, sqS * 0.05, sqS * 0.05);
        CGFloat scale = 1.0 + 0.065 * lift;
        CGFloat pw = NSWidth(baseR) * scale, ph = NSHeight(baseR) * scale;
        NSRect liftedR = NSMakeRect(NSMidX(baseR) - pw * 0.5,
                                    NSMidY(baseR) - ph * 0.5 - sqS * 0.035 * lift,
                                    pw, ph);
        LCDrawChessPiece(LCPieceTypeOf(p), LCPieceColorOf(p), liftedR, YES, 1.0);
    }

    if (hasTravel && lastMoveTo >= 0 && lastMoveTo < 64) {
        NSRect to = [self rectForSquare:lastMoveTo];
        NSRect piece = NSOffsetRect(to, travelX.value * sqS, travelY.value * sqS);
        int8_t p = displayedPosition.board[lastMoveTo];
        if (p != 0) {
            LCDrawChessPiece(LCPieceTypeOf(p), LCPieceColorOf(p),
                             NSInsetRect(piece, sqS * 0.05, sqS * 0.05), YES, 1.0);
        }
    }

    // Hint arrow
    if (hintFrom >= 0 && hintTo >= 0) {
        [self drawHintArrowInBoardRect:br];
    }

    // Promotion picker overlay with semantic Light/Dark palette
    if (promotionPending) {
        CGFloat scrimAlpha = uiPal.dark ? LMOpacityScrimDark : LMOpacityScrimLight;
        [lcAlpha(0x0b1220, scrimAlpha) setFill];
        NSRectFill(br);

        NSRect ov = [self promotionOverlayRect];
        double reveal = reduced ? 1.0 : MAX(0.85, promoReveal.value);
        NSRect cardR = ov;
        if (fabs(reveal - 1.0) > 0.002) {
            CGFloat cw = NSWidth(ov) * reveal, ch = NSHeight(ov) * reveal;
            cardR = NSMakeRect(NSMidX(ov) - cw * 0.5, NSMidY(ov) - ch * 0.5, cw, ch);
        }
        int col = 0, row = 0;
        [self square:promoToSq toCol:&col row:&row];

        [lcAlpha(0x0b1220, uiPal.dark ? 0.45 : 0.28) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(NSInsetRect(cardR, -3.0, -3.0), 0.0, 3.0)
                                         xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay] fill];
        [LMRawColor(uiPal.controlBg) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:cardR xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
        NSBezierPath *border = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(cardR, 0.5, 0.5)
                                                               xRadius:LMRadiusControl - 0.5
                                                               yRadius:LMRadiusControl - 0.5];
        [LMRawColor(uiPal.accentBorder) setStroke];
        [border setLineWidth:1.75];
        [border stroke];

        CGFloat cellS = NSHeight(cardR) / 4.0;
        for (int i = 0; i < 4; i++) {
            int slot = (row <= 3) ? i : (3 - i);
            NSRect cell = NSMakeRect(NSMinX(cardR), NSMinY(cardR) + slot * cellS, NSWidth(cardR), cellS);
            if (i == promoHoverIdx) {
                NSRect pill = NSInsetRect(cell, 3.0, 3.0);
                [LMRawColor(uiPal.accentSoft) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
            }
            if (slot > 0) {
                [LMRawColor(uiPal.border) setFill];
                NSRectFill(NSMakeRect(NSMinX(cell) + 8.0, NSMinY(cell), MAX(0, NSWidth(cell) - 16.0), 1.0));
            }
            CGFloat pieceInset = cellS * (i == pressedPromotion ? 0.11 : 0.08);
            LCDrawChessPiece(kPromoPieces[i], promoColor, NSInsetRect(cell, pieceInset, pieceInset), YES, 1.0);
        }
    }

    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self && !dragMoved) {
        NSRect r = [self lumenAccessibilityFrameAtIndex:[self lumenAccessibilityFocusIndex]];
        [[NSColor blackColor] set];
        NSFrameRectWithWidth(NSInsetRect(r,1,1),LMStrokeFocus);
        [[NSColor whiteColor] set];
        NSFrameRectWithWidth(NSInsetRect(r,3,3),LMStrokeFocus);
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
        CGFloat dragSize = sqS * 1.08;
        NSRect dr = NSMakeRect(dragCurrentPoint.x - dragSize * 0.5,
                               dragCurrentPoint.y - dragSize * 0.5,
                               dragSize, dragSize);
        LCDrawChessPiece(LCPieceTypeOf(dragPiece), LCPieceColorOf(dragPiece), dr, YES, 0.97);
    }

    if (moving) LMRequestFrame(self, &requested);
}

// ============================================================================
// Mouse & Keyboard Interaction
// ============================================================================

- (void)attemptMoveFrom:(int)fromSq to:(int)toSq {
    if (!interactionEnabled || ![self isSquareLegalTarget:toSq]) return;
    focusSquare = toSq;
    if ([delegate boardView:self isPromotionFrom:fromSq to:toSq]) {
        promotionPending = YES;
        promoFromSq = fromSq;
        promoToSq = toSq;
        promoColor = LCPieceColorOf(displayedPosition.board[fromSq]);
        promoHoverIdx = 0;
        promoReveal = (LMSpring){0};
        LMSpringTargetSpatial(&promoReveal, 1.0, LMMotionNow(), LMSpringSpatialFast, 0.003, LMReducedMotion());
        [self publishPromotion];
        [self clearSelection];
        [delegate promotionChanged];
        [self changed];
        return;
    }
    [self clearSelection];
    [delegate boardView:self didCommitMoveFrom:fromSq to:toSq promotion:LCPieceNone];
}

- (void)selectSquare:(int)sq {
    NSTimeInterval now = LMMotionNow();
    BOOL reduced = LMReducedMotion();
    if (liftedSquare != sq) {
        selectionLift = (LMSpring){0};
        liftedSquare = sq;
    }
    selectedSquare = sq;
    LMSpringTargetSpatial(&selectionLift, 1.0, now, LMSpringSpatialFast, 0.002, reduced);
    [legalTargets removeAllObjects];
    NSArray *targets = [delegate boardView:self legalTargetsFromSquare:sq];
    if (targets) [legalTargets addObjectsFromArray:targets];
    [fadingLegalTargets setArray:legalTargets];
    fadingOriginSquare = sq;
    legalFade = (LMSpring){.value = (reduced && [legalTargets count] > 0) ? 1.0 : 0.0,
                           .destination = 0.0};
    LMSpringTargetSpec(&legalFade, [legalTargets count] > 0 ? 1.0 : 0.0, now, LMSpringEffectsFast, reduced);
    [self setNeedsDisplay:YES];
}

- (BOOL)activateSquare:(int)sq {
    if (!interactionEnabled || promotionPending || sq < 0 || sq >= 64) return NO;
    focusSquare = sq;
    if ([self isSquareLegalTarget:sq]) {
        [self attemptMoveFrom:selectedSquare to:sq];
    } else if (sq == selectedSquare) {
        [self clearSelection];
    } else if ([delegate boardView:self canSelectSquare:sq]) {
        [self clearHint];
        [self selectSquare:sq];
    } else {
        [self changed];
        return NO;
    }
    [self changed];
    return YES;
}

- (BOOL)promote:(int)i {
    if (!interactionEnabled || !promotionPending || i < 0 || i >= 4) return NO;
    int f = promoFromSq, t = promoToSq;
    [self cancelPromotion];
    focusSquare = t;
    [delegate boardView:self didCommitMoveFrom:f to:t promotion:kPromoPieces[i]];
    return YES;
}

- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    if (promotionPending) {
        pressedPromotion = [self promotionIndexAtPoint:pt];
        if (pressedPromotion < 0) [self cancelPromotion];
        else { promoHoverIdx = pressedPromotion; [self changed]; }
        return;
    }
    int sq = [self squareAtPoint:pt];
    if (sq < 0) return;
    focusSquare = sq;
    travelX = (LMSpring){0};
    travelY = (LMSpring){0};
    if (interactionEnabled) {
        if ([delegate boardView:self canSelectSquare:sq]) {
            if (sq == selectedSquare) pressedSquare = sq;
            else [self activateSquare:sq];
            dragging = YES;
            dragFromSquare = sq;
            dragPiece = displayedPosition.board[sq];
            dragStartPoint = dragCurrentPoint = pt;
        } else pressedSquare = sq;
    }
    [self changed];
}

- (void)mouseDragged:(NSEvent *)event {
    if (!dragging || !interactionEnabled) return;
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    dragCurrentPoint = pt;
    if (hypot(pt.x - dragStartPoint.x, pt.y - dragStartPoint.y) >= LMSpace1) dragMoved = YES;
    hoverSquare = [self squareAtPoint:pt];
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    int drop = [self squareAtPoint:pt], down = pressedSquare, promo = pressedPromotion;
    BOOL dragged = dragMoved;
    dragging = dragMoved = NO;
    pressedSquare = pressedPromotion = hoverSquare = -1;
    if (promotionPending) {
        if (promo == [self promotionIndexAtPoint:pt]) [self promote:promo];
    } else if (dragged && [self isSquareLegalTarget:drop]) {
        suppressNextTravel = YES;
        [self activateSquare:drop];
        suppressNextTravel = NO;
        travelX = (LMSpring){0};
        travelY = (LMSpring){0};
    } else if (!dragged && down == drop && down >= 0) {
        [self activateSquare:drop];
    }
    [self changed];
}

- (NSString *)accessibilityLabel {
    if (promotionPending) return @"Promote pawn. Choose queen, rook, bishop or knight. Escape cancels.";
    return [NSString stringWithFormat:@"Chessboard, %@ at bottom. %@", flipped ? @"Black" : @"White", [delegate boardStatus]];
}
- (BOOL)lumenAccessibilityIsGrid { return YES; }
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (NSArray *)lumenAccessibilityItemIDs { return promotionPending ? promotionIDs : squareIDs; }
- (NSUInteger)lumenAccessibilityFocusIndex {
    return promotionPending ? [self promotionSlot:promoHoverIdx] : [self transform:focusSquare];
}
- (NSIndexSet *)lumenAccessibilitySelection {
    return selectedSquare < 0 ? [NSIndexSet indexSet] : [NSIndexSet indexSetWithIndex:[self transform:selectedSquare]];
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [[self lumenAccessibilityItemIDs] count]) return nil;
    if (promotionPending) return [NSString stringWithFormat:@"Promote to %@",
        LCPieceName(LCPieceMake(kPromoPieces[[self promotionSlot:i]],promoColor))];
    int sq = [self transform:i];
    NSMutableString *s = [NSMutableString stringWithFormat:@"%@, %@", [squareIDs objectAtIndex:i],
        LCPieceName(displayedPosition.board[sq])];
    if (sq == checkSquare) [s appendString:@", in check"];
    if (sq == selectedSquare) [s appendFormat:@", selected, %lu legal destinations",(unsigned long)[legalTargets count]];
    if ([self isSquareLegalTarget:sq]) {
        [s appendString:[self enPassant:sq] ? @", capture en passant" :
            displayedPosition.board[sq] ? @", legal capture" : @", legal move"];
        if ([delegate boardView:self isPromotionFrom:selectedSquare to:sq]) [s appendString:@", promotion"];
    }
    if (sq == lastMoveFrom || sq == lastMoveTo) [s appendString:sq == lastMoveFrom ? @", last move from" : @", last move to"];
    if (sq == hintFrom || sq == hintTo) [s appendString:sq == hintFrom ? @", hint from" : @", hint to"];
    return s;
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i {
    if (i >= [[self lumenAccessibilityItemIDs] count]) return NSZeroRect;
    if (!promotionPending) return [self rectForSquare:[self transform:i]];
    NSRect r = [self promotionOverlayRect];
    r.size.height = r.size.width;
    return NSOffsetRect(r,0,i*r.size.height);
}
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    if (!indexes || [indexes count] > 1 || promotionPending) return NO;
    if (![indexes count]) [self clearSelection];
    else {
        if (!interactionEnabled || [indexes firstIndex] >= 64) return NO;
        int sq = [self transform:[indexes firstIndex]];
        if (![delegate boardView:self canSelectSquare:sq]) return NO;
        [self selectSquare:sq];
    }
    [self changed];
    return YES;
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (i >= [[self lumenAccessibilityItemIDs] count] || [self isHiddenOrHasHiddenAncestor]) return NO;
    [[self window] makeFirstResponder:self];
    if (promotionPending) promoHoverIdx = [self promotionSlot:i];
    else focusSquare = [self transform:i];
    [self changed];
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (![self lumenAccessibilityFocusAtIndex:i]) return NO;
    return promotionPending ? [self promote:promoHoverIdx] : [self activateSquare:focusSquare];
}

- (void)keyDown:(NSEvent *)event {
    NSString *chars = [[event charactersIgnoringModifiers] lowercaseString];
    unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
    LMCollectionLayout grid = {.columns = promotionPending ? 1 : 8, .count = promotionPending ? 4 : 64};
    NSUInteger next;
    if (LMCollectionNavigate(grid,[self lumenAccessibilityFocusIndex],key,&next)) {
        [self lumenAccessibilityFocusAtIndex:next];
    } else if ([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask|NSAlternateKeyMask)) {
        [super keyDown:event];
    } else if (key == 27) {
        if (promotionPending) [self cancelPromotion];
        else if (selectedSquare >= 0 || hintFrom >= 0) { [self clearSelection]; [self clearHint]; [self changed]; }
        else [delegate returnToLive:self];
    } else if (key == ' ' || key == '\r' || key == 3 || key == '\n') {
        if (![event isARepeat]) [self lumenAccessibilityActivateAtIndex:[self lumenAccessibilityFocusIndex]];
    } else if (promotionPending && [chars length] == 1 && [@"qrbn" rangeOfString:chars].location != NSNotFound) {
        if (![event isARepeat]) [self promote:[@"qrbn" rangeOfString:chars].location];
    } else if (!promotionPending && key == NSPageUpFunctionKey) [delegate stepHistoryPrev:self];
    else if (!promotionPending && key == NSPageDownFunctionKey) [delegate stepHistoryNext:self];
    else [super keyDown:event];
}
@end
