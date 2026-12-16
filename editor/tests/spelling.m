// SPDX-License-Identifier: GPL-2.0-or-later
#import "LESpeller.h"
#include <assert.h>

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    assert(!LEMisspelled(@"hello"));
    assert(LEMisspelled(@"wrongg"));
    assert([LESuggestions(@"wrongg") containsObject:@"wrong"]);
    assert(NSEqualRanges(LEWordAt(@"'don't' change", 6), NSMakeRange(1, 5)));
    assert(NSEqualRanges(LEWordAt(@"don’t", 3), NSMakeRange(0, 5)));
    assert(LEWordAt(@" ", 1).location == NSNotFound);
    assert(LEWordAt(@"", 42).location == NSNotFound);
    assert(LEWordAt([@"" stringByPaddingToLength:10000 withString:@"a" startingAtIndex:0],
                    500).location == NSNotFound);
    NSTextView *view = [[NSTextView alloc] initWithFrame:NSMakeRect(0,0,480,320)];
    [view setString:@"hello wrongg world"];
    NSLayoutManager *layout = [view layoutManager];
    NSRange visible = NSMakeRange(0, 11);
    LESpellHighlight(layout, visible, YES);
    assert(![[layout temporaryAttributesAtCharacterIndex:1 effectiveRange:NULL]
             objectForKey:NSSpellingStateAttributeName]);
    assert([[layout temporaryAttributesAtCharacterIndex:7 effectiveRange:NULL]
            objectForKey:NSSpellingStateAttributeName]);
    LESpellHighlight(layout, visible, NO);
    assert(![[layout temporaryAttributesAtCharacterIndex:7 effectiveRange:NULL]
             objectForKey:NSSpellingStateAttributeName]);
    assert([[view string] isEqual:@"hello wrongg world"]);
    [view release];
    [pool drain];
    return 0;
}
