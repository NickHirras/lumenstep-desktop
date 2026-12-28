// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenProgress.inc>
#include <assert.h>

@interface LMProgress (Moving)
- (BOOL)canMove;
@end

@interface Listener : NSObject { @public int count; }
@end
@implementation Listener
- (void)told:(NSNotification *)note { (void)note; count++; }
@end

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
    // A screen reader is told of each new message once.
    Listener *listener = [[Listener new] autorelease];
    [[NSNotificationCenter defaultCenter] addObserver:listener selector:@selector(told:)
        name:LMAccessibilityCollectionChangedNotification object:status];
    [status setMessage:@"Disconnected" error:YES];
    assert([[status accessibilityLabel] isEqual:@"Disconnected"] && listener->count == 1);
    [status setMessage:@"Disconnected" error:YES];
    assert(listener->count == 1);
    [status setMessage:nil error:NO];
    assert(![[status stringValue] length] && listener->count == 2);
    [[NSNotificationCenter defaultCenter] removeObserver:listener];
    [status release];

    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(40,40,480,120)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];

    // 1. LMLoadingIndicator: uncontained inline & contained tonal circle, 300ms delay, AT-SPI
    LMLoadingIndicator *loader = [[LMLoadingIndicator alloc] initWithFrame:NSZeroRect];
    assert(NSWidth([loader frame]) == LMSizeLoading && NSHeight([loader frame]) == LMSizeLoading);
    assert(![loader isContained] && [loader isWorking]);
    assert([[loader accessibilityRole] isEqual:NSAccessibilityProgressIndicatorRole]);
    assert([[loader accessibilityLabel] isEqual:@"Loading"]);
    assert([[loader accessibilityHelp] isEqual:@"In progress"]);
    assert([loader accessibilityValue] == nil);
    [loader setLabel:@"Fetching Debian screenshots"];
    assert([[loader accessibilityLabel] isEqual:@"Fetching Debian screenshots"]);
    [[window contentView] addSubview:loader];

    LMLoadingIndicator *contained = [[LMLoadingIndicator alloc]
        initWithFrame:NSMakeRect(48, 4, LMSizeLoadingContainer, LMSizeLoadingContainer)];
    [contained setContained:YES];
    [contained setLabel:@"Checking your details"];
    assert([contained isContained]);
    [[window contentView] addSubview:contained];

    // 2. LMProgress: Linear & Circular, wavy & flat, determinate & indeterminate
    LMProgress *p = [[LMProgress alloc] initWithFrame:NSMakeRect(16,44,448,LMSizeProgressHeight)];
    assert([p style] == LMProgressStyleLinear && [p isWavy]);
    [[window contentView] addSubview:p];

    LMProgress *ring = [[LMProgress alloc]
        initWithFrame:NSMakeRect(96, 4, LMSizeProgressCircular, LMSizeProgressCircular)];
    [ring setStyle:LMProgressStyleCircular];
    assert([ring style] == LMProgressStyleCircular);
    [ring setCompleted:0 total:4 label:@"Compile files"];
    [[window contentView] addSubview:ring];

    [p setCompleted:0 total:0 label:@"Copy"];
    assert([p accessibilityValue] == nil && [[p accessibilityHelp] isEqual:@"Total unknown"]);
    assert([[p accessibilityRole] isEqual:NSAccessibilityProgressIndicatorRole]);
    [p setCompleted:1 total:4 label:@"Copy"];
    assert([p displayedFraction] == .25 && [[p accessibilityLabel] isEqual:@"Copy"]);

    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [window makeKeyWindow];
    present(window,.06);

    // Another app has the keyboard, or this window is minimized: AppKit still calls it key, and nothing moves.
    if (!LMReducedMotion()) {
        assert([window isKeyWindow] && [p canMove] && [ring canMove]);
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center postNotificationName:@"LumenKeyboardFocus" object:[NSNumber numberWithInteger:0]];
        assert(![p canMove] && ![ring canMove]);
        assert(![[[[LMProgress alloc] initWithFrame:[p frame]] autorelease] canMove]);
        [center postNotificationName:@"LumenKeyboardFocus" object:[NSNumber numberWithInteger:[window windowNumber]]];
        assert([p canMove] && [ring canMove]);
    }

    // Advance circular progress through determinate & indeterminate states
    [ring setCompleted:2 total:4 label:@"Compile files"];
    present(window,.06);
    assert([ring displayedFraction] >= 0.0 && [ring displayedFraction] <= 0.5);
    [ring setWavy:NO];
    [ring setCompleted:0 total:0 label:@"Cleaning"];
    present(window,.04);
    assert([ring accessibilityValue] == nil);

    // Verify LMLoadingIndicator 300ms delay threshold & early cancellation
    [loader setWorkingDelayed:NO];
    assert([loader isHidden] && ![loader isWorking]);
    assert([[loader accessibilityHelp] isEqual:@"Paused"]);
    [loader setWorkingDelayed:YES];
    present(window,.08);
    assert([loader isHidden]);
    [loader setWorkingDelayed:NO];
    present(window,.28);
    assert([loader isHidden]);
    [loader setWorkingDelayed:YES];
    present(window,.36);
    assert(![loader isHidden] && [loader isWorking]);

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
    [loader display];
    [contained display];
    [ring setCompleted:3 total:4 label:@"Compile files"];
    [ring display];
    assert([ring displayedFraction] == .75);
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

    [loader setActive:NO];
    [contained setActive:NO];
    [ring setActive:NO];
    [window close];
    [window release];
    [loader release];
    [contained release];
    [ring release];
    [p release];
    [pool drain];
    puts("LumenKit loading indicator, linear/circular progress, retarget, correction, hidden, unknown and reduced motion passed");
    return 0;
}
