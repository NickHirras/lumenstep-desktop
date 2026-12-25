// SPDX-License-Identifier: LGPL-2.1-or-later
#import <AppKit/AppKit.h>
#import <LumenStep/LumenKit.h>
#import <LumenStep/LumenIcons.h>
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

    // Start mock AF_UNIX control socket and test media start/control/stop commands.
    NSString *sockPath = castPath(@"control.sock");
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof addr);
    addr.sun_family = AF_UNIX;
    strcpy(addr.sun_path, [sockPath fileSystemRepresentation]);
    int listener = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    CHECK(listener >= 0);
    CHECK(bind(listener, (struct sockaddr *)&addr, sizeof addr) == 0);
    CHECK(listen(listener, 4) == 0);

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
