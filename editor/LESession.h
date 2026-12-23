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
    NSUInteger editRevision, editEnd;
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
 NSMutableArray *unavailable;
}
- (id)initAt:(NSString *)folder;
- (BOOL)forward:(NSArray *)paths recordRecent:(BOOL)recordRecent;
- (NSArray *)requests;
- (NSArray *)restore:(NSUInteger *)index errors:(NSMutableArray *)errors;
- (BOOL)checkpoint:(NSArray *)tabs active:(LETab *)active error:(NSString **)error;
@end
