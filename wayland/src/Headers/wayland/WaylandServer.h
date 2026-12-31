/* <title>WaylandServer</title>

   <abstract>Backend server using Wayland.</abstract>

   Copyright (C) 2020 Free Software Foundation, Inc.

   Author: Sergio L. Pascual <slp@sinrega.org>
   Rewrite: Riccardo Canalicchio <riccardo.canalicchio(at)gmail.com>
   Date: February 2016

   This file is part of the GNUstep Backend.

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

#ifndef _WaylandServer_h_INCLUDE
#define _WaylandServer_h_INCLUDE

#include "config.h"

#include <GNUstepGUI/GSDisplayServer.h>
#include <wayland-client.h>
#include <wayland-cursor.h>
#include <cairo/cairo.h>
#include <xkbcommon/xkbcommon.h>
#include <xkbcommon/xkbcommon-compose.h>

#include "cairo/CairoSurface.h"

#include "wayland/xdg-shell-client-protocol.h"
#include "wayland/wlr-layer-shell-client-protocol.h"

@class NSView;
@class WaylandCairoShmSurface;

/* One wl_pointer frame. Axis, discrete and value120 describe the same
   motion, so the normalizer reads only one of them per axis. */
struct scroll_frame
{
  double   value[2];
  double   value120[2];
  int      discrete[2];
  uint32_t time[2];
  uint32_t stop_time[2];
  BOOL     has_source, has_value120[2], has_discrete[2], stop[2];
  uint32_t source;
};

#define SCROLL_SAMPLES 32

/* Scroll state owned by the seat: the frame being collected, the recent
   finger samples used to estimate a flick, and the momentum it started. */
struct scroll_state
{
  struct scroll_frame frame;
  struct { uint32_t time; double value; } samples[2][SCROLL_SAMPLES];
  unsigned count[2], head[2];
  uint32_t first[2];

  BOOL           modified_fingers;
  BOOL		 momentum;
  double	 v0[2], distance[2], duration[2], travelled[2], start, elapsed;
  double	 flywheel_v[2];
  uint32_t	 flywheel_time[2];
  struct window *flywheel_window;
  uint32_t	 stamp;
  struct window *window;
  float		 x, y;
  NSTimer	*timer;
};

struct navigation_gesture
{
  NSInteger window;
  NSInteger direction;
  BOOL active;
};

struct pad_navigation
{
  struct navigation_gesture gesture;
  double dx, dy;
  uint32_t time;
  unsigned axes;
  BOOL rejected, claimed, inverted;
};

struct pointer
{
  struct wl_pointer *wlpointer;
  float		     x;
  float		     y;
  uint32_t	     last_click_button;
  uint32_t	     last_click_time;
  float		     last_click_x;
  float		     last_click_y;

  uint32_t		       button;
  NSTimeInterval	   last_timestamp;
  enum wl_pointer_button_state button_state;

  struct scroll_state scroll;
  struct pad_navigation navigation;
  BOOL pinching;

  uint32_t	 serial;
  uint32_t	 enter_serial;
  struct window *focus;
  struct window *captured;

};

struct cursor
{
  struct wl_cursor *cursor;
  struct pool_buffer *custom;
  struct wl_cursor_image *image;
  struct wl_buffer *buffer;
};

typedef struct _WaylandConfig
{
  struct wl_display	    *display;
  struct wl_registry	     *registry;
  struct wl_compositor       *compositor;
  struct wl_shell		  *shell;
  struct wl_shm		*shm;
  struct wl_seat		 *seat;
  struct wl_keyboard	     *keyboard;
  struct xdg_wm_base	     *wm_base;
  struct zwlr_layer_shell_v1 *layer_shell;
  struct wl_subcompositor *subcompositor;
  struct wp_viewporter *viewporter;
  int seat_version;
  uint32_t preferred_seat;

  struct wl_list output_list;
  int		 output_count;
  struct wl_list window_list;
  int		 window_count;
  int		 last_window_id;

// last event serial from pointer or keyboard
  uint32_t	 event_serial;


// cursor
  struct wl_cursor_theme *cursor_theme;
  struct cursor *cursor;
  struct wl_surface *cursor_surface;

// pointer
  struct pointer      pointer;
  float mouse_scroll_multiplier;

  struct wl_data_device_manager *data_manager;
  id drag;
  struct window *keyboard_focus;
  struct zxdg_decoration_manager_v1 *decorations;
  struct org_kde_kwin_appmenu_manager *appmenu_manager;
  uint32_t beside_name;
  struct lumen_beside_v1 *beside_navigation;
  struct navigation_gesture screen_navigation;
  struct xdg_activation_v1 *activation;
  struct zwp_keyboard_shortcuts_inhibit_manager_v1 *shortcutsInhibitManager;

// tablet-v2, for applications with pen views
  uint32_t tablet_manager_name;
  struct zwp_tablet_manager_v2 *tablet_manager;
  struct zwp_tablet_seat_v2 *tablet_seat;
  struct wl_list pen_tools;
  struct wl_list tablets;

  uint32_t gestures_name;
  struct zwp_pointer_gestures_v1 *gestures;
  struct zwp_pointer_gesture_pinch_v1 *pointer_pinch;
  struct zoom_gesture {
    NSView *view;
    struct window *window;
    NSPoint anchor, translation;
    CGFloat initial, current;
    BOOL touch;
  } zoom;

// touch
  struct wl_touch *touch;
  struct touch_slot {
    BOOL active, zoom_claimed;
    int32_t id;
    struct window *window;
    NSView *target;  // retained while this finger belongs to an opt-in view
    float x, y;
    float start_x, start_y;
    uint32_t time;
  } touch_slots[10];
  BOOL has_primary_touch;
  int32_t primary_touch_id;
  struct window *touch_primary_win;
  uint32_t touch_down_serial;
  uint32_t touch_down_time;
  float touch_down_x, touch_down_y;
  float touch_last_x, touch_last_y;
  uint32_t last_touch_tap_time;
  float last_touch_tap_x, last_touch_tap_y;
  int last_touch_tap_win;
  int touch_click_count;
  BOOL touch_pending_down;
  BOOL touch_sent_down;
  BOOL touch_scrolling;
  BOOL touch_held;		// rested long enough to drag or open a menu
  BOOL touch_moved;		// left its starting point
  BOOL touch_two_finger;
  BOOL touch_zoom_pending;
  int32_t touch_zoom_first, touch_zoom_second;
  CGFloat touch_zoom_span;
  NSInteger touch_text_mode;
  BOOL touch_defers_click;
  BOOL touch_stopped_fling;
  BOOL touch_hold_feedback;
  NSPoint touch_point;
  BOOL touch_can_scroll_v;
  BOOL touch_can_scroll_h;
  BOOL touch_allow_long_press;
  NSInteger touch_navigation_candidate;
  BOOL touch_navigation_claimed;
  struct navigation_gesture touch_navigation;
  NSTimer *touch_tap_timer;
  NSTimer *touch_hold_timer;

  struct zwp_text_input_manager_v3 *textManager;
  struct zwp_text_input_v3 *textInput;
  struct window *textWindow;
  struct window *textSurfaceWindow;
  BOOL textEnabled;
  id textInputOwner; // identity only, owned by AppKit
  NSRect textCursorRect;
  NSSize textWindowSize;
  uint32_t textCommitSerial, textFocusSerial;
  uint32_t textContentHint;
  uint32_t textContentPurpose;
  BOOL textObserversAdded;
  NSString *pendingText, *pendingMark;
  NSString *textInsertion; // Only the last verified IM commit, never adjacent text
  NSRange textInsertionRange;
  BOOL textContextEnabled, textContextDirty;
  uint32_t pendingDeleteBefore, pendingDeleteAfter;
  struct xkb_context *xkb_context;
  struct xkb_compose_state *compose;
  struct
  {
    struct xkb_keymap *keymap;
    struct xkb_state  *state;
    xkb_mod_mask_t     control_mask;
    xkb_mod_mask_t     alt_mask;
    xkb_mod_mask_t     shift_mask;
  } xkb;
  int modifiers;
  NSTimer *repeatTimer;
  uint32_t repeatKey;
  int32_t repeatRate, repeatDelay;

  NSTimer *frameTimer; // runs while a window waits for a frame that is late

} WaylandConfig;

void WLStopKeyRepeat(WaylandConfig *config);
/* The serial of the mouse button or finger held down in a window. */
BOOL WLPressSerial(WaylandConfig *config, struct window *window, uint32_t *serial);
/* Forget the finger that the compositor now drags with. */
void WLTouchDragStarted(WaylandConfig *config);
/* Forget the fingers that rest on a window about to go away. */
void WLTouchForgetWindow(WaylandConfig *config, struct window *window);
void WLPenConnect(WaylandConfig *config);
void WLPenDisconnect(WaylandConfig *config);
void WLPenForgetWindow(WaylandConfig *config, struct window *window);
/* Stop momentum and forget the finger samples. */
void WLScrollCancel(WaylandConfig *config);
void WLScrollTouchBegin(WaylandConfig *config, struct window *window, NSPoint point, uint32_t time);
BOOL WLInputSetting(NSString *key);
BOOL WLNavigationModified(WaylandConfig *config);
BOOL WLNavigationBegin(struct navigation_gesture *gesture, struct window *window,
                       NSInteger direction, NSPoint point);
void WLNavigationUpdate(struct navigation_gesture *gesture, CGFloat distance);
void WLNavigationEnd(struct navigation_gesture *gesture, BOOL commit);
void WLNavigationForgetWindow(WaylandConfig *config, struct window *window);
void WLZoomCancel(WaylandConfig *config);
void WLPinchConnect(WaylandConfig *config);
void WLPinchDisconnect(WaylandConfig *config);
/* Feed a single-finger touch scroll delta into the seat scroll/momentum bridge. */
void WLScrollTouchFrame(WaylandConfig *config, struct window *window,
                        float x, float y, uint32_t time,
                        double dx, double dy, BOOL stop);
/* Advance momentum to a monotonic time in seconds. Returns NO once finished. */
BOOL WLScrollMomentumAdvance(WaylandConfig *config, double now);

/* Highest wl_seat version the scroll bridge uses. Version 8 adds value120. */
#ifdef WL_POINTER_AXIS_VALUE120_SINCE_VERSION
#define WL_SCROLL_SEAT_VERSION WL_POINTER_AXIS_VALUE120_SINCE_VERSION
#else
#define WL_SCROLL_SEAT_VERSION WL_POINTER_FRAME_SINCE_VERSION
#endif

struct output
{
  WaylandConfig	*wlconfig;
  struct wl_output *output;
  uint32_t	    server_output_id;
  struct wl_list    link;
  int		    alloc_x;
  int		    alloc_y;
  int		    width;
  int		    height;
  int		    refresh;
  int		    transform;
  int		    scale;
  char	       *make;
  char	       *model;

  char *connector;
  void *user_data;
};

struct window
{
  WaylandConfig *wlconfig;
  id		 instance;
  int		 window_id;
  struct wl_list link;
  BOOL		 configured; // surface has been configured once
  BOOL buffer_needs_attach;  // there is a new buffer avaialble for the surface
  BOOL buffer_drawn;
  BOOL resize_pending;
  BOOL has_pending_configure;
  BOOL geometry_needs_update;
  uint32_t pending_configure_serial;
  BOOL terminated;
  int pending_width, pending_height;
  BOOL maximized, fullscreen, toplevel_state_changed;
  int shown; // outputs that show some part of a toplevel
  struct zxdg_toplevel_decoration_v1 *decoration;
  struct org_kde_kwin_appmenu *appmenu;
  struct zwp_keyboard_shortcuts_inhibitor_v1 *shortcutsInhibitor;
  BOOL shortcutsInhibited;
  BOOL moving;
  BOOL resizing;
  BOOL ignoreMouse;

  float pos_x;
  float pos_y;
  float width;
  float height;
  float saved_pos_x;
  float saved_pos_y;
  int	is_out;
  int	level;

  struct wl_surface	    *surface;
  struct xdg_surface	     *xdg_surface;
  struct xdg_toplevel	      *toplevel;
  struct xdg_popup		   *popup;
  struct xdg_positioner	*positioner;
  struct zwlr_layer_surface_v1 *layer_surface;
  struct output		*output;
  WaylandCairoShmSurface        *wcs;
  int scale; // buffer pixels to a unit of the surface, never less than 1
  struct output *on[4]; // the screens that show it, as the compositor says
  int on_count;
  BOOL rescale_asked;
  BOOL opaque_told; // the compositor has been given an opaque region

  /* The frame the compositor was last sent. Until it says that it has shown
     it, what is drawn waits. See Frames.inc. */
  struct wl_callback *frame;
  double frame_since;	// when it was asked for, in monotonic seconds
  BOOL frame_queued;	// something was drawn since
  BOOL frame_asked;	// a commit that only asks for a frame is on its way
  BOOL presented;	// this role has been given a buffer
  NSMutableArray *frame_views; // views that draw their next step at the frame
  struct picture *picture;     // a moving picture shown under the window: Pictures.inc
};

struct window *get_window_with_id(WaylandConfig *wlconfig, int winid);

/* A screen was given another scale, or went away. */
void WLRescaleAll(WaylandConfig *config);
/* Ask to hear when the compositor has shown the commit about to be made. */
void WLFrameRequest(struct window *window);
/* Something waits for the frame. Count it as shown if the compositor, which
   says nothing about a window nobody can see, does not answer in time. */
void WLFrameWait(struct window *window);
/* The surface or its role is going away, and its frame with it. */
void WLFrameForget(struct window *window);
/* A moving picture under a window: Pictures.inc. */
void WLPictureCommitted(struct window *window);
void WLPictureFlush(struct window *window);
void WLPictureForget(struct window *window);
BOOL WLPictureHole(struct window *window, int *x, int *y, int *width, int *height);

@interface WaylandServer : GSDisplayServer
{
  WaylandConfig *wlconfig;

  BOOL _mouseInitialized;
}
@end

@interface
WaylandServer (Cursor)
- (void)initializeMouseIfRequired;
- (void)initializeMouse;
- (void)mouseOptionsChanged:(NSNotification *)notification;
@end

@interface
WaylandServer (Dismissal)
- (void)surfaceDismissed:(struct window *)window;
@end

#endif /* _WaylandServer_h_INCLUDE */
