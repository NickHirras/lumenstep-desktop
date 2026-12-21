// SPDX-License-Identifier: LGPL-2.1-or-later
#import <AppKit/AppKit.h>
#import <LumenStep/LumenLifetime.inc>
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

@interface TestWorker : NSObject {
@public
    int shows;
    int stops;
}
- (void)showWork:(id)sender;
- (void)stopWork:(id)sender;
@end

@implementation TestWorker
- (void)showWork:(id)sender { shows++; }
- (void)stopWork:(id)sender { stops++; }
@end

static int makeServer(const char *path) {
    unlink(path);
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    assert(fd >= 0);
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof addr);
    addr.sun_family = AF_UNIX;
    assert(strlen(path) < sizeof addr.sun_path);
    memcpy(addr.sun_path, path, strlen(path) + 1);
    socklen_t len = (socklen_t)(offsetof(struct sockaddr_un, sun_path) + strlen(path) + 1);
    assert(bind(fd, (struct sockaddr *)&addr, len) == 0);
    assert(listen(fd, 4) == 0);
    return fd;
}

static void pumpRunLoop(NSTimeInterval seconds) {
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

static int waitAccept(int serverFD) {
    for (int i = 0; i < 60; i++) {
        int client = accept(serverFD, NULL, NULL);
        if (client >= 0) {
            int flags = fcntl(client, F_GETFL, 0);
            if (flags >= 0) fcntl(client, F_SETFL, flags | O_NONBLOCK);
            fcntl(client, F_SETFD, FD_CLOEXEC);
            return client;
        }
        pumpRunLoop(0.02);
    }
    return -1;
}

static NSMutableArray *readMessages(int fd, NSMutableData *buf, NSTimeInterval waitSec) {
    NSMutableArray *out = [NSMutableArray array];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:waitSec];
    uint8_t tmp[4096];
    do {
        for (;;) {
            ssize_t n = recv(fd, tmp, sizeof tmp, MSG_DONTWAIT);
            if (n > 0) {
                [buf appendBytes:tmp length:(NSUInteger)n];
                continue;
            }
            break;
        }
        for (;;) {
            const uint8_t *bytes = [buf bytes];
            NSUInteger len = [buf length];
            if (!len) break;
            const uint8_t *nl = memchr(bytes, '\n', len);
            if (!nl) break;
            NSUInteger lineLen = (NSUInteger)(nl - bytes);
            if (lineLen > 0) {
                NSData *line = [NSData dataWithBytes:bytes length:lineLen];
                NSDictionary *msg = [NSJSONSerialization JSONObjectWithData:line options:0 error:NULL];
                assert([msg isKindOfClass:[NSDictionary class]]);
                [out addObject:msg];
            }
            [buf replaceBytesInRange:NSMakeRange(0, lineLen + 1) withBytes:NULL length:0];
        }
        if ([out count] > 0) break;
        pumpRunLoop(0.015);
    } while ([deadline timeIntervalSinceNow] > 0);
    return out;
}

static void sendCommand(int fd, NSString *type, NSString *opID) {
    NSDictionary *cmd = [NSDictionary dictionaryWithObjectsAndKeys:type, @"type", opID, @"id", nil];
    NSData *json = [NSJSONSerialization dataWithJSONObject:cmd options:0 error:NULL];
    assert(json != nil);
    NSMutableData *line = [NSMutableData dataWithData:json];
    [line appendBytes:"\n" length:1];
    ssize_t n = send(fd, [line bytes], [line length], MSG_NOSIGNAL);
    assert(n == (ssize_t)[line length]);
}

int main(int argc, const char **argv) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];

    char sockPath[128];
    const char *rt = getenv("XDG_RUNTIME_DIR");
    assert(rt && rt[0]);
    snprintf(sockPath, sizeof sockPath, "%s/lumen-activities.sock", rt);
    unlink(sockPath);

    TestWorker *worker = [TestWorker new];

    // 1. Standalone mode (no socket present): local getters/setters/clamping work with zero delay.
    LMActivity *standalone = [LMActivity begin:@"Local Export" owner:worker show:@selector(showWork:) stop:@selector(stopWork:)];
    assert([[standalone activityKind] isEqualToString:@"job"]);
    assert([standalone totalUnits] == 0 && [standalone completedUnits] == 0);
    assert([[standalone appIdentifier] length] > 0);
    [standalone setProgressCompleted:150 total:100];
    assert([standalone completedUnits] == 100 && [standalone totalUnits] == 100);
    [standalone setProgressCompleted:-5 total:100];
    assert([standalone completedUnits] == 0 && [standalone totalUnits] == 100);
    [standalone setProgressCompleted:42 total:100];
    assert([standalone completedUnits] == 42 && [standalone totalUnits] == 100);
    [standalone setProgressCompleted:10 total:0];
    assert([standalone completedUnits] == 0 && [standalone totalUnits] == 0);
    [standalone setStatusText:@"  Encoding video  "];
    assert([[standalone statusText] isEqualToString:@"Encoding video"]);
    [standalone setAppIdentifier:@"org.lumenstep.videoeditor"];
    assert([[standalone appIdentifier] isEqualToString:@"org.lumenstep.videoeditor"]);
    [standalone setActivityKind:@"playback"];
    assert([[standalone activityKind] isEqualToString:@"playback"]);
    [standalone setActivityKind:@"job"];
    assert([[standalone activityKind] isEqualToString:@"job"]);
    [standalone stop:nil];
    assert([standalone isStopping] && ![standalone canStop] && worker->stops == 1);
    [standalone stopFailed];
    assert(![standalone isStopping] && [standalone canStop]);
    [standalone finish];
    pumpRunLoop(0.02);

    // 2. Real AF_UNIX socket round-trip: upsert, progress, show, stop, stopFailed, reconnect republish, finish.
    int serverFD = makeServer(sockPath);
    worker->shows = 0;
    worker->stops = 0;
    // Prevent NSApp terminate on idle exit during test.
    NSWindow *keepAlive = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 100, 100)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [[LMLifetime shared] openWindow:keepAlive];

    LMActivity *job = [LMActivity begin:@"Exporting Summer Trip" owner:worker show:@selector(showWork:) stop:@selector(stopWork:)];
    NSString *opID = [[job identifier] retain];
    int peerFD = waitAccept(serverFD);
    assert(peerFD >= 0);

    NSMutableData *buf = [NSMutableData data];
    NSMutableArray *msgs = readMessages(peerFD, buf, 0.5);
    assert([msgs count] >= 1);
    NSDictionary *first = [msgs objectAtIndex:0];
    assert([[first objectForKey:@"type"] isEqualToString:@"upsert"]);
    assert([[first objectForKey:@"id"] isEqualToString:opID]);
    assert([[first objectForKey:@"label"] isEqualToString:@"Exporting Summer Trip"]);
    assert([[first objectForKey:@"can_stop"] boolValue] == YES);
    assert([[first objectForKey:@"stopping"] boolValue] == NO);

    [job setAppIdentifier:@"org.lumenstep.videoeditor"];
    [job setProgressCompleted:42 total:100];
    [job setStatusText:@"42 of 100 frames"];
    pumpRunLoop(0.05);
    msgs = readMessages(peerFD, buf, 0.5);
    assert([msgs count] >= 1);
    NSDictionary *latest = [msgs lastObject];
    assert([[latest objectForKey:@"app_id"] isEqualToString:@"org.lumenstep.videoeditor"]);
    assert([[latest objectForKey:@"completed"] integerValue] == 42);
    assert([[latest objectForKey:@"total"] integerValue] == 100);
    assert([[latest objectForKey:@"status"] isEqualToString:@"42 of 100 frames"]);

    // Server -> Worker: show and stop commands dispatched on main run loop.
    sendCommand(peerFD, @"show", opID);
    pumpRunLoop(0.08);
    assert(worker->shows == 1);

    sendCommand(peerFD, @"stop", opID);
    pumpRunLoop(0.08);
    assert(worker->stops == 1 && [job isStopping]);
    msgs = readMessages(peerFD, buf, 0.5);
    assert([msgs count] >= 1);
    assert([[[msgs lastObject] objectForKey:@"stopping"] boolValue] == YES);
    assert([[[msgs lastObject] objectForKey:@"can_stop"] boolValue] == NO);

    [job stopFailed];
    msgs = readMessages(peerFD, buf, 0.5);
    assert([msgs count] >= 1);
    assert([[[msgs lastObject] objectForKey:@"stopping"] boolValue] == NO);
    assert([[[msgs lastObject] objectForKey:@"can_stop"] boolValue] == YES);

    // Simulate panel restart: close peer and rebind listening socket at same path.
    close(peerFD);
    close(serverFD);
    pumpRunLoop(0.15);
    serverFD = makeServer(sockPath);
    peerFD = waitAccept(serverFD);
    assert(peerFD >= 0);
    [buf setLength:0];
    msgs = readMessages(peerFD, buf, 0.5);
    assert([msgs count] >= 1);
    NSDictionary *repub = [msgs lastObject];
    assert([[repub objectForKey:@"type"] isEqualToString:@"upsert"]);
    assert([[repub objectForKey:@"id"] isEqualToString:opID]);
    assert([[repub objectForKey:@"completed"] integerValue] == 42);
    assert([[repub objectForKey:@"total"] integerValue] == 100);

    // Finish emits finish payload cleanly.
    [job finish];
    msgs = readMessages(peerFD, buf, 0.5);
    assert([msgs count] >= 1);
    NSDictionary *done = [msgs lastObject];
    assert([[done objectForKey:@"type"] isEqualToString:@"finish"]);
    assert([[done objectForKey:@"id"] isEqualToString:opID]);

    close(peerFD);
    close(serverFD);
    unlink(sockPath);
    [opID release];
    [keepAlive release];
    [worker release];
    [pool drain];
    printf("LumenKit live activities transport tests passed\n");
    return 0;
}
