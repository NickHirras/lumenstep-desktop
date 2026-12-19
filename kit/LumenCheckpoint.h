// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <Foundation/Foundation.h>

// Private utility checkpoints only. One owner per path. Submit immutable
// property-list snapshots on the main thread. Observe completion there.
#define LMCheckpointDidFinish @"LMCheckpointDidFinish"
@interface LMCheckpoint : NSObject {
    NSString *path;
    NSOperationQueue *writer;
    NSUInteger limit, revision;
    BOOL failed;
}
- (instancetype)initWithPath:(NSString *)destination byteLimit:(NSUInteger)bytes;
- (NSDictionary *)restore;
- (void)enqueue:(NSDictionary *)snapshot;
- (BOOL)flush:(NSDictionary *)snapshot;
- (BOOL)clear;
- (BOOL)failed;
@end
