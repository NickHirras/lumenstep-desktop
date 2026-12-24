// SPDX-License-Identifier: GPL-2.0-or-later
// Exercise the compiled backend's key listener without a live seat.
#import <AppKit/AppKit.h>
#import "wayland/WaylandServer.h"
#include <assert.h>
#include <linux/input-event-codes.h>

extern const struct wl_keyboard_listener keyboard_listener;
static NSEvent *last;
static BOOL physical;

@interface KeySink : NSObject
@end
@implementation KeySink
+ (void)postEvent:(NSEvent *)event atStart:(BOOL)start { last = event; }
- (id)windowWithWindowNumber:(NSInteger)number { return self; }
- (id)firstResponder { return physical ? self : nil; }
- (BOOL)lumenWantsPhysicalKeys { return YES; }
- (id)modalWindow { return nil; }
@end

GSDisplayServer *GSCurrentServer(void) { return (GSDisplayServer *)[KeySink class]; }

static void key(WaylandConfig *config, int code, BOOL down) {
    last = nil;
    keyboard_listener.key(config, NULL, 0, 1, code, down);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSApp = (NSApplication *)[KeySink new];
    struct window window = { .window_id = 1 };
    WaylandConfig config = { .keyboard_focus = &window, .repeatRate = 20, .repeatDelay = 500 };
    struct xkb_rule_names names = { .layout = "us", .variant = "intl" };
    config.xkb_context = xkb_context_new(0);
    config.xkb.keymap = xkb_keymap_new_from_names(config.xkb_context, &names, 0);
    config.xkb.state = xkb_state_new(config.xkb.keymap);
    struct xkb_compose_table *table = xkb_compose_table_new_from_locale(config.xkb_context, "C.UTF-8", 0);
    config.compose = xkb_compose_state_new(table, 0);

    // The responder, not the whole window, decides whether individual
    // modifier events and dead keys are delivered. Preserve host shortcuts.
    key(&config, KEY_LEFTCTRL, YES);
    assert(!last);
    physical = YES;
    key(&config, KEY_LEFTCTRL, YES);
    assert(last && [last keyCode] == KEY_LEFTCTRL + 8 && ![[last characters] length]);
    key(&config, KEY_LEFTCTRL, NO);
    assert(last && [last type] == NSKeyUp);
    key(&config, KEY_APOSTROPHE, YES);
    assert(last && [last keyCode] == KEY_APOSTROPHE + 8);
    key(&config, KEY_E, YES);
    assert([[last characters] isEqual:@"e"] && !config.repeatTimer);
    key(&config, KEY_F11, YES);
    assert([[last characters] characterAtIndex:0] == NSF11FunctionKey);
    config.modifiers = NSCommandKeyMask | NSAlternateKeyMask;
    key(&config, KEY_G, YES);
    assert([[last characters] isEqual:@"g"] && [last modifierFlags] == config.modifiers);

    // An ordinary editor immediately regains XKB composition and repeat.
    physical = NO;
    config.modifiers = 0;
    key(&config, KEY_APOSTROPHE, YES);
    assert(!last);
    key(&config, KEY_E, YES);
    assert([[last characters] isEqual:@"é"]);
    key(&config, KEY_E, YES);
    assert([[last characters] isEqual:@"e"] && config.repeatTimer);
    key(&config, KEY_E, NO);
    assert(!config.repeatTimer);
    xkb_compose_state_unref(config.compose);
    xkb_compose_table_unref(table);
    xkb_state_unref(config.xkb.state);
    xkb_keymap_unref(config.xkb.keymap);
    xkb_context_unref(config.xkb_context);
    [NSApp release];
    NSApp = nil;
    [pool drain];
    puts("Physical keyboard opt-in and normal Compose passed");
    return 0;
}
