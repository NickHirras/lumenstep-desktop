// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNCanvas.h"
#import "LNLayerModel.h"
#import "../kit/LumenBar.inc"
#include <assert.h>

@interface LNCanvas (Testing)
- (void)begin:(NSPoint)point pressure:(CGFloat)pressure mode:(NSString *)mode clicks:(NSInteger)clicks;
- (void)end:(NSPoint)point pressure:(CGFloat)pressure;
- (void)drawObject:(NSDictionary *)item proposed:(BOOL)proposed opacity:(CGFloat)alpha;
@end

@interface TestCanvas : LNCanvas {
@public
    NSMutableArray *paintOrder;
}
@end
@implementation TestCanvas
- (void)drawObject:(NSDictionary *)item proposed:(BOOL)proposed opacity:(CGFloat)alpha {
    if (paintOrder) {
        [paintOrder addObject:LNKey(item)];
        if ([LNLayerID(item) isEqual:@"ink"]) assert(alpha==.4);
    }
    [super drawObject:item proposed:proposed opacity:alpha];
}
@end

// Exercise the same immutable replacement boundary as the document's
// undo owner. A selection, a canceled gesture and a failed edit publish none.
@interface Owner : NSObject <LNCanvasDelegate> {
@public
    NSArray *items;
    NSUInteger changes;
}
@end
@implementation Owner
- (void)canvas:(LNCanvas *)canvas replaceObjects:(NSArray *)values {
    [items release]; items = [values copy]; changes++;
    [canvas showObjects:items paper:@"plain"];
}
- (void)dealloc { [items release]; [super dealloc]; }
@end

static NSDictionary *layer(NSString *key, CGFloat opacity, BOOL hidden, BOOL locked) {
    return [NSDictionary dictionaryWithObjectsAndKeys:key,@"id",key,@"title",
        [NSNumber numberWithDouble:opacity],@"opacity",[NSNumber numberWithBool:hidden],@"hidden",
        [NSNumber numberWithBool:locked],@"locked",nil];
}
static NSMutableDictionary *box(NSString *key, NSString *layerID, CGFloat x, CGFloat y) {
    NSMutableDictionary *item = [NSMutableDictionary dictionaryWithObjectsAndKeys:key,@"id",
        @"rect",@"type",layerID,@"layer",nil];
    LNSetFrame(item,NSMakeRect(x,y,20,20));
    return item;
}
static void gesture(LNCanvas *v, NSString *tool, CGFloat x, CGFloat y, CGFloat dx, CGFloat dy) {
    [v begin:NSMakePoint(x,y) pressure:1 mode:tool clicks:1];
    [v end:NSMakePoint(x+dx,y+dy) pressure:0];
}
static void arrow(LNCanvas *v, unichar code) {
    NSString *key=[NSString stringWithCharacters:&code length:1];
    [v keyDown:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:0 windowNumber:[[v window] windowNumber] context:nil characters:key
        charactersIgnoringModifiers:key isARepeat:NO keyCode:0]];
}
static void layers(TestCanvas *v, Owner *owner) {
    NSDictionary *base=layer(@"base",1,NO,NO), *ink=layer(@"ink",.4,NO,NO);
    NSDictionary *hidden=layer(@"draft",1,YES,NO), *locked=layer(@"guide",1,NO,YES);
    NSArray *stack=[NSArray arrayWithObjects:base,ink,hidden,locked,nil];
    NSMutableDictionary *source=box(@"paper",nil,0,0);
    [source setObject:[NSNumber numberWithBool:YES] forKey:@"locked"];
    NSDictionary *a=box(@"a",nil,40,40), *b=box(@"b",@"ink",40,40);
    NSDictionary *c=box(@"c",@"draft",40,40), *d=box(@"d",@"guide",140,40);
    NSArray *all=[NSArray arrayWithObjects:source,b,c,a,d,nil];
    NSDictionary *note=[NSDictionary dictionaryWithObjectsAndKeys:all,@"objects",stack,@"layers",nil];
    assert([LNLayerID(a) isEqual:@"base"] && LNArtworkOpacity(note,b)==.4);
    assert(LNArtworkOpacity(note,c)==0 && LNArtworkLocked(note,d) && LNArtworkLocked(note,source));
    [v setLayers:stack active:@"ink"];
    [v showObjects:all paper:@"plain"];
    NSArray *visible=[NSArray arrayWithObjects:@"paper",@"a",@"b",@"d",nil];
    assert([[v lumenAccessibilityItemIDs] isEqual:visible]);
    assert(![v lumenAccessibilityActivateAtIndex:3]);
    [v selectAll:nil];
    assert([[v selectedIDs] count]==2 && ![v canGroupSelection]);
    [v selectIDs:nil];
    gesture(v,@"select",50,50,0,0);
    assert([[[v selectedIDs] firstObject] isEqual:@"b"]);
    gesture(v,@"eraser",150,50,0,0);
    assert(!owner->changes);
    [v setLayers:[NSArray arrayWithObjects:ink,base,hidden,locked,nil] active:@"ink"];
    gesture(v,@"select",50,50,0,0);
    assert([[[v selectedIDs] firstObject] isEqual:@"a"]);
    [v setLayers:stack active:@"guide"];
    gesture(v,@"pen",200,50,20,20);
    [v insertStencil:@"button"];
    assert(!owner->changes);
    [v setLayers:stack active:@"ink"];
    [v begin:NSMakePoint(300,40) pressure:1 mode:@"pen" clicks:1];
    v->paintOrder=[NSMutableArray array];
    [v display];
    assert([v->paintOrder count]==5 && [[v->paintOrder lastObject] isEqual:@"d"]);
    assert([[v->paintOrder objectAtIndex:2] isEqual:@"b"] && ![v->paintOrder containsObject:@"c"]);
    v->paintOrder=nil;
    [v setLayers:stack active:@"draft"];
    [v end:NSMakePoint(320,40) pressure:0];
    gesture(v,@"pen",210,50,20,20);
    assert(!owner->changes);
    [v setLayers:stack active:@"ink"];
    gesture(v,@"pen",200,50,20,20);
    assert(owner->changes==1 && [owner->items count]==6);
    assert([LNLayerID([owner->items lastObject]) isEqual:@"ink"]);
    assert(LNFind(owner->items,@"c")==c && LNFind(owner->items,@"d")==d);
    [v selectAll:nil]; [v delete:nil];
    assert(owner->changes==2 && [owner->items count]==3);
    assert(LNFind(owner->items,@"paper")==source && LNFind(owner->items,@"c")==c && LNFind(owner->items,@"d")==d);
    [v setLayers:[NSArray arrayWithObjects:layer(@"base",0,NO,NO),layer(@"draft",1,NO,NO),locked,nil] active:@"draft"];
    assert([[v lumenAccessibilityItemIDs] count]==3);
    [v selectAll:nil];
    assert([[v selectedIDs] isEqual:[NSArray arrayWithObject:@"c"]]);
    [v setLayers:nil active:nil];
}
static void groups(LNCanvas *v, Owner *owner) {
    NSUInteger start=owner->changes;
    NSArray *initial=[NSArray arrayWithObjects:box(@"a",nil,10,20),box(@"b",nil,40,30),
        box(@"c",nil,90,60),box(@"d",nil,200,90),nil];
    [v showObjects:initial paper:@"plain"];
    [v selectIDs:[NSArray arrayWithObjects:@"a",@"b",nil]];
    assert([v canGroupSelection] && ![v canUngroupSelection]);
    [v groupSelection:YES];
    NSArray *inner=[[owner->items copy] autorelease];
    assert(owner->changes==start+1 && ![v canGroupSelection] && [v canUngroupSelection]);
    [v selectIDs:[NSArray arrayWithObjects:@"a",@"c",nil]];
    assert([[v selectedIDs] count]==3);
    [v groupSelection:YES];
    NSArray *outer=[[owner->items copy] autorelease];
    assert(owner->changes==start+2 && [[LNFind(outer,@"a") objectForKey:@"groups"] count]==2);
    [v selectIDs:nil];
    gesture(v,@"select",20,30,0,0);
    assert([[v selectedIDs] count]==3);
    NSRect target=NSMakeRect(-5.25,10.5,200,120);
    [v positionSelection:target];
    assert(owner->changes==start+3 && NSEqualRects(target,[v selectionBounds]));
    [v positionSelection:target]; [v positionSelection:NSZeroRect];
    [v positionSelection:NSMakeRect(NAN,0,100,100)];
    assert(owner->changes==start+3);
    [v showObjects:outer paper:@"plain"]; // replay a single undo
    assert(NSEqualRects([v selectionBounds],NSMakeRect(10,20,100,60)));
    [v arrangeSelection:@"duplicate"];
    assert([owner->items count]==7 && [[v selectedIDs] count]==3);
    NSArray *copy=[LNFind(owner->items,[[v selectedIDs] firstObject]) objectForKey:@"groups"];
    NSArray *path=[LNFind(outer,@"a") objectForKey:@"groups"];
    assert([copy count]==2 && ![[copy firstObject] isEqual:[path firstObject]] &&
        ![[copy lastObject] isEqual:[path lastObject]]);
    [v groupSelection:NO];
    [v selectIDs:[NSArray arrayWithObject:LNKey([owner->items objectAtIndex:4])]];
    assert([[v selectedIDs] count]==2);
    [v copy:nil]; [v paste:nil];
    assert([owner->items count]==9 && [[v selectedIDs] count]==2);
    [v showObjects:outer paper:@"plain"];
    [v selectIDs:[NSArray arrayWithObject:@"b"]];
    [v groupSelection:NO];
    assert([owner->items isEqual:inner]);
    [v selectAll:nil];
    [v arrangeSelection:@"top"];
    assert(LNValue(LNFind(owner->items,@"a"),@"y")==20 && LNValue(LNFind(owner->items,@"b"),@"y")==30);
    assert(LNValue(LNFind(owner->items,@"c"),@"y")==20);
    [v arrangeSelection:@"distributeX"];
    assert(LNValue(LNFind(owner->items,@"c"),@"x")==120);
    [v selectIDs:[NSArray arrayWithObject:@"a"]];
    [v arrangeSelection:@"front"];
    assert([LNKey([owner->items lastObject]) isEqual:@"b"]);
    [v groupSelection:NO]; [v selectIDs:[NSArray arrayWithObject:@"a"]];
    assert([[v selectedIDs] count]==1);
    [v showObjects:initial paper:@"plain"];
    assert(![v canUngroupSelection]);
    for (int pass=0; pass<3; pass++) {
        NSUInteger before=owner->changes;
        for (NSString *key in [NSArray arrayWithObjects:@"b",@"c",@"d",nil]) {
            [v selectIDs:[NSArray arrayWithObjects:@"a",key,nil]];
            [v groupSelection:YES];
        }
        [v groupSelection:YES]; // already one group
        assert(owner->changes==before+3);
        for (NSUInteger size=4; size>1; size--) {
            [v selectIDs:[NSArray arrayWithObject:@"a"]];
            assert([[v selectedIDs] count]==size);
            [v groupSelection:NO];
        }
        assert(owner->changes==before+6 && [owner->items isEqual:initial]);
    }
}
static void moveLayers(LNCanvas *v, Owner *owner) {
    // A linked selection shares the source's artwork and layer stack.
    [v selectIDs:[NSArray arrayWithObjects:@"a",@"b",nil]];
    [v groupSelection:YES];
    NSDictionary *blank=LNBlank(@"Source",[NSArray array]);
    NSString *root=LNKey(blank);
    NSArray *library=LNEdit([NSArray arrayWithObject:blank],root,owner->items);
    library=LNKeep(library,root,[v selectedIDs]);
    NSDictionary *base=layer(@"base",1,NO,NO), *ink=layer(@"ink",.5,NO,NO);
    NSArray *stack=[NSArray arrayWithObjects:base,ink,nil];
    library=LNApplyLayers(library,LNFind(library,root),stack,@"ink");
    library=LNMoveArtwork(library,LNFind(library,root),[v selectedIDs],@"ink");
    for (NSDictionary *note in library) {
        assert([[note objectForKey:@"layers"] isEqual:stack]);
        for (NSString *key in [v selectedIDs])
            assert([LNLayerID(LNFind([note objectForKey:@"objects"],key)) isEqual:@"ink"]);
    }
    [v setLayers:stack active:@"ink"];
    [v showObjects:[LNFind(library,root) objectForKey:@"objects"] paper:@"plain"];
    assert([[v selectedIDs] count]==2);
    arrow(v,NSLeftArrowFunctionKey);
    assert([[v selectedIDs] isEqual:[NSArray arrayWithObject:@"d"]]);
    arrow(v,NSRightArrowFunctionKey);
    assert([[v selectedIDs] count]==2);
    NSArray *locked=[NSArray arrayWithObjects:base,layer(@"ink",.5,NO,YES),nil];
    NSArray *restricted=LNApplyLayers(library,LNFind(library,root),locked,@"ink");
    NSDictionary *source=LNFind(restricted,root);
    assert([LNActiveLayer(source) isEqual:@"base"]);
    [v setLayers:locked active:LNActiveLayer(source)];
    assert(![[v selectedIDs] count]);
    NSUInteger before=owner->changes;
    gesture(v,@"select",20,30,50,50);
    gesture(v,@"eraser",20,30,50,50);
    assert(![[v selectedIDs] count] && owner->changes==before);
    [v setReadOnly:YES]; [v selectAll:nil];
    assert([[v selectedIDs] count]==4);
    [v setReadOnly:NO];
    assert([[v selectedIDs] count]==2);
    assert(LNMoveArtwork(restricted,source,[v selectedIDs],@"ink")==restricted);
    [v setLayers:stack active:@"base"];
    [v selectIDs:[NSArray arrayWithObject:@"a"]];
    [v arrangeSelection:@"duplicate"];
    assert([[v selectedIDs] count]==2);
    for (NSString *key in [v selectedIDs]) assert([LNLayerID(LNFind(owner->items,key)) isEqual:@"base"]);
    [[v window] display];
}
int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSRect frame = NSMakeRect(0,0,600,420);
    NSWindow *window = [[NSWindow alloc] initWithContentRect:frame styleMask:NSTitledWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    TestCanvas *v = [[TestCanvas alloc] initWithFrame:frame];
    Owner *owner = [Owner new];
    [v setDelegate:owner]; [window setContentView:v]; [window makeKeyAndOrderFront:nil];
    layers(v,owner);
    groups(v,owner);
    moveLayers(v,owner);
    [v setDelegate:nil]; [owner release]; [v release]; [window close];
    puts("Notes layers, hidden artwork, locking, nested groups, precision, arrangement and paste passed");
    [pool drain];
    return 0;
}
