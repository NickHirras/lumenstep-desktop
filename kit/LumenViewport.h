// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>

// A compositor can force a tiled window below its requested minimum. Let
// normal layouts expand, and scroll only the dimensions that no longer fit.
@interface LMPage : NSView
@end
@implementation LMPage
- (BOOL)isFlipped { return YES; }
@end

@interface LMViewport : NSScrollView {
    NSSize minimum;
    CGFloat limit;
    NSView *surface;
    BOOL layingOut;
}
- (id)initWithSurface:(NSView *)view minimum:(NSSize)size limit:(CGFloat)maxWidth;
- (NSView *)surface;
@end

@implementation LMViewport
- (NSView *)surface { return surface; }
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    if (layingOut) return;
    layingOut=YES;
    [super resizeSubviewsWithOldSize:old];
    if (!surface) { layingOut=NO; return; }
    NSSize outer=[self bounds].size;
    CGFloat bar=[NSScroller scrollerWidth];
    BOOL horizontal=outer.width<minimum.width, vertical=outer.height<minimum.height;
    if (horizontal && outer.height-bar<minimum.height) vertical=YES;
    if (vertical && outer.width-bar<minimum.width) horizontal=YES;
    [self setHasHorizontalScroller:horizontal];
    [self setHasVerticalScroller:vertical];
    [self tile];
    NSSize space=[self contentSize];
    NSSize page=NSMakeSize(MAX(minimum.width,space.width),MAX(minimum.height,space.height));
    [[self documentView] setFrameSize:page];
    CGFloat width=limit ? MIN(limit,page.width) : page.width;
    CGFloat height=limit ? minimum.height : page.height;
    [surface setFrame:NSMakeRect(floor((page.width-width)/2),0,width,height)];
    layingOut=NO;
}
- (id)initWithSurface:(NSView *)view minimum:(NSSize)size limit:(CGFloat)maxWidth {
    if (!(self=[super initWithFrame:[view bounds]])) return nil;
    minimum=size; limit=maxWidth;
    [self setBorderType:NSNoBorder];
    [self setVerticalLineScroll:32]; [self setHorizontalLineScroll:32];
    [self setDrawsBackground:NO];
    LMPage *page=[[[LMPage alloc] initWithFrame:[self bounds]] autorelease];
    [page setAutoresizesSubviews:NO];
    [page addSubview:view];
    [self setDocumentView:page];
    surface=view;
    [self resizeSubviewsWithOldSize:NSZeroSize];
    return self;
}
@end
