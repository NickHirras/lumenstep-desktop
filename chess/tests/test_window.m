// SPDX-License-Identifier: GPL-2.0-or-later
// Run in a private native session, before the interactive fixture.
#import "../LCWindow.h"
#include <assert.h>

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    LCWindowController *c = [[LCWindowController alloc] initWithDelegate:nil];
    [c newTwoPlayerGame:nil];
    LCChessGame *g = [c game];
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
    assert([[g capturedPiecesBy:LCColorWhite] count]==1);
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
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.2]];
    assert(![g plyCount] && [c canRequestHint]);
    [c shutdown];
    [c release];
    [pool drain];
    puts("Chess controller file, review, recovery, cancellation and outcome checks passed");
    return 0;
}
