// SPDX-License-Identifier: LGPL-2.1-or-later
#include <wayland-client.h>
#include <errno.h>
#include <poll.h>

// NSRunLoop can deliver stale readiness, e.g. after a nested loop has
// drained the socket. wl_display_dispatch would then wait indefinitely
// for the *next* event, starving every other client of this run loop.
static int dispatchReady(struct wl_display *display)
{
    if (wl_display_prepare_read(display) == 0) {
        struct pollfd input = {wl_display_get_fd(display), POLLIN, 0};
        int ready = poll(&input, 1, 0);
        if (ready <= 0) {
            int error = errno;
            wl_display_cancel_read(display);
            if (ready < 0 && error != EINTR) return -1;
        } else if (wl_display_read_events(display) < 0) {
            return -1;
        }
    }
    return wl_display_dispatch_pending(display);
}
