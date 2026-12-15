// SPDX-License-Identifier: GPL-2.0-or-later
#import "AppController.h"
#import <LumenStep/LumenKit.h>

static NSString *const WindowTitle = @"Tidewatch";

@implementation AppController

- (NSTextField *)labelWithFrame:(NSRect)frame size:(CGFloat)size bold:(BOOL)bold color:(int)color
{
    NSTextField *label = [[[NSTextField alloc] initWithFrame:frame] autorelease];
    [label setBezeled:NO];
    [label setEditable:NO];
    [label setSelectable:NO];
    [label setDrawsBackground:NO];
    [label setFont:LMFont(size, bold)];
    [label setTextColor:LMColor(color)];
    [label setAutoresizingMask:NSViewMinYMargin | NSViewWidthSizable];
    return label;
}

- (NSButton *)buttonWithTitle:(NSString *)title x:(CGFloat)x action:(SEL)action
{
    NSButton *button = [[[NSButton alloc] initWithFrame:NSMakeRect(x, 410, 92, 32)] autorelease];
    [button setTitle:title];
    [button setTarget:self];
    [button setAction:action];
    [button setAutoresizingMask:NSViewMinYMargin | NSViewMinXMargin];
    return button;
}

- (void)buildWindow
{
    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 760, 520)
        styleMask:NSTitledWindowMask | NSClosableWindowMask |
            NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:WindowTitle];
    [window setMinSize:NSMakeSize(640, 440)];
    [window setBackgroundColor:LMColor(0xf3f6fa)];

    NSView *content = [window contentView];
    heading = [self labelWithFrame:NSMakeRect(24, 474, 420, 30) size:21 bold:YES color:0x242c39];
    detail = [self labelWithFrame:NSMakeRect(24, 450, 520, 20) size:12 bold:NO color:0x697488];
    [content addSubview:heading];
    [content addSubview:detail];

    picker = [[[NSSegmentedControl alloc] initWithFrame:NSMakeRect(24, 410, 400, 32)] autorelease];
    [picker setSegmentCount:[stations count]];
    for (NSUInteger i = 0; i < [stations count]; i++) {
        [picker setLabel:[[stations objectAtIndex:i] name] forSegment:i];
        [picker setWidth:132 forSegment:i];
    }
    [picker setSelectedSegment:0];
    [picker setTarget:self];
    [picker setAction:@selector(stationChanged:)];
    [picker setAutoresizingMask:NSViewMinYMargin];
    [content addSubview:picker];
    [content addSubview:[self buttonWithTitle:@"Previous" x:544 action:@selector(previousDay:)]];
    [content addSubview:[self buttonWithTitle:@"Next day" x:644 action:@selector(nextDay:)]];

    chart = [[[ChartView alloc] initWithFrame:NSMakeRect(24, 24, 712, 368)] autorelease];
    [chart setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [content addSubview:chart];
    [window center];
}

- (void)update
{
    TideStation *station = [stations objectAtIndex:[picker selectedSegment]];
    NSArray *turns = [station turnsForDay:day];
    [heading setStringValue:[station name]];
    [detail setStringValue:[NSString stringWithFormat:@"%@  ·  Day %ld  ·  %lu tide turns",
        [station region], (long)day + 1, (unsigned long)[turns count]]];
    [chart setStation:station day:day];
    printf("%s, day %ld\n", [[station name] UTF8String], (long)day + 1);
    for (NSDictionary *turn in turns) {
        double hour = [[turn objectForKey:@"Hour"] doubleValue];
        printf("  %s water  %02d:%02d  %.2f m\n",
            [[turn objectForKey:@"High"] boolValue] ? "high" : "low ",
            (int)hour, (int)(hour * 60) % 60, [[turn objectForKey:@"Level"] doubleValue]);
    }
    fflush(stdout);
}

- (void)applicationDidFinishLaunching:(NSNotification *)note
{
    stations = [[TideStation sampleStations] retain];
    [self buildWindow];
    [self update];
    [window makeKeyAndOrderFront:nil];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }

- (void)stationChanged:(id)sender { [self update]; }
- (void)previousDay:(id)sender { day = MAX(0, day - 1); [self update]; }
- (void)nextDay:(id)sender { day++; [self update]; }

@end
