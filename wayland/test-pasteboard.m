// SPDX-License-Identifier: GPL-3.0-or-later
// Run in the backend build with an isolated socket in place of the compositor.
#import "WaylandPasteboard.m"
#include <sys/socket.h>

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair)) return 1;
    display = wl_display_connect_to_fd(pair[0]);
    if (!display) return 1;
    owner = [WaylandPbOwner new];
    // A readiness notification can outlive the data that caused it. The
    // watcher must return to serve AppKit clients even on a quiet clipboard.
    alarm(3);
    [owner receivedEvent:(void *)(intptr_t)pair[0] type:ET_RDESC extra:NULL forMode:NSDefaultRunLoopMode];
    alarm(0);
    [owner release];
    wl_display_disconnect(display);
    close(pair[1]);
    [pool drain];
    return 0;
}
