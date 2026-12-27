// SPDX-License-Identifier: GPL-3.0-or-later
// Run in the backend build with an isolated socket in place of the compositor.
#import "WaylandPasteboard.m"
#include <sys/socket.h>

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSArray *paths = pathsFromList(@"# note\r\nfile:///tmp/Screen%20%23%201%20%C3%A9.mp4\r\n");
    NSCAssert([paths count]==1 && [[paths firstObject] isEqual:@"/tmp/Screen # 1 é.mp4"], @"lost capture path");
    NSCAssert(!pathsFromList(@"file:///tmp/a\nfile://remote/other") &&
              !pathsFromList(@"file:///tmp/a%00b") && !pathsFromList(@"https://invalid/"), @"nonlocal path");
    // Select All in a folder of photos.
    NSMutableArray *photos = [NSMutableArray array];
    int i;
    for (i = 0; i < 5000; i++)
        [photos addObject:[NSString stringWithFormat:@"/home/person/Photos/Été #%d.jpg", i]];
    NSString *list = [[[NSString alloc] initWithData:listFromPaths(photos) encoding:NSUTF8StringEncoding] autorelease];
    NSCAssert([pathsFromList(list) isEqual:photos], @"many files");
    NSCAssert(sensitiveTypes([NSArray arrayWithObject:@"application/x-kde-passwordManagerHint"]) &&
              sensitiveTypes([NSArray arrayWithObject:@"org.nspasteboard.ConcealedType"]) &&
              sensitiveTypes([NSArray arrayWithObjects:NSFilenamesPboardType, NSStringPboardType, nil]) &&
              !sensitiveTypes([NSArray arrayWithObject:NSStringPboardType]), @"clipboard hints");
    // Browsers offer several image formats and no text. Take PNG when present.
    offered(NULL, NULL, "text/html");
    offered(NULL, NULL, "image/webp");
    NSCAssert(!incoming && !strcmp(incomingImage, "image/webp"), @"lost image format");
    offered(NULL, NULL, "image/png");
    offered(NULL, NULL, "image/jpeg");
    NSCAssert(!strcmp(incomingImage, "image/png"), @"PNG preference");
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
