// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenPlaces.h"
#import "LumenSetup.h"

// What a time zone picker lists, so that every place that asks for a time
// zone words its rows the same way. See "Time zone" in docs/hig/workflows.md.
// A country's zones come first under their everyday names ("Central Time",
// "Same time as Chicago"). Typing finds zones and towns, and a town's row
// carries its state or country and its zone ("Florida · Central Time"). The
// zone's name is kept in each option's terms, for the line under the list.
// Import LumenPlaceOptions.inc once per app, with LumenPlaces.inc and
// LumenSetup.inc.

// The most matches worth listing. A list is for choosing, not for reading.
enum { LMPlaceOptionsLimit = 40 };

@interface LMPlaceOptions : NSObject {
    LMPlaces *places;
    NSString *country;
    LMOptionPicker *picker;   // Not retained. The picker's owner outlives its source.
    NSString *sameAs, *townNote, *whereNote;
}
// code is the country whose zones are offered before anything is typed, and
// whose towns need no country beside them.
- (id)initWithPlaces:(LMPlaces *)table near:(NSString *)code;
// Another country to start from, once more is known. The next search goes by it.
- (void)setNear:(NSString *)code;
// The notes in words from the app's own catalog: "Same time as %@" beside a
// whole zone, "%@ · %@" for a town's state or country and its zone, and
// "%@, %@" for a state with its country. nil keeps the kit's own.
- (void)setSameAs:(NSString *)zoneNote town:(NSString *)townFormat where:(NSString *)whereFormat;
- (LMOption *)optionForChoice:(LMPlaceChoice *)choice;
// The row for a whole zone, or nil for a name this system has no zone for.
- (LMOption *)optionForZone:(NSString *)zone;
// Become a picker's source. Its choice stays on top once the search that
// found it is cleared.
- (void)supply:(LMOptionPicker *)list hint:(NSString *)hint;
- (NSArray *)optionsFor:(NSString *)typed;
@end
