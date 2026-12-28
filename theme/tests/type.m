// SPDX-License-Identifier: LGPL-2.1-or-later
// What the theme mends in GNUstep's text and shortcuts, for every app.
#import <AppKit/AppKit.h>
#include <assert.h>

static void italics(void) {
    NSFont *slanted = nil;
    for (NSString *family in [NSArray arrayWithObjects:@"Google Sans Flex", @"Inter", @"DejaVu Sans", nil])
        for (NSArray *member in [[NSFontManager sharedFontManager] availableMembersOfFontFamily:family])
            if (!slanted && ([[member objectAtIndex:3] unsignedIntValue] & NSItalicFontMask))
                slanted = [NSFont fontWithName:[member objectAtIndex:0] size:28];
    assert(slanted);
    NSTextField *title = [[[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 200, 40)] autorelease];
    [title setFont:slanted];
    printf("A heading set in %s is in %s\n", [[slanted fontName] UTF8String], [[[title font] fontName] UTF8String]);
    assert([[[title font] fontName] isEqual:[slanted fontName]]);
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    const char *only = argc > 1 && argv[1][0] != '-' ? argv[1] : "";
    if (!*only || !strcmp(only, "italics")) italics();
    puts("Italic headings passed");
    return 0;
}
