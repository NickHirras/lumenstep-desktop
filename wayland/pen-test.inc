// SPDX-License-Identifier: GPL-2.0-or-later
// Extend touch-test's compositor with a tablet, a pen and the other end of
// the pen. Use the generated server protocol so this covers wire dispatch.
#include <linux/input-event-codes.h>

static struct wl_resource *tablet, *pen, *eraser;
static int penResources;
static int cursorRequests;
static uint32_t cursorSerial;
static struct wl_resource *cursorTool, *cursorSurface;

static void setPenCursor(struct wl_client *client, struct wl_resource *tool, uint32_t serial,
                         struct wl_resource *surface, int32_t x, int32_t y)
{
  assert(!surface || surface != serverSurface);
  cursorRequests++;
  cursorSerial = serial;
  cursorTool = tool;
  cursorSurface = surface;
}

static void penGone(struct wl_resource *r) { penResources--; }
static struct wl_resource *penResource(struct wl_client *client,
                                       const struct wl_interface *iface,
                                       uint32_t id, const void *calls)
{
  struct wl_resource *resource = wl_resource_create(client, iface, 1, id);
  assert(resource);
  wl_resource_set_implementation(resource, calls, NULL, penGone);
  penResources++;
  return resource;
}

static struct wl_resource *sendTool(struct wl_client *client, struct wl_resource *seat,
                                    uint32_t type)
{
  static const struct zwp_tablet_tool_v2_interface calls = {
    .set_cursor = setPenCursor, .destroy = release
  };
  struct wl_resource *tool = penResource(client, &zwp_tablet_tool_v2_interface, 0, &calls);
  zwp_tablet_seat_v2_send_tool_added(seat, tool);
  zwp_tablet_tool_v2_send_type(tool, type);
  if (type == ZWP_TABLET_TOOL_V2_TYPE_PEN)
    zwp_tablet_tool_v2_send_capability(tool, ZWP_TABLET_TOOL_V2_CAPABILITY_PRESSURE);
  zwp_tablet_tool_v2_send_done(tool);
  return tool;
}

static void getTablet(struct wl_client *client, struct wl_resource *manager, uint32_t id,
                      struct wl_resource *seat)
{
  assert(seat == serverSeat);
  static const struct zwp_tablet_seat_v2_interface seatAPI = { .destroy = release };
  static const struct zwp_tablet_v2_interface tabletAPI = { .destroy = release };
  struct wl_resource *ts = penResource(client, &zwp_tablet_seat_v2_interface, id, &seatAPI);
  tablet = penResource(client, &zwp_tablet_v2_interface, 0, &tabletAPI);
  zwp_tablet_seat_v2_send_tablet_added(ts, tablet);
  zwp_tablet_v2_send_name(tablet, "Test digitizer");
  zwp_tablet_v2_send_done(tablet);
  pen = sendTool(client, ts, ZWP_TABLET_TOOL_V2_TYPE_PEN);
  eraser = sendTool(client, ts, ZWP_TABLET_TOOL_V2_TYPE_ERASER);
}

static void bindPenManager(struct wl_client *client, void *data, uint32_t version, uint32_t id)
{
  static const struct zwp_tablet_manager_v2_interface calls = {
    .get_tablet_seat = getTablet, .destroy = release
  };
  penResource(client, &zwp_tablet_manager_v2_interface, id, &calls);
}

static void penSettings(const char *json)
{
  // Replaced whole, as the desktop writes it.
  char path[600], next[sizeof(path) + sizeof(".new") - 1];
  snprintf(path, sizeof(path), "%s/lumen-stylus-settings.json", getenv("LUMEN_RUN"));
  snprintf(next, sizeof(next), "%s.new", path);
  FILE *file = fopen(next, "w");
  assert(file && fputs(json, file) >= 0 && !fclose(file) && !rename(next, path));
}

@interface PenCanvas : NSView
@end
static BOOL canvasCursor = YES;
@implementation PenCanvas
- (BOOL)isFlipped { return YES; }
- (BOOL)lumenAcceptsPen { return YES; }
- (BOOL)lumenDrawsPenCursor { return canvasCursor; }
- (void)lumenPen:(NSString *)phase point:(NSPoint)pt pressure:(CGFloat)p
            tilt:(NSPoint)tilt eraser:(BOOL)e time:(NSTimeInterval)t {
  [multiEvents addObject:[NSString stringWithFormat:@"%@:%d:%.1f,%.1f:%.3f:%.0f,%.0f:%.3f",
    phase, e, pt.x, pt.y, p, tilt.x, tilt.y, t]];
}
- (void)lumenPenButton:(NSInteger)button pressed:(BOOL)pressed point:(NSPoint)pt {
  [multiEvents addObject:[NSString stringWithFormat:@"button:%ld:%d",(long)button,pressed]];
}
- (void)lumenPenSideButton:(NSInteger)button pressed:(BOOL)pressed {
  [multiEvents addObject:[NSString stringWithFormat:@"side:%ld:%d",(long)button,pressed]];
}
- (BOOL)lumenAcceptsMultiTouch { return YES; }
- (void)lumenTouchDown:(int)tid point:(NSPoint)pt time:(NSTimeInterval)t {
  [multiEvents addObject:[NSString stringWithFormat:@"finger:%d:%.0f,%.0f", tid, pt.x, pt.y]];
}
- (void)lumenTouchMoved:(int)tid point:(NSPoint)pt time:(NSTimeInterval)t {
  [multiEvents addObject:@"moved"];
}
- (void)lumenTouchUp:(int)tid point:(NSPoint)pt time:(NSTimeInterval)t {
  [multiEvents addObject:@"lifted"];
}
- (void)lumenTouchCancelled { [multiEvents addObject:@"forgot"]; }
@end

static void receivePen(WaylandConfig *cfg)
{
  wl_display_flush_clients(server);
  assert(wl_display_dispatch(cfg->display) >= 0);
}

static void testPen(WaylandConfig *cfg, struct window *win, struct wl_surface *surface)
{
  unsetenv("LUMEN_PEN");
  WLPenConnect(cfg);
  assert(!cfg->tablet_seat);
  assert(!setenv("LUMEN_PEN", "1", 1));
  WLPenConnect(cfg);
  WLPenConnect(cfg);
  assert(cfg->tablet_seat);
  serve(cfg);
  receivePen(cfg);
  // The manager must stay bound after get_tablet_seat for wlroots hotplug.
  assert(penResources == 5 && serverSurface && tablet && pen && eraser);
  cfg->cursor_theme = wl_cursor_theme_load(NULL, 24, cfg->shm);
  assert(cfg->cursor_theme);
  // A mouse already focused on this window has an unrelated image and enter serial.
  struct wl_cursor_image image = { .hotspot_x = 3, .hotspot_y = 6 };
  struct cursor mouse = { .image = &image };
  cfg->cursor = &mouse;
  cfg->cursor_surface = wl_compositor_create_surface(cfg->compositor);
  mouseSurfaceID = wl_proxy_get_id((struct wl_proxy *)cfg->cursor_surface);
  cfg->pointer.wlpointer = wl_seat_get_pointer(cfg->seat);
  cfg->pointer.focus = win;
  cfg->pointer.enter_serial = 90;

  useScrollWin = YES;
  NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 400, 300)];
  PenCanvas *canvas = [[PenCanvas alloc] initWithFrame:NSMakeRect(40, 50, 180, 170)];
  [root addSubview:canvas];
  scrollWin = [[FakeScrollWin alloc] initWithScrollView:(id)root];
  [mouseEvents removeAllObjects];
  [multiEvents removeAllObjects];

  // Retain a nested view across drags outside it. Converting to its flipped
  // local coordinates happens once, for fingers only.
  touch_listener.down(cfg, NULL, 100, 200, surface, 1, wl_fixed_from_int(60), wl_fixed_from_int(110));
  touch_listener.motion(cfg, NULL, 205, 1, wl_fixed_from_int(370), wl_fixed_from_int(110));
  touch_listener.up(cfg, NULL, 101, 210, 1);
  assert([multiEvents count] == 3);
  assert([[multiEvents objectAtIndex:0] isEqual:@"finger:1:20,30"]);
  assert([[multiEvents objectAtIndex:1] isEqual:@"moved"]);
  assert([[multiEvents lastObject] isEqual:@"lifted"]);
  [multiEvents removeAllObjects];

  zwp_tablet_tool_v2_send_proximity_in(pen, 1, tablet, serverSurface);
  zwp_tablet_tool_v2_send_motion(pen, wl_fixed_from_double(60.5), wl_fixed_from_int(110));
  zwp_tablet_tool_v2_send_frame(pen, 1000);
  zwp_tablet_tool_v2_send_down(pen, 2);
  zwp_tablet_tool_v2_send_pressure(pen, 32768);
  zwp_tablet_tool_v2_send_tilt(pen, wl_fixed_from_int(-15), wl_fixed_from_int(20));
  receivePen(cfg);
  assert([multiEvents count] == 2 && [[multiEvents firstObject] hasPrefix:@"enter:"]);
  assert([[multiEvents lastObject] hasPrefix:@"hover:"]);
  serve(cfg);
  assert(cursorRequests == 1 && cursorTool == pen && cursorSerial == 1 && !cursorSurface);
  touch_listener.down(cfg, NULL, 105, 1002, surface, 3, wl_fixed_from_int(80), wl_fixed_from_int(120));
  zwp_tablet_tool_v2_send_frame(pen, 1004);
  zwp_tablet_tool_v2_send_motion(pen, wl_fixed_from_int(340), wl_fixed_from_int(150));
  zwp_tablet_tool_v2_send_pressure(pen, 65535);
  zwp_tablet_tool_v2_send_frame(pen, 1008);
  zwp_tablet_tool_v2_send_button(pen, 3, BTN_STYLUS, ZWP_TABLET_TOOL_V2_BUTTON_STATE_PRESSED);
  zwp_tablet_tool_v2_send_frame(pen, 1010);
  receivePen(cfg);
  serve(cfg);
  assert(cursorRequests == 1); // Captured across the edge, still hidden.
  zwp_tablet_tool_v2_send_up(pen);
  zwp_tablet_tool_v2_send_frame(pen, 1012);
  receivePen(cfg);
  serve(cfg);
  // Lift over a control restores its arrow without a further motion. Use
  // proximity_in, even after down and button both delivered newer serials.
  assert(cursorRequests == 2 && cursorTool == pen && cursorSerial == 1 && cursorSurface);
  assert(cursorCommits == 1 && cursorSurfaces == 2 && !mouseRestores);
  assert(wl_resource_get_id(cursorSurface) != mouseSurfaceID);
  zwp_tablet_tool_v2_send_proximity_out(pen);
  zwp_tablet_tool_v2_send_frame(pen, 1016);
  receivePen(cfg);
  serve(cfg);
  assert(mouseRestores == 1);
  touch_listener.up(cfg, NULL, 106, 1017, 3);
  assert([multiEvents count] == 8 && ![mouseEvents count]);
  assert([[multiEvents objectAtIndex:2] isEqual:@"down:0:60.5,190.0:0.500:-15,20:1.004"]);
  assert([[multiEvents objectAtIndex:3] isEqual:@"move:0:340.0,150.0:1.000:-15,20:1.008"]);
  // A middle click, which the upper button is and which erases, as nothing was chosen.
  assert([[multiEvents objectAtIndex:4] isEqual:@"side:2:1"]);
  assert([[multiEvents objectAtIndex:5] isEqual:@"button:2:1"]);
  assert([[multiEvents objectAtIndex:6] hasPrefix:@"up:0:340.0,150.0:0.000"]);
  assert([[multiEvents lastObject] hasPrefix:@"leave:"]);

  // An eraser with no pressure axis, pulled out during contact.
  zwp_tablet_tool_v2_send_proximity_in(eraser, 4, tablet, serverSurface);
  zwp_tablet_tool_v2_send_down(eraser, 5);
  zwp_tablet_tool_v2_send_motion(eraser, wl_fixed_from_int(80), wl_fixed_from_int(130));
  zwp_tablet_tool_v2_send_frame(eraser, 2000);
  zwp_tablet_tool_v2_send_removed(eraser);
  receivePen(cfg);
  serve(cfg);
  assert(cursorRequests == 3 && cursorSerial == 4 && !cursorSurface && mouseRestores == 2);
  assert([[multiEvents objectAtIndex:9] isEqual:@"down:1:80.0,170.0:1.000:0,0:2.000"]);
  assert([[multiEvents lastObject] hasPrefix:@"cancel:1:"]);
  assert(![mouseEvents count]);

  // The same tool on a regular control has exactly one ordinary click.
  zwp_tablet_tool_v2_send_proximity_in(pen, 6, tablet, serverSurface);
  zwp_tablet_tool_v2_send_motion(pen, wl_fixed_from_int(20), wl_fixed_from_int(50));
  zwp_tablet_tool_v2_send_down(pen, 7);
  zwp_tablet_tool_v2_send_frame(pen, 3010);
  zwp_tablet_tool_v2_send_up(pen);
  zwp_tablet_tool_v2_send_frame(pen, 3020);
  receivePen(cfg);
  serve(cfg);
  assert(cursorRequests == 4 && cursorSerial == 6 && cursorSurface);
  assert(cursorCommits == 2 && cursorSurfaces == 2);
  assert([mouseEvents count] == 2);
  assert([[mouseEvents firstObject] isEqual:@"1:1:20,250"]);
  assert([[mouseEvents lastObject] isEqual:@"2:1:20,250"]);

  // Proximity cancels a whole resting hand once. Unmapping then cancels the pen.
  touch_listener.down(cfg, NULL, 108, 3100, surface, 1, wl_fixed_from_int(60), wl_fixed_from_int(110));
  touch_listener.down(cfg, NULL, 109, 3100, surface, 2, wl_fixed_from_int(70), wl_fixed_from_int(110));
  zwp_tablet_tool_v2_send_motion(pen, wl_fixed_from_int(80), wl_fixed_from_int(120));
  zwp_tablet_tool_v2_send_down(pen, 8);
  zwp_tablet_tool_v2_send_frame(pen, 3104);
  receivePen(cfg);
  serve(cfg);
  assert(cursorRequests == 5 && cursorSerial == 6 && !cursorSurface);
  assert([[multiEvents lastObject] hasPrefix:@"down:0:"]);
  assert([[multiEvents objectAtIndex:[multiEvents count]-3] isEqual:@"forgot"]);
  [multiEvents removeAllObjects];
  WLTouchForgetWindow(cfg, win);
  WLPenForgetWindow(cfg, win);
  zwp_tablet_tool_v2_send_up(pen);
  zwp_tablet_tool_v2_send_proximity_out(pen);
  zwp_tablet_tool_v2_send_frame(pen, 3110);
  receivePen(cfg);
  assert([multiEvents count] == 1);
  assert([[multiEvents lastObject] hasPrefix:@"cancel:0:"]);

  // A view can accept the pen and keep the system arrow. Recheck on hover
  // when it starts drawing its own preview, then cross a control and return.
  canvasCursor = NO;
  zwp_tablet_tool_v2_send_proximity_in(pen, 9, tablet, serverSurface);
  zwp_tablet_tool_v2_send_motion(pen, wl_fixed_from_int(80), wl_fixed_from_int(120));
  zwp_tablet_tool_v2_send_frame(pen, 3200);
  receivePen(cfg);
  serve(cfg);
  assert(cursorRequests == 6 && cursorSerial == 9 && cursorSurface && mouseRestores == 3);
  canvasCursor = YES;
  for (int i = 0; i < 3; i++) {
    zwp_tablet_tool_v2_send_motion(pen, wl_fixed_from_int(i == 1 ? 20 : 80), wl_fixed_from_int(120));
    zwp_tablet_tool_v2_send_frame(pen, 3210 + i);
    receivePen(cfg);
    serve(cfg);
    assert(cursorRequests == 7 + i && cursorSerial == 9 && !!cursorSurface == (i == 1));
  }
  assert(cursorCommits == 4 && cursorSurfaces == 2 && [mouseEvents count] == 2);
  // The compositor sends what a side button is set to, never which it was:
  // BTN_STYLUS2 for a secondary click, which selects, and BTN_STYLUS for a
  // middle one, which erases. The view hears the tool, and which buttons the
  // account set to that click. A choice made a moment after another counts
  // at the next press, and what is let go is what was pressed.
  [multiEvents removeAllObjects];
  assert(getenv("LUMEN_RUN"));
  struct { const char *settings; uint32_t code, state; NSString *heard; } presses[] = {
    { "{\"button1\": \"disabled\", \"button2\": \"select\"}", BTN_STYLUS2, 1, @"side:2:1 button:1:1" },
    { NULL, BTN_STYLUS2, 0, @"side:2:0 button:1:0" },
    { "{\"button1\": \"erase\", \"button2\": \"middle\"}", BTN_STYLUS, 1, @"side:1:1 side:2:1 button:2:1" },
    { "{\"button1\": \"middle\", \"button2\": \"disabled\"}", BTN_STYLUS, 0, @"side:1:0 side:2:0 button:2:0" },
    { NULL, BTN_STYLUS, 1, @"side:1:1" },
    { NULL, BTN_STYLUS, 0, @"side:1:0" },
    { "{\"button1\": \"select\", \"button2\": \"select\"}", BTN_STYLUS2, 1, @"side:1:1 side:2:1 button:1:1" },
    { NULL, BTN_STYLUS, 1, @"button:2:1" },
  };
  for (unsigned i = 0; i < sizeof(presses) / sizeof(*presses); i++) {
    if (presses[i].settings) penSettings(presses[i].settings);
    zwp_tablet_tool_v2_send_button(pen, 20 + i, presses[i].code, presses[i].state);
    zwp_tablet_tool_v2_send_frame(pen, 3300 + i);
    receivePen(cfg);
    assert([[multiEvents componentsJoinedByString:@" "] isEqual:presses[i].heard]);
    [multiEvents removeAllObjects];
  }
  char settings[600];
  snprintf(settings, sizeof(settings), "%s/lumen-stylus-settings.json", getenv("LUMEN_RUN"));
  unlink(settings);
  cfg->pointer.focus = NULL; // A departed mouse must not be brought back.
  WLPenDisconnect(cfg);
  wl_surface_destroy(cfg->cursor_surface);
  wl_pointer_release(cfg->pointer.wlpointer);
  cfg->cursor = NULL;
  cfg->cursor_surface = NULL;
  cfg->pointer.wlpointer = NULL;
  wl_cursor_theme_destroy(cfg->cursor_theme);
  cfg->cursor_theme = NULL;
  serve(cfg);
  assert(!penResources && !cursorSurfaces && mouseRestores == 3);
  [canvas release];
  [root release];
  puts("Wayland pen pressure, tilt, eraser, button, side buttons as set, hover cursor, mouse restoration, nested touch, cancellation and single-click fallback passed");
}
