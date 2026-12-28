// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenDisk.h"
#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <dirent.h>
#include <unistd.h>

// A bundle that is loaded into other apps, as the theme is, gives its copy of
// these classes names of its own with #define before importing this file. The
// notification then goes by that name too.
#define LMDiskNamed2(name) @#name
#define LMDiskNamed(name) LMDiskNamed2(name)
NSString *const LMDiskDidAnswerNotification = LMDiskNamed(LMDiskDidAnswerNotification);
const NSTimeInterval LMDiskGrace = 0.06, LMDiskReuse = 5.0, LMDiskSilence = 10.0;
// How long a place stays slow after a late answer, and how many reads one
// place gets at a time. A place that hangs keeps those readers and no more.
static const double LMDiskSlowFor = 10.0;
// All the waiting the main thread does for one place within a second. Many
// answers that each come just in time add up to a window that does not move.
static const double LMDiskBudget = 0.12;
enum { LMDiskReadersPerPlace = 6, LMDiskReaders = 48, LMDiskRemembered = 4096 };

static pthread_mutex_t lmDiskLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t lmDiskWork = PTHREAD_COND_INITIALIZER, lmDiskDone = PTHREAD_COND_INITIALIZER;

static double lmDiskNow(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

@interface LMDiskPlace : NSObject {
@public
    NSString *mount, *type;
    NSUInteger reading;
    double slowUntil, waitedFrom, waited;
}
@end
@implementation LMDiskPlace
- (void)dealloc { [mount release]; [type release]; [super dealloc]; }
@end

@implementation LMDiskAsk
- (void)dealloc
{
    [kind release]; [path release]; [key release]; [place release];
    [context release]; [answer release]; [failure release]; [target release];
    [super dealloc];
}
- (NSString *)kind { return kind; }
- (NSString *)path { return path; }
- (id)answer
{
    pthread_mutex_lock(&lmDiskLock);
    id value = [[answer retain] autorelease];
    pthread_mutex_unlock(&lmDiskLock);
    return value;
}
- (BOOL)isFinished { return finished; }
- (BOOL)isRefreshing { return refreshing && !finished; }
- (BOOL)isOutdated { return outdated; }
- (NSTimeInterval)waited { return finished ? 0 : lmDiskNow() - asked; }
- (void)fail:(int)code reason:(NSString *)reason
{
    pthread_mutex_lock(&lmDiskLock);
    failureCode = code;
    NSString *before = failure;
    failure = [reason copy];
    [before release];
    pthread_mutex_unlock(&lmDiskLock);
}
- (int)failureCode { return failureCode; }
- (NSString *)failure { return failure; }
- (void)cancel { cancelled = YES; }
- (BOOL)isCancelled { return cancelled; }
- (void)publish:(id)partial
{
    pthread_mutex_lock(&lmDiskLock);
    id before = answer;
    answer = [partial retain];
    [before release];
    refreshing = NO;
    BOOL tell = late && !cancelled && !loud;
    if (tell) loud = YES;
    pthread_mutex_unlock(&lmDiskLock);
    if (tell) [[LMDisk shared] performSelectorOnMainThread:@selector(announce:) withObject:self waitUntilDone:NO];
}
@end

static NSInteger lmDiskLongerMount(id a, id b, void *unused);

// A read that a place never answers cannot be interrupted, and its thread
// keeps the process, its windows and its name on the bus alive after the
// main thread has left. So when the app quits with reads still out, let go
// of everything it holds first: the windows close and the app can be opened
// again at once, while the kernel waits for the place on its own.
static NSUInteger *lmDiskUnanswered;
static void lmDiskLeave(int status, void *unused)
{
    (void)unused;
    if (!lmDiskUnanswered || !*lmDiskUnanswered) return;
    fflush(NULL);
    DIR *open = opendir("/proc/self/fd");
    if (open) {
        int own = dirfd(open), fds[4096], count = 0;
        struct dirent *entry;
        while ((entry = readdir(open)) && count < 4096) {
            int fd = atoi(entry->d_name);
            if (fd > 2 && fd != own) fds[count++] = fd;
        }
        closedir(open);
        for (int i = 0; i < count; i++) close(fds[i]);
    }
    _exit(status);
}
static void lmDiskLeaveReady(void)
{
    static BOOL ready;
    if (ready || ![NSThread isMainThread]) return;
    ready = YES;
    on_exit(lmDiskLeave, NULL);
}

@implementation LMDisk

+ (LMDisk *)shared
{
    static LMDisk *disk;
    pthread_mutex_lock(&lmDiskLock);
    if (!disk) disk = [self new];
    pthread_mutex_unlock(&lmDiskLock);
    return disk;
}

- (id)init
{
    if ((self = [super init])) {
        asks = [NSMutableDictionary new];
        forgetAt = LMDiskRemembered;
        waiting = [NSMutableArray new];
        places = [NSMutableDictionary new];
        lmDiskUnanswered = &unanswered;
    }
    return self;
}

// The kernel's own table of mounts. Reading it never touches a mounted place.
- (void)readMounts
{
    double now = lmDiskNow();
    if (mounts && now - mountsRead < 2.0) return;
    mountsRead = now;
    FILE *table = fopen("/proc/self/mountinfo", "r");
    if (!table) return;
    NSMutableArray *found = [NSMutableArray array];
    char *line = NULL;
    size_t size = 0;
    while (getline(&line, &size, table) > 0) {
        char point[4096], type[64] = "";
        char *rest = strstr(line, " - ");
        if (sscanf(line, "%*d %*d %*s %*s %4095s", point) != 1) continue;
        if (rest) sscanf(rest + 3, "%63s", type);
        // Spaces and the like arrive as \040.
        char *to = point;
        for (char *from = point; *from; from++) {
            if (from[0] == '\\' && from[1] && from[2] && from[3]) {
                *to++ = (char)(((from[1] - '0') << 6) | ((from[2] - '0') << 3) | (from[3] - '0'));
                from += 3;
            } else *to++ = *from;
        }
        *to = 0;
        NSString *mount = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:point length:strlen(point)];
        if (![mount length]) continue;
        LMDiskPlace *place = [places objectForKey:mount];
        if (!place) {
            place = [[LMDiskPlace new] autorelease];
            place->mount = [mount copy];
            [places setObject:place forKey:mount];
        }
        [place->type autorelease];
        place->type = [[NSString alloc] initWithUTF8String:type];
        if (![found containsObject:place]) [found addObject:place];
    }
    free(line);
    fclose(table);
    [found sortUsingFunction:lmDiskLongerMount context:NULL];
    [mounts release];
    mounts = [found copy];
}

static NSInteger lmDiskLongerMount(id a, id b, void *unused)
{
    (void)unused;
    NSUInteger left = [((LMDiskPlace *)a)->mount length], right = [((LMDiskPlace *)b)->mount length];
    return left > right ? NSOrderedAscending : left < right ? NSOrderedDescending : NSOrderedSame;
}

// Call with the lock held.
- (LMDiskPlace *)placeFor:(NSString *)path
{
    [self readMounts];
    for (LMDiskPlace *place in mounts) {
        NSUInteger length = [place->mount length];
        if (length == 1 || [path isEqualToString:place->mount] ||
            ([path hasPrefix:place->mount] && [path length] > length && [path characterAtIndex:length] == '/'))
            return place;
    }
    LMDiskPlace *place = [places objectForKey:@"/"];
    if (!place) {
        place = [[LMDiskPlace new] autorelease];
        place->mount = @"/";
        [places setObject:place forKey:@"/"];
    }
    return place;
}

- (NSString *)placeOfPath:(NSString *)path
{
    pthread_mutex_lock(&lmDiskLock);
    NSString *mount = [[[self placeFor:path]->mount retain] autorelease];
    pthread_mutex_unlock(&lmDiskLock);
    return mount;
}

- (NSString *)typeOfPath:(NSString *)path
{
    pthread_mutex_lock(&lmDiskLock);
    NSString *type = [[[self placeFor:path]->type retain] autorelease];
    pthread_mutex_unlock(&lmDiskLock);
    return type;
}

- (BOOL)mayAnswerLate:(NSString *)path
{
    pthread_mutex_lock(&lmDiskLock);
    LMDiskPlace *place = [self placeFor:path];
    NSString *mount = [[place->mount retain] autorelease], *type = [[place->type retain] autorelease];
    pthread_mutex_unlock(&lmDiskLock);
    // Where drives that are plugged in are mounted, whatever they are formatted as.
    if ([mount hasPrefix:@"/media/"] || [mount hasPrefix:@"/run/media/"] || [mount hasPrefix:@"/mnt/"]) return YES;
    // Elsewhere, by what a computer's own disk and memory are formatted as.
    static NSSet *own;
    if (!own) own = [[NSSet alloc] initWithObjects:@"ext4", @"ext3", @"ext2", @"btrfs", @"xfs", @"zfs", @"f2fs",
        @"bcachefs", @"tmpfs", @"ramfs", @"overlay", @"fuse.fuse-overlayfs", @"squashfs", @"ecryptfs", nil];
    return type && ![own containsObject:type];
}

- (LMPlaceState)stateOfPath:(NSString *)path
{
    pthread_mutex_lock(&lmDiskLock);
    LMDiskPlace *place = [self placeFor:path];
    double now = lmDiskNow(), longest = 0;
    for (LMDiskAsk *ask in [asks allValues])
        if (!ask->finished && !ask->cancelled && [ask->place isEqualToString:place->mount])
            longest = MAX(longest, now - ask->asked);
    LMPlaceState state = longest >= LMDiskSilence ? LMPlaceSilent : now < place->slowUntil ? LMPlaceSlow : LMPlacePrompt;
    pthread_mutex_unlock(&lmDiskLock);
    return state;
}

- (NSUInteger)pending { return unanswered; }

- (void)announce:(LMDiskAsk *)ask
{
    ask->loud = NO;
    if (ask->target) {
        // A change that was carried out: its owner hears of it once, whatever happened since.
        id owner = [ask->target autorelease];
        ask->target = nil;
        [owner performSelector:ask->then withObject:ask];
        return;
    }
    if (ask->cancelled) return;
    [[NSNotificationCenter defaultCenter] postNotificationName:LMDiskDidAnswerNotification object:ask];
}

// Call with the lock held.
- (void)forgetOld
{
    if ([asks count] <= forgetAt) return;
    // Keep what was said in the last moments, which a redraw asks for again.
    double now = lmDiskNow();
    for (NSString *key in [asks allKeys]) {
        LMDiskAsk *ask = [asks objectForKey:key];
        if (ask->finished && now - ask->ended > 2.0) [asks removeObjectForKey:key];
    }
    forgetAt = MAX((NSUInteger)LMDiskRemembered, [asks count] * 2);
}

- (void)forget:(NSString *)path keeping:(BOOL)sight
{
    if (![path length]) return;
    NSString *under = [path hasSuffix:@"/"] ? path : [path stringByAppendingString:@"/"];
    pthread_mutex_lock(&lmDiskLock);
    for (NSString *key in [asks allKeys]) {
        LMDiskAsk *ask = [asks objectForKey:key];
        if (!ask->finished) continue;
        if (sight && [ask->path isEqualToString:path]) ask->outdated = YES;
        else if ([ask->path isEqualToString:path] || [ask->path hasPrefix:under]) [asks removeObjectForKey:key];
    }
    pthread_mutex_unlock(&lmDiskLock);
}

- (void)forget:(NSString *)path { [self forget:path keeping:NO]; }
- (void)outdate:(NSString *)path { [self forget:path keeping:YES]; }

- (void)cancelUnder:(NSString *)path
{
    if (![path length]) return;
    NSString *under = [path hasSuffix:@"/"] ? path : [path stringByAppendingString:@"/"];
    pthread_mutex_lock(&lmDiskLock);
    for (NSString *key in [asks allKeys]) {
        LMDiskAsk *ask = [asks objectForKey:key];
        if (ask->finished || ask->then || !([ask->path isEqualToString:path] || [ask->path hasPrefix:under])) continue;
        ask->cancelled = YES;
        NSUInteger queued = [waiting indexOfObjectIdenticalTo:ask];
        if (queued == NSNotFound) continue;   // A reader has it and drops it when the read returns.
        [waiting removeObjectAtIndex:queued];
        ask->finished = YES;
        unanswered--;
        [asks removeObjectForKey:key];
    }
    pthread_mutex_unlock(&lmDiskLock);
}

- (void)letGo:(LMDiskAsk *)ask
{
    if (!ask) return;
    pthread_mutex_lock(&lmDiskLock);
    if (!ask->finished) ask->cancelled = YES;
    if (ask->key && [asks objectForKey:ask->key] == ask) [asks removeObjectForKey:ask->key];
    pthread_mutex_unlock(&lmDiskLock);
}

- (NSUInteger)readingAt:(NSString *)path
{
    pthread_mutex_lock(&lmDiskLock);
    NSUInteger reading = [self placeFor:path]->reading;
    pthread_mutex_unlock(&lmDiskLock);
    return reading;
}

- (void)rememberFor:(NSTimeInterval)seconds { remembers = seconds; }

- (LMDiskAsk *)known:(NSString *)kind path:(NSString *)path
{
    pthread_mutex_lock(&lmDiskLock);
    LMDiskAsk *ask = [[[asks objectForKey:[NSString stringWithFormat:@"%@\n%@", kind, path]] retain] autorelease];
    pthread_mutex_unlock(&lmDiskLock);
    return ask;
}

// One reader. It takes the newest ask whose place has a reader to spare,
// since that is what the person is looking at now.
- (void)read:(id)unused
{
    (void)unused;
    pthread_mutex_lock(&lmDiskLock);
    for (;;) {
        LMDiskAsk *ask = nil;
        LMDiskPlace *place = nil;
        for (NSInteger i = (NSInteger)[waiting count] - 1; i >= 0 && !ask; i--) {
            LMDiskAsk *candidate = [waiting objectAtIndex:(NSUInteger)i];
            place = [places objectForKey:candidate->place];
            if (place->reading < LMDiskReadersPerPlace) {
                ask = [candidate retain];
                [waiting removeObjectAtIndex:(NSUInteger)i];
            }
        }
        if (!ask) {
            struct timespec until;
            clock_gettime(CLOCK_REALTIME, &until);
            until.tv_sec += 5;
            idle++;
            int result = pthread_cond_timedwait(&lmDiskWork, &lmDiskLock, &until);
            idle--;
            if (result == ETIMEDOUT && ![waiting count]) break;
            continue;
        }
        NSAutoreleasePool *mine = [NSAutoreleasePool new];
        id result = nil;
        if (!ask->cancelled) {
            ask->running = YES;
            ask->started = lmDiskNow();
            place->reading++;
            pthread_mutex_unlock(&lmDiskLock);
            NSAutoreleasePool *pool = [NSAutoreleasePool new];
            @try { result = [ask->work(ask->path, ask->context, ask) retain]; }
            @catch (NSException *problem) { [ask fail:EIO reason:[problem reason]]; }
            [pool drain];
            pthread_mutex_lock(&lmDiskLock);
            place->reading--;
            ask->running = NO;
        }
        ask->ended = lmDiskNow();
        // A place that took longer than a caller waits is slow for a while.
        if (ask->ended - ask->asked > LMDiskGrace) place->slowUntil = ask->ended + LMDiskSlowFor;
        if (!ask->cancelled) {
            id before = ask->answer;
            ask->answer = result;
            [before release];
        } else [result release];
        ask->refreshing = NO;
        ask->finished = YES;
        unanswered--;
        BOOL tell = ask->late && (!ask->cancelled || ask->then) && !ask->loud;
        if (tell) ask->loud = YES;
        if ((ask->cancelled || ask->then) && [asks objectForKey:ask->key] == ask) [asks removeObjectForKey:ask->key];
        pthread_cond_broadcast(&lmDiskDone);
        // Another ask for this place may have been held back by the limit.
        pthread_cond_signal(&lmDiskWork);
        if (tell) [self performSelectorOnMainThread:@selector(announce:) withObject:ask waitUntilDone:NO];
        [ask release];
        [mine drain];
    }
    readers--;
    pthread_mutex_unlock(&lmDiskLock);
}

- (LMDiskAsk *)ask:(NSString *)kind path:(NSString *)path context:(id)context work:(LMDiskWork)work again:(BOOL)again
    target:(id)target then:(SEL)then
{
    LMDiskAsk *ask = nil;
    lmDiskLeaveReady();
    if (![NSThread isMainThread]) {
        // Already off the main thread: just do it.
        ask = [[LMDiskAsk new] autorelease];
        ask->kind = [kind copy];
        ask->path = [path copy];
        ask->context = [context retain];
        ask->asked = lmDiskNow();
        ask->answer = [work(path, context, ask) retain];
        ask->finished = YES;
        if (then) [target performSelectorOnMainThread:then withObject:ask waitUntilDone:NO];
        return ask;
    }
    static unsigned long changes;
    NSString *key = then ? [NSString stringWithFormat:@"%@\n%@\n%lu", kind, path, ++changes]
                         : [NSString stringWithFormat:@"%@\n%@", kind, path];
    pthread_mutex_lock(&lmDiskLock);
    LMDiskPlace *place = [self placeFor:path];
    double now = lmDiskNow();
    BOOL slow = now < place->slowUntil;
    LMDiskAsk *last = [asks objectForKey:key];
    if (last && !last->finished && !last->cancelled) {
        ask = last;   // The same question is already on its way.
    } else if (last && last->finished && !last->outdated && !again &&
               now - last->ended < (slow ? LMDiskReuse : remembers)) {
        pthread_mutex_unlock(&lmDiskLock);
        return [[last retain] autorelease];
    }
    if (!ask) {
        ask = [[LMDiskAsk new] autorelease];
        ask->kind = [kind copy];
        ask->path = [path copy];
        ask->key = [key copy];
        ask->place = [place->mount copy];
        ask->context = [context retain];
        ask->work = work;
        ask->asked = now;
        ask->then = then;
        if (last && last->finished && !last->cancelled && last->answer) {
            // Until the fresh answer comes, the last one stands in.
            ask->answer = [last->answer retain];
            ask->refreshing = YES;
        }
        [asks setObject:ask forKey:key];
        [self forgetOld];
        [waiting addObject:ask];
        unanswered++;
        // A reader for every question that has none: an idle one that has not
        // woken yet still counts as idle, and two questions asked in one breath
        // must not queue behind it.
        if ([waiting count] > idle && readers < LMDiskReaders) {
            readers++;
            [NSThread detachNewThreadSelector:@selector(read:) toTarget:self withObject:nil];
        }
        pthread_cond_signal(&lmDiskWork);
    }
    [[ask retain] autorelease];
    if (!slow) {
        // While the app starts, every place together gets what one answer gets.
        double grace = rationed ? MIN(LMDiskGrace, MAX(0.0, allowance)) : LMDiskGrace;
        struct timespec until;
        clock_gettime(CLOCK_REALTIME, &until);
        until.tv_nsec += (long)(grace * 1e9);
        if (until.tv_nsec >= 1000000000L) { until.tv_sec++; until.tv_nsec -= 1000000000L; }
        while (grace > 0 && !ask->finished && pthread_cond_timedwait(&lmDiskDone, &lmDiskLock, &until) != ETIMEDOUT) {}
        double after = lmDiskNow();
        if (rationed) allowance -= after - now;
        if (after - place->waitedFrom > 1.0) { place->waitedFrom = now; place->waited = 0; }
        place->waited += after - now;
        // An answer nobody waited the whole grace for says nothing about its place.
        if (grace >= LMDiskGrace && (!ask->finished || place->waited > LMDiskBudget))
            place->slowUntil = after + LMDiskSlowFor;
    }
    if (!ask->finished) {
        ask->late = YES;
        if (then) ask->target = [target retain];
    }
    BOOL done = ask->finished;
    pthread_mutex_unlock(&lmDiskLock);
    if (done && then) [target performSelector:then withObject:ask];
    return ask;
}

- (LMDiskAsk *)ask:(NSString *)kind path:(NSString *)path context:(id)context work:(LMDiskWork)work
{
    return [self ask:kind path:path context:context work:work again:NO target:nil then:NULL];
}

- (LMDiskAsk *)askAgain:(NSString *)kind path:(NSString *)path context:(id)context work:(LMDiskWork)work
{
    return [self ask:kind path:path context:context work:work again:YES target:nil then:NULL];
}

- (void)waitAtMost:(NSTimeInterval)seconds
{
    pthread_mutex_lock(&lmDiskLock);
    rationed = YES;
    allowance = seconds;
    pthread_mutex_unlock(&lmDiskLock);
}

- (void)waitAsUsual
{
    pthread_mutex_lock(&lmDiskLock);
    rationed = NO;
    pthread_mutex_unlock(&lmDiskLock);
}

- (LMDiskAsk *)carryOut:(LMDiskWork)work path:(NSString *)path context:(id)context target:(id)target then:(SEL)then
{
    return [self ask:@"change" path:path context:context work:work again:YES target:target then:then];
}
@end
