// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenLifetime.h"
#include <errno.h>
#include <signal.h>
#include <sys/eventfd.h>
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
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(closing:)
            name:NSWindowWillCloseNotification object:nil];
    }
    return self;
}
- (void)dealloc {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [windows release]; [activities release];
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
- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode {
    uint64_t requests;
    if (type == ET_RDESC && (intptr_t)data == lmTerminationFD &&
            read(lmTerminationFD, &requests, sizeof requests) == sizeof requests) {
        if (commandDepth) terminationRequested = YES;
        else [NSApp terminate:self];
    }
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
- (void)beginActivity:(LMActivity *)activity { [activities addObject:activity]; }
- (void)endActivity:(LMActivity *)activity {
    [activities removeObjectIdenticalTo:activity];
    [self checkLater];
}
@end

@implementation LMActivity
+ (instancetype)begin:(NSString *)name owner:(id)target show:(SEL)show stop:(SEL)stop {
    NSParameterAssert([name length] && [target respondsToSelector:show] && (!stop || [target respondsToSelector:stop]));
    LMActivity *job = [[[self alloc] init] autorelease];
    job->identifier = [[[NSUUID UUID] UUIDString] copy];
    job->label = [name copy];
    job->owner = [target retain];
    job->showAction = show;
    job->stopAction = stop;
    [[LMLifetime shared] beginActivity:job];
    return job;
}
- (void)dealloc {
    [identifier release]; [label release]; [owner release];
    [super dealloc];
}
- (NSString *)identifier { return identifier; }
- (NSString *)label { return label; }
- (BOOL)canStop { return owner && stopAction && !stopping; }
- (void)showActivity:(id)sender { if (owner) [NSApp sendAction:showAction to:owner from:self]; }
- (void)stop:(id)sender {
    if (![self canStop]) return;
    stopping = YES;
    if (![NSApp sendAction:stopAction to:owner from:self]) stopping = NO;
}
- (void)stopFailed { stopping = NO; }
- (void)finish {
    if (!owner) return;
    [[self retain] autorelease];
    id target = owner;
    owner = nil;
    [[LMLifetime shared] endActivity:self];
    [target release];
}
@end
