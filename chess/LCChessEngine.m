// SPDX-License-Identifier: GPL-2.0-or-later
#import "LCChessEngine.h"
#include <string.h>
#include <stdlib.h>
#include <ctype.h>

static NSString *const kStartFEN = @"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";

static const int kPieceValues[7] = { 0, 100, 320, 330, 500, 900, 20000 };

// Piece-square tables from White's perspective (index 0 = a1 .. 63 = h8)
static const int kPawnPST[64] = {
      0,  0,  0,  0,  0,  0,  0,  0,
      5, 10, 10,-20,-20, 10, 10,  5,
      5, -5,-10,  0,  0,-10, -5,  5,
      0,  0,  0, 20, 20,  0,  0,  0,
      5,  5, 10, 25, 25, 10,  5,  5,
     10, 10, 20, 30, 30, 20, 10, 10,
     50, 50, 50, 50, 50, 50, 50, 50,
      0,  0,  0,  0,  0,  0,  0,  0
};

static const int kKnightPST[64] = {
    -50,-40,-30,-30,-30,-30,-40,-50,
    -40,-20,  0,  5,  5,  0,-20,-40,
    -30,  5, 10, 15, 15, 10,  5,-30,
    -30,  0, 15, 20, 20, 15,  0,-30,
    -30,  5, 15, 20, 20, 15,  5,-30,
    -30,  0, 10, 15, 15, 10,  0,-30,
    -40,-20,  0,  0,  0,  0,-20,-40,
    -50,-40,-30,-30,-30,-30,-40,-50
};

static const int kBishopPST[64] = {
    -20,-10,-10,-10,-10,-10,-10,-20,
    -10,  5,  0,  0,  0,  0,  5,-10,
    -10, 10, 10, 10, 10, 10, 10,-10,
    -10,  0, 10, 10, 10, 10,  0,-10,
    -10,  5,  5, 10, 10,  5,  5,-10,
    -10,  0,  5, 10, 10,  5,  0,-10,
    -10,  0,  0,  0,  0,  0,  0,-10,
    -20,-10,-10,-10,-10,-10,-10,-20
};

static const int kRookPST[64] = {
      0,  0,  0,  5,  5,  0,  0,  0,
     -5,  0,  0,  0,  0,  0,  0, -5,
     -5,  0,  0,  0,  0,  0,  0, -5,
     -5,  0,  0,  0,  0,  0,  0, -5,
     -5,  0,  0,  0,  0,  0,  0, -5,
     -5,  0,  0,  0,  0,  0,  0, -5,
      5, 10, 10, 10, 10, 10, 10,  5,
      0,  0,  0,  0,  0,  0,  0,  0
};

static const int kQueenPST[64] = {
    -20,-10,-10, -5, -5,-10,-10,-20,
    -10,  0,  5,  0,  0,  0,  0,-10,
    -10,  5,  5,  5,  5,  5,  0,-10,
      0,  0,  5,  5,  5,  5,  0, -5,
     -5,  0,  5,  5,  5,  5,  0, -5,
    -10,  0,  5,  5,  5,  5,  0,-10,
    -10,  0,  0,  0,  0,  0,  0,-10,
    -20,-10,-10, -5, -5,-10,-10,-20
};

static const int kKingPST[64] = {
     20, 30, 10,  0,  0, 10, 30, 20,
     20, 20,  0,  0,  0,  0, 20, 20,
    -10,-20,-20,-20,-20,-20,-20,-10,
    -20,-30,-30,-40,-40,-30,-30,-20,
    -30,-40,-40,-50,-50,-40,-40,-30,
    -30,-40,-40,-50,-50,-40,-40,-30,
    -30,-40,-40,-50,-50,-40,-40,-30,
    -30,-40,-40,-50,-50,-40,-40,-30
};

static int findKingSquare(const LCPosition *pos, LCColor color) {
    int8_t target = LCPieceMake(LCPieceKing, color);
    for (int i = 0; i < 64; i++) {
        if (pos->board[i] == target) return i;
    }
    return -1;
}

static void applyMoveToPosition(const LCPosition *src, LCMove m, LCPosition *dst, int8_t *outCaptured) {
    *dst = *src;
    int8_t moved = dst->board[m.from];
    int8_t captured = dst->board[m.to];
    LCPieceType pt = LCPieceTypeOf(moved);
    LCColor side = LCPieceColorOf(moved);

    dst->board[m.from] = 0;

    if (m.flags & LCMoveFlagEnPassant) {
        int capSq = LCSquareMake(LCSquareFile(m.to), LCSquareRank(m.from));
        captured = dst->board[capSq];
        dst->board[capSq] = 0;
    }

    if (m.promotion != LCPieceNone) {
        dst->board[m.to] = LCPieceMake((LCPieceType)m.promotion, side);
    } else {
        dst->board[m.to] = moved;
    }

    if (m.flags & LCMoveFlagCastleK) {
        if (side == LCColorWhite) {
            dst->board[7] = 0;
            dst->board[5] = LCPieceMake(LCPieceRook, LCColorWhite);
        } else {
            dst->board[63] = 0;
            dst->board[61] = LCPieceMake(LCPieceRook, LCColorBlack);
        }
    } else if (m.flags & LCMoveFlagCastleQ) {
        if (side == LCColorWhite) {
            dst->board[0] = 0;
            dst->board[3] = LCPieceMake(LCPieceRook, LCColorWhite);
        } else {
            dst->board[56] = 0;
            dst->board[59] = LCPieceMake(LCPieceRook, LCColorBlack);
        }
    }

    // Update castling rights
    if (pt == LCPieceKing) {
        if (side == LCColorWhite) dst->castling &= ~(LCCastleWK | LCCastleWQ);
        else dst->castling &= ~(LCCastleBK | LCCastleBQ);
    }
    if (m.from == 0 || m.to == 0) dst->castling &= ~LCCastleWQ;
    if (m.from == 7 || m.to == 7) dst->castling &= ~LCCastleWK;
    if (m.from == 56 || m.to == 56) dst->castling &= ~LCCastleBQ;
    if (m.from == 63 || m.to == 63) dst->castling &= ~LCCastleBK;

    // Update en passant target square
    if (m.flags & LCMoveFlagDoublePush) {
        dst->epSquare = (int8_t)((m.from + m.to) / 2);
    } else {
        dst->epSquare = -1;
    }

    // Update clocks
    if (pt == LCPiecePawn || captured != 0) {
        dst->halfmoveClock = 0;
    } else {
        dst->halfmoveClock = src->halfmoveClock + 1;
    }

    if (side == LCColorBlack) {
        dst->fullmoveNumber = src->fullmoveNumber + 1;
    }
    dst->sideToMove = LCOppositeColor(side);

    if (outCaptured) *outCaptured = captured;
}

static BOOL isSquareAttacked(const LCPosition *pos, int sq, LCColor attacker) {
    int f = LCSquareFile(sq);
    int r = LCSquareRank(sq);

    // Pawn attacks
    int pawnDir = (attacker == LCColorWhite) ? -1 : 1; // source rank relative to sq
    int pr = r + pawnDir;
    int8_t attackerPawn = LCPieceMake(LCPiecePawn, attacker);
    if (pr >= 0 && pr < 8) {
        if (f > 0 && pos->board[LCSquareMake(f - 1, pr)] == attackerPawn) return YES;
        if (f < 7 && pos->board[LCSquareMake(f + 1, pr)] == attackerPawn) return YES;
    }

    // Knight attacks
    static const int kNdx[8] = { -2, -1, 1, 2, 2, 1, -1, -2 };
    static const int kNdy[8] = {  1,  2, 2, 1,-1,-2, -2, -1 };
    int8_t attackerKnight = LCPieceMake(LCPieceKnight, attacker);
    for (int i = 0; i < 8; i++) {
        int nf = f + kNdx[i], nr = r + kNdy[i];
        if (nf >= 0 && nf < 8 && nr >= 0 && nr < 8) {
            if (pos->board[LCSquareMake(nf, nr)] == attackerKnight) return YES;
        }
    }

    // King attacks
    int8_t attackerKing = LCPieceMake(LCPieceKing, attacker);
    for (int df = -1; df <= 1; df++) {
        for (int dr = -1; dr <= 1; dr++) {
            if (df == 0 && dr == 0) continue;
            int kf = f + df, kr = r + dr;
            if (kf >= 0 && kf < 8 && kr >= 0 && kr < 8) {
                if (pos->board[LCSquareMake(kf, kr)] == attackerKing) return YES;
            }
        }
    }

    // Diagonal sliders (Bishop / Queen)
    static const int kDiagF[4] = { -1, 1, -1, 1 };
    static const int kDiagR[4] = { -1,-1,  1, 1 };
    int8_t attackerBishop = LCPieceMake(LCPieceBishop, attacker);
    int8_t attackerQueen  = LCPieceMake(LCPieceQueen, attacker);
    for (int d = 0; d < 4; d++) {
        int cf = f + kDiagF[d], cr = r + kDiagR[d];
        while (cf >= 0 && cf < 8 && cr >= 0 && cr < 8) {
            int8_t p = pos->board[LCSquareMake(cf, cr)];
            if (p != 0) {
                if (p == attackerBishop || p == attackerQueen) return YES;
                break;
            }
            cf += kDiagF[d];
            cr += kDiagR[d];
        }
    }

    // Orthogonal sliders (Rook / Queen)
    static const int kOrthF[4] = { -1, 1,  0, 0 };
    static const int kOrthR[4] = {  0, 0, -1, 1 };
    int8_t attackerRook = LCPieceMake(LCPieceRook, attacker);
    for (int d = 0; d < 4; d++) {
        int cf = f + kOrthF[d], cr = r + kOrthR[d];
        while (cf >= 0 && cf < 8 && cr >= 0 && cr < 8) {
            int8_t p = pos->board[LCSquareMake(cf, cr)];
            if (p != 0) {
                if (p == attackerRook || p == attackerQueen) return YES;
                break;
            }
            cf += kOrthF[d];
            cr += kOrthR[d];
        }
    }

    return NO;
}

static BOOL isKingInCheckPos(const LCPosition *pos, LCColor color) {
    int ksq = findKingSquare(pos, color);
    if (ksq < 0) return NO;
    return isSquareAttacked(pos, ksq, LCOppositeColor(color));
}

static void addLegalIfSafe(const LCPosition *pos, LCMove m, LCMove *moves, int *count, int maxMoves) {
    if (*count >= maxMoves) return;
    if (LCPieceTypeOf(pos->board[m.to]) == LCPieceKing) return;
    LCPosition next;
    applyMoveToPosition(pos, m, &next, NULL);
    if (!isKingInCheckPos(&next, pos->sideToMove)) {
        moves[(*count)++] = m;
    }
}

static int generateLegalMoves(const LCPosition *pos, LCMove *moves, int maxMoves) {
    int count = 0;
    LCColor us = pos->sideToMove;
    LCColor them = LCOppositeColor(us);

    for (int sq = 0; sq < 64; sq++) {
        int8_t p = pos->board[sq];
        if (p == 0 || LCPieceColorOf(p) != us) continue;
        LCPieceType pt = LCPieceTypeOf(p);
        int f = LCSquareFile(sq);
        int r = LCSquareRank(sq);

        if (pt == LCPiecePawn) {
            int dir = (us == LCColorWhite) ? 1 : -1;
            int startRank = (us == LCColorWhite) ? 1 : 6;
            int promoRank = (us == LCColorWhite) ? 7 : 0;

            // Single push
            int r1 = r + dir;
            if (r1 >= 0 && r1 < 8) {
                int to1 = LCSquareMake(f, r1);
                if (pos->board[to1] == 0) {
                    if (r1 == promoRank) {
                        static const LCPieceType promos[4] = { LCPieceQueen, LCPieceRook, LCPieceBishop, LCPieceKnight };
                        for (int k = 0; k < 4; k++) {
                            LCMove m = { (int8_t)sq, (int8_t)to1, (int8_t)promos[k], 0 };
                            addLegalIfSafe(pos, m, moves, &count, maxMoves);
                        }
                    } else {
                        LCMove m = { (int8_t)sq, (int8_t)to1, 0, 0 };
                        addLegalIfSafe(pos, m, moves, &count, maxMoves);

                        // Double push
                        if (r == startRank) {
                            int to2 = LCSquareMake(f, r + 2 * dir);
                            if (pos->board[to2] == 0) {
                                LCMove m2 = { (int8_t)sq, (int8_t)to2, 0, LCMoveFlagDoublePush };
                                addLegalIfSafe(pos, m2, moves, &count, maxMoves);
                            }
                        }
                    }
                }

                // Captures & en passant
                for (int df = -1; df <= 1; df += 2) {
                    int cf = f + df;
                    if (cf < 0 || cf >= 8) continue;
                    int toC = LCSquareMake(cf, r1);
                    int8_t target = pos->board[toC];
                    if (target != 0 && LCPieceColorOf(target) == them) {
                        if (r1 == promoRank) {
                            static const LCPieceType promos[4] = { LCPieceQueen, LCPieceRook, LCPieceBishop, LCPieceKnight };
                            for (int k = 0; k < 4; k++) {
                                LCMove m = { (int8_t)sq, (int8_t)toC, (int8_t)promos[k], LCMoveFlagCapture };
                                addLegalIfSafe(pos, m, moves, &count, maxMoves);
                            }
                        } else {
                            LCMove m = { (int8_t)sq, (int8_t)toC, 0, LCMoveFlagCapture };
                            addLegalIfSafe(pos, m, moves, &count, maxMoves);
                        }
                    } else if (toC == pos->epSquare) {
                        LCMove m = { (int8_t)sq, (int8_t)toC, 0, (uint8_t)(LCMoveFlagCapture | LCMoveFlagEnPassant) };
                        addLegalIfSafe(pos, m, moves, &count, maxMoves);
                    }
                }
            }
        } else if (pt == LCPieceKnight) {
            static const int kNdx[8] = { -2, -1, 1, 2, 2, 1, -1, -2 };
            static const int kNdy[8] = {  1,  2, 2, 1,-1,-2, -2, -1 };
            for (int i = 0; i < 8; i++) {
                int nf = f + kNdx[i], nr = r + kNdy[i];
                if (nf < 0 || nf >= 8 || nr < 0 || nr >= 8) continue;
                int to = LCSquareMake(nf, nr);
                int8_t t = pos->board[to];
                if (t == 0 || LCPieceColorOf(t) == them) {
                    LCMove m = { (int8_t)sq, (int8_t)to, 0, (uint8_t)(t != 0 ? LCMoveFlagCapture : 0) };
                    addLegalIfSafe(pos, m, moves, &count, maxMoves);
                }
            }
        } else if (pt == LCPieceBishop || pt == LCPieceRook || pt == LCPieceQueen) {
            static const int kDirsF[8] = { -1, 1, -1, 1, -1, 1,  0, 0 };
            static const int kDirsR[8] = { -1,-1,  1, 1,  0, 0, -1, 1 };
            int startD = (pt == LCPieceRook) ? 4 : 0;
            int endD   = (pt == LCPieceBishop) ? 4 : 8;
            for (int d = startD; d < endD; d++) {
                int cf = f + kDirsF[d], cr = r + kDirsR[d];
                while (cf >= 0 && cf < 8 && cr >= 0 && cr < 8) {
                    int to = LCSquareMake(cf, cr);
                    int8_t t = pos->board[to];
                    if (t == 0) {
                        LCMove m = { (int8_t)sq, (int8_t)to, 0, 0 };
                        addLegalIfSafe(pos, m, moves, &count, maxMoves);
                    } else {
                        if (LCPieceColorOf(t) == them) {
                            LCMove m = { (int8_t)sq, (int8_t)to, 0, LCMoveFlagCapture };
                            addLegalIfSafe(pos, m, moves, &count, maxMoves);
                        }
                        break;
                    }
                    cf += kDirsF[d];
                    cr += kDirsR[d];
                }
            }
        } else if (pt == LCPieceKing) {
            for (int df = -1; df <= 1; df++) {
                for (int dr = -1; dr <= 1; dr++) {
                    if (df == 0 && dr == 0) continue;
                    int kf = f + df, kr = r + dr;
                    if (kf < 0 || kf >= 8 || kr < 0 || kr >= 8) continue;
                    int to = LCSquareMake(kf, kr);
                    int8_t t = pos->board[to];
                    if (t == 0 || LCPieceColorOf(t) == them) {
                        LCMove m = { (int8_t)sq, (int8_t)to, 0, (uint8_t)(t != 0 ? LCMoveFlagCapture : 0) };
                        addLegalIfSafe(pos, m, moves, &count, maxMoves);
                    }
                }
            }

            // Castling
            if (us == LCColorWhite && sq == 4 && !isSquareAttacked(pos, 4, them)) {
                if ((pos->castling & LCCastleWK) &&
                    pos->board[7] == LCPieceMake(LCPieceRook, LCColorWhite) &&
                    pos->board[5] == 0 && pos->board[6] == 0 &&
                    !isSquareAttacked(pos, 5, them) && !isSquareAttacked(pos, 6, them)) {
                    LCMove m = { 4, 6, 0, LCMoveFlagCastleK };
                    if (count < maxMoves) moves[count++] = m;
                }
                if ((pos->castling & LCCastleWQ) &&
                    pos->board[0] == LCPieceMake(LCPieceRook, LCColorWhite) &&
                    pos->board[1] == 0 && pos->board[2] == 0 && pos->board[3] == 0 &&
                    !isSquareAttacked(pos, 3, them) && !isSquareAttacked(pos, 2, them)) {
                    LCMove m = { 4, 2, 0, LCMoveFlagCastleQ };
                    if (count < maxMoves) moves[count++] = m;
                }
            } else if (us == LCColorBlack && sq == 60 && !isSquareAttacked(pos, 60, them)) {
                if ((pos->castling & LCCastleBK) &&
                    pos->board[63] == LCPieceMake(LCPieceRook, LCColorBlack) &&
                    pos->board[61] == 0 && pos->board[62] == 0 &&
                    !isSquareAttacked(pos, 61, them) && !isSquareAttacked(pos, 62, them)) {
                    LCMove m = { 60, 62, 0, LCMoveFlagCastleK };
                    if (count < maxMoves) moves[count++] = m;
                }
                if ((pos->castling & LCCastleBQ) &&
                    pos->board[56] == LCPieceMake(LCPieceRook, LCColorBlack) &&
                    pos->board[57] == 0 && pos->board[58] == 0 && pos->board[59] == 0 &&
                    !isSquareAttacked(pos, 59, them) && !isSquareAttacked(pos, 58, them)) {
                    LCMove m = { 60, 58, 0, LCMoveFlagCastleQ };
                    if (count < maxMoves) moves[count++] = m;
                }
            }
        }
    }

    return count;
}

static char pieceLetterUpper(LCPieceType pt) {
    switch (pt) {
        case LCPiecePawn:   return 'P';
        case LCPieceKnight: return 'N';
        case LCPieceBishop: return 'B';
        case LCPieceRook:   return 'R';
        case LCPieceQueen:  return 'Q';
        case LCPieceKing:   return 'K';
        default:            return ' ';
    }
}

static NSString *repetitionKeyForPosition(const LCPosition *pos) {
    // Board + side + castling + effective ep square (only if a legal EP capture exists)
    char buf[96];
    int idx = 0;
    for (int i = 0; i < 64; i++) {
        int8_t p = pos->board[i];
        if (p == 0) buf[idx++] = '.';
        else {
            char c = pieceLetterUpper(LCPieceTypeOf(p));
            buf[idx++] = (p > 0) ? c : (char)tolower((unsigned char)c);
        }
    }
    buf[idx++] = ' ';
    buf[idx++] = (pos->sideToMove == LCColorWhite) ? 'w' : 'b';
    buf[idx++] = ' ';
    buf[idx++] = (char)('A' + pos->castling);
    buf[idx++] = ' ';

    int effectiveEP = -1;
    if (pos->epSquare >= 0) {
        LCMove legal[256];
        int n = generateLegalMoves(pos, legal, 256);
        for (int i = 0; i < n; i++) {
            if (legal[i].flags & LCMoveFlagEnPassant) {
                effectiveEP = pos->epSquare;
                break;
            }
        }
    }
    if (effectiveEP >= 0) {
        buf[idx++] = (char)('a' + LCSquareFile(effectiveEP));
        buf[idx++] = (char)('1' + LCSquareRank(effectiveEP));
    } else {
        buf[idx++] = '-';
    }
    buf[idx] = '\0';
    return [NSString stringWithUTF8String:buf];
}

static NSString *formatSAN(const LCPosition *before, LCMove m, const LCPosition *after) {
    NSMutableString *s = [NSMutableString string];
    int8_t moved = before->board[m.from];
    LCPieceType pt = LCPieceTypeOf(moved);

    if (m.flags & LCMoveFlagCastleK) {
        [s appendString:@"O-O"];
    } else if (m.flags & LCMoveFlagCastleQ) {
        [s appendString:@"O-O-O"];
    } else {
        if (pt == LCPiecePawn) {
            if (m.flags & LCMoveFlagCapture) {
                [s appendFormat:@"%cx", (char)('a' + LCSquareFile(m.from))];
            }
            [s appendString:[LCChessGame squareName:m.to]];
            if (m.promotion != LCPieceNone) {
                [s appendFormat:@"=%c", pieceLetterUpper((LCPieceType)m.promotion)];
            }
        } else {
            [s appendFormat:@"%c", pieceLetterUpper(pt)];
            // Disambiguation against other legal moves of the same piece type to the same square
            LCMove legal[256];
            int n = generateLegalMoves(before, legal, 256);
            BOOL ambiguous = NO, sameFile = NO, sameRank = NO;
            int fromF = LCSquareFile(m.from), fromR = LCSquareRank(m.from);
            for (int i = 0; i < n; i++) {
                if (legal[i].from == m.from) continue;
                if (legal[i].to != m.to) continue;
                if (before->board[legal[i].from] != moved) continue;
                ambiguous = YES;
                if (LCSquareFile(legal[i].from) == fromF) sameFile = YES;
                if (LCSquareRank(legal[i].from) == fromR) sameRank = YES;
            }
            if (ambiguous) {
                if (!sameFile) {
                    [s appendFormat:@"%c", (char)('a' + fromF)];
                } else if (!sameRank) {
                    [s appendFormat:@"%c", (char)('1' + fromR)];
                } else {
                    [s appendFormat:@"%c%c", (char)('a' + fromF), (char)('1' + fromR)];
                }
            }
            if (m.flags & LCMoveFlagCapture) [s appendString:@"x"];
            [s appendString:[LCChessGame squareName:m.to]];
        }
    }

    // Check / Checkmate suffix
    if (isKingInCheckPos(after, after->sideToMove)) {
        LCMove replies[256];
        int rn = generateLegalMoves(after, replies, 256);
        [s appendString:(rn == 0 ? @"#" : @"+")];
    }
    return s;
}

static BOOL hasInsufficientMaterial(const LCPosition *pos) {
    int whiteMinor = 0, blackMinor = 0;
    int whiteBishops = 0, blackBishops = 0;
    int whiteBishopColor = -1, blackBishopColor = -1;

    for (int sq = 0; sq < 64; sq++) {
        int8_t p = pos->board[sq];
        if (p == 0) continue;
        LCPieceType pt = LCPieceTypeOf(p);
        if (pt == LCPieceKing) continue;
        if (pt == LCPiecePawn || pt == LCPieceRook || pt == LCPieceQueen) return NO;

        LCColor c = LCPieceColorOf(p);
        int sqColor = (LCSquareFile(sq) + LCSquareRank(sq)) & 1;
        if (c == LCColorWhite) {
            whiteMinor++;
            if (pt == LCPieceBishop) {
                whiteBishops++;
                whiteBishopColor = sqColor;
            }
        } else {
            blackMinor++;
            if (pt == LCPieceBishop) {
                blackBishops++;
                blackBishopColor = sqColor;
            }
        }
    }

    // K vs K, K+minor vs K, K vs K+minor
    if (whiteMinor == 0 && blackMinor == 0) return YES;
    if (whiteMinor == 1 && blackMinor == 0) return YES;
    if (whiteMinor == 0 && blackMinor == 1) return YES;
    // K+B vs K+B on same color squares
    if (whiteMinor == 1 && blackMinor == 1 && whiteBishops == 1 && blackBishops == 1 &&
        whiteBishopColor == blackBishopColor) {
        return YES;
    }
    return NO;
}

// ============================================================================
// Built-in Alpha-Beta Fallback Engine
// ============================================================================

static int evaluatePosition(const LCPosition *pos) {
    int score = 0; // positive = good for White
    for (int sq = 0; sq < 64; sq++) {
        int8_t p = pos->board[sq];
        if (p == 0) continue;
        LCPieceType pt = LCPieceTypeOf(p);
        LCColor c = LCPieceColorOf(p);
        int idx = (c == LCColorWhite) ? sq : LCSquareMake(LCSquareFile(sq), 7 - LCSquareRank(sq));
        int val = kPieceValues[pt];
        switch (pt) {
            case LCPiecePawn:   val += kPawnPST[idx]; break;
            case LCPieceKnight: val += kKnightPST[idx]; break;
            case LCPieceBishop: val += kBishopPST[idx]; break;
            case LCPieceRook:   val += kRookPST[idx]; break;
            case LCPieceQueen:  val += kQueenPST[idx]; break;
            case LCPieceKing:   val += kKingPST[idx]; break;
            default: break;
        }
        score += (c == LCColorWhite) ? val : -val;
    }
    return (pos->sideToMove == LCColorWhite) ? score : -score;
}

static int moveOrderScore(const LCPosition *pos, LCMove m) {
    int s = 0;
    if (m.promotion != LCPieceNone) s += 800 + kPieceValues[m.promotion];
    if (m.flags & LCMoveFlagCapture) {
        LCPieceType victim = (m.flags & LCMoveFlagEnPassant)
            ? LCPiecePawn : LCPieceTypeOf(pos->board[m.to]);
        LCPieceType attacker = LCPieceTypeOf(pos->board[m.from]);
        s += 1000 + kPieceValues[victim] * 10 - kPieceValues[attacker];
    }
    if (m.flags & (LCMoveFlagCastleK | LCMoveFlagCastleQ)) s += 60;
    return s;
}

static void sortMoves(const LCPosition *pos, LCMove *moves, int n) {
    int scores[256];
    for (int i = 0; i < n; i++) scores[i] = moveOrderScore(pos, moves[i]);
    for (int i = 1; i < n; i++) {
        LCMove km = moves[i];
        int ks = scores[i];
        int j = i - 1;
        while (j >= 0 && scores[j] < ks) {
            moves[j + 1] = moves[j];
            scores[j + 1] = scores[j];
            j--;
        }
        moves[j + 1] = km;
        scores[j + 1] = ks;
    }
}

static int negamax(const LCPosition *pos, int depth, int alpha, int beta, int ply) {
    if (depth > 0 && [[NSThread currentThread] isCancelled]) return 0;
    LCMove moves[256];
    int n = generateLegalMoves(pos, moves, 256);
    if (n == 0) {
        if (isKingInCheckPos(pos, pos->sideToMove)) {
            return -100000 + ply;
        }
        return 0; // stalemate
    }
    if (depth <= 0) {
        return evaluatePosition(pos);
    }

    sortMoves(pos, moves, n);
    int best = -200000;
    for (int i = 0; i < n; i++) {
        LCPosition next;
        applyMoveToPosition(pos, moves[i], &next, NULL);
        int val = -negamax(&next, depth - 1, -beta, -alpha, ply + 1);
        if (val > best) best = val;
        if (val > alpha) alpha = val;
        if (alpha >= beta) break;
    }
    return best;
}

// ============================================================================
// LCMoveRecord
// ============================================================================

@implementation LCMoveRecord
@synthesize identity, move, movedPiece, capturedPiece, san, uci, positionBefore, positionAfter, repetitionKeyAfter;

- (id)initWithMove:(LCMove)m
        movedPiece:(int8_t)mp
     capturedPiece:(int8_t)cp
               san:(NSString *)sanStr
               uci:(NSString *)uciStr
            before:(LCPosition)before
             after:(LCPosition)after
            repKey:(NSString *)key {
    self = [super init];
    if (!self) return nil;
    identity = [[[NSProcessInfo processInfo] globallyUniqueString] copy];
    move = m;
    movedPiece = mp;
    capturedPiece = cp;
    san = [sanStr copy];
    uci = [uciStr copy];
    positionBefore = before;
    positionAfter = after;
    repetitionKeyAfter = [key copy];
    return self;
}

- (void)dealloc {
    [identity release];
    [san release];
    [uci release];
    [repetitionKeyAfter release];
    [super dealloc];
}
@end

// ============================================================================
// LCChessGame
// ============================================================================

@implementation LCChessGame

+ (NSString *)startFEN {
    return kStartFEN;
}

+ (NSString *)squareName:(int)sq {
    if (sq < 0 || sq > 63) return @"-";
    char s[3] = { (char)('a' + LCSquareFile(sq)), (char)('1' + LCSquareRank(sq)), '\0' };
    return [NSString stringWithUTF8String:s];
}

+ (int)squareFromName:(NSString *)name {
    if ([name length] < 2) return -1;
    unichar fc = [name characterAtIndex:0];
    unichar rc = [name characterAtIndex:1];
    if (fc >= 'A' && fc <= 'H') fc = (unichar)(fc - 'A' + 'a');
    if (fc < 'a' || fc > 'h' || rc < '1' || rc > '8') return -1;
    return LCSquareMake((int)(fc - 'a'), (int)(rc - '1'));
}

+ (NSString *)uciForMove:(LCMove)move {
    NSMutableString *s = [NSMutableString stringWithFormat:@"%@%@",
        [self squareName:move.from], [self squareName:move.to]];
    if (move.promotion != LCPieceNone) {
        char c = (char)tolower((unsigned char)pieceLetterUpper((LCPieceType)move.promotion));
        [s appendFormat:@"%c", c];
    }
    return s;
}

+ (BOOL)parseFEN:(NSString *)fen intoPosition:(LCPosition *)outPos error:(NSString **)outError {
    if (!fen || !outPos) return NO;
    NSString *trimmed = [fen stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSArray *rawParts = [trimmed componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *p in rawParts) {
        if ([p length] > 0) [parts addObject:p];
    }
    if ([parts count] < 4 || [parts count] > 6) {
        if (outError) *outError = @"This is not a chess position";
        return NO;
    }

    LCPosition pos;
    memset(&pos, 0, sizeof(pos));
    pos.epSquare = -1;
    pos.halfmoveClock = 0;
    pos.fullmoveNumber = 1;

    NSArray *ranks = [[parts objectAtIndex:0] componentsSeparatedByString:@"/"];
    if ([ranks count] != 8) {
        if (outError) *outError = @"This is not a chess position";
        return NO;
    }

    int whiteKings = 0, blackKings = 0, whitePieces = 0, blackPieces = 0;
    for (int ri = 0; ri < 8; ri++) {
        NSString *rStr = [ranks objectAtIndex:ri];
        int rank = 7 - ri;
        int file = 0;
        for (NSUInteger i = 0; i < [rStr length]; i++) {
            unichar ch = [rStr characterAtIndex:i];
            if (ch >= '1' && ch <= '8') {
                file += (int)(ch - '0');
            } else {
                if (file >= 8) {
                    if (outError) *outError = @"This is not a chess position";
                    return NO;
                }
                LCColor color = isupper((unsigned char)ch) ? LCColorWhite : LCColorBlack;
                char lc = ch < 128 ? (char)tolower(ch) : 0;
                LCPieceType pt = LCPieceNone;
                switch (lc) {
                    case 'p': pt = LCPiecePawn; break;
                    case 'n': pt = LCPieceKnight; break;
                    case 'b': pt = LCPieceBishop; break;
                    case 'r': pt = LCPieceRook; break;
                    case 'q': pt = LCPieceQueen; break;
                    case 'k':
                        pt = LCPieceKing;
                        if (color == LCColorWhite) whiteKings++;
                        else blackKings++;
                        break;
                    default:
                        if (outError) *outError = @"This is not a chess position";
                        return NO;
                }
                if (pt == LCPiecePawn && (rank == 0 || rank == 7)) {
                    if (outError) *outError = @"A pawn can’t be on the first or last row";
                    return NO;
                }
                if (color == LCColorWhite) whitePieces++;
                else blackPieces++;
                pos.board[LCSquareMake(file, rank)] = LCPieceMake(pt, color);
                file++;
            }
        }
        if (file != 8) {
            if (outError) *outError = @"This is not a chess position";
            return NO;
        }
    }

    if (whiteKings != 1 || blackKings != 1) {
        if (outError) *outError = @"Each side needs one king";
        return NO;
    }

    if (whitePieces > 16 || blackPieces > 16) {
        if (outError) *outError = @"A side has more than 16 pieces";
        return NO;
    }

    NSString *sideStr = [parts objectAtIndex:1];
    if ([sideStr isEqualToString:@"w"]) pos.sideToMove = LCColorWhite;
    else if ([sideStr isEqualToString:@"b"]) pos.sideToMove = LCColorBlack;
    else {
        if (outError) *outError = @"This is not a chess position";
        return NO;
    }

    if (isKingInCheckPos(&pos, LCOppositeColor(pos.sideToMove))) {
        if (outError) *outError = @"The king of the side that just moved is in check";
        return NO;
    }

    NSString *castStr = [parts objectAtIndex:2];
    if (![castStr isEqualToString:@"-"]) {
        for (NSUInteger i = 0; i < [castStr length]; i++) {
            unichar ch = [castStr characterAtIndex:i];
            switch (ch) {
                case 'K': pos.castling |= LCCastleWK; break;
                case 'Q': pos.castling |= LCCastleWQ; break;
                case 'k': pos.castling |= LCCastleBK; break;
                case 'q': pos.castling |= LCCastleBQ; break;
                default:
                    if (outError) *outError = @"This is not a chess position";
                    return NO;
            }
        }
    }

    // A king or rook that is not at home cannot castle.
    if (pos.board[4] != LCPieceMake(LCPieceKing, LCColorWhite)) pos.castling &= ~(LCCastleWK | LCCastleWQ);
    if (pos.board[7] != LCPieceMake(LCPieceRook, LCColorWhite)) pos.castling &= ~LCCastleWK;
    if (pos.board[0] != LCPieceMake(LCPieceRook, LCColorWhite)) pos.castling &= ~LCCastleWQ;
    if (pos.board[60] != LCPieceMake(LCPieceKing, LCColorBlack)) pos.castling &= ~(LCCastleBK | LCCastleBQ);
    if (pos.board[63] != LCPieceMake(LCPieceRook, LCColorBlack)) pos.castling &= ~LCCastleBK;
    if (pos.board[56] != LCPieceMake(LCPieceRook, LCColorBlack)) pos.castling &= ~LCCastleBQ;

    NSString *epStr = [parts objectAtIndex:3];
    if (![epStr isEqualToString:@"-"]) {
        int ep = [self squareFromName:epStr];
        int direction = pos.sideToMove == LCColorWhite ? 8 : -8;
        if ([epStr length] != 2 || ep < 0 || LCSquareRank(ep) != (direction > 0 ? 5 : 2) ||
            pos.board[ep] || pos.board[ep-direction] != LCPieceMake(LCPiecePawn,LCOppositeColor(pos.sideToMove))) {
            if (outError) *outError = @"This is not a chess position";
            return NO;
        }
        pos.epSquare = (int8_t)ep;
    }

    for (NSUInteger i = 4; i < [parts count]; i++) {
        NSString *field = [parts objectAtIndex:i];
        long long value = [field longLongValue];
        if ([field rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet]].location != NSNotFound ||
            value < (i == 5) || value > 1000000000) {
            if (outError) *outError = @"This is not a chess position";
            return NO;
        }
        if (i == 4) pos.halfmoveClock = (int)value;
        else pos.fullmoveNumber = (int)value;
    }

    *outPos = pos;
    return YES;
}

+ (NSString *)fenForPosition:(LCPosition)pos {
    NSMutableString *s = [NSMutableString string];
    for (int rank = 7; rank >= 0; rank--) {
        int empty = 0;
        for (int file = 0; file < 8; file++) {
            int8_t p = pos.board[LCSquareMake(file, rank)];
            if (p == 0) {
                empty++;
            } else {
                if (empty > 0) {
                    [s appendFormat:@"%d", empty];
                    empty = 0;
                }
                char c = pieceLetterUpper(LCPieceTypeOf(p));
                if (p < 0) c = (char)tolower((unsigned char)c);
                [s appendFormat:@"%c", c];
            }
        }
        if (empty > 0) [s appendFormat:@"%d", empty];
        if (rank > 0) [s appendString:@"/"];
    }

    [s appendFormat:@" %c ", (pos.sideToMove == LCColorWhite) ? 'w' : 'b'];

    if (pos.castling == 0) {
        [s appendString:@"-"];
    } else {
        if (pos.castling & LCCastleWK) [s appendString:@"K"];
        if (pos.castling & LCCastleWQ) [s appendString:@"Q"];
        if (pos.castling & LCCastleBK) [s appendString:@"k"];
        if (pos.castling & LCCastleBQ) [s appendString:@"q"];
    }

    [s appendFormat:@" %@ %d %d",
        pos.epSquare >= 0 ? [self squareName:pos.epSquare] : @"-",
        pos.halfmoveClock, pos.fullmoveNumber];
    return s;
}

+ (BOOL)isSquare:(int)sq attackedBy:(LCColor)attacker inPosition:(const LCPosition *)pos {
    return isSquareAttacked(pos, sq, attacker);
}

+ (BOOL)isKingInCheck:(LCColor)color inPosition:(const LCPosition *)pos {
    return isKingInCheckPos(pos, color);
}

+ (int)generateLegalMovesForPosition:(const LCPosition *)pos outMoves:(LCMove *)moves maxMoves:(int)maxMoves {
    return generateLegalMoves(pos, moves, maxMoves);
}

+ (uint64_t)perftForPosition:(const LCPosition *)pos depth:(int)depth {
    if (depth <= 0) return 1;
    LCMove moves[256];
    int n = generateLegalMoves(pos, moves, 256);
    if (depth == 1) return (uint64_t)n;
    uint64_t total = 0;
    for (int i = 0; i < n; i++) {
        LCPosition next;
        applyMoveToPosition(pos, moves[i], &next, NULL);
        total += [self perftForPosition:&next depth:depth - 1];
    }
    return total;
}

- (id)init {
    self = [super init];
    if (!self) return nil;
    history = [[NSMutableArray alloc] init];
    redoStack = [[NSMutableArray alloc] init];
    positionKeys = [[NSMutableArray alloc] init];
    whitePlayerName = [@"White" copy];
    blackPlayerName = [@"Black" copy];
    eventName = [@"Lumen Chess Game" copy];
    siteName = [@"LumenStep Desktop" copy];
    [self resetToStart];
    return self;
}

- (void)dealloc {
    [history release];
    [redoStack release];
    [positionKeys release];
    [whitePlayerName release];
    [blackPlayerName release];
    [eventName release];
    [siteName release];
    [super dealloc];
}

- (void)resetToStart {
    [self loadFEN:kStartFEN error:NULL];
}

- (BOOL)loadFEN:(NSString *)fen error:(NSString **)outError {
    LCPosition parsed;
    if (![LCChessGame parseFEN:fen intoPosition:&parsed error:outError]) {
        return NO;
    }
    initialPosition = parsed;
    currentPosition = parsed;
    [history removeAllObjects];
    [redoStack removeAllObjects];
    [positionKeys removeAllObjects];
    [positionKeys addObject:repetitionKeyForPosition(&currentPosition)];
    redoResult = LCStatusInProgress;
    resigned = NO;
    drawAgreed = NO;
    return YES;
}

- (NSString *)currentFEN {
    return [LCChessGame fenForPosition:currentPosition];
}

- (NSString *)initialFEN {
    return [LCChessGame fenForPosition:initialPosition];
}

- (LCPosition)position {
    return currentPosition;
}

- (LCPosition)positionAtPly:(NSUInteger)ply {
    if (ply == 0) return initialPosition;
    if (ply > [history count]) return currentPosition;
    LCMoveRecord *rec = [history objectAtIndex:ply - 1];
    return [rec positionAfter];
}

- (int8_t)pieceAtSquare:(int)sq {
    if (sq < 0 || sq > 63) return 0;
    return currentPosition.board[sq];
}

- (LCColor)sideToMove {
    return currentPosition.sideToMove;
}

- (NSUInteger)plyCount {
    return [history count];
}

- (NSArray *)moveHistory {
    return history;
}

- (BOOL)canUndo {
    return [self hasDeclaredResult] || [history count] > 0;
}

- (BOOL)canRedo {
    return redoResult || [redoStack count] > 0;
}

- (BOOL)isInCheck {
    return isKingInCheckPos(&currentPosition, currentPosition.sideToMove);
}

- (int)kingSquareForColor:(LCColor)color {
    return findKingSquare(&currentPosition, color);
}

- (BOOL)isThreefoldRepetition {
    if ([positionKeys count] < 5) return NO;
    NSString *currentKey = [positionKeys lastObject];
    NSUInteger hits = 0;
    for (NSString *k in positionKeys) {
        if ([k isEqualToString:currentKey]) hits++;
    }
    return hits >= 3;
}

- (LCGameStatus)status {
    if (resigned) {
        return (resignedBy == LCColorWhite) ? LCStatusResignedBlackWins : LCStatusResignedWhiteWins;
    }
    if (drawAgreed) {
        return LCStatusDrawAgreement;
    }
    LCMove moves[256];
    int n = generateLegalMoves(&currentPosition, moves, 256);
    BOOL inCheck = isKingInCheckPos(&currentPosition, currentPosition.sideToMove);
    if (n == 0) {
        if (inCheck) {
            return (currentPosition.sideToMove == LCColorWhite)
                ? LCStatusCheckmateBlackWins : LCStatusCheckmateWhiteWins;
        }
        return LCStatusStalemate;
    }
    if (currentPosition.halfmoveClock >= 100) return LCStatusDrawFiftyMove;
    if ([self isThreefoldRepetition]) return LCStatusDrawRepetition;
    if (hasInsufficientMaterial(&currentPosition)) return LCStatusDrawInsufficientMaterial;
    if (inCheck) return LCStatusCheck;
    return LCStatusInProgress;
}

- (BOOL)isGameOver {
    LCGameStatus st = [self status];
    return st != LCStatusInProgress && st != LCStatusCheck;
}

- (NSString *)statusText {
    switch ([self status]) {
        case LCStatusInProgress:
            return currentPosition.sideToMove == LCColorWhite ? @"White to move" : @"Black to move";
        case LCStatusCheck:
            return currentPosition.sideToMove == LCColorWhite ? @"Check — White to move" : @"Check — Black to move";
        case LCStatusCheckmateWhiteWins:
            return @"Checkmate — White wins";
        case LCStatusCheckmateBlackWins:
            return @"Checkmate — Black wins";
        case LCStatusStalemate:
            return @"Draw by stalemate";
        case LCStatusDrawFiftyMove:
            return @"Draw by 50-move rule";
        case LCStatusDrawRepetition:
            return @"Draw by threefold repetition";
        case LCStatusDrawInsufficientMaterial:
            return @"Draw — insufficient material";
        case LCStatusDrawAgreement:
            return @"Draw by agreement";
        case LCStatusResignedWhiteWins:
            return @"Black resigned — White wins";
        case LCStatusResignedBlackWins:
            return @"White resigned — Black wins";
    }
    return @"";
}

- (NSString *)pgnResultString {
    switch ([self status]) {
        case LCStatusCheckmateWhiteWins:
        case LCStatusResignedWhiteWins:
            return @"1-0";
        case LCStatusCheckmateBlackWins:
        case LCStatusResignedBlackWins:
            return @"0-1";
        case LCStatusStalemate:
        case LCStatusDrawFiftyMove:
        case LCStatusDrawRepetition:
        case LCStatusDrawInsufficientMaterial:
        case LCStatusDrawAgreement:
            return @"1/2-1/2";
        default:
            return @"*";
    }
}

- (NSArray *)legalMovesFromSquare:(int)sq {
    if ([self isGameOver] || sq < 0 || sq > 63) return [NSArray array];
    LCMove moves[256];
    int n = generateLegalMoves(&currentPosition, moves, 256);
    NSMutableArray *result = [NSMutableArray array];
    for (int i = 0; i < n; i++) {
        if (moves[i].from == sq) {
            [result addObject:[NSValue valueWithBytes:&moves[i] objCType:@encode(LCMove)]];
        }
    }
    return result;
}

- (BOOL)isPromotionMoveFrom:(int)fromSq to:(int)toSq {
    if ([self isGameOver]) return NO;
    LCMove moves[256];
    int n = generateLegalMoves(&currentPosition, moves, 256);
    for (int i = 0; i < n; i++) {
        if (moves[i].from == fromSq && moves[i].to == toSq && moves[i].promotion != LCPieceNone) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)commitMove:(LCMove)chosen clearRedo:(BOOL)clearRedo {
    LCPosition before = currentPosition;
    LCPosition after;
    int8_t captured = 0;
    int8_t moved = before.board[chosen.from];
    applyMoveToPosition(&before, chosen, &after, &captured);

    NSString *sanStr = formatSAN(&before, chosen, &after);
    NSString *uciStr = [LCChessGame uciForMove:chosen];
    NSString *repKey = repetitionKeyForPosition(&after);

    LCMoveRecord *rec = [[[LCMoveRecord alloc] initWithMove:chosen
                                                 movedPiece:moved
                                              capturedPiece:captured
                                                        san:sanStr
                                                        uci:uciStr
                                                     before:before
                                                      after:after
                                                     repKey:repKey] autorelease];
    [history addObject:rec];
    [positionKeys addObject:repKey];
    currentPosition = after;
    if (clearRedo) { [redoStack removeAllObjects]; redoResult = LCStatusInProgress; }
    return YES;
}

- (BOOL)makeMoveFrom:(int)fromSq to:(int)toSq promotion:(LCPieceType)promo {
    if ([self isGameOver]) return NO;
    LCMove moves[256];
    int n = generateLegalMoves(&currentPosition, moves, 256);
    for (int i = 0; i < n; i++) {
        if (moves[i].from == fromSq && moves[i].to == toSq) {
            if (moves[i].promotion != LCPieceNone) {
                LCPieceType want = (promo == LCPieceNone) ? LCPieceQueen : promo;
                if ((LCPieceType)moves[i].promotion != want) continue;
            }
            return [self commitMove:moves[i] clearRedo:YES];
        }
    }
    return NO;
}

- (BOOL)makeUCIMove:(NSString *)uci {
    if ([uci length] < 4) return NO;
    int from = [LCChessGame squareFromName:[uci substringWithRange:NSMakeRange(0, 2)]];
    int to   = [LCChessGame squareFromName:[uci substringWithRange:NSMakeRange(2, 2)]];
    if (from < 0 || to < 0) return NO;
    LCPieceType promo = LCPieceNone;
    if ([uci length] >= 5) {
        unichar ch = tolower((unsigned char)[uci characterAtIndex:4]);
        switch (ch) {
            case 'q': promo = LCPieceQueen; break;
            case 'r': promo = LCPieceRook; break;
            case 'b': promo = LCPieceBishop; break;
            case 'n': promo = LCPieceKnight; break;
            default: break;
        }
    }
    return [self makeMoveFrom:from to:to promotion:promo];
}

- (BOOL)makeSANMove:(NSString *)sanRaw {
    // Players may go on after a third repetition or fifty quiet moves, so a game
    // that is read back is only over once someone ended it or cannot move.
    if (!sanRaw || [sanRaw length] == 0 || [self hasDeclaredResult]) return NO;
    NSMutableString *s = [NSMutableString stringWithString:
        [sanRaw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]];
    // Strip trailing check/mate/annotation chars
    while ([s length] > 0) {
        unichar last = [s characterAtIndex:[s length] - 1];
        if (last == '+' || last == '#' || last == '!' || last == '?') {
            [s deleteCharactersInRange:NSMakeRange([s length] - 1, 1)];
        } else {
            break;
        }
    }
    if ([s length] == 0) return NO;

    LCMove moves[256];
    int n = generateLegalMoves(&currentPosition, moves, 256);

    // Castling
    if ([s isEqualToString:@"O-O"] || [s isEqualToString:@"0-0"]) {
        for (int i = 0; i < n; i++) {
            if (moves[i].flags & LCMoveFlagCastleK) return [self commitMove:moves[i] clearRedo:YES];
        }
        return NO;
    }
    if ([s isEqualToString:@"O-O-O"] || [s isEqualToString:@"0-0-0"]) {
        for (int i = 0; i < n; i++) {
            if (moves[i].flags & LCMoveFlagCastleQ) return [self commitMove:moves[i] clearRedo:YES];
        }
        return NO;
    }

    // Check promotion suffix (=Q or Q)
    NSUInteger end = [s length];
    if (end > 2 && [@"QRBN" rangeOfString:[s substringFromIndex:end - 1]].location != NSNotFound &&
        ([s characterAtIndex:end - 2] == '8' || [s characterAtIndex:end - 2] == '1'))
        [s insertString:@"=" atIndex:end - 1];
    LCPieceType promo = LCPieceNone;
    NSRange eq = [s rangeOfString:@"="];
    if (eq.location != NSNotFound && eq.location + 1 < [s length]) {
        unichar pc = toupper((unsigned char)[s characterAtIndex:eq.location + 1]);
        switch (pc) {
            case 'Q': promo = LCPieceQueen; break;
            case 'R': promo = LCPieceRook; break;
            case 'B': promo = LCPieceBishop; break;
            case 'N': promo = LCPieceKnight; break;
            default: return NO;
        }
        [s deleteCharactersInRange:NSMakeRange(eq.location, [s length] - eq.location)];
    }

    // Remove capture marker 'x'
    [s replaceOccurrencesOfString:@"x" withString:@"" options:0 range:NSMakeRange(0, [s length])];
    if ([s length] < 2) return NO;

    LCPieceType wantPiece = LCPiecePawn;
    unichar first = [s characterAtIndex:0];
    if (first == 'N' || first == 'B' || first == 'R' || first == 'Q' || first == 'K') {
        switch (first) {
            case 'N': wantPiece = LCPieceKnight; break;
            case 'B': wantPiece = LCPieceBishop; break;
            case 'R': wantPiece = LCPieceRook; break;
            case 'Q': wantPiece = LCPieceQueen; break;
            case 'K': wantPiece = LCPieceKing; break;
        }
        [s deleteCharactersInRange:NSMakeRange(0, 1)];
    }

    if ([s length] < 2) return NO;
    NSString *destStr = [s substringFromIndex:[s length] - 2];
    int destSq = [LCChessGame squareFromName:destStr];
    if (destSq < 0) return NO;

    NSString *disambig = [s substringToIndex:[s length] - 2];
    int wantFile = -1, wantRank = -1;
    for (NSUInteger i = 0; i < [disambig length]; i++) {
        unichar ch = [disambig characterAtIndex:i];
        if (ch >= 'a' && ch <= 'h') wantFile = (int)(ch - 'a');
        else if (ch >= '1' && ch <= '8') wantRank = (int)(ch - '1');
    }

    for (int i = 0; i < n; i++) {
        if (moves[i].to != destSq) continue;
        if (LCPieceTypeOf(currentPosition.board[moves[i].from]) != wantPiece) continue;
        if (wantFile >= 0 && LCSquareFile(moves[i].from) != wantFile) continue;
        if (wantRank >= 0 && LCSquareRank(moves[i].from) != wantRank) continue;
        if ((LCPieceType)moves[i].promotion != promo) continue;
        return [self commitMove:moves[i] clearRedo:YES];
    }
    return NO;
}

- (BOOL)hasDeclaredResult { return resigned || drawAgreed; }

- (BOOL)undoMove {
    if ([self hasDeclaredResult]) {
        redoResult = [self status];
        resigned = drawAgreed = NO;
        return YES;
    }
    if ([history count] == 0) return NO;
    LCMoveRecord *last = [[history lastObject] retain];
    [history removeLastObject];
    if ([positionKeys count] > 1) [positionKeys removeLastObject];
    [redoStack addObject:last];
    currentPosition = [last positionBefore];
    [last release];
    resigned = NO;
    drawAgreed = NO;
    return YES;
}

- (BOOL)redoMove {
    if (![redoStack count] && redoResult) {
        LCGameStatus result = redoResult;
        if (result == LCStatusDrawAgreement) [self agreeDraw];
        else [self resignSide:result == LCStatusResignedWhiteWins ? LCColorBlack : LCColorWhite];
        return YES;
    }
    if ([redoStack count] == 0) return NO;
    LCMoveRecord *nextRec = [[redoStack lastObject] retain];
    [redoStack removeLastObject];
    BOOL ok = [self commitMove:[nextRec move] clearRedo:NO];
    [nextRec release];
    return ok;
}

- (void)resignSide:(LCColor)side {
    if ([self isGameOver]) return;
    [redoStack removeAllObjects];
    redoResult = LCStatusInProgress;
    resigned = YES;
    resignedBy = side;
}

- (void)agreeDraw {
    if ([self isGameOver]) return;
    [redoStack removeAllObjects];
    redoResult = LCStatusInProgress;
    drawAgreed = YES;
}

static NSInteger comparePieceValuesDesc(id a, id b, void *ctx) {
    (void)ctx;
    int va = [a intValue], vb = [b intValue];
    if (va > vb) return NSOrderedAscending;
    if (va < vb) return NSOrderedDescending;
    return NSOrderedSame;
}

- (NSArray *)capturedPiecesBy:(LCColor)capturer {
    NSMutableArray *caps = [NSMutableArray array];
    for (LCMoveRecord *rec in history) {
        int8_t cap = [rec capturedPiece];
        if (cap == 0) continue;
        LCColor capColor = LCPieceColorOf(cap);
        if (capColor != capturer) {
            [caps addObject:[NSNumber numberWithInt:(int)LCPieceTypeOf(cap)]];
        }
    }
    // Sort descending: Queen(5), Rook(4), Bishop(3), Knight(2), Pawn(1)
    [caps sortUsingFunction:comparePieceValuesDesc context:NULL];
    return caps;
}

- (int)materialAdvantageForWhite {
    static const int mat[7] = { 0, 1, 3, 3, 5, 9, 0 };
    int sum = 0;
    for (int i = 0; i < 64; i++) {
        int8_t p = currentPosition.board[i];
        if (p == 0) continue;
        int v = mat[LCPieceTypeOf(p)];
        sum += (p > 0) ? v : -v;
    }
    return sum;
}

- (NSString *)uciMovesListString {
    NSMutableArray *list = [NSMutableArray arrayWithCapacity:[history count]];
    for (LCMoveRecord *rec in history) {
        [list addObject:[rec uci]];
    }
    return [list componentsJoinedByString:@" "];
}

- (NSString *)exportPGN {
    NSDateFormatter *fmt = [[[NSDateFormatter alloc] init] autorelease];
    [fmt setDateFormat:@"yyyy.MM.dd"];
    NSString *dateStr = [fmt stringFromDate:[NSDate date]] ?: @"????.??.??";

    NSMutableString *pgn = [NSMutableString string];
    [pgn appendFormat:@"[Event \"%@\"]\n", eventName ?: @"Lumen Chess Game"];
    [pgn appendFormat:@"[Site \"%@\"]\n", siteName ?: @"LumenStep Desktop"];
    [pgn appendFormat:@"[Date \"%@\"]\n", dateStr];
    [pgn appendString:@"[Round \"1\"]\n"];
    [pgn appendFormat:@"[White \"%@\"]\n", whitePlayerName ?: @"White"];
    [pgn appendFormat:@"[Black \"%@\"]\n", blackPlayerName ?: @"Black"];
    [pgn appendFormat:@"[Result \"%@\"]\n", [self pgnResultString]];

    NSString *initFEN = [self initialFEN];
    if (![initFEN isEqualToString:kStartFEN]) {
        [pgn appendString:@"[SetUp \"1\"]\n"];
        [pgn appendFormat:@"[FEN \"%@\"]\n", initFEN];
    }
    [pgn appendString:@"\n"];

    NSMutableString *line = [NSMutableString string];
    int moveNum = initialPosition.fullmoveNumber;
    BOOL needEllipsis = (initialPosition.sideToMove == LCColorBlack);

    for (NSUInteger i = 0; i < [history count]; i++) {
        LCMoveRecord *rec = [history objectAtIndex:i];
        LCPosition before = [rec positionBefore];
        NSString *token = nil;
        if (before.sideToMove == LCColorWhite) {
            token = [NSString stringWithFormat:@"%d. %@", before.fullmoveNumber, [rec san]];
            needEllipsis = NO;
        } else if (i == 0 || needEllipsis) {
            token = [NSString stringWithFormat:@"%d... %@", moveNum, [rec san]];
            needEllipsis = NO;
        } else {
            token = [rec san];
        }

        if ([line length] > 0 && [line length] + 1 + [token length] > 78) {
            [pgn appendString:line];
            [pgn appendString:@"\n"];
            [line setString:token];
        } else {
            if ([line length] > 0) [line appendString:@" "];
            [line appendString:token];
        }
        if (before.sideToMove == LCColorBlack) moveNum++;
    }

    NSString *res = [self pgnResultString];
    if ([line length] > 0) {
        if ([line length] + 1 + [res length] > 78) {
            [pgn appendString:line];
            [pgn appendString:@"\n"];
            [pgn appendString:res];
        } else {
            [pgn appendString:line];
            [pgn appendString:@" "];
            [pgn appendString:res];
        }
    } else {
        [pgn appendString:res];
    }
    [pgn appendString:@"\n"];
    return pgn;
}

- (BOOL)loadPGNOrFEN:(NSString *)text error:(NSString **)outError {
    if (!text) {
        if (outError) *outError = @"There is no game or position here";
        return NO;
    }
    if ([text hasPrefix:@"\uFEFF"]) text = [text substringFromIndex:1];
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([trimmed length] == 0) {
        if (outError) *outError = @"There is no game or position here";
        return NO;
    }

    // Try direct FEN first if single line without '['
    if ([trimmed rangeOfString:@"["].location == NSNotFound &&
        [trimmed rangeOfString:@"\n"].location == NSNotFound) {
        LCPosition testPos;
        if ([LCChessGame parseFEN:trimmed intoPosition:&testPos error:NULL]) {
            return [self loadFEN:trimmed error:outError];
        }
    }

    // Read into a temporary game so failures don't corrupt current state. Only the
    // first game of a file is read: the tags of a second one end it.
    LCChessGame *tmp = [[[LCChessGame alloc] init] autorelease];
    NSString *customFEN = nil;
    NSString *resultTag = nil;
    NSCharacterSet *spaces = [NSCharacterSet whitespaceCharacterSet];
    NSMutableString *clean = [NSMutableString string];
    BOOL comment = NO, moves = NO;
    int variation = 0;

    for (NSString *rawLine in [trimmed componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:spaces];
        if ([line length] == 0 || (!comment && [line hasPrefix:@"%"])) continue;
        if (!comment && [line hasPrefix:@"["] && [line hasSuffix:@"]"]) {
            if (moves) break;
            NSRange q1 = [line rangeOfString:@"\""];
            NSRange q2 = [line rangeOfString:@"\"" options:NSBackwardsSearch];
            if (q1.location != NSNotFound && q2.location > q1.location) {
                NSString *tagName = [[line substringWithRange:NSMakeRange(1, q1.location - 1)]
                    stringByTrimmingCharactersInSet:spaces];
                NSString *tagVal = [line substringWithRange:NSMakeRange(q1.location + 1, q2.location - q1.location - 1)];
                if ([tagName isEqualToString:@"FEN"]) customFEN = tagVal;
                else if ([tagName isEqualToString:@"White"]) [tmp setWhitePlayerName:tagVal];
                else if ([tagName isEqualToString:@"Black"]) [tmp setBlackPlayerName:tagVal];
                else if ([tagName isEqualToString:@"Result"]) resultTag = tagVal;
            }
            continue;
        }
        moves = YES;
        // Leave out {comments}, the rest of a line after ; and (variations).
        for (NSUInteger i = 0; i < [line length]; i++) {
            unichar ch = [line characterAtIndex:i];
            if (comment) comment = ch != '}';
            else if (ch == '{') comment = YES;
            else if (ch == ';') break;
            else if (ch == '(') variation++;
            else if (ch == ')' && variation > 0) variation--;
            else if (variation == 0 && ch != '}') {
                [clean appendString:[NSString stringWithCharacters:&ch length:1]];
                continue;
            }
            [clean appendString:@" "];
        }
        [clean appendString:@" "];
    }

    if (customFEN && ![tmp loadFEN:customFEN error:outError]) return NO;
    if (comment || variation) {
        if (outError) *outError = @"The game stops in the middle of a comment";
        return NO;
    }
    NSCharacterSet *notRemark = [[NSCharacterSet characterSetWithCharactersInString:@"!?+="] invertedSet];
    NSArray *tokens = [clean componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    for (NSString *tok in tokens) {
        if ([tok length] == 0) continue;
        if ([tok hasPrefix:@"$"]) continue; // NAG
        if ([tok isEqualToString:@"1-0"] || [tok isEqualToString:@"0-1"] ||
            [tok isEqualToString:@"1/2-1/2"] || [tok isEqualToString:@"*"]) {
            resultTag = tok;
            break;
        }
        // Strip leading move number like "12." or "12..."
        NSString *moveTok = tok;
        NSRange dot = [moveTok rangeOfString:@"." options:NSBackwardsSearch];
        if (dot.location != NSNotFound) {
            BOOL allNumOrDot = YES;
            for (NSUInteger k = 0; k <= dot.location; k++) {
                unichar c = [moveTok characterAtIndex:k];
                if (!((c >= '0' && c <= '9') || c == '.')) { allNumOrDot = NO; break; }
            }
            if (allNumOrDot) {
                moveTok = [moveTok substringFromIndex:dot.location + 1];
            }
        }
        // Remarks on the move before: "!?" on its own, or "e.p."
        if ([moveTok rangeOfCharacterFromSet:notRemark].location == NSNotFound || [moveTok isEqualToString:@"e.p."]) continue;
        if (![tmp makeSANMove:moveTok]) {
            if (outError) *outError = [NSString stringWithFormat:@"“%@” in move %d can’t be played",
                [moveTok length] > 12 ? [moveTok substringToIndex:12] : moveTok, [tmp position].fullmoveNumber];
            return NO;
        }
    }

    if (![tmp plyCount] && !customFEN && !resultTag) {
        if (outError) *outError = @"There is no game or position here";
        return NO;
    }
    // Apply parsed game state to self
    initialPosition = tmp->initialPosition;
    currentPosition = tmp->currentPosition;
    [history setArray:tmp->history];
    [redoStack removeAllObjects];
    [positionKeys setArray:tmp->positionKeys];
    [self setWhitePlayerName:[tmp whitePlayerName]];
    [self setBlackPlayerName:[tmp blackPlayerName]];
    redoResult = LCStatusInProgress;
    resigned = NO;
    drawAgreed = NO;
    if (resultTag && ![self isGameOver]) {
        if ([resultTag isEqualToString:@"1/2-1/2"]) [self agreeDraw];
        else if ([resultTag isEqualToString:@"1-0"]) [self resignSide:LCColorBlack];
        else if ([resultTag isEqualToString:@"0-1"]) [self resignSide:LCColorWhite];
    }
    return YES;
}

- (void)setWhitePlayerName:(NSString *)name {
    [whitePlayerName autorelease];
    whitePlayerName = [name copy];
}

- (void)setBlackPlayerName:(NSString *)name {
    [blackPlayerName autorelease];
    blackPlayerName = [name copy];
}

- (NSString *)whitePlayerName { return whitePlayerName; }
- (NSString *)blackPlayerName { return blackPlayerName; }

- (BOOL)computeFallbackBestMove:(LCMove *)outMove depth:(int)depth {
    if (!outMove || [self isGameOver]) return NO;
    LCMove moves[256];
    int n = generateLegalMoves(&currentPosition, moves, 256);
    if (n <= 0) return NO;

    int searchDepth = MAX(1, MIN(depth, 4));
    sortMoves(&currentPosition, moves, n);

    int bestScore = -300000;
    LCMove bestMove = moves[0];
    int alpha = -300000, beta = 300000;

    for (int i = 0; i < n; i++) {
        LCPosition next;
        applyMoveToPosition(&currentPosition, moves[i], &next, NULL);
        if ([[NSThread currentThread] isCancelled]) return NO;
        int score = -negamax(&next, searchDepth - 1, -beta, -alpha, 1);
        // Tiny deterministic variety on ties based on fullmoveNumber
        if (score > bestScore) {
            bestScore = score;
            bestMove = moves[i];
        }
        if (score > alpha) alpha = score;
    }

    *outMove = bestMove;
    return YES;
}

@end
