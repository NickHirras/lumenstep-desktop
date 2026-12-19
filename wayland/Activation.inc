// SPDX-License-Identifier: LGPL-2.1-or-later
#include "activation-client.h"
#include "activation-code.c"

static void
lm_consume_startup_activation(WaylandConfig *cfg, struct window *window)
{
  static BOOL consumed = NO;
  if (consumed || !cfg || !window || !window->surface || !window->toplevel)
    return;
  consumed = YES;
  const char *env = getenv("XDG_ACTIVATION_TOKEN");
  if (!env || !*env)
    return;
  char *copy = strdup(env);
  unsetenv("XDG_ACTIVATION_TOKEN");
  if (!copy)
    return;
  if (cfg->activation)
    {
      xdg_activation_v1_activate(cfg->activation, copy, window->surface);
      wl_display_flush(cfg->display);
    }
  free(copy);
}

@implementation WaylandServer (LMActivation)
- (BOOL)activateWindow:(int)win token:(NSString *)token
{
  if (!wlconfig || !wlconfig->activation || ![token length])
    return NO;
  struct window *window = get_window_with_id(wlconfig, win);
  if (!window || !window->surface || !window->toplevel)
    return NO;
  xdg_activation_v1_activate(wlconfig->activation, [token UTF8String], window->surface);
  wl_display_flush(wlconfig->display);
  return YES;
}
@end
