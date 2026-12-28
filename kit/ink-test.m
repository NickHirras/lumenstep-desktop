// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenInk.h>
#include <assert.h>

static void smoothing(void) {
    // An isolated one-unit wobble in an otherwise straight line. Compare
    // the painted boundary, and retain the endpoints even with steady on.
    LMInkSample line[9];
    for (int i=0; i<9; i++)
        line[i] = (LMInkSample){{i*8, i==4 ? 1 : 0}, 1};
    LMInkSample original[9];
    memcpy(original,line,sizeof(line));
    CGFloat height[3];
    for (int level=LMInkRaw; level<=LMInkSteady; level++) {
        NSBezierPath *stroke = LMInkStyledOutline(line,9,2,NULL,nil,NO,level);
        assert([stroke containsPoint:line[0].point] && [stroke containsPoint:line[8].point]);
        height[level] = NSMaxY([stroke bounds]);
    }
    assert(height[LMInkSteady] < height[LMInkBalanced] && height[LMInkBalanced] < height[LMInkRaw]);
    assert(height[LMInkBalanced] == NSMaxY([LMInkOutline(line,9,2) bounds]));
    assert(!memcmp(original,line,sizeof(line)));
    for (int i=0; i<9; i++)
        line[i] = (LMInkSample){{.5*i, i%2 ? -.4 : .4}, 1};
    NSBezierPath *raw = LMInkStyledOutline(line,9,.3,NULL,nil,NO,LMInkRaw);
    NSBezierPath *steady = LMInkStyledOutline(line,9,.3,NULL,nil,NO,LMInkSteady);
    assert(![raw containsPoint:NSMakePoint(2,0)] && [steady containsPoint:NSMakePoint(2,0)]);
    assert([steady containsPoint:line[0].point] && [steady containsPoint:line[8].point]);
    LMInkSample turn[] = {{{0,0},1},{{8,0},1},{{8,8},1},{{8,0},1}};
    NSBezierPath *corners = LMInkStyledOutline(turn,4,1,NULL,nil,NO,LMInkSteady);
    assert([corners containsPoint:NSMakePoint(8,0)] && [corners containsPoint:NSMakePoint(8,8)]);
}

static void fountain(void) {
    LMInkSample across[] = {{{0,0},1}, {{80,0},1}};
    LMInkSample down[] = {{{0,0},1}, {{0,80},1}};
    NSBezierPath *thin = LMInkStyledOutline(across,2,16,NULL,nil,YES,LMInkBalanced);
    NSBezierPath *thick = LMInkStyledOutline(down,2,16,NULL,nil,YES,LMInkBalanced);
    assert(NSWidth([thick bounds]) > 1.4*NSHeight([thin bounds]));
    assert([thick containsPoint:NSMakePoint(6,40)]);
    assert(![thick containsPoint:NSMakePoint(6,0)] && ![thick containsPoint:NSMakePoint(6,80)]);
    for (int i=0; i<=80; i++) assert([thin containsPoint:NSMakePoint(i,0)]);
    NSPoint tilt[] = {{65,0},{65,0}};
    NSBezierPath *slanted = LMInkStyledOutline(across,2,16,tilt,nil,YES,LMInkBalanced);
    assert(NSHeight([slanted bounds]) > NSHeight([thin bounds]));
    NSBezierPath *dot = LMInkStyledOutline(across,1,16,NULL,nil,YES,LMInkRaw);
    assert([dot containsPoint:NSZeroPoint] && NSWidth([dot bounds]) > NSHeight([dot bounds]));
    across[0].pressure = 0;
    NSBezierPath *light = LMInkStyledOutline(across,1,16,NULL,nil,YES,LMInkRaw);
    assert(NSWidth([light bounds]) > 0 && NSWidth([light bounds]) < NSWidth([dot bounds])/3);
    LMInkSample loop[] = {{{0,0},1}, {{32,0},1}, {{32,0},1}, {{0,0},1}};
    NSBezierPath *reverse = LMInkStyledOutline(loop,4,8,NULL,nil,YES,LMInkSteady);
    for (int i=0; i<=32; i++) assert([reverse containsPoint:NSMakePoint(i,0)]);
}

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
    smoothing();
    fountain();
    puts("LumenKit ink dots, pressure, joins, reversals, hit distances, stabilization and fountain nib passed");
    [pool drain];
    return 0;
}
