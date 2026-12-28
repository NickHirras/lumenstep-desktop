// SPDX-License-Identifier: LGPL-2.1-or-later
// Wireless Casting client helpers: discover targets, inspect the active cast
// session, send media/control commands over the private casting socket, and
// populate native "Cast to Device" menus in Watch, Listen and Files.
#pragma once
#import <AppKit/AppKit.h>
#import "LumenSend.h"
#include <stdlib.h>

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

// Sends one command and returns what the service said, nil when it said
// nothing within `seconds`. It talks to the television before it answers, so
// from a main thread use [LMSend cast:target:then:] in LumenSend.h.
static inline NSDictionary *LMCastAsk(NSDictionary *command, double seconds) {
    if (!command || ![NSJSONSerialization isValidJSONObject:command]) return nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:command options:0 error:NULL];
    if (!json) return nil;
    NSMutableData *line = [NSMutableData dataWithData:json];
    [line appendBytes:"\n" length:1];
    NSData *said = nil;
    LMSendLine(line, LMCastSocketPath(), NO, seconds, seconds, &said);
    id reply = [said length] ? [NSJSONSerialization JSONObjectWithData:said options:0 error:NULL] : nil;
    return [reply isKindOfClass:[NSDictionary class]] ? reply : nil;
}

// Waits for the answer, for 1.5 seconds in all.
static inline NSDictionary *LMCastSendCommand(NSDictionary *command) { return LMCastAsk(command, 1.5); }

static inline NSDictionary *LMCastMediaCommand(NSString *targetId,
                                               NSString *pathOrURL,
                                               NSString *contentType,
                                               NSString *title,
                                               NSString *subtitle,
                                               BOOL isLive,
                                               double startSeconds) {
    if (![targetId length] || ![pathOrURL length]) return nil;
    NSMutableDictionary *req = [NSMutableDictionary dictionary];
    [req setObject:@"cast_media" forKey:@"action"];
    [req setObject:targetId forKey:@"targetId"];
    [req setObject:pathOrURL forKey:@"source"];
    if ([contentType length]) [req setObject:contentType forKey:@"contentType"];
    if ([title length]) [req setObject:title forKey:@"title"];
    if ([subtitle length]) [req setObject:subtitle forKey:@"subtitle"];
    [req setObject:[NSNumber numberWithBool:isLive] forKey:@"isLive"];
    [req setObject:[NSNumber numberWithDouble:startSeconds > 0.0 ? startSeconds : 0.0] forKey:@"startSeconds"];
    return req;
}

static inline NSDictionary *LMCastPlaybackCommand(NSString *command, double value) {
    if (![command length]) return nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:
        @"media_control", @"action",
        command, @"command",
        [NSNumber numberWithDouble:value], @"value",
        nil];
}

static inline NSDictionary *LMCastStopCommand(void) {
    return [NSDictionary dictionaryWithObject:@"stop" forKey:@"action"];
}

// These three wait for the answer, as LMCastSendCommand does.
static inline BOOL LMCastStartMedia(NSString *targetId, NSString *pathOrURL, NSString *contentType,
                                    NSString *title, NSString *subtitle, BOOL isLive, double startSeconds) {
    return [[LMCastSendCommand(LMCastMediaCommand(targetId, pathOrURL, contentType, title, subtitle,
                                                  isLive, startSeconds)) objectForKey:@"ok"] boolValue];
}
static inline BOOL LMCastControlPlayback(NSString *command, double value) {
    return [[LMCastSendCommand(LMCastPlaybackCommand(command, value)) objectForKey:@"ok"] boolValue];
}
static inline BOOL LMCastStop(void) {
    return [[LMCastSendCommand(LMCastStopCommand()) objectForKey:@"ok"] boolValue];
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

    NSDictionary *session = LMCastActiveSession();
    NSString *statusTitle = nil;
    if (session) {
        NSString *devName = [session objectForKey:@"targetName"];
        if (![devName isKindOfClass:[NSString class]] || ![devName length]) devName = @"Device";
        statusTitle = [[session objectForKey:@"state"] isEqual:@"casting"]
            ? [NSString stringWithFormat:@"Casting to %@", devName]
            : [NSString stringWithFormat:@"Connecting to %@\u2026", devName];
    }
    NSArray *devices = LMCastTargets(requireVideo);
    // The menu bar asks again and again. Items that would be the same stay, so a menu that is open does too.
    NSArray *shows = [NSArray arrayWithObjects:devices, statusTitle, nil];
    if ([[[[menu itemArray] lastObject] representedObject] isEqual:shows]) return;

    sPopulatingCastMenu = YES;
    id savedDelegate = [menu delegate];
    [menu setDelegate:nil];
    while ([menu numberOfItems] > 0) {
        [menu removeItemAtIndex:[menu numberOfItems] - 1];
    }
    [menu setAutoenablesItems:NO];

    if (statusTitle) {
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
    [settingsItem setRepresentedObject:shows];
    [menu setDelegate:savedDelegate];
    sPopulatingCastMenu = NO;
}
