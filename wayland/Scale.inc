// SPDX-License-Identifier: LGPL-2.1-or-later
// The scale a window is drawn at.
//
// A window's buffer has as many pixels to a unit as the densest screen that
// shows it, so its text is as sharp as the screen. A screen at a fraction such
// as 1.5 advertises the next whole number, and the compositor makes the
// picture smaller. AppKit draws in the same units at any scale.
//
// A new window starts at the scale of the densest screen there is, since
// AppKit draws it before the compositor says where it is. Shell layers are
// given their scale by the shell (DesktopLayers.inc), and a picture drawn off
// screen keeps one pixel to a unit.

/* Keep a large window's buffer within what a compositor takes. */
static int
WLLimitScale(int scale, double width, double height)
{
  scale = MAX(1, MIN(4, scale));
  while (scale > 1 && (width * scale > 16384 || height * scale > 16384 ||
                       width * height * scale * scale > 40000000))
    scale--;
  return scale;
}

static int
WLStartScale(WaylandConfig *config, double width, double height)
{
  // A buffer's scale is said with wl_surface 3.
  if (!config->compositor || wl_proxy_get_version((struct wl_proxy *)config->compositor) < 3)
    return 1;
  int scale = 1;
  struct output *output;
  wl_list_for_each(output, &config->output_list, link)
    if (output->output && output->scale > scale) scale = output->scale;
  return WLLimitScale(scale, width, height);
}

/* The scale for the screens that show a window, or 0 when none does. */
static int
WLShownScale(struct window *window)
{
  int i, scale = 0;
  for (i = 0; i < window->on_count; i++) scale = MAX(scale, window->on[i]->scale);
  if (!scale || !window->surface || wl_surface_get_version(window->surface) < 3) return 0;
  return WLLimitScale(scale, window->width, window->height);
}

@interface WaylandServer (Scale)
- (void)lumenSetScale:(int)scale forWindow:(struct window *)window;
- (void)lumenRescale:(NSNumber *)number;
@end

static void
WLRescaleSoon(struct window *window)
{
  int scale = WLShownScale(window);
  if (window->layer_surface || window->rescale_asked || !scale || scale == window->scale) return;
  window->rescale_asked = YES;
  [window->instance performSelector:@selector(lumenRescale:)
                         withObject:[NSNumber numberWithInt:window->window_id]
                         afterDelay:0
                            inModes:[NSArray arrayWithObjects:NSDefaultRunLoopMode,
                                      NSModalPanelRunLoopMode, NSEventTrackingRunLoopMode, nil]];
}

static void
WLOutputEntered(struct window *window, struct wl_output *proxy)
{
  struct output *output;
  int i;
  wl_list_for_each(output, &window->wlconfig->output_list, link)
    {
      if (output->output != proxy) continue;
      for (i = 0; i < window->on_count; i++)
        if (window->on[i] == output) return;
      if (window->on_count < (int)(sizeof(window->on) / sizeof(window->on[0])))
        window->on[window->on_count++] = output;
      WLRescaleSoon(window);
      return;
    }
}

static void
WLOutputLeft(struct window *window, struct wl_output *proxy)
{
  int i;
  for (i = 0; i < window->on_count; i++)
    if (window->on[i]->output == proxy)
      {
        window->on[i] = window->on[--window->on_count];
        WLRescaleSoon(window);
        return;
      }
}

/* A screen was given another scale, or went away. */
void
WLRescaleAll(WaylandConfig *config)
{
  struct window *window;
  wl_list_for_each(window, &config->window_list, link)
    {
      int i;
      for (i = 0; i < window->on_count; i++)
        if (!window->on[i]->output) window->on[i--] = window->on[--window->on_count];
      WLRescaleSoon(window);
    }
}

static void
scaleSurfaceEnter(void *data, struct wl_surface *surface, struct wl_output *output)
{
  WLOutputEntered(data, output);
}

static void
scaleSurfaceLeave(void *data, struct wl_surface *surface, struct wl_output *output)
{
  WLOutputLeft(data, output);
}

/* For a menu or another popup. A toplevel also counts its screens. */
static const struct wl_surface_listener scaleSurfaceListener = {
  .enter = scaleSurfaceEnter, .leave = scaleSurfaceLeave
};

@implementation WaylandServer (Scale)

/* Give a window an image at another scale. Its views are marked for drawing
   and whoever asked decides when. */
- (void)lumenSetScale:(int)scale forWindow:(struct window *)window
{
  if (scale == window->scale) return;
  window->scale = scale;
  NSWindow *appWindow = GSWindowWithNumber(window->window_id);
  NSGraphicsContext *context = [appWindow graphicsContext];
  // Without an image yet, the first one is made at this scale.
  if (!window->wcs || !context) return;
  [self setWindowdevice:window->window_id forContext:context];
  [context GSReplaceGState:[appWindow gState]];
  [[[appWindow contentView] superview] setNeedsDisplay:YES];
}

- (void)lumenRescale:(NSNumber *)number
{
  struct window *window = get_window_with_id(wlconfig, [number intValue]);
  if (!window || window->terminated) return;
  window->rescale_asked = NO;
  int scale = WLShownScale(window);
  if (window->layer_surface || !scale || scale == window->scale) return;
  [self lumenSetScale:scale forWindow:window];
  [GSWindowWithNumber(window->window_id) display];
}

@end
