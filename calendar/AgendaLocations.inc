// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "../kit/LumenAccessibleCollection.h"

typedef enum {
    AgendaOnlineLocationAsk = 0,
    AgendaOnlineLocationAlways = 1,
    AgendaOnlineLocationNever = 2
} AgendaOnlineLocationMode;

typedef enum {
    AgendaLocationSourceCalendar = 0,
    AgendaLocationSourceContacts = 1,
    AgendaLocationSourceOnline = 2
} AgendaLocationSourceKind;

static NSString *const kAgendaOnlineLocationsKey = @"LumenCalendarOnlineLocations";
static NSString *const AgendaLocationModeDidChangeNotification = @"AgendaLocationModeDidChangeNotification";

static BOOL agendaOnlineLocationsAllowedDefault(void) {
    const char *custom = getenv("LUMEN_CALENDAR_PLACES_URL");
    if (custom && custom[0]) return YES;
    return getenv("LUMEN_PERSONAL") != NULL;
}

static AgendaOnlineLocationMode agendaOnlineLocationMode(void) {
    NSString *raw = [[NSUserDefaults standardUserDefaults] stringForKey:kAgendaOnlineLocationsKey];
    if ([raw isKindOfClass:[NSString class]]) {
        if ([raw isEqualToString:@"always"]) return AgendaOnlineLocationAlways;
        if ([raw isEqualToString:@"never"]) return AgendaOnlineLocationNever;
        if ([raw isEqualToString:@"ask"]) return AgendaOnlineLocationAsk;
    }
    return agendaOnlineLocationsAllowedDefault() ? AgendaOnlineLocationAsk : AgendaOnlineLocationNever;
}

static void agendaSetOnlineLocationMode(AgendaOnlineLocationMode mode) {
    NSString *value = (mode == AgendaOnlineLocationAlways) ? @"always"
                    : (mode == AgendaOnlineLocationNever)  ? @"never"
                                                           : @"ask";
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:value forKey:kAgendaOnlineLocationsKey];
    [defaults synchronize];
    CalendarLog(@"Calendar online location mode: %@", value);
    [[NSNotificationCenter defaultCenter] postNotificationName:AgendaLocationModeDidChangeNotification object:nil];
}

static NSString *agendaNormalizeWhitespace(NSString *input) {
    if (![input isKindOfClass:[NSString class]] || ![input length]) return @"";
    NSArray *parts = [input componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *clean = [NSMutableArray arrayWithCapacity:[parts count]];
    for (NSString *part in parts) {
        if ([part length]) [clean addObject:part];
    }
    return [clean componentsJoinedByString:@" "];
}

static BOOL agendaLocationLooksNonPlace(NSString *trimmed) {
    if ([trimmed length] < 4 || [trimmed length] > 200) return YES;
    NSString *lower = [trimmed lowercaseString];
    NSArray *prefixes = [NSArray arrayWithObjects:
        @"http://", @"https://", @"zoommtg://", @"mailto:", @"tel:", @"sip:", @"meet.google.com/", @"zoom.us/", nil];
    for (NSString *prefix in prefixes) {
        if ([lower hasPrefix:prefix]) return YES;
    }
    if ([lower rangeOfString:@"://"].location != NSNotFound) return YES;
    BOOL hasLetter = ([trimmed rangeOfCharacterFromSet:[NSCharacterSet letterCharacterSet]].location != NSNotFound);
    return !hasLetter;
}

static NSString *agendaPercentEncodeQuery(NSString *text) {
    const char *utf8 = [text UTF8String];
    if (!utf8) return @"";
    NSMutableString *out = [NSMutableString stringWithCapacity:strlen(utf8) * 2];
    for (const unsigned char *p = (const unsigned char *)utf8; *p; p++) {
        unsigned char c = *p;
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
            c == '-' || c == '_' || c == '.' || c == '~') {
            [out appendFormat:@"%c", (char)c];
        } else {
            [out appendFormat:@"%%%02X", (unsigned int)c];
        }
    }
    return out;
}

static BOOL agendaParseISO6709Part(NSString *part, NSUInteger degDigits, double *outDegrees) {
    if ([part length] < 1 + degDigits + 2) return NO;
    unichar signChar = [part characterAtIndex:0];
    if (signChar != '+' && signChar != '-') return NO;
    double sign = (signChar == '-') ? -1.0 : 1.0;
    double deg = [[part substringWithRange:NSMakeRange(1, degDigits)] doubleValue];
    double mins = [[part substringWithRange:NSMakeRange(1 + degDigits, 2)] doubleValue];
    double secs = 0.0;
    if ([part length] >= 1 + degDigits + 4) {
        secs = [[part substringWithRange:NSMakeRange(1 + degDigits + 2, 2)] doubleValue];
    }
    *outDegrees = sign * (deg + mins / 60.0 + secs / 3600.0);
    return YES;
}

static NSDictionary *agendaZoneMetadataForName(NSString *zoneName) {
    if (![zoneName length]) return nil;
    static NSDictionary *zoneCache = nil;
    static BOOL loaded = NO;
    if (!loaded) {
        loaded = YES;
        NSMutableDictionary *map = [NSMutableDictionary dictionary];
        NSString *contents = [NSString stringWithContentsOfFile:@"/usr/share/zoneinfo/zone1970.tab"
                                                       encoding:NSUTF8StringEncoding
                                                          error:NULL];
        for (NSString *line in [contents componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
            if (![line length] || [line hasPrefix:@"#"]) continue;
            NSArray *cols = [line componentsSeparatedByString:@"\t"];
            if ([cols count] < 3) continue;
            NSString *countries = [cols objectAtIndex:0];
            NSString *coords = [cols objectAtIndex:1];
            NSString *tz = [cols objectAtIndex:2];
            if (![tz length] || [coords length] < 11) continue;
            NSUInteger split = NSNotFound;
            for (NSUInteger i = 1; i < [coords length]; i++) {
                unichar ch = [coords characterAtIndex:i];
                if (ch == '+' || ch == '-') { split = i; break; }
            }
            if (split == NSNotFound) continue;
            double lat = 0.0, lon = 0.0;
            if (!agendaParseISO6709Part([coords substringToIndex:split], 2, &lat)) continue;
            if (!agendaParseISO6709Part([coords substringFromIndex:split], 3, &lon)) continue;
            if (lat < -90.0 || lat > 90.0 || lon < -180.0 || lon > 180.0) continue;
            NSString *primaryCountry = [[[countries componentsSeparatedByString:@","] firstObject] uppercaseString] ?: @"";
            [map setObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithDouble:lat], @"lat",
                [NSNumber numberWithDouble:lon], @"lon",
                primaryCountry, @"country", nil] forKey:tz];
        }
        zoneCache = [map copy];
    }
    return [zoneCache objectForKey:zoneName];
}

@interface AgendaLocationCandidate : NSObject {
@public
    NSString *itemID;
    NSString *title;
    NSString *subtitle;
    NSString *value;
    AgendaLocationSourceKind sourceKind;
    NSUInteger frequency;
}
+ (instancetype)candidateWithID:(NSString *)anID title:(NSString *)aTitle
                       subtitle:(NSString *)aSubtitle value:(NSString *)aValue
                         source:(AgendaLocationSourceKind)aSource frequency:(NSUInteger)aFreq;
@end

@implementation AgendaLocationCandidate
+ (instancetype)candidateWithID:(NSString *)anID title:(NSString *)aTitle
                       subtitle:(NSString *)aSubtitle value:(NSString *)aValue
                         source:(AgendaLocationSourceKind)aSource frequency:(NSUInteger)aFreq {
    AgendaLocationCandidate *c = [[[AgendaLocationCandidate alloc] init] autorelease];
    c->itemID = [anID copy];
    c->title = [aTitle copy];
    c->subtitle = [(aSubtitle ?: @"") copy];
    c->value = [aValue copy];
    c->sourceKind = aSource;
    c->frequency = aFreq;
    return c;
}
- (void)dealloc {
    [itemID release];
    [title release];
    [subtitle release];
    [value release];
    [super dealloc];
}
@end

static NSArray *agendaContactsLocationCandidates(void) {
    static NSArray *cached = nil;
    static time_t cachedMtime = 0;
    static off_t cachedSize = 0;

    NSString *home = NSHomeDirectory();
    if (![home length]) return [NSArray array];
    NSString *path = [home stringByAppendingPathComponent:@"GNUstep/Library/LumenContacts/AddressBook.plist"];
    struct stat st;
    if (stat([path fileSystemRepresentation], &st) != 0) {
        [cached release];
        cached = nil;
        cachedMtime = 0;
        cachedSize = 0;
        return [NSArray array];
    }
    if (cached && st.st_mtime == cachedMtime && st.st_size == cachedSize) {
        return cached;
    }

    NSData *data = [NSData dataWithContentsOfFile:path];
    id root = [data length] ? [NSPropertyListSerialization propertyListWithData:data
        options:NSPropertyListImmutable format:NULL error:NULL] : nil;
    if (![root isKindOfClass:[NSDictionary class]]) return [NSArray array];

    NSMutableArray *list = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    id people = [(NSDictionary *)root objectForKey:@"people"];
    if ([people isKindOfClass:[NSArray class]]) {
        NSUInteger idx = 0;
        for (id entry in (NSArray *)people) {
            if (![entry isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *person = (NSDictionary *)entry;
            NSString *first = agendaNormalizeWhitespace([person objectForKey:@"FirstName"]);
            NSString *last = agendaNormalizeWhitespace([person objectForKey:@"LastName"]);
            NSString *org = agendaNormalizeWhitespace([person objectForKey:@"Organization"]);
            NSMutableArray *nameParts = [NSMutableArray array];
            if ([first length]) [nameParts addObject:first];
            if ([last length]) [nameParts addObject:last];
            NSString *personName = [nameParts componentsJoinedByString:@" "];

            id addresses = [person objectForKey:@"Address"];
            if (![addresses isKindOfClass:[NSArray class]]) continue;
            for (id addrItem in (NSArray *)addresses) {
                if (![addrItem isKindOfClass:[NSDictionary class]]) continue;
                NSDictionary *val = [(NSDictionary *)addrItem objectForKey:@"Value"];
                if (![val isKindOfClass:[NSDictionary class]]) continue;
                NSString *streetRaw = [val objectForKey:@"Street"];
                NSString *street = @"";
                if ([streetRaw isKindOfClass:[NSString class]] && [streetRaw length]) {
                    NSArray *lines = [streetRaw componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
                    NSMutableArray *cleanLines = [NSMutableArray array];
                    for (NSString *ln in lines) {
                        NSString *norm = agendaNormalizeWhitespace(ln);
                        if ([norm length]) [cleanLines addObject:norm];
                    }
                    street = [cleanLines componentsJoinedByString:@", "];
                }
                NSString *city = agendaNormalizeWhitespace([val objectForKey:@"City"]);
                NSString *state = agendaNormalizeWhitespace([val objectForKey:@"State"]);
                NSString *zip = agendaNormalizeWhitespace([val objectForKey:@"ZIP"]);
                NSString *country = agendaNormalizeWhitespace([val objectForKey:@"Country"]);

                NSMutableArray *stateZipParts = [NSMutableArray array];
                if ([state length]) [stateZipParts addObject:state];
                if ([zip length]) [stateZipParts addObject:zip];
                NSString *stateZip = [stateZipParts componentsJoinedByString:@" "];

                NSMutableArray *addrParts = [NSMutableArray array];
                if ([street length]) [addrParts addObject:street];
                if ([city length]) [addrParts addObject:city];
                if ([stateZip length]) [addrParts addObject:stateZip];
                if ([country length] && ![addrParts count]) [addrParts addObject:country];
                NSString *formattedAddr = [addrParts componentsJoinedByString:@", "];
                if (![formattedAddr length]) continue;

                NSString *title = [org length] ? org : formattedAddr;
                NSString *fullVal = [org length]
                    ? [NSString stringWithFormat:@"%@, %@", org, formattedAddr]
                    : formattedAddr;
                NSString *sub = @"Contacts";
                if ([org length]) {
                    sub = [personName length]
                        ? [NSString stringWithFormat:@"%@ · %@", formattedAddr, personName]
                        : formattedAddr;
                } else if ([personName length]) {
                    sub = [NSString stringWithFormat:@"Contacts · %@", personName];
                }
                NSString *dedupKey = [fullVal lowercaseString];
                if ([seen containsObject:dedupKey]) continue;
                [seen addObject:dedupKey];
                NSString *cid = [NSString stringWithFormat:@"contact:%lu", (unsigned long)idx++];
                [list addObject:[AgendaLocationCandidate candidateWithID:cid
                    title:title subtitle:sub value:fullVal
                    source:AgendaLocationSourceContacts frequency:1]];
            }
        }
    }
    [cached release];
    cached = [list copy];
    cachedMtime = st.st_mtime;
    cachedSize = st.st_size;
    return cached;
}

static NSInteger agendaMatchRank(NSString *haystack, NSString *needle) {
    if (![haystack length] || ![needle length]) return -1;
    NSStringCompareOptions opts = NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch;
    NSRange r = [haystack rangeOfString:needle options:opts];
    if (r.location == NSNotFound) return -1;
    if (r.location == 0) return 0;
    unichar prev = [haystack characterAtIndex:r.location - 1];
    if ([[NSCharacterSet whitespaceAndNewlineCharacterSet] characterIsMember:prev] ||
        [[NSCharacterSet punctuationCharacterSet] characterIsMember:prev]) {
        return 1;
    }
    return 2;
}

typedef struct {
    AgendaLocationCandidate *candidate;
    NSInteger rank;
} AgendaRankedCandidate;

static NSComparisonResult agendaCompareRanked(id aObj, id bObj, void *ctx) {
    NSDictionary *a = (NSDictionary *)aObj;
    NSDictionary *b = (NSDictionary *)bObj;
    NSInteger ra = [[a objectForKey:@"rank"] integerValue];
    NSInteger rb = [[b objectForKey:@"rank"] integerValue];
    if (ra != rb) return (ra < rb) ? NSOrderedAscending : NSOrderedDescending;
    AgendaLocationCandidate *ca = [a objectForKey:@"candidate"];
    AgendaLocationCandidate *cb = [b objectForKey:@"candidate"];
    if (ca->frequency != cb->frequency) {
        return (ca->frequency > cb->frequency) ? NSOrderedAscending : NSOrderedDescending;
    }
    return [ca->title localizedCaseInsensitiveCompare:cb->title];
}

static NSArray *agendaParsePhotonFeatures(NSData *jsonData, NSString *zoneCountry) {
    if (![jsonData length]) return [NSArray array];
    id root = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:NULL];
    if (![root isKindOfClass:[NSDictionary class]]) return [NSArray array];
    id features = [(NSDictionary *)root objectForKey:@"features"];
    if (![features isKindOfClass:[NSArray class]]) return [NSArray array];

    NSMutableArray *results = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSUInteger idx = 0;
    NSArray *localityKeys = [NSArray arrayWithObjects:
        @"city", @"town", @"village", @"municipality", @"hamlet", @"suburb", @"district", @"county", nil];

    for (id feat in (NSArray *)features) {
        if (![feat isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *props = [(NSDictionary *)feat objectForKey:@"properties"];
        if (![props isKindOfClass:[NSDictionary class]]) continue;

        NSString *name = agendaNormalizeWhitespace([props objectForKey:@"name"]);
        NSString *house = agendaNormalizeWhitespace([props objectForKey:@"housenumber"]);
        NSString *street = agendaNormalizeWhitespace([props objectForKey:@"street"]);
        NSString *state = agendaNormalizeWhitespace([props objectForKey:@"state"]);
        NSString *postcode = agendaNormalizeWhitespace([props objectForKey:@"postcode"]);
        NSString *country = agendaNormalizeWhitespace([props objectForKey:@"country"]);
        NSString *countryCode = [agendaNormalizeWhitespace([props objectForKey:@"countrycode"]) uppercaseString];

        NSString *locality = @"";
        for (NSString *k in localityKeys) {
            NSString *v = agendaNormalizeWhitespace([props objectForKey:k]);
            if ([v length]) { locality = v; break; }
        }

        NSString *streetLine = @"";
        if ([house length] && [street length]) {
            streetLine = [NSString stringWithFormat:@"%@ %@", house, street];
        } else if ([street length]) {
            streetLine = street;
        }

        NSMutableArray *regionParts = [NSMutableArray array];
        if ([locality length] && ([streetLine length] || [locality caseInsensitiveCompare:name] != NSOrderedSame)) {
            [regionParts addObject:locality];
        }
        if ([state length] &&
            [state caseInsensitiveCompare:locality] != NSOrderedSame &&
            ([streetLine length] || [state caseInsensitiveCompare:name] != NSOrderedSame)) {
            if (![name length] && [postcode length]) {
                [regionParts addObject:[NSString stringWithFormat:@"%@ %@", state, postcode]];
            } else {
                [regionParts addObject:state];
            }
        }
        BOOL includeCountry = ([country length] > 0) &&
            (![zoneCountry length] || ![countryCode length] || ![countryCode isEqualToString:zoneCountry] ||
             (![name length] && ![streetLine length] && ![regionParts count]));
        if (includeCountry && [country caseInsensitiveCompare:name] != NSOrderedSame) {
            [regionParts addObject:country];
        }

        NSString *title = @"";
        NSString *subtitle = @"";
        NSString *fullVal = @"";

        if ([name length]) {
            title = name;
            NSMutableArray *subParts = [NSMutableArray array];
            if ([streetLine length] && [streetLine caseInsensitiveCompare:name] != NSOrderedSame) {
                [subParts addObject:streetLine];
            }
            [subParts addObjectsFromArray:regionParts];
            subtitle = [subParts componentsJoinedByString:@", "];
            fullVal = [subtitle length] ? [NSString stringWithFormat:@"%@, %@", title, subtitle] : title;
        } else if ([streetLine length]) {
            title = streetLine;
            subtitle = [regionParts componentsJoinedByString:@", "];
            fullVal = [subtitle length] ? [NSString stringWithFormat:@"%@, %@", title, subtitle] : title;
        } else if ([regionParts count]) {
            title = [regionParts firstObject];
            if ([regionParts count] > 1) {
                subtitle = [[regionParts subarrayWithRange:NSMakeRange(1, [regionParts count] - 1)]
                            componentsJoinedByString:@", "];
            }
            fullVal = [regionParts componentsJoinedByString:@", "];
        }

        if (![title length] || ![fullVal length]) continue;
        if ([fullVal length] > 512) fullVal = [fullVal substringToIndex:512];
        NSString *dedup = [fullVal lowercaseString];
        if ([seen containsObject:dedup]) continue;
        [seen addObject:dedup];
        if (![subtitle length]) subtitle = @"OpenStreetMap";

        NSString *cid = [NSString stringWithFormat:@"photon:%lu:%@", (unsigned long)idx++,
            [[props objectForKey:@"osm_id"] description] ?: @"0"];
        [results addObject:[AgendaLocationCandidate candidateWithID:cid
            title:title subtitle:subtitle value:fullVal
            source:AgendaLocationSourceOnline frequency:0]];
        if ([results count] >= 3) break;
    }
    return results;
}

@class AgendaPhotonJob;
@protocol AgendaPhotonJobDelegate <NSObject>
- (void)photonJobDidFinish:(AgendaPhotonJob *)job;
@end

@interface AgendaPhotonJob : NSObject {
@public
    id<AgendaPhotonJobDelegate> delegate;
    NSUInteger generation;
    NSString *query;
    NSString *zoneName;
    NSString *zoneCountry;
    NSString *requestURL;
    BOOL allowLoopbackHTTP;
    NSData *responseData;
    NSInteger httpStatus;
    BOOL success;
@private
    NSTask *task;
    BOOL canceled;
}
- (void)start;
- (void)cancel;
- (BOOL)isCanceled;
@end

@implementation AgendaPhotonJob
- (void)dealloc {
    [query release];
    [zoneName release];
    [zoneCountry release];
    [requestURL release];
    [responseData release];
    [super dealloc];
}

- (BOOL)isCanceled {
    @synchronized(self) { return canceled; }
}

- (void)cancel {
    @synchronized(self) {
        canceled = YES;
        if (task && [task isRunning]) {
            NS_DURING
                [task terminate];
            NS_HANDLER
            NS_ENDHANDLER
        }
    }
}

+ (NSString *)curlPath {
    NSArray *paths = [NSArray arrayWithObjects:@"/usr/bin/curl", @"/bin/curl", @"/usr/local/bin/curl", nil];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in paths) {
        if ([fm isExecutableFileAtPath:p]) return p;
    }
    return nil;
}

- (void)start {
    [NSThread detachNewThreadSelector:@selector(workerMain:) toTarget:self withObject:nil];
}

- (void)workerMain:(id)unused {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *curl = [AgendaPhotonJob curlPath];
    BOOL lost = NO;
    if (curl && [requestURL length] && ![self isCanceled]) {
        NSString *proto = allowLoopbackHTTP ? @"=http,https" : @"=https";
        NSString *pattern = [NSTemporaryDirectory() stringByAppendingPathComponent:@"lumen-cal-loc.XXXXXX"];
        char *rawDir = strdup([pattern fileSystemRepresentation]);
        if (rawDir && mkdtemp(rawDir)) {
            NSString *dirPath = [NSString stringWithUTF8String:rawDir];
            NSString *bodyPath = [dirPath stringByAppendingPathComponent:@"body.json"];
            NSArray *args = [NSArray arrayWithObjects:
                @"--disable", @"--globoff", @"--silent", @"--show-error",
                @"--location", @"--max-redirs", @"3",
                @"--proto", proto, @"--proto-redir", proto,
                @"--connect-timeout", @"4", @"--max-time", @"6",
                @"--max-filesize", @"262144",
                @"--user-agent", @"LumenCalendar/0.8 (+https://lumenstep.org; LumenStep)",
                @"-H", @"Accept: application/json",
                @"--output", bodyPath,
                @"--write-out", @"%{http_code}",
                @"--", requestURL, nil];

            NSTask *t = [[[NSTask alloc] init] autorelease];
            NSPipe *outPipe = [NSPipe pipe];
            NSPipe *errPipe = [NSPipe pipe];
            [t setLaunchPath:curl];
            [t setArguments:args];
            [t setStandardOutput:outPipe];
            [t setStandardError:errPipe];

            BOOL launched = NO;
            @synchronized(self) {
                if (!canceled) {
                    NS_DURING
                        [t launch];
                        task = t;
                        launched = YES;
                    NS_HANDLER
                        launched = NO;
                    NS_ENDHANDLER
                }
            }
            if (launched) {
                NSData *codeData = [[outPipe fileHandleForReading] readDataToEndOfFile];
                [[errPipe fileHandleForReading] readDataToEndOfFile];
                lost = !LMTaskEnded(t);
                int exitCode = lost ? -1 : [t terminationStatus];
                @synchronized(self) { task = nil; }
                if (![self isCanceled] && exitCode == 0) {
                    NSString *codeStr = [[[NSString alloc] initWithData:codeData encoding:NSUTF8StringEncoding] autorelease];
                    httpStatus = [codeStr integerValue];
                    if (httpStatus >= 200 && httpStatus < 300) {
                        NSData *body = [NSData dataWithContentsOfFile:bodyPath];
                        if ([body length] > 0 && [body length] <= 262144) {
                            responseData = [body retain];
                            success = YES;
                        }
                    }
                }
            }
            [[NSFileManager defaultManager] removeItemAtPath:dirPath error:NULL];
        }
        free(rawDir);
    }
    if (lost) {
        // It only looked something up, so ask again.
        [self workerMain:nil];
        [pool drain];
        return;
    }
    [self performSelectorOnMainThread:@selector(deliverOnMainThread) withObject:nil waitUntilDone:NO];
    [pool drain];
}

- (void)deliverOnMainThread {
    if (![self isCanceled] && delegate) {
        [delegate photonJobDidFinish:self];
    }
}
@end

@class AgendaLocationPopover;
@protocol AgendaLocationPopoverDelegate <NSObject>
- (void)locationPopover:(AgendaLocationPopover *)popover didAcceptCandidate:(AgendaLocationCandidate *)candidate;
- (void)locationPopoverDidChooseNever:(AgendaLocationPopover *)popover;
- (void)locationPopoverDidChooseOnce:(AgendaLocationPopover *)popover;
- (void)locationPopoverDidChooseAlways:(AgendaLocationPopover *)popover;
@end

@interface AgendaLocationPopover : NSView <LMAccessibleCollection> {
    id<AgendaLocationPopoverDelegate> delegate;
    NSArray *candidates;
    NSInteger highlightedIndex;
    NSInteger hoveredIndex;
    NSInteger pressedIndex;
    BOOL promptMode;
    LMBarButton *neverButton;
    LMBarButton *onceButton;
    LMBarButton *alwaysButton;
}
- (id)initWithDelegate:(id<AgendaLocationPopoverDelegate>)aDelegate;
- (BOOL)isPromptMode;
- (NSArray *)candidates;
- (NSInteger)highlightedIndex;
- (void)setHighlightedIndex:(NSInteger)index;
- (void)showCandidates:(NSArray *)items width:(CGFloat)width origin:(NSPoint)origin inParent:(NSView *)parent;
- (void)showOptInPromptWidth:(CGFloat)width origin:(NSPoint)origin inParent:(NSView *)parent;
- (void)setPromptButtonsVisible:(BOOL)vis;
- (void)updateHoverAtWindowPoint:(NSPoint)winPt;
- (void)applyTheme;
@end

static const CGFloat kAgendaLocRowHeight = 38.0;
static const CGFloat kAgendaLocPad = 4.0;
static const CGFloat kAgendaLocPromptHeight = 104.0;

@implementation AgendaLocationPopover
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (id)initWithDelegate:(id<AgendaLocationPopoverDelegate>)aDelegate {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, 318, 48)])) {
        delegate = aDelegate;
        candidates = [[NSArray alloc] init];
        highlightedIndex = -1;
        hoveredIndex = -1;
        pressedIndex = -1;

        LMPalette pal = LMPaletteCurrent();
        neverButton = [[[LMBarButton alloc] initWithFrame:NSMakeRect(12, 64, 72, 28)] autorelease];
        [neverButton setOutlined:YES];
        [neverButton setFont:LMFont(12.5, NO)];
        [neverButton configure:@"Never look up places online" label:@"Never" selected:NO palette:pal];
        [neverButton setTarget:self];
        [neverButton setAction:@selector(chooseNever:)];
        [self addSubview:neverButton];

        onceButton = [[[LMBarButton alloc] initWithFrame:NSMakeRect(150, 64, 72, 28)] autorelease];
        [onceButton setOutlined:YES];
        [onceButton setFont:LMFont(12.5, NO)];
        [onceButton configure:@"Look up this place once" label:@"Once" selected:NO palette:pal];
        [onceButton setTarget:self];
        [onceButton setAction:@selector(chooseOnce:)];
        [self addSubview:onceButton];

        alwaysButton = [[[LMBarButton alloc] initWithFrame:NSMakeRect(228, 64, 78, 28)] autorelease];
        [alwaysButton setPrimary:YES];
        [alwaysButton setFont:LMFont(12.5, YES)];
        [alwaysButton configure:@"Always look up places online" label:@"Always" selected:NO palette:pal];
        [alwaysButton setTarget:self];
        [alwaysButton setAction:@selector(chooseAlways:)];
        [self addSubview:alwaysButton];

        [self setPromptButtonsVisible:NO];
    }
    return self;
}

- (void)dealloc {
    [candidates release];
    [super dealloc];
}

- (BOOL)isPromptMode { return promptMode; }
- (NSArray *)candidates { return candidates; }
- (NSInteger)highlightedIndex { return highlightedIndex; }

- (void)setPromptButtonsVisible:(BOOL)vis {
    [neverButton setHidden:!vis];
    [onceButton setHidden:!vis];
    [alwaysButton setHidden:!vis];
}

- (void)layoutPromptButtonsForWidth:(CGFloat)width {
    CGFloat btnY = kAgendaLocPromptHeight - 38.0;
    CGFloat alwaysW = 78.0, onceW = 68.0, neverW = 70.0, gap = 6.0;
    [neverButton setFrame:NSMakeRect(12.0, btnY, neverW, 28.0)];
    [alwaysButton setFrame:NSMakeRect(width - 12.0 - alwaysW, btnY, alwaysW, 28.0)];
    [onceButton setFrame:NSMakeRect(width - 12.0 - alwaysW - gap - onceW, btnY, onceW, 28.0)];
}

- (void)placeWithWidth:(CGFloat)width height:(CGFloat)height belowFieldRect:(NSRect)fieldRect inParent:(NSView *)parent {
    CGFloat w = MIN(LMSizePopover, MAX(220.0, width));
    CGFloat maxW = NSWidth([parent bounds]) - 16.0;
    if (maxW > 120.0 && w > maxW) w = maxW;
    CGFloat x = MAX(8.0, MIN(NSMinX(fieldRect), NSWidth([parent bounds]) - w - 8.0));
    CGFloat y = 0.0;
    if ([parent isFlipped]) {
        CGFloat below = NSMaxY(fieldRect) + LMSpace1;
        if (below + height <= NSHeight([parent bounds]) - 6.0 || NSMinY(fieldRect) < height + 10.0) {
            y = below;
        } else {
            y = MAX(6.0, NSMinY(fieldRect) - LMSpace1 - height);
        }
    } else {
        CGFloat below = NSMinY(fieldRect) - LMSpace1 - height;
        if (below >= 6.0 || NSMaxY(fieldRect) + LMSpace1 + height > NSHeight([parent bounds]) - 6.0) {
            y = MAX(6.0, below);
        } else {
            y = NSMaxY(fieldRect) + LMSpace1;
        }
    }
    NSRect oldFrame = ([self superview] == parent && ![self isHidden]) ? [self frame] : NSZeroRect;
    [self setFrame:NSMakeRect(floor(x), floor(y), floor(w), ceil(height))];
    if ([self superview] != parent) {
        [parent addSubview:self];
    } else if ([[parent subviews] lastObject] != self) {
        [[self retain] autorelease];
        [self removeFromSuperview];
        [parent addSubview:self];
    }
    [self setHidden:NO];
    if (!NSIsEmptyRect(oldFrame)) [parent setNeedsDisplayInRect:NSInsetRect(oldFrame, -2.0, -2.0)];
    [self setNeedsDisplay:YES];
}

- (void)showCandidates:(NSArray *)items width:(CGFloat)width origin:(NSPoint)unused inParent:(NSView *)parent {
    promptMode = NO;
    [self setPromptButtonsVisible:NO];
    [candidates autorelease];
    candidates = [items copy];
    if (highlightedIndex >= (NSInteger)[candidates count]) highlightedIndex = -1;
    hoveredIndex = -1;
    pressedIndex = -1;
    CGFloat h = kAgendaLocPad * 2.0 + [candidates count] * kAgendaLocRowHeight;
    NSRect fieldRect = NSMakeRect(unused.x, unused.y, width, 26.0);
    [self placeWithWidth:width height:h belowFieldRect:fieldRect inParent:parent];
    LMAccessibilityCollectionDidChange(self);
}

- (void)showOptInPromptWidth:(CGFloat)width origin:(NSPoint)fieldOrigin inParent:(NSView *)parent {
    promptMode = YES;
    [candidates autorelease];
    candidates = [[NSArray alloc] init];
    highlightedIndex = -1;
    hoveredIndex = -1;
    pressedIndex = -1;
    NSRect fieldRect = NSMakeRect(fieldOrigin.x, fieldOrigin.y, width, 26.0);
    [self placeWithWidth:width height:kAgendaLocPromptHeight belowFieldRect:fieldRect inParent:parent];
    [self layoutPromptButtonsForWidth:NSWidth([self bounds])];
    [self setPromptButtonsVisible:YES];
    [self applyTheme];
    LMAccessibilityCollectionDidChange(self);
}

- (void)setHighlightedIndex:(NSInteger)index {
    if (promptMode || ![candidates count]) index = -1;
    else if (index < -1) index = -1;
    else if (index >= (NSInteger)[candidates count]) index = (NSInteger)[candidates count] - 1;
    if (highlightedIndex != index) {
        highlightedIndex = index;
        [self setNeedsDisplay:YES];
        LMAccessibilityCollectionDidChange(self);
    }
}

- (NSRect)rectForRow:(NSUInteger)index {
    if (promptMode || index >= [candidates count]) return NSZeroRect;
    return NSMakeRect(kAgendaLocPad, kAgendaLocPad + index * kAgendaLocRowHeight,
        NSWidth([self bounds]) - kAgendaLocPad * 2.0, kAgendaLocRowHeight);
}

- (NSInteger)rowAtPoint:(NSPoint)pt {
    if (promptMode) return -1;
    for (NSUInteger i = 0; i < [candidates count]; i++) {
        if (NSPointInRect(pt, [self rectForRow:i])) return (NSInteger)i;
    }
    return -1;
}

- (void)updateHoverAtWindowPoint:(NSPoint)winPt {
    if ([self isHidden] || promptMode) return;
    NSPoint local = [self convertPoint:winPt fromView:nil];
    NSInteger idx = NSPointInRect(local, [self bounds]) ? [self rowAtPoint:local] : -1;
    if (idx != hoveredIndex) {
        hoveredIndex = idx;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseDown:(NSEvent *)event {
    if (promptMode) return;
    NSPoint local = [self convertPoint:[event locationInWindow] fromView:nil];
    pressedIndex = [self rowAtPoint:local];
    [self setNeedsDisplay:YES];
}
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }
- (void)scrollWheel:(NSEvent *)event { (void)event; }

- (void)mouseDragged:(NSEvent *)event {
    if (promptMode) return;
    NSPoint local = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger row = [self rowAtPoint:local];
    if (hoveredIndex != row) {
        hoveredIndex = row;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseUp:(NSEvent *)event {
    if (promptMode) { [super mouseUp:event]; return; }
    NSPoint local = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger row = [self rowAtPoint:local];
    NSInteger startRow = pressedIndex;
    pressedIndex = -1;
    [self setNeedsDisplay:YES];
    if (row >= 0 && row == startRow && (NSUInteger)row < [candidates count]) {
        AgendaLocationCandidate *chosen = [[[candidates objectAtIndex:(NSUInteger)row] retain] autorelease];
        [delegate locationPopover:self didAcceptCandidate:chosen];
    }
}

- (void)chooseNever:(id)sender { [delegate locationPopoverDidChooseNever:self]; }
- (void)chooseOnce:(id)sender { [delegate locationPopoverDidChooseOnce:self]; }
- (void)chooseAlways:(id)sender { [delegate locationPopoverDidChooseAlways:self]; }

- (void)applyTheme {
    LMPalette pal = LMPaletteCurrent();
    [neverButton configure:@"Never look up places online" label:@"Never" selected:NO palette:pal];
    [onceButton configure:@"Look up this place once" label:@"Once" selected:NO palette:pal];
    [alwaysButton configure:@"Always look up places online" label:@"Always" selected:NO palette:pal];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    LMPalette pal = LMPaletteCurrent();
    NSRect box = NSInsetRect([self bounds], 0.5, 0.5);
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
    [LMRawColor(pal.dark ? LMPaletteDarkRaised : LMPaletteLightRaised) setFill];
    [card fill];
    [LMRawColor(pal.borderStrong) setStroke];
    [card setLineWidth:1.0];
    [card stroke];

    BOOL rtl = LMViewIsRTL(self);
    if (promptMode) {
        NSRect iconRect = LMLogicalRect([self bounds], NSMakeRect(12, 13, 16, 16), rtl);
        LMDrawIcon(LMIconPin, iconRect, LMRawColor(pal.accentText), rtl);

        NSDictionary *headAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(13.0, 600), NSFontAttributeName,
            LMColorInk(), NSForegroundColorAttributeName, nil];
        [@"Look up places online?" drawInRect:LMLogicalRect([self bounds],
            NSMakeRect(34, 11, NSWidth([self bounds]) - 46, 18), rtl) withAttributes:headAttrs];

        NSDictionary *bodyAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(11.5, NO), NSFontAttributeName,
            LMColorMuted(), NSForegroundColorAttributeName, nil];
        [@"Checks OpenStreetMap after you finish typing." drawInRect:LMLogicalRect([self bounds],
            NSMakeRect(34, 31, NSWidth([self bounds]) - 44, 32), rtl) withAttributes:bodyAttrs];
        return;
    }

    NSMutableParagraphStyle *clipStyle = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [clipStyle setLineBreakMode:NSLineBreakByTruncatingTail];

    for (NSUInteger i = 0; i < [candidates count]; i++) {
        AgendaLocationCandidate *cand = [candidates objectAtIndex:i];
        NSRect row = [self rectForRow:i];
        BOOL keySel = ((NSInteger)i == highlightedIndex);
        BOOL hov = ((NSInteger)i == hoveredIndex);
        BOOL down = ((NSInteger)i == pressedIndex);

        if (keySel || hov || down) {
            NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:row
                xRadius:LMRadiusControl yRadius:LMRadiusControl];
            [LMRawColor(pal.accentSoft) setFill];
            [pill fill];
            if (keySel) {
                [LMRawColor(pal.accentBorder) setStroke];
                [pill setLineWidth:1.0];
                [pill stroke];
            }
        }

        LMIcon icon = (cand->sourceKind == AgendaLocationSourceContacts) ? LMIconHome : LMIconPin;
        NSColor *iconCol = (keySel || hov) ? LMRawColor(pal.accentText) : LMColorMuted();
        NSRect iconRect = LMLogicalRect([self bounds],
            NSMakeRect(NSMinX(row) + 9.0, NSMinY(row) + 11.0, 16.0, 16.0), rtl);
        LMDrawIcon(icon, iconRect, iconCol, rtl);

        CGFloat textX = NSMinX(row) + 32.0;
        CGFloat textW = MAX(40.0, NSWidth(row) - 40.0);
        NSDictionary *titleAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(13.0, keySel ? 600 : 500), NSFontAttributeName,
            LMColorInk(), NSForegroundColorAttributeName,
            clipStyle, NSParagraphStyleAttributeName, nil];

        if ([cand->subtitle length]) {
            [cand->title drawInRect:LMLogicalRect([self bounds],
                NSMakeRect(textX, NSMinY(row) + 3.0, textW, 17.0), rtl) withAttributes:titleAttrs];
            NSDictionary *subAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(11.0, NO), NSFontAttributeName,
                LMColorMuted(), NSForegroundColorAttributeName,
                clipStyle, NSParagraphStyleAttributeName, nil];
            [cand->subtitle drawInRect:LMLogicalRect([self bounds],
                NSMakeRect(textX, NSMinY(row) + 20.0, textW, 15.0), rtl) withAttributes:subAttrs];
        } else {
            [cand->title drawInRect:LMLogicalRect([self bounds],
                NSMakeRect(textX, NSMinY(row) + 10.0, textW, 18.0), rtl) withAttributes:titleAttrs];
        }
    }
}

// ---- LMAccessibleCollection ----

- (NSString *)accessibilityLabel {
    return promptMode ? @"Online location lookup permission" : @"Location suggestions";
}

- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }

- (NSArray *)lumenAccessibilityItemIDs {
    if (promptMode) return [NSArray array];
    NSMutableArray *ids = [NSMutableArray arrayWithCapacity:[candidates count]];
    for (AgendaLocationCandidate *c in candidates) [ids addObject:c->itemID];
    return ids;
}

- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)index {
    if (promptMode || index >= [candidates count]) return nil;
    AgendaLocationCandidate *c = [candidates objectAtIndex:index];
    return [c->subtitle length]
        ? [NSString stringWithFormat:@"%@, %@", c->title, c->subtitle]
        : c->title;
}

- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)index {
    return [self rectForRow:index];
}

- (NSUInteger)lumenAccessibilityFocusIndex {
    return (!promptMode && highlightedIndex >= 0 && (NSUInteger)highlightedIndex < [candidates count])
        ? (NSUInteger)highlightedIndex : NSNotFound;
}

- (NSIndexSet *)lumenAccessibilitySelection {
    NSUInteger idx = [self lumenAccessibilityFocusIndex];
    return (idx != NSNotFound) ? [NSIndexSet indexSetWithIndex:idx] : [NSIndexSet indexSet];
}

- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)index {
    if (promptMode || index >= [candidates count]) return NO;
    [self setHighlightedIndex:(NSInteger)index];
    return YES;
}

- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    if (promptMode) return NO;
    if (![indexes count]) { [self setHighlightedIndex:-1]; return YES; }
    return [indexes count] == 1 && [self lumenAccessibilityFocusAtIndex:[indexes firstIndex]];
}

- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)index {
    if (promptMode || index >= [candidates count]) return NO;
    AgendaLocationCandidate *chosen = [[[candidates objectAtIndex:index] retain] autorelease];
    [delegate locationPopover:self didAcceptCandidate:chosen];
    return YES;
}
@end

@protocol AgendaLocationOwner
- (NSString *)activeLocationZoneName;
- (void)locationSuggestionDidApply;
@end

@interface AgendaLocationController : NSObject <AgendaLocationPopoverDelegate, AgendaPhotonJobDelegate> {
    NSWindow *window;
    NSTextField *field;
    AgendaSurface *surface;
    id<AgendaLocationOwner> owner;
    AgendaLocationPopover *popover;
    LMLoadingIndicator *spinner;
    NSTimer *idleTimer;
    AgendaPhotonJob *activeJob;
    NSUInteger generation;
    NSString *acceptedText;
    NSString *lastEvaluatedQuery;
    NSArray *currentLocalMatches;
    BOOL applyingSuggestion;
}
- (id)initWithWindow:(NSWindow *)aWindow field:(NSTextField *)aField
             surface:(AgendaSurface *)aSurface owner:(id<AgendaLocationOwner>)anOwner;
- (void)layoutSpinner;
- (void)cancelPendingWork;
- (void)hidePopover;
- (void)evaluatePostTypingOnlineLookupForcedOnce:(BOOL)forceOnce;
- (void)startPhotonLookupForQuery:(NSString *)query;
- (void)presentMergedOnlineCandidates:(NSArray *)online forQuery:(NSString *)query;
- (void)resetAcceptedToCurrent;
- (void)textDidChange;
- (void)textDidEndEditingWithMovement:(NSInteger)movement;
- (BOOL)handleKeyDown:(NSEvent *)event;
- (BOOL)handleKeyEquivalent:(NSEvent *)event;
- (BOOL)handleCommandSelector:(SEL)commandSelector textView:(NSTextView *)textView;
- (BOOL)isPopoverVisible;
- (BOOL)eventHitsPopoverOrField:(NSEvent *)event;
- (void)updateHoverForEvent:(NSEvent *)event;
- (void)dismiss;
- (void)applyTheme;
- (void)invalidate;
@end

static NSMutableDictionary *agendaPhotonSessionCache(void) {
    static NSMutableDictionary *cache = nil;
    if (!cache) cache = [[NSMutableDictionary alloc] init];
    return cache;
}

static NSTimeInterval agendaLocationIdleDelaySeconds(void) {
    const char *env = getenv("LUMEN_CALENDAR_LOCATION_IDLE_MS");
    if (env && env[0]) {
        int ms = atoi(env);
        if (ms >= 80 && ms <= 5000) return ms / 1000.0;
    }
    return LMTimeCheckpoint / 1000.0;
}

@interface AgendaSurface (AgendaLocationSupport)
- (NSArray *)localLocationCandidates;
@end

@implementation AgendaLocationController
- (id)initWithWindow:(NSWindow *)aWindow field:(NSTextField *)aField
             surface:(AgendaSurface *)aSurface owner:(id<AgendaLocationOwner>)anOwner {
    if ((self = [super init])) {
        window = aWindow;
        field = aField;
        surface = aSurface;
        owner = anOwner;
        currentLocalMatches = [[NSArray alloc] init];
        acceptedText = [agendaNormalizeWhitespace([field stringValue]) copy];
        [window setAcceptsMouseMovedEvents:YES];

        popover = [[AgendaLocationPopover alloc] initWithDelegate:self];
        [popover setHidden:YES];

        spinner = [[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, 18, 18)];
        [spinner setContained:NO];
        [spinner setLabel:@"Looking up place"];
        [spinner setHidden:YES];
        [[window contentView] addSubview:spinner];
        [self layoutSpinner];

        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(modeDidChange:)
            name:AgendaLocationModeDidChangeNotification
            object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self invalidate];
    [popover release];
    [spinner release];
    [acceptedText release];
    [lastEvaluatedQuery release];
    [currentLocalMatches release];
    [super dealloc];
}

- (void)layoutSpinner {
    NSView *root = [window contentView];
    if (!root || !field || !spinner) return;
    NSRect fr = [root convertRect:[field bounds] fromView:field];
    BOOL rtl = LMViewIsRTL(root);
    CGFloat sx = rtl ? (NSMinX(fr) + 5.0) : (NSMaxX(fr) - 22.0);
    CGFloat sy = floor(NSMidY(fr) - 9.0);
    [spinner setFrame:NSMakeRect(floor(sx), sy, 18.0, 18.0)];
}

- (NSPoint)fieldOriginInRoot:(CGFloat *)outWidth {
    NSView *root = [window contentView];
    NSRect fr = [root convertRect:[field bounds] fromView:field];
    if (outWidth) *outWidth = NSWidth(fr);
    return fr.origin;
}

- (NSString *)currentTrimmedText {
    NSText *ed = [field currentEditor];
    NSString *raw = ed ? ([ed string] ?: @"") : ([field stringValue] ?: @"");
    return agendaNormalizeWhitespace(raw);
}

- (void)resetAcceptedToCurrent {
    [self cancelPendingWork];
    [self hidePopover];
    [acceptedText release];
    acceptedText = [[self currentTrimmedText] copy];
    [lastEvaluatedQuery release];
    lastEvaluatedQuery = nil;
}

- (void)cancelPendingWork {
    generation++;
    [idleTimer invalidate];
    [idleTimer release];
    idleTimer = nil;
    if (activeJob) {
        [activeJob cancel];
        activeJob->delegate = nil;
        [activeJob release];
        activeJob = nil;
    }
    [spinner setWorkingDelayed:NO];
}

- (void)hidePopover {
    if (popover && ![popover isHidden]) {
        NSView *parent = [popover superview];
        NSRect oldFrame = [popover frame];
        [popover setHighlightedIndex:-1];
        [popover setHidden:YES];
        if (parent && !NSIsEmptyRect(oldFrame)) {
            [parent setNeedsDisplayInRect:NSInsetRect(oldFrame, -2.0, -2.0)];
        }
    }
}

- (void)dismiss {
    [self cancelPendingWork];
    [self hidePopover];
}

- (void)invalidate {
    [self dismiss];
    if ([popover superview]) [popover removeFromSuperview];
    if ([spinner superview]) [spinner removeFromSuperview];
    window = nil;
    field = nil;
    surface = nil;
    owner = nil;
}

- (BOOL)isPopoverVisible {
    return popover && ![popover isHidden] && [popover superview] != nil;
}

- (BOOL)eventHitsPopoverOrField:(NSEvent *)event {
    if (!window || !event) return NO;
    NSView *root = [window contentView];
    NSPoint pt = [root convertPoint:[event locationInWindow] fromView:nil];
    if ([self isPopoverVisible] && NSPointInRect(pt, [popover frame])) return YES;
    NSRect fr = [root convertRect:[field bounds] fromView:field];
    return NSPointInRect(pt, fr);
}

- (void)updateHoverForEvent:(NSEvent *)event {
    if ([self isPopoverVisible] && event) {
        [popover updateHoverAtWindowPoint:[event locationInWindow]];
    }
}

- (NSArray *)computeLocalMatchesForQuery:(NSString *)query exactMatch:(BOOL *)outExact {
    if (outExact) *outExact = NO;
    if (![query length] || !surface) return [NSArray array];
    NSArray *calItems = [surface localLocationCandidates];
    NSArray *contactItems = agendaContactsLocationCandidates();

    NSMutableArray *ranked = [NSMutableArray array];
    NSMutableSet *seenValues = [NSMutableSet set];

    NSArray *pools = [NSArray arrayWithObjects:calItems, contactItems, nil];
    for (NSArray *pool in pools) {
        for (AgendaLocationCandidate *cand in pool) {
            NSString *lowVal = [cand->value lowercaseString];
            if ([seenValues containsObject:lowVal]) continue;
            if ([cand->value caseInsensitiveCompare:query] == NSOrderedSame ||
                [cand->title caseInsensitiveCompare:query] == NSOrderedSame) {
                if (outExact) *outExact = YES;
            }
            NSInteger rTitle = agendaMatchRank(cand->title, query);
            NSInteger rSub = [cand->subtitle length] ? agendaMatchRank(cand->subtitle, query) : -1;
            NSInteger best = (rTitle >= 0 && rSub >= 0) ? MIN(rTitle, rSub + 1)
                           : (rTitle >= 0 ? rTitle : (rSub >= 0 ? rSub + 1 : -1));
            if (best < 0) continue;
            [seenValues addObject:lowVal];
            [ranked addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                cand, @"candidate",
                [NSNumber numberWithInteger:best], @"rank", nil]];
        }
    }
    [ranked sortUsingFunction:agendaCompareRanked context:NULL];

    NSMutableArray *top = [NSMutableArray arrayWithCapacity:3];
    for (NSDictionary *entry in ranked) {
        AgendaLocationCandidate *cand = [entry objectForKey:@"candidate"];
        [top addObject:cand];
        if ([top count] >= 3) break;
    }
    if ([top count] == 1) {
        AgendaLocationCandidate *only = [top firstObject];
        if ([only->value caseInsensitiveCompare:query] == NSOrderedSame) {
            return [NSArray array];
        }
    }
    return top;
}

- (void)textDidChange {
    if (applyingSuggestion || !window || !field || ![field isEditable]) return;
    [self cancelPendingWork];

    NSString *query = [self currentTrimmedText];
    if (![query isEqualToString:acceptedText ?: @""]) {
        [acceptedText release];
        acceptedText = nil;
    }
    [lastEvaluatedQuery release];
    lastEvaluatedQuery = nil;

    if (![query length]) {
        [currentLocalMatches release];
        currentLocalMatches = [[NSArray alloc] init];
        [self hidePopover];
        return;
    }

    BOOL exactLocal = NO;
    NSArray *locals = [self computeLocalMatchesForQuery:query exactMatch:&exactLocal];
    [currentLocalMatches release];
    currentLocalMatches = [locals retain];

    if ([locals count]) {
        CGFloat w = 318.0;
        NSPoint orig = [self fieldOriginInRoot:&w];
        [popover showCandidates:locals width:w origin:orig inParent:[window contentView]];
    } else {
        [self hidePopover];
    }

    if (!exactLocal && !agendaLocationLooksNonPlace(query) &&
        ![query isEqualToString:acceptedText ?: @""] &&
        agendaOnlineLocationMode() != AgendaOnlineLocationNever) {
        idleTimer = [[NSTimer scheduledTimerWithTimeInterval:agendaLocationIdleDelaySeconds()
            target:self selector:@selector(idleTimerFired:) userInfo:nil repeats:NO] retain];
    }
}

- (void)textDidEndEditingWithMovement:(NSInteger)movement {
    if (!window || !field) return;
    if (movement == NSReturnTextMovement || movement == NSCancelTextMovement) {
        [self dismiss];
        return;
    }
    // If the user tabbed out of Location before the idle pause finished, run
    // the single post-typing check once without stealing focus from the next control.
    if (idleTimer) {
        [idleTimer invalidate];
        [idleTimer release];
        idleTimer = nil;
        if (movement == NSTabTextMovement || movement == NSBacktabTextMovement) {
            [self evaluatePostTypingOnlineLookupForcedOnce:NO];
        }
    }
}

- (void)idleTimerFired:(NSTimer *)timer {
    [idleTimer invalidate];
    [idleTimer release];
    idleTimer = nil;
    [self evaluatePostTypingOnlineLookupForcedOnce:NO];
}

- (void)evaluatePostTypingOnlineLookupForcedOnce:(BOOL)forceOnce {
    if (!window || !field || ![field isEditable]) return;
    NSString *query = [self currentTrimmedText];
    if (agendaLocationLooksNonPlace(query)) return;
    if (acceptedText && [query isEqualToString:acceptedText]) return;

    BOOL exactLocal = NO;
    NSArray *locals = [self computeLocalMatchesForQuery:query exactMatch:&exactLocal];
    if (exactLocal && !forceOnce) return;

    AgendaOnlineLocationMode mode = agendaOnlineLocationMode();
    if (!forceOnce && mode == AgendaOnlineLocationNever) return;

    if (!forceOnce && mode == AgendaOnlineLocationAsk) {
        // Never cover visible local matches with the first-time permission card.
        if ([locals count] > 0) return;
        [lastEvaluatedQuery release];
        lastEvaluatedQuery = [query copy];
        CGFloat w = 318.0;
        NSPoint orig = [self fieldOriginInRoot:&w];
        [popover showOptInPromptWidth:w origin:orig inParent:[window contentView]];
        CalendarLog(@"Calendar location online opt-in prompted");
        return;
    }

    [self startPhotonLookupForQuery:query];
}

- (BOOL)resolveEndpointURL:(NSString **)outBase allowLoopbackHTTP:(BOOL *)outAllowHTTP {
    const char *env = getenv("LUMEN_CALENDAR_PLACES_URL");
    NSString *base = (env && env[0])
        ? [NSString stringWithUTF8String:env]
        : @"https://photon.komoot.io/api/";
    NSString *low = [base lowercaseString];
    if ([low hasPrefix:@"https://"]) {
        *outBase = base;
        *outAllowHTTP = NO;
        return YES;
    }
    if ([low hasPrefix:@"http://127.0.0.1:"] || [low hasPrefix:@"http://127.0.0.1/"] ||
        [low hasPrefix:@"http://localhost:"] || [low hasPrefix:@"http://localhost/"] ||
        [low hasPrefix:@"http://[::1]:"]) {
        *outBase = base;
        *outAllowHTTP = YES;
        return YES;
    }
    return NO;
}

- (void)startPhotonLookupForQuery:(NSString *)query {
    NSString *zoneName = owner ? ([owner activeLocationZoneName] ?: @"") : @"";
    NSDictionary *zoneMeta = agendaZoneMetadataForName(zoneName);
    NSString *zoneCountry = [zoneMeta objectForKey:@"country"] ?: @"";

    NSString *cacheKey = [NSString stringWithFormat:@"%@\x1f%@", [query lowercaseString], zoneName];
    NSArray *cached = [agendaPhotonSessionCache() objectForKey:cacheKey];
    if (cached) {
        [self presentMergedOnlineCandidates:cached forQuery:query];
        return;
    }

    NSString *base = nil;
    BOOL allowHTTP = NO;
    if (![self resolveEndpointURL:&base allowLoopbackHTTP:&allowHTTP]) return;

    NSString *sep = ([base rangeOfString:@"?"].location != NSNotFound) ? @"&" : @"?";
    NSMutableString *url = [NSMutableString stringWithFormat:@"%@%@q=%@&limit=6&lang=en",
        base, sep, agendaPercentEncodeQuery(query)];
    if (zoneMeta) {
        [url appendFormat:@"&lat=%.4f&lon=%.4f",
            [[zoneMeta objectForKey:@"lat"] doubleValue],
            [[zoneMeta objectForKey:@"lon"] doubleValue]];
    }

    [self cancelPendingWork];
    [lastEvaluatedQuery release];
    lastEvaluatedQuery = [query copy];

    [self layoutSpinner];
    [[window contentView] addSubview:spinner]; // ensure frontmost over field
    [spinner setWorkingDelayed:YES];

    AgendaPhotonJob *job = [[AgendaPhotonJob alloc] init];
    job->delegate = self;
    job->generation = generation;
    job->query = [query copy];
    job->zoneName = [zoneName copy];
    job->zoneCountry = [zoneCountry copy];
    job->requestURL = [url copy];
    job->allowLoopbackHTTP = allowHTTP;
    activeJob = job;
    [job start];
}

- (void)photonJobDidFinish:(AgendaPhotonJob *)job {
    if (job != activeJob) return;
    [[job retain] autorelease];
    [activeJob release];
    activeJob = nil;
    [spinner setWorkingDelayed:NO];

    if (!window || !field || job->generation != generation) return;
    NSString *liveQuery = [self currentTrimmedText];
    if ([liveQuery caseInsensitiveCompare:job->query] != NSOrderedSame) return;
    if (!job->success || ![job->responseData length]) return;

    NSArray *online = agendaParsePhotonFeatures(job->responseData, job->zoneCountry);
    NSMutableDictionary *cache = agendaPhotonSessionCache();
    if ([cache count] >= 32) [cache removeAllObjects];
    NSString *cacheKey = [NSString stringWithFormat:@"%@\x1f%@", [job->query lowercaseString], job->zoneName ?: @""];
    [cache setObject:online forKey:cacheKey];

    [self presentMergedOnlineCandidates:online forQuery:liveQuery];
}

- (void)presentMergedOnlineCandidates:(NSArray *)online forQuery:(NSString *)query {
    NSMutableArray *merged = [NSMutableArray arrayWithCapacity:3];
    NSMutableSet *seen = [NSMutableSet set];

    NSArray *locals = [self computeLocalMatchesForQuery:query exactMatch:NULL];
    for (AgendaLocationCandidate *c in locals) {
        NSString *k = [c->value lowercaseString];
        if ([seen containsObject:k]) continue;
        [seen addObject:k];
        [merged addObject:c];
        if ([merged count] >= 1) break;
    }
    for (AgendaLocationCandidate *c in online) {
        if ([c->value caseInsensitiveCompare:query] == NSOrderedSame && [online count] == 1 && ![merged count]) {
            continue;
        }
        NSString *k = [c->value lowercaseString];
        if ([seen containsObject:k]) continue;
        [seen addObject:k];
        [merged addObject:c];
        if ([merged count] >= 3) break;
    }

    CalendarLog(@"Calendar location online results: %lu shown", (unsigned long)[merged count]);
    if ([merged count]) {
        CGFloat w = 318.0;
        NSPoint orig = [self fieldOriginInRoot:&w];
        [popover showCandidates:merged width:w origin:orig inParent:[window contentView]];
    } else {
        [self hidePopover];
    }
}

- (void)modeDidChange:(NSNotification *)note {
    AgendaOnlineLocationMode mode = agendaOnlineLocationMode();
    if (mode == AgendaOnlineLocationNever) {
        if (activeJob) {
            [activeJob cancel];
            activeJob->delegate = nil;
            [activeJob release];
            activeJob = nil;
            [spinner setWorkingDelayed:NO];
        }
        if ([self isPopoverVisible] && [popover isPromptMode]) {
            [self hidePopover];
        }
    }
}

// ---- Keyboard & Undo-preserving acceptance ----

- (BOOL)hasMarkedIME {
    NSText *ed = [field currentEditor];
    if ([ed isKindOfClass:[NSTextView class]] && [(NSTextView *)ed hasMarkedText]) return YES;
    return NO;
}

- (BOOL)handleKeyDown:(NSEvent *)event {
    if (![self isPopoverVisible] || [self hasMarkedIME] || !event) return NO;
    NSString *chars = [event charactersIgnoringModifiers];
    if (![chars length]) return NO;
    NSUInteger mods = [event modifierFlags] & (NSControlKeyMask | NSAlternateKeyMask | NSCommandKeyMask);
    if (mods != 0) return NO;
    unichar ch = [chars characterAtIndex:0];

    if (ch == 27) {
        [self dismiss];
        return YES;
    }
    if (![popover isPromptMode]) {
        NSArray *items = [popover candidates];
        if ([items count] > 0) {
            if (ch == NSDownArrowFunctionKey) {
                NSInteger next = [popover highlightedIndex] + 1;
                if (next >= (NSInteger)[items count]) next = (NSInteger)[items count] - 1;
                [popover setHighlightedIndex:next];
                return YES;
            }
            if (ch == NSUpArrowFunctionKey) {
                NSInteger prev = [popover highlightedIndex] - 1;
                if (prev < -1) prev = -1;
                [popover setHighlightedIndex:prev];
                return YES;
            }
            if ((ch == '\r' || ch == '\n' || ch == 3) && [popover highlightedIndex] >= 0) {
                NSInteger idx = [popover highlightedIndex];
                if (idx >= 0 && (NSUInteger)idx < [items count]) {
                    AgendaLocationCandidate *chosen = [[[items objectAtIndex:(NSUInteger)idx] retain] autorelease];
                    [self locationPopover:popover didAcceptCandidate:chosen];
                    return YES;
                }
            }
        }
    }
    return NO;
}

- (BOOL)handleKeyEquivalent:(NSEvent *)event {
    return [self handleKeyDown:event];
}

- (BOOL)handleCommandSelector:(SEL)commandSelector textView:(NSTextView *)textView {
    if (![self isPopoverVisible] || (textView && [textView hasMarkedText])) return NO;
    if (sel_isEqual(commandSelector, @selector(cancelOperation:))) {
        [self dismiss];
        return YES;
    }
    if ([popover isPromptMode]) return NO;

    NSArray *items = [popover candidates];
    if (![items count]) return NO;
    if (sel_isEqual(commandSelector, @selector(moveDown:))) {
        NSInteger next = [popover highlightedIndex] + 1;
        if (next >= (NSInteger)[items count]) next = (NSInteger)[items count] - 1;
        [popover setHighlightedIndex:next];
        return YES;
    }
    if (sel_isEqual(commandSelector, @selector(moveUp:))) {
        NSInteger prev = [popover highlightedIndex] - 1;
        if (prev < -1) prev = -1;
        [popover setHighlightedIndex:prev];
        return YES;
    }
    if (sel_isEqual(commandSelector, @selector(insertNewline:)) && [popover highlightedIndex] >= 0) {
        NSInteger idx = [popover highlightedIndex];
        if (idx >= 0 && (NSUInteger)idx < [items count]) {
            AgendaLocationCandidate *chosen = [[[items objectAtIndex:(NSUInteger)idx] retain] autorelease];
            [self locationPopover:popover didAcceptCandidate:chosen];
            return YES;
        }
    }
    return NO;
}

- (void)locationPopover:(AgendaLocationPopover *)pop didAcceptCandidate:(AgendaLocationCandidate *)candidate {
    if (!window || !field || !candidate) return;
    NSString *replacement = candidate->value ?: @"";
    [self cancelPendingWork];
    [self hidePopover];

    [acceptedText release];
    acceptedText = [replacement copy];

    applyingSuggestion = YES;
    if ([window firstResponder] != field && [field currentEditor] == nil) {
        [window makeFirstResponder:field];
    }
    NSText *ed = [field currentEditor];
    if ([ed isKindOfClass:[NSTextView class]]) {
        NSTextView *tv = (NSTextView *)ed;
        NSRange full = NSMakeRange(0, [[tv string] length]);
        if ([tv shouldChangeTextInRange:full replacementString:replacement]) {
            [tv replaceCharactersInRange:full withString:replacement];
            [tv didChangeText];
            [tv setSelectedRange:NSMakeRange([replacement length], 0)];
            [tv scrollRangeToVisible:NSMakeRange(0, 0)];
        } else {
            [field setStringValue:replacement];
        }
    } else {
        [field setStringValue:replacement];
    }
    applyingSuggestion = NO;

    CalendarLog(@"Calendar location suggestion applied (%@)",
        candidate->sourceKind == AgendaLocationSourceOnline ? @"online" :
        (candidate->sourceKind == AgendaLocationSourceContacts ? @"contacts" : @"calendar"));
    [owner locationSuggestionDidApply];
}

- (void)locationPopoverDidChooseNever:(AgendaLocationPopover *)pop {
    agendaSetOnlineLocationMode(AgendaOnlineLocationNever);
    [self dismiss];
}

- (void)locationPopoverDidChooseOnce:(AgendaLocationPopover *)pop {
    [self hidePopover];
    CalendarLog(@"Calendar online location mode: once");
    [self evaluatePostTypingOnlineLookupForcedOnce:YES];
}

- (void)locationPopoverDidChooseAlways:(AgendaLocationPopover *)pop {
    [self hidePopover];
    agendaSetOnlineLocationMode(AgendaOnlineLocationAlways);
    [self evaluatePostTypingOnlineLookupForcedOnce:YES];
}

- (void)applyTheme {
    [self layoutSpinner];
    [popover applyTheme];
    [spinner setNeedsDisplay:YES];
}
@end
