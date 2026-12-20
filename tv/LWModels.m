// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Watch (IPTV) — Playlist, Channel, XMLTV EPG, DVR Recording, and Library Models.
#import "LWModels.h"
#import <gio/gio.h>
#include <ctype.h>
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

static NSString *LWTrimString(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) return @"";
    return [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *LWStringFromPlist(NSDictionary *dict, NSString *key) {
    id val = [dict objectForKey:key];
    return [val isKindOfClass:[NSString class]] ? val : nil;
}

static uint64_t LWFNV1aHash(NSString *text) {
    uint64_t hash = 14695981039346656037ULL;
    const char *utf8 = [text UTF8String];
    if (!utf8) return hash;
    for (const unsigned char *p = (const unsigned char *)utf8; *p; p++) {
        hash ^= (uint64_t)(*p);
        hash *= 1099511628211ULL;
    }
    return hash;
}

static NSString *LWGenerateId(NSString *prefix) {
    static unsigned long seq = 0;
    seq++;
    gchar *uuid = g_uuid_string_random();
    NSString *res = nil;
    if (uuid) {
        NSString *u = [NSString stringWithUTF8String:uuid];
        g_free(uuid);
        if ([u length] >= 12) {
            res = [NSString stringWithFormat:@"%@-%@", prefix, [[u substringToIndex:12] lowercaseString]];
        }
    }
    if (!res) {
        res = [NSString stringWithFormat:@"%@-%llx-%lu",
            prefix, (unsigned long long)[[NSDate date] timeIntervalSince1970], seq];
    }
    return res;
}

static NSString *LWNormalizeEPGKey(NSString *raw) {
    NSString *trimmed = LWTrimString(raw);
    if (![trimmed length]) return @"";
    NSString *lower = [trimmed lowercaseString];
    NSArray *parts = [lower componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *nonEmpty = [NSMutableArray array];
    for (NSString *p in parts) {
        if ([p length]) [nonEmpty addObject:p];
    }
    return [nonEmpty componentsJoinedByString:@" "];
}

static BOOL LWHasURIScheme(NSString *str) {
    NSRange r = [str rangeOfString:@"://"];
    if (r.location == NSNotFound || r.location == 0) return NO;
    for (NSUInteger i = 0; i < r.location; i++) {
        unichar c = [str characterAtIndex:i];
        BOOL valid = ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                      (i > 0 && ((c >= '0' && c <= '9') || c == '+' || c == '-' || c == '.')));
        if (!valid) return NO;
    }
    return YES;
}

static BOOL LWIsHTTPURL(NSString *str) {
    if (![str length]) return NO;
    NSString *lower = [str lowercaseString];
    return [lower hasPrefix:@"http://"] || [lower hasPrefix:@"https://"];
}

static BOOL LWIsLocalhostHTTPURL(NSString *str) {
    if (![str length]) return NO;
    NSString *lower = [str lowercaseString];
    if (![lower hasPrefix:@"http://"]) return NO;
    NSString *rest = [lower substringFromIndex:7];
    NSArray *prefixes = [NSArray arrayWithObjects:@"127.0.0.1", @"localhost", @"[::1]", nil];
    for (NSString *host in prefixes) {
        if ([rest isEqualToString:host]) return YES;
        if ([rest hasPrefix:host] && [rest length] > [host length]) {
            unichar next = [rest characterAtIndex:[host length]];
            if (next == ':' || next == '/' || next == '?') return YES;
        }
    }
    return NO;
}

static NSString *LWRedactQueryString(NSString *text) {
    if (![text length]) return @"";
    NSRange q = [text rangeOfString:@"?"];
    if (q.location == NSNotFound) return text;
    NSString *prefix = [text substringToIndex:q.location];
    return [prefix stringByAppendingString:@"?[redacted]"];
}

static NSString *LWResolveRelativeHTTPURL(NSString *rel, NSString *baseURL) {
    NSString *trimmed = LWTrimString(rel);
    if (![trimmed length]) return @"";
    if (LWHasURIScheme(trimmed)) return trimmed;
    if (!LWIsHTTPURL(baseURL)) return trimmed;

    NSRange schemeSep = [baseURL rangeOfString:@"://"];
    NSString *scheme = [[baseURL substringToIndex:schemeSep.location] lowercaseString];
    NSString *afterScheme = [baseURL substringFromIndex:schemeSep.location + 3];

    // Strip query & fragment from baseURL
    NSRange qRange = [afterScheme rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"?#"]];
    if (qRange.location != NSNotFound) {
        afterScheme = [afterScheme substringToIndex:qRange.location];
    }

    NSRange firstSlash = [afterScheme rangeOfString:@"/"];
    NSString *authority = (firstSlash.location == NSNotFound)
        ? afterScheme
        : [afterScheme substringToIndex:firstSlash.location];
    NSString *pathPart = (firstSlash.location == NSNotFound)
        ? @"/"
        : [afterScheme substringFromIndex:firstSlash.location];

    if ([trimmed hasPrefix:@"//"]) {
        return [NSString stringWithFormat:@"%@:%@", scheme, trimmed];
    }
    if ([trimmed hasPrefix:@"/"]) {
        return [NSString stringWithFormat:@"%@://%@%@", scheme, authority, trimmed];
    }

    // Directory of baseURL
    NSString *baseDir = @"/";
    NSRange lastSlash = [pathPart rangeOfString:@"/" options:NSBackwardsSearch];
    if (lastSlash.location != NSNotFound) {
        baseDir = [pathPart substringToIndex:lastSlash.location + 1];
    }

    // Split relative path query/fragment if any
    NSString *relPath = trimmed;
    NSString *relSuffix = @"";
    NSRange relQ = [trimmed rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"?#"]];
    if (relQ.location != NSNotFound) {
        relPath = [trimmed substringToIndex:relQ.location];
        relSuffix = [trimmed substringFromIndex:relQ.location];
    }

    NSMutableArray *segments = [NSMutableArray array];
    for (NSString *seg in [baseDir componentsSeparatedByString:@"/"]) {
        if ([seg length] && ![seg isEqualToString:@"."]) {
            [segments addObject:seg];
        }
    }
    for (NSString *seg in [relPath componentsSeparatedByString:@"/"]) {
        if (![seg length] || [seg isEqualToString:@"."]) continue;
        if ([seg isEqualToString:@".."]) {
            if ([segments count] > 0) [segments removeLastObject];
        } else {
            [segments addObject:seg];
        }
    }
    NSString *joined = [segments componentsJoinedByString:@"/"];
    return [NSString stringWithFormat:@"%@://%@/%@%@", scheme, authority, joined, relSuffix];
}

static NSString *LWBaseDirectoryFromPath(NSString *basePath) {
    NSString *trimmed = LWTrimString(basePath);
    if (![trimmed length]) return nil;
    if ([trimmed hasPrefix:@"file://"]) {
        NSString *p = [trimmed substringFromIndex:7];
        if ([p hasPrefix:@"localhost/"]) p = [p substringFromIndex:9];
        trimmed = [p stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding] ?: p;
    }
    trimmed = [trimmed stringByExpandingTildeInPath];
    BOOL isDir = NO;
    if ([[NSFileManager defaultManager] fileExistsAtPath:trimmed isDirectory:&isDir]) {
        return isDir ? trimmed : [trimmed stringByDeletingLastPathComponent];
    }
    NSString *ext = [[trimmed pathExtension] lowercaseString];
    if ([ext isEqualToString:@"m3u"] || [ext isEqualToString:@"m3u8"] ||
        [ext isEqualToString:@"xml"] || [ext isEqualToString:@"gz"]) {
        return [trimmed stringByDeletingLastPathComponent];
    }
    return trimmed;
}

static NSString *LWResolveLocation(NSString *loc, NSString *basePath, NSString *baseURL) {
    NSString *trimmed = LWTrimString(loc);
    if (![trimmed length]) return @"";
    if (LWHasURIScheme(trimmed)) return trimmed;

    if (LWIsHTTPURL(baseURL)) {
        return LWResolveRelativeHTTPURL(trimmed, baseURL);
    }

    if ([trimmed hasPrefix:@"~"]) {
        return [[trimmed stringByExpandingTildeInPath] stringByStandardizingPath];
    }
    if ([trimmed hasPrefix:@"/"]) {
        return [trimmed stringByStandardizingPath];
    }

    NSString *dir = LWBaseDirectoryFromPath(basePath);
    if ([dir length]) {
        return [[dir stringByAppendingPathComponent:trimmed] stringByStandardizingPath];
    }
    return trimmed;
}

static NSString *LWDecodePercent(NSString *s) {
    if (![s length]) return @"";
    NSString *plusFixed = [s stringByReplacingOccurrencesOfString:@"+" withString:@" "];
    return [plusFixed stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding] ?: s;
}

// ============================================================================
// LWSource
// ============================================================================

@implementation LWSource

- (id)init {
    self = [super init];
    if (!self) return nil;
    enabled = YES;
    return self;
}

- (void)dealloc {
    [sourceId release];
    [name release];
    [m3uLocation release];
    [epgLocation release];
    [autoEPGLocation release];
    [lastError release];
    [super dealloc];
}

+ (LWSource *)sourceWithId:(NSString *)ident
                      name:(NSString *)title
               m3uLocation:(NSString *)m3u
               epgLocation:(NSString *)epg {
    LWSource *src = [[[LWSource alloc] init] autorelease];
    NSString *sid = LWTrimString(ident);
    if (![sid length]) sid = LWGenerateId(@"src");
    [src setSourceId:sid];
    [src setName:LWTrimString(title)];
    [src setM3uLocation:LWTrimString(m3u)];
    [src setEpgLocation:LWTrimString(epg)];
    [src setEnabled:YES];
    return src;
}

+ (LWSource *)fromPropertyList:(NSDictionary *)plist {
    if (![plist isKindOfClass:[NSDictionary class]]) return nil;
    NSString *sid = LWStringFromPlist(plist, @"sourceId");
    if (![sid length]) return nil;

    LWSource *src = [[[LWSource alloc] init] autorelease];
    [src setSourceId:sid];
    [src setName:LWStringFromPlist(plist, @"name") ?: @""];
    [src setM3uLocation:LWStringFromPlist(plist, @"m3uLocation") ?: @""];
    [src setEpgLocation:LWStringFromPlist(plist, @"epgLocation") ?: @""];
    [src setAutoEPGLocation:LWStringFromPlist(plist, @"autoEPGLocation") ?: @""];
    [src setLastError:LWStringFromPlist(plist, @"lastError")];

    id lr = [plist objectForKey:@"lastRefreshed"];
    if ([lr respondsToSelector:@selector(doubleValue)]) [src setLastRefreshed:[lr doubleValue]];
    id cc = [plist objectForKey:@"channelCount"];
    if ([cc respondsToSelector:@selector(unsignedIntegerValue)]) [src setChannelCount:[cc unsignedIntegerValue]];
    id pc = [plist objectForKey:@"programCount"];
    if ([pc respondsToSelector:@selector(unsignedIntegerValue)]) [src setProgramCount:[pc unsignedIntegerValue]];
    id en = [plist objectForKey:@"enabled"];
    [src setEnabled:(en && [en respondsToSelector:@selector(boolValue)]) ? [en boolValue] : YES];
    id ie = [plist objectForKey:@"ignoreEmbeddedEPG"];
    [src setIgnoreEmbeddedEPG:(ie && [ie respondsToSelector:@selector(boolValue)]) ? [ie boolValue] : NO];
    return src;
}

- (NSDictionary *)propertyList {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    [d setObject:(sourceId ?: @"") forKey:@"sourceId"];
    [d setObject:(name ?: @"") forKey:@"name"];
    [d setObject:(m3uLocation ?: @"") forKey:@"m3uLocation"];
    [d setObject:(epgLocation ?: @"") forKey:@"epgLocation"];
    [d setObject:(autoEPGLocation ?: @"") forKey:@"autoEPGLocation"];
    if (lastError) [d setObject:lastError forKey:@"lastError"];
    [d setObject:[NSNumber numberWithDouble:lastRefreshed] forKey:@"lastRefreshed"];
    [d setObject:[NSNumber numberWithUnsignedInteger:channelCount] forKey:@"channelCount"];
    [d setObject:[NSNumber numberWithUnsignedInteger:programCount] forKey:@"programCount"];
    [d setObject:[NSNumber numberWithBool:enabled] forKey:@"enabled"];
    [d setObject:[NSNumber numberWithBool:ignoreEmbeddedEPG] forKey:@"ignoreEmbeddedEPG"];
    return d;
}

- (NSString *)sourceId { return sourceId; }
- (void)setSourceId:(NSString *)value { NSString *c = [value copy]; [sourceId release]; sourceId = c; }
- (NSString *)name { return name; }
- (void)setName:(NSString *)value { NSString *c = [value copy]; [name release]; name = c; }
- (NSString *)m3uLocation { return m3uLocation; }
- (void)setM3uLocation:(NSString *)value { NSString *c = [value copy]; [m3uLocation release]; m3uLocation = c; }
- (NSString *)epgLocation { return epgLocation; }
- (void)setEpgLocation:(NSString *)value { NSString *c = [value copy]; [epgLocation release]; epgLocation = c; }
- (NSString *)autoEPGLocation { return autoEPGLocation; }
- (void)setAutoEPGLocation:(NSString *)value { NSString *c = [value copy]; [autoEPGLocation release]; autoEPGLocation = c; }

- (NSString *)effectiveEPGLocation {
    if ([LWTrimString(epgLocation) length] > 0) return epgLocation;
    if (ignoreEmbeddedEPG) return nil;
    if ([LWTrimString(autoEPGLocation) length] > 0) return autoEPGLocation;
    return nil;
}

- (NSTimeInterval)lastRefreshed { return lastRefreshed; }
- (void)setLastRefreshed:(NSTimeInterval)value { lastRefreshed = value; }
- (NSString *)lastError { return lastError; }
- (void)setLastError:(NSString *)value { NSString *c = [value copy]; [lastError release]; lastError = c; }
- (NSUInteger)channelCount { return channelCount; }
- (void)setChannelCount:(NSUInteger)value { channelCount = value; }
- (NSUInteger)programCount { return programCount; }
- (void)setProgramCount:(NSUInteger)value { programCount = value; }
- (BOOL)isEnabled { return enabled; }
- (void)setEnabled:(BOOL)value { enabled = value; }
- (BOOL)ignoreEmbeddedEPG { return ignoreEmbeddedEPG; }
- (void)setIgnoreEmbeddedEPG:(BOOL)value { ignoreEmbeddedEPG = value; }

@end

// ============================================================================
// LWCatalogEntry & LWPublicCatalog
// ============================================================================

@implementation LWCatalogEntry

- (void)dealloc {
    [entryId release];
    [name release];
    [category release];
    [summary release];
    [m3uURL release];
    [epgURL release];
    [super dealloc];
}

+ (LWCatalogEntry *)entryWithId:(NSString *)ident
                           name:(NSString *)title
                       category:(NSString *)cat
                        summary:(NSString *)desc
                         m3uURL:(NSString *)m3u
                         epgURL:(NSString *)epg
             starterRecommended:(BOOL)recommended
              ignoreEmbeddedEPG:(BOOL)ignoreEmbedded {
    LWCatalogEntry *entry = [[[LWCatalogEntry alloc] init] autorelease];
    entry->entryId = [ident copy];
    entry->name = [title copy];
    entry->category = [cat copy];
    entry->summary = [desc copy];
    entry->m3uURL = [m3u copy];
    entry->epgURL = [epg copy];
    entry->starterRecommended = recommended;
    entry->ignoreEmbeddedEPG = ignoreEmbedded;
    return entry;
}

- (NSString *)entryId { return entryId; }
- (NSString *)name { return name; }
- (NSString *)category { return category; }
- (NSString *)summary { return summary; }
- (NSString *)m3uURL { return m3uURL; }
- (NSString *)epgURL { return epgURL; }
- (BOOL)hasProgramGuide { return [epgURL length] > 0; }
- (BOOL)isStarterRecommended { return starterRecommended; }
- (BOOL)ignoreEmbeddedEPG { return ignoreEmbeddedEPG; }

- (LWSource *)toSource {
    LWSource *src = [LWSource sourceWithId:entryId
                                      name:name
                               m3uLocation:m3uURL
                               epgLocation:epgURL];
    [src setEnabled:YES];
    [src setIgnoreEmbeddedEPG:ignoreEmbeddedEPG];
    return src;
}

@end

typedef struct {
    const char *entryId;
    const char *name;
    const char *category;
    const char *summary;
    const char *m3uURL;
    const char *epgURL;
    BOOL starterRecommended;
    BOOL ignoreEmbeddedEPG;
} LWCatalogEntrySpec;

@implementation LWPublicCatalog

+ (NSArray *)allEntries {
    static const LWCatalogEntrySpec specs[] = {
        {
            "catalog-freetv-us",
            "Free-TV USA",
            "Regional Lineups",
            "Curated US free-to-air & public channels with XMLTV schedule",
            "https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_usa.m3u8",
            "https://epgshare01.online/epgshare01/epg_ripper_US2.xml.gz",
            YES,
            YES
        },
        {
            "catalog-freetv-ca",
            "Free-TV Canada",
            "Regional Lineups",
            "Canadian English & French free-to-air broadcasts with XMLTV schedule",
            "https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_canada.m3u8",
            "https://epgshare01.online/epgshare01/epg_ripper_CA2.xml.gz",
            NO,
            YES
        },
        {
            "catalog-freetv-uk",
            "Free-TV United Kingdom",
            "Regional Lineups",
            "UK free-to-air channels with live XMLTV program guide",
            "https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_uk.m3u8",
            "https://epgshare01.online/epgshare01/epg_ripper_UK1.xml.gz",
            NO,
            YES
        },
        {
            "catalog-freetv-global",
            "Free-TV Global",
            "Regional Lineups",
            "1,600+ quality-checked free-to-air channels organized by country",
            "https://raw.githubusercontent.com/Free-TV/IPTV/master/playlist.m3u8",
            NULL,
            NO,
            YES
        },
        {
            "catalog-iptvorg-science",
            "Science & Space",
            "Topic Channels",
            "Observatories, space agencies & science programming",
            "https://iptv-org.github.io/iptv/categories/science.m3u",
            NULL,
            YES,
            NO
        },
        {
            "catalog-iptvorg-news",
            "World & Live News",
            "Topic Channels",
            "24-hour international & regional public news broadcasts",
            "https://iptv-org.github.io/iptv/categories/news.m3u",
            NULL,
            YES,
            NO
        },
        {
            "catalog-iptvorg-documentary",
            "Documentaries",
            "Topic Channels",
            "History, nature, engineering & long-form documentary channels",
            "https://iptv-org.github.io/iptv/categories/documentary.m3u",
            NULL,
            NO,
            NO
        },
        {
            "catalog-iptvorg-weather",
            "Weather & Radar",
            "Topic Channels",
            "Live meteorology, marine & regional weather networks",
            "https://iptv-org.github.io/iptv/categories/weather.m3u",
            NULL,
            NO,
            NO
        },
        {
            "catalog-iptvorg-movies",
            "Movies & Cinema",
            "Topic Channels",
            "Free-to-air film, indie & genre cinema streams",
            "https://iptv-org.github.io/iptv/categories/movies.m3u",
            NULL,
            NO,
            NO
        },
        {
            "catalog-iptvorg-music",
            "Music Television",
            "Topic Channels",
            "Live concerts, classical, jazz & music video channels",
            "https://iptv-org.github.io/iptv/categories/music.m3u",
            NULL,
            NO,
            NO
        },
        {
            "catalog-iptvorg-classic",
            "Classic TV",
            "Topic Channels",
            "Archival television, retro sitcoms & classic series",
            "https://iptv-org.github.io/iptv/categories/classic.m3u",
            NULL,
            NO,
            NO
        },
        {
            "catalog-iptvorg-sports",
            "Sports",
            "Topic Channels",
            "Public motorsports, collegiate & international sports feeds",
            "https://iptv-org.github.io/iptv/categories/sports.m3u",
            NULL,
            NO,
            NO
        },
        {
            "catalog-iptvorg-education",
            "Education & Culture",
            "Topic Channels",
            "University lectures, language learning & cultural channels",
            "https://iptv-org.github.io/iptv/categories/education.m3u",
            NULL,
            NO,
            NO
        }
    };

    NSString *overrideStr = nil;
    const char *overrideBase = getenv("LUMEN_TV_CATALOG_BASE_URL");
    if (overrideBase && overrideBase[0] != '\0') {
        NSString *trimmed = LWTrimString([NSString stringWithUTF8String:overrideBase]);
        while ([trimmed hasSuffix:@"/"]) {
            trimmed = [trimmed substringToIndex:[trimmed length] - 1];
        }
        if ([trimmed length] > 0) {
            overrideStr = trimmed;
        }
    }

    NSUInteger count = sizeof(specs) / sizeof(specs[0]);
    NSMutableArray *entries = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; i++) {
        NSString *m3u = overrideStr
            ? [overrideStr stringByAppendingString:@"/channels.m3u"]
            : [NSString stringWithUTF8String:specs[i].m3uURL];
        NSString *epg = nil;
        if (specs[i].epgURL != NULL) {
            epg = overrideStr
                ? [overrideStr stringByAppendingString:@"/guide.xml.gz"]
                : [NSString stringWithUTF8String:specs[i].epgURL];
        }
        [entries addObject:[LWCatalogEntry entryWithId:[NSString stringWithUTF8String:specs[i].entryId]
                                                  name:[NSString stringWithUTF8String:specs[i].name]
                                              category:[NSString stringWithUTF8String:specs[i].category]
                                               summary:[NSString stringWithUTF8String:specs[i].summary]
                                                m3uURL:m3u
                                                epgURL:epg
                                    starterRecommended:specs[i].starterRecommended
                                     ignoreEmbeddedEPG:specs[i].ignoreEmbeddedEPG]];
    }
    return entries;
}

+ (NSArray *)entriesInCategory:(NSString *)categoryName {
    NSMutableArray *out = [NSMutableArray array];
    for (LWCatalogEntry *entry in [self allEntries]) {
        if ([[entry category] isEqualToString:categoryName]) {
            [out addObject:entry];
        }
    }
    return out;
}

+ (NSArray *)regionalEntries {
    return [self entriesInCategory:@"Regional Lineups"];
}

+ (NSArray *)topicEntries {
    return [self entriesInCategory:@"Topic Channels"];
}

+ (NSArray *)recommendedStarterEntries {
    NSMutableArray *out = [NSMutableArray array];
    for (LWCatalogEntry *entry in [self allEntries]) {
        if ([entry isStarterRecommended]) {
            [out addObject:entry];
        }
    }
    return out;
}

+ (LWCatalogEntry *)entryForId:(NSString *)entryId {
    if (![entryId length]) return nil;
    for (LWCatalogEntry *entry in [self allEntries]) {
        if ([[entry entryId] isEqualToString:entryId]) {
            return entry;
        }
    }
    return nil;
}

@end

// ============================================================================
// LWChannel
// ============================================================================

@implementation LWChannel

- (void)dealloc {
    [channelId release];
    [sourceId release];
    [name release];
    [tvgId release];
    [tvgName release];
    [channelNumber release];
    [groupTitle release];
    [logoLocation release];
    [streamURI release];
    [userAgent release];
    [httpReferrer release];
    [super dealloc];
}

+ (LWChannel *)fromPropertyList:(NSDictionary *)plist {
    if (![plist isKindOfClass:[NSDictionary class]]) return nil;
    NSString *cid = LWStringFromPlist(plist, @"channelId");
    NSString *uri = LWStringFromPlist(plist, @"streamURI");
    if (![cid length] || ![uri length]) return nil;

    LWChannel *ch = [[[LWChannel alloc] init] autorelease];
    [ch setChannelId:cid];
    [ch setSourceId:LWStringFromPlist(plist, @"sourceId") ?: @""];
    [ch setName:LWStringFromPlist(plist, @"name") ?: @""];
    [ch setTvgId:LWStringFromPlist(plist, @"tvgId") ?: @""];
    [ch setTvgName:LWStringFromPlist(plist, @"tvgName") ?: @""];
    [ch setChannelNumber:LWStringFromPlist(plist, @"channelNumber") ?: @""];
    [ch setGroupTitle:LWStringFromPlist(plist, @"groupTitle") ?: @""];
    [ch setLogoLocation:LWStringFromPlist(plist, @"logoLocation") ?: @""];
    [ch setStreamURI:uri];
    [ch setUserAgent:LWStringFromPlist(plist, @"userAgent") ?: @""];
    [ch setHttpReferrer:LWStringFromPlist(plist, @"httpReferrer") ?: @""];

    id cd = [plist objectForKey:@"catchupDays"];
    if ([cd respondsToSelector:@selector(integerValue)]) [ch setCatchupDays:[cd integerValue]];
    id rad = [plist objectForKey:@"radio"];
    if ([rad respondsToSelector:@selector(boolValue)]) [ch setRadio:[rad boolValue]];
    return ch;
}

- (NSDictionary *)propertyList {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    [d setObject:(channelId ?: @"") forKey:@"channelId"];
    [d setObject:(sourceId ?: @"") forKey:@"sourceId"];
    [d setObject:(name ?: @"") forKey:@"name"];
    [d setObject:(tvgId ?: @"") forKey:@"tvgId"];
    [d setObject:(tvgName ?: @"") forKey:@"tvgName"];
    [d setObject:(channelNumber ?: @"") forKey:@"channelNumber"];
    [d setObject:(groupTitle ?: @"") forKey:@"groupTitle"];
    [d setObject:(logoLocation ?: @"") forKey:@"logoLocation"];
    [d setObject:(streamURI ?: @"") forKey:@"streamURI"];
    if ([userAgent length]) [d setObject:userAgent forKey:@"userAgent"];
    if ([httpReferrer length]) [d setObject:httpReferrer forKey:@"httpReferrer"];
    [d setObject:[NSNumber numberWithInteger:catchupDays] forKey:@"catchupDays"];
    [d setObject:[NSNumber numberWithBool:radio] forKey:@"radio"];
    return d;
}

- (NSUInteger)badgePaletteIndex {
    NSString *key = [channelId length] ? channelId : (name ?: @"");
    return (NSUInteger)(LWFNV1aHash(key) % 8ULL);
}

- (NSString *)monogram {
    NSString *trimmed = LWTrimString(name);
    if (![trimmed length]) return @"TV";

    NSCharacterSet *alnum = [NSCharacterSet alphanumericCharacterSet];
    NSArray *words = [trimmed componentsSeparatedByCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *tokens = [NSMutableArray array];
    for (NSString *w in words) {
        NSString *clean = @"";
        for (NSUInteger i = 0; i < [w length]; i++) {
            unichar c = [w characterAtIndex:i];
            if ([alnum characterIsMember:c]) {
                clean = [clean stringByAppendingFormat:@"%C", c];
            }
        }
        if ([clean length]) [tokens addObject:clean];
    }

    if ([tokens count] >= 2) {
        NSString *w0 = [tokens objectAtIndex:0];
        NSString *w1 = [tokens objectAtIndex:1];
        NSString *pair = [NSString stringWithFormat:@"%C%C",
            [w0 characterAtIndex:0], [w1 characterAtIndex:0]];
        return [pair uppercaseString];
    }
    if ([tokens count] == 1) {
        NSString *w0 = [tokens objectAtIndex:0];
        NSUInteger take = ([w0 length] >= 2) ? 2 : 1;
        return [[w0 substringToIndex:take] uppercaseString];
    }
    return @"TV";
}

- (NSString *)channelId { return channelId; }
- (void)setChannelId:(NSString *)value { NSString *c = [value copy]; [channelId release]; channelId = c; }
- (NSString *)sourceId { return sourceId; }
- (void)setSourceId:(NSString *)value { NSString *c = [value copy]; [sourceId release]; sourceId = c; }
- (NSString *)name { return name; }
- (void)setName:(NSString *)value { NSString *c = [value copy]; [name release]; name = c; }
- (NSString *)tvgId { return tvgId; }
- (void)setTvgId:(NSString *)value { NSString *c = [value copy]; [tvgId release]; tvgId = c; }
- (NSString *)tvgName { return tvgName; }
- (void)setTvgName:(NSString *)value { NSString *c = [value copy]; [tvgName release]; tvgName = c; }
- (NSString *)channelNumber { return channelNumber; }
- (void)setChannelNumber:(NSString *)value { NSString *c = [value copy]; [channelNumber release]; channelNumber = c; }
- (NSString *)groupTitle { return groupTitle; }
- (void)setGroupTitle:(NSString *)value { NSString *c = [value copy]; [groupTitle release]; groupTitle = c; }
- (NSString *)logoLocation { return logoLocation; }
- (void)setLogoLocation:(NSString *)value { NSString *c = [value copy]; [logoLocation release]; logoLocation = c; }
- (NSString *)streamURI { return streamURI; }
- (void)setStreamURI:(NSString *)value { NSString *c = [value copy]; [streamURI release]; streamURI = c; }
- (NSString *)userAgent { return userAgent; }
- (void)setUserAgent:(NSString *)value { NSString *c = [value copy]; [userAgent release]; userAgent = c; }
- (NSString *)httpReferrer { return httpReferrer; }
- (void)setHttpReferrer:(NSString *)value { NSString *c = [value copy]; [httpReferrer release]; httpReferrer = c; }
- (NSInteger)catchupDays { return catchupDays; }
- (void)setCatchupDays:(NSInteger)value { catchupDays = value; }
- (BOOL)isRadio { return radio; }
- (void)setRadio:(BOOL)value { radio = value; }

@end

// ============================================================================
// LWProgram
// ============================================================================

@implementation LWProgram

- (void)dealloc {
    [programId release];
    [channelTvgId release];
    [title release];
    [subtitle release];
    [synopsis release];
    [category release];
    [episodeNumber release];
    [super dealloc];
}

- (BOOL)isAiringAt:(NSTimeInterval)timestamp {
    return (timestamp >= startTimestamp && timestamp < stopTimestamp);
}

- (double)progressAt:(NSTimeInterval)timestamp {
    if (stopTimestamp <= startTimestamp) return 0.0;
    double frac = (timestamp - startTimestamp) / (stopTimestamp - startTimestamp);
    if (frac < 0.0) return 0.0;
    if (frac > 1.0) return 1.0;
    return frac;
}

- (NSString *)formattedTimeRange {
    time_t t1 = (time_t)startTimestamp;
    time_t t2 = (time_t)stopTimestamp;
    struct tm tm1, tm2;
    memset(&tm1, 0, sizeof(tm1));
    memset(&tm2, 0, sizeof(tm2));
    localtime_r(&t1, &tm1);
    localtime_r(&t2, &tm2);
    return [NSString stringWithFormat:@"%02d:%02d \u2013 %02d:%02d",
        tm1.tm_hour, tm1.tm_min, tm2.tm_hour, tm2.tm_min];
}

- (NSString *)programId { return programId; }
- (void)setProgramId:(NSString *)value { NSString *c = [value copy]; [programId release]; programId = c; }
- (NSString *)channelTvgId { return channelTvgId; }
- (void)setChannelTvgId:(NSString *)value { NSString *c = [value copy]; [channelTvgId release]; channelTvgId = c; }
- (NSString *)title { return title; }
- (void)setTitle:(NSString *)value { NSString *c = [value copy]; [title release]; title = c; }
- (NSString *)subtitle { return subtitle; }
- (void)setSubtitle:(NSString *)value { NSString *c = [value copy]; [subtitle release]; subtitle = c; }
- (NSString *)synopsis { return synopsis; }
- (void)setSynopsis:(NSString *)value { NSString *c = [value copy]; [synopsis release]; synopsis = c; }
- (NSString *)category { return category; }
- (void)setCategory:(NSString *)value { NSString *c = [value copy]; [category release]; category = c; }
- (NSString *)episodeNumber { return episodeNumber; }
- (void)setEpisodeNumber:(NSString *)value { NSString *c = [value copy]; [episodeNumber release]; episodeNumber = c; }
- (NSTimeInterval)startTimestamp { return startTimestamp; }
- (void)setStartTimestamp:(NSTimeInterval)value { startTimestamp = value; }
- (NSTimeInterval)stopTimestamp { return stopTimestamp; }
- (void)setStopTimestamp:(NSTimeInterval)value { stopTimestamp = value; }

@end

// ============================================================================
// LWRecording
// ============================================================================

@implementation LWRecording

- (void)dealloc {
    [recordingId release];
    [channelId release];
    [channelName release];
    [programTitle release];
    [filePath release];
    [errorMessage release];
    [super dealloc];
}

+ (LWRecording *)fromPropertyList:(NSDictionary *)plist {
    if (![plist isKindOfClass:[NSDictionary class]]) return nil;
    NSString *rid = LWStringFromPlist(plist, @"recordingId");
    if (![rid length]) return nil;

    LWRecording *rec = [[[LWRecording alloc] init] autorelease];
    [rec setRecordingId:rid];
    [rec setChannelId:LWStringFromPlist(plist, @"channelId") ?: @""];
    [rec setChannelName:LWStringFromPlist(plist, @"channelName") ?: @""];
    [rec setProgramTitle:LWStringFromPlist(plist, @"programTitle") ?: @""];
    [rec setFilePath:LWStringFromPlist(plist, @"filePath") ?: @""];
    [rec setErrorMessage:LWStringFromPlist(plist, @"errorMessage")];

    id st = [plist objectForKey:@"startedAt"];
    if ([st respondsToSelector:@selector(doubleValue)]) [rec setStartedAt:[st doubleValue]];
    id et = [plist objectForKey:@"endedAt"];
    if ([et respondsToSelector:@selector(doubleValue)]) [rec setEndedAt:[et doubleValue]];
    id dur = [plist objectForKey:@"durationSeconds"];
    if ([dur respondsToSelector:@selector(doubleValue)]) [rec setDurationSeconds:[dur doubleValue]];
    id bs = [plist objectForKey:@"byteSize"];
    if ([bs respondsToSelector:@selector(unsignedLongLongValue)]) [rec setByteSize:[bs unsignedLongLongValue]];
    id statVal = [plist objectForKey:@"status"];
    if ([statVal respondsToSelector:@selector(integerValue)]) {
        NSInteger s = [statVal integerValue];
        if (s >= LWRecordingActive && s <= LWRecordingCanceled) {
            [rec setStatus:(LWRecordingStatus)s];
        }
    }
    return rec;
}

- (NSDictionary *)propertyList {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    [d setObject:(recordingId ?: @"") forKey:@"recordingId"];
    [d setObject:(channelId ?: @"") forKey:@"channelId"];
    [d setObject:(channelName ?: @"") forKey:@"channelName"];
    [d setObject:(programTitle ?: @"") forKey:@"programTitle"];
    [d setObject:(filePath ?: @"") forKey:@"filePath"];
    if (errorMessage) [d setObject:errorMessage forKey:@"errorMessage"];
    [d setObject:[NSNumber numberWithDouble:startedAt] forKey:@"startedAt"];
    [d setObject:[NSNumber numberWithDouble:endedAt] forKey:@"endedAt"];
    [d setObject:[NSNumber numberWithDouble:durationSeconds] forKey:@"durationSeconds"];
    [d setObject:[NSNumber numberWithUnsignedLongLong:byteSize] forKey:@"byteSize"];
    [d setObject:[NSNumber numberWithInteger:(NSInteger)status] forKey:@"status"];
    return d;
}

- (NSString *)formattedDuration {
    double secs = durationSeconds;
    if (secs < 0.0 || isnan(secs) || isinf(secs)) secs = 0.0;
    long long total = (long long)(secs + 0.5);
    long long hours = total / 3600;
    long long mins = (total % 3600) / 60;
    long long rem = total % 60;
    if (hours > 0) {
        return [NSString stringWithFormat:@"%lld:%02lld:%02lld", hours, mins, rem];
    }
    return [NSString stringWithFormat:@"%lld:%02lld", mins, rem];
}

- (NSString *)formattedByteSize {
    if (byteSize >= 1024ULL * 1024ULL * 1024ULL) {
        return [NSString stringWithFormat:@"%.2f GiB", (double)byteSize / (1024.0 * 1024.0 * 1024.0)];
    }
    if (byteSize >= 1024ULL * 1024ULL) {
        return [NSString stringWithFormat:@"%.1f MiB", (double)byteSize / (1024.0 * 1024.0)];
    }
    if (byteSize >= 1024ULL) {
        return [NSString stringWithFormat:@"%.0f KiB", (double)byteSize / 1024.0];
    }
    return [NSString stringWithFormat:@"%llu B", byteSize];
}

- (NSString *)formattedStartedAt {
    if (startedAt <= 0.0) return @"";
    time_t t = (time_t)startedAt;
    struct tm tmVal;
    memset(&tmVal, 0, sizeof(tmVal));
    localtime_r(&t, &tmVal);
    return [NSString stringWithFormat:@"%04d-%02d-%02d %02d:%02d",
        tmVal.tm_year + 1900, tmVal.tm_mon + 1, tmVal.tm_mday,
        tmVal.tm_hour, tmVal.tm_min];
}

- (NSString *)recordingId { return recordingId; }
- (void)setRecordingId:(NSString *)value { NSString *c = [value copy]; [recordingId release]; recordingId = c; }
- (NSString *)channelId { return channelId; }
- (void)setChannelId:(NSString *)value { NSString *c = [value copy]; [channelId release]; channelId = c; }
- (NSString *)channelName { return channelName; }
- (void)setChannelName:(NSString *)value { NSString *c = [value copy]; [channelName release]; channelName = c; }
- (NSString *)programTitle { return programTitle; }
- (void)setProgramTitle:(NSString *)value { NSString *c = [value copy]; [programTitle release]; programTitle = c; }
- (NSString *)filePath { return filePath; }
- (void)setFilePath:(NSString *)value { NSString *c = [value copy]; [filePath release]; filePath = c; }
- (NSTimeInterval)startedAt { return startedAt; }
- (void)setStartedAt:(NSTimeInterval)value { startedAt = value; }
- (NSTimeInterval)endedAt { return endedAt; }
- (void)setEndedAt:(NSTimeInterval)value { endedAt = value; }
- (double)durationSeconds { return durationSeconds; }
- (void)setDurationSeconds:(double)value { durationSeconds = value; }
- (unsigned long long)byteSize { return byteSize; }
- (void)setByteSize:(unsigned long long)value { byteSize = value; }
- (LWRecordingStatus)status { return status; }
- (void)setStatus:(LWRecordingStatus)value { status = value; }
- (NSString *)errorMessage { return errorMessage; }
- (void)setErrorMessage:(NSString *)value { NSString *c = [value copy]; [errorMessage release]; errorMessage = c; }

@end

// ============================================================================
// LWM3UParseResult & LWM3UParser
// ============================================================================

@implementation LWM3UParseResult

- (void)dealloc {
    [channels release];
    [embeddedEPGURL release];
    [warnings release];
    [super dealloc];
}

- (NSArray *)channels { return channels; }
- (void)setChannels:(NSArray *)value { NSArray *c = [value copy]; [channels release]; channels = c; }
- (NSString *)embeddedEPGURL { return embeddedEPGURL; }
- (void)setEmbeddedEPGURL:(NSString *)value { NSString *c = [value copy]; [embeddedEPGURL release]; embeddedEPGURL = c; }
- (NSArray *)warnings { return warnings; }
- (void)setWarnings:(NSArray *)value { NSArray *c = [value copy]; [warnings release]; warnings = c; }

@end

static NSDictionary *LWM3UParseAttributes(NSString *attrText) {
    NSMutableDictionary *attrs = [NSMutableDictionary dictionary];
    NSUInteger len = [attrText length];
    NSUInteger i = 0;

    while (i < len) {
        while (i < len && [[NSCharacterSet whitespaceCharacterSet] characterIsMember:[attrText characterAtIndex:i]]) {
            i++;
        }
        if (i >= len) break;

        // Read key up to '=' or whitespace
        NSUInteger keyStart = i;
        while (i < len) {
            unichar c = [attrText characterAtIndex:i];
            if (c == '=' || [[NSCharacterSet whitespaceCharacterSet] characterIsMember:c]) break;
            i++;
        }
        NSString *key = [[attrText substringWithRange:NSMakeRange(keyStart, i - keyStart)] lowercaseString];
        while (i < len && [[NSCharacterSet whitespaceCharacterSet] characterIsMember:[attrText characterAtIndex:i]]) {
            i++;
        }
        if (i >= len || [attrText characterAtIndex:i] != '=') {
            continue;
        }
        i++; // skip '='
        while (i < len && [[NSCharacterSet whitespaceCharacterSet] characterIsMember:[attrText characterAtIndex:i]]) {
            i++;
        }
        if (i >= len) break;

        NSString *val = @"";
        unichar quote = [attrText characterAtIndex:i];
        if (quote == '"' || quote == '\'') {
            i++;
            NSUInteger valStart = i;
            while (i < len && [attrText characterAtIndex:i] != quote) {
                i++;
            }
            val = [attrText substringWithRange:NSMakeRange(valStart, i - valStart)];
            if (i < len && [attrText characterAtIndex:i] == quote) i++;
        } else {
            NSUInteger valStart = i;
            while (i < len && ![[NSCharacterSet whitespaceCharacterSet] characterIsMember:[attrText characterAtIndex:i]]) {
                i++;
            }
            val = [attrText substringWithRange:NSMakeRange(valStart, i - valStart)];
        }
        if ([key length]) {
            [attrs setObject:val forKey:key];
        }
    }
    return attrs;
}

static NSUInteger LWM3UFindUnquotedComma(NSString *str) {
    NSUInteger len = [str length];
    BOOL inSingle = NO;
    BOOL inDouble = NO;
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = [str characterAtIndex:i];
        if (c == '"' && !inSingle) inDouble = !inDouble;
        else if (c == '\'' && !inDouble) inSingle = !inSingle;
        else if (c == ',' && !inSingle && !inDouble) return i;
    }
    return NSNotFound;
}

static NSString *LWSanitizeM3UAttrValue(NSString *val) {
    if (![val length]) return @"";
    NSString *s = [val stringByReplacingOccurrencesOfString:@"\"" withString:@"'"];
    s = [s stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    return s;
}

@implementation LWM3UParser

+ (LWM3UParseResult *)parseData:(NSData *)data
                       sourceId:(NSString *)sourceId
                       basePath:(NSString *)basePath
                        baseURL:(NSString *)baseURL {
    LWM3UParseResult *result = [[[LWM3UParseResult alloc] init] autorelease];
    NSMutableArray *channels = [NSMutableArray array];
    NSMutableArray *warnings = [NSMutableArray array];

    if (!data || ![data length]) {
        [warnings addObject:@"Playlist data is empty"];
        [result setChannels:channels];
        [result setWarnings:warnings];
        return result;
    }

    // Strip UTF-8 BOM if present
    NSData *cleanData = data;
    const unsigned char *bytes = (const unsigned char *)[data bytes];
    if ([data length] >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
        cleanData = [data subdataWithRange:NSMakeRange(3, [data length] - 3)];
    }

    NSString *text = [[[NSString alloc] initWithData:cleanData encoding:NSUTF8StringEncoding] autorelease];
    if (!text) {
        text = [[[NSString alloc] initWithData:cleanData encoding:NSISOLatin1StringEncoding] autorelease];
    }
    if (!text) {
        [warnings addObject:@"Unable to decode playlist text"];
        [result setChannels:channels];
        [result setWarnings:warnings];
        return result;
    }

    NSString *normalized = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    normalized = [normalized stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSArray *lines = [normalized componentsSeparatedByString:@"\n"];

    // Detect direct HLS media/master playlists so opening a .m3u8 stream directly works as 1 playable channel.
    BOOL hasTargetDuration = NO;
    BOOL hasMediaSequence = NO;
    BOOL hasStreamInf = NO;
    BOOL hasNamedExtInf = NO;

    for (NSString *rawLine in lines) {
        NSString *line = LWTrimString(rawLine);
        if (![line length]) continue;
        NSString *upper = [line uppercaseString];
        if ([upper hasPrefix:@"#EXT-X-TARGETDURATION:"]) hasTargetDuration = YES;
        else if ([upper hasPrefix:@"#EXT-X-MEDIA-SEQUENCE:"]) hasMediaSequence = YES;
        else if ([upper hasPrefix:@"#EXT-X-STREAM-INF:"]) hasStreamInf = YES;
        else if ([upper hasPrefix:@"#EXTINF:"]) {
            NSString *rest = [line substringFromIndex:8];
            NSUInteger commaIdx = LWM3UFindUnquotedComma(rest);
            if (commaIdx != NSNotFound) {
                NSString *title = LWTrimString([rest substringFromIndex:commaIdx + 1]);
                if ([title length] > 0) hasNamedExtInf = YES;
            }
        }
    }

    if (hasTargetDuration || hasMediaSequence || (hasStreamInf && !hasNamedExtInf)) {
        NSString *directURI = [baseURL length] ? baseURL : (basePath ?: @"");
        if ([directURI length]) {
            LWChannel *ch = [[[LWChannel alloc] init] autorelease];
            NSString *fname = [[directURI lastPathComponent] stringByDeletingPathExtension];
            if (![fname length] || [[fname lowercaseString] isEqualToString:@"index"] ||
                [[fname lowercaseString] isEqualToString:@"playlist"] ||
                [[fname lowercaseString] isEqualToString:@"master"]) {
                NSString *parent = [[directURI stringByDeletingLastPathComponent] lastPathComponent];
                if ([parent length] && ![parent isEqualToString:@"/"]) fname = parent;
            }
            if (![fname length]) fname = @"Direct HLS Stream";
            NSString *sid = [sourceId length] ? sourceId : @"direct";
            NSString *seed = [NSString stringWithFormat:@"%@|%@|%@", sid, directURI, fname];
            [ch setChannelId:[NSString stringWithFormat:@"%@:%016llx", sid, (unsigned long long)LWFNV1aHash(seed)]];
            [ch setSourceId:sid];
            [ch setName:fname];
            [ch setTvgId:@""];
            [ch setTvgName:fname];
            [ch setChannelNumber:@"1"];
            [ch setGroupTitle:@"Live Streams"];
            [ch setLogoLocation:@""];
            [ch setStreamURI:directURI];
            [channels addObject:ch];
        } else {
            [warnings addObject:@"Direct HLS playlist has no base location"];
        }
        [result setChannels:channels];
        [result setWarnings:warnings];
        return result;
    }

    NSString *sid = [sourceId length] ? sourceId : @"src";
    NSMutableSet *seenChannelIds = [NSMutableSet set];

    // Pending channel attributes
    NSString *pendingName = nil;
    NSString *pendingTvgId = nil;
    NSString *pendingTvgName = nil;
    NSString *pendingChno = nil;
    NSString *pendingLogo = nil;
    NSString *pendingGroup = nil;
    NSString *pendingUA = nil;
    NSString *pendingRef = nil;
    NSInteger pendingCatchup = 0;
    BOOL pendingRadio = NO;

    for (NSString *rawLine in lines) {
        NSString *line = LWTrimString(rawLine);
        if (![line length]) continue;

        if ([line hasPrefix:@"#"]) {
            NSString *upper = [line uppercaseString];

            if ([upper hasPrefix:@"#EXTM3U"]) {
                NSString *rest = LWTrimString([line substringFromIndex:7]);
                if ([rest length]) {
                    NSDictionary *hdrAttrs = LWM3UParseAttributes(rest);
                    NSString *epgRaw = [hdrAttrs objectForKey:@"url-tvg"];
                    if (![epgRaw length]) epgRaw = [hdrAttrs objectForKey:@"x-tvg-url"];
                    if ([epgRaw length]) {
                        NSArray *parts = [epgRaw componentsSeparatedByString:@","];
                        NSMutableArray *candidates = [NSMutableArray array];
                        for (NSString *p in parts) {
                            NSString *candidate = LWTrimString(p);
                            if ([candidate length]) {
                                [candidates addObject:candidate];
                            }
                        }
                        if ([candidates count] > 0 && [candidates count] <= 3) {
                            for (NSString *candidate in candidates) {
                                NSString *resolvedEPG = LWResolveLocation(candidate, basePath, baseURL);
                                if ([resolvedEPG length]) {
                                    [result setEmbeddedEPGURL:resolvedEPG];
                                    break;
                                }
                            }
                        }
                    }
                }
                continue;
            }

            if ([upper hasPrefix:@"#EXTINF:"]) {
                NSString *rest = [line substringFromIndex:8];
                NSUInteger commaIdx = LWM3UFindUnquotedComma(rest);
                NSString *metaPart = (commaIdx == NSNotFound) ? rest : [rest substringToIndex:commaIdx];
                NSString *dispName = (commaIdx == NSNotFound) ? @"" : LWTrimString([rest substringFromIndex:commaIdx + 1]);

                // Skip duration token at start of metaPart
                NSString *trimmedMeta = LWTrimString(metaPart);
                NSRange ws = [trimmedMeta rangeOfCharacterFromSet:[NSCharacterSet whitespaceCharacterSet]];
                NSString *attrText = (ws.location == NSNotFound) ? @"" : [trimmedMeta substringFromIndex:ws.location + 1];
                NSDictionary *attrs = LWM3UParseAttributes(attrText);

                pendingName = dispName;
                pendingTvgId = LWTrimString([attrs objectForKey:@"tvg-id"]);
                pendingTvgName = LWTrimString([attrs objectForKey:@"tvg-name"]);
                pendingChno = LWTrimString([attrs objectForKey:@"tvg-chno"]);
                if (![pendingChno length]) pendingChno = LWTrimString([attrs objectForKey:@"channel-number"]);
                if (![pendingChno length]) pendingChno = LWTrimString([attrs objectForKey:@"tvg-shift"]);
                NSString *rawLogo = LWTrimString([attrs objectForKey:@"tvg-logo"]);
                pendingLogo = [rawLogo length] ? LWResolveLocation(rawLogo, basePath, baseURL) : @"";
                pendingGroup = LWTrimString([attrs objectForKey:@"group-title"]);

                NSString *uaAttr = LWTrimString([attrs objectForKey:@"user-agent"]);
                if ([uaAttr length]) pendingUA = uaAttr;
                NSString *refAttr = LWTrimString([attrs objectForKey:@"http-referrer"]);
                if (![refAttr length]) refAttr = LWTrimString([attrs objectForKey:@"http-referer"]);
                if ([refAttr length]) pendingRef = refAttr;

                NSString *catchupAttr = LWTrimString([attrs objectForKey:@"catchup-days"]);
                pendingCatchup = [catchupAttr length] ? [catchupAttr integerValue] : 0;

                NSString *radioAttr = [LWTrimString([attrs objectForKey:@"radio"]) lowercaseString];
                pendingRadio = ([radioAttr isEqualToString:@"true"] ||
                                [radioAttr isEqualToString:@"1"] ||
                                [radioAttr isEqualToString:@"yes"]);
                continue;
            }

            if ([upper hasPrefix:@"#EXTGRP:"]) {
                NSString *grp = LWTrimString([line substringFromIndex:8]);
                if ([grp length] && ![pendingGroup length]) {
                    pendingGroup = grp;
                }
                continue;
            }

            if ([upper hasPrefix:@"#EXTVLCOPT:"]) {
                NSString *opt = LWTrimString([line substringFromIndex:11]);
                NSString *optLower = [opt lowercaseString];
                if ([optLower hasPrefix:@"http-user-agent="]) {
                    NSString *v = LWTrimString([opt substringFromIndex:16]);
                    if ([v length] && ![pendingUA length]) pendingUA = v;
                } else if ([optLower hasPrefix:@"http-referrer="]) {
                    NSString *v = LWTrimString([opt substringFromIndex:14]);
                    if ([v length] && ![pendingRef length]) pendingRef = v;
                } else if ([optLower hasPrefix:@"http-referer="]) {
                    NSString *v = LWTrimString([opt substringFromIndex:13]);
                    if ([v length] && ![pendingRef length]) pendingRef = v;
                }
                continue;
            }

            if ([upper hasPrefix:@"#KODIPROP:"]) {
                NSString *prop = LWTrimString([line substringFromIndex:10]);
                NSRange eq = [prop rangeOfString:@"="];
                if (eq.location != NSNotFound) {
                    NSString *pk = [[LWTrimString([prop substringToIndex:eq.location]) lowercaseString] copy];
                    NSString *pv = LWTrimString([prop substringFromIndex:eq.location + 1]);
                    if ([pk isEqualToString:@"inputstream.adaptive.stream_headers"]) {
                        NSArray *pairs = [pv componentsSeparatedByString:@"&"];
                        for (NSString *pair in pairs) {
                            NSRange peq = [pair rangeOfString:@"="];
                            if (peq.location == NSNotFound) continue;
                            NSString *hk = [LWTrimString([pair substringToIndex:peq.location]) lowercaseString];
                            NSString *hv = LWDecodePercent(LWTrimString([pair substringFromIndex:peq.location + 1]));
                            if ([hk isEqualToString:@"user-agent"] && [hv length] && ![pendingUA length]) {
                                pendingUA = hv;
                            } else if (([hk isEqualToString:@"referer"] || [hk isEqualToString:@"referrer"]) &&
                                       [hv length] && ![pendingRef length]) {
                                pendingRef = hv;
                            }
                        }
                    }
                    [pk release];
                }
                continue;
            }

            // Other comment or directive line
            continue;
        }

        // Stream URI line
        NSString *uriLine = line;
        NSRange pipeRange = [uriLine rangeOfString:@"|"];
        if (pipeRange.location != NSNotFound) {
            NSString *suffix = [uriLine substringFromIndex:pipeRange.location + 1];
            NSString *suffixLower = [suffix lowercaseString];
            if ([suffixLower rangeOfString:@"user-agent="].location != NSNotFound ||
                [suffixLower rangeOfString:@"referer="].location != NSNotFound ||
                [suffixLower rangeOfString:@"referrer="].location != NSNotFound) {
                uriLine = LWTrimString([uriLine substringToIndex:pipeRange.location]);
                NSArray *pairs = [suffix componentsSeparatedByString:@"&"];
                for (NSString *pair in pairs) {
                    NSRange peq = [pair rangeOfString:@"="];
                    if (peq.location == NSNotFound) continue;
                    NSString *hk = [LWTrimString([pair substringToIndex:peq.location]) lowercaseString];
                    NSString *hv = LWDecodePercent(LWTrimString([pair substringFromIndex:peq.location + 1]));
                    if ([hk isEqualToString:@"user-agent"] && [hv length] && ![pendingUA length]) {
                        pendingUA = hv;
                    } else if (([hk isEqualToString:@"referer"] || [hk isEqualToString:@"referrer"]) &&
                               [hv length] && ![pendingRef length]) {
                        pendingRef = hv;
                    }
                }
            }
        }

        NSString *resolvedURI = LWResolveLocation(uriLine, basePath, baseURL);
        if ([resolvedURI length]) {
            NSString *finalName = [pendingName length] ? pendingName
                : ([pendingTvgName length] ? pendingTvgName : [resolvedURI lastPathComponent]);
            if (![finalName length]) finalName = @"Unnamed Channel";

            NSString *hashSeed = [NSString stringWithFormat:@"%@|%@|%@", sid, resolvedURI, finalName];
            NSString *baseId = [NSString stringWithFormat:@"%@:%016llx", sid, (unsigned long long)LWFNV1aHash(hashSeed)];
            NSString *chanId = baseId;
            NSUInteger dupIndex = 2;
            while ([seenChannelIds containsObject:chanId]) {
                chanId = [NSString stringWithFormat:@"%@:%lu", baseId, (unsigned long)dupIndex++];
            }
            [seenChannelIds addObject:chanId];

            LWChannel *ch = [[[LWChannel alloc] init] autorelease];
            [ch setChannelId:chanId];
            [ch setSourceId:sid];
            [ch setName:finalName];
            [ch setTvgId:(pendingTvgId ?: @"")];
            [ch setTvgName:(pendingTvgName ?: @"")];
            [ch setChannelNumber:(pendingChno ?: @"")];
            [ch setGroupTitle:(pendingGroup ?: @"")];
            [ch setLogoLocation:(pendingLogo ?: @"")];
            [ch setStreamURI:resolvedURI];
            [ch setUserAgent:(pendingUA ?: @"")];
            [ch setHttpReferrer:(pendingRef ?: @"")];
            [ch setCatchupDays:pendingCatchup];
            [ch setRadio:pendingRadio];
            [channels addObject:ch];
        } else {
            [warnings addObject:@"Skipped empty stream URI entry"];
        }

        // Reset pending entry state
        pendingName = nil;
        pendingTvgId = nil;
        pendingTvgName = nil;
        pendingChno = nil;
        pendingLogo = nil;
        pendingGroup = nil;
        pendingUA = nil;
        pendingRef = nil;
        pendingCatchup = 0;
        pendingRadio = NO;
    }

    [result setChannels:channels];
    [result setWarnings:warnings];
    return result;
}

+ (NSString *)exportM3UForChannels:(NSArray *)channels {
    NSMutableString *out = [NSMutableString stringWithString:@"#EXTM3U\n"];
    for (LWChannel *ch in channels) {
        if (![ch isKindOfClass:[LWChannel class]]) continue;
        NSString *uri = LWTrimString([ch streamURI]);
        if (![uri length]) continue;

        [out appendString:@"#EXTINF:-1"];
        if ([[ch tvgId] length]) {
            [out appendFormat:@" tvg-id=\"%@\"", LWSanitizeM3UAttrValue([ch tvgId])];
        }
        if ([[ch tvgName] length]) {
            [out appendFormat:@" tvg-name=\"%@\"", LWSanitizeM3UAttrValue([ch tvgName])];
        }
        if ([[ch channelNumber] length]) {
            [out appendFormat:@" tvg-chno=\"%@\"", LWSanitizeM3UAttrValue([ch channelNumber])];
        }
        if ([[ch logoLocation] length]) {
            [out appendFormat:@" tvg-logo=\"%@\"", LWSanitizeM3UAttrValue([ch logoLocation])];
        }
        if ([[ch groupTitle] length]) {
            [out appendFormat:@" group-title=\"%@\"", LWSanitizeM3UAttrValue([ch groupTitle])];
        }
        if ([ch catchupDays] > 0) {
            [out appendFormat:@" catchup-days=\"%ld\"", (long)[ch catchupDays]];
        }
        if ([ch isRadio]) {
            [out appendString:@" radio=\"true\""];
        }
        NSString *disp = [[ch name] length] ? [ch name] : @"Channel";
        disp = [disp stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
        disp = [disp stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
        [out appendFormat:@",%@\n", disp];

        if ([[ch userAgent] length]) {
            [out appendFormat:@"#EXTVLCOPT:http-user-agent=%@\n", [ch userAgent]];
        }
        if ([[ch httpReferrer] length]) {
            [out appendFormat:@"#EXTVLCOPT:http-referrer=%@\n", [ch httpReferrer]];
        }
        [out appendFormat:@"%@\n", uri];
    }
    return out;
}

@end

// ============================================================================
// LWXMLTVParseResult & LWXMLTVParser
// ============================================================================

@implementation LWXMLTVParseResult

- (void)dealloc {
    [programsByChannelId release];
    [channelDisplayNames release];
    [channelIcons release];
    [super dealloc];
}

- (NSDictionary *)programsByChannelId { return programsByChannelId; }
- (void)setProgramsByChannelId:(NSDictionary *)value { NSDictionary *c = [value copy]; [programsByChannelId release]; programsByChannelId = c; }
- (NSDictionary *)channelDisplayNames { return channelDisplayNames; }
- (void)setChannelDisplayNames:(NSDictionary *)value { NSDictionary *c = [value copy]; [channelDisplayNames release]; channelDisplayNames = c; }
- (NSDictionary *)channelIcons { return channelIcons; }
- (void)setChannelIcons:(NSDictionary *)value { NSDictionary *c = [value copy]; [channelIcons release]; channelIcons = c; }
- (NSUInteger)totalPrograms { return totalPrograms; }
- (void)setTotalPrograms:(NSUInteger)value { totalPrograms = value; }

@end

typedef struct {
    NSMutableDictionary *programsByChannel;
    NSMutableDictionary *displayNames;
    NSMutableDictionary *icons;
    NSUInteger totalPrograms;

    NSString *currentChannelId;
    LWProgram *currentProgram;
    NSMutableString *textBuffer;
    BOOL inDisplayName;
    BOOL inTitle;
    BOOL inSubtitle;
    BOOL inDesc;
    BOOL inCategory;
    BOOL inEpisodeNum;
} LWXMLTVParserCtx;

static const gchar *LWFindMarkupAttr(const gchar **names, const gchar **values, const gchar *target) {
    if (!names || !values) return NULL;
    for (gint i = 0; names[i] != NULL; i++) {
        if (strcmp(names[i], target) == 0) {
            return values[i];
        }
    }
    return NULL;
}

static void LWXMLTVStartElement(GMarkupParseContext *context,
                                const gchar *element_name,
                                const gchar **attribute_names,
                                const gchar **attribute_values,
                                gpointer user_data,
                                GError **error) {
    (void)context;
    (void)error;
    LWXMLTVParserCtx *ctx = (LWXMLTVParserCtx *)user_data;

    if (strcmp(element_name, "channel") == 0) {
        const gchar *cid = LWFindMarkupAttr(attribute_names, attribute_values, "id");
        [ctx->currentChannelId release];
        ctx->currentChannelId = cid ? [[NSString stringWithUTF8String:cid] copy] : nil;
    } else if (ctx->currentChannelId && strcmp(element_name, "display-name") == 0) {
        ctx->inDisplayName = YES;
        [ctx->textBuffer setString:@""];
    } else if (ctx->currentChannelId && strcmp(element_name, "icon") == 0) {
        const gchar *src = LWFindMarkupAttr(attribute_names, attribute_values, "src");
        if (src && src[0] && ![ctx->icons objectForKey:ctx->currentChannelId]) {
            NSString *iconStr = LWTrimString([NSString stringWithUTF8String:src]);
            if ([iconStr length]) {
                [ctx->icons setObject:iconStr forKey:ctx->currentChannelId];
            }
        }
    } else if (strcmp(element_name, "programme") == 0) {
        const gchar *chAttr = LWFindMarkupAttr(attribute_names, attribute_values, "channel");
        const gchar *startAttr = LWFindMarkupAttr(attribute_names, attribute_values, "start");
        const gchar *stopAttr = LWFindMarkupAttr(attribute_names, attribute_values, "stop");
        [ctx->currentProgram release];
        ctx->currentProgram = nil;

        if (chAttr && chAttr[0] && startAttr && startAttr[0]) {
            NSString *chStr = LWTrimString([NSString stringWithUTF8String:chAttr]);
            BOOL startOk = NO;
            NSTimeInterval startTs = [LWXMLTVParser parseXMLTVTimestamp:[NSString stringWithUTF8String:startAttr]
                                                                  valid:&startOk];
            BOOL stopOk = NO;
            NSTimeInterval stopTs = 0.0;
            if (stopAttr && stopAttr[0]) {
                stopTs = [LWXMLTVParser parseXMLTVTimestamp:[NSString stringWithUTF8String:stopAttr]
                                                      valid:&stopOk];
            }
            if (startOk && [chStr length]) {
                if (!stopOk || stopTs <= startTs) {
                    stopTs = startTs + 1800.0;
                }
                LWProgram *prog = [[LWProgram alloc] init];
                [prog setChannelTvgId:chStr];
                [prog setStartTimestamp:startTs];
                [prog setStopTimestamp:stopTs];
                [prog setProgramId:[NSString stringWithFormat:@"%@|%.0f", chStr, startTs]];
                ctx->currentProgram = prog;
            }
        }
    } else if (ctx->currentProgram) {
        if (strcmp(element_name, "title") == 0) {
            ctx->inTitle = YES;
            [ctx->textBuffer setString:@""];
        } else if (strcmp(element_name, "sub-title") == 0) {
            ctx->inSubtitle = YES;
            [ctx->textBuffer setString:@""];
        } else if (strcmp(element_name, "desc") == 0) {
            ctx->inDesc = YES;
            [ctx->textBuffer setString:@""];
        } else if (strcmp(element_name, "category") == 0) {
            ctx->inCategory = YES;
            [ctx->textBuffer setString:@""];
        } else if (strcmp(element_name, "episode-num") == 0) {
            ctx->inEpisodeNum = YES;
            [ctx->textBuffer setString:@""];
        }
    }
}

static void LWXMLTVEndElement(GMarkupParseContext *context,
                              const gchar *element_name,
                              gpointer user_data,
                              GError **error) {
    (void)context;
    (void)error;
    LWXMLTVParserCtx *ctx = (LWXMLTVParserCtx *)user_data;

    if (strcmp(element_name, "channel") == 0) {
        [ctx->currentChannelId release];
        ctx->currentChannelId = nil;
        ctx->inDisplayName = NO;
    } else if (strcmp(element_name, "display-name") == 0 && ctx->inDisplayName) {
        NSString *val = LWTrimString(ctx->textBuffer);
        if ([val length] && ctx->currentChannelId && ![ctx->displayNames objectForKey:ctx->currentChannelId]) {
            [ctx->displayNames setObject:val forKey:ctx->currentChannelId];
        }
        ctx->inDisplayName = NO;
    } else if (strcmp(element_name, "programme") == 0) {
        if (ctx->currentProgram) {
            if (![[ctx->currentProgram title] length]) {
                [ctx->currentProgram setTitle:@"Program"];
            }
            NSString *key = [ctx->currentProgram channelTvgId];
            NSMutableArray *arr = [ctx->programsByChannel objectForKey:key];
            if (!arr) {
                arr = [NSMutableArray array];
                [ctx->programsByChannel setObject:arr forKey:key];
            }
            [arr addObject:ctx->currentProgram];
            ctx->totalPrograms++;
            [ctx->currentProgram release];
            ctx->currentProgram = nil;
        }
        ctx->inTitle = NO;
        ctx->inSubtitle = NO;
        ctx->inDesc = NO;
        ctx->inCategory = NO;
        ctx->inEpisodeNum = NO;
    } else if (ctx->currentProgram) {
        NSString *val = LWTrimString(ctx->textBuffer);
        if (strcmp(element_name, "title") == 0 && ctx->inTitle) {
            if ([val length] && ![[ctx->currentProgram title] length]) {
                [ctx->currentProgram setTitle:val];
            }
            ctx->inTitle = NO;
        } else if (strcmp(element_name, "sub-title") == 0 && ctx->inSubtitle) {
            if ([val length] && ![[ctx->currentProgram subtitle] length]) {
                [ctx->currentProgram setSubtitle:val];
            }
            ctx->inSubtitle = NO;
        } else if (strcmp(element_name, "desc") == 0 && ctx->inDesc) {
            if ([val length] && ![[ctx->currentProgram synopsis] length]) {
                [ctx->currentProgram setSynopsis:val];
            }
            ctx->inDesc = NO;
        } else if (strcmp(element_name, "category") == 0 && ctx->inCategory) {
            if ([val length] && ![[ctx->currentProgram category] length]) {
                [ctx->currentProgram setCategory:val];
            }
            ctx->inCategory = NO;
        } else if (strcmp(element_name, "episode-num") == 0 && ctx->inEpisodeNum) {
            if ([val length] && ![[ctx->currentProgram episodeNumber] length]) {
                [ctx->currentProgram setEpisodeNumber:val];
            }
            ctx->inEpisodeNum = NO;
        }
    }
}

static void LWXMLTVText(GMarkupParseContext *context,
                        const gchar *text,
                        gsize text_len,
                        gpointer user_data,
                        GError **error) {
    (void)context;
    (void)error;
    LWXMLTVParserCtx *ctx = (LWXMLTVParserCtx *)user_data;
    if (!text || text_len == 0) return;
    if (ctx->inDisplayName || ctx->inTitle || ctx->inSubtitle ||
        ctx->inDesc || ctx->inCategory || ctx->inEpisodeNum) {
        NSString *chunk = [[[NSString alloc] initWithBytes:text
                                                    length:(NSUInteger)text_len
                                                  encoding:NSUTF8StringEncoding] autorelease];
        if (chunk) [ctx->textBuffer appendString:chunk];
    }
}

static NSComparisonResult LWProgramStartCompare(id a, id b, void *ctx) {
    (void)ctx;
    NSTimeInterval t1 = [(LWProgram *)a startTimestamp];
    NSTimeInterval t2 = [(LWProgram *)b startTimestamp];
    if (t1 < t2) return NSOrderedAscending;
    if (t1 > t2) return NSOrderedDescending;
    return NSOrderedSame;
}

@implementation LWXMLTVParser

+ (NSData *)gunzipData:(NSData *)data error:(NSString **)errorOut {
    const NSUInteger maxBytes = 128U * 1024U * 1024U; // 128 MiB cap
    GZlibDecompressor *decomp = g_zlib_decompressor_new(G_ZLIB_COMPRESSOR_FORMAT_GZIP);
    if (!decomp) {
        if (errorOut) *errorOut = @"Failed to create gzip decompressor";
        return nil;
    }

    NSMutableData *out = [NSMutableData data];
    const uint8_t *inPtr = (const uint8_t *)[data bytes];
    gsize inLen = (gsize)[data length];
    gsize inPos = 0;
    uint8_t buf[65536];

    while (1) {
        gsize bytesRead = 0;
        gsize bytesWritten = 0;
        GError *gerr = NULL;
        GConverterResult res = g_converter_convert(
            G_CONVERTER(decomp),
            inPtr + inPos,
            inLen - inPos,
            buf,
            sizeof(buf),
            G_CONVERTER_INPUT_AT_END,
            &bytesRead,
            &bytesWritten,
            &gerr);

        if (bytesWritten > 0) {
            if ([out length] + bytesWritten > maxBytes) {
                if (gerr) g_error_free(gerr);
                g_object_unref(decomp);
                if (errorOut) *errorOut = @"XMLTV gzip payload exceeds 128 MiB limit";
                return nil;
            }
            [out appendBytes:buf length:(NSUInteger)bytesWritten];
        }
        inPos += bytesRead;

        if (res == G_CONVERTER_FINISHED) {
            break;
        }
        if (res == G_CONVERTER_ERROR) {
            if (errorOut) {
                *errorOut = gerr && gerr->message
                    ? [NSString stringWithFormat:@"Gzip decompression failed: %s", gerr->message]
                    : @"Gzip decompression failed";
            }
            if (gerr) g_error_free(gerr);
            g_object_unref(decomp);
            return nil;
        }
        if (bytesRead == 0 && bytesWritten == 0) {
            g_object_unref(decomp);
            if (errorOut) *errorOut = @"Truncated or corrupt gzip XMLTV stream";
            return nil;
        }
    }

    g_object_unref(decomp);
    return out;
}

+ (NSTimeInterval)parseXMLTVTimestamp:(NSString *)raw valid:(BOOL *)validOut {
    if (validOut) *validOut = NO;
    NSString *trimmed = LWTrimString(raw);
    if (![trimmed length]) return 0.0;

    const char *s = [trimmed UTF8String];
    if (!s) return 0.0;

    // Count leading ASCII digits (expect 12 or 14)
    size_t digitCount = 0;
    while (isdigit((unsigned char)s[digitCount])) digitCount++;
    if (digitCount != 12 && digitCount != 14) return 0.0;

    int year = (s[0]-'0')*1000 + (s[1]-'0')*100 + (s[2]-'0')*10 + (s[3]-'0');
    int mon  = (s[4]-'0')*10 + (s[5]-'0');
    int day  = (s[6]-'0')*10 + (s[7]-'0');
    int hour = (s[8]-'0')*10 + (s[9]-'0');
    int min  = (s[10]-'0')*10 + (s[11]-'0');
    int sec  = (digitCount == 14) ? ((s[12]-'0')*10 + (s[13]-'0')) : 0;

    if (mon < 1 || mon > 12 || day < 1 || day > 31 ||
        hour < 0 || hour > 23 || min < 0 || min > 59 || sec < 0 || sec > 60) {
        return 0.0;
    }

    const char *tz = s + digitCount;
    while (*tz && isspace((unsigned char)*tz)) tz++;

    long offsetSeconds = 0;
    if (*tz == '\0' || strcmp(tz, "Z") == 0 || strcmp(tz, "z") == 0 || strcasecmp(tz, "UTC") == 0) {
        offsetSeconds = 0;
    } else if (*tz == '+' || *tz == '-') {
        int sign = (*tz == '-') ? -1 : 1;
        tz++;
        if (!isdigit((unsigned char)tz[0]) || !isdigit((unsigned char)tz[1])) return 0.0;
        int tzH = (tz[0]-'0')*10 + (tz[1]-'0');
        tz += 2;
        if (*tz == ':') tz++;
        int tzM = 0;
        if (isdigit((unsigned char)tz[0]) && isdigit((unsigned char)tz[1])) {
            tzM = (tz[0]-'0')*10 + (tz[1]-'0');
            tz += 2;
        }
        while (*tz && isspace((unsigned char)*tz)) tz++;
        if (*tz != '\0' || tzH > 23 || tzM > 59) return 0.0;
        offsetSeconds = (long)sign * ((long)tzH * 3600L + (long)tzM * 60L);
    } else {
        return 0.0;
    }

    struct tm tmVal;
    memset(&tmVal, 0, sizeof(tmVal));
    tmVal.tm_year = year - 1900;
    tmVal.tm_mon = mon - 1;
    tmVal.tm_mday = day;
    tmVal.tm_hour = hour;
    tmVal.tm_min = min;
    tmVal.tm_sec = sec;
    tmVal.tm_isdst = 0;

    time_t utcEpoch = timegm(&tmVal);
    if (utcEpoch == (time_t)-1) return 0.0;

    if (validOut) *validOut = YES;
    return (NSTimeInterval)(utcEpoch - (time_t)offsetSeconds);
}

+ (LWXMLTVParseResult *)parseData:(NSData *)data error:(NSString **)errorOut {
    if (errorOut) *errorOut = nil;
    if (!data || ![data length]) {
        if (errorOut) *errorOut = @"XMLTV data is empty";
        return nil;
    }

    NSData *xmlData = data;
    const uint8_t *rawBytes = (const uint8_t *)[data bytes];
    if ([data length] >= 2 && rawBytes[0] == 0x1F && rawBytes[1] == 0x8B) {
        xmlData = [self gunzipData:data error:errorOut];
        if (!xmlData) return nil;
    }

    const char *xmlBytes = (const char *)[xmlData bytes];
    NSUInteger xmlLen = [xmlData length];
    if (!xmlLen) {
        if (errorOut) *errorOut = @"XMLTV document is empty";
        return nil;
    }

    // Ensure valid UTF-8 for GMarkupParseContext (fallback ISO-8859-1 -> UTF-8)
    NSData *utf8Owned = nil;
    if (!g_utf8_validate(xmlBytes, (gssize)xmlLen, NULL)) {
        NSString *latin = [[[NSString alloc] initWithData:xmlData encoding:NSISOLatin1StringEncoding] autorelease];
        if (!latin) {
            if (errorOut) *errorOut = @"XMLTV text is not valid UTF-8 or Latin-1";
            return nil;
        }
        utf8Owned = [latin dataUsingEncoding:NSUTF8StringEncoding];
        xmlBytes = (const char *)[utf8Owned bytes];
        xmlLen = [utf8Owned length];
    }

    LWXMLTVParserCtx ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.programsByChannel = [NSMutableDictionary dictionary];
    ctx.displayNames = [NSMutableDictionary dictionary];
    ctx.icons = [NSMutableDictionary dictionary];
    ctx.textBuffer = [NSMutableString string];

    GMarkupParser parser;
    memset(&parser, 0, sizeof(parser));
    parser.start_element = LWXMLTVStartElement;
    parser.end_element = LWXMLTVEndElement;
    parser.text = LWXMLTVText;

    GMarkupParseContext *markupCtx = g_markup_parse_context_new(&parser, 0, &ctx, NULL);
    GError *gerr = NULL;
    gboolean ok = g_markup_parse_context_parse(markupCtx, xmlBytes, (gssize)xmlLen, &gerr);
    if (ok) {
        ok = g_markup_parse_context_end_parse(markupCtx, &gerr);
    }
    g_markup_parse_context_free(markupCtx);
    [ctx.currentChannelId release];
    [ctx.currentProgram release];

    if (!ok) {
        if (errorOut) {
            *errorOut = gerr && gerr->message
                ? [NSString stringWithFormat:@"XMLTV parse error: %s", gerr->message]
                : @"Invalid XMLTV markup";
        }
        if (gerr) g_error_free(gerr);
        return nil;
    }

    NSMutableDictionary *sortedPrograms = [NSMutableDictionary dictionary];
    for (NSString *chKey in [ctx.programsByChannel allKeys]) {
        NSArray *unsorted = [ctx.programsByChannel objectForKey:chKey];
        NSArray *sorted = [unsorted sortedArrayUsingFunction:LWProgramStartCompare context:NULL];
        [sortedPrograms setObject:sorted forKey:chKey];
    }

    LWXMLTVParseResult *result = [[[LWXMLTVParseResult alloc] init] autorelease];
    [result setProgramsByChannelId:sortedPrograms];
    [result setChannelDisplayNames:ctx.displayNames];
    [result setChannelIcons:ctx.icons];
    [result setTotalPrograms:ctx.totalPrograms];
    return result;
}

@end

// ============================================================================
// LWSourceFetcher
// ============================================================================

@interface LWSourceFetchJob : NSObject {
@public
    NSString *sourceId;
    NSString *m3uLocation;
    NSString *epgLocation;
    NSString *autoEPGLocation;
    BOOL ignoreEmbeddedEPG;
    BOOL offlineOnly;
    BOOL canceled;
    NSTask *activeTask;

    NSData *m3uData;
    NSData *epgData;
    NSString *resolvedM3U;
    NSString *resolvedEPG;
    NSString *errorMessage;
}
- (BOOL)isCanceled;
- (void)cancel;
- (void)setActiveTask:(NSTask *)task;
@end

@implementation LWSourceFetchJob

- (void)dealloc {
    [sourceId release];
    [m3uLocation release];
    [epgLocation release];
    [autoEPGLocation release];
    [activeTask release];
    [m3uData release];
    [epgData release];
    [resolvedM3U release];
    [resolvedEPG release];
    [errorMessage release];
    [super dealloc];
}

- (BOOL)isCanceled {
    @synchronized(self) {
        return canceled;
    }
}

- (void)cancel {
    @synchronized(self) {
        canceled = YES;
        if (activeTask && [activeTask isRunning]) {
            [activeTask terminate];
        }
    }
}

- (void)setActiveTask:(NSTask *)task {
    @synchronized(self) {
        [task retain];
        [activeTask release];
        activeTask = task;
    }
}

@end

@implementation LWSourceFetcher

- (id)initWithDelegate:(id<LWSourceFetcherDelegate>)aDelegate {
    self = [super init];
    if (!self) return nil;
    delegate = aDelegate;
    activeTasks = [[NSMutableDictionary alloc] init];
    offlineOnly = (getenv("LUMEN_PERSONAL") == NULL && getenv("LUMEN_TV_ALLOW_NETWORK") == NULL);
    return self;
}

- (void)dealloc {
    [self cancelAll];
    [activeTasks release];
    [super dealloc];
}

- (void)setDelegate:(id<LWSourceFetcherDelegate>)aDelegate {
    delegate = aDelegate;
}

- (BOOL)isOfflineOnly { return offlineOnly; }
- (void)setOfflineOnly:(BOOL)flag { offlineOnly = flag; }

- (BOOL)isFetching {
    return [activeTasks count] > 0;
}

- (void)cancelSourceId:(NSString *)sourceId {
    if (![sourceId length]) return;
    LWSourceFetchJob *job = [activeTasks objectForKey:sourceId];
    if (job) {
        [job cancel];
        [activeTasks removeObjectForKey:sourceId];
    }
}

- (void)cancelAll {
    for (NSString *sid in [activeTasks allKeys]) {
        LWSourceFetchJob *job = [activeTasks objectForKey:sid];
        [job cancel];
    }
    [activeTasks removeAllObjects];
}

+ (NSData *)loadLocationSynchronously:(NSString *)location
                          offlineOnly:(BOOL)offline
                         resolvedPath:(NSString **)resolvedOut
                                error:(NSString **)errorOut
                              jobHook:(LWSourceFetchJob *)job {
    if (resolvedOut) *resolvedOut = nil;
    if (errorOut) *errorOut = nil;

    NSString *trimmed = LWTrimString(location);
    if (![trimmed length]) {
        if (errorOut) *errorOut = @"Source location is empty";
        return nil;
    }

    if ([job isCanceled]) {
        if (errorOut) *errorOut = @"Canceled";
        return nil;
    }

    if (LWIsHTTPURL(trimmed)) {
        BOOL allowLocalhost = (getenv("LUMEN_TV_ALLOW_LOCALHOST") != NULL) && LWIsLocalhostHTTPURL(trimmed);
        if (offline && !allowLocalhost) {
            if (errorOut) *errorOut = @"Network fetching disabled in offline mode";
            return nil;
        }

        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *curlPath = @"/usr/bin/curl";
        if (![fm isExecutableFileAtPath:curlPath]) {
            if ([fm isExecutableFileAtPath:@"/bin/curl"]) curlPath = @"/bin/curl";
            else {
                if (errorOut) *errorOut = @"curl executable not found";
                return nil;
            }
        }

        NSTask *task = [[[NSTask alloc] init] autorelease];
        NSPipe *outPipe = [NSPipe pipe];
        NSPipe *errPipe = [NSPipe pipe];
        [task setLaunchPath:curlPath];
        [task setArguments:[NSArray arrayWithObjects:
            @"-fsSL",
            @"--max-time", @"25",
            @"--max-filesize", @"67108864",
            @"--retry", @"1",
            @"-A", @"LumenWatch/1.0",
            @"--",
            trimmed,
            nil]];
        [task setStandardOutput:outPipe];
        [task setStandardError:errPipe];

        NSData *outData = nil;
        NSData *errData = nil;
        int exitCode = -1;
        NSString *launchErr = nil;

        NS_DURING
            @synchronized(job) {
                if ([job isCanceled]) {
                    launchErr = @"Canceled";
                } else {
                    [task launch];
                    [job setActiveTask:task];
                }
            }
            if (!launchErr) {
                outData = [[outPipe fileHandleForReading] readDataToEndOfFile];
                errData = [[errPipe fileHandleForReading] readDataToEndOfFile];
                [task waitUntilExit];
                exitCode = [task terminationStatus];
            }
        NS_HANDLER
            launchErr = [NSString stringWithFormat:@"Failed to run curl: %@", [localException reason]];
        NS_ENDHANDLER
        [job setActiveTask:nil];

        if (launchErr) {
            if (errorOut) *errorOut = launchErr;
            return nil;
        }
        if ([job isCanceled]) {
            if (errorOut) *errorOut = @"Canceled";
            return nil;
        }
        if (exitCode != 0) {
            NSString *errText = errData && [errData length]
                ? [[[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding] autorelease]
                : @"";
            errText = LWTrimString(errText);
            if (![errText length]) {
                errText = [NSString stringWithFormat:@"Could not download %@ (curl exit %d)",
                    LWRedactQueryString(trimmed), exitCode];
            } else {
                // Redact any query string echoed in curl stderr
                NSRange q = [errText rangeOfString:@"?"];
                if (q.location != NSNotFound) {
                    NSRange spaceAfter = [errText rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]
                                                                  options:0
                                                                    range:NSMakeRange(q.location, [errText length] - q.location)];
                    NSUInteger endIdx = (spaceAfter.location == NSNotFound) ? [errText length] : spaceAfter.location;
                    errText = [errText stringByReplacingCharactersInRange:NSMakeRange(q.location, endIdx - q.location)
                                                              withString:@"?[redacted]"];
                }
            }
            if (errorOut) *errorOut = errText;
            return nil;
        }
        if (resolvedOut) *resolvedOut = trimmed;
        return outData ?: [NSData data];
    }

    // Local file path or file:// URI
    NSString *localPath = trimmed;
    if ([[trimmed lowercaseString] hasPrefix:@"file://"]) {
        NSString *p = [trimmed substringFromIndex:7];
        if ([p hasPrefix:@"localhost/"]) p = [p substringFromIndex:9];
        localPath = [p stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding] ?: p;
    } else if (LWHasURIScheme(trimmed)) {
        if (errorOut) *errorOut = [NSString stringWithFormat:@"Unsupported URI scheme for %@", LWRedactQueryString(trimmed)];
        return nil;
    }

    localPath = [[localPath stringByExpandingTildeInPath] stringByStandardizingPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:localPath isDirectory:&isDir]) {
        if (errorOut) {
            *errorOut = [NSString stringWithFormat:@"File not found: %@", localPath];
        }
        return nil;
    }
    if (isDir) {
        if (errorOut) {
            *errorOut = [NSString stringWithFormat:@"Path is a directory: %@", localPath];
        }
        return nil;
    }
    NSData *fileData = [NSData dataWithContentsOfFile:localPath];
    if (!fileData) {
        if (errorOut) {
            *errorOut = [NSString stringWithFormat:@"Could not read %@", localPath];
        }
        return nil;
    }
    if (resolvedOut) *resolvedOut = localPath;
    return fileData;
}

+ (NSData *)loadLocationSynchronously:(NSString *)location
                          offlineOnly:(BOOL)offlineOnly
                         resolvedPath:(NSString **)resolvedOut
                                error:(NSString **)errorOut {
    return [self loadLocationSynchronously:location
                               offlineOnly:offlineOnly
                              resolvedPath:resolvedOut
                                     error:errorOut
                                   jobHook:nil];
}

- (void)fetchSource:(LWSource *)source {
    if (!source || ![[source sourceId] length]) return;
    NSString *sid = [source sourceId];
    [self cancelSourceId:sid];

    LWSourceFetchJob *job = [[[LWSourceFetchJob alloc] init] autorelease];
    job->sourceId = [sid copy];
    job->m3uLocation = [[source m3uLocation] copy];
    job->epgLocation = [[source epgLocation] copy];
    job->autoEPGLocation = [[source autoEPGLocation] copy];
    job->ignoreEmbeddedEPG = [source ignoreEmbeddedEPG];
    job->offlineOnly = offlineOnly;

    [activeTasks setObject:job forKey:sid];
    [NSThread detachNewThreadSelector:@selector(fetchWorker:) toTarget:self withObject:job];
}

- (void)fetchWorker:(LWSourceFetchJob *)job {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];

    NSString *resolvedM3U = nil;
    NSString *m3uErr = nil;
    NSData *m3uData = [LWSourceFetcher loadLocationSynchronously:job->m3uLocation
                                                     offlineOnly:job->offlineOnly
                                                    resolvedPath:&resolvedM3U
                                                           error:&m3uErr
                                                         jobHook:job];

    if (![job isCanceled] && m3uData) {
        job->m3uData = [m3uData retain];
        job->resolvedM3U = [resolvedM3U copy];

        // Determine EPG location: explicit epgLocation > embedded url-tvg > autoEPGLocation
        NSString *epgLoc = LWTrimString(job->epgLocation);
        if (![epgLoc length] && !job->ignoreEmbeddedEPG) {
            NSString *bPath = LWIsHTTPURL(resolvedM3U) ? nil : resolvedM3U;
            NSString *bURL = LWIsHTTPURL(resolvedM3U) ? resolvedM3U : nil;
            LWM3UParseResult *preview = [LWM3UParser parseData:m3uData
                                                       sourceId:job->sourceId
                                                       basePath:bPath
                                                        baseURL:bURL];
            epgLoc = LWTrimString([preview embeddedEPGURL]);
        }
        if (![epgLoc length] && !job->ignoreEmbeddedEPG) {
            epgLoc = LWTrimString(job->autoEPGLocation);
        }

        if ([epgLoc length] && ![job isCanceled]) {
            NSString *resolvedEPG = nil;
            NSString *epgErr = nil;
            NSData *epgData = [LWSourceFetcher loadLocationSynchronously:epgLoc
                                                             offlineOnly:job->offlineOnly
                                                            resolvedPath:&resolvedEPG
                                                                   error:&epgErr
                                                                 jobHook:job];
            if (epgData) {
                job->epgData = [epgData retain];
                job->resolvedEPG = [resolvedEPG copy];
            } else if (epgErr && ![job isCanceled]) {
                job->errorMessage = [[NSString stringWithFormat:@"EPG fetch failed: %@", epgErr] copy];
            }
        }
    } else if (![job isCanceled]) {
        job->errorMessage = [(m3uErr ?: @"Failed to load playlist") copy];
    }

    [self performSelectorOnMainThread:@selector(completeJobOnMainThread:) withObject:job waitUntilDone:NO];
    [pool drain];
}

- (void)completeJobOnMainThread:(LWSourceFetchJob *)job {
    LWSourceFetchJob *active = [activeTasks objectForKey:job->sourceId];
    if (active != job || [job isCanceled]) {
        return;
    }
    [activeTasks removeObjectForKey:job->sourceId];
    [delegate sourceFetcher:self
          didFinishSourceId:job->sourceId
                    m3uData:job->m3uData
                    epgData:job->epgData
                resolvedM3U:job->resolvedM3U
                resolvedEPG:job->resolvedEPG
                      error:job->errorMessage];
}

@end

// ============================================================================
// LWLibrary & Undo/Redo
// ============================================================================

typedef enum {
    LWUndoKindFavorites = 0,
    LWUndoKindTrashRecording = 1
} LWUndoKind;

@interface LWLibraryUndoAction : NSObject {
@public
    LWUndoKind kind;
    NSString *actionName;
    NSArray *beforeFavorites;
    NSArray *afterFavorites;

    LWRecording *recording;
    NSUInteger recordingIndex;
    NSString *originalPath;
    NSString *trashedPath;
}
@end

@implementation LWLibraryUndoAction
- (void)dealloc {
    [actionName release];
    [beforeFavorites release];
    [afterFavorites release];
    [recording release];
    [originalPath release];
    [trashedPath release];
    [super dealloc];
}
@end

@implementation LWLibrary

- (id)init {
    self = [super init];
    if (!self) return nil;
    sources = [[NSMutableArray alloc] init];
    channels = [[NSMutableArray alloc] init];
    channelById = [[NSMutableDictionary alloc] init];
    favoriteIds = [[NSMutableArray alloc] init];
    recentIds = [[NSMutableArray alloc] init];
    recordings = [[NSMutableArray alloc] init];
    undoStack = [[NSMutableArray alloc] init];
    redoStack = [[NSMutableArray alloc] init];
    programsByTvgId = [[NSMutableDictionary alloc] init];
    normalizedNameToTvgId = [[NSMutableDictionary alloc] init];
    return self;
}

- (void)dealloc {
    [sources release];
    [channels release];
    [channelById release];
    [favoriteIds release];
    [recentIds release];
    [recordings release];
    [undoStack release];
    [redoStack release];
    [programsByTvgId release];
    [normalizedNameToTvgId release];
    [super dealloc];
}

- (void)pushUndoAction:(LWLibraryUndoAction *)action {
    [undoStack addObject:action];
    if ([undoStack count] > 50) {
        [undoStack removeObjectAtIndex:0];
    }
    [redoStack removeAllObjects];
}

// --- Sources ---

- (NSArray *)sources {
    return [[sources copy] autorelease];
}

- (LWSource *)sourceForId:(NSString *)sourceId {
    if (![sourceId length]) return nil;
    for (LWSource *s in sources) {
        if ([[s sourceId] isEqualToString:sourceId]) return s;
    }
    return nil;
}

- (void)addOrUpdateSource:(LWSource *)source {
    if (!source || ![[source sourceId] length]) return;
    for (NSUInteger i = 0; i < [sources count]; i++) {
        if ([[[sources objectAtIndex:i] sourceId] isEqualToString:[source sourceId]]) {
            [sources replaceObjectAtIndex:i withObject:source];
            return;
        }
    }
    [sources addObject:source];
}

- (BOOL)removeSourceId:(NSString *)sourceId {
    if (![sourceId length]) return NO;
    BOOL removed = NO;
    for (NSUInteger i = 0; i < [sources count]; i++) {
        if ([[[sources objectAtIndex:i] sourceId] isEqualToString:sourceId]) {
            [sources removeObjectAtIndex:i];
            removed = YES;
            break;
        }
    }
    if (removed) {
        [self replaceChannels:[NSArray array] forSourceId:sourceId];
    }
    return removed;
}

// --- Channels & EPG ---

- (void)replaceChannels:(NSArray *)newChannels forSourceId:(NSString *)sourceId {
    NSString *sid = sourceId ?: @"";
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:[channels count]];
    for (LWChannel *ch in channels) {
        if ([[ch sourceId] isEqualToString:sid]) {
            [channelById removeObjectForKey:[ch channelId]];
        } else {
            [kept addObject:ch];
        }
    }
    [channels setArray:kept];

    NSUInteger addedCount = 0;
    for (LWChannel *ch in newChannels) {
        if (![ch isKindOfClass:[LWChannel class]]) continue;
        if (![[ch channelId] length]) continue;
        if (![[ch sourceId] length] && [sid length]) [ch setSourceId:sid];
        [channels addObject:ch];
        [channelById setObject:ch forKey:[ch channelId]];
        addedCount++;
    }

    LWSource *src = [self sourceForId:sid];
    if (src) {
        [src setChannelCount:addedCount];
    }
}

- (void)mergeEPGResult:(LWXMLTVParseResult *)epg forSourceId:(NSString *)sourceId {
    if (!epg) return;
    NSDictionary *progMap = [epg programsByChannelId];
    for (NSString *chKey in [progMap allKeys]) {
        NSArray *progs = [progMap objectForKey:chKey];
        if (![progs count]) continue;
        [programsByTvgId setObject:progs forKey:chKey];
        NSString *normId = LWNormalizeEPGKey(chKey);
        if ([normId length]) {
            [normalizedNameToTvgId setObject:chKey forKey:normId];
        }
    }

    NSDictionary *dispNames = [epg channelDisplayNames];
    for (NSString *chKey in [dispNames allKeys]) {
        NSString *disp = [dispNames objectForKey:chKey];
        NSString *normDisp = LWNormalizeEPGKey(disp);
        if ([normDisp length]) {
            [normalizedNameToTvgId setObject:chKey forKey:normDisp];
        }
    }

    LWSource *src = [self sourceForId:sourceId];
    if (src) {
        [src setProgramCount:[epg totalPrograms]];
    }
}

- (NSArray *)allChannels {
    return [[channels copy] autorelease];
}

- (LWChannel *)channelForId:(NSString *)channelId {
    if (![channelId length]) return nil;
    return [channelById objectForKey:channelId];
}

- (NSArray *)groupTitles {
    NSMutableArray *groups = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (LWChannel *ch in channels) {
        NSString *g = LWTrimString([ch groupTitle]);
        if ([g length] && ![seen containsObject:g]) {
            [seen addObject:g];
            [groups addObject:g];
        }
    }
    return groups;
}

- (NSArray *)channelsMatchingScope:(NSString *)scopeKey query:(NSString *)query {
    NSMutableArray *scoped = [NSMutableArray array];
    NSString *scope = LWTrimString(scopeKey);

    if (![scope length] || [scope isEqualToString:@"all"]) {
        [scoped addObjectsFromArray:channels];
    } else if ([scope isEqualToString:@"favorites"]) {
        for (NSString *fid in favoriteIds) {
            LWChannel *ch = [channelById objectForKey:fid];
            if (ch) [scoped addObject:ch];
        }
    } else if ([scope isEqualToString:@"recent"]) {
        for (NSString *rid in recentIds) {
            LWChannel *ch = [channelById objectForKey:rid];
            if (ch) [scoped addObject:ch];
        }
    } else if ([scope hasPrefix:@"source:"]) {
        NSString *sid = [scope substringFromIndex:7];
        for (LWChannel *ch in channels) {
            if ([[ch sourceId] isEqualToString:sid]) [scoped addObject:ch];
        }
    } else if ([scope hasPrefix:@"group:"]) {
        NSString *grp = [scope substringFromIndex:6];
        for (LWChannel *ch in channels) {
            if ([[ch groupTitle] isEqualToString:grp]) [scoped addObject:ch];
        }
    } else {
        [scoped addObjectsFromArray:channels];
    }

    NSString *q = LWTrimString(query);
    if (![q length]) return scoped;

    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSMutableArray *filtered = [NSMutableArray array];
    for (LWChannel *ch in scoped) {
        BOOL match = NO;
        if ([[ch name] rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) match = YES;
        else if ([[ch groupTitle] rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) match = YES;
        else if ([[ch channelNumber] rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) match = YES;
        else {
            LWProgram *cur = [self currentProgramForChannel:ch at:now];
            if (cur && [[cur title] rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) {
                match = YES;
            }
        }
        if (match) [filtered addObject:ch];
    }
    return filtered;
}

// --- Favorites & Recents ---

- (NSArray *)favoriteIds {
    return [[favoriteIds copy] autorelease];
}

- (BOOL)isFavoriteChannelId:(NSString *)channelId {
    if (![channelId length]) return NO;
    return [favoriteIds containsObject:channelId];
}

- (void)setFavorite:(BOOL)fav forChannelId:(NSString *)channelId {
    if (![channelId length]) return;
    BOOL has = [favoriteIds containsObject:channelId];
    if (has == fav) return;

    NSArray *before = [[favoriteIds copy] autorelease];
    if (fav) {
        [favoriteIds addObject:channelId];
    } else {
        [favoriteIds removeObject:channelId];
    }
    NSArray *after = [[favoriteIds copy] autorelease];

    LWLibraryUndoAction *act = [[[LWLibraryUndoAction alloc] init] autorelease];
    act->kind = LWUndoKindFavorites;
    act->actionName = [(fav ? @"Add Favorite" : @"Remove Favorite") copy];
    act->beforeFavorites = [before copy];
    act->afterFavorites = [after copy];
    [self pushUndoAction:act];
}

- (void)toggleFavoriteForChannelId:(NSString *)channelId {
    [self setFavorite:![self isFavoriteChannelId:channelId] forChannelId:channelId];
}

- (BOOL)moveFavoriteChannelId:(NSString *)channelId byOffset:(NSInteger)delta {
    if (![channelId length] || delta == 0) return NO;
    NSUInteger idx = [favoriteIds indexOfObject:channelId];
    if (idx == NSNotFound) return NO;
    NSInteger target = (NSInteger)idx + delta;
    if (target < 0 || target >= (NSInteger)[favoriteIds count]) return NO;

    NSArray *before = [[favoriteIds copy] autorelease];
    NSString *held = [[favoriteIds objectAtIndex:idx] retain];
    [favoriteIds removeObjectAtIndex:idx];
    [favoriteIds insertObject:held atIndex:(NSUInteger)target];
    [held release];
    NSArray *after = [[favoriteIds copy] autorelease];

    LWLibraryUndoAction *act = [[[LWLibraryUndoAction alloc] init] autorelease];
    act->kind = LWUndoKindFavorites;
    act->actionName = [@"Reorder Favorites" copy];
    act->beforeFavorites = [before copy];
    act->afterFavorites = [after copy];
    [self pushUndoAction:act];
    return YES;
}

- (void)restoreDefaultFavoritesFromChannels:(NSArray *)seedChannels {
    NSArray *sourceList = [seedChannels count] ? seedChannels : channels;
    NSMutableArray *defaults = [NSMutableArray array];
    for (LWChannel *ch in sourceList) {
        if (![ch isKindOfClass:[LWChannel class]]) continue;
        NSString *cid = [ch channelId];
        if ([cid length] && ![defaults containsObject:cid]) {
            [defaults addObject:cid];
            if ([defaults count] >= 3) break;
        }
    }
    if ([defaults isEqualToArray:favoriteIds]) return;

    NSArray *before = [[favoriteIds copy] autorelease];
    [favoriteIds setArray:defaults];
    NSArray *after = [[favoriteIds copy] autorelease];

    LWLibraryUndoAction *act = [[[LWLibraryUndoAction alloc] init] autorelease];
    act->kind = LWUndoKindFavorites;
    act->actionName = [@"Restore Default Favorites" copy];
    act->beforeFavorites = [before copy];
    act->afterFavorites = [after copy];
    [self pushUndoAction:act];
}

- (NSArray *)recentIds {
    return [[recentIds copy] autorelease];
}

- (void)recordRecentChannelId:(NSString *)channelId {
    if (![channelId length]) return;
    [recentIds removeObject:channelId];
    [recentIds insertObject:channelId atIndex:0];
    while ([recentIds count] > 20) {
        [recentIds removeLastObject];
    }
}

// --- EPG Lookup ---

- (NSString *)resolvedEPGKeyForChannel:(LWChannel *)channel {
    if (!channel) return nil;

    NSString *candidates[3] = {
        [channel tvgId],
        [channel tvgName],
        [channel name]
    };

    for (int i = 0; i < 3; i++) {
        NSString *raw = LWTrimString(candidates[i]);
        if (![raw length]) continue;
        if ([programsByTvgId objectForKey:raw]) return raw;
        NSString *norm = LWNormalizeEPGKey(raw);
        NSString *mapped = [normalizedNameToTvgId objectForKey:norm];
        if ([mapped length] && [programsByTvgId objectForKey:mapped]) {
            return mapped;
        }
    }
    return nil;
}

- (LWProgram *)currentProgramForChannel:(LWChannel *)channel at:(NSTimeInterval)timestamp {
    NSString *key = [self resolvedEPGKeyForChannel:channel];
    if (!key) return nil;
    NSArray *progs = [programsByTvgId objectForKey:key];
    for (LWProgram *p in progs) {
        if ([p isAiringAt:timestamp]) return p;
        if ([p startTimestamp] > timestamp) break;
    }
    return nil;
}

- (LWProgram *)nextProgramForChannel:(LWChannel *)channel at:(NSTimeInterval)timestamp {
    NSString *key = [self resolvedEPGKeyForChannel:channel];
    if (!key) return nil;
    NSArray *progs = [programsByTvgId objectForKey:key];
    for (LWProgram *p in progs) {
        if ([p startTimestamp] > timestamp) return p;
    }
    return nil;
}

- (NSArray *)programsForChannel:(LWChannel *)channel
                           from:(NSTimeInterval)startTime
                             to:(NSTimeInterval)endTime {
    NSMutableArray *res = [NSMutableArray array];
    NSString *key = [self resolvedEPGKeyForChannel:channel];
    if (!key) return res;
    NSArray *progs = [programsByTvgId objectForKey:key];
    for (LWProgram *p in progs) {
        if ([p startTimestamp] >= endTime) break;
        if ([p stopTimestamp] > startTime && [p startTimestamp] < endTime) {
            [res addObject:p];
        }
    }
    return res;
}

// --- Recordings ---

- (NSArray *)recordings {
    return [[recordings copy] autorelease];
}

- (LWRecording *)recordingForId:(NSString *)recordingId {
    if (![recordingId length]) return nil;
    for (LWRecording *r in recordings) {
        if ([[r recordingId] isEqualToString:recordingId]) return r;
    }
    return nil;
}

- (void)addOrUpdateRecording:(LWRecording *)rec {
    if (!rec || ![[rec recordingId] length]) return;
    for (NSUInteger i = 0; i < [recordings count]; i++) {
        if ([[[recordings objectAtIndex:i] recordingId] isEqualToString:[rec recordingId]]) {
            [recordings replaceObjectAtIndex:i withObject:rec];
            return;
        }
    }
    [recordings insertObject:rec atIndex:0];
}

- (BOOL)trashRecordingId:(NSString *)recordingId
          trashDirectory:(NSString *)trashDir
                   error:(NSString **)errorOut {
    if (errorOut) *errorOut = nil;
    if (![recordingId length]) {
        if (errorOut) *errorOut = @"Recording ID is empty";
        return NO;
    }

    NSUInteger foundIdx = NSNotFound;
    LWRecording *foundRec = nil;
    for (NSUInteger i = 0; i < [recordings count]; i++) {
        LWRecording *r = [recordings objectAtIndex:i];
        if ([[r recordingId] isEqualToString:recordingId]) {
            foundIdx = i;
            foundRec = r;
            break;
        }
    }
    if (!foundRec) {
        if (errorOut) *errorOut = @"Recording not found";
        return NO;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *srcPath = [foundRec filePath];
    NSString *dstPath = nil;

    if ([srcPath length] && [fm fileExistsAtPath:srcPath]) {
        NSString *dir = LWTrimString(trashDir);
        if (![dir length]) {
            dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"LumenWatchTrash"];
        }
        NSError *nsErr = nil;
        if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&nsErr]) {
            if (errorOut) *errorOut = nsErr ? [nsErr localizedDescription] : @"Could not create Trash folder";
            return NO;
        }

        NSString *baseName = [srcPath lastPathComponent];
        NSString *stem = [baseName stringByDeletingPathExtension];
        NSString *ext = [baseName pathExtension];
        dstPath = [dir stringByAppendingPathComponent:baseName];
        NSUInteger suffix = 1;
        while ([fm fileExistsAtPath:dstPath]) {
            NSString *cand = [ext length]
                ? [NSString stringWithFormat:@"%@-%lu.%@", stem, (unsigned long)suffix++, ext]
                : [NSString stringWithFormat:@"%@-%lu", stem, (unsigned long)suffix++];
            dstPath = [dir stringByAppendingPathComponent:cand];
        }

        if (![fm moveItemAtPath:srcPath toPath:dstPath error:&nsErr]) {
            if (errorOut) *errorOut = nsErr ? [nsErr localizedDescription] : @"Could not move recording to Trash";
            return NO;
        }
    }

    LWLibraryUndoAction *act = [[[LWLibraryUndoAction alloc] init] autorelease];
    act->kind = LWUndoKindTrashRecording;
    act->actionName = [@"Move Recording to Trash" copy];
    act->recording = [foundRec retain];
    act->recordingIndex = foundIdx;
    act->originalPath = [srcPath copy];
    act->trashedPath = [dstPath copy];

    [recordings removeObjectAtIndex:foundIdx];
    [self pushUndoAction:act];
    return YES;
}

// --- Undo / Redo ---

- (BOOL)canUndo { return [undoStack count] > 0; }
- (BOOL)canRedo { return [redoStack count] > 0; }

- (NSString *)undoActionName {
    LWLibraryUndoAction *act = [undoStack lastObject];
    return act ? act->actionName : nil;
}

- (NSString *)redoActionName {
    LWLibraryUndoAction *act = [redoStack lastObject];
    return act ? act->actionName : nil;
}

- (BOOL)performUndo {
    LWLibraryUndoAction *act = [[undoStack lastObject] retain];
    if (!act) return NO;
    [undoStack removeLastObject];

    BOOL ok = YES;
    if (act->kind == LWUndoKindFavorites) {
        [favoriteIds setArray:(act->beforeFavorites ?: [NSArray array])];
    } else if (act->kind == LWUndoKindTrashRecording) {
        NSFileManager *fm = [NSFileManager defaultManager];
        if ([act->trashedPath length] && [fm fileExistsAtPath:act->trashedPath] && [act->originalPath length]) {
            NSString *parent = [act->originalPath stringByDeletingLastPathComponent];
            [fm createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:nil error:NULL];
            if (![fm fileExistsAtPath:act->originalPath]) {
                ok = [fm moveItemAtPath:act->trashedPath toPath:act->originalPath error:NULL];
            } else {
                ok = NO;
            }
        }
        if (ok && act->recording) {
            NSUInteger idx = MIN(act->recordingIndex, [recordings count]);
            [recordings insertObject:act->recording atIndex:idx];
        }
    }

    if (ok) {
        [redoStack addObject:act];
    } else {
        [undoStack addObject:act];
    }
    [act release];
    return ok;
}

- (BOOL)performRedo {
    LWLibraryUndoAction *act = [[redoStack lastObject] retain];
    if (!act) return NO;
    [redoStack removeLastObject];

    BOOL ok = YES;
    if (act->kind == LWUndoKindFavorites) {
        [favoriteIds setArray:(act->afterFavorites ?: [NSArray array])];
    } else if (act->kind == LWUndoKindTrashRecording) {
        NSFileManager *fm = [NSFileManager defaultManager];
        if ([act->originalPath length] && [fm fileExistsAtPath:act->originalPath] && [act->trashedPath length]) {
            NSString *parent = [act->trashedPath stringByDeletingLastPathComponent];
            [fm createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:nil error:NULL];
            ok = [fm moveItemAtPath:act->originalPath toPath:act->trashedPath error:NULL];
        }
        if (ok && act->recording) {
            [recordings removeObject:act->recording];
        }
    }

    if (ok) {
        [undoStack addObject:act];
    } else {
        [redoStack addObject:act];
    }
    [act release];
    return ok;
}

// --- Checkpoints ---

- (NSDictionary *)checkpointDictionary {
    NSMutableArray *srcList = [NSMutableArray arrayWithCapacity:[sources count]];
    for (LWSource *s in sources) {
        [srcList addObject:[s propertyList]];
    }

    NSUInteger chCap = MIN([channels count], (NSUInteger)2500);
    NSMutableArray *chList = [NSMutableArray arrayWithCapacity:chCap];
    for (NSUInteger i = 0; i < chCap; i++) {
        [chList addObject:[[channels objectAtIndex:i] propertyList]];
    }

    NSMutableArray *recList = [NSMutableArray arrayWithCapacity:[recordings count]];
    for (LWRecording *r in recordings) {
        [recList addObject:[r propertyList]];
    }

    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInteger:1], @"version",
        srcList, @"sources",
        chList, @"channels",
        [[favoriteIds copy] autorelease], @"favoriteIds",
        [[recentIds copy] autorelease], @"recentIds",
        recList, @"recordings",
        nil];
}

- (void)restoreFromCheckpointDictionary:(NSDictionary *)dict {
    [sources removeAllObjects];
    [channels removeAllObjects];
    [channelById removeAllObjects];
    [favoriteIds removeAllObjects];
    [recentIds removeAllObjects];
    [recordings removeAllObjects];
    [undoStack removeAllObjects];
    [redoStack removeAllObjects];

    if (![dict isKindOfClass:[NSDictionary class]]) return;

    NSArray *srcArr = [dict objectForKey:@"sources"];
    if ([srcArr isKindOfClass:[NSArray class]]) {
        for (id item in srcArr) {
            LWSource *s = [LWSource fromPropertyList:item];
            if (s) [sources addObject:s];
        }
    }

    NSArray *chArr = [dict objectForKey:@"channels"];
    if ([chArr isKindOfClass:[NSArray class]]) {
        for (id item in chArr) {
            LWChannel *ch = [LWChannel fromPropertyList:item];
            if (ch && [[ch channelId] length]) {
                [channels addObject:ch];
                [channelById setObject:ch forKey:[ch channelId]];
            }
        }
    }

    NSArray *favArr = [dict objectForKey:@"favoriteIds"];
    if ([favArr isKindOfClass:[NSArray class]]) {
        for (id item in favArr) {
            if ([item isKindOfClass:[NSString class]] && [item length] && ![favoriteIds containsObject:item]) {
                [favoriteIds addObject:item];
            }
        }
    }

    NSArray *recArr = [dict objectForKey:@"recentIds"];
    if ([recArr isKindOfClass:[NSArray class]]) {
        for (id item in recArr) {
            if ([item isKindOfClass:[NSString class]] && [item length] && ![recentIds containsObject:item]) {
                [recentIds addObject:item];
            }
        }
    }

    NSArray *recs = [dict objectForKey:@"recordings"];
    if ([recs isKindOfClass:[NSArray class]]) {
        for (id item in recs) {
            LWRecording *rec = [LWRecording fromPropertyList:item];
            if (!rec) continue;
            if ([rec status] == LWRecordingActive) {
                struct stat st;
                const char *fp = [[rec filePath] length] ? [[rec filePath] fileSystemRepresentation] : NULL;
                if (fp && stat(fp, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0) {
                    [rec setStatus:LWRecordingCompleted];
                    [rec setByteSize:(unsigned long long)st.st_size];
                } else {
                    [rec setStatus:LWRecordingFailed];
                    if (![[rec errorMessage] length]) {
                        [rec setErrorMessage:@"Recording interrupted before completion"];
                    }
                }
            }
            [recordings addObject:rec];
        }
    }
}

@end
