// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenBar.inc>
#import <LumenStep/LumenTransport.inc>
#include <assert.h>
@interface Target : NSObject { @public int commits; }
@end
@implementation Target
- (void)seek:(id)sender { commits++; }
@end
int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    Target *target = [Target new];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,200,100)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    LMPlaybackTime *time = [[LMPlaybackTime alloc] initWithFrame:NSMakeRect(0,0,200,32)];
    [[window contentView] addSubview:time];
    [time setTarget:target]; [time setAction:@selector(seek:)];
    NSEvent *e = [NSEvent mouseEventWithType:NSLeftMouseDown location:NSMakePoint(100,12)
        modifierFlags:0 timestamp:0 windowNumber:[window windowNumber] context:nil
        eventNumber:1 clickCount:1 pressure:1];
    [time displaySeconds:2 duration:60 identity:@"first A"];
    [time mouseDown:e];
    [time displaySeconds:3 duration:60 identity:@"first A"];
    assert([time isTrackingTime] && [time doubleValue]==30 && !target->commits);
    [time displaySeconds:1 duration:60 identity:@"second A"];
    [time mouseUp:e];
    assert(!target->commits && [time doubleValue]==1);
    [time mouseDown:e]; [time cancelTrackingTime]; [time mouseUp:e];
    assert(!target->commits && [time doubleValue]==1);
    [time mouseDown:e]; [time mouseUp:e];
    assert(target->commits==1 && [[time accessibilityValue] isEqual:@"0:30 of 1:00"]);
    LMValueSlider *size = [[LMValueSlider alloc] initWithFrame:NSMakeRect(0,0,200,32)];
    [size setMinValue:12]; [size setMaxValue:68]; [size setIntValue:32];
    [size setTarget:target]; [size setAction:@selector(seek:)];
    assert([size adjustForKey:NSUpArrowFunctionKey] && [size intValue]==33);
    assert([size adjustForKey:NSHomeFunctionKey] && [size intValue]==12);
    assert([size adjustForKey:NSDownArrowFunctionKey] && target->commits==3);
    assert([size adjustForKey:NSEndFunctionKey] && [size intValue]==68);
    assert(![size adjustForKey:'x'] && ![size lumenAccessibilitySetValue:NAN]);
    [size setEnabled:NO];
    assert(![size adjustForKey:NSLeftArrowFunctionKey] && target->commits==4);
    [size release];
    [time release]; [target release]; [window close]; [pool drain];
    return 0;
}
