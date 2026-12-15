// SPDX-License-Identifier: GPL-2.0-or-later
#import "AppController.h"

int main(int argc, const char **argv)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSApplication *app = [NSApplication sharedApplication];
    [app setDelegate:[[AppController alloc] init]];

    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Tidewatch"] autorelease];
    [menu addItemWithTitle:@"Next Day" action:@selector(nextDay:) keyEquivalent:@"n"];
    [menu addItemWithTitle:@"Previous Day" action:@selector(previousDay:) keyEquivalent:@"p"];
    [menu addItemWithTitle:@"Quit" action:@selector(terminate:) keyEquivalent:@"q"];
    [app setMainMenu:menu];

    [app run];
    [pool release];
    return 0;
}
