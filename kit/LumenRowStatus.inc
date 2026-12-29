// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenRowStatus.h"
#import "LumenIcons.h"
#import "LumenMotion.h"

@implementation LMRowStatus
+ (id)statusWithState:(LMRowState)value since:(NSTimeInterval)when words:(NSString *)visible detail:(NSString *)extra {
    LMRowStatus *status = [[[self alloc] init] autorelease];
    status->state = value;
    status->since = when;
    status->words = [visible copy];
    status->detail = [extra copy];
    return status;
}
- (void)dealloc { [words release]; [detail release]; [super dealloc]; }
- (LMRowState)state { return state; }
- (NSTimeInterval)since { return since; }
- (NSString *)words { return words ?: @""; }
- (NSString *)detail { return detail ?: @""; }
- (NSString *)timeAt:(NSTimeInterval)now {
    return state == LMRowWorking ? LMRowElapsed(since, now) : LMRowAge(since, now);
}
- (NSString *)spokenAt:(NSTimeInterval)now {
    NSMutableArray *parts = [NSMutableArray array];
    long seconds = LMRowSeconds(since, now);
    // A week or more back, the date says it better than a count.
    NSString *ago = since <= 0 ? @"" : seconds < 60 ? @" just now" : seconds < 7 * 86400
        ? [NSString stringWithFormat:@" %@ ago", LMRowDuration(seconds)]
        : [NSString stringWithFormat:@" on %@", LMRowAge(since, now)];
    NSString *lead = [words length] ? words : @"";
    if (state == LMRowWorking)
        [parts addObject:since > 0 && seconds >= 60 ?
            [lead stringByAppendingFormat:@" for %@", LMRowSpokenElapsed(seconds)] : lead];
    else if (state == LMRowQuiet) {
        if ([lead length]) [parts addObject:lead];
        if ([ago length]) [parts addObject:[@"last active" stringByAppendingString:ago]];
    } else {
        [parts addObject:[lead stringByAppendingString:ago]];
        if (state != LMRowNeedsYou) [parts addObject:@"not yet seen"];
    }
    if ([detail length]) [parts addObject:detail];
    return [parts componentsJoinedByString:@", "];
}
@end

// The theme says which window has the keyboard, and 0 when another app does. AppKit does not know.
static NSString * const LMStatusFocusMoved = @"LumenKeyboardFocus";
static BOOL lmStatusAway;

// The compositor says when a window leaves every screen (minimized, covered whole, on another
// workspace or a screen that is off) and when it is back. AppKit hears neither.
static NSString * const LMStatusLeftScreens = @"LumenWindowDidLeaveScreens";
static NSString * const LMStatusEnteredScreens = @"LumenWindowDidEnterScreens";
static NSHashTable *lmGoneWindows;

static void lmNoteScreens(NSNotification *note) {
    if (![note object]) return;
    if (!lmGoneWindows) lmGoneWindows = NSCreateHashTable(NSNonOwnedPointerHashCallBacks, 4);
    if ([[note name] isEqual:LMStatusLeftScreens]) NSHashInsert(lmGoneWindows, [note object]);
    else NSHashRemove(lmGoneWindows, [note object]);
}
static BOOL lmOffScreens(NSWindow *window) {
    return window && lmGoneWindows && NSHashGet(lmGoneWindows, window) != NULL;
}

@implementation LMStatusMark
+ (void)initialize {
    if (self != [LMStatusMark class]) return;
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(lmFocusMoved:) name:LMStatusFocusMoved object:nil];
    [center addObserver:self selector:@selector(lmScreensChanged:) name:LMStatusLeftScreens object:nil];
    [center addObserver:self selector:@selector(lmScreensChanged:) name:LMStatusEnteredScreens object:nil];
}
+ (void)lmFocusMoved:(NSNotification *)note { lmStatusAway = ![[note object] integerValue]; }
+ (void)lmScreensChanged:(NSNotification *)note { lmNoteScreens(note); }
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserver:self selector:@selector(refresh:) name:LMStatusFocusMoved object:nil];
        [center addObserver:self selector:@selector(refresh:) name:NSWindowDidBecomeKeyNotification object:nil];
        [center addObserver:self selector:@selector(refresh:) name:NSUserDefaultsDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(refresh:) name:LMStatusLeftScreens object:nil];
        [center addObserver:self selector:@selector(refresh:) name:LMStatusEnteredScreens object:nil];
    }
    return self;
}
- (void)rest {
    [step invalidate];
    [step release];
    step = nil;
}
- (void)refresh:(NSNotification *)note {
    NSString *name = [note name];
    if ([name isEqual:LMStatusFocusMoved]) lmStatusAway = ![[note object] integerValue];
    if ([name isEqual:LMStatusLeftScreens] || [name isEqual:LMStatusEnteredScreens]) {
        lmNoteScreens(note);
        if ([note object] != [self window]) return;
        if (lmOffScreens([self window])) [self rest];
    }
    if (state == LMRowWorking) [self setNeedsDisplay:YES];
}
- (void)dealloc {
    [self rest];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [super dealloc];
}
- (void)viewWillMoveToWindow:(NSWindow *)window {
    if (!window) [self rest];
    [super viewWillMoveToWindow:window];
}
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (LMRowState)state { return state; }
- (void)setState:(LMRowState)value {
    if (state == value) return;
    state = value;
    if (value != LMRowWorking) [self rest];
    [self setHidden:value == LMRowQuiet];
    [self setNeedsDisplay:YES];
}
- (BOOL)isMoving {
    NSWindow *window = [self window];
    return state == LMRowWorking && !lmStatusAway && [window isKeyWindow] && [window isVisible] &&
        ![window isMiniaturized] && !lmOffScreens(window) && ![self isHiddenOrHasHiddenAncestor] &&
        !LMReducedMotion();
}
- (void)advance:(NSTimer *)timer {
    [self rest];
    LMRedrawAtFrame(self);
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect box = [self bounds];
    CGFloat side = MIN(NSWidth(box), NSHeight(box));
    BOOL right = LMViewIsRTL(self);
    if (state == LMRowWorking) {
        NSTimeInterval period = LMTimeStatusStep / 1000.0, now = LMMotionNow();
        BOOL moving = [self isMoving];
        CGFloat turn = moving ? ((long)(now / period) % 8) * 45 : 0;
        CGFloat line = MAX(LMStrokeFocus, floor(side / 8));
        NSBezierPath *arc = [NSBezierPath bezierPath];
        [arc appendBezierPathWithArcWithCenter:NSMakePoint(NSMidX(box), NSMidY(box)) radius:(side - line) / 2
                                   startAngle:turn endAngle:turn + 270];
        [arc setLineWidth:line];
        [arc setLineCapStyle:NSRoundLineCapStyle];
        [LMRawColor(p.accentText) setStroke];
        [arc stroke];
        // Every mark steps at the same moments, so several cost one wake.
        if (moving && !step) {
            step = [[NSTimer timerWithTimeInterval:period - fmod(now, period) target:self
                                          selector:@selector(advance:) userInfo:nil repeats:NO] retain];
            for (NSString *mode in [NSArray arrayWithObjects:NSDefaultRunLoopMode, NSEventTrackingRunLoopMode,
                                    NSModalPanelRunLoopMode, nil])
                [[NSRunLoop currentRunLoop] addTimer:step forMode:mode];
        }
        return;
    }
    LMIcon icon = state == LMRowNeedsYou ? LMIconWarning : state == LMRowFailed ? LMIconClose :
        state == LMRowStopped ? LMIconStop : LMIconCheck;
    unsigned int ink = state == LMRowNeedsYou ? p.warning : state == LMRowFailed ? p.critical :
        state == LMRowStopped ? p.mutedStrong : p.success;
    if (state != LMRowQuiet) LMDrawIcon(icon, box, LMRawColor(ink), right);
}
@end
