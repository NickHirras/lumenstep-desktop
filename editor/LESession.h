// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "LEBuffer.h"
#import <AppKit/AppKit.h>
#define Preferences [NSUserDefaults standardUserDefaults]
@interface LETab : NSObject {
@public
 LEBuffer *buffer;
 NSString *path,*language,*draft,*identity,*saveError;
 NSUInteger editRevision;
 NSRange selection;
 NSPoint scroll;
 NSUInteger base;
 NSInteger zoom;
 BOOL wrap,numbers,dirty,changed,sourceView;
 NSUndoManager *history;
 NSTimer *timer;
}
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
- (BOOL)forward:(NSArray *)paths;
- (NSArray *)requests;
- (NSArray *)restore:(NSUInteger *)index errors:(NSMutableArray *)errors;
- (BOOL)checkpoint:(NSArray *)tabs active:(LETab *)active error:(NSString **)error;
@end
