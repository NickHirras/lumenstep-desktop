// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNCanvas.h"
#import "../kit/LumenBar.inc"
#import "LNGeometry.h"
#import "LNPages.h"
#include <assert.h>

@interface LNCanvas (PenTest)
- (BOOL)lumenDrawsPenCursor;
- (void)lumenPen:(NSString *)phase point:(NSPoint)point pressure:(CGFloat)pressure tilt:(NSPoint)tilt
          eraser:(BOOL)eraser time:(NSTimeInterval)time;
- (void)lumenPenButton:(NSInteger)button pressed:(BOOL)pressed point:(NSPoint)point;
- (void)lumenTouchDown:(int)tid point:(NSPoint)p time:(NSTimeInterval)t;
- (void)lumenTouchMoved:(int)tid point:(NSPoint)p time:(NSTimeInterval)t;
- (void)lumenTouchUp:(int)tid point:(NSPoint)p time:(NSTimeInterval)t;
- (void)lumenTouchCancelled;
- (NSRect)writingArea;
- (NSRect)writingSource;
@end

@interface PenCanvas : LNCanvas
- (NSRect)paintedCursor;
@end
@implementation PenCanvas
- (NSRect)paintedCursor {
    [[self window] displayIfNeeded];
    return paintedPenCursor;
}
@end

@interface PenSink : NSObject <LNCanvasDelegate> {
@public
    NSArray *items;
    NSUInteger undos, redos, menus, changes;
}
@end
@implementation PenSink
- (void)canvas:(LNCanvas *)canvas replaceObjects:(NSArray *)objects {
    [items release]; items = [objects copy]; changes++;
}
- (void)showPenMenuAt:(NSPoint)point { assert(point.x==50 && point.y==80); menus++; }
- (void)undo:(id)sender { undos++; }
- (void)redo:(id)sender { redos++; }
- (void)dealloc { [items release]; [super dealloc]; }
@end

static void pen(LNCanvas *v, NSString *phase, CGFloat x, CGFloat y, CGFloat pressure) {
    [v lumenPen:phase point:[v convertPoint:NSMakePoint(x,y) toView:nil]
       pressure:pressure tilt:NSMakePoint(24,-15) eraser:NO time:1];
}

static void cursorTest(PenCanvas *v) {
    NSPoint tip = NSMakePoint(180,115), tilt = NSMakePoint(24,-15);
    NSPoint button = [v convertPoint:tip toView:nil];
    assert([v lumenDrawsPenCursor] && NSIsEmptyRect([v paintedCursor]));
    pen(v,@"enter",50,80,0);
    assert(NSPointInRect(NSMakePoint(50,80),[v paintedCursor]));
    pen(v,@"hover",tip.x,tip.y,0);
    NSRect fine = [v paintedCursor];
    assert(NSEqualRects(fine,LMInkCursorBounds(LMInkCursorPen,tip,2.5,tilt)));
    [v setInkWidth:10];
    NSRect thick = [v paintedCursor];
    assert(NSWidth(thick)>NSWidth(fine));
    [v zoomIn:nil];
    assert(NSWidth([v paintedCursor])>NSWidth(thick));
    [v resetViewport];
    [v setTool:@"highlighter"];
    NSRect marker = [v paintedCursor];
    assert(NSEqualRects(marker,LMInkCursorBounds(LMInkCursorHighlighter,tip,50,tilt)));
    [v lumenPenButton:2 pressed:YES point:button];
    NSRect ring = [v paintedCursor];
    assert(NSEqualRects(ring,LMInkCursorBounds(LMInkCursorEraser,tip,2*LMSpace1,tilt)));
    pen(v,@"down",tip.x,tip.y,.5);
    [v lumenPenButton:2 pressed:NO point:button];
    assert(NSEqualRects(ring,[v paintedCursor]));
    pen(v,@"up",tip.x,tip.y,0);
    assert(NSEqualRects(marker,[v paintedCursor]));
    [v lumenPen:@"hover" point:button pressure:0 tilt:tilt eraser:YES time:1];
    assert(NSEqualRects(ring,[v paintedCursor]));
    pen(v,@"leave",tip.x,tip.y,0);
    assert(NSIsEmptyRect([v paintedCursor]));
    [v setTool:@"pen"]; [v setInkWidth:2.5];
    pen(v,@"down",tip.x,tip.y,.5);
    assert(NSIsEmptyRect([v paintedCursor]));
    pen(v,@"cancel",tip.x,tip.y,0);
    assert(NSIsEmptyRect([v paintedCursor]));
}

static void chord(LNCanvas *v, int count, CGFloat motion, double duration) {
    for (int i=1; i<=count; i++)
        [v lumenTouchDown:i point:NSMakePoint(i*50,90) time:1];
    [v lumenTouchMoved:1 point:NSMakePoint(50+motion,90) time:1.05];
    for (int i=count; i>0; i--)
        [v lumenTouchUp:i point:NSMakePoint(i*50,90) time:1+duration];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSRect frame=NSMakeRect(0,0,680,520);
    NSWindow *window=[[NSWindow alloc] initWithContentRect:frame styleMask:NSTitledWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    PenCanvas *v=[[PenCanvas alloc] initWithFrame:frame];
    PenSink *sink=[PenSink new];
    [v setDelegate:sink]; [window setContentView:v]; [window makeKeyAndOrderFront:nil];
    cursorTest(v);
    assert(!sink->changes);

    chord(v,2,1,.1); chord(v,3,2,.2);
    assert(sink->undos==1 && sink->redos==1 && NSEqualRects([v visiblePaperRect],frame));
    chord(v,2,0,.7); chord(v,4,0,.15); chord(v,2,25,.15);
    assert(sink->undos==1 && sink->redos==1 && !NSEqualRects([v visiblePaperRect],frame));
    [v resetViewport]; [v setFingerDrawing:YES];
    chord(v,3,0,.16);
    assert(sink->redos==2 && !sink->changes);
    [v setTool:@"check"]; chord(v,3,0,.16);
    assert(sink->redos==3 && !sink->changes && ![[v subviews] count]);
    [v setTool:@"pen"];
    [v lumenTouchDown:1 point:NSZeroPoint time:1];
    for (int x=1; x<=20; x++) [v lumenTouchMoved:1 point:NSMakePoint(x,0) time:1.02];
    [v lumenTouchDown:2 point:NSZeroPoint time:1.04];
    [v lumenTouchUp:2 point:NSZeroPoint time:1.06];
    [v lumenTouchUp:1 point:NSMakePoint(20,0) time:1.08];
    assert(sink->undos==1 && !sink->changes);
    [v setFingerDrawing:NO];
    [v lumenTouchDown:1 point:NSZeroPoint time:1];
    [v lumenTouchDown:2 point:NSZeroPoint time:1];
    pen(v,@"enter",50,80,0);
    [v lumenTouchUp:1 point:NSZeroPoint time:1.1]; [v lumenTouchUp:2 point:NSZeroPoint time:1.1];
    chord(v,2,0,.1);
    assert(sink->undos==1);
    NSPoint button=[v convertPoint:NSMakePoint(50,80) toView:nil];
    [v lumenPenButton:1 pressed:YES point:button]; pen(v,@"down",50,80,.8);
    [v lumenPenButton:1 pressed:NO point:button]; pen(v,@"up",50,110,0);
    assert(!sink->changes);
    [v lumenPenButton:1 pressed:YES point:button]; pen(v,@"leave",0,0,0);
    pen(v,@"enter",50,80,0); [v lumenPenButton:1 pressed:YES point:button];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:LMTimeInkHold/1000.+.1]];
    assert(sink->menus==1);
    [v lumenPenButton:1 pressed:NO point:button];

    [v setTool:@"fountain"]; [v setNibAngle:90]; [v setInkWidth:8];
    pen(v,@"down",20,20,1);
    assert(NSIsEmptyRect([v paintedCursor]));
    pen(v,@"up",20,20,1);
    assert(NSPointInRect(NSMakePoint(20,20),[v paintedCursor]));
    NSDictionary *dot=[sink->items lastObject];
    assert(LNValue(dot,@"nibAngle")==90 && [[[dot objectForKey:@"points"] firstObject] count]==5);
    NSRect vertical=[(NSBezierPath *)[LNInkLayers(dot,8) firstObject] bounds];
    assert(NSHeight(vertical)>NSWidth(vertical)*1.8);
    [v setNibAngle:0];
    pen(v,@"down",60,20,1); pen(v,@"up",60,20,1);
    NSRect horizontal=[(NSBezierPath *)[LNInkLayers([sink->items lastObject],8) firstObject] bounds];
    assert(NSWidth(horizontal)>NSHeight(horizontal)*1.8);
    [v setTool:@"brush"]; [v setRulerAngle:45];
    pen(v,@"down",50,100,.2); pen(v,@"move",100,150,.6); [window display];
    pen(v,@"up",160,180,.9);
    NSDictionary *brush=[sink->items lastObject];
    assert([[brush objectForKey:@"brush"] isEqual:@"brush"] && LNValue(brush,@"width")==16);
    assert(![[LNInkLayers(brush,16) firstObject] isEmpty]);
    for (NSArray *p in [brush objectForKey:@"points"])
        assert(fabs([[p objectAtIndex:1] doubleValue]-[[p objectAtIndex:0] doubleValue]-50)<.001);

    [v toggleWritingZoom:nil]; [v setTool:@"pen"]; [v setInkWidth:2];
    assert([v isWritingZoom] && [v rulerAngle]<0);
    NSRect a=[v writingArea], r=[v writingSource];
    [window display];
    pen(v,@"hover",NSMidX(a),NSMidY(a),0);
    assert(NSEqualRects([v paintedCursor],LMInkCursorBounds(LMInkCursorPen,
        NSMakePoint(NSMidX(a),NSMidY(a)),6,NSZeroPoint)));
    pen(v,@"down",NSMinX(a)+3,NSMinY(a)+6,.3);
    pen(v,@"move",NSMinX(a)+63,NSMinY(a)+36,.8); [window display];
    pen(v,@"up",NSMinX(a)+63,NSMinY(a)+36,.8);
    NSPoint first=LNStart([sink->items lastObject]);
    assert(fabs(first.x-NSMinX(r)-1)<.001 && fabs(first.y-NSMinY(r)-2)<.001);
    [v advanceWritingLine:nil];
    assert(NSMinY([v writingSource])==NSMinY(r)+LMSpace6);
    pen(v,@"down",NSMaxX(a)-6,NSMidY(a),.5);
    pen(v,@"up",NSMaxX(a)-3,NSMidY(a),.5);
    assert(NSMinX([v writingSource])>NSMinX(r));
    NSUInteger edits=sink->changes;
    pen(v,@"down",75,120,.5); pen(v,@"up",75,120,.5);
    assert(sink->changes==edits && NSMinX([v writingSource])==75 && NSMidY([v writingSource])==120);
    [window setContentSize:NSMakeSize(320,480)]; [window display];
    for (NSView *button in [v subviews]) assert(NSContainsRect([v bounds],[button frame]));
    [v toggleWritingZoom:nil];
    assert(![v isWritingZoom] && ![[v subviews] count]);

    [v setReadOnly:YES];
    [v toggleWritingZoom:nil]; assert(![v isWritingZoom]);
    pen(v,@"down",20,20,.5); pen(v,@"move",40,20,.8); pen(v,@"up",60,60,.8);
    assert(sink->changes==edits && [[v selectedIDs] count]==1);
    [v setReadOnly:NO]; [v setAnnotationsHidden:YES];
    [v toggleWritingZoom:nil]; assert(![v isWritingZoom]);
    NSRect before=[v visiblePaperRect];
    pen(v,@"down",20,20,.5); pen(v,@"move",40,20,.8); pen(v,@"up",60,60,.8);
    assert(sink->changes==edits && ![[v selectedIDs] count] && !NSEqualRects(before,[v visiblePaperRect]));
    [v setAnnotationsHidden:NO]; [v showObjects:nil paper:@"notebook:plain"];
    [window setContentSize:NSMakeSize(1280,540)]; [v setMinimumPages:3]; [v goToPage:2];
    [v toggleWritingZoom:nil];
    assert(NSContainsRect(LNPageContentRect(2),[v writingSource]));
    [window display]; [v toggleWritingZoom:nil];
    [v setDelegate:nil]; [sink release]; [v release]; [window close]; [pool drain];
    puts("Pen cursor, pressure brush, fixed nib, guides, writing zoom, history taps and barrel hold passed");
    return 0;
}
