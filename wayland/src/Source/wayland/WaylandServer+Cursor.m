/*
   WaylandServer - Cursor Handling

   Copyright (C) 2020 Free Software Foundation, Inc.

   Author: Riccardo Canalicchio <riccardo.canalicchio(at)gmail.com>
   Date: November 2021

   This file is part of the GNU Objective C Backend Library.

   This library is free software; you can redistribute it and/or
   modify it under the terms of the GNU Lesser General Public
   License as published by the Free Software Foundation; either
   version 2 of the License, or (at your option) any later version.

   This library is distributed in the hope that it will be useful,
   but WITHOUT ANY WARRANTY; without even the implied warranty of
   MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
   Lesser General Public License for more details.

   You should have received a copy of the GNU Lesser General Public
   License along with this library; see the file COPYING.LIB.
   If not, see <http://www.gnu.org/licenses/> or write to the
   Free Software Foundation, 51 Franklin Street, Fifth Floor,
   Boston, MA 02110-1301, USA.
*/

#include "wayland/WaylandServer.h"
#include "wayland/LumenFling.h"
#include "cairo/WaylandCairoShmSurface.h"
#import <AppKit/NSEvent.h>
#import <AppKit/NSView.h>
#import <AppKit/NSWindow.h>
#import <AppKit/NSCursor.h>
#import <AppKit/NSImage.h>
#import <AppKit/NSGraphics.h>
#import <AppKit/NSBitmapImageRep.h>
#import <GNUstepGUI/GSWindowDecorationView.h>
#import <GNUstepGUI/GSTheme.h>
#include <linux/input.h>
#include <math.h>
#include <time.h>
#include "wayland-cursor.h"

// XXX should this be configurable by the user?
#define DOUBLECLICK_DELAY 300
#define DOUBLECLICK_MOVE_THREASHOLD 3

@interface NSWindow (WaylandDecoration)
- (GSWindowDecorationView *)_windowView;
@end

@interface NSObject (LumenNavigationInput)
- (BOOL)lumenBeginNavigation:(NSInteger)direction at:(NSPoint)point;
- (void)lumenUpdateNavigation:(CGFloat)progress;
- (void)lumenEndNavigation:(BOOL)commit;
- (BOOL)lumenNavigationButton:(NSInteger)direction at:(NSPoint)point;
@end

BOOL
WLNavigationModified(WaylandConfig *config)
{
  return (config->modifiers &
      (NSControlKeyMask | NSCommandKeyMask | NSAlternateKeyMask | NSShiftKeyMask)) != 0;
}

BOOL
WLNavigationBegin(struct navigation_gesture *gesture, struct window *window,
                  NSInteger direction, NSPoint point)
{
  id target = GSWindowWithNumber(window->window_id);
  if (![target respondsToSelector:@selector(lumenBeginNavigation:at:)]
      || ![target respondsToSelector:@selector(lumenUpdateNavigation:)]
      || ![target respondsToSelector:@selector(lumenEndNavigation:)]
      || ![target lumenBeginNavigation:direction at:point])
    return NO;
  *gesture = (struct navigation_gesture){window->window_id, direction, YES};
  return YES;
}

void
WLNavigationUpdate(struct navigation_gesture *gesture, CGFloat distance)
{
  if (!gesture->active) return;
  [GSWindowWithNumber(gesture->window) lumenUpdateNavigation:
      MIN(1.0, MAX(0.0, distance / LMNavigationDistance))];
}

void
WLNavigationEnd(struct navigation_gesture *gesture, BOOL commit)
{
  if (!gesture->active) return;
  NSInteger window = gesture->window;
  *gesture = (struct navigation_gesture){0};
  [GSWindowWithNumber(window) lumenEndNavigation:commit];
}

static void
padNavigationCancel(struct pad_navigation *pad)
{
  WLNavigationEnd(&pad->gesture, NO);
  if (pad->axes) pad->rejected = YES;
}

void
WLNavigationForgetWindow(WaylandConfig *config, struct window *window)
{
  if (config->pointer.navigation.gesture.window == window->window_id)
    padNavigationCancel(&config->pointer.navigation);
  if (config->screen_navigation.window == window->window_id)
    WLNavigationEnd(&config->screen_navigation, NO);
  if (config->touch_navigation.window == window->window_id)
    WLNavigationEnd(&config->touch_navigation, NO);
}

static void
pointer_handle_enter(void *data, struct wl_pointer *pointer, uint32_t serial,
		     struct wl_surface *surface, wl_fixed_t sx_w,
		     wl_fixed_t sy_w)
{
  WaylandConfig *wlconfig = data;

  struct window *window = surface ? wl_surface_get_user_data(surface) : NULL;

  if (!window || window->ignoreMouse)
    {
      return;
    }

  WLScrollCancel(wlconfig);
  wlconfig->pointer.navigation = (struct pad_navigation){0};
  wlconfig->pointer.focus = window;
  wlconfig->pointer.enter_serial = serial;

  if (wlconfig->pointer.captured)
    {
      return;
    }

  [(WaylandServer *)GSCurrentServer() initializeMouseIfRequired];


  NSDebugLog(@"[%d] pointer_handle_enter",window->window_id);

  float		 sx = wl_fixed_to_double(sx_w);
  float		 sy = wl_fixed_to_double(sy_w);


  if (window && wlconfig->pointer.serial)
    {
      NSEvent	      *event;
      NSPoint		 eventLocation;
      NSGraphicsContext *gcontext;

      gcontext = GSCurrentContext();
      eventLocation = NSMakePoint(sx, window->height - sy);

      event = [NSEvent enterExitEventWithType:NSMouseEntered
				 location:eventLocation
			    modifierFlags:wlconfig->modifiers
				timestamp:wlconfig->pointer.last_timestamp
			     windowNumber:window->window_id
				  context:gcontext
			      eventNumber:serial
                          trackingNumber:0 userData:NULL];

      [GSCurrentServer() postEvent:event atStart:NO];
    }

  wlconfig->pointer.x = sx;
  wlconfig->pointer.y = sy;
  wlconfig->pointer.serial = serial;
  wlconfig->event_serial = serial;
  /* A surface that passed over a still pointer, such as a notification,
     gives it back with an enter. That is no movement. */
  if ([NSCursor isHiddenUntilMouseMoves])
    [GSCurrentServer() hidecursor];
  else
    [GSCurrentServer() setcursor:wlconfig->cursor];
}

static void
pointer_handle_leave(void *data, struct wl_pointer *pointer, uint32_t serial,
		     struct wl_surface *surface)
{
  WaylandConfig *wlconfig = data;
  if (!wlconfig->zoom.touch) WLZoomCancel(wlconfig);

  if (!surface)
    {
      WLScrollCancel(wlconfig);
      wlconfig->pointer.focus = NULL;
      wlconfig->pointer.enter_serial = 0;
      wlconfig->pointer.serial = serial;
      wlconfig->event_serial = serial;
      return;
    }

  struct window *window = wl_surface_get_user_data(surface);

  if (!window || window->ignoreMouse)
    {
      return;
    }

  if (wlconfig->pointer.focus == NULL)
    {
      return;
    }

  WLScrollCancel(wlconfig);
  [(WaylandServer *)GSCurrentServer() initializeMouseIfRequired];

  if (wlconfig->pointer.focus->window_id == window->window_id
      && wlconfig->pointer.serial)
    {
      if (wlconfig->pointer.captured == NULL)
        {
          window = wlconfig->pointer.focus;
          NSEvent		  *event;
          NSPoint	     eventLocation;
          NSGraphicsContext *gcontext;

          gcontext = GSCurrentContext();

          eventLocation = NSMakePoint(wlconfig->pointer.x, window->height - wlconfig->pointer.y);
          event = [NSEvent enterExitEventWithType:NSMouseExited
                          location:eventLocation
                      modifierFlags:0
                          timestamp:wlconfig->pointer.last_timestamp
                      windowNumber:window->window_id
                          context:gcontext
                      eventNumber:serial
                          trackingNumber:0 userData:NULL];

          [GSCurrentServer() postEvent:event atStart:NO];
        }
      wlconfig->pointer.focus = NULL;
      wlconfig->pointer.enter_serial = 0;
      wlconfig->pointer.serial = serial;
      wlconfig->event_serial = serial;
    }
}

// triggered when the cursor is over a surface
static void
pointer_handle_motion(void *data, struct wl_pointer *pointer, uint32_t time,
		      wl_fixed_t sx_w, wl_fixed_t sy_w)
{
  WaylandConfig *wlconfig = data;
  struct window *focused_window = wlconfig->pointer.focus;

  if (wlconfig->pointer.captured)
    {
      focused_window = wlconfig->pointer.captured;
    }
  if (focused_window == NULL || focused_window->ignoreMouse)
    {
      return;
    }
  float sx = wl_fixed_to_double(sx_w);
  float sy = wl_fixed_to_double(sy_w);

  wlconfig->pointer.last_timestamp = (NSTimeInterval) time / 1000.0;


  [(WaylandServer *)GSCurrentServer() initializeMouseIfRequired];

  if (focused_window && wlconfig->pointer.serial)
    {
      NSEvent	      *event;
      NSEventType	 eventType;
      NSPoint		 eventLocation;
      NSGraphicsContext *gcontext;
      unsigned int	 eventFlags;

      float		 deltaX = sx - wlconfig->pointer.x;
      float		 deltaY = sy - wlconfig->pointer.y;

      gcontext = GSCurrentContext();
      eventLocation = NSMakePoint(sx, focused_window->height - sy);

      eventFlags = wlconfig->modifiers;

      eventType = NSMouseMoved;

      if (wlconfig->pointer.button_state == WL_POINTER_BUTTON_STATE_PRESSED)
        {

          switch (wlconfig->pointer.button)
            {
              case BTN_LEFT:
                eventType = NSLeftMouseDragged;
                break;
              case BTN_RIGHT:
                eventType = NSRightMouseDragged;
                break;
              case BTN_MIDDLE:
                eventType = NSOtherMouseDragged;
                break;
            }
        }

      event = [NSEvent mouseEventWithType:eventType
				 location:eventLocation
			    modifierFlags:eventFlags
				timestamp:wlconfig->pointer.last_timestamp
			     windowNumber:(int) focused_window->window_id
				  context:gcontext
			      eventNumber:time
			       clickCount:0
				 pressure:1.0 // XXX should this be 0 when no button is pressed?
			     buttonNumber:wlconfig->pointer.button
				   deltaX:deltaX
				   deltaY:deltaY
				   deltaZ:0.];

      [GSCurrentServer() postEvent:event atStart:NO];
    }

  wlconfig->pointer.x = sx;
  wlconfig->pointer.y = sy;
}

static void
pointer_handle_button(void *data, struct wl_pointer *pointer, uint32_t serial,
		      uint32_t time, uint32_t button, uint32_t state_w)
{
  WaylandConfig		*wlconfig = data;
  NSEvent			  *event;
  NSEventType		       eventType;
  NSPoint		       eventLocation;
  NSGraphicsContext	    *gcontext;
  unsigned int		       eventFlags;
  float			       deltaX = 0.0;
  float			       deltaY = 0.0;
  int			       clickCount = 1;
  int			       tick;
  int			       buttonNumber;
  enum wl_pointer_button_state state = state_w;

  struct window		*window = wlconfig->pointer.focus;

  if (wlconfig->pointer.captured)
    {
      window = wlconfig->pointer.captured;
    }

  if (window == NULL || window->ignoreMouse)
    {
      return;
    }
  if (state == WL_POINTER_BUTTON_STATE_PRESSED)
    WLScrollCancel(wlconfig);

  if (button == BTN_SIDE || button == BTN_BACK ||
      button == BTN_EXTRA || button == BTN_FORWARD)
    {
      id target = GSWindowWithNumber(window->window_id);
      if (state == WL_POINTER_BUTTON_STATE_PRESSED && !wlconfig->pointer.captured
          && !wlconfig->pointer.button
          && [target respondsToSelector:@selector(lumenNavigationButton:at:)])
        {
          NSInteger direction = (button == BTN_SIDE || button == BTN_BACK) ? -1 : 1;
          NSPoint point = NSMakePoint(wlconfig->pointer.x, window->height - wlconfig->pointer.y);
          [target lumenNavigationButton:direction at:point];
        }
      return;
    }
  [(WaylandServer *)GSCurrentServer() initializeMouseIfRequired];

  gcontext = GSCurrentContext();
  eventLocation
    = NSMakePoint(wlconfig->pointer.x, window->height - wlconfig->pointer.y);
  eventFlags = wlconfig->modifiers;
  NSTimeInterval timestamp = (NSTimeInterval) time / 1000.0;

  if (button != BTN_LEFT && button != BTN_RIGHT && button != BTN_MIDDLE) return;
  if (state == WL_POINTER_BUTTON_STATE_PRESSED)
    {
      wlconfig->pointer.button = button;
      if (window->toplevel && ![GSCurrentServer() handlesWindowDecorations])
        {
          // if the window is a toplevel we check if the event is for resizing or
          // moving the window these actions are delegated to the compositor and
          // therefore we skip forwarding the events to the NSWindow / NSView

          NSWindow *nswindow = GSWindowWithNumber(window->window_id);
          if (nswindow != nil)
            {
              GSWindowDecorationView *decoration = [nswindow _windowView];
              GSStandardWindowDecorationView *wd =
                [decoration isKindOfClass:[GSStandardWindowDecorationView class]]
                  ? (GSStandardWindowDecorationView *)decoration : nil;

              if ([wd pointInTitleBarRect:eventLocation])
                {
                  xdg_toplevel_move(window->toplevel, wlconfig->seat, serial);
                  window->moving = YES;
                  return;
                }
              if ([wd pointInResizeBarRect:eventLocation])
                {
                  GSResizeEdgeMode mode = [wd resizeModeForPoint:eventLocation];

                  uint32_t edges = XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM_RIGHT;

                  if (mode == GSResizeEdgeBottomLeftMode)
                    {
                      edges = XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM_LEFT;
                    }
                  else if (mode == GSResizeEdgeBottomRightMode)
                    {
                      edges = XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM_RIGHT;
                    }
                  else if (mode == GSResizeEdgeBottomMode)
                    {
                      edges = XDG_TOPLEVEL_RESIZE_EDGE_BOTTOM;
                    }

                    xdg_toplevel_resize(window->toplevel, wlconfig->seat, serial,
                                edges);
                    window->resizing = YES;
                    return;
                }
            } // endif nswindow != nil
        } // endif window->toplevel

      if (button == wlconfig->pointer.last_click_button
	  && time - wlconfig->pointer.last_click_time < DOUBLECLICK_DELAY
	  && fabsf(wlconfig->pointer.x - wlconfig->pointer.last_click_x)
	       < DOUBLECLICK_MOVE_THREASHOLD
	  && fabsf(wlconfig->pointer.y - wlconfig->pointer.last_click_y)
	       < DOUBLECLICK_MOVE_THREASHOLD)
	{
          wlconfig->pointer.last_click_time = 0;
          clickCount++;
        }
      else
        {
          wlconfig->pointer.last_click_button = button;
          wlconfig->pointer.last_click_time = time;
          wlconfig->pointer.last_click_x = wlconfig->pointer.x;
          wlconfig->pointer.last_click_y = wlconfig->pointer.y;
        }
      wlconfig->pointer.serial = serial;
      switch (button)
        {
          case BTN_LEFT:
            eventType = NSLeftMouseDown;
            break;
          case BTN_RIGHT:
            eventType = NSRightMouseDown;
            break;
          case BTN_MIDDLE:
            eventType = NSOtherMouseDown;
            break;
        }
    }
  else if (state == WL_POINTER_BUTTON_STATE_RELEASED)
    {
      wlconfig->pointer.serial = 0;
      wlconfig->pointer.button = 0;
      if (window->moving)
        {
          window->moving = NO;
          return;
        }
      if (window->resizing)
        {
          window->resizing = NO;
          return;
        }
      switch (button)
        {
          case BTN_LEFT:
            eventType = NSLeftMouseUp;
            break;
          case BTN_RIGHT:
            eventType = NSRightMouseUp;
            break;
          case BTN_MIDDLE:
            eventType = NSOtherMouseUp;
            break;
        }
    }
  else
    {
      return;
    }
  /* FIXME: unlike in _motion and _axis handlers, the argument used in _button
     is the "serial" of the event, not passed and unavailable in _motion and
     _axis handlers. Is it allowed to pass "serial" as the eventNumber: in
     _button handler, but "time" as the eventNumber: in the _motion and _axis
     handlers? */
  tick = serial;

  /* FIXME: X11 backend uses the XGetPointerMapping()-returned values from
     its map_return argument as constants for buttonNumber. As the variant
     with buttonNumber: seems to be a GNUstep extension, and the value
     internal, it might be ok to just provide libinput constant as we're doing
     here. If this is truly correct, please update this comment to document
     the correctness of doing so. */
  buttonNumber = button;

  event = [NSEvent mouseEventWithType:eventType
			     location:eventLocation
			modifierFlags:eventFlags
			    timestamp:timestamp
			 windowNumber:(int) window->window_id
			      context:gcontext
			  eventNumber:tick
			   clickCount:clickCount
			     pressure:1.0
			 buttonNumber:buttonNumber
			       deltaX:deltaX /* FIXME unused */
			       deltaY:deltaY /* FIXME unused */
			       deltaZ:0.];

  [GSCurrentServer() postEvent:event atStart:NO];

  // store button state for mouse move handlers
  wlconfig->pointer.button_state = state;
  wlconfig->pointer.last_timestamp = timestamp;
  wlconfig->pointer.serial = serial;
  wlconfig->event_serial = serial;

}

/* Scroll normalization.

   The compositor describes one physical motion several ways (axis, discrete
   and value120) and spreads both axes across events. The whole frame is
   collapsed here, once, into a single NSScrollWheel event. Existing
   consumers see the same line deltas as before. Controls that opt in can ask
   the event for the source, unrounded detents or surface units, and the
   per-axis stop. */
#define SCROLL_DETENT   15.0   /* wlroots axis units per wheel detent */
#define SCROLL_GAP      500    /* ms of silence that ends an unstopped gesture */

enum
{
  LumenScrollSourceUnknown = 0,
  LumenScrollSourceWheel = 1,
  LumenScrollSourceFinger = 2,
  LumenScrollSourceContinuous = 3,
  LumenScrollSourceWheelTilt = 4
};

@interface LumenScrollEvent : NSEvent
{
  NSUInteger _source;
  double _detents[2], _surface[2];
  BOOL _stop[2], _momentum;
}
- (void)lumenSetSource:(NSUInteger)source detents:(const double *)detents
               surface:(const double *)surface stop:(const BOOL *)stop
              momentum:(BOOL)momentum;
- (BOOL)lumenIsMouseWheel;
- (BOOL)lumenIsMomentum;
- (NSUInteger)lumenScrollSource;
- (double)lumenDetentsX;
- (double)lumenDetentsY;
- (double)lumenSurfaceDeltaX;
- (double)lumenSurfaceDeltaY;
- (BOOL)lumenStopX;
- (BOOL)lumenStopY;
@end

/* Windows opt in to synthesized momentum. Menus, trays and anything else
   that treats every wheel event as a command never receive it. */
@interface NSObject (LumenScrollMomentum)
- (BOOL)lumenAcceptsScrollMomentum;
- (BOOL)lumenCanContinueScrollAt:(NSPoint)point;
@end

@implementation LumenScrollEvent
- (void)lumenSetSource:(NSUInteger)source detents:(const double *)detents
               surface:(const double *)surface stop:(const BOOL *)stop
              momentum:(BOOL)momentum
{
  int i;
  _source = source;
  for (i = 0; i < 2; i++)
    {
      _detents[i] = detents[i];
      _surface[i] = surface[i];
      _stop[i] = stop[i];
    }
  _momentum = momentum;
}
/* A detent source is a mouse wheel, even when the delta is a fraction. */
- (BOOL)lumenIsMouseWheel
{
  return _source == LumenScrollSourceWheel || _source == LumenScrollSourceWheelTilt;
}
- (BOOL)lumenIsMomentum { return _momentum; }
- (NSUInteger)lumenScrollSource { return _source; }
/* Positive means up or left, like deltaX and deltaY. */
- (double)lumenDetentsX { return 0 - _detents[WL_POINTER_AXIS_HORIZONTAL_SCROLL]; }
- (double)lumenDetentsY { return 0 - _detents[WL_POINTER_AXIS_VERTICAL_SCROLL]; }
/* Logical surface units, unrounded. */
- (double)lumenSurfaceDeltaX { return 0 - _surface[WL_POINTER_AXIS_HORIZONTAL_SCROLL]; }
- (double)lumenSurfaceDeltaY { return 0 - _surface[WL_POINTER_AXIS_VERTICAL_SCROLL]; }
- (BOOL)lumenStopX { return _stop[WL_POINTER_AXIS_HORIZONTAL_SCROLL]; }
- (BOOL)lumenStopY { return _stop[WL_POINTER_AXIS_VERTICAL_SCROLL]; }
@end

static double
scroll_now(void)
{
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec + ts.tv_nsec / 1e9;
}

static void
post_scroll(WaylandConfig *config, struct window *window, NSPoint location,
            double timestamp, uint32_t source, const double *surface,
            const double *detents, const BOOL *stop, BOOL momentum)
{
  [(WaylandServer *)GSCurrentServer() initializeMouseIfRequired];
  /* Wayland is positive down and right, AppKit up and left. One wheel
     detent is one line before the user's multiplier. A finger has no
     detents: 15 units are a line, and fractions are kept. */
  double lines[2];
  int i;
  for (i = 0; i < 2; i++)
    lines[i] = 0 - (source == LumenScrollSourceWheel || source == LumenScrollSourceWheelTilt
                    ? detents[i] : surface[i] / SCROLL_DETENT) * config->mouse_scroll_multiplier;
  LumenScrollEvent *event = (LumenScrollEvent *)
    [LumenScrollEvent mouseEventWithType:NSScrollWheel
                                location:location
                           modifierFlags:config->modifiers
                               timestamp:timestamp
                            windowNumber:window->window_id
                                 context:GSCurrentContext()
                             eventNumber:(NSInteger)(timestamp * 1000)
                              clickCount:1
                                pressure:1.0
                            buttonNumber:0
                                  deltaX:lines[WL_POINTER_AXIS_HORIZONTAL_SCROLL]
                                  deltaY:lines[WL_POINTER_AXIS_VERTICAL_SCROLL]
                                  deltaZ:0.0];
  [event lumenSetSource:source detents:detents surface:surface stop:stop momentum:momentum];
  [GSCurrentServer() postEvent:event atStart:NO];
}

static void
scroll_clear_flywheel(struct scroll_state *state)
{
  state->flywheel_v[0] = state->flywheel_v[1] = 0;
  state->flywheel_time[0] = state->flywheel_time[1] = 0;
  state->flywheel_window = NULL;
}

static void
scroll_stop_momentum(struct scroll_state *state)
{
  int i;
  [state->timer invalidate];
  state->timer = nil;
  state->momentum = NO;
  state->window = NULL;
  state->elapsed = 0;
  for (i = 0; i < 2; i++)
    state->v0[i] = state->distance[i] = state->duration[i] = state->travelled[i] = 0;
}

static void
scroll_forget(struct scroll_state *state, int axis)
{
  state->count[axis] = state->head[axis] = 0;
}

/* Anything that makes the destination or intent uncertain ends the coast
   at once: a wheel scroll, press, key, enter, leave, focus loss. */
static void
scroll_reset(WaylandConfig *config)
{
  padNavigationCancel(&config->pointer.navigation);
  WLNavigationEnd(&config->touch_navigation, NO);
  config->touch_navigation_candidate = NO;
  struct scroll_state *state = &config->pointer.scroll;
  scroll_stop_momentum(state);
  state->modified_fingers = NO;
  scroll_forget(state, 0);
  scroll_forget(state, 1);
}

void
WLScrollCancel(WaylandConfig *config)
{
  scroll_clear_flywheel(&config->pointer.scroll);
  scroll_reset(config);
}

static void
scroll_capture_flywheel(struct scroll_state *state, struct window *window, uint32_t time)
{
  int i;
  if (!state->momentum || !window || state->window != window)
    {
      scroll_clear_flywheel(state);
      return;
    }
  double live = MAX(0.0, scroll_now() - state->start);
  double elapsed = MAX(state->elapsed, live);
  BOOL any = NO;
  for (i = 0; i < 2; i++)
    {
      double v_rem = 0;
      if (state->v0[i]
          && LMScrollFlingEvaluate(state->distance[i], state->duration[i], elapsed, NULL, &v_rem)
          && fabs(v_rem) >= LMScrollFlywheelMin)
        {
          state->flywheel_v[i] = v_rem;
          state->flywheel_time[i] = time;
          any = YES;
        }
      else
        state->flywheel_v[i] = 0;
    }
  state->flywheel_window = any ? window : NULL;
}

static double
output_tick_interval(struct window *window)
{
  int mhz = window && window->output ? window->output->refresh : 0;
  if (mhz < 30000)
    return 1.0 / 60.0;
  if (mhz > 240000)
    mhz = 240000;
  return 1000.0 / (double)mhz;
}

static void
scroll_record(struct scroll_state *state, int axis, uint32_t time, double value)
{
  if (state->count[axis]
      && (int32_t)(time - state->samples[axis][(state->head[axis] + SCROLL_SAMPLES - 1) % SCROLL_SAMPLES].time) > SCROLL_GAP)
    scroll_forget(state, axis);
  if (!state->count[axis])
    state->first[axis] = time;
  state->samples[axis][state->head[axis]].time = time;
  state->samples[axis][state->head[axis]].value = value;
  state->head[axis] = (state->head[axis] + 1) % SCROLL_SAMPLES;
  if (state->count[axis] < SCROLL_SAMPLES)
    state->count[axis]++;
}

/* Signed travel in the last 80 ms divided by the time it took, in units/s.
   A pause before the release counts. A short gesture uses its own span and
   needs two distinct sample times. */
static double
scroll_release_velocity(struct scroll_state *state, int axis, uint32_t stop)
{
  double sum = 0;
  uint32_t distinct = 0, last = 0;
  unsigned i;
  for (i = 0; i < state->count[axis]; i++)
    {
      unsigned at = (state->head[axis] + SCROLL_SAMPLES - state->count[axis] + i) % SCROLL_SAMPLES;
      uint32_t time = state->samples[axis][at].time;
      int32_t age = (int32_t)(stop - time);
      if (age < 0 || age >= (int32_t)LMScrollSampleMs)
        continue;
      if (!distinct || time != last)
        distinct++;
      last = time;
      sum += state->samples[axis][at].value;
    }
  int32_t span = (int32_t)(stop - state->first[axis]);
  if (distinct < 2 || span <= 0)
    return 0;
  double v = sum / (MIN(span, (int32_t)LMScrollSampleMs) / 1000.0);
  return LMScrollClampLaunch(v);
}

static BOOL
scroll_reduced_motion(void)
{
  return [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenReducedMotion"]
         || [[[[NSProcessInfo processInfo] environment] objectForKey:@"LUMEN_REDUCED_MOTION"] boolValue];
}

static BOOL
window_accepts_momentum(struct window *window)
{
  id owner = [NSApp windowWithWindowNumber:window->window_id];
  return [owner respondsToSelector:@selector(lumenAcceptsScrollMomentum)]
         && [owner lumenAcceptsScrollMomentum];
}

@interface LumenScrollTicker : NSObject
+ (void)tick:(NSTimer *)timer;
@end
@implementation LumenScrollTicker
+ (void)tick:(NSTimer *)timer
{
  WaylandConfig *config = [[timer userInfo] pointerValue];
  WLScrollMomentumAdvance(config, scroll_now());
}
@end

static void
scroll_start_momentum(WaylandConfig *config, const double *velocity, uint32_t stamp)
{
  struct scroll_state *state = &config->pointer.scroll;
  struct window *window = config->pointer.focus;
  int i;
  if (!window || window->ignoreMouse || config->pointer.captured
      || config->pointer.button_state == WL_POINTER_BUTTON_STATE_PRESSED
      || (config->modifiers & (NSControlKeyMask | NSCommandKeyMask))
      || scroll_reduced_motion()
      || !window_accepts_momentum(window))
    return;
  scroll_stop_momentum(state);
  BOOL any = NO;
  for (i = 0; i < 2; i++)
    if (velocity[i])
      {
        double dist = LMScrollFlingDistance(velocity[i]);
        double dur = LMScrollFlingDuration(velocity[i]);
        if (dist != 0.0 && dur > 0.0)
          {
            state->v0[i] = velocity[i];
            state->distance[i] = dist;
            state->duration[i] = dur;
            any = YES;
          }
      }
  if (!any)
    return;
  state->momentum = YES;
  state->window = window;
  state->x = config->pointer.x;
  state->y = config->pointer.y;
  state->stamp = stamp;
  state->start = scroll_now();
  state->elapsed = 0;
  state->timer = [NSTimer timerWithTimeInterval:output_tick_interval(window)
      target:[LumenScrollTicker class]
      selector:@selector(tick:) userInfo:[NSValue valueWithPointer:config] repeats:YES];
  NSRunLoop *loop = [NSRunLoop currentRunLoop];
  [loop addTimer:state->timer forMode:NSDefaultRunLoopMode];
  [loop addTimer:state->timer forMode:NSModalPanelRunLoopMode];
  [loop addTimer:state->timer forMode:NSEventTrackingRunLoopMode];
}

/* Elapsed time is measured, never counted in ticks, so travel is the same on
   any refresh rate: s(t) = D(v0) * y(t / T(v0)) along the closed-form spline. */
BOOL
WLScrollMomentumAdvance(WaylandConfig *config, double now)
{
  struct scroll_state *state = &config->pointer.scroll;
  struct window *window = state->window;
  if (!state->momentum)
    return NO;
  if (!window || window != config->pointer.focus || window->ignoreMouse
      || config->pointer.captured || scroll_reduced_motion())
    {
      WLScrollCancel(config);
      return NO;
    }

  double elapsed = MAX(0, now - state->start);
  state->elapsed = elapsed;
  double surface[2] = {0, 0}, detents[2] = {0, 0};
  BOOL stop[2] = {NO, NO}, alive = NO;
  int i;
  for (i = 0; i < 2; i++)
    {
      if (!state->v0[i])
        continue;
      double travelled = 0;
      int running = LMScrollFlingEvaluate(state->distance[i], state->duration[i],
                                          elapsed, &travelled, NULL);
      surface[i] = travelled - state->travelled[i];
      state->travelled[i] = travelled;
      if (!running)
        {
          stop[i] = YES;
          state->v0[i] = state->distance[i] = state->duration[i] = 0;
        }
      else
        alive = YES;
    }
  if (surface[0] || surface[1] || stop[0] || stop[1])
    post_scroll(config, window, NSMakePoint(state->x, window->height - state->y),
                state->stamp / 1000.0 + elapsed, LumenScrollSourceFinger,
                surface, detents, stop, YES);
  if (!alive)
    scroll_stop_momentum(state);
  return alive;
}

static void
scroll_process(WaylandConfig *config, const struct scroll_frame *frame)
{
  struct scroll_state *state = &config->pointer.scroll;
  struct window *window = config->pointer.focus;
  NSUInteger source = frame->has_source ? frame->source + 1 : LumenScrollSourceUnknown;
  BOOL wheel;
  double surface[2] = {0, 0}, detents[2] = {0, 0}, velocity[2] = {0, 0};
  BOOL stop[2] = {NO, NO}, moved = NO, stopped = NO;
  uint32_t time = 0;
  int i;

  /* Only a wheel has notches. Weston omits axis_source but still sends them,
     and counting that step beats guessing from a magnitude. */
  if (source == LumenScrollSourceUnknown)
    for (i = 0; i < 2; i++)
      if (frame->has_value120[i] || frame->has_discrete[i])
        source = LumenScrollSourceWheel;
  wheel = source == LumenScrollSourceWheel || source == LumenScrollSourceWheelTilt;

  for (i = 0; i < 2; i++)
    {
      /* Use one representation of a wheel: value120, then discrete, then
         the calibrated axis value. The companions describe the same notch. */
      if (wheel)
        detents[i] = frame->has_value120[i] ? frame->value120[i] / 120.0
                     : frame->has_discrete[i] ? frame->discrete[i]
                     : frame->value[i] / SCROLL_DETENT;
      surface[i] = frame->value[i] ? frame->value[i] : detents[i] * SCROLL_DETENT;
      stop[i] = frame->stop[i];
      moved = moved || surface[i] || detents[i];
      stopped = stopped || stop[i];
      if (frame->time[i] && (!time || (int32_t)(frame->time[i] - time) > 0))
        time = frame->time[i];
    }
  if (!moved && !stopped)
    return;
  // Ctrl can be released before axis_stop. Samples from modified scrolling
  // must never be reused for a fling on that stop.
  if (source == LumenScrollSourceFinger && moved &&
      (config->modifiers & (NSControlKeyMask | NSCommandKeyMask)))
    {
      WLScrollCancel(config);
      state->modified_fingers = YES;
    }
  if (state->momentum)
    {
      if (source == LumenScrollSourceFinger && moved)
        scroll_capture_flywheel(state, window, time);
      else
        scroll_clear_flywheel(state);
      scroll_stop_momentum(state);
    }

  if (source == LumenScrollSourceFinger && !state->modified_fingers)
    {
      if (state->flywheel_window && state->flywheel_window != window)
        scroll_clear_flywheel(state);
      for (i = 0; i < 2; i++)
        if (surface[i])
          {
            scroll_record(state, i, frame->time[i], surface[i]);
            if (state->flywheel_v[i])
              {
                int32_t dt = (int32_t)(frame->time[i] - state->flywheel_time[i]);
                if ((surface[i] > 0 && state->flywheel_v[i] < 0)
                    || (surface[i] < 0 && state->flywheel_v[i] > 0)
                    || dt < 0 || dt > (int32_t)LMScrollFlywheelWindowMs)
                  state->flywheel_v[i] = 0;
              }
          }
    }
  if (stopped && source == LumenScrollSourceFinger && !state->modified_fingers)
    {
      BOOL flick = NO;
      for (i = 0; i < 2; i++)
        if (stop[i])
          {
            uint32_t at = frame->stop_time[i] ? frame->stop_time[i] : time;
            double v_rel = scroll_release_velocity(state, i, at);
            if (v_rel && state->flywheel_v[i] && state->flywheel_window == window)
              {
                int32_t dt = (int32_t)(at - state->flywheel_time[i]);
                if (dt >= 0 && dt <= (int32_t)LMScrollFlywheelWindowMs)
                  v_rel = LMScrollFlingBoost(v_rel, state->flywheel_v[i]);
              }
            state->flywheel_v[i] = 0;
            velocity[i] = v_rel;
            flick = flick || velocity[i];
          }
      if (!state->flywheel_v[0] && !state->flywheel_v[1])
        state->flywheel_window = NULL;
      if (flick)
        scroll_start_momentum(config, velocity, time);
    }
  if (stopped && source == LumenScrollSourceFinger) state->modified_fingers = NO;
  if (stopped)
    for (i = 0; i < 2; i++)
      if (stop[i])
        scroll_forget(state, i);
  if (source != LumenScrollSourceFinger && moved)
    {
      state->modified_fingers = NO;
      scroll_clear_flywheel(state);
      scroll_forget(state, 0);
      scroll_forget(state, 1);
    }

  if (!moved || !window || window->ignoreMouse)
    return;
  post_scroll(config, window, NSMakePoint(config->pointer.x, window->height - config->pointer.y),
              time / 1000.0, source, surface, detents, stop, NO);
}

// Catch immediately, but keep the interrupted speed for a second flick
// only when the new contact lands in the same scrollable pane.
void
WLScrollTouchBegin(WaylandConfig *config, struct window *window, NSPoint point, uint32_t time)
{
  struct scroll_state *state = &config->pointer.scroll;
  NSWindow *owner = GSWindowWithNumber(window->window_id);
  if (state->momentum && state->window == window
      && [owner respondsToSelector:@selector(lumenCanContinueScrollAt:)]
      && [owner lumenCanContinueScrollAt:point])
    scroll_capture_flywheel(state, window, time);
  else
    scroll_clear_flywheel(state);
  scroll_reset(config);
}

void
WLScrollTouchFrame(WaylandConfig *config, struct window *window,
                   float x, float y, uint32_t time,
                   double dx, double dy, BOOL stop)
{
  if (!config || !window || window->ignoreMouse)
    return;
  config->pointer.focus = window;
  config->pointer.x = x;
  config->pointer.y = y;
  struct scroll_frame frame = {0};
  frame.has_source = YES;
  frame.source = WL_POINTER_AXIS_SOURCE_FINGER;
  frame.value[WL_POINTER_AXIS_HORIZONTAL_SCROLL] = dx;
  frame.value[WL_POINTER_AXIS_VERTICAL_SCROLL] = dy;
  frame.time[WL_POINTER_AXIS_HORIZONTAL_SCROLL] = time;
  frame.time[WL_POINTER_AXIS_VERTICAL_SCROLL] = time;
  if (stop)
    {
      frame.stop[WL_POINTER_AXIS_HORIZONTAL_SCROLL] = YES;
      frame.stop[WL_POINTER_AXIS_VERTICAL_SCROLL] = YES;
      frame.stop_time[WL_POINTER_AXIS_HORIZONTAL_SCROLL] = time;
      frame.stop_time[WL_POINTER_AXIS_VERTICAL_SCROLL] = time;
    }
  scroll_process(config, &frame);
}

/* Two-finger scrolling reaches Wayland as finger axes. Track their stops
   even when the compositor sends a stop frame without axis_source. */
static BOOL
padNavigationFrame(WaylandConfig *config, const struct scroll_frame *frame)
{
  struct pad_navigation *pad = &config->pointer.navigation;
  struct window *window = config->pointer.focus;
  const unsigned x = WL_POINTER_AXIS_HORIZONTAL_SCROLL, y = WL_POINTER_AXIS_VERTICAL_SCROLL;
  if ((frame->has_source && frame->source != WL_POINTER_AXIS_SOURCE_FINGER)
      || (!frame->has_source && (frame->value[x] || frame->value[y])))
    {
      padNavigationCancel(pad);
      *pad = (struct pad_navigation){0};
      return NO;
    }

  if (frame->value[x] || frame->value[y])
    {
      uint32_t time = frame->value[x] ? frame->time[x] : frame->time[y];
      if (pad->axes && !pad->claimed && time - pad->time > SCROLL_GAP)
        {
          padNavigationCancel(pad);
          *pad = (struct pad_navigation){0};
        }
      if (!pad->axes)
        {
          id target = window ? GSWindowWithNumber(window->window_id) : nil;
          pad->rejected = ![target respondsToSelector:@selector(lumenBeginNavigation:at:)]
              || !WLInputSetting(@"swipeNavigation") || !WLInputSetting(@"padTwoFinger");
          if (!pad->rejected) pad->inverted = WLInputSetting(@"padNatural");
        }
      pad->time = time;
      if (frame->value[x]) pad->axes |= 1u << x;
      if (frame->value[y]) pad->axes |= 1u << y;
      if (!window || window->ignoreMouse || config->pointer.captured || config->pointer.button
          || WLNavigationModified(config) || config->pointer.pinching || config->has_primary_touch)
        padNavigationCancel(pad);

      if (!pad->rejected)
        {
          pad->dx += frame->value[x] * (pad->inverted ? -1 : 1);
          pad->dy += fabs(frame->value[y]);
          if (!pad->claimed && MAX(fabs(pad->dx), pad->dy) >= LMNavigationSlop)
            {
              NSPoint point = NSMakePoint(config->pointer.x, window->height - config->pointer.y);
              if (fabs(pad->dx) >= LMNavigationDominance * pad->dy &&
                  WLNavigationBegin(&pad->gesture, window, pad->dx > 0 ? -1 : 1, point))
                {
                  pad->claimed = YES;
                  struct scroll_state *scroll = &config->pointer.scroll;
                  scroll_stop_momentum(scroll);
                  scroll_clear_flywheel(scroll);
                  scroll_forget(scroll, x);
                  scroll_forget(scroll, y);
                }
              else
                pad->rejected = YES;
            }
          if (pad->gesture.active)
            {
              double distance = -pad->gesture.direction * pad->dx;
              if (distance <= 0 || pad->dy > MAX(LMNavigationSlop, distance / LMNavigationDominance))
                padNavigationCancel(pad);
              else
                WLNavigationUpdate(&pad->gesture, distance);
            }
        }
    }

  BOOL claimed = pad->claimed;
  if (pad->axes && (frame->stop[x] || frame->stop[y]))
    {
      if (frame->stop[x]) pad->axes &= ~(1u << x);
      if (frame->stop[y]) pad->axes &= ~(1u << y);
      if (!pad->axes)
        {
          BOOL commit = window && !window->ignoreMouse &&
              window->window_id == pad->gesture.window && !WLNavigationModified(config) &&
              -pad->gesture.direction * pad->dx >= LMNavigationDistance;
          WLNavigationEnd(&pad->gesture, commit);
          *pad = (struct pad_navigation){0};
        }
    }
  return claimed;
}

/* An optional axis_source belongs to the entire frame. It may arrive
   after the movement, and must never carry over into a later frame. */
static void
pointer_handle_frame(void *data, struct wl_pointer *pointer)
{
  WaylandConfig *config = data;
  struct scroll_frame frame = config->pointer.scroll.frame;
  config->pointer.scroll.frame = (struct scroll_frame){0};
  if ((config->touch_navigation_candidate || config->touch_navigation.active)
      && (frame.value[0] || frame.value[1] || frame.has_value120[0] || frame.has_value120[1]
          || frame.has_discrete[0] || frame.has_discrete[1]))
    {
      config->touch_navigation_candidate = NO;
      WLNavigationEnd(&config->touch_navigation, NO);
    }
  if (!padNavigationFrame(config, &frame)) scroll_process(config, &frame);
}

// Source information for scroll and other axes.
static void
pointer_handle_axis_source(void *data, struct wl_pointer *pointer,
			   uint32_t axis_source)
{
  WaylandConfig *config = data;
  config->pointer.scroll.frame.has_source = YES;
  config->pointer.scroll.frame.source = axis_source;
}

// A finger left the touchpad. Its release velocity may start a flick.
static void
pointer_handle_axis_stop(void *data, struct wl_pointer *pointer, uint32_t time,
			 uint32_t axis)
{
  WaylandConfig *config = data;
  if (axis > WL_POINTER_AXIS_HORIZONTAL_SCROLL)
    return;
  config->pointer.scroll.frame.stop[axis] = YES;
  config->pointer.scroll.frame.stop_time[axis] = time;
}

// Wheel notches before version 8. Newer compositors send value120 instead.
static void
pointer_handle_axis_discrete(void *data, struct wl_pointer *pointer,
			     uint32_t axis, int discrete)
{
  WaylandConfig *config = data;
  if (axis > WL_POINTER_AXIS_HORIZONTAL_SCROLL)
    return;
  config->pointer.scroll.frame.discrete[axis] += discrete;
  config->pointer.scroll.frame.has_discrete[axis] = YES;
}

// High-resolution wheel: 120 is one notch. Fractions are summed, not rounded.
static void
pointer_handle_axis_value120(void *data, struct wl_pointer *pointer,
			     uint32_t axis, int32_t value120)
{
  WaylandConfig *config = data;
  if (axis > WL_POINTER_AXIS_HORIZONTAL_SCROLL)
    return;
  config->pointer.scroll.frame.value120[axis] += value120;
  config->pointer.scroll.frame.has_value120[axis] = YES;
}

static void
pointer_handle_axis(void *data, struct wl_pointer *pointer, uint32_t time,
                    uint32_t axis, wl_fixed_t value)
{
  WaylandConfig *config = data;
  if (axis > WL_POINTER_AXIS_HORIZONTAL_SCROLL)
    return;

  /* Seats older than version 5 have no frame event. */
  if (config->seat_version < WL_POINTER_FRAME_SINCE_VERSION)
    {
      struct scroll_frame frame = {0};
      frame.value[axis] = wl_fixed_to_double(value);
      frame.time[axis] = time;
      scroll_process(config, &frame);
      return;
    }

  config->pointer.scroll.frame.value[axis] += wl_fixed_to_double(value);
  config->pointer.scroll.frame.time[axis] = time;
}

const struct wl_pointer_listener pointer_listener = {
  .enter = pointer_handle_enter,
  .leave = pointer_handle_leave,
  .motion = pointer_handle_motion,
  .button = pointer_handle_button,
  .axis = pointer_handle_axis,
  .frame = pointer_handle_frame,
  .axis_source = pointer_handle_axis_source,
  .axis_stop = pointer_handle_axis_stop,
  .axis_discrete = pointer_handle_axis_discrete,
#ifdef WL_POINTER_AXIS_VALUE120_SINCE_VERSION
  .axis_value120 = pointer_handle_axis_value120,
#endif
};

@implementation
WaylandServer (Cursor)
- (NSPoint)mouselocation
{
  int aScreen = -1;

  if (wl_list_length(&wlconfig->output_list) == 0)
    {
      return NSZeroPoint;
    }
  struct output *output = (struct output *)wlconfig->output_list.next;
  aScreen = output->server_output_id;

  if (aScreen < 0)
    {
      // No outputs in the wl_list.
      return NSZeroPoint;
    }

  return [self mouseLocationOnScreen:aScreen window:NULL];
}

- (NSPoint)mouseLocationOnScreen:(int)aScreen window:(int *)win
{
  struct window *window = wlconfig->pointer.focus;
  struct output *output;

  if (!window)
    {
      if (win) *win = 0;
      return NSMakePoint(-1, -1);
    }
  if (win)
    {
      *win = window->window_id;
    }
  NSWindow *nswindow = GSWindowWithNumber(window->window_id);
  if (nswindow != nil)
    {
      NSRect frame = [nswindow frame];
      return NSMakePoint(frame.origin.x + wlconfig->pointer.x,
                         frame.origin.y + (window->height - wlconfig->pointer.y));
    }

  float x = wlconfig->pointer.x + window->pos_x;
  float y = wlconfig->pointer.y + window->pos_y;
  wl_list_for_each(output, &wlconfig->output_list, link)
  {
    if (output->server_output_id == aScreen)
      {
        y = output->height - y;
        break;
      }
  }
  return NSMakePoint(x, y);
}

- (BOOL)capturemouse:(int)win
{
  struct window *window = get_window_with_id(wlconfig, win);
  wlconfig->pointer.captured = window;
  return YES;
}

- (void)releasemouse
{
  wlconfig->pointer.captured = NULL;
}

- (void)setMouseLocation:(NSPoint)mouseLocation onScreen:(int)aScreen
{
  NSDebugLog(@"setMouseLocation: not supported");
}

- (void)hidecursor
{
  if (!wlconfig->pointer.wlpointer || !wlconfig->pointer.focus || !wlconfig->pointer.enter_serial)
    return;
  // to hide the cursor we set a NULL surface
  wl_pointer_set_cursor(wlconfig->pointer.wlpointer, wlconfig->pointer.enter_serial,
			NULL, 0, 0);
}

- (void)showcursor
{
  [self setcursor:wlconfig->cursor];
}

- (void)standardcursor:(int)style :(void **)cid
{

  [self initializeMouseIfRequired];

  char * cursor_name = "";

  switch (style)
    {
    case GSArrowCursor:
      cursor_name = "left_ptr";
      break;
    case GSIBeamCursor:
      cursor_name = "xterm";
      break;
    case GSDragLinkCursor:
      cursor_name = "dnd-link";
      break;
    case GSOperationNotAllowedCursor:
      cursor_name = "X_cursor";
      break;
    case GSDragCopyCursor:
      cursor_name = "dnd-copy";
      break;
    case GSPointingHandCursor:
      cursor_name = "hand";
      break;
    case GSResizeLeftCursor:
      cursor_name = "left_side";
      break;
    case GSResizeRightCursor:
      cursor_name = "right_side";
      break;
    case GSResizeLeftRightCursor:
      cursor_name = "sb_h_double_arrow";
      break;
    case GSCrosshairCursor:
      cursor_name = "crosshair";
      break;
    case GSResizeUpCursor:
      cursor_name = "top_side";
      break;
    case GSResizeDownCursor:
      cursor_name = "bottom_side";
      break;
    case GSResizeUpDownCursor:
      cursor_name = "sb_v_double_arrow";
      break;
    case GSDisappearingItemCursor:
      cursor_name = "pirate";
      break;
    case GSContextualMenuCursor:
      break;
    case GSGreenArrowCursor:
      break;
    case GSClosedHandCursor:
      break;
    case GSOpenHandCursor:
      break;
    }
  if (strlen(cursor_name) != 0)
    {
      NSDebugLog(@"load cursor from theme for style %d: %s", style,
		 cursor_name);
      struct cursor *wayland_cursor = calloc(1, sizeof(struct cursor));

      wayland_cursor->cursor
	= wl_cursor_theme_get_cursor(wlconfig->cursor_theme, cursor_name);

      if (!wayland_cursor->cursor || !wayland_cursor->cursor->image_count)
        {
          free(wayland_cursor);
          *cid = NULL;
          return;
        }
      wayland_cursor->image = wayland_cursor->cursor->images[0];
      wayland_cursor->buffer
	= wl_cursor_image_get_buffer(wayland_cursor->image);

      *cid = wayland_cursor;
    }
  else
    {
      NSDebugLog(@"unable to load cursor from theme for style %d", style);
    }
}

- (void)imagecursor:(NSPoint)hotp :(NSImage *)image :(void **)cid
{
  NSBitmapImageRep* raw_img = [NSBitmapImageRep imageRepWithData:[image TIFFRepresentation]];
  unsigned char *data = [raw_img bitmapData];
  NSSize imageSize = NSMakeSize(raw_img.pixelsWide, raw_img.pixelsHigh);
  int width = imageSize.width;
  int height = imageSize.height;

  struct pool_buffer *pbuffer
    = createShmBuffer(width, height, wlconfig->shm);

  if (!pbuffer || !data || [raw_img bytesPerPlane] > pbuffer->size)
    {
      if (pbuffer) releaseCursorBuffer(pbuffer);
      *cid = NULL;
      return;
    }
  memcpy(pbuffer->data, data, [raw_img bytesPerPlane]);

  struct cursor * wayland_cursor = calloc(1, sizeof(struct cursor));

  struct wl_cursor * cursor = malloc(sizeof(struct wl_cursor));
  cursor->image_count = 1;
  cursor->name = "custom";
  struct wl_cursor_image * cursor_image = malloc(sizeof(struct wl_cursor_image));
  cursor->images = malloc(sizeof *cursor->images);
  cursor->images[0] = cursor_image;
  cursor_image->width = width;
  cursor_image->height = height;
  cursor_image->hotspot_x = hotp.x;
  cursor_image->hotspot_y = hotp.y;

  wayland_cursor->cursor = cursor;
  wayland_cursor->image = cursor_image;
  wayland_cursor->custom = pbuffer;
  wayland_cursor->buffer = pbuffer->buffer;
  *cid = wayland_cursor;
}

- (void)setcursorcolor:(NSColor *)fg :(NSColor *)bg :(void *)cid
{
  NSLog(@"Call to obsolete method -setcursorcolor:::");
  [self recolorcursor:fg:bg:cid];
  [self setcursor:cid];
}

- (void) recolorcursor:(NSColor *)fg :(NSColor *)bg :(void*) cid
{
  // TODO recolorcursor
  NSDebugLog(@"recolorcursor");
}

- (void)setcursor:(void *)cid
{
  struct cursor *wayland_cursor = cid;
  if (wayland_cursor == NULL)
    {
      return;
    }
  if (wayland_cursor->cursor == NULL)
    {
      return;
    }
  if (wayland_cursor->image == NULL)
    {
      return;
    }
  if (wayland_cursor->buffer == NULL)
    {
      return;
    }

  // A cursor can be decoded from a nib before the seat has a pointer.
  // The backend owns a single cursor surface shared by all cursor images.
  wlconfig->cursor = wayland_cursor;
  if (!wlconfig->pointer.wlpointer || !wlconfig->cursor_surface
      || !wlconfig->pointer.focus || !wlconfig->pointer.enter_serial) return;
  wl_pointer_set_cursor(wlconfig->pointer.wlpointer, wlconfig->pointer.enter_serial,
            wlconfig->cursor_surface,
            wayland_cursor->image->hotspot_x,
            wayland_cursor->image->hotspot_y);

  if (wayland_cursor->custom) wayland_cursor->custom->busy = true;
  wl_surface_attach(wlconfig->cursor_surface, wayland_cursor->buffer, 0, 0);
  wl_surface_damage(wlconfig->cursor_surface, 0, 0,
                  wayland_cursor->image->width, wayland_cursor->image->height);
  wl_surface_commit(wlconfig->cursor_surface);
}

- (void)freecursor:(void *)cid
{
  // the cursor should be deallocated
  struct cursor * c = cid;
  if (!c) return;
  if (c == wlconfig->cursor) wlconfig->cursor = NULL;
  // Standard images and their buffers belong to the Wayland cursor theme.
  if (c->custom)
    {
      releaseCursorBuffer(c->custom);
      free(c->image);
      free(c->cursor->images);
      free(c->cursor);
    }
  free(cid);
}

- (void)setIgnoreMouse:(BOOL)ignoreMouse :(int)win
{
  struct window *window = get_window_with_id(wlconfig, win);
  if (window)
    {
      window->ignoreMouse = ignoreMouse;
    }
}

- (void)initializeMouseIfRequired
{
  if (!_mouseInitialized)
    {
      [self initializeMouse];
    }
}

- (void)initializeMouse
{
  _mouseInitialized = YES;

  wlconfig->cursor_theme =
    wl_cursor_theme_load(NULL, 24, wlconfig->shm);

  wlconfig->cursor_surface
    = wl_compositor_create_surface(wlconfig->compositor);

  // default cursor used for show/hide
  struct cursor *wayland_cursor;
  [self standardcursor:GSArrowCursor :(void **)&wayland_cursor];
  [self setcursor:wayland_cursor];

  [self mouseOptionsChanged:nil];
  [[NSDistributedNotificationCenter defaultCenter]
    addObserver:self
       selector:@selector(mouseOptionsChanged:)
	   name:NSUserDefaultsDidChangeNotification
	 object:nil];
}

- (void)mouseOptionsChanged:(NSNotification *)aNotif
{
  NSUserDefaults *defs = [NSUserDefaults standardUserDefaults];

  wlconfig->mouse_scroll_multiplier =
    [defs integerForKey:@"GSMouseScrollMultiplier"];
  if (wlconfig->mouse_scroll_multiplier < 0.0001f)
    {
      wlconfig->mouse_scroll_multiplier = 1.0f;
    }
}
@end
