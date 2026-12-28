// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNStencils.h"
#include <assert.h>

static NSMutableDictionary *object(NSString *type, NSRect r) {
    NSMutableDictionary *o = [NSMutableDictionary dictionaryWithObjectsAndKeys:type,@"type",type,@"id",nil];
    LNSetFrame(o,r);
    return o;
}

static NSPoint vertex(NSBezierPath *path, NSInteger index) {
    NSPoint points[3];
    [path elementAtIndex:index associatedPoints:points];
    return points[0];
}

static void geometry(void) {
    NSDictionary *box = object(@"rect",NSMakeRect(80,40,-80,-40));
    NSDictionary *oval = object(@"ellipse",NSMakeRect(80,40,-80,-40));
    assert(NSEqualRects([LNDiagramPath(box) bounds],NSMakeRect(0,0,80,40)));
    assert(NSEqualRects([LNDiagramPath(oval) bounds],NSMakeRect(0,0,80,40)));
    assert(LNDiagramHit(box,NSMakePoint(6,6),0) && !LNDiagramHit(oval,NSMakePoint(6,6),0));
    assert(!LNDiagramHit(box,NSZeroPoint,0) && LNDiagramHit(box,NSZeroPoint,4));

    NSDictionary *node = object(@"diamond",NSMakeRect(-40,-20,80,40));
    assert(LNShape(node) && LNDiagramHit(node,NSZeroPoint,0));
    assert(!LNDiagramHit(node,NSMakePoint(35,16),2));
    assert(LNDiagramHit(node,NSMakePoint(-20,12),1));
    assert(NSEqualPoints(LNAnchor(node,NSMakePoint(80,40)),NSMakePoint(20,10)));
    NSBezierPath *path = LNDiagramPath(node);
    assert([path elementCount] == 5 && [path elementAtIndex:4] == NSClosePathBezierPathElement);
    assert(NSEqualPoints(vertex(path,0),NSMakePoint(0,-20)));
    assert(NSEqualPoints(vertex(path,1),NSMakePoint(40,0)));

    NSMutableDictionary *line = object(@"line",NSMakeRect(80,40,-120,-60));
    assert(LNConnector(line) && [LNDiagramPath(line) elementCount] == 2);
    assert(LNDiagramHit(line,NSMakePoint(20,10),0));
    [line setObject:@"elbow" forKey:@"route"];
    path = LNDiagramPath(line);
    assert([path elementCount] == 3);
    assert(NSEqualPoints(vertex(path,1),NSMakePoint(-40,40)));
    assert(!LNDiagramHit(line,NSMakePoint(20,10),4));
    assert(LNDiagramHit(line,NSMakePoint(20,42),1) && LNDiagramHit(line,NSMakePoint(-40,10),0));
    [line setObject:@"arrow" forKey:@"type"];
    path = LNDiagramPath(line);
    NSPoint wing = vertex(path,3);
    assert(wing.y > -20 && LNDiagramHit(line,wing,0));
    assert(NSEqualPoints(vertex(path,4),LNEnd(line)));
    LNSetFrame(line,NSMakeRect(100,10,-90,0));
    path = LNDiagramPath(line);
    assert([path elementCount] == 5 && vertex(path,2).x > 10);
    assert(LNDiagramHit(line,vertex(path,2),0));

    // Move a node through the bend. A leg hidden inside either shape
    // disappears and the other leg stops at the visible edge.
    [line setObject:@"line" forKey:@"type"];
    NSMutableDictionary *target = object(@"ellipse",NSMakeRect(-120,-100,40,40));
    NSDictionary *attached = LNAttach(line,node,target);
    assert(NSEqualPoints(LNStart(attached),NSMakePoint(-40,0)));
    assert(NSEqualPoints(LNEnd(attached),NSMakePoint(-100,-60)));
    LNSetFrame(target,NSMakeRect(0,60,40,40));
    NSArray *list = [NSArray arrayWithObjects:node,target,attached,nil];
    NSDictionary *moved = [LNReconnect(list) lastObject];
    assert(NSEqualPoints(LNStart(moved),NSMakePoint(20,10)));
    assert(NSEqualPoints(LNEnd(moved),NSMakePoint(20,60)));
    LNSetFrame(target,NSMakeRect(80,-8,40,40));
    moved = [LNReconnect(list) lastObject];
    assert(NSEqualPoints(LNStart(moved),NSMakePoint(40,0)));
    assert(NSEqualPoints(LNEnd(moved),NSMakePoint(84,0)));
    NSArray *subset = [NSArray arrayWithObjects:node,moved,nil];
    assert([LNReconnectSnapshot(subset,NO) lastObject] == moved);
    NSDictionary *released = [LNReconnect(subset) lastObject];
    assert(![released objectForKey:@"to"] && NSEqualPoints(LNEnd(released),LNEnd(moved)));
}

static void stencils(void) {
    NSPoint center = NSMakePoint(-42.5,173.25);
    NSMutableSet *ids = [NSMutableSet set];
    NSArray *names = [NSArray arrayWithObjects:@"phone",@"browser",@"button",@"field",@"card",@"flow",nil];
    for (NSString *name in [names arrayByAddingObjectsFromArray:names]) {
        NSArray *items = LNStencil(name,center);
        assert([items count] > 1 && ![items isKindOfClass:[NSMutableArray class]]);
        assert([NSJSONSerialization isValidJSONObject:items]);
        assert([LNReconnect(items) isEqual:items]);
        NSRect bounds = NSZeroRect;
        NSUInteger arrows = 0, labels = 0;
        for (NSDictionary *o in items) {
            assert(![o isKindOfClass:[NSMutableDictionary class]]);
            NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:LNKey(o)];
            assert(uuid && ![ids containsObject:LNKey(o)]);
            [uuid release];
            [ids addObject:LNKey(o)];
            bounds = NSUnionRect(bounds,LNFrame(o));
            if ([LNKind(o) isEqual:@"arrow"]) {
                assert([o objectForKey:@"from"] && [o objectForKey:@"to"]);
                assert([[o objectForKey:@"route"] isEqual:@"elbow"]);
                ++arrows;
            }
            if (LNShape(o) || LNConnector(o)) assert([LNDiagramPath(o) elementCount]);
            else {
                assert([[o objectForKey:@"text"] length] && NSHeight(LNFrame(o)) >= LMTypeBodyHeight);
                ++labels;
            }
        }
        assert(labels && NSEqualPoints(LNCenter(bounds),center));
        if ([name isEqual:@"flow"]) assert(arrows == 3);
    }
    assert(![LNStencil(@"unknown",center) count]);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    geometry();
    stencils();
    [pool drain];
    return 0;
}
