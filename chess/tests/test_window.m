// SPDX-License-Identifier: GPL-2.0-or-later
// Run in a private native session or under Xvfb, verifying controller workflows,
// spatial board springs, LMReducedMotion 0ms settle, calm 300ms pondering LMProgress,
// 48/164 header reservations, compact 320px reflow, and live Light/Dark theme refresh.
#import "../LCWindow.h"
#import "../../kit/LumenKit.h"
#import "../../kit/LumenProgress.h"
#import <GNUstepGUI/GSTheme.h>
#include <assert.h>
#include <math.h>
#include <stdlib.h>

@interface NSView (LCGripTouch)
- (void)lumenTouchDown:(int)tid point:(NSPoint)p time:(NSTimeInterval)time;
- (void)lumenTouchMoved:(int)tid point:(NSPoint)p time:(NSTimeInterval)time;
- (void)lumenTouchUp:(int)tid point:(NSPoint)p time:(NSTimeInterval)time;
- (void)lumenTouchCancelled;
@end

static NSEvent *mouseClicks(NSEventType type, NSWindow *win, NSView *view, NSPoint viewPt, NSInteger clicks) {
    NSPoint winPt = [view convertPoint:viewPt toView:nil];
    return [NSEvent mouseEventWithType:type
                              location:winPt
                         modifierFlags:0
                             timestamp:LMMotionNow()
                          windowNumber:[win windowNumber]
                               context:nil
                           eventNumber:1
                            clickCount:clicks
                              pressure:1.0];
}

static NSEvent *mouseEvent(NSEventType type, NSWindow *win, NSView *view, NSPoint viewPt) {
    return mouseClicks(type, win, view, viewPt, 1);
}

static void clickSquare(LCBoardView *bv, int sq) {
    NSRect r = [bv rectForSquare:sq];
    NSPoint mid = NSMakePoint(NSMidX(r), NSMidY(r));
    NSWindow *w = [bv window];
    [bv mouseDown:mouseEvent(NSLeftMouseDown, w, bv, mid)];
    [bv mouseUp:mouseEvent(NSLeftMouseUp, w, bv, mid)];
}

static void dragSquare(LCBoardView *bv, int fromSq, int toSq) {
    NSRect rf = [bv rectForSquare:fromSq];
    NSRect rt = [bv rectForSquare:toSq];
    NSPoint p1 = NSMakePoint(NSMidX(rf), NSMidY(rf));
    NSPoint p2 = NSMakePoint(NSMidX(rt), NSMidY(rt));
    NSPoint mid = NSMakePoint((p1.x + p2.x) * 0.5, (p1.y + p2.y) * 0.5);
    NSWindow *w = [bv window];
    [bv mouseDown:mouseEvent(NSLeftMouseDown, w, bv, p1)];
    [bv mouseDragged:mouseEvent(NSLeftMouseDragged, w, bv, mid)];
    [bv mouseDragged:mouseEvent(NSLeftMouseDragged, w, bv, p2)];
    [bv mouseUp:mouseEvent(NSLeftMouseUp, w, bv, p2)];
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];

    const char *origReducedEnv = getenv("LUMEN_REDUCED_MOTION");
    NSString *savedReducedEnv = origReducedEnv ? [NSString stringWithUTF8String:origReducedEnv] : nil;
    unsetenv("LUMEN_REDUCED_MOTION");
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"LumenReducedMotion"];

    NSString *sessionPath = [NSHomeDirectory() stringByAppendingPathComponent:@".local/state/lumenstep/chess/session.plist"];
    NSData *priorSession = [NSData dataWithContentsOfFile:sessionPath];
    [[NSFileManager defaultManager] removeItemAtPath:sessionPath error:NULL];

    LCWindowController *c = [[LCWindowController alloc] initWithDelegate:nil];
    [c showWindow];
    [c newTwoPlayerGame:nil];
    LCChessGame *g = [c game];

    // 1. Verify 48-unit LumenHeader reservations (48 leading / 164 trailing) & compact 320px reflow
    assert(LMHeaderLeadingInset() == 48);
    assert(LMHeaderControlsInset() + LMSizeDragMin == 164);
    NSWindow *win = [c window];
    NSView *surface = [win contentView];
    NSRect tbWide = [c toolbarFrame];
    assert(NSMinX(tbWide) >= LMHeaderLeadingInset());
    assert(NSMaxX(tbWide) <= NSWidth([surface bounds]) - (LMHeaderControlsInset() + LMSizeDragMin));

    [win setContentSize:NSMakeSize(320, 560)];
    NSRect tbCompact = [c toolbarFrame];
    assert(NSMinY(tbCompact) >= LMSizeHeader);
    assert(![[c boardView] isHidden]);
    [win setContentSize:NSMakeSize(1040, 720)];
    tbWide = [c toolbarFrame];
    assert(NSMinX(tbWide) >= LMHeaderLeadingInset());
    assert(NSMaxX(tbWide) <= NSWidth([surface bounds]) - (LMHeaderControlsInset() + LMSizeDragMin));

    // A manually folded pane stays folded after visiting Moves in portrait.
    NSView *grip = nil;
    for (NSView *view in [surface subviews])
        if ([view isKindOfClass:NSClassFromString(@"LMUtilityPane")]) grip = view;
    assert(grip && ![grip isHidden]);
    NSPoint press = NSMakePoint(NSMidX([grip frame]), NSMidY([grip frame]));
    NSPoint wider = NSMakePoint(press.x - 60, press.y);
    NSPoint fold = NSMakePoint(press.x + 80, press.y);
    [grip mouseDown:mouseEvent(NSLeftMouseDown, win, surface, press)];
    [grip mouseDragged:mouseEvent(NSLeftMouseDragged, win, surface, fold)];
    assert(![[c moveListView] isHiddenOrHasHiddenAncestor]);
    assert(NSMidX([grip frame]) > press.x && NSMidX([grip frame]) < fold.x);
    [grip mouseDragged:mouseEvent(NSLeftMouseDragged, win, surface, wider)];
    assert(![[c moveListView] isHiddenOrHasHiddenAncestor] && NSMidX([grip frame]) == wider.x);
    [grip mouseUp:mouseEvent(NSLeftMouseUp, win, surface, wider)];
    [grip mouseDown:mouseClicks(NSLeftMouseDown, win, surface, wider, 2)];
    [grip mouseUp:mouseClicks(NSLeftMouseUp, win, surface, wider, 2)];
    assert([[c moveListView] isHiddenOrHasHiddenAncestor] && ![grip isHidden]);
    [win setContentSize:NSMakeSize(760, 860)];
    assert([grip isHidden] && ![[c boardView] isHidden]);
    [c toggleMovesPane:nil];
    assert([[c boardView] isHidden] && [win firstResponder] == [c moveListView]);
    [c toggleMovesPane:nil];
    [win setContentSize:NSMakeSize(1040, 720)];
    assert([[c moveListView] isHiddenOrHasHiddenAncestor]);
    NSPoint edge = NSMakePoint(NSMidX([grip bounds]), NSMidY([grip bounds]));
    [grip lumenTouchDown:2 point:edge time:LMMotionNow()];
    [grip lumenTouchUp:2 point:edge time:LMMotionNow()];
    assert(NSMidX([grip frame]) == wider.x);
    [c resetMovesPane:nil];
    assert(NSMidX([grip frame]) == press.x);

    // A cancelled touch restores the pane before returning keyboard focus.
    [win makeFirstResponder:[c moveListView]];
    [grip lumenTouchDown:1 point:[grip convertPoint:press fromView:surface] time:LMMotionNow()];
    [grip lumenTouchMoved:1 point:[grip convertPoint:fold fromView:surface] time:LMMotionNow()];
    assert(![[c moveListView] isHiddenOrHasHiddenAncestor]);
    assert(NSMidX([grip frame]) > press.x && NSMidX([grip frame]) < fold.x);
    [grip lumenTouchCancelled];
    assert(NSMidX([grip frame]) == press.x && [win firstResponder] == [c moveListView]);
    [win makeFirstResponder:[c boardView]];

    // 2. File, review, recovery, resignation undo, and cancellation checks
    assert([g makeSANMove:@"e4"] && [g makeSANMove:@"d5"] && [g makeSANMove:@"exd5"]);
    NSString *live = [g currentFEN];
    NSString *pgn = @"/tmp/export.pgn", *fen = @"/tmp/review.fen";
    [c inspectPly:1];
    assert(![c canUndo] && ![c canEndGame] && ![c canRequestHint]);
    assert([c saveGameToFile:pgn error:NULL] && [c saveGameToFile:fen error:NULL]);
    NSString *snapshot = [LCChessGame fenForPosition:[g positionAtPly:1]];
    [c copyFEN:nil];
    assert([[[NSPasteboard generalPasteboard] stringForType:NSStringPboardType] isEqual:snapshot]);
    [c pasteFEN:nil];
    assert([[g currentFEN] isEqual:snapshot]);
    [c restorePrevious:nil];
    assert([[g currentFEN] isEqual:live]);
    assert([c loadGameFromFile:fen error:NULL] && [[g currentFEN] isEqual:snapshot]);
    assert([c loadGameFromFile:pgn error:NULL] && [[g currentFEN] isEqual:live]);
    assert([[g capturedPiecesBy:LCColorWhite] count] == 1);
    NSString *error = nil;
    assert(![c saveGameToFile:@"/proc/unwritable.pgn" error:&error] && [error length]);
    assert([@"1. e4 Qh9" writeToFile:fen atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert(![c loadGameFromFile:fen error:&error] && [[g currentFEN] isEqual:live]);
    [c newGame:nil];
    [c restorePrevious:nil];
    assert([[g currentFEN] isEqual:live]);
    [c resignGame:nil];
    assert([g isGameOver] && [c canUndo]);
    [c undoMove:nil];
    assert(![g isGameOver] && [[g currentFEN] isEqual:live]);
    [c requestHint:nil];
    [c newGame:nil];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    assert(![g plyCount] && [c canRequestHint]);

    // 3. Spatial board physics (normal motion): selection lift, legal fade, click travel, 0ms drag-drop, check pulse
    LCBoardView *bv = [c boardView];
    [c newTwoPlayerGame:nil];
    int e2 = [LCChessGame squareFromName:@"e2"];
    int e4 = [LCChessGame squareFromName:@"e4"];
    int d7 = [LCChessGame squareFromName:@"d7"];
    int d5 = [LCChessGame squareFromName:@"d5"];

    clickSquare(bv, e2);
    assert([bv selectedSquare] == e2);
    assert([bv isAnimatingSelection]);
    assert([bv isAnimatingLegalMoves]);
    for (int i = 0; i < 30 && ([bv isAnimatingSelection] || [bv isAnimatingLegalMoves]); i++) {
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.016]];
        [bv display];
    }
    assert(fabs([bv selectionLiftValue] - 1.0) < 0.02);
    assert(fabs([bv legalMovesAlpha] - 1.0) < 0.02);

    // Click destination -> analytical spring travel active while model commits immediately
    clickSquare(bv, e4);
    assert([g plyCount] == 1 && [g pieceAtSquare:e4] == LCPieceMake(LCPiecePawn, LCColorWhite));
    assert([bv isAnimatingMove]);

    // Drag-and-drop move -> 0ms direct placement without travel spring
    dragSquare(bv, d7, d5);
    assert([g plyCount] == 2 && [g pieceAtSquare:d5] == LCPieceMake(LCPiecePawn, LCColorBlack));
    assert(![bv isAnimatingMove]);

    // Check-square impulse pulse when king enters check
    assert([@"4k3/8/8/8/8/8/8/3QK3 w - - 0 1\n" writeToFile:fen atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([c loadGameFromFile:fen error:NULL]);
    clickSquare(bv, [LCChessGame squareFromName:@"d1"]);
    clickSquare(bv, [LCChessGame squareFromName:@"e2"]);
    assert([bv isAnimatingCheckPulse]);

    // 4. LMReducedMotion() -> 0ms instant settle with zero overshoot across all springs
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    assert(LMReducedMotion());
    [c newTwoPlayerGame:nil];
    clickSquare(bv, e2);
    assert(![bv isAnimatingSelection]);
    assert(![bv isAnimatingLegalMoves]);
    assert([bv selectionLiftValue] == 1.0);
    assert([bv legalMovesAlpha] == 1.0);
    clickSquare(bv, e4);
    assert([g plyCount] == 1);
    assert(![bv isAnimatingMove]);
    assert([c loadGameFromFile:fen error:NULL]);
    clickSquare(bv, [LCChessGame squareFromName:@"d1"]);
    clickSquare(bv, [LCChessGame squareFromName:@"e2"]);
    assert(![bv isAnimatingCheckPulse]);
    assert([bv checkPulseValue] == 0.0);
    [c setGameMode:LCGameModeComputer];
    [c setGameMode:LCGameModeTwoPlayer];
    [c setBoardTheme:LCBoardThemeWalnut];
    [c setBoardTheme:LCBoardThemeSlate];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];

    // 5. Live Light <-> Dark + GSThemeDidActivateNotification refresh
    const char *origXdg = getenv("XDG_RUNTIME_DIR");
    NSString *savedXdg = origXdg ? [NSString stringWithUTF8String:origXdg] : nil;
    NSString *runtimeDir = savedXdg ?: @"/tmp/lumen-chess-window-test-rt";
    [[NSFileManager defaultManager] createDirectoryAtPath:runtimeDir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    if (!savedXdg) setenv("XDG_RUNTIME_DIR", [runtimeDir UTF8String], 1);
    NSString *appFile = [runtimeDir stringByAppendingPathComponent:@"lumen-appearance"];
    NSData *priorApp = [NSData dataWithContentsOfFile:appFile];

    assert([@"dark 4263eb 1\n" writeToFile:appFile atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    [[NSNotificationCenter defaultCenter] postNotificationName:GSThemeDidActivateNotification object:nil];
    assert(LMIsDark());
    NSScrollView * listScroll = [[c moveListView] enclosingScrollView];
    assert([[listScroll backgroundColor] isEqual:LMRawColor(LMPaletteCurrent().canvas)]);
    [win display];

    assert([@"light 4263eb 0\n" writeToFile:appFile atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    [[NSNotificationCenter defaultCenter] postNotificationName:GSThemeDidActivateNotification object:nil];
    assert(!LMIsDark());
    assert([[listScroll backgroundColor] isEqual:LMRawColor(LMPaletteCurrent().canvas)]);
    [win display];

    if (priorApp) [priorApp writeToFile:appFile atomically:YES];
    else [[NSFileManager defaultManager] removeItemAtPath:appFile error:NULL];
    if (!savedXdg) unsetenv("XDG_RUNTIME_DIR");

    [c prepareClose];
    [c shutdown];
    [c release];

    // 6. Calm 300ms LMTimeActivityDelay engine-pondering LMProgress check
    const char *origEngine = getenv("LUMEN_CHESS_ENGINE");
    NSString *savedEngine = origEngine ? [NSString stringWithUTF8String:origEngine] : nil;
    setenv("LUMEN_CHESS_ENGINE", "chess/tests/delayed-engine", 1);
    LCWindowController *cp = [[LCWindowController alloc] initWithDelegate:nil];
    [cp showWindow];
    [cp newTwoPlayerGame:nil];
    [cp requestHint:nil];
    assert([cp isEngineThinking]);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.08]];
    assert(![cp isPonderingProgressVisible]);
    assert([[cp ponderingProgressView] isHidden]);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.28]];
    assert([cp isPonderingProgressVisible]);
    assert(![[cp ponderingProgressView] isHidden]);
    [cp newTwoPlayerGame:nil];
    assert(![cp isEngineThinking]);
    assert(![cp isPonderingProgressVisible]);
    assert([[cp ponderingProgressView] isHidden]);
    [cp prepareClose];
    [cp shutdown];
    [cp release];

    if (priorSession) [priorSession writeToFile:sessionPath atomically:YES];
    else [[NSFileManager defaultManager] removeItemAtPath:sessionPath error:NULL];

    if (savedEngine) setenv("LUMEN_CHESS_ENGINE", [savedEngine UTF8String], 1);
    else unsetenv("LUMEN_CHESS_ENGINE");
    if (savedReducedEnv) setenv("LUMEN_REDUCED_MOTION", [savedReducedEnv UTF8String], 1);

    [pool drain];
    puts("Chess controller file, review, recovery, spatial springs, reduced motion, pondering progress, header reservations and live theme checks passed");
    return 0;
}
