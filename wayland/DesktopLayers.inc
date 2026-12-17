// SPDX-License-Identifier: LGPL-2.1-or-later
// Explicit layer roles for borderless desktop windows. Ordinary applications
// continue through createSurfaceShell: and the stock layer listener.
@interface NSWindow (DesktopLayer)
- (void)layerConfigured:(NSSize)size;
- (void)layerClosed;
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
      wl_surface_set_user_data(window->surface, window);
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
