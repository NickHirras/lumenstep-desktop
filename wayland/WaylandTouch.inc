// SPDX-License-Identifier: LGPL-2.1-or-later
// Multi-touch forwarding for opt-in views (OSKView) and rich single-finger
// touchscreen synthesis (double/triple-tap, press-and-hold secondary click,
// and 1-finger drag-to-scroll with LumenFling momentum) for AppKit apps.
#import <AppKit/NSView.h>
#import <AppKit/NSWindow.h>
#import <AppKit/NSEvent.h>
#import <AppKit/NSScrollView.h>
#import <AppKit/NSClipView.h>
#import <AppKit/NSScroller.h>
#import <AppKit/NSSlider.h>
#import <AppKit/NSTextField.h>
#import <AppKit/NSTextView.h>
#import <Foundation/NSJSONSerialization.h>
#import <Foundation/NSTimer.h>
#import <Foundation/NSRunLoop.h>
#import <Foundation/NSValue.h>
#include <linux/input-event-codes.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>

@interface NSView (LumenTouchInput)
- (BOOL)lumenAcceptsMultiTouch;
- (BOOL)lumenAllowsTouchScroll;
- (void)lumenTouchDown:(int)touchID point:(NSPoint)pt time:(NSTimeInterval)ts;
- (void)lumenTouchMoved:(int)touchID point:(NSPoint)pt time:(NSTimeInterval)ts;
- (void)lumenTouchUp:(int)touchID point:(NSPoint)pt time:(NSTimeInterval)ts;
- (void)lumenTouchCancelled;
@end

static BOOL
touchViewAcceptsMulti(NSView *view)
{
  return view && [view respondsToSelector:@selector(lumenAcceptsMultiTouch)]
    && [view lumenAcceptsMultiTouch];
}

static BOOL
touchLongPressEnabled(void)
{
  static time_t lastMtime = 0;
  static BOOL cached = YES;
  const char *run = getenv("LUMEN_RUN");
  if (!run || !*run) run = getenv("XDG_RUNTIME_DIR");
  if (!run || !*run) return YES;
  char path[512];
  int n = snprintf(path, sizeof(path), "%s/lumen-touch-settings.json", run);
  if (n <= 0 || n >= (int)sizeof(path)) return YES;
  struct stat st;
  if (stat(path, &st) != 0)
    {
      lastMtime = 0;
      cached = YES;
      return YES;
    }
  if (st.st_mtime == lastMtime) return cached;
  lastMtime = st.st_mtime;
  NSData *data = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:path]];
  if (!data) return cached = YES;
  id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
  if ([obj isKindOfClass:[NSDictionary class]])
    {
      id val = [obj objectForKey:@"longPress"];
      if (val) cached = [val boolValue];
      else cached = YES;
    }
  return cached;
}

static struct touch_slot *
touchFindSlot(WaylandConfig *cfg, int32_t touchId)
{
  int i;
  for (i = 0; i < 10; i++)
    if (cfg->touch_slots[i].active && cfg->touch_slots[i].id == touchId)
      return &cfg->touch_slots[i];
  return NULL;
}

static struct touch_slot *
touchAllocSlot(WaylandConfig *cfg, int32_t touchId)
{
  struct touch_slot *existing = touchFindSlot(cfg, touchId);
  int i;
  if (existing) return existing;
  for (i = 0; i < 10; i++)
    if (!cfg->touch_slots[i].active)
      {
        cfg->touch_slots[i].active = YES;
        cfg->touch_slots[i].id = touchId;
        return &cfg->touch_slots[i];
      }
  return NULL;
}

static void
touchPostMouse(WaylandConfig *cfg, struct window *win, NSEventType type,
               float sx, float sy, uint32_t time, uint32_t serial,
               int clicks, int buttonNumber)
{
  if (!win) return;
  NSPoint pt = NSMakePoint(sx, win->height - sy);
  BOOL isUp = (type == NSLeftMouseUp || type == NSRightMouseUp);
  NSEvent *ev = [NSEvent mouseEventWithType:type
                                   location:pt
                              modifierFlags:cfg->modifiers
                                  timestamp:(NSTimeInterval)time / 1000.0
                               windowNumber:win->window_id
                                    context:GSCurrentContext()
                                eventNumber:serial
                                 clickCount:clicks
                                   pressure:isUp ? 0.0f : 1.0f
                               buttonNumber:buttonNumber
                                     deltaX:0.0f
                                     deltaY:0.0f
                                     deltaZ:0.0f];
  [GSCurrentServer() postEvent:ev atStart:NO];
}

static void
touchCancelTimers(WaylandConfig *cfg)
{
  if (cfg->touch_tap_timer)
    {
      [cfg->touch_tap_timer invalidate];
      cfg->touch_tap_timer = nil;
    }
  if (cfg->touch_hold_timer)
    {
      [cfg->touch_hold_timer invalidate];
      cfg->touch_hold_timer = nil;
    }
}

static void
touchAddTimer(NSTimer *timer)
{
  NSRunLoop *loop = [NSRunLoop currentRunLoop];
  [loop addTimer:timer forMode:NSDefaultRunLoopMode];
  [loop addTimer:timer forMode:NSEventTrackingRunLoopMode];
}

static BOOL
touchHitDisallowsLongPress(NSView *hit)
{
  NSView *v;
  for (v = hit; v; v = [v superview])
    {
      if ([v isKindOfClass:[NSSlider class]] || [v isKindOfClass:[NSScroller class]])
        return YES;
      NSString *cls = NSStringFromClass([v class]);
      if ([cls isEqual:@"LMValueSlider"] || [cls isEqual:@"LMLevelSlider"]
          || [cls isEqual:@"LumenHeader"])
        return YES;
    }
  return NO;
}

static void
touchProbeScrollAndHold(NSView *content, struct window *win, float sx, float sy,
                        BOOL *canScrollV, BOOL *canScrollH, BOOL *allowLongPress)
{
  *canScrollV = NO;
  *canScrollH = NO;
  *allowLongPress = YES;
  if (!content || ![content isKindOfClass:[NSView class]]) return;

  NSPoint pt = [content convertPoint:NSMakePoint(sx, win->height - sy) fromView:nil];
  NSView *hit = [content hitTest:pt];
  if (!hit) return;

  if (touchHitDisallowsLongPress(hit))
    *allowLongPress = NO;

  BOOL explicitAllow = NO;
  BOOL blocked = NO;
  NSScrollView *scroll = nil;
  NSView *v;
  for (v = hit; v; v = [v superview])
    {
      if ([v respondsToSelector:@selector(lumenAllowsTouchScroll)]
          && [v lumenAllowsTouchScroll])
        {
          explicitAllow = YES;
        }
      if (!explicitAllow)
        {
          if ([v isKindOfClass:[NSSlider class]] || [v isKindOfClass:[NSScroller class]]
              || [v isKindOfClass:[NSTextField class]])
            {
              blocked = YES;
            }
          else if ([v isKindOfClass:[NSTextView class]] && [(NSTextView *)v isEditable])
            {
              blocked = YES;
            }
          else
            {
              NSString *cls = NSStringFromClass([v class]);
              if ([cls isEqual:@"LMValueSlider"] || [cls isEqual:@"LMLevelSlider"]
                  || [cls isEqual:@"LumenHeader"])
                blocked = YES;
            }
        }
      if ([v isKindOfClass:[NSScrollView class]])
        {
          scroll = (NSScrollView *)v;
          break;
        }
    }
  if (!scroll || blocked) return;

  NSView *doc = [scroll documentView];
  NSClipView *clip = [scroll contentView];
  if (!doc || !clip) return;
  NSSize docSz = [doc frame].size;
  NSSize clipSz = [clip bounds].size;
  if (docSz.height > clipSz.height + 1.0f) *canScrollV = YES;
  if (docSz.width > clipSz.width + 1.0f) *canScrollH = YES;
}

static void
touchFlushPendingDown(WaylandConfig *cfg)
{
  if (!cfg->touch_pending_down || !cfg->touch_primary_win) return;
  cfg->touch_pending_down = NO;
  cfg->touch_sent_down = YES;
  touchPostMouse(cfg, cfg->touch_primary_win, NSLeftMouseDown,
                 cfg->touch_down_x, cfg->touch_down_y,
                 cfg->touch_down_time, cfg->touch_down_serial,
                 cfg->touch_click_count, BTN_LEFT);
}

static void
touchCancelActiveMouse(WaylandConfig *cfg)
{
  if (cfg->touch_sent_down && cfg->touch_primary_win)
    {
      // Cancel modal mouseDown: tracking loops cleanly outside control bounds.
      touchPostMouse(cfg, cfg->touch_primary_win, NSLeftMouseUp,
                     -1000.0f, -1000.0f,
                     cfg->touch_down_time, cfg->touch_down_serial,
                     0, BTN_LEFT);
      cfg->touch_sent_down = NO;
    }
  cfg->touch_pending_down = NO;
}

@interface LumenTouchTimerTarget : NSObject
+ (void)tapDelayFired:(NSTimer *)timer;
+ (void)holdFired:(NSTimer *)timer;
@end

@implementation LumenTouchTimerTarget
+ (void)tapDelayFired:(NSTimer *)timer
{
  WaylandConfig *cfg = [[timer userInfo] pointerValue];
  cfg->touch_tap_timer = nil;
  if (!cfg->has_primary_touch || cfg->touch_scrolling || cfg->touch_long_pressed)
    return;
  touchFlushPendingDown(cfg);
}

+ (void)holdFired:(NSTimer *)timer
{
  WaylandConfig *cfg = [[timer userInfo] pointerValue];
  cfg->touch_hold_timer = nil;
  if (!cfg->has_primary_touch || cfg->touch_scrolling || cfg->touch_long_pressed
      || !cfg->touch_primary_win || !cfg->touch_allow_long_press)
    return;
  if (!touchLongPressEnabled()) return;
  cfg->touch_long_pressed = YES;
  cfg->last_touch_tap_time = 0;
  touchCancelActiveMouse(cfg);
  touchPostMouse(cfg, cfg->touch_primary_win, NSRightMouseDown,
                 cfg->touch_down_x, cfg->touch_down_y,
                 cfg->touch_down_time, cfg->touch_down_serial,
                 1, BTN_RIGHT);
  touchPostMouse(cfg, cfg->touch_primary_win, NSRightMouseUp,
                 cfg->touch_down_x, cfg->touch_down_y,
                 cfg->touch_down_time, cfg->touch_down_serial,
                 1, BTN_RIGHT);
}
@end

static void
touchResetPrimaryState(WaylandConfig *cfg)
{
  touchCancelTimers(cfg);
  cfg->has_primary_touch = NO;
  cfg->primary_touch_id = -1;
  cfg->touch_primary_win = NULL;
  cfg->touch_pending_down = NO;
  cfg->touch_sent_down = NO;
  cfg->touch_scrolling = NO;
  cfg->touch_long_pressed = NO;
  cfg->touch_can_scroll_v = NO;
  cfg->touch_can_scroll_h = NO;
}

void
WLTouchClear(WaylandConfig *cfg)
{
  int i;
  touchCancelTimers(cfg);
  NSMutableSet *notified = nil;
  for (i = 0; i < 10; i++)
    {
      if (!cfg->touch_slots[i].active) continue;
      struct window *win = cfg->touch_slots[i].window;
      if (win)
        {
          NSView *content = [GSWindowWithNumber(win->window_id) contentView];
          if (touchViewAcceptsMulti(content))
            {
              NSNumber *key = [NSNumber numberWithInt:win->window_id];
              if (!notified) notified = [NSMutableSet set];
              if (![notified containsObject:key])
                {
                  [notified addObject:key];
                  if ([content respondsToSelector:@selector(lumenTouchCancelled)])
                    [content lumenTouchCancelled];
                }
            }
          else if (cfg->touch_slots[i].id == cfg->primary_touch_id)
            {
              if (cfg->touch_scrolling)
                {
                  WLScrollTouchFrame(cfg, win, cfg->touch_slots[i].x,
                                     cfg->touch_slots[i].y,
                                     cfg->touch_slots[i].time, 0, 0, YES);
                }
              else if (cfg->touch_sent_down)
                {
                  touchPostMouse(cfg, win, NSLeftMouseUp,
                                 cfg->touch_slots[i].x, cfg->touch_slots[i].y,
                                 cfg->touch_slots[i].time, cfg->event_serial,
                                 cfg->touch_click_count, BTN_LEFT);
                }
            }
        }
      cfg->touch_slots[i] = (struct touch_slot){0};
    }
  touchResetPrimaryState(cfg);
}

static void
touch_handle_down(void *data, struct wl_touch *wl_touch, uint32_t serial,
                  uint32_t time, struct wl_surface *surface, int32_t touchId,
                  wl_fixed_t x, wl_fixed_t y)
{
  (void)wl_touch;
  WaylandConfig *cfg = data;
  cfg->event_serial = serial;
  struct window *win = surface ? wl_surface_get_user_data(surface) : NULL;
  if (!win || win->ignoreMouse) return;

  float sx = (float)wl_fixed_to_double(x);
  float sy = (float)wl_fixed_to_double(y);
  struct touch_slot *slot = touchAllocSlot(cfg, touchId);
  if (!slot) return;
  slot->window = win;
  slot->x = sx;
  slot->y = sy;
  slot->start_x = sx;
  slot->start_y = sy;
  slot->time = time;

  NSView *content = [GSWindowWithNumber(win->window_id) contentView];
  if (touchViewAcceptsMulti(content))
    {
      NSPoint pt = [content convertPoint:NSMakePoint(sx, win->height - sy) fromView:nil];
      [content lumenTouchDown:touchId point:pt time:(NSTimeInterval)time / 1000.0];
      return;
    }

  if (!cfg->has_primary_touch)
    {
      WLScrollCancel(cfg);
      cfg->has_primary_touch = YES;
      cfg->primary_touch_id = touchId;
      cfg->touch_primary_win = win;
      cfg->touch_down_serial = serial;
      cfg->touch_down_time = time;
      cfg->touch_down_x = sx;
      cfg->touch_down_y = sy;
      cfg->touch_last_x = sx;
      cfg->touch_last_y = sy;
      cfg->touch_scrolling = NO;
      cfg->touch_long_pressed = NO;

      // Multi-tap detection with finger-friendly 380 ms / 20 pt window.
      if (cfg->last_touch_tap_time > 0
          && (uint32_t)(time - cfg->last_touch_tap_time) <= 380
          && cfg->last_touch_tap_win == win->window_id
          && hypotf(sx - cfg->last_touch_tap_x, sy - cfg->last_touch_tap_y) <= 20.0f)
        {
          cfg->touch_click_count = (cfg->touch_click_count % 3) + 1;
        }
      else
        {
          cfg->touch_click_count = 1;
        }
      cfg->last_touch_tap_time = time;
      cfg->last_touch_tap_win = win->window_id;
      cfg->last_touch_tap_x = sx;
      cfg->last_touch_tap_y = sy;

      BOOL canV = NO, canH = NO, allowHold = YES;
      touchProbeScrollAndHold(content, win, sx, sy, &canV, &canH, &allowHold);
      cfg->touch_can_scroll_v = canV;
      cfg->touch_can_scroll_h = canH;
      cfg->touch_allow_long_press = allowHold;

      if (canV || canH)
        {
          cfg->touch_pending_down = YES;
          cfg->touch_sent_down = NO;
          cfg->touch_tap_timer = [NSTimer timerWithTimeInterval:0.12
              target:[LumenTouchTimerTarget class]
              selector:@selector(tapDelayFired:)
              userInfo:[NSValue valueWithPointer:cfg]
              repeats:NO];
          touchAddTimer(cfg->touch_tap_timer);
        }
      else
        {
          cfg->touch_pending_down = NO;
          cfg->touch_sent_down = YES;
          touchPostMouse(cfg, win, NSLeftMouseDown, sx, sy, time, serial,
                         cfg->touch_click_count, BTN_LEFT);
        }

      if (allowHold && cfg->touch_click_count == 1 && touchLongPressEnabled())
        {
          cfg->touch_hold_timer = [NSTimer timerWithTimeInterval:0.50
              target:[LumenTouchTimerTarget class]
              selector:@selector(holdFired:)
              userInfo:[NSValue valueWithPointer:cfg]
              repeats:NO];
          touchAddTimer(cfg->touch_hold_timer);
        }
    }
  else
    {
      // A second finger cancels long-press secondary click.
      if (cfg->touch_hold_timer)
        {
          [cfg->touch_hold_timer invalidate];
          cfg->touch_hold_timer = nil;
        }
    }
}

static void
touch_handle_up(void *data, struct wl_touch *wl_touch, uint32_t serial,
                uint32_t time, int32_t touchId)
{
  (void)wl_touch;
  WaylandConfig *cfg = data;
  cfg->event_serial = serial;
  struct touch_slot *slot = touchFindSlot(cfg, touchId);
  if (!slot) return;
  struct window *win = slot->window;
  float sx = slot->x, sy = slot->y;
  slot->active = NO;
  slot->window = NULL;

  NSView *content = win ? [GSWindowWithNumber(win->window_id) contentView] : nil;
  if (touchViewAcceptsMulti(content))
    {
      NSPoint pt = [content convertPoint:NSMakePoint(sx, win->height - sy) fromView:nil];
      [content lumenTouchUp:touchId point:pt time:(NSTimeInterval)time / 1000.0];
      return;
    }

  if (cfg->has_primary_touch && cfg->primary_touch_id == touchId)
    {
      if (cfg->touch_scrolling)
        {
          WLScrollTouchFrame(cfg, win, sx, sy, time, 0, 0, YES);
        }
      else if (!cfg->touch_long_pressed)
        {
          if (cfg->touch_pending_down)
            touchFlushPendingDown(cfg);
          if (cfg->touch_sent_down)
            touchPostMouse(cfg, win, NSLeftMouseUp, sx, sy, time, serial,
                           cfg->touch_click_count, BTN_LEFT);
        }
      touchResetPrimaryState(cfg);
    }
}

static void
touch_handle_motion(void *data, struct wl_touch *wl_touch, uint32_t time,
                    int32_t touchId, wl_fixed_t x, wl_fixed_t y)
{
  (void)wl_touch;
  WaylandConfig *cfg = data;
  struct touch_slot *slot = touchFindSlot(cfg, touchId);
  if (!slot || !slot->window) return;
  float sx = (float)wl_fixed_to_double(x);
  float sy = (float)wl_fixed_to_double(y);
  slot->x = sx;
  slot->y = sy;
  slot->time = time;

  struct window *win = slot->window;
  NSView *content = [GSWindowWithNumber(win->window_id) contentView];
  if (touchViewAcceptsMulti(content))
    {
      NSPoint pt = [content convertPoint:NSMakePoint(sx, win->height - sy) fromView:nil];
      [content lumenTouchMoved:touchId point:pt time:(NSTimeInterval)time / 1000.0];
      return;
    }

  if (cfg->has_primary_touch && cfg->primary_touch_id == touchId)
    {
      if (cfg->touch_long_pressed)
        return;

      float totalDx = sx - cfg->touch_down_x;
      float totalDy = sy - cfg->touch_down_y;
      if (hypotf(totalDx, totalDy) > 10.0f && cfg->touch_hold_timer)
        {
          [cfg->touch_hold_timer invalidate];
          cfg->touch_hold_timer = nil;
          cfg->last_touch_tap_time = 0;
        }

      if (cfg->touch_scrolling)
        {
          double sdx = cfg->touch_can_scroll_h ? (double)(cfg->touch_last_x - sx) : 0.0;
          double sdy = cfg->touch_can_scroll_v ? (double)(cfg->touch_last_y - sy) : 0.0;
          cfg->touch_last_x = sx;
          cfg->touch_last_y = sy;
          WLScrollTouchFrame(cfg, win, sx, sy, time, sdx, sdy, NO);
          return;
        }

      if ((cfg->touch_can_scroll_v && fabsf(totalDy) > 8.0f)
          || (cfg->touch_can_scroll_h && fabsf(totalDx) > 8.0f))
        {
          if (cfg->touch_tap_timer)
            {
              [cfg->touch_tap_timer invalidate];
              cfg->touch_tap_timer = nil;
            }
          if (cfg->touch_hold_timer)
            {
              [cfg->touch_hold_timer invalidate];
              cfg->touch_hold_timer = nil;
            }
          cfg->touch_scrolling = YES;
          cfg->last_touch_tap_time = 0;
          touchCancelActiveMouse(cfg);
          double sdx = cfg->touch_can_scroll_h ? (double)(cfg->touch_down_x - sx) : 0.0;
          double sdy = cfg->touch_can_scroll_v ? (double)(cfg->touch_down_y - sy) : 0.0;
          cfg->touch_last_x = sx;
          cfg->touch_last_y = sy;
          WLScrollTouchFrame(cfg, win, sx, sy, time, sdx, sdy, NO);
          return;
        }

      if (cfg->touch_sent_down)
        {
          touchPostMouse(cfg, win, NSLeftMouseDragged, sx, sy, time,
                         cfg->event_serial, cfg->touch_click_count, BTN_LEFT);
        }
    }
}

static void
touch_handle_frame(void *data, struct wl_touch *wl_touch)
{
  (void)data; (void)wl_touch;
}

static void
touch_handle_cancel(void *data, struct wl_touch *wl_touch)
{
  (void)wl_touch;
  WLTouchClear(data);
}

static void
touch_handle_shape(void *data, struct wl_touch *wl_touch, int32_t touchId,
                   wl_fixed_t major, wl_fixed_t minor)
{
  (void)data; (void)wl_touch; (void)touchId; (void)major; (void)minor;
}

static void
touch_handle_orientation(void *data, struct wl_touch *wl_touch, int32_t touchId,
                         wl_fixed_t orientation)
{
  (void)data; (void)wl_touch; (void)touchId; (void)orientation;
}

const struct wl_touch_listener touch_listener = {
  .down = touch_handle_down,
  .up = touch_handle_up,
  .motion = touch_handle_motion,
  .frame = touch_handle_frame,
  .cancel = touch_handle_cancel,
  .shape = touch_handle_shape,
  .orientation = touch_handle_orientation,
};
