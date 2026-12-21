// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenLifetime.h"
#include <errno.h>
#include <signal.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

// A process-lifetime wakeup owned by the singleton. AppKit's synchronous
// SIGTERM handler can reenter window teardown while a button is tracking.
// Only async-signal-safe work belongs here. The counter coalesces requests.
static volatile sig_atomic_t lmTerminationFD = -1;
static void lmRequestTermination(int signalNumber) {
    int saved = errno;
    uint64_t one = 1;
    while (write(lmTerminationFD, &one, sizeof one) < 0 && errno == EINTR) {}
    errno = saved;
}

static NSString *lmActivitiesSocketPath(void) {
    const char *explicitPath = getenv("LUMEN_ACTIVITIES_SOCKET");
    if (explicitPath && explicitPath[0]) {
        return [NSString stringWithUTF8String:explicitPath];
    }
    const char *runtime = getenv("XDG_RUNTIME_DIR");
    if (!runtime || !runtime[0]) runtime = getenv("LUMEN_RUN");
    if (!runtime || !runtime[0]) return nil;
    return [[NSString stringWithUTF8String:runtime] stringByAppendingPathComponent:@"lumen-activities.sock"];
}

static NSString *lmCleanActivityString(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) return nil;
    NSString *trimmed = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [trimmed length] ? trimmed : nil;
}

@implementation LMLifetime
+ (instancetype)shared {
    NSAssert([NSThread isMainThread], @"Use LMLifetime on the main thread");
    static LMLifetime *session;
    if (!session) session = [self new];
    return session;
}
- (instancetype)init {
    if ((self = [super init])) {
        windows = [NSMutableSet new];
        activities = [NSMutableArray new];
        activitySocket = -1;
        activityReadBuffer = [NSMutableData new];
        activityWriteBuffer = [NSMutableData new];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(closing:)
            name:NSWindowWillCloseNotification object:nil];
    }
    return self;
}
- (void)stopActivityReconnectTimer {
    if (activityReconnectTimer) {
        [activityReconnectTimer invalidate];
        [activityReconnectTimer release];
        activityReconnectTimer = nil;
    }
}
- (void)disconnectActivitySocketAndRetry:(BOOL)retry {
    if (activitySocket >= 0) {
        NSRunLoop *loop = [NSRunLoop mainRunLoop];
        [loop removeEvent:(void *)(intptr_t)activitySocket type:ET_RDESC forMode:NSDefaultRunLoopMode all:NO];
        if (activityWriteWatcherActive) {
            [loop removeEvent:(void *)(intptr_t)activitySocket type:ET_WDESC forMode:NSDefaultRunLoopMode all:NO];
            activityWriteWatcherActive = NO;
        }
        int fd = activitySocket;
        activitySocket = -1;
        close(fd);
    }
    [activityReadBuffer setLength:0];
    [activityWriteBuffer setLength:0];
    if (retry && [activities count] > 0) {
        if (!activityReconnectTimer) {
            activityReconnectTimer = [[NSTimer scheduledTimerWithTimeInterval:0.5
                target:self selector:@selector(retryActivityConnect:)
                userInfo:nil repeats:YES] retain];
        }
    } else {
        [self stopActivityReconnectTimer];
    }
}
- (void)dealloc {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self disconnectActivitySocketAndRetry:NO];
    [activityReadBuffer release];
    [activityWriteBuffer release];
    [windows release];
    [activities release];
    [super dealloc];
}
- (BOOL)handleTerminationOnMainThread {
    NSAssert([NSThread isMainThread], @"Install termination handling on the main thread");
    if (lmTerminationFD >= 0) return YES;
    struct sigaction action = {0};
    action.sa_handler = lmRequestTermination;
    action.sa_flags = SA_RESTART;
    sigemptyset(&action.sa_mask);
    int fd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
    if (fd < 0) return NO;
    lmTerminationFD = fd;
    if (sigaction(SIGTERM, &action, NULL) != 0) {
        lmTerminationFD = -1;
        close(fd);
        return NO;
    }
    [[NSRunLoop mainRunLoop] addEvent:(void *)(intptr_t)fd type:ET_RDESC
        watcher:self forMode:NSDefaultRunLoopMode];
    return YES;
}
- (void)beginCommand { commandDepth++; }
- (void)endCommand {
    NSAssert(commandDepth, @"Unbalanced LMLifetime command");
    if (--commandDepth == 0 && terminationRequested) {
        terminationRequested = NO;
        // Wake the outer loop once the button has delivered its action.
        lmRequestTermination(SIGTERM);
    }
}
- (NSDictionary *)upsertPayloadForActivity:(LMActivity *)activity {
    NSString *processName = [[NSProcessInfo processInfo] processName] ?: @"";
    return [NSDictionary dictionaryWithObjectsAndKeys:
        @"upsert", @"type",
        [activity identifier] ?: @"", @"id",
        [activity label] ?: @"", @"label",
        [activity statusText] ?: @"", @"status",
        [activity appIdentifier] ?: @"", @"app_id",
        processName, @"process",
        [NSNumber numberWithInteger:[activity completedUnits]], @"completed",
        [NSNumber numberWithInteger:[activity totalUnits]], @"total",
        [NSNumber numberWithBool:[activity canStop]], @"can_stop",
        [NSNumber numberWithBool:[activity isStopping]], @"stopping",
        [activity activityKind] ?: @"job", @"kind",
        nil];
}
- (void)appendActivityPayload:(NSDictionary *)payload {
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    if (!json) return;
    [activityWriteBuffer appendData:json];
    [activityWriteBuffer appendBytes:"\n" length:1];
}
- (void)flushActivitySocket {
    if (activitySocket < 0) return;
    while ([activityWriteBuffer length] > 0) {
        const uint8_t *bytes = [activityWriteBuffer bytes];
        NSUInteger len = [activityWriteBuffer length];
        ssize_t sent = send(activitySocket, bytes, len, MSG_NOSIGNAL | MSG_DONTWAIT);
        if (sent > 0) {
            [activityWriteBuffer replaceBytesInRange:NSMakeRange(0, (NSUInteger)sent) withBytes:NULL length:0];
            continue;
        }
        if (sent < 0 && errno == EINTR) continue;
        if (sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            if (!activityWriteWatcherActive) {
                [[NSRunLoop mainRunLoop] addEvent:(void *)(intptr_t)activitySocket
                    type:ET_WDESC watcher:self forMode:NSDefaultRunLoopMode];
                activityWriteWatcherActive = YES;
            }
            return;
        }
        [self disconnectActivitySocketAndRetry:([activities count] > 0)];
        return;
    }
    if (activityWriteWatcherActive) {
        [[NSRunLoop mainRunLoop] removeEvent:(void *)(intptr_t)activitySocket
            type:ET_WDESC forMode:NSDefaultRunLoopMode all:NO];
        activityWriteWatcherActive = NO;
    }
    if ([activities count] == 0) {
        [self disconnectActivitySocketAndRetry:NO];
    }
}
- (void)queueActivityPayload:(NSDictionary *)payload {
    if (activitySocket < 0) return;
    [self appendActivityPayload:payload];
    [self flushActivitySocket];
}
- (BOOL)connectActivitySocket {
    if (activitySocket >= 0) return YES;
    NSString *pathObj = lmActivitiesSocketPath();
    if (![pathObj length]) return NO;
    const char *path = [pathObj fileSystemRepresentation];
    size_t pathLen = strlen(path);
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof addr);
    if (pathLen == 0 || pathLen >= sizeof addr.sun_path) return NO;
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if (fd < 0) return NO;
    addr.sun_family = AF_UNIX;
    memcpy(addr.sun_path, path, pathLen + 1);
    socklen_t addrLen = (socklen_t)(offsetof(struct sockaddr_un, sun_path) + pathLen + 1);
    int rc = connect(fd, (struct sockaddr *)&addr, addrLen);
    if (rc != 0 && errno != EINPROGRESS) {
        close(fd);
        if ([activities count] > 0 && !activityReconnectTimer) {
            activityReconnectTimer = [[NSTimer scheduledTimerWithTimeInterval:0.5
                target:self selector:@selector(retryActivityConnect:)
                userInfo:nil repeats:YES] retain];
        }
        return NO;
    }
    activitySocket = fd;
    [self stopActivityReconnectTimer];
    [[NSRunLoop mainRunLoop] addEvent:(void *)(intptr_t)fd
        type:ET_RDESC watcher:self forMode:NSDefaultRunLoopMode];
    // Republish all live activities on initial connect and after panel restart.
    for (LMActivity *act in activities) {
        [self appendActivityPayload:[self upsertPayloadForActivity:act]];
    }
    if (rc == 0) {
        [self flushActivitySocket];
    } else if (!activityWriteWatcherActive) {
        [[NSRunLoop mainRunLoop] addEvent:(void *)(intptr_t)fd
            type:ET_WDESC watcher:self forMode:NSDefaultRunLoopMode];
        activityWriteWatcherActive = YES;
    }
    return YES;
}
- (void)retryActivityConnect:(NSTimer *)timer {
    if ([activities count] == 0) {
        [self stopActivityReconnectTimer];
        return;
    }
    [self connectActivitySocket];
}
- (void)readActivitySocket {
    if (activitySocket < 0) return;
    uint8_t buf[4096];
    BOOL eof = NO;
    BOOL fatal = NO;
    for (;;) {
        ssize_t n = recv(activitySocket, buf, sizeof buf, MSG_DONTWAIT);
        if (n > 0) {
            if ([activityReadBuffer length] + (NSUInteger)n > 65536) {
                fatal = YES;
                break;
            }
            [activityReadBuffer appendBytes:buf length:(NSUInteger)n];
            continue;
        }
        if (n == 0) {
            eof = YES;
            break;
        }
        if (errno == EINTR) continue;
        if (errno == EAGAIN || errno == EWOULDBLOCK) break;
        fatal = YES;
        break;
    }
    NSMutableArray *commands = [NSMutableArray array];
    for (;;) {
        const uint8_t *bytes = [activityReadBuffer bytes];
        NSUInteger len = [activityReadBuffer length];
        if (len == 0) break;
        const uint8_t *nl = memchr(bytes, '\n', len);
        if (!nl) break;
        NSUInteger lineLen = (NSUInteger)(nl - bytes);
        if (lineLen > 0) {
            NSData *lineData = [NSData dataWithBytes:bytes length:lineLen];
            id obj = [NSJSONSerialization JSONObjectWithData:lineData options:0 error:NULL];
            if ([obj isKindOfClass:[NSDictionary class]]) {
                [commands addObject:obj];
            }
        }
        [activityReadBuffer replaceBytesInRange:NSMakeRange(0, lineLen + 1) withBytes:NULL length:0];
    }
    for (NSDictionary *cmd in commands) {
        NSString *type = [cmd objectForKey:@"type"];
        NSString *opID = [cmd objectForKey:@"id"];
        if (![type isKindOfClass:[NSString class]] || ![opID isKindOfClass:[NSString class]]) continue;
        NSArray *snapshot = [[activities copy] autorelease];
        for (LMActivity *act in snapshot) {
            if (![[act identifier] isEqualToString:opID]) continue;
            if ([type isEqualToString:@"show"]) [act showActivity:self];
            else if ([type isEqualToString:@"stop"]) [act stop:self];
            break;
        }
    }
    if ((eof || fatal) && activitySocket >= 0) {
        [self disconnectActivitySocketAndRetry:([activities count] > 0)];
    }
}
- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode {
    if (type == ET_RDESC && (intptr_t)data == lmTerminationFD) {
        uint64_t requests;
        if (read(lmTerminationFD, &requests, sizeof requests) == sizeof requests) {
            if (commandDepth) terminationRequested = YES;
            else [NSApp terminate:self];
        }
        return;
    }
    if (activitySocket >= 0 && (intptr_t)data == activitySocket) {
        if (type == ET_RDESC) [self readActivitySocket];
        else if (type == ET_WDESC) [self flushActivitySocket];
    }
}
- (BOOL)hasWorkOrWindows { return [windows count] || [activities count]; }
- (void)exitIfIdle {
    pendingExit = NO;
    if (![self hasWorkOrWindows]) [NSApp terminate:self];
}
- (void)checkLater {
    if (pendingExit || [self hasWorkOrWindows]) return;
    pendingExit = YES;
    // Let synchronous replacements, saves and activation finish. Always
    // recheck the current owners, even if the last close looked final.
    [self performSelector:@selector(exitIfIdle) withObject:nil afterDelay:0];
}
- (void)openWindow:(NSWindow *)window { [windows addObject:window]; }
- (void)closing:(NSNotification *)note { [self retireWindow:[note object]]; }
- (void)retireWindow:(NSWindow *)window {
    if (![windows containsObject:window]) return;
    [windows removeObject:window];
    [self checkLater];
}
- (NSArray *)activities { return [[activities copy] autorelease]; }
- (void)beginActivity:(LMActivity *)activity {
    [activities addObject:activity];
    if (activitySocket < 0) {
        [self connectActivitySocket];
    } else {
        [self queueActivityPayload:[self upsertPayloadForActivity:activity]];
    }
}
- (void)activityDidChange:(LMActivity *)activity {
    if ([activities indexOfObjectIdenticalTo:activity] == NSNotFound) return;
    if (activitySocket < 0) {
        [self connectActivitySocket];
    } else {
        [self queueActivityPayload:[self upsertPayloadForActivity:activity]];
    }
}
- (void)endActivity:(LMActivity *)activity {
    NSUInteger idx = [activities indexOfObjectIdenticalTo:activity];
    if (idx == NSNotFound) {
        [self checkLater];
        return;
    }
    [activities removeObjectAtIndex:idx];
    if (activitySocket >= 0) {
        NSDictionary *payload = [NSDictionary dictionaryWithObjectsAndKeys:
            @"finish", @"type",
            [activity identifier] ?: @"", @"id",
            nil];
        [self queueActivityPayload:payload];
    }
    if ([activities count] == 0) {
        [self stopActivityReconnectTimer];
    }
    [self checkLater];
}
@end

@implementation LMActivity
+ (instancetype)begin:(NSString *)name owner:(id)target show:(SEL)show stop:(SEL)stop {
    NSParameterAssert([name length] && [target respondsToSelector:show] && (!stop || [target respondsToSelector:stop]));
    LMActivity *job = [[[self alloc] init] autorelease];
    job->identifier = [[[NSUUID UUID] UUIDString] copy];
    job->label = [name copy];
    job->kind = [@"job" copy];
    job->owner = [target retain];
    job->showAction = show;
    job->stopAction = stop;
    [[LMLifetime shared] beginActivity:job];
    return job;
}
- (void)dealloc {
    [identifier release];
    [label release];
    [statusText release];
    [appIdentifier release];
    [kind release];
    [owner release];
    [super dealloc];
}
- (NSString *)identifier { return identifier; }
- (NSString *)label { return label; }
- (void)setProgressCompleted:(NSInteger)completed total:(NSInteger)total {
    NSInteger c = 0;
    NSInteger t = 0;
    if (total > 0) {
        t = total;
        c = completed < 0 ? 0 : (completed > total ? total : completed);
    }
    if (completedUnits == c && totalUnits == t) return;
    completedUnits = c;
    totalUnits = t;
    if (owner) [[LMLifetime shared] activityDidChange:self];
}
- (NSInteger)completedUnits { return completedUnits; }
- (NSInteger)totalUnits { return totalUnits; }
- (void)setStatusText:(NSString *)detail {
    NSString *clean = lmCleanActivityString(detail);
    if ((!statusText && !clean) || [statusText isEqualToString:clean]) return;
    [statusText release];
    statusText = [clean copy];
    if (owner) [[LMLifetime shared] activityDidChange:self];
}
- (NSString *)statusText { return statusText; }
- (void)setAppIdentifier:(NSString *)desktopID {
    NSString *clean = lmCleanActivityString(desktopID);
    if ((!appIdentifier && !clean) || [appIdentifier isEqualToString:clean]) return;
    [appIdentifier release];
    appIdentifier = [clean copy];
    if (owner) [[LMLifetime shared] activityDidChange:self];
}
- (NSString *)appIdentifier {
    if ([appIdentifier length]) return appIdentifier;
    NSString *bundleID = lmCleanActivityString([[NSBundle mainBundle] bundleIdentifier]);
    if (bundleID) return bundleID;
    bundleID = lmCleanActivityString([[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleIdentifier"]);
    if (bundleID) return bundleID;
    return lmCleanActivityString([[NSProcessInfo processInfo] processName]);
}
- (void)setActivityKind:(NSString *)activityKind {
    NSString *clean = lmCleanActivityString(activityKind);
    NSString *next = ([clean isEqualToString:@"playback"]) ? @"playback" : @"job";
    if ([kind isEqualToString:next]) return;
    [kind release];
    kind = [next copy];
    if (owner) [[LMLifetime shared] activityDidChange:self];
}
- (NSString *)activityKind { return kind ?: @"job"; }
- (BOOL)isStopping { return stopping; }
- (BOOL)canStop { return owner && stopAction && !stopping; }
- (void)showActivity:(id)sender { if (owner) [NSApp sendAction:showAction to:owner from:self]; }
- (void)stop:(id)sender {
    if (![self canStop]) return;
    stopping = YES;
    [[LMLifetime shared] activityDidChange:self];
    if (![NSApp sendAction:stopAction to:owner from:self] && owner) {
        stopping = NO;
        [[LMLifetime shared] activityDidChange:self];
    }
}
- (void)stopFailed {
    if (!stopping) return;
    stopping = NO;
    if (owner) [[LMLifetime shared] activityDidChange:self];
}
- (void)finish {
    if (!owner) return;
    [[self retain] autorelease];
    id target = owner;
    owner = nil;
    [[LMLifetime shared] endActivity:self];
    [target release];
}
@end
