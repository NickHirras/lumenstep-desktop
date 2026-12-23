// SPDX-License-Identifier: LGPL-2.1-or-later
// Keep on Desktop: hand one request to the Widgets broker over its private
// socket, or leave it in a private queue until Widgets starts.
#pragma once
#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/un.h>
#include <unistd.h>

typedef enum {
    LMWidgetSendFailed = 0,
    LMWidgetSendDelivered = 1,
    LMWidgetSendQueued = 2
} LMWidgetSendResult;

static inline NSString *LMWidgetEnvironment(const char *name) {
    const char *value = getenv(name);
    return value && value[0] ? [NSString stringWithUTF8String:value] : nil;
}

// The private directory holding the broker socket and queue, or nil.
static inline NSString *LMWidgetRuntimeDir(void) {
    NSString *run = LMWidgetEnvironment("LUMEN_RUN");
    return run ? run : LMWidgetEnvironment("XDG_RUNTIME_DIR");
}

// Sends one line to a running broker. NO means that nothing was delivered.
static inline BOOL LMWidgetDeliverLine(NSData *line, NSString *socketPath) {
    struct sockaddr_un address;
    memset(&address, 0, sizeof address);
    address.sun_family = AF_UNIX;
    const char *path = [socketPath fileSystemRepresentation];
    if (!path || !path[0] || strlen(path) >= sizeof address.sun_path) return NO;
    memcpy(address.sun_path, path, strlen(path) + 1);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return NO;
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    struct timeval wait = { 1, 500000 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof wait);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &wait, sizeof wait);
    BOOL sent = NO;
    if (connect(fd, (struct sockaddr *)&address, sizeof address) == 0) {
        // Drain the state snapshot the broker greets each client with.
        char reply[4096];
        ssize_t got;
        size_t total = 0;
        while (total < 8 * 1024 * 1024 && (got = recv(fd, reply, sizeof reply, 0)) > 0) {
            total += (size_t)got;
            if (memchr(reply, '\n', (size_t)got)) break;
        }
        const char *bytes = (const char *)[line bytes];
        size_t left = [line length];
        while (left > 0 && (got = send(fd, bytes, left, MSG_NOSIGNAL)) > 0) {
            bytes += got;
            left -= (size_t)got;
        }
        sent = left == 0;
        if (sent) {
            // Let the broker answer before the socket closes under it.
            wait.tv_sec = 0;
            wait.tv_usec = 400000;
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof wait);
            got = recv(fd, reply, sizeof reply, 0);
            (void)got;
        }
    }
    close(fd);
    return sent;
}

// Appends one line to the queue that the broker drains when it starts.
static inline BOOL LMWidgetQueueLine(NSData *line, NSString *run) {
    if (!run) return NO;
    int fd = open([[run stringByAppendingPathComponent:@"lumen-widgets-pending.jsonl"]
        fileSystemRepresentation], O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) return NO;
    BOOL queued = fchmod(fd, 0600) == 0 &&
        write(fd, [line bytes], [line length]) == (ssize_t)[line length];
    close(fd);
    return queued;
}

// Returns an LMWidgetSendResult. LUMEN_WIDGETS_SOCKET and LUMEN_WIDGETS_LAUNCHER
// replace the installed socket and launcher in tests.
static inline int LMWidgetSendBrokerOp(NSDictionary *payload) {
    if (![NSJSONSerialization isValidJSONObject:payload]) return LMWidgetSendFailed;
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    if (!json) return LMWidgetSendFailed;
    NSMutableData *line = [NSMutableData dataWithData:json];
    [line appendBytes:"\n" length:1];

    NSString *run = LMWidgetRuntimeDir();
    NSString *socketPath = LMWidgetEnvironment("LUMEN_WIDGETS_SOCKET");
    if (!socketPath) socketPath = [run stringByAppendingPathComponent:@"lumen-widgets.sock"];
    if (LMWidgetDeliverLine(line, socketPath)) return LMWidgetSendDelivered;

    NSString *launcher = LMWidgetEnvironment("LUMEN_WIDGETS_LAUNCHER");
    if (!launcher) launcher = @"/usr/lib/lumenstep/show-notifications";
    BOOL canLaunch = [[NSFileManager defaultManager] isExecutableFileAtPath:launcher];
    NSArray *arguments;
    if ([[payload objectForKey:@"op"] isEqual:@"widget_import_preview"]) {
        // A preview needs its review window now, so it starts Widgets with the
        // bundle. The queue carries only pins and drops.
        NSString *path = [payload objectForKey:@"path"];
        if (!canLaunch || ![path isKindOfClass:[NSString class]]) return LMWidgetSendFailed;
        arguments = [NSArray arrayWithObjects:@"widgets", path, nil];
    } else {
        if (!LMWidgetQueueLine(line, run)) return LMWidgetSendFailed;
        arguments = [NSArray arrayWithObjects:@"widgets", @"--background-drain", nil];
    }
    if (canLaunch) {
        @try {
            [NSTask launchedTaskWithLaunchPath:launcher arguments:arguments];
        } @catch (NSException *exception) {
            NSLog(@"Keep on Desktop: %@", [exception reason]);
        }
    }
    return LMWidgetSendQueued;
}

// Pins one structured object, such as an event, contact, note, feed or message.
static inline int LMWidgetPinObject(NSString *kind, NSDictionary *fields) {
    if (![kind length]) return LMWidgetSendFailed;
    NSMutableDictionary *payload = [NSMutableDictionary dictionaryWithDictionary:fields];
    [payload setObject:@"pin_object" forKey:@"op"];
    [payload setObject:kind forKey:@"kind"];
    return LMWidgetSendBrokerOp(payload);
}

// Binds a local file or folder and places its widget.
static inline int LMWidgetBindPath(NSString *path) {
    if (![path length]) return LMWidgetSendFailed;
    return LMWidgetSendBrokerOp([NSDictionary dictionaryWithObjectsAndKeys:
        @"drop_bind", @"op", [NSArray arrayWithObject:path], @"paths",
        [NSNumber numberWithBool:YES], @"place", nil]);
}

// Opens the review for a .lumenwidget bundle. Nothing installs until it is accepted.
static inline int LMWidgetImportBundlePreview(NSString *path) {
    if (![path length]) return LMWidgetSendFailed;
    return LMWidgetSendBrokerOp([NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_import_preview", @"op", path, @"path",
        [NSNumber numberWithBool:YES], @"raise_studio", nil]);
}

// One wording for the result in every app.
static inline NSString *LMWidgetSendMessage(int result) {
    return result == LMWidgetSendDelivered ? @"Sent to the Desktop"
        : result == LMWidgetSendQueued ? @"It will appear when Widgets is running"
        : @"Could not reach Widgets";
}
