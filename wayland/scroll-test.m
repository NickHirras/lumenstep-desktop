// SPDX-License-Identifier: GPL-2.0-or-later
// Run the compiled backend's pointer listener without a display or input device.
#import <AppKit/AppKit.h>
#import "wayland/WaylandServer.h"
#import "wayland/LumenFling.h"
#import "wayland/LumenTokens.h"
#include "beside-client.h"
#include <assert.h>
#include <math.h>
#include <linux/input-event-codes.h>
#include <unistd.h>

extern const struct wl_pointer_listener pointer_listener;
extern const struct lumen_beside_v1_listener WLScreenNavigationListener;

@interface NSEvent (LumenScroll)
- (BOOL)lumenIsMouseWheel;
- (BOOL)lumenIsMomentum;
- (NSUInteger)lumenScrollSource;
- (double)lumenDetentsX;
- (double)lumenDetentsY;
- (double)lumenSurfaceDeltaX;
- (double)lumenSurfaceDeltaY;
- (BOOL)lumenStopX;
- (BOOL)lumenStopY;
@end

static NSEvent *events[4096];
static unsigned count;

@interface ScrollSink : NSObject
@end

@implementation ScrollSink
+ (void)initializeMouseIfRequired {}
+ (void)postEvent:(NSEvent *)event atStart:(BOOL)start {
    assert(!start && count < 4096 && [event type] == NSScrollWheel);
    events[count++] = [event retain];
}
@end

// Interpose the display server only in this test executable.
GSDisplayServer *GSCurrentServer(void) {
    return (GSDisplayServer *)[ScrollSink class];
}

// Only windows that ask for momentum receive it.
static BOOL acceptNavigation;
static unsigned begun, committed, cancelled, clicks;
static NSInteger direction;
static CGFloat progress;

@interface FakeContent : NSObject
@end
@implementation FakeContent
- (NSRect)visibleRect { return NSMakeRect(0, 0, 200, 860); }
- (NSPoint)convertPoint:(NSPoint)point toView:(NSView *)view { return point; }
@end

static BOOL modal, screenSwipe;

@interface FakeWindow : NSObject
@end
@implementation FakeWindow
- (BOOL)isVisible { return YES; }
- (id)contentView { return [[[FakeContent alloc] init] autorelease]; }
- (BOOL)lumenAcceptsScrollMomentum { return YES; }
- (BOOL)lumenBeginNavigation:(NSInteger)value at:(NSPoint)point {
    if (!acceptNavigation) return NO;
    assert(point.x == (screenSwipe ? (value < 0 ? 1 : 199) : 100) && point.y == 430);
    direction = value;
    begun++;
    return YES;
}
- (BOOL)lumenBeginKeyboardDismissalFromRight:(BOOL)right {
    direction = right ? 1 : -1;
    begun++;
    return YES;
}
- (void)lumenUpdateNavigation:(CGFloat)value { progress = value; }
- (void)lumenEndNavigation:(BOOL)commit { if (commit) committed++; else cancelled++; }
- (BOOL)lumenNavigationButton:(NSInteger)value at:(NSPoint)point {
    assert(point.x == 100 && point.y == 430);
    direction = value;
    clicks++;
    return YES;
}
@end
@interface PlainWindow : NSObject
@end
@implementation PlainWindow
@end
@interface FakeApp : NSObject
@end
@implementation FakeApp
- (id)modalWindow { return modal ? [[[PlainWindow alloc] init] autorelease] : nil; }
- (id)windowWithWindowNumber:(NSInteger)number {
    return number == 7 ? [[FakeWindow new] autorelease] : [[PlainWindow new] autorelease];
}
@end

NSWindow *GSWindowWithNumber(NSInteger number) {
    return [NSApp windowWithWindowNumber:number];
}

#define Y WL_POINTER_AXIS_VERTICAL_SCROLL
#define X WL_POINTER_AXIS_HORIZONTAL_SCROLL
#define CLOSE(a, b) (fabs((a) - (b)) < 1e-9)

static BOOL wheel(NSEvent *event) {
    return [event respondsToSelector:@selector(lumenIsMouseWheel)] && [event lumenIsMouseWheel];
}

static void source(WaylandConfig *c, uint32_t s) { pointer_listener.axis_source(c, NULL, s); }
static void axis(WaylandConfig *c, uint32_t t, uint32_t a, double v) {
    pointer_listener.axis(c, NULL, t, a, wl_fixed_from_double(v));
}
static void frame(WaylandConfig *c) { pointer_listener.frame(c, NULL); }

static void notch(WaylandConfig *c, uint32_t t, uint32_t a, double value, int v120) {
    source(c, WL_POINTER_AXIS_SOURCE_WHEEL);
    axis(c, t, a, value);
    pointer_listener.axis_value120(c, NULL, a, v120);
    frame(c);
}

static void finger(WaylandConfig *c, uint32_t t, uint32_t a, double v) {
    source(c, WL_POINTER_AXIS_SOURCE_FINGER);
    axis(c, t, a, v);
    frame(c);
}

static void lift(WaylandConfig *c, uint32_t t, uint32_t a) {
    source(c, WL_POINTER_AXIS_SOURCE_FINGER);
    pointer_listener.axis_stop(c, NULL, t, a);
    frame(c);
}

// A steady drag of `speed` units/s on one axis, sampled every `step` ms, then released.
static void drag_at(WaylandConfig *c, uint32_t t0, uint32_t a, double speed, unsigned step, unsigned samples) {
    uint32_t t = t0;
    for (unsigned i = 0; i < samples; i++, t += step)
        finger(c, t, a, speed * step / 1000.0);
    lift(c, t - step, a);
}
static void drag(WaylandConfig *c, uint32_t a, double speed, unsigned step, unsigned samples) {
    drag_at(c, 1000, a, speed, step, samples);
}

static double momentum_total(unsigned from, unsigned axis_y) {
    double total = 0;
    for (unsigned i = from; i < count; i++)
        total += axis_y ? [events[i] lumenSurfaceDeltaY] : [events[i] lumenSurfaceDeltaX];
    return total;
}

static unsigned coast(WaylandConfig *c, double rate) {
    double start = c->pointer.scroll.start;
    unsigned begin = count, ticks = 0;
    while (WLScrollMomentumAdvance(c, start + ++ticks / rate))
        assert(ticks < 100000);
    assert(!c->pointer.scroll.momentum && !c->pointer.scroll.timer);
    for (unsigned i = begin; i < count; i++)
        assert([events[i] lumenIsMomentum] && [events[i] lumenScrollSource] == 2);
    return begin;
}

static void testNavigation(struct window *window) {
    WaylandConfig c = {.mouse_scroll_multiplier = 1, .seat_version = WL_SCROLL_SEAT_VERSION};
    c.pointer.focus = window;
    c.pointer.x = 100;
    c.pointer.y = 50;
    acceptNavigation = YES;
    unsigned before = count;
    finger(&c, 10, X, -50);
    assert(begun == 1 && direction == -1 && progress > 0 && progress < 1);
    finger(&c, 20, X, -50);
    assert(progress == 1 && !committed);
    pointer_listener.axis_stop(&c, NULL, 30, X);
    frame(&c);
    assert(committed == 1 && count == before && !c.pointer.scroll.momentum);

    finger(&c, 100, X, 30);
    assert(begun == 2 && direction == 1);
    lift(&c, 120, X);
    assert(cancelled == 1 && committed == 1);

    finger(&c, 200, X, 120);
    finger(&c, 210, X, -125);
    lift(&c, 220, X);
    assert(begun == 3 && cancelled == 2 && committed == 1 && count == before);

    finger(&c, 300, X, -120);
    WLScrollCancel(&c);
    finger(&c, 310, X, -120);
    lift(&c, 320, X);
    assert(begun == 4 && cancelled == 3 && committed == 1 && count == before);

    finger(&c, 400, Y, 20);
    finger(&c, 410, X, -120);
    lift(&c, 420, X);
    lift(&c, 420, Y);
    notch(&c, 430, X, -150, -1200);
    c.modifiers = NSControlKeyMask;
    finger(&c, 440, X, -120);
    lift(&c, 445, X);
    c.modifiers = 0;
    WLScrollTouchFrame(&c, window, 100, 50, 450, -120, 0, NO);
    assert(begun == 4 && count == before + 5);
    WLScrollCancel(&c);

    char run[] = "/tmp/lumen-navigation.XXXXXX";
    assert(mkdtemp(run));
    assert(!setenv("LUMEN_RUN", run, 1));
    NSString *path = [[NSString stringWithUTF8String:run]
        stringByAppendingPathComponent:@"lumen-touch-settings.json"];
    assert([@"{\"padNatural\":false}" writeToFile:path atomically:YES
        encoding:NSUTF8StringEncoding error:NULL]);
    finger(&c, 500, X, 120);
    lift(&c, 510, X);
    assert(begun == 5 && direction == -1 && committed == 2);
    assert([@"{\"padTwoFinger\":false}" writeToFile:path atomically:YES
        encoding:NSUTF8StringEncoding error:NULL]);
    finger(&c, 520, X, -120);
    lift(&c, 530, X);
    assert(begun == 5 && count == before + 6);
    assert([@"{\"swipeNavigation\":false}" writeToFile:path atomically:YES
        encoding:NSUTF8StringEncoding error:NULL]);
    finger(&c, 540, X, -120);
    lift(&c, 550, X);
    assert(begun == 5 && count == before + 7);
    assert(!unlink([path fileSystemRepresentation]) && !rmdir(run));
    unsetenv("LUMEN_RUN");

    const unsigned buttons[] = {BTN_SIDE, BTN_EXTRA, BTN_BACK, BTN_FORWARD};
    for (unsigned i = 0; i < sizeof(buttons) / sizeof(buttons[0]); i++) {
        pointer_listener.button(&c, NULL, 1, 600, buttons[i], WL_POINTER_BUTTON_STATE_PRESSED);
        pointer_listener.button(&c, NULL, 2, 610, buttons[i], WL_POINTER_BUTTON_STATE_RELEASED);
        assert(clicks == i + 1 && direction == (i % 2 ? 1 : -1));
    }
    WLScrollCancel(&c);
}

// Give the fake wl_surface the same user data as a live Wayland window.
static struct window *screenWindow;
void *wl_proxy_get_user_data(struct wl_proxy *proxy) {
    return (void *)proxy == (void *)screenWindow ? screenWindow : NULL;
}

static void testScreenNavigation(struct window *window) {
    screenWindow = window;
    screenSwipe = YES;
    struct wl_surface *surface = (void *)window;
    window->surface = surface;
    window->toplevel = (void *)window;
    WaylandConfig config = { .keyboard_focus = window };
    void (*send)(void *, struct lumen_beside_v1 *, struct wl_surface *,
                 int32_t, uint32_t, uint32_t) = WLScreenNavigationListener.navigation;
    acceptNavigation = YES;
    begun = committed = cancelled = 0;

    send(&config, NULL, surface, -1, 2, LMNavigationDistance);
    send(&config, NULL, (void *)&config, -1, 0, 0);
    assert(!begun && !committed);
    send(&config, NULL, surface, -1, 0, 8);
    assert(begun == 1 && direction == -1 && progress > 0 && progress < 1);
    send(&config, NULL, surface, -1, 1, LMNavigationDistance + 10);
    assert(progress == 1 && !committed);
    send(&config, NULL, surface, -1, 1, LMNavigationDistance / 2);
    assert(progress == .5);
    send(&config, NULL, surface, -1, 2, LMNavigationDistance / 2);
    assert(cancelled == 1 && !committed);

    send(&config, NULL, surface, 1, 0, 8);
    send(&config, NULL, surface, 1, 2, LMNavigationDistance);
    send(&config, NULL, surface, 1, 2, LMNavigationDistance);
    assert(direction == 1 && committed == 1);

    send(&config, NULL, surface, -1, 0, 8);
    modal = YES;
    send(&config, NULL, surface, -1, 2, LMNavigationDistance);
    send(&config, NULL, surface, -1, 0, 8);
    assert(begun == 3 && cancelled == 2 && committed == 1);
    modal = NO;

    send(&config, NULL, surface, -1, 0, 8);
    WLNavigationForgetWindow(&config, window);
    send(&config, NULL, surface, -1, 2, LMNavigationDistance);
    assert(cancelled == 3 && committed == 1);

    config.keyboard_focus = NULL;
    send(&config, NULL, surface, -1, 0, 8);
    assert(begun == 4);
    // The keyboard layer is never focused. Even a commit must only clear
    // its preview and must never send a command to the window underneath.
    window->toplevel = NULL;
    window->layer_surface = (void *)window;
    send(&config, NULL, surface, 1, 0, 0);
    send(&config, NULL, surface, 1, 1, LMNavigationDistance);
    assert(begun == 5 && direction == 1 && progress == 1);
    send(&config, NULL, surface, 1, 2, LMNavigationDistance);
    assert(cancelled == 4 && committed == 1);
    screenWindow = NULL;
    screenSwipe = NO;
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    struct window window = {.window_id = 7, .height = 480}, plain = {.window_id = 8, .height = 480};
    WaylandConfig config = {.mouse_scroll_multiplier = 1, .seat_version = WL_SCROLL_SEAT_VERSION};
    config.pointer.focus = &window;
    config.pointer.x = 100;
    config.pointer.y = 50;
    NSApp = (NSApplication *)[FakeApp new];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];

    if ([[[[NSProcessInfo processInfo] environment] objectForKey:@"LUMEN_REDUCED_MOTION"] boolValue]) {
        drag(&config, Y, 1000, 10, 20);
        assert(!config.pointer.scroll.momentum && count == 20);
        [pool drain];
        puts("Verified reduced-motion environment preserves direct input and blocks flicks.");
        return 0;
    }

    assert(WL_SCROLL_SEAT_VERSION >= 8 && pointer_listener.axis_value120);

    // Source can follow movement, and applies to both axes in this frame.
    // Both axes leave in one event.
    axis(&config, 10, Y, 15);
    axis(&config, 11, X, -30);
    source(&config, WL_POINTER_AXIS_SOURCE_WHEEL);
    assert(!count);
    frame(&config);
    assert(count == 1 && wheel(events[0]) && [events[0] lumenScrollSource] == 1);
    assert([events[0] deltaY] == -1 && [events[0] deltaX] == 2);
    assert(CLOSE([events[0] lumenDetentsY], -1) && CLOSE([events[0] lumenDetentsX], 2));
    assert([events[0] locationInWindow].x == 100 && [events[0] locationInWindow].y == 430);
    assert([events[0] timestamp] == 0.011);

    // One physical notch arrives as axis, discrete and value120. Count it once.
    count = 0;
    source(&config, WL_POINTER_AXIS_SOURCE_WHEEL);
    axis(&config, 20, Y, 15);
    pointer_listener.axis_discrete(&config, NULL, Y, 1);
    frame(&config);
    assert(count == 1 && [events[0] deltaY] == -1);
    count = 0;
    notch(&config, 21, Y, 15, 120);
    assert(count == 1 && [events[0] deltaY] == -1 && CLOSE([events[0] lumenDetentsY], -1));
    // value120 outranks both companions, even when they disagree.
    count = 0;
    source(&config, WL_POINTER_AXIS_SOURCE_WHEEL);
    axis(&config, 22, Y, 45);
    pointer_listener.axis_discrete(&config, NULL, Y, 3);
    pointer_listener.axis_value120(&config, NULL, Y, 120);
    frame(&config);
    assert(count == 1 && [events[0] deltaY] == -1);
    // Discrete outranks the axis value. A bare axis uses the calibrated fallback.
    count = 0;
    source(&config, WL_POINTER_AXIS_SOURCE_WHEEL);
    axis(&config, 23, Y, 45);
    pointer_listener.axis_discrete(&config, NULL, Y, 2);
    frame(&config);
    assert(count == 1 && [events[0] deltaY] == -2);
    count = 0;
    source(&config, WL_POINTER_AXIS_SOURCE_WHEEL);
    axis(&config, 24, Y, 30);
    frame(&config);
    assert(count == 1 && [events[0] deltaY] == -2 && wheel(events[0]));
    // Weston sends notches without a source. Notches are evidence of a wheel.
    count = 0;
    axis(&config, 25, Y, 10);
    pointer_listener.axis_discrete(&config, NULL, Y, 1);
    frame(&config);
    assert(count == 1 && [events[0] deltaY] == -1 && wheel(events[0]));
    // A finger has no notches. A stray companion changes nothing.
    count = 0;
    source(&config, WL_POINTER_AXIS_SOURCE_FINGER);
    axis(&config, 26, Y, 7.5);
    pointer_listener.axis_discrete(&config, NULL, Y, 1);
    frame(&config);
    assert(count == 1 && [events[0] deltaY] == -.5 && !wheel(events[0]));
    // A wheel that only reports notches still scrolls.
    count = 0;
    source(&config, WL_POINTER_AXIS_SOURCE_WHEEL);
    pointer_listener.axis_value120(&config, NULL, Y, -120);
    frame(&config);
    assert(count == 1 && [events[0] deltaY] == 1);

    // Four +30 fractions equal one +120, and a reversal applies at once.
    count = 0;
    for (uint32_t i = 0; i < 4; i++) notch(&config, 30 + i, Y, 3.75, 30);
    assert(count == 4);
    double sum = 0, detents = 0;
    for (unsigned i = 0; i < count; i++) {
        sum += [events[i] deltaY];
        detents += [events[i] lumenDetentsY];
        assert(wheel(events[i]) && [events[i] deltaY] == -.25);
    }
    assert(sum == -1 && CLOSE(detents, -1));
    count = 0;
    notch(&config, 40, Y, 3.75, 30);
    notch(&config, 41, Y, -3.75, -30);
    assert(count == 2 && [events[0] deltaY] == -.25 && [events[1] deltaY] == .25);
    // Rapid notches add up. Cadence changes nothing.
    count = 0;
    for (uint32_t i = 0; i < 4; i++) notch(&config, 50 + i * 3, Y, 15, 120);
    sum = 0;
    for (unsigned i = 0; i < count; i++) sum += [events[i] deltaY];
    assert(sum == -4);

    // The user's multiplier applies once and never to the exposed raw values.
    count = 0;
    config.mouse_scroll_multiplier = 2.5;
    notch(&config, 60, Y, 15, 120);
    assert([events[0] deltaY] == -2.5 && CLOSE([events[0] lumenDetentsY], -1));
    config.mouse_scroll_multiplier = 1;

    // Modifiers pass through untouched, so Ctrl+scroll consumers can zoom
    // from the same detent count.
    count = 0;
    config.modifiers = NSControlKeyMask;
    notch(&config, 70, Y, 15, 120);
    assert((count == 1) && ([events[0] modifierFlags] & NSControlKeyMask) && [events[0] deltaY] == -1);
    config.modifiers = 0;

    // No stale wheel tag, even when an unknown source has an identical delta.
    count = 0;
    axis(&config, 80, Y, 15);
    frame(&config);
    assert(count == 1 && !wheel(events[0]) && [events[0] deltaY] == -1 && ![events[0] lumenScrollSource]);

    // Fingers keep fractions in surface units. Discrete companions are ignored.
    count = 0;
    source(&config, WL_POINTER_AXIS_SOURCE_FINGER);
    axis(&config, 81, Y, -3.75);
    axis(&config, 81, X, 7.5);
    frame(&config);
    assert(count == 1 && !wheel(events[0]) && [events[0] deltaY] == .25 && [events[0] deltaX] == -.5);
    assert([events[0] lumenScrollSource] == 2 && CLOSE([events[0] lumenSurfaceDeltaY], 3.75));
    assert(CLOSE([events[0] lumenSurfaceDeltaX], -7.5) && ![events[0] lumenDetentsY]);
    assert(![events[0] lumenIsMomentum] && ![events[0] lumenStopY]);

    // Continuous sources are delivered as they are.
    count = 0;
    source(&config, WL_POINTER_AXIS_SOURCE_CONTINUOUS);
    axis(&config, 82, Y, 30);
    frame(&config);
    assert(count == 1 && !wheel(events[0]) && [events[0] deltaY] == -2 && [events[0] lumenScrollSource] == 3);

    // Stop alone posts nothing, and a stop in a moving frame is kept per axis.
    count = 0;
    lift(&config, 90, Y);
    assert(!count);
    source(&config, WL_POINTER_AXIS_SOURCE_FINGER);
    axis(&config, 91, Y, 3);
    pointer_listener.axis_stop(&config, NULL, 91, Y);
    frame(&config);
    assert(count == 1 && [events[0] lumenStopY] && ![events[0] lumenStopX]);

    // Older seats have no frame event. Dispatch immediately as before.
    count = 0;
    config.seat_version = 4;
    axis(&config, 100, Y, 15);
    assert(count == 1 && !wheel(events[0]) && [events[0] deltaY] == -1);
    config.seat_version = WL_SCROLL_SEAT_VERSION;

    // A flick follows the closed-form Android/Chromium deceleration spline
    // D(v0), whatever the refresh rate or the pause between timer wakeups,
    // and scales super-linearly (~3.33x distance when doubling flick speed).
    double expected1000 = fabs(LMScrollFlingDistance(1000));
    double expected2000 = fabs(LMScrollFlingDistance(2000));
    double expectedMax = fabs(LMScrollFlingDistance(LMScrollLaunchMax));
    assert(fabs(expected1000 - 283.037053) < 1e-3);
    assert(fabs(expected2000 - 943.000501) < 1e-3);
    assert(expected2000 / expected1000 > 3.3 && expected2000 / expected1000 < 3.4);

    count = 0;
    drag(&config, Y, 1000, 10, 20);
    unsigned direct = count;
    assert(direct == 20 && config.pointer.scroll.momentum && config.pointer.scroll.timer);
    config.pointer.x = 400;  // The coast stays where the gesture was.
    unsigned from = coast(&config, 60);
    assert(count > from && CLOSE(fabs(momentum_total(from, 1)), expected1000));
    assert(CLOSE([events[from] locationInWindow].x, 100) && [events[from] locationInWindow].y == 430);
    assert([events[count - 1] lumenStopY] && [events[from] deltaY] < 0 && ![events[from] lumenStopY]);
    // Verify smooth deceleration tail: late ticks move much less than early ticks.
    assert(fabs([events[from + 2] lumenSurfaceDeltaY]) > fabs([events[count - 2] lumenSurfaceDeltaY]) * 5.0);
    config.pointer.x = 100;
    count = 0;
    drag(&config, Y, 1000, 10, 20);
    from = coast(&config, 120);
    assert(CLOSE(fabs(momentum_total(from, 1)), expected1000));
    count = 0;
    drag(&config, Y, 1000, 10, 20);
    double start = config.pointer.scroll.start;
    assert(!WLScrollMomentumAdvance(&config, start + 30) && count == 21 && CLOSE(fabs(momentum_total(20, 1)), expected1000));
    assert(!WLScrollMomentumAdvance(&config, start + 31) && count == 21);

    // Output refresh rate sets the momentum timer cadence (e.g. 120 Hz) without changing travel.
    struct output fast_out = {.refresh = 120000};
    window.output = &fast_out;
    count = 0;
    drag(&config, Y, 2000, 10, 20);
    assert(CLOSE([config.pointer.scroll.timer timeInterval], 1.0 / 120.0));
    from = coast(&config, 120);
    assert(CLOSE(fabs(momentum_total(from, 1)), expected2000));
    window.output = NULL;

    // A 125 Hz stream moving the other way makes the same speed.
    count = 0;
    drag(&config, Y, -1000, 8, 40);
    from = coast(&config, 60);
    assert(CLOSE(momentum_total(from, 1), expected1000) && [events[from] deltaY] > 0);

    // Single-flick release speed clamps at LMScrollLaunchMax and horizontal motion is independent.
    count = 0;
    drag(&config, X, 25000, 10, 20);
    from = coast(&config, 90);
    assert(CLOSE(fabs(momentum_total(from, 0)), expectedMax) && CLOSE(momentum_total(from, 1), 0));
    // Faster left than right, both axes, each stops at its own instant.
    count = 0;
    uint32_t t = 3000;
    for (unsigned i = 0; i < 20; i++, t += 10) {
        source(&config, WL_POINTER_AXIS_SOURCE_FINGER);
        axis(&config, t, Y, 10);
        axis(&config, t, X, -20);
        frame(&config);
    }
    source(&config, WL_POINTER_AXIS_SOURCE_FINGER);
    pointer_listener.axis_stop(&config, NULL, t - 10, Y);
    pointer_listener.axis_stop(&config, NULL, t - 10, X);
    frame(&config);
    from = coast(&config, 60);
    assert(CLOSE(fabs(momentum_total(from, 1)), expected1000));
    assert(CLOSE(fabs(momentum_total(from, 0)), expected2000));

    // Flywheel boosting: rapid consecutive same-direction flicks compound velocity
    // up to LMScrollBoostMax, while pausing, reversing or slow dragging catches cleanly.
    count = 0;
    drag_at(&config, 4000, Y, 2000, 10, 12);
    assert(config.pointer.scroll.momentum && CLOSE(config.pointer.scroll.v0[Y], 2000));
    assert(WLScrollMomentumAdvance(&config, config.pointer.scroll.start + 0.25));
    double rem_v = 0;
    LMScrollFlingEvaluate(LMScrollFlingDistance(2000), LMScrollFlingDuration(2000), 0.25, NULL, &rem_v);
    assert(rem_v > LMScrollFlywheelMin);
    // Second flick in same direction within flywheelWindowMs boosts velocity and distance.
    drag_at(&config, 4400, Y, 2000, 10, 10);
    assert(config.pointer.scroll.momentum && CLOSE(config.pointer.scroll.v0[Y], 2000 + rem_v));
    from = coast(&config, 60);
    assert(fabs(momentum_total(from, 1)) > expected2000 * 2.0);

    // Repeated hard flicks cap at LMScrollBoostMax.
    count = 0;
    drag_at(&config, 12000, Y, 8000, 10, 10);
    assert(WLScrollMomentumAdvance(&config, config.pointer.scroll.start + 0.15));
    drag_at(&config, 12300, Y, 8000, 10, 10);
    assert(WLScrollMomentumAdvance(&config, config.pointer.scroll.start + 0.15));
    drag_at(&config, 12600, Y, 8000, 10, 10);
    assert(config.pointer.scroll.momentum && CLOSE(config.pointer.scroll.v0[Y], LMScrollBoostMax));
    from = coast(&config, 120);
    assert(CLOSE(fabs(momentum_total(from, 1)), fabs(LMScrollFlingDistance(LMScrollBoostMax))));

    // Catching a moving page: touching and pausing before release stops coasting with zero new fling.
    count = 0;
    drag_at(&config, 15000, Y, 3000, 10, 10);
    assert(WLScrollMomentumAdvance(&config, config.pointer.scroll.start + 0.20));
    finger(&config, 15300, Y, 4);
    assert(!config.pointer.scroll.momentum);  // Locks 1:1 under fingers immediately!
    finger(&config, 15310, Y, 2);
    lift(&config, 15410, Y);  // Paused >= 80 ms before lifting.
    assert(!config.pointer.scroll.momentum && config.pointer.scroll.flywheel_v[Y] == 0);

    // Reversing direction mid-coast clears flywheel carry instead of fighting the new flick.
    count = 0;
    drag_at(&config, 16000, Y, 3000, 10, 10);
    assert(WLScrollMomentumAdvance(&config, config.pointer.scroll.start + 0.20));
    drag_at(&config, 16300, Y, -1000, 10, 10);
    assert(config.pointer.scroll.momentum && CLOSE(config.pointer.scroll.v0[Y], -1000));
    WLScrollCancel(&config);

    // A sustained manual drag longer than LMScrollFlywheelWindowMs expires flywheel carry.
    count = 0;
    drag_at(&config, 17000, Y, 3000, 10, 10);
    assert(WLScrollMomentumAdvance(&config, config.pointer.scroll.start + 0.20));
    drag_at(&config, 17300, Y, 1000, 10, 45);  // 450 ms manual drag > 350 ms window
    assert(config.pointer.scroll.momentum && CLOSE(config.pointer.scroll.v0[Y], 1000));
    WLScrollCancel(&config);

    // No coast: too slow, one sample, a pause before lifting, a lone stop.
    count = 0;
    drag(&config, Y, 110, 10, 20);
    assert(!config.pointer.scroll.momentum && count == 20);
    count = 0;
    finger(&config, 5000, Y, 50);
    lift(&config, 5010, Y);
    assert(!config.pointer.scroll.momentum && count == 1);
    count = 0;
    for (uint32_t i = 0; i < 10; i++) finger(&config, 6000 + i * 10, Y, 10);
    lift(&config, 6090 + 80, Y);
    assert(!config.pointer.scroll.momentum && count == 10);
    count = 0;
    lift(&config, 7000, Y);
    assert(!config.pointer.scroll.momentum && !count);
    // The gesture ended. The next one starts without the old samples.
    finger(&config, 8000, Y, 500);
    lift(&config, 8010, Y);
    assert(!config.pointer.scroll.momentum);
    // A wheel or continuous source never flicks, even with a stop.
    count = 0;
    source(&config, WL_POINTER_AXIS_SOURCE_WHEEL);
    for (uint32_t i = 0; i < 20; i++) { axis(&config, 9000 + i * 10, Y, 10); frame(&config); }
    pointer_listener.axis_stop(&config, NULL, 9190, Y);
    frame(&config);
    assert(!config.pointer.scroll.momentum);

    // A coast is refused unless the window opted in and motion is allowed.
    config.pointer.focus = &plain;
    count = 0;
    drag(&config, Y, 1000, 10, 20);
    assert(!config.pointer.scroll.momentum && count == 20);
    config.pointer.focus = &window;
    config.modifiers = NSControlKeyMask;
    drag(&config, Y, 1000, 10, 20);
    assert(!config.pointer.scroll.momentum);
    config.modifiers = NSCommandKeyMask;
    drag(&config, Y, 1000, 10, 20);
    assert(!config.pointer.scroll.momentum);
    for (uint32_t time = 1010; time <= 1050; time += 10) {
        source(&config, WL_POINTER_AXIS_SOURCE_FINGER);
        axis(&config, time, Y, 10);
        frame(&config);
    }
    config.modifiers = 0;
    source(&config, WL_POINTER_AXIS_SOURCE_FINGER);
    pointer_listener.axis_stop(&config, NULL, 1050, Y);
    frame(&config);
    assert(!config.pointer.scroll.momentum);
    drag(&config, Y, 1000, 10, 20);
    assert(config.pointer.scroll.momentum);
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    assert(!WLScrollMomentumAdvance(&config, config.pointer.scroll.start + .1));
    drag(&config, Y, 1000, 10, 20);
    assert(!config.pointer.scroll.momentum);
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];
    config.pointer.button_state = WL_POINTER_BUTTON_STATE_PRESSED;
    drag(&config, Y, 1000, 10, 20);
    assert(!config.pointer.scroll.momentum);
    config.pointer.button_state = WL_POINTER_BUTTON_STATE_RELEASED;
    window.ignoreMouse = 1;
    drag(&config, Y, 1000, 10, 20);
    assert(!config.pointer.scroll.momentum);
    window.ignoreMouse = 0;

    // Anything that changes intent ends the coast at once.
    count = 0;
    drag(&config, Y, 1000, 10, 20);
    assert(config.pointer.scroll.momentum && WLScrollMomentumAdvance(&config, config.pointer.scroll.start + .1));
    unsigned before = count;
    axis(&config, 9500, Y, 1); source(&config, WL_POINTER_AXIS_SOURCE_WHEEL); frame(&config);
    assert(!config.pointer.scroll.momentum && !config.pointer.scroll.timer && count == before + 1);
    assert(!WLScrollMomentumAdvance(&config, config.pointer.scroll.start + .2) && count == before + 1);

    drag(&config, Y, 1000, 10, 20);
    before = count;
    WLScrollCancel(&config);  // Press, key, focus loss, enter, leave and seat loss.
    assert(!config.pointer.scroll.momentum && !config.pointer.scroll.timer);
    assert(!WLScrollMomentumAdvance(&config, config.pointer.scroll.start + .2) && count == before);

    drag(&config, Y, 1000, 10, 20);
    before = count;
    config.pointer.focus = NULL;  // Window destroyed or pointer elsewhere.
    assert(!WLScrollMomentumAdvance(&config, config.pointer.scroll.start + .1) && count == before);
    assert(!config.pointer.scroll.momentum && !config.pointer.scroll.timer);
    config.pointer.focus = &window;
    drag(&config, Y, 1000, 10, 20);
    before = count;
    config.pointer.focus = &plain;  // Never transfer to another surface.
    assert(!WLScrollMomentumAdvance(&config, config.pointer.scroll.start + .1) && count == before);
    config.pointer.focus = &window;

    // Cancelling forgets a half-finished gesture too.
    count = 0;
    for (uint32_t i = 0; i < 10; i++) finger(&config, 10000 + i * 10, Y, 10);
    WLScrollCancel(&config);
    lift(&config, 10100, Y);
    assert(!config.pointer.scroll.momentum);

    // A wrapped 32-bit millisecond clock changes nothing.
    count = 0;
    t = 0xffffffff - 100;
    for (unsigned i = 0; i < 20; i++, t += 10) finger(&config, t, Y, 10);
    lift(&config, t - 10, Y);
    assert(config.pointer.scroll.momentum);
    coast(&config, 60);
    WLScrollCancel(&config);

    testNavigation(&window);
    testScreenNavigation(&window);
    [pool drain];
    puts("Verified wheel, touchpad, flick and cancellation scrolling, and touchpad, mouse and screen-edge navigation.");
    return 0;
}
