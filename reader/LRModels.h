// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Modernized GNUstep Grr Feed & Article Models + Offline Store
#pragma once
#import <Foundation/Foundation.h>

typedef enum {
    LRFilterAll = 0,
    LRFilterUnread = 1,
    LRFilterFavorites = 2
} LRArticleFilter;

typedef enum {
    LRThemeAuto = 0, // Follow the desktop's light or dark appearance
    LRThemeLight = 1,
    LRThemeSepia = 2,
    LRThemeDark = 3
} LRReaderTheme;

@interface LRArticle : NSObject {
    NSString *articleId;
    NSString *feedId;
    NSString *title;
    NSString *link;
    NSString *author;
    NSString *summary;
    NSString *contentHTML;
    NSString *plainText;
    NSDate *publishedAt;
    BOOL read;
    BOOL favorite;
    NSInteger readingMinutes;
    BOOL undated; // the feed gives no date, so this is when it was first seen
    NSArray *categories;
}

- (id)initWithId:(NSString *)aid
          feedId:(NSString *)fid
           title:(NSString *)aTitle
            link:(NSString *)aLink
          author:(NSString *)anAuthor
         summary:(NSString *)aSummary
     contentHTML:(NSString *)html
     publishedAt:(NSDate *)date;

- (id)initWithDictionary:(NSDictionary *)dict defaultFeedId:(NSString *)fid;
- (NSDictionary *)toDictionary;

- (NSString *)articleId;
- (NSString *)rowKey;
- (NSString *)feedId;
- (void)setFeedId:(NSString *)fid;
- (NSString *)title;
- (void)setTitle:(NSString *)t;
- (NSString *)link;
- (void)setLink:(NSString *)u;
- (NSString *)author;
- (void)setAuthor:(NSString *)a;
- (NSString *)summary;
- (void)setSummary:(NSString *)s;
- (NSString *)contentHTML;
- (void)setContentHTML:(NSString *)html;
- (NSString *)plainText;
- (void)refreshPlainTextAndReadingTime; // done when it is first asked for
- (BOOL)hasPlainText;
- (NSDate *)publishedAt;
- (void)setPublishedAt:(NSDate *)d;
- (BOOL)isRead;
- (void)setRead:(BOOL)flag;
- (BOOL)isFavorite;
- (void)setFavorite:(BOOL)flag;
- (NSInteger)readingMinutes;
- (NSArray *)categories;
- (void)setCategories:(NSArray *)cats;

// Preserves user state (read/favorite) when a refreshed article replaces an existing one.
- (void)preserveUserStateFrom:(LRArticle *)existing;

@end

@interface LRFeed : NSObject {
    NSString *feedId;
    NSString *title;
    NSString *subtitle;
    NSString *feedURL;
    NSString *siteURL;
    NSString *folderName;
    int accentHex;
    NSDate *lastFetchedAt;
    NSString *lastError;
    NSString *etag;
    NSString *lastModified;
    BOOL fetching;
    BOOL demoOnly, customTitle;
    NSMutableArray *articles;
}

- (id)initWithId:(NSString *)fid
           title:(NSString *)aTitle
         feedURL:(NSString *)url
      folderName:(NSString *)folder;

- (id)initWithDictionary:(NSDictionary *)dict;
- (NSDictionary *)toDictionary;

- (NSString *)feedId;
- (NSString *)title;
- (void)setTitle:(NSString *)t;
- (NSString *)subtitle;
- (void)setSubtitle:(NSString *)s;
- (NSString *)feedURL;
- (void)setFeedURL:(NSString *)u;
- (NSString *)siteURL;
- (void)setSiteURL:(NSString *)u;
- (NSString *)folderName;
- (void)setFolderName:(NSString *)f;
- (int)accentHex;
- (void)setAccentHex:(int)hex;
- (NSString *)monogram;
- (NSDate *)lastFetchedAt;
- (void)setLastFetchedAt:(NSDate *)d;
- (NSString *)lastError;
- (void)setLastError:(NSString *)err;
- (NSString *)etag;
- (void)setEtag:(NSString *)e;
- (NSString *)lastModified;
- (void)setLastModified:(NSString *)lm;
- (BOOL)isFetching;
- (void)setFetching:(BOOL)f;
- (BOOL)isDemoOnly;
- (BOOL)hasCustomTitle;
- (void)setCustomTitle:(BOOL)value;
- (void)setDemoOnly:(BOOL)d;
- (NSMutableArray *)articles;
- (NSUInteger)unreadCount;
- (NSUInteger)favoriteCount;
- (NSUInteger)mergeArticles:(NSArray *)incoming;

@end

@interface LRStore : NSObject {
    NSMutableArray *feeds, *removed;
    NSString *storagePath;
    int writerLock;
    BOOL libraryUnreadable;
}

+ (NSString *)defaultStoragePath;
+ (int)accentColorForSeed:(NSString *)seed;
+ (BOOL)isSafeWebURL:(NSString *)urlString;
// The address for what a person typed: "example.org/feed" and "feed://…" too, or nil.
+ (NSString *)webURLFromTyped:(NSString *)typed;

- (id)initWithStoragePath:(NSString *)path;
- (NSString *)storagePath;
- (BOOL)claimLibrary;
- (BOOL)loadOrSeedDemo;
- (BOOL)saveToDisk:(NSString **)errorOut;
// What saveToDisk: writes, taken now, to be written on another thread.
- (NSDictionary *)snapshot;
+ (BOOL)writeSnapshot:(NSDictionary *)root toPath:(NSString *)path;
- (void)seedDemoLibrary;

- (NSArray *)feeds;
- (NSArray *)removedFeeds;
- (BOOL)restoreFeed:(LRFeed *)feed;
- (BOOL)libraryUnreadable;
// YES when reading the file would keep a window waiting. -beginReading then keeps it from
// being written until the store that read it on another thread is adopted.
- (BOOL)takesLongToRead;
- (void)beginReading;
- (void)adoptLibrary:(LRStore *)other;
- (NSArray *)folderNames;
- (NSArray *)feedsInFolder:(NSString *)folder;
- (LRFeed *)feedWithId:(NSString *)fid;
- (LRFeed *)feedWithURL:(NSString *)url;

- (LRFeed *)addFeedWithURL:(NSString *)url title:(NSString *)title folder:(NSString *)folder;
- (BOOL)removeFeedWithId:(NSString *)fid;

- (NSArray *)articlesForFeedId:(NSString *)feedId
                        filter:(LRArticleFilter)filter
                   searchQuery:(NSString *)query;

- (NSUInteger)totalArticleCount;
- (NSUInteger)totalUnreadCount;
- (NSUInteger)totalFavoriteCount;

- (NSUInteger)markAllReadForFeedId:(NSString *)feedId;
- (NSUInteger)importLegacyGrrPlistAtPath:(NSString *)path error:(NSString **)errorOut;
- (NSUInteger)importLegacyGrrPlistData:(NSData *)data error:(NSString **)errorOut;

@end
