// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenValue.h"

@interface LMValueSlider (LMChosen)
- (void)lmSettleLater;
@end

@implementation LMValueSlider
- (void)showReading:(double)value {
    if (value != [self doubleValue]) [self setDoubleValue:value];
}
- (void)lmSettleValue {
    double reading;
    if (LMChosenDue(&chosen,&reading,LMMotionNow())) [self showReading:reading];
    else if (chosen.keeping && !chosen.pressed) [self lmSettleLater];
}
- (void)lmSettleLater {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(lmSettleValue) object:nil];
    [self performSelector:@selector(lmSettleValue) withObject:nil
        afterDelay:MAX(0,chosen.until-LMMotionNow())
        inModes:[NSArray arrayWithObjects:NSDefaultRunLoopMode,NSModalPanelRunLoopMode,nil]];
}
- (void)displayReading:(double)value {
    if (!LMChosenOutranks(&chosen,value,0,LMMotionNow())) [self showReading:value];
    else if (!chosen.pressed) [self lmSettleLater];
}
- (void)forgetChosenValue { LMChosenForget(&chosen); }
// Pointer, keys and assistive technology all end here.
- (BOOL)sendAction:(SEL)action to:(id)target {
    LMChosenSet(&chosen,[self doubleValue],LMMotionNow());
    return [super sendAction:action to:target];
}
- (void)mouseDown:(NSEvent *)event {
    [[self retain] autorelease];
    LMChosenPress(&chosen);
    [super mouseDown:event];
    LMChosenRelease(&chosen,LMMotionNow());
    [self lmSettleValue];
}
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
