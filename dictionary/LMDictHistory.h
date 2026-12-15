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
}

- (id)init;
- (id)initWithStatePath:(NSString *)path;

- (void)recordVisit:(NSString *)word;
- (NSString *)currentWord;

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
