// SPDX-License-Identifier: LGPL-2.1-or-later
// Implements LumenSend.h. Import once per executable.
#import "LumenSend.h"
#import "LumenCast.h"
#import "LumenWidgetPin.h"
#include <pthread.h>

// How long an app that quits waits for what is still on its way.
#define LMSendFarewell 1.0

static pthread_mutex_t lmSendLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t lmSendAnswered = PTHREAD_COND_INITIALIZER;
static NSMutableArray *lmSends;      // oldest first, each until the main thread has its answer
static BOOL lmSending;               // the worker is running

static id lmSendCast(NSDictionary *command) { return LMCastAsk(command, LMSendPatience); }
static id lmSendWidget(NSDictionary *request) {
    return LMWidgetDeliver(request, LMSendPatience) ? request : nil;
}
static id lmSendCastSettings(NSDictionary *unused) {
    (void)unused;
    LMCastOpenSettings();
    return nil;
}

@implementation LMSend
- (void)dealloc {
    [request release];
    [reply release];
    [context release];
    [target release];
    [super dealloc];
}

- (void)setContext:(id)value { [value retain]; [context release]; context = value; }
- (id)context { return context; }
- (NSDictionary *)reply { return reply; }
- (int)widgetResult { return widgetResult; }
- (BOOL)ok { return [[reply objectForKey:@"ok"] boolValue]; }

+ (LMSend *)send:(NSDictionary *)request work:(id (*)(NSDictionary *))work target:(id)target then:(SEL)then {
    LMSend *send = [[self new] autorelease];
    send->work = work;
    send->widget = work == lmSendWidget;
    send->request = [request copy];
    send->target = [target retain];
    send->then = then;
    pthread_mutex_lock(&lmSendLock);
    BOOL first = lmSends == nil, idle = !lmSending;
    if (first) lmSends = [NSMutableArray new];
    [lmSends addObject:send];
    lmSending = YES;
    pthread_mutex_unlock(&lmSendLock);
    if (first)
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(quitting:)
            name:@"NSApplicationWillTerminateNotification" object:nil];
    if (idle) [NSThread detachNewThreadSelector:@selector(run:) toTarget:self withObject:nil];
    return send;
}

+ (LMSend *)cast:(NSDictionary *)command target:(id)target then:(SEL)then {
    return [self send:command work:lmSendCast target:target then:then];
}
+ (void)openCastSettings { [self send:nil work:lmSendCastSettings target:nil then:NULL]; }
+ (LMSend *)widget:(NSDictionary *)request target:(id)target then:(SEL)then {
    return [self send:request work:lmSendWidget target:target then:then];
}

+ (void)run:(id)unused {
    (void)unused;
    for (;;) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        LMSend *next = nil;
        pthread_mutex_lock(&lmSendLock);
        for (LMSend *send in lmSends) if (!send->answered) { next = [[send retain] autorelease]; break; }
        if (!next) lmSending = NO;
        pthread_mutex_unlock(&lmSendLock);
        if (!next) { [pool drain]; return; }
        id answer = [next->work(next->request) retain];
        pthread_mutex_lock(&lmSendLock);
        next->reply = answer;
        next->answered = YES;
        pthread_cond_broadcast(&lmSendAnswered);
        pthread_mutex_unlock(&lmSendLock);
        [next performSelectorOnMainThread:@selector(arrive) withObject:nil waitUntilDone:NO];
        [pool drain];
    }
}

// Main thread. What Widgets did not take waits in its queue instead.
- (void)settle {
    if (arrived) return;
    arrived = YES;
    pthread_mutex_lock(&lmSendLock);
    [[self retain] autorelease];
    [lmSends removeObjectIdenticalTo:self];
    pthread_mutex_unlock(&lmSendLock);
    if (widget) widgetResult = reply ? LMWidgetSendDelivered : LMWidgetLeaveForLater(request);
}

- (void)arrive {
    if (arrived) return;
    [self settle];
    if (then) [target performSelector:then withObject:self];
    [target autorelease];
    target = nil;
}

+ (void)quitting:(NSNotification *)note {
    (void)note;
    struct timespec until;
    clock_gettime(CLOCK_REALTIME, &until);
    until.tv_sec += (time_t)LMSendFarewell;
    NSMutableArray *answers = [NSMutableArray array];
    pthread_mutex_lock(&lmSendLock);
    // They are answered in order, so the last one tells.
    while ([lmSends count] && !((LMSend *)[lmSends lastObject])->answered &&
           pthread_cond_timedwait(&lmSendAnswered, &lmSendLock, &until) == 0);
    for (LMSend *send in lmSends) if (send->answered) [answers addObject:send];
    pthread_mutex_unlock(&lmSendLock);
    [answers makeObjectsPerformSelector:@selector(settle)];
}
@end
