// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>
#import "../kit/LumenScroll.h"
#include <math.h>
#include <stdio.h>

@interface ZoomOwner : NSObject { CGFloat value; NSPoint lastPoint; }
- (CGFloat)zoomScale;
- (void)setZoomScale:(CGFloat)scale at:(NSPoint)point;
- (NSPoint)lastPoint;
@end
@implementation ZoomOwner
- (id)init { if ((self = [super init])) value = 1; return self; }
- (CGFloat)zoomScale { return value; }
- (void)setZoomScale:(CGFloat)scale at:(NSPoint)point { value = scale; lastPoint = point; }
- (NSPoint)lastPoint { return lastPoint; }
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,300,200)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    ZoomOwner *owner = [ZoomOwner new];
    [window setDelegate:(id)owner];
    NSView *view = [[[NSClassFromString(@"LMDictText") alloc] initWithFrame:NSMakeRect(0,0,200,100)] autorelease];
    [[window contentView] addSubview:view];
    NSPoint point = NSMakePoint(20,30);
    [view lumenSetZoom:1 at:point phase:LMZoomBegin];
    [view lumenSetZoom:1.5 at:point phase:LMZoomChange];
    BOOL ok = fabs([view lumenZoomScale]-1.5)<.001 && NSEqualPoints([owner lastPoint],point);
    [view lumenSetZoom:2 at:point phase:LMZoomEnd];
    ok = ok && fabs([view lumenZoomScale]-1.5)<.001;
    [view lumenSetZoom:0 at:point phase:LMZoomCancel];
    ok = ok && fabs([view lumenZoomScale]-1)<.001;
    [view lumenSetZoom:1.1 at:point phase:LMZoomStep];
    ok = ok && fabs([view lumenZoomScale]-1.1)<.001;
    [window setDelegate:nil];
    [window release]; [owner release]; [pool drain];
    puts(ok ? "Dictionary zoom phases passed" : "Dictionary zoom phases failed");
    return ok ? 0 : 1;
}
