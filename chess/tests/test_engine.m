// SPDX-License-Identifier: GPL-2.0-or-later
// Comprehensive unit & Stockfish UCI integration tests for Lumen Chess.
#import "../LCChessEngine.h"
#import "../LCUCIEngine.h"
#include <stdio.h>
#include <stdlib.h>

static int gFailures = 0;
static int gPasses = 0;

#define CHECK(cond, msg) do { \
    if (cond) { gPasses++; } \
    else { \
        gFailures++; \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, msg); \
    } \
} while (0)

static void testInitialAndPerft(void) {
    LCChessGame *g = [[[LCChessGame alloc] init] autorelease];
    LCPosition pos = [g position];
    CHECK([[g currentFEN] isEqualToString:[LCChessGame startFEN]], "Start FEN matches standard");
    CHECK([LCChessGame perftForPosition:&pos depth:1] == 20ULL, "Perft(1) == 20");
    CHECK([LCChessGame perftForPosition:&pos depth:2] == 400ULL, "Perft(2) == 400");
    CHECK([LCChessGame perftForPosition:&pos depth:3] == 8902ULL, "Perft(3) == 8902");

    // Kiwipete position (famous castling / en passant / promotion stress test)
    LCPosition kiwi;
    BOOL ok = [LCChessGame parseFEN:@"r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1"
                       intoPosition:&kiwi error:NULL];
    CHECK(ok, "Parse Kiwipete FEN");
    CHECK([LCChessGame perftForPosition:&kiwi depth:1] == 48ULL, "Kiwipete perft(1) == 48");
    CHECK([LCChessGame perftForPosition:&kiwi depth:2] == 2039ULL, "Kiwipete perft(2) == 2039");
}

static void testCastlingRules(void) {
    LCChessGame *g = [[[LCChessGame alloc] init] autorelease];
    // Castling available both sides
    CHECK([g loadFEN:@"r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1" error:NULL], "Load castling test FEN");
    CHECK([g makeMoveFrom:[LCChessGame squareFromName:@"e1"] to:[LCChessGame squareFromName:@"g1"] promotion:LCPieceNone],
          "White kingside castling legal");
    CHECK([g pieceAtSquare:[LCChessGame squareFromName:@"g1"]] == LCPieceMake(LCPieceKing, LCColorWhite),
          "King moved to g1");
    CHECK([g pieceAtSquare:[LCChessGame squareFromName:@"f1"]] == LCPieceMake(LCPieceRook, LCColorWhite),
          "Rook moved to f1");
    LCMoveRecord *rec = [[g moveHistory] lastObject];
    CHECK([[rec san] isEqualToString:@"O-O"], "SAN is O-O");

    // Castling through attacked square must be rejected
    CHECK([g loadFEN:@"4k3/8/8/8/8/8/5r2/R3K2R w KQ - 0 1" error:NULL], "Load castling-through-check FEN");
    CHECK(![g makeMoveFrom:[LCChessGame squareFromName:@"e1"] to:[LCChessGame squareFromName:@"g1"] promotion:LCPieceNone],
          "Castling kingside through attacked f1 rejected");
    CHECK([g makeMoveFrom:[LCChessGame squareFromName:@"e1"] to:[LCChessGame squareFromName:@"c1"] promotion:LCPieceNone],
          "Castling queenside still legal");

    // Castling out of check must be rejected
    CHECK([g loadFEN:@"4k3/8/8/8/8/8/4r3/R3K2R w KQ - 0 1" error:NULL], "Load castling-in-check FEN");
    CHECK(![g makeMoveFrom:[LCChessGame squareFromName:@"e1"] to:[LCChessGame squareFromName:@"g1"] promotion:LCPieceNone],
          "Castling kingside while in check rejected");
    CHECK(![g makeMoveFrom:[LCChessGame squareFromName:@"e1"] to:[LCChessGame squareFromName:@"c1"] promotion:LCPieceNone],
          "Castling queenside while in check rejected");
}

static void testEnPassantAndDiscoveredCheck(void) {
    LCChessGame *g = [[[LCChessGame alloc] init] autorelease];
    // Standard en passant
    CHECK([g makeSANMove:@"e4"], "1. e4");
    CHECK([g makeSANMove:@"a6"], "1... a6");
    CHECK([g makeSANMove:@"e5"], "2. e5");
    CHECK([g makeSANMove:@"d5"], "2... d5");
    CHECK([g makeMoveFrom:[LCChessGame squareFromName:@"e5"] to:[LCChessGame squareFromName:@"d6"] promotion:LCPieceNone],
          "3. exd6 en passant legal");
    CHECK([g pieceAtSquare:[LCChessGame squareFromName:@"d5"]] == 0, "Captured pawn on d5 removed");
    CHECK([g pieceAtSquare:[LCChessGame squareFromName:@"d6"]] == LCPieceMake(LCPiecePawn, LCColorWhite),
          "White pawn landed on d6");

    // En passant horizontal discovered check must be illegal!
    // White king a5, white pawn d5, black pawn e5 (ep e6), black rook h5
    CHECK([g loadFEN:@"4k3/8/8/K2pP2r/8/8/8/8 w - d6 0 1" error:NULL], "Load EP discovered check FEN");
    CHECK(![g makeMoveFrom:[LCChessGame squareFromName:@"e5"] to:[LCChessGame squareFromName:@"d6"] promotion:LCPieceNone],
          "EP capture exposing horizontal rook check rejected");
}

static void testPromotion(void) {
    LCChessGame *g = [[[LCChessGame alloc] init] autorelease];
    CHECK([g loadFEN:@"4k3/P7/8/8/8/8/8/4K3 w - - 0 1" error:NULL], "Load promotion FEN");
    int a7 = [LCChessGame squareFromName:@"a7"];
    int a8 = [LCChessGame squareFromName:@"a8"];
    CHECK([g isPromotionMoveFrom:a7 to:a8], "a7-a8 detected as promotion");
    CHECK([g makeMoveFrom:a7 to:a8 promotion:LCPieceKnight], "Underpromotion to Knight legal");
    CHECK([g pieceAtSquare:a8] == LCPieceMake(LCPieceKnight, LCColorWhite), "Knight placed on a8");
    CHECK([[[[g moveHistory] lastObject] san] isEqualToString:@"a8=N"], "SAN is a8=N");

    CHECK([g undoMove], "Undo underpromotion");
    CHECK([g makeMoveFrom:a7 to:a8 promotion:LCPieceQueen], "Promote to Queen");
    CHECK([g pieceAtSquare:a8] == LCPieceMake(LCPieceQueen, LCColorWhite), "Queen placed on a8");
    CHECK([[[[g moveHistory] lastObject] san] isEqualToString:@"a8=Q+"], "SAN is a8=Q+");
}

static void testCheckmateStalemateDraws(void) {
    // Scholar's Mate
    LCChessGame *g = [[[LCChessGame alloc] init] autorelease];
    NSArray *scholars = [NSArray arrayWithObjects:@"e4", @"e5", @"Qh5", @"Nc6", @"Bc4", @"Nf6", @"Qxf7", nil];
    for (NSString *m in scholars) {
        CHECK([g makeSANMove:m], "Scholar's mate move");
    }
    CHECK([g status] == LCStatusCheckmateWhiteWins, "Scholar's mate -> Checkmate White Wins");
    CHECK([[[[g moveHistory] lastObject] san] isEqualToString:@"Qxf7#"], "Final SAN is Qxf7#");
    CHECK([[g pgnResultString] isEqualToString:@"1-0"], "PGN result 1-0");

    // Stalemate
    CHECK([g loadFEN:@"7k/5Q2/6K1/8/8/8/8/8 b - - 0 1" error:NULL], "Load stalemate FEN");
    CHECK([g status] == LCStatusStalemate, "Detected stalemate");
    CHECK([g isGameOver], "Stalemate is game over");

    // Insufficient material: K+B vs K
    CHECK([g loadFEN:@"4k3/8/8/8/8/8/3B4/4K3 w - - 0 1" error:NULL], "Load K+B vs K FEN");
    CHECK([g status] == LCStatusDrawInsufficientMaterial, "K+B vs K insufficient material");

    // 50-move rule
    CHECK([g loadFEN:@"4k3/8/8/8/8/8/3R4/4K3 w - - 100 60" error:NULL], "Load 50-move FEN");
    CHECK([g status] == LCStatusDrawFiftyMove, "Detected 50-move draw");

    // Threefold repetition
    [g resetToStart];
    NSArray *repMoves = [NSArray arrayWithObjects:
        @"Nf3", @"Nf6", @"Ng1", @"Ng8",
        @"Nf3", @"Nf6", @"Ng1", @"Ng8", nil];
    for (NSString *m in repMoves) {
        CHECK([g makeSANMove:m], "Repetition move");
    }
    CHECK([g status] == LCStatusDrawRepetition, "Detected threefold repetition draw");
}

static void testUndoRedoAndPGNRoundTrip(void) {
    LCChessGame *g = [[[LCChessGame alloc] init] autorelease];
    NSArray *gameMoves = [NSArray arrayWithObjects:
        @"e4", @"e5", @"Nf3", @"Nc6", @"Bb5", @"a6", @"Ba4", @"Nf6", @"O-O", @"Be7", nil];
    for (NSString *m in gameMoves) {
        CHECK([g makeSANMove:m], "Ruy Lopez move");
    }
    NSString *fen10 = [g currentFEN];
    NSString *pgn = [g exportPGN];
    CHECK([pgn rangeOfString:@"1. e4 e5 2. Nf3 Nc6 3. Bb5 a6 4. Ba4 Nf6 5. O-O Be7"].location != NSNotFound,
          "PGN contains formatted movetext");

    CHECK([g undoMove], "Undo ply 10");
    CHECK([g undoMove], "Undo ply 9 (O-O)");
    CHECK([g plyCount] == 8, "Ply count after 2 undos is 8");
    CHECK(([g position].castling & LCCastleWK) != 0, "Castling right restored after undo of O-O");
    CHECK([g redoMove], "Redo ply 9");
    CHECK([g redoMove], "Redo ply 10");
    CHECK([[g currentFEN] isEqualToString:fen10], "FEN matches after undo/redo");

    LCChessGame *g2 = [[[LCChessGame alloc] init] autorelease];
    NSString *err = nil;
    CHECK([g2 loadPGNOrFEN:pgn error:&err], "Reload exported PGN");
    CHECK([g2 plyCount] == 10, "Reloaded PGN has 10 plies");
    CHECK([[g2 currentFEN] isEqualToString:fen10], "Reloaded PGN reaches exact same FEN");
}

static void testFallbackAndStockfishUCI(void) {
    // 1. Test built-in alpha-beta fallback
    LCChessGame *g = [[[LCChessGame alloc] init] autorelease];
    // Mate in 1 for White: Qh7# or similar (4k3/8/4K3/8/8/8/8/7R w - - 0 1 -> Rh8#)
    CHECK([g loadFEN:@"4k3/8/4K3/8/8/8/8/7R w - - 0 1" error:NULL], "Load mate-in-1 FEN");
    LCMove fbMove;
    CHECK([g computeFallbackBestMove:&fbMove depth:2], "Fallback AI returns move");
    CHECK([g makeMoveFrom:fbMove.from to:fbMove.to promotion:(LCPieceType)fbMove.promotion],
          "Fallback AI move is legal");
    CHECK([g status] == LCStatusCheckmateWhiteWins, "Fallback AI finds mate in 1 (Rh8#)");

    // 2. Test live Debian Stockfish UCI if present
    NSString *sfPath = [LCUCIEngine discoverEnginePath];
    CHECK(sfPath != nil, "Stockfish binary discovered in test environment");
    if (sfPath) {
        LCUCIEngine *eng = [[[LCUCIEngine alloc] initWithDelegate:nil] autorelease];
        [eng setDifficulty:LCDifficultyMaster];
        CHECK([eng start], "Start Stockfish UCI subprocess");

        NSString *mateFEN = @"4k3/8/4K3/8/8/8/8/7R w - - 0 1";
        NSString *best = [eng synchronousBestMoveForFEN:mateFEN movetimeMs:150 timeoutSeconds:5.0];
        CHECK(best != nil && [best isEqualToString:@"h1h8"], "Stockfish finds mate in 1 (h1h8)");

        // Also test from standard starting position
        NSString *openMove = [eng synchronousBestMoveForFEN:[LCChessGame startFEN] movetimeMs:120 timeoutSeconds:5.0];
        LCChessGame *gStart = [[[LCChessGame alloc] init] autorelease];
        CHECK(openMove != nil && [gStart makeUCIMove:openMove], "Stockfish opening move is legal");

        [eng stopEngine];
    }
}

@interface ReplyProbe : NSObject <LCUCIEngineDelegate> {
@public
    NSInteger received;
    int replies;
    BOOL ready, correct;
}
@end
@implementation ReplyProbe
- (void)uciEngine:(LCUCIEngine *)engine didBecomeReadyWithName:(NSString *)name { ready = YES; }
- (void)uciEngine:(LCUCIEngine *)engine didReceiveBestMove:(NSString *)move forTag:(NSInteger)tag isHint:(BOOL)hint {
    replies++;
    received = tag;
    correct = hint && [move isEqual:@"d2d4"];
}
@end

static void testCancellation(void) {
    setenv("LUMEN_CHESS_ENGINE","chess/tests/delayed-engine",1);
    ReplyProbe *probe = [ReplyProbe new];
    LCUCIEngine *engine = [[LCUCIEngine alloc] initWithDelegate:probe];
    CHECK([engine start], "Start delayed UCI fixture");
    [engine requestMoveForInitialFEN:nil uciMoves:nil isHint:NO];
    [engine cancelSearch];
    [engine requestMoveForInitialFEN:nil uciMoves:nil isHint:NO];
    for (int i=0; i<100 && !probe->ready; i++)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    CHECK(probe->ready && [engine isSearching], "Replacement starts after handshake");
    [engine cancelSearch];
    [engine requestMoveForInitialFEN:nil uciMoves:nil isHint:NO];
    [engine cancelSearch];
    NSInteger latest = [engine requestMoveForInitialFEN:nil uciMoves:nil isHint:YES];
    for (int i=0; i<100 && !probe->replies; i++)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    CHECK(probe->replies==1 && probe->correct && probe->received==latest, "Discard stale bestmove before replacement");
    [engine stopEngine];
    CHECK(![engine isSearching] && ![engine isAvailable], "Stopped engine released");
    [engine release]; [probe release];
    unsetenv("LUMEN_CHESS_ENGINE");
}

static void testRecovery(void) {
    LCChessGame *g = [[[LCChessGame alloc] init] autorelease];
    CHECK([g makeSANMove:@"e4"], "Start recovery fixture");
    NSString *before = [g currentFEN];
    for (NSString *bad in [NSArray arrayWithObjects:@"[broken]", @"1. e4 {unfinished", @"1. e4 e5 2. Qa9",
            @"8/8/8/8/8/8/k7/4K3 w - - bad 1", nil]) {
        CHECK(![g loadPGNOrFEN:bad error:NULL] && [[g currentFEN] isEqual:before], "Reject invalid import atomically");
    }
    [g resignSide:LCColorBlack];
    NSString *pgn = [g exportPGN];
    CHECK([g loadPGNOrFEN:pgn error:NULL] && [g status]==LCStatusResignedWhiteWins, "Restore declared win");
    CHECK([g undoMove] && ![g isGameOver] && [[g currentFEN] isEqual:before], "Undo result alone");
    CHECK([g undoMove] && [g redoMove] && [g redoMove] && [g isGameOver], "Redo move then result");
    [g resetToStart];
    [g agreeDraw];
    CHECK([g canUndo] && [g undoMove] && [g canRedo] && [g redoMove], "Undo and redo draw without plies");
    CHECK([g undoMove] && [g makeSANMove:@"d4"] && ![g canRedo], "New move retires old result");
    CHECK([g loadPGNOrFEN:@"1.e4 e5 (1... c5 (1... d5)) 2.Nf3 0-1" error:NULL] &&
          [g status]==LCStatusResignedBlackWins && [g plyCount]==3, "Main line and movetext-only result");
    CHECK([g loadFEN:@"4k3/8/8/8/8/8/8/R3K3 b - - 0 21" error:NULL] && [g makeUCIMove:@"e8f7"] &&
          [[g exportPGN] rangeOfString:@"21... Kf7"].location!=NSNotFound, "Black to move from arbitrary move number");
}

// Games and positions as other programs and sites write them.
static void testOtherPrograms(void) {
    LCChessGame *g = [[[LCChessGame alloc] init] autorelease];
    CHECK([g loadPGNOrFEN:@"1. e4 {Good; better was d4} e5 2. Nf3 {a { b} Nc6 *" error:NULL] && [g plyCount]==4,
          "A comment may hold a semicolon or a brace");
    CHECK([g loadPGNOrFEN:@"1. e4 (1. d4 {odd :) face} d5) e5 ; the rest (is\n2. Nf3 *" error:NULL] && [g plyCount]==3,
          "Brackets in comments do not count");
    CHECK([g loadPGNOrFEN:@"[White \"First\"]\n[Black \"Second\"]\n\n1. e4 e5\n\n[White \"Third\"]\n[FEN \"4k3/8/8/8/8/8/8/4K3 w - - 0 1\"]\n\n1. Kd2 *"
              error:NULL] && [g plyCount]==2 && [[g whitePlayerName] isEqual:@"First"], "Only the first game of a file is read");
    NSMutableString *shuffle = [NSMutableString stringWithString:@"1. Nf3 Nf6"];
    for (int i=0; i<30; i++) [shuffle appendString:@" Ng1 Ng8 Nf3 Nf6"];
    [shuffle appendString:@" e4 e5 *"];
    CHECK([g loadPGNOrFEN:shuffle error:NULL] && [g plyCount]==124 && ![g isGameOver], "Go on after repetitions and fifty moves");
    CHECK([g loadPGNOrFEN:@"[FEN \"4k3/P7/8/8/8/8/8/4K3 w - - 0 1\"]\n\n1. a8Q+ !? *" error:NULL] &&
          LCPieceTypeOf([g pieceAtSquare:56])==LCPieceQueen, "Promotion without a sign and a remark on its own");
    CHECK([g loadPGNOrFEN:@"1. e4 a6 2. e5 d5 3. exd6 e.p. *" error:NULL] && [g plyCount]==5, "En passant that is spelled out");
    CHECK([g loadPGNOrFEN:@"\uFEFF1. e4 *" error:NULL] && [g plyCount]==1, "A mark at the start of a file");
    NSString *error = nil;
    CHECK(![g loadPGNOrFEN:@"1. e4 e5 2. Ke3 *" error:&error] && [error isEqual:@"“Ke3” in move 2 can’t be played"], "Name the move that fails");

    CHECK(![g loadFEN:@"4k3/8/8/8/8/8/8/K3R3 w - - 0 1" error:NULL], "The side that moved may not be in check");
    CHECK(![g loadFEN:@"P3k3/8/8/8/8/8/8/4K3 w - - 0 1" error:NULL], "No pawn on the last row");
    CHECK(![g loadFEN:@"4k3/8/8/8/QQQQQQQQ/8/QQQQQQQQ/4K3 b - - 0 1" error:NULL], "No more pieces than a set has");
    CHECK(![g loadFEN:@"4k3/8/8/8/8/8/\u0150\u0150\u0150\u0150\u0150\u0150\u0150\u0150/4K3 w - - 0 1" error:NULL], "No letters of other scripts");
    CHECK([g loadFEN:@"4k3/8/8/8/8/8/8/4K2R w KQkq - 0 1" error:NULL] && [[g currentFEN] isEqual:@"4k3/8/8/8/8/8/8/4K2R w K - 0 1"],
          "Castling needs a king and a rook at home");
}

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    testInitialAndPerft();
    testCastlingRules();
    testEnPassantAndDiscoveredCheck();
    testPromotion();
    testCheckmateStalemateDraws();
    testUndoRedoAndPGNRoundTrip();
    testRecovery();
    testOtherPrograms();
    testFallbackAndStockfishUCI();
    testCancellation();

    printf("LumenChess unit tests: %d passed, %d failed\n", gPasses, gFailures);
    [pool drain];
    return gFailures == 0 ? 0 : 1;
}
