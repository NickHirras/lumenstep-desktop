// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Modernized GNUstep Grr Feed & Article Models + Offline Store
#import "LRModels.h"
#import "LRHTMLRenderer.h"
#include <stdlib.h>
#import "../kit/LumenCheckpoint.inc"
#include <sys/stat.h>
#include <sys/file.h>

static NSString *lrTrim(NSString *s) {
    if (![s isKindOfClass:[NSString class]]) return @"";
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *lrMakeId(NSString *seed) {
    if (![seed length]) seed = @"item";
    unsigned long long h = 1469598103934665603ULL;
    NSData *d = [seed dataUsingEncoding:NSUTF8StringEncoding];
    const unsigned char *bytes = (const unsigned char *)[d bytes];
    NSUInteger len = [d length];
    for (NSUInteger i = 0; i < len; i++) {
        h ^= (unsigned long long)bytes[i];
        h *= 1099511628211ULL;
    }
    return [NSString stringWithFormat:@"lr-%016llx", h];
}

static NSInteger lrCompareArticlesByDate(id a, id b, void *ctx) {
    (void)ctx;
    return [[b publishedAt] compare:[a publishedAt]];
}

// ============================================================================
// LRArticle
// ============================================================================

@implementation LRArticle

- (id)initWithId:(NSString *)aid
          feedId:(NSString *)fid
           title:(NSString *)aTitle
            link:(NSString *)aLink
          author:(NSString *)anAuthor
         summary:(NSString *)aSummary
     contentHTML:(NSString *)html
     publishedAt:(NSDate *)date {
    self = [super init];
    if (!self) return nil;
    NSString *cleanTitle = lrTrim(aTitle);
    if (![cleanTitle length]) cleanTitle = @"Untitled Article";
    NSString *cleanLink = lrTrim(aLink);
    if (![LRStore isSafeWebURL:cleanLink]) cleanLink = @"";
    NSString *cleanId = lrTrim(aid);
    if (![cleanId length]) {
        cleanId = lrMakeId([NSString stringWithFormat:@"%@|%@|%@", fid ?: @"", cleanLink, cleanTitle]);
    }
    articleId = [cleanId copy];
    feedId = [fid copy];
    title = [cleanTitle copy];
    link = [cleanLink copy];
    author = [lrTrim(anAuthor) copy];
    summary = [lrTrim(aSummary) copy];
    contentHTML = [html isKindOfClass:[NSString class]] ? [html copy] : nil;
    publishedAt = [(date ?: [NSDate date]) retain];
    read = NO;
    favorite = NO;
    undated = !date;
    categories = [[NSArray alloc] init];
    return self;
}

- (id)initWithDictionary:(NSDictionary *)dict defaultFeedId:(NSString *)fid {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    NSString *aid = [dict objectForKey:@"articleId"];
    NSString *f = fid ?: [dict objectForKey:@"feedId"];
    NSString *t = [dict objectForKey:@"title"] ?: [dict objectForKey:@"Headline"];
    NSString *l = [dict objectForKey:@"link"] ?: [dict objectForKey:@"URL"];
    NSString *au = [dict objectForKey:@"author"] ?: @"";
    NSString *sum = [dict objectForKey:@"summary"] ?: @"";
    NSString *html = [dict objectForKey:@"contentHTML"] ?: [dict objectForKey:@"Description"] ?: sum;
    id rawDate = [dict objectForKey:@"publishedAt"] ?: [dict objectForKey:@"Date"];
    NSDate *date = nil;
    if ([rawDate isKindOfClass:[NSDate class]]) {
        date = (NSDate *)rawDate;
    } else if ([rawDate isKindOfClass:[NSNumber class]]) {
        date = [NSDate dateWithTimeIntervalSince1970:[rawDate doubleValue]];
    }
    self = [self initWithId:aid feedId:f title:t link:l author:au summary:sum contentHTML:html publishedAt:date];
    if (!self) return nil;
    id rObj = [dict objectForKey:@"read"] ?: [dict objectForKey:@"Read"];
    if ([rObj respondsToSelector:@selector(boolValue)]) read = [rObj boolValue];
    id favObj = [dict objectForKey:@"favorite"];
    if ([favObj respondsToSelector:@selector(boolValue)]) favorite = [favObj boolValue];
    else {
        id ratingObj = [dict objectForKey:@"Rating"];
        if ([ratingObj respondsToSelector:@selector(intValue)] && [ratingObj intValue] >= 4) favorite = YES;
    }
    NSArray *cats = [dict objectForKey:@"categories"];
    if ([cats isKindOfClass:[NSArray class]]) {
        [categories release];
        categories = [cats copy];
    }
    return self;
}

- (void)dealloc {
    [articleId release];
    [feedId release];
    [title release];
    [link release];
    [author release];
    [summary release];
    [contentHTML release];
    [plainText release];
    [publishedAt release];
    [categories release];
    [super dealloc];
}

- (NSDictionary *)toDictionary {
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithCapacity:12];
    [d setObject:articleId ?: @"" forKey:@"articleId"];
    [d setObject:feedId ?: @"" forKey:@"feedId"];
    [d setObject:title ?: @"" forKey:@"title"];
    [d setObject:link ?: @"" forKey:@"link"];
    [d setObject:author ?: @"" forKey:@"author"];
    [d setObject:summary ?: @"" forKey:@"summary"];
    [d setObject:contentHTML ?: @"" forKey:@"contentHTML"];
    [d setObject:[NSNumber numberWithDouble:[publishedAt timeIntervalSince1970]] forKey:@"publishedAt"];
    [d setObject:[NSNumber numberWithBool:read] forKey:@"read"];
    [d setObject:[NSNumber numberWithBool:favorite] forKey:@"favorite"];
    [d setObject:categories ?: [NSArray array] forKey:@"categories"];
    return d;
}

- (void)refreshPlainTextAndReadingTime {
    NSString *source = [contentHTML length] ? contentHTML : summary;
    NSString *pt = [LRHTMLRenderer plainTextFromHTML:source ?: @""];
    [plainText release];
    plainText = [pt copy];
    NSUInteger words = 0;
    BOOL inWord = NO;
    NSUInteger len = [plainText length];
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = [plainText characterAtIndex:i];
        BOOL ws = (c == ' ' || c == '\n' || c == '\t' || c == '\r');
        if (!ws && !inWord) {
            words++;
            inWord = YES;
        } else if (ws) {
            inWord = NO;
        }
    }
    readingMinutes = (NSInteger)((words + 199) / 200);
    if (readingMinutes < 1) readingMinutes = 1;
}

- (void)preserveUserStateFrom:(LRArticle *)existing {
    if (!existing) return;
    read = [existing isRead];
    favorite = [existing isFavorite];
    // Without a date of its own it must not become today's news at each refresh.
    if (undated) [self setPublishedAt:[existing publishedAt]];
}

- (NSString *)rowKey {
    return [NSString stringWithFormat:@"%lu:%@%@", (unsigned long)[feedId length], feedId, articleId];
}
- (NSString *)articleId { return articleId; }
- (NSString *)feedId { return feedId; }
- (void)setFeedId:(NSString *)fid { if (feedId != fid) { [feedId release]; feedId = [fid copy]; } }
- (NSString *)title { return title; }
- (void)setTitle:(NSString *)t { [title release]; title = [lrTrim(t) copy]; }
- (NSString *)link { return link; }
- (void)setLink:(NSString *)u {
    NSString *clean = lrTrim(u);
    if (![LRStore isSafeWebURL:clean]) clean = @"";
    [link release];
    link = [clean copy];
}
- (NSString *)author { return author; }
- (void)setAuthor:(NSString *)a { [author release]; author = [lrTrim(a) copy]; }
- (NSString *)summary { return summary; }
- (void)setSummary:(NSString *)s { [summary release]; summary = [lrTrim(s) copy]; }
- (NSString *)contentHTML { return contentHTML; }
- (void)setContentHTML:(NSString *)html {
    [contentHTML release];
    contentHTML = [html isKindOfClass:[NSString class]] ? [html copy] : nil;
    [plainText release];
    plainText = nil;
}
- (BOOL)hasPlainText { return plainText != nil; }
- (NSString *)plainText {
    if (!plainText) [self refreshPlainTextAndReadingTime];
    return plainText;
}
- (NSDate *)publishedAt { return publishedAt; }
- (void)setPublishedAt:(NSDate *)d {
    if (!d) return;
    [publishedAt release];
    publishedAt = [d retain];
}
- (BOOL)isRead { return read; }
- (void)setRead:(BOOL)flag { read = flag; }
- (BOOL)isFavorite { return favorite; }
- (void)setFavorite:(BOOL)flag { favorite = flag; }
- (NSInteger)readingMinutes {
    if (!plainText) [self refreshPlainTextAndReadingTime];
    return readingMinutes;
}
- (NSArray *)categories { return categories; }
- (void)setCategories:(NSArray *)cats {
    [categories release];
    categories = [(cats ?: [NSArray array]) copy];
}

@end

// ============================================================================
// LRFeed
// ============================================================================

@implementation LRFeed

- (id)initWithId:(NSString *)fid
           title:(NSString *)aTitle
         feedURL:(NSString *)url
      folderName:(NSString *)folder {
    self = [super init];
    if (!self) return nil;
    NSString *cleanURL = lrTrim(url);
    NSString *cleanTitle = lrTrim(aTitle);
    if (![cleanTitle length]) {
        NSURL *u = [NSURL URLWithString:cleanURL];
        cleanTitle = [[u host] length] ? [u host] : cleanURL;
    }
    if (![cleanTitle length]) cleanTitle = @"Untitled Feed";
    feedId = [( [fid length] ? fid : lrMakeId(cleanURL) ) copy];
    title = [cleanTitle copy];
    subtitle = [@"" copy];
    feedURL = [cleanURL copy];
    siteURL = [@"" copy];
    NSString *cleanFolder = lrTrim(folder);
    folderName = [([cleanFolder length] ? cleanFolder : @"Subscriptions") copy];
    accentHex = [LRStore accentColorForSeed:title];
    articles = [[NSMutableArray alloc] init];
    return self;
}

- (id)initWithDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    self = [self initWithId:[dict objectForKey:@"feedId"]
                      title:[dict objectForKey:@"title"]
                    feedURL:[dict objectForKey:@"feedURL"]
                 folderName:[dict objectForKey:@"folderName"]];
    if (!self) return nil;
    if ([dict objectForKey:@"subtitle"]) [self setSubtitle:[dict objectForKey:@"subtitle"]];
    if ([dict objectForKey:@"siteURL"]) [self setSiteURL:[dict objectForKey:@"siteURL"]];
    if ([dict objectForKey:@"accentHex"]) accentHex = [[dict objectForKey:@"accentHex"] intValue];
    if ([dict objectForKey:@"etag"]) [self setEtag:[dict objectForKey:@"etag"]];
    if ([dict objectForKey:@"lastModified"]) [self setLastModified:[dict objectForKey:@"lastModified"]];
    if ([dict objectForKey:@"lastError"]) [self setLastError:[dict objectForKey:@"lastError"]];
    customTitle = [[dict objectForKey:@"customTitle"] boolValue];
    if ([dict objectForKey:@"demoOnly"]) demoOnly = [[dict objectForKey:@"demoOnly"] boolValue];
    id lf = [dict objectForKey:@"lastFetchedAt"];
    if ([lf isKindOfClass:[NSNumber class]] && [lf doubleValue] > 0) {
        [self setLastFetchedAt:[NSDate dateWithTimeIntervalSince1970:[lf doubleValue]]];
    }
    NSArray *rawArts = [dict objectForKey:@"articles"];
    if ([rawArts isKindOfClass:[NSArray class]]) {
        for (NSDictionary *ad in rawArts) {
            LRArticle *art = [[[LRArticle alloc] initWithDictionary:ad defaultFeedId:feedId] autorelease];
            if (art) [articles addObject:art];
        }
    }
    return self;
}

- (void)dealloc {
    [feedId release];
    [title release];
    [subtitle release];
    [feedURL release];
    [siteURL release];
    [folderName release];
    [lastFetchedAt release];
    [lastError release];
    [etag release];
    [lastModified release];
    [articles release];
    [super dealloc];
}

- (NSDictionary *)toDictionary {
    NSMutableArray *artDicts = [NSMutableArray arrayWithCapacity:[articles count]];
    for (LRArticle *a in articles) {
        [artDicts addObject:[a toDictionary]];
    }
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithCapacity:13];
    [d setObject:feedId ?: @"" forKey:@"feedId"];
    [d setObject:title ?: @"" forKey:@"title"];
    [d setObject:subtitle ?: @"" forKey:@"subtitle"];
    [d setObject:feedURL ?: @"" forKey:@"feedURL"];
    [d setObject:siteURL ?: @"" forKey:@"siteURL"];
    [d setObject:folderName ?: @"Subscriptions" forKey:@"folderName"];
    [d setObject:[NSNumber numberWithInt:accentHex] forKey:@"accentHex"];
    [d setObject:[NSNumber numberWithBool:customTitle] forKey:@"customTitle"];
    [d setObject:[NSNumber numberWithBool:demoOnly] forKey:@"demoOnly"];
    if (lastFetchedAt) [d setObject:[NSNumber numberWithDouble:[lastFetchedAt timeIntervalSince1970]] forKey:@"lastFetchedAt"];
    if (lastError) [d setObject:lastError forKey:@"lastError"];
    if (etag) [d setObject:etag forKey:@"etag"];
    if (lastModified) [d setObject:lastModified forKey:@"lastModified"];
    [d setObject:artDicts forKey:@"articles"];
    return d;
}

- (NSString *)monogram {
    NSArray *words = [[title uppercaseString] componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableString *out = [NSMutableString string];
    for (NSString *w in words) {
        for (NSUInteger i = 0; i < [w length]; i++) {
            unichar c = [w characterAtIndex:i];
            if ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) {
                [out appendFormat:@"%C", c];
                break;
            }
        }
        if ([out length] >= 2) break;
    }
    if (![out length]) return @"RF";
    return out;
}

- (NSUInteger)unreadCount {
    NSUInteger count = 0;
    for (LRArticle *a in articles) {
        if (![a isRead]) count++;
    }
    return count;
}

- (NSUInteger)favoriteCount {
    NSUInteger count = 0;
    for (LRArticle *a in articles) {
        if ([a isFavorite]) count++;
    }
    return count;
}

- (NSUInteger)mergeArticles:(NSArray *)incoming {
    NSMutableDictionary *existingById = [NSMutableDictionary dictionaryWithCapacity:[articles count]];
    for (LRArticle *a in articles) {
        [existingById setObject:a forKey:[a articleId]];
    }
    NSUInteger added = 0;
    for (LRArticle *inc in incoming) {
        [inc setFeedId:feedId];
        LRArticle *prev = [existingById objectForKey:[inc articleId]];
        if (prev) {
            [inc preserveUserStateFrom:prev];
            NSUInteger idx = [articles indexOfObjectIdenticalTo:prev];
            if (idx != NSNotFound) {
                [articles replaceObjectAtIndex:idx withObject:inc];
            }
        } else {
            [articles addObject:inc];
            added++;
        }
        [existingById setObject:inc forKey:[inc articleId]];
    }
    // Keep newest articles first and cap per-feed cache to 250 items (always keeping favorites).
    [articles sortUsingFunction:lrCompareArticlesByDate context:NULL];
    while ([articles count] > 250) {
        NSInteger dropIdx = -1;
        for (NSInteger i = (NSInteger)[articles count] - 1; i >= 0; i--) {
            if (![[articles objectAtIndex:(NSUInteger)i] isFavorite]) {
                dropIdx = i;
                break;
            }
        }
        if (dropIdx < 0) break;
        [articles removeObjectAtIndex:(NSUInteger)dropIdx];
    }
    return added;
}

- (NSString *)feedId { return feedId; }
- (NSString *)title { return title; }
- (void)setTitle:(NSString *)t {
    NSString *clean = lrTrim(t);
    if (![clean length]) return;
    [title release];
    title = [clean copy];
}
- (NSString *)subtitle { return subtitle; }
- (void)setSubtitle:(NSString *)s { [subtitle release]; subtitle = [lrTrim(s) copy]; }
- (NSString *)feedURL { return feedURL; }
- (void)setFeedURL:(NSString *)u { [feedURL release]; feedURL = [lrTrim(u) copy]; }
- (NSString *)siteURL { return siteURL; }
- (void)setSiteURL:(NSString *)u {
    NSString *clean = lrTrim(u);
    if (![LRStore isSafeWebURL:clean]) clean = @"";
    [siteURL release];
    siteURL = [clean copy];
}
- (NSString *)folderName { return folderName; }
- (void)setFolderName:(NSString *)f {
    NSString *clean = lrTrim(f);
    if (![clean length]) clean = @"Subscriptions";
    [folderName release];
    folderName = [clean copy];
}
- (int)accentHex { return accentHex; }
- (void)setAccentHex:(int)hex { accentHex = hex; }
- (NSDate *)lastFetchedAt { return lastFetchedAt; }
- (void)setLastFetchedAt:(NSDate *)d { [lastFetchedAt release]; lastFetchedAt = [d retain]; }
- (NSString *)lastError { return lastError; }
- (void)setLastError:(NSString *)err { [lastError release]; lastError = [err copy]; }
- (NSString *)etag { return etag; }
- (void)setEtag:(NSString *)e { [etag release]; etag = [e copy]; }
- (NSString *)lastModified { return lastModified; }
- (void)setLastModified:(NSString *)lm { [lastModified release]; lastModified = [lm copy]; }
- (BOOL)isFetching { return fetching; }
- (void)setFetching:(BOOL)f { fetching = f; }
- (BOOL)hasCustomTitle { return customTitle; }
- (void)setCustomTitle:(BOOL)value { customTitle = value; }
- (BOOL)isDemoOnly { return demoOnly; }
- (void)setDemoOnly:(BOOL)d { demoOnly = d; }
- (NSMutableArray *)articles { return articles; }

@end

// ============================================================================
// LRStore
// ============================================================================

@implementation LRStore

+ (NSString *)defaultStoragePath {
    const char *overrideDir = getenv("LUMEN_READER_DATA_DIR");
    NSString *baseDir = nil;
    if (overrideDir && overrideDir[0]) {
        baseDir = [NSString stringWithUTF8String:overrideDir];
    } else {
        baseDir = [NSHomeDirectory() stringByAppendingPathComponent:@"GNUstep/Library/LumenReader"];
    }
    return [baseDir stringByAppendingPathComponent:@"Library.plist"];
}

+ (int)accentColorForSeed:(NSString *)seed {
    static const int palette[] = {
        0x2266e3, // Lumen Blue
        0x1a8255, // Pine Green
        0x7c3aed, // Editorial Violet
        0xc2410c, // Terracotta
        0x0f766e, // Deep Teal
        0xb45309, // Warm Amber
        0xbe185d, // Berry Rose
        0x1d4ed8  // Cobalt
    };
    unsigned int h = 2166136261u;
    NSUInteger len = [seed length];
    for (NSUInteger i = 0; i < len; i++) {
        h ^= (unsigned int)[seed characterAtIndex:i];
        h *= 16777619u;
    }
    return palette[h % (sizeof(palette) / sizeof(palette[0]))];
}

+ (NSString *)webURLFromTyped:(NSString *)typed {
    NSString *text = lrTrim(typed), *lower = [text lowercaseString];
    if ([lower hasPrefix:@"feed:"]) {
        text = [text substringFromIndex:5];
        if ([text hasPrefix:@"//"]) text = [text substringFromIndex:2];
        lower = [text lowercaseString];
    }
    if (![lower hasPrefix:@"http://"] && ![lower hasPrefix:@"https://"]) {
        // "example.org/feed", but neither "news" nor "file:/etc/hosts".
        NSString *host = [[[text componentsSeparatedByString:@"/"] firstObject] lowercaseString];
        NSRange colon = [host rangeOfString:@":"];
        if (colon.location != NSNotFound) {
            if (![[host substringFromIndex:NSMaxRange(colon)] intValue]) return nil;
            host = [host substringToIndex:colon.location];
        }
        if ([host rangeOfString:@"."].location == NSNotFound || [host hasPrefix:@"."] || [host hasSuffix:@"."]) return nil;
        text = [@"https://" stringByAppendingString:text];
    }
    return [self isSafeWebURL:text] ? text : nil;
}

+ (BOOL)isSafeWebURL:(NSString *)urlString {
    NSString *trimmed = lrTrim(urlString);
    if (![trimmed length] || [trimmed length] > 2048) return NO;
    // Reject ASCII control chars or whitespace inside URL
    for (NSUInteger i = 0; i < [trimmed length]; i++) {
        unichar c = [trimmed characterAtIndex:i];
        if (c < 0x21 || c == 0x7f) return NO;
    }
    NSURL *url = [NSURL URLWithString:trimmed];
    if (!url) return NO;
    NSString *scheme = [[url scheme] lowercaseString];
    if (!([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"])) return NO;
    if (![[url host] length] || [url user] || [url password]) return NO;
    return YES;
}

- (id)initWithStoragePath:(NSString *)path {
    self = [super init];
    if (!self) return nil;
    feeds = [[NSMutableArray alloc] init];
    removed = [NSMutableArray new];
    writerLock = -1;
    storagePath = [([path length] ? path : [LRStore defaultStoragePath]) copy];
    return self;
}

- (void)dealloc {
    [feeds release];
    [removed release];
    if (writerLock >= 0) close(writerLock);
    [storagePath release];
    [super dealloc];
}

- (NSString *)storagePath { return storagePath; }

// Lock a stable sibling. The library inode changes on every checkpoint.
- (BOOL)claimLibrary {
    if (writerLock >= 0) return YES;
    NSString *dir = [storagePath stringByDeletingLastPathComponent];
    NSDictionary *permissions = [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700] forKey:NSFilePosixPermissions];
    if (![[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES
        attributes:permissions error:NULL]) return NO;
    NSString *path = [storagePath stringByAppendingString:@".lock"];
    int fd = open([path fileSystemRepresentation],O_CLOEXEC|O_NOFOLLOW|O_CREAT|O_RDWR,0600);
    if (fd < 0) return NO;
    if (flock(fd,LOCK_EX|LOCK_NB)) { close(fd); return NO; }
    writerLock = fd;
    return YES;
}
- (BOOL)libraryUnreadable { return libraryUnreadable; }
- (BOOL)takesLongToRead {
    struct stat info;
    return !stat([storagePath fileSystemRepresentation], &info) && info.st_size > (8 << 20);
}
- (void)beginReading { libraryUnreadable = YES; }
- (void)adoptLibrary:(LRStore *)other {
    [feeds setArray:other->feeds];
    [removed setArray:other->removed];
    libraryUnreadable = other->libraryUnreadable;
}
- (BOOL)decodeFeeds:(NSArray *)rows into:(NSMutableArray *)target {
    if (![rows isKindOfClass:[NSArray class]]) return NO;
    NSMutableSet *ids = [NSMutableSet set];
    for (NSDictionary *row in rows) {
        if (![row isKindOfClass:[NSDictionary class]] ||
            ![[row objectForKey:@"feedId"] isKindOfClass:[NSString class]] ||
            ![[row objectForKey:@"feedId"] length] ||
            ![[row objectForKey:@"feedURL"] isKindOfClass:[NSString class]] ||
            ![[row objectForKey:@"articles"] isKindOfClass:[NSArray class]]) return NO;
        LRFeed *feed = [[[LRFeed alloc] initWithDictionary:row] autorelease];
        if ([ids containsObject:[feed feedId]] ||
            [[feed articles] count] != [[row objectForKey:@"articles"] count]) return NO;
        [ids addObject:[feed feedId]];
        NSMutableSet *keys = [NSMutableSet set];
        for (LRArticle *article in [feed articles]) {
            if ([keys containsObject:[article articleId]]) return NO;
            [keys addObject:[article articleId]];
        }
        [target addObject:feed];
    }
    return YES;
}

- (BOOL)loadOrSeedDemo {
    [feeds removeAllObjects];
    [removed removeAllObjects];
    struct stat info;
    int exists = lstat([storagePath fileSystemRepresentation], &info);
    if (exists < 0 && errno == ENOENT) {
        if (!getenv("LUMEN_PERSONAL")) [self seedDemoLibrary];
        [self saveToDisk:NULL];
        return NO;
    }
    libraryUnreadable = YES;
    if (exists < 0 || !S_ISREG(info.st_mode) || info.st_nlink != 1) return NO;
    @try {
        NSData *data = [NSData dataWithContentsOfFile:storagePath];
        NSDictionary *root = [NSPropertyListSerialization propertyListWithData:data
            options:NSPropertyListImmutable format:NULL error:NULL];
        if ([[root objectForKey:@"schemaVersion"] integerValue] == 1 &&
            [[root objectForKey:@"application"] isEqual:@"LumenReader"] &&
            [self decodeFeeds:[root objectForKey:@"feeds"] into:feeds] &&
            [self decodeFeeds:[root objectForKey:@"removed"] ?: [NSArray array] into:removed]) {
            libraryUnreadable = NO;
            return YES;
        }
    } @catch (NSException *exception) {
        // An invalid nested record must never allow a partial rewrite.
    }
    [feeds removeAllObjects];
    [removed removeAllObjects];
    return NO;
}

- (NSDictionary *)snapshot {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInt:1], @"schemaVersion",
        @"LumenReader", @"application",
        [feeds valueForKey:@"toDictionary"], @"feeds", [removed valueForKey:@"toDictionary"], @"removed",
        nil];
}

+ (BOOL)writeSnapshot:(NSDictionary *)root toPath:(NSString *)path {
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:root
        format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
    return data && LMWriteCheckpoint(data, path);
}

- (BOOL)saveToDisk:(NSString **)errorOut {
    if (!libraryUnreadable && [LRStore writeSnapshot:[self snapshot] toPath:storagePath]) return YES;
    if (errorOut) *errorOut = libraryUnreadable ? @"The library could not be read, so nothing is saved over it."
        : @"The library could not be saved. Check that there is space left.";
    return NO;
}

- (void)seedDemoLibrary {
    [feeds removeAllObjects];
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];

    // 1. LumenStep Dispatch
    LRFeed *f1 = [[[LRFeed alloc] initWithId:@"demo-lumenstep"
                                       title:@"LumenStep Dispatch"
                                     feedURL:@"https://lumenstep.example.org/feed.xml"
                                  folderName:@"LumenStep Dispatch"] autorelease];
    [f1 setSubtitle:@"Engineering notes on native Wayland GNUstep applications"];
    [f1 setSiteURL:@"https://lumenstep.example.org"];
    [f1 setAccentHex:0x2266e3];
    [f1 setDemoOnly:YES];
    [f1 setLastFetchedAt:[NSDate dateWithTimeIntervalSince1970:now - 1800]];

    LRArticle *a1 = [[[LRArticle alloc] initWithId:@"demo-ls-1"
                                            feedId:[f1 feedId]
                                             title:@"Modernizing GNUstep Grr for Native Wayland"
                                              link:@"https://lumenstep.example.org/posts/lumen-reader-wayland"
                                            author:@"LumenStep UI Team"
                                           summary:@"How Lumen Reader brings Grr's lightweight feed reading ethos to LumenKit, unified headers, DBusMenu, and hardened XML parsing."
                                       contentHTML:
        @"<p><strong>Lumen Reader</strong> reimagines the classic GNUstep <em>Grr</em> RSS aggregator for modern Wayland desktops without giving up native AppKit responsiveness or offline ownership.</p>"
        @"<h2>Why native typography matters</h2>"
        @"<p>Syndicated articles should read like a well-set journal, not an ad-heavy browser tab. Instead of embedding a heavyweight web engine, Lumen Reader evolves Grr&rsquo;s non-executing tolerant HTML renderer into a structured <code>NSAttributedString</code> pipeline.</p>"
        @"<blockquote>&ldquo;Fast startup, calm typography, and zero script execution keep reading focused and predictable.&rdquo;</blockquote>"
        @"<h3>Key improvements over classic Grr</h3>"
        @"<ul>"
        @"<li><strong>Unified Wayland chrome:</strong> Integrates with <code>LumenHeader</code> and <code>LumenMenus</code> so commands appear cleanly in the top panel.</li>"
        @"<li><strong>Hardened feed &amp; OPML parsing:</strong> Blocks XML External Entities (XXE) and DTD expansion before any feed document is accepted.</li>"
        @"<li><strong>Distraction-free Reading Mode:</strong> Collapses the sidebar and list into a centered editorial column with Light, Sepia, and Dark themes.</li>"
        @"<li><strong>Real async updates:</strong> Conditional <code>ETag</code> and <code>Last-Modified</code> HTTP/HTTPS fetches keep feeds current without freezing scrolling.</li>"
        @"</ul>"
        @"<p>Explore the <a href=\"https://lumenstep.example.org/docs/reader\">Lumen Reader architecture guide</a> or press <code>Ctrl+Shift+R</code> to enter Reading Mode immediately.</p>"
                                       publishedAt:[NSDate dateWithTimeIntervalSince1970:now - 2400]] autorelease];
    [a1 setFavorite:YES];

    LRArticle *a2 = [[[LRArticle alloc] initWithId:@"demo-ls-2"
                                            feedId:[f1 feedId]
                                             title:@"Unified Header Bars and Global Menus on labwc"
                                              link:@"https://lumenstep.example.org/posts/unified-headers"
                                            author:@"Elena Vance"
                                           summary:@"Coordinating custom client-side titlebars, hit-tested toolbar controls, and KDE AppMenu export in GNUstep apps."
                                       contentHTML:
        @"<p>When a GNUstep application runs inside the LumenStep Wayland session, <code>LumenHeader.bundle</code> attaches the unified 48-unit header and drag-to-move semantics directly onto the root view.</p>"
        @"<p>App controls added above the header remain interactive while open header whitespace stays draggable.</p>"
        @"<pre>if (LMHeaderClass()) {\n    [LMHeaderClass() attachTo:surface title:@\"Reader\"];\n}</pre>"
        @"<p>Meanwhile, <code>LumenMenus.bundle</code> mirrors <code>[NSApp mainMenu]</code> over <code>DBusMenu</code> so every shortcut stays discoverable in the desktop panel.</p>"
                                       publishedAt:[NSDate dateWithTimeIntervalSince1970:now - 14400]] autorelease];

    [f1 mergeArticles:[NSArray arrayWithObjects:a1, a2, nil]];
    [feeds addObject:f1];

    // 2. GNUstep & Free Software
    LRFeed *f2 = [[[LRFeed alloc] initWithId:@"demo-gnustep"
                                       title:@"GNUstep Weekly"
                                     feedURL:@"https://gnustep.example.org/atom.xml"
                                  folderName:@"Technology & Open Source"] autorelease];
    [f2 setSubtitle:@"Foundation, AppKit, and GAP desktop news"];
    [f2 setSiteURL:@"https://www.gnustep.org"];
    [f2 setAccentHex:0x1a8255];
    [f2 setDemoOnly:YES];
    [f2 setLastFetchedAt:[NSDate dateWithTimeIntervalSince1970:now - 3600]];

    LRArticle *a3 = [[[LRArticle alloc] initWithId:@"demo-gs-1"
                                            feedId:[f2 feedId]
                                             title:@"Cairo Text Layout and Font Metrics on Linux"
                                              link:@"https://www.gnustep.org/news/cairo-typography"
                                            author:@"Marcus Lindholm"
                                           summary:@"Tips for crisp Inter and DejaVu Serif rendering in GNUstep GUI 0.32 without clipped glyph tails."
                                       contentHTML:
        @"<p>GNUstep GUI 0.32 pairs cleanly with Cairo and Fontconfig on Debian Trixie. Measuring label widths explicitly with <code>NSLineBreakByWordWrapping</code> and generous line spacing dramatically improves long-form readability.</p>"
        @"<h3>Practical rules for AppKit readers</h3>"
        @"<ol>"
        @"<li>Keep body text between 14pt and 18pt with 5&ndash;7pt extra line spacing.</li>"
        @"<li>Constrain reading width to 640&ndash;720pt so the eye returns effortlessly to the next line.</li>"
        @"<li>Always decode named and numeric HTML entities cleanly before building attributed runs.</li>"
        @"</ol>"
                                       publishedAt:[NSDate dateWithTimeIntervalSince1970:now - 9000]] autorelease];

    LRArticle *a4 = [[[LRArticle alloc] initWithId:@"demo-gs-2"
                                            feedId:[f2 feedId]
                                             title:@"Migrating Subscriptions from Classic Grr and OPML"
                                              link:@"https://www.gnustep.org/news/opml-migration"
                                            author:@"Riccardo & Contributors"
                                           summary:@"Bringing existing RSS/Atom subscription lists into modern readers with OPML 2.0 round-trip fidelity."
                                       contentHTML:
        @"<p>OPML remains the simplest open interchange format for feed subscriptions. Exporting your sidebar preserves folder structure, titles, and canonical XML feed URLs in a portable UTF-8 document.</p>"
        @"<p>Lumen Reader also supports importing legacy Grr <code>Database.plist</code> archives so long-time GNUstep users keep their reading history intact.</p>"
                                       publishedAt:[NSDate dateWithTimeIntervalSince1970:now - 46800]] autorelease];
    [a4 setRead:YES];

    [f2 mergeArticles:[NSArray arrayWithObjects:a3, a4, nil]];
    [feeds addObject:f2];

    // 3. Systems & Security Journal
    LRFeed *f3 = [[[LRFeed alloc] initWithId:@"demo-security"
                                       title:@"Systems & Security Notes"
                                     feedURL:@"https://syssec.example.org/rss.xml"
                                  folderName:@"Technology & Open Source"] autorelease];
    [f3 setSubtitle:@"Defensive parsing, sandboxing, and protocol hardening"];
    [f3 setSiteURL:@"https://syssec.example.org"];
    [f3 setAccentHex:0xbe185d];
    [f3 setDemoOnly:YES];
    [f3 setLastFetchedAt:[NSDate dateWithTimeIntervalSince1970:now - 5400]];

    LRArticle *a5 = [[[LRArticle alloc] initWithId:@"demo-sec-1"
                                            feedId:[f3 feedId]
                                             title:@"Why Feed Readers Must Reject XML External Entities"
                                              link:@"https://syssec.example.org/articles/xxe-in-aggregators"
                                            author:@"Nadia Kovács"
                                           summary:@"Untrusted RSS and OPML documents are a classic XXE and Billion Laughs vector when XML parsers resolve DTDs."
                                       contentHTML:
        @"<p>RSS, Atom, and OPML files arrive from arbitrary third-party servers across the open internet. A single crafted <code>&lt;!DOCTYPE&gt;</code> declaration with an external <code>SYSTEM &quot;file:///etc/passwd&quot;</code> entity can leak local files if the parser resolves external entities.</p>"
        @"<blockquote>Defense in depth means rejecting DTD/ENTITY declarations upfront <em>and</em> disabling external entity resolution inside the XML parser itself.</blockquote>"
        @"<p>Similarly, HTML summaries inside feed items must never execute scripts, load remote tracking iframes, or permit <code>javascript:</code> links. Pure native text rendering eliminates an entire class of browser-engine vulnerabilities.</p>"
                                       publishedAt:[NSDate dateWithTimeIntervalSince1970:now - 18000]] autorelease];
    [a5 setFavorite:YES];

    LRArticle *a6 = [[[LRArticle alloc] initWithId:@"demo-sec-2"
                                            feedId:[f3 feedId]
                                             title:@"Safe Redirect Policies for Background HTTP Clients"
                                              link:@"https://syssec.example.org/articles/http-redirect-hygiene"
                                            author:@"Devon Patel"
                                           summary:@"Enforcing protocol allowlists, payload size ceilings, and timeouts when fetching syndicated XML."
                                       contentHTML:
        @"<p>Even when an initial subscription URL is validated as <code>https://</code>, an HTTP <code>302 Found</code> redirect can attempt to pivot to <code>file://</code> or an infinite redirect loop.</p>"
        @"<p>Locking down allowed protocols on redirects (<code>--proto =http,https --proto-redir =http,https</code>) alongside strict connect timeouts and a 4 MiB response ceiling keeps background updates predictable.</p>"
                                       publishedAt:[NSDate dateWithTimeIntervalSince1970:now - 86400]] autorelease];

    [f3 mergeArticles:[NSArray arrayWithObjects:a5, a6, nil]];
    [feeds addObject:f3];

    // 4. Design & Typography
    LRFeed *f4 = [[[LRFeed alloc] initWithId:@"demo-typography"
                                       title:@"Grid & Glyph"
                                     feedURL:@"https://gridandglyph.example.org/feed.atom"
                                  folderName:@"Design & Typography"] autorelease];
    [f4 setSubtitle:@"Editorial systems, readable measures, and desktop craft"];
    [f4 setSiteURL:@"https://gridandglyph.example.org"];
    [f4 setAccentHex:0x7c3aed];
    [f4 setDemoOnly:YES];
    [f4 setLastFetchedAt:[NSDate dateWithTimeIntervalSince1970:now - 7200]];

    LRArticle *a7 = [[[LRArticle alloc] initWithId:@"demo-typ-1"
                                            feedId:[f4 feedId]
                                             title:@"Designing Calm Three-Pane Reading Interfaces"
                                              link:@"https://gridandglyph.example.org/calm-three-pane"
                                            author:@"Clara Osei"
                                           summary:@"Balancing information density in sidebars with generous whitespace in the reading column."
                                       contentHTML:
        @"<p>Great desktop readers solve two opposite tasks at once: <strong>triage</strong> and <strong>immersion</strong>. Triage requires scannable unread counts, crisp hierarchy, and instant keyboard navigation. Immersion demands the exact opposite—quiet margins and zero competing chrome.</p>"
        @"<h2>Visual hierarchy without heavy borders</h2>"
        @"<p>Soft tonal shifts between the subscription rail (<code>#f2f5fb</code>), article list (<code>#fafbfe</code>), and reading paper (<code>#ffffff</code>) separate panes naturally while keeping 1px hairline dividers whisper-quiet.</p>"
        @"<p>Try toggling <strong>Warm Sepia</strong> or <strong>Slate Dark</strong> in the reader toolbar to see how contrast adapts for evening reading.</p>"
                                       publishedAt:[NSDate dateWithTimeIntervalSince1970:now - 28800]] autorelease];

    LRArticle *a8 = [[[LRArticle alloc] initWithId:@"demo-typ-2"
                                            feedId:[f4 feedId]
                                             title:@"Micro-Typography: Dashes, Quotes, and Measure"
                                              link:@"https://gridandglyph.example.org/micro-typography"
                                            author:@"Soren Holm"
                                           summary:@"Small typographic details—proper em-dashes, smart quotes, and balanced line heights—make technical prose effortless."
                                       contentHTML:
        @"<p>When an HTML entity table decodes <code>&amp;mdash;</code> (&mdash;), <code>&amp;ldquo;</code> (&ldquo;), and <code>&amp;hellip;</code> (&hellip;) faithfully, plain feeds immediately feel like typeset publications.</p>"
        @"<p>Paired with a 65-character measure and optional serif body font, even dense release notes become pleasant to read end to end.</p>"
                                       publishedAt:[NSDate dateWithTimeIntervalSince1970:now - 129600]] autorelease];
    [a8 setRead:YES];

    [f4 mergeArticles:[NSArray arrayWithObjects:a7, a8, nil]];
    [feeds addObject:f4];

    // 5. Science & Field Notes
    LRFeed *f5 = [[[LRFeed alloc] initWithId:@"demo-fieldnotes"
                                       title:@"Field Notes & Sky"
                                     feedURL:@"https://fieldnotes.example.org/rss2.xml"
                                  folderName:@"Science & Field Notes"] autorelease];
    [f5 setSubtitle:@"Observational astronomy, acoustics, and open telemetry"];
    [f5 setSiteURL:@"https://fieldnotes.example.org"];
    [f5 setAccentHex:0x0f766e];
    [f5 setDemoOnly:YES];
    [f5 setLastFetchedAt:[NSDate dateWithTimeIntervalSince1970:now - 10800]];

    LRArticle *a9 = [[[LRArticle alloc] initWithId:@"demo-fn-1"
                                            feedId:[f5 feedId]
                                             title:@"Winter Solstice Twilight Measurements at 44° North"
                                              link:@"https://fieldnotes.example.org/solstice-twilight"
                                            author:@"Dr. Hannah Brooks"
                                           summary:@"Recording zenith sky brightness across civil, nautical, and astronomical twilight with an open photometer."
                                       contentHTML:
        @"<p>Clear December evenings offer an ideal window to compare modeled Rayleigh scattering against ground-level sky quality meters. Between civil and astronomical twilight, zenith luminance drops by more than four orders of magnitude.</p>"
        @"<ul>"
        @"<li><strong>Civil twilight:</strong> 18.2 mag/arcsec&sup2; &mdash; horizon color bands still vivid.</li>"
        @"<li><strong>Nautical twilight:</strong> 20.6 mag/arcsec&sup2; &mdash; primary constellations emerge.</li>"
        @"<li><strong>Astronomical dark:</strong> 21.4 mag/arcsec&sup2; &mdash; Milky Way dust lanes clear overhead.</li>"
        @"</ul>"
        @"<p>All calibration tables are published in plain CSV and archived offline for reproducibility.</p>"
                                       publishedAt:[NSDate dateWithTimeIntervalSince1970:now - 61200]] autorelease];
    [a9 setFavorite:YES];

    LRArticle *a10 = [[[LRArticle alloc] initWithId:@"demo-fn-2"
                                             feedId:[f5 feedId]
                                              title:@"Offline-First Research Archives in Plain Property Lists"
                                               link:@"https://fieldnotes.example.org/offline-archives"
                                             author:@"Tomasz Zieliński"
                                            summary:@"Why keeping syndicated notes cached locally matters when working on trains, boats, and field stations."
                                        contentHTML:
        @"<p>Cloud readers vanish the moment connectivity drops. Storing subscriptions, read markers, favorites, and full article bodies in an atomic local library means every saved essay remains searchable miles from the nearest tower.</p>"
                                        publishedAt:[NSDate dateWithTimeIntervalSince1970:now - 172800]] autorelease];
    [a10 setRead:YES];

    [f5 mergeArticles:[NSArray arrayWithObjects:a9, a10, nil]];
    [feeds addObject:f5];
}

- (NSArray *)feeds { return feeds; }

- (NSArray *)folderNames {
    NSMutableArray *names = [NSMutableArray array];
    for (LRFeed *f in feeds) {
        NSString *fn = [f folderName] ?: @"Subscriptions";
        if (![names containsObject:fn]) {
            [names addObject:fn];
        }
    }
    return names;
}

- (NSArray *)feedsInFolder:(NSString *)folder {
    NSMutableArray *out = [NSMutableArray array];
    for (LRFeed *f in feeds) {
        if ([[f folderName] isEqualToString:folder]) {
            [out addObject:f];
        }
    }
    return out;
}

- (LRFeed *)feedWithId:(NSString *)fid {
    if (![fid length]) return nil;
    for (LRFeed *f in feeds) {
        if ([[f feedId] isEqualToString:fid]) return f;
    }
    return nil;
}

- (LRFeed *)feedWithURL:(NSString *)url {
    NSString *clean = lrTrim(url);
    if (![clean length]) return nil;
    for (LRFeed *f in feeds) {
        if ([[f feedURL] isEqualToString:clean]) return f;
    }
    return nil;
}

- (LRFeed *)addFeedWithURL:(NSString *)url title:(NSString *)title folder:(NSString *)folder {
    NSString *cleanURL = lrTrim(url);
    if (![LRStore isSafeWebURL:cleanURL]) return nil;
    LRFeed *existing = [self feedWithURL:cleanURL];
    if (!existing) {
        for (LRFeed *old in removed) {
            if ([[old feedURL] isEqual:cleanURL]) { existing = old; break; }
        }
        if (existing) [self restoreFeed:existing];
    }
    if (existing) {
        if ([title length]) [existing setTitle:title];
        if ([folder length]) [existing setFolderName:folder];
        // Reimporting a sample never opts it into network refresh.
        return existing;
    }
    LRFeed *feed = [[[LRFeed alloc] initWithId:nil title:title feedURL:cleanURL folderName:folder] autorelease];
    [feed setDemoOnly:NO];
    [feeds addObject:feed];
    return feed;
}

- (BOOL)removeFeedWithId:(NSString *)fid {
    LRFeed *f = [self feedWithId:fid];
    if (!f) return NO;
    [removed addObject:f];
    [feeds removeObjectIdenticalTo:f];
    return YES;
}

- (NSArray *)removedFeeds { return removed; }
- (BOOL)restoreFeed:(LRFeed *)feed {
    if (![removed containsObject:feed] || [self feedWithURL:[feed feedURL]]) return NO;
    [feeds addObject:feed];
    [removed removeObjectIdenticalTo:feed];
    return YES;
}

- (NSArray *)articlesForFeedId:(NSString *)feedId
                        filter:(LRArticleFilter)filter
                   searchQuery:(NSString *)query {
    NSMutableArray *result = [NSMutableArray array];
    NSString *q = [lrTrim(query) lowercaseString];
    BOOL hasQuery = [q length] > 0;

    for (LRFeed *f in feeds) {
        if ([feedId length] && ![[f feedId] isEqualToString:feedId]) continue;
        NSString *feedTitleLower = [[f title] lowercaseString];
        for (LRArticle *a in [f articles]) {
            if (filter == LRFilterUnread && [a isRead]) continue;
            if (filter == LRFilterFavorites && ![a isFavorite]) continue;
            if (hasQuery) {
                BOOL match =
                    ([[[a title] lowercaseString] rangeOfString:q].location != NSNotFound) ||
                    ([[[a plainText] lowercaseString] rangeOfString:q].location != NSNotFound) ||
                    ([[[a author] lowercaseString] rangeOfString:q].location != NSNotFound) ||
                    ([feedTitleLower rangeOfString:q].location != NSNotFound);
                if (!match) continue;
            }
            [result addObject:a];
        }
    }

    [result sortUsingFunction:lrCompareArticlesByDate context:NULL];
    return result;
}

- (NSUInteger)totalArticleCount {
    NSUInteger c = 0;
    for (LRFeed *f in feeds) c += [[f articles] count];
    return c;
}

- (NSUInteger)totalUnreadCount {
    NSUInteger c = 0;
    for (LRFeed *f in feeds) c += [f unreadCount];
    return c;
}

- (NSUInteger)totalFavoriteCount {
    NSUInteger c = 0;
    for (LRFeed *f in feeds) c += [f favoriteCount];
    return c;
}

- (NSUInteger)markAllReadForFeedId:(NSString *)feedId {
    NSUInteger changed = 0;
    for (LRFeed *f in feeds) {
        if ([feedId length] && ![[f feedId] isEqualToString:feedId]) continue;
        for (LRArticle *a in [f articles]) {
            if (![a isRead]) {
                [a setRead:YES];
                changed++;
            }
        }
    }
    return changed;
}

// Imports subscriptions and saved articles from a classic GNUstep Grr plist
// (supports both tree Category/Feed plist structures and flat Feeds arrays).
- (void)collectLegacyGrrNode:(id)node folder:(NSString *)folder imported:(NSUInteger *)count {
    if ([node isKindOfClass:[NSArray class]]) {
        for (id child in (NSArray *)node) {
            [self collectLegacyGrrNode:child folder:folder imported:count];
        }
        return;
    }
    if (![node isKindOfClass:[NSDictionary class]]) return;
    NSDictionary *d = (NSDictionary *)node;
    NSString *url = [d objectForKey:@"FeedURL"] ?: [d objectForKey:@"URL"] ?: [d objectForKey:@"feedURL"];
    NSString *name = [d objectForKey:@"Name"] ?: [d objectForKey:@"Title"] ?: [d objectForKey:@"title"];
    NSArray *children = [d objectForKey:@"Elements"] ?: [d objectForKey:@"Children"] ?: [d objectForKey:@"Feeds"];
    if (![url isKindOfClass:[NSString class]]) url = nil;
    if (![name isKindOfClass:[NSString class]]) name = nil;
    if ([children isKindOfClass:[NSArray class]] && ![url length]) {
        NSString *subFolder = [name length] ? name : folder;
        for (id child in children) {
            [self collectLegacyGrrNode:child folder:subFolder imported:count];
        }
        return;
    }
    if ([url length] && [LRStore isSafeWebURL:url]) {
        LRFeed *feed = [self feedWithURL:url] ?: [self addFeedWithURL:url title:name folder:folder];
        if (feed) {
            (*count)++;
            NSArray *arts = [d objectForKey:@"Articles"] ?: [d objectForKey:@"articles"];
            if ([arts isKindOfClass:[NSArray class]]) {
                NSMutableArray *parsed = [NSMutableArray array];
                for (id item in arts) {
                    if ([item isKindOfClass:[NSDictionary class]]) {
                        LRArticle *art = [[[LRArticle alloc] initWithDictionary:item defaultFeedId:[feed feedId]] autorelease];
                        if (art) [parsed addObject:art];
                    }
                }
                [feed mergeArticles:parsed];
            }
        }
    }
}

- (NSUInteger)importLegacyGrrPlistAtPath:(NSString *)path error:(NSString **)errorOut {
    return [self importLegacyGrrPlistData:[NSData dataWithContentsOfFile:path] error:errorOut];
}

- (NSUInteger)importLegacyGrrPlistData:(NSData *)data error:(NSString **)errorOut {
    if (![data length]) {
        if (errorOut) *errorOut = @"Could not read legacy Grr file";
        return 0;
    }
    NSError *err = nil;
    id plist = [NSPropertyListSerialization propertyListWithData:data
                                                         options:NSPropertyListImmutable
                                                          format:NULL
                                                           error:&err];
    if (!plist) {
        if (errorOut) *errorOut = [err localizedDescription] ?: @"Invalid property list format";
        return 0;
    }
    NSUInteger imported = 0;
    [self collectLegacyGrrNode:plist folder:@"Imported from Grr" imported:&imported];
    if (imported == 0 && errorOut) {
        *errorOut = @"No valid http/https feeds found in Grr plist";
    }
    return imported;
}

@end
