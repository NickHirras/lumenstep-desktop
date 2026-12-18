// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenLifetime.h"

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
