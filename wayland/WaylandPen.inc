// SPDX-License-Identifier: LGPL-2.1-or-later
// A tablet-v2 frame is one hardware sample. Keep contact, position and
// axes together even when the compositor delivers them in a different order.
#include <math.h>
#include "tablet-client.h"
#include "tablet-code.c"

@interface NSView (LumenPenInput)
- (BOOL)lumenAcceptsPen;
- (BOOL)lumenDrawsPenCursor;
- (void)lumenPen:(NSString *)phase point:(NSPoint)windowPoint pressure:(CGFloat)pressure
            tilt:(NSPoint)tilt eraser:(BOOL)eraser time:(NSTimeInterval)time;
- (void)lumenPenButton:(NSInteger)button pressed:(BOOL)pressed point:(NSPoint)point;
- (void)lumenPenSideButton:(NSInteger)button pressed:(BOOL)pressed;
@end

struct pen_tablet {
  struct wl_list link;
  WaylandConfig *cfg;
  struct zwp_tablet_v2 *tablet;
};

struct pen_tool {
  struct wl_list link;
  WaylandConfig *cfg;
  struct zwp_tablet_tool_v2 *tool;
  struct zwp_tablet_v2 *tablet;
  struct window *win;
  NSView *target;                    // retained from enter through leave
  struct wl_surface *arrow;          // tablet cursor role belongs to this tool
  enum { PenCursorUnset, PenCursorArrow, PenCursorHidden } cursor;
  NSPoint point, tilt;
  CGFloat pressure;
  uint32_t proximitySerial, serial, time;
  BOOL eraser, positioned, hasPressure, contact;
  BOOL down, up, out, sample;
  unsigned buttons, changed;   // bit 0 a middle click, bit 1 a secondary click
  unsigned lit[2];             // the side buttons a view was told are down, for each
  BOOL tooled[2];              // and whether a canvas was given a tool
};

struct stylus_runtime_prefs {
  int pressure_mode;      // 0 = Soft, 1 = Normal, 2 = Firm
  BOOL palm_rejection;    // default YES
  int button1_action;     // 0 = select/right, 1 = erase, 2 = middle, 3 = disabled
  int button2_action;     // 0 = erase, 1 = select/right, 2 = middle, 3 = disabled
};

static int
stylusActionFromString(id raw, int fallback)
{
  if (![raw isKindOfClass:[NSString class]]) return fallback;
  if ([raw isEqualToString:@"select"]) return 0;
  if ([raw isEqualToString:@"erase"]) return 1;
  if ([raw isEqualToString:@"middle"]) return 2;
  if ([raw isEqualToString:@"disabled"]) return 3;
  return fallback;
}

// The compositor never says which side button was pressed. It says what the
// account set that button to: BTN_STYLUS2 for a secondary click and BTN_STYLUS
// for a middle one, as GTK and XWayland read them, and nothing for one that
// is off. desktop/input_devices.py makes a button that selects a secondary
// click and one that erases a middle click. Returns the bit, or -1.
static int
stylusClick(int action)
{
  return action == 0 ? 1 : action == 1 || action == 2 ? 0 : -1;
}

static struct stylus_runtime_prefs
stylusRuntimePrefs(void)
{
  // The file is replaced whole. Two choices inside one second differ in more
  // than the second: someone trying a setting draws right after choosing it.
  static struct timespec lastMtime;
  static ino_t lastFile;
  static struct stylus_runtime_prefs cached = { 1, YES, 0, 1 };
  const char *run = getenv("LUMEN_RUN");
  if (!run || !*run) run = getenv("XDG_RUNTIME_DIR");
  if (!run || !*run) return (struct stylus_runtime_prefs){ 1, YES, 0, 1 };
  char path[512];
  int n = snprintf(path, sizeof(path), "%s/lumen-stylus-settings.json", run);
  if (n <= 0 || n >= (int)sizeof(path)) return cached;
  struct stat st;
  if (stat(path, &st) != 0)
    {
      lastMtime = (struct timespec){ 0, 0 };
      lastFile = 0;
      cached = (struct stylus_runtime_prefs){ 1, YES, 0, 1 };
      return cached;
    }
  if (st.st_ino == lastFile && st.st_mtim.tv_sec == lastMtime.tv_sec
      && st.st_mtim.tv_nsec == lastMtime.tv_nsec) return cached;
  lastMtime = st.st_mtim;
  lastFile = st.st_ino;
  NSData *data = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:path]];
  if (!data) return cached = (struct stylus_runtime_prefs){ 1, YES, 0, 1 };
  id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
  struct stylus_runtime_prefs next = { 1, YES, 0, 1 };
  if ([obj isKindOfClass:[NSDictionary class]])
    {
      id pm = [obj objectForKey:@"pressure"];
      if (pm && [pm respondsToSelector:@selector(intValue)])
        {
          int v = [pm intValue];
          if (v >= 0 && v <= 2) next.pressure_mode = v;
        }
      id pr = [obj objectForKey:@"palmRejection"];
      if (pr && [pr respondsToSelector:@selector(boolValue)])
        next.palm_rejection = [pr boolValue];
      next.button1_action = stylusActionFromString([obj objectForKey:@"button1"], 0);
      next.button2_action = stylusActionFromString([obj objectForKey:@"button2"], 1);
    }
  cached = next;
  return cached;
}

static CGFloat
stylusApplyPressureCurve(CGFloat raw, int mode)
{
  CGFloat clamped = MIN(1.0, MAX(0.0, raw));
  if (mode == 0) return (CGFloat)pow(clamped, 0.65);
  if (mode == 2) return (CGFloat)pow(clamped, 1.45);
  return clamped;
}

static BOOL
penCoversView(WaylandConfig *cfg, NSView *view)
{
  if (!cfg->tablet_seat || !view) return NO;
  if (!stylusRuntimePrefs().palm_rejection) return NO;
  struct pen_tool *pen;
  wl_list_for_each(pen, &cfg->pen_tools, link)
    if (pen->target == view) return YES;
  return NO;
}

// The resting hand can arrive first. Take back only a gesture that started
// on this canvas, leaving other fingers (for instance on the OSK) alone.
static void
penCancelTouch(struct pen_tool *pen, NSView *content)
{
  if (!stylusRuntimePrefs().palm_rejection) return;
  WaylandConfig *cfg = pen->cfg;
  int i;
  for (i = 0; i < 10; i++)
    if (cfg->touch_slots[i].target == pen->target)
      {
        touchCancelTarget(cfg, pen->target);
        break;
      }
  if (pen->win && cfg->touch_primary_win == pen->win
      && touchHitView(content, NSMakePoint(cfg->touch_down_x,
                             pen->win->height - cfg->touch_down_y)) == pen->target)
    {
      touchCancelActiveMouse(cfg);
      cfg->last_touch_tap_time = 0;
      WLTouchDragStarted(cfg);
    }
}

static void
penSend(struct pen_tool *pen, NSString *phase)
{
  struct stylus_runtime_prefs prefs = stylusRuntimePrefs();
  CGFloat raw = pen->hasPressure ? stylusApplyPressureCurve(pen->pressure, prefs.pressure_mode) : 1;
  CGFloat pressure = pen->contact ? raw : 0;
  [pen->target lumenPen:phase point:pen->point pressure:pressure tilt:pen->tilt
                  eraser:pen->eraser time:pen->time / 1000.0];
}

// Tablet input replaces pointer emulation for this client. A tap on a
// regular AppKit control still needs a down and up, even beside a canvas.
static void
penMouse(struct pen_tool *pen, NSEventType type)
{
  touchPostMouse(pen->cfg, pen->win, type, pen->point.x, pen->win->height - pen->point.y,
                 pen->time, pen->serial, 1, BTN_LEFT);
}

// labwc ignores wl_pointer cursor requests during tablet proximity. A tablet
// cursor cannot share a surface with the mouse or even with a second tool.
// Use the theme's arrow on controls, independent of the last mouse shape.
static void
penCursor(struct pen_tool *pen, BOOL hidden)
{
  if (hidden)
    {
      if (pen->cursor == PenCursorHidden) return;
      zwp_tablet_tool_v2_set_cursor(pen->tool, pen->proximitySerial, NULL, 0, 0);
      pen->cursor = PenCursorHidden;
      return;
    }
  if (pen->cursor == PenCursorArrow) return;
  WaylandConfig *cfg = pen->cfg;
  [(WaylandServer *)GSCurrentServer() initializeMouseIfRequired];
  if (!cfg->cursor_theme || !cfg->compositor) return;
  struct wl_cursor *arrow = wl_cursor_theme_get_cursor(cfg->cursor_theme, "left_ptr");
  if (!arrow || !arrow->image_count) return;
  struct wl_cursor_image *image = arrow->images[0];
  struct wl_buffer *buffer = wl_cursor_image_get_buffer(image);
  if (!buffer) return;
  if (!pen->arrow) pen->arrow = wl_compositor_create_surface(cfg->compositor);
  if (!pen->arrow) return;
  zwp_tablet_tool_v2_set_cursor(pen->tool, pen->proximitySerial, pen->arrow,
                               image->hotspot_x, image->hotspot_y);
  wl_surface_attach(pen->arrow, buffer, 0, 0);
  wl_surface_damage(pen->arrow, 0, 0, image->width, image->height);
  wl_surface_commit(pen->arrow);
  pen->cursor = PenCursorArrow;
}

static void
penEnd(struct pen_tool *pen)
{
  struct pen_tool last = *pen;
  // labwc uses a single seat cursor. Resume the mouse image at proximity
  // out even if the pointer hasn't crossed a window boundary since enter.
  WaylandConfig *cfg = pen->cfg;
  if (pen->cursor != PenCursorUnset && pen->win && cfg->pointer.focus == pen->win
      && cfg->pointer.wlpointer && cfg->pointer.enter_serial && cfg->cursor_surface
      && cfg->cursor && cfg->cursor->image)
    wl_pointer_set_cursor(cfg->pointer.wlpointer, cfg->pointer.enter_serial, cfg->cursor_surface,
                          cfg->cursor->image->hotspot_x, cfg->cursor->image->hotspot_y);
  pen->cursor = PenCursorUnset;
  pen->win = NULL;
  pen->tablet = NULL;
  pen->target = nil;
  pen->down = pen->up = pen->out = pen->sample = NO;
  pen->contact = pen->positioned = NO;
  pen->buttons = pen->changed = 0;
  pen->lit[0] = pen->lit[1] = 0;
  pen->tooled[0] = pen->tooled[1] = NO;
  pen->pressure = 0;
  pen->tilt = NSZeroPoint;
  if (last.target)
    {
      BOOL cancelled = last.contact;
      last.contact = NO;
      penSend(&last, cancelled ? @"cancel" : @"leave");
      [last.target release];
    }
  else if (last.win && last.contact)
    touchPostMouse(last.cfg, last.win, NSLeftMouseUp, -1000, -1000,
                   last.time, last.serial, 0, BTN_LEFT);
}

static void
penTarget(struct pen_tool *pen, NSView *content)
{
  NSView *hit = touchHitView(content, pen->point);
  if (![hit respondsToSelector:@selector(lumenAcceptsPen)] || ![hit lumenAcceptsPen]
      || ![hit respondsToSelector:@selector(lumenPen:point:pressure:tilt:eraser:time:)]) hit = nil;
  if (hit != pen->target)
    {
      NSView *old = pen->target;
      pen->target = [hit retain];
      [old lumenPen:@"leave" point:pen->point pressure:0 tilt:pen->tilt
              eraser:pen->eraser time:pen->time / 1000.0];
      [old release];
      if (pen->target)
        {
          penCancelTouch(pen, content);
          pen->changed |= pen->buttons;
        }
      penSend(pen, @"enter");
    }
  if (pen->win)
    penCursor(pen, [pen->target respondsToSelector:@selector(lumenDrawsPenCursor)]
                   && [pen->target lumenDrawsPenCursor]);
}

void
WLPenForgetWindow(WaylandConfig *cfg, struct window *win)
{
  if (!cfg->tablet_seat) return;
  struct pen_tool *pen;
  wl_list_for_each(pen, &cfg->pen_tools, link)
    if (pen->win == win) penEnd(pen);
}

static void
penFrame(void *data, struct zwp_tablet_tool_v2 *tool, uint32_t time)
{
  struct pen_tool *pen = data;
  pen->time = time;
  if (!pen->win || !pen->positioned)
    {
      if (pen->out) penEnd(pen);
      return;
    }

  // Capture the exact view at tip-down. Sliding over another control while
  // writing must neither click the control nor splice ink into another view.
  NSWindow *window = GSWindowWithNumber(pen->win->window_id);
  NSView *content = [window contentView];
  if (!content || pen->win->ignoreMouse || ([NSApp modalWindow] && [NSApp modalWindow] != window)
      || (pen->target && (![pen->target isDescendantOf:content]
                          || [pen->target isHiddenOrHasHiddenAncestor])))
    {
      if (!pen->out && pen->cursor == PenCursorHidden) penCursor(pen, NO);
      penEnd(pen);
      return;
    }
  if (!pen->contact && !pen->out) penTarget(pen, content);
  if (!pen->win) return;
  if (pen->changed)
    {
      // On paper a secondary click selects and a middle click erases. A view
      // that shows the side buttons hears which of them are set to the click
      // that came: both, when both are set to it.
      BOOL tools = [pen->target respondsToSelector:@selector(lumenPenButton:pressed:point:)];
      BOOL sides = [pen->target respondsToSelector:@selector(lumenPenSideButton:pressed:)];
      struct stylus_runtime_prefs prefs = stylusRuntimePrefs();
      int actions[2] = { prefs.button1_action, prefs.button2_action };
      int click, n;
      for (click = 0; click < 2 && pen->win; click++)
        if (pen->changed & (1u << click))
          {
            BOOL pressed = (pen->buttons & (1u << click)) != 0;
            unsigned set = 0;
            BOOL erases = NO;
            for (n = 0; n < 2; n++)
              if (stylusClick(actions[n]) == click)
                {
                  set |= 1u << n;
                  erases |= actions[n] == 1;
                }
            // A button set to a middle click and no more has no tool. One
            // that the settings do not know of erases, as it did before them.
            BOOL tool = click == 1 || erases || !set;
            // Let go of what was pressed, whatever was chosen in between.
            if (!pressed)
              {
                set = pen->lit[click];
                tool = pen->tooled[click];
              }
            pen->lit[click] = pressed && sides ? set : 0;
            pen->tooled[click] = pressed && tools && tool;
            for (n = 0; n < 2 && sides; n++)
              if (set & (1u << n))
                [pen->target lumenPenSideButton:n + 1 pressed:pressed];
            if (tools && tool && pen->win)
              [pen->target lumenPenButton:click ? 1 : 2 pressed:pressed point:pen->point];
          }
    }
  if (!pen->win) return;
  if (pen->down && !pen->contact && !pen->out)
    {
      pen->contact = YES;
      WLScrollCancel(pen->cfg);
      if (pen->target) penSend(pen, @"down");
      else penMouse(pen, NSLeftMouseDown);
    }
  else if (pen->sample && !pen->up && !pen->out)
    {
      if (pen->target) penSend(pen, pen->contact ? @"move" : @"hover");
      else if (pen->contact) penMouse(pen, NSLeftMouseDragged);
    }
  if (pen->up && pen->contact)
    {
      pen->contact = NO;
      if (pen->target) penSend(pen, @"up");
      else penMouse(pen, NSLeftMouseUp);
      // The tip may stop over a control without another hover frame.
      if (pen->win && !pen->out) penTarget(pen, [window contentView]);
    }
  if (pen->out) penEnd(pen);
  pen->changed = 0;
  pen->down = pen->up = pen->sample = NO;
}

typedef struct zwp_tablet_tool_v2 PenTool;
static void penType(void *data, PenTool *tool, uint32_t type)
{
  ((struct pen_tool *)data)->eraser = type == ZWP_TABLET_TOOL_V2_TYPE_ERASER;
}
static void penCapability(void *data, PenTool *tool, uint32_t capability)
{
  if (capability == ZWP_TABLET_TOOL_V2_CAPABILITY_PRESSURE)
    ((struct pen_tool *)data)->hasPressure = YES;
}
static void penIn(void *data, PenTool *tool, uint32_t serial,
                  struct zwp_tablet_v2 *tablet, struct wl_surface *surface)
{
  struct pen_tool *pen = data;
  penEnd(pen);
  pen->win = surface ? wl_surface_get_user_data(surface) : NULL;
  pen->tablet = tablet;
  pen->proximitySerial = pen->serial = serial;
}
static void penOut(void *data, PenTool *tool) { ((struct pen_tool *)data)->out = YES; }
static void penDown(void *data, PenTool *tool, uint32_t serial)
{
  struct pen_tool *pen = data;
  pen->cfg->event_serial = pen->serial = serial;
  pen->down = YES;
}
static void penUp(void *data, PenTool *tool) { ((struct pen_tool *)data)->up = YES; }
static void penMotion(void *data, PenTool *tool, wl_fixed_t x, wl_fixed_t y)
{
  struct pen_tool *pen = data;
  if (!pen->win) return;
  pen->point = NSMakePoint(wl_fixed_to_double(x), pen->win->height - wl_fixed_to_double(y));
  pen->positioned = pen->sample = YES;
}
static void penPressure(void *data, PenTool *tool, uint32_t value)
{
  struct pen_tool *pen = data;
  pen->pressure = MIN(value, 65535u) / 65535.0;
  pen->hasPressure = pen->sample = YES;
}
static void penTilt(void *data, PenTool *tool, wl_fixed_t x, wl_fixed_t y)
{
  struct pen_tool *pen = data;
  pen->tilt = NSMakePoint(wl_fixed_to_double(x), wl_fixed_to_double(y));
  pen->sample = YES;
}
static void penButton(void *data, PenTool *tool, uint32_t serial, uint32_t code, uint32_t state)
{
  struct pen_tool *pen = data;
  unsigned mask = code == BTN_STYLUS ? 1 : code == BTN_STYLUS2 ? 2 : 0;
  if (state == ZWP_TABLET_TOOL_V2_BUTTON_STATE_PRESSED) pen->buttons |= mask;
  else pen->buttons &= ~mask;
  pen->changed |= mask;
}
static void penRemoved(void *data, PenTool *tool)
{
  struct pen_tool *pen = data;
  wl_list_remove(&pen->link);
  penEnd(pen);
  if (pen->arrow) wl_surface_destroy(pen->arrow);
  zwp_tablet_tool_v2_destroy(tool);
  free(pen);
}

// The compositor can send these even for tools without pen axes.
static void penID(void *data, PenTool *tool, uint32_t high, uint32_t low) {}
static void penDone(void *data, PenTool *tool) {}
static void penDistance(void *data, PenTool *tool, uint32_t value) {}
static void penAxis(void *data, PenTool *tool, int32_t value) {}
static void penWheel(void *data, PenTool *tool, wl_fixed_t degrees, int32_t clicks) {}
static const struct zwp_tablet_tool_v2_listener penListener = {
  .type = penType, .hardware_serial = penID, .hardware_id_wacom = penID,
  .capability = penCapability, .done = penDone, .removed = penRemoved,
  .proximity_in = penIn, .proximity_out = penOut, .down = penDown, .up = penUp,
  .motion = penMotion, .pressure = penPressure, .distance = penDistance, .tilt = penTilt,
  .rotation = penAxis, .slider = penAxis, .wheel = penWheel, .button = penButton,
  .frame = penFrame
};

static void tabletRemoved(void *data, struct zwp_tablet_v2 *tablet)
{
  struct pen_tablet *device = data;
  struct pen_tool *pen;
  wl_list_for_each(pen, &device->cfg->pen_tools, link)
    if (pen->tablet == tablet) penEnd(pen);
  wl_list_remove(&device->link);
  zwp_tablet_v2_destroy(tablet);
  free(device);
}
static void tabletText(void *data, struct zwp_tablet_v2 *tablet, const char *text) {}
static void tabletID(void *data, struct zwp_tablet_v2 *tablet, uint32_t vid, uint32_t pid) {}
static void tabletDone(void *data, struct zwp_tablet_v2 *tablet) {}
static const struct zwp_tablet_v2_listener tabletListener = {
  .name = tabletText, .id = tabletID, .path = tabletText,
  .done = tabletDone, .removed = tabletRemoved
};
static void tabletAdded(void *data, struct zwp_tablet_seat_v2 *seat, struct zwp_tablet_v2 *tablet)
{
  WaylandConfig *cfg = data;
  struct pen_tablet *device = calloc(1, sizeof(*device));
  device->cfg = cfg;
  device->tablet = tablet;
  wl_list_insert(&cfg->tablets, &device->link);
  zwp_tablet_v2_add_listener(tablet, &tabletListener, device);
}
static void toolAdded(void *data, struct zwp_tablet_seat_v2 *seat, PenTool *tool)
{
  WaylandConfig *cfg = data;
  struct pen_tool *pen = calloc(1, sizeof(*pen));
  pen->cfg = cfg;
  pen->tool = tool;
  wl_list_insert(&cfg->pen_tools, &pen->link);
  zwp_tablet_tool_v2_add_listener(tool, &penListener, pen);
}
static void padAdded(void *data, struct zwp_tablet_seat_v2 *seat, struct zwp_tablet_pad_v2 *pad)
{
  zwp_tablet_pad_v2_destroy(pad);
}
static const struct zwp_tablet_seat_v2_listener penSeatListener = {
  .tablet_added = tabletAdded, .tool_added = toolAdded, .pad_added = padAdded
};

void
WLPenConnect(WaylandConfig *cfg)
{
  // Clients without a drawing surface keep the compositor's normal pointer
  // emulation. Bind version 1 for both legacy and stable tablet-v2 servers.
  if (!cfg->tablet_manager_name || !cfg->seat || cfg->tablet_seat) return;
  const char *enabled = getenv("LUMEN_PEN");
  if (!enabled || strcmp(enabled, "1")) return;
  wl_list_init(&cfg->pen_tools);
  wl_list_init(&cfg->tablets);
  // wlroots 0.18 retires the seat's tool subscriptions with this manager.
  // Keep it for the whole session, including tools first seen on proximity.
  cfg->tablet_manager =
    wl_registry_bind(cfg->registry, cfg->tablet_manager_name, &zwp_tablet_manager_v2_interface, 1);
  cfg->tablet_seat = zwp_tablet_manager_v2_get_tablet_seat(cfg->tablet_manager, cfg->seat);
  zwp_tablet_seat_v2_add_listener(cfg->tablet_seat, &penSeatListener, cfg);
}

void
WLPenDisconnect(WaylandConfig *cfg)
{
  if (!cfg->tablet_seat) return;
  struct pen_tool *pen, *next;
  wl_list_for_each_safe(pen, next, &cfg->pen_tools, link) penRemoved(pen, pen->tool);
  struct pen_tablet *device, *later;
  wl_list_for_each_safe(device, later, &cfg->tablets, link) tabletRemoved(device, device->tablet);
  zwp_tablet_seat_v2_destroy(cfg->tablet_seat);
  cfg->tablet_seat = NULL;
  zwp_tablet_manager_v2_destroy(cfg->tablet_manager);
  cfg->tablet_manager = NULL;
}
