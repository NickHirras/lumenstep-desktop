// SPDX-License-Identifier: LGPL-2.1-or-later
// Keep on Desktop: hand one request to the Widgets broker over its private
// socket, or leave it in a private queue until Widgets starts. Send what the
// request functions below return with [LMSend widget:target:then:].
#pragma once
#import <Foundation/Foundation.h>
#import "LumenSend.h"
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>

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

static inline NSData *LMWidgetLine(NSDictionary *request) {
    if (!request || ![NSJSONSerialization isValidJSONObject:request]) return nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:request options:0 error:NULL];
    if (!json) return nil;
    NSMutableData *line = [NSMutableData dataWithData:json];
    [line appendBytes:"\n" length:1];
    return line;
}

// Hands one request to a running broker, which greets each client with a
// snapshot of its state. NO means that nothing was delivered.
// LUMEN_WIDGETS_SOCKET replaces the installed socket in tests.
static inline BOOL LMWidgetDeliver(NSDictionary *request, double seconds) {
    NSData *line = LMWidgetLine(request);
    NSString *path = LMWidgetEnvironment("LUMEN_WIDGETS_SOCKET");
    if (!path) path = [LMWidgetRuntimeDir() stringByAppendingPathComponent:@"lumen-widgets.sock"];
    return line && LMSendLine(line, path, YES, seconds, 0.4, NULL);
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

// Leaves a request that no broker took for when Widgets starts, and starts it.
// Returns an LMWidgetSendResult. LUMEN_WIDGETS_LAUNCHER replaces the installed
// launcher in tests.
static inline int LMWidgetLeaveForLater(NSDictionary *payload) {
    NSData *line = LMWidgetLine(payload);
    NSString *run = LMWidgetRuntimeDir();
    if (!line) return LMWidgetSendFailed;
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
static inline NSDictionary *LMWidgetPinRequest(NSString *kind, NSDictionary *fields) {
    if (![kind length]) return nil;
    NSMutableDictionary *payload = [NSMutableDictionary dictionaryWithDictionary:fields];
    [payload setObject:@"pin_object" forKey:@"op"];
    [payload setObject:kind forKey:@"kind"];
    return payload;
}

// Binds a local file or folder and places its widget.
static inline NSDictionary *LMWidgetBindRequest(NSString *path) {
    if (![path length]) return nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:
        @"drop_bind", @"op", [NSArray arrayWithObject:path], @"paths",
        [NSNumber numberWithBool:YES], @"place", nil];
}

// Opens the review for a .lumenwidget bundle. Nothing installs until it is accepted.
static inline NSDictionary *LMWidgetPreviewRequest(NSString *path) {
    if (![path length]) return nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:
        @"widget_import_preview", @"op", path, @"path",
        [NSNumber numberWithBool:YES], @"raise_studio", nil];
}

// One wording for the result in every app.
static inline NSString *LMWidgetSendMessage(int result) {
    return result == LMWidgetSendDelivered ? @"Sent to the Desktop"
        : result == LMWidgetSendQueued ? @"It will appear when Widgets is running"
        : @"Could not reach Widgets";
}
