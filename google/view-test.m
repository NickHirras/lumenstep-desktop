// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/GoogleView.h"
#include <assert.h>

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [NSApplication sharedApplication];
    [NSApp setMainMenu:[[[NSMenu alloc] initWithTitle:@"Test"] autorelease]];
    [LMGoogleView install:@"mail" title:@"Gmail Inbox"];
    assert([[NSApp mainMenu] indexOfItemWithTitle:@"Google"]<0);
    setenv("LUMEN_GOOGLE","1",1);
    [LMGoogleView install:@"mail" title:@"Gmail Inbox"];
    NSMenu *menu=[[[NSApp mainMenu] itemWithTitle:@"Google"] submenu];
    assert(menu && [menu numberOfItems]==1);
    [menu performActionForItemAtIndex:0];
    LMGoogleView *viewer=[[menu itemAtIndex:0] target];
    NSWindow *window=[viewer valueForKey:@"window"];
    assert([window isVisible]);
    NSTextField *search=[viewer valueForKey:@"search"];
    NSTextView *detail=[viewer valueForKey:@"detail"];
    assert(![detail isEditable] && [[detail string] isEqual:@"First"]);
    [search setStringValue:@"SECOND"];
    [viewer controlTextDidChange:nil];
    assert([[detail string] isEqual:@"Second"]);
    [search setStringValue:@"absent"];
    [viewer controlTextDidChange:nil];
    assert([[detail string] isEqual:@"No matches"]);
    [window close];
    [menu performActionForItemAtIndex:0];
    assert([window isVisible]);
    [pool drain];
    return 0;
}
