// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

// Local library metadata. Never write derived tags or search hits into a note.
NSArray *LNNoteTags(NSDictionary *note);
NSString *LNFolderKey(NSString *path);
NSString *LNCollectionSection(NSString *key);

@interface LNCollections : NSObject {
    NSUserDefaults *preferences;
    NSMutableArray *saved;
    NSMutableDictionary *index, *labels, *counts;
    NSMutableArray *keys;
    NSMutableDictionary *searches;
    NSString *currentQuery;
    NSArray *currentTerms;
}
- (id)initWithDefaults:(NSUserDefaults *)defaults;
- (void)update:(NSArray *)notes;
- (NSArray *)keys;
- (NSString *)title:(NSString *)key;
- (NSUInteger)count:(NSString *)key;
// A nil preview means the note is outside the scope or fails the query.
- (NSString *)preview:(NSDictionary *)note scope:(NSString *)key query:(NSString *)query;
- (BOOL)canSave:(NSString *)query scope:(NSString *)key;
- (NSString *)save:(NSString *)query scope:(NSString *)key;
- (void)remove:(NSString *)key;
@end
