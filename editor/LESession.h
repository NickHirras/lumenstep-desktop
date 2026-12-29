// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "LEBuffer.h"
#import <AppKit/AppKit.h>
#define Preferences [NSUserDefaults standardUserDefaults]
#import "../kit/LumenDocument.h"
@interface LEDocument : NSObject {
@public
    LEBuffer *buffer;
    NSString *path, *draft, *identity, *saveError, *versionKey, *diskEncoding;
    NSUInteger editRevision, editEnd, lineAsked; // lineAsked: the request that last chose a line
    BOOL dirty, changed, requiresSave, pendingBinding;
    NSUndoManager *history;
    NSTimer *timer;
    NSMutableArray *views; // non-owning, main thread only
}
- (void)replaceText:(NSString *)text encoding:(NSString *)encoding eol:(NSString *)eol;
@end
@interface LETab : LMDocumentViewState {
@public
    LEDocument *doc;
    NSString *language;
    NSInteger zoom;
    BOOL wrap, numbers, sourceView;
}
- (LETab *)linkedView;
- (LETab *)recoverySnapshotSharing:(LEDocument *)snapshot;
- (id)initWithBuffer:(LEBuffer *)text path:(NSString *)file;
- (void)edit:(NSRange)range with:(NSString *)value;
- (NSString *)title;
- (LETab *)recoverySnapshot;
- (void)adoptCheckpoint:(LETab *)snapshot;
@end

@interface LESession : NSObject {
 NSString *directory;
 int lockFD;
 NSMutableArray *unavailable, *late;
}
- (id)initAt:(NSString *)folder;
- (BOOL)forward:(NSArray *)paths recordRecent:(BOOL)recordRecent line:(NSInteger)line guarded:(BOOL)guarded;
- (NSArray *)requests;
- (NSArray *)restore:(NSUInteger *)index errors:(NSMutableArray *)errors;
// After -restore:errors: the records of documents on a drive, a disc, a share
// or an account. Nothing has been read from there: open them once the window
// is up. Each stays in the session until -arrived: says it was read, so one
// that is stopped, or whose drive is not there today, comes back next time.
- (NSArray *)late;
- (void)arrived:(NSString *)path;
- (BOOL)checkpoint:(NSArray *)tabs active:(LETab *)active error:(NSString **)error;
@end
