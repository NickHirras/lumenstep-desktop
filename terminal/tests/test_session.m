// SPDX-License-Identifier: LGPL-2.1-or-later
// Headless unit & integration tests for LTSession (PTY, libvterm, scrollback,
// resize, ANSI colors, Unicode, control keys, search, and child cleanup).
#import <Foundation/Foundation.h>
#import "../LTSession.h"

#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int gPassed = 0;
static int gFailed = 0;

#define LT_ASSERT(cond, msg, ...) do { \
    if (cond) { \
        gPassed++; \
    } else { \
        gFailed++; \
        fprintf(stderr, "FAIL [%s:%d]: " msg "\n", __FILE__, __LINE__, ##__VA_ARGS__); \
    } \
} while (0)

@interface TestDelegate : NSObject <LTSessionDelegate> {
@public
    int updateCount;
    int titleChangeCount;
    int exitCount;
    int bellCount;
    int clearScrollbackCount;
    int elevatedChangeCount;
    BOOL lastElevated;
    NSUInteger pushedLinesTotal;
    NSString *lastTitle;
    int lastExitStatus;
}
@end

@implementation TestDelegate
- (void)dealloc {
    [lastTitle release];
    [super dealloc];
}
- (void)terminalSessionDidUpdate:(LTSession *)session {
    (void)session;
    updateCount++;
}
- (void)terminalSession:(LTSession *)session didScrollbackPushLines:(NSUInteger)count {
    (void)session;
    pushedLinesTotal += count;
}
- (void)terminalSessionDidClearScrollback:(LTSession *)session {
    (void)session;
    clearScrollbackCount++;
}
- (void)terminalSession:(LTSession *)session didChangeTitle:(NSString *)title {
    (void)session;
    titleChangeCount++;
    [lastTitle release];
    lastTitle = [title copy];
}
- (void)terminalSessionDidBell:(LTSession *)session {
    (void)session;
    bellCount++;
}
- (void)terminalSessionDidExit:(LTSession *)session status:(int)status {
    (void)session;
    exitCount++;
    lastExitStatus = status;
}
- (void)terminalSession:(LTSession *)session didChangeElevated:(BOOL)elevated {
    (void)session;
    elevatedChangeCount++;
    lastElevated = elevated;
}
@end

static NSString *dumpAllText(LTSession *s) {
    NSUInteger total = [s totalVirtualRows];
    if (total == 0) return @"";
    return [s textFromVirtualRow:0 col:0 toVirtualRow:(total - 1) col:([s cols] - 1)];
}

static BOOL waitForText(LTSession *s, NSString *needle, int timeoutMs) {
    int elapsed = 0;
    while (elapsed < timeoutMs) {
        NSAutoreleasePool *p = [[NSAutoreleasePool alloc] init];
        [s pollIO];
        NSString *txt = dumpAllText(s);
        BOOL ok = ([txt rangeOfString:needle].location != NSNotFound);
        [p release];
        if (ok) return YES;
        usleep(10000);
        elapsed += 10;
    }
    return NO;
}

static BOOL waitForExit(LTSession *s, int timeoutMs) {
    int elapsed = 0;
    while (elapsed < timeoutMs) {
        NSAutoreleasePool *p = [[NSAutoreleasePool alloc] init];
        [s pollIO];
        BOOL done = [s hasExited];
        [p release];
        if (done) return YES;
        usleep(10000);
        elapsed += 10;
    }
    return NO;
}

static void testColorsAndAttributes(void) {
    printf("[Test] ANSI 16/256/TrueColor & attributes...\n");
    LTSession *s = [[LTSession alloc] initWithRows:10 cols:60 maxScrollback:200];

    const char *seq =
        "\x1b[31mR"                           // col 0: ANSI red (palette 1: #ED5B68)
        "\x1b[1;3;4;7;38;5;46mG"              // col 1: bold+italic+underline+reverse + 256-color 46 (#00FF00)
        "\x1b[0;38;2;12;134;245;48;2;40;50;60mT" // col 2: TrueColor fg + TrueColor bg
        "\x1b[0mD";                           // col 3: Default fg/bg
    [s feedOutputBytes:seq length:strlen(seq)];

    VTermScreenCell cell;
    [s getCellAtVirtualRow:0 col:0 outCell:&cell];
    LT_ASSERT(cell.chars[0] == 'R', "Expected 'R' at col 0");
    LT_ASSERT([s resolveColor:cell.fg isForeground:YES] == 0xED5B68, "Expected Classic ANSI red");

    [s getCellAtVirtualRow:0 col:1 outCell:&cell];
    LT_ASSERT(cell.chars[0] == 'G', "Expected 'G' at col 1");
    LT_ASSERT(cell.attrs.bold == 1 && cell.attrs.italic == 1 &&
              cell.attrs.underline == VTERM_UNDERLINE_SINGLE && cell.attrs.reverse == 1,
              "Expected bold/italic/underline/reverse attrs on col 1");
    LT_ASSERT([s resolveColor:cell.fg isForeground:YES] == 0x00FF00, "Expected 256-color index 46");

    [s getCellAtVirtualRow:0 col:2 outCell:&cell];
    LT_ASSERT(cell.chars[0] == 'T', "Expected 'T' at col 2");
    LT_ASSERT([s resolveColor:cell.fg isForeground:YES] == 0x0C86F5, "Expected TrueColor foreground");
    LT_ASSERT([s resolveColor:cell.bg isForeground:NO] == 0x28323C, "Expected TrueColor background");

    [s getCellAtVirtualRow:0 col:3 outCell:&cell];
    LT_ASSERT([s resolveColor:cell.fg isForeground:YES] == 0xE6E9EF, "Expected default fg #E6E9EF");
    LT_ASSERT([s resolveColor:cell.bg isForeground:NO] == 0x141820, "Expected default bg #141820");

    [s release];
}

static void testFolioColors(void) {
    printf("[Test] Folio colors in history and both screens...\n");
    LTSession *s = [[LTSession alloc] initWithRows:2 cols:10 maxScrollback:10];
    const char primary[] = "D\033[31mA\033[38;5;46mX\033[38;2;237;91;104;48;2;20;24;32mT"
                           "\033[0m\r\nprimary\r\n\033[?1049h\033[HD";
    [s feedOutputBytes:primary length:sizeof(primary) - 1];
    LT_ASSERT([s isAltScreen] && [s scrollbackCount] == 0, "The alternate screen hides primary history");
    VTermPos cursor = [s cursorPos];

    NSMutableArray *ansi = [NSMutableArray array];
    for (unsigned i = 0; i < 16; i++) {
        [ansi addObject:[NSString stringWithFormat:@"#%06x", 0x465A70 + i]];
    }
    NSMutableDictionary *folio = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"#263240", @"foreground", @"#f2e9dc", @"background", @"#123f41", @"cursor",
        @"#A9E9E2", @"selection", @"#04252B", @"selectionText", ansi, @"ansi", nil];
    [s setFolioColors:folio];
    LTTerminalColors colors = [s terminalColors];
    LT_ASSERT(colors.fromFolio && colors.cursor == 0x123F41 && colors.selection == 0xA9E9E2 &&
              colors.selectionText == 0x04252B, "Expected the published palette roles");
    LT_ASSERT([s isAltScreen] && [s cursorPos].row == cursor.row && [s cursorPos].col == cursor.col,
              "Changing colors keeps the active screen and cursor position");

    VTermScreenCell cell;
    [s getCellAtVirtualRow:0 col:0 outCell:&cell];
    LT_ASSERT(cell.chars[0] == 'D' && cell.fg.rgb.red == 0x26 && cell.bg.rgb.red == 0xF2,
              "The libvterm alternate screen got the new default colors");
    [folio setObject:@"#253240" forKey:@"foreground"];
    [s setFolioColors:folio];
    [s getCellAtVirtualRow:0 col:0 outCell:&cell];
    LT_ASSERT(cell.fg.rgb.red == 0x25 && cell.bg.rgb.red == 0xF2, "The libvterm foreground can change alone");
    [folio setObject:@"#f3e9dc" forKey:@"background"];
    [s setFolioColors:folio];
    [s getCellAtVirtualRow:0 col:0 outCell:&cell];
    LT_ASSERT(cell.fg.rgb.red == 0x25 && cell.bg.rgb.red == 0xF3, "The libvterm background can change alone");
    const char primaryAgain[] = "\033[?1049l";
    [s feedOutputBytes:primaryAgain length:sizeof(primaryAgain) - 1];
    LT_ASSERT(![s isAltScreen] && [s scrollbackCount] == 1, "Palette change kept the primary screen and its history");
    [s getCellAtVirtualRow:1 col:0 outCell:&cell];
    LT_ASSERT(cell.chars[0] == 'p' && cell.fg.rgb.red == 0x25 && cell.bg.rgb.red == 0xF3,
              "The libvterm primary screen got the new default colors");
    [s getCellAtVirtualRow:0 col:0 outCell:&cell];
    LT_ASSERT(cell.chars[0] == 'D' && [s resolveColor:cell.fg isForeground:YES] == 0x253240 &&
              [s resolveColor:cell.bg isForeground:NO] == 0xF3E9DC, "Old defaults follow Folio");
    [s getCellAtVirtualRow:0 col:1 outCell:&cell];
    LT_ASSERT(cell.chars[0] == 'A' && [s resolveColor:cell.fg isForeground:YES] == 0x465A71,
              "Old ANSI indices follow Folio");
    [s getCellAtVirtualRow:0 col:2 outCell:&cell];
    LT_ASSERT(cell.chars[0] == 'X' && [s resolveColor:cell.fg isForeground:YES] == 0x00FF00,
              "The extended color table is stable");
    [s getCellAtVirtualRow:0 col:3 outCell:&cell];
    LT_ASSERT(cell.chars[0] == 'T' && [s resolveColor:cell.fg isForeground:YES] == 0xED5B68 &&
              [s resolveColor:cell.bg isForeground:NO] == 0x141820, "Literal RGB matching the old palette is preserved");

    [folio setObject:@"#112233x" forKey:@"selection"];
    [s setFolioColors:folio];
    LT_ASSERT(![s terminalColors].fromFolio && [s terminalColors].background == 0x141820,
              "A malformed record falls back as a whole");
    [s getCellAtVirtualRow:0 col:1 outCell:&cell];
    LT_ASSERT([s resolveColor:cell.fg isForeground:YES] == 0xED5B68, "Classic restores the ANSI table");
    [s setFolioColors:nil];
    LT_ASSERT(![s terminalColors].fromFolio && [s scrollbackCount] == 1,
              "A missing Folio keeps Classic and the old output");

    [s clearScrollback];
    const char reverse[] = "\033[?5h\033[HD\033[7mR\033[m";
    [s feedOutputBytes:reverse length:sizeof(reverse) - 1];
    [s getCellAtVirtualRow:0 col:0 outCell:&cell];
    LT_ASSERT([s isScreenReversed] && !cell.attrs.reverse, "Screen reverse is separate from the cell style");
    const char scrollReverse[] = "\r\n\r\n\033[?5l";
    [s feedOutputBytes:scrollReverse length:sizeof(scrollReverse) - 1];
    [s getCellAtVirtualRow:0 col:0 outCell:&cell];
    LT_ASSERT(![s isScreenReversed] && cell.chars[0] == 'D' && !cell.attrs.reverse,
              "History no longer appears reversed when the application resets screen reverse");
    [s getCellAtVirtualRow:0 col:1 outCell:&cell];
    LT_ASSERT(cell.chars[0] == 'R' && cell.attrs.reverse, "History keeps explicit SGR reverse");

    [s release];
}

static void testUnicodeAndWideChars(void) {
    printf("[Test] Unicode, wide CJK, box-drawing, and supplementary emoji...\n");
    LTSession *s = [[LTSession alloc] initWithRows:6 cols:40 maxScrollback:100];

    const char *utf8 = "caf\xC3\xA9 \xE6\x97\xA5\xE6\x9C\xAC\xE8\xAA\x9E \xE2\x94\x8C\xE2\x94\x80\xE2\x94\x90 \xF0\x9F\x9A\x80";
    [s feedOutputBytes:utf8 length:strlen(utf8)];

    VTermScreenCell cjk;
    [s getCellAtVirtualRow:0 col:5 outCell:&cjk];
    LT_ASSERT(cjk.chars[0] == 0x65E5 && cjk.width == 2,
              "Expected wide CJK U+65E5 width=2, got U+%X width=%d", cjk.chars[0], cjk.width);

    VTermScreenCell cont;
    [s getCellAtVirtualRow:0 col:6 outCell:&cont];
    LT_ASSERT(cont.width == 0 || cont.chars[0] == 0xFFFFFFFF,
              "Expected continuation cell at col 6, got chars[0]=0x%X width=%d",
              cont.chars[0], cont.width);

    NSString *extracted = [s textInVirtualRow:0 startCol:0 endCol:39 trimTrailing:YES];
    NSString *expected = [NSString stringWithUTF8String:utf8];
    LT_ASSERT([extracted isEqualToString:expected],
              "Expected extracted UTF-8 '%s', got '%s'",
              [expected UTF8String], [extracted UTF8String]);

    // Verify column-mapped find after wide characters
    NSUInteger mRow = 0;
    int mStart = -1, mEnd = -1;
    BOOL found = [s findText:@"\xE2\x94\x8C\xE2\x94\x80\xE2\x94\x90"
                   backwards:NO
              fromVirtualRow:0
                         col:0
                    matchRow:&mRow
                    startCol:&mStart
                      endCol:&mEnd];
    // "cafe " (5 cols) + 3 wide CJK chars (6 cols) + " " (1 col) = starts at col 12, ends col 14
    LT_ASSERT(found && mRow == 0 && mStart == 12 && mEnd == 14,
              "Expected box-drawing match at row 0 cols 12..14, got found=%d row=%lu %d..%d",
              found, (unsigned long)mRow, mStart, mEnd);

    // Powerline, Git, folder, supplementary Nerd Font icon, spinner, bar, border.
    const char *icons = "\r\n\ue0b0\ue725\uf07b\U000f07c0\u280f\u2588\u2502";
    [s feedOutputBytes:icons length:strlen(icons)];
    VTermPos cursor = [s cursorPos];
    LT_ASSERT(cursor.row == 1 && cursor.col == 7, "Expected seven icon cells, got row %d col %d",
              cursor.row, cursor.col);

    [s release];
}

static void testTitleScrollbackAndSearch(void) {
    printf("[Test] OSC title, scrollback ring buffer, clearScrollback, and find...\n");
    TestDelegate *del = [[TestDelegate alloc] init];
    LTSession *s = [[LTSession alloc] initWithRows:10 cols:40 maxScrollback:50];
    [s setDelegate:del];

    const char *osc = "\x1b]0;LumenStep Shell — Home\x07";
    [s feedOutputBytes:osc length:strlen(osc)];
    LT_ASSERT([[s terminalTitle] isEqualToString:@"LumenStep Shell — Home"],
              "Expected OSC title update, got '%s'", [[s terminalTitle] UTF8String]);
    LT_ASSERT(del->titleChangeCount == 1, "Expected 1 title change callback");

    // A file that is no text can open a title and never close it.
    char junk[4096];
    memset(junk, 'x', sizeof(junk));
    [s feedOutputBytes:"\x1b]0;" length:4];
    for (int n = 0; n < 500; n++) [s feedOutputBytes:junk length:sizeof(junk)];
    [s feedOutputBytes:"\x07" length:1];
    LT_ASSERT([[s terminalTitle] length] == 4096, "Title of %lu characters", (unsigned long)[[s terminalTitle] length]);

    // Emit 80 lines into 10-row screen with maxScrollback=50 -> ring wraps cleanly
    int i;
    for (i = 1; i <= 80; i++) {
        char buf[64];
        int n = snprintf(buf, sizeof(buf), "HIST_LINE_%03d %s\r\n",
                         i, (i == 35 || i == 75) ? "NEEDLE_TOKEN" : "payload");
        [s feedOutputBytes:buf length:(size_t)n];
    }

    LT_ASSERT([s scrollbackCount] == 50,
              "Expected scrollback capped at 50, got %lu", (unsigned long)[s scrollbackCount]);

    // Search backwards from bottom -> should hit line 75 first, then line 35
    NSUInteger total = [s totalVirtualRows];
    NSUInteger r1 = 0, r2 = 0;
    int sc1 = 0, ec1 = 0, sc2 = 0, ec2 = 0;
    NSRange pos;
    BOOL f1 = [s findText:@"needle_token" backwards:YES fromVirtualRow:(total - 1) col:39
                 matchRow:&r1 startCol:&sc1 endCol:&ec1 position:&pos];
    LT_ASSERT(NSEqualRanges(pos, NSMakeRange(2, 2)), "Expected 2 of 2");
    LT_ASSERT(f1, "Expected backward search to find first match");
    NSString *line1 = [s textInVirtualRow:r1 startCol:0 endCol:39 trimTrailing:YES];
    LT_ASSERT([line1 rangeOfString:@"HIST_LINE_075"].location != NSNotFound,
              "Expected match 1 on HIST_LINE_075, got '%s'", [line1 UTF8String]);

    BOOL f2 = [s findText:@"needle_token" backwards:YES fromVirtualRow:(r1 - 1) col:39
                 matchRow:&r2 startCol:&sc2 endCol:&ec2 position:&pos];
    LT_ASSERT(NSEqualRanges(pos, NSMakeRange(1, 2)), "Expected 1 of 2");
    LT_ASSERT(f2 && r2 < [s scrollbackCount],
              "Expected second match inside scrollback buffer (r2=%lu sb=%lu)",
              (unsigned long)r2, (unsigned long)[s scrollbackCount]);
    NSString *line2 = [s textInVirtualRow:r2 startCol:0 endCol:39 trimTrailing:YES];
    LT_ASSERT([line2 rangeOfString:@"HIST_LINE_035"].location != NSNotFound,
              "Expected match 2 on HIST_LINE_035, got '%s'", [line2 UTF8String]);

    // The empty part of a line takes no memory.
    LT_ASSERT([s scrollbackCellCount] < 50 * 32,
              "Blank cells are kept in the scrollback: %lu", (unsigned long)[s scrollbackCellCount]);

    [s clearScrollback];
    LT_ASSERT([s scrollbackCount] == 0, "Expected scrollbackCount == 0 after clearScrollback");
    LT_ASSERT(del->clearScrollbackCount == 1, "Expected clearScrollback delegate callback");

    [s setDelegate:nil];
    [s release];
    [del release];
}

static void testInteractiveShellResizeCtrlAndExit(void) {
    printf("[Test] Real interactive shell, resize (TIOCSWINSZ), Ctrl+C, paste, and exit...\n");
    TestDelegate *del = [[TestDelegate alloc] init];
    LTSession *s = [[LTSession alloc] initWithRows:24 cols:80 maxScrollback:500];
    [s setDelegate:del];

    BOOL ok = [s startDefaultShell];
    LT_ASSERT(ok && [s isRunning] && [s childPid] > 0, "Expected default shell to start");

    // 1. Run echo command
    [s writeString:@"echo SHELL_LIVE_OK_99\r"];
    LT_ASSERT(waitForText(s, @"SHELL_LIVE_OK_99", 4000),
              "Expected shell to echo SHELL_LIVE_OK_99");

    // 2. Resize and verify PTY winsize via `stty size`
    [s resizeToRows:32 cols:104 pixelWidth:832 pixelHeight:544];
    [s writeString:@"stty size\r"];
    LT_ASSERT(waitForText(s, @"32 104", 4000),
              "Expected PTY stty size to report '32 104'");

    // 3. Test Ctrl+C interrupts a long-running sleep promptly
    [s writeString:@"sleep 30; echo SHOULD_NOT_FINISH\r"];
    usleep(150000);
    [s pollIO];
    [s sendUnichar:'c' modifiers:VTERM_MOD_CTRL];
    usleep(150000);
    [s writeString:@"echo AFTER_CTRL_C_OK\r"];
    LT_ASSERT(waitForText(s, @"AFTER_CTRL_C_OK", 4000),
              "Expected Ctrl+C to interrupt sleep and return prompt");

    // 4. Test pasteText (including bracketed paste compatibility)
    [s pasteText:@"echo PASTED_ALPHA_77\n"];
    LT_ASSERT(waitForText(s, @"PASTED_ALPHA_77", 4000),
              "Expected pasted command to execute");

    // 5. Exit cleanly and verify exit delegate + zero zombie
    pid_t pid = [s childPid];
    [s writeString:@"exit 0\r"];
    LT_ASSERT(waitForExit(s, 4000), "Expected shell to exit cleanly");
    LT_ASSERT([s hasExited] && ![s isRunning], "Expected hasExited=YES isRunning=NO");
    LT_ASSERT(del->exitCount == 1, "Expected 1 exit notification, got %d", del->exitCount);
    LT_ASSERT(kill(pid, 0) == -1 && errno == ESRCH,
              "Expected exited shell pid %d to be fully reaped (no zombie)", (int)pid);

    [s setDelegate:nil];
    [s release];
    [del release];
}

static void testStubbornChildCleanup(void) {
    printf("[Test] Stubborn child process cleanup (SIGHUP-ignoring process)...\n");
    LTSession *s = [[LTSession alloc] initWithRows:24 cols:80 maxScrollback:100];

    NSArray *args = [NSArray arrayWithObjects:@"-c", @"trap '' HUP; echo STUBBORN_READY; sleep 60", nil];
    BOOL ok = [s startWithShell:@"/bin/sh" arguments:args workingDirectory:@"/tmp"];
    LT_ASSERT(ok && [s isRunning], "Expected stubborn child shell to start");
    LT_ASSERT(waitForText(s, @"STUBBORN_READY", 3000), "Expected stubborn child to become ready");

    pid_t pid = [s childPid];
    LT_ASSERT(pid > 0 && kill(pid, 0) == 0, "Expected child pid %d alive before stop", (int)pid);

    [s stop];
    LT_ASSERT(![s isRunning] && [s hasExited], "Expected stopped session to report hasExited=YES");
    LT_ASSERT(kill(pid, 0) == -1 && errno == ESRCH,
              "Expected stubborn child pid %d to be terminated & reaped (no zombie)", (int)pid);

    [s release];
}

static void testElevatedPrivilegeDetection(void) {
    printf("[Test] Elevated privilege detection (/proc status parser & live PTY)...\n");

    // 1. Pure parser unit tests
    LT_ASSERT(![LTSession isProcStatusElevated:@"Name:\tbash\nUid:\t1000\t1000\t1000\t1000\n"
                                       exePath:@"/usr/bin/bash"],
              "Normal UID 1000 process must not be elevated");
    LT_ASSERT([LTSession isProcStatusElevated:@"Name:\tsudo\nUid:\t1000\t0\t0\t0\n"
                                      exePath:nil],
              "Setuid-root process (euid=0) must be elevated");
    LT_ASSERT([LTSession isProcStatusElevated:@"Name:\tbash\nUid:\t0\t0\t0\t0\n"
                                      exePath:nil],
              "Root shell (uid=0) must be elevated");
    LT_ASSERT([LTSession isProcStatusElevated:@"Name:\tsudo\nUid:\t1000\t1000\t0\t1000\n"
                                      exePath:nil],
              "Saved setuid-root (suid=0) must be elevated");
    LT_ASSERT([LTSession isProcStatusElevated:@"Name:\ttool\nUid:\t1000\t1000\t1000\t0\n"
                                      exePath:nil],
              "Filesystem uid=0 must be elevated");
    LT_ASSERT([LTSession isProcStatusElevated:@"Name:\trun0\nUid:\t1000\t1000\t1000\t1000\n"
                                      exePath:@"/usr/bin/systemd-run"],
              "run0 backed by /usr/bin/systemd-run must be elevated");
    LT_ASSERT([LTSession isProcStatusElevated:@"Name:\trun0\nUid:\t1000\t1000\t1000\t1000\n"
                                      exePath:@"/usr/bin/systemd-run (deleted)"],
              "run0 backed by upgraded systemd-run (deleted) must be elevated");
    LT_ASSERT(![LTSession isProcStatusElevated:@"Name:\trun0\nUid:\t1000\t1000\t1000\t1000\n"
                                       exePath:@"/usr/local/bin/run0"],
              "Arbitrary binary named run0 must not be elevated");
    LT_ASSERT(![LTSession isProcStatusElevated:@"Name:\trun0\nUid:\t1000\t1000\t1000\t1000\n"
                                       exePath:nil],
              "run0 without verified systemd-run exe must not be elevated");
    LT_ASSERT(![LTSession isProcStatusElevated:@"Name:\tsh\nUid:\tfoo\t0abc\t1000\t1000\n"
                                       exePath:nil],
              "Malformed Uid line must not falsely report elevated");
    LT_ASSERT(![LTSession isProcStatusElevated:@"" exePath:nil],
              "Empty status must not report elevated");

    // 2. Live PTY session test
    if (geteuid() == 0) {
        // Container root: root shell is elevated, clears to NO on exit.
        TestDelegate *del = [[TestDelegate alloc] init];
        LTSession *rootSess = [[LTSession alloc] initWithRows:24 cols:80 maxScrollback:100];
        [rootSess setDelegate:del];
        LT_ASSERT(![rootSess isElevated], "Unstarted session must not be elevated");
        LT_ASSERT([rootSess startWithShell:@"/bin/sh" arguments:nil workingDirectory:@"/tmp"],
                  "Expected root /bin/sh to start");
        // Quotes split each marker so the PTY echo of the command cannot match it.
        [rootSess writeString:@"echo ROOT''_READY\r"];
        LT_ASSERT(waitForText(rootSess, @"ROOT_READY", 3000), "Expected root shell ready");
        [rootSess pollIO];
        LT_ASSERT([rootSess isElevated], "Expected root shell session to report isElevated=YES");
        LT_ASSERT(del->elevatedChangeCount >= 1 && del->lastElevated == YES,
                  "Expected delegate notification for elevated=YES");

        [rootSess writeString:@"exit 0\r"];
        LT_ASSERT(waitForExit(rootSess, 3000), "Expected root shell to exit");
        LT_ASSERT(![rootSess isElevated], "Expected exited root session to report isElevated=NO");
        LT_ASSERT(del->lastElevated == NO, "Expected delegate notification for elevated=NO on exit");
        [rootSess setDelegate:nil];
        [rootSess release];
        [del release];

        // Drop privileges with setpriv to verify a live non-root PTY session reports NO,
        // and verify live YES -> NO -> YES foreground privilege transitions in interactive bash.
        if (access("/usr/bin/setpriv", X_OK) == 0) {
            LTSession *userSess = [[LTSession alloc] initWithRows:24 cols:80 maxScrollback:100];
            NSArray *args = [NSArray arrayWithObjects:
                @"--reuid=1000", @"--regid=1000", @"--clear-groups", @"/bin/sh", nil];
            LT_ASSERT([userSess startWithShell:@"/usr/bin/setpriv"
                                     arguments:args
                              workingDirectory:@"/tmp"],
                      "Expected setpriv non-root shell to start");
            [userSess writeString:@"echo USER_SHELL''_READY\r"];
            LT_ASSERT(waitForText(userSess, @"USER_SHELL_READY", 3000),
                      "Expected non-root shell ready");
            [userSess pollIO];
            LT_ASSERT(![userSess isElevated],
                      "Expected non-root UID 1000 PTY session to report isElevated=NO");
            [userSess stop];
            [userSess release];

            TestDelegate *tDel = [[TestDelegate alloc] init];
            LTSession *transSess = [[LTSession alloc] initWithRows:24 cols:80 maxScrollback:100];
            [transSess setDelegate:tDel];
            NSArray *bashArgs = [NSArray arrayWithObjects:@"--norc", @"--noprofile", @"-i", nil];
            LT_ASSERT([transSess startWithShell:@"/bin/bash"
                                      arguments:bashArgs
                               workingDirectory:@"/tmp"],
                      "Expected interactive root bash to start");
            [transSess writeString:@"echo TRANS''_READY\r"];
            LT_ASSERT(waitForText(transSess, @"TRANS_READY", 3000),
                      "Expected interactive root bash ready");
            [transSess pollIO];
            LT_ASSERT([transSess isElevated], "Expected root bash prompt to report isElevated=YES");

            // Run a foreground non-root job -> foreground pgrp drops to UID 1000 -> isElevated=NO
            [transSess writeString:@"setpriv --reuid=1000 --regid=1000 --clear-groups sh -c 'echo CHILD\"\"_1000; sleep 10'\r"];
            LT_ASSERT(waitForText(transSess, @"CHILD_1000", 3000),
                      "Expected non-root foreground child to start");
            [transSess pollIO];
            LT_ASSERT(![transSess isElevated],
                      "Expected foreground UID 1000 job in root bash to report isElevated=NO");
            LT_ASSERT(tDel->lastElevated == NO,
                      "Expected delegate callback transitioning to elevated=NO");

            // Interrupt with Ctrl+C -> foreground returns to root bash -> isElevated=YES
            [transSess sendUnichar:'c' modifiers:VTERM_MOD_CTRL];
            usleep(150000);
            [transSess writeString:@"echo BACK''_TO_ROOT\r"];
            LT_ASSERT(waitForText(transSess, @"BACK_TO_ROOT", 3000),
                      "Expected prompt to return to root bash after Ctrl+C");
            [transSess pollIO];
            LT_ASSERT([transSess isElevated],
                      "Expected returning to root bash prompt to report isElevated=YES");
            LT_ASSERT(tDel->lastElevated == YES,
                      "Expected delegate callback transitioning back to elevated=YES");

            [transSess stop];
            [transSess setDelegate:nil];
            [transSess release];
            [tDel release];
        }
    } else {
        // Non-root user: normal shell & normal foreground commands must report isElevated=NO.
        TestDelegate *del = [[TestDelegate alloc] init];
        LTSession *userSess = [[LTSession alloc] initWithRows:24 cols:80 maxScrollback:100];
        [userSess setDelegate:del];
        LT_ASSERT([userSess startWithShell:@"/bin/sh" arguments:nil workingDirectory:@"/tmp"],
                  "Expected non-root /bin/sh to start");
        [userSess writeString:@"echo NONROOT''_READY\r"];
        LT_ASSERT(waitForText(userSess, @"NONROOT_READY", 3000), "Expected non-root shell ready");
        [userSess pollIO];
        LT_ASSERT(![userSess isElevated], "Expected non-root shell to report isElevated=NO");
        LT_ASSERT(del->elevatedChangeCount == 0, "Expected 0 elevated transitions for normal shell");
        [userSess stop];
        LT_ASSERT(![userSess isElevated], "Expected stopped session to report isElevated=NO");
        [userSess setDelegate:nil];
        [userSess release];
        [del release];
    }
}

static void testWebURLs(void) {
    LTSession *s = [[LTSession alloc] initWithRows:4 cols:32 maxScrollback:20];
    const char *output = "界 (https://example.org/a_(b)?x=1&y=2#part).\r\n"
                         "file:///tmp/test http://host:80\r\n"
                         "next\r\nlast\r\n";
    [s feedOutputBytes:output length:strlen(output)];
    NSString *expected = @"https://example.org/a_(b)?x=1&y=2#part";
    LT_ASSERT([[s webURLAtVirtualRow:0 col:4] isEqual:expected], "URL after wide glyph in scrollback");
    LT_ASSERT([[s webURLAtVirtualRow:1 col:2] isEqual:expected], "Wrapped URL with query and fragment");
    LT_ASSERT(![s webURLAtVirtualRow:0 col:3], "Opening delimiter outside URL");
    LT_ASSERT(![s webURLAtVirtualRow:1 col:10], "Closing delimiter outside URL");
    LT_ASSERT(![s webURLAtVirtualRow:2 col:4], "Ignore non-web schemes");
    LT_ASSERT([[s webURLAtVirtualRow:2 col:20] isEqual:@"http://host:80"], "Respect hard newline");
    [s release];
}

static NSString *urlAt(const char *output, NSUInteger row, int col) {
    LTSession *s = [[[LTSession alloc] initWithRows:8 cols:20 maxScrollback:20] autorelease];
    [s feedOutputBytes:output length:strlen(output)];
    return [s webURLAtVirtualRow:row col:col];
}

// Rows a program or tmux breaks itself carry no wrap.
static void testWebURLsBrokenByPrograms(void) {
    printf("[Test] URLs broken over rows by the program...\n");
    NSString *whole = @"https://example.org/auth?type=code&x=1&state=ab-c";
    const char *moved = "\x1b[2;1H\x1b[4;34mhttps://example.org/\x1b[3;1Hauth?type=code&x=1&s\x1b[4;1Htate=ab-c\x1b[m";
    const char *newlines = "https://example.org/\r\nauth?type=code&x=1&s\r\ntate=ab-c to sign in\r\n";
    for (NSUInteger row = 0; row < 3; row++) {
        LT_ASSERT([urlAt(moved, row + 1, 3) isEqual:whole], "Row %d of a URL placed with cursor moves", (int)row);
        LT_ASSERT([urlAt(newlines, row, 3) isEqual:whole], "Row %d of a URL broken with newlines", (int)row);
    }
    LT_ASSERT(!urlAt(newlines, 2, 12), "Words after the URL are outside it");

    // The same rows, scrolled out of the screen.
    LTSession *s = [[LTSession alloc] initWithRows:2 cols:20 maxScrollback:20];
    [s feedOutputBytes:newlines length:strlen(newlines)];
    [s feedOutputBytes:"a\r\nb\r\nc" length:7];
    LT_ASSERT([[s webURLAtVirtualRow:1 col:3] isEqual:whole], "Broken URL in scrollback");
    [s release];

    NSString *full = @"https://example.org/";
    LT_ASSERT([urlAt("https://example.org/\r\nhttps://example.com/\r\n", 0, 3) isEqual:full], "Another URL below");
    LT_ASSERT([urlAt("https://example.org/\r\nhttps://example.com/\r\n", 1, 3) isEqual:@"https://example.com/"], "Second of two URLs");
    LT_ASSERT([urlAt("https://example.org/\r\nThen sign in\r\n", 0, 3) isEqual:full], "A sentence below");
    LT_ASSERT([urlAt("https://example.org/\r\n  auth?x=1\r\n", 0, 3) isEqual:full], "Indented text below");
    LT_ASSERT([urlAt("\x1b[4mhttps://example.org/\x1b[m\r\nauth?x=1\r\n", 0, 3) isEqual:full], "Another style below");
    LT_ASSERT([urlAt("https://example.org\r\nauth?x=1\r\n", 0, 3) isEqual:@"https://example.org"], "A URL that ends before the edge");
}

static NSString *wholeText(LTSession *s) {
    NSMutableString *text = [NSMutableString string];
    for (NSUInteger row = 0; row < [s totalVirtualRows]; row++) {
        if (row && ![s isVirtualRowContinuation:row]) [text appendString:@"\n"];
        [text appendString:[s textInVirtualRow:row startCol:0 endCol:200 trimTrailing:YES]];
    }
    while ([text hasSuffix:@"\n"]) [text deleteCharactersInRange:NSMakeRange([text length] - 1, 1)];
    return text;
}

static NSString *lettersOf(LTSession *s) {
    return [[wholeText(s) componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] componentsJoinedByString:@""];
}

// libvterm ended the whole app when a wrapped line no longer fitted a smaller screen, as
// when Find opened over a program that prints without end, and lost lines when it did not.
static void testResizeKeepsWrappedLines(void) {
    printf("[Test] Resizing keeps wrapped lines...\n");
    LTSession *endless = [[LTSession alloc] initWithRows:10 cols:40 maxScrollback:500];
    for (int i = 0; i < 100; i++) [endless feedOutputBytes:"0123456789abcdefghijklmnopq" length:27];
    [endless resizeToRows:8 cols:40 pixelWidth:0 pixelHeight:0];
    [endless resizeToRows:8 cols:33 pixelWidth:0 pixelHeight:0];
    [endless feedOutputBytes:"\r\nafter" length:7];
    LT_ASSERT([wholeText(endless) hasSuffix:@"opq\nafter"] || [wholeText(endless) hasSuffix:@"\nafter"], "Output goes on after an endless line");
    LT_ASSERT([wholeText(endless) length] == 2706, "An endless line is kept whole, got %lu", (unsigned long)[wholeText(endless) length]);
    [endless release];

    LTSession *full = [[LTSession alloc] initWithRows:6 cols:20 maxScrollback:50];
    [full feedOutputBytes:"--------------------\r\n$ make" length:28];
    [full resizeToRows:4 cols:30 pixelWidth:0 pixelHeight:0];
    [full feedOutputBytes:"\r$ made" length:7];
    LT_ASSERT([wholeText(full) isEqual:@"--------------------\n$ made"], "The cursor stays below a full row: %s", [wholeText(full) UTF8String]);
    [full release];

    srand(7);
    int lost = 0;
    for (int round = 0; round < 300; round++) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        LTSession *s = [[[LTSession alloc] initWithRows:3 + rand() % 8 cols:6 + rand() % 20 maxScrollback:5000] autorelease];
        for (int step = 0; step < 25; step++) {
            for (int n = rand() % 60; n > 0; n--) {
                char letter = (char)('a' + rand() % 26);
                [s feedOutputBytes:&letter length:1];
            }
            if (rand() % 3) [s feedOutputBytes:"\r\n" length:2];
            if (rand() % 3) continue;
            // While another screen covers the shell's, libvterm hands over the wrong rows. It only has to survive.
            BOOL covered = round % 4 == 0;
            if (covered) [s feedOutputBytes:"\x1b[?1049h" length:8];
            NSString *before = lettersOf(s);
            [s resizeToRows:2 + rand() % 12 cols:4 + rand() % 30 pixelWidth:0 pixelHeight:0];
            if (covered) [s feedOutputBytes:"\x1b[?1049l" length:8];
            else if (![before isEqual:lettersOf(s)]) lost++;
        }
        [pool release];
    }
    LT_ASSERT(!lost, "Text was lost by %d resizes", lost);
}

static void testRemoteSSHParsingAndOsc7(void) {
    printf("[Test] SSH destination parsing, display formatting, and direct OSC 7...\n");
    LT_ASSERT([[LTSession sshDestinationForArguments:([NSArray arrayWithObjects:@"ssh", @"z16", nil])]
               isEqualToString:@"z16"], "Simple ssh host");
    LT_ASSERT([[LTSession sshDestinationForArguments:([NSArray arrayWithObjects:@"/usr/bin/ssh", @"nick@z16", nil])]
               isEqualToString:@"nick@z16"], "Full path ssh user@host");
    LT_ASSERT([[LTSession sshDestinationForArguments:([NSArray arrayWithObjects:@"ssh", @"-p", @"2222", @"z16", nil])]
               isEqualToString:@"z16"], "ssh -p port host");
    LT_ASSERT([[LTSession sshDestinationForArguments:([NSArray arrayWithObjects:@"ssh", @"-vvp2222", @"z16", @"ls", nil])]
               isEqualToString:@"z16"], "Clustered flags with inline port and remote command");
    LT_ASSERT([[LTSession sshDestinationForArguments:([NSArray arrayWithObjects:@"ssh", @"-l", @"deploy", @"z16", nil])]
               isEqualToString:@"deploy@z16"], "ssh -l user host");
    LT_ASSERT([[LTSession sshDestinationForArguments:([NSArray arrayWithObjects:@"ssh", @"-l", @"first", @"-l", @"second", @"z16", nil])]
               isEqualToString:@"first@z16"], "First -l wins");
    LT_ASSERT([[LTSession sshDestinationForArguments:([NSArray arrayWithObjects:@"ssh", @"-o", @"User=deploy", @"z16", nil])]
               isEqualToString:@"deploy@z16"], "ssh -o User=deploy host");
    LT_ASSERT([[LTSession sshDestinationForArguments:([NSArray arrayWithObjects:@"ssh", @"-o", @"User \"ops\"", @"z16", nil])]
               isEqualToString:@"ops@z16"], "ssh -o quoted User");
    LT_ASSERT([[LTSession sshDestinationForArguments:([NSArray arrayWithObjects:@"ssh", @"-J", @"bastion", @"--", @"z16", nil])]
               isEqualToString:@"z16"], "ssh -J jump -- host");
    LT_ASSERT([[LTSession sshDestinationForArguments:([NSArray arrayWithObjects:@"ssh", @"ssh://deploy@z16:2222/ignored", nil])]
               isEqualToString:@"ssh://deploy@z16:2222/ignored"], "ssh:// URI with user and port");
    LT_ASSERT([[LTSession sshDestinationForArguments:([NSArray arrayWithObjects:@"ssh", @"-l", @"deploy", @"ssh://[::1]:2222", nil])]
               isEqualToString:@"ssh://deploy@[::1]:2222"], "IPv6 ssh:// URI with -l user");

    // Non-interactive, query, tunnel, unknown, and malformed invocations must return nil.
    NSArray *rejects = [NSArray arrayWithObjects:
        [NSArray arrayWithObjects:@"scp", @"z16", nil],
        [NSArray arrayWithObjects:@"ssh", nil],
        [NSArray arrayWithObjects:@"ssh", @"-G", @"z16", nil],
        [NSArray arrayWithObjects:@"ssh", @"-V", nil],
        [NSArray arrayWithObjects:@"ssh", @"-Q", @"cipher", nil],
        [NSArray arrayWithObjects:@"ssh", @"-O", @"check", @"z16", nil],
        [NSArray arrayWithObjects:@"ssh", @"-W", @"host:22", @"z16", nil],
        [NSArray arrayWithObjects:@"ssh", @"-N", @"z16", nil],
        [NSArray arrayWithObjects:@"ssh", @"-f", @"z16", @"sleep", @"5", nil],
        [NSArray arrayWithObjects:@"ssh", @"-n", @"z16", nil],
        [NSArray arrayWithObjects:@"ssh", @"-s", @"z16", @"sftp", nil],
        [NSArray arrayWithObjects:@"ssh", @"-T", @"z16", nil],
        [NSArray arrayWithObjects:@"ssh", @"-Z", @"arg", @"z16", nil],
        [NSArray arrayWithObjects:@"ssh", @"-p", nil],
        [NSArray arrayWithObjects:@"ssh", @"--", @"-badhost", nil],
        nil];
    for (NSArray *cmd in rejects) {
        LT_ASSERT([LTSession sshDestinationForArguments:cmd] == nil,
                  "Expected rejection for %s", [[cmd componentsJoinedByString:@" "] UTF8String]);
    }

    LT_ASSERT([[LTSession remoteDisplayNameForTarget:@"z16" localUser:@"nick"] isEqualToString:@"z16"], "Bare host");
    LT_ASSERT([[LTSession remoteDisplayNameForTarget:@"nick@z16" localUser:@"nick"] isEqualToString:@"z16"], "Matching user omitted");
    LT_ASSERT([[LTSession remoteDisplayNameForTarget:@"root@z16" localUser:@"nick"] isEqualToString:@"root@z16"], "Different user kept");
    LT_ASSERT([[LTSession remoteDisplayNameForTarget:@"ssh://deploy@z16:2222/" localUser:@"nick"] isEqualToString:@"deploy@z16"], "URI stripped");
    LT_ASSERT([[LTSession remoteDisplayNameForTarget:@"ssh://[::1]:2222" localUser:@"nick"] isEqualToString:@"[::1]"], "IPv6 display");
    LT_ASSERT([[LTSession remoteDisplayNameForTarget:@"root@z\u202e16" localUser:@"nick"] isEqualToString:@"root@z16"], "Bidi override stripped");
    LT_ASSERT([LTSession remoteDisplayNameForTarget:@"bad host" localUser:@"nick"] == nil, "Whitespace rejected");
    LT_ASSERT([LTSession remoteDisplayNameForTarget:@"z16\nbad" localUser:@"nick"] == nil, "Newline rejected");
    NSString *longHost = [@"a" stringByPaddingToLength:80 withString:@"x" startingAtIndex:0];
    NSString *trunc = [LTSession remoteDisplayNameForTarget:longHost localUser:@"nick"];
    LT_ASSERT([trunc length] <= 49 && [trunc containsString:@"…"], "Long host middle-truncated");

    LT_ASSERT([[LTSession remoteHostOnlyForTarget:@"ssh://deploy@Z16.Local:2222/"] isEqualToString:@"z16.local"], "Host only lowercase");
    LT_ASSERT([[LTSession remoteHostOnlyForTarget:@"ssh://[2001:DB8::1]:22"] isEqualToString:@"2001:db8::1"], "IPv6 host only");

    NSString *oscHost = nil, *oscDir = nil;
    LT_ASSERT([LTSession parseOsc7URL:@"file://z16/home/nick/my%20dir/caf%C3%A9/" outHost:&oscHost outDirectory:&oscDir] &&
              [oscHost isEqualToString:@"z16"] && [oscDir isEqualToString:@"/home/nick/my dir/café"],
              "OSC 7 decode and trailing slash trim");
    LT_ASSERT([LTSession parseOsc7URL:@"" outHost:&oscHost outDirectory:&oscDir] && !oscHost && !oscDir,
              "Empty OSC 7 clears");
    LT_ASSERT(![LTSession parseOsc7URL:@"http://z16/tmp" outHost:&oscHost outDirectory:&oscDir], "Non-file scheme rejected");
    LT_ASSERT(![LTSession parseOsc7URL:@"file://z16/tmp/%0Aevil" outHost:&oscHost outDirectory:&oscDir], "Encoded newline rejected");

    TestDelegate *del = [[TestDelegate alloc] init];
    LTSession *s = [[LTSession alloc] initWithRows:10 cols:40 maxScrollback:20];
    [s setDelegate:del];
    const char *osc7 = "\x1b]7;file://z16/home/nick/work%20dir\x07";
    [s feedOutputBytes:osc7 length:strlen(osc7)];
    LT_ASSERT([[s osc7Host] isEqualToString:@"z16"] &&
              [[s osc7Directory] isEqualToString:@"/home/nick/work dir"],
              "Live vterm OSC 7 parsed");
    LT_ASSERT(del->titleChangeCount == 1, "OSC 7 notifies title delegate");
    const char *osc7Clear = "\x1b]7;\x07";
    [s feedOutputBytes:osc7Clear length:strlen(osc7Clear)];
    LT_ASSERT([s osc7Host] == nil && [s osc7Directory] == nil, "Empty OSC 7 clears session state");
    [s release];
    [del release];
}

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

    LT_ASSERT([[LTSession resolveExecutablePath:@"sh"] hasSuffix:@"/sh"],
              "Expected bare PATH lookup for 'sh'");
    LT_ASSERT([LTSession resolveExecutablePath:@"definitely-not-a-real-binary-xyz"] == nil,
              "Expected missing command lookup to return nil");

    testWebURLs();
    testColorsAndAttributes();
    testFolioColors();
    testUnicodeAndWideChars();
    testTitleScrollbackAndSearch();
    testRemoteSSHParsingAndOsc7();
    testWebURLsBrokenByPrograms();
    testResizeKeepsWrappedLines();
    testInteractiveShellResizeCtrlAndExit();
    testStubbornChildCleanup();
    testElevatedPrivilegeDetection();

    printf("LTSession tests complete: %d passed, %d failed\n", gPassed, gFailed);
    [pool release];
    return (gFailed == 0) ? 0 : 1;
}
