// SPDX-License-Identifier: LGPL-2.1-or-later
// Request compositor shortcut inhibition for a focused toplevel (for example,
// a virtual machine guest screen) via keyboard-shortcuts-inhibit-unstable-v1.
#include "shortcuts-inhibit-client.h"
#include "shortcuts-inhibit-code.c"

static void
lm_shortcuts_inhibit_active(void *data,
                            struct zwp_keyboard_shortcuts_inhibitor_v1 *inhibitor)
{
  struct window *window = data;
  if (window && window->shortcutsInhibitor == inhibitor)
    window->shortcutsInhibited = YES;
}

static void
lm_shortcuts_inhibit_inactive(void *data,
                              struct zwp_keyboard_shortcuts_inhibitor_v1 *inhibitor)
{
  struct window *window = data;
  if (window && window->shortcutsInhibitor == inhibitor)
    window->shortcutsInhibited = NO;
}

static const struct zwp_keyboard_shortcuts_inhibitor_v1_listener
lm_shortcuts_inhibit_listener = {
  .active = lm_shortcuts_inhibit_active,
  .inactive = lm_shortcuts_inhibit_inactive,
};

static void
lm_clear_shortcuts_inhibitor(struct window *window)
{
  if (!window) return;
  if (window->shortcutsInhibitor)
    {
      zwp_keyboard_shortcuts_inhibitor_v1_destroy(window->shortcutsInhibitor);
      window->shortcutsInhibitor = NULL;
    }
  window->shortcutsInhibited = NO;
}

@implementation WaylandServer (LMShortcutsInhibit)
- (BOOL)setToplevel:(int)win inhibitsShortcuts:(BOOL)flag
{
  if (!wlconfig) return NO;
  struct window *window = get_window_with_id(wlconfig, win);
  if (!window) return NO;
  if (!flag)
    {
      lm_clear_shortcuts_inhibitor(window);
      if (wlconfig->display) wl_display_flush(wlconfig->display);
      return YES;
    }
  if (!wlconfig->shortcutsInhibitManager || !wlconfig->seat ||
      !window->surface || !window->toplevel)
    return NO;
  if (!window->shortcutsInhibitor)
    {
      window->shortcutsInhibitor =
        zwp_keyboard_shortcuts_inhibit_manager_v1_inhibit_shortcuts(
          wlconfig->shortcutsInhibitManager, window->surface, wlconfig->seat);
      if (!window->shortcutsInhibitor) return NO;
      zwp_keyboard_shortcuts_inhibitor_v1_add_listener(
        window->shortcutsInhibitor, &lm_shortcuts_inhibit_listener, window);
      if (wlconfig->display) wl_display_flush(wlconfig->display);
    }
  return YES;
}

- (BOOL)isToplevelInhibitingShortcuts:(int)win
{
  if (!wlconfig) return NO;
  struct window *window = get_window_with_id(wlconfig, win);
  return window && window->shortcutsInhibitor != NULL;
}
@end
