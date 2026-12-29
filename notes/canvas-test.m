// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNCanvas.h"
#import "LNPages.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenScroll.h"
#import "LNGeometry.h"
#include <assert.h>
#include <time.h>

@interface LNCanvas (Input)
- (void)lumenPen:(NSString *)phase point:(NSPoint)point pressure:(CGFloat)pressure tilt:(NSPoint)tilt
          eraser:(BOOL)eraser time:(NSTimeInterval)time;
- (void)lumenTouchDown:(int)tid point:(NSPoint)p time:(NSTimeInterval)t;
- (void)lumenTouchMoved:(int)tid point:(NSPoint)p time:(NSTimeInterval)t;
- (void)lumenTouchUp:(int)tid point:(NSPoint)p time:(NSTimeInterval)t;
@end

@interface Sink : NSObject <LNCanvasDelegate> {
@public
    NSArray *items;
    NSUInteger changes, follows;
    NSString *followed;
}
@end
@implementation Sink
- (void)canvas:(LNCanvas *)canvas replaceObjects:(NSArray *)objects {
    [items release]; items = [objects copy]; changes++;
}
- (void)openCanvasItem:(NSDictionary *)item label:(NSString *)label {
    follows++;
    [followed release]; followed=[(label ?: LNKey(item)) copy];
}
- (void)dealloc { [followed release]; [items release]; [super dealloc]; }
@end

static void pen(LNCanvas *v, NSString *phase, CGFloat x, CGFloat y, CGFloat pressure) {
    [v lumenPen:phase point:[v convertPoint:NSMakePoint(x,y) toView:nil]
       pressure:pressure tilt:NSZeroPoint eraser:NO time:1];
}
static void stroke(LNCanvas *v, NSString *tool, CGFloat x, CGFloat y, CGFloat dx, CGFloat dy) {
    [v setTool:tool];
    pen(v,@"down",x,y,1); pen(v,@"move",x+dx,y+dy,1); pen(v,@"up",x+dx,y+dy,0);
}
static double clockMS(void) {
    struct timespec tv;
    clock_gettime(CLOCK_MONOTONIC,&tv);
    return tv.tv_sec*1000.0 + tv.tv_nsec/1e6;
}
// Optional repeatable software redraw measurement. Include the one-time
// overview render separately from the steady-state navigation cost. This
// does not time the digitizer, compositor presentation or application I/O.
static void profile(LNCanvas *v) {
    NSMutableArray *list = [NSMutableArray array];
    for (int i=0; i<10000; ++i) {
        CGFloat x = (i%100)*75, y = (i/100)*36;
        NSMutableArray *points = [NSMutableArray array];
        for (int j=0;j<22;++j) [points addObject:[NSArray arrayWithObjects:
            [NSNumber numberWithDouble:x+j*2],[NSNumber numberWithDouble:y+8*sin(j*.7)],
            [NSNumber numberWithDouble:.5+.25*cos(j*.3)],nil]];
        NSMutableDictionary *o = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            [NSString stringWithFormat:@"item%d",i],@"id",@"ink",@"type",points,@"points",
            [NSNumber numberWithDouble:2.5],@"width",nil];
        LNSetFrame(o, NSMakeRect(x,y-8,42,16));
        [list addObject:o];
    }
    NSWindow *win=[v window];
    [win setContentSize:NSMakeSize(1000,650)];
    [v resetViewport]; [v showObjects:list paper:@"dots"]; [win display];
    double begin=clockMS();
    for (int i=0; i<50; i++) {
        NSAutoreleasePool *inner=[NSAutoreleasePool new];
        if (i%2) [v zoomOut:nil]; else [v zoomIn:nil];
        [v display];
        [inner drain];
    }
    fprintf(stderr,"10,000 x 22: %.2f ms per redraw at normal zoom\n",(clockMS()-begin)/50);
    begin=clockMS();
    [v zoomToFit:nil]; [v display];
    fprintf(stderr,"10,000 x 22: %.2f ms first fit\n",clockMS()-begin);
    begin=clockMS();
    for (int i=0; i<30; ++i) [v display];
    fprintf(stderr,"10,000 x 22: %.2f ms per redraw at fit\n",(clockMS()-begin)/30);
}

static void drawing(LNCanvas *v, Sink *sink) {
    [v showObjects:nil paper:@"plain"]; [v resetViewport];
    [v setSmoothing:LMInkSteady]; [v setTool:@"fountain"];
    [v setOption:@"hold" enabled:YES];
    NSUInteger before = sink->changes;
    [v lumenPen:@"down" point:[v convertPoint:NSMakePoint(50,60) toView:nil]
       pressure:.4 tilt:NSMakePoint(35,25) eraser:NO time:1];
    pen(v,@"move",110,61,.6); pen(v,@"move",170,60,1);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:LMTimeInkHold/1000.+.10]];
    assert(sink->changes == before);
    pen(v,@"up",170,60,0);
    assert(sink->changes == before+1 && [v canRestoreInk]);
    assert([LNKind([sink->items lastObject]) isEqual:@"line"]);
    stroke(v,@"select",100,60,10,20);
    // Recreate from the serialization format, with no in-memory history.
    NSData *json = [NSJSONSerialization dataWithJSONObject:sink->items options:0 error:NULL];
    NSArray *saved = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
    [v showObjects:nil paper:@"plain"];
    [v showObjects:saved paper:@"plain"]; [v selectAll:nil];
    [v restoreInk:nil];
    NSDictionary *ink = [sink->items lastObject];
    assert([[ink objectForKey:@"brush"] isEqual:@"fountain"] && LNValue(ink,@"smoothing")==LMInkSteady);
    NSArray *sample = [[ink objectForKey:@"points"] firstObject];
    assert([[sample objectAtIndex:0] doubleValue]==60 && [[sample objectAtIndex:1] doubleValue]==80);
    assert([[sample objectAtIndex:2] doubleValue]==.4 && [[sample objectAtIndex:3] doubleValue]==35);
    // Rotate a nearly horizontal corrected connector by dragging its end.
    // Restoring ink must rotate its small variations too.
    [v showObjects:saved paper:@"plain"]; [v selectAll:nil];
    stroke(v,@"select",180,80,-120,120);
    [v restoreInk:nil];
    NSArray *middle = [[[sink->items lastObject] objectForKey:@"points"] objectAtIndex:1];
    assert([[middle objectAtIndex:0] doubleValue]==59 && [[middle objectAtIndex:1] doubleValue]==140);
    [v setTool:@"pen"];
    pen(v,@"down",50,100,1); pen(v,@"move",175,100,1);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:LMTimeInkHold/1000.+.10]];
    pen(v,@"up",175,150,0);
    assert([LNKind([sink->items lastObject]) isEqual:@"ink"]);
    [v setOption:@"hold" enabled:NO];
    [v showObjects:nil paper:@"plain"];
    stroke(v,@"pen",147,80,0,80);
    [v setOption:@"circle" enabled:YES];
    before = sink->changes;
    pen(v,@"down",217,120,1);
    for (int i=1; i<48; i++)
        pen(v,@"move",147+70*cos(i*M_PI/24),120+60*sin(i*M_PI/24),1);
    pen(v,@"up",217,120,0);
    assert([[v selectedIDs] count]==1 && sink->changes==before);
    pen(v,@"down",147,120,1); pen(v,@"up",152,120,0);
    assert(LNValue([sink->items lastObject],@"x")==152 && [sink->items count]==1);
    before = sink->changes;
    [v setOption:@"scratch" enabled:YES];
    pen(v,@"down",100,100,1); pen(v,@"move",200,104,1); pen(v,@"move",101,108,1);
    pen(v,@"move",199,112,1); pen(v,@"up",100,116,0);
    assert(![sink->items count] && sink->changes==before+1);
    // Underlined handwriting remains ordinary ink. Navigate in page order,
    // including a reversed underline and a wrap past the last heading.
    for (int y=240; y>=80; y-=160) {
        stroke(v,@"pen",110,y-25,20,16);
        stroke(v,@"pen",250,y,-160,0);
        [v selectIDs:[NSArray arrayWithObject:LNKey([sink->items lastObject])]];
        [v refineSelection:nil];
    }
    [v selectIDs:nil];
    before = sink->changes;
    assert([v visitHeadingForward:YES] && [[v selectedIDs] count]==2);
    assert([[v selectedIDs] containsObject:LNKey([sink->items lastObject])]);
    assert([v visitHeadingForward:NO] && [[v selectedIDs] containsObject:LNKey([sink->items firstObject])]);
    assert([v visitHeadingForward:YES] && [[v selectedIDs] containsObject:LNKey([sink->items lastObject])]);
    assert(before==sink->changes);
    [v resetViewport]; [v showObjects:nil paper:@"plain"];
    assert(![v visitHeadingForward:YES]);
    stroke(v,@"rect",50,60,80,60);
    stroke(v,@"diamond",300,200,80,60);
    stroke(v,@"elbow",90,90,250,140);
    NSDictionary *wire = [sink->items lastObject];
    assert([[wire objectForKey:@"route"] isEqual:@"elbow"] && [wire objectForKey:@"from"] && [wire objectForKey:@"to"]);
    [v selectIDs:[NSArray arrayWithObject:LNKey(wire)]];
    NSPoint tip = LNEnd(wire);
    stroke(v,@"select",tip.x,tip.y,480-tip.x,220-tip.y);
    assert(![[sink->items lastObject] objectForKey:@"to"]);
    stroke(v,@"select",480,220,-140,10);
    assert([[sink->items lastObject] objectForKey:@"to"]);
    [v setOption:@"snap" enabled:YES];
    stroke(v,@"select",65,75,12,138);
    assert(LNValue([sink->items firstObject],@"y")==200);
    [v selectAll:nil]; [v arrangeSelection:@"duplicate"];
    assert([sink->items count]==6 && [[v selectedIDs] count]==3);
    assert([[v selectedIDs] containsObject:[[sink->items lastObject] objectForKey:@"to"]]);
    [v showObjects:nil paper:@"plain"]; [v insertStencil:@"flow"];
    assert([sink->items count]>6 && [sink->items count]==[[v selectedIDs] count]);
    NSRect first = LNFrame([sink->items firstObject]);
    [v insertStencil:@"phone"];
    NSDictionary *phone = [sink->items objectAtIndex:[sink->items count]-[[v selectedIDs] count]];
    assert(NSMinX(LNFrame(phone))>NSMaxX(first));
    [v zoomToSelection:nil]; NSDictionary *pos = [v viewport];
    [v resetViewport]; [v restoreViewport:pos]; assert([[v viewport] isEqual:pos]);
    [[v window] display];
}

static void notebook(LNCanvas *view) {
    NSWindow *window = [view window];
    [view resetViewport];
    [view showObjects:[NSArray array] paper:@"notebook:cornell"];
    [view setMinimumPages:4];
    [view goToPage:3];
    assert([view pageCount]==4 && [view currentPage]==3);
    assert(NSContainsRect([view visiblePaperRect],LNPageRect(3)));
    NSDictionary *third = [view viewport];
    [view toggleWritingZoom:nil];
    [window setContentSize:NSMakeSize(380,740)];
    [window display];
    assert([view isWritingZoom]);
    assert([view currentPage]==3 && NSContainsRect([view visiblePaperRect],LNPageRect(3)));
    [view goToPage:99]; assert([view currentPage]==4 && ![view isWritingZoom]);
    [view restoreViewport:third]; assert([view currentPage]==3);
    [view setMinimumPages:2]; assert([view currentPage]==2);
    NSMutableDictionary *mark = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"note",@"id",@"text",@"type",@"Here",@"text",nil];
    LNSetFrame(mark,LNPageContentRect(5));
    [view showObjects:[NSArray arrayWithObject:mark] paper:@"notebook:cornell"];
    assert([view pageCount]==5 && [view currentPage]==2);
    [view goToPage:5]; [view zoomIn:nil];
    NSPoint center = LNCenter([view visiblePaperRect]);
    [window setContentSize:NSMakeSize(700,380)];
    NSPoint after = LNCenter([view visiblePaperRect]);
    assert(hypot(center.x-after.x,center.y-after.y)<.01);
    [view fitPage:nil]; assert([view currentPage]==5);
    [view showObjects:[NSArray array] paper:@"notebook:cornell"];
    assert([view pageCount]==2 && [view currentPage]==2);
    [view showObjects:[NSArray array] paper:@"plain"];
    assert([view pageCount]==0 && [view currentPage]==0);
    [view resetViewport];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSRect frame = NSMakeRect(0,0,600,420);
    NSWindow *window = [[NSWindow alloc] initWithContentRect:frame styleMask:NSTitledWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    LNCanvas *v = [[LNCanvas alloc] initWithFrame:frame];
    Sink *sink = [Sink new];
    [v setDelegate:sink]; [window setContentView:v]; [window makeKeyAndOrderFront:nil];
    [v showObjects:nil paper:@"dots"];
    pen(v,@"down",20,30,.2); pen(v,@"move",40,31,.7);
    [v lumenTouchDown:10 point:NSZeroPoint time:1];
    [v lumenTouchMoved:10 point:NSMakePoint(112,22) time:2];
    pen(v,@"up",80,30,.9);
    assert(NSEqualRects(frame,[v visiblePaperRect]));
    assert(sink->changes == 1 && [sink->items count] == 1);
    NSArray *points = [[sink->items lastObject] objectForKey:@"points"];
    assert([points count] == 3 && [[[points objectAtIndex:1] lastObject] doubleValue] == .7);
    pen(v,@"down",100,100,1); pen(v,@"cancel",101,101,1);
    assert(sink->changes == 1);
    [v selectAll:nil]; [v refineSelection:nil];
    assert([LNKind([sink->items lastObject]) isEqual:@"line"] && [v canRestoreInk]);
    [v restoreInk:nil];
    assert([[[sink->items lastObject] objectForKey:@"points"] isEqual:points]);

    stroke(v,@"rect",100,100,90,50);
    stroke(v,@"ellipse",300,100,70,50);
    stroke(v,@"arrow",320,120,-210,0);
    NSDictionary *arrow = [sink->items lastObject];
    assert([[arrow objectForKey:@"w"] doubleValue] < 0 && [arrow objectForKey:@"to"]);
    [v setTool:@"select"];
    pen(v,@"down",80,80,1); pen(v,@"move",200,80,1); pen(v,@"move",200,165,1);
    pen(v,@"move",80,165,1); pen(v,@"up",80,80,1);
    assert([[v selectedIDs] count] == 1);
    stroke(v,@"select",125,110,20,10);
    assert([[[sink->items objectAtIndex:1] objectForKey:@"x"] doubleValue] == 120);
    assert(![[[sink->items lastObject] objectForKey:@"w"] isEqual:[arrow objectForKey:@"w"]]);
    stroke(v,@"select",214,164,15,10);
    assert([[[sink->items objectAtIndex:1] objectForKey:@"w"] doubleValue] == 105);
    NSDictionary *proposedText = [NSDictionary dictionaryWithObjectsAndKeys:@"text",@"type",
        @"Buy milk",@"text",[NSNumber numberWithInt:460],@"w",[NSNumber numberWithInt:320],@"h",nil];
    NSDictionary *label = [[v sizedAdditions:[NSArray arrayWithObject:proposedText]] lastObject];
    assert(NSWidth(LNFrame(label)) < 460 && NSHeight(LNFrame(label)) >= 20 && NSHeight(LNFrame(label)) < 60);
    NSMutableDictionary *remote = [NSMutableDictionary dictionaryWithDictionary:arrow];
    [remote setObject:[NSNumber numberWithDouble:5100] forKey:@"x"];
    [v showProposedObjects:[NSArray arrayWithObject:remote]];
    [v showProposalBounds]; [window display];
    assert(NSMinX([v visiblePaperRect]) > 4500 && [[v lumenAccessibilityItemIDs] count] == 4);
    [v showProposedObjects:nil];
    assert(NSEqualRects(frame,[v visiblePaperRect]));
    [v showProposedObjects:[NSArray arrayWithObject:remote]];
    [v showProposalBounds]; [v zoomIn:nil];
    NSRect manual = [v visiblePaperRect];
    [v showProposedObjects:nil];
    assert(NSEqualRects(manual,[v visiblePaperRect]));
    [v resetViewport];
    stroke(v,@"eraser",180,115,0,0);
    assert([sink->items count] == 3 && ![[sink->items lastObject] objectForKey:@"to"]);

    [v setTool:@"check"];
    pen(v,@"down",100,202,1);
    NSTextView *editor = [[v subviews] lastObject];
    assert([editor isKindOfClass:[NSTextView class]]);
    [editor setString:@"Review the drawing"]; [v finishEditing];
    assert([[[sink->items lastObject] objectForKey:@"text"] isEqual:@"Review the drawing"]);
    assert([v lumenAccessibilityActivateAtIndex:3]);
    assert([[[sink->items lastObject] objectForKey:@"checked"] boolValue]);
    [v setTool:@"text"]; pen(v,@"down",154,210,1);
    [[[v subviews] lastObject] setString:@"Review the final drawing"]; [v finishEditing];
    assert([sink->items count] == 4 && [[[sink->items lastObject] objectForKey:@"checked"] boolValue]);
    [v selectAll:nil]; [v copy:nil]; [v paste:nil];
    assert([sink->items count] == 8 && [[v selectedIDs] count] == 4);
    [v delete:nil]; assert([sink->items count] == 4);
    // Simulate another client owning a screenshot. It must paste as exactly
    // one image, rather than resurrecting our local editable selection.
    NSPasteboard *board = [NSPasteboard generalPasteboard];
    NSData *png = [[board dataForType:@"image/png"] copy];
    assert([png length]);
    [board declareTypes:[NSArray arrayWithObject:@"image/png"] owner:nil];
    assert([board setData:png forType:@"image/png"]); [png release];
    [v paste:nil]; [window display];
    assert([sink->items count] == 5 && [LNKind([sink->items lastObject]) isEqual:@"image"]);
    [v setTool:@"pen"];
    pen(v,@"down",298,210,.2); pen(v,@"move",298,210,.95); pen(v,@"up",298,210,0);
    assert([[[sink->items lastObject] objectForKey:@"points"] count] == 2);
    stroke(v,@"eraser",298,210,18,4);
    assert([sink->items count] == 5 && [LNKind([sink->items lastObject]) isEqual:@"image"]);
    [v selectIDs:[NSArray arrayWithObject:LNKey([sink->items lastObject])]];
    [v delete:nil]; assert([sink->items count] == 4);

    pen(v,@"leave",0,0,0);
    [v lumenTouchDown:1 point:NSMakePoint(20,100) time:1];
    [v lumenTouchDown:2 point:NSMakePoint(100,100) time:1];
    [v lumenTouchMoved:2 point:NSMakePoint(180,100) time:2];
    [v lumenTouchUp:1 point:NSMakePoint(20,100) time:3];
    [v lumenTouchUp:2 point:NSMakePoint(180,100) time:3];
    NSRect viewport = [v visiblePaperRect];
    assert(NSWidth(viewport) == 300 && NSMinX(viewport) == 10);
    [v zoomToFit:nil]; [window display]; [v resetViewport];
    [v setFingerDrawing:YES]; [v setTool:@"pen"];
    [v lumenTouchDown:1 point:NSMakePoint(30,110) time:4];
    [v lumenTouchUp:1 point:NSMakePoint(40,120) time:5];
    assert([sink->items count] == 5);
    [window display];
    [v setInkWidth:5]; [v setTool:@"fineliner"];
    pen(v,@"down",20,35,.15); pen(v,@"move",160,35,1); pen(v,@"up",160,35,0);
    NSDictionary *fine = [sink->items lastObject];
    assert([[fine objectForKey:@"brush"] isEqual:@"fineliner"] && LNValue(fine,@"width") == 5);
    assert([[[[fine objectForKey:@"points"] firstObject] objectAtIndex:2] doubleValue] == .15);
    [v setTool:@"pencil"];
    [v lumenPen:@"down" point:[v convertPoint:NSMakePoint(20,70) toView:nil]
       pressure:.4 tilt:NSMakePoint(55,-15) eraser:NO time:1];
    pen(v,@"move",160,70,1); [window display]; pen(v,@"up",160,70,0);
    [window display];
    stroke(v,@"select",70,70,10,5);
    NSDictionary *pencil = [sink->items lastObject];
    assert([[pencil objectForKey:@"brush"] isEqual:@"pencil"] && LNValue(pencil,@"x") == 30);
    NSArray *first = [[pencil objectForKey:@"points"] firstObject];
    assert([first count] == 5 && [[first objectAtIndex:3] doubleValue] == 55 &&
           [[first objectAtIndex:4] doubleValue] == -15);
    [window display];
    [v resetViewport];
    NSPoint anchor = NSMakePoint(100,140);
    NSDictionary *startViewport = [v viewport];
    [v lumenSetZoom:1 at:anchor phase:LMZoomBegin];
    [v lumenSetZoom:1.1 at:anchor phase:LMZoomChange];
    [v lumenSetZoom:1.2 at:anchor phase:LMZoomChange];
    [v lumenPanZoomBy:NSMakePoint(12,18)];
    assert(fabs([v lumenZoomScale]-1.2) < 1e-6);
    NSPoint panned = NSPointFromString([[v viewport] objectForKey:@"origin"]);
    assert(fabs(panned.x-8) < 1e-6 && fabs(panned.y-10) < 1e-6);
    [v lumenSetZoom:1 at:anchor phase:LMZoomCancel];
    assert([[v viewport] isEqual:startViewport]);
    drawing(v,sink);
    NSMutableDictionary *node = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"decision",@"id",@"diamond",@"type",@"Amount valid?",@"text",nil];
    NSRect box = NSMakeRect(30,20,220,120);
    LNSetFrame(node,box);
    [v showObjects:[NSArray arrayWithObject:node] paper:@"plain"];
    assert([v lumenAccessibilityActivateAtIndex:0]);
    [[[v subviews] lastObject] setString:@"Amount positive?"];
    [v finishEditing];
    assert([[v lumenAccessibilityLabelAtIndex:0] isEqual:@"Amount positive?"]);
    assert(NSEqualRects(box,LNFrame([sink->items firstObject])));
    assert([v lumenAccessibilityActivateAtIndex:0]);
    [[[v subviews] lastObject] setString:@""]; [v finishEditing];
    assert([sink->items count]==1 && ![[sink->items firstObject] objectForKey:@"text"]);
    assert(NSEqualRects(box,LNFrame([sink->items firstObject])));
    // Pen contact on a link still writes. A finger tap opens it, and
    // a drag, pinch or nearby pen cancels a potential follow.
    [v setFingerDrawing:NO]; [v resetViewport];
    NSMutableDictionary *card=[NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"card",@"id",@"reference",@"type",nil];
    LNSetFrame(card,NSMakeRect(10,10,300,150));
    [v showObjects:[NSArray arrayWithObject:card] paper:@"plain"];
    stroke(v,@"pen",40,40,60,70);
    assert(!sink->follows && [sink->items count]==2);
    NSPoint tap=NSMakePoint(220,80);
    [v lumenTouchDown:1 point:tap time:1]; [v lumenTouchUp:1 point:tap time:2];
    assert(!sink->follows);
    pen(v,@"leave",40,40,0);
    [v lumenTouchDown:1 point:tap time:1];
    [v lumenTouchMoved:1 point:NSMakePoint(240,80) time:2];
    [v lumenTouchUp:1 point:tap time:3];
    [v lumenTouchDown:1 point:tap time:1]; [v lumenTouchDown:2 point:NSMakePoint(80,40) time:2];
    [v lumenTouchUp:2 point:NSMakePoint(80,40) time:3]; [v lumenTouchUp:1 point:tap time:4];
    assert(!sink->follows);
    [v lumenTouchDown:1 point:tap time:1]; [v lumenTouchUp:1 point:tap time:2];
    assert(sink->follows==1 && [sink->followed isEqual:@"card"]);
    assert([v lumenAccessibilityActivateAtIndex:0] && sink->follows==2);
    [v resetViewport];
    NSMutableDictionary *links=[NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"text-item",@"id",@"text",@"type",@"[[One]]\n[[Two]]",@"text",nil];
    LNSetFrame(links,NSMakeRect(10,10,260,80));
    [v showObjects:[NSArray arrayWithObject:links] paper:@"plain"];
    tap=NSMakePoint(30,41);
    [v lumenTouchDown:1 point:tap time:1]; [v lumenTouchUp:1 point:tap time:2];
    assert(sink->follows==3 && [sink->followed isEqual:@"[[Two]]"]);
    notebook(v);
    if (getenv("LUMEN_NOTES_PROFILE")) profile(v);
    [v setDelegate:nil]; [sink release]; [v release]; [window close];
    puts("Notes ink, palm suppression, lasso, connectors, text, checks, copy, pinch and cancellation passed");
    [pool drain];
    return 0;
}
