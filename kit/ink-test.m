// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenInk.h>
#include <assert.h>

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    LMInkSample samples[] = {{{10, 20}, 0}, {{10, 20}, 0}, {{30, 20}, .5},
                             {{50, 20}, 1}, {{50, 40}, 1}, {{50, 20}, .5}};
    assert([LMInkOutline(NULL, 0, 8) isEmpty]);
    assert([LMInkOutline(samples, 2, 8) containsPoint:NSMakePoint(10, 20)]);
    NSBezierPath *outline = LMInkOutline(samples, 6, 8);
    assert(![outline containsPoint:NSMakePoint(11, 22)]);
    assert([outline containsPoint:NSMakePoint(48, 22)]);
    assert([outline containsPoint:NSMakePoint(50, 40)]);
    for (int i = 10; i <= 50; i++) assert([outline containsPoint:NSMakePoint(i, 20)]);
    for (int i = 20; i <= 40; i++) assert([outline containsPoint:NSMakePoint(50, i)]);
    assert(LMInkDistanceToSegment(NSMakePoint(5, 4), NSZeroPoint, NSMakePoint(10, 0)) == 4);
    assert(LMInkDistanceToSegment(NSMakePoint(3, 4), NSZeroPoint, NSZeroPoint) == 5);
    puts("LumenKit ink dots, pressure, joins, reversals and hit distances passed");
    [pool drain];
    return 0;
}
