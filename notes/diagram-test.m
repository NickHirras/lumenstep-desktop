// SPDX-License-Identifier: GPL-2.0-or-later
// Exercise the real proposal boundary with no UI, file access or font server.
#import "LNDiagram.h"
#import "LNLibrary.h"
#import "LNGeometry.h"
#import "LNArrange.h"
#include <assert.h>

static id json(NSString *s) {
    id value = [NSJSONSerialization JSONObjectWithData:[s dataUsingEncoding:NSUTF8StringEncoding]
        options:NSJSONReadingMutableContainers error:NULL];
    assert(value);
    return value;
}

static void flowchart(void) {
    // Input order intentionally differs from the direction of the flow.
    NSMutableDictionary *request = json(@"{\"action\":\"diagram\",\"title\":\"Deposit Funds\",\"nodes\":["
        "{\"key\":\"end\",\"label\":\"Receipt\",\"kind\":\"end\"},"
        "{\"key\":\"valid\",\"label\":\"Valid amount?\",\"kind\":\"decision\"},"
        "{\"key\":\"start\",\"label\":\"Enter amount\",\"kind\":\"start\"},"
        "{\"key\":\"save\",\"label\":\"Post transaction\",\"kind\":\"process\"},"
        "{\"key\":\"fix\",\"label\":\"Correct amount\",\"kind\":\"process\"}],\"edges\":["
        "{\"from\":\"start\",\"to\":\"valid\"},"
        "{\"from\":\"valid\",\"to\":\"save\",\"label\":\"Yes\"},"
        "{\"from\":\"valid\",\"to\":\"fix\",\"label\":\"No\"},"
        "{\"from\":\"save\",\"to\":\"end\"},"
        "{\"from\":\"fix\",\"to\":\"valid\",\"label\":\"Retry\"}]}");
    NSArray *objects = LNAdditions(request), *second = LNAdditions(request);
    assert([objects count]==10 && [LNReconnect(objects) isEqual:objects]);
    assert([[[objects firstObject] objectForKey:@"text"] isEqual:@"Enter amount"]);
    assert([LNKind([objects objectAtIndex:1]) isEqual:@"diamond"]);
    assert([[[objects objectAtIndex:4] objectForKey:@"text"] isEqual:@"Receipt"]);
    assert(LNStart([objects objectAtIndex:8]).x==LNEnd([objects objectAtIndex:8]).x);
    NSArray *nodes = [objects subarrayWithRange:NSMakeRange(0,5)];
    CGFloat y = 0;
    for (NSUInteger i=0; i<[objects count]; i++) {
        NSDictionary *o = [objects objectAtIndex:i], *copy = [second objectAtIndex:i];
        assert(![o objectForKey:@"key"] && ![LNKey(o) isEqual:LNKey(copy)]);
        assert(NSEqualRects(LNFrame(o),LNFrame(copy)));
        if (LNShape(o)) {
            assert(NSMinY(LNFrame(o))>=y);
            y = NSMinY(LNFrame(o));
            assert(NSContainsRect(LNFrame(o),LNDiagramLabelRect(o)));
            for (NSDictionary *other in nodes)
                assert(other==o || !NSIntersectsRect(LNFrame(o),LNFrame(other)));
        } else {
            assert(LNFind(nodes,[o objectForKey:@"from"]) && LNFind(nodes,[o objectForKey:@"to"]));
            assert(LNDiagramHit(o,LNEnd(o),1));
            if (![o objectForKey:@"text"]) continue;
            NSRect label = LNDiagramLabelRect(o);
            assert(NSContainsRect(LNFrame(o),label) && LNDiagramHit(o,LNCenter(label),0));
            for (NSDictionary *node in nodes) assert(!NSIntersectsRect(label,LNFrame(node)));
        }
    }
    NSDictionary *retry = [objects lastObject];
    assert([retry objectForKey:@"track"] && LNDiagramHit(retry,NSMakePoint(LNTrackX(retry),LNStart(retry).y),1));
    NSDictionary *scaled = LNTransformItem(retry,NSZeroPoint,NSMakePoint(15,5),NSMakeSize(2,2));
    assert(LNTrackX(scaled)==2*LNTrackX(retry)+15);
    NSMutableArray *moved = [NSMutableArray arrayWithArray:objects];
    NSMutableDictionary *decision = [NSMutableDictionary dictionaryWithDictionary:[nodes objectAtIndex:1]];
    LNSetFrame(decision,NSOffsetRect(LNFrame(decision),30,0));
    [moved replaceObjectAtIndex:1 withObject:decision];
    NSArray *after = LNReconnect(moved);
    assert(LNEnd([after lastObject]).x==LNEnd(retry).x+30);
    assert([[decision objectForKey:@"text"] isEqual:@"Valid amount?"]);

    NSMutableArray *edges = [request objectForKey:@"edges"];
    [[edges objectAtIndex:1] setObject:@"All validation requirements met" forKey:@"label"];
    [[edges objectAtIndex:2] setObject:@"Deposit limit exceeded" forKey:@"label"];
    NSArray *wide = LNAdditions(request);
    assert(!NSIntersectsRect(LNDiagramLabelRect([wide objectAtIndex:6]),LNDiagramLabelRect([wide objectAtIndex:7])));
    [request setObject:@"note" forKey:@"id"];
    assert(!LNAdditions(request));
    [request setObject:@"current" forKey:@"revision"];
    assert([LNAdditions(request) count]==10);
    [request setObject:@"unexpected" forKey:@"source"];
    assert(!LNAdditions(request));
    [request removeObjectForKey:@"source"];
    for (id edge in json(@"[null,{}, {\"from\":\"end\",\"to\":\"end\"}, {\"from\":\"fix\",\"to\":\"valid\"},"
        "{\"from\":\"save\",\"to\":\"unknown\"},{\"from\":\"save\",\"to\":\"valid\",\"file\":\"secret\"},"
        "{\"from\":\"save\",\"to\":\"valid\",\"label\":\" \"}]")) {
        [edges addObject:edge];
        assert(!LNAdditions(request));
        [edges removeLastObject];
    }
    // A join and a skipped rank.
    [edges removeLastObject];
    [edges addObject:json(@"{\"from\":\"fix\",\"to\":\"end\"}")];
    [edges addObject:json(@"{\"from\":\"start\",\"to\":\"end\"}")];
    objects = LNAdditions(request);
    assert([objects count]==11 && [[objects lastObject] objectForKey:@"track"]);
    assert([[objects objectAtIndex:8] objectForKey:@"to"] &&
           [[[objects objectAtIndex:9] objectForKey:@"to"] isEqual:LNKey([objects objectAtIndex:4])]);
    NSMutableArray *states = [request objectForKey:@"nodes"];
    for (id node in json(@"[null,{}, {\"key\":\"fix\",\"kind\":\"end\",\"label\":\"B\"},"
        "{\"key\":\"b\",\"file\":\"end\",\"label\":\"B\"},{\"key\":\"b\",\"kind\":\"end\",\"label\":\"A\\nB\"}]")) {
        [states addObject:node];
        assert(!LNAdditions(request));
        [states removeLastObject];
    }
    assert(!LNDiagramKey(@"outside key") && !LNDiagramKey(@"µ") && LNDiagramKey(@"a.b:C_d-42"));
    assert(!LNDiagramLabel(@"\t",80) && !LNDiagramLabel(@"abc",2));
}

static void limits(void) {
    NSMutableArray *nodes = [NSMutableArray array], *edges = [NSMutableArray array];
    assert(!LNLayoutDiagram(nodes,edges));
    for (unsigned i=0; i<24; i++) {
        NSString *key = [NSString stringWithFormat:@"%u",i];
        [nodes addObject:[NSDictionary dictionaryWithObjectsAndKeys:key,@"key",key,@"label",@"process",@"kind",nil]];
        [edges addObject:[NSDictionary dictionaryWithObjectsAndKeys:key,@"from",
            [NSString stringWithFormat:@"%u",(i+1)%24],@"to",nil]];
    }
    assert([LNLayoutDiagram(nodes,edges) count]==48);
    for (unsigned i=0; i<17; i++) {
        [edges addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSString stringWithFormat:@"%u",i],@"from",
            [NSString stringWithFormat:@"%u",i+3],@"to",nil]];
        if (i==15) assert([LNLayoutDiagram(nodes,edges) count]==64);
    }
    assert(!LNLayoutDiagram(nodes,edges));
    [nodes addObject:json(@"{\"key\":\"extra\",\"kind\":\"end\",\"label\":\"Stop\"}")];
    assert(!LNLayoutDiagram(nodes,[NSArray array]));
}

static void compose(void) {
    NSMutableDictionary *request = json(@"{\"action\":\"compose\",\"title\":\"Review\",\"objects\":["
        "{\"type\":\"arrow\",\"x\":0,\"y\":0,\"w\":1,\"h\":1,\"from\":\"a\",\"to\":\"b\",\"route\":\"elbow\",\"text\":\"Yes\"},"
        "{\"key\":\"a\",\"type\":\"ellipse\",\"x\":0,\"y\":0,\"w\":80,\"h\":60,\"text\":\"Start\",\"color\":\"#a2B3c4\",\"width\":2.5},"
        "{\"key\":\"b\",\"type\":\"rect\",\"x\":100,\"y\":200,\"w\":140,\"h\":60},"
        "{\"key\":\"c\",\"type\":\"check\",\"x\":24,\"y\":320,\"w\":60,\"h\":40,\"checked\":true}]}");
    NSArray *objects = LNAdditions(request);
    assert([objects count]==4);
    NSDictionary *arrow = [objects firstObject];
    assert([[arrow objectForKey:@"text"] isEqual:@"Yes"]);
    assert([[arrow objectForKey:@"from"] isEqual:LNKey([objects objectAtIndex:1])]);
    assert([[arrow objectForKey:@"to"] isEqual:LNKey([objects objectAtIndex:2])]);
    assert(NSEqualPoints(LNStart(arrow),NSMakePoint(80,30)) && NSEqualPoints(LNEnd(arrow),NSMakePoint(170,200)));
    [request setObject:@"propose" forKey:@"action"];
    [request removeObjectForKey:@"title"];
    assert([LNAdditions(request) count]==4);
    NSMutableArray *items = [request objectForKey:@"objects"];
    NSDictionary *original = [items firstObject];
    for (id field in json(@"[{\"from\":\"b\"},{\"from\":\"c\"},{\"from\":\"outsider\"},{\"track\":60},{\"route\":\"wrong\"},"
        "{\"width\":0},{\"width\":17},{\"width\":true},{\"color\":\"#aabbgg\"},{\"key\":\"b\"},{\"key\":\"?\"},{\"text\":\"123456789012345678901234567890123\"}]")) {
        NSMutableDictionary *bad = [NSMutableDictionary dictionaryWithDictionary:original];
        [bad addEntriesFromDictionary:field];
        [items replaceObjectAtIndex:0 withObject:bad];
        assert(!LNAdditions(request));
    }
    [items replaceObjectAtIndex:0 withObject:original];
    [[items objectAtIndex:1] setObject:[NSNumber numberWithDouble:NAN] forKey:@"width"];
    assert(!LNAdditions(request));
    NSMutableDictionary *draft = json(@"{\"action\":\"draft\",\"title\":\"Sketch\",\"text\":\"Inbox\",\"inbox\":true}");
    assert(LNAdditions(draft));
    [draft setObject:[NSNumber numberWithBool:YES] forKey:@"agent"];
    assert(!LNAdditions(draft));
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    flowchart();
    limits();
    compose();
    [pool drain];
    puts("Notes generated diagrams, proposals and linked editing passed");
    return 0;
}
