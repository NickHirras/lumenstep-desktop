// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Safe Asynchronous HTTP/HTTPS Feed Fetcher
#pragma once
#import <Foundation/Foundation.h>
#import "LRModels.h"
#import "LRFeedParser.h"

@interface LRFetchResult : NSObject {
    LRFeed *source;
    NSTask *transport;
    BOOL canceled;
    NSString *feedId;
    NSString *feedURL;
    BOOL success;
    BOOL notModified;
    NSInteger httpStatus;
    NSString *etag;
    NSString *lastModified;
    NSString *errorMessage;
    LRParsedFeed *parsedFeed;
}

- (LRFeed *)source;
- (BOOL)isCanceled;
- (NSString *)feedId;
- (NSString *)feedURL;
- (BOOL)isSuccess;
- (BOOL)isNotModified;
- (NSInteger)httpStatus;
- (NSString *)etag;
- (NSString *)lastModified;
- (NSString *)errorMessage;
- (LRParsedFeed *)parsedFeed;

@end

@protocol LRFeedFetcherDelegate <NSObject>
- (void)feedFetcherDidFinish:(LRFetchResult *)result;
@end

@interface LRFeedFetcher : NSObject {
    id<LRFeedFetcherDelegate> delegate;
    NSMutableArray *pendingQueue;
    NSMutableArray *running;
    NSUInteger maxConcurrent;
    BOOL offlineMode;
}

- (id)initWithDelegate:(id<LRFeedFetcherDelegate>)aDelegate;
- (BOOL)isOfflineMode;
- (void)setOfflineMode:(BOOL)flag;
- (BOOL)isBusy;
- (void)cancelAll;
- (void)cancelFeed:(LRFeed *)feed;

// Enqueues an asynchronous, non-blocking feed update (bounded concurrency = 2).
- (void)fetchFeed:(LRFeed *)feed;

// Synchronous safe fetch helper (used on background worker threads and unit tests).
+ (LRFetchResult *)fetchSynchronouslyForFeedId:(NSString *)feedId
                                           url:(NSString *)url
                                          etag:(NSString *)etag
                                  lastModified:(NSString *)lastModified
                                   offlineMode:(BOOL)offline;

@end
