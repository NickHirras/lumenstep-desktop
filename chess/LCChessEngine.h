// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Chess — Complete FIDE-legal chess rules engine, FEN/PGN codec, and fallback AI.
#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>

typedef enum {
    LCColorWhite = 0,
    LCColorBlack = 1
} LCColor;

typedef enum {
    LCPieceNone = 0,
    LCPiecePawn = 1,
    LCPieceKnight = 2,
    LCPieceBishop = 3,
    LCPieceRook = 4,
    LCPieceQueen = 5,
    LCPieceKing = 6
} LCPieceType;

typedef enum {
    LCCastleWK = 1 << 0,
    LCCastleWQ = 1 << 1,
    LCCastleBK = 1 << 2,
    LCCastleBQ = 1 << 3
} LCCastleRights;

typedef enum {
    LCStatusInProgress = 0,
    LCStatusCheck,
    LCStatusCheckmateWhiteWins,
    LCStatusCheckmateBlackWins,
    LCStatusStalemate,
    LCStatusDrawFiftyMove,
    LCStatusDrawRepetition,
    LCStatusDrawInsufficientMaterial,
    LCStatusDrawAgreement,
    LCStatusResignedWhiteWins,
    LCStatusResignedBlackWins
} LCGameStatus;

typedef struct {
    int8_t piece; // >0 white LCPieceType, <0 black -LCPieceType, 0 empty
} LCSquare;

typedef struct {
    int8_t from;      // 0..63 (file + rank*8, a1=0, h8=63)
    int8_t to;        // 0..63
    int8_t promotion; // LCPieceType (0 if not promotion, else Q/R/B/N)
    uint8_t flags;    // bit 0: capture, bit 1: en passant, bit 2: castle K, bit 3: castle Q, bit 4: double push
} LCMove;

enum {
    LCMoveFlagCapture    = 1 << 0,
    LCMoveFlagEnPassant  = 1 << 1,
    LCMoveFlagCastleK    = 1 << 2,
    LCMoveFlagCastleQ    = 1 << 3,
    LCMoveFlagDoublePush = 1 << 4
};

typedef struct {
    int8_t board[64];
    LCColor sideToMove;
    uint8_t castling;
    int8_t epSquare; // -1 if none, else 0..63
    int halfmoveClock;
    int fullmoveNumber;
} LCPosition;

static inline int LCSquareMake(int file, int rank) { return rank * 8 + file; }
static inline int LCSquareFile(int sq) { return sq & 7; }
static inline int LCSquareRank(int sq) { return sq >> 3; }
static inline LCPieceType LCPieceTypeOf(int8_t p) { return (LCPieceType)(p < 0 ? -p : p); }
static inline LCColor LCPieceColorOf(int8_t p) { return p > 0 ? LCColorWhite : LCColorBlack; }
static inline int8_t LCPieceMake(LCPieceType t, LCColor c) { return c == LCColorWhite ? (int8_t)t : (int8_t)(-(int)t); }
static inline LCColor LCOppositeColor(LCColor c) { return c == LCColorWhite ? LCColorBlack : LCColorWhite; }

@interface LCMoveRecord : NSObject {
    NSString *identity;
    LCMove move;
    int8_t movedPiece;
    int8_t capturedPiece;
    NSString *san;
    NSString *uci;
    LCPosition positionBefore;
    LCPosition positionAfter;
    NSString *repetitionKeyAfter;
}
@property (nonatomic, readonly) NSString *identity;
@property (nonatomic, readonly) LCMove move;
@property (nonatomic, readonly) int8_t movedPiece;
@property (nonatomic, readonly) int8_t capturedPiece;
@property (nonatomic, readonly) NSString *san;
@property (nonatomic, readonly) NSString *uci;
@property (nonatomic, readonly) LCPosition positionBefore;
@property (nonatomic, readonly) LCPosition positionAfter;
@property (nonatomic, readonly) NSString *repetitionKeyAfter;
@end

@interface LCChessGame : NSObject {
    LCPosition initialPosition;
    LCPosition currentPosition;
    NSMutableArray *history;      // array of LCMoveRecord
    NSMutableArray *redoStack;    // array of LCMoveRecord
    NSMutableArray *positionKeys; // repetition keys for initial + each ply
    BOOL resigned;
    LCColor resignedBy;
    BOOL drawAgreed;
    LCGameStatus redoResult;
    NSString *whitePlayerName;
    NSString *blackPlayerName;
    NSString *eventName;
    NSString *siteName;
}

+ (NSString *)startFEN;
+ (NSString *)squareName:(int)sq;
+ (int)squareFromName:(NSString *)name;
+ (NSString *)uciForMove:(LCMove)move;
+ (BOOL)parseFEN:(NSString *)fen intoPosition:(LCPosition *)outPos error:(NSString **)outError;
+ (NSString *)fenForPosition:(LCPosition)pos;
+ (BOOL)isSquare:(int)sq attackedBy:(LCColor)attacker inPosition:(const LCPosition *)pos;
+ (BOOL)isKingInCheck:(LCColor)color inPosition:(const LCPosition *)pos;
+ (int)generateLegalMovesForPosition:(const LCPosition *)pos outMoves:(LCMove *)moves maxMoves:(int)maxMoves;
+ (uint64_t)perftForPosition:(const LCPosition *)pos depth:(int)depth;

- (id)init;
- (void)resetToStart;
- (BOOL)loadFEN:(NSString *)fen error:(NSString **)outError;
- (NSString *)currentFEN;
- (NSString *)initialFEN;

- (LCPosition)position;
- (LCPosition)positionAtPly:(NSUInteger)ply; // 0 = initial, [history count] = live
- (int8_t)pieceAtSquare:(int)sq;
- (LCColor)sideToMove;
- (NSUInteger)plyCount;
- (NSArray *)moveHistory;
- (BOOL)canUndo;
- (BOOL)canRedo;

- (BOOL)isInCheck;
- (int)kingSquareForColor:(LCColor)color;
- (LCGameStatus)status;
- (BOOL)isGameOver;
- (NSString *)statusText;
- (NSString *)pgnResultString;

- (NSArray *)legalMovesFromSquare:(int)sq;
- (BOOL)isPromotionMoveFrom:(int)fromSq to:(int)toSq;
- (BOOL)makeMoveFrom:(int)fromSq to:(int)toSq promotion:(LCPieceType)promo;
- (BOOL)makeUCIMove:(NSString *)uci;
- (BOOL)makeSANMove:(NSString *)san;
- (BOOL)undoMove;
- (BOOL)redoMove;

- (BOOL)hasDeclaredResult;
- (void)resignSide:(LCColor)side;
- (void)agreeDraw;

- (NSArray *)capturedPiecesBy:(LCColor)capturer; // NSNumber of LCPieceType sorted high->low
- (int)materialAdvantageForWhite;                // >0 White ahead, <0 Black ahead

- (NSString *)uciMovesListString;
- (NSString *)exportPGN;
- (BOOL)loadPGNOrFEN:(NSString *)text error:(NSString **)outError;

- (void)setWhitePlayerName:(NSString *)name;
- (void)setBlackPlayerName:(NSString *)name;
- (NSString *)whitePlayerName;
- (NSString *)blackPlayerName;

// Built-in alpha-beta fallback engine when Stockfish is unavailable
- (BOOL)computeFallbackBestMove:(LCMove *)outMove depth:(int)depth;

@end
