// SPDX-License-Identifier: GPL-2.0-or-later
// Run the compiled backend's pointer listener without a display or input device.
#import <AppKit/AppKit.h>
#import "wayland/WaylandServer.h"
#include <assert.h>

extern const struct wl_pointer_listener pointer_listener;

@interface NSEvent (LumenWheel)
- (BOOL)lumenIsMouseWheel;
@end

static NSEvent *events[2];
static unsigned count;

@interface ScrollSink : NSObject
@end

@implementation ScrollSink
+ (void)initializeMouseIfRequired {}
+ (void)postEvent:(NSEvent *)event atStart:(BOOL)start {
    assert(!start && count < 2 && [event type] == NSScrollWheel);
    events[count++] = event;
}
@end

// Interpose the display server only in this test executable.
GSDisplayServer *GSCurrentServer(void) {
    return (GSDisplayServer *)[ScrollSink class];
}

static BOOL wheel(NSEvent *event) {
    return [event respondsToSelector:@selector(lumenIsMouseWheel)] && [event lumenIsMouseWheel];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    struct window window = {.window_id = 7, .height = 480};
    WaylandConfig config = {.mouse_scroll_multiplier = 1, .seat_version = 5};
    config.pointer.focus = &window;
    const uint32_t y = WL_POINTER_AXIS_VERTICAL_SCROLL, x = WL_POINTER_AXIS_HORIZONTAL_SCROLL;

    // Source can follow movement, and applies to both axes in this frame.
    pointer_listener.axis(&config, NULL, 10, y, wl_fixed_from_int(15));
    pointer_listener.axis(&config, NULL, 11, x, wl_fixed_from_int(-30));
    pointer_listener.axis_source(&config, NULL, WL_POINTER_AXIS_SOURCE_WHEEL);
    assert(!count);
    pointer_listener.frame(&config, NULL);
    assert(count == 2 && wheel(events[0]) && wheel(events[1]));
    assert([events[0] deltaY] == -1 && [events[0] deltaX] == 0);
    assert([events[1] deltaX] == 2 && [events[1] deltaY] == 0);

    // No stale wheel tag, even when an unknown source has an identical delta.
    count = 0;
    pointer_listener.axis(&config, NULL, 12, y, wl_fixed_from_int(15));
    pointer_listener.frame(&config, NULL);
    assert(count == 1 && !wheel(events[0]) && [events[0] deltaY] == -1);

    count = 0;
    pointer_listener.axis_source(&config, NULL, WL_POINTER_AXIS_SOURCE_FINGER);
    pointer_listener.axis(&config, NULL, 13, y, wl_fixed_from_double(-3.75));
    pointer_listener.frame(&config, NULL);
    assert(count == 1 && !wheel(events[0]) && [events[0] deltaY] == .25);

    // Older seats have no frame event. Dispatch immediately as before.
    count = 0;
    config.seat_version = 4;
    pointer_listener.axis(&config, NULL, 14, y, wl_fixed_from_int(15));
    assert(count == 1 && !wheel(events[0]) && [events[0] deltaY] == -1);
    [pool drain];
    puts("Verified separate Wayland wheel, touchpad, unknown and pre-v5 scrolling.");
    return 0;
}
