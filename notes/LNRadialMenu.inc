// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once

// An in-window sheet keeps the tip in the canvas's coordinate system.
// Each stop is an ordinary button, including the cancel target at the hub.
@interface LNRadialMenu : LNInkOverlay {
    NSPoint anchor;
    NSMutableArray *stops;
    LMBarButton *ask, *convert;
    NSRect actions;
}
- (id)initIn:(LNWorkspace *)owner at:(NSPoint)point;
- (LNInkButton *)add:(NSString *)command name:(NSString *)name selected:(BOOL)selected;
- (void)addSelectionActionsAtScale:(CGFloat)scale;
- (void)placeIn:(NSRect)stage above:(NSRect)bar;
- (void)focusFirst;
@end

@implementation LNRadialMenu
- (id)initIn:(LNWorkspace *)owner at:(NSPoint)point {
    if ((self = [super initWithFrame:[owner bounds]])) {
        stops = [NSMutableArray new];
        anchor = point;
        [owner addSubview:self];
    }
    return self;
}
- (void)dealloc { [stops release]; [super dealloc]; }
- (NSString *)accessibilityLabel { return @"Pen Menu"; }
- (LNInkButton *)add:(NSString *)command name:(NSString *)name selected:(BOOL)selected {
    LNInkButton *button = [[[LNInkButton alloc] initWithFrame:NSZeroRect] autorelease];
    [button configure:command label:@"" selected:selected palette:LMPaletteCurrent()];
    [button setToolTip:name];
    [button setTarget:[self superview]]; [button setAction:@selector(pickRadial:)];
    [button setTonal:YES];
    [self addSubview:button];
    [[stops lastObject] setNextKeyView:button];
    [stops addObject:button];
    [button setNextKeyView:[stops firstObject]];
    return button;
}
- (void)addSelectionActionsAtScale:(CGFloat)scale {
    // Keep all eight directions stable. Named actions follow the tools
    // in the same key loop, before the close button at the hub.
    ask = [self add:@"askInk" name:@"Ask Assistant" selected:NO];
    convert = [self add:@"convert.text" name:@"Convert Ink" selected:NO];
    for (LMBarButton *button in [NSArray arrayWithObjects:ask,convert,nil]) {
        [button setTitle:[button toolTip]];
        [button setFont:LMFont(LMTypeActionSize*scale,NO)];
    }
}
- (void)placeIn:(NSRect)stage above:(NSRect)bar {
    [self setFrame:[[self superview] bounds]];
    CGFloat side = LMSizeTouchTarget, radius = side+LMSpace7;
    CGFloat diameter = 2*(radius+side/2+LMSpace3);
    NSRect area = NSInsetRect(stage,LMSpace2,LMSpace2);
    CGFloat gap = LMSpace2, row = side;
    CGFloat a = ask ? [ask fittingSize].width : 0, c = convert ? [convert fittingSize].width : 0;
    BOOL stacked = a+c+3*gap>NSWidth(area);
    CGFloat width = MAX(diameter,stacked ? MAX(a,c)+2*gap : a+c+3*gap);
    if (ask) row = MAX(side,ceil([[ask font] defaultLineHeightForFont])+gap);
    CGFloat height = diameter + (ask ? 3*gap+row+(stacked ? row+gap : 0) : 0);
    // Borrow header space on the shortest windows without covering the
    // floating palette. Never change the canvas origin used for the anchor.
    CGFloat bottom = NSMinY(bar)-LMSpace2;
    area.origin.y = MAX(LMSpace2,MIN(NSMinY(area),bottom-height));
    area.size.height = bottom-NSMinY(area);
    CGFloat x = MIN(NSMaxX(area)-width/2,MAX(NSMinX(area)+width/2,NSMinX(stage)+anchor.x));
    CGFloat y = MIN(NSMaxY(area)-height,MAX(NSMinY(area),NSMinY(stage)+anchor.y-diameter/2));
    plate = NSMakeRect(round(x-diameter/2),round(y),diameter,diameter);
    NSUInteger count = ask ? [stops indexOfObjectIdenticalTo:ask] : [stops count]-1;
    BOOL mirror = [(LNWorkspace *)[self superview] isLeftHanded];
    if (ask) {
        actions = NSMakeRect(round(x-width/2),NSMaxY(plate)+gap,width,height-diameter-gap);
        BOOL rtl = LMViewIsRTL(self);
        LNPlace(ask,LNBox(actions,gap,gap,stacked ? width-2*gap : a,row,rtl));
        LNPlace(convert,LNBox(actions,stacked ? gap : a+2*gap,stacked ? row+2*gap : gap,
                              stacked ? width-2*gap : width-a-3*gap,row,rtl));
    }
    for (NSUInteger i=0; i<=count; i++) {
        CGFloat angle = i*2*M_PI/count;
        CGFloat r = i==count ? 0 : radius;
        LMBarButton *button = i==count ? [stops lastObject] : [stops objectAtIndex:i];
        LNPlace(button,NSMakeRect(round(NSMidX(plate)+(mirror ? -r : r)*sin(angle)-side/2),
                                  round(NSMidY(plate)-r*cos(angle)-side/2),side,side));
    }
    [self setNeedsDisplay:YES];
}
- (void)focusFirst { [[self window] makeFirstResponder:[stops firstObject]]; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSBezierPath *disk = [NSBezierPath bezierPathWithOvalInRect:plate];
    [LMRawColor(p.controlBg) setFill]; [disk fill];
    [LMRawColor(p.border) setStroke]; [disk setLineWidth:LMStrokeRule]; [disk stroke];
    CGFloat inset = LMSizeTouchTarget+2*LMSpace3;
    [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(plate,inset,inset)] stroke];
    if (ask) {
        NSBezierPath *tray = [NSBezierPath bezierPathWithRoundedRect:actions xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
        [tray fill]; [tray setLineWidth:LMStrokeRule]; [tray stroke];
    }
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(p,actions) && hypot(p.x-NSMidX(plate),p.y-NSMidY(plate))>NSWidth(plate)/2)
        [self cancelOperation:nil];
}
- (void)keyDown:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    unichar c = [key length] ? [key characterAtIndex:0] : 0;
    BOOL forward = c==NSDownArrowFunctionKey || c==NSRightArrowFunctionKey;
    BOOL back = c==NSUpArrowFunctionKey || c==NSLeftArrowFunctionKey;
    if (c==NSHomeFunctionKey) [self focusFirst];
    else if (c==NSEndFunctionKey) [[self window] makeFirstResponder:[stops lastObject]];
    else if (forward || back) {
        if ((c==NSLeftArrowFunctionKey || c==NSRightArrowFunctionKey) &&
            [(LNWorkspace *)[self superview] isLeftHanded]) forward = !forward;
        NSWindow *window = [self window];
        if (forward) [window selectKeyViewFollowingView:(NSView *)[window firstResponder]];
        else [window selectKeyViewPrecedingView:(NSView *)[window firstResponder]];
    } else [super keyDown:event];
}
@end
