// SPDX-License-Identifier: GPL-2.0-or-later
// Large catalogs and transaction plans can exceed a pipe buffer. Keep both
// ends and all JSON decoding off the event loop. Each slot has one owner.
// Retiring a slot discards even replies already queued on the main thread.
#include <spawn.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

@interface StoreWorker : NSOperation {
    pid_t childPID;
    id owner;
    NSString *slot;
    NSDictionary *request;
    NSString *script;
}
- (id)initWithOwner:(id)target slot:(NSString *)key request:(NSDictionary *)input;
- (void)stopReading;
@end

@interface StoreAppController (AppSources)
- (void)workerReply:(NSDictionary *)reply;
- (void)findEditions;
- (void)filterSystemPackages;
- (void)readSources:(BOOL)online;
- (BOOL)hasSourceProblem:(StoreRepository *)repo;
- (NSString *)sourceProblemNote;
- (void)showSourceProblems;
- (void)searchSources;
- (void)reloadApps;
- (void)showSourceSettings;
- (BOOL)needsSourceSetup;
- (void)showSourceSetup;
- (void)showEditions;
- (void)inspectFlatpak:(NSString *)path;
- (void)openEdition:(StorePackage *)pkg;
- (void)requestChange:(NSString *)action;
- (void)cancelSourceReview;
- (void)mergeApps:(NSMutableArray *)rows;
- (void)loadIcons;
- (NSString *)sourceHint;
@end

static NSImage *storeImage(NSString *data) {
    if (![data length]) return nil;
    NSData *bytes = [[[NSData alloc] initWithBase64EncodedString:data options:0] autorelease];
    return bytes ? [[[NSImage alloc] initWithData:bytes] autorelease] : nil;
}

@implementation StoreWorker
- (id)initWithOwner:(id)target slot:(NSString *)key request:(NSDictionary *)input {
    if ((self = [super init])) {
        owner = [target retain];
        slot = [key copy];
        request = [input copy];
        script = [[[NSBundle mainBundle] pathForResource:@"providers" ofType:@"py"] copy];
    }
    return self;
}
- (void)dealloc {
    [owner release]; [slot release]; [request release]; [script release];
    [super dealloc];
}
- (void)stopReading {
    [self cancel];
    @synchronized(self) {
        if (childPID > 0) kill(childPID, SIGTERM);
    }
}
- (void)send:(NSDictionary *)response {
    if ([self isCancelled]) return;
    NSMutableDictionary *report = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        self, @"worker", request, @"request", slot, @"slot", response, @"response", nil];
    if ([response objectForKey:@"items"]) {
        NSMutableDictionary *apps = [NSMutableDictionary dictionary];
        for (NSDictionary *item in [response objectForKey:@"items"]) {
            StorePackage *pkg = [StorePackage edition:item provider:[request objectForKey:@"provider"]];
            if (pkg) [apps setObject:pkg forKey:[pkg name]];
        }
        [report setObject:apps forKey:@"apps"];
    }
    [owner performSelectorOnMainThread:@selector(workerReply:) withObject:report waitUntilDone:NO];
}
- (NSDictionary *)readReply:(int)fd {
    NSDictionary *answer = nil;
    NSMutableData *pendingData = [NSMutableData data];
    char buffer[32768];
    for (;;) {
        ssize_t length = read(fd, buffer, sizeof buffer);
        if (length < 0 && errno == EINTR) continue;
        if (length == 0) return [pendingData length] ? nil : answer;
        if (length < 0 || [pendingData length] + length > 32 * 1024 * 1024) return nil;
        const char *start = buffer, *end = start + length;
        while (start < end) {
            const char *newline = memchr(start, '\n', end - start);
            [pendingData appendBytes:start length:(newline ?: end) - start];
            if (!newline) break;
            id line = [NSJSONSerialization JSONObjectWithData:pendingData options:0 error:NULL];
            if (![line isKindOfClass:[NSDictionary class]] || answer) return nil;
            if ([line objectForKey:@"progress"]) [self send:line];
            else answer = line;
            [pendingData setLength:0];
            start = newline + 1;
        }
    }
}

// Concurrent launches must not share NSTask's child registry with the
// main run loop or APT. Give each worker one private, half-closed socket.
// The parent can stop an obsolete read even while writing a large request.
- (NSDictionary *)invoke {
    NSData *body = [NSJSONSerialization dataWithJSONObject:request options:0 error:NULL];
    if (!script || !body || [self isCancelled]) return nil;
    int channel[2];
    if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, channel)) return nil;
    NSDictionary *answer = nil;
    pid_t pid = 0;
    @try {
        char *args[] = { "/usr/bin/python3", "-IB", (char *)[script fileSystemRepresentation], NULL };
        posix_spawn_file_actions_t files;
        if (posix_spawn_file_actions_init(&files)) return nil;
        int failed = posix_spawn_file_actions_adddup2(&files, channel[1], STDIN_FILENO) ||
            posix_spawn_file_actions_adddup2(&files, channel[1], STDOUT_FILENO) ||
            posix_spawn_file_actions_addclosefrom_np(&files, 3) ||
            posix_spawn(&pid, args[0], &files, NULL, args, environ);
        posix_spawn_file_actions_destroy(&files);
        if (failed) { pid = 0; return nil; }
        close(channel[1]); channel[1] = -1;
        @synchronized(self) { childPID = pid; }
        if ([self isCancelled]) return nil;
        const char *data = [body bytes];
        NSUInteger remaining = [body length];
        while (remaining) {
            ssize_t sent = send(channel[0], data, remaining, MSG_NOSIGNAL);
            if (sent < 0 && errno == EINTR) continue;
            if (sent <= 0) return nil;
            data += sent;
            remaining -= sent;
        }
        shutdown(channel[0], SHUT_WR);
        answer = [self readReply:channel[0]];
    } @finally {
        close(channel[0]);
        if (channel[1] >= 0) close(channel[1]);
        if (pid > 0) {
            @synchronized(self) { childPID = 0; }
            // Never terminate an approved change on a reporting failure.
            if (!answer && ![[request objectForKey:@"op"] isEqual:@"apply"]) kill(pid, SIGTERM);
            int status = 0;
            pid_t waited;
            do { waited = waitpid(pid, &status, 0); } while (waited < 0 && errno == EINTR);
            if (waited != pid || !WIFEXITED(status) || WEXITSTATUS(status)) answer = nil;
        }
    }
    return answer;
}
- (void)main {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSDictionary *answer = nil;
    @try {
        answer = [self invoke];
    } @catch (NSException *exception) {
        answer = nil;
    }
    if (!answer) answer = [NSDictionary dictionaryWithObject:
        [[request objectForKey:@"op"] isEqual:@"apply"]
          ? @"Couldn’t confirm the change. Reload to check what’s installed."
          : @"This source didn’t respond. Try again later." forKey:@"error"];
    [self send:answer];
    [pool drain];
}
@end

// APT can have 100,000 entries. Filtering and ranking must not run in a
// text-field callback, even when no other sources are installed.
@interface StoreMatches : NSOperation {
    id owner;
    NSArray *packages;
    NSString *query;
}
- (id)initWithOwner:(id)target packages:(NSArray *)source query:(NSString *)text;
@end
@implementation StoreMatches
- (id)initWithOwner:(id)target packages:(NSArray *)source query:(NSString *)text {
    if ((self = [super init])) {
        owner = [target retain]; packages = [source retain]; query = [text copy];
    }
    return self;
}
- (void)dealloc {
    [owner release]; [packages release]; [query release];
    [super dealloc];
}
- (void)main {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSMutableArray *exact = [NSMutableArray array], *prefix = [NSMutableArray array], *rest = [NSMutableArray array];
    NSUInteger index = 0;
    NSAutoreleasePool *batch = [NSAutoreleasePool new];
    for (StorePackage *pkg in packages) {
        if (++index % 1024 == 0) {
            [batch drain]; batch = [NSAutoreleasePool new];
            if ([self isCancelled]) break;
        }
        NSString *name = [pkg name], *display = [[pkg displayName] lowercaseString];
        if ([name isEqual:query] || [display isEqual:query]) [exact addObject:pkg];
        else if ([name hasPrefix:query] || [display hasPrefix:query]) [prefix addObject:pkg];
        else if ([name rangeOfString:query].location != NSNotFound ||
            [[pkg summary] rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [[pkg section] rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound) [rest addObject:pkg];
    }
    [batch drain];
    [exact addObjectsFromArray:prefix]; [exact addObjectsFromArray:rest];
    if (![self isCancelled]) [owner performSelectorOnMainThread:@selector(workerReply:)
        withObject:[NSDictionary dictionaryWithObjectsAndKeys:self, @"worker", @"matches", @"slot", exact, @"rows", nil]
        waitUntilDone:NO];
    [pool drain];
}
@end
