// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once

// An in-window sheet keeps the tip in the canvas's coordinate system.
// Each stop is an ordinary button, including the cancel target at the hub.
@interface LNRadialMenu : LNInkOverlay {
    NSPoint anchor;
    NSMutableArray *stops;
}
- (id)initIn:(LNWorkspace *)owner at:(NSPoint)point;
- (LNInkButton *)add:(NSString *)command name:(NSString *)name selected:(BOOL)selected;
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
- (void)placeIn:(NSRect)stage above:(NSRect)bar {
    [self setFrame:[[self superview] bounds]];
    CGFloat side = LMSizeTouchTarget, radius = side+LMSpace7;
    CGFloat diameter = 2*(radius+side/2+LMSpace3);
    NSRect area = NSInsetRect(stage,LMSpace2,LMSpace2);
    // Borrow header space on the shortest windows without covering the
    // floating palette. Never change the canvas origin used for the anchor.
    CGFloat bottom = NSMinY(bar)-LMSpace2;
    area.origin.y = MAX(LMSpace2,MIN(NSMinY(area),bottom-diameter));
    area.size.height = bottom-NSMinY(area);
    CGFloat x = MIN(NSMaxX(area)-diameter,MAX(NSMinX(area),NSMinX(stage)+anchor.x-diameter/2));
    CGFloat y = MIN(NSMaxY(area)-diameter,MAX(NSMinY(area),NSMinY(stage)+anchor.y-diameter/2));
    plate = NSMakeRect(round(x),round(y),diameter,diameter);
    NSUInteger count = [stops count]-1;
    BOOL mirror = [(LNWorkspace *)[self superview] isLeftHanded];
    for (NSUInteger i=0; i<=count; i++) {
        CGFloat angle = i*2*M_PI/count;
        CGFloat r = i==count ? 0 : radius;
        LMBarButton *button = [stops objectAtIndex:i];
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
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (hypot(p.x-NSMidX(plate),p.y-NSMidY(plate))>NSWidth(plate)/2) [self cancelOperation:nil];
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
