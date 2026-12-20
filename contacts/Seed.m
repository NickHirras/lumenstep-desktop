// SPDX-License-Identifier: GPL-2.0-or-later
#import <Foundation/Foundation.h>
#import "LMAddresses.h"
#import "LMAddresses.inc"

typedef struct {
    NSString *first, *last, *job, *company, *email;
    NSUInteger lists;
} DemoContact;

static NSString *const groupNames[] = {@"Studio", @"Friends", @"Family"};
static const DemoContact people[] = {
    {@"Avery", @"Morgan", @"Design Director", @"Fieldwork Studio", @"avery", 3},
    {@"Cameron", @"Blake", @"Architect", @"Northline Design", @"cameron", 1},
    {@"Daniel", @"Brooks", @"Photographer", @"Brooks Works", @"daniel", 3},
    {@"Elena", @"Chen", @"Creative Producer", @"Fieldwork Studio", @"elena", 1},
    {@"Isabel", @"Diaz", @"Ceramicist", @"Kiln House", @"isabel", 2},
    {@"Jamie", @"Foster", @"Product Designer", @"Fieldwork Studio", @"jamie", 1},
    {@"Maya", @"Ito", @"Illustrator", @"Paper Road", @"maya", 3},
    {@"Miles", @"Morgan", @"Chef", @"Juniper Kitchen", @"miles", 4},
    {@"Sophie", @"Morgan", @"Editor", @"Common Press", @"sophie", 4},
    {@"Noah", @"Patel", @"Research Lead", @"Fieldwork Studio", @"noah", 1},
    {@"Riley", @"Quinn", @"Brand Strategist", @"Stillwell", @"riley", 2},
    {@"Zoe", @"Rivera", @"Developer", @"Fieldwork Studio", @"zoe", 1},
};

static ADMutableMultiValue *multi(id value, NSString *label, ADPropertyType type) {
    ADMutableMultiValue *list = [[[ADMutableMultiValue alloc] initWithType:type] autorelease];
    [list addValue:value withLabel:label];
    return list;
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    ADAddressBook *book = [ADAddressBook sharedAddressBook];
    if (!book) return 1;
    if ([[book people] count]) return 0;

    NSMutableArray *groups = [NSMutableArray array];
    for (NSUInteger i = 0; i < sizeof(groupNames) / sizeof(*groupNames); i++) {
        ADGroup *group = [[[ADGroup alloc] init] autorelease];
        [group setValue:groupNames[i] forProperty:ADGroupNameProperty];
        if (![book addRecord:group]) return 1;
        [groups addObject:[book recordForUniqueId:[group uniqueId]]];
    }
    for (NSUInteger i = 0; i < sizeof(people) / sizeof(*people); i++) {
        DemoContact row = people[i];
        ADPerson *person = [[[ADPerson alloc] init] autorelease];
        [person setValue:row.first forProperty:ADFirstNameProperty];
        [person setValue:row.last forProperty:ADLastNameProperty];
        [person setValue:row.job forProperty:ADJobTitleProperty];
        [person setValue:row.company forProperty:ADOrganizationProperty];
        NSString *mail = [NSString stringWithFormat:@"%@@%@", row.email, [row.company isEqual:@"Fieldwork Studio"] ? @"fieldwork.example" : @"example.invalid"];
        NSString *number = [NSString stringWithFormat:@"+1 (503) 555-01%02lu", (unsigned long)(26 + i)];
        [person setValue:multi(mail, ADEmailWorkLabel, ADMultiStringProperty) forProperty:ADEmailProperty];
        [person setValue:multi(number, ADPhoneMobileLabel, ADMultiStringProperty) forProperty:ADPhoneProperty];
        if (i == 0) {
            NSDictionary *address = [NSDictionary dictionaryWithObjectsAndKeys:
                @"214 NW Alder Street", ADAddressStreetKey, @"Portland", ADAddressCityKey,
                @"OR", ADAddressStateKey, @"97209", ADAddressZIPKey, @"United States", ADAddressCountryKey, nil];
            [person setValue:multi(address, ADAddressWorkLabel, ADMultiDictionaryProperty) forProperty:ADAddressProperty];
            [person setValue:@"Coordinates studio critiques and the monthly print exchange." forProperty:ADNoteProperty];
        }
        if (i == 0 || i == 6) [person setValue:@"YES" forProperty:@"LumenFavorite"];
        if (![book addRecord:person]) return 1;
        ADPerson *storedPerson = (ADPerson *)[book recordForUniqueId:[person uniqueId]];
        for (NSUInteger g = 0; g < [groups count]; g++) {
            if (row.lists & (1 << g)) [[groups objectAtIndex:g] addMember:storedPerson];
        }
    }
    BOOL saved = [book save];
    [pool drain];
    return saved ? 0 : 1;
}
