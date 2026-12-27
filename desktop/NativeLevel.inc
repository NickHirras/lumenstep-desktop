// SPDX-License-Identifier: GPL-2.0-or-later
// The native half of desktop/live_values.py. A level belongs to the hand that
// holds it: nothing reported meanwhile moves it. Each move is written at once,
// then at most every 40 ms, and where the hand lets go is always written.
// After that the level waits for the service to say the same, so an answer
// that was already on its way cannot pull it back.
#import "../kit/LumenMotion.h"
#import "../kit/LumenTransport.h"

static const NSTimeInterval kLevelWriteEvery = 0.040;
static const NSTimeInterval kLevelEchoWait = 0.6;

@protocol LiveLevelOwner <NSObject>
- (void)writeLevel:(int)value;
// The service never repeated the last write. Show what it did report.
- (void)levelSettled:(int)value;
@end

@interface LiveLevel : NSObject {
    id<LiveLevelOwner> owner;       // not retained; it calls -stop in its dealloc
    int value, reported, sent;
    BOOL held, waiting, wrote, onRelease;
    NSTimeInterval lastWrite;
    NSTimer *writeTimer, *echoTimer;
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
- (BOOL)isHeld { return held; }
- (int)value { return held || waiting ? value : reported; }
- (NSTimer *)after:(NSTimeInterval)delay call:(SEL)action {
    NSTimer *timer = [NSTimer timerWithTimeInterval:delay target:self selector:action userInfo:nil repeats:NO];
    // A slider tracks the pointer in a mode of its own.
    for (NSString *mode in [NSArray arrayWithObjects:NSDefaultRunLoopMode, NSEventTrackingRunLoopMode, nil])
        [[NSRunLoop currentRunLoop] addTimer:timer forMode:mode];
    return timer;
}
- (void)stopWriteTimer { [writeTimer invalidate]; writeTimer = nil; }
- (void)stopEchoTimer { [echoTimer invalidate]; echoTimer = nil; }
- (void)write {
    [self stopWriteTimer];
    if (wrote ? sent == value : reported == value) return;
    wrote = YES; sent = value; lastWrite = LMMotionNow();
    [owner writeLevel:value];
}
- (void)writeDue:(NSTimer *)timer { writeTimer = nil; [self write]; }
- (void)hold:(int)next {
    if (!held) { held = YES; if (!waiting) wrote = NO; [self stopEchoTimer]; }
    value = next;
    if (onRelease || writeTimer) return;
    NSTimeInterval left = kLevelWriteEvery - (LMMotionNow() - lastWrite);
    if (left <= 0) [self write];
    else writeTimer = [self after:left call:@selector(writeDue:)];
}
- (void)letGo {
    if (!held) return;
    [self write];
    held = NO;
    waiting = wrote && reported != value;
    [self stopEchoTimer];
    if (waiting) echoTimer = [self after:kLevelEchoWait call:@selector(echoLate:)];
}
- (void)set:(int)next {
    [self hold:next];
    [self letGo];
}
- (void)echoLate:(NSTimer *)timer {
    echoTimer = nil; waiting = NO;
    [owner levelSettled:reported];
}
- (int)shown:(int)report {
    reported = report;
    if (!held && waiting && report == value) { waiting = NO; [self stopEchoTimer]; }
    return [self value];
}
- (void)forget {
    held = waiting = wrote = NO;
    [self stopWriteTimer]; [self stopEchoTimer];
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
- (void)levelSettled:(int)value {
    confirmed = value;
    if (![self isEditingLevel]) [self setIntegerValue:value];
    [self setNeedsDisplay:YES];
}
@end
