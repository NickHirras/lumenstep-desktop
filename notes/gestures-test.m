// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNGestures.h"
#include <assert.h>

static NSDictionary *stroke(NSString *key, const NSPoint *path, NSUInteger n) {
    NSMutableDictionary *o = [NSMutableDictionary dictionaryWithObjectsAndKeys:key,@"id",@"ink",@"type",
        @"#336699",@"color",[NSNumber numberWithInt:3],@"width",@"pencil",@"brush",nil];
    NSMutableArray *points = [NSMutableArray array];
    NSRect box = LNBox(path[0], path[0]);
    for (NSUInteger i=0; i<n; i++) {
        [points addObject:[NSArray arrayWithObjects:[NSNumber numberWithDouble:path[i].x],
            [NSNumber numberWithDouble:path[i].y],[NSNumber numberWithDouble:.4],
            [NSNumber numberWithInt:10],[NSNumber numberWithInt:-15],nil]];
        box = NSUnionRect(box,LNBox(path[i],path[0]));
    }
    [o setObject:points forKey:@"points"];
    LNSetFrame(o,box);
    return o;
}
#define STROKE(key,...) stroke(key,(NSPoint[]){__VA_ARGS__},sizeof((NSPoint[]){__VA_ARGS__})/sizeof(NSPoint))

static NSDictionary *loop(CGFloat rx, CGFloat ry, CGFloat turns) {
    NSPoint p[101];
    for (int i=0; i<=100; i++) {
        CGFloat angle = -2*M_PI*turns*i/100;
        p[i] = NSMakePoint(rx*cos(angle)+.45*sin(i),ry*sin(angle)+.4*cos(i));
    }
    return stroke(@"loop",p,101);
}

static void shapes(void) {
    NSDictionary *box = STROKE(@"box",{-80,2},{-81,0},{-80,1},{-81,0},{-79,1},{-30,-1},
                               {20,0},{20,60},{-80,59},{-78,3});
    NSDictionary *shape = LNRecognizedShape(box,1);
    assert([LNKind(shape) isEqual:@"rect"] && [LNKey(shape) isEqual:@"box"]);
    assert([[shape objectForKey:@"color"] isEqual:@"#336699"] && LNValue(shape,@"width")==3);
    assert(![shape objectForKey:@"points"] && ![shape objectForKey:@"brush"]);
    assert([[box objectForKey:@"points"] count]==10 && [[box objectForKey:@"brush"] isEqual:@"pencil"]);
    NSDictionary *diamond = STROKE(@"d",{0,-35},{51,0},{1,34},{-51,0},{1,-35});
    assert([LNKind(LNRecognizedShape(diamond,2)) isEqual:@"diamond"]);
    assert([LNKind(LNRecognizedShape(loop(60,27,1),.5)) isEqual:@"ellipse"]);
    NSDictionary *line = STROKE(@"l",{100,50},{70,49},{0,50});
    shape = LNRecognizedShape(line,1);
    assert([LNKind(shape) isEqual:@"line"] && LNStart(shape).x==100 && LNEnd(shape).x==0);
    NSDictionary *held = STROKE(@"held",{0,0},{100,0},{98,1},{99,-1},{98,1},{100,0});
    assert([LNKind(LNRecognizedShape(held,1)) isEqual:@"line"]);
    NSDictionary *arrow = STROKE(@"a",{100,50},{45,49},{0,50},{21,61},{0,50},{19,39});
    shape = LNRecognizedShape(arrow,1);
    assert([LNKind(shape) isEqual:@"arrow"] && LNStart(shape).x==100 && LNEnd(shape).x==0);
    assert([LNKind(LNRecognizedShape(STROKE(@"a",{0,0},{60,60},{55,40},{60,60},{40,55}),1)) isEqual:@"arrow"]);
    assert(!LNRecognizedShape(STROKE(@"dot",{1,2},{1,2}),8));
    assert(!LNRecognizedShape(STROKE(@"tiny",{0,0},{4,4}),1));
    assert(!LNRecognizedShape(STROKE(@"hook",{0,0},{100,0},{80,20}),1));
    assert(!LNRecognizedShape(STROKE(@"bad",{0,0},{100,NAN}),1));
    assert(!LNRecognizedShape(loop(30,30,.7),1));
    assert(!LNRecognizedShape(loop(50,30,2),1));
    assert(!LNRecognizedShape(STROKE(@"eight",{0,0},{20,20},{0,35},{-20,20},{0,0},
                              {20,-20},{0,-35},{-20,-20},{0,0}),1));
}

static void selection(void) {
    NSDictionary *circle = loop(70,45,.97);
    NSDictionary *check = [NSDictionary dictionaryWithObjectsAndKeys:@"check",@"type",@"task",@"id",
        [NSNumber numberWithInt:32],@"w",[NSNumber numberWithInt:26],@"h",nil];
    NSArray *list = [NSArray arrayWithObjects:circle,check,STROKE(@"edge",{54,2},{72,5}),
        STROKE(@"outside",{60,34},{65,35}),STROKE(@"background",{-230,-50},{230,50}),nil];
    assert(([LNCircledIDs(circle,list,1) isEqual:[NSSet setWithObjects:@"task",@"edge",nil]]));
    assert(![LNCircledIDs(loop(70,45,.5),list,1) count]);
    assert(![LNCircledIDs(loop(70,45,1),list,.2) count]);
    assert(![LNCircledIDs(loop(70,45,2),list,1) count]);
}

static void scratching(void) {
    // The two-point stroke intersects every pass, even though its samples
    // lie outside the scratch. The arch has overlapping bounds but no hits.
    NSDictionary *cross = STROKE(@"cross",{47,-20},{47,60});
    NSDictionary *arch = STROKE(@"arch",{-20,60},{-20,-20},{120,-20},{120,60});
    NSDictionary *scratch = STROKE(@"scratch",{0,0},{100,4},{1,8},{99,12},{0,16});
    NSDictionary *shape = LNRecognizedShape(STROKE(@"box",{0,0},{80,0},{80,21},{0,21},{0,0}),1);
    NSArray *list = [NSArray arrayWithObjects:scratch,shape,arch,cross,STROKE(@"once",{50,-20},{50,1}),nil];
    assert([LNScratchTargets(scratch,list,1) isEqual:[NSSet setWithObject:@"cross"]]);
    NSArray *word = [NSArray arrayWithObjects:STROKE(@"first",{11,0},{11,18}),
                     STROKE(@"last",{88,0},{88,18}),nil];
    assert([LNScratchTargets(scratch,word,1) count]==2);
    assert(![LNScratchTargets(scratch,list,.25) count]);
    assert(![LNScratchTargets(STROKE(@"Z",{0,0},{90,0},{0,20},{90,20}),list,1) count]);
    assert(![LNScratchTargets(STROKE(@"word",{0,0},{10,20},{20,0},{30,20},{40,0},
                               {50,20},{60,0},{70,20},{80,0}),list,1) count]);
    NSDictionary *underline = STROKE(@"underline",{0,20},{90,20});
    assert(![LNScratchTargets(STROKE(@"W",{0,0},{5,60},{10,0},{15,60},{20,0}),
                              [NSArray arrayWithObject:underline],1) count]);
    NSDictionary *middle = STROKE(@"middle",{0,-50},{0,50});
    assert(![LNScratchTargets(loop(60,18,2),[NSArray arrayWithObject:middle],1) count]);
    assert(![LNScratchTargets(STROKE(@"line",{0,0},{90,1},{5,1},{95,0},{0,1}),list,1) count]);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    shapes();
    selection();
    scratching();
    [pool drain];
    puts("Notes shape fitting, circle selection and scratch erasing passed");
    return 0;
}
