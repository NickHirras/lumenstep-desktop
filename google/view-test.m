// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/GoogleView.h"
#include <assert.h>

int main(int argc, char **argv) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    NSString *service=argc>1 ? [NSString stringWithUTF8String:argv[1]] : @"mail";
    [NSApplication sharedApplication];
    [NSApp setMainMenu:[[[NSMenu alloc] initWithTitle:@"Test"] autorelease]];
    [LMGoogleView install:service title:@"Gmail Inbox"];
    assert([[NSApp mainMenu] indexOfItemWithTitle:@"Google"]<0);
    setenv("LUMEN_GOOGLE","1",1);
    [LMGoogleView install:service title:@"Gmail Inbox"];
    NSMenu *menu=[[[NSApp mainMenu] itemWithTitle:@"Google"] submenu];
    assert(menu && [menu numberOfItems]==1);
    [menu performActionForItemAtIndex:0];
    LMGoogleView *viewer=[[menu itemAtIndex:0] target];
    NSWindow *window=[viewer valueForKey:@"window"];
    assert([window isVisible]);
    if (argc>1) {
        assert([[window title] rangeOfString:@"test@example.invalid"].location!=NSNotFound);
        [viewer syncNow:nil];
        NSButton *first=[viewer valueForKey:@"first"];
        NSButton *second=[viewer valueForKey:@"second"];
        assert([first isEnabled] && [second isEnabled]);
        [first performClick:nil];
        if (![service isEqual:@"mail"]) {
            NSArray *inputs=[viewer valueForKey:@"inputs"];
            assert([[[inputs firstObject] stringValue] isEqual:@"Test"]);
            [[inputs firstObject] setStringValue:@"test@example.invalid"];
            [viewer save:nil];
        }
        [second performClick:nil];
        [viewer compose:nil];
        NSArray *inputs=[viewer valueForKey:@"inputs"];
        [[inputs firstObject] setStringValue:@"test@example.invalid"];
        if ([service isEqual:@"mail"]) [[inputs lastObject] setString:@"Synthetic mail"];
        [viewer save:nil];
        [pool drain];
        return 0;
    }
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
