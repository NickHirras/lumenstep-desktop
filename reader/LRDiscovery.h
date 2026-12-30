// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Curated Starter Catalog, Feedly Search & Feedle Topic Feeds
#pragma once
#import <Foundation/Foundation.h>
#import "LRFeedFetcher.h"

@interface LRDiscoveryCategory : NSObject {
    NSString *categoryId;
    NSString *name;
    NSString *summary;
    NSArray *feeds;
}
- (NSString *)categoryId;
- (NSString *)name;
- (NSString *)summary;
- (NSArray *)feeds;
@end

@interface LRStarterCatalog : NSObject {
    NSArray *categories;
    NSArray *essentialFeeds;
    NSArray *allFeeds;
}
+ (void)setCatalogPathOverride:(NSString *)path;
+ (LRStarterCatalog *)sharedCatalog;
+ (LRStarterCatalog *)catalogFromPath:(NSString *)path;
- (NSArray *)categories;
- (NSArray *)essentialFeeds;
- (NSArray *)allFeeds;
- (NSArray *)feedsForCategoryId:(NSString *)categoryId;
- (NSArray *)searchLocalFeeds:(NSString *)query;
@end

// RFC 3986 UTF-8 percent-encoding for URL query parameter values.
NSString *LRPercentEncodeQueryComponent(NSString *text);

@class LRDiscoveryService;
@protocol LRDiscoveryServiceDelegate <NSObject>
- (void)discoveryService:(LRDiscoveryService *)service
         didFinishSearch:(NSUInteger)token
                   query:(NSString *)query
                 results:(NSArray *)results
              statusNote:(NSString *)note
                 isError:(BOOL)isError;
@end

@interface LRDiscoveryService : NSObject {
    id<LRDiscoveryServiceDelegate> delegate;
    LRCancelableRequest *activeRequest;
    NSUInteger activeToken;
    BOOL searching;
}
- (id)initWithDelegate:(id<LRDiscoveryServiceDelegate>)aDelegate;
- (BOOL)isSearching;
- (void)cancel;

// Zero-network until explicitly called. Returns a monotonically increasing search token.
- (NSUInteger)searchOnlineForQuery:(NSString *)query offlineMode:(BOOL)offline;

+ (NSArray *)parseFeedlyJSONData:(NSData *)data;
+ (LRDiscoveredFeed *)feedleTopicFeedForQuery:(NSString *)query;
@end
