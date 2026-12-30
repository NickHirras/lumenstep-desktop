// SPDX-License-Identifier: LGPL-2.1-or-later
// TUI & terminal input conformance tests through the full stack:
// LTTerminalView -> LTSession (libvterm) -> tmux (LTSessionStore) -> inner PTY.
#import <AppKit/AppKit.h>
#import "../LTSession.h"
#import "../LTSessionStore.h"
#import "../LTTerminalView.h"
#import "../../kit/LumenForm.h"

@interface LMReview (TestApproval)
- (void)confirm:(id)sender;
- (void)selectSave:(id)sender;
@end
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static int gPass = 0;
static int gFail = 0;

#define LT_ASSERT(cond, fmt, ...) do { \
    if (cond) { gPass++; } \
    else { \
        gFail++; \
        fprintf(stderr, "FAIL [%s:%d]: " fmt "\n", __FILE__, __LINE__, ##__VA_ARGS__); \
    } \
} while (0)

static void pumpRunLoopMs(int ms) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:(ms / 1000.0)];
    [[NSRunLoop currentRunLoop] runUntilDate:until];
}

static BOOL waitForFileText(NSString *path, NSString *substr, int timeoutMs) {
    int elapsed = 0;
    while (elapsed < timeoutMs) {
        pumpRunLoopMs(30);
        elapsed += 30;
        NSString *s = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
        if (s && [s containsString:substr]) return YES;
    }
    return NO;
}

static BOOL waitForFileNonEmpty(NSString *path, int timeoutMs) {
    int elapsed = 0;
    while (elapsed < timeoutMs) {
        pumpRunLoopMs(30);
        elapsed += 30;
        NSData *d = [NSData dataWithContentsOfFile:path];
        if (d && [d length] > 0) return YES;
    }
    return NO;
}

static void sendKey(LTTerminalView *view, NSWindow *win, unichar uch, NSEventModifierFlags mods) {
    NSString *s = [NSString stringWithCharacters:&uch length:1];
    NSEvent *ev = [NSEvent keyEventWithType:NSKeyDown
                                   location:NSMakePoint(10, 10)
                              modifierFlags:mods
                                  timestamp:0
                               windowNumber:[win windowNumber]
                                    context:nil
                                 characters:s
                charactersIgnoringModifiers:s
                                  isARepeat:NO
                                    keyCode:0];
    [view keyDown:ev];
}

static void sendText(LTTerminalView *view, NSWindow *win, NSString *text) {
    for (NSUInteger i = 0; i < [text length]; i++) {
        sendKey(view, win, [text characterAtIndex:i], 0);
    }
}

static const char *hexBytes(NSData *d) {
    if (!d) return "(nil)";
    const unsigned char *b = (const unsigned char *)[d bytes];
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < [d length]; i++) {
        if (b[i] >= 0x20 && b[i] < 0x7f) [out appendFormat:@"%c", b[i]];
        else [out appendFormat:@"\\x%02x", b[i]];
    }
    return [out UTF8String];
}

static void writeHelperScript(NSString *scriptPath) {
    NSString *py =
        @"import os, sys, tty, termios, select, time\n"
        @"prefix = sys.argv[1].encode('latin1').decode('unicode_escape').encode('latin1')\n"
        @"suffix = sys.argv[2].encode('latin1').decode('unicode_escape').encode('latin1')\n"
        @"ready_file, out_file, wait_sec = sys.argv[3], sys.argv[4], float(sys.argv[5])\n"
        @"old = termios.tcgetattr(0)\n"
        @"tty.setraw(0)\n"
        @"try:\n"
        @"    if prefix: os.write(1, prefix)\n"
        @"    open(ready_file, 'w').write('READY')\n"
        @"    buf = b''\n"
        // The clock starts with the first byte, so a busy computer is not a failure.
        @"    end = time.time() + 20\n"
        @"    while time.time() < end:\n"
        @"        if select.select([0], [], [], 0.05)[0]:\n"
        @"            if not buf: end = time.time() + wait_sec\n"
        @"            buf += os.read(0, 256)\n"
        @"    if suffix: os.write(1, suffix)\n"
        @"finally:\n"
        @"    termios.tcsetattr(0, termios.TCSADRAIN, old)\n"
        @"open(out_file, 'wb').write(buf)\n";
    [py writeToFile:scriptPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

static void startRawReader(LTTerminalView *view, NSWindow *win, NSString *scriptPath,
                           NSString *prefixEsc, NSString *suffixEsc,
                           NSString *readyFile, NSString *outFile, double waitSec) {
    [[NSFileManager defaultManager] removeItemAtPath:readyFile error:NULL];
    [[NSFileManager defaultManager] removeItemAtPath:outFile error:NULL];
    NSString *cmd = [NSString stringWithFormat:@"python3 '%@' '%@' '%@' '%@' '%@' %.2f\r",
                     scriptPath, prefixEsc, suffixEsc, readyFile, outFile, waitSec];
    sendText(view, win, cmd);
    LT_ASSERT(waitForFileText(readyFile, @"READY", 15000), "Raw reader became ready (%s)", [readyFile UTF8String]);
    // Let tmux process any mode-change escape sequences before we send input.
    pumpRunLoopMs(450);
}

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [NSApplication sharedApplication];
    [LTTerminalView enablePersistentSessions];

    NSString *tmpDir = [NSString stringWithFormat:@"/tmp/lt-conf-%d", getpid()];
    [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *scriptPath = [tmpDir stringByAppendingPathComponent:@"read_raw.py"];
    writeHelperScript(scriptPath);
    NSString *readyFile = [tmpDir stringByAppendingPathComponent:@"ready"];
    NSString *outFile = [tmpDir stringByAppendingPathComponent:@"out"];

    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 800, 480)
                                                styleMask:NSTitledWindowMask | NSResizableWindowMask
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    LTTerminalView *view = [[LTTerminalView alloc] initWithFrame:NSMakeRect(0, 0, 800, 480)];
    [[win contentView] addSubview:view];
    [win makeFirstResponder:view];
    [win display];

    [view startShell];
    pumpRunLoopMs(700);
    NSString *sid = [[view sessionID] copy];
    LT_ASSERT(sid != nil, "Started tmux-backed persistent session");

    for (NSDictionary *info in [LTSessionStore sessionsForHost:nil error:NULL])
        if ([[info objectForKey:@"id"] isEqual:sid]) [view updateSessionInfo:info];
    LT_ASSERT([view foregroundCommandName] == nil, "Idle local shell reports no foreground command");

    // 1. Unmodified navigation & function keys through tmux
    printf("[Conformance] Unmodified navigation & function keys through tmux...\n");
    startRawReader(view, win, scriptPath, @"", @"", readyFile, outFile, 0.8);
    NSString *fgCmd = [view foregroundCommandName];
    LT_ASSERT([fgCmd length] > 0 && [fgCmd rangeOfString:@"python"].location != NSNotFound,
              "Active foreground job reports its command name, got: %s", [fgCmd UTF8String] ?: "(nil)");
    sendKey(view, win, NSUpArrowFunctionKey, 0);
    sendKey(view, win, NSDownArrowFunctionKey, 0);
    sendKey(view, win, NSRightArrowFunctionKey, 0);
    sendKey(view, win, NSLeftArrowFunctionKey, 0);
    sendKey(view, win, NSPageUpFunctionKey, 0);
    sendKey(view, win, NSPageDownFunctionKey, 0);
    sendKey(view, win, NSInsertFunctionKey, 0);
    sendKey(view, win, NSDeleteFunctionKey, 0);
    sendKey(view, win, NSF1FunctionKey, 0);
    sendKey(view, win, NSF5FunctionKey, 0);
    LT_ASSERT(waitForFileNonEmpty(outFile, 15000), "Received unmodified nav/fn keys");
    NSData *navData = [NSData dataWithContentsOfFile:outFile];
    NSString *navStr = [[[NSString alloc] initWithData:navData encoding:NSISOLatin1StringEncoding] autorelease];
    LT_ASSERT([navStr containsString:@"\x1b[A"] && [navStr containsString:@"\x1b[B"] &&
              [navStr containsString:@"\x1b[C"] && [navStr containsString:@"\x1b[D"],
              "Arrows reached inner PTY: %s", hexBytes(navData));
    LT_ASSERT([navStr containsString:@"\x1b[5~"] && [navStr containsString:@"\x1b[6~"],
              "PgUp/PgDn reached inner PTY: %s", hexBytes(navData));
    LT_ASSERT([navStr containsString:@"\x1b[2~"] && [navStr containsString:@"\x1b[3~"],
              "Insert/Delete reached inner PTY: %s", hexBytes(navData));
    LT_ASSERT([navStr containsString:@"\x1bOP"] && [navStr containsString:@"\x1b[15~"],
              "F1/F5 reached inner PTY: %s", hexBytes(navData));

    // A burst must be translated for the inner pane in either cursor mode.
    for (int application = 1; application >= 0; application--) {
        startRawReader(view, win, scriptPath, application ? @"\\x1b[?1h" : @"\\x1b[?1l",
                       @"\\x1b[?1l", readyFile, outFile, 0.8);
        for (int repeat = 0; repeat < 2; repeat++) {
            sendKey(view, win, NSLeftArrowFunctionKey, 0);
            sendKey(view, win, NSRightArrowFunctionKey, 0);
            sendKey(view, win, NSDownArrowFunctionKey, 0);
            sendKey(view, win, NSUpArrowFunctionKey, 0);
        }
        LT_ASSERT(waitForFileNonEmpty(outFile, 15000), "Received cursor burst");
        NSData *burst = [NSData dataWithContentsOfFile:outFile];
        NSString *four = application ? @"\033OD\033OC\033OB\033OA" : @"\033[D\033[C\033[B\033[A";
        LT_ASSERT([burst isEqual:[[four stringByAppendingString:four] dataUsingEncoding:NSASCIIStringEncoding]],
                  "Cursor mode %d, got %s", application, hexBytes(burst));
    }

    // 2. Modified keys on primary screen (Shift+Arrow, Ctrl+Arrow, Alt+Arrow, Alt+b, Ctrl+U)
    printf("[Conformance] Modified keys on primary screen (no selection)...\n");
    startRawReader(view, win, scriptPath, @"", @"", readyFile, outFile, 0.8);
    sendKey(view, win, NSUpArrowFunctionKey, NSShiftKeyMask);
    sendKey(view, win, NSDownArrowFunctionKey, NSShiftKeyMask);
    sendKey(view, win, NSLeftArrowFunctionKey, NSShiftKeyMask);
    sendKey(view, win, NSRightArrowFunctionKey, NSShiftKeyMask);
    sendKey(view, win, NSLeftArrowFunctionKey, NSControlKeyMask);
    sendKey(view, win, NSRightArrowFunctionKey, NSControlKeyMask);
    sendKey(view, win, 'b', NSAlternateKeyMask);
    sendKey(view, win, 'u', NSControlKeyMask);
    LT_ASSERT(waitForFileNonEmpty(outFile, 15000), "Received modified keys");
    NSData *modData = [NSData dataWithContentsOfFile:outFile];
    NSString *modStr = [[[NSString alloc] initWithData:modData encoding:NSISOLatin1StringEncoding] autorelease];
    LT_ASSERT([modStr containsString:@"\x1b[1;2A"] && [modStr containsString:@"\x1b[1;2B"] &&
              [modStr containsString:@"\x1b[1;2D"] && [modStr containsString:@"\x1b[1;2C"],
              "Shift+Arrows reached primary-screen PTY: %s", hexBytes(modData));
    LT_ASSERT([modStr containsString:@"\x1b[1;5D"] && [modStr containsString:@"\x1b[1;5C"],
              "Ctrl+Arrows reached PTY: %s", hexBytes(modData));
    LT_ASSERT([modStr containsString:@"\033b"] && [modStr containsString:@"\x15"],
              "Alt+b and Ctrl+U reached PTY: %s", hexBytes(modData));

    // 3. SGR Mouse reporting through tmux (clicks, drags, wheel, and Shift bypass)
    printf("[Conformance] SGR mouse reporting (1000/1002/1006) & Shift bypass through tmux...\n");
    startRawReader(view, win, scriptPath, @"\\x1b[?1049h\\x1b[?1000h\\x1b[?1002h\\x1b[?1006h",
                   @"\\x1b[?1006l\\x1b[?1002l\\x1b[?1000l\\x1b[?1049l",
                   readyFile, outFile, 1.0);
    NSPoint p1 = [view convertPoint:NSMakePoint(40, 40) toView:nil];
    NSPoint p2 = [view convertPoint:NSMakePoint(90, 40) toView:nil];
    NSEvent *md = [NSEvent mouseEventWithType:NSLeftMouseDown location:p1 modifierFlags:0
        timestamp:0 windowNumber:[win windowNumber] context:nil eventNumber:1 clickCount:1 pressure:1.0];
    NSEvent *mg = [NSEvent mouseEventWithType:NSLeftMouseDragged location:p2 modifierFlags:0
        timestamp:0 windowNumber:[win windowNumber] context:nil eventNumber:2 clickCount:1 pressure:1.0];
    NSEvent *mu = [NSEvent mouseEventWithType:NSLeftMouseUp location:p2 modifierFlags:0
        timestamp:0 windowNumber:[win windowNumber] context:nil eventNumber:3 clickCount:1 pressure:1.0];
    NSEvent *rmd = [NSEvent mouseEventWithType:NSRightMouseDown location:p1 modifierFlags:0
        timestamp:0 windowNumber:[win windowNumber] context:nil eventNumber:4 clickCount:1 pressure:1.0];
    NSEvent *rmu = [NSEvent mouseEventWithType:NSRightMouseUp location:p1 modifierFlags:0
        timestamp:0 windowNumber:[win windowNumber] context:nil eventNumber:5 clickCount:1 pressure:1.0];
    [view selectAll:nil];
    LT_ASSERT([view lumenTouchTextRange].location != NSNotFound,
              "Local touch Select All is available while the TUI reports the mouse");
    [view lumenTouchTextTap:NSMakePoint(40, 40) count:1];
    LT_ASSERT([view lumenTouchTextRange].location == NSNotFound,
              "Local touch tap clears selection in a mouse-reporting TUI");
    [view mouseDown:md];
    [view mouseDragged:mg];
    [view mouseUp:mu];
    [view rightMouseDown:rmd];
    [view rightMouseUp:rmu];
    // Shift+drag must bypass mouse reporting and create a native selection.
    NSEvent *smd = [NSEvent mouseEventWithType:NSLeftMouseDown location:p1 modifierFlags:NSShiftKeyMask
        timestamp:0 windowNumber:[win windowNumber] context:nil eventNumber:6 clickCount:1 pressure:1.0];
    NSEvent *smg = [NSEvent mouseEventWithType:NSLeftMouseDragged location:p2 modifierFlags:NSShiftKeyMask
        timestamp:0 windowNumber:[win windowNumber] context:nil eventNumber:7 clickCount:1 pressure:1.0];
    NSEvent *smu = [NSEvent mouseEventWithType:NSLeftMouseUp location:p2 modifierFlags:NSShiftKeyMask
        timestamp:0 windowNumber:[win windowNumber] context:nil eventNumber:8 clickCount:1 pressure:1.0];
    [view mouseDown:smd];
    [view mouseDragged:smg];
    [view mouseUp:smu];
    LT_ASSERT([[view valueForKey:@"hasSelection"] boolValue],
              "Shift+drag bypasses TUI mouse reporting for native selection");
    sendKey(view, win, 27, 0); // Escape dismisses selection without leaking to app
    LT_ASSERT(waitForFileNonEmpty(outFile, 15000), "Received SGR mouse events");
    NSData *mouseData = [NSData dataWithContentsOfFile:outFile];
    NSString *mouseStr = [[[NSString alloc] initWithData:mouseData encoding:NSISOLatin1StringEncoding] autorelease];
    LT_ASSERT([mouseStr containsString:@"\x1b[<0;"] && [mouseStr containsString:@"\x1b[<32;"] &&
              [mouseStr containsString:@"m"],
              "Left press/drag/release reached TUI: %s", hexBytes(mouseData));
    LT_ASSERT([mouseStr containsString:@"\x1b[<2;"],
              "Right click reached TUI: %s", hexBytes(mouseData));

    LT_ASSERT([[mouseStr componentsSeparatedByString:@"\x1b[<0;"] count] == 3,
              "The physical left press and release are the only left-button reports: %s",
              hexBytes(mouseData));

    // 4. Alternate-screen pager without mouse reporting: Shift+PgUp/PgDn forwarded
    printf("[Conformance] Alternate-screen app without mouse reporting...\n");
    startRawReader(view, win, scriptPath, @"\\x1b[?1049h", @"\\x1b[?1049l", readyFile, outFile, 0.8);
    sendKey(view, win, NSPageUpFunctionKey, NSShiftKeyMask);
    sendKey(view, win, NSPageDownFunctionKey, NSShiftKeyMask);
    LT_ASSERT(waitForFileNonEmpty(outFile, 15000), "Received alt-screen Shift+PgUp/PgDn");
    NSData *altData = [NSData dataWithContentsOfFile:outFile];
    NSString *altStr = [[[NSString alloc] initWithData:altData encoding:NSISOLatin1StringEncoding] autorelease];
    LT_ASSERT([altStr containsString:@"\x1b[5;2~"] && [altStr containsString:@"\x1b[6;2~"],
              "Alt-screen received Shift+PgUp/PgDn: %s", hexBytes(altData));

    // 5. Bracketed paste (?2004h) through tmux
    printf("[Conformance] Bracketed paste (?2004h) through tmux...\n");
    startRawReader(view, win, scriptPath, @"\\x1b[?2004h", @"\\x1b[?2004l", readyFile, outFile, 0.8);
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:@"hello-paste" forType:NSStringPboardType];
    [view paste:nil];
    LT_ASSERT(waitForFileNonEmpty(outFile, 15000), "Received bracketed paste");
    NSData *pasteData = [NSData dataWithContentsOfFile:outFile];
    NSString *pasteStr = [[[NSString alloc] initWithData:pasteData encoding:NSISOLatin1StringEncoding] autorelease];
    LT_ASSERT([pasteStr isEqualToString:@"\x1b[200~hello-paste\x1b[201~"],
              "Bracketed paste wrapped cleanly: %s", hexBytes(pasteData));

    // Default: multiline + tab paste delivers directly through bracketed paste with no prompt.
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:LTConfirmMultilinePasteKey];
    startRawReader(view, win, scriptPath, @"\\x1b[?2004h", @"\\x1b[?2004l", readyFile, outFile, 0.8);
    [pb setString:@"direct1\ttab\ndirect2\n" forType:NSStringPboardType];
    [view paste:nil];
    LT_ASSERT([LMReview activeIn:win] == nil, "Default multiline paste requires no review sheet");
    LT_ASSERT(waitForFileNonEmpty(outFile, 15000), "Received direct multiline bracketed paste");
    NSString *directMulti = [NSString stringWithContentsOfFile:outFile encoding:NSUTF8StringEncoding error:NULL];
    LT_ASSERT([directMulti isEqual:@"\x1b[200~direct1\ttab\rdirect2\r\x1b[201~"],
              "Direct multiline paste wrapped cleanly with no added Return");

    // Opt-in Confirm Multiline Paste: Paste (selectSave:/Return) sends frozen payload once,
    // Always Paste (confirm:) sends payload and turns LTConfirmMultilinePaste back off.
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:LTConfirmMultilinePasteKey];
    startRawReader(view, win, scriptPath, @"\\x1b[?2004h", @"\\x1b[?2004l", readyFile, outFile, 1.4);
    [pb setString:@"one\ntwo\n" forType:NSStringPboardType];
    [view paste:nil];
    LMReview *review = [LMReview activeIn:win];
    LT_ASSERT(review != nil, "Opt-in multiline paste presents review");
    [pb setString:@"new clipboard" forType:NSStringPboardType];
    [review selectSave:nil];
    LT_ASSERT(waitForFileNonEmpty(outFile, 15000), "Received approved paste via Paste default");
    NSString *reviewed = [NSString stringWithContentsOfFile:outFile encoding:NSUTF8StringEncoding error:NULL];
    LT_ASSERT([reviewed isEqual:@"\x1b[200~one\rtwo\r\x1b[201~"], "Exactly the frozen payload with no added Return");
    LT_ASSERT([[NSUserDefaults standardUserDefaults] boolForKey:LTConfirmMultilinePasteKey],
              "One-shot Paste keeps Confirm Multiline Paste preference enabled");
    pumpRunLoopMs(200);
    LT_ASSERT([view foregroundCommandName] == nil, "Foreground command clears after job finishes");

    startRawReader(view, win, scriptPath, @"\\x1b[?2004h", @"\\x1b[?2004l", readyFile, outFile, 1.4);
    [pb setString:@"always1\nalways2\n" forType:NSStringPboardType];
    [view paste:nil];
    review = [LMReview activeIn:win];
    LT_ASSERT(review != nil, "Review shown before Always Paste dismissal");
    [review confirm:nil];
    LT_ASSERT(waitForFileNonEmpty(outFile, 15000), "Received paste via Always Paste");
    NSString *alwaysOut = [NSString stringWithContentsOfFile:outFile encoding:NSUTF8StringEncoding error:NULL];
    LT_ASSERT([alwaysOut isEqual:@"\x1b[200~always1\ralways2\r\x1b[201~"], "Always Paste delivers exact payload");
    LT_ASSERT(![[NSUserDefaults standardUserDefaults] boolForKey:LTConfirmMultilinePasteKey],
              "Always Paste permanently disables Confirm Multiline Paste");
    pumpRunLoopMs(200);

    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:LTConfirmMultilinePasteKey];
    [pb setString:@"do-not-send\n" forType:NSStringPboardType];
    [view paste:nil];
    review = [LMReview activeIn:win];
    LT_ASSERT(review != nil, "Review pending before target teardown");
    [view stopShell];
    [review selectSave:nil];
    LT_ASSERT([view hasExited] && ![view valueForKey:@"pendingPaste"], "Stale paste discarded");
    [[LMReview activeIn:win] cancel:nil];
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:LTConfirmMultilinePasteKey];
    [LTSessionStore endSession:sid host:nil];
    [sid release];
    [view release];
    [win release];
    [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:NULL];

    printf("TUI conformance tests complete: %d passed, %d failed\n", gPass, gFail);
    [pool release];
    return gFail == 0 ? 0 : 1;
}
