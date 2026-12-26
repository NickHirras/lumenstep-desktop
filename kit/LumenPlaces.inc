// SPDX-License-Identifier: LGPL-2.1-or-later
#import "LumenPlaces.h"
#import "LumenFormats.h"

NSString *LMPlacesTable(void) {
    const char *given = getenv("LUMEN_PLACES");
    return given && *given ? [NSString stringWithUTF8String:given] : @"/usr/lib/lumenstep/desktop/places.tsv";
}

NSString *LMPlaceFold(NSString *text) {
    NSMutableString *folded = [[[text ?: @"" decomposedStringWithCanonicalMapping] mutableCopy] autorelease];
    NSCharacterSet *marks = [NSCharacterSet nonBaseCharacterSet];
    for (NSUInteger i = [folded length]; i-- > 0;) {
        if ([marks characterIsMember:[folded characterAtIndex:i]])
            [folded deleteCharactersInRange:NSMakeRange(i, 1)];
    }
    return [folded lowercaseString];
}

// A zone name is used as a path under the zone folder, so only tzdata's own
// alphabet passes: no "..", no leading slash, nothing a file name could abuse.
static NSTimeZone *LMPlaceTimeZone(NSString *zone) {
    static NSCharacterSet *other = nil;
    if (!other) other = [[[NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_+-/"] invertedSet] retain];
    if (![zone length] || [zone length] > 64 || [zone hasPrefix:@"/"] || [zone hasSuffix:@"/"]
        || [zone rangeOfCharacterFromSet:other].location != NSNotFound
        || [zone rangeOfString:@"//"].location != NSNotFound) return nil;
    return [NSTimeZone timeZoneWithName:zone];
}

static NSDateFormatter *LMPlaceFormatter(NSTimeZone *zone, NSString *locale) {
    NSDateFormatter *formatter = [[NSDateFormatter new] autorelease];
    // A session with no language set would name zones by their offset alone.
    BOOL plain = ![locale length] || [locale isEqual:@"C"] || [locale isEqual:@"POSIX"];
    [formatter setLocale:[[[NSLocale alloc] initWithLocaleIdentifier:plain ? @"en_US" : locale] autorelease]];
    [formatter setTimeZone:zone];
    return formatter;
}

NSString *LMZoneName(NSString *zone, NSString *locale) {
    NSTimeZone *found = LMPlaceTimeZone(zone);
    if (!found) return nil;
    NSDateFormatter *formatter = LMPlaceFormatter(found, locale);
    [formatter setDateFormat:@"vvvv"];
    NSString *name = [formatter stringFromDate:[NSDate date]];
    return [name length] ? name : LMZoneTown(zone);
}

NSString *LMZoneTown(NSString *zone) {
    return [[[zone componentsSeparatedByString:@"/"] lastObject]
        stringByReplacingOccurrencesOfString:@"_" withString:@" "];
}

NSString *LMZoneClockIn(NSString *zone, NSDate *instant, NSString *locale, int hours) {
    NSTimeZone *found = LMPlaceTimeZone(zone);
    if (!found) return nil;
    // The clock of the account unless one is asked for. The locale names the zone, not its hours.
    NSCalendarDate *there = LMFormatsDay(instant ?: [NSDate date], found);
    return LMFormatClockOf(hours == 12 || hours == 24 ? hours : LMClock24() ? 24 : 12,
        [there hourOfDay], [there minuteOfHour], -1);
}

NSString *LMZoneClock(NSString *zone, NSDate *instant, NSString *locale) {
    return LMZoneClockIn(zone, instant, locale, 0);
}

NSString *LMPlaceZone(NSString *key) {
    NSRange tab = [key rangeOfString:@"\t"];
    return tab.location == NSNotFound ? key : [key substringToIndex:tab.location];
}

@implementation LMPlaceChoice
- (void)dealloc {
    [key release]; [zone release]; [zoneName release]; [town release]; [region release]; [country release];
    [code release];
    [super dealloc];
}
@end

// One line of the table.
@interface LMPlaceTown : NSObject {
@public
    NSString *town, *region, *country, *code, *zone;
    NSString *folded, *hay;   // The town, and everything a search can match, without case or accents.
}
@end
@implementation LMPlaceTown
- (void)dealloc {
    [town release]; [region release]; [country release]; [code release]; [zone release];
    [folded release]; [hay release];
    [super dealloc];
}
@end

// Zones from east to west, as they are listed on a map.
static NSInteger LMPlaceEastFirst(id a, id b, void *now) {
    NSInteger ahead = [LMPlaceTimeZone(b) secondsFromGMTForDate:(NSDate *)now]
        - [LMPlaceTimeZone(a) secondsFromGMTForDate:(NSDate *)now];
    return ahead < 0 ? NSOrderedAscending : ahead > 0 ? NSOrderedDescending : [a compare:b];
}

// Zones by how many towns keep them, the most first.
static NSInteger LMPlaceMostTowns(id a, id b, void *counts) {
    NSInteger more = [[(NSDictionary *)counts objectForKey:b] integerValue]
        - [[(NSDictionary *)counts objectForKey:a] integerValue];
    return more < 0 ? NSOrderedAscending : more > 0 ? NSOrderedDescending : [a compare:b];
}

@implementation LMPlaces
- (id)initWithTable:(NSString *)text locale:(NSString *)identifier {
    if (!(self = [super init])) return nil;
    locale = [identifier copy];
    names = [NSMutableDictionary new];
    zonesByCountry = [NSMutableDictionary new];
    countryByZone = [NSMutableDictionary new];
    NSMutableArray *found = [NSMutableArray array];
    NSMutableDictionary *counts = [NSMutableDictionary dictionary];   // code -> zone -> towns
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (![line length] || [line hasPrefix:@"#"]) continue;
        NSArray *fields = [line componentsSeparatedByString:@"\t"];
        if ([fields count] != 5) continue;
        LMPlaceTown *place = [[LMPlaceTown new] autorelease];
        place->town = [[fields objectAtIndex:0] copy];
        place->region = [[fields objectAtIndex:1] copy];
        place->country = [[fields objectAtIndex:2] copy];
        place->code = [[fields objectAtIndex:3] copy];
        place->zone = [[fields objectAtIndex:4] copy];
        if (![place->town length] || ![place->country length] || [place->code length] != 2
            || !LMPlaceTimeZone(place->zone)) continue;
        place->folded = [LMPlaceFold(place->town) copy];
        place->hay = [LMPlaceFold([NSString stringWithFormat:@"%@ %@ %@", place->town, place->region, place->country]) copy];
        [found addObject:place];
        NSMutableDictionary *zones = [counts objectForKey:place->code];
        if (!zones) [counts setObject:(zones = [NSMutableDictionary dictionary]) forKey:place->code];
        [zones setObject:[NSNumber numberWithInteger:[[zones objectForKey:place->zone] integerValue] + 1]
                  forKey:place->zone];
        // A zone two countries share belongs to the one with more towns in it.
        NSString *holder = [countryByZone objectForKey:place->zone];
        if (!holder || [[[counts objectForKey:holder] objectForKey:place->zone] integerValue]
                           < [[zones objectForKey:place->zone] integerValue])
            [countryByZone setObject:place->code forKey:place->zone];
    }
    towns = [found copy];
    for (NSString *code in counts) {
        NSDictionary *zones = [counts objectForKey:code];
        [zonesByCountry setObject:[[zones allKeys] sortedArrayUsingFunction:LMPlaceMostTowns context:zones]
                           forKey:code];
    }
    return self;
}
- (void)dealloc {
    [towns release]; [zonesByCountry release]; [countryByZone release]; [names release]; [locale release];
    [super dealloc];
}
- (NSUInteger)count { return [towns count]; }
- (BOOL)knowsCountry:(NSString *)code { return code && [zonesByCountry objectForKey:code] != nil; }
- (NSString *)countryOfZone:(NSString *)zone { return zone ? [countryByZone objectForKey:zone] : nil; }

- (NSString *)nameOfZone:(NSString *)zone {
    NSString *name = [names objectForKey:zone];
    if (!name && (name = LMZoneName(zone, locale))) [names setObject:name forKey:zone];
    return name;
}

- (NSArray *)zonesInCountry:(NSString *)code {
    NSMutableArray *found = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSDate *now = [NSDate date];
    for (NSString *zone in code ? [zonesByCountry objectForKey:code] : nil) {
        NSString *name = [self nameOfZone:zone];
        if (!name) continue;
        NSString *same = [NSString stringWithFormat:@"%@ %ld", name,
            (long)[LMPlaceTimeZone(zone) secondsFromGMTForDate:now]];
        if ([seen containsObject:same]) continue;
        [seen addObject:same];
        [found addObject:zone];
        if ([found count] == LMPlaceZonesOffered) break;
    }
    return [found sortedArrayUsingFunction:LMPlaceEastFirst context:now];
}

- (NSString *)countryNamed:(NSString *)code {
    for (LMPlaceTown *place in towns) if ([place->code isEqual:code]) return place->country;
    return nil;
}

- (NSDictionary *)countryNames {
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    for (LMPlaceTown *place in towns)
        if ([place->code length] && [place->country length] && ![found objectForKey:place->code])
            [found setObject:place->country forKey:place->code];
    return found;
}

- (LMPlaceChoice *)choiceForZone:(NSString *)zone {
    NSString *name = [self nameOfZone:zone];
    if (!name) return nil;
    LMPlaceChoice *choice = [[LMPlaceChoice new] autorelease];
    choice->key = [zone copy];
    choice->zone = [zone copy];
    choice->zoneName = [name copy];
    choice->town = [LMZoneTown(zone) copy];
    choice->code = [[self countryOfZone:zone] copy];
    choice->country = [[self countryNamed:choice->code] copy];
    choice->wholeZone = YES;
    return choice;
}

static BOOL LMPlaceMatches(NSString *hay, NSArray *words) {
    for (NSString *word in words) {
        if ([word length] && [hay rangeOfString:word].location == NSNotFound) return NO;
    }
    return YES;
}

- (NSArray *)choicesFor:(NSString *)query near:(NSString *)code limit:(NSUInteger)limit {
    NSString *asked = LMPlaceFold([query ?: @"" stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]]);
    NSArray *words = [asked length] ? [asked componentsSeparatedByString:@" "] : nil;
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *zone in [self zonesInCountry:code]) {
        if ([found count] >= limit) break;
        LMPlaceChoice *choice = [self choiceForZone:zone];
        if (!words || LMPlaceMatches(LMPlaceFold([NSString stringWithFormat:@"%@ %@", choice->zoneName, choice->town]), words))
            [found addObject:choice];
    }
    if (!words) return found;
    // Closest names first: the town itself, then a town that starts the same
    // way, then a word in its name, then a match on its state or country.
    // Within each, the country in question before the rest. The table is in
    // alphabetical order, and that order is kept.
    NSMutableArray *ranks[8];
    for (int i = 0; i < 8; i++) ranks[i] = [NSMutableArray array];
    NSString *inside = [@" " stringByAppendingString:asked];
    for (LMPlaceTown *place in towns) {
        if (!LMPlaceMatches(place->hay, words)) continue;
        int rank = [place->folded isEqual:asked] ? 0 : [place->folded hasPrefix:asked] ? 1
            : [place->folded rangeOfString:inside].location != NSNotFound ? 2 : 3;
        [ranks[rank * 2 + ([place->code isEqual:code] ? 0 : 1)] addObject:place];
    }
    for (int i = 0; i < 8 && [found count] < limit; i++) {
        for (LMPlaceTown *place in ranks[i]) {
            if ([found count] >= limit) break;
            NSString *name = [self nameOfZone:place->zone];
            if (!name) continue;
            LMPlaceChoice *choice = [[LMPlaceChoice new] autorelease];
            choice->region = [place->region length] ? [place->region copy] : nil;
            choice->country = [place->country copy];
            choice->code = [place->code copy];
            choice->key = [[NSString stringWithFormat:@"%@\t%@\t%@\t%@", place->zone, place->town, place->region,
                place->code] copy];
            choice->zone = [place->zone copy];
            choice->zoneName = [name copy];
            choice->town = [place->town copy];
            [found addObject:choice];
        }
    }
    return found;
}
@end
