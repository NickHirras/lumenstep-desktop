// SPDX-License-Identifier: LGPL-2.1-or-later
#import "../LTSession.h"
#import "../LTSessionStore.h"
#include <signal.h>
#include <unistd.h>
#include <stdio.h>

#define CHECK(ok) do { if (!(ok)) { NSLog(@"Failed line %d: %s", __LINE__, #ok); exit(1); } } while (0)

static LTSession *connectSession(NSString *sid, NSString *host, NSString *cwd, BOOL create) {
    NSArray *cmd = [LTSessionStore launchArgumentsForSession:sid host:host directory:cwd create:create];
    CHECK([cmd count] > 1);
    LTSession *client = [[[LTSession alloc] initWithRows:12 cols:90 maxScrollback:100] autorelease];
    CHECK([client startWithShell:[cmd firstObject] arguments:[cmd subarrayWithRange:NSMakeRange(1, [cmd count]-1)]
        workingDirectory:host ? nil : cwd]);
    return client;
}

static NSDictionary *info(NSString *sid, NSString *host, BOOL attached) {
    for (int attempts = 0; attempts < 100; attempts++) {
        NSString *error = nil;
        NSArray *sessions = [LTSessionStore sessionsForHost:host error:&error];
        if (error) NSLog(@"Sessions query failed: %@", error);
        CHECK(sessions != nil);
        for (NSDictionary *entry in sessions)
            if ([[entry objectForKey:@"id"] isEqual:sid] && [[entry objectForKey:@"attached"] boolValue] == attached &&
                (attached || [[entry objectForKey:@"detached"] doubleValue] > 0))
                return entry;
        usleep(50000);
    }
    NSLog(@"No session %@ attached=%d", sid, attached);
    exit(1);
}

static void waitForOutput(LTSession *client, NSString *text) {
    NSString *output = nil;
    for (int i = 0; i < 150; i++) {
        [client pollIO];
        output = [client textFromVirtualRow:0 col:0 toVirtualRow:[client totalVirtualRows]-1 col:89];
        if ([output containsString:text]) return;
        if ([client hasExited]) break;
        usleep(20000);
    }
    NSLog(@"Missing '%@' in %@", text, output);
    exit(1);
}

// A session of a program of its own, called as it was told, that takes its arguments as they are.
static void ownProgram(NSString *cwd) {
    NSString *sid = [[NSUUID UUID] UUIDString], *mark = [cwd stringByAppendingPathComponent:@"mark"];
    NSString *odd = @"$(id); #{session_name} 'x' \"y\"";
    NSArray *program = [NSArray arrayWithObjects:@"/bin/sh", @"-c", @"printf '%s' \"$1\" >\"$2\"\nexec sleep 900", @"sh", odd, mark, nil];
    CHECK(![LTSessionStore launchArgumentsForSession:sid program:[NSArray array] name:@"box" directory:cwd]);
    CHECK(![LTSessionStore launchArgumentsForSession:sid program:[NSArray arrayWithObject:@"x;"] name:@"box" directory:cwd]);
    NSArray *cmd = [LTSessionStore launchArgumentsForSession:sid program:program name:@"box | one" directory:cwd];
    LTSession *client = [[[LTSession alloc] initWithRows:12 cols:90 maxScrollback:100] autorelease];
    CHECK([client startWithShell:[cmd firstObject] arguments:[cmd subarrayWithRange:NSMakeRange(1, [cmd count]-1)]
        workingDirectory:cwd]);
    CHECK([[info(sid, nil, YES) objectForKey:@"customName"] isEqual:@"box | one"]);
    NSString *got = nil;
    for (int i = 0; i < 100 && ![got length]; i++) {
        usleep(50000);
        got = [NSString stringWithContentsOfFile:mark encoding:NSUTF8StringEncoding error:NULL];
    }
    CHECK([got isEqual:odd]);
    [client stop];
    CHECK([LTSessionStore endSession:sid host:nil]);
}

int main(int argc, char **argv) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    CHECK(argc == 2 || argc == 3);
    NSString *cwd = [NSString stringWithUTF8String:argv[1]];
    NSString *host = argc == 3 ? [NSString stringWithUTF8String:argv[2]] : nil;
    NSString *sid = [[NSUUID UUID] UUIDString];
    CHECK(![LTSessionStore isValidHost:@"-oProxyCommand=id"]);
    CHECK(![LTSessionStore isValidHost:@"root@h;echo"]);
    CHECK(![LTSessionStore endSession:@"not-a-session" host:host]);
    LTSession *a = connectSession(sid, host, cwd, YES);
    usleep(500000);
    [a writeString:@"token=WORKING; printf '\\033]0;TestSession\\007%s-123\\n' \"$token\"\r"];
    waitForOutput(a, @"WORKING-123");
    // Beside another session: the server ends with its last one.
    if (!host) ownProgram(cwd);
    CHECK(![a isAltScreen]);
    CHECK([[a terminalTitle] isEqual:@"TestSession"]);
    NSDictionary *entry = info(sid, host, YES);
    CHECK([[entry objectForKey:@"cwd"] isEqual:cwd]);
    pid_t pid = [[entry objectForKey:@"pid"] intValue];
    CHECK(pid > 1);
    CHECK(![LTSessionStore endDetachedSession:sid host:host]);
    NSString *name = @"Project's | demo #1; $(echo done)";
    CHECK([LTSessionStore renameSession:sid host:host name:name]);
    CHECK([[[info(sid, host, YES) objectForKey:@"customName"] description] isEqual:name]);
    CHECK([[LTSessionStore previewSession:sid host:host] containsString:@"WORKING-123"]);
    // While the outer client remains on the primary screen, inspect the
    // active application mode via tmux before intercepting selection keys.
    [a writeString:@"printf '\\033[?1049h%s-alt' \"$token\"; read -r line; printf '\\033[?1049l%s-back' \"$token\"\r"];
    waitForOutput(a, @"WORKING-alt");
    CHECK([[info(sid, host, YES) objectForKey:@"alternate"] boolValue]);
    [a writeString:@"\r"];
    waitForOutput(a, @"WORKING-back");
    CHECK(![[info(sid, host, YES) objectForKey:@"alternate"] boolValue]);
    CHECK(![[info(sid, host, YES) objectForKey:@"mouse"] boolValue]);
    CHECK([a mouseMode] != VTERM_PROP_MOUSE_NONE);
    // Mouse reporting apps must receive wheel events through tmux without
    // turning on tmux mouse capture for ordinary primary-screen shells.
    [a writeString:@"printf '\\033[?1000h\\033[?1006h%s-mouse' \"$token\"; "
                   @"stty raw -echo; seq=$(dd bs=1 count=10 2>/dev/null); stty sane; "
                   @"printf '\\033[?1006l\\033[?1000l'; "
                   @"[ \"$seq\" = \"$(printf '\\033[<64;5;3M')\" ] && echo \"$token-wheel-ok\"\r"];
    waitForOutput(a, @"WORKING-mouse");
    CHECK([[info(sid, host, YES) objectForKey:@"mouse"] boolValue]);
    [a sendMouseMoveRow:2 col:4 modifiers:VTERM_MOD_NONE];
    [a sendMouseButton:4 pressed:YES modifiers:VTERM_MOD_NONE];
    [a sendMouseButton:4 pressed:NO modifiers:VTERM_MOD_NONE];
    waitForOutput(a, @"WORKING-wheel-ok");
    CHECK(![[info(sid, host, YES) objectForKey:@"mouse"] boolValue]);
    // Ctrl+B must reach readline, and Ctrl+C must interrupt the child.
    [a writeString:@"echo $token-24\0023\r"];
    waitForOutput(a, @"WORKING-234");
    [a writeString:@"sleep 20\r"];
    usleep(200000);
    [a writeString:@"\003"];
    usleep(100000);
    [a writeString:@"echo $token-interrupted\r"];
    waitForOutput(a, @"WORKING-interrupted");
    [a writeString:@"seq 40; sleep 1; echo \"$token-456\"\r"];
    waitForOutput(a, @"39\n40");
    // Simulate an abrupt loss of the outer client during the command.
    kill([a childPid], SIGKILL);
    [a stop];
    NSDictionary *detached = info(sid, host, NO);
    CHECK([[detached objectForKey:@"detached"] longLongValue] > 0);
    CHECK([[LTSessionStore historyForSession:sid host:host] containsString:@"WORKING-123"]);
    CHECK([LTSessionStore clearHistoryForSession:sid host:host]);
    CHECK([[LTSessionStore historyForSession:sid host:host] isEqual:@""]);
    LTSession *b = connectSession(sid, host, nil, NO);
    waitForOutput(b, @"WORKING-456");
    CHECK([[info(sid, host, YES) objectForKey:@"pid"] intValue] == pid);
    [b writeString:@"printf '%s-789\\n' \"$token\"\r"];
    waitForOutput(b, @"WORKING-789");
    if (!host) {
        // A later client uses its own cwd and receives the current desktop
        // environment even when its sibling's server was started elsewhere.
        setenv("WAYLAND_DISPLAY", "test-new-socket", 1);
        setenv("SHELL", "/bin/sh", 1);
        NSString *sid2 = [[NSUUID UUID] UUIDString];
        LTSession *c = connectSession(sid2, nil, @"/tmp", YES);
        usleep(300000);
        [c writeString:@"echo $WAYLAND_DISPLAY:$PWD:$SHELL\r"];
        waitForOutput(c, @"test-new-socket:/tmp:/bin/sh");
        [c stop];
        NSDictionary *first = info(sid2, nil, NO);
        [b stop];
        NSDictionary *last = info(sid, nil, NO);
        CHECK([[first objectForKey:@"detached"] compare:[last objectForKey:@"detached"]] == NSOrderedAscending);
        // Close the one used last and then the other, each time in the other
        // order: the time belongs to the one that was closed.
        for (int i = 0; i < 6; i++) {
            NSString *kept = i % 2 ? sid2 : sid, *used = i % 2 ? sid : sid2;
            LTSession *one = connectSession(kept, nil, nil, NO);
            info(kept, nil, YES);
            LTSession *two = connectSession(used, nil, nil, NO);
            info(used, nil, YES);
            [two writeString:@"\r"];
            [two stop];
            info(used, nil, NO);
            [one stop];
            CHECK([[info(kept, nil, NO) objectForKey:@"detached"]
                compare:[info(used, nil, NO) objectForKey:@"detached"]] == NSOrderedDescending);
        }
        CHECK([LTSessionStore endSession:sid2 host:nil]);
    } else {
        [b stop];
        info(sid, host, NO);
    }
    CHECK([LTSessionStore endDetachedSession:sid host:host]);
    CHECK([[LTSessionStore sessionsForHost:host error:NULL] count] == 0);
    fprintf(stdout, "Persistent Terminal tests passed (%s)\n", host ? "SSH" : "local");
    [pool release];
    return 0;
}
