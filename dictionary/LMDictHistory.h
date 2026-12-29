// SPDX-License-Identifier: GPL-2.0-or-later
// Navigation history and persistent favorites for Lumen Dictionary.
#pragma once
#import <Foundation/Foundation.h>

@interface LMDictHistory : NSObject {
    NSMutableArray *navStack;
    NSInteger navIndex;
    NSMutableArray *recentWords;
    NSMutableArray *favorites;
    NSString *statePath;
    NSDictionary *saved;
    BOOL saveFailed, invalidState;
}

- (id)init;
- (id)initWithStatePath:(NSString *)path;

- (void)recordVisit:(NSString *)word;
- (NSString *)currentWord;
- (void)recordVisit:(NSString *)word source:(NSString *)source;
- (NSDictionary *)visit;
- (void)remember:(NSDictionary *)context;
- (NSDictionary *)resume;
- (BOOL)saveFailed;

- (NSString *)wordInDirection:(NSInteger)direction;
- (BOOL)canGoBack;
- (BOOL)canGoForward;
- (NSString *)goBack;
- (NSString *)goForward;

- (NSArray *)recentWords;
- (void)clearHistory;

- (NSArray *)favorites;
- (BOOL)isFavorite:(NSString *)word;
- (BOOL)toggleFavorite:(NSString *)word;

- (void)saveState;
- (void)loadState;

@end
