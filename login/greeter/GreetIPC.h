// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <errno.h>

// greetd-ipc(7) uses length-prefixed UTF-8 JSON on a local stream.
// Only one request is outstanding. A malformed reply ends the greeter.
enum { MaxMessage = 65536 };

static NSFileHandle *connectDaemon(void) {
    struct sockaddr_un addr = { .sun_family = AF_UNIX };
    const char *path = getenv("GREETD_SOCK");
    if (!path || !*path || strlen(path) >= sizeof addr.sun_path) return nil;
    strcpy(addr.sun_path, path);
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return nil;
    if (connect(fd, (struct sockaddr *)&addr, sizeof addr)) {
        close(fd);
        return nil;
    }
    return [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
}

static BOOL sendRequest(NSFileHandle *channel, NSDictionary *request) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:NULL];
    if (![data length] || [data length] > MaxMessage) return NO;
    uint32_t length = [data length];
    NSMutableData *frame = [NSMutableData dataWithBytes:&length length:sizeof length];
    [frame appendData:data];
    NSUInteger sent = 0;
    while (sent < [frame length]) {
        ssize_t n = send([channel fileDescriptor], (const char *)[frame bytes]+sent,
                         [frame length]-sent, MSG_NOSIGNAL | MSG_DONTWAIT);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        sent += n;
    }
    explicit_bzero([frame mutableBytes], [frame length]);
    return sent == [frame length];
}

// nil means incomplete. NSNull means invalid.
static id decodeReply(NSData *data) {
    uint32_t length;
    if ([data length] < sizeof length) return nil;
    memcpy(&length, [data bytes], sizeof length);
    if (!length || length > MaxMessage || [data length] > sizeof length + length)
        return [NSNull null];
    if ([data length] < sizeof length + length) return nil;
    NSData *json = [data subdataWithRange:NSMakeRange(sizeof length, length)];
    id obj = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]] ||
        ![[obj objectForKey:@"type"] isKindOfClass:[NSString class]]) return [NSNull null];
    return obj;
}
