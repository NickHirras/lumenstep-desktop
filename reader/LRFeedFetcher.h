// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Safe Asynchronous HTTP/HTTPS Feed Fetcher & Discovery
#pragma once
#import <Foundation/Foundation.h>
#import "LRModels.h"
#import "LRFeedParser.h"

@interface LRDiscoveredFeed : NSObject {
    NSString *title;
    NSString *feedURL;
    NSString *siteURL;
    NSString *subtitle;
    NSString *source;       // @"Curated", @"Feedly", @"Feedle", or @"Site"
    NSString *categoryName;
    NSString *feedId;       // Optional catalog identifier
    NSInteger subscribers;
    double velocity;
}

- (NSString *)title;
- (void)setTitle:(NSString *)v;
- (NSString *)feedURL;
- (void)setFeedURL:(NSString *)v;
- (NSString *)siteURL;
- (void)setSiteURL:(NSString *)v;
- (NSString *)subtitle;
- (void)setSubtitle:(NSString *)v;
- (NSString *)source;
- (void)setSource:(NSString *)v;
- (NSString *)categoryName;
- (void)setCategoryName:(NSString *)v;
- (NSString *)feedId;
- (void)setFeedId:(NSString *)v;
- (NSInteger)subscribers;
- (void)setSubscribers:(NSInteger)v;
- (double)velocity;
- (void)setVelocity:(double)v;

@end

@interface LRCancelableRequest : NSObject {
    NSTask *transport;
    BOOL canceled;
}

- (BOOL)isCanceled;
- (void)cancel;
- (BOOL)launch:(NSTask *)task;
- (void)detach;

@end

@interface LRFetchResult : NSObject {
    LRFeed *source;
    LRCancelableRequest *request;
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

// Shared hardened curl + prlimit GET helper (HTTP/HTTPS only, bounded redirects and size).
+ (NSData *)rawGETURL:(NSString *)url
             maxBytes:(unsigned long long)maxBytes
       timeoutSeconds:(NSInteger)timeoutSeconds
                 etag:(NSString *)etag
         lastModified:(NSString *)lastModified
          offlineMode:(BOOL)offline
         cancelHandle:(LRCancelableRequest *)cancelHandle
           httpStatus:(NSInteger *)outStatus
         effectiveURL:(NSString **)outEffectiveURL
              headers:(NSData **)outHeaders
                error:(NSString **)outError;

// Deterministic native platform feed URL candidates (Substack, YouTube, Bluesky, Mastodon, GitHub).
+ (NSArray *)platformCandidateURLsForURL:(NSString *)urlString;

// Discovers all safe RSS/Atom feeds advertised by an HTML page (including YouTube channelId metadata).
+ (NSArray *)feedsInHTMLData:(NSData *)body baseURL:(NSString *)address;

// Discovers one or more feeds at a site, feed, or platform URL on the caller's thread.
+ (NSArray *)discoverFeedsAtURL:(NSString *)url
                    offlineMode:(BOOL)offline
                  cancelRequest:(LRCancelableRequest *)req
                          error:(NSString **)errorOut;

@end
