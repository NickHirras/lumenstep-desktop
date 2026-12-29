// SPDX-License-Identifier: LGPL-2.1-or-later
// One commit for each frame the compositor shows.
//
// Every commit asks the compositor to say when it has shown it. Until it
// does, what AppKit draws stays in the window's own image, and goes out as
// one commit when the answer comes. A view that moves asks to be redrawn at
// that moment too, so it steps at the display's own rate, whatever that is.
//
// A compositor says nothing about a window that nobody can see: minimized, on
// another workspace, covered whole, or on a screen that is off. Such a window
// is sent a picture, and its views a step, a few times a second instead, so
// that what it shows is close to current when it comes back and its motion
// still reaches the end.

#include <time.h>
#include <Foundation/NSTimer.h>
#include <AppKit/NSView.h>
#include "cairo/WaylandCairoShmSurface.h"

/* How long a frame may take before the window counts as out of sight. */
#define FRAME_LATE 0.25

static NSArray *
frameModes(void)
{
  return [NSArray arrayWithObjects:NSDefaultRunLoopMode, NSModalPanelRunLoopMode,
                                   NSEventTrackingRunLoopMode, nil];
}

static double
frameNow(void)
{
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec + ts.tv_nsec / 1e9;
}

static BOOL pictureLate(struct window *window, double now); // Pictures.inc

@interface WaylandServer (Frames)
- (void)lumenPresentQueued:(NSNumber *)number;
- (void)lumenAskFrame:(NSNumber *)number;
- (void)lumenFramesLate:(NSTimer *)timer;
@end

/* Let AppKit update windows first. A zero-delay timer per frame leaves
   expired timers in GNUstep's modal and tracking modes while they are idle. */
static void
afterWindowUpdate(struct window *window, SEL selector)
{
  [[NSRunLoop currentRunLoop] performSelector:selector
                                      target:window->instance
                                    argument:[NSNumber numberWithInt:window->window_id]
                                       order:NSUpdateWindowsRunLoopOrdering + 1
                                       modes:frameModes()];
}

/* The compositor has shown the last commit, or will not say. */
static void
frameShown(struct window *window)
{
  NSArray *views = window->frame_views;
  window->frame_views = nil;
  NSView *view;
  for (view in views) [view setNeedsDisplay:YES];
  if (window->frame_queued)
    {
      // The views draw before this turn of the run loop ends, and their
      // flush takes what is queued with it. Send it alone if they do not.
      if ([views count])
        afterWindowUpdate(window, @selector(lumenPresentQueued:));
      else
        [(WaylandCairoShmSurface *)window->wcs present];
    }
  [views release];
}

static void
frameDone(void *data, struct wl_callback *callback, uint32_t time)
{
  struct window *window = data;
  wl_callback_destroy(callback);
  if (window->frame != callback) return;
  window->frame = NULL;
  frameShown(window);
}

static const struct wl_callback_listener frameListener = { .done = frameDone };

void
WLFrameWait(struct window *window)
{
  WaylandConfig *config = window->wlconfig;
  if (config->frameTimer) return;
  config->frameTimer = [NSTimer timerWithTimeInterval:FRAME_LATE
                                               target:window->instance
                                             selector:@selector(lumenFramesLate:)
                                             userInfo:nil
                                              repeats:YES];
  NSRunLoop *loop = [NSRunLoop currentRunLoop];
  NSString *mode;
  for (mode in frameModes()) [loop addTimer:config->frameTimer forMode:mode];
}

void
WLFrameRequest(struct window *window)
{
  if (!window->surface) return;
  if (!window->frame)
    {
      window->frame = wl_surface_frame(window->surface);
      wl_callback_add_listener(window->frame, &frameListener, window);
      window->frame_since = frameNow();
    }
  if (window->frame_views) WLFrameWait(window);
}

void
WLFrameForget(struct window *window)
{
  NSRunLoop *loop = [NSRunLoop currentRunLoop];
  NSNumber *number = [NSNumber numberWithInt:window->window_id];
  [loop cancelPerformSelector:@selector(lumenAskFrame:) target:window->instance argument:number];
  [loop cancelPerformSelector:@selector(lumenPresentQueued:) target:window->instance argument:number];
  if (window->frame)
    {
      wl_callback_destroy(window->frame);
      window->frame = NULL;
    }
  window->frame_queued = NO;
  window->frame_asked = NO;
  window->presented = NO;
  // A window that is shown again draws its views where their motion has got to.
  [window->frame_views release];
  window->frame_views = nil;
}

@implementation WaylandServer (Frames)

/* Redraw a view when the compositor has shown the window's last frame. NO for
   a window that is not on a screen: the caller keeps its own time then. */
- (BOOL)lumenRedraw:(NSView *)view atFrameOfWindow:(int)win
{
  struct window *window = get_window_with_id(wlconfig, win);
  if (!view || !window || window->terminated || !window->surface || !window->configured
      || !window->presented)
    return NO;
  if (!window->frame_views) window->frame_views = [NSMutableArray new];
  if ([window->frame_views indexOfObjectIdenticalTo:view] == NSNotFound)
    [window->frame_views addObject:view];
  if (window->frame)
    WLFrameWait(window);
  else if (!window->frame_asked)
    {
      // A view asks while it draws, and the commit that follows asks the
      // compositor. Ask alone only if nothing is drawn in this turn.
      window->frame_asked = YES;
      afterWindowUpdate(window, @selector(lumenAskFrame:));
    }
  return YES;
}

/* Whether the compositor has yet to show the window's last commit. A view
   with something new to show draws at once when it has, and asks to be
   redrawn at the frame when it has not. */
- (BOOL)lumenAwaitsFrameOfWindow:(int)win
{
  struct window *window = get_window_with_id(wlconfig, win);
  return window && !window->terminated && window->frame != NULL;
}

- (void)lumenAskFrame:(NSNumber *)number
{
  struct window *window = get_window_with_id(wlconfig, [number intValue]);
  if (!window || window->terminated) return;
  window->frame_asked = NO;
  if (!window->frame_views || window->frame || !window->surface || !window->configured) return;
  WLFrameRequest(window);
  wl_surface_commit(window->surface);
  wl_display_flush(wlconfig->display);
}

- (void)lumenPresentQueued:(NSNumber *)number
{
  struct window *window = get_window_with_id(wlconfig, [number intValue]);
  if (!window || window->terminated || !window->frame_queued || window->frame) return;
  [(WaylandCairoShmSurface *)window->wcs present];
}

- (void)lumenFramesLate:(NSTimer *)timer
{
  double now = frameNow();
  BOOL waiting = NO;
  struct window *window;
  wl_list_for_each(window, &wlconfig->window_list, link)
    {
      if (pictureLate(window, now)) waiting = YES;
      if (!window->frame || (!window->frame_queued && !window->frame_views)) continue;
      if (now - window->frame_since >= FRAME_LATE)
        {
          wl_callback_destroy(window->frame);
          window->frame = NULL;
          frameShown(window);
        }
      waiting = YES;
    }
  if (!waiting)
    {
      [timer invalidate];
      wlconfig->frameTimer = nil;
    }
}

@end
