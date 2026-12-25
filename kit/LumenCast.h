// SPDX-License-Identifier: LGPL-2.1-or-later
// Wireless Casting client helpers: discover targets, inspect the active cast
// session, send media/control commands over the private casting socket, and
// populate native "Cast to Device" menus in Watch, Listen and Files.
#pragma once
#import <AppKit/AppKit.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/un.h>
#include <unistd.h>

static inline NSString *LMCastEnvironment(const char *name) {
    const char *value = getenv(name);
    return (value && value[0]) ? [NSString stringWithUTF8String:value] : nil;
}

static inline NSString *LMCastRuntimeDir(void) {
    NSString *explicitDir = LMCastEnvironment("LUMEN_CAST_DIR");
    if (explicitDir) return explicitDir;
    NSString *run = LMCastEnvironment("LUMEN_RUN");
    if (!run) run = LMCastEnvironment("XDG_RUNTIME_DIR");
    if (!run || ![run hasPrefix:@"/"]) return nil;
    return [run stringByAppendingPathComponent:@"lumenstep-casting"];
}

static inline NSString *LMCastSocketPath(void) {
    NSString *explicitSock = LMCastEnvironment("LUMEN_CAST_SOCKET");
    if (explicitSock) return explicitSock;
    NSString *dir = LMCastRuntimeDir();
    return dir ? [dir stringByAppendingPathComponent:@"control.sock"] : nil;
}

static inline id LMCastReadJSONFile(NSString *name) {
    NSString *dir = LMCastRuntimeDir();
    if (!dir || ![name length]) return nil;
    NSString *path = [dir stringByAppendingPathComponent:name];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return nil;
    return [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
}

static inline NSArray *LMCastTargets(BOOL requireVideo) {
    id parsed = LMCastReadJSONFile(@"targets.json");
    if (![parsed isKindOfClass:[NSArray class]]) return [NSArray array];
    NSMutableArray *result = [NSMutableArray array];
    for (id item in (NSArray *)parsed) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *dict = (NSDictionary *)item;
        NSString *tid = [dict objectForKey:@"id"];
        NSString *name = [dict objectForKey:@"name"];
        if (![tid isKindOfClass:[NSString class]] || ![tid length]) continue;
        if (![name isKindOfClass:[NSString class]] || ![name length]) continue;
        BOOL hasVideo = [[dict objectForKey:@"supportsVideo"] boolValue];
        BOOL hasAudio = [[dict objectForKey:@"supportsAudio"] boolValue];
        if (requireVideo ? !hasVideo : !(hasAudio || hasVideo)) continue;
        [result addObject:dict];
    }
    return result;
}

static inline NSDictionary *LMCastActiveSession(void) {
    id parsed = LMCastReadJSONFile(@"session.json");
    if (![parsed isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *dict = (NSDictionary *)parsed;
    NSString *state = [dict objectForKey:@"state"];
    if (![state isKindOfClass:[NSString class]]) return nil;
    if ([state isEqual:@"connecting"] || [state isEqual:@"pairing"] || [state isEqual:@"casting"]) {
        return dict;
    }
    return nil;
}

static inline NSDictionary *LMCastSendCommand(NSDictionary *payload) {
    if (!payload || ![NSJSONSerialization isValidJSONObject:payload]) return nil;
    NSString *sockPath = LMCastSocketPath();
    if (!sockPath) return nil;
    const char *path = [sockPath fileSystemRepresentation];
    if (!path || !path[0] || strlen(path) >= sizeof(((struct sockaddr_un *)0)->sun_path)) return nil;

    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    if (!json) return nil;
    NSMutableData *packet = [NSMutableData dataWithData:json];
    [packet appendBytes:"\n" length:1];

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return nil;
    fcntl(fd, F_SETFD, FD_CLOEXEC);

    struct timeval wait = { 1, 500000 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof wait);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &wait, sizeof wait);

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof addr);
    addr.sun_family = AF_UNIX;
    memcpy(addr.sun_path, path, strlen(path) + 1);

    NSDictionary *reply = nil;
    if (connect(fd, (struct sockaddr *)&addr, sizeof addr) == 0) {
        const char *bytes = (const char *)[packet bytes];
        size_t rem = [packet length];
        ssize_t n;
        while (rem > 0) {
            n = send(fd, bytes, rem, MSG_NOSIGNAL);
            if (n < 0) {
                if (errno == EINTR) continue;
                break;
            }
            if (n == 0) break;
            bytes += n;
            rem -= (size_t)n;
        }
        if (rem == 0) {
            NSMutableData *buf = [NSMutableData data];
            char chunk[4096];
            while ([buf length] < 1024 * 1024) {
                n = recv(fd, chunk, sizeof chunk, 0);
                if (n < 0) {
                    if (errno == EINTR) continue;
                    break;
                }
                if (n == 0) break;
                const char *nl = (const char *)memchr(chunk, '\n', (size_t)n);
                if (nl) {
                    [buf appendBytes:chunk length:(NSUInteger)(nl - chunk)];
                    break;
                }
                [buf appendBytes:chunk length:(NSUInteger)n];
            }
            if ([buf length] > 0) {
                id parsed = [NSJSONSerialization JSONObjectWithData:buf options:0 error:NULL];
                if ([parsed isKindOfClass:[NSDictionary class]]) {
                    reply = (NSDictionary *)parsed;
                }
            }
        }
    }
    close(fd);
    return reply;
}

static inline BOOL LMCastStartMedia(NSString *targetId,
                                    NSString *pathOrURL,
                                    NSString *contentType,
                                    NSString *title,
                                    NSString *subtitle,
                                    BOOL isLive,
                                    double startSeconds) {
    if (![targetId length] || ![pathOrURL length]) return NO;
    NSMutableDictionary *req = [NSMutableDictionary dictionary];
    [req setObject:@"cast_media" forKey:@"action"];
    [req setObject:targetId forKey:@"targetId"];
    [req setObject:pathOrURL forKey:@"source"];
    if ([contentType length]) [req setObject:contentType forKey:@"contentType"];
    if ([title length]) [req setObject:title forKey:@"title"];
    if ([subtitle length]) [req setObject:subtitle forKey:@"subtitle"];
    [req setObject:[NSNumber numberWithBool:isLive] forKey:@"isLive"];
    [req setObject:[NSNumber numberWithDouble:startSeconds > 0.0 ? startSeconds : 0.0] forKey:@"startSeconds"];
    NSDictionary *reply = LMCastSendCommand(req);
    return [[reply objectForKey:@"ok"] boolValue];
}

static inline BOOL LMCastControlPlayback(NSString *command, double value) {
    if (![command length]) return NO;
    NSDictionary *req = [NSDictionary dictionaryWithObjectsAndKeys:
        @"media_control", @"action",
        command, @"command",
        [NSNumber numberWithDouble:value], @"value",
        nil];
    NSDictionary *reply = LMCastSendCommand(req);
    return [[reply objectForKey:@"ok"] boolValue];
}

static inline BOOL LMCastStop(void) {
    NSDictionary *req = [NSDictionary dictionaryWithObject:@"stop" forKey:@"action"];
    NSDictionary *reply = LMCastSendCommand(req);
    return [[reply objectForKey:@"ok"] boolValue];
}

static inline BOOL LMCastOpenSettings(void) {
    NSDictionary *req = [NSDictionary dictionaryWithObject:@"open_settings" forKey:@"action"];
    NSDictionary *reply = LMCastSendCommand(req);
    if ([[reply objectForKey:@"ok"] boolValue]) return YES;

    NSString *out = LMCastEnvironment("LUMEN_OUT");
    if (!out) out = LMCastEnvironment("LUMEN_RUN");
    if (!out) out = LMCastEnvironment("XDG_RUNTIME_DIR");
    if (!out || ![out hasPrefix:@"/"]) return NO;

    NSString *path = [out stringByAppendingPathComponent:@"show-settings"];
    NSString *tmp = [out stringByAppendingPathComponent:
        [NSString stringWithFormat:@".show-settings.%d.tmp", (int)getpid()]];
    int fd = open([tmp fileSystemRepresentation], O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    if (fd < 0) return NO;
    static const char body[] = "casting\n";
    ssize_t wrote = write(fd, body, sizeof(body) - 1);
    BOOL ok = (wrote == (ssize_t)(sizeof(body) - 1));
    close(fd);
    if (!ok || rename([tmp fileSystemRepresentation], [path fileSystemRepresentation]) != 0) {
        unlink([tmp fileSystemRepresentation]);
        return NO;
    }
    return YES;
}

static inline void LMCastPopulateMenu(NSMenu *menu,
                                      BOOL requireVideo,
                                      id target,
                                      SEL castToDeviceAction,
                                      SEL stopCastingAction,
                                      SEL openSettingsAction) {
    if (!menu) return;
    static BOOL sPopulatingCastMenu = NO;
    if (sPopulatingCastMenu) return;
    sPopulatingCastMenu = YES;
    id savedDelegate = [menu delegate];
    [menu setDelegate:nil];
    while ([menu numberOfItems] > 0) {
        [menu removeItemAtIndex:[menu numberOfItems] - 1];
    }
    [menu setAutoenablesItems:NO];

    NSDictionary *session = LMCastActiveSession();
    if (session) {
        NSString *devName = [session objectForKey:@"targetName"];
        if (![devName isKindOfClass:[NSString class]] || ![devName length]) devName = @"Device";
        NSString *st = [session objectForKey:@"state"];
        NSString *statusTitle = [st isEqual:@"casting"]
            ? [NSString stringWithFormat:@"Casting to %@", devName]
            : [NSString stringWithFormat:@"Connecting to %@\u2026", devName];
        NSMenuItem *statusItem = [menu addItemWithTitle:statusTitle action:NULL keyEquivalent:@""];
        [statusItem setEnabled:NO];
        if (stopCastingAction) {
            NSMenuItem *stopItem = [menu addItemWithTitle:@"Stop Casting"
                                                   action:stopCastingAction
                                            keyEquivalent:@""];
            [stopItem setTarget:target];
            [stopItem setEnabled:YES];
        }
        [menu addItem:[NSMenuItem separatorItem]];
    }

    NSArray *devices = LMCastTargets(requireVideo);
    NSUInteger onlineCount = 0;
    for (NSDictionary *dev in devices) {
        NSString *name = [dev objectForKey:@"name"] ?: @"Device";
        NSString *proto = [dev objectForKey:@"protocolLabel"] ?: @"Cast";
        BOOL online = [[dev objectForKey:@"online"] boolValue];
        NSString *label = [NSString stringWithFormat:@"%@  \u00b7  %@", name, proto];
        NSMenuItem *item = [menu addItemWithTitle:label action:castToDeviceAction keyEquivalent:@""];
        [item setTarget:target];
        [item setRepresentedObject:dev];
        [item setEnabled:online && castToDeviceAction != NULL];
        if ([[dev objectForKey:@"active"] boolValue]) [item setState:NSOnState];
        if (online) onlineCount++;
    }
    if (![devices count]) {
        NSMenuItem *empty = [menu addItemWithTitle:@"No casting devices found"
                                            action:NULL
                                     keyEquivalent:@""];
        [empty setEnabled:NO];
    } else if (onlineCount == 0) {
        NSMenuItem *offline = [menu addItemWithTitle:@"All saved devices are offline"
                                              action:NULL
                                       keyEquivalent:@""];
        [offline setEnabled:NO];
    }

    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *settingsItem = [menu addItemWithTitle:@"Casting Settings\u2026"
                                               action:openSettingsAction
                                        keyEquivalent:@""];
    [settingsItem setTarget:target];
    [settingsItem setEnabled:openSettingsAction != NULL];
    [menu setDelegate:savedDelegate];
    sPopulatingCastMenu = NO;
}
