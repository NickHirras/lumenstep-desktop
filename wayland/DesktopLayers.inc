// SPDX-License-Identifier: LGPL-2.1-or-later
// Explicit layer roles for borderless desktop windows. Ordinary applications
// continue through createSurfaceShell: and the stock layer listener.
@interface NSWindow (DesktopLayer)
- (void)layerConfigured:(NSSize)size;
- (void)layerClosed;
- (void)layerEnteredOutput:(NSString *)name;
@end

static void desktopConfigure(void *data, struct zwlr_layer_surface_v1 *role,
                             uint32_t serial, uint32_t width, uint32_t height)
{
  struct window *window = data;
  zwlr_layer_surface_v1_ack_configure(role, serial);
  window->configured = YES;
  NSWindow *panel = GSWindowWithNumber(window->window_id);
  [panel layerConfigured:NSMakeSize(width ?: window->width, height ?: window->height)];
  if (window->buffer_needs_attach && !window->resize_pending)
    [window->instance flushwindowrect:NSMakeRect(0, 0, window->width, window->height)
                                    :window->window_id];
}

static void desktopClosed(void *data, struct zwlr_layer_surface_v1 *role)
{
  struct window *window = data;
  window->configured = NO;
  [GSWindowWithNumber(window->window_id) layerClosed];
}

static const struct zwlr_layer_surface_v1_listener desktopListener = {
  .configure = desktopConfigure, .closed = desktopClosed
};

// For roles without an explicit connector, labwc chooses the output.
// The first enter may arrive after the first configure and buffer attach.
static void desktopEnter(void *data, struct wl_surface *surface, struct wl_output *proxy)
{
  struct window *window = data;
  struct output *output;
  wl_list_for_each(output, &window->wlconfig->output_list, link)
    if (output->output == proxy && output->connector)
      {
        window->output = output;
        [GSWindowWithNumber(window->window_id) layerEnteredOutput:
          [NSString stringWithUTF8String:output->connector]];
        break;
      }
}

static void desktopLeave(void *data, struct wl_surface *surface, struct wl_output *proxy) {}

static const struct wl_surface_listener desktopSurfaceListener = {
  .enter = desktopEnter, .leave = desktopLeave
};

@implementation WaylandServer (DesktopLayers)
- (NSArray *)desktopOutputs
{
  if (!wlconfig->layer_shell) return nil;
  NSMutableArray *names = [NSMutableArray array];
  struct output *output;
  wl_list_for_each(output, &wlconfig->output_list, link)
    if (output->connector && output->output)
      [names addObject:[NSString stringWithUTF8String:output->connector]];
  return names;
}

// One integer scale per layer, chosen before AppKit sets up the Cairo
// surface. Fractional outputs advertise the ceiling via wl_output.scale.
// Limit extra pixels on large canvases and older wl_surface versions.
- (int)desktopBufferScaleForWindow:(int)win size:(NSSize)size
{
  struct window *window = get_window_with_id(wlconfig, win);
  if (!window || !window->layer_surface || !window->surface) return 1;
  int scale = wl_surface_get_version(window->surface) >= 3
    ? MAX(1, MIN(4, window->output->scale)) : 1;
  while (scale > 1 && (size.width * scale > 16384 || size.height * scale > 16384 ||
                       size.width * size.height * scale * scale > 40000000))
    scale--;
  window->desktop_scale = scale;
  return scale;
}

// Passive layers never request keyboard focus. Menus and search grab it
// only while open. The small unresponsive-app prompt takes focus on click.
- (void)desktopKeyboard:(unsigned)mode forWindow:(int)win top:(int)top left:(int)left
{
  struct window *window = get_window_with_id(wlconfig, win);
  if (!window || !window->layer_surface) return;
  struct zwlr_layer_surface_v1 *role = window->layer_surface;
  if (top >= 0) zwlr_layer_surface_v1_set_margin(role, top, 0, 0, left);
  if (mode == 2 && zwlr_layer_surface_v1_get_version(role) < 4) mode = 0;
  zwlr_layer_surface_v1_set_keyboard_interactivity(role, mode);
  wl_surface_commit(window->surface);
  wl_display_flush(wlconfig->display);
}

- (void)setDesktopMarginTop:(int)top right:(int)right bottom:(int)bottom left:(int)left
                       zone:(int)zone forWindow:(int)win
{
  struct window *window = get_window_with_id(wlconfig, win);
  if (!window || !window->layer_surface) return;
  struct zwlr_layer_surface_v1 *role = window->layer_surface;
  zwlr_layer_surface_v1_set_margin(role, top, right, bottom, left);
  if (zone >= -1) zwlr_layer_surface_v1_set_exclusive_zone(role, zone);
  wl_surface_commit(window->surface);
  wl_display_flush(wlconfig->display);
}

// Assign the role before orderFront: so the surface can never be an xdg
// toplevel. The layer and anchor values are the layer-shell protocol enums.
- (BOOL)setDesktopLayer:(unsigned)layer forWindow:(int)win output:(NSString *)name
              namespace:(NSString *)space anchors:(unsigned)anchors
                   size:(NSSize)size zone:(int)zone bottom:(int)margin
           clickThrough:(BOOL)pass
{
  struct window *window = get_window_with_id(wlconfig, win);
  struct output *output;
  if (!window || !wlconfig->layer_shell || window->layer_surface ||
      window->xdg_surface || ![GSWindowWithNumber(win) respondsToSelector:@selector(layerConfigured:)])
    return NO;
  wl_list_for_each(output, &wlconfig->output_list, link)
    {
      if (!output->output || !output->connector || (name && strcmp(output->connector, [name UTF8String])))
        continue;
      window->output = output;
      if (window->surface) wl_surface_destroy(window->surface);
      window->surface = wl_compositor_create_surface(wlconfig->compositor);
      if (name)
        wl_surface_set_user_data(window->surface, window);
      else
        wl_surface_add_listener(window->surface, &desktopSurfaceListener, window);
      struct zwlr_layer_surface_v1 *role = zwlr_layer_shell_v1_get_layer_surface(
        wlconfig->layer_shell, window->surface, name ? output->output : NULL, layer, [space UTF8String]);
      window->layer_surface = role;
      zwlr_layer_surface_v1_add_listener(role, &desktopListener, window);
      zwlr_layer_surface_v1_set_anchor(role, anchors);
      zwlr_layer_surface_v1_set_size(role, size.width, size.height);
      zwlr_layer_surface_v1_set_exclusive_zone(role, zone);
      zwlr_layer_surface_v1_set_margin(role, 0, 0, margin, 0);
      if (pass)
        {
          struct wl_region *empty = wl_compositor_create_region(wlconfig->compositor);
          wl_surface_set_input_region(window->surface, empty);
          wl_region_destroy(empty);
        }
      wl_surface_commit(window->surface);
      wl_display_flush(wlconfig->display);
      return YES;
    }
  return NO;
}
@end
