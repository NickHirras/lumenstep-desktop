// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <Foundation/Foundation.h>

// Asking where someone is in order to set their clock. People know their town
// and seldom the name of their time zone, so the question is answered with a
// town, and the zone it keeps comes with it. See "Time zone" in
// docs/hig/workflows.md. Needs Foundation only. Import LumenPlaces.inc once
// per program.

// Where the desktop keeps its table of towns: desktop/places.tsv as installed.
NSString *LMPlacesTable(void);

// "Central Time" for "America/Chicago", in the language of a locale such as
// "en_US". nil for a name this system has no zone for.
NSString *LMZoneName(NSString *zone, NSString *locale);
// "Chicago": the town tzdata names the zone after.
NSString *LMZoneTown(NSString *zone);
// "10:05 AM" or "10:05": the wall clock in a zone at an instant, on the clock of the account (LumenFormats.h).
NSString *LMZoneClock(NSString *zone, NSDate *instant, NSString *locale);
// The same on a clock someone chose: hours is 12 or 24, or 0 for the account's own.
NSString *LMZoneClockIn(NSString *zone, NSDate *instant, NSString *locale, int hours);
// Text without case or accents, so "zurich" finds "Zürich".
NSString *LMPlaceFold(NSString *text);

// One answer to offer: a town, or a whole zone under its own name.
@interface LMPlaceChoice : NSObject {
@public
    NSString *key;        // Unique among choices. LMPlaceZone gives its zone.
    NSString *zone;       // "America/Chicago"
    NSString *zoneName;   // "Central Time"
    NSString *town;       // "Pensacola". For a whole zone, the town it is named after.
    NSString *region;     // "Florida", or nil where the table names no state or province.
    NSString *country;    // "United States"
    NSString *code;       // "US"
    BOOL wholeZone;
}
@end

// How many of a country's zones are offered before a town is asked for.
enum { LMPlaceZonesOffered = 7 };

// The zone a choice's key stands for.
NSString *LMPlaceZone(NSString *key);

@interface LMPlaces : NSObject {
    NSArray *towns;
    NSMutableDictionary *zonesByCountry, *countryByZone, *names;
    NSString *locale;
}
// text is the table's contents. Lines that do not parse are skipped.
- (id)initWithTable:(NSString *)text locale:(NSString *)identifier;
- (NSUInteger)count;
- (BOOL)knowsCountry:(NSString *)code;
// The country a zone belongs to, as its two-letter code, when the table has it.
- (NSString *)countryOfZone:(NSString *)zone;
// "United Kingdom" for "GB", as the table names it. nil for a country with no town in it.
- (NSString *)countryNamed:(NSString *)code;
// Every country the table has a town in: its name by its two-letter code.
- (NSDictionary *)countryNames;
// The zones worth offering for a country, from east to west: the ones most of
// its towns keep, and no more than LMPlaceZonesOffered. Zones that go by the
// same name and show the same time now are offered once. Every other zone is
// reached through one of its towns.
- (NSArray *)zonesInCountry:(NSString *)code;
// What to list for a search. Nothing typed gives the country's zones, which
// is the whole answer for most people. Typing gives the zones and towns that
// match every word, the closest names first and the country's own before
// others, and never more than limit: a list is for choosing, not for reading.
- (NSArray *)choicesFor:(NSString *)query near:(NSString *)code limit:(NSUInteger)limit;
// The choice that stands for a whole zone, wherever it is.
- (LMPlaceChoice *)choiceForZone:(NSString *)zone;
@end
