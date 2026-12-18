// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenTransport.h"

static NSString *LMPlaybackClock(double seconds) {
    NSInteger n = MAX(0,seconds);
    if (n >= 3600) return [NSString stringWithFormat:@"%ld:%02ld:%02ld",n/3600,n/60%60,n%60];
    return [NSString stringWithFormat:@"%ld:%02ld",n/60,n%60];
}

@implementation LMTransportSlider
- (BOOL)acceptsFirstResponder { return [self isEnabled]; }
- (double)lumenAccessibilityStep { return 1; }
- (NSString *)accessibilityValue { return [NSString stringWithFormat:@"%g",[self doubleValue]]; }
- (BOOL)lumenAccessibilitySetValue:(double)value {
    if (![self isEnabled] || !isfinite(value)) return NO;
    [self setDoubleValue:MAX([self minValue],MIN([self maxValue],value))];
    return [self sendAction:[self action] to:[self target]];
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
    double value = [self doubleValue], step = [self lumenAccessibilityStep];
    if (key==NSLeftArrowFunctionKey) value -= step;
    else if (key==NSRightArrowFunctionKey) value += step;
    else if (key==NSHomeFunctionKey) value = [self minValue];
    else if (key==NSEndFunctionKey) value = [self maxValue];
    else { [super keyDown:event]; return; }
    [self lumenAccessibilitySetValue:value];
}
@end

@implementation LMPlaybackTime
- (double)lumenAccessibilityStep { return LMMediaSeekStepMs/1000.; }
- (BOOL)lumenAccessibilitySetValue:(double)value {
    return !trackingTime && [super lumenAccessibilitySetValue:value];
}
- (void)dealloc { [identity release]; [super dealloc]; }
- (BOOL)acceptsFirstResponder { return [self isEnabled]; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self cancelTrackingTime]; [self setNeedsDisplay:YES]; return YES; }
- (NSString *)accessibilityLabel { return @"Playback position"; }
- (NSString *)accessibilityValue {
    return [NSString stringWithFormat:@"%@ of %@",LMPlaybackClock([self doubleValue]),LMPlaybackClock([self maxValue])];
}
- (void)setToggleAction:(SEL)action { toggle = action; }
- (void)displaySeconds:(double)value duration:(double)duration identity:(id)key {
    if (![key isEqual:identity] || duration != [self maxValue]) {
        trackingTime = NO;
        [key retain]; [identity release]; identity = key;
        [self setMaxValue:MAX(0,duration)];
        [self setEnabled:key && duration > 0];
    }
    clockValue = value;
    if (!trackingTime) [self setDoubleValue:value];
}
- (void)cancelTrackingTime {
    trackingTime = NO;
    [self setDoubleValue:clockValue];
}
- (BOOL)isTrackingTime { return trackingTime; }
- (void)previewPoint:(NSEvent *)event {
    CGFloat x = [self convertPoint:[event locationInWindow] fromView:nil].x;
    double fraction = (x-LMSizeThumb/2)/MAX(1,NSWidth([self bounds])-LMSizeThumb);
    [self setDoubleValue:[self maxValue]*MAX(0,MIN(1,fraction))];
}
- (void)mouseDown:(NSEvent *)event {
    if (![self isEnabled] || ![[self window] makeFirstResponder:self]) return;
    trackingTime = YES;
    [self previewPoint:event];
}
- (void)mouseDragged:(NSEvent *)event { if (trackingTime) [self previewPoint:event]; }
- (void)mouseUp:(NSEvent *)event {
    if (!trackingTime) return;
    [self previewPoint:event];
    trackingTime = NO;
    [self sendAction:[self action] to:[self target]];
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
    if (key==27 && trackingTime) { [self cancelTrackingTime]; return; }
    if (![self isEnabled] || trackingTime) return;
    if (key==' ' && toggle) {
        if (![event isARepeat]) [self sendAction:toggle to:[self target]];
        return;
    }
    [super keyDown:event];
}
- (void)drawRect:(NSRect)region {
    NSRect b = [self bounds];
    CGFloat y = round(NSMidY(b)), w = MAX(0,NSWidth(b)-LMSizeThumb);
    CGFloat x = [self maxValue]>0 ? round(w*[self doubleValue]/[self maxValue]) : 0;
    NSRect line = NSMakeRect(LMSizeThumb/2,y-LMSizeSliderTrack/2,w,LMSizeSliderTrack);
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.track) set]; NSRectFill(line);
    if (![self isEnabled]) return;
    [LMRawColor(p.accentFill) set];
    line.size.width = x; NSRectFill(line);
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x,y-LMSizeThumb/2,LMSizeThumb,LMSizeThumb)] fill];
    if ([[self window] firstResponder]==self && [[self window] isKeyWindow]) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,1,1)
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [ring setLineWidth:LMStrokeFocus]; [ring stroke];
    }
}
@end

@implementation LMTransportButton
- (void)setSymbol:(LMTransportSymbol)value name:(NSString *)name {
    symbol = value;
    [self configure:name label:@"" selected:NO palette:LMPaletteCurrent()];
}
- (void)drawRect:(NSRect)region {
    [super drawRect:region];
    NSRect b = [self bounds];
    BOOL mainButton = symbol==LMTransportPlay || symbol==LMTransportPause;
    NSColor *ink = [self isEnabled] ? LMColorInk() : LMRawColor(palette.disabledText);
    if (mainButton && [self isEnabled]) {
        [LMRawColor(motion.press.value>0 ? palette.accentPressed : palette.accentFill) set];
        [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(b,LMSpace1,LMSpace1)] fill];
        ink = LMColorOnAccent();
    }
    [ink set];
    CGFloat cx = round(NSMidX(b)), cy = round(NSMidY(b)+motion.press.value);
    if (symbol==LMTransportPause) {
        for (int i=-1;i<=1;i+=2) NSRectFill(NSMakeRect(cx+i*4-2,cy-7,4,14));
        return;
    }
    CGFloat d = symbol==LMTransportPrevious ? -1 : 1;
    if (!mainButton) NSRectFill(NSMakeRect(cx+6*d-1,cy-7,2,14));
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint(cx-5*d,cy-7)];
    [path lineToPoint:NSMakePoint(cx+(mainButton?7:5)*d,cy)];
    [path lineToPoint:NSMakePoint(cx-5*d,cy+7)];
    [path closePath]; [path fill];
}
@end
