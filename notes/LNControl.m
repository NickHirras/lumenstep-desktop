// SPDX-License-Identifier: GPL-2.0-or-later
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#import "LNControl.h"
#import "LNCapture.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define LN_SOCKET "lumen-notes.sock"
enum { ReplyLimit = 8 * 1024 * 1024, MaxClients = 8 };
static int listener = -1, ownerLock = -1, directory = -1;
static ino_t socketInode;

static BOOL unlocked(int dir) {
    struct stat st;
    return fstatat(dir, "locked", &st, AT_SYMLINK_NOFOLLOW) < 0 && errno == ENOENT;
}

// Pin the checked directory, including for bind/connect (Linux has no bindat).
static int runtime(struct sockaddr_un *address) {
    const char *path = getenv("LUMEN_RUN");
    if (!path || !*path) path = getenv("XDG_RUNTIME_DIR");
    if (!path || *path != '/') return -1;
    int dir = open(path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_RDONLY);
    if (dir < 0) return -1;
    struct stat st;
    if (fstat(dir, &st) || st.st_uid != geteuid() || (st.st_mode & 077) || !unlocked(dir)) {
        close(dir);
        return -1;
    }
    memset(address, 0, sizeof(*address));
    address->sun_family = AF_UNIX;
    snprintf(address->sun_path, sizeof(address->sun_path), "/proc/self/fd/%d/" LN_SOCKET, dir);
    return dir;
}

static BOOL sameUser(int fd) {
    struct ucred peer;
    socklen_t size = sizeof(peer);
    return !getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &peer, &size) &&
        size == sizeof(peer) && peer.uid == geteuid();
}

static int64_t nowMS(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return now.tv_sec * 1000LL + now.tv_nsec / 1000000;
}

// One length-prefixed JSON dictionary in each direction. The deadline covers
// the whole frame, even if the peer sends one byte at a time.
static BOOL transfer(int fd, void *buffer, size_t size, BOOL writing, int64_t deadline, int dir) {
    struct pollfd p = { fd, writing ? POLLOUT : POLLIN, 0 };
    char *bytes = buffer;
    while (size) {
        int64_t left = deadline - nowMS();
        if (left <= 0) return NO;
        int ready = poll(&p, 1, (int)left);
        if (ready < 0 && errno == EINTR) continue;
        if (ready <= 0 || (writing && !unlocked(dir))) return NO;
        ssize_t n = writing ? send(fd, bytes, size, MSG_NOSIGNAL) : recv(fd, bytes, size, 0);
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (n <= 0) return NO;
        bytes += n;
        size -= n;
    }
    return YES;
}

static BOOL sendMessage(int fd, int dir, NSDictionary *value, unsigned limit, int64_t deadline) {
    if (![value isKindOfClass:[NSDictionary class]]) return NO;
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:NULL];
    if (![data length] || [data length] > limit) return NO;
    uint32_t size = htonl([data length]);
    return transfer(fd, &size, sizeof(size), YES, deadline, dir) &&
        transfer(fd, (void *)[data bytes], [data length], YES, deadline, dir);
}

// Bound recursion before giving untrusted input to GNUstep's JSON reader.
static BOOL shallowJSON(const unsigned char *bytes, size_t size) {
    if (!size || bytes[0] != '{') return NO;
    int depth = 0;
    BOOL quoted = NO;
    for (size_t i = 0; i < size; i++) {
        unsigned char c = bytes[i];
        if (quoted && c == '\\') { i++; continue; }
        if (c == '"') quoted = !quoted;
        if (quoted) continue;
        if ((c == '[' || c == '{') && ++depth > 32) return NO;
        if ((c == ']' || c == '}') && --depth <= 0) return i == size - 1 && c == '}';
    }
    return NO;
}

static NSDictionary *readMessage(int fd, unsigned limit, int64_t deadline) {
    uint32_t size;
    if (!transfer(fd, &size, sizeof(size), NO, deadline, -1)) return nil;
    size = ntohl(size);
    if (!size || size > limit) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:size];
    if (!transfer(fd, [data mutableBytes], size, NO, deadline, -1) ||
        !shallowJSON([data bytes], size)) return nil;
    id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![value isKindOfClass:[NSDictionary class]]) return nil;
    if (limit==LNRequestLimit) {
        if ([[value objectForKey:@"action"] isEqual:@"capture"]) {
            if (!LNValidCapture(value)) return nil;
        } else if (size>LNCommandLimit) return nil;
    }
    return value;
}

NSDictionary *LNControlSend(NSDictionary *request) {
    if ([NSThread isMainThread] && listener >= 0) return nil; // Never wait on our own run loop.
    struct sockaddr_un address;
    int dir = runtime(&address);
    if (dir < 0) return nil;
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    NSDictionary *reply = nil;
    int64_t deadline = nowMS() + 6000;
    @try {
        if (fd >= 0 && !connect(fd, (struct sockaddr *)&address, sizeof(address)) &&
            sameUser(fd) && sendMessage(fd, dir, request, LNRequestLimit, deadline))
            reply = readMessage(fd, ReplyLimit, deadline);
    } @catch (NSException *exception) { reply = nil; }
    if (fd >= 0) close(fd);
    BOOL allowed = unlocked(dir);
    close(dir);
    return allowed ? reply : nil;
}

@protocol LNControlTarget
- (NSDictionary *)handleRequest:(NSDictionary *)request;
@end

// Only the main thread touches the listener, target and active set. The worker
// owns its connected socket. Stop wakes both I/O and pending dispatch without
// waiting for the worker or the main run loop to turn again.
static id<LNControlTarget, NSObject> delegate;
static NSMutableSet *clients;

@interface LNClient : NSObject {
    int fd, dir;
    int64_t deadline;
    NSCondition *condition;
    BOOL done;
    NSDictionary *reply;
}
- (void)cancel;
@end

@implementation LNClient
- (void)dealloc {
    [condition release];
    [reply release];
    [super dealloc];
}

- (void)cancel {
    [condition lock];
    done = YES;
    if (fd >= 0) shutdown(fd, SHUT_RDWR);
    [condition signal];
    [condition unlock];
}

- (void)dispatch:(NSDictionary *)request {
    [condition lock];
    struct pollfd peer = { fd, POLLRDHUP, 0 };
    BOOL valid = !done && nowMS() < deadline && !poll(&peer, 1, 0) && unlocked(dir);
    [condition unlock];
    NSDictionary *result = nil;
    @try {
        if (valid) result = [delegate handleRequest:request];
    } @catch (NSException *exception) { result = nil; }
    [condition lock];
    if (!done) reply = [result retain];
    done = YES;
    [condition signal];
    [condition unlock];
}

- (void)finished:(id)unused {
    [clients removeObject:self];
}

- (void)serve:(id)unused {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    @try {
        NSDictionary *request = readMessage(fd, LNRequestLimit, nowMS() + 2000);
        if (request && unlocked(dir)) {
            [self performSelectorOnMainThread:@selector(dispatch:) withObject:request
                waitUntilDone:NO modes:[NSArray arrayWithObject:NSDefaultRunLoopMode]];
            [condition lock];
            while (!done && nowMS() < deadline)
                [condition waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:(deadline - nowMS()) / 1000.0]];
            done = YES;
            [condition unlock];
            if (reply) sendMessage(fd, dir, reply, ReplyLimit, deadline);
        }
    } @catch (NSException *exception) { /* A bad frame ends just this connection. */ }
    [condition lock];
    done = YES;
    close(fd);
    close(dir);
    fd = dir = -1;
    [condition unlock];
    [self performSelectorOnMainThread:@selector(finished:) withObject:nil waitUntilDone:NO];
    [pool drain];
}

+ (void)acceptClient {
    int socketFD = accept4(listener, NULL, NULL, SOCK_CLOEXEC | SOCK_NONBLOCK);
    if (socketFD < 0) return;
    int runtimeFD = -1;
    if ([clients count] >= MaxClients || !sameUser(socketFD) || !unlocked(directory) ||
        (runtimeFD = fcntl(directory, F_DUPFD_CLOEXEC, 0)) < 0) {
        close(socketFD);
        return;
    }
    LNClient *client = [[self new] autorelease];
    client->condition = [NSCondition new];
    client->fd = socketFD;
    client->dir = runtimeFD;
    client->deadline = nowMS() + 5000;
    [clients addObject:client];
    @try {
        [NSThread detachNewThreadSelector:@selector(serve:) toTarget:client withObject:nil];
    } @catch (NSException *exception) {
        [clients removeObject:client];
        close(socketFD);
        close(runtimeFD);
    }
}
@end

@interface LNListener : NSObject <RunLoopEvents>
@end
@implementation LNListener
- (void)launched:(NSNotification *)note {
    [[NSRunLoop mainRunLoop] addEvent:(void *)(intptr_t)listener type:ET_RDESC
        watcher:self forMode:NSDefaultRunLoopMode];
}
- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode {
    [LNClient acceptClient];
}
@end

static LNListener *watcher;

int LNControlStart(id target) {
    if (listener >= 0) return 0;
    if (![target respondsToSelector:@selector(handleRequest:)]) return -1;
    struct sockaddr_un address;
    directory = runtime(&address);
    if (directory < 0) return -1;
    int result = -1;
    struct stat st;
    // Keep a stable lock inode between launches. Only the lock holder may
    // remove a socket left behind after a crash.
    ownerLock = openat(directory, "lumen-notes.lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0600);
    if (ownerLock < 0 || fstat(ownerLock, &st) || !S_ISREG(st.st_mode) ||
        st.st_uid != geteuid() || st.st_nlink != 1 || (st.st_mode & 077)) goto fail;
    if (flock(ownerLock, LOCK_EX | LOCK_NB)) {
        if (errno == EWOULDBLOCK) result = 0;
        goto fail;
    }
    if (!fstatat(directory, LN_SOCKET, &st, AT_SYMLINK_NOFOLLOW)) {
        if (!S_ISSOCK(st.st_mode) || st.st_uid != geteuid() || unlinkat(directory, LN_SOCKET, 0)) goto fail;
    } else if (errno != ENOENT) goto fail;
    listener = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if (listener < 0) goto fail;
    if (bind(listener, (struct sockaddr *)&address, sizeof(address))) {
        close(listener);
        listener = -1;
        goto fail;
    }
    if (fstatat(directory, LN_SOCKET, &st, AT_SYMLINK_NOFOLLOW) || !S_ISSOCK(st.st_mode)) goto fail;
    socketInode = st.st_ino;
    if (chmod(address.sun_path, 0600) || listen(listener, MaxClients)) goto fail;
    delegate = [target retain];
    clients = [NSMutableSet new];
    watcher = [LNListener new];
    [[NSNotificationCenter defaultCenter] addObserver:watcher selector:@selector(launched:)
        name:@"NSApplicationDidFinishLaunchingNotification" object:nil];
    return 1;
fail:
    LNControlStop();
    return result;
}

void LNControlStop(void) {
    if (watcher) {
        [[NSNotificationCenter defaultCenter] removeObserver:watcher];
        [[NSRunLoop mainRunLoop] removeEvent:(void *)(intptr_t)listener type:ET_RDESC
            forMode:NSDefaultRunLoopMode all:YES];
        [watcher release];
        watcher = nil;
    }
    for (LNClient *client in clients) [client cancel];
    [clients release];
    clients = nil;
    if (listener >= 0) {
        close(listener);
        struct stat st;
        if (!fstatat(directory, LN_SOCKET, &st, AT_SYMLINK_NOFOLLOW) &&
            S_ISSOCK(st.st_mode) && st.st_ino == socketInode)
            unlinkat(directory, LN_SOCKET, 0);
        socketInode = 0;
    }
    if (ownerLock >= 0) close(ownerLock);
    if (directory >= 0) close(directory);
    listener = ownerLock = directory = -1;
    [delegate release];
    delegate = nil;
}
