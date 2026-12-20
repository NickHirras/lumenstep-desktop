/* WaylandCairoSurface

   WaylandCairoShmSurface - A cairo surface backed by a wayland
   shared memory buffer.
   After the wayland surface is configured, the buffer needs to be
   attached to the surface. Subsequent changes to the cairo surface
   needs to be notified to the wayland server using wl_surface_damage
   and wl_surface_commit. The buffer is freed after the compositor
   releases it and the cairo surface is not in use.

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
#include <cairo/cairo.h>

#include <stdlib.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/mman.h>


static const enum wl_shm_format wl_fmt = WL_SHM_FORMAT_ARGB8888;
static const cairo_format_t	cairo_fmt = CAIRO_FORMAT_ARGB32;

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
static int
createPoolFile(off_t size)
{
  static const char template[] = "/gnustep-shared-XXXXXX";
  const char *path;
  char       *name;
  int	      fd;

  path = getenv("XDG_RUNTIME_DIR");
  if (!path)
    {
      errno = ENOENT;
      return -1;
    }

  name = malloc(strlen(path) + sizeof(template));
  if (!name)
    {
      return -1;
    }

  strcpy(name, path);
  strcat(name, template);

  fd = memfd_create(name, MFD_CLOEXEC);

  free(name);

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
  int scale = window->desktop_scale ?: 1;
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

- (struct pool_buffer *)acquireBufferForWidth:(int)width
                                       height:(int)height
                                          shm:(struct wl_shm *)shm
{
  int slot = -1;
  int i;
  for (i = 0; i < 2; i++)
    {
      int idx = (next_buffer + i) & 1;
      if (buffers[idx] == NULL || !buffers[idx]->busy)
        {
          slot = idx;
          break;
        }
    }

  if (slot >= 0)
    {
      next_buffer = (slot + 1) & 1;
      struct pool_buffer *buf = buffers[slot];
      if (buf && (int)buf->width == width && (int)buf->height == height)
        {
          return buf;
        }
      if (buf)
        {
          buf->owned = false;
          finishBuffer(buf);
          buffers[slot] = NULL;
        }
      buf = createShmBuffer(width, height, shm);
      if (!buf) return NULL;
      if (buf->surface)
        {
          cairo_surface_destroy(buf->surface);
          buf->surface = NULL;
        }
      buf->owned = true;
      buffers[slot] = buf;
      return buf;
    }

  // Both slots are still held by the compositor: allocate a one-shot buffer
  // that frees itself as soon as wl_buffer.release arrives.
  struct pool_buffer *buf = createShmBuffer(width, height, shm);
  if (!buf) return NULL;
  if (buf->surface)
    {
      cairo_surface_destroy(buf->surface);
      buf->surface = NULL;
    }
  buf->owned = false;
  return buf;
}

- (void)handleExposeRect:(NSRect)rect
{
  struct window *window = (struct window *) gsDevice;
  if (!window || !_surface) return;

  int width = cairo_image_surface_get_width(_surface);
  int height = cairo_image_surface_get_height(_surface);
  if (width <= 0 || height <= 0) return;

  // Ignore flushes for a stale surface after a resize already changed window size.
  int scale = window->desktop_scale ?: 1;
  if (width != (int)window->width * scale || height != (int)window->height * scale)
    {
      return;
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

  cairo_surface_flush(_surface);
  struct pool_buffer *buf = [self acquireBufferForWidth:width
                                                 height:height
                                                    shm:window->wlconfig->shm];
  if (!buf) return;

  int srcStride = cairo_image_surface_get_stride(_surface);
  unsigned char *src = cairo_image_surface_get_data(_surface);
  size_t copySize = (size_t)srcStride * (size_t)height;
  if (copySize <= buf->size)
    {
      memcpy(buf->data, src, copySize);
    }

  window->buffer_needs_attach = NO;

  if (window->xdg_surface && (window->has_pending_configure || window->geometry_needs_update))
    {
      if (window->has_pending_configure)
        {
          xdg_surface_ack_configure(window->xdg_surface,
                                    window->pending_configure_serial);
          window->has_pending_configure = NO;
        }
      xdg_surface_set_window_geometry(window->xdg_surface, 0, 0, width, height);
      window->geometry_needs_update = NO;
    }

  buf->busy = true;
  if (window->desktop_scale && wl_surface_get_version(window->surface) >= 3)
    wl_surface_set_buffer_scale(window->surface, scale);
  wl_surface_attach(window->surface, buf->buffer, 0, 0);
  wl_surface_damage(window->surface, 0, 0, window->width, window->height);
  wl_surface_commit(window->surface);
  wl_display_flush(window->wlconfig->display);
}

- (void)destroySurface
{
  // noop this is an offscreen surface
  // no need to destroy it when not visible
}
@end
