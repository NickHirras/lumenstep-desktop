// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenBar.inc>
#import <LumenStep/LumenTransport.inc>
#include <assert.h>
@interface Target : NSObject { @public int commits; }
@end
@implementation Target
- (void)seek:(id)sender { commits++; }
@end
static void turn(double seconds) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}
// What the person set outranks what was read before it arrived.
static void chosenValues(Target *target) {
    LMChosenValue c = {0};
    double shown = 0;
    assert(!LMChosenOutranks(&c,40,0,1));              // Nothing set: every reading is shown.
    LMChosenPress(&c);
    assert(LMChosenOutranks(&c,41,0,2) && !LMChosenDue(&c,&shown,9));
    LMChosenSet(&c,70,10); LMChosenRelease(&c,10);
    assert(!LMChosenDue(&c,&shown,99));                // Read before the change, so it is dropped.
    LMChosenSet(&c,70,10);
    assert(LMChosenOutranks(&c,41,0,10.1));            // An older reading waits,
    assert(!LMChosenOutranks(&c,70,0,10.2));           // the change arrives,
    assert(LMChosenOutranks(&c,41,0,10.3));            // and a late poll still waits.
    assert(!LMChosenOutranks(&c,70,0,10.4) && !LMChosenDue(&c,&shown,99));
    assert(LMChosenOutranks(&c,68,0,10.9) && !LMChosenDue(&c,&shown,10.95));
    assert(LMChosenDue(&c,&shown,11) && shown==68);    // The device rounded it: that is the value.
    assert(!LMChosenDue(&c,&shown,12) && !LMChosenOutranks(&c,20,0,12));
    LMChosenSet(&c,1,20); LMChosenForget(&c);          // A switch whose change was refused.
    assert(!LMChosenOutranks(&c,0,0,20.1));

    LMValueSlider *light = [[LMValueSlider alloc] initWithFrame:NSMakeRect(0,0,200,32)];
    [light setMaxValue:100]; [light setTarget:target]; [light setAction:@selector(seek:)];
    [light displayReading:40];
    assert([light intValue]==40);
    [light lumenAccessibilitySetValue:70];
    [light displayReading:40];
    assert([light intValue]==70);
    [light displayReading:70]; [light displayReading:68];
    assert([light intValue]==70);
    turn(LMTimeValueSettle/1000.+.2);
    assert([light intValue]==68);
    [light adjustForKey:NSRightArrowFunctionKey]; [light forgetChosenValue];
    [light displayReading:50];
    assert([light intValue]==50);
    [light release];

    LMLevelSlider *level = [[LMLevelSlider alloc] initWithFrame:NSMakeRect(0,0,200,36)];
    [level setTarget:target]; [level setAction:@selector(seek:)];
    [level displayLevel:20 muted:NO identity:@"speaker"];
    [level lumenAccessibilitySetValue:60];
    [level displayLevel:20 muted:NO identity:@"speaker"];
    assert([level intValue]==60);
    [level displayLevel:35 muted:NO identity:@"headphones"];
    assert([level intValue]==35);                      // Another device has its own level.
    [level release];

    LMPlaybackTime *time = [[LMPlaybackTime alloc] initWithFrame:NSMakeRect(0,0,200,32)];
    [time setTarget:target]; [time setAction:@selector(seek:)];
    [time displaySeconds:3 duration:600 identity:@"film"];
    [time lumenAccessibilitySetValue:300];
    [time displaySeconds:3.2 duration:600 identity:@"film"];
    assert([time doubleValue]==300);
    [time displaySeconds:300.4 duration:600 identity:@"film"];
    assert([time doubleValue]==300.4);
    [time release];
}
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

    target->commits = 0;
    LMLevelSlider *level = [[LMLevelSlider alloc] initWithFrame:NSMakeRect(0,0,200,36)];
    [[window contentView] addSubview:level];
    [level setTarget:target]; [level setAction:@selector(seek:)];
    [level displayLevel:32 muted:NO identity:@"one"];
    [level mouseDown:e];
    [level displayLevel:12 muted:YES identity:@"two"];
    [level mouseUp:e];
    assert(![level isEditingLevel] && [level intValue]==12 && target->commits==0);
    assert([level lumenAccessibilitySetValue:120] && [level intValue]==100);
    assert([[level accessibilityValue] isEqual:@"100%, muted"]);
    [level setMaximumLevel:150];
    [level displayLevel:100 muted:NO identity:@"boost-mic"];
    assert([level maximumLevel]==150 && [level intValue]==100);
    assert([level lumenAccessibilitySetValue:135] && [level intValue]==135 && target->commits==2);
    assert([level lumenAccessibilitySetValue:180] && [level intValue]==150 && target->commits==3);
    // Pointer drag near 100% unity snaps gently within ±2 points, while arrows keep 1-point steps.
    NSRect rail = [level rail];
    CGFloat x101 = NSMinX(rail) + NSWidth(rail) * (101.0 / 150.0);
    NSEvent *dragUnity = [NSEvent mouseEventWithType:NSLeftMouseDown location:NSMakePoint(x101, 18)
        modifierFlags:0 timestamp:0 windowNumber:[window windowNumber] context:nil
        eventNumber:2 clickCount:1 pressure:1];
    [level mouseDown:dragUnity];
    assert([level intValue]==100);
    [level mouseUp:dragUnity];
    assert([level intValue]==100 && target->commits==4);
    assert([level adjustForKey:NSRightArrowFunctionKey] && [level intValue]==101 && target->commits==5);
    [level displayLevel:0 muted:NO identity:nil];
    assert(![level lumenAccessibilitySetValue:1] && target->commits==5);
    [level release];

    LMPeakMeter *signal = [[LMPeakMeter alloc] initWithFrame:NSMakeRect(0,0,200,32)];
    [signal observePeak:1 at:1];
    [signal observePeak:0 at:1.2];
    assert([signal peak]==1 && [signal level]<1);
    [signal observePeak:0 at:2.5];
    assert([signal peak]==0 && [signal level]==0);
    [signal observePeak:NAN at:3];
    assert([signal peak]==0);
    [signal reset];
    assert([[signal accessibilityValue] isEqual:@"Waiting for signal"]);
    [signal release];
    chosenValues(target);
    [time release]; [target release]; [window close]; [pool drain];
    puts("LumenKit sliders, playback time, levels and values that outrank older readings passed");
    return 0;
}
