// SPDX-License-Identifier: LGPL-2.1-or-later
// A moving picture that the compositor shows under a window.
//
// A player that draws each frame into its window has the frame scaled by
// Cairo, compared and copied with the rest of the window, uploaded and drawn
// again by the compositor. Here the frame goes to the compositor as it came
// from the decoder, on a surface of its own under the window, and the
// compositor scales it, on the graphics card when it has one. The window
// leaves that part of itself clear and is not redrawn for a frame at all.
// What it draws over the picture, a caption or a control, is laid over it by
// the compositor.
//
// The surface follows the window: its place and its pictures take effect with
// a commit of the window, so a hole and what shows through it move together.
// It is paced as the window is: one picture for each frame shown, and a few a
// second for a window nobody can see. See Frames.inc.
//
// The compositor rounds a window's corners and not what is under them, so a
// picture that would reach a rounded corner is refused and the caller draws
// it itself.

#include <sys/mman.h>
#include <unistd.h>
#include "wayland/LumenTokens.h"
#include "cairo/WaylandCairoShmSurface.h"
#include "viewporter-client.h"
#include "viewporter-code.c"

struct picture_buffer
{
  struct wl_buffer *buffer;
  void *data;
  size_t size;
  int width, height;
  BOOL busy;   // the compositor reads it
  BOOL orphan; // and nothing else will: free it when the compositor lets go
};

struct picture
{
  struct wl_surface *surface;
  struct wl_subsurface *sub;
  struct wp_viewport *viewport;
  struct picture_buffer *buffers[3];
  struct picture_buffer *queued; // drawn, and waiting for the frame before it to be shown
  struct wl_callback *frame;
  double frame_since;
  uint64_t serial;      // of the picture the compositor has, or is about to
  BOOL has_serial;
  BOOL attached;        // the compositor has a picture
  int width, height;    // of that picture, in its own pixels
  BOOL owed;            // something waits for a commit of the window
  BOOL scheduled;       // and the end of this turn of the run loop will see to it
  int x, y, w, h;       // where it shows, in units of the window from its top left
  double sx, sy, sw, sh; // the part of the picture that shows there
};

static void
pictureBufferFree(struct picture_buffer *buf)
{
  if (!buf) return;
  if (buf->busy)
    {
      buf->orphan = YES;
      return;
    }
  wl_buffer_destroy(buf->buffer);
  munmap(buf->data, buf->size);
  free(buf);
}

static void
pictureBufferReleased(void *data, struct wl_buffer *buffer)
{
  struct picture_buffer *buf = data;
  buf->busy = NO;
  if (buf->orphan) pictureBufferFree(buf);
}

static const struct wl_buffer_listener pictureBufferListener = { .release = pictureBufferReleased };

/* A buffer whose fourth byte is not looked at, so the compositor knows that
   nothing shows through it. */
static struct picture_buffer *
pictureBufferMake(WaylandConfig *config, int width, int height)
{
  size_t size = (size_t)width * 4 * (size_t)height;
  int fd = createPoolFile(size);
  if (fd < 0) return NULL;
  void *data = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  struct picture_buffer *buf = data == MAP_FAILED ? NULL : calloc(1, sizeof *buf);
  if (!buf)
    {
      if (data != MAP_FAILED) munmap(data, size);
      close(fd);
      return NULL;
    }
  struct wl_shm_pool *pool = wl_shm_create_pool(config->shm, fd, size);
  close(fd);
  buf->buffer = wl_shm_pool_create_buffer(pool, 0, width, height, width * 4, WL_SHM_FORMAT_XRGB8888);
  wl_shm_pool_destroy(pool);
  wl_buffer_add_listener(buf->buffer, &pictureBufferListener, buf);
  buf->data = data;
  buf->size = size;
  buf->width = width;
  buf->height = height;
  return buf;
}

/* A buffer of this size that the compositor is not reading. */
static struct picture_buffer *
pictureBufferFor(WaylandConfig *config, struct picture *picture, int width, int height)
{
  int i, slot = -1;
  for (i = 0; i < 3; i++)
    {
      struct picture_buffer *buf = picture->buffers[i];
      if (buf && (buf->width != width || buf->height != height))
        {
          if (picture->queued == buf) picture->queued = NULL;
          pictureBufferFree(buf);
          picture->buffers[i] = buf = NULL;
        }
      if (buf && !buf->busy && buf != picture->queued) return buf;
      if (!buf && slot < 0) slot = i;
    }
  if (slot < 0) return NULL;
  return picture->buffers[slot] = pictureBufferMake(config, width, height);
}

static void pictureFrameDone(void *data, struct wl_callback *callback, uint32_t time);
static const struct wl_callback_listener pictureFrameListener = { .done = pictureFrameDone };

/* The window is committed, or about to be, and takes with it what the
   picture has waiting. */
void
WLPictureCommitted(struct window *window)
{
  if (window->picture) window->picture->owed = NO;
}

@interface WaylandServer (Pictures)
- (void)lumenHidePictureOfWindow:(int)win;
- (void)lumenCommitPicture:(NSNumber *)number;
@end

/* Commit the window for the picture's sake, unless drawing of its own is on
   the way and will. */
static void
pictureCommitNow(struct window *window)
{
  struct picture *picture = window->picture;
  if (!picture || !picture->owed || !window->surface || !window->configured || !window->presented
      || window->frame_queued || window->has_pending_configure)
    return;
  picture->owed = NO;
  wl_surface_commit(window->surface);
  wl_display_flush(window->wlconfig->display);
}

/* The window is to be committed when this turn of the run loop ends. A view
   that shows or hides a picture while it draws is flushed before that, and
   the hole it drew goes out in the same commit. */
static void
pictureCommitWindow(struct window *window)
{
  struct picture *picture = window->picture;
  picture->owed = YES;
  if (picture->scheduled) return;
  picture->scheduled = YES;
  afterWindowUpdate(window, @selector(lumenCommitPicture:));
}

/* The window had nothing new to send after all. */
void
WLPictureFlush(struct window *window)
{
  pictureCommitNow(window);
}

static void
pictureSend(struct window *window, struct picture_buffer *buf)
{
  struct picture *picture = window->picture;
  buf->busy = YES;
  wl_surface_attach(picture->surface, buf->buffer, 0, 0);
  // In the picture's own pixels. What a surface under another sends waits for
  // the window's commit, and wlroots 0.18 forgets the viewport of a surface
  // that waits unless this very commit set it. It would take the picture's
  // place in the window for pixels of the picture, and renew only that corner.
  if (wl_surface_get_version(picture->surface) >= 4)
    wl_surface_damage_buffer(picture->surface, 0, 0, buf->width, buf->height);
  else
    wl_surface_damage(picture->surface, 0, 0, INT32_MAX, INT32_MAX);
  if (!picture->frame)
    {
      picture->frame = wl_surface_frame(picture->surface);
      wl_callback_add_listener(picture->frame, &pictureFrameListener, window);
      picture->frame_since = frameNow();
    }
  wl_surface_commit(picture->surface);
  picture->attached = YES;
  picture->width = buf->width;
  picture->height = buf->height;
  pictureCommitWindow(window);
}

/* The compositor has shown the last picture, or will not say. */
static void
pictureShown(struct window *window)
{
  struct picture *picture = window->picture;
  struct picture_buffer *buf = picture->queued;
  picture->queued = NULL;
  if (buf) pictureSend(window, buf);
}

static void
pictureFrameDone(void *data, struct wl_callback *callback, uint32_t time)
{
  struct window *window = data;
  wl_callback_destroy(callback);
  if (!window->picture || window->picture->frame != callback) return;
  window->picture->frame = NULL;
  pictureShown(window);
}

/* A picture that waits on a frame nobody will show is sent anyway, as a
   window's drawing is. Whether any picture still waits. */
static BOOL
pictureLate(struct window *window, double now)
{
  struct picture *picture = window->picture;
  if (!picture || !picture->frame || !picture->queued) return NO;
  if (now - picture->frame_since >= FRAME_LATE)
    {
      wl_callback_destroy(picture->frame);
      picture->frame = NULL;
      pictureShown(window);
    }
  return YES;
}

/* The window's surface is going, and what hangs under it goes first. */
void
WLPictureForget(struct window *window)
{
  struct picture *picture = window->picture;
  if (!picture) return;
  window->picture = NULL;
  [[NSRunLoop currentRunLoop] cancelPerformSelector:@selector(lumenCommitPicture:)
                                             target:window->instance
                                           argument:[NSNumber numberWithInt:window->window_id]];
  if (picture->frame) wl_callback_destroy(picture->frame);
  if (picture->viewport) wp_viewport_destroy(picture->viewport);
  if (picture->sub) wl_subsurface_destroy(picture->sub);
  if (picture->surface) wl_surface_destroy(picture->surface);
  int i;
  for (i = 0; i < 3; i++)
    if (picture->buffers[i])
      {
        // Nothing reads a buffer of a surface that is gone.
        picture->buffers[i]->busy = NO;
        pictureBufferFree(picture->buffers[i]);
      }
  free(picture);
}

/* What of the window shows the picture and not the window, in units of the
   window from its top left, or NO. */
BOOL
WLPictureHole(struct window *window, int *x, int *y, int *width, int *height)
{
  struct picture *picture = window->picture;
  if (!picture || !picture->attached) return NO;
  *x = picture->x;
  *y = picture->y;
  *width = picture->w;
  *height = picture->h;
  return YES;
}

/* Whether a rectangle reaches a corner that the compositor rounds off. */
static BOOL
pictureInCorner(struct window *window, int x, int y, int width, int height)
{
  if (window->maximized || window->fullscreen) return NO;
  int corner = LMRadiusWindow;
  BOOL atSide = x < corner || x + width > (int)window->width - corner;
  BOOL atEnd = y < corner || y + height > (int)window->height - corner;
  return atSide && atEnd;
}

@implementation WaylandServer (Pictures)

- (void)lumenCommitPicture:(NSNumber *)number
{
  struct window *window = get_window_with_id(wlconfig, [number intValue]);
  if (!window || window->terminated || !window->picture) return;
  // A window that cannot be committed yet is asked again with the next picture.
  window->picture->scheduled = NO;
  pictureCommitNow(window);
}

/* Show a picture under a window. The pixels are rows of blue, green, red and
   a byte that is not looked at, from the top. The whole picture is scaled to
   a rectangle of the window, of which only the part inside another shows:
   both are AppKit's, measured from the window's bottom left. A picture with
   the serial of the one shown last is not sent again, only put in its place.
   NO when the compositor cannot do it or the place reaches a rounded corner:
   the caller then draws the picture itself, and nothing is shown here. */
- (BOOL)lumenShowPicture:(const void *)pixels
                    size:(NSSize)size
             bytesPerRow:(int)stride
                  serial:(unsigned long long)serial
                      in:(NSRect)rect
               clippedTo:(NSRect)clip
                ofWindow:(int)win
{
  struct window *window = get_window_with_id(wlconfig, win);
  int width = (int)size.width, height = (int)size.height;
  if (!window || window->terminated || !window->surface || !window->toplevel
      || !wlconfig->subcompositor || !wlconfig->viewporter || !wlconfig->shm
      || !pixels || width <= 0 || height <= 0 || width > 8192 || height > 8192 || stride < width * 4
      || NSWidth(rect) < 1 || NSHeight(rect) < 1)
    {
      [self lumenHidePictureOfWindow:win];
      return NO;
    }

  // What shows: whole units of the window, and the part of the picture that
  // falls on them.
  NSRect seen = NSIntersectionRect(NSIntersectionRect(rect, clip),
                                   NSMakeRect(0, 0, window->width, window->height));
  int left = (int)ceil(NSMinX(seen) - 0.001), right = (int)floor(NSMaxX(seen) + 0.001);
  int bottom = (int)ceil(NSMinY(seen) - 0.001), top = (int)floor(NSMaxY(seen) + 0.001);
  int x = left, y = (int)window->height - top, w = right - left, h = top - bottom;
  if (w < 1 || h < 1 || pictureInCorner(window, x, y, w, h))
    {
      [self lumenHidePictureOfWindow:win];
      return NO;
    }
  double sx = (left - NSMinX(rect)) / NSWidth(rect) * width;
  double sy = (NSMaxY(rect) - top) / NSHeight(rect) * height;
  double sw = w / NSWidth(rect) * width, sh = h / NSHeight(rect) * height;
  sx = MAX(0, MIN(sx, width - 1));
  sy = MAX(0, MIN(sy, height - 1));
  sw = MAX(1, MIN(sw, width - sx));
  sh = MAX(1, MIN(sh, height - sy));

  struct picture *picture = window->picture;
  if (!picture)
    {
      picture = window->picture = calloc(1, sizeof *picture);
      if (!picture) return NO;
      picture->surface = wl_compositor_create_surface(wlconfig->compositor);
      // Nothing of it takes the pointer: the window under the pointer does.
      struct wl_region *none = wl_compositor_create_region(wlconfig->compositor);
      wl_surface_set_input_region(picture->surface, none);
      wl_region_destroy(none);
      picture->sub = wl_subcompositor_get_subsurface(wlconfig->subcompositor, picture->surface,
                                                     window->surface);
      wl_subsurface_place_below(picture->sub, window->surface);
      picture->viewport = wp_viewporter_get_viewport(wlconfig->viewporter, picture->surface);
      picture->x = picture->y = -1;
    }

  BOOL moved = x != picture->x || y != picture->y || w != picture->w || h != picture->h
    || sx != picture->sx || sy != picture->sy || sw != picture->sw || sh != picture->sh;
  BOOL fresh = !picture->has_serial || serial != picture->serial || !picture->attached;
  struct picture_buffer *buf = NULL;
  if (fresh)
    {
      // While the frame before is not shown, the newest picture waits in one
      // buffer and replaces what waited there.
      buf = picture->queued && picture->queued->width == width && picture->queued->height == height
        ? picture->queued : pictureBufferFor(wlconfig, picture, width, height);
      if (!buf)
        {
          // Every buffer is with the compositor. The next picture will do,
          // unless the one there is of another size: the part of it to show
          // was worked out for this one.
          if (!picture->attached || width != picture->width || height != picture->height)
            {
              [self lumenHidePictureOfWindow:win];
              return NO;
            }
        }
      else
        {
          int row;
          if (stride == width * 4)
            memcpy(buf->data, pixels, (size_t)stride * height);
          else
            for (row = 0; row < height; row++)
              memcpy((char *)buf->data + (size_t)row * width * 4,
                     (const char *)pixels + (size_t)row * stride, (size_t)width * 4);
          picture->serial = serial;
          picture->has_serial = YES;
        }
    }

  if (moved)
    {
      picture->x = x; picture->y = y; picture->w = w; picture->h = h;
      picture->sx = sx; picture->sy = sy; picture->sw = sw; picture->sh = sh;
      wl_subsurface_set_position(picture->sub, x, y);
      wp_viewport_set_source(picture->viewport, wl_fixed_from_double(sx), wl_fixed_from_double(sy),
                             wl_fixed_from_double(sw), wl_fixed_from_double(sh));
      wp_viewport_set_destination(picture->viewport, w, h);
    }

  BOOL late = picture->frame && frameNow() - picture->frame_since >= FRAME_LATE;
  if (buf && (moved || !picture->attached || !picture->frame || late))
    {
      // A picture in a new place goes with it, so the two never differ.
      if (late)
        {
          wl_callback_destroy(picture->frame);
          picture->frame = NULL;
        }
      picture->queued = NULL;
      pictureSend(window, buf);
    }
  else if (buf)
    {
      picture->queued = buf;
      WLFrameWait(window);
    }
  else if (moved)
    {
      wl_surface_commit(picture->surface);
      pictureCommitWindow(window);
    }
  return YES;
}

/* Show no picture under a window. The window draws there again. */
- (void)lumenHidePictureOfWindow:(int)win
{
  struct window *window = get_window_with_id(wlconfig, win);
  struct picture *picture = window ? window->picture : NULL;
  if (!picture || !picture->attached) return;
  picture->queued = NULL;
  picture->attached = NO;
  picture->has_serial = NO;
  wl_surface_attach(picture->surface, NULL, 0, 0);
  wl_surface_commit(picture->surface);
  pictureCommitWindow(window);
}

@end
