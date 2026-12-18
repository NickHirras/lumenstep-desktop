// SPDX-License-Identifier: LGPL-2.1-or-later
#include "beside-client.h"
#include "beside-code.c"
#include <math.h>

static void
beside_result(void *data, struct lumen_beside_v1 *request, uint32_t accepted)
{
  *(BOOL *)data = accepted != 0;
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
  if (!wlconfig->beside_name) return NO;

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
