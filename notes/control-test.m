// SPDX-License-Identifier: GPL-2.0-or-later
// Build with LNControl.m and gnustep-config --base-libs. No display or bus.
#import "LNControl.h"
#include <arpa/inet.h>
#include <poll.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#define CHECK(...) do { if (!(__VA_ARGS__)) { \
    fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #__VA_ARGS__); exit(1); } } while (0)

static unsigned calls;
static BOOL launched;
static const char *socketPath = "lumen-notes.sock";

@interface Echo : NSObject
@end
@implementation Echo
- (NSDictionary *)handleRequest:(NSDictionary *)request {
    CHECK(launched && [NSThread isMainThread]);
    calls++;
    if ([request objectForKey:@"lock"]) {
        int fd = open("locked", O_CREAT | O_EXCL | O_WRONLY, 0600);
        CHECK(fd >= 0);
        close(fd);
    }
    return request;
}
@end

static void runFor(double seconds) {
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

static void launch(void) {
    launched = YES;
    [[NSNotificationCenter defaultCenter] postNotificationName:@"NSApplicationDidFinishLaunchingNotification"
        object:nil];
}

static int connectClient(void) {
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    struct sockaddr_un address = { .sun_family = AF_UNIX };
    strcpy(address.sun_path, socketPath);
    CHECK(fd >= 0 && !connect(fd, (struct sockaddr *)&address, sizeof(address)));
    return fd;
}

static unsigned socketCount(void) {
    unsigned count = 0;
    for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:@"/proc/self/fd" error:NULL]) {
        struct stat st;
        if (!fstat([name intValue], &st) && S_ISSOCK(st.st_mode)) count++;
    }
    return count;
}

static void expectClosed(int fd) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:3];
    struct pollfd p = { fd, POLLIN, 0 };
    while (!poll(&p, 1, 0) && [limit timeIntervalSinceNow] > 0) runFor(0.01);
    char byte;
    ssize_t n = recv(fd, &byte, 1, MSG_DONTWAIT);
    CHECK(n == 0 || (n == -1 && errno == ECONNRESET));
    close(fd);
}

static void secondary(NSString *mode) {
    NSTask *task = [[NSTask new] autorelease];
    [task setLaunchPath:@"/proc/self/exe"];
    [task setArguments:[NSArray arrayWithObject:mode]];
    NSMutableDictionary *env = [NSMutableDictionary dictionaryWithDictionary:
        [[NSProcessInfo processInfo] environment]];
    [env setObject:[NSString stringWithUTF8String:getenv("LUMEN_RUN")] forKey:@"LUMEN_RUN"];
    [task setEnvironment:env];
    [task launch];
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:8];
    while ([task isRunning] && [limit timeIntervalSinceNow] > 0) runFor(0.01);
    CHECK(![task isRunning] && [task terminationStatus] == 0);
}

int main(int argc, char **argv) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    Echo *echo = [[Echo new] autorelease];
    if (argc == 2) {
        const char *dir = getenv("LUMEN_RUN");
        CHECK(dir && !strncmp(dir, "/tmp/notes-control-", strlen("/tmp/notes-control-")));
        CHECK(!strcmp(argv[1], "crash") || !strcmp(argv[1], "send"));
        if (!strcmp(argv[1], "crash")) {
            CHECK(LNControlStart(echo) == 1);
            _exit(0); // leave the socket behind
        }
        CHECK(LNControlStart(echo) == 0);
        NSString *text = [@"✎\n\"Sketch\"" stringByPaddingToLength:400000 withString:@"." startingAtIndex:0];
        NSDictionary *request = [NSDictionary dictionaryWithObjectsAndKeys:
            text, @"text", [NSNumber numberWithBool:YES], @"agent", nil];
        NSDictionary *reply = LNControlSend(request);
        CHECK([reply isEqual:request]);
        CHECK(!strcmp([[reply objectForKey:@"agent"] objCType], @encode(BOOL)));
        CHECK(!LNControlSend([NSDictionary dictionaryWithObject:text forKey:@"lock"]));
        CHECK(!LNControlSend(request));
        [pool drain];
        return 0;
    }

    char folder[] = "/tmp/notes-control-XXXXXX";
    CHECK(mkdtemp(folder) && !chdir(folder) && !setenv("LUMEN_RUN", folder, 1));
    CHECK(!chmod(folder, 0755) && LNControlStart(echo) == -1);
    CHECK(!chmod(folder, 0700));
    CHECK(!symlink("missing", "locked") && LNControlStart(echo) == -1);
    CHECK(!unlink("locked"));
    CHECK(!symlink("missing", socketPath) && LNControlStart(echo) == -1);
    CHECK(!unlink(socketPath));
    CHECK(!LNControlSend([NSDictionary dictionary]));
    secondary(@"crash");
    struct stat st;
    CHECK(!stat(socketPath, &st) && S_ISSOCK(st.st_mode) && (st.st_mode & 0777) == 0600);
    unsigned before = socketCount();
    CHECK(LNControlStart(echo) == 1);
    CHECK(socketCount() == before + 1);
    CHECK(!LNControlSend([NSDictionary dictionary]));
    int early = connectClient();
    CHECK(write(early, "\0\0\0\2{}", 6) == 6);
    runFor(0.05);
    CHECK(calls == 0);
    launch();
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:2];
    while (!calls && [limit timeIntervalSinceNow] > 0) runFor(0.01);
    CHECK(calls == 1);
    close(early);

    int abandoned = connectClient();
    CHECK(write(abandoned, "\0\0\0\2{}", 6) == 6);
    close(abandoned);

    int stalled = connectClient(), oversized = connectClient(), deep = connectClient();
    CHECK(write(stalled, "\0", 1) == 1);
    uint32_t size = htonl(2 * 1024 * 1024 + 1);
    CHECK(write(oversized, &size, sizeof(size)) == sizeof(size));
    const char json[] = "{\"a\":[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]}";
    size = htonl(strlen(json));
    CHECK(write(deep, &size, sizeof(size)) == sizeof(size));
    CHECK(write(deep, json, strlen(json)) == strlen(json));
    expectClosed(oversized);
    expectClosed(deep);
    CHECK(calls == 1);

    // A partial header must not hold up the other instance. The handler
    // locks the session during its second request, suppressing the reply.
    secondary(@"send");
    struct pollfd p = { stalled, POLLIN, 0 };
    CHECK(poll(&p, 1, 0) == 0); // Still waiting while the other instance finished.
    CHECK(calls == 3 && !access("locked", F_OK));
    int blocked = connectClient();
    CHECK(write(blocked, "\0\0\0\2{}", 6) == 6);
    expectClosed(blocked);
    CHECK(!unlink("locked") && calls == 3);
    expectClosed(stalled);

    int pending = connectClient();
    runFor(0.05);
    LNControlStop();
    expectClosed(pending);
    CHECK(access(socketPath, F_OK) && errno == ENOENT);
    CHECK(LNControlStart(echo) == 1);
    launch();
    runFor(0.05);
    CHECK(!unlink(socketPath) && !symlink("replacement", socketPath));
    LNControlStop();
    LNControlStop();
    CHECK(socketCount() == before);
    CHECK(!unlink(socketPath));
    CHECK(!unlink("lumen-notes.lock") && !chdir("/") && !rmdir(folder));
    puts("Notes control passed");
    [pool drain];
    return 0;
}
