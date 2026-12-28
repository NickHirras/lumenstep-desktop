/*
   WaylandCairoShmSurface.h

   Copyright (C) 2020 Free Software Foundation, Inc.

   Author: Sergio L. Pascual <slp@sinrega.org>
   Date: February 2016

   This file is part of GNUstep.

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

#ifndef WaylandCairoShmSurface_h
#define WaylandCairoShmSurface_h

#include "cairo/CairoSurface.h"

struct pool_buffer
{
  int		      poolfd;
  struct wl_shm_pool *pool;
  struct wl_buffer   *buffer;
  cairo_surface_t	  *surface;
  uint32_t	      width, height;
  void	       *data;
  size_t	      size;
  bool		      busy;
  bool		      owned;
  cairo_region_t     *stale; // pixels that are older than the window's drawing
};

struct pool_buffer *
createShmBuffer(int width, int height, struct wl_shm *shm);

void releaseCursorBuffer(struct pool_buffer *buf);

/* A file of a size to share pixels with the compositor, or -1. */
int createPoolFile(off_t size);

@interface WaylandCairoShmSurface : CairoSurface
{
    struct pool_buffer *buffers[2];
    int last_buffer;	    // the one sent last, and the first to be tried again
    struct pool_buffer *shown; // the buffer the compositor has, when it is one of these
    int spare_unused;	    // commits since the other one was needed
    int scale;		    // buffer pixels to a unit of the surface
    cairo_region_t *queued; // drawn since the last commit, in buffer pixels
    cairo_region_t *claimed; // what could hide the windows behind, in surface units
    BOOL solid;		    // and every pixel of it does
}
- (void)destroySurface;
/* Send what was drawn since the last commit. NO if there was nothing to send. */
- (BOOL)present;
@end

#endif
