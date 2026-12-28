// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Chess — Main unified-header window controller, sidebar inspector, and game orchestration.
#pragma once
#import <AppKit/AppKit.h>
#import "LCChessEngine.h"
#import "LCUCIEngine.h"
#import "LCBoardView.h"

typedef enum {
    LCGameModeComputer  = 0,
    LCGameModeTwoPlayer = 1
} LCGameMode;

@class LCWindowController, LMCheckpoint, LMLoadingIndicator;

@protocol LCWindowControllerDelegate <NSObject>
@optional
- (void)chessWindowDidUpdateState:(LCWindowController *)controller;
@end

@interface LCWindowController : NSObject <NSWindowDelegate, LCBoardViewDelegate, LCUCIEngineDelegate> {
    id<LCWindowControllerDelegate> delegate;
    NSWindow *window;
    NSView *surfaceView;
    LCBoardView *boardView;
    NSScrollView *historyScroll;
    NSView *historyListView;

    LCChessGame *game;
    LCUCIEngine *uciEngine;
    LCGameMode gameMode;
    LCColor humanColor; // used when gameMode == LCGameModeComputer
    NSInteger viewingPly; // -1 means live (latest ply), else 0..plyCount
    NSInteger pendingEngineTag;
    BOOL engineThinking, requestingHint, started, closing, imported;
    BOOL ponderingProgressVisible;
    NSTimer *ponderingTimer;
    NSThread *worker;
    LMCheckpoint *checkpoint;
    NSDictionary *previous;
    NSString *failure, *savedPGN;
    NSString *transientBanner;
    NSTimer *bannerTimer;
}

- (id)initWithDelegate:(id<LCWindowControllerDelegate>)aDelegate;
- (NSWindow *)window;
- (void)showWindow;
- (BOOL)prepareClose;
- (void)shutdown;
- (BOOL)canEndGame;
- (BOOL)canRestore;
- (void)restorePrevious:(id)sender;
- (void)showError:(NSString *)reason;

// Accessors for menu validation and checkmarks
- (LCChessGame *)game;
- (LCGameMode)gameMode;
- (LCColor)humanColor;
- (LCDifficulty)difficulty;
- (LCBoardTheme)boardTheme;
- (BOOL)isBoardFlipped;
- (BOOL)showLegalMoves;
- (BOOL)showCoordinates;
- (BOOL)canUndo;
- (BOOL)canRedo;
- (BOOL)canRequestHint;
- (NSString *)engineDisplayName;

// Actions
- (void)newGame:(id)sender;
- (void)newComputerGame:(id)sender;
- (void)newTwoPlayerGame:(id)sender;
- (void)setGameMode:(LCGameMode)mode;
- (void)setHumanColor:(LCColor)color;
- (void)setDifficulty:(LCDifficulty)diff;
- (void)setBoardTheme:(LCBoardTheme)theme;

- (void)undoMove:(id)sender;
- (void)redoMove:(id)sender;
- (void)requestHint:(id)sender;
- (void)flipBoard:(id)sender;
- (void)toggleLegalMoves:(id)sender;
- (void)toggleMovesPane:(id)sender;
- (void)resetMovesPane:(id)sender;
- (void)toggleCoordinates:(id)sender;
- (void)resignGame:(id)sender;
- (void)offerDraw:(id)sender;

- (void)openGamePanel:(id)sender;
- (void)saveGamePanel:(id)sender;
- (void)copyFEN:(id)sender;
- (void)pasteFEN:(id)sender;
// Reads on a reader thread and says what went wrong in the window.
- (void)openGameFile:(NSString *)path;
// Reads at once: for a file that is known to be at hand.
- (BOOL)loadGameFromFile:(NSString *)path error:(NSString **)outError;
- (BOOL)saveGameToFile:(NSString *)path error:(NSString **)outError;

// History navigation
- (void)inspectPly:(NSInteger)ply;
- (void)returnToLive:(id)sender;
- (void)stepHistoryFirst:(id)sender;
- (void)stepHistoryPrev:(id)sender;
- (void)stepHistoryNext:(id)sender;
- (void)stepHistoryLast:(id)sender;

// UI callbacks & inspection hooks
- (void)refreshUI;
- (LCBoardView *)boardView;
- (NSView *)moveListView;
- (BOOL)isEngineThinking;
- (BOOL)isPonderingProgressVisible;
- (LMLoadingIndicator *)ponderingProgressView;
- (NSRect)toolbarFrame;

@end
