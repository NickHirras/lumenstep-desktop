// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "LMModels.h"

@interface LMListening : NSObject {
@public
    NSMutableDictionary *catalog, *positions;
    NSMutableArray *subscriptions, *favorites, *recent, *automatic;
    NSArray *shows, *stations;
    NSString *show, *directory;
    BOOL removeFinished;
    double speed;
}
- (id)initWithDirectory:(NSString *)dir;
- (void)restore:(NSDictionary *)state;
- (NSDictionary *)snapshotIncluding:(NSArray *)queue;
- (NSArray *)accept:(NSArray *)records;
- (NSArray *)episodes:(NSString *)identifier;
- (NSArray *)ordered:(NSArray *)preferred results:(NSArray *)results;
- (NSArray *)home:(LMLibraryStore *)library;
- (void)played:(LMTrack *)track;
- (NSString *)detail:(LMTrack *)track;
@end
