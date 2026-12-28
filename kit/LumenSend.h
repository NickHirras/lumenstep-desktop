// SPDX-License-Identifier: LGPL-2.1-or-later
// Ask a service of the session for something without waiting for it.
//
// Casting talks to a television before it answers, and Widgets may be busy
// with a page of its own. An app that waits for either on its main thread
// stops drawing and stops answering the shell. So hand the request over here:
//
//     [LMSend cast:LMCastStopCommand() target:nil then:NULL];
//
//     [LMSend widget:LMWidgetPinRequest(@"feed", fields) target:self then:@selector(kept:)];
//     - (void)kept:(LMSend *)sent      // main thread
//     {
//         [self showToast:LMWidgetSendMessage([sent widgetResult])];
//     }
//
// Requests go out one after the other in the order they were made, so Pause
// and then Play arrive that way. Each has LMSendPatience in all, whatever the
// service does. When the wait may be noticed, as with a television, say what
// is under way before you send. An app that quits gives what is still on its
// way up to a second.
//
// Import LumenSend.inc once per executable.
#pragma once
#import <Foundation/Foundation.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define LMSendPatience 15.0

@interface LMSend : NSObject {
@public
    id (*work)(NSDictionary *request);
    NSDictionary *request;
    id reply, context, target;
    SEL then;
    int widgetResult;
    BOOL widget, answered, arrived;
}
// A command for the casting service, from LumenCast.h.
+ (LMSend *)cast:(NSDictionary *)command target:(id)target then:(SEL)then;
// The page about casting in System Settings.
+ (void)openCastSettings;
// A request for Widgets, from LumenWidgetPin.h.
+ (LMSend *)widget:(NSDictionary *)request target:(id)target then:(SEL)then;
// Whatever the action needs to know again, such as the name of the device.
- (void)setContext:(id)value;
- (id)context;
- (BOOL)ok;                   // The casting service did what it was told.
- (NSDictionary *)reply;
- (int)widgetResult;          // An LMWidgetSendResult.
@end

static inline double LMSendNow(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return now.tv_sec + now.tv_nsec / 1e9;
}

// Waits until the socket is ready for `events`, or `until` has passed.
static inline BOOL LMSendReady(int fd, short events, double until) {
    for (;;) {
        double left = until - LMSendNow();
        if (left <= 0) return NO;
        struct pollfd one = { fd, events, 0 };
        int ready = poll(&one, 1, (int)(left * 1000) + 1);
        if (ready > 0) return YES;
        if (ready < 0 && errno != EINTR) return NO;
    }
}

// The next line without its end, or nil when the whole line is not there in time.
static inline NSData *LMSendReadLine(int fd, NSUInteger most, double until) {
    NSMutableData *line = [NSMutableData data];
    char part[4096];
    while ([line length] < most && LMSendReady(fd, POLLIN, until)) {
        ssize_t got = recv(fd, part, sizeof part, 0);
        if (got < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (got <= 0) return nil;
        const char *end = (const char *)memchr(part, '\n', (size_t)got);
        [line appendBytes:part length:(NSUInteger)(end ? end - part : got)];
        if (end) return line;
    }
    return nil;
}

// Sends one line to a private socket and reads the line that answers it, in
// `seconds` for all of it. A service that `greets` speaks first. YES when the
// line was handed over; *reply is nil when no answer to it came within `answer`
// seconds after that.
static inline BOOL LMSendLine(NSData *line, NSString *socketPath, BOOL greets, double seconds,
                              double answer, NSData **reply) {
    double until = LMSendNow() + seconds;
    if (reply) *reply = nil;
    struct sockaddr_un address;
    memset(&address, 0, sizeof address);
    address.sun_family = AF_UNIX;
    const char *path = [socketPath fileSystemRepresentation];
    if (!path || !path[0] || strlen(path) >= sizeof address.sun_path) return NO;
    memcpy(address.sun_path, path, strlen(path) + 1);
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (fd < 0) return NO;
    // A service that is behind has no room for another caller yet.
    int refused;
    while ((refused = connect(fd, (struct sockaddr *)&address, sizeof address)) != 0 &&
           (errno == EAGAIN || errno == EINTR) && LMSendNow() < until)
        usleep(20000);
    BOOL sent = NO;
    if (!refused && (!greets || LMSendReadLine(fd, 8 * 1024 * 1024, until))) {
        const char *bytes = (const char *)[line bytes];
        size_t left = [line length];
        while (left > 0 && LMSendReady(fd, POLLOUT, until)) {
            ssize_t put = send(fd, bytes, left, MSG_NOSIGNAL);
            if (put < 0 && (errno == EINTR || errno == EAGAIN)) continue;
            if (put <= 0) break;
            bytes += put;
            left -= (size_t)put;
        }
        sent = left == 0;
        // Let the service answer before the socket closes under it.
        NSData *said = sent ? LMSendReadLine(fd, 1024 * 1024, MIN(until, LMSendNow() + answer)) : nil;
        if (reply) *reply = said;
    }
    close(fd);
    return sent;
}
