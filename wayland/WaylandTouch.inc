// SPDX-License-Identifier: LGPL-2.1-or-later
// Multi-touch forwarding for opt-in views (OSKView) and mouse synthesis for
// every other AppKit view: double/triple-tap, one-finger drag-to-scroll with
// LumenFling momentum, press and hold (then move to drag, or lift for a
// secondary click), and two fingers to pan or pinch.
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

#define TOUCH_SLOP          10.0f  /* units a resting finger may wander */
#define TOUCH_SCROLL_SLOP   8.0f
#define TOUCH_HOLD          0.50   /* seconds until a press counts as held */

@interface NSView (LumenTouchInput)
- (BOOL)lumenAcceptsMultiTouch;
- (BOOL)lumenDefersTouchClick;
- (BOOL)lumenAllowsTouchScroll;
- (NSUInteger)lumenTouchScrollAxes;
// An additional bit can opt into holding even with no scrollable axis.
- (NSUInteger)lumenTouchScrollAxesAtPoint:(NSPoint)windowPoint;
- (void)lumenTouchDown:(int)touchID point:(NSPoint)pt time:(NSTimeInterval)ts;
- (void)lumenTouchMoved:(int)touchID point:(NSPoint)pt time:(NSTimeInterval)ts;
- (void)lumenTouchUp:(int)touchID point:(NSPoint)pt time:(NSTimeInterval)ts;
- (void)lumenTouchCancelled;
@end

@interface NSWindow (LumenTouchTextInput)
- (NSInteger)lumenTouchTextBegin:(NSPoint)point count:(NSInteger)count;
- (void)lumenTouchTextHold;
- (void)lumenTouchTextMove:(NSPoint)point;
- (void)lumenTouchTextEnd:(NSPoint)point cancel:(BOOL)cancel;
- (void)lumenTouchHeldAt:(NSPoint)point active:(BOOL)active;
@end

// Return values of the theme window’s lumenTouchTextBegin:count: hook.
enum { TouchTextNone, TouchTextCandidate, TouchTextCaptured };

@interface NSObject (LumenTouchNavigationInput)
- (NSInteger)lumenNavigationEdgeAt:(NSPoint)point;
@end

static BOOL
touchViewAcceptsMulti(NSView *view)
{
  return view && [view respondsToSelector:@selector(lumenAcceptsMultiTouch)]
    && [view lumenAcceptsMultiTouch];
}

// hitTest: takes a point in the superview. A flipped content view, for
// instance, must not flip the point both here and inside hitTest:.
static NSView *
touchHitView(NSView *content, NSPoint pt)
{
  if (![content isKindOfClass:[NSView class]]) return nil;
  NSView *parent = [content superview];
  return [content hitTest:parent ? [parent convertPoint:pt fromView:nil] : pt];
}

#import "wayland/LumenZoom.h"
#include "wayland/LumenTokens.h"

static NSView *
zoomTarget(struct window *window, NSPoint point)
{
  return LMZoomTarget(GSWindowWithNumber(window->window_id), point);
}

static void
zoomFinish(WaylandConfig *cfg, BOOL cancelled)
{
  struct zoom_gesture gesture = cfg->zoom;
  cfg->zoom = (struct zoom_gesture){0};
  if (!gesture.view) return;
  if ([gesture.view window] == GSWindowWithNumber(gesture.window->window_id))
    [gesture.view lumenSetZoom:cancelled ? gesture.initial : gesture.current
                            at:[gesture.view convertPoint:gesture.anchor fromView:nil]
                         phase:cancelled ? LMZoomCancel : LMZoomEnd];
  [gesture.view release];
}

void
WLZoomCancel(WaylandConfig *cfg)
{
  zoomFinish(cfg, YES);
}

static void
zoomBegin(WaylandConfig *cfg, struct window *window, NSView *view, NSPoint point, BOOL touch)
{
  if (!view || cfg->zoom.view) return;
  CGFloat scale = [view lumenZoomScale];
  if (!isfinite(scale) || scale <= 0) return;
  WLScrollCancel(cfg);
  cfg->zoom = (struct zoom_gesture){[view retain], window, point, NSZeroPoint, scale, scale, touch};
  [view lumenSetZoom:scale at:[view convertPoint:point fromView:nil] phase:LMZoomBegin];
}

static void
zoomUpdate(WaylandConfig *cfg, CGFloat factor)
{
  struct zoom_gesture *gesture = &cfg->zoom;
  if (!gesture->view) return;
  if ([gesture->view window] != GSWindowWithNumber(gesture->window->window_id) ||
      [gesture->view isHiddenOrHasHiddenAncestor] || [[gesture->view window] attachedSheet])
    {
      WLZoomCancel(cfg);
      return;
    }
  CGFloat scale = gesture->initial * factor;
  if (!isfinite(scale) || scale <= 0) return;
  gesture->current = scale;
  NSView *view = [gesture->view retain];
  [view lumenSetZoom:scale at:[view convertPoint:gesture->anchor fromView:nil] phase:LMZoomChange];
  if (gesture->view == view && [view respondsToSelector:@selector(lumenPanZoomBy:)])
    [view lumenPanZoomBy:gesture->translation];
  [view release];
}

static void
pinchBegin(void *data, struct zwp_pointer_gesture_pinch_v1 *pinch, uint32_t serial,
           uint32_t time, struct wl_surface *surface, uint32_t fingers)
{
  WaylandConfig *cfg = data;
  if (cfg->zoom.view || fingers < 2 || !surface || cfg->pointer.captured ||
      cfg->pointer.button_state == WL_POINTER_BUTTON_STATE_PRESSED) return;
  struct window *window = wl_surface_get_user_data(surface);
  if (!window || window->ignoreMouse || cfg->pointer.focus != window) return;
  WLScrollCancel(cfg);
  cfg->pointer.pinching = YES;
  NSPoint point = NSMakePoint(cfg->pointer.x, window->height - cfg->pointer.y);
  zoomBegin(cfg, window, zoomTarget(window, point), point, NO);
}

static void
pinchUpdate(void *data, struct zwp_pointer_gesture_pinch_v1 *pinch, uint32_t time,
            wl_fixed_t dx, wl_fixed_t dy, wl_fixed_t scale, wl_fixed_t rotation)
{
  WaylandConfig *cfg = data;
  if (!cfg->zoom.view || cfg->zoom.touch) return;
  cfg->zoom.translation.x += wl_fixed_to_double(dx);
  cfg->zoom.translation.y += wl_fixed_to_double(dy);
  zoomUpdate(cfg, wl_fixed_to_double(scale));
}

static void
pinchEnd(void *data, struct zwp_pointer_gesture_pinch_v1 *pinch, uint32_t serial,
         uint32_t time, int32_t cancelled)
{
  WaylandConfig *cfg = data;
  cfg->pointer.pinching = NO;
  if (!cfg->zoom.touch) zoomFinish(cfg, cancelled);
}

const struct zwp_pointer_gesture_pinch_v1_listener pinch_listener = {
  pinchBegin, pinchUpdate, pinchEnd
};

void
WLPinchConnect(WaylandConfig *cfg)
{
  if (!cfg->gestures || !cfg->pointer.wlpointer || cfg->pointer_pinch) return;
  cfg->pointer_pinch = zwp_pointer_gestures_v1_get_pinch_gesture(cfg->gestures, cfg->pointer.wlpointer);
  zwp_pointer_gesture_pinch_v1_add_listener(cfg->pointer_pinch, &pinch_listener, cfg);
}

void
WLPinchDisconnect(WaylandConfig *cfg)
{
  if (!cfg->zoom.touch) WLZoomCancel(cfg);
  cfg->pointer.pinching = NO;
  if (cfg->pointer_pinch) zwp_pointer_gesture_pinch_v1_destroy(cfg->pointer_pinch);
  cfg->pointer_pinch = NULL;
}

static BOOL penCoversView(WaylandConfig *cfg, NSView *view);

BOOL
WLInputSetting(NSString *key)
{
  static struct stat previous;
  static NSDictionary *settings;
  const char *run = getenv("LUMEN_RUN");
  if (!run || !*run) run = getenv("XDG_RUNTIME_DIR");
  if (!run || !*run) return YES;
  char path[512];
  int n = snprintf(path, sizeof(path), "%s/lumen-touch-settings.json", run);
  if (n <= 0 || n >= (int)sizeof(path)) return YES;
  struct stat st;
  if (stat(path, &st) != 0)
    {
      previous = (struct stat){0};
      [settings release];
      settings = nil;
      return YES;
    }
  if (st.st_dev != previous.st_dev || st.st_ino != previous.st_ino || st.st_size != previous.st_size
      || st.st_mtim.tv_sec != previous.st_mtim.tv_sec || st.st_mtim.tv_nsec != previous.st_mtim.tv_nsec)
    {
      previous = st;
      NSData *data = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:path]];
      id obj = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
      [settings release];
      settings = [obj isKindOfClass:[NSDictionary class]] ? [obj retain] : nil;
    }
  id value = [settings objectForKey:key];
  return [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : YES;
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

static BOOL
touchHasOtherContact(WaylandConfig *cfg, struct touch_slot *slot)
{
  int i;
  for (i = 0; i < 10; i++)
    if (cfg->touch_slots[i].active && &cfg->touch_slots[i] != slot) return YES;
  return NO;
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
  [cfg->touch_tap_timer invalidate];
  cfg->touch_tap_timer = nil;
  [cfg->touch_hold_timer invalidate];
  cfg->touch_hold_timer = nil;
}

static void
touchAddTimer(NSTimer *timer)
{
  NSRunLoop *loop = [NSRunLoop currentRunLoop];
  [loop addTimer:timer forMode:NSDefaultRunLoopMode];
  [loop addTimer:timer forMode:NSEventTrackingRunLoopMode];
}

static BOOL
touchViewDisallowsLongPress(NSView *v)
{
  if ([v isKindOfClass:[NSSlider class]] || [v isKindOfClass:[NSScroller class]])
    return YES;
  NSString *cls = NSStringFromClass([v class]);
  if ([cls isEqual:@"LMValueSlider"] || [cls isEqual:@"LMLevelSlider"]
      || [cls isEqual:@"LumenHeader"])
    return YES;
  return NO;
}

static BOOL
touchDefersClick(NSView *hit)
{
  NSView *view;
  for (view = hit; view; view = [view superview])
    if ([view respondsToSelector:@selector(lumenDefersTouchClick)] && [view lumenDefersTouchClick])
      return YES;
  return NO;
}

// A custom collection can choose its axes at the contact point and keep
// the press pending until the finger taps or holds.
static NSUInteger
touchCollectionAxes(NSView *hit, NSPoint point)
{
  NSView *view;
  for (view = hit; view; view = [view superview])
    {
      if (touchViewDisallowsLongPress(view) || [view isKindOfClass:[NSControl class]] ||
          [view isKindOfClass:[NSTextView class]] || [view isKindOfClass:[NSScrollView class]])
        return 0;
      if ([view respondsToSelector:@selector(lumenTouchScrollAxesAtPoint:)])
        return [view lumenTouchScrollAxesAtPoint:point];
    }
  return 0;
}

static void
touchProbeScroll(NSView *hit, BOOL textCandidate, BOOL *canScrollV, BOOL *canScrollH)
{
  *canScrollV = NO;
  *canScrollH = NO;
  BOOL explicitAllow = NO;
  BOOL blocked = NO;
  NSScrollView *scroll = nil;
  NSView *v;
  for (v = hit; v; v = [v superview])
    {
      if ([v respondsToSelector:@selector(lumenTouchScrollAxes)])
        {
          NSUInteger axes = [v lumenTouchScrollAxes];
          if (axes & 1) *canScrollV = YES;
          if (axes & 2) *canScrollH = YES;
          if (axes) return;
        }
      if (scroll) continue;
      if ([v respondsToSelector:@selector(lumenAllowsTouchScroll)] && [v lumenAllowsTouchScroll])
        explicitAllow = YES;
      if (!explicitAllow &&
          (touchViewDisallowsLongPress(v) || [v isKindOfClass:[NSTextField class]] ||
           (!textCandidate && [v isKindOfClass:[NSTextView class]] && [(NSTextView *)v isEditable])))
        blocked = YES;
      if ([v isKindOfClass:[NSScrollView class]])
        scroll = (NSScrollView *)v;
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
touchEndText(WaylandConfig *cfg, BOOL cancel)
{
  if (!cfg->touch_text_mode) return;
  cfg->touch_text_mode = TouchTextNone;
  NSWindow *window = GSWindowWithNumber(cfg->touch_primary_win->window_id);
  [window lumenTouchTextEnd:cfg->touch_point cancel:cancel];
}

static void
touchHoldFeedback(WaylandConfig *cfg, BOOL active)
{
  if (cfg->touch_hold_feedback == active) return;
  cfg->touch_hold_feedback = active;
  struct window *win = cfg->touch_primary_win;
  NSWindow *window = GSWindowWithNumber(win->window_id);
  if ([window respondsToSelector:@selector(lumenTouchHeldAt:active:)])
    [window lumenTouchHeldAt:NSMakePoint(cfg->touch_down_x, win->height - cfg->touch_down_y)
                     active:active];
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

static void
touchSecondaryClick(WaylandConfig *cfg, float sx, float sy, uint32_t time, uint32_t serial)
{
  touchCancelActiveMouse(cfg);
  cfg->last_touch_tap_time = 0;
  touchPostMouse(cfg, cfg->touch_primary_win, NSRightMouseDown, sx, sy, time, serial, 1, BTN_RIGHT);
  touchPostMouse(cfg, cfg->touch_primary_win, NSRightMouseUp, sx, sy, time, serial, 1, BTN_RIGHT);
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
  if (cfg->has_primary_touch) touchFlushPendingDown(cfg);
}

// The finger has rested long enough to pick the item up. Its press stays
// down: moving drags from here instead of scrolling, and lifting without
// moving opens the context menu.
+ (void)holdFired:(NSTimer *)timer
{
  WaylandConfig *cfg = [[timer userInfo] pointerValue];
  cfg->touch_hold_timer = nil;
  if (!cfg->has_primary_touch || cfg->touch_moved) return;
  cfg->last_touch_tap_time = 0;
  if (cfg->touch_text_mode == TouchTextCandidate)
    {
      cfg->touch_text_mode = TouchTextCaptured;
      cfg->touch_navigation_candidate = 0;
      [GSWindowWithNumber(cfg->touch_primary_win->window_id) lumenTouchTextHold];
      return;
    }
  touchFlushPendingDown(cfg);
  cfg->touch_held = YES;
  touchHoldFeedback(cfg, YES);
}
@end

static void
touchResetPrimaryState(WaylandConfig *cfg)
{
  WLNavigationEnd(&cfg->touch_navigation, NO);
  touchCancelTimers(cfg);
  touchHoldFeedback(cfg, NO);
  touchEndText(cfg, YES);
  cfg->has_primary_touch = NO;
  cfg->primary_touch_id = -1;
  cfg->touch_primary_win = NULL;
  cfg->touch_defers_click = NO;
  cfg->touch_stopped_fling = NO;
  cfg->touch_pending_down = NO;
  cfg->touch_sent_down = NO;
  cfg->touch_scrolling = NO;
  cfg->touch_held = NO;
  cfg->touch_moved = NO;
  cfg->touch_two_finger = NO;
  cfg->touch_zoom_pending = NO;
  cfg->touch_can_scroll_v = NO;
  cfg->touch_can_scroll_h = NO;
  cfg->touch_navigation_candidate = NO;
  cfg->touch_navigation_claimed = NO;
}

// The press a drag, a window move or a window menu starts from: a mouse button
// held down in this window, or the finger that stands in for one.
BOOL
WLPressSerial(WaylandConfig *cfg, struct window *win, uint32_t *serial)
{
  if (!win) return NO;
  if (cfg->pointer.focus == win
      && cfg->pointer.button_state == WL_POINTER_BUTTON_STATE_PRESSED)
    {
      *serial = cfg->pointer.serial;
      return YES;
    }
  if (cfg->touch_sent_down && cfg->touch_primary_win == win)
    {
      *serial = cfg->touch_down_serial;
      return YES;
    }
  return NO;
}

// Forget every finger in this gesture before calling out to a view that
// might itself close the window. Other views can still own active fingers.
static void
touchCancelTarget(WaylandConfig *cfg, NSView *target)
{
  [target retain];
  int i;
  for (i = 0; i < 10; i++)
    if (cfg->touch_slots[i].target == target)
      {
        cfg->touch_slots[i] = (struct touch_slot){0};
        [target release];
      }
  if ([target respondsToSelector:@selector(lumenTouchCancelled)])
    [target lumenTouchCancelled];
  [target release];
}

void
WLTouchForgetWindow(WaylandConfig *cfg, struct window *win)
{
  if (cfg->zoom.window == win) WLZoomCancel(cfg);
  int i;
  for (i = 0; i < 10; i++)
    if (cfg->touch_slots[i].window == win)
      {
        if (cfg->touch_slots[i].target) touchCancelTarget(cfg, cfg->touch_slots[i].target);
        else cfg->touch_slots[i] = (struct touch_slot){0};
      }
  if (cfg->touch_primary_win == win) touchResetPrimaryState(cfg);
}

// The compositor keeps the rest of a dragging finger's events, its release
// included, so the finger must not count as down once the drag is over.
void
WLTouchDragStarted(WaylandConfig *cfg)
{
  struct touch_slot *slot = cfg->has_primary_touch
    ? touchFindSlot(cfg, cfg->primary_touch_id) : NULL;
  if (slot) *slot = (struct touch_slot){0};
  touchResetPrimaryState(cfg);
}

void
WLTouchClear(WaylandConfig *cfg)
{
  if (cfg->zoom.touch) WLZoomCancel(cfg);
  int i;
  if (cfg->has_primary_touch)
    {
      cfg->last_touch_tap_time = 0;
      touchCancelActiveMouse(cfg);
      if (cfg->touch_scrolling) WLScrollCancel(cfg);
    }
  for (i = 0; i < 10; i++)
    {
      if (cfg->touch_slots[i].target)
        touchCancelTarget(cfg, cfg->touch_slots[i].target);
      else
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
  NSPoint point = NSMakePoint(sx, win->height - sy);
  NSView *target = touchViewAcceptsMulti(content) ? content : touchHitView(content, point);
  if (penCoversView(cfg, target))
    {
      // The whole contact is ignored, even if it lifts after proximity-out.
      // A palm must never become a second gesture or a synthesized mouse click.
      *slot = (struct touch_slot){0};
      return;
    }
  if (cfg->has_primary_touch)
    {
      cfg->touch_navigation_candidate = NO;
      WLNavigationEnd(&cfg->touch_navigation, NO);
      if (cfg->touch_text_mode == TouchTextCaptured)
        {
          // A handle or toolbar drag has already claimed the gesture.
          touchResetPrimaryState(cfg);
          return;
        }
      if (cfg->touch_text_mode == TouchTextCandidate)
        {
          touchCancelTimers(cfg);
          touchEndText(cfg, YES);
          cfg->last_touch_tap_time = 0;
          if (!cfg->has_primary_touch) return;
        }
      if (cfg->touch_defers_click)
        {
          cfg->touch_pending_down = NO;
          cfg->last_touch_tap_time = 0;
        }
    }
  if (touchViewAcceptsMulti(target))
    {
      slot->target = [target retain];
      NSPoint pt = [target convertPoint:point fromView:nil];
      [target lumenTouchDown:touchId point:pt time:(NSTimeInterval)time / 1000.0];
      return;
    }

  if (cfg->zoom.touch && cfg->zoom.window == win)
    {
      slot->zoom_claimed = YES;
      WLZoomCancel(cfg);
      return;
    }
  if (!cfg->has_primary_touch)
    {
      BOOL stoppingFling = cfg->pointer.scroll.momentum && cfg->pointer.scroll.window == win;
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
      cfg->touch_point = point;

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

      NSWindow *appWindow = GSWindowWithNumber(win->window_id);
      NSUInteger collectionAxes = touchCollectionAxes(target, point);
      cfg->touch_defers_click = collectionAxes || touchDefersClick(target);
      cfg->touch_stopped_fling = cfg->touch_defers_click && stoppingFling;
      if ([appWindow respondsToSelector:@selector(lumenTouchTextBegin:count:)])
        {
          NSInteger mode = [appWindow lumenTouchTextBegin:point count:cfg->touch_click_count];
          if (!cfg->has_primary_touch || cfg->touch_primary_win != win) return;
          cfg->touch_text_mode = mode;
          if (mode == TouchTextCaptured)
            {
              cfg->last_touch_tap_time = 0;
              return;
            }
        }
      BOOL canV, canH;
      if (collectionAxes)
        {
          canV = (collectionAxes & 1) != 0;
          canH = (collectionAxes & 2) != 0;
        }
      else
        touchProbeScroll(target, cfg->touch_text_mode == TouchTextCandidate, &canV, &canH);
      BOOL allowHold = !cfg->touch_defers_click || (collectionAxes && !cfg->touch_stopped_fling);
      NSView *view;
      for (view = target; view && allowHold; view = [view superview])
        if (touchViewDisallowsLongPress(view)) allowHold = NO;
      cfg->touch_can_scroll_v = canV;
      cfg->touch_can_scroll_h = canH;
      cfg->touch_allow_long_press = allowHold;
      if (allowHold && !canH && cfg->touch_click_count == 1 && !touchHasOtherContact(cfg, slot)
          && [appWindow respondsToSelector:@selector(lumenBeginNavigation:at:)])
        {
          if ([appWindow respondsToSelector:@selector(lumenNavigationEdgeAt:)])
            cfg->touch_navigation_candidate = [appWindow lumenNavigationEdgeAt:point];
          else if (sx <= LMNavigationEdge)
            cfg->touch_navigation_candidate = -1;
          else if (sx >= win->width - LMNavigationEdge)
            cfg->touch_navigation_candidate = 1;
        }

      if (cfg->touch_text_mode == TouchTextCandidate)
        cfg->touch_pending_down = NO;
      else if (cfg->touch_defers_click)
        cfg->touch_pending_down = !cfg->touch_stopped_fling;
      else if (canV || canH || cfg->touch_navigation_candidate)
        {
          cfg->touch_pending_down = YES;
          cfg->touch_sent_down = NO;
          if (!cfg->touch_navigation_candidate)
            {
              cfg->touch_tap_timer = [NSTimer timerWithTimeInterval:0.12
                  target:[LumenTouchTimerTarget class]
                  selector:@selector(tapDelayFired:)
                  userInfo:[NSValue valueWithPointer:cfg]
                  repeats:NO];
              touchAddTimer(cfg->touch_tap_timer);
            }
        }
      else
        {
          cfg->touch_pending_down = NO;
          cfg->touch_sent_down = YES;
          touchPostMouse(cfg, win, NSLeftMouseDown, sx, sy, time, serial,
                         cfg->touch_click_count, BTN_LEFT);
        }

      if (cfg->touch_text_mode == TouchTextCandidate || (allowHold && cfg->touch_click_count == 1))
        {
          cfg->touch_hold_timer = [NSTimer timerWithTimeInterval:TOUCH_HOLD
              target:[LumenTouchTimerTarget class]
              selector:@selector(holdFired:)
              userInfo:[NSValue valueWithPointer:cfg]
              repeats:NO];
          touchAddTimer(cfg->touch_hold_timer);
        }
    }
  else if (!cfg->touch_moved && !cfg->touch_two_finger && win == cfg->touch_primary_win)
    {
      // A second contact can pan or pinch. Lifting both without moving
      // never clicks.
      touchCancelTimers(cfg);
      touchCancelActiveMouse(cfg);
      cfg->touch_held = NO;
      touchHoldFeedback(cfg, NO);
      if (!cfg->has_primary_touch) return;
      cfg->last_touch_tap_time = 0;
      cfg->touch_two_finger = YES;
      if (!cfg->touch_defers_click)
        cfg->touch_can_scroll_v = cfg->touch_can_scroll_h = YES;
      NSPoint midpoint = NSMakePoint((cfg->touch_down_x + sx) / 2,
                                      win->height - (cfg->touch_down_y + sy) / 2);
      // Compare span and midpoint only after all contacts in a frame move.
      CGFloat span = hypot(cfg->touch_down_x - sx, cfg->touch_down_y - sy);
      if (span >= TOUCH_SLOP && !cfg->zoom.view)
        {
          NSView *view = zoomTarget(win, midpoint);
          NSPoint firstPoint = NSMakePoint(cfg->touch_down_x, win->height - cfg->touch_down_y);
          if (!view || zoomTarget(win, firstPoint) != view || zoomTarget(win, point) != view) return;

          cfg->touch_zoom_pending = YES;
          cfg->touch_zoom_first = cfg->primary_touch_id;
          cfg->touch_zoom_second = touchId;
          cfg->touch_zoom_span = span;
        }
    }
}

static void
touchScrollFrame(WaylandConfig *cfg, struct window *win, float x, float y,
                 uint32_t time, double dx, double dy, BOOL stop)
{
  // Keep wheel delivery on the original collection or menu even if the finger leaves it.
  if (cfg->touch_defers_click)
    {
      x = cfg->touch_down_x;
      y = cfg->touch_down_y;
    }
  WLScrollTouchFrame(cfg, win, x, y, time, dx, dy, stop);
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

  if (slot->zoom_claimed)
    {
      slot->zoom_claimed = NO;
      if (cfg->zoom.touch) zoomFinish(cfg, NO);
      return;
    }
  if (cfg->touch_zoom_pending && (touchId == cfg->touch_zoom_first || touchId == cfg->touch_zoom_second))
    cfg->touch_zoom_pending = NO;
  NSView *target = slot->target;
  if (target)
    {
      slot->target = nil;
      NSPoint pt = [target convertPoint:NSMakePoint(sx, win->height - sy) fromView:nil];
      [target lumenTouchUp:touchId point:pt time:(NSTimeInterval)time / 1000.0];
      [target release];
      return;
    }

  if (cfg->has_primary_touch && cfg->primary_touch_id == touchId)
    {
      if (cfg->touch_navigation_claimed)
        {
          struct navigation_gesture gesture = cfg->touch_navigation;
          cfg->touch_navigation = (struct navigation_gesture){0};
          BOOL commit = -gesture.direction * (sx - cfg->touch_down_x) >= LMNavigationDistance
              && !WLNavigationModified(cfg);
          touchResetPrimaryState(cfg);
          WLNavigationEnd(&gesture, commit);
          return;
        }
      if (cfg->touch_text_mode)
        {
          cfg->touch_point = NSMakePoint(sx, win->height - sy);
          touchEndText(cfg, cfg->touch_text_mode == TouchTextCandidate && cfg->touch_moved);
          if (!cfg->has_primary_touch) return;
        }
      else if (cfg->touch_scrolling)
        {
          touchScrollFrame(cfg, win, sx, sy, time, 0, 0, YES);
        }
      else if (cfg->touch_held && !cfg->touch_moved && WLInputSetting(@"longPress"))
        {
          touchSecondaryClick(cfg, cfg->touch_down_x, cfg->touch_down_y, time, serial);
        }
      else if (!cfg->touch_two_finger && (!cfg->touch_defers_click || cfg->touch_held || !cfg->touch_moved))
        {
          if (cfg->touch_pending_down)
            touchFlushPendingDown(cfg);
          if (cfg->touch_sent_down)
            touchPostMouse(cfg, win, NSLeftMouseUp, sx, sy, time, serial,
                           cfg->touch_click_count, BTN_LEFT);
        }
      if (cfg->touch_stopped_fling || (cfg->touch_defers_click && cfg->touch_moved))
        cfg->last_touch_tap_time = 0;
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
  if (slot->zoom_claimed) return;
  NSView *target = slot->target;
  if (target)
    {
      NSPoint pt = [target convertPoint:NSMakePoint(sx, win->height - sy) fromView:nil];
      [target lumenTouchMoved:touchId point:pt time:(NSTimeInterval)time / 1000.0];
      return;
    }

  if (cfg->touch_zoom_pending) return;
  if (cfg->has_primary_touch && cfg->primary_touch_id == touchId)
    {
      cfg->touch_point = NSMakePoint(sx, win->height - sy);
      if (cfg->touch_text_mode == TouchTextCaptured)
        {
          [GSWindowWithNumber(win->window_id) lumenTouchTextMove:cfg->touch_point];
          return;
        }
      float totalDx = sx - cfg->touch_down_x;
      float totalDy = sy - cfg->touch_down_y;
      if (cfg->touch_navigation_candidate && MAX(fabsf(totalDx), fabsf(totalDy)) >= LMNavigationSlop)
        {
          NSInteger direction = cfg->touch_navigation_candidate;
          cfg->touch_navigation_candidate = 0;
          NSPoint point = NSMakePoint(cfg->touch_down_x, win->height - cfg->touch_down_y);
          if (!cfg->touch_held && !cfg->touch_sent_down && !WLNavigationModified(cfg)
              && -direction * totalDx >= LMNavigationDominance * fabsf(totalDy)
              && WLNavigationBegin(&cfg->touch_navigation, win, direction, point))
            {
              cfg->touch_navigation_claimed = YES;
              cfg->touch_moved = YES;
              cfg->last_touch_tap_time = 0;
              touchCancelTimers(cfg);
              touchCancelActiveMouse(cfg);
              touchEndText(cfg, YES);
            }
          else if (!cfg->touch_can_scroll_v && !cfg->touch_can_scroll_h)
            touchFlushPendingDown(cfg);
        }
      if (cfg->touch_navigation_claimed)
        {
          double distance = -cfg->touch_navigation.direction * totalDx;
          if (WLNavigationModified(cfg) || distance <= 0 ||
              fabsf(totalDy) > MAX(LMNavigationSlop, distance / LMNavigationDominance))
            WLNavigationEnd(&cfg->touch_navigation, NO);
          else
            WLNavigationUpdate(&cfg->touch_navigation, distance);
          return;
        }
      if (!cfg->touch_moved && hypotf(totalDx, totalDy) > TOUCH_SLOP)
        {
          cfg->touch_moved = YES;
          cfg->last_touch_tap_time = 0;
          [cfg->touch_hold_timer invalidate];
          cfg->touch_hold_timer = nil;
          touchHoldFeedback(cfg, NO);
          if (!cfg->has_primary_touch) return;
        }

      if (cfg->touch_scrolling)
        {
          double sdx = cfg->touch_can_scroll_h ? (double)(cfg->touch_last_x - sx) : 0.0;
          double sdy = cfg->touch_can_scroll_v ? (double)(cfg->touch_last_y - sy) : 0.0;
          cfg->touch_last_x = sx;
          cfg->touch_last_y = sy;
          touchScrollFrame(cfg, win, sx, sy, time, sdx, sdy, NO);
          return;
        }

      if (!cfg->touch_held
          && ((cfg->touch_can_scroll_v && fabsf(totalDy) > TOUCH_SCROLL_SLOP)
              || (cfg->touch_can_scroll_h && fabsf(totalDx) > TOUCH_SCROLL_SLOP)))
        {
          touchCancelTimers(cfg);
          cfg->touch_scrolling = YES;
          cfg->touch_moved = YES;
          cfg->last_touch_tap_time = 0;
          touchCancelActiveMouse(cfg);
          touchEndText(cfg, YES);
          if (!cfg->has_primary_touch) return;
          double sdx = cfg->touch_can_scroll_h ? (double)(cfg->touch_down_x - sx) : 0.0;
          double sdy = cfg->touch_can_scroll_v ? (double)(cfg->touch_down_y - sy) : 0.0;
          cfg->touch_last_x = sx;
          cfg->touch_last_y = sy;
          touchScrollFrame(cfg, win, sx, sy, time, sdx, sdy, NO);
          return;
        }

      // A finger is never quite still. Wait until it means to move, or a hold
      // would end in a small drag instead of a menu.
      if (cfg->touch_sent_down && (cfg->touch_moved || !cfg->touch_allow_long_press))
        {
          touchPostMouse(cfg, win, NSLeftMouseDragged, sx, sy, time,
                         cfg->event_serial, cfg->touch_click_count, BTN_LEFT);
        }
    }
}

static void
touch_handle_frame(void *data, struct wl_touch *wl_touch)
{
  WaylandConfig *cfg = data;
  if (!cfg->touch_zoom_pending && !cfg->zoom.touch) return;
  struct touch_slot *first = touchFindSlot(cfg, cfg->touch_zoom_first);
  struct touch_slot *second = touchFindSlot(cfg, cfg->touch_zoom_second);
  if (!first || !second || first->window != second->window) return;
  CGFloat span = hypot(first->x - second->x, first->y - second->y);
  CGFloat scale = span / cfg->touch_zoom_span;
  CGFloat dx = (first->x + second->x - first->start_x - second->start_x) / 2;
  CGFloat dy = (first->y + second->y - first->start_y - second->start_y) / 2;
  if (cfg->zoom.touch)
    {
      cfg->zoom.translation = NSMakePoint(dx, dy);
      zoomUpdate(cfg, scale);
      return;
    }
  CGFloat change = fabs(span - cfg->touch_zoom_span);
  if (change >= TOUCH_SCROLL_SLOP && change >= hypot(dx, dy))
    {
      struct window *window = first->window;
      NSPoint point = NSMakePoint((first->start_x + second->start_x) / 2,
                                  window->height - (first->start_y + second->start_y) / 2);
      NSView *view = zoomTarget(window, point);
      if (view)
        {
          first->zoom_claimed = second->zoom_claimed = YES;
          touchResetPrimaryState(cfg);
          zoomBegin(cfg, window, view, point, YES);
          if (cfg->zoom.touch)
            {
              cfg->zoom.translation = NSMakePoint(dx, dy);
              zoomUpdate(cfg, scale);
            }
          return;
        }
    }
  else if (hypot(dx, dy) < TOUCH_SCROLL_SLOP) return;
  cfg->touch_zoom_pending = NO;
  touch_handle_motion(cfg, wl_touch, first->time, first->id,
                      wl_fixed_from_double(first->x), wl_fixed_from_double(first->y));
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
