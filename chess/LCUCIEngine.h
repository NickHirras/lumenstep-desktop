// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Chess — Asynchronous UCI engine bridge (Debian Stockfish and compatible engines).
#pragma once
#import <Foundation/Foundation.h>
#include <sys/types.h>

typedef enum {
    LCDifficultyBeginner = 0,
    LCDifficultyCasual   = 1,
    LCDifficultyClub     = 2,
    LCDifficultyStrong   = 3,
    LCDifficultyMaster   = 4
} LCDifficulty;

@class LCUCIEngine;

@protocol LCUCIEngineDelegate <NSObject>
@optional
- (void)uciEngine:(LCUCIEngine *)engine didBecomeReadyWithName:(NSString *)name;
- (void)uciEngine:(LCUCIEngine *)engine didReceiveBestMove:(NSString *)uciMove forTag:(NSInteger)tag isHint:(BOOL)isHint;
- (void)uciEngineDidFail:(LCUCIEngine *)engine reason:(NSString *)reason;
@end

@interface LCUCIEngine : NSObject {
    id<LCUCIEngineDelegate> delegate;
    pid_t childPid;
    int toEngineFd;
    int fromEngineFd;
    BOOL running;
    BOOL uciReady;
    BOOL searching, stopping;
    BOOL currentSearchIsHint;
    NSInteger activeTag;
    NSInteger nextTag;
    LCDifficulty difficulty;
    NSString *enginePath;
    NSString *engineName;
    NSMutableString *readBuffer;
    NSTimer *pollTimer;
    NSTimeInterval searchStartTime;
    NSString *queuedCommand;
}

+ (NSString *)discoverEnginePath;
+ (NSString *)displayNameForDifficulty:(LCDifficulty)diff;
+ (int)fallbackDepthForDifficulty:(LCDifficulty)diff;

- (id)initWithDelegate:(id<LCUCIEngineDelegate>)aDelegate;
- (BOOL)start;
- (void)stopEngine;

- (BOOL)isAvailable;
- (BOOL)isSearching;
- (NSString *)engineName;
- (NSString *)enginePath;

- (LCDifficulty)difficulty;
- (void)setDifficulty:(LCDifficulty)diff;

// Requests a move for a given FEN (or startpos + moves) asynchronously.
// Returns a request tag (>0), or 0 if engine is unavailable.
- (NSInteger)requestMoveForInitialFEN:(NSString *)initialFEN
                             uciMoves:(NSString *)uciMoves
                               isHint:(BOOL)isHint;

- (void)cancelSearch;

// Synchronous helper primarily for unit/integration tests
- (NSString *)synchronousBestMoveForFEN:(NSString *)fen movetimeMs:(int)ms timeoutSeconds:(double)timeout;

@end
