// SPDX-License-Identifier: GPL-2.0-or-later
#import "AppController.h"
#import <LumenStep/LumenUtility.inc>
#import <LumenStep/LumenMenu.h>
#import <LumenStep/LumenReader.inc>

@implementation AppController
- (void)applicationDidFinishLaunching:(NSNotification *)note
{
    NSMenu *menu = LMUtilityMenu(@"PROJECTNAME", @"View", NO);
    NSRect frame = NSMakeRect(0, 0, 872, 480);
    window = [[LMUtilityWindow alloc] initWithContentRect:frame
        styleMask:NSTitledWindowMask | NSClosableWindowMask |
            NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"PROJECTNAME"];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin, LMLayoutCompactMin)];
    LMReader *guide = [[[LMReader alloc] initWithFrame:frame title:@"Shorebirds"
        readingSample:@"Look for the white wing stripe as the flock turns over the water."] autorelease];
    [guide setArticles:[NSArray arrayWithObjects:
        [LMArticle articleWithKey:@"avocet" title:@"American avocet" body:
            @"Watch the bill. An avocet sweeps its long, upturned bill from side to side as it wades through shallow water.\n\n"
            @"In flight, look for bold black and white wings. In spring, the head and neck turn a warm cinnamon color."],
        [LMArticle articleWithKey:@"plover" title:@"Black-bellied plover" body:
            @"Look along the high tide line for a sturdy bird with a short, heavy bill. It runs a few steps, pauses, then picks at the sand.\n\n"
            @"In winter the belly turns pale. A black patch under each wing is visible in flight all year."],
        [LMArticle articleWithKey:@"sanderling" title:@"Sanderling" body:
            @"Follow a wave as it retreats. A small pale bird runs down the wet sand, probes for food and races back just ahead of the next wave.\n\n"
            @"Look at the legs and bill\n\nBoth are black. The bill is straight and about as long as the head. In winter, the back is pale gray and the underside is white.\n\n"
            @"Compare nearby birds\n\nA dunlin is darker in winter and has a longer bill that curves down at the tip. A western sandpiper often feeds on mudflats away from the breaking waves.\n\n"
            @"Watch the flock take off\n\nLook for the white wing stripe as the flock turns over the water. Follow the birds with binoculars from a distance and give resting flocks plenty of room."],
        [LMArticle articleWithKey:@"willet" title:@"Willet" body:
            @"A large gray bird walks along the shore on long, blue-gray legs. Watch for a straight, heavy bill.\n\n"
            @"When it takes off, a striking band of white runs across each black wing."], nil]];

    [[menu insertItemWithTitle:@"Read Selection" action:@selector(showReader:) keyEquivalent:@"r" atIndex:0]
        setTarget:guide];
    [[menu insertItemWithTitle:[guide backTitle] action:@selector(showList:) keyEquivalent:@"[" atIndex:1]
        setTarget:guide];
    [window setContentView:guide];
    [window setInitialFirstResponder:[guide listView]];
    [window center];
    [window makeKeyAndOrderFront:nil];
}
@end
