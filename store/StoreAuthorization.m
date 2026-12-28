// SPDX-License-Identifier: GPL-2.0-or-later
// How Store reaches its root helper, and the one job that needs no review:
// downloading the package lists. Nothing here decides what the helper may do.
// The helper repeats every check itself on every route.
#import "StoreAPTBackend.h"
#import "../kit/LumenTask.h"
#include <errno.h>
#include <sys/select.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

NSString *const StoreRefreshOK = @"ok";
NSString *const StoreRefreshOffline = @"offline";
NSString *const StoreRefreshPartial = @"partial";
NSString *const StoreRefreshFailed = @"failed";
NSString *const StoreRefreshBusy = @"busy";
NSString *const StoreRefreshDenied = @"denied";
NSString *const StoreRefreshSkipped = @"skipped";

static NSString *const kSudo = @"/usr/bin/sudo";
static NSString *const kPkexec = @"/usr/bin/pkexec";
static NSString *const kPkcheck = @"/usr/bin/pkcheck";
static NSString *const kLists = @"/var/lib/apt/lists";

static double secondsNow(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (double)tv.tv_sec + (double)tv.tv_usec / 1e6;
}

static BOOL offlineMode(void) {
    const char *offline = getenv("LUMEN_STORE_OFFLINE");
    return offline && !strcmp(offline, "1");
}

// Run a command and read what it prints, line by line. A limit of zero waits
// for it to end. Past the limit the wait is abandoned and the status is -1: a
// setuid program cannot be stopped from here, and nothing is assumed about it.
typedef void (*StoreLineHandler)(NSString *line, void *context);

static int runLines(NSArray *command, NSTimeInterval limit, BOOL includeErrors, StoreLineHandler eachLine, void *context) {
    NSString *path = [command firstObject];
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:path]) return 127;
    NSTask *task = [[[NSTask alloc] init] autorelease];
    NSPipe *pipe = [NSPipe pipe];
    [task setLaunchPath:path];
    [task setArguments:[command subarrayWithRange:NSMakeRange(1, [command count] - 1)]];
    [task setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
    [task setStandardOutput:pipe];
    [task setStandardError:includeErrors ? (id)pipe : [NSFileHandle fileHandleWithNullDevice]];
    NSMutableDictionary *env = [NSMutableDictionary dictionaryWithDictionary:[[NSProcessInfo processInfo] environment]];
    [env setObject:@"C.UTF-8" forKey:@"LC_ALL"];
    [env setObject:@"C.UTF-8" forKey:@"LANG"];
    [task setEnvironment:env];

    int status = 127;
    NS_DURING
        [task launch];
        [[pipe fileHandleForWriting] closeFile];
        int fd = [[pipe fileHandleForReading] fileDescriptor];
        NSMutableData *pending = [NSMutableData data];
        double deadline = limit > 0 ? secondsNow() + limit : 0;
        BOOL open = YES, late = NO;
        char chunk[8192];
        while (open && !late) {
            fd_set readable;
            FD_ZERO(&readable);
            FD_SET(fd, &readable);
            struct timeval wait = { .tv_sec = 0, .tv_usec = 200000 };
            int ready = select(fd + 1, &readable, NULL, NULL, &wait);
            if (ready < 0 && errno != EINTR) break;
            if (ready > 0) {
                ssize_t n;
                do n = read(fd, chunk, sizeof(chunk)); while (n < 0 && errno == EINTR);
                if (n > 0) [pending appendBytes:chunk length:(NSUInteger)n];
                else open = NO;
            }
            for (;;) {
                const char *bytes = [pending bytes];
                NSUInteger length = [pending length];
                const char *newline = length ? memchr(bytes, '\n', length) : NULL;
                if (!newline && (open || !length)) break;
                NSUInteger take = newline ? (NSUInteger)(newline - bytes) : length;
                NSString *line = [[[NSString alloc] initWithBytes:bytes length:take
                    encoding:NSUTF8StringEncoding] autorelease];
                if (!line) line = [[[NSString alloc] initWithBytes:bytes length:take
                    encoding:NSISOLatin1StringEncoding] autorelease];
                [pending replaceBytesInRange:NSMakeRange(0, MIN(length, take + 1)) withBytes:NULL length:0];
                if (eachLine && line) eachLine(line, context);
            }
            late = deadline > 0 && secondsNow() > deadline;
        }
        if (late) {
            [task terminate];
            status = -1;
        } else {
            status = !LMTaskEnded(task) ? -1
                : [task terminationReason] == NSTaskTerminationReasonUncaughtSignal
                ? 128 + [task terminationStatus] : [task terminationStatus];
        }
    NS_HANDLER
        status = 127;
    NS_ENDHANDLER
    return status;
}

static void collectLine(NSString *line, void *context) {
    [(NSMutableString *)context appendFormat:@"%@\n", line];
}

// One refresh in progress: what the helper printed and how far along it is.
struct refresh_run {
    StoreAPTBackend *backend;
    NSMutableString *output;
    NSMutableDictionary *state;
    double delivered;
};

static void refreshLine(NSString *line, void *context) {
    struct refresh_run *run = context;
    NSDictionary *before = [[run->state copy] autorelease];
    if (![StoreAPTBackend parseTelemetryLine:line intoState:run->state] && [line length])
        [run->output appendFormat:@"%@\n", line];
    double now = secondsNow();
    if ([before isEqualToDictionary:run->state] || now - run->delivered < 0.1) return;
    run->delivered = now;
    [run->backend performSelectorOnMainThread:@selector(deliverListRefreshUpdate:)
        withObject:[[run->state copy] autorelease] waitUntilDone:NO];
}

@interface StoreAPTBackend (AuthorizationDelivery)
- (void)deliverListRefreshUpdate:(NSDictionary *)info;
- (void)deliverListRefreshResult:(NSDictionary *)result;
@end

@implementation StoreAPTBackend (Authorization)

+ (NSString *)helperClassForAction:(NSString *)action {
    if ([action isEqual:@"refresh"]) return @"catalog";
    if ([action isEqual:@"install-pkg"] || [action isEqual:@"remove-pkg"] ||
        [action isEqual:@"upgrade-pkg"] || [action isEqual:@"upgrade-all"] ||
        [action isEqual:@"finish"] || [action isEqual:@"repair"]) return @"packages";
    if ([action hasPrefix:@"fwupd-"]) return @"firmware";
    if ([action isEqual:@"install-deb"] || [action isEqual:@"add-repo"] ||
        [action isEqual:@"remove-repo"]) return @"sources";
    return nil;
}

- (StoreAuthRoute)authorizationRoute {
    @synchronized (self) {
        if (authRoute != StoreAuthRouteUnknown) return authRoute;
    }
    return [self reviewAuthorizationRoute];
}

- (BOOL)canRunHelperWithoutPassword {
    // Ask about this exact command first. Membership of a particular
    // group says nothing about personal rules. Listing avoids a denied
    // command execution for accounts without access to the helper.
    NSArray *list = [NSArray arrayWithObjects:kSudo, @"-k", @"-n", @"-l", @"--",
        helperPath, @"check-policy", nil];
    if (runLines(list, 3.0, NO, NULL, NULL) != 0) return NO;
    // Listing can succeed thanks to an unrelated passwordless rule.
    // Only a successful, read-only helper probe counts. -k ignores a
    // terminal credential, -n never prompts. Keep sudo's diagnostics
    // separate from the helper's single line on standard output.
    NSMutableString *reply = [NSMutableString string];
    int status = runLines([NSArray arrayWithObjects:kSudo, @"-k", @"-n", @"--",
        helperPath, @"check-policy", nil], 3.0, NO, collectLine, reply);
    NSString *expected = [NSString stringWithFormat:@"OK uid=0 euid=0 file_repos=%d caller=sudo:%ld\n",
        allowFileRepos ? 1 : 0, (long)getuid()];
    return status == 0 && [reply isEqual:expected];
}

- (StoreAuthRoute)reviewAuthorizationRoute {
    @synchronized (self) {
        if (getenv("LUMEN_STORE_PREVIEW")) return authRoute = StoreAuthRoutePreview;
        if (geteuid() == 0) return authRoute = StoreAuthRouteRoot;
        // Every actual sudo command rechecks permission. A refusal, on the
        // other hand, is good only for this review: sudoers includes and
        // directory services can change without a visible file changing.
        if (authRoute == StoreAuthRouteSudo) return authRoute;
    }
    // A slow directory service must not block progress for a running change.
    BOOL allowed = [self canRunHelperWithoutPassword];
    @synchronized (self) {
        return authRoute = allowed ? StoreAuthRouteSudo : StoreAuthRoutePolkit;
    }
}

- (StoreAuthRoute)authorizationRouteIfKnown {
    if (getenv("LUMEN_STORE_PREVIEW")) return StoreAuthRoutePreview;
    if (geteuid() == 0) return StoreAuthRouteRoot;
    @synchronized (self) { return authRoute; }
}

- (void)forgetAuthorizationRoute {
    @synchronized (self) { authRoute = StoreAuthRouteUnknown; }
}

- (NSArray *)helperCommand:(NSArray *)helperArgs route:(StoreAuthRoute)route {
    NSMutableArray *command = [NSMutableArray array];
    if (route == StoreAuthRouteRoot) {
        [command addObject:helperPath];
    } else if (route == StoreAuthRouteSudo) {
        [command addObjectsFromArray:[NSArray arrayWithObjects:kSudo, @"-k", @"-n", @"--", helperPath, nil]];
    } else if (route == StoreAuthRoutePolkit &&
               [[NSFileManager defaultManager] isExecutableFileAtPath:kPkexec]) {
        [command addObjectsFromArray:[NSArray arrayWithObjects:kPkexec, helperPath, nil]];
    } else {
        return nil;
    }
    [command addObjectsFromArray:helperArgs];
    return command;
}

- (NSDictionary *)listState {
    NSUInteger count = 0;
    for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:kLists error:NULL])
        if ([name rangeOfString:@"_Packages"].location != NSNotFound) count++;
    // APT leaves no single record of its last refresh. The lists change when a
    // source had news, and Debian's daily job stamps each run.
    static const char *const evidence[] = {
        "/var/lib/apt/lists", "/var/lib/apt/lists/partial",
        "/var/lib/apt/periodic/update-stamp", "/var/lib/apt/periodic/update-success-stamp", NULL
    };
    time_t newest = 0;
    struct stat st;
    for (int i = 0; evidence[i]; i++)
        if (stat(evidence[i], &st) == 0 && st.st_mtime > newest) newest = st.st_mtime;
    NSMutableDictionary *state = [NSMutableDictionary dictionaryWithObject:
        [NSNumber numberWithUnsignedInteger:count] forKey:@"count"];
    if (count && newest > 0)
        [state setObject:[NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)newest] forKey:@"refreshed"];
    return state;
}

// What a failed "apt-get update" amounted to, from what APT printed. Offline
// and partial are only claimed when every complaint is about reaching a
// server. Anything else, such as a source that is not signed, is a failure.
+ (NSString *)refreshOutcomeForStatus:(int)status helperStarted:(BOOL)started output:(NSString *)output {
    if (status == 0) return StoreRefreshOK;
    if (!started) return StoreRefreshDenied;
    if ([output rangeOfString:@"Could not get lock"].location != NSNotFound ||
        [output rangeOfString:@"Unable to lock directory"].location != NSNotFound) return StoreRefreshBusy;
    static NSString *const unreachable[] = {
        @"Temporary failure resolving", @"Could not resolve", @"Could not connect", @"Unable to connect",
        @"Network is unreachable", @"No route to host", @"Connection timed out", @"Connection failed",
        @"Some index files failed to download"
    };
    NSUInteger reached = 0, network = 0, other = 0;
    for (NSString *line in [output componentsSeparatedByString:@"\n"]) {
        // A folder or disc on this computer answers without any network.
        if (([line hasPrefix:@"Hit:"] || [line hasPrefix:@"Get:"]) &&
            [line rangeOfString:@" file:"].location == NSNotFound && [line rangeOfString:@" cdrom:"].location == NSNotFound &&
            [line rangeOfString:@" copy:"].location == NSNotFound) reached++;
        if (![line hasPrefix:@"E: "]) continue;
        BOOL about = NO;
        for (NSUInteger i = 0; !about && i < sizeof(unreachable) / sizeof(*unreachable); i++)
            about = [line rangeOfString:unreachable[i]].location != NSNotFound;
        if (about) network++; else other++;
    }
    if (other || !network) return StoreRefreshFailed;
    return reached ? StoreRefreshPartial : StoreRefreshOffline;
}

- (void)refreshListsAsync:(BOOL)automatic {
    if (refreshingLists) return;
    refreshingLists = YES;
    // An automatic refresh must not put a question to sudo either, so it
    // takes a route only when one is already known.
    StoreAuthRoute route = StoreAuthRoutePolkit;
    if (getenv("LUMEN_STORE_PREVIEW")) route = StoreAuthRoutePreview;
    else if (geteuid() == 0) route = StoreAuthRouteRoot;
    else if (!automatic) route = [self authorizationRoute];
    else @synchronized (self) { if (authRoute == StoreAuthRouteSudo) route = authRoute; }
    [NSThread detachNewThreadSelector:@selector(refreshListsWorker:) toTarget:self withObject:
        [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:route], @"route",
            [NSNumber numberWithBool:automatic], @"automatic", nil]];
}

- (void)refreshListsWorker:(NSDictionary *)request {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    StoreAuthRoute route = [[request objectForKey:@"route"] intValue];
    BOOL automatic = [[request objectForKey:@"automatic"] boolValue];
    NSString *outcome = nil;
    NSMutableString *output = [NSMutableString string];
    NSMutableDictionary *state = [NSMutableDictionary dictionary];
    int status = 0;

    NSArray *command = [self helperCommand:[NSArray arrayWithObjects:@"catalog", @"refresh", nil] route:route];
    if (route == StoreAuthRoutePreview) {
        outcome = StoreRefreshSkipped;
    } else if (offlineMode()) {
        outcome = StoreRefreshOffline;
    } else if (!command) {
        outcome = StoreRefreshDenied;
        [output appendString:@"Polkit (pkexec) is needed to refresh the package lists."];
    } else if (automatic && route == StoreAuthRoutePolkit) {
        // Without --allow-user-interaction pkcheck only reports. It succeeds
        // when polkit would let this session refresh without asking anyone.
        NSArray *check = [NSArray arrayWithObjects:kPkcheck, @"--action-id",
            @"org.lumenstep.store.refresh-catalog", @"--process",
            [NSString stringWithFormat:@"%d", (int)getpid()], nil];
        if (runLines(check, 5.0, NO, NULL, NULL) != 0) outcome = StoreRefreshSkipped;
    }
    if (!outcome) {
        struct refresh_run run = { self, output, state, 0 };
        status = runLines(command, 0, YES, refreshLine, &run);
        outcome = [StoreAPTBackend refreshOutcomeForStatus:status
            helperStarted:[[state objectForKey:@"helperStarted"] boolValue] output:output];
    }
    NSDictionary *result = [NSDictionary dictionaryWithObjectsAndKeys:outcome, @"outcome",
        [NSNumber numberWithInt:status], @"status", output, @"output",
        [NSNumber numberWithBool:automatic], @"automatic", [NSNumber numberWithInt:route], @"route", nil];
    [self performSelectorOnMainThread:@selector(deliverListRefreshResult:) withObject:result waitUntilDone:NO];
    [pool drain];
}

- (void)deliverListRefreshUpdate:(NSDictionary *)info {
    if (refreshingLists && [delegate respondsToSelector:@selector(backend:didUpdateListRefresh:)])
        [delegate backend:self didUpdateListRefresh:info];
}

- (void)deliverListRefreshResult:(NSDictionary *)result {
    refreshingLists = NO;
    // A refusal on the sudo route means its rule changed. Ask again next time.
    if ([[result objectForKey:@"outcome"] isEqual:StoreRefreshDenied] &&
        [[result objectForKey:@"route"] intValue] == StoreAuthRouteSudo) [self forgetAuthorizationRoute];
    if ([delegate respondsToSelector:@selector(backend:didFinishListRefresh:)])
        [delegate backend:self didFinishListRefresh:result];
}

@end
