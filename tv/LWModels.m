// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Watch (IPTV) — Playlist, Channel, XMLTV EPG, DVR Recording, and Library Models.
#import "LWModels.h"
#import "LWEngine.h"
#import "../kit/LumenFormats.h"
#import "../kit/LumenTask.h"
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
    BOOL directory = NO;
    if ([[NSFileManager defaultManager] fileExistsAtPath:trimmed isDirectory:&directory] && !directory) {
        return [trimmed stringByDeletingLastPathComponent];
    }
    return trimmed;
}

static BOOL LWIsNetworkURL(NSString *str) {
    NSString *lower = [str lowercaseString];
    for (NSString *scheme in [NSArray arrayWithObjects:@"http://", @"https://", @"rtsp://", @"rtsps://",
                                                       @"rtp://", @"udp://", nil]) {
        if ([lower hasPrefix:scheme]) return YES;
    }
    return NO;
}

static NSString *LWResolveLocation(NSString *loc, NSString *basePath, NSString *baseURL) {
    NSString *trimmed = LWTrimString(loc);
    if (![trimmed length]) return @"";
    if (LWIsHTTPURL(baseURL)) {
        // A list from a website names other things on the network, never a file on this computer.
        if (LWHasURIScheme(trimmed) && !LWIsNetworkURL(trimmed)) return @"";
        return LWResolveRelativeHTTPURL(trimmed, baseURL);
    }
    if (LWHasURIScheme(trimmed)) return trimmed;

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
    NSString *decoded = [plusFixed stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding] ?: s;
    // These values become request headers. A line break in one would start another header.
    return [[decoded componentsSeparatedByCharactersInSet:[NSCharacterSet controlCharacterSet]] componentsJoinedByString:@""];
}

// ============================================================================
// LWSource
// ============================================================================

static NSString *LWLookupCountryName(NSString *code) {
    if ([code length] != 2) return nil;
    NSString *up = [code uppercaseString];
    static const struct { const char *cc; const char *name; } kCountries[] = {
        {"AL", "Albania"}, {"AR", "Argentina"}, {"AT", "Austria"}, {"AU", "Australia"},
        {"BA", "Bosnia & Herzegovina"}, {"BE", "Belgium"}, {"BG", "Bulgaria"}, {"BR", "Brazil"},
        {"CA", "Canada"}, {"CH", "Switzerland"}, {"CL", "Chile"}, {"CN", "China"},
        {"CO", "Colombia"}, {"CR", "Costa Rica"}, {"CY", "Cyprus"}, {"CZ", "Czechia"},
        {"DE", "Germany"}, {"DK", "Denmark"}, {"DO", "Dominican Republic"}, {"DZ", "Algeria"},
        {"EC", "Ecuador"}, {"EE", "Estonia"}, {"EG", "Egypt"}, {"ES", "Spain"},
        {"FI", "Finland"}, {"FR", "France"}, {"GB", "United Kingdom"}, {"GE", "Georgia"},
        {"GR", "Greece"}, {"HK", "Hong Kong"}, {"HR", "Croatia"}, {"HU", "Hungary"},
        {"ID", "Indonesia"}, {"IE", "Ireland"}, {"IL", "Israel"}, {"IN", "India"},
        {"IQ", "Iraq"}, {"IR", "Iran"}, {"IS", "Iceland"}, {"IT", "Italy"},
        {"JO", "Jordan"}, {"JP", "Japan"}, {"KE", "Kenya"}, {"KR", "South Korea"},
        {"KW", "Kuwait"}, {"KZ", "Kazakhstan"}, {"LB", "Lebanon"}, {"LT", "Lithuania"},
        {"LU", "Luxembourg"}, {"LV", "Latvia"}, {"MA", "Morocco"}, {"MD", "Moldova"},
        {"ME", "Montenegro"}, {"MK", "North Macedonia"}, {"MT", "Malta"}, {"MX", "Mexico"},
        {"MY", "Malaysia"}, {"NG", "Nigeria"}, {"NL", "Netherlands"}, {"NO", "Norway"},
        {"NZ", "New Zealand"}, {"PA", "Panama"}, {"PE", "Peru"}, {"PH", "Philippines"},
        {"PK", "Pakistan"}, {"PL", "Poland"}, {"PR", "Puerto Rico"}, {"PT", "Portugal"},
        {"PY", "Paraguay"}, {"QA", "Qatar"}, {"RO", "Romania"}, {"RS", "Serbia"},
        {"RU", "Russia"}, {"SA", "Saudi Arabia"}, {"SE", "Sweden"}, {"SG", "Singapore"},
        {"SI", "Slovenia"}, {"SK", "Slovakia"}, {"TH", "Thailand"}, {"TN", "Tunisia"},
        {"TR", "Turkey"}, {"TW", "Taiwan"}, {"UA", "Ukraine"}, {"UK", "United Kingdom"},
        {"US", "United States"}, {"UY", "Uruguay"}, {"VE", "Venezuela"}, {"VN", "Vietnam"},
        {"ZA", "South Africa"}
    };
    const char *cstr = [up UTF8String];
    for (size_t i = 0; i < sizeof(kCountries) / sizeof(kCountries[0]); i++) {
        if (strcmp(cstr, kCountries[i].cc) == 0) {
            return [NSString stringWithUTF8String:kCountries[i].name];
        }
    }
    NSLocale *en = [[[NSLocale alloc] initWithLocaleIdentifier:@"en_US"] autorelease];
    NSString *locName = [en displayNameForKey:NSLocaleCountryCode value:up];
    if ([locName length] && ![[locName uppercaseString] isEqualToString:up]) {
        return locName;
    }
    return nil;
}

NSString *const LWLanguageNotListed = @"Not Listed";

#include "LWLanguages.inc"

static BOOL LWIsGenericPlaylistToken(NSString *tok) {
    NSString *low = [LWTrimString(tok) lowercaseString];
    if (![low length]) return YES;
    static const char * const kGeneric[] = {
        "index", "playlist", "playlists", "channel", "channels", "stream", "streams",
        "live", "tv", "iptv", "master", "main", "heads", "refs", "raw", "m3u", "m3u8",
        "list", "all", "default", "feed", "feeds", "files", "download"
    };
    const char *cstr = [low UTF8String];
    for (size_t i = 0; i < sizeof(kGeneric) / sizeof(kGeneric[0]); i++) {
        if (strcmp(cstr, kGeneric[i]) == 0) return YES;
    }
    return NO;
}

static NSString *LWHumanizePlaylistSlug(NSString *rawSlug) {
    NSString *s = LWDecodePercent(LWTrimString(rawSlug));
    if (![s length]) return nil;
    NSString *low = [s lowercaseString];
    if ([low hasPrefix:@"playlist_"] && [s length] > 9) s = [s substringFromIndex:9];
    else if ([low hasPrefix:@"playlist-"] && [s length] > 9) s = [s substringFromIndex:9];
    else if ([low hasPrefix:@"channels_"] && [s length] > 9) s = [s substringFromIndex:9];
    else if ([low hasPrefix:@"channels-"] && [s length] > 9) s = [s substringFromIndex:9];
    else if ([low hasPrefix:@"iptv_"] && [s length] > 5) s = [s substringFromIndex:5];
    else if ([low hasPrefix:@"iptv-"] && [s length] > 5) s = [s substringFromIndex:5];

    if ([s length] == 2) {
        NSString *cc = LWLookupCountryName(s);
        if (cc) return cc;
    }

    s = [s stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"-" withString:@" "];
    NSArray *parts = [s componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSMutableArray *words = [NSMutableArray array];
    for (NSString *part in parts) {
        if (![part length]) continue;
        NSString *pl = [part lowercaseString];
        if ([pl isEqualToString:@"tv"] || [pl isEqualToString:@"hd"] || [pl isEqualToString:@"uhd"] ||
            [pl isEqualToString:@"usa"] || [pl isEqualToString:@"uk"] || [pl isEqualToString:@"eu"] ||
            [pl isEqualToString:@"bbc"] || [pl isEqualToString:@"cnn"] || [pl isEqualToString:@"ert"] ||
            [pl isEqualToString:@"iptv"] || [pl isEqualToString:@"vod"]) {
            [words addObject:[part uppercaseString]];
        } else {
            NSString *first = [[part substringToIndex:1] uppercaseString];
            NSString *rest = ([part length] > 1) ? [part substringFromIndex:1] : @"";
            [words addObject:[first stringByAppendingString:rest]];
        }
    }
    return [words count] ? [words componentsJoinedByString:@" "] : nil;
}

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

+ (BOOL)isGenericAutoHostName:(NSString *)candidate {
    NSString *low = [LWTrimString(candidate) lowercaseString];
    if (![low length]) return YES;
    return ([low isEqualToString:@"iptv-org.github.io"] ||
            [low isEqualToString:@"raw.githubusercontent.com"] ||
            [low isEqualToString:@"gist.githubusercontent.com"] ||
            [low isEqualToString:@"github.com"] ||
            [low isEqualToString:@"gitlab.com"] ||
            [low isEqualToString:@"cdn.jsdelivr.net"]);
}

+ (NSString *)suggestedNameForM3ULocation:(NSString *)m3uLoc {
    NSString *trimmed = LWTrimString(m3uLoc);
    if (![trimmed length]) return @"Playlist";

    NSString *pathPart = trimmed;
    NSString *hostPart = nil;
    NSRange qMark = [pathPart rangeOfString:@"?"];
    if (qMark.location != NSNotFound) pathPart = [pathPart substringToIndex:qMark.location];
    NSRange hashMark = [pathPart rangeOfString:@"#"];
    if (hashMark.location != NSNotFound) pathPart = [pathPart substringToIndex:hashMark.location];

    if (LWHasURIScheme(trimmed)) {
        NSURL *u = [NSURL URLWithString:trimmed];
        if (u) {
            if ([[u host] length]) hostPart = [u host];
            if ([[u path] length]) pathPart = [u path];
        }
    }

    NSArray *rawSegs = [pathPart componentsSeparatedByString:@"/"];
    NSMutableArray *segs = [NSMutableArray array];
    for (NSString *seg in rawSegs) {
        NSString *clean = LWTrimString(seg);
        if ([clean length] && ![clean isEqualToString:@"."]) [segs addObject:clean];
    }

    NSString *lastSeg = [segs lastObject] ?: @"";
    NSString *stem = [lastSeg stringByDeletingPathExtension];
    if ([[[stem pathExtension] lowercaseString] isEqualToString:@"m3u"] ||
        [[[stem pathExtension] lowercaseString] isEqualToString:@"xml"]) {
        stem = [stem stringByDeletingPathExtension];
    }
    NSString *parentSeg = ([segs count] >= 2) ? [[segs objectAtIndex:[segs count] - 2] lowercaseString] : @"";

    if ([parentSeg isEqualToString:@"countries"] || [parentSeg isEqualToString:@"country"]) {
        NSString *country = LWLookupCountryName(stem);
        if (country) return country;
    }
    if ([parentSeg isEqualToString:@"languages"] || [parentSeg isEqualToString:@"language"] ||
        [parentSeg isEqualToString:@"lang"]) {
        NSString *lang = LWLanguageName(stem);
        if (lang) return lang;
    }
    if ([parentSeg isEqualToString:@"subdivisions"] || [parentSeg isEqualToString:@"regions"]) {
        if ([stem length]) return [stem uppercaseString];
    }
    if ([parentSeg isEqualToString:@"categories"] || [parentSeg isEqualToString:@"category"]) {
        NSString *cat = LWHumanizePlaylistSlug(stem);
        if ([cat length]) return cat;
    }

    if ([stem length] && !LWIsGenericPlaylistToken(stem)) {
        NSString *human = LWHumanizePlaylistSlug(stem);
        if ([human length]) return human;
    }

    // Walk backward through parent path segments for a meaningful name
    if ([segs count] >= 2) {
        for (NSInteger idx = (NSInteger)[segs count] - 2; idx >= 0; idx--) {
            NSString *cand = [[segs objectAtIndex:(NSUInteger)idx] stringByDeletingPathExtension];
            if (!LWIsGenericPlaylistToken(cand)) {
                NSString *human = LWHumanizePlaylistSlug(cand);
                if ([human length]) return human;
            }
        }
    }

    if ([hostPart length] && ![self isGenericAutoHostName:hostPart]) {
        NSString *cleanHost = hostPart;
        if ([[cleanHost lowercaseString] hasPrefix:@"www."] && [cleanHost length] > 4) {
            cleanHost = [cleanHost substringFromIndex:4];
        }
        return cleanHost;
    }

    return @"Playlist";
}

+ (LWSource *)fromPropertyList:(NSDictionary *)plist {
    if (![plist isKindOfClass:[NSDictionary class]]) return nil;
    NSString *sid = LWStringFromPlist(plist, @"sourceId");
    if (![sid length]) return nil;

    LWSource *src = [[[LWSource alloc] init] autorelease];
    NSString *m3uVal = LWStringFromPlist(plist, @"m3uLocation") ?: @"";
    NSString *nameVal = LWStringFromPlist(plist, @"name") ?: @"";
    if ((![LWTrimString(nameVal) length] || [self isGenericAutoHostName:nameVal]) && [m3uVal length]) {
        NSString *better = [self suggestedNameForM3ULocation:m3uVal];
        if ([better length] && ![better isEqualToString:@"Playlist"]) {
            nameVal = better;
        }
    }
    [src setSourceId:sid];
    [src setName:nameVal];
    [src setM3uLocation:m3uVal];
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

// Where a test keeps its own copy of what the public lists serve.
static NSString *LWCatalogOverride(void) {
    const char *base = getenv("LUMEN_TV_CATALOG_BASE_URL");
    NSString *trimmed = base ? LWTrimString([NSString stringWithUTF8String:base]) : @"";
    while ([trimmed hasSuffix:@"/"]) trimmed = [trimmed substringToIndex:[trimmed length] - 1];
    return [trimmed length] ? trimmed : nil;
}

+ (NSString *)languagesURL {
    return [LWCatalogOverride() stringByAppendingString:@"/feeds.json"] ?: @"https://iptv-org.github.io/api/feeds.json";
}

+ (BOOL)publishesList:(NSString *)location {
    NSString *address = [LWTrimString(location) lowercaseString], *base = [LWCatalogOverride() lowercaseString];
    if (base && [address hasPrefix:[base stringByAppendingString:@"/"]]) return YES;
    return [address hasPrefix:@"https://iptv-org.github.io/"] ||
        [address hasPrefix:@"https://raw.githubusercontent.com/iptv-org/"] ||
        [address hasPrefix:@"https://raw.githubusercontent.com/free-tv/"];
}

+ (NSArray *)allEntries {
    static const LWCatalogEntrySpec specs[] = {
        {
            "catalog-freetv-us",
            "United States",
            "Regional Lineups",
            "Free and public channels from the United States",
            "https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_usa.m3u8",
            "https://epgshare01.online/epgshare01/epg_ripper_US2.xml.gz",
            YES,
            YES
        },
        {
            "catalog-freetv-ca",
            "Canada",
            "Regional Lineups",
            "Free channels from Canada, in English and French",
            "https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_canada.m3u8",
            "https://epgshare01.online/epgshare01/epg_ripper_CA2.xml.gz",
            NO,
            YES
        },
        {
            "catalog-freetv-uk",
            "United Kingdom",
            "Regional Lineups",
            "Free channels from the United Kingdom",
            "https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_uk.m3u8",
            "https://epgshare01.online/epgshare01/epg_ripper_UK1.xml.gz",
            NO,
            YES
        },
        {
            "catalog-freetv-global",
            "Around the World",
            "Regional Lineups",
            "More than 1,600 free channels, sorted by country",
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
            "Free film channels, from classics to independent cinema",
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
            "Motorsport, college and international sports",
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

    NSString *overrideStr = LWCatalogOverride();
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
    [languages release];
    [searchFold release];
    free(searchFoldUTF8);
    [cachedEPGKey release];
    [cachedProgram release];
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
    id spoken = [plist objectForKey:@"languages"];
    if ([spoken isKindOfClass:[NSArray class]]) {
        for (id language in spoken) if (![language isKindOfClass:[NSString class]]) return ch;
        id own = [plist objectForKey:@"languagesFromList"];
        [ch setLanguages:spoken fromList:[own respondsToSelector:@selector(boolValue)] && [own boolValue]];
    }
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
    if ([languages count]) [d setObject:languages forKey:@"languages"];
    if (languagesFromList) [d setObject:[NSNumber numberWithBool:YES] forKey:@"languagesFromList"];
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

- (NSArray *)languages { return languages; }
- (BOOL)languagesFromList { return languagesFromList; }
- (void)setLanguages:(NSArray *)value fromList:(BOOL)own {
    NSArray *c = [value count] ? [value copy] : nil;
    [languages release];
    languages = c;
    languagesFromList = own && c;
    [searchFold release];
    searchFold = nil;
    free(searchFoldUTF8);
    searchFoldUTF8 = NULL;
}
- (NSString *)languageLine {
    return [languages componentsJoinedByString:@", "];
}
- (NSString *)shortLanguage {
    if ([languages count] < 2) return [languages lastObject];
    return [NSString stringWithFormat:@"%@ +%lu", [languages objectAtIndex:0], (unsigned long)[languages count] - 1];
}

- (NSString *)searchFold {
    if (!searchFold) {
        searchFold = [[NSString stringWithFormat:@"%@\n%@\n%@\n%@",
            [name ?: @"" lowercaseString],
            [groupTitle ?: @"" lowercaseString],
            [channelNumber ?: @"" lowercaseString],
            [[self languageLine] ?: @"" lowercaseString]] retain];
    }
    return searchFold;
}

- (const char *)searchFoldUTF8 {
    if (!searchFoldUTF8) {
        const char *u = [[self searchFold] UTF8String];
        searchFoldUTF8 = strdup(u ? u : "");
    }
    return searchFoldUTF8;
}

- (NSString *)cachedEPGKeyForGeneration:(NSUInteger)gen hit:(BOOL *)hitOut {
    if (gen > 0 && cachedEPGGeneration == gen) {
        if (hitOut) *hitOut = YES;
        return cachedEPGKey;
    }
    if (hitOut) *hitOut = NO;
    return nil;
}

- (void)setCachedEPGKey:(NSString *)key generation:(NSUInteger)gen {
    NSString *c = [key copy];
    [cachedEPGKey release];
    cachedEPGKey = c;
    cachedEPGGeneration = gen;
}

- (LWProgram *)cachedProgramForGeneration:(NSUInteger)gen at:(NSTimeInterval)timestamp hit:(BOOL *)hitOut {
    if (gen > 0 && cachedProgramGeneration == gen &&
        timestamp >= cachedProgramValidFrom && timestamp < cachedProgramValidUntil) {
        if (hitOut) *hitOut = YES;
        return cachedProgram;
    }
    if (hitOut) *hitOut = NO;
    return nil;
}

- (void)setCachedProgram:(LWProgram *)prog
              generation:(NSUInteger)gen
               validFrom:(NSTimeInterval)validFrom
              validUntil:(NSTimeInterval)validUntil {
    [prog retain];
    [cachedProgram release];
    cachedProgram = prog;
    cachedProgramGeneration = gen;
    cachedProgramValidFrom = validFrom;
    cachedProgramValidUntil = validUntil;
}

- (NSString *)channelId { return channelId; }
- (void)setChannelId:(NSString *)value { NSString *c = [value copy]; [channelId release]; channelId = c; }
- (NSString *)sourceId { return sourceId; }
- (void)setSourceId:(NSString *)value { NSString *c = [value copy]; [sourceId release]; sourceId = c; }
- (NSString *)name { return name; }
- (void)setName:(NSString *)value {
    NSString *c = [value copy];
    [name release];
    name = c;
    [searchFold release]; searchFold = nil;
    free(searchFoldUTF8); searchFoldUTF8 = NULL;
    [cachedEPGKey release]; cachedEPGKey = nil; cachedEPGGeneration = 0;
}
- (NSString *)tvgId { return tvgId; }
- (void)setTvgId:(NSString *)value {
    NSString *c = [value copy];
    [tvgId release];
    tvgId = c;
    [cachedEPGKey release]; cachedEPGKey = nil; cachedEPGGeneration = 0;
}
- (NSString *)tvgName { return tvgName; }
- (void)setTvgName:(NSString *)value {
    NSString *c = [value copy];
    [tvgName release];
    tvgName = c;
    [cachedEPGKey release]; cachedEPGKey = nil; cachedEPGGeneration = 0;
}
- (NSString *)channelNumber { return channelNumber; }
- (void)setChannelNumber:(NSString *)value {
    NSString *c = [value copy];
    [channelNumber release];
    channelNumber = c;
    [searchFold release]; searchFold = nil;
    free(searchFoldUTF8); searchFoldUTF8 = NULL;
}
- (NSString *)groupTitle { return groupTitle; }
- (void)setGroupTitle:(NSString *)value {
    NSString *c = [value copy];
    [groupTitle release];
    groupTitle = c;
    [searchFold release]; searchFold = nil;
    free(searchFoldUTF8); searchFoldUTF8 = NULL;
}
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
    free(titleFoldUTF8);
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
    return [NSString stringWithFormat:@"%@ \u2013 %@",
        LMFormatTime([NSDate dateWithTimeIntervalSince1970:startTimestamp], nil, NO),
        LMFormatTime([NSDate dateWithTimeIntervalSince1970:stopTimestamp], nil, NO)];
}

- (NSString *)programId { return programId; }
- (void)setProgramId:(NSString *)value { NSString *c = [value copy]; [programId release]; programId = c; }
- (NSString *)channelTvgId { return channelTvgId; }
- (void)setChannelTvgId:(NSString *)value { NSString *c = [value copy]; [channelTvgId release]; channelTvgId = c; }
- (const char *)titleFoldUTF8 {
    if (!titleFoldUTF8) {
        const char *u = [[title ?: @"" lowercaseString] UTF8String];
        titleFoldUTF8 = strdup(u ? u : "");
    }
    return titleFoldUTF8;
}

- (NSString *)title { return title; }
- (void)setTitle:(NSString *)value {
    NSString *c = [value copy];
    [title release];
    title = c;
    free(titleFoldUTF8);
    titleFoldUTF8 = NULL;
}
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
    if (byteSize >= 1000000000ULL) return [LMFormatNumber((double)byteSize / 1e9, 1) stringByAppendingString:@" GB"];
    if (byteSize >= 1000000ULL) return [LMFormatNumber((double)byteSize / 1e6, 0) stringByAppendingString:@" MB"];
    return [LMFormatNumber((double)byteSize / 1e3, 0) stringByAppendingString:@" KB"];
}

- (NSString *)formattedStartedAt {
    if (startedAt <= 0.0) return @"";
    return LMFormatDateTime([NSDate dateWithTimeIntervalSince1970:startedAt], nil, LMDateYear);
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
    [playlistTitle release];
    [warnings release];
    [super dealloc];
}

- (NSArray *)channels { return channels; }
- (void)setChannels:(NSArray *)value { NSArray *c = [value copy]; [channels release]; channels = c; }
- (NSString *)embeddedEPGURL { return embeddedEPGURL; }
- (void)setEmbeddedEPGURL:(NSString *)value { NSString *c = [value copy]; [embeddedEPGURL release]; embeddedEPGURL = c; }
- (NSString *)playlistTitle { return playlistTitle; }
- (void)setPlaylistTitle:(NSString *)value { NSString *c = [value copy]; [playlistTitle release]; playlistTitle = c; }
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

static LWChannel *LWDirectChannel(NSString *uri, NSString *sourceId) {
    LWChannel *ch = [[[LWChannel alloc] init] autorelease];
    NSRange query = [uri rangeOfString:@"?"];
    NSString *address = (query.location == NSNotFound) ? uri : [uri substringToIndex:query.location];
    NSString *name = [[address lastPathComponent] stringByDeletingPathExtension];
    if (![name length] || [[NSArray arrayWithObjects:@"index", @"playlist", @"master", nil] containsObject:[name lowercaseString]]) {
        NSString *parent = [[address stringByDeletingLastPathComponent] lastPathComponent];
        if ([parent length] && ![parent isEqualToString:@"/"]) name = parent;
    }
    if (![name length]) name = @"Channel";
    NSString *sid = [sourceId length] ? sourceId : @"direct";
    NSString *seed = [NSString stringWithFormat:@"%@|%@|%@", sid, uri, name];
    [ch setChannelId:[NSString stringWithFormat:@"%@:%016llx", sid, (unsigned long long)LWFNV1aHash(seed)]];
    [ch setSourceId:sid];
    [ch setName:name];
    [ch setTvgId:@""];
    [ch setTvgName:name];
    [ch setChannelNumber:@"1"];
    [ch setGroupTitle:@"Live Streams"];
    [ch setLogoLocation:@""];
    [ch setStreamURI:uri];
    return ch;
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

    // A link straight to a channel, not to a list of them: no list of text has a zero byte near its start.
    if ([baseURL length] && memchr([data bytes], 0, MIN([data length], (NSUInteger)4096))) {
        [result setChannels:[NSArray arrayWithObject:LWDirectChannel(baseURL, sourceId)]];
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

    if ([LWTrimString([text substringToIndex:MIN([text length], (NSUInteger)256)]) hasPrefix:@"<"]) {
        // A web page or a guide. Read as a list, each of its lines would become a channel.
        [warnings addObject:@"Not a playlist"];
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
            [channels addObject:LWDirectChannel(directURI, sourceId)];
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
    NSArray *pendingLanguages = nil;
    NSString *pendingUA = nil;
    NSString *pendingRef = nil;
    NSInteger pendingCatchup = 0;
    BOOL pendingRadio = NO;

    for (NSString *rawLine in lines) {
        NSString *line = LWTrimString(rawLine);
        if (![line length]) continue;

        if ([line hasPrefix:@"#"]) {
            NSString *upper = [line uppercaseString];

            if ([upper hasPrefix:@"#PLAYLIST:"]) {
                NSString *pt = LWTrimString([line substringFromIndex:10]);
                if ([pt length]) [result setPlaylistTitle:pt];
                continue;
            }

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
                pendingLanguages = LWLanguageNames([attrs objectForKey:@"tvg-language"]);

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
            [ch setLanguages:pendingLanguages fromList:YES];
            if (![[ch languages] count]) [ch setLanguages:LWLanguagesInGroup(pendingGroup) fromList:NO];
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
        pendingLanguages = nil;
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
        if ([[ch languages] count]) {
            [out appendFormat:@" tvg-language=\"%@\"",
                LWSanitizeM3UAttrValue([[ch languages] componentsJoinedByString:@";"])];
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
    BOOL compressed; // ask the website to send it in less
    BOOL canceled;
    NSTask *activeTask;

    // For the languages of channels
    NSSet *identifiers;
    NSString *tablePath;
    BOOL mayDownload;
    NSDictionary *languages;

    LWM3UParseResult *playlist;
    LWXMLTVParseResult *guide;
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
    [identifiers release];
    [tablePath release];
    [languages release];
    [playlist release];
    [guide release];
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
    [languageJob cancel];
    [languageJob release];
    languageJob = nil;
}

// What curl's exit status means for the person who gave the link.
static NSString *LWDownloadProblem(int status, NSString *said) {
    switch (status) {
        case 6:
        case 7:
            if (!LWHasNetworkRoute()) return @"You’re not connected to the internet.";
            return (status == 6) ? @"That website can’t be found. Check the link for typing mistakes."
                                 : @"The website isn’t answering. Try again later.";
        case 22:
            if ([said rangeOfString:@": 401"].location != NSNotFound || [said rangeOfString:@": 403"].location != NSNotFound) {
                return @"The website doesn’t accept this link. It may have expired, or be for subscribers only.";
            }
            return @"There’s nothing at this link any more.";
        case 35: case 51: case 58: case 60:
            return @"Watch can’t connect to this website securely.";
        case 63:
            return @"There’s too much at this link to be a list of channels.";
        default:
            return @"The website isn’t answering. Try again later.";
    }
}

#define LW_MAX_DOWNLOAD (64U * 1024U * 1024U)

+ (NSData *)download:(NSString *)address error:(NSString **)errorOut jobHook:(LWSourceFetchJob *)job {
    NSTask *task = [[[NSTask alloc] init] autorelease];
    NSPipe *outPipe = [NSPipe pipe];
    NSPipe *errPipe = [NSPipe pipe];
    [task setLaunchPath:@"/usr/bin/curl"];
    // The address can come from a list on a website: no ranges in it, no other protocols, and nothing from ~/.curlrc.
    // A big guide on a slow line may take minutes, so what ends a download is that nothing arrives.
    NSArray *arguments = [NSArray arrayWithObjects:
        @"-q", @"-g", @"-fsSL",
        @"--proto", @"=http,https", @"--proto-redir", @"=http,https", @"--max-redirs", @"8",
        @"--connect-timeout", @"15", @"--speed-limit", @"200", @"--speed-time", @"20", @"--max-time", @"600",
        @"--max-filesize", [NSString stringWithFormat:@"%u", LW_MAX_DOWNLOAD],
        @"--retry", @"1", @"-A", @"LumenWatch/1.0", @"--", address, nil];
    if (job && job->compressed) {
        arguments = [[arguments subarrayWithRange:NSMakeRange(0, 1)] arrayByAddingObjectsFromArray:
            [[NSArray arrayWithObject:@"--compressed"] arrayByAddingObjectsFromArray:
                [arguments subarrayWithRange:NSMakeRange(1, [arguments count] - 1)]]];
    }
    [task setArguments:arguments];
    [task setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
    [task setStandardOutput:outPipe];
    [task setStandardError:errPipe];

    NSMutableData *received = [NSMutableData data];
    BOOL tooBig = NO, media = NO;
    volatile BOOL lost = NO;
    int status = -1;
    NSString *said = @"";
    NS_DURING
        @synchronized(job) {
            if (![job isCanceled]) {
                [task launch];
                [job setActiveTask:task];
            }
        }
        if (![job isCanceled]) {
            while (!tooBig && !media) {
                NSAutoreleasePool *chunkPool = [NSAutoreleasePool new];
                NSData *chunk = [[outPipe fileHandleForReading] availableData];
                NSUInteger got = [chunk length];
                if (got) [received appendData:chunk];
                [chunkPool drain];
                if (!got) break;
                tooBig = [received length] > LW_MAX_DOWNLOAD;
                // A link to a live channel never ends. The first of it is enough to know what it is.
                const unsigned char *b = [received bytes];
                media = [received length] >= 4096 && !(b[0] == 0x1F && b[1] == 0x8B) && memchr(b, 0, 4096);
            }
            if (tooBig || media) [task terminate];
            NSData *err = [[errPipe fileHandleForReading] readDataToEndOfFile];
            said = [[[NSString alloc] initWithData:err encoding:NSISOLatin1StringEncoding] autorelease] ?: @"";
            lost = !LMTaskEnded(task);
            status = (tooBig || media) ? 0 : lost ? -1 : [task terminationStatus];
        }
    NS_HANDLER
        NSLog(@"Watch: could not run curl: %@", [localException reason]);
    NS_ENDHANDLER
    [job setActiveTask:nil];

    if ([job isCanceled]) {
        if (errorOut) *errorOut = @"Canceled";
        return nil;
    }
    if (lost && status) return [self download:address error:errorOut jobHook:job];
    if (status != 0 || tooBig) {
        if (!tooBig) NSLog(@"Watch: %@ did not download (curl %d)", LWRedactQueryString(address), status);
        if (errorOut) *errorOut = LWDownloadProblem(tooBig ? 63 : status, said);
        return nil;
    }
    return received;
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
        if (errorOut) *errorOut = @"There’s no link to open.";
        return nil;
    }

    if (LWIsHTTPURL(trimmed)) {
        BOOL allowLocalhost = (getenv("LUMEN_TV_ALLOW_LOCALHOST") != NULL) && LWIsLocalhostHTTPURL(trimmed);
        if (offline && !allowLocalhost) {
            if (errorOut) *errorOut = @"Watch doesn’t use the internet in this preview.";
            return nil;
        }
        NSData *received = [self download:trimmed error:errorOut jobHook:job];
        if (received && resolvedOut) *resolvedOut = trimmed;
        return received;
    }

    NSString *localPath = trimmed;
    if ([[trimmed lowercaseString] hasPrefix:@"file://"]) {
        NSString *p = [trimmed substringFromIndex:7];
        if ([p hasPrefix:@"localhost/"]) p = [p substringFromIndex:9];
        localPath = [p stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding] ?: p;
    } else if (LWHasURIScheme(trimmed)) {
        if (errorOut) *errorOut = @"Watch can’t open this kind of link. It should start with https://.";
        return nil;
    }

    localPath = [[localPath stringByExpandingTildeInPath] stringByStandardizingPath];
    struct stat st;
    if (stat([localPath fileSystemRepresentation], &st) != 0) {
        if (errorOut) *errorOut = @"The file can’t be found. It may have been moved, renamed or deleted.";
        return nil;
    }
    NSData *fileData = nil;
    if (S_ISREG(st.st_mode) && st.st_size <= (off_t)LW_MAX_DOWNLOAD) fileData = [NSData dataWithContentsOfFile:localPath];
    if (!fileData) {
        if (errorOut) *errorOut = (S_ISREG(st.st_mode) && st.st_size <= (off_t)LW_MAX_DOWNLOAD)
            ? @"You don’t have permission to open this file." : @"This isn’t a list of channels.";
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

// Why there are no channels in something that did arrive.
static NSString *LWNoChannelsReason(NSData *data) {
    NSString *start = [[[[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(0, MIN([data length], (NSUInteger)1024))]
                                              encoding:NSISOLatin1StringEncoding] autorelease] lowercaseString];
    if ([start rangeOfString:@"<tv"].location != NSNotFound) {
        return @"This is a TV guide, not a list of channels. Add it as the TV guide instead.";
    }
    if ([start rangeOfString:@"<html"].location != NSNotFound || [start rangeOfString:@"<!doctype"].location != NSNotFound) {
        return @"This link opens a web page, not a list of channels.";
    }
    return @"There are no channels in this list.";
}

- (void)fetchWorker:(LWSourceFetchJob *)job {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];

    NSString *resolved = nil;
    NSString *problem = nil;
    NSData *data = [LWSourceFetcher loadLocationSynchronously:job->m3uLocation
                                                  offlineOnly:job->offlineOnly
                                                 resolvedPath:&resolved
                                                        error:&problem
                                                      jobHook:job];
    if (data && ![job isCanceled]) {
        BOOL web = LWIsHTTPURL(resolved);
        LWM3UParseResult *playlist = [LWM3UParser parseData:data
                                                   sourceId:job->sourceId
                                                   basePath:web ? nil : resolved
                                                    baseURL:web ? resolved : nil];
        if ([[playlist channels] count]) {
            job->playlist = [playlist retain];
            for (LWChannel *ch in [playlist channels]) (void)[ch searchFold];
        } else {
            problem = LWNoChannelsReason(data);
        }
    }

    // The guide the person gave, then the one the playlist names, then the one from the last time.
    NSString *guideAddress = LWTrimString(job->epgLocation);
    if (![guideAddress length] && !job->ignoreEmbeddedEPG) {
        guideAddress = LWTrimString([job->playlist embeddedEPGURL]);
        if (![guideAddress length]) guideAddress = LWTrimString(job->autoEPGLocation);
    }
    if (job->playlist && [guideAddress length] && ![job isCanceled]) {
        NSString *why = nil;
        NSData *guideData = [LWSourceFetcher loadLocationSynchronously:guideAddress
                                                           offlineOnly:job->offlineOnly
                                                          resolvedPath:NULL
                                                                 error:&why
                                                               jobHook:job];
        if (guideData && ![job isCanceled]) job->guide = [[LWXMLTVParser parseData:guideData error:&why] retain];
        if (!job->guide && ![job isCanceled]) {
            NSLog(@"Watch: no guide from %@: %@", LWRedactQueryString(guideAddress), why);
            problem = @"The TV guide couldn’t be loaded. The channels still play.";
        }
    }
    job->errorMessage = [problem copy];

    [self performSelectorOnMainThread:@selector(completeJobOnMainThread:) withObject:job waitUntilDone:NO];
    [pool drain];
}

- (void)completeJobOnMainThread:(LWSourceFetchJob *)job {
    LWSourceFetchJob *active = [activeTasks objectForKey:job->sourceId];
    if (active != job || [job isCanceled]) {
        return;
    }
    [[job retain] autorelease];
    [activeTasks removeObjectForKey:job->sourceId];
    [delegate sourceFetcher:self
          didFinishSourceId:job->sourceId
                   playlist:job->playlist
                      guide:job->guide
                      error:job->errorMessage];
}

// ---- Languages ----

#define LW_LANGUAGES_KEPT (14.0 * 86400.0)

- (void)findLanguagesOf:(NSSet *)identifiers tablePath:(NSString *)path mayDownload:(BOOL)mayDownload {
    [languageJob cancel];
    [languageJob release];
    languageJob = nil;
    if (![identifiers count] || ![path length]) return;
    languageJob = [[LWSourceFetchJob alloc] init];
    languageJob->identifiers = [identifiers copy];
    languageJob->tablePath = [path copy];
    languageJob->mayDownload = mayDownload;
    languageJob->offlineOnly = offlineOnly;
    languageJob->compressed = YES;
    [NSThread detachNewThreadSelector:@selector(languageWorker:) toTarget:self withObject:languageJob];
}

- (void)languageWorker:(LWSourceFetchJob *)job {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSDate *written = [[[NSFileManager defaultManager] attributesOfItemAtPath:job->tablePath error:NULL] fileModificationDate];
    NSData *table = written ? [NSData dataWithContentsOfFile:job->tablePath] : nil;
    if (job->mayDownload && (![table length] || fabs([written timeIntervalSinceNow]) > LW_LANGUAGES_KEPT)) {
        NSString *why = nil;
        NSData *json = [LWSourceFetcher loadLocationSynchronously:[LWPublicCatalog languagesURL]
                                                      offlineOnly:job->offlineOnly
                                                     resolvedPath:NULL
                                                            error:&why
                                                          jobHook:job];
        NSData *fresh = json && ![job isCanceled] ? LWLanguageTable(json) : nil;
        if ([fresh length]) {
            table = fresh;
            if (![fresh writeToFile:job->tablePath atomically:YES]) NSLog(@"Watch: could not keep the languages of channels");
        } else if (![job isCanceled]) {
            // Nobody asked for this, so nobody is told. An older table still serves.
            NSLog(@"Watch: no languages of channels: %@", why ?: @"nothing in it");
        }
    }
    if ([table length] && ![job isCanceled]) job->languages = [LWLanguagesInTable(table, job->identifiers) retain];
    [self performSelectorOnMainThread:@selector(languagesFound:) withObject:job waitUntilDone:NO];
    [pool drain];
}

- (void)languagesFound:(LWSourceFetchJob *)job {
    if (job != languageJob) return;
    [[job retain] autorelease];
    [languageJob release];
    languageJob = nil;
    if ([job->languages count] && [delegate respondsToSelector:@selector(sourceFetcher:didFindLanguages:)]) {
        [delegate sourceFetcher:self didFindLanguages:job->languages];
    }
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
    revision = 1;
    catalogRevision = 1;
    channelsPersistRevision = 1;
    epgGeneration = 1;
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
    [cachedGroupTitles release];
    [cachedGroupCounts release];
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

- (NSUInteger)revision { return revision; }
- (NSUInteger)catalogRevision { return catalogRevision; }
- (NSUInteger)channelsPersistRevision { return channelsPersistRevision; }
- (NSUInteger)filterEvaluationCount { return filterEvaluationCount; }
- (void)resetFilterEvaluationCount { filterEvaluationCount = 0; }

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
    revision++;
    catalogRevision++;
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
        revision++;
        catalogRevision++;
        [self replaceChannels:[NSArray array] forSourceId:sourceId];
    }
    return removed;
}

// --- Channels & EPG ---

- (void)replaceChannels:(NSArray *)newChannels forSourceId:(NSString *)sourceId {
    revision++;
    catalogRevision++;
    channelsPersistRevision++;
    NSString *sid = sourceId ?: @"";
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:[channels count]];
    NSMutableDictionary *spoken = [NSMutableDictionary dictionary];
    for (LWChannel *ch in channels) {
        if ([[ch sourceId] isEqualToString:sid]) {
            if ([[ch languages] count] && ![ch languagesFromList]) [spoken setObject:[ch languages] forKey:[ch channelId]];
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
        // What was found out about a channel stays with it until it is looked up again.
        if (![[ch languages] count]) [ch setLanguages:[spoken objectForKey:[ch channelId]] fromList:NO];
        (void)[ch searchFold];
        [channels addObject:ch];
        [channelById setObject:ch forKey:[ch channelId]];
        addedCount++;
    }

    LWSource *src = [self sourceForId:sid];
    if (src) {
        [src setChannelCount:addedCount];
    }
}

- (BOOL)applyLanguages:(NSDictionary *)byIdentifier {
    BOOL changed = NO;
    for (LWChannel *ch in channels) {
        if ([ch languagesFromList]) continue;
        NSArray *names = [byIdentifier objectForKey:[[ch tvgId] lowercaseString] ?: @""];
        if (![names count] || [names isEqualToArray:[ch languages]]) continue;
        [ch setLanguages:names fromList:NO];
        changed = YES;
    }
    if (changed) {
        revision++;
        catalogRevision++;
        channelsPersistRevision++;
    }
    return changed;
}

- (BOOL)setLanguages:(NSArray *)names ofUnlistedChannel:(LWChannel *)channel {
    if (![names count] || !channel || [[channel languages] count]) return NO;
    [channel setLanguages:names fromList:NO];
    revision++;
    catalogRevision++;
    channelsPersistRevision++;
    return YES;
}

- (NSCountedSet *)languagesInScope:(NSString *)scopeKey {
    NSCountedSet *spoken = [NSCountedSet set];
    for (LWChannel *ch in [self channelsInScope:scopeKey]) {
        if ([[ch languages] count]) [spoken addObjectsFromArray:[ch languages]];
        else [spoken addObject:LWLanguageNotListed];
    }
    return spoken;
}

- (void)mergeEPGResult:(LWXMLTVParseResult *)epg forSourceId:(NSString *)sourceId {
    if (!epg) return;
    revision++;
    catalogRevision++;
    epgGeneration++;
    if (epgGeneration == 0) epgGeneration = 1;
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

- (void)ensureGroupCache {
    if (cachedGroupTitles && cachedGroupCounts && cachedGroupRevision == channelsPersistRevision) {
        return;
    }
    NSMutableArray *groups = [NSMutableArray array];
    NSMutableDictionary *counts = [NSMutableDictionary dictionary];
    for (LWChannel *ch in channels) {
        NSString *g = LWTrimString([ch groupTitle]);
        if (![g length]) continue;
        NSNumber *prev = [counts objectForKey:g];
        if (!prev) {
            [groups addObject:g];
            [counts setObject:[NSNumber numberWithUnsignedInteger:1] forKey:g];
        } else {
            [counts setObject:[NSNumber numberWithUnsignedInteger:([prev unsignedIntegerValue] + 1)] forKey:g];
        }
    }
    [cachedGroupTitles release];
    cachedGroupTitles = [groups copy];
    [cachedGroupCounts release];
    cachedGroupCounts = [counts copy];
    cachedGroupRevision = channelsPersistRevision;
}

- (NSArray *)groupTitles {
    [self ensureGroupCache];
    return [[cachedGroupTitles retain] autorelease];
}

- (NSDictionary *)groupCounts {
    [self ensureGroupCache];
    return [[cachedGroupCounts retain] autorelease];
}

- (NSArray *)channelsInScope:(NSString *)scopeKey {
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
    return scoped;
}

- (NSArray *)channelsMatchingScope:(NSString *)scopeKey query:(NSString *)query {
    return [self channelsMatchingScope:scopeKey query:query language:nil];
}

- (NSArray *)channelsMatchingScope:(NSString *)scopeKey query:(NSString *)query language:(NSString *)language {
    filterEvaluationCount++;
    NSArray *scoped = [self channelsInScope:scopeKey];
    if ([language length]) {
        BOOL notListed = [language isEqualToString:LWLanguageNotListed];
        NSMutableArray *spoken = [NSMutableArray array];
        for (LWChannel *ch in scoped) {
            if (notListed ? ![[ch languages] count] : [[ch languages] containsObject:language]) [spoken addObject:ch];
        }
        scoped = spoken;
    }

    NSString *q = LWTrimString(query);
    if (![q length]) return scoped;

    NSString *qFold = [q lowercaseString];
    const char *qUTF8 = [qFold UTF8String];
    if (!qUTF8 || !qUTF8[0]) return scoped;

    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSMutableArray *filtered = [NSMutableArray array];
    for (LWChannel *ch in scoped) {
        const char *chFold = [ch searchFoldUTF8];
        BOOL match = (chFold != NULL && strstr(chFold, qUTF8) != NULL);
        if (!match) {
            LWProgram *cur = [self currentProgramForChannel:ch at:now];
            if (cur) {
                const char *pFold = [cur titleFoldUTF8];
                if (pFold != NULL && strstr(pFold, qUTF8) != NULL) {
                    match = YES;
                }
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
    revision++;
    catalogRevision++;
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
    revision++;
    catalogRevision++;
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
    revision++;
    catalogRevision++;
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
    revision++;
}

// --- EPG Lookup ---

// Returns index of first program in sorted `progs` with startTimestamp > ts.
static NSUInteger LWProgramUpperBoundStart(NSArray *progs, NSTimeInterval ts) {
    NSUInteger lo = 0;
    NSUInteger hi = [progs count];
    while (lo < hi) {
        NSUInteger mid = lo + ((hi - lo) >> 1);
        LWProgram *p = [progs objectAtIndex:mid];
        if ([p startTimestamp] <= ts) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return lo;
}

// Returns index of first program in sorted `progs` with startTimestamp >= ts.
static NSUInteger LWProgramLowerBoundStart(NSArray *progs, NSTimeInterval ts) {
    NSUInteger lo = 0;
    NSUInteger hi = [progs count];
    while (lo < hi) {
        NSUInteger mid = lo + ((hi - lo) >> 1);
        LWProgram *p = [progs objectAtIndex:mid];
        if ([p startTimestamp] < ts) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return lo;
}

- (NSString *)resolvedEPGKeyForChannel:(LWChannel *)channel {
    if (!channel) return nil;
    BOOL hit = NO;
    NSString *cached = [channel cachedEPGKeyForGeneration:epgGeneration hit:&hit];
    if (hit) return cached;

    NSString *candidates[3] = {
        [channel tvgId],
        [channel tvgName],
        [channel name]
    };

    NSString *resolved = nil;
    for (int i = 0; i < 3; i++) {
        NSString *raw = LWTrimString(candidates[i]);
        if (![raw length]) continue;
        if ([programsByTvgId objectForKey:raw]) {
            resolved = raw;
            break;
        }
        NSString *norm = LWNormalizeEPGKey(raw);
        NSString *mapped = [normalizedNameToTvgId objectForKey:norm];
        if ([mapped length] && [programsByTvgId objectForKey:mapped]) {
            resolved = mapped;
            break;
        }
    }
    [channel setCachedEPGKey:resolved generation:epgGeneration];
    return resolved;
}

- (LWProgram *)currentProgramForChannel:(LWChannel *)channel at:(NSTimeInterval)timestamp {
    if (!channel) return nil;
    BOOL progHit = NO;
    LWProgram *cached = [channel cachedProgramForGeneration:epgGeneration at:timestamp hit:&progHit];
    if (progHit) return cached;

    NSString *key = [self resolvedEPGKeyForChannel:channel];
    if (!key) {
        [channel setCachedProgram:nil
                       generation:epgGeneration
                        validFrom:timestamp - 3600.0
                       validUntil:timestamp + 3600.0];
        return nil;
    }
    NSArray *progs = [programsByTvgId objectForKey:key];
    NSUInteger count = [progs count];
    if (!count) {
        [channel setCachedProgram:nil
                       generation:epgGeneration
                        validFrom:timestamp - 3600.0
                       validUntil:timestamp + 3600.0];
        return nil;
    }

    NSUInteger ub = LWProgramUpperBoundStart(progs, timestamp);
    // Check the latest program starting at or before `timestamp` (plus up to 3 predecessors for overlap)
    NSUInteger checked = 0;
    NSUInteger probe = ub;
    while (probe > 0 && checked < 4) {
        probe--;
        checked++;
        LWProgram *p = [progs objectAtIndex:probe];
        if ([p isAiringAt:timestamp]) {
            [channel setCachedProgram:p
                           generation:epgGeneration
                            validFrom:[p startTimestamp]
                           validUntil:[p stopTimestamp]];
            return p;
        }
    }
    NSTimeInterval nextStart = (ub < count)
        ? [[progs objectAtIndex:ub] startTimestamp]
        : (timestamp + 1800.0);
    if (nextStart <= timestamp) nextStart = timestamp + 15.0;
    [channel setCachedProgram:nil
                   generation:epgGeneration
                    validFrom:timestamp
                   validUntil:nextStart];
    return nil;
}

- (LWProgram *)nextProgramForChannel:(LWChannel *)channel at:(NSTimeInterval)timestamp {
    NSString *key = [self resolvedEPGKeyForChannel:channel];
    if (!key) return nil;
    NSArray *progs = [programsByTvgId objectForKey:key];
    NSUInteger count = [progs count];
    if (!count) return nil;
    NSUInteger ub = LWProgramUpperBoundStart(progs, timestamp);
    return (ub < count) ? [progs objectAtIndex:ub] : nil;
}

- (NSArray *)programsForChannel:(LWChannel *)channel
                           from:(NSTimeInterval)startTime
                             to:(NSTimeInterval)endTime {
    NSMutableArray *res = [NSMutableArray array];
    NSString *key = [self resolvedEPGKeyForChannel:channel];
    if (!key) return res;
    NSArray *progs = [programsByTvgId objectForKey:key];
    NSUInteger count = [progs count];
    if (!count || endTime <= startTime) return res;

    NSUInteger idx = LWProgramLowerBoundStart(progs, startTime);
    // Step back across any program(s) that started before startTime and are still airing past startTime
    NSUInteger backSteps = 0;
    while (idx > 0 && backSteps < 8) {
        LWProgram *prev = [progs objectAtIndex:idx - 1];
        if ([prev stopTimestamp] > startTime) {
            idx--;
            backSteps++;
        } else if (backSteps > 0) {
            break;
        } else {
            // Check at most one more predecessor in case of a nested short bumper
            if (idx >= 2 && [[progs objectAtIndex:idx - 2] stopTimestamp] > startTime) {
                idx -= 2;
                backSteps += 2;
            }
            break;
        }
    }

    for (NSUInteger i = idx; i < count; i++) {
        LWProgram *p = [progs objectAtIndex:i];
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
        revision++;
        catalogRevision++;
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
        revision++;
        catalogRevision++;
        [undoStack addObject:act];
    } else {
        [redoStack addObject:act];
    }
    [act release];
    return ok;
}

// --- Checkpoints ---

- (NSDictionary *)metadataCheckpointDictionary {
    NSMutableArray *srcList = [NSMutableArray arrayWithCapacity:[sources count]];
    for (LWSource *s in sources) {
        [srcList addObject:[s propertyList]];
    }

    NSMutableArray *recList = [NSMutableArray arrayWithCapacity:[recordings count]];
    for (LWRecording *r in recordings) {
        [recList addObject:[r propertyList]];
    }

    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInteger:2], @"version",
        srcList, @"sources",
        [[favoriteIds copy] autorelease], @"favoriteIds",
        [[recentIds copy] autorelease], @"recentIds",
        recList, @"recordings",
        nil];
}

- (NSData *)channelsCacheJSONData {
    NSUInteger chCount = [channels count];
    NSMutableArray *chList = [NSMutableArray arrayWithCapacity:chCount];
    for (NSUInteger i = 0; i < chCount; i++) {
        [chList addObject:[[channels objectAtIndex:i] propertyList]];
    }
    NSDictionary *root = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInteger:1], @"version",
        chList, @"channels",
        nil];
    return [NSJSONSerialization dataWithJSONObject:root options:0 error:NULL];
}

- (BOOL)restoreChannelsFromJSONData:(NSData *)jsonData {
    if (![jsonData length]) return NO;
    id parsed = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:NULL];
    NSArray *chArr = nil;
    if ([parsed isKindOfClass:[NSDictionary class]]) {
        id cand = [(NSDictionary *)parsed objectForKey:@"channels"];
        if ([cand isKindOfClass:[NSArray class]]) chArr = cand;
    } else if ([parsed isKindOfClass:[NSArray class]]) {
        chArr = parsed;
    }
    if (!chArr) return NO;

    revision++;
    catalogRevision++;
    channelsPersistRevision++;
    [channels removeAllObjects];
    [channelById removeAllObjects];
    for (id item in chArr) {
        LWChannel *ch = [LWChannel fromPropertyList:item];
        if (ch && [[ch channelId] length]) {
            (void)[ch searchFold];
            [channels addObject:ch];
            [channelById setObject:ch forKey:[ch channelId]];
        }
    }
    return YES;
}

- (NSDictionary *)checkpointDictionary {
    NSMutableArray *srcList = [NSMutableArray arrayWithCapacity:[sources count]];
    for (LWSource *s in sources) {
        [srcList addObject:[s propertyList]];
    }

    NSUInteger chCount = [channels count];
    NSMutableArray *chList = [NSMutableArray arrayWithCapacity:chCount];
    for (NSUInteger i = 0; i < chCount; i++) {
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
    revision++;
    catalogRevision++;
    channelsPersistRevision++;
    epgGeneration++;
    if (epgGeneration == 0) epgGeneration = 1;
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

// ---- LWPipSession ----

const CGFloat LWPipDefaultWidth = 384.0;
const CGFloat LWPipDefaultHeight = 216.0;
const CGFloat LWPipMinWidth = 288.0;
const CGFloat LWPipMinHeight = 162.0;
const CGFloat LWPipMaxWidth = 768.0;
const CGFloat LWPipMaxHeight = 432.0;
NSString *const LWPipWindowTitle = @"Watch — Picture in Picture";

@implementation LWPipSession
- (id)init {
    if ((self = [super init])) {
        active = NO;
        currentSize = NSMakeSize(LWPipDefaultWidth, LWPipDefaultHeight);
    }
    return self;
}

- (BOOL)isActive { return active; }
- (NSString *)windowTitle { return LWPipWindowTitle; }
- (NSString *)toggleActionAccessibilityLabel {
    return active ? @"Return to Full Window" : @"Enter Picture in Picture";
}
- (NSSize)defaultSize { return NSMakeSize(LWPipDefaultWidth, LWPipDefaultHeight); }
- (NSSize)minSize { return NSMakeSize(LWPipMinWidth, LWPipMinHeight); }
- (NSSize)maxSize { return NSMakeSize(LWPipMaxWidth, LWPipMaxHeight); }
- (NSSize)currentSize { return currentSize; }

- (NSSize)fittedSizeForProposedSize:(NSSize)proposed {
    const CGFloat aspect = 16.0 / 9.0;
    CGFloat w = proposed.width;
    if (w <= 0.0 && proposed.height > 0.0) {
        w = proposed.height * aspect;
    } else if (w <= 0.0) {
        w = LWPipDefaultWidth;
    }
    if (w < LWPipMinWidth) w = LWPipMinWidth;
    if (w > LWPipMaxWidth) w = LWPipMaxWidth;
    CGFloat h = round(w / aspect);
    if (h < LWPipMinHeight) {
        h = LWPipMinHeight;
        w = LWPipMinWidth;
    } else if (h > LWPipMaxHeight) {
        h = LWPipMaxHeight;
        w = LWPipMaxWidth;
    }
    currentSize = NSMakeSize(round(w), h);
    return currentSize;
}

- (void)enterPip {
    active = YES;
}

- (void)returnToFullWindow {
    active = NO;
}

- (void)closePipWithActivePlayback:(BOOL)hasActivePlayback
                shouldStopPlayback:(BOOL *)shouldStopOut {
    active = NO;
    if (shouldStopOut) {
        *shouldStopOut = hasActivePlayback;
    }
}
@end
