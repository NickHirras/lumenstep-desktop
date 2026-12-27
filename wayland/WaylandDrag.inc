// SPDX-License-Identifier: LGPL-2.1-or-later
// Included by WaylandServer.m. One wl_data_device per backend seat.
#import <AppKit/NSImage.h>
#import <AppKit/NSDragging.h>
#import <AppKit/NSPasteboard.h>
#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>

#define DND_COPY WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY
#define DND_FILES "text/uri-list"
#define DND_UTF8 "text/plain;charset=utf-8"
#define DND_PLAIN "text/plain"
#define DND_LIMIT (8 * 1024 * 1024)

#include "WaylandFileList.h"

static NSData *listFromPaths(NSArray *paths)
{
  if (![paths isKindOfClass:[NSArray class]] || ![paths count] || [paths count] > 1024) return nil;
  NSMutableString *list = [NSMutableString string];
  for (NSString *path in paths)
    {
      if (![path isKindOfClass:[NSString class]] || ![path hasPrefix:@"/"]) return nil;
      [list appendFormat:@"%@\r\n", [[NSURL fileURLWithPath:path] absoluteString]];
    }
  return [list dataUsingEncoding:NSUTF8StringEncoding];
}

// A small, non-interactive drag surface. Keep the document contents private.
static struct wl_buffer *drawDragIcon(WaylandConfig *cfg, struct wl_surface *icon, NSUInteger fileCount)
{
  enum { width = 126, height = 44, stride = width * 4, size = stride * height };
  NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"gs-drag-XXXXXX"];
  char *name = strdup([path fileSystemRepresentation]);
  int fd = mkstemp(name);
  if (fd >= 0) unlink(name);
  free(name);
  if (fd < 0) return NULL;
  if (ftruncate(fd, size)) { close(fd); return NULL; }
  void *pixels = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  if (pixels == MAP_FAILED) { close(fd); return NULL; }
  cairo_surface_t *canvas = cairo_image_surface_create_for_data(pixels, CAIRO_FORMAT_ARGB32,
                                                               width, height, stride);
  cairo_t *cr = cairo_create(canvas);
  cairo_set_source_rgba(cr, .09, .16, .32, .94);
  cairo_arc(cr, 23, 22, 18, M_PI_2, 3*M_PI_2);
  cairo_arc(cr, width-23, 22, 18, -M_PI_2, M_PI_2);
  cairo_close_path(cr);
  cairo_fill(cr);
  // A file offer can mean a shortcut, attachment, copy or move. Only
  // the destination knows the action. Keep the source badge neutral.
  if (fileCount)
    {
      cairo_set_source_rgb(cr, 1, 1, 1);
      cairo_set_line_width(cr, 1.6);
      cairo_move_to(cr, 17, 13); cairo_line_to(cr, 26, 13);
      cairo_line_to(cr, 31, 18); cairo_line_to(cr, 31, 31);
      cairo_line_to(cr, 17, 31); cairo_close_path(cr);
      cairo_move_to(cr, 26, 13); cairo_line_to(cr, 26, 18); cairo_line_to(cr, 31, 18);
      cairo_move_to(cr, 20, 22); cairo_line_to(cr, 28, 22);
      cairo_move_to(cr, 20, 26); cairo_line_to(cr, 26, 26);
      cairo_stroke(cr);
    }
  else
    {
      cairo_set_source_rgb(cr, .16, .76, .51);
      cairo_arc(cr, 24, 22, 11, 0, 2*M_PI);
      cairo_fill(cr);
      cairo_set_source_rgb(cr, 1, 1, 1);
      cairo_set_line_width(cr, 2);
      cairo_move_to(cr, 19, 22); cairo_line_to(cr, 29, 22);
      cairo_move_to(cr, 24, 17); cairo_line_to(cr, 24, 27);
      cairo_stroke(cr);
    }
  cairo_select_font_face(cr, "Google Sans Flex", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_BOLD);
  cairo_set_font_size(cr, 13);
  cairo_move_to(cr, 42, 27);
  NSString *label = fileCount ? [NSString stringWithFormat:@"%lu %@", (unsigned long)fileCount,
      fileCount == 1 ? @"item" : @"items"] : @"Copy text";
  cairo_show_text(cr, [label UTF8String]);
  cairo_destroy(cr);
  cairo_surface_destroy(canvas);
  munmap(pixels, size);
  struct wl_shm_pool *pool = wl_shm_create_pool(cfg->shm, fd, size);
  close(fd);
  struct wl_buffer *buffer = wl_shm_pool_create_buffer(pool, 0, width, height,
                                                       stride, WL_SHM_FORMAT_ARGB8888);
  wl_shm_pool_destroy(pool);
  wl_surface_attach(icon, buffer, 9, 9);
  wl_surface_damage(icon, 0, 0, width, height);
  wl_surface_commit(icon);
  return buffer;
}

struct GSOffer {
  struct wl_data_offer *proxy;
  const char *mime;
  uint32_t action;
};

@interface GSWaylandDrag : NSObject <NSDraggingInfo>
{
@public
  WaylandConfig *config;
  struct wl_data_device *device;
  struct GSOffer *offer;
  int destination;
  NSInteger sequence;
  NSPoint location;
  NSPasteboard *board;
  BOOL entered, accepted, dropped, ready;
  uint32_t enterSerial;
  int input;
  NSMutableData *bytes;
  NSTimer *reader;
  NSTimeInterval deadline;

  struct wl_surface *icon;
  struct wl_buffer *iconBuffer;
  struct wl_data_source *outgoing;
  NSData *payload;
  id sender;
  NSImage *image;
  NSPoint origin;
}
- (id)initWithConfig:(WaylandConfig *)cfg;
- (void)forgetWindow:(int)number;
- (void)notify:(GSAppKitSubtype)kind;
- (void)receive;
- (void)clearOffer;
- (void)deliver;
- (void)endSource:(BOOL)success;
@end

static void offeredType(void *ctx, struct wl_data_offer *proxy, const char *type)
{
  struct GSOffer *o = ctx;
  if (!strcmp(type, DND_FILES)) o->mime = DND_FILES;
  else if (!strcmp(type, DND_UTF8) && (!o->mime || !strcmp(o->mime, DND_PLAIN))) o->mime = DND_UTF8;
  else if (!strcmp(type, DND_PLAIN) && !o->mime) o->mime = DND_PLAIN;
}

static void sourceActions(void *ctx, struct wl_data_offer *proxy, uint32_t actions) {}
static void chosenAction(void *ctx, struct wl_data_offer *proxy, uint32_t action)
{
  ((struct GSOffer *)ctx)->action = action;
}
static const struct wl_data_offer_listener offerEvents = {offeredType, sourceActions, chosenAction};

static void newOffer(void *ctx, struct wl_data_device *dev, struct wl_data_offer *proxy)
{
  struct GSOffer *o = calloc(1, sizeof(*o));
  o->proxy = proxy;
  wl_data_offer_add_listener(proxy, &offerEvents, o);
}

static void freeOffer(struct GSOffer *o)
{
  if (!o) return;
  wl_data_offer_destroy(o->proxy);
  free(o);
}

static void selectionChanged(void *ctx, struct wl_data_device *dev, struct wl_data_offer *proxy)
{
  // Clipboard ownership belongs to gpbs on its separate connection.
  if (proxy) freeOffer(wl_data_offer_get_user_data(proxy));
}

static void dragEnter(void *ctx, struct wl_data_device *dev, uint32_t serial,
                      struct wl_surface *surface, wl_fixed_t x, wl_fixed_t y,
                      struct wl_data_offer *proxy)
{
  GSWaylandDrag *d = ctx;
  [d clearOffer];
  if (!proxy) return;
  struct window *win = surface ? wl_surface_get_user_data(surface) : NULL;
  struct GSOffer *o = wl_data_offer_get_user_data(proxy);
  if (!win || !o || !o->mime || !GSWindowWithNumber(win->window_id))
    {
      wl_data_offer_accept(proxy, serial, NULL);
      if (o) freeOffer(o);
      else wl_data_offer_destroy(proxy);
      return;
    }
  d->offer = o;
  d->destination = win->window_id;
  d->sequence++;
  d->enterSerial = serial;
  d->location = NSMakePoint(wl_fixed_to_double(x), win->height - wl_fixed_to_double(y));
  wl_data_offer_set_actions(proxy, DND_COPY, DND_COPY);
  BOOL files = !strcmp(o->mime, DND_FILES);
  // NSPasteboard talks to gpbs in NSConnectionReplyMode, which can re-entrantly
  // dispatch wl_data_device.leave (freeing o) or a newer enter before returning.
  if (!d->board)
    {
      NSPasteboard *pb = [[NSPasteboard pasteboardWithUniqueName] retain];
      if (!d->board) d->board = pb;
      else { [pb releaseGlobally]; [pb release]; }
      if (d->offer != o) return;
    }
  [d->board declareTypes:[NSArray arrayWithObject:files ? NSFilenamesPboardType : NSStringPboardType]
                   owner:nil];
  if (d->offer != o) return;
  // File destinations may inspect extensions during draggingEntered:. Fetch
  // the URI list only, never open the files. Plain text waits for the drop.
  if (files) [d receive];
  else [d notify:GSAppKitDraggingEnter];
}

static void dragLeave(void *ctx, struct wl_data_device *dev)
{
  GSWaylandDrag *d = ctx;
  // The compositor sends leave immediately after drop, before pipe EOF.
  if (!d->dropped) [d clearOffer];
}

static void dragMotion(void *ctx, struct wl_data_device *dev, uint32_t time,
                       wl_fixed_t x, wl_fixed_t y)
{
  GSWaylandDrag *d = ctx;
  if (!d->offer || d->dropped) return;
  struct window *win = get_window_with_id(d->config, d->destination);
  if (!win) return;
  d->location = NSMakePoint(wl_fixed_to_double(x), win->height - wl_fixed_to_double(y));
  if (d->entered) [d notify:GSAppKitDraggingUpdate];
}

// A modifier can change the destination action with no pointer motion.
// Keep the wire offer copy-only. Files owns any in-process move.
void WLDragModifiersChanged(WaylandConfig *config)
{
  GSWaylandDrag *d = config->drag;
  if (d && d->entered && d->offer && !d->dropped && !strcmp(d->offer->mime, DND_FILES))
    [d notify:GSAppKitDraggingUpdate];
}

static void dragDrop(void *ctx, struct wl_data_device *dev)
{
  GSWaylandDrag *d = ctx;
  if (!d->offer || !d->accepted || d->offer->action != DND_COPY)
    { [d clearOffer]; return; }
  d->dropped = YES;
  if (d->ready) [d deliver];
  else [d receive];
}

static const struct wl_data_device_listener deviceEvents = {
  newOffer, dragEnter, dragLeave, dragMotion, dragDrop, selectionChanged
};

static void sourceTarget(void *ctx, struct wl_data_source *source, const char *type) {}
static void sourceSend(void *ctx, struct wl_data_source *source, const char *type, int32_t fd)
{
  GSWaylandDrag *d = ctx;
  if (source != d->outgoing || !d->payload)
    {
      if (fd >= 0) close(fd);
      return;
    }
  [NSThread detachNewThreadSelector:@selector(writePayload:) toTarget:d
    withObject:[NSArray arrayWithObjects:d->payload, [NSNumber numberWithInt:fd], nil]];
}
static void sourceCancelled(void *ctx, struct wl_data_source *source)
{
  GSWaylandDrag *d = ctx;
  if (source == d->outgoing) [d endSource:NO];
}
static void sourceDropped(void *ctx, struct wl_data_source *source) {}
static void sourceFinished(void *ctx, struct wl_data_source *source)
{
  GSWaylandDrag *d = ctx;
  if (source == d->outgoing) [d endSource:YES];
}
static void sourceAction(void *ctx, struct wl_data_source *source, uint32_t action) {}
static const struct wl_data_source_listener sourceEvents = {
  sourceTarget, sourceSend, sourceCancelled, sourceDropped, sourceFinished, sourceAction
};

@implementation GSWaylandDrag
- (id)initWithConfig:(WaylandConfig *)cfg
{
  if ((self = [super init]))
    {
      config = cfg;
      input = -1;
      device = wl_data_device_manager_get_data_device(cfg->data_manager, cfg->seat);
      wl_data_device_add_listener(device, &deviceEvents, self);
      wl_display_flush(cfg->display);
    }
  return self;
}

- (NSWindow *)draggingDestinationWindow { return destination ? GSWindowWithNumber(destination) : nil; }
- (NSPoint)draggingLocation { return location; }
- (NSUInteger)lumenDraggingModifierFlags { return config->modifiers; }
- (NSInteger)draggingSequenceNumber { return sequence; }
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationCopy; }
- (NSPasteboard *)draggingPasteboard { return board; }
- (id)draggingSource { return sender; }
- (NSImage *)draggedImage { return image; }
- (NSPoint)draggedImageLocation { return location; }
- (void)slideDraggedImageTo:(NSPoint)point {}
- (NSArray *)namesOfPromisedFilesDroppedAtDestination:(NSURL *)url { return nil; }

- (void)notify:(GSAppKitSubtype)kind
{
  if (kind == GSAppKitDraggingEnter) entered = YES;
  if (kind == GSAppKitDraggingExit || kind == GSAppKitDraggingDrop) entered = NO;
  NSWindow *win = [self draggingDestinationWindow];
  if (!win) return;
  [win sendEvent:[NSEvent otherEventWithType:NSAppKitDefined
      location:location modifierFlags:config->modifiers timestamp:0 windowNumber:destination
      context:GSCurrentContext() subtype:kind data1:sequence data2:NSDragOperationCopy]];
}

- (void)postDragEvent:(NSEvent *)event
{
  if (!offer || dropped || [event subtype] != GSAppKitDraggingStatus) return;
  accepted = ([event data2] & (NSDragOperationCopy | NSDragOperationGeneric)) != 0;
  wl_data_offer_accept(offer->proxy, enterSerial, accepted ? offer->mime : NULL);
  wl_display_flush(config->display);
}

- (void)forgetWindow:(int)number
{
  if (number == destination) [self clearOffer];
}

- (void)clearOffer
{
  struct GSOffer *old = offer;
  int oldInput = input;
  NSTimer *oldReader = reader;
  NSMutableData *oldBytes = bytes;
  BOOL wasEntered = entered;

  offer = NULL;
  input = -1;
  reader = nil;
  bytes = nil;
  entered = NO;
  dropped = ready = accepted = NO;

  [oldReader invalidate];
  if (oldInput >= 0) close(oldInput);
  [oldBytes release];
  if (wasEntered) [self notify:GSAppKitDraggingExit];
  destination = 0;
  freeOffer(old);
  wl_display_flush(config->display);
}

- (void)deliver
{
  struct GSOffer *current = offer;
  if (!current) return;
  [self notify:GSAppKitDraggingDrop];
  if (current == offer)
    {
      wl_data_offer_finish(offer->proxy);
      [self clearOffer];
    }
}

- (void)receive
{
  if (!offer || !offer->proxy || !offer->mime || input >= 0 || reader) return;
  int fds[2];
  if (pipe(fds)) { [self clearOffer]; return; }
  input = fds[0];
  fcntl(input, F_SETFL, O_NONBLOCK);
  wl_data_offer_receive(offer->proxy, offer->mime, fds[1]);
  close(fds[1]);
  wl_display_flush(config->display);
  bytes = [NSMutableData new];
  deadline = [NSDate timeIntervalSinceReferenceDate] + 3;
  reader = [NSTimer scheduledTimerWithTimeInterval:.01 target:self selector:@selector(readPayload:)
                          userInfo:nil repeats:YES];
}

- (void)readPayload:(NSTimer *)timer
{
  if (timer != reader) return;
  if (!offer || !offer->mime || [NSDate timeIntervalSinceReferenceDate] > deadline)
    { [self clearOffer]; return; }
  char chunk[16384];
  int budget = 16;
  while (budget-- > 0)
    {
      ssize_t n = read(input, chunk, sizeof(chunk));
      if (n < 0 && (errno == EAGAIN || errno == EINTR)) return;
      if (n < 0 || [bytes length] + n > DND_LIMIT) { [self clearOffer]; return; }
      if (n > 0) { [bytes appendBytes:chunk length:n]; continue; }
      close(input); input = -1;
      [reader invalidate]; reader = nil;
      NSString *text = [[[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding] autorelease];
      [bytes release]; bytes = nil;
      if (!text || [text rangeOfString:@"\0"].location != NSNotFound)
        { [self clearOffer]; return; }
      struct GSOffer *current = offer;
      BOOL ok = NO;
      if (!strcmp(current->mime, DND_FILES))
        {
          NSArray *paths = pathsFromList(text);
          ok = paths && [board setPropertyList:paths forType:NSFilenamesPboardType];
        }
      else ok = [board setString:text forType:NSStringPboardType];
      // NSPasteboard IPC may re-entrantly dispatch dragLeave/dragEnter.
      if (offer != current) return;
      ready = ok;
      if (!ready) [self clearOffer];
      else if (dropped) [self deliver];
      else [self notify:GSAppKitDraggingEnter];
      return;
    }
}

- (void)writePayload:(NSArray *)args
{
  NSAutoreleasePool *pool = [NSAutoreleasePool new];
  sigset_t set;
  sigemptyset(&set); sigaddset(&set, SIGPIPE);
  pthread_sigmask(SIG_BLOCK, &set, NULL);
  NSData *data = [args objectAtIndex:0];
  struct pollfd out = {[[args objectAtIndex:1] intValue], POLLOUT, 0};
  fcntl(out.fd, F_SETFL, O_NONBLOCK);
  NSUInteger sent = 0;
  while (sent < [data length])
    {
      int pr = poll(&out, 1, 2000);
      if (pr < 0 && errno == EINTR) continue;
      if (pr <= 0) break;
      ssize_t n = write(out.fd, (const char *)[data bytes]+sent, [data length]-sent);
      if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
      if (n <= 0) break;
      sent += n;
    }
  close(out.fd);
  [pool drain];
}

- (void)dragImage:(NSImage *)img at:(NSPoint)where offset:(NSSize)offset
            event:(NSEvent *)event pasteboard:(NSPasteboard *)pb source:(id)object slideBack:(BOOL)slide
{
  if (outgoing || config->pointer.button_state != WL_POINTER_BUTTON_STATE_PRESSED) return;
  struct window *win = get_window_with_id(config, [event windowNumber]);
  if (!win || win != config->pointer.focus || !win->surface) return;
  if ([object respondsToSelector:@selector(draggingSourceOperationMaskForLocal:)] &&
      !([object draggingSourceOperationMaskForLocal:NO] & (NSDragOperationCopy | NSDragOperationGeneric))) return;
  BOOL files = [[pb types] containsObject:NSFilenamesPboardType];
  NSArray *paths = files ? [pb propertyListForType:NSFilenamesPboardType] : nil;
  NSData *data = files ? listFromPaths(paths) :
    [[pb stringForType:NSStringPboardType] dataUsingEncoding:NSUTF8StringEncoding];
  if (!data || [data length] > DND_LIMIT) return;
  payload = [data copy];
  sender = [object retain]; image = [img retain]; origin = where;
  outgoing = wl_data_device_manager_create_data_source(config->data_manager);
  wl_data_source_add_listener(outgoing, &sourceEvents, self);
  wl_data_source_offer(outgoing, files ? DND_FILES : DND_UTF8);
  if (!files) wl_data_source_offer(outgoing, DND_PLAIN);
  wl_data_source_set_actions(outgoing, DND_COPY);
  icon = wl_compositor_create_surface(config->compositor);
  wl_data_device_start_drag(device, outgoing, win->surface, icon, config->pointer.serial);
  iconBuffer = drawDragIcon(config, icon, [paths count]);
  wl_display_flush(config->display);
  if ([sender respondsToSelector:@selector(draggedImage:beganAt:)])
    [sender draggedImage:image beganAt:where];
}

- (void)endSource:(BOOL)success
{
  if (iconBuffer) { wl_buffer_destroy(iconBuffer); iconBuffer = NULL; }
  if (icon) { wl_surface_destroy(icon); icon = NULL; }
  if (outgoing) { wl_data_source_destroy(outgoing); outgoing = NULL; }
  wl_display_flush(config->display);
  config->pointer.button_state = WL_POINTER_BUTTON_STATE_RELEASED;
  [payload release]; payload = nil;
  id source = [sender autorelease]; sender = nil;
  NSImage *img = [image autorelease]; image = nil;
  if ([source respondsToSelector:@selector(draggedImage:endedAt:operation:)])
    [source draggedImage:img endedAt:origin operation:success ? NSDragOperationCopy : NSDragOperationNone];
  else if ([source respondsToSelector:@selector(draggedImage:endedAt:deposited:)])
    [source draggedImage:img endedAt:origin deposited:success];
}

- (void)dealloc
{
  [self clearOffer];
  if (outgoing) [self endSource:NO];
  [board releaseGlobally]; [board release];
  wl_data_device_release(device);
  [super dealloc];
}
@end
