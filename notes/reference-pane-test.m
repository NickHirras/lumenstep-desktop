// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNReferencePane.h"
#import "LNCanvas.h"
#import "LNPages.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenPaneDivider.inc"
#include <assert.h>

@interface ReferenceHost : NSView {
@public
    BOOL rtl;
}
@end
@implementation ReferenceHost
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return rtl ? NSUserInterfaceLayoutDirectionRightToLeft : NSUserInterfaceLayoutDirectionLeftToRight;
}
@end

@interface LNCanvas (ReferenceTest)
- (NSRect)viewRect:(NSRect)rect;
- (void)lumenTouchDown:(int)tid point:(NSPoint)point time:(NSTimeInterval)time;
- (void)lumenTouchMoved:(int)tid point:(NSPoint)point time:(NSTimeInterval)time;
- (void)lumenTouchUp:(int)tid point:(NSPoint)point time:(NSTimeInterval)time;
- (void)lumenPen:(NSString *)phase point:(NSPoint)point pressure:(CGFloat)pressure
            tilt:(NSPoint)tilt eraser:(BOOL)eraser time:(NSTimeInterval)time;
@end

@interface ReferenceSink : NSObject {
@public
    NSUInteger requests;
    NSPoint point;
    NSRect region;
    NSArray *selection;
    BOOL closed;
}
@end
@implementation ReferenceSink
- (void)closeReference:(id)sender { closed = YES; [sender close]; }
- (void)placeReferenceIDs:(NSArray *)ids atWindowPoint:(NSPoint)p {
    requests++; point = p; selection = ids;
}
- (void)placeReferenceCrop:(NSRect)rect atWindowPoint:(NSPoint)p {
    requests++; point = p; region = rect;
}
@end

static LMBarButton *button(NSView *pane, NSString *command) {
    for (id view in [pane subviews])
        if ([view isKindOfClass:[LMBarButton class]] && [[view command] isEqual:command]) return view;
    abort();
}
static void pen(LNCanvas *canvas, NSString *phase, NSPoint windowPoint) {
    [canvas lumenPen:phase point:windowPoint pressure:1 tilt:NSZeroPoint eraser:NO time:1];
}
static void press(NSWindow *window, unichar c) {
    NSString *key = [NSString stringWithCharacters:&c length:1];
    [window sendEvent:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:0 windowNumber:[window windowNumber] context:nil characters:key charactersIgnoringModifiers:key
        isARepeat:NO keyCode:0]];
}
static NSPoint paper(LNCanvas *canvas, CGFloat x, CGFloat y) {
    return [canvas convertPoint:[canvas viewRect:NSMakeRect(x,y,1,1)].origin toView:nil];
}
static NSDictionary *shape(NSString *key, NSRect rect) {
    NSMutableDictionary *o = [NSMutableDictionary dictionaryWithObjectsAndKeys:key,@"id",@"rect",@"type",nil];
    LNSetFrame(o,rect);
    return o;
}
static void checkLayout(NSView *pane, NSView *workspace) {
    [[pane window] display];
    if (![workspace isHidden]) assert(!NSIntersectsRect([workspace frame],[pane frame]));
    for (NSView *view in [pane subviews]) {
        if ([view isHidden] || ![view isKindOfClass:[LMBarButton class]]) continue;
        assert(NSContainsRect([pane bounds],[view frame]));
        assert(NSHeight([view frame])>=LMSizeTouchTarget && NSWidth([view frame])>=LMSizeTouchTarget);
        for (NSView *other in [pane subviews])
            if (view!=other && ![other isHidden]) assert(!NSIntersectsRect([view frame],[other frame]));
    }
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,1200,720)
        styleMask:NSTitledWindowMask|NSResizableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window makeKeyAndOrderFront:nil];
    ReferenceHost *host = [[[ReferenceHost alloc] initWithFrame:[[window contentView] bounds]] autorelease];
    [window setContentView:host];
    NSView *work = [[[NSView alloc] initWithFrame:[host bounds]] autorelease];
    NSUInteger mask = NSViewWidthSizable|NSViewHeightSizable;
    [work setAutoresizingMask:mask];
    [host addSubview:work];
    LNCanvas *writer = [[[LNCanvas alloc] initWithFrame:[work bounds]] autorelease];
    [writer setAutoresizingMask:mask];
    [work addSubview:writer]; [writer setNextKeyView:writer];
    [window makeFirstResponder:writer];
    ReferenceSink *sink = [[[ReferenceSink alloc] init] autorelease];
    NSArray *objects = [NSArray arrayWithObjects:shape(@"A",NSMakeRect(60,80,50,50)),
        shape(@"B",NSMakeRect(160,80,50,50)),shape(@"C",NSMakeRect(400,200,100,140)),nil];
    NSMutableDictionary *note = [NSMutableDictionary dictionaryWithObjectsAndKeys:@"Plan",@"title",
        @"notebook:plain",@"paper",objects,@"objects",[NSNumber numberWithInt:2],@"pages",nil];
    LNReferencePane *pane = [LNReferencePane showIn:host workspace:work source:note owner:sink];
    LNCanvas *canvas = nil;
    for (id v in [pane subviews]) if ([v isKindOfClass:[LNCanvas class]]) canvas = v;
    assert(canvas && [canvas pageCount]==2 && [canvas currentPage]==1);
    checkLayout(pane,work);
    assert([window firstResponder]==writer && [writer nextKeyView]==button(pane,@"Hide Reference"));
    assert(![button(pane,@"Add Excerpt") isEnabled]);
    pen(canvas,@"down",paper(canvas,20,30));
    pen(canvas,@"move",paper(canvas,260,30));
    pen(canvas,@"move",paper(canvas,260,160));
    pen(canvas,@"move",paper(canvas,20,160));
    pen(canvas,@"up",paper(canvas,20,30));
    assert([[canvas selectedIDs] count]==2);
    [button(pane,@"Add Excerpt") performClick:nil];
    assert(sink->requests==1 && NSEqualPoints(sink->point,NSZeroPoint) && [sink->selection count]==2);
    NSPoint target = [writer convertPoint:LNCenter([writer bounds]) toView:nil];
    pen(canvas,@"down",paper(canvas,60,85)); pen(canvas,@"move",target); pen(canvas,@"cancel",target);
    assert(sink->requests==1);
    NSPoint outside = [pane convertPoint:NSMakePoint(15,10) toView:nil];
    pen(canvas,@"down",paper(canvas,60,85)); pen(canvas,@"move",outside); pen(canvas,@"up",outside);
    assert(sink->requests==1);
    pen(canvas,@"down",paper(canvas,135,85)); pen(canvas,@"move",target); pen(canvas,@"up",target);
    assert(sink->requests==2 && [sink->selection count]==2 && NSEqualPoints(sink->point,target));
    [canvas delete:nil];
    assert([[canvas lumenAccessibilityItemIDs] count]==3);
    [button(pane,@"Next Reference Page") performClick:nil];
    assert([canvas currentPage]==2 && ![button(pane,@"Next Reference Page") isEnabled]);
    [note setObject:@"Renamed" forKey:@"title"];
    [pane refreshSource:note];
    assert([canvas currentPage]==2);
    [button(pane,@"Previous Reference Page") performClick:nil];
    NSMutableDictionary *image = [NSMutableDictionary dictionaryWithObjectsAndKeys:@"page",@"id",@"image",@"type",
        [NSNumber numberWithBool:YES],@"locked",[NSNumber numberWithInt:1],@"page",nil];
    LNSetFrame(image,NSMakeRect(40,60,500,610));
    [note setObject:[NSArray arrayWithObject:image] forKey:@"objects"];
    [pane refreshSource:note];
    [button(pane,@"Crop a page image") performClick:nil];
    pen(canvas,@"leave",NSZeroPoint);
    NSPoint a = [canvas convertPoint:paper(canvas,200,190) fromView:nil];
    NSPoint b = [canvas convertPoint:paper(canvas,80,90) fromView:nil];
    [canvas lumenTouchDown:1 point:a time:1]; [canvas lumenTouchMoved:1 point:b time:1.1];
    [canvas lumenTouchUp:1 point:b time:1.2];
    assert([button(pane,@"Add Excerpt") isEnabled]);
    press(window,27);
    assert(![button(pane,@"Add Excerpt") isEnabled]);
    [button(pane,@"Crop a page image") performClick:nil];
    pen(canvas,@"down",paper(canvas,200,190)); pen(canvas,@"up",paper(canvas,5,10));
    [button(pane,@"Add Excerpt") performClick:nil];
    assert(sink->requests==3 && NSEqualPoints(sink->point,NSZeroPoint));
    assert(NSMinX(sink->region)==40 && NSMinY(sink->region)==60);
    assert(fabs(NSMaxX(sink->region)-200)<.01 && fabs(NSMaxY(sink->region)-190)<.01);
    pen(canvas,@"down",paper(canvas,70,80)); pen(canvas,@"move",target); pen(canvas,@"up",target);
    assert(sink->requests==4 && NSEqualPoints(sink->point,target));
    CGFloat width = NSWidth([pane frame]);
    [(id<LMPaneDividerOwner>)pane resizePane:LMList by:0 finished:NO];
    [(id<LMPaneDividerOwner>)pane resizePane:LMList by:80-width finished:NO];
    assert(NSMinX([pane frame])<0 && NSMaxX([pane frame])==NSMinX([work frame]));
    [(id<LMPaneDividerOwner>)pane resizePane:LMList by:-60 finished:YES];
    assert(NSWidth([pane frame])==width-60);
    [window setContentSize:NSMakeSize(900,1350)];
    checkLayout(pane,work);
    assert(NSWidth([work frame])==900 && ![work isHidden]);
    [pane toggleDrawer];
    checkLayout(pane,work);
    assert([canvas isHidden] && ![button(pane,@"Show Reference") isHidden]);
    [window setContentSize:NSMakeSize(1200,720)];
    assert(NSWidth([pane frame])==width-60 && ![canvas isHidden]);
    [window setContentSize:NSMakeSize(320,390)];
    [pane toggleDrawer];
    checkLayout(pane,work);
    assert([work isHidden]);
    host->rtl = YES;
    [[NSUserDefaults standardUserDefaults] setDouble:2 forKey:@"LumenTextScale"];
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAppearanceDidChangeNotification object:nil];
    checkLayout(pane,work);
    assert(NSMinX([button(pane,@"Close Reference") frame])<NSMinX([button(pane,@"Hide Reference") frame]));
    [button(pane,@"Add Excerpt") performClick:nil];
    assert(![work isHidden] && sink->requests==5);
    [button(pane,@"Close Reference") performClick:nil];
    assert(sink->closed && ![pane superview] && [writer nextKeyView]==writer);
    assert([work autoresizingMask]==mask && NSEqualRects([work frame],[host bounds]));
    [note setObject:@"plain" forKey:@"paper"];
    [note setObject:objects forKey:@"objects"];
    pane = [LNReferencePane showIn:host workspace:work source:note owner:sink];
    checkLayout(pane,work);
    assert([button(pane,@"Next Reference Page") isHidden] && [button(pane,@"Crop a page image") isHidden]);
    for (id v in [pane subviews]) if ([v isKindOfClass:[LNCanvas class]]) canvas = v;
    [window makeFirstResponder:canvas];
    press(window,NSRightArrowFunctionKey); press(window,NSCarriageReturnCharacter);
    assert(sink->requests==6 && [sink->selection count]==1 && ![work isHidden]);
    [pane close];
    [window close];
    [pool drain];
    return 0;
}
