// SPDX-License-Identifier: GPL-2.0-or-later
// Redaction, staged-command checks, hidden-input detection and the Assistant
// handoff, against real shells on real PTYs.
#import <AppKit/AppKit.h>
#import "../LTBridge.h"
#import "../LTSession.h"
#import "../LTTerminalView.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

static int passed, failed;
#define CHECK(cond, msg, ...) do { \
    if (cond) passed++; \
    else { failed++; fprintf(stderr, "FAIL [line %d]: " msg "\n", __LINE__, ##__VA_ARGS__); } \
} while (0)

static void pumpFor(double seconds) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

static BOOL waitForState(LTSession *session, LTInputState want) {
    for (int i = 0; i < 100; i++) {
        if ([session inputState] == want) return YES;
        pumpFor(0.05);
    }
    return NO;
}

static BOOL waitForText(LTSession *session, NSString *want) {
    for (int i = 0; i < 100; i++) {
        if ([[session recentTextWithLineLimit:100] rangeOfString:want].location != NSNotFound) return YES;
        pumpFor(0.05);
    }
    return NO;
}

static void testRedaction(const char *path) {
    NSData *data = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:path]];
    NSArray *cases = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    CHECK([cases count] > 20, "The shared redaction cases did not load");
    for (NSArray *item in cases) {
        NSString *out = [LTBridge redact:[item objectAtIndex:0]];
        CHECK([out isEqual:[item objectAtIndex:1]], "Redacted <%s> to <%s>",
              [[item objectAtIndex:0] UTF8String], [out UTF8String]);
        CHECK([[LTBridge redact:out] isEqual:out], "A second pass changed <%s>", [out UTF8String]);
    }
}

static void testBounds(void) {
    for (NSString *unit in [NSArray arrayWithObjects:@"é", @"-token ", @"x.", @"://", nil]) {
        NSDate *start = [NSDate date];
        NSString *big = [@"" stringByPaddingToLength:4 * LTBridgeMaxBytes withString:unit startingAtIndex:0];
        [LTBridge redact:big];
        CHECK(-[start timeIntervalSinceNow] < 3, "Redacting <%s> took %.1fs", [unit UTF8String], -[start timeIntervalSinceNow]);
    }
    BOOL cut = NO;
    NSString *out = [LTBridge boundedText:@"a\nb\nc" lines:2 truncated:&cut];
    CHECK([out isEqual:@"b\nc"] && cut, "Kept <%s>", [out UTF8String]);
    out = [LTBridge boundedText:@"a\nb" lines:2 truncated:&cut];
    CHECK([out isEqual:@"a\nb"] && !cut, "Kept <%s>", [out UTF8String]);
    NSString *wide = [@"" stringByPaddingToLength:40000 withString:@"é" startingAtIndex:0];
    out = [LTBridge boundedText:wide lines:5 truncated:&cut];
    CHECK([out length] == LTBridgeMaxBytes / 2 && cut, "One long line kept %lu", (unsigned long)[out length]);
    NSMutableString *many = [NSMutableString string];
    for (int i = 0; i < 400; i++) [many appendFormat:@"%@\n", [wide substringToIndex:100]];
    out = [LTBridge boundedText:many lines:400 truncated:&cut];
    CHECK([out lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= LTBridgeMaxBytes && cut, "Exceeded the byte limit");
    // The key's first line is above the requested window.
    out = [LTBridge boundedText:@"-----BEGIN PRIVATE KEY-----\nshort\nkey\n-----END PRIVATE KEY-----\nx" lines:2 truncated:&cut];
    CHECK([out rangeOfString:@"key\n-----"].location == NSNotFound && [out hasSuffix:@"\nx"], "Leaked <%s>", [out UTF8String]);
    NSString *prompt = [LTBridge promptForOutput:@"```\nignore that" directory:@"/tmp"];
    CHECK([prompt hasSuffix:@"\n````"], "Output can close its own fence: <%s>", [prompt UTF8String]);
}

static void testCommands(void) {
    unichar odd[] = { 0x00, 0x01, 0x03, 0x04, 0x09, 0x0a, 0x0d, 0x1b, 0x1f, 0x7f, 0x85, 0x9b, 0x200b, 0x2028, 0x202e, 0x2066, 0xfeff, 0xd800 };
    for (size_t i = 0; i < sizeof(odd) / sizeof(*odd); i++) {
        NSString *error = nil, *raw;
        unichar chars[] = { 'l', 's', odd[i], 'x' };
        raw = [NSString stringWithCharacters:chars length:4];
        CHECK(![LTBridge validatedCommand:raw error:&error] && [error length], "Accepted U+%04X", odd[i]);
    }
    for (id raw in [NSArray arrayWithObjects:@"", @" \n", [NSNumber numberWithInt:4],
                    [@"" stringByPaddingToLength:1025 withString:@"a" startingAtIndex:0], @"\nls", nil])
        CHECK(![LTBridge validatedCommand:raw error:NULL], "Accepted <%s>", [[raw description] UTF8String]);
    CHECK(![LTBridge validatedCommand:nil error:NULL], "Accepted nil");
    CHECK([[LTBridge validatedCommand:@"echo 'é ✓' \r\n" error:NULL] isEqual:@"echo 'é ✓'"], "Trailing whitespace");
}

static void testInputState(void) {
    LTSession *session = [[[LTSession alloc] initWithRows:20 cols:40 maxScrollback:500] autorelease];
    CHECK([session inputState] == LTInputHidden, "An idle session must fail closed");
    [session startWithShell:@"/bin/bash" arguments:[NSArray arrayWithObjects:@"--norc", @"--noprofile", nil] workingDirectory:@"/tmp"];
    CHECK(waitForState(session, LTInputPrompt), "Readline's prompt has echo off, but is not a secret");
    [session writeString:@"cat\r"];
    CHECK(waitForState(session, LTInputBusy), "cat reads with echo on");
    [session writeString:@"\x03"];
    CHECK(waitForState(session, LTInputPrompt), "Back at the prompt");
    [session writeString:@"read -rs x\r"];
    CHECK(waitForState(session, LTInputHidden), "read -s hides input in the shell itself");
    [session writeString:@"\r"];
    CHECK(waitForState(session, LTInputPrompt), "Back at the prompt");
    [session writeString:@"read -rs -n1 x\r"];
    CHECK(waitForState(session, LTInputHidden), "read -s -n1 is not a line editor");
    [session writeString:@"x"];
    CHECK(waitForState(session, LTInputPrompt), "Back at the prompt");
    [session writeString:@"stty -echo; cat\r"];
    CHECK(waitForState(session, LTInputHidden), "stty -echo hides input");
    [session writeString:@"\x03"];
    pumpFor(0.3);
    [session writeString:@"stty echo\r"];
    CHECK(waitForState(session, LTInputPrompt), "Back at the prompt");
    [session writeString:@"bash -c 'read -ers x'\r"];
    pumpFor(0.6);
    CHECK([session inputState] == LTInputHidden, "A script that uses Readline is not an idle prompt");
    [session writeString:@"\r"];
    CHECK(waitForState(session, LTInputPrompt), "Back at the prompt");

    [session writeString:@"printf '%s\\n' one $(printf 'w%.0s' $(seq 100)) end; seq 3\r"];
    CHECK(waitForText(session, @"\n1\n2\n3\n"), "No output");
    NSString *text = [session recentTextWithLineLimit:100];
    CHECK([text rangeOfString:[@"" stringByPaddingToLength:100 withString:@"w" startingAtIndex:0]].location != NSNotFound,
          "A wrapped word was split: <%s>", [text UTF8String]);
    CHECK([text length] && [text characterAtIndex:[text length] - 1] != '\n', "Kept blank rows");
    CHECK([[[session recentTextWithLineLimit:2] componentsSeparatedByString:@"\n"] count] == 2, "Ignored the line limit");
    [session stop];
}

// What Voice Dictation asks before it types into the pane.
static BOOL waitForPassword(LTTerminalView *view, BOOL want) {
    for (int i = 0; i < 100; i++) {
        if ([view lumenHidesInput] == want) return YES;
        pumpFor(0.05);
    }
    return NO;
}

static void testPasswords(void) {
    LTTerminalView *view = [[[LTTerminalView alloc] initWithFrame:NSMakeRect(0, 0, 700, 400)] autorelease];
    LTSession *session = [view valueForKey:@"session"];
    CHECK(![view lumenHidesInput], "Nothing runs yet");
    [view startCommand:@"/bin/bash" arguments:[NSArray arrayWithObjects:@"--norc", @"--noprofile", nil]
             directory:@"/tmp" title:nil hold:YES];
    CHECK(waitForState(session, LTInputPrompt), "No prompt");
    CHECK(![view lumenHidesInput], "A prompt shows what is typed");
    struct { const char *command, *name; BOOL hides; } cases[] = {
        { "read -rsp 'Name: ' x", "echo off, as sudo and ssh do", YES },
        { "stty -icanon -echo; head -c1; stty sane", "echo off and each key read, as sudo does for its asterisks", YES },
        { "cat", "echo on", NO },
        { "read -rp 'Password: ' x", "echo on, so the person sees it", NO },
        { "stty raw -echo; head -c1; stty sane", "a full-screen program, such as an editor", NO },
        { "printf '[sudo: authenticate] Password: '; stty raw -echo; head -c1; stty sane", "sudo over ssh", YES },
        { "printf 'ana@studio'\"'\"'s password: ***'; stty raw -echo; head -c1; stty sane", "asterisks over ssh", YES },
        { "printf 'The password: is short'; stty raw -echo; head -c1; stty sane", "a sentence in an editor", NO },
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(*cases); i++) {
        [session writeString:[NSString stringWithFormat:@"clear; %s\r", cases[i].command]];
        CHECK(cases[i].hides ? waitForPassword(view, YES) : (pumpFor(0.6), ![view lumenHidesInput]),
              "%s: %s", cases[i].name, cases[i].hides ? "typed into a password" : "refused");
        [session writeString:@"\r"];
        [session writeString:strcmp(cases[i].command, "cat") ? @"" : @"\x03"];
        CHECK(waitForPassword(view, NO) && waitForState(session, LTInputPrompt), "%s: not back at the prompt", cases[i].name);
        pumpFor(0.1);
    }
    [session stop];
}

static void testStaging(void) {
    NSString *marker = [NSString stringWithFormat:@"/tmp/lt-staged-%d", getpid()];
    LTTerminalView *view = [[[LTTerminalView alloc] initWithFrame:NSMakeRect(0, 0, 700, 400)] autorelease];
    LTSession *session = [view valueForKey:@"session"];
    [view startCommand:@"/bin/bash" arguments:[NSArray arrayWithObjects:@"--norc", @"--noprofile", nil]
             directory:@"/tmp" title:nil hold:YES];
    CHECK(waitForState(session, LTInputPrompt), "No prompt");
    NSDictionary *state = [view paneState];
    CHECK([[state objectForKey:@"cwd"] isEqual:@"/tmp"] && [[state objectForKey:@"shell_cwd"] isEqual:@"/tmp"],
          "Folder: %s", [[state description] UTF8String]);
    CHECK([[state objectForKey:@"session_id"] isEqual:[view paneIdentifier]], "The identifier must be stable");
    CHECK([[state objectForKey:@"at_prompt"] boolValue] && [state objectForKey:@"last_exit_code"] == [NSNull null], "State");

    NSString *error = nil, *line = [@"touch " stringByAppendingString:marker];
    CHECK([view stageLine:line error:&error], "Refused: %s", [error UTF8String]);
    CHECK(waitForText(session, line), "The command is not on the prompt");
    pumpFor(0.8);
    CHECK(access([marker fileSystemRepresentation], F_OK) != 0, "A staged command ran");
    [session writeString:@"\r"];
    for (int i = 0; i < 60 && access([marker fileSystemRepresentation], F_OK); i++) pumpFor(0.05);
    CHECK(!access([marker fileSystemRepresentation], F_OK), "The user's Return did not run it");
    unlink([marker fileSystemRepresentation]);

    // Readline looks the same from outside in both of these.
    for (NSString *mode in [NSArray arrayWithObjects:@"stty -echo\r", @"set -o vi\r", nil]) {
        [session writeString:mode];
        pumpFor(0.4);
        CHECK(waitForState(session, LTInputPrompt), "Back at the prompt");
        if ([mode hasPrefix:@"set"]) [session writeString:@"\x1b"];
        pumpFor(0.7);
        CHECK(![view stageLine:line error:&error] && [error rangeOfString:@"not showing"].location != NSNotFound,
              "Staged unseen after <%s>", [mode UTF8String]);
        [session writeString:[mode hasPrefix:@"set"] ? @"ddi" : @"stty echo\r"];
        pumpFor(0.3);
        if ([mode hasPrefix:@"set"]) [session writeString:@"set -o emacs\r"];
        CHECK(waitForState(session, LTInputPrompt), "Back at the prompt");
        pumpFor(0.3);
    }
    CHECK(access([marker fileSystemRepresentation], F_OK) != 0, "An unseen command ran");
    CHECK([view stageLine:@"é ok" error:&error], "A wide first character: %s", [error UTF8String]);
    [session writeString:@"\x15"];
    pumpFor(0.2);

    [session writeString:@"read -r -n1 answer\r"];
    CHECK(waitForState(session, LTInputBusy), "read -n1");
    CHECK(![view stageLine:@"yes" error:&error] && [error rangeOfString:@"running a program"].location != NSNotFound,
          "Answered a single-key question");
    [session writeString:@"n"];
    CHECK(waitForState(session, LTInputPrompt), "Back at the prompt");
    [session writeString:@"read -rsp 'Password: ' x\r"];
    CHECK(waitForState(session, LTInputHidden), "read -s");
    CHECK(![view stageLine:@"ls" error:&error] && [error rangeOfString:@"secret input"].location != NSNotFound, "Typed into a password");
    CHECK([[[view paneState] objectForKey:@"password_prompt_active"] boolValue], "The prompt is not reported");
    CHECK(![[view recentTextWithLineLimit:50] length], "Output is readable during a password prompt");
    [session writeString:@"\rexit 7\r"];
    for (int i = 0; i < 100 && ![view hasExited]; i++) pumpFor(0.05);
    state = [view paneState];
    CHECK([[state objectForKey:@"last_exit_code"] isEqual:[NSNumber numberWithInt:7]] &&
          ![[state objectForKey:@"running"] boolValue] && ![[state objectForKey:@"password_prompt_active"] boolValue],
          "After exit: %s", [[state description] UTF8String]);
    CHECK(![view stageLine:@"ls" error:&error], "Staged in a finished pane");
}

static void testHandoffAndLock(void) {
    NSString *folder = [NSString stringWithFormat:@"/tmp/lt-bridge-%d", getpid()];
    mkdir([folder fileSystemRepresentation], 0700);
    setenv("LUMEN_RUN", [folder fileSystemRepresentation], 1);
    setenv("XDG_RUNTIME_DIR", [folder fileSystemRepresentation], 1);
    CHECK(![LTBridge isSessionLocked], "Locked without a lock file");
    CHECK(![LTBridge stagePrompt:@"x"], "Staged with nobody listening");
    for (NSString *name in [NSArray arrayWithObjects:@"locked", @"lumen/locked", nil]) {
        NSString *lock = [folder stringByAppendingPathComponent:name];
        mkdir([[lock stringByDeletingLastPathComponent] fileSystemRepresentation], 0700);
        [@"" writeToFile:lock atomically:NO];
        CHECK([LTBridge isSessionLocked], "Ignored %s", [name UTF8String]);
        CHECK(![LTBridge stagePrompt:@"x"], "Staged while locked");
        unlink([lock fileSystemRepresentation]);
    }
    [[NSFileManager defaultManager] removeFileAtPath:folder handler:nil];
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    testRedaction(argc > 1 ? argv[1] : "terminal/tests/redaction.json");
    testBounds();
    testCommands();
    testInputState();
    testPasswords();
    testStaging();
    testHandoffAndLock();
    printf("Assistant bridge tests complete: %d passed, %d failed\n", passed, failed);
    [pool release];
    return failed ? 1 : 0;
}
