// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNArrange.h"
#include <assert.h>
#include <stdio.h>

static NSMutableDictionary *object(NSString *key, NSString *kind, NSRect frame) {
    NSMutableDictionary *item = [NSMutableDictionary dictionaryWithObjectsAndKeys:key,@"id",kind,@"type",nil];
    LNSetFrame(item,frame);
    return item;
}

static void placement(void) {
    NSDictionary *a = object(@"a",@"rect",NSMakeRect(-10,-10,20,10));
    NSDictionary *b = object(@"b",@"ellipse",NSMakeRect(40,60,40,30));
    NSDictionary *c = object(@"c",@"diamond",NSMakeRect(16,10,10,20));
    NSDictionary *d = object(@"d",@"image",NSMakeRect(90,120,40,30));
    NSArray *list = [NSArray arrayWithObjects:c,a,d,b,nil];
    NSSet *keys = [NSSet setWithObjects:@"a",@"b",@"c",nil];
    NSArray *commands = [NSArray arrayWithObjects:@"left",@"centerX",@"right",@"top",@"centerY",@"bottom",nil];
    for (NSUInteger i=0; i<[commands count]; ++i) {
        NSArray *result = LNArrange(list,keys,[commands objectAtIndex:i]);
        assert([result count] == [list count] && [result objectAtIndex:2] == d);
        assert([[result valueForKey:@"id"] isEqual:[list valueForKey:@"id"]]);
        for (NSDictionary *item in result) if (item != d) {
            NSRect r = LNFrame(item);
            CGFloat position = i<3 ? NSMinX(r) : NSMinY(r);
            CGFloat length = i<3 ? NSWidth(r) : NSHeight(r);
            assert(position + (i%3)*length/2 == -10 + (i%3)*(i<3 ? 90 : 100)/2.0);
        }
    }
    NSArray *row = LNArrange(list,keys,@"distributeX");
    NSArray *column = LNArrange(list,keys,@"distributeY");
    assert(NSEqualPoints(LNStart([row firstObject]),NSMakePoint(20,10)));
    assert(NSEqualPoints(LNStart([column firstObject]),NSMakePoint(16,20)));
    assert([row lastObject] == b && [column objectAtIndex:1] == a);
    assert(LNArrange(list,[NSSet setWithObjects:@"a",@"b",nil],@"distributeX") == list);
    assert(LNArrange(list,keys,@"other") == list);
    NSSet *pair = [NSSet setWithObjects:@"b",@"c",nil];
    NSArray *front = [NSArray arrayWithObjects:a,d,c,b,nil], *back = [NSArray arrayWithObjects:c,b,a,d,nil];
    assert([LNArrange(list,pair,@"front") isEqual:front]);
    assert([LNArrange(list,pair,@"back") isEqual:back]);

    // Overlap forces a center-spacing fallback, preserving the endpoints.
    LMCanvasItem items[] = {{0,30,30},{1,5,30},{2,0,30}};
    LMCanvasArrange(items,3,LMCanvasDistribute);
    assert(items[1].index==1 && items[1].offset==10);
}

static void selection(void) {
    NSArray *sample = [NSArray arrayWithObjects:[NSNumber numberWithDouble:3], [NSNumber numberWithDouble:-2],
        [NSNumber numberWithDouble:.53], [NSNumber numberWithDouble:-19], [NSNumber numberWithDouble:32],nil];
    NSMutableDictionary *stroke = object(@"mark",@"ink",NSMakeRect(3,-2,9,8));
    NSArray *legacy = [NSArray arrayWithObjects:[NSNumber numberWithInt:12],[NSNumber numberWithInt:6],nil];
    [stroke setObject:[NSArray arrayWithObjects:sample,legacy,nil] forKey:@"points"];
    [stroke setObject:@"fountain" forKey:@"brush"];
    [stroke setObject:[NSNumber numberWithDouble:2] forKey:@"width"];
    NSDictionary *edge = object(@"edge",@"line",NSMakeRect(30,20,-12,-9));
    NSDictionary *text = object(@"caption",@"text",NSMakeRect(0,10,40,20));
    NSArray *list = [NSArray arrayWithObjects:stroke,edge,text,nil];
    NSSet *all = [NSSet setWithArray:[list valueForKey:@"id"]];
    NSRect from = NSMakeRect(-10,-10,50,40), to = NSMakeRect(0,10,100,120);
    NSArray *result = LNScaleSelection(list,all,from,to);
    assert(NSEqualPoints(LNStart([result objectAtIndex:1]),NSMakePoint(80,100)));
    assert(NSEqualPoints(LNEnd([result objectAtIndex:1]),NSMakePoint(56,73)));
    assert(NSEqualRects(LNFrame([result lastObject]),NSMakeRect(40,90,40,20)));
    NSArray *point = [[[result firstObject] objectForKey:@"points"] firstObject];
    assert([[point objectAtIndex:0] doubleValue]==26 && [[point objectAtIndex:1] doubleValue]==34);
    for (int i=2; i<5; ++i) assert([point objectAtIndex:i]==[sample objectAtIndex:i]);
    NSArray *last = [[[result firstObject] objectForKey:@"points"] lastObject];
    assert([last count]==2 && [[last lastObject] doubleValue]==58);
    assert([[[result firstObject] objectForKey:@"brush"] isEqual:@"fountain"]);
    assert(fabs(LNValue([result firstObject],@"width") - 2*sqrt(6)) < 1e-6);
    assert([[sample firstObject] doubleValue]==3 && LNValue(stroke,@"width")==2);
    assert(LNScaleSelection(list,all,from,from)==list);
    assert(LNScaleSelection(list,all,NSZeroRect,to)==list);
    NSArray *aligned = LNArrange(list,all,@"left");
    NSArray *moved = [[[aligned firstObject] objectForKey:@"points"] firstObject];
    assert([[moved firstObject] doubleValue]==0 && [[moved lastObject] doubleValue]==32);

    NSDictionary *a = object(@"a",@"rect",NSMakeRect(0,0,20,20));
    NSDictionary *b = object(@"b",@"ellipse",NSMakeRect(100,0,20,20));
    NSDictionary *arrow = LNAttach(object(@"wire",@"arrow",NSZeroRect),b,a);
    NSArray *graph = [NSArray arrayWithObjects:b,arrow,a,nil];
    NSArray *expanded = LNScaleSelection(graph,[NSSet setWithObjects:@"a",@"b",nil],
        NSMakeRect(0,0,120,20),NSMakeRect(0,0,240,40));
    NSDictionary *wire = [expanded objectAtIndex:1];
    assert(NSEqualPoints(LNStart(wire),NSMakePoint(200,20)) && NSEqualPoints(LNEnd(wire),NSMakePoint(40,20)));
    NSMutableDictionary *line = object(@"elbow",@"line",NSZeroRect);
    [line setObject:@"elbow" forKey:@"route"];
    NSDictionary *node = object(@"node",@"diamond",NSMakeRect(100,100,20,20));
    graph = [NSArray arrayWithObjects:node,LNAttach(line,a,node),a,nil];
    NSArray *alignedGraph = LNArrange(graph,[NSSet setWithArray:[graph valueForKey:@"id"]],@"top");
    NSDictionary *updated = [alignedGraph objectAtIndex:1];
    assert([[updated objectForKey:@"route"] isEqual:@"elbow"]);
    assert([[updated objectForKey:@"to"] isEqual:@"node"]);
    assert(NSEqualPoints(LNEnd(updated),NSMakePoint(100,10)));
    // A linked excerpt that omits the source shape keeps both references.
    NSArray *subset = [NSArray arrayWithObjects:arrow,a,nil];
    NSArray *preview = LNScaleSelection(subset,[NSSet setWithObject:@"a"],from,to);
    assert([preview firstObject]==arrow && [[arrow objectForKey:@"from"] isEqual:@"b"]);
}

static void guides(void) {
    NSPoint guide;
    NSRect moving = NSMakeRect(-50,-30,20,20);
    NSDictionary *a = object(@"a",@"rect",NSMakeRect(0,0,40,40));
    NSDictionary *b = object(@"b",@"image",NSMakeRect(100,0,40,40));
    NSArray *list = [NSArray arrayWithObjects:a,b,nil];
    NSData *targets = LNSnapTargets(list,nil);
    assert([targets length]==2*sizeof(NSRect));
    // Guide coordinates must stay independent of live preview edits.
    NSMutableDictionary *temporary = object(@"new",@"rect",LNFrame(a));
    NSData *snapshot = LNSnapTargets([NSArray arrayWithObject:temporary],nil);
    LNSetFrame(temporary,NSMakeRect(600,300,60,60));
    NSPoint frozen = LNSnapToTargets(snapshot,moving,NSMakePoint(52,38),3,&guide);
    assert(NSEqualPoints(frozen,NSMakePoint(50,40)));
    NSPoint d = LNSnapToTargets(targets,moving,NSMakePoint(52,38),3,&guide);
    assert(NSEqualPoints(d,NSMakePoint(50,40)) && NSEqualPoints(guide,NSMakePoint(0,20)));
    d = LNSnapToTargets(targets,moving,NSMakePoint(112,30),3,&guide);
    assert(NSEqualPoints(d,NSMakePoint(110,30)) && NSEqualPoints(guide,NSMakePoint(70,0)));
    d = LNSnapDelta(list,nil,moving,NSMakePoint(29,30),3,&guide);
    assert(d.x==30 && guide.x==0);
    d = LNSnapDelta(list,[NSSet setWithObject:@"a"],moving,NSMakePoint(52,30),3,&guide);
    assert(d.x==52 && isnan(guide.x));
    d = LNSnapDelta(list,nil,moving,NSMakePoint(52,38),1,&guide);
    assert(d.x==52 && d.y==38 && isnan(guide.x) && isnan(guide.y));
    d = LNSnapDelta(list,nil,moving,NSMakePoint(52,20000),5,&guide);
    assert(d.x==52 && isnan(guide.x));
    d = LNSnapDelta(list,nil,NSMakeRect(1,1,20,20),NSMakePoint(0,2),5,&guide);
    assert(d.x==0 && isnan(guide.x) && d.y==-1);
    NSArray *marks = [NSArray arrayWithObjects:object(@"m",@"ink",LNFrame(a)),
        object(@"l",@"line",LNFrame(a)),object(@"w",@"arrow",LNFrame(a)),nil];
    d = LNSnapDelta(marks,nil,moving,NSMakePoint(52,38),3,&guide);
    assert(d.x==52 && d.y==38 && isnan(guide.x) && isnan(guide.y));
    d = LNSnapDelta(list,nil,moving,NSMakePoint(52,38),0,NULL);
    assert(d.x==52 && d.y==38);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    placement();
    selection();
    guides();
    [pool drain];
    puts("Canvas alignment, distribution, stacking, multi-resize, ink, attachments and snapping passed");
    return 0;
}
