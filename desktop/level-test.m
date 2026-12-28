// SPDX-License-Identifier: GPL-2.0-or-later
// A level under a hand: even writes, a guaranteed last one, and nothing that
// was reported in the meantime moves it. Run by desktop/quick-settings-test.
#import <AppKit/AppKit.h>
#import "../kit/LumenKit.h"
#import "../kit/LumenValue.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenTransport.inc"
#include "NativeLevel.inc"

static int failures;
#define CHECK(condition) do { if (!(condition)) { \
    failures++; fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #condition); } } while (0)

@interface Card : NSObject <LiveLevelOwner> {
@public
    NSMutableArray *writes, *times;
    int settled;
}
@end
@implementation Card
- (id)init { self = [super init]; writes = [NSMutableArray new]; times = [NSMutableArray new]; settled = -1; return self; }
- (void)writeLevel:(int)value {
    [writes addObject:[NSNumber numberWithInt:value]];
    [times addObject:[NSNumber numberWithDouble:LMMotionNow()]];
}
- (void)levelSettled:(int)value { settled = value; }
- (void)moved:(NSSlider *)slider { [self writeLevel:[slider intValue]]; }
- (void)dealloc { [writes release]; [times release]; [super dealloc]; }
@end

static void wait(double seconds) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}
static NSArray *numbers(int a, int b, int c) {
    NSMutableArray *list = [NSMutableArray array];
    if (a >= 0) [list addObject:[NSNumber numberWithInt:a]];
    if (b >= 0) [list addObject:[NSNumber numberWithInt:b]];
    if (c >= 0) [list addObject:[NSNumber numberWithInt:c]];
    return list;
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];

    // One click, with the answer to an earlier reading still on its way.
    Card *card = [[Card new] autorelease];
    LiveLevel *level = [[[LiveLevel alloc] initWithLevelOwner:card] autorelease];
    CHECK([level shown:40] == 40);
    [level hold:80]; [level letGo];
    CHECK([card->writes isEqual:numbers(80, -1, -1)]);
    CHECK([level shown:40] == 80);
    CHECK([level shown:80] == 80);
    CHECK([level shown:40] == 80);          // an even older reading, late
    CHECK(card->settled == -1);
    wait(1.1);                              // or somebody else changed it: then it is shown
    CHECK(card->settled == 40 && [level value] == 40);
    CHECK([level shown:30] == 30);

    // Set back before the first change was reported.
    [level shown:40]; [card->writes removeAllObjects];
    [level set:80]; [level set:40];
    CHECK([card->writes isEqual:numbers(80, 40, -1)]);
    CHECK([level value] == 40);

    // Wheel steps count from the last one.
    wait(1.1); [level shown:40]; [card->writes removeAllObjects];
    for (int i = 0; i < 3; i++) [level set:[level value] + 5];
    CHECK([card->writes isEqual:numbers(45, 50, 55)]);

    // A refusal ends at the true value, once.
    card->settled = -1;
    CHECK([level shown:40] == 55);
    wait(1.1);
    CHECK(card->settled == 40 && [level value] == 40);

    // What was reported during a press that changed nothing is shown when it ends.
    [level hold:40]; CHECK([level shown:35] == 40); [level letGo];
    CHECK([level value] == 35);
    [level shown:40];

    // A drag that never pauses is written evenly, and where it ends.
    [card->writes removeAllObjects]; [card->times removeAllObjects];
    for (int i = 0; i <= 50; i++) {
        [level hold:40 + i];
        CHECK([level shown:40] == 40 + i);
        wait(.008);
    }
    [level letGo];
    CHECK([[card->writes lastObject] intValue] == 90);
    CHECK([card->writes count] >= 5 && [card->writes count] <= 14);
    for (NSUInteger i = 1; i + 1 < [card->times count]; i++) {
        double gap = [[card->times objectAtIndex:i] doubleValue] - [[card->times objectAtIndex:i - 1] doubleValue];
        CHECK(gap > .03 && gap < .15);
    }

    // The kit's sliders, moved by the keyboard and by a report.
    LiveSlider *slider = [[[LiveSlider alloc] initWithFrame:NSMakeRect(0, 0, 200, 34)] autorelease];
    [slider setMinValue:1]; [slider setMaxValue:100]; [slider setTarget:card]; [slider setAction:@selector(moved:)];
    [slider showLevel:40]; [card->writes removeAllObjects];
    [slider adjustForKey:NSRightArrowFunctionKey];
    [slider showLevel:40];
    CHECK([slider intValue] == 41 && [card->writes isEqual:numbers(41, -1, -1)]);
    [slider showLevel:41]; [slider showLevel:60];
    CHECK([slider intValue] == 41);
    wait(1.1);
    CHECK([slider intValue] == 60);

    LiveLevelSlider *row = [[[LiveLevelSlider alloc] initWithFrame:NSMakeRect(0, 0, 300, 34)] autorelease];
    [row setTarget:card]; [row setAction:@selector(moved:)];
    [row displayLevel:40 muted:NO identity:@"speakers"]; [card->writes removeAllObjects];
    [row lumenAccessibilitySetValue:70];
    [row displayLevel:40 muted:NO identity:@"speakers"];
    CHECK([row intValue] == 70 && [card->writes isEqual:numbers(70, -1, -1)]);
    [row displayLevel:25 muted:NO identity:@"headphones"];     // another device keeps its own level
    CHECK([row intValue] == 25);

    // A real press, drag and release through a window, with a report in the middle.
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 320, 60)
        styleMask:NSBorderlessWindowMask backing:NSBackingStoreBuffered defer:NO];
    [[window contentView] addSubview:row];
    [row displayLevel:40 muted:NO identity:@"speakers"]; [card->writes removeAllObjects];
    NSEventType types[] = { NSLeftMouseDown, NSLeftMouseDragged, NSLeftMouseDragged };
    CGFloat xs[] = { 60, 120, 180 };
    for (int i = 0; i < 3; i++) {
        NSEvent *event = [NSEvent mouseEventWithType:types[i] location:NSMakePoint(xs[i], 17) modifierFlags:0
            timestamp:0 windowNumber:[window windowNumber] context:nil eventNumber:i clickCount:1 pressure:1];
        if (i) [row mouseDragged:event]; else [row mouseDown:event];
        int held = [row intValue];
        [row displayLevel:40 muted:NO identity:@"speakers"];
        CHECK([row intValue] == held && held != 40);
        wait(.06);
    }
    CHECK([card->writes count] == 3);       // before the button came up
    [row cancelLevel];                      // Escape
    CHECK([[card->writes lastObject] intValue] == 40 && [row intValue] == 40);

    [window release];
    [pool drain];
    if (!failures) puts("level-test: OK");
    return failures != 0;
}
