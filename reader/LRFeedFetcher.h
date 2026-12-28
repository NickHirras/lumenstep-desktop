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
    NSString *foundURL;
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
- (NSString *)foundURL; // the feed that a web page at feedURL names, when it was one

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

// Enqueues an asynchronous, non-blocking feed update (six at once, so slow servers do not hold up the others).
- (void)fetchFeed:(LRFeed *)feed;

// Synchronous safe fetch helper (used on background worker threads and unit tests).
+ (LRFetchResult *)fetchSynchronouslyForFeedId:(NSString *)feedId
                                           url:(NSString *)url
                                          etag:(NSString *)etag
                                  lastModified:(NSString *)lastModified
                                   offlineMode:(BOOL)offline;

@end
