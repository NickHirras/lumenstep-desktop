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

@interface Commands : NSObject { @public NSString *last; }
@end
@implementation Commands
- (void)run:(id)sender { last = [sender title]; }
- (BOOL)validateMenuItem:(id)item { return ![[item title] isEqual:@"Off"]; }
@end

static NSString *pressed(NSMenu *menu, Commands *commands, NSString *key, NSUInteger modifiers) {
    commands->last = nil;
    NSEvent *event = [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:modifiers timestamp:0
        windowNumber:0 context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:0];
    BOOL taken = [menu performKeyEquivalent:event];
    return commands->last ?: taken ? @"taken" : nil;
}

static void shortcuts(void) {
    Commands *commands = [[Commands new] autorelease];
    NSMenu *main = [[[NSMenu alloc] initWithTitle:@"Main"] autorelease];
    NSMenu *file = [[[NSMenu alloc] initWithTitle:@"File"] autorelease];
    [[main addItemWithTitle:@"File" action:NULL keyEquivalent:@""] setSubmenu:file];
    const NSUInteger command = NSCommandKeyMask, shift = NSShiftKeyMask;
    struct { NSString *title, *key; NSUInteger mask; } items[] = {
        {@"Print", @"p", command}, {@"Resume", @"p", command | shift},
        {@"Undo", @"z", command}, {@"Redo", @"Z", command}, {@"Copy", @"c", command},
        {@"Larger", @"+", command}, {@"First", @"1", command}, {@"All", @"1", command | shift},
        {@"Off", @"o", command},
    };
    for (size_t i = 0; i < sizeof items / sizeof *items; i++) {
        NSMenuItem *item = [file addItemWithTitle:items[i].title action:@selector(run:) keyEquivalent:items[i].key];
        [item setKeyEquivalentModifierMask:items[i].mask];
        [item setTarget:commands];
    }
    [NSApp setMainMenu:main];
#define PRESS(key, modifiers) pressed(main, commands, key, modifiers)
    assert([PRESS(@"p", command) isEqual:@"Print"]);
    assert([PRESS(@"P", command | shift) isEqual:@"Resume"]);
    assert([PRESS(@"p", command | shift) isEqual:@"Resume"]);
    assert([PRESS(@"z", command) isEqual:@"Undo"]);
    assert([PRESS(@"Z", command | shift) isEqual:@"Redo"]);
    assert([PRESS(@"z", command | shift) isEqual:@"Redo"]);
    // Nothing is on Ctrl+Shift+C, so nothing happens. Caps Lock is not Shift.
    assert(!PRESS(@"c", command | shift) && !PRESS(@"C", command | shift));
    assert([PRESS(@"C", command) isEqual:@"Copy"]);
    // Shift is how some keyboards type a plus. Where a command names it, it counts.
    assert([PRESS(@"+", command | shift) isEqual:@"Larger"] && [PRESS(@"+", command) isEqual:@"Larger"]);
    assert([PRESS(@"1", command) isEqual:@"First"] && [PRESS(@"1", command | shift) isEqual:@"All"]);
    assert([PRESS(@"o", command) isEqual:@"taken"] && !PRESS(@"q", command));
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    const char *only = argc > 1 && argv[1][0] != '-' ? argv[1] : "";
    if (!*only || !strcmp(only, "italics")) italics();
    if (!*only || !strcmp(only, "shortcuts")) shortcuts();
    puts("Italic headings and Shift in shortcuts passed");
    return 0;
}
