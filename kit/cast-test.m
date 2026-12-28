// SPDX-License-Identifier: LGPL-2.1-or-later
#import <AppKit/AppKit.h>
#import <LumenStep/LumenKit.h>
#import <LumenStep/LumenIcons.h>
#import <LumenStep/LumenSend.inc>
#include <pthread.h>
#include <sys/stat.h>

#define CHECK(cond) do { \
    if (!(cond)) { \
        fprintf(stderr, "cast-test:%d: %s\n", __LINE__, #cond); \
        exit(1); \
    } \
} while (0)

static char tempDir[256];

static NSString *castPath(NSString *name) {
    return [[NSString stringWithUTF8String:tempDir] stringByAppendingPathComponent:name];
}

typedef struct {
    int listener;
    NSMutableArray *received;
    BOOL failNext;
} MockCastServer;

static void *serveCast(void *arg) {
    MockCastServer *srv = (MockCastServer *)arg;
    for (int i = 0; i < 4; i++) {
        int fd = accept(srv->listener, NULL, NULL);
        if (fd < 0) break;
        char buf[8192];
        size_t used = 0;
        ssize_t n;
        while (used < sizeof(buf) - 1 && (n = recv(fd, buf + used, sizeof(buf) - 1 - used, 0)) > 0) {
            used += (size_t)n;
            if (memchr(buf, '\n', used)) break;
        }
        buf[used] = '\0';
        NSString *line = [NSString stringWithUTF8String:buf];
        id parsed = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding]
                                                    options:0 error:NULL];
        if (parsed) {
            @synchronized(srv->received) {
                [srv->received addObject:parsed];
            }
        }
        const char *resp = srv->failNext ? "{\"ok\":false,\"error\":\"busy\"}\n" : "{\"ok\":true}\n";
        (void)send(fd, resp, strlen(resp), MSG_NOSIGNAL);
        close(fd);
    }
    return NULL;
}

@interface CastMenuTarget : NSObject
- (void)castTo:(id)sender;
- (void)stopCast:(id)sender;
- (void)openSettings:(id)sender;
@end
@implementation CastMenuTarget
- (void)castTo:(id)sender { (void)sender; }
- (void)stopCast:(id)sender { (void)sender; }
- (void)openSettings:(id)sender { (void)sender; }
@end

// A service that is slow: it says a byte now and then, and the answer last.
typedef struct { int listener, commands; useconds_t pause; int bytes; NSMutableArray *received; } SlowService;

static void *serveSlowly(void *arg) {
    SlowService *slow = arg;
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    for (int i = 0; i < slow->commands; i++) {
        int fd = accept(slow->listener, NULL, NULL);
        if (fd < 0) break;
        char buf[1024];
        ssize_t n = recv(fd, buf, sizeof buf - 1, 0);
        buf[n > 0 ? n : 0] = '\0';
        NSString *line = [NSString stringWithUTF8String:buf];
        @synchronized(slow->received) { [slow->received addObject:line]; }
        for (int b = 0; b < slow->bytes; b++) {
            usleep(slow->pause);
            if (send(fd, " ", 1, MSG_NOSIGNAL) != 1) break;
        }
        (void)send(fd, "{\"ok\":true}\n", 12, MSG_NOSIGNAL);
        close(fd);
    }
    [pool drain];
    return NULL;
}

@interface Answers : NSObject { @public NSMutableArray *names; int ok; }
- (void)answered:(LMSend *)sent;
@end
@implementation Answers
- (void)answered:(LMSend *)sent {
    CHECK([NSThread isMainThread]);
    [names addObject:[sent context]];
    if ([sent ok]) ok++;
}
@end

static int listenAt(NSString *path) {
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof addr);
    addr.sun_family = AF_UNIX;
    strcpy(addr.sun_path, [path fileSystemRepresentation]);
    int listener = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    CHECK(listener >= 0);
    CHECK(bind(listener, (struct sockaddr *)&addr, sizeof addr) == 0);
    CHECK(listen(listener, 4) == 0);
    return listener;
}

static void slowTelevision(void) {
    NSString *path = castPath(@"control.sock");
    // One that keeps talking holds the caller no longer than one that says nothing.
    SlowService slow = { listenAt(path), 1, 400000, 10, [NSMutableArray array] };
    pthread_t thread;
    CHECK(pthread_create(&thread, NULL, serveSlowly, &slow) == 0);
    double start = LMSendNow();
    CHECK(!LMCastStop());
    double took = LMSendNow() - start;
    printf("A television that never finishes its answer held the caller %.1f s\n", took);
    CHECK(took > 1.3 && took < 2.0);
    pthread_join(thread, NULL);

    // From the main thread nothing waits, and the commands arrive in order.
    slow.commands = 2;
    slow.pause = 300000;
    slow.bytes = 3;
    [slow.received removeAllObjects];
    CHECK(pthread_create(&thread, NULL, serveSlowly, &slow) == 0);
    Answers *answers = [[Answers new] autorelease];
    answers->names = [NSMutableArray array];
    double longest = 0, turned = LMSendNow();
    start = turned;
    [[LMSend cast:LMCastPlaybackCommand(@"pause", 0) target:answers then:@selector(answered:)] setContext:@"pause"];
    [[LMSend cast:LMCastPlaybackCommand(@"play", 0) target:answers then:@selector(answered:)] setContext:@"play"];
    while ([answers->names count] < 2 && LMSendNow() - start < 10) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
        [pool drain];
        longest = MAX(longest, LMSendNow() - turned);
        turned = LMSendNow();
    }
    printf("Two commands to a slow television: answered after %.1f s, main thread held %.0f ms\n",
        LMSendNow() - start, longest * 1000);
    CHECK([answers->names isEqual:([NSArray arrayWithObjects:@"pause", @"play", nil])] && answers->ok == 2);
    CHECK(longest < .25);
    pthread_join(thread, NULL);
    CHECK([[slow.received objectAtIndex:0] rangeOfString:@"pause"].length);
    CHECK([[slow.received objectAtIndex:1] rangeOfString:@"play\""].length);
    close(slow.listener);
    unlink([path fileSystemRepresentation]);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    strcpy(tempDir, "/tmp/lumen-cast-test.XXXXXX");
    CHECK(mkdtemp(tempDir));
    setenv("LUMEN_CAST_DIR", tempDir, 1);
    setenv("LUMEN_OUT", tempDir, 1);
    unsetenv("LUMEN_CAST_SOCKET");

    // Verify LMIconCast geometry produces a non-empty path inside the icon rect.
    NSBezierPath *glyph = LMIconPath(LMIconCast, NSMakeRect(0, 0, 20, 20), NO);
    CHECK([glyph elementCount] > 4);
    NSRect gb = [glyph bounds];
    CHECK(NSWidth(gb) > 10.0 && NSHeight(gb) > 10.0);
    CHECK(NSMinX(gb) >= 0.0 && NSMaxX(gb) <= 20.0);
    CHECK(NSMinY(gb) >= 0.0 && NSMaxY(gb) <= 20.0);

    // Seed targets.json (one video TV, one audio-only speaker, one invalid entry).
    NSArray *targets = [NSArray arrayWithObjects:
        [NSDictionary dictionaryWithObjectsAndKeys:
            @"cast:sony", @"id", @"Living Room Sony", @"name",
            @"googlecast", @"protocol", @"Google Cast", @"protocolLabel",
            @"tv", @"category",
            [NSNumber numberWithBool:YES], @"supportsVideo",
            [NSNumber numberWithBool:YES], @"supportsAudio",
            [NSNumber numberWithBool:YES], @"online",
            [NSNumber numberWithBool:YES], @"active", nil],
        [NSDictionary dictionaryWithObjectsAndKeys:
            @"raop:kitchen", @"id", @"Kitchen Speaker", @"name",
            @"airplay2", @"protocol", @"AirPlay 2", @"protocolLabel",
            @"speaker", @"category",
            [NSNumber numberWithBool:NO], @"supportsVideo",
            [NSNumber numberWithBool:YES], @"supportsAudio",
            [NSNumber numberWithBool:YES], @"online",
            [NSNumber numberWithBool:NO], @"active", nil],
        [NSDictionary dictionaryWithObject:@"missing-name" forKey:@"id"],
        nil];
    NSData *tdata = [NSJSONSerialization dataWithJSONObject:targets options:0 error:NULL];
    CHECK([tdata writeToFile:castPath(@"targets.json") atomically:YES]);
    CHECK([LMCastTargets(YES) count] == 1);
    CHECK([LMCastTargets(NO) count] == 2);
    CHECK([[[LMCastTargets(YES) objectAtIndex:0] objectForKey:@"name"] isEqual:@"Living Room Sony"]);

    // Seed session.json and verify active vs idle filtering.
    CHECK(LMCastActiveSession() == nil);
    NSDictionary *active = [NSDictionary dictionaryWithObjectsAndKeys:
        @"casting", @"state", @"Living Room Sony", @"targetName", nil];
    NSData *sdata = [NSJSONSerialization dataWithJSONObject:active options:0 error:NULL];
    CHECK([sdata writeToFile:castPath(@"session.json") atomically:YES]);
    CHECK([[LMCastActiveSession() objectForKey:@"targetName"] isEqual:@"Living Room Sony"]);

    // Populate menu for video and verify Unicode ellipsis, Stop Casting and active checkmark.
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Cast"] autorelease];
    CastMenuTarget *tgt = [[[CastMenuTarget alloc] init] autorelease];
    LMCastPopulateMenu(menu, YES, tgt, @selector(castTo:), @selector(stopCast:), @selector(openSettings:));
    CHECK([menu numberOfItems] == 6); // status, Stop, sep, Sony, sep, Settings…
    CHECK([[[menu itemAtIndex:0] title] isEqual:@"Casting to Living Room Sony"]);
    CHECK(![[menu itemAtIndex:0] isEnabled]);
    CHECK([[[menu itemAtIndex:1] title] isEqual:@"Stop Casting"]);
    CHECK([[menu itemAtIndex:3] state] == NSOnState);
    CHECK([[[menu itemAtIndex:5] title] isEqual:@"Casting Settings\u2026"]);
    // The menu bar asks again and again. Only news replaces the items.
    NSMenuItem *same = [menu itemAtIndex:3];
    LMCastPopulateMenu(menu, YES, tgt, @selector(castTo:), @selector(stopCast:), @selector(openSettings:));
    CHECK([menu itemAtIndex:3] == same);

    // Start mock AF_UNIX control socket and test media start/control/stop commands.
    NSString *sockPath = castPath(@"control.sock");
    int listener = listenAt(sockPath);

    MockCastServer srv;
    srv.listener = listener;
    srv.received = [NSMutableArray array];
    srv.failNext = NO;
    pthread_t th;
    CHECK(pthread_create(&th, NULL, serveCast, &srv) == 0);

    CHECK(LMCastStartMedia(@"cast:sony", @"/tmp/video.mp4", @"video/mp4",
                           @"Demo Clip", @"Files", NO, 12.5));
    CHECK(LMCastControlPlayback(@"seek", 42.0));
    CHECK(LMCastStop());
    srv.failNext = YES;
    CHECK(!LMCastStop());

    pthread_join(th, NULL);
    close(listener);
    unlink([sockPath fileSystemRepresentation]);

    CHECK([srv.received count] == 4);
    NSDictionary *m0 = [srv.received objectAtIndex:0];
    CHECK([[m0 objectForKey:@"action"] isEqual:@"cast_media"]);
    CHECK([[m0 objectForKey:@"targetId"] isEqual:@"cast:sony"]);
    CHECK([[m0 objectForKey:@"title"] isEqual:@"Demo Clip"]);
    CHECK([[m0 objectForKey:@"startSeconds"] doubleValue] == 12.5);
    NSDictionary *m1 = [srv.received objectAtIndex:1];
    CHECK([[m1 objectForKey:@"action"] isEqual:@"media_control"]);
    CHECK([[m1 objectForKey:@"command"] isEqual:@"seek"]);
    CHECK([[m1 objectForKey:@"value"] doubleValue] == 42.0);
    CHECK([[[srv.received objectAtIndex:2] objectForKey:@"action"] isEqual:@"stop"]);

    slowTelevision();

    // Open Settings fallback writes "casting\n" atomically to $LUMEN_OUT/show-settings.
    CHECK(LMCastOpenSettings());
    NSString *req = [NSString stringWithContentsOfFile:castPath(@"show-settings")
                                              encoding:NSUTF8StringEncoding error:NULL];
    CHECK([req isEqual:@"casting\n"]);

    [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:tempDir] error:NULL];
    puts("LumenKit Cast icon, targets, session, menu, socket and settings fallback passed");
    [pool release];
    return 0;
}
