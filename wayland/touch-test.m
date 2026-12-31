// SPDX-License-Identifier: GPL-2.0-or-later
// Verify wl_touch mouse synthesis, double-tap, press and hold to drag or open a
// menu, two-finger tap cancellation and scroll, 1-finger drag-scroll, multi-touch slot
// delivery, seat capability removal cleanup and what counts as a password field,
// without physical touch hardware.
#import <AppKit/AppKit.h>
#include "tablet-server.h"
#include "pointer-gestures-client.h"
#import "wayland/WaylandServer.h"
#include <assert.h>
#include <objc/runtime.h>
#include <sys/socket.h>
#include <unistd.h>
#include <wayland-server-core.h>
#include <wayland-server-protocol.h>

extern const struct wl_seat_listener seat_listener;
extern const struct wl_touch_listener touch_listener;
extern const struct zwp_pointer_gesture_pinch_v1_listener pinch_listener;
extern const struct wl_interface wl_seat_interface, wl_touch_interface;

extern BOOL LMWaylandSecureResponder(id resp);
// A field of LumenKit's forms: not an NSSecureTextField, but with its cell.
@interface FormField : NSTextField {
@public
  id held;
}
@end
@implementation FormField
- (id)cell { return held; }
@end

static NSMutableArray *mouseEvents;
static NSMutableArray *multiEvents;
static BOOL acceptMulti;
static BOOL useScrollWin;
static int touches;
static NSInteger textMode;
static NSMutableArray *textEvents;
static BOOL deferMenu;
static unsigned heldUpdates;

@interface TouchTestView : NSObject
@end
@implementation TouchTestView
- (void)lumenTouchHeldAt:(NSPoint)point active:(BOOL)active {
  assert(NSEqualPoints(point, NSMakePoint(100, 200)));
  assert(active == (heldUpdates % 2 == 0));
  heldUpdates++;
}
- (id)contentView { return self; }
- (NSPoint)convertPoint:(NSPoint)pt fromView:(id)v { (void)v; return pt; }
- (BOOL)lumenAcceptsMultiTouch { return acceptMulti; }
- (void)lumenTouchDown:(int)tid point:(NSPoint)pt time:(NSTimeInterval)ts {
  (void)ts;
  [multiEvents addObject:[NSString stringWithFormat:@"down:%d:%.0f,%.0f", tid, pt.x, pt.y]];
}
- (void)lumenTouchMoved:(int)tid point:(NSPoint)pt time:(NSTimeInterval)ts {
  (void)ts;
  [multiEvents addObject:[NSString stringWithFormat:@"move:%d:%.0f,%.0f", tid, pt.x, pt.y]];
}
- (void)lumenTouchUp:(int)tid point:(NSPoint)pt time:(NSTimeInterval)ts {
  (void)ts;
  [multiEvents addObject:[NSString stringWithFormat:@"up:%d:%.0f,%.0f", tid, pt.x, pt.y]];
}
- (void)lumenTouchCancelled {
  [multiEvents addObject:@"cancel"];
}
@end

static TouchTestView *fakeWin;
static NSObject *scrollWin;
static BOOL zoomEnabled;
static NSUInteger collectionAxes;
static CGFloat zoomScale = 1;
static NSPoint zoomPoint, zoomTranslation;
static NSInteger zoomPhase = -1;
static BOOL canNavigate;
static BOOL useInsetEdge;
static NSInteger edgeDirection;
static unsigned edgeBegun, edgeCommitted, edgeCancelled;
static CGFloat edgeProgress;

@interface ZoomTestView : NSView
@end
@implementation ZoomTestView
- (BOOL)lumenDefersTouchClick { return deferMenu; }
- (NSUInteger)lumenTouchScrollAxesAtPoint:(NSPoint)point {
  return point.x < 150 ? collectionAxes : 0;
}
- (NSUInteger)lumenTouchScrollAxes { return deferMenu ? 1 : 0; }
- (NSWindow *)window { return zoomEnabled ? (NSWindow *)scrollWin : [super window]; }
- (CGFloat)lumenZoomScale { return zoomEnabled ? zoomScale : 0; }
- (void)lumenSetZoom:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase {
  zoomScale = scale;
  zoomPoint = point;
  zoomPhase = phase;
}
- (void)lumenPanZoomBy:(NSPoint)translation { zoomTranslation = translation; }
@end

@interface FakeScrollWin : NSObject {
  NSScrollView *_sv;
}
- (id)initWithScrollView:(NSScrollView *)sv;
@end
@implementation FakeScrollWin
- (id)initWithScrollView:(NSScrollView *)sv {
  if ((self = [super init])) _sv = [sv retain];
  return self;
}
- (id)contentView { return _sv; }
- (NSInteger)lumenTouchTextBegin:(NSPoint)point count:(NSInteger)count {
  if (textMode)
    [textEvents addObject:[NSString stringWithFormat:@"begin:%ld:%.0f,%.0f", (long)count, point.x, point.y]];
  return textMode;
}
- (void)lumenTouchTextHold { [textEvents addObject:@"hold"]; }
- (void)lumenTouchTextMove:(NSPoint)point {
  [textEvents addObject:[NSString stringWithFormat:@"move:%.0f,%.0f", point.x, point.y]];
}
- (void)lumenTouchTextEnd:(NSPoint)point cancel:(BOOL)cancel {
  [textEvents addObject:[NSString stringWithFormat:@"end:%d:%.0f,%.0f", cancel, point.x, point.y]];
}
- (id)attachedSheet { return nil; }
- (BOOL)lumenAcceptsScrollMomentum { return deferMenu; }
- (BOOL)lumenCanContinueScrollAt:(NSPoint)point { return deferMenu && point.x < 200; }
- (NSInteger)lumenNavigationEdgeAt:(NSPoint)point {
  if (!canNavigate) return 0;
  if (useInsetEdge) return point.x == 200 ? -1 : 0;
  if (point.x <= 24) return -1;
  return point.x >= 376 ? 1 : 0;
}
- (BOOL)lumenBeginNavigation:(NSInteger)direction at:(NSPoint)point {
  if (!canNavigate) return NO;
  assert(point.y == 100 && (point.x == 12 || point.x == 388 || point.x == 200));
  edgeDirection = direction;
  edgeBegun++;
  return YES;
}
- (void)lumenUpdateNavigation:(CGFloat)progress { edgeProgress = progress; }
- (void)lumenEndNavigation:(BOOL)commit { if (commit) edgeCommitted++; else edgeCancelled++; }
@end

@interface TouchTestServer : NSObject
@end
@implementation TouchTestServer
+ (void)initializeMouseIfRequired {}
+ (void)postEvent:(NSEvent *)event atStart:(BOOL)flag {
  (void)flag;
  NSEventType t = [event type];
  if (t == NSScrollWheel) {
    double sx = [event deltaX] * 15.0 + 0.0;
    double sy = [event deltaY] * 15.0 + 0.0;
    [mouseEvents addObject:[NSString stringWithFormat:@"scroll:%.0f,%.0f", sx, sy]];
  } else {
    [mouseEvents addObject:[NSString stringWithFormat:@"%d:%d:%.0f,%.0f",
      (int)t, (int)[event clickCount], [event locationInWindow].x, [event locationInWindow].y]];
  }
}
@end

GSDisplayServer *GSCurrentServer(void) { return (GSDisplayServer *)[TouchTestServer class]; }
NSWindow *GSWindowWithNumber(NSInteger num) {
  if (num != 1) return nil;
  return (NSWindow *)(useScrollWin ? (id)scrollWin : (id)fakeWin);
}

@interface TouchTestApp : NSObject
@end
@implementation TouchTestApp
- (NSWindow *)windowWithWindowNumber:(NSInteger)number {
  return GSWindowWithNumber(number);
}
@end

static struct wl_resource *serverSeat;
static void release(struct wl_client *c, struct wl_resource *r) { (void)c; wl_resource_destroy(r); }
static void touchGone(struct wl_resource *r) { (void)r; touches--; }
static const struct { void (*release)(struct wl_client *, struct wl_resource *); } touchCalls = { release };
static int mouseRestores;
static uint32_t mouseSurfaceID;
static void restoreMouse(struct wl_client *c, struct wl_resource *r, uint32_t serial,
                          struct wl_resource *s, int32_t x, int32_t y) {
  assert(serial == 90 && s && wl_resource_get_id(s) == mouseSurfaceID && x == 3 && y == 6);
  mouseRestores++;
}
static void getPointer(struct wl_client *c, struct wl_resource *r, uint32_t id) {
  static const struct wl_pointer_interface calls = { .set_cursor = restoreMouse, .release = release };
  assert(mouseSurfaceID);
  wl_resource_set_implementation(wl_resource_create(c, &wl_pointer_interface, 5, id),
                                 &calls, NULL, NULL);
}
static void getKeyboard(struct wl_client *c, struct wl_resource *r, uint32_t id) { (void)c; (void)r; (void)id; assert(0); }
static void getTouch(struct wl_client *c, struct wl_resource *r, uint32_t id) {
  (void)r;
  touches++;
  wl_resource_set_implementation(wl_resource_create(c, &wl_touch_interface, 5, id),
                                 &touchCalls, NULL, touchGone);
}
static const struct {
  void (*p)(struct wl_client *, struct wl_resource *, uint32_t);
  void (*k)(struct wl_client *, struct wl_resource *, uint32_t);
  void (*t)(struct wl_client *, struct wl_resource *, uint32_t);
  void (*rel)(struct wl_client *, struct wl_resource *);
} seatCalls = { getPointer, getKeyboard, getTouch, release };
static void bindSeat(struct wl_client *c, void *d, uint32_t v, uint32_t id) {
  (void)d;
  serverSeat = wl_resource_create(c, &wl_seat_interface, v, id);
  wl_resource_set_implementation(serverSeat, &seatCalls, NULL, NULL);
}
static void global(void *data, struct wl_registry *reg, uint32_t id, const char *name, uint32_t ver) {
  (void)ver;
  WaylandConfig *cfg = data;
  if (!strcmp(name, "zwp_tablet_manager_v2")) cfg->tablet_manager_name = id;
  if (!strcmp(name, "wl_seat")) {
    cfg->seat = wl_registry_bind(reg, id, &wl_seat_interface, 5);
    wl_seat_add_listener(cfg->seat, &seat_listener, cfg);
  }
}
static void removed(void *data, struct wl_registry *reg, uint32_t id) { (void)data; (void)reg; (void)id; }
static const struct wl_registry_listener regEvents = { global, removed };

extern const struct wl_interface wl_compositor_interface, wl_surface_interface;
static struct wl_compositor *comp;
static struct wl_resource *serverSurface;
static int cursorCommits, cursorSurfaces;
static void cursorAttach(struct wl_client *c, struct wl_resource *r, struct wl_resource *buffer,
                         int32_t x, int32_t y) {
  assert(buffer && wl_shm_buffer_get(buffer));
}
static void cursorDamage(struct wl_client *c, struct wl_resource *r,
                         int32_t x, int32_t y, int32_t width, int32_t height) {
  assert(width > 0 && height > 0);
}
static void cursorCommit(struct wl_client *c, struct wl_resource *r) { cursorCommits++; }
static void cursorGone(struct wl_resource *r) { cursorSurfaces--; }
static const struct wl_surface_interface cursorCalls = {
  .destroy = release, .attach = cursorAttach, .damage = cursorDamage, .commit = cursorCommit
};
static void mk_surf(struct wl_client *c, struct wl_resource *r, uint32_t id) {
  (void)r;
  struct wl_resource *s = wl_resource_create(c, &wl_surface_interface, 3, id);
  if (serverSurface) {
    cursorSurfaces++;
    wl_resource_set_implementation(s, &cursorCalls, NULL, cursorGone);
  } else {
    serverSurface = s;
    wl_resource_set_implementation(s, NULL, NULL, NULL);
  }
}
static const struct {
  void (*create_surface)(struct wl_client *, struct wl_resource *, uint32_t);
  void (*create_region)(struct wl_client *, struct wl_resource *, uint32_t);
} compCalls = { mk_surf, NULL };
static void bindComp(struct wl_client *c, void *d, uint32_t v, uint32_t id) {
  (void)d;
  struct wl_resource *sc = wl_resource_create(c, &wl_compositor_interface, v < 3 ? v : 3, id);
  wl_resource_set_implementation(sc, &compCalls, NULL, NULL);
}
static void regComp(void *data, struct wl_registry *reg, uint32_t id, const char *name, uint32_t ver) {
  WaylandConfig *cfg = data;
  if (!strcmp(name, "wl_compositor"))
    comp = wl_registry_bind(reg, id, &wl_compositor_interface, 3);
  if (!strcmp(name, "wl_shm"))
    cfg->shm = wl_registry_bind(reg, id, &wl_shm_interface, 1);
}
static const struct wl_registry_listener compListener = { regComp, removed };

static struct wl_display *server;
static void serve(WaylandConfig *cfg) {
  wl_display_flush(cfg->display);
  wl_event_loop_dispatch(wl_display_get_event_loop(server), 0);
  wl_display_flush_clients(server);
}

static void spinRunLoop(NSTimeInterval secs) {
  [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:secs]];
}

#include "pen-test.inc"

int main(void) {
  NSAutoreleasePool *pool = [NSAutoreleasePool new];
  mouseEvents = [NSMutableArray new];
  multiEvents = [NSMutableArray new];
  textEvents = [NSMutableArray new];
  fakeWin = [TouchTestView new];

  // Build a headless NSScrollView with tall content & child button (no display server needed).
  NSScrollView *sv = [[[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 400, 300)] autorelease];
  NSView *doc = [[[ZoomTestView alloc] initWithFrame:NSMakeRect(0, 0, 400, 900)] autorelease];
  NSView *btn = [[[NSView alloc] initWithFrame:NSMakeRect(40, 40, 120, 40)] autorelease];
  [doc addSubview:btn];
  [sv setDocumentView:doc];
  scrollWin = [[FakeScrollWin alloc] initWithScrollView:sv];

  int ends[2];
  assert(!socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, ends));
  server = wl_display_create();
  assert(wl_global_create(server, &wl_seat_interface, 5, NULL, bindSeat));
  assert(wl_global_create(server, &zwp_tablet_manager_v2_interface, 1, NULL, bindPenManager));
  assert(wl_client_create(server, ends[0]));

  WaylandConfig cfg = {
    .display = wl_display_connect_to_fd(ends[1]),
    .seat_version = 5,
    .primary_touch_id = -1,
    .mouse_scroll_multiplier = 1.0f,
  };
  cfg.registry = wl_display_get_registry(cfg.display);
  wl_registry_add_listener(cfg.registry, &regEvents, &cfg);
  serve(&cfg);
  assert(wl_display_dispatch(cfg.display) >= 0);
  serve(&cfg);
  assert(serverSeat);

  wl_resource_post_event(serverSeat, 0, WL_SEAT_CAPABILITY_TOUCH);
  wl_display_flush_clients(server);
  assert(wl_display_dispatch(cfg.display) >= 0);
  serve(&cfg);
  assert(cfg.touch && touches == 1);

  struct window win = { .window_id = 1, .width = 400, .height = 300 };
  assert(wl_global_create(server, &wl_compositor_interface, 3, NULL, bindComp));
  assert(!wl_display_init_shm(server));
  wl_registry_add_listener(wl_display_get_registry(cfg.display), &compListener, &cfg);
  serve(&cfg);
  assert(wl_display_dispatch(cfg.display) >= 0);
  serve(&cfg);
  assert(comp && cfg.shm);
  cfg.compositor = comp;
  struct wl_surface *surface = wl_compositor_create_surface(comp);
  wl_surface_set_user_data(surface, &win);

  // 1. Once the first finger drags, a stray second one changes nothing.
  acceptMulti = NO;
  useScrollWin = NO;
  touch_listener.down(&cfg, cfg.touch, 1, 10, surface, 0, wl_fixed_from_int(50), wl_fixed_from_int(100));
  touch_listener.motion(&cfg, cfg.touch, 11, 0, wl_fixed_from_int(70), wl_fixed_from_int(120));
  touch_listener.down(&cfg, cfg.touch, 2, 12, surface, 1, wl_fixed_from_int(300), wl_fixed_from_int(200));
  touch_listener.motion(&cfg, cfg.touch, 13, 1, wl_fixed_from_int(320), wl_fixed_from_int(220));
  touch_listener.up(&cfg, cfg.touch, 3, 14, 1);
  touch_listener.up(&cfg, cfg.touch, 4, 15, 0);
  assert([mouseEvents count] == 3);
  assert([[mouseEvents objectAtIndex:0] isEqual:@"1:1:50,200"]);
  assert([[mouseEvents objectAtIndex:1] isEqual:@"6:1:70,180"]);
  assert([[mouseEvents objectAtIndex:2] isEqual:@"2:1:70,180"]);

  // 2. Finger-friendly double-tap (<= 380 ms, <= 20 pt) emits clickCount == 2.
  [mouseEvents removeAllObjects];
  touch_listener.down(&cfg, cfg.touch, 10, 1000, surface, 0, wl_fixed_from_int(80), wl_fixed_from_int(90));
  touch_listener.up(&cfg, cfg.touch, 11, 1040, 0);
  touch_listener.down(&cfg, cfg.touch, 12, 1220, surface, 0, wl_fixed_from_int(92), wl_fixed_from_int(96));
  touch_listener.up(&cfg, cfg.touch, 13, 1260, 0);
  assert([mouseEvents count] == 4);
  assert([[mouseEvents objectAtIndex:0] isEqual:@"1:1:80,210"]);
  assert([[mouseEvents objectAtIndex:2] isEqual:@"1:2:92,204"]);
  assert([[mouseEvents objectAtIndex:3] isEqual:@"2:2:92,204"]);

  // 3. Hold, then lift without moving: the press is taken back and the menu
  // opens on release. A finger that trembles is still resting.
  [mouseEvents removeAllObjects];
  touch_listener.down(&cfg, cfg.touch, 20, 3000, surface, 0, wl_fixed_from_int(100), wl_fixed_from_int(100));
  touch_listener.motion(&cfg, cfg.touch, 3100, 0, wl_fixed_from_int(104), wl_fixed_from_int(97));
  spinRunLoop(0.58);
  assert([mouseEvents count] == 1 && heldUpdates == 1);
  touch_listener.up(&cfg, cfg.touch, 21, 3580, 0);
  assert([mouseEvents count] == 4 && heldUpdates == 2);
  assert([[mouseEvents objectAtIndex:0] isEqual:@"1:1:100,200"]);
  assert([[mouseEvents objectAtIndex:1] isEqual:@"2:0:-1000,1300"]);
  assert([[mouseEvents objectAtIndex:2] isEqual:@"3:1:100,200"]);
  assert([[mouseEvents objectAtIndex:3] isEqual:@"4:1:100,200"]);

  // With the setting off, the same gesture is an ordinary click.
  char dir[] = "/tmp/touch-XXXXXX";
  assert(mkdtemp(dir) && !setenv("LUMEN_RUN", dir, 1));
  NSString *settings = [NSString stringWithFormat:@"%s/lumen-touch-settings.json", dir];
  assert([@"{\"longPress\": false}" writeToFile:settings atomically:NO]);
  [mouseEvents removeAllObjects];
  touch_listener.down(&cfg, cfg.touch, 22, 3700, surface, 0, wl_fixed_from_int(100), wl_fixed_from_int(100));
  spinRunLoop(0.58);
  touch_listener.up(&cfg, cfg.touch, 23, 4300, 0);
  assert([mouseEvents count] == 2);
  assert([[mouseEvents objectAtIndex:1] isEqual:@"2:1:100,200"]);
  unlink([settings fileSystemRepresentation]);

  // A two-finger tap cancels the original press.
  [mouseEvents removeAllObjects];
  touch_listener.down(&cfg, cfg.touch, 24, 4400, surface, 0, wl_fixed_from_int(100), wl_fixed_from_int(100));
  touch_listener.down(&cfg, cfg.touch, 25, 4420, surface, 1, wl_fixed_from_int(180), wl_fixed_from_int(120));
  touch_listener.up(&cfg, cfg.touch, 26, 4500, 0);
  assert([mouseEvents count] == 2);
  touch_listener.up(&cfg, cfg.touch, 27, 4520, 1);
  assert([mouseEvents count] == 2);
  assert([[mouseEvents objectAtIndex:1] isEqual:@"2:0:-1000,1300"]);
  assert(!cfg.has_primary_touch);

  // The other release order also cancels the press. Moving two fingers scrolls.
  [mouseEvents removeAllObjects];
  touch_listener.down(&cfg, cfg.touch, 28, 4600, surface, 0, wl_fixed_from_int(100), wl_fixed_from_int(100));
  touch_listener.down(&cfg, cfg.touch, 29, 4900, surface, 1, wl_fixed_from_int(180), wl_fixed_from_int(120));
  touch_listener.up(&cfg, cfg.touch, 30, 4950, 1);
  touch_listener.up(&cfg, cfg.touch, 31, 4960, 0);
  assert([mouseEvents count] == 2);
  assert([[mouseEvents lastObject] isEqual:@"2:0:-1000,1300"]);
  [mouseEvents removeAllObjects];
  touch_listener.down(&cfg, cfg.touch, 32, 4970, surface, 0, wl_fixed_from_int(100), wl_fixed_from_int(200));
  touch_listener.down(&cfg, cfg.touch, 33, 4975, surface, 1, wl_fixed_from_int(180), wl_fixed_from_int(200));
  touch_listener.motion(&cfg, cfg.touch, 4985, 0, wl_fixed_from_int(100), wl_fixed_from_int(170));
  touch_listener.up(&cfg, cfg.touch, 34, 4990, 0);
  touch_listener.up(&cfg, cfg.touch, 35, 4995, 1);
  assert([[mouseEvents objectAtIndex:2] isEqual:@"scroll:0,-30"]);
  for (NSString *event in mouseEvents) assert(![event hasPrefix:@"3:"]);
  assert(!cfg.has_primary_touch);

  // 4. Touch inside NSScrollView: quick tap clicks button; drag scrolls without clicking.
  useScrollWin = YES;
  [mouseEvents removeAllObjects];
  touch_listener.down(&cfg, cfg.touch, 30, 5000, surface, 0, wl_fixed_from_int(80), wl_fixed_from_int(240));
  touch_listener.up(&cfg, cfg.touch, 31, 5030, 0);
  assert([mouseEvents count] == 2);
  assert([[mouseEvents objectAtIndex:0] isEqual:@"1:1:80,60"]);
  assert([[mouseEvents objectAtIndex:1] isEqual:@"2:1:80,60"]);

  [mouseEvents removeAllObjects];
  touch_listener.down(&cfg, cfg.touch, 32, 6000, surface, 0, wl_fixed_from_int(100), wl_fixed_from_int(200));
  touch_listener.motion(&cfg, cfg.touch, 6016, 0, wl_fixed_from_int(100), wl_fixed_from_int(170));
  touch_listener.motion(&cfg, cfg.touch, 6032, 0, wl_fixed_from_int(100), wl_fixed_from_int(140));
  touch_listener.up(&cfg, cfg.touch, 33, 6050, 0);
  assert([mouseEvents count] >= 2);
  assert([[mouseEvents objectAtIndex:0] isEqual:@"scroll:0,-30"]);
  assert([[mouseEvents objectAtIndex:1] isEqual:@"scroll:0,-30"]);

  // Held first, the same movement drags the item instead of scrolling. Only a
  // press that is down lends its serial, and a window that goes takes it along.
  uint32_t serial = 0;
  WLScrollCancel(&cfg);
  [mouseEvents removeAllObjects];
  touch_listener.down(&cfg, cfg.touch, 40, 6500, surface, 0, wl_fixed_from_int(100), wl_fixed_from_int(200));
  assert(!WLPressSerial(&cfg, &win, &serial));
  spinRunLoop(0.58);
  assert(WLPressSerial(&cfg, &win, &serial) && serial == 40);
  touch_listener.motion(&cfg, cfg.touch, 7100, 0, wl_fixed_from_int(100), wl_fixed_from_int(140));
  assert([mouseEvents count] == 2);
  assert([[mouseEvents objectAtIndex:0] isEqual:@"1:1:100,100"]);
  assert([[mouseEvents objectAtIndex:1] isEqual:@"6:1:100,160"]);
  WLTouchForgetWindow(&cfg, &win);
  assert(!WLPressSerial(&cfg, &win, &serial));
  touch_listener.up(&cfg, cfg.touch, 41, 7150, 0);
  assert([mouseEvents count] == 2);

  // The collection keeps a press pending past the usual click delay.
  collectionAxes = 1;
  [mouseEvents removeAllObjects];
  touch_listener.down(&cfg, cfg.touch, 40, 7400, surface, 0, wl_fixed_from_int(100), wl_fixed_from_int(200));
  spinRunLoop(0.20);
  assert(![mouseEvents count]);
  touch_listener.motion(&cfg, cfg.touch, 7610, 0, wl_fixed_from_int(180), wl_fixed_from_int(170));
  touch_listener.up(&cfg, cfg.touch, 41, 7850, 0);
  assert([mouseEvents count] == 1);
  assert([[mouseEvents lastObject] isEqual:@"scroll:0,-30"]);

  // Holding the same spot lends the original press serial to a drag.
  [mouseEvents removeAllObjects];
  touch_listener.down(&cfg, cfg.touch, 42, 8000, surface, 0, wl_fixed_from_int(100), wl_fixed_from_int(200));
  spinRunLoop(0.58);
  assert(WLPressSerial(&cfg, &win, &serial) && serial == 42);
  touch_listener.motion(&cfg, cfg.touch, 8600, 0, wl_fixed_from_int(180), wl_fixed_from_int(170));
  touch_listener.up(&cfg, cfg.touch, 43, 8650, 0);
  assert([mouseEvents count] == 3);
  assert([[mouseEvents objectAtIndex:0] isEqual:@"1:1:100,100"]);
  assert([[mouseEvents objectAtIndex:1] isEqual:@"6:1:180,130"]);
  assert([[mouseEvents objectAtIndex:2] isEqual:@"2:1:180,130"]);
  // A collection that fits still reserves dragging for a hold.
  collectionAxes = 4;
  [mouseEvents removeAllObjects];
  touch_listener.down(&cfg, cfg.touch, 44, 9000, surface, 0, wl_fixed_from_int(100), wl_fixed_from_int(200));
  touch_listener.motion(&cfg, cfg.touch, 9200, 0, wl_fixed_from_int(100), wl_fixed_from_int(170));
  touch_listener.up(&cfg, cfg.touch, 45, 9300, 0);
  assert(![mouseEvents count]);
  touch_listener.down(&cfg, cfg.touch, 46, 9500, surface, 0, wl_fixed_from_int(100), wl_fixed_from_int(200));
  spinRunLoop(0.58);
  assert(WLPressSerial(&cfg, &win, &serial) && serial == 46);
  touch_listener.motion(&cfg, cfg.touch, 10100, 0, wl_fixed_from_int(100), wl_fixed_from_int(170));
  touch_listener.up(&cfg, cfg.touch, 47, 10150, 0);
  assert([mouseEvents count] == 3);
  assert([[mouseEvents objectAtIndex:1] isEqual:@"6:1:100,130"]);
  assert([[mouseEvents objectAtIndex:2] isEqual:@"2:1:100,130"]);
  collectionAxes = 0;
  cfg.last_touch_tap_time = 0;

  zoomEnabled = YES;
  [mouseEvents removeAllObjects];
  touch_listener.down(&cfg, cfg.touch, 42, 7200, surface, 0, wl_fixed_from_int(100), wl_fixed_from_int(200));
  touch_listener.down(&cfg, cfg.touch, 43, 7200, surface, 1, wl_fixed_from_int(180), wl_fixed_from_int(200));
  touch_listener.motion(&cfg, cfg.touch, 7216, 0, wl_fixed_from_int(65), wl_fixed_from_int(205));
  touch_listener.motion(&cfg, cfg.touch, 7216, 1, wl_fixed_from_int(225), wl_fixed_from_int(205));
  assert(zoomPhase == -1);
  touch_listener.frame(&cfg, cfg.touch);
  assert(zoomPhase == 1 && zoomScale == 2 && zoomPoint.x == 140);
  assert(zoomTranslation.x == 5 && zoomTranslation.y == 5);
  touch_listener.cancel(&cfg, cfg.touch);
  assert(zoomPhase == 3 && zoomScale == 1 && ![mouseEvents count]);

  cfg.pointer.focus = &win;
  cfg.pointer.x = 140;
  cfg.pointer.y = 200;
  pinch_listener.begin(&cfg, NULL, 44, 7250, surface, 2);
  assert(zoomPhase == 0 && zoomScale == 1);
  pinch_listener.update(&cfg, NULL, 7260, wl_fixed_from_int(4), wl_fixed_from_int(-2), wl_fixed_from_double(1.5), 0);
  pinch_listener.update(&cfg, NULL, 7270, wl_fixed_from_int(2), wl_fixed_from_int(-3), wl_fixed_from_int(2), 0);
  assert(zoomPhase == 1 && zoomScale == 2 && zoomPoint.x == 140);
  assert(zoomTranslation.x == 6 && zoomTranslation.y == -5);
  pinch_listener.end(&cfg, NULL, 45, 7280, 0);
  assert(zoomPhase == 2 && zoomScale == 2 && ![mouseEvents count]);
  zoomEnabled = NO;

  // Inward edge swipes navigate on release. A second contact, shorter stroke
  // or compositor cancellation leaves navigation untouched.
  canNavigate = YES;
  touch_listener.down(&cfg, cfg.touch, 46, 8000, surface, 0, wl_fixed_from_int(12), wl_fixed_from_int(200));
  touch_listener.motion(&cfg, cfg.touch, 8020, 0, wl_fixed_from_int(65), wl_fixed_from_int(200));
  assert(edgeBegun == 1 && edgeDirection == -1 && edgeProgress > 0 && !edgeCommitted);
  touch_listener.motion(&cfg, cfg.touch, 8040, 0, wl_fixed_from_int(140), wl_fixed_from_int(200));
  touch_listener.up(&cfg, cfg.touch, 47, 8050, 0);
  assert(edgeCommitted == 1 && edgeProgress == 1 && ![mouseEvents count]);

  touch_listener.down(&cfg, cfg.touch, 48, 8500, surface, 0, wl_fixed_from_int(388), wl_fixed_from_int(200));
  touch_listener.motion(&cfg, cfg.touch, 8520, 0, wl_fixed_from_int(328), wl_fixed_from_int(200));
  touch_listener.up(&cfg, cfg.touch, 49, 8540, 0);
  assert(edgeBegun == 2 && edgeDirection == 1 && edgeCancelled == 1 && ![mouseEvents count]);

  touch_listener.down(&cfg, cfg.touch, 50, 9000, surface, 0, wl_fixed_from_int(12), wl_fixed_from_int(200));
  touch_listener.motion(&cfg, cfg.touch, 9020, 0, wl_fixed_from_int(140), wl_fixed_from_int(200));
  touch_listener.down(&cfg, cfg.touch, 51, 9025, surface, 1, wl_fixed_from_int(100), wl_fixed_from_int(230));
  touch_listener.up(&cfg, cfg.touch, 52, 9030, 0);
  touch_listener.up(&cfg, cfg.touch, 53, 9035, 1);
  assert(edgeBegun == 3 && edgeCancelled == 2 && edgeCommitted == 1 && ![mouseEvents count]);

  touch_listener.down(&cfg, cfg.touch, 54, 9500, surface, 0, wl_fixed_from_int(12), wl_fixed_from_int(200));
  touch_listener.motion(&cfg, cfg.touch, 9520, 0, wl_fixed_from_int(140), wl_fixed_from_int(200));
  touch_listener.cancel(&cfg, cfg.touch);
  assert(edgeBegun == 4 && edgeCancelled == 3 && edgeCommitted == 1 && ![mouseEvents count]);

  touch_listener.down(&cfg, cfg.touch, 55, 10000, surface, 0, wl_fixed_from_int(12), wl_fixed_from_int(200));
  touch_listener.motion(&cfg, cfg.touch, 10020, 0, wl_fixed_from_int(12), wl_fixed_from_int(175));
  touch_listener.up(&cfg, cfg.touch, 56, 10030, 0);
  assert(edgeBegun == 4 && [[mouseEvents lastObject] isEqual:@"scroll:0,-25"]);
  WLScrollCancel(&cfg);

  useInsetEdge = YES;
  [mouseEvents removeAllObjects];
  touch_listener.down(&cfg, cfg.touch, 57, 10500, surface, 0, wl_fixed_from_int(200), wl_fixed_from_int(200));
  touch_listener.motion(&cfg, cfg.touch, 10520, 0, wl_fixed_from_int(330), wl_fixed_from_int(200));
  touch_listener.up(&cfg, cfg.touch, 58, 10530, 0);
  assert(edgeBegun == 5 && edgeCommitted == 2 && ![mouseEvents count]);
  touch_listener.down(&cfg, cfg.touch, 59, 11000, surface, 0, wl_fixed_from_int(12), wl_fixed_from_int(200));
  assert(!cfg.touch_navigation_candidate);
  touch_listener.up(&cfg, cfg.touch, 60, 11030, 0);
  assert(edgeBegun == 5 && [mouseEvents count] == 2);
  [mouseEvents removeAllObjects];
  canNavigate = NO;

  // Text taps, holds, captures and interruptions use only the window callbacks.
  textMode = 1;
  touch_listener.down(&cfg, cfg.touch, 61, 12000, surface, 0, wl_fixed_from_int(100), wl_fixed_from_int(200));
  spinRunLoop(0.15);
  assert([textEvents count] == 1 && ![mouseEvents count]);
  touch_listener.up(&cfg, cfg.touch, 62, 12200, 0);
  assert([[textEvents lastObject] isEqual:@"end:0:100,100"]);
  touch_listener.down(&cfg, cfg.touch, 63, 12300, surface, 0, wl_fixed_from_int(100), wl_fixed_from_int(200));
  assert([[textEvents lastObject] isEqual:@"begin:2:100,100"]);
  spinRunLoop(0.58);
  assert([[textEvents lastObject] isEqual:@"hold"]);
  touch_listener.motion(&cfg, cfg.touch, 12900, 0, wl_fixed_from_int(140), wl_fixed_from_int(160));
  assert([[textEvents lastObject] isEqual:@"move:140,140"]);
  touch_listener.up(&cfg, cfg.touch, 64, 12920, 0);
  assert([[textEvents lastObject] isEqual:@"end:0:140,140"]);
  assert(![mouseEvents count]);

  touch_listener.down(&cfg, cfg.touch, 65, 13000, surface, 0, wl_fixed_from_int(100), wl_fixed_from_int(200));
  touch_listener.motion(&cfg, cfg.touch, 13016, 0, wl_fixed_from_int(100), wl_fixed_from_int(170));
  assert([[textEvents lastObject] isEqual:@"end:1:100,130"]);
  assert([[mouseEvents lastObject] isEqual:@"scroll:0,-30"]);
  touch_listener.cancel(&cfg, cfg.touch);
  [mouseEvents removeAllObjects];

  touch_listener.down(&cfg, cfg.touch, 66, 14000, surface, 0, wl_fixed_from_int(100), wl_fixed_from_int(200));
  touch_listener.down(&cfg, cfg.touch, 67, 14010, surface, 1, wl_fixed_from_int(160), wl_fixed_from_int(200));
  assert([[textEvents lastObject] isEqual:@"end:1:100,100"]);
  touch_listener.up(&cfg, cfg.touch, 68, 14020, 0);
  touch_listener.up(&cfg, cfg.touch, 69, 14030, 1);
  assert(![mouseEvents count]);

  textMode = 2;
  touch_listener.down(&cfg, cfg.touch, 70, 15000, surface, 0, wl_fixed_from_int(100), wl_fixed_from_int(200));
  touch_listener.motion(&cfg, cfg.touch, 15016, 0, wl_fixed_from_int(100), wl_fixed_from_int(160));
  assert([[textEvents lastObject] isEqual:@"move:100,140"]);
  WLTouchForgetWindow(&cfg, &win);
  assert([[textEvents lastObject] isEqual:@"end:1:100,140"] && ![mouseEvents count]);
  textMode = 0;

  // An ancestor defers menu clicks through the hold deadline. The scroll
  // stays over the original column and the first tap only stops its coast.
  NSApplication *previousApp = NSApp;
  NSApp = (NSApplication *)[TouchTestApp new];
  deferMenu = YES;
  touch_listener.down(&cfg, cfg.touch, 71, 16000, surface, 0, wl_fixed_from_int(80), wl_fixed_from_int(240));
  spinRunLoop(0.58);
  assert(![mouseEvents count]);
  touch_listener.up(&cfg, cfg.touch, 72, 16600, 0);
  assert([mouseEvents count] == 2);
  [mouseEvents removeAllObjects];
  touch_listener.down(&cfg, cfg.touch, 73, 17000, surface, 0, wl_fixed_from_int(80), wl_fixed_from_int(240));
  touch_listener.motion(&cfg, cfg.touch, 17016, 0, wl_fixed_from_int(350), wl_fixed_from_int(210));
  touch_listener.motion(&cfg, cfg.touch, 17032, 0, wl_fixed_from_int(410), wl_fixed_from_int(180));
  assert(cfg.pointer.x == 80 && cfg.pointer.y == 240);
  touch_listener.up(&cfg, cfg.touch, 74, 17040, 0);
  assert(cfg.pointer.scroll.momentum && [mouseEvents count] == 2);
  [mouseEvents removeAllObjects];
  touch_listener.down(&cfg, cfg.touch, 75, 17050, surface, 0, wl_fixed_from_int(80), wl_fixed_from_int(240));
  assert(!cfg.pointer.scroll.momentum && cfg.pointer.scroll.flywheel_window);
  touch_listener.motion(&cfg, cfg.touch, 17066, 0, wl_fixed_from_int(80), wl_fixed_from_int(210));
  touch_listener.motion(&cfg, cfg.touch, 17082, 0, wl_fixed_from_int(80), wl_fixed_from_int(180));
  touch_listener.up(&cfg, cfg.touch, 76, 17090, 0);
  assert(cfg.pointer.scroll.momentum && fabs(cfg.pointer.scroll.v0[0]) > 2000);
  [mouseEvents removeAllObjects];
  touch_listener.down(&cfg, cfg.touch, 77, 17100, surface, 0, wl_fixed_from_int(230), wl_fixed_from_int(240));
  assert(!cfg.pointer.scroll.flywheel_window);
  touch_listener.up(&cfg, cfg.touch, 78, 17120, 0);
  assert(!cfg.pointer.scroll.momentum && ![mouseEvents count]);
  deferMenu = NO;
  [NSApp release];
  NSApp = previousApp;

  // 5. Multi-touch opt-in view gets every slot independently.
  useScrollWin = NO;
  acceptMulti = YES;
  touch_listener.down(&cfg, cfg.touch, 5, 7020, surface, 0, wl_fixed_from_int(10), wl_fixed_from_int(20));
  touch_listener.down(&cfg, cfg.touch, 6, 7021, surface, 1, wl_fixed_from_int(100), wl_fixed_from_int(50));
  touch_listener.motion(&cfg, cfg.touch, 7022, 1, wl_fixed_from_int(110), wl_fixed_from_int(60));
  touch_listener.up(&cfg, cfg.touch, 7, 7023, 0);
  touch_listener.cancel(&cfg, cfg.touch);
  assert([multiEvents count] == 5);
  assert([[multiEvents objectAtIndex:0] isEqual:@"down:0:10,280"]);
  assert([[multiEvents objectAtIndex:1] isEqual:@"down:1:100,250"]);
  assert([[multiEvents objectAtIndex:2] isEqual:@"move:1:110,240"]);
  assert([[multiEvents objectAtIndex:3] isEqual:@"up:0:10,280"]);
  assert([[multiEvents objectAtIndex:4] isEqual:@"cancel"]);

  // 6. Capability removal releases wl_touch and clears active slots.
  touch_listener.down(&cfg, cfg.touch, 8, 8030, surface, 2, wl_fixed_from_int(5), wl_fixed_from_int(5));
  wl_resource_post_event(serverSeat, 0, 0);
  wl_display_flush_clients(server);
  assert(wl_display_dispatch(cfg.display) >= 0);
  serve(&cfg);
  assert(!cfg.touch && touches == 0);
  assert([[multiEvents lastObject] isEqual:@"cancel"]);

  testPen(&cfg, &win, surface);

  // 7. The on-screen keyboard is told about every kind of password field, so that
  // it neither suggests nor learns what is typed there. Nothing is drawn here,
  // so the objects are only made, not set up.
  FormField *form = class_createInstance([FormField class], 0);
  NSText *editor = class_createInstance(NSClassFromString(@"NSSecureTextView"), 0);
  assert(editor && LMWaylandSecureResponder(editor));
  assert(LMWaylandSecureResponder(class_createInstance([NSTextView class], 0)) == NO);
  form->held = class_createInstance([NSTextFieldCell class], 0);
  assert(!LMWaylandSecureResponder(form));
  form->held = class_createInstance([NSSecureTextFieldCell class], 0);
  assert(LMWaylandSecureResponder(form));
  [pool release];
  puts("Wayland multi-touch, double-tap, hold to drag or open a menu, two-finger cancellation and scroll, text and menu arbitration, capability removal and password fields passed");
  return 0;
}
