// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenValue.h"

@implementation LMValueSlider
- (BOOL)acceptsFirstResponder { return [self isEnabled]; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    if ([[self window] firstResponder]!=self || ![[self window] isKeyWindow]) return;
    NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds],LMStrokeFocus,LMStrokeFocus)
        xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(LMPaletteCurrent().accentFocus) setStroke];
    [ring setLineWidth:LMStrokeFocus]; [ring stroke];
}
- (NSString *)accessibilityLabel { return [self toolTip]; }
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
    if (![self adjustForKey:key]) [super keyDown:event];
}
- (BOOL)adjustForKey:(unichar)key {
    if (![self isEnabled]) return NO;
    double value = [self doubleValue], step = [self lumenAccessibilityStep];
    if (key==NSLeftArrowFunctionKey || key==NSDownArrowFunctionKey) value -= step;
    else if (key==NSRightArrowFunctionKey || key==NSUpArrowFunctionKey) value += step;
    else if (key==NSHomeFunctionKey) value = [self minValue];
    else if (key==NSEndFunctionKey) value = [self maxValue];
    else return NO;
    value = MAX([self minValue],MIN([self maxValue],value));
    if (value != [self doubleValue]) [self lumenAccessibilitySetValue:value];
    return YES;
}
@end
