/* WaylandCairoSurface

   WaylandCairoShmSurface - A cairo surface backed by a wayland
   shared memory buffer.
   AppKit draws into a private image. A flush names a rectangle around all
   that was drawn, which is often most of the window: a letter typed at the
   top and a count at the bottom. That rectangle is compared with the buffer
   the compositor was last sent, and only the pixels that differ are copied
   and reported as damage, so the compositor uploads and repaints no more
   than changed, and nothing at all when a view drew what was there. A buffer
   the compositor still holds is left alone, and each one remembers what it
   has missed. No more than one commit is sent for each frame the compositor
   shows: see Frames.inc.

   A window that AppKit calls opaque tells the compositor so, which then
   neither draws nor repaints what is behind it. The pixels are read first:
   a window that lets something through anywhere but its rounded corners
   says nothing, whatever AppKit was told.

   Copyright (C) 2020 Free Software Foundation, Inc.

   Author: Sergio L. Pascual <slp@sinrega.org>
   Rewrite: Riccardo Canalicchio <riccardo.canalicchio(at)gmail.com>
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

#define _GNU_SOURCE

#include "wayland/WaylandServer.h"
#include "cairo/WaylandCairoShmSurface.h"
#include "wayland/LumenTokens.h"
#include <cairo/cairo.h>
#include <AppKit/NSGraphics.h>
#include <AppKit/NSWindow.h>
#include <GNUstepGUI/GSDisplayServer.h>

#include <stdlib.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/mman.h>


static const enum wl_shm_format wl_fmt = WL_SHM_FORMAT_ARGB8888;
static const cairo_format_t	cairo_fmt = CAIRO_FORMAT_ARGB32;

/* The most rectangles the compositor is told have changed. wlroots repaints the
   bounds of everything past twenty, and a second change may still be waiting. */
#define MAX_PIECES 16
/* The second buffer is let go after this many commits that did not need it. */
#define SPARE_COMMITS 120
/* Changed rows this close together are looked at as one. */
#define ROW_GAP 8

static void
finishBuffer(struct pool_buffer *buf)
{
  // The buffer can be deleted if it has been released by the compositor
  // and is no longer owned by a WaylandCairoShmSurface or cursor.
  if (buf == NULL || buf->busy || buf->owned || buf->surface != NULL)
  {
    return;
  }
  if (buf->buffer)
    {
      wl_buffer_destroy(buf->buffer);
    }
  if (buf->data)
    {
      munmap(buf->data, buf->size);
    }
  if (buf->stale)
    {
      cairo_region_destroy(buf->stale);
    }
  free(buf);
  return;
}

void
releaseCursorBuffer(struct pool_buffer *buf)
{
  cairo_surface_destroy(buf->surface);
  buf->surface = NULL;
  finishBuffer(buf);
}

static void
buffer_handle_release(void *data, struct wl_buffer *wl_buffer)
{
  struct pool_buffer *buffer = data;
  buffer->busy = false;
  // If the buffer was not released before dealloc
  finishBuffer(buffer);
}

static const struct wl_buffer_listener buffer_listener = {
  // Sent by the compositor when it's no longer using a buffer
  .release = buffer_handle_release,
};

// Creates a file descriptor for the compositor to share pixel buffers
int
createPoolFile(off_t size)
{
  int fd = memfd_create("gnustep-shared", MFD_CLOEXEC);

  if (fd < 0)
    return -1;

  if (ftruncate(fd, size) != 0)
    {
      close(fd);
      return -1;
    }

  return fd;
}

struct pool_buffer *
createShmBuffer(int width, int height, struct wl_shm *shm)
{
  if (width <= 0 || height <= 0 || shm == NULL)
    {
      return NULL;
    }

  uint32_t stride = cairo_format_stride_for_width(cairo_fmt, width);
  size_t   size = (size_t)stride * (size_t)height;

  struct pool_buffer *buf = calloc(1, sizeof(struct pool_buffer));
  if (!buf)
    {
      return NULL;
    }

  void *data = NULL;
  if (size > 0)
    {
      buf->poolfd = createPoolFile(size);
      if (buf->poolfd == -1)
        {
          free(buf);
          return NULL;
        }

      data
	= mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, buf->poolfd, 0);
      if (data == MAP_FAILED)
        {
          close(buf->poolfd);
          free(buf);
          return NULL;
        }

      buf->pool = wl_shm_create_pool(shm, buf->poolfd, size);
      close(buf->poolfd);
      buf->poolfd = -1;
      buf->buffer = wl_shm_pool_create_buffer(buf->pool, 0, width, height,
					      stride, wl_fmt);
      wl_buffer_add_listener(buf->buffer, &buffer_listener, buf);
    }
  else
  {
    free(buf);
    return NULL;
  }

  buf->data = data;
  buf->size = size;
  buf->width = width;
  buf->height = height;
  buf->surface = cairo_image_surface_create_for_data(data, cairo_fmt, width, height, stride);

  if(buf->pool)
  {
    wl_shm_pool_destroy(buf->pool);
    buf->pool = NULL;
  }
  return buf;
}

/* A buffer for a window's pixels, none of which it has yet. */
static struct pool_buffer *
createWindowBuffer(int width, int height, struct wl_shm *shm)
{
  struct pool_buffer *buf = createShmBuffer(width, height, shm);
  if (!buf) return NULL;
  cairo_surface_destroy(buf->surface);
  buf->surface = NULL;
  cairo_rectangle_int_t all = {0, 0, width, height};
  buf->stale = cairo_region_create_rectangle(&all);
  return buf;
}

/* Walk a region as a few rectangles: its own, or its bounds when it is in
   many pieces. */
static int
regionPieces(cairo_region_t *region, cairo_rectangle_int_t pieces[MAX_PIECES])
{
  int count = cairo_region_num_rectangles(region);
  if (count > MAX_PIECES)
    {
      cairo_region_get_extents(region, &pieces[0]);
      return 1;
    }
  int i;
  for (i = 0; i < count; i++) cairo_region_get_rectangle(region, i, &pieces[i]);
  return count;
}

/* What of a window could hide everything behind it, in units of the surface:
   all of a window that AppKit calls opaque but the corners the compositor
   rounds off. NULL for any other surface. */
static cairo_region_t *
opaqueClaim(struct window *window, int width, int height)
{
  if (!window->toplevel || ![GSWindowWithNumber(window->window_id) isOpaque]) return NULL;
  cairo_rectangle_int_t all = {0, 0, width, height};
  cairo_region_t *claim = cairo_region_create_rectangle(&all);
  int corner = MIN(LMRadiusWindow, MIN(width, height) / 2);
  if (!window->maximized && !window->fullscreen && corner > 0)
    {
      int x, y;
      for (y = 0; y < 2; y++)
        for (x = 0; x < 2; x++)
          {
            cairo_rectangle_int_t square = {x ? width - corner : 0, y ? height - corner : 0,
                                            corner, corner};
            cairo_region_subtract_rectangle(claim, &square);
          }
    }
  // Where a picture shows from under the window, the window hides nothing.
  cairo_rectangle_int_t hole;
  if (WLPictureHole(window, &hole.x, &hole.y, &hole.width, &hole.height))
    cairo_region_subtract_rectangle(claim, &hole);
  return claim;
}

/* Whether no pixel of a region lets anything through. The region is in
   surface units and may be limited to a part, in buffer pixels. */
static BOOL
regionIsSolid(cairo_surface_t *image, cairo_region_t *region, int scale, cairo_region_t *part)
{
  int stride = cairo_image_surface_get_stride(image);
  unsigned char *data = cairo_image_surface_get_data(image);
  cairo_region_t *pixels = cairo_region_create();
  int i, count = cairo_region_num_rectangles(region);
  for (i = 0; i < count; i++)
    {
      cairo_rectangle_int_t r;
      cairo_region_get_rectangle(region, i, &r);
      r.x *= scale; r.y *= scale; r.width *= scale; r.height *= scale;
      cairo_region_union_rectangle(pixels, &r);
    }
  if (part) cairo_region_intersect(pixels, part);
  BOOL solid = YES;
  count = cairo_region_num_rectangles(pixels);
  for (i = 0; i < count && solid; i++)
    {
      cairo_rectangle_int_t r;
      cairo_region_get_rectangle(pixels, i, &r);
      int row, x;
      for (row = r.y; row < r.y + r.height && solid; row++)
        {
          const uint32_t *pixel = (const uint32_t *)(data + (size_t)row * stride) + r.x;
          uint32_t all = 0xff000000;
          for (x = 0; x < r.width; x++) all &= pixel[x];
          solid = all == 0xff000000;
        }
    }
  cairo_region_destroy(pixels);
  return solid;
}

/* The first pixel of a row that differs and the one after the last, or NO. */
static BOOL
rowDiffers(const uint32_t *a, const uint32_t *b, int count, int *first, int *end)
{
  int i = 0, j = count;
  while (count - i >= 64 && !memcmp(a + i, b + i, 256)) i += 64;
  while (i < count && a[i] == b[i]) i++;
  if (i == count) return NO;
  while (j - i > 64 && !memcmp(a + j - 64, b + j - 64, 256)) j -= 64;
  while (a[j - 1] == b[j - 1]) j--;
  *first = i;
  *end = j;
  return YES;
}

/* What changed is found in columns of this many pixels. */
#define COLUMN 16
/* The most rows of rectangles looked at together. */
#define MAX_BANDS 64

/* Rows that changed in the same places. */
struct band {
  int y, end, count;
  int left[MAX_PIECES], right[MAX_PIECES];
  // Joined with the next band: how many more pixels each rectangle saved
  // costs, and the number of gaps that are closed for it.
  double join;
  int closed;
};

/* Close the narrowest gaps between spans until so many are left. */
static int
closeGaps(int *left, int *right, int count, int most)
{
  while (count > most)
    {
      int i, narrow = 0;
      for (i = 1; i < count - 1; i++)
        if (left[i + 1] - right[i] < left[narrow + 1] - right[narrow]) narrow = i;
      right[narrow] = right[narrow + 1];
      for (i = narrow + 1; i < count - 1; i++)
        {
          left[i] = left[i + 1];
          right[i] = right[i + 1];
        }
      count--;
    }
  return count;
}

static int
spansWidth(const int *left, const int *right, int count)
{
  int i, width = 0;
  for (i = 0; i < count; i++) width += right[i] - left[i];
  return width;
}

/* The spans of two bands together, up to twice MAX_PIECES. */
static int
joinSpans(const struct band *a, const struct band *b, int *left, int *right)
{
  int i = 0, j = 0, count = 0;
  while (i < a->count || j < b->count)
    {
      BOOL first = j == b->count || (i < a->count && a->left[i] <= b->left[j]);
      int from = first ? a->left[i] : b->left[j], to = first ? a->right[i++] : b->right[j++];
      if (count && from <= right[count - 1])
        right[count - 1] = MAX(right[count - 1], to);
      else
        {
          left[count] = from;
          right[count++] = to;
        }
    }
  return count;
}

/* The cheapest way to join a band with the one below it. */
static void
measureJoin(struct band *a, const struct band *b)
{
  int left[2 * MAX_PIECES], right[2 * MAX_PIECES];
  int count = joinSpans(a, b, left, right), had = a->count + b->count, closed = 0;
  double apart = (double)spansWidth(a->left, a->right, a->count) * (a->end - a->y)
    + (double)spansWidth(b->left, b->right, b->count) * (b->end - b->y);
  a->join = -1;
  for (;; closed++)
    {
      if (had > count && count <= MAX_PIECES)
        {
          double cost = ((double)spansWidth(left, right, count) * (b->end - a->y) - apart) / (had - count);
          if (a->join < 0 || cost < a->join)
            {
              a->join = cost;
              a->closed = closed;
            }
        }
      if (count == 1) return;
      count = closeGaps(left, right, count, count - 1);
    }
}

/* Describe the bands with no more than MAX_PIECES rectangles that cover as
   little more than the changes as they can: fewer is what the compositor
   wants, which repaints the bounds of all past twenty. Rectangles side by side
   have the same rows, or the compositor would cut them up into more. */
static int
fewerSpans(struct band *bands, int count)
{
  int i, total = 0;
  for (i = 0; i < count; i++)
    {
      total += bands[i].count;
      if (i + 1 < count) measureJoin(&bands[i], &bands[i + 1]);
    }
  while (total > MAX_PIECES)
    {
      double best = -1;
      int at = 0, k;
      BOOL join = NO;
      for (i = 0; i < count; i++)
        {
          struct band *b = &bands[i];
          for (k = 0; k + 1 < b->count; k++)
            {
              double cost = (double)(b->left[k + 1] - b->right[k]) * (b->end - b->y);
              if (best < 0 || cost < best) { best = cost; at = i; join = NO; }
            }
          if (i + 1 < count && (best < 0 || b->join < best)) { best = b->join; at = i; join = YES; }
        }
      struct band *b = &bands[at];
      total -= b->count;
      if (join)
        {
          int left[2 * MAX_PIECES], right[2 * MAX_PIECES];
          int both = joinSpans(b, b + 1, left, right);
          total -= b[1].count;
          b->count = closeGaps(left, right, both, both - b->closed);
          memcpy(b->left, left, b->count * sizeof(int));
          memcpy(b->right, right, b->count * sizeof(int));
          b->end = b[1].end;
          memmove(b + 1, b + 2, (count - at - 2) * sizeof(*b));
          count--;
        }
      else
        b->count = closeGaps(b->left, b->right, b->count, b->count - 1);
      total += b->count;
      if (at + 1 < count) measureJoin(b, b + 1);
      if (at) measureJoin(b - 1, b);
    }
  return count;
}

/* The spans of the columns that are marked. */
static int
columnSpans(const unsigned char *marked, int columns, int width, int *left, int *right)
{
  int x, count = 0;
  for (x = 0; x < columns; x++)
    {
      if (!marked[x]) continue;
      int from = x * COLUMN;
      while (x < columns && marked[x]) x++;
      if (count == MAX_PIECES)
        count = closeGaps(left, right, count, MAX_PIECES - 1);
      left[count] = from;
      right[count++] = MIN(width, x * COLUMN);
    }
  return count;
}

/* Add to a region where two images of one size differ, looking only in
   another region. */
static void
addDifferences(cairo_region_t *into, cairo_region_t *where,
               const unsigned char *a, const unsigned char *b, int stride)
{
  int width = stride / 4, columns = (width + COLUMN - 1) / COLUMN;
  struct band bands[MAX_BANDS];
  unsigned char *marked = calloc(1, columns);
  int count = 0, i, k, pieces = cairo_region_num_rectangles(where);
  if (!marked)
    {
      cairo_region_union(into, where);
      return;
    }
  // Rectangles side by side are of the same rows, and come one after the other.
  for (i = 0; i < pieces; i = k)
    {
      cairo_rectangle_int_t r, side;
      cairo_region_get_rectangle(where, i, &r);
      int row;
      for (k = i + 1; k < pieces; k++)
        {
          cairo_region_get_rectangle(where, k, &side);
          if (side.y != r.y) break;
        }
      for (row = r.y; row < r.y + r.height; row++)
        {
          const uint32_t *one = (const uint32_t *)(a + (size_t)row * stride);
          const uint32_t *two = (const uint32_t *)(b + (size_t)row * stride);
          BOOL differs = NO;
          int n, first, end;
          for (n = i; n < k; n++)
            {
              cairo_region_get_rectangle(where, n, &side);
              if (!rowDiffers(one + side.x, two + side.x, side.width, &first, &end)) continue;
              first += side.x;
              end += side.x;
              if (!differs && !(count && row - bands[count - 1].end <= ROW_GAP))
                {
                  // The band above is complete. Two far down a long window become one.
                  if (count)
                    bands[count - 1].count = columnSpans(marked, columns, width,
                      bands[count - 1].left, bands[count - 1].right);
                  memset(marked, 0, columns);
                  if (count == MAX_BANDS)
                    {
                      struct band *last = &bands[--count - 1];
                      int left[2 * MAX_PIECES], right[2 * MAX_PIECES];
                      last->count = closeGaps(left, right, joinSpans(last, last + 1, left, right), MAX_PIECES);
                      memcpy(last->left, left, last->count * sizeof(int));
                      memcpy(last->right, right, last->count * sizeof(int));
                      last->end = last[1].end;
                    }
                  bands[count++].y = row;
                }
              differs = YES;
              int x;
              for (x = first / COLUMN; x * COLUMN < end; x++)
                {
                  int from = MAX(first, x * COLUMN), to = MIN(end, (x + 1) * COLUMN);
                  if (!marked[x] && memcmp(one + from, two + from, (to - from) * 4)) marked[x] = 1;
                }
            }
          if (differs) bands[count - 1].end = row + 1;
        }
    }
  if (count)
    bands[count - 1].count = columnSpans(marked, columns, width, bands[count - 1].left, bands[count - 1].right);
  free(marked);
  count = fewerSpans(bands, count);

  cairo_rectangle_int_t bounds;
  cairo_region_get_extents(where, &bounds);
  for (i = 0; i < count; i++)
    for (k = 0; k < bands[i].count; k++)
      {
        // From the first pixel that differs to the last, within the columns.
        int from = MAX(bands[i].left[k], bounds.x), to = MIN(bands[i].right[k], bounds.x + bounds.width);
        int row, first, end, left = to, right = from;
        for (row = bands[i].y; row < bands[i].end; row++)
          {
            const uint32_t *one = (const uint32_t *)(a + (size_t)row * stride);
            const uint32_t *two = (const uint32_t *)(b + (size_t)row * stride);
            if (left > from && rowDiffers(one + from, two + from, left - from, &first, &end))
              left = from + first;
            if (right < to && rowDiffers(one + right, two + right, to - right, &first, &end))
              right += end;
          }
        cairo_rectangle_int_t piece = {left, bands[i].y, right - left, bands[i].end - bands[i].y};
        if (right > left) cairo_region_union_rectangle(into, &piece);
      }
}

@implementation WaylandCairoShmSurface
- (id)initWithDevice:(void *)device
{
  struct window *window = (struct window *) device;
  int width = (int)window->width;
  int height = (int)window->height;
  NSDebugLog(@"WaylandCairoShmSurface: initWithDevice win=%d (%dx%d)",
	     window->window_id, width, height);

  gsDevice = device;
  if (width <= 0 || height <= 0)
    {
      return nil;
    }

  // Draw into a private persistent Cairo image surface and copy completed frames
  // into a non-busy wl_shm buffer on flush so resizes never show empty or torn buffers.
  scale = MAX(1, window->scale);
  _surface = cairo_image_surface_create(cairo_fmt, width * scale, height * scale);
  if (_surface == NULL || cairo_surface_status(_surface) != CAIRO_STATUS_SUCCESS)
    {
      if (_surface)
        {
          cairo_surface_destroy(_surface);
          _surface = NULL;
        }
      NSDebugLog(@"can't create cairo surface");
      return nil;
    }

  if (scale > 1) cairo_surface_set_device_scale(_surface, scale, scale);
  // The compositor has none of this surface yet.
  cairo_rectangle_int_t all = {0, 0, width * scale, height * scale};
  queued = cairo_region_create_rectangle(&all);
  window->buffer_drawn = NO;
  window->buffer_needs_attach = NO;
  window->wcs = self;

  return self;
}

- (void)dealloc
{
  struct window *window = (struct window *) gsDevice;
  // A resize may already have installed a replacement surface.
  if (window->wcs == self) window->wcs = nil;
  NSDebugLog(@"WaylandCairoSurface: dealloc win=%d", window->window_id);
  if (_surface)
    {
      cairo_surface_destroy(_surface);
      _surface = NULL;
    }
  if (queued) cairo_region_destroy(queued);
  if (claimed) cairo_region_destroy(claimed);
  int i;
  for (i = 0; i < 2; i++)
    {
      if (buffers[i])
        {
          buffers[i]->owned = false;
          finishBuffer(buffers[i]);
          buffers[i] = NULL;
        }
    }

  [super dealloc];
}

- (NSSize)size
{
  if (_surface == NULL)
    {
      return NSZeroSize;
    }
  // CairoGState computes its transform using logical point dimensions.
  double sx, sy;
  cairo_surface_get_device_scale(_surface, &sx, &sy);
  return NSMakeSize(cairo_image_surface_get_width(_surface) / sx,
		    cairo_image_surface_get_height(_surface) / sy);
}

/* The buffer sent last is the first choice: it has missed the least. With a
   compositor that copies a buffer to the GPU and gives it straight back, it
   is the only one there ever is. */
- (struct pool_buffer *)acquireBufferForWidth:(int)width
                                       height:(int)height
                                          shm:(struct wl_shm *)shm
{
  int i;
  for (i = 0; i < 2; i++)
    {
      int slot = (last_buffer + i) & 1;
      struct pool_buffer *buf = buffers[slot];
      if (buf && buf->busy) continue;
      if (!buf)
        {
          buf = createWindowBuffer(width, height, shm);
          if (!buf) return NULL;
          buf->owned = true;
          buffers[slot] = buf;
        }
      if (i == 0 && buffers[slot ^ 1] && !buffers[slot ^ 1]->busy
          && ++spare_unused > SPARE_COMMITS)
        {
          buffers[slot ^ 1]->owned = false;
          finishBuffer(buffers[slot ^ 1]);
          buffers[slot ^ 1] = NULL;
        }
      if (i == 1 || !buffers[slot ^ 1]) spare_unused = 0;
      last_buffer = slot;
      return buf;
    }

  // Both slots are still held by the compositor: allocate a one-shot buffer
  // that frees itself as soon as wl_buffer.release arrives.
  return createWindowBuffer(width, height, shm);
}

/* The window's size in buffer pixels, or NO for a surface that a resize or a
   change of scale has already replaced. */
- (BOOL)currentWidth:(int *)width height:(int *)height
{
  struct window *window = (struct window *) gsDevice;
  if (!window || !_surface) return NO;
  *width = cairo_image_surface_get_width(_surface);
  *height = cairo_image_surface_get_height(_surface);
  return *width > 0 && *height > 0 && scale == MAX(1, window->scale)
    && *width == (int)window->width * scale && *height == (int)window->height * scale;
}

- (void)handleExposeRect:(NSRect)rect
{
  struct window *window = (struct window *) gsDevice;
  int width, height;
  if (![self currentWidth:&width height:&height]) return;

  // AppKit measures a window from its bottom edge, a buffer from its top.
  int left = MAX(0, (int)floor(NSMinX(rect) * scale));
  int top = MAX(0, (int)floor((window->height - NSMaxY(rect)) * scale));
  int right = MIN(width, (int)ceil(NSMaxX(rect) * scale));
  int bottom = MIN(height, (int)ceil((window->height - NSMinY(rect)) * scale));
  if (right > left && bottom > top)
    {
      cairo_rectangle_int_t drawn = {left, top, right - left, bottom - top};
      cairo_region_union_rectangle(queued, &drawn);
    }

  // Wait for the full window redraw after a resize before presenting the new buffer.
  if (window->resize_pending &&
      (NSWidth(rect) + 1.0 < window->width || NSHeight(rect) + 1.0 < window->height))
    {
      return;
    }

  NSDebugLog(@"[CairoSurface handleExposeRect] %d (%dx%d)",
	     window->window_id, width, height);

  window->resize_pending = NO;
  window->buffer_drawn = YES;
  window->buffer_needs_attach = YES;

  if (!window->configured || !window->surface)
    {
      return;
    }

  // One commit for each frame the compositor shows. What answers the
  // compositor, a new size or the first picture of a window, is not held back.
  if (window->frame && window->presented && !window->has_pending_configure
      && !window->geometry_needs_update)
    {
      window->frame_queued = YES;
      WLFrameWait(window);
      return;
    }
  [self present];
}

/* Tell the compositor what of the window hides the ones behind, when that
   has changed. Called with what was drawn since the last commit. */
- (void)tellOpaque:(BOOL)redrawn width:(int)width height:(int)height
{
  struct window *window = (struct window *) gsDevice;
  cairo_region_t *claim = opaqueClaim(window, width / scale, height / scale);
  BOOL changed = !claim != !claimed || (claim && !cairo_region_equal(claim, claimed));
  if (claim)
    {
      if (changed || (!solid && redrawn))
        solid = regionIsSolid(_surface, claim, scale, NULL);
      else if (solid)
        solid = regionIsSolid(_surface, claim, scale, queued);
    }
  if (claimed) cairo_region_destroy(claimed);
  claimed = claim;

  BOOL tell = claim && solid;
  if (!tell && !window->opaque_told) return;
  if (tell && window->opaque_told && !changed) return;
  struct wl_region *region = NULL;
  if (tell)
    {
      region = wl_compositor_create_region(window->wlconfig->compositor);
      int i, count = cairo_region_num_rectangles(claim);
      for (i = 0; i < count; i++)
        {
          cairo_rectangle_int_t r;
          cairo_region_get_rectangle(claim, i, &r);
          wl_region_add(region, r.x, r.y, r.width, r.height);
        }
    }
  wl_surface_set_opaque_region(window->surface, region);
  if (region) wl_region_destroy(region);
  window->opaque_told = tell;
}

- (BOOL)present
{
  struct window *window = (struct window *) gsDevice;
  int width, height;
  if (![self currentWidth:&width height:&height]) return NO;
  if (!window->configured || !window->surface || !window->buffer_drawn || window->resize_pending)
    return NO;

  cairo_rectangle_int_t all = {0, 0, width, height};
  // A surface that has just been given its role has nothing to keep, and
  // neither has one whose last picture went out in a buffer that is gone.
  struct pool_buffer *had = window->presented ? shown : NULL;
  if (!had) cairo_region_union_rectangle(queued, &all);
  if (cairo_region_is_empty(queued)) return NO;

  // What differs from the picture the compositor has, which the buffer sent
  // last still holds. AppKit flushes one rectangle around everything it drew,
  // and views often draw what was there already.
  cairo_surface_flush(_surface);
  cairo_rectangle_int_t pieces[MAX_PIECES];
  int stride = cairo_image_surface_get_stride(_surface);
  unsigned char *src = cairo_image_surface_get_data(_surface);
  cairo_region_t *changed;
  if (had)
    {
      changed = cairo_region_create();
      addDifferences(changed, queued, src, had->data, stride);
    }
  else
    changed = cairo_region_copy(queued);
  BOOL redrawn = cairo_region_contains_rectangle(queued, &all) == CAIRO_REGION_OVERLAP_IN;
  BOOL answers = window->xdg_surface
    && (window->has_pending_configure || window->geometry_needs_update);
  if (cairo_region_is_empty(changed) && !answers)
    {
      // A view drew what was already there.
      cairo_region_destroy(changed);
      cairo_region_subtract(queued, queued);
      window->frame_queued = NO;
      window->buffer_needs_attach = NO;
      WLPictureFlush(window);
      return NO;
    }

  struct pool_buffer *buf = [self acquireBufferForWidth:width
                                                 height:height
                                                    shm:window->wlconfig->shm];
  if (!buf)
    {
      cairo_region_destroy(changed);
      return NO;
    }
  unsigned char *dst = buf->data;

  // Bring the buffer up to date: what it missed while the compositor held
  // another, and what changed since.
  cairo_region_union(buf->stale, changed);
  int i, row, count = cairo_region_num_rectangles(buf->stale);
  for (i = 0; i < count; i++)
    {
      cairo_rectangle_int_t r;
      cairo_region_get_rectangle(buf->stale, i, &r);
      for (row = r.y; row < r.y + r.height; row++)
        memcpy(dst + (size_t)row * stride + (size_t)r.x * 4,
               src + (size_t)row * stride + (size_t)r.x * 4, (size_t)r.width * 4);
    }
  cairo_region_subtract(buf->stale, buf->stale);
  for (i = 0; i < 2; i++)
    if (buffers[i] && buffers[i] != buf) cairo_region_union(buffers[i]->stale, changed);

  if (window->xdg_surface && (window->has_pending_configure || window->geometry_needs_update))
    {
      if (window->has_pending_configure)
        {
          xdg_surface_ack_configure(window->xdg_surface,
                                    window->pending_configure_serial);
          window->has_pending_configure = NO;
        }
      xdg_surface_set_window_geometry(window->xdg_surface, 0, 0,
                                      width / scale, height / scale);
      window->geometry_needs_update = NO;
    }

  [self tellOpaque:redrawn width:width height:height];

  buf->busy = true;
  int version = wl_surface_get_version(window->surface);
  if (version >= 3) wl_surface_set_buffer_scale(window->surface, scale);
  wl_surface_attach(window->surface, buf->buffer, 0, 0);
  count = regionPieces(changed, pieces);
  cairo_region_destroy(changed);
  for (i = 0; i < count; i++)
    {
      if (version >= 4)
        wl_surface_damage_buffer(window->surface, pieces[i].x, pieces[i].y,
                                 pieces[i].width, pieces[i].height);
      else // An older compositor counts in units of the surface.
        wl_surface_damage(window->surface, pieces[i].x / scale, pieces[i].y / scale,
                          (pieces[i].width + 2 * scale - 1) / scale,
                          (pieces[i].height + 2 * scale - 1) / scale);
    }
  cairo_region_subtract(queued, queued);
  window->buffer_needs_attach = NO;
  window->frame_queued = NO;
  window->presented = YES;
  // A buffer of the window's own stays to compare with. One made because
  // both were held frees itself when the compositor lets it go.
  shown = buf->owned ? buf : NULL;
  WLFrameRequest(window);
  WLPictureCommitted(window);
  wl_surface_commit(window->surface);
  wl_display_flush(window->wlconfig->display);
  return YES;
}

- (void)destroySurface
{
  // noop this is an offscreen surface
  // no need to destroy it when not visible
}
@end
