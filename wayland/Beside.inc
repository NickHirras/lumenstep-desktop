// SPDX-License-Identifier: LGPL-2.1-or-later
#include "beside-client.h"
#include "beside-code.c"
#include <math.h>

static void
beside_result(void *data, struct lumen_beside_v1 *request, uint32_t accepted)
{
  *(BOOL *)data = accepted != 0;
}

static void
beside_navigation(void *data, struct lumen_beside_v1 *binding,
                  struct wl_surface *surface, int32_t direction,
                  uint32_t phase, uint32_t distance)
{
  WaylandConfig *config = data;
  struct navigation_gesture *gesture = &config->screen_navigation;
  struct window *window = config->keyboard_focus;
  if (!window || !surface || window->surface != surface || !window->toplevel) return;
  if (phase == 0) WLNavigationEnd(gesture, NO);

  NSWindow *target = GSWindowWithNumber(window->window_id);
  if (phase == 3 || WLNavigationModified(config) || ![target isVisible] ||
      ([NSApp modalWindow] && [NSApp modalWindow] != target))
    {
      if (gesture->window == window->window_id) WLNavigationEnd(gesture, NO);
      return;
    }

  if (direction != -1 && direction != 1) return;
  if (phase == 0)
    {
      // There is no client contact point for a compositor-owned swipe.
      // Anchor to focused content, or the center of the content view.
      NSView *root = [target contentView];
      NSResponder *focus = [target firstResponder];
      NSView *anchor = root;
      if ([focus isKindOfClass:[NSView class]] &&
          [(NSView *)focus isDescendantOf:root])
        anchor = (NSView *)focus;
      NSRect bounds = [anchor visibleRect];
      if (NSIsEmptyRect(bounds)) return;
      NSPoint point = [anchor convertPoint:NSMakePoint(NSMidX(bounds), NSMidY(bounds))
                                  toView:nil];
      if (!WLNavigationBegin(gesture, window, direction, point)) return;
    }

  if (!gesture->active || gesture->window != window->window_id ||
      gesture->direction != direction) return;
  if (phase <= 2) WLNavigationUpdate(gesture, distance);
  if (phase == 2) WLNavigationEnd(gesture, distance >= LMNavigationDistance);
}

static void
beside_ignore_result(void *data, struct lumen_beside_v1 *binding, uint32_t accepted)
{
  // This binding never issues split requests.
}

const struct lumen_beside_v1_listener WLScreenNavigationListener = {
  .result = beside_ignore_result,
  .navigation = beside_navigation
};

static void
beside_bind(WaylandConfig *config, struct wl_registry *registry,
            uint32_t name, uint32_t version)
{
  config->beside_name = name;
  if (version < LUMEN_BESIDE_V1_NAVIGATION_SINCE_VERSION) return;
  config->beside_navigation = wl_registry_bind(registry, name,
    &lumen_beside_v1_interface, LUMEN_BESIDE_V1_NAVIGATION_SINCE_VERSION);
  if (config->beside_navigation)
    lumen_beside_v1_add_listener(config->beside_navigation,
                                 &WLScreenNavigationListener, config);
}

static int
beside_minimum(CGFloat size)
{
  return size >= 0 && size <= INT32_MAX ? (int)ceil(size) : -1;
}

@implementation WaylandServer (LMBeside)
- (BOOL)lumenSplitWindow:(int)source withWindow:(int)target
           sourceMinimum:(NSSize)sourceMinimum targetMinimum:(NSSize)targetMinimum
             rightToLeft:(BOOL)rtl
{
  if (!getenv("LUMEN_DESKTOP") || !wlconfig->beside_name) return NO;

  if (target)
    {
      /* orderwindow: creates a role. Its first buffer can only be attached
       * after the compositor's initial (idle) configure. Finish that exchange
       * before asking labwc to measure both mapped decorations. */
      NSWindow *window = GSWindowWithNumber(target);
      [window displayIfNeeded];
      [window flushWindowIfNeeded];
      int i;
      for (i = 0; i < 2; ++i)
        {
          struct window *to = get_window_with_id(wlconfig, target);
          if (!to || !to->toplevel) return NO;
          if (to->configured) break;
          if (wl_display_roundtrip(wlconfig->display) < 0) return NO;
        }
    }

  struct window *from = get_window_with_id(wlconfig, source);
  struct window *to = target ? get_window_with_id(wlconfig, target) : NULL;
  if (!wlconfig->beside_name || !from || !from->toplevel ||
      (target && (!to || !to->toplevel || !to->configured))) return NO;

  /* One binding per invocation keeps replies independent across nested
   * AppKit dispatch. Only the compositor determines placement and focus. */
  struct lumen_beside_v1 *request = wl_registry_bind(wlconfig->registry,
    wlconfig->beside_name, &lumen_beside_v1_interface, 1);
  if (!request) return NO;
  static const struct lumen_beside_v1_listener listener = { .result = beside_result };
  BOOL accepted = NO;
  lumen_beside_v1_add_listener(request, &listener, &accepted);
  lumen_beside_v1_split(request, from->surface, to ? to->surface : NULL,
    beside_minimum(sourceMinimum.width), beside_minimum(sourceMinimum.height),
    beside_minimum(targetMinimum.width), beside_minimum(targetMinimum.height), rtl);
  int result = wl_display_roundtrip(wlconfig->display);
  lumen_beside_v1_destroy(request);
  return result >= 0 && accepted;
}
@end
