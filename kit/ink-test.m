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

static NSColor *pixel(NSBitmapImageRep *rep, int x, int y) {
    return [[rep colorAtX:x y:y] colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
}

static void cursors(void) {
    NSPoint p = NSMakePoint(24,24), tilt = NSMakePoint(65,0);
    assert(LMInkCursorDiameter(LMInkCursorPen,.25,tilt) == LMSizeInkCursorMin);
    assert(LMInkCursorDiameter(LMInkCursorPencil,8,tilt) == 8*LMInkPencilScale(tilt));
    assert(LMInkCursorDiameter(LMInkCursorEraser,0,tilt) == LMSizeInkCursorRing);
    assert(LMInkCursorDiameter(LMInkCursorPen,18,tilt) == 18);
    assert(NSEqualRects(LMInkCursorBounds(LMInkCursorFountain,p,12,tilt),
                        LMInkCursorBounds(LMInkCursorFountain,p,12,NSZeroPoint)));
    // Paint on both extremes, including a fine pen the same color as the
    // paper. Every tool needs a visible edge within its declared damage.
    for (int white=0; white<=1; white++) {
        NSColor *paper = white ? [NSColor whiteColor] : [NSColor blackColor];
        for (int kind=LMInkCursorPen; kind<=LMInkCursorText; kind++) {
            CGFloat width = kind == LMInkCursorPen ? .5 : 12;
            NSRect damage = LMInkCursorBounds(kind,p,width,tilt);
            NSImage *image = [[[NSImage alloc] initWithSize:NSMakeSize(48,48)] autorelease];
            [image lockFocus];
            [paper setFill];
            NSRectFill(NSMakeRect(0,0,48,48));
            LMDrawInkCursor(kind,p,width,tilt,kind == LMInkCursorPen ? paper : [NSColor redColor]);
            [image unlockFocus];
            NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:[image TIFFRepresentation]];
            int visible = 0;
            for (int y=0; y<48; y++) for (int x=0; x<48; x++) {
                NSColor *c = pixel(rep,x,y);
                CGFloat delta = MAX(fabs([c redComponent]-white),fabs([c greenComponent]-white));
                if (delta > .02) assert(NSPointInRect(NSMakePoint(x+.5,47.5-y),damage));
                if (delta > .35) visible++;
            }
            assert(visible > 3);
            NSColor *center = pixel(rep,24,24);
            if (kind == LMInkCursorEraser || kind == LMInkCursorPencil || kind == LMInkCursorCrosshair)
                assert(fabs([center greenComponent]-white) < .02);
            if (kind == LMInkCursorHighlighter)
                assert(fabs([center redComponent]-[center greenComponent]-LMOpacityInkHighlighter) < .03);
            if (kind == LMInkCursorFountain)
                assert([center redComponent] > .9 && [center greenComponent] < .1);
        }
    }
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
    cursors();
    // Ink that goes away narrows along the stroke: full where the weight is 1,
    // nothing where it is 0, and the same mark as ever with no weights.
    LMInkSample level[] = {{{0,0},1},{{10,0},1},{{20,0},1},{{30,0},1},{{40,0},1}};
    CGFloat going[] = {0,0,.5,1,1}, whole[] = {1,1,1,1,1}, gone[] = {0,0,0,0,0};
    NSBezierPath *thinned = LMInkWeightedOutline(level,5,8,NULL,nil,NO,LMInkRaw,going);
    assert(![thinned containsPoint:NSMakePoint(5,2)] && ![thinned containsPoint:NSMakePoint(20,3)]);
    assert([thinned containsPoint:NSMakePoint(20,1)] && [thinned containsPoint:NSMakePoint(35,3)]);
    assert(NSEqualRects([LMInkWeightedOutline(level,5,8,NULL,nil,NO,LMInkBalanced,whole) bounds],
                        [LMInkOutline(level,5,8) bounds]));
    assert(NSHeight([LMInkWeightedOutline(level,5,8,NULL,nil,NO,LMInkRaw,gone) bounds]) < .01);
    assert(level[0].pressure == 1 && going[2] == .5);
    puts("LumenKit ink dots, pressure, joins, reversals, hit distances, stabilization, fountain nib, thinning and pen cursors passed");
    [pool drain];
    return 0;
}
