// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenProgress.inc>
#include <assert.h>

static void present(NSWindow *window, NSTimeInterval seconds)
{
    double until = LMMotionNow()+seconds;
    do {
        [window displayIfNeeded];
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
            beforeDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    } while (LMMotionNow() < until);
}

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    LMTransferStatus *status = [[LMTransferStatus alloc] initWithFrame:NSMakeRect(0,0,200,24)];
    [status setOperation:@"Import" completed:36 total:100];
    assert([[status accessibilityLabel] isEqual:@"Import · 25%"]);
    assert([[status stringValue] isEqual:@"Import · 36 of 100"]);
    [status setMessage:@"Disconnected" error:YES];
    assert([[status accessibilityLabel] isEqual:@"Disconnected"]);
    [status release];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(40,40,480,84)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    LMProgress *p = [[LMProgress alloc] initWithFrame:NSMakeRect(16,36,448,LMSizeProgressHeight)];
    [[window contentView] addSubview:p];
    [p setCompleted:0 total:0 label:@"Copy"];
    assert([p accessibilityValue] == nil && [[p accessibilityHelp] isEqual:@"Total unknown"]);
    assert([[p accessibilityRole] isEqual:NSAccessibilityProgressIndicatorRole]);
    [p setCompleted:1 total:4 label:@"Copy"];
    assert([p displayedFraction] == .25 && [[p accessibilityLabel] isEqual:@"Copy"]);
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [window makeKeyWindow];
    present(window,.05);
    [p setCompleted:2 total:4 label:@"Copy"];
    // A new target updates assistive clients immediately. The visible edge
    // starts at the last confirmed value and catches up on subsequent draws.
    if (!LMReducedMotion()) assert([p displayedFraction] == .25);
    assert([[p accessibilityValue] doubleValue] == .5 && [[p accessibilityHelp] isEqual:@"2 of 4 complete"]);
    present(window,.05);
    double from = [p displayedFraction];
    assert(from >= .25 && from <= .5);
    [p setCompleted:3 total:4 label:@"Copy"];
    assert([p displayedFraction] >= from && [p displayedFraction] <= .75);
    present(window,.22);
    assert([p displayedFraction] == .75);
    [p setCompleted:1 total:4 label:@"Copy"];
    assert([p displayedFraction] == .25);
    [p setCompleted:1 total:8 label:@"Copy"];
    assert([p displayedFraction] == .125);
    [p setWavy:NO];
    [p setThickness:8];
    [p setFrameSize:NSMakeSize(120,16)];
    present(window,.03);
    assert([p displayedFraction] == .125);
    [p setWavy:YES];
    [p setCompleted:7 total:8 label:@"Copy"];
    [p setWorking:NO];
    assert([p displayedFraction] == .875);
    [p setActive:NO];
    assert([p isHidden]);
    assert([p displayedFraction] == .875);
    [p setCompleted:6 total:8 label:@"Copy"];
    assert([p displayedFraction] == .75);
    [p setActive:YES];
    [p setWorking:YES];
    assert(![p isHidden]);
    // Simulate a live system setting change without writing a user preference.
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults registerDefaults:[NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES]
        forKey:@"LumenReducedMotion"]];
    [p setCompleted:90 total:8 label:@"Copy"];
    assert([p displayedFraction] == 1 && [[p accessibilityValue] doubleValue] == 1);
    [p setWorking:YES];
    [p setCompleted:7 total:8 label:@"Copy"];
    [p display];
    assert([p displayedFraction] == .875);
    [p setFrameSize:NSMakeSize(2,2)];
    [p setCompleted:0 total:0 label:@"Copy"];
    [p setWorking:YES];
    present(window,.02);
    [p setWorkingDelayed:NO];
    assert([p isHidden]);
    [p setWorkingDelayed:YES];
    present(window,.08);
    assert([p isHidden]);
    [p setWorkingDelayed:NO];
    present(window,.32);
    assert([p isHidden]);
    [p setWorkingDelayed:YES];
    present(window,.38);
    assert(![p isHidden]);
    [p setWorkingDelayed:NO];
    assert([p isHidden]);
    [window close];
    [window release];
    [p release];
    [pool drain];
    puts("LumenKit progress, retarget, correction, hidden, unknown and reduced motion passed");
    return 0;
}
