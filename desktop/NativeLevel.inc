// SPDX-License-Identifier: GPL-2.0-or-later
// The native half of desktop/live_values.py. A level belongs to the hand that
// holds it: nothing reported meanwhile moves it. Each move is written at once,
// then at most every 40 ms, and where the hand lets go is always written.
// Which reading may move the level afterwards is the kit's rule, LMChosenValue.
#import "../kit/LumenMotion.h"
#import "../kit/LumenTransport.h"

static const NSTimeInterval kLevelWriteEvery = 0.040;

@protocol LiveLevelOwner <NSObject>
- (void)writeLevel:(int)value;
// The change came to something else. Show what the service did report.
- (void)levelSettled:(int)value;
@end

@interface LiveLevel : NSObject {
    id<LiveLevelOwner> owner;       // not retained; it calls -stop in its dealloc
    LMChosenValue chosen;
    int value, sent;                // on show, and what the service was last told or said
    BOOL onRelease;
    NSTimeInterval lastWrite;
    NSTimer *writeTimer, *settleTimer;
}
- (id)initWithLevelOwner:(id<LiveLevelOwner>)object;
- (void)setWritesOnRelease:(BOOL)flag;  // for a setting too costly to apply while dragging
- (void)hold:(int)next;     // the pointer went down or moved
- (void)letGo;
- (void)set:(int)next;      // a key, the wheel or an assistive tool
- (int)shown:(int)report;   // what to draw now that the service says this
- (int)value;
- (BOOL)isHeld;
- (void)forget;             // another device, or the change was abandoned
- (void)stop;
@end

@implementation LiveLevel
- (id)initWithLevelOwner:(id<LiveLevelOwner>)object {
    if ((self = [super init])) owner = object;
    return self;
}
- (void)setWritesOnRelease:(BOOL)flag { onRelease = flag; }
- (BOOL)isHeld { return chosen.pressed; }
- (int)value { return value; }
- (NSTimer *)after:(NSTimeInterval)delay call:(SEL)action {
    NSTimer *timer = [NSTimer timerWithTimeInterval:delay target:self selector:action userInfo:nil repeats:NO];
    // A slider tracks the pointer in a mode of its own.
    for (NSString *mode in [NSArray arrayWithObjects:NSDefaultRunLoopMode, NSEventTrackingRunLoopMode, nil])
        [[NSRunLoop currentRunLoop] addTimer:timer forMode:mode];
    return timer;
}
- (void)stopWriteTimer { [writeTimer invalidate]; writeTimer = nil; }
- (void)write {
    [self stopWriteTimer];
    if (sent == value) return;
    sent = value; lastWrite = LMMotionNow();
    LMChosenSet(&chosen, value, lastWrite);
    [owner writeLevel:value];
}
- (void)writeDue:(NSTimer *)timer { writeTimer = nil; [self write]; }
// Show the reading that had to wait, once it is no older than the change.
- (void)settle {
    double reading;
    [settleTimer invalidate]; settleTimer = nil;
    if (LMChosenDue(&chosen, &reading, LMMotionNow())) {
        value = sent = (int)reading;
        [owner levelSettled:value];
    } else if (chosen.keeping && !chosen.pressed)
        settleTimer = [self after:MAX(.001, chosen.until - LMMotionNow()) call:@selector(settleDue:)];
}
- (void)settleDue:(NSTimer *)timer { settleTimer = nil; [self settle]; }
- (void)hold:(int)next {
    LMChosenPress(&chosen);
    value = next;
    if (onRelease || writeTimer) return;
    NSTimeInterval left = kLevelWriteEvery - (LMMotionNow() - lastWrite);
    if (left <= 0) [self write];
    else writeTimer = [self after:left call:@selector(writeDue:)];
}
- (void)letGo {
    if (!chosen.pressed) return;
    [self write];
    LMChosenRelease(&chosen, LMMotionNow());
    [self settle];
}
- (void)set:(int)next {
    [self hold:next];
    [self letGo];
}
- (int)shown:(int)report {
    if (!LMChosenOutranks(&chosen, report, 0, LMMotionNow())) value = sent = report;
    else if (!settleTimer) [self settle];
    return value;
}
- (void)forget {
    LMChosenForget(&chosen);
    [self stopWriteTimer];
    [settleTimer invalidate]; settleTimer = nil;
}
- (void)stop { owner = nil; [self forget]; }
- (void)dealloc { [self stop]; [super dealloc]; }
@end

// The kit's slider for a level the computer follows while it is dragged.
@interface LiveSlider : LMTransportSlider <LiveLevelOwner> {
    LiveLevel *live;
    BOOL tracking;
}
- (void)setWritesOnRelease:(BOOL)flag;
- (void)showLevel:(int)value;
- (BOOL)isHeld;
@end

// A target that repeats the level somewhere else hears that it went back.
@interface NSObject (LiveSliderTarget)
- (void)sliderSettled:(LiveSlider *)slider;
@end

@implementation LiveSlider
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        live = [[LiveLevel alloc] initWithLevelOwner:self];
        [self setContinuous:YES];
    }
    return self;
}
- (void)dealloc { [live stop]; [live release]; [super dealloc]; }
- (void)setWritesOnRelease:(BOOL)flag { [live setWritesOnRelease:flag]; }
- (BOOL)isHeld { return tracking; }
- (void)showLevel:(int)value {
    int shown = [live shown:value];
    if (!tracking && [self intValue] != shown) [self setIntValue:shown];
}
- (void)mouseDown:(NSEvent *)event {
    if (![self isEnabled]) return;
    [self retain];              // its card can close while the pointer is down
    tracking = YES;
    [super mouseDown:event];
    [live hold:[self intValue]];
    tracking = NO;
    [live letGo];
    [self setIntValue:[live value]];
    [self release];
}
// Every way of moving the slider ends here.
- (BOOL)sendAction:(SEL)action to:(id)target {
    if (tracking) [live hold:[self intValue]]; else [live set:[self intValue]];
    return YES;
}
- (void)writeLevel:(int)value { [super sendAction:[self action] to:[self target]]; }
- (void)levelSettled:(int)value {
    [self setIntValue:value];
    id card = [self target];
    if ([card respondsToSelector:@selector(sliderSettled:)]) [card sliderSettled:self];
}
@end

// The same for the graduated volume rows.
@interface LiveLevelSlider : LMLevelSlider <LiveLevelOwner> {
    LiveLevel *live;
    int before;
}
@end

@implementation LiveLevelSlider
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) live = [[LiveLevel alloc] initWithLevelOwner:self];
    return self;
}
- (void)dealloc { [live stop]; [live release]; [super dealloc]; }
- (void)displayLevel:(NSInteger)value muted:(BOOL)state identity:(id)key {
    if (![key isEqual:route]) [live forget];
    [super displayLevel:[live shown:(int)value] muted:state identity:key];
}
// LiveLevel has decided what this shows.
- (void)displayReading:(double)value { [self showReading:value]; }
- (void)mouseDown:(NSEvent *)event {
    before = (int)[self integerValue];
    [super mouseDown:event];
}
- (void)mouseDragged:(NSEvent *)event {
    [super mouseDragged:event];
    if (trackingLevel) [live hold:(int)[self integerValue]];
}
- (void)cancelLevel {
    BOOL undo = [live isHeld];
    [super cancelLevel];
    // The drag has been heard already, so Escape puts the old level back.
    if (undo) { [self setIntegerValue:before]; confirmed = before; [live hold:before]; [live letGo]; }
}
- (BOOL)sendAction:(SEL)action to:(id)target {
    if ([live isHeld]) { [live hold:(int)[self integerValue]]; [live letGo]; }
    else [live set:(int)[self integerValue]];
    return YES;
}
- (void)writeLevel:(int)value { [super sendAction:[self action] to:[self target]]; }
- (void)levelSettled:(int)value { [self showReading:value]; }
@end
