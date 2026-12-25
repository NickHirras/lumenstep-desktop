// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenPlaceOptions.h"

@implementation LMPlaceOptions
- (id)initWithPlaces:(LMPlaces *)table near:(NSString *)code {
    if ((self = [super init])) {
        places = [table retain];
        country = [code copy];
    }
    return self;
}
- (void)dealloc {
    [places release]; [country release];
    [sameAs release]; [townNote release]; [whereNote release];
    [super dealloc];
}
- (void)setNear:(NSString *)code {
    [country autorelease];
    country = [code copy];
}
- (void)setSameAs:(NSString *)zoneNote town:(NSString *)townFormat where:(NSString *)whereFormat {
    if (zoneNote) { [sameAs autorelease]; sameAs = [zoneNote copy]; }
    if (townFormat) { [townNote autorelease]; townNote = [townFormat copy]; }
    if (whereFormat) { [whereNote autorelease]; whereNote = [whereFormat copy]; }
}
- (LMOption *)optionForChoice:(LMPlaceChoice *)choice {
    if (!choice) return nil;
    LMOption *option = [LMOption optionWithKey:choice->key
        title:choice->wholeZone ? choice->zoneName : choice->town detail:nil];
    if (choice->wholeZone) {
        option->note = [[NSString stringWithFormat:sameAs ?: NSLocalizedString(@"Same time as %@", nil),
            choice->town] copy];
    } else {
        // A town in the country in question is known by its state. One
        // anywhere else needs its country too.
        NSString *where = !choice->region ? choice->country
            : [choice->code isEqual:country] ? choice->region
            : [NSString stringWithFormat:whereNote ?: @"%@, %@", choice->region, choice->country];
        option->note = [[NSString stringWithFormat:townNote ?: @"%@ · %@", where, choice->zoneName] copy];
    }
    option->terms = [choice->zoneName copy];
    return option;
}
- (LMOption *)optionForZone:(NSString *)zone {
    return [self optionForChoice:[places choiceForZone:zone]];
}
- (void)supply:(LMOptionPicker *)list hint:(NSString *)hint {
    picker = list;
    [list setSource:self options:@selector(optionsFor:) hint:hint];
}
- (NSArray *)optionsFor:(NSString *)typed {
    NSMutableArray *options = [NSMutableArray array];
    for (LMPlaceChoice *choice in [places choicesFor:typed near:country limit:LMPlaceOptionsLimit])
        [options addObject:[self optionForChoice:choice]];
    LMOption *chosen = [picker selectedOption];
    if (chosen && ![typed length]) {
        for (LMOption *option in options) if ([option->key isEqual:chosen->key]) return options;
        [options insertObject:chosen atIndex:0];
    }
    return options;
}
@end
