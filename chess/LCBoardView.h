// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Chess — Interactive AppKit chessboard view with drag/drop, highlights, hints, and promotion picker.
#pragma once
#import <AppKit/AppKit.h>
#import "LCChessEngine.h"
#import "../kit/LumenAccessibleCollection.h"
#import "../kit/LumenMotion.h"

NSString *LCPieceName(int8_t piece);

typedef enum {
    LCBoardThemeSlate  = 0,
    LCBoardThemeWalnut = 1,
    LCBoardThemeSage   = 2
} LCBoardTheme;

@class LCBoardView;

@protocol LCBoardViewDelegate <NSObject>
- (BOOL)boardView:(LCBoardView *)view canSelectSquare:(int)sq;
- (NSArray *)boardView:(LCBoardView *)view legalTargetsFromSquare:(int)sq;
- (BOOL)boardView:(LCBoardView *)view isPromotionFrom:(int)fromSq to:(int)toSq;
- (void)boardView:(LCBoardView *)view didCommitMoveFrom:(int)fromSq to:(int)toSq promotion:(LCPieceType)promo;
- (void)stepHistoryPrev:(id)sender;
- (void)stepHistoryNext:(id)sender;
- (void)returnToLive:(id)sender;
- (NSString *)boardStatus;
- (void)promotionChanged;
@end

@interface LCBoardView : NSView <LMAccessibleCollection> {
    id<LCBoardViewDelegate> delegate;
    LCPosition displayedPosition;
    BOOL flipped;
    BOOL showCoordinates;
    BOOL showLegalMoves;
    BOOL interactionEnabled;
    LCBoardTheme boardTheme;

    NSArray *squareIDs, *promotionIDs;
    int focusSquare, pressedSquare, pressedPromotion;
    LMSpring travelX, travelY;
    LMSpring selectionLift;
    LMSpring legalFade;
    LMSpring checkGlow, checkPulse;
    LMSpring promoReveal;
    NSTimeInterval requested;
    BOOL suppressNextTravel;
    int selectedSquare;
    int liftedSquare;
    NSMutableArray *legalTargets;
    NSMutableArray *fadingLegalTargets;
    int fadingOriginSquare;
    int lastMoveFrom;
    int lastMoveTo;
    int checkSquare;
    int hintFrom;
    int hintTo;

    BOOL dragging;
    BOOL dragMoved;
    int dragFromSquare;
    int8_t dragPiece;
    NSPoint dragStartPoint;
    NSPoint dragCurrentPoint;
    int hoverSquare;

    BOOL promotionPending;
    int promoFromSq;
    int promoToSq;
    LCColor promoColor;
    int promoHoverIdx;
}

- (id)initWithFrame:(NSRect)frame delegate:(id<LCBoardViewDelegate>)aDelegate;

- (void)setPosition:(LCPosition)pos
       lastMoveFrom:(int)lmFrom
         lastMoveTo:(int)lmTo
        checkSquare:(int)chkSq;

- (void)resetFocus;
- (void)animateMove;
- (void)clearSelection;
- (void)clearHint;
- (void)setHintFrom:(int)fromSq to:(int)toSq;
- (void)cancelPromotion;
- (BOOL)isPromotionPending;

- (BOOL)isFlippedBoard;
- (void)setFlippedBoard:(BOOL)f;

- (BOOL)showCoordinates;
- (void)setShowCoordinates:(BOOL)show;

- (BOOL)showLegalMoves;
- (void)setShowLegalMoves:(BOOL)show;

- (BOOL)interactionEnabled;
- (void)setInteractionEnabled:(BOOL)enabled;

- (LCBoardTheme)boardTheme;
- (void)setBoardTheme:(LCBoardTheme)theme;

+ (void)drawSwatch:(LCBoardTheme)theme inRect:(NSRect)r;
+ (NSString *)displayNameForTheme:(LCBoardTheme)theme;

// Geometry helpers (also useful for testing / hit precision)
- (NSRect)boardRect;
- (NSRect)rectForSquare:(int)sq;
- (int)squareAtPoint:(NSPoint)pt;

// State & spatial spring inspection hooks
- (int)selectedSquare;
- (int)focusedSquare;
- (BOOL)isAnimatingMove;
- (BOOL)isAnimatingSelection;
- (BOOL)isAnimatingLegalMoves;
- (BOOL)isAnimatingCheckPulse;
- (double)selectionLiftValue;
- (double)legalMovesAlpha;
- (double)checkPulseValue;

@end
