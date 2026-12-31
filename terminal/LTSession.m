// SPDX-License-Identifier: LGPL-2.1-or-later
// LTSession implementation: PTY process lifecycle, libvterm emulation,
// scrollback ring buffer, color palette, and buffer search.
#define _GNU_SOURCE

#import "LTSession.h"
#import "../kit/LumenContainerLink.h"

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <pty.h>
#include <pwd.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

extern char **environ;

static const size_t LTMaxTitleBytes = 4096;
static const NSUInteger LTMaxRemoteNameLength = 48;

static NSString *const LTEventTrackingMode = @"NSEventTrackingRunLoopMode";
static NSString *const LTModalPanelMode = @"NSModalPanelRunLoopMode";

static const LTTerminalColors LTClassicColors = {
    .foreground = 0xE6E9EF, .background = 0x141820,
    .cursor = 0x78AEFF, .selection = 0x629EFF,
    .ansi = {
        0x242832, 0xED5B68, 0x57C878, 0xEAB95A, 0x629EFF, 0xC283F5, 0x4ACBD9, 0xD0D7E3,
        0x5C6475, 0xFF7A85, 0x7BE098, 0xFFD67A, 0x85B8FF, 0xD7A3FF, 0x72E1EC, 0xF4F7FC,
    },
};

static BOOL lt_folio_hex(id value, unsigned *rgb) {
    if (![value isKindOfClass:[NSString class]] || [value length] != 7 ||
        [value characterAtIndex:0] != '#') return NO;
    unsigned hex = 0;
    for (NSUInteger i = 1; i < 7; i++) {
        unichar digit = [value characterAtIndex:i];
        if (digit >= '0' && digit <= '9') digit -= '0';
        else if ((digit | 32) >= 'a' && (digit | 32) <= 'f') digit = (digit | 32) - 'a' + 10;
        else return NO;
        hex = (hex << 4) | digit;
    }
    *rgb = hex;
    return YES;
}

static LTTerminalColors lt_folio_colors(id record) {
    LTTerminalColors next = {0};
    if (![record isKindOfClass:[NSDictionary class]] ||
        !lt_folio_hex([record objectForKey:@"foreground"], &next.foreground) ||
        !lt_folio_hex([record objectForKey:@"background"], &next.background) ||
        !lt_folio_hex([record objectForKey:@"cursor"], &next.cursor) ||
        !lt_folio_hex([record objectForKey:@"selection"], &next.selection) ||
        !lt_folio_hex([record objectForKey:@"selectionText"], &next.selectionText)) return LTClassicColors;
    id ansi = [record objectForKey:@"ansi"];
    if (![ansi isKindOfClass:[NSArray class]] || [ansi count] != 16) return LTClassicColors;
    for (NSUInteger i = 0; i < 16; i++) {
        if (!lt_folio_hex([ansi objectAtIndex:i], &next.ansi[i])) return LTClassicColors;
    }
    next.fromFolio = YES;
    return next;
}

static VTermColor lt_vterm_rgb(unsigned hex) {
    VTermColor color;
    vterm_color_rgb(&color, (hex >> 16) & 255, (hex >> 8) & 255, hex & 255);
    return color;
}

// Weak timer proxy so NSTimer never creates a retain cycle with LTSession.
@interface LTWeakTimerTarget : NSObject {
    LTSession *session; // unretained weak reference
}
- (id)initWithSession:(LTSession *)s;
- (void)invalidateTarget;
- (void)tick:(NSTimer *)timer;
@end

@interface LTSession (Private)
- (void)_handleVTermOutput:(const char *)bytes length:(size_t)len;
- (int)_handleDamage:(VTermRect)rect;
- (int)_handleMoveRect:(VTermRect)dest src:(VTermRect)src;
- (int)_handleMoveCursor:(VTermPos)pos oldPos:(VTermPos)oldPos visible:(int)visible;
- (int)_handleSetTermProp:(VTermProp)prop valuePtr:(const void *)valPtr;
- (int)_handleBell;
- (int)_handleResizeRows:(int)r cols:(int)c;
- (int)_handlePushLineCols:(int)lineCols cells:(const VTermScreenCell *)cells;
- (int)_handlePopLineCols:(int)lineCols cells:(VTermScreenCell *)cells;
- (int)_handleClearScrollback;
- (void)_checkChildExitTimer;
- (void)_paceReapTimer;
- (void)_drainRead;
- (void)_flushPendingWrites;
- (void)_unregisterRunLoop;
- (void)_updateWriteWatcher;
- (void)_handleEOFOrExit;
- (void)_flushDirtyNotifications;
- (void)_setElevated:(BOOL)next notify:(BOOL)notify;
- (void)_setContainer:(const LMContainerHelper *)found notify:(BOOL)notify;
- (void)_setRemoteHost:(NSString *)next notify:(BOOL)notify;
- (int)_handleOscFallback:(int)command
                      str:(const char *)str
                   length:(size_t)len
                  initial:(BOOL)initial
                    final:(BOOL)final;
- (void)_refreshForegroundNotify:(BOOL)notify;
- (void)_readCapturedExitStatus;
- (BOOL)_startProcess:(NSString *)shellPath
            arguments:(NSArray *)args
     workingDirectory:(NSString *)cwd
        captureStatus:(BOOL)captureStatus;
@end

@implementation LTWeakTimerTarget
- (id)initWithSession:(LTSession *)s {
    self = [super init];
    if (self) {
        session = s;
    }
    return self;
}
- (void)invalidateTarget {
    session = nil;
}
- (void)tick:(NSTimer *)timer {
    (void)timer;
    if (session) {
        [session _checkChildExitTimer];
    }
}
@end

// --- C trampolines for libvterm callbacks ---

static void lt_vterm_output_cb(const char *s, size_t len, void *user) {
    LTSession *session = (LTSession *)user;
    if (session && s && len > 0) {
        [session _handleVTermOutput:s length:len];
    }
}

static int lt_damage_cb(VTermRect rect, void *user) {
    return [(LTSession *)user _handleDamage:rect];
}

static int lt_moverect_cb(VTermRect dest, VTermRect src, void *user) {
    return [(LTSession *)user _handleMoveRect:dest src:src];
}

static int lt_movecursor_cb(VTermPos pos, VTermPos oldpos, int visible, void *user) {
    return [(LTSession *)user _handleMoveCursor:pos oldPos:oldpos visible:visible];
}

static int lt_settermprop_cb(VTermProp prop, VTermValue *val, void *user) {
    return [(LTSession *)user _handleSetTermProp:prop valuePtr:(const void *)val];
}

static int lt_bell_cb(void *user) {
    return [(LTSession *)user _handleBell];
}

static int lt_resize_cb(int r, int c, void *user) {
    return [(LTSession *)user _handleResizeRows:r cols:c];
}

static int lt_sb_pushline_cb(int cols, const VTermScreenCell *cells, void *user) {
    return [(LTSession *)user _handlePushLineCols:cols cells:cells];
}

static int lt_sb_popline_cb(int cols, VTermScreenCell *cells, void *user) {
    return [(LTSession *)user _handlePopLineCols:cols cells:cells];
}

static int lt_sb_clear_cb(void *user) {
    return [(LTSession *)user _handleClearScrollback];
}

static int lt_osc_fallback_cb(int command, VTermStringFragment frag, void *user) {
    return [(LTSession *)user _handleOscFallback:command
                                             str:frag.str
                                          length:frag.len
                                         initial:(frag.initial != 0)
                                           final:(frag.final != 0)];
}

static const VTermScreenCallbacks LTScreenCallbacks = {
    .damage      = lt_damage_cb,
    .moverect    = lt_moverect_cb,
    .movecursor  = lt_movecursor_cb,
    .settermprop = lt_settermprop_cb,
    .bell        = lt_bell_cb,
    .resize      = lt_resize_cb,
    .sb_pushline = lt_sb_pushline_cb,
    .sb_popline  = lt_sb_popline_cb,
    .sb_clear    = lt_sb_clear_cb,
};

static const VTermStateFallbacks LTScreenFallbacks = {
    .osc = lt_osc_fallback_cb,
};

// --- Helpers ---

static void lt_append_codepoint_utf16(NSMutableString *str, uint32_t cp) {
    if (cp == 0) return;
    if (cp <= 0xFFFF) {
        unichar ch = (unichar)cp;
        [str appendString:[NSString stringWithCharacters:&ch length:1]];
    } else if (cp <= 0x10FFFF) {
        uint32_t v = cp - 0x10000;
        unichar pair[2];
        pair[0] = (unichar)(0xD800 + (v >> 10));
        pair[1] = (unichar)(0xDC00 + (v & 0x3FF));
        [str appendString:[NSString stringWithCharacters:pair length:2]];
    }
}

static BOOL lt_is_executable_regular_file(const char *path) {
    struct stat st;
    if (!path || path[0] == '\0') return NO;
    if (stat(path, &st) != 0 || !S_ISREG(st.st_mode)) return NO;
    return access(path, X_OK) == 0;
}

static NSString *lt_resolve_executable_path(NSString *program) {
    if (!program || [program length] == 0) return nil;
    if ([program hasPrefix:@"~"]) {
        program = [program stringByExpandingTildeInPath];
    }
    if ([program rangeOfString:@"/"].location != NSNotFound) {
        const char *rep = [program fileSystemRepresentation];
        return lt_is_executable_regular_file(rep) ? program : nil;
    }
    const char *envPath = getenv("PATH");
    NSString *pathStr = (envPath && envPath[0] != '\0')
        ? [NSString stringWithUTF8String:envPath]
        : @"/usr/local/bin:/usr/bin:/bin";
    for (NSString *dir in [pathStr componentsSeparatedByString:@":"]) {
        NSString *base = [dir length] > 0 ? dir : @".";
        NSString *candidate = [base stringByAppendingPathComponent:program];
        const char *rep = [candidate fileSystemRepresentation];
        if (lt_is_executable_regular_file(rep)) {
            return candidate;
        }
    }
    return nil;
}

static NSString *lt_resolve_default_shell(void) {
    const char *envShell = getenv("SHELL");
    if (envShell && envShell[0] != '\0' && access(envShell, X_OK) == 0) {
        return [NSString stringWithUTF8String:envShell];
    }
    struct passwd *pw = getpwuid(getuid());
    if (pw && pw->pw_shell && pw->pw_shell[0] != '\0' && access(pw->pw_shell, X_OK) == 0) {
        return [NSString stringWithUTF8String:pw->pw_shell];
    }
    if (access("/bin/bash", X_OK) == 0) {
        return @"/bin/bash";
    }
    return @"/bin/sh";
}

static BOOL lt_env_has_utf8_locale(void) {
    const char *vars[3] = { getenv("LC_ALL"), getenv("LC_CTYPE"), getenv("LANG") };
    int i;
    for (i = 0; i < 3; i++) {
        const char *v = vars[i];
        if (v && v[0] != '\0') {
            if (strcasestr(v, "utf-8") != NULL || strcasestr(v, "utf8") != NULL) {
                return YES;
            }
            // Non-UTF-8 locale explicitly set in LC_ALL or LC_CTYPE; stop at first non-empty
            if (i < 2) break;
        }
    }
    return NO;
}

static char **lt_build_child_env(void) {
    NSMutableArray *entries = [[NSMutableArray alloc] init];
    BOOL hasUTF8 = lt_env_has_utf8_locale();
    BOOL sawLang = NO;

    if (environ) {
        char **p;
        for (p = environ; *p != NULL; p++) {
            const char *e = *p;
            // The desktop's name for this app must not follow into programs started here.
            if (strncmp(e, "LUMEN_APP_ID=", 13) == 0) continue;
            // Host commands must not inherit the GUI's private backend configuration.
            if (getenv("LUMEN_INSTALLED") &&
                (strncmp(e, "LUMEN_", 6) == 0 || strncmp(e, "GNUSTEP_CONFIG_FILE=", 20) == 0))
                continue;
            if (strncmp(e, "TERM=", 5) == 0 ||
                strncmp(e, "COLORTERM=", 10) == 0 ||
                strncmp(e, "TERM_PROGRAM=", 13) == 0 ||
                strncmp(e, "COLUMNS=", 8) == 0 ||
                strncmp(e, "LINES=", 6) == 0) {
                continue;
            }
            if (strncmp(e, "LANG=", 5) == 0) {
                sawLang = YES;
                if (!hasUTF8) {
                    continue;
                }
            }
            NSString *s = [[NSString alloc] initWithBytes:e
                                                   length:strlen(e)
                                                 encoding:NSUTF8StringEncoding];
            if (!s) {
                s = [[NSString alloc] initWithBytes:e
                                             length:strlen(e)
                                           encoding:NSISOLatin1StringEncoding];
            }
            if (s) {
                [entries addObject:s];
                [s release];
            }
        }
    }

    [entries addObject:@"TERM=xterm-256color"];
    [entries addObject:@"COLORTERM=truecolor"];
    [entries addObject:@"TERM_PROGRAM=LumenStepTerminal"];
    if (!hasUTF8 || !sawLang) {
        [entries addObject:@"LANG=C.UTF-8"];
    }

    NSUInteger count = [entries count];
    char **envp = (char **)calloc(count + 1, sizeof(char *));
    if (envp) {
        NSUInteger i;
        for (i = 0; i < count; i++) {
            const char *utf8 = [[entries objectAtIndex:i] UTF8String];
            envp[i] = strdup(utf8 ? utf8 : "");
        }
        envp[count] = NULL;
    }
    [entries release];
    return envp;
}

static void lt_free_str_array(char **arr) {
    if (!arr) return;
    size_t i;
    for (i = 0; arr[i] != NULL; i++) {
        free(arr[i]);
    }
    free(arr);
}

static BOOL lt_exe_is_systemd_run(const char *exe) {
    if (!exe || exe[0] == '\0') return NO;
    size_t len = strlen(exe);
    static const char kDeleted[] = " (deleted)";
    size_t delLen = sizeof(kDeleted) - 1;
    if (len > delLen && memcmp(exe + len - delLen, kDeleted, delLen) == 0) {
        len -= delLen;
    }
    static const char kTarget[] = "systemd-run";
    size_t targetLen = sizeof(kTarget) - 1;
    if (len < targetLen) return NO;
    if (memcmp(exe + len - targetLen, kTarget, targetLen) != 0) return NO;
    return (len == targetLen || exe[len - targetLen - 1] == '/');
}

static BOOL lt_parse_proc_status_elevated(const char *buf, size_t len,
                                          const char *exePath, BOOL *outNeedExe) {
    if (outNeedExe) *outNeedExe = NO;
    if (!buf || len == 0) return NO;

    char comm[64];
    comm[0] = '\0';

    const char *p = buf;
    const char *end = buf + len;
    while (p < end) {
        const char *nl = (const char *)memchr(p, '\n', (size_t)(end - p));
        const char *lineEnd = nl ? nl : end;
        size_t lineLen = (size_t)(lineEnd - p);

        if (lineLen > 5 && memcmp(p, "Name:", 5) == 0) {
            const char *v = p + 5;
            while (v < lineEnd && (*v == ' ' || *v == '\t')) v++;
            const char *ve = lineEnd;
            while (ve > v && (ve[-1] == '\r' || ve[-1] == ' ' || ve[-1] == '\t')) ve--;
            size_t clen = (size_t)(ve - v);
            if (clen >= sizeof(comm)) clen = sizeof(comm) - 1;
            memcpy(comm, v, clen);
            comm[clen] = '\0';
        } else if (lineLen > 4 && memcmp(p, "Uid:", 4) == 0) {
            const char *v = p + 4;
            int field;
            for (field = 0; field < 4; field++) {
                while (v < lineEnd && (*v == ' ' || *v == '\t')) v++;
                if (v >= lineEnd || !isdigit((unsigned char)*v)) break;
                unsigned long uidVal = 0;
                while (v < lineEnd && isdigit((unsigned char)*v)) {
                    if (uidVal < 1000000000UL) {
                        uidVal = uidVal * 10UL + (unsigned long)(*v - '0');
                    }
                    v++;
                }
                if (v < lineEnd && *v != ' ' && *v != '\t' && *v != '\r') {
                    break;
                }
                if (uidVal == 0) {
                    return YES;
                }
            }
        }

        p = nl ? (nl + 1) : end;
    }

    if (strcmp(comm, "run0") == 0) {
        if (exePath) {
            return lt_exe_is_systemd_run(exePath);
        }
        if (outNeedExe) {
            *outNeedExe = YES;
        }
    }
    return NO;
}

static BOOL lt_pid_is_elevated(pid_t pid, pid_t shellPid) {
    if (pid <= 0) return NO;
    char path[64];
    snprintf(path, sizeof(path), "/proc/%ld/status", (long)pid);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        // Under hidepid=1/2, an elevated foreground process may be hidden from /proc.
        if ((errno == EACCES || errno == ENOENT) && pid != shellPid &&
            kill(pid, 0) == -1 && errno == EPERM) {
            return YES;
        }
        return NO;
    }

    char buf[4096];
    size_t total = 0;
    while (total < sizeof(buf) - 1) {
        ssize_t n = read(fd, buf + total, sizeof(buf) - 1 - total);
        if (n > 0) {
            total += (size_t)n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            break;
        }
    }
    close(fd);
    buf[total] = '\0';

    BOOL needExe = NO;
    if (lt_parse_proc_status_elevated(buf, total, NULL, &needExe)) {
        return YES;
    }
    if (needExe) {
        char exeLink[64];
        char exeBuf[512];
        snprintf(exeLink, sizeof(exeLink), "/proc/%ld/exe", (long)pid);
        ssize_t rlen = readlink(exeLink, exeBuf, sizeof(exeBuf) - 1);
        if (rlen > 0) {
            exeBuf[rlen] = '\0';
            return lt_exe_is_systemd_run(exeBuf);
        }
    }
    return NO;
}

// Only a shell with nothing but options on its command line is interactive.
// That rules out scripts, which can hide what they read in the same way.
static BOOL lt_pid_is_interactive_shell(pid_t pid) {
    static const char *const shells[] = { "bash", "zsh", "fish", "dash", "sh", "ksh", "ksh93", "mksh", NULL };
    char path[64], buf[4096];
    if (pid <= 0) return NO;
    snprintf(path, sizeof(path), "/proc/%ld/exe", (long)pid);
    ssize_t n = readlink(path, buf, sizeof(buf) - 1);
    if (n <= 0) return NO;
    buf[n] = '\0';
    char *deleted = strstr(buf, " (deleted)"); // the shell was upgraded while running
    if (deleted) *deleted = '\0';
    const char *name = strrchr(buf, '/');
    name = name ? name + 1 : buf;
    int i = 0;
    while (shells[i] && strcmp(name, shells[i])) i++;
    if (!shells[i]) return NO;

    snprintf(path, sizeof(path), "/proc/%ld/cmdline", (long)pid);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return NO;
    n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return NO;
    buf[n] = '\0';
    const char *arg = buf + strlen(buf) + 1;
    for (; arg < buf + n; arg += strlen(arg) + 1) {
        if (arg[0] != '-') return NO;
        if (arg[1] != '-' && strchr(arg, 'c')) return NO; // -c, -lc
    }
    return YES;
}

static int lt_collect_child_pids(pid_t pid, pid_t *outPids, int maxOut) {
    if (pid <= 0 || !outPids || maxOut <= 0) return 0;
    char taskDirPath[64];
    snprintf(taskDirPath, sizeof(taskDirPath), "/proc/%ld/task", (long)pid);
    DIR *dir = opendir(taskDirPath);
    if (!dir) return 0;

    int count = 0;
    struct dirent *ent;
    while (count < maxOut && (ent = readdir(dir)) != NULL) {
        if (!isdigit((unsigned char)ent->d_name[0])) continue;
        char childPath[128];
        int plen = snprintf(childPath, sizeof(childPath), "/proc/%ld/task/%s/children",
                            (long)pid, ent->d_name);
        if (plen <= 0 || (size_t)plen >= sizeof(childPath)) continue;

        int fd = open(childPath, O_RDONLY | O_CLOEXEC);
        if (fd < 0) continue;
        char buf[2048];
        size_t total = 0;
        while (total < sizeof(buf) - 1) {
            ssize_t n = read(fd, buf + total, sizeof(buf) - 1 - total);
            if (n > 0) total += (size_t)n;
            else if (n < 0 && errno == EINTR) continue;
            else break;
        }
        close(fd);
        buf[total] = '\0';

        const char *cur = buf;
        while (count < maxOut && *cur != '\0') {
            while (*cur == ' ' || *cur == '\t' || *cur == '\n' || *cur == '\r') cur++;
            if (!isdigit((unsigned char)*cur)) break;
            char *endptr = NULL;
            long val = strtol(cur, &endptr, 10);
            if (endptr == cur) break;
            cur = endptr;
            if (val > 0) {
                pid_t cpid = (pid_t)val;
                BOOL dup = NO;
                int j;
                for (j = 0; j < count; j++) {
                    if (outPids[j] == cpid) {
                        dup = YES;
                        break;
                    }
                }
                if (!dup) {
                    outPids[count++] = cpid;
                }
            }
        }
    }
    closedir(dir);
    return count;
}

// The foreground programs of a tab, its group's leader first. The walk of the tab's descendant tree (bounded)
// catches pipelines (e.g. `echo hi | sudo tee ...`), dead pipeline leaders, non-job-control subshells
// (`sh -c "sudo ..."`), and foreground nested-PTY wrappers.
enum { kMaxScan = 128 };
static int lt_foreground_pids(pid_t fgPgrp, pid_t childPid, pid_t found[kMaxScan]) {
    pid_t queue[kMaxScan];
    BOOL inFg[kMaxScan];
    int qHead = 0;
    int qTail = 0;
    int count = 0;

    found[count++] = fgPgrp;
    queue[qTail] = childPid;
    inFg[qTail] = (getpgid(childPid) == fgPgrp);
    qTail++;
    if (fgPgrp != childPid && qTail < kMaxScan) {
        queue[qTail] = fgPgrp;
        inFg[qTail] = YES;
        qTail++;
    }

    while (qHead < qTail) {
        pid_t pid = queue[qHead];
        BOOL nodeInFg = inFg[qHead];
        qHead++;

        if (nodeInFg && pid != fgPgrp && count < kMaxScan) found[count++] = pid;

        BOOL childInheritsFg = (pid != childPid && nodeInFg);
        pid_t children[64];
        int nChildren = lt_collect_child_pids(pid, children, 64);
        int i;
        for (i = 0; i < nChildren && qTail < kMaxScan; i++) {
            pid_t cpid = children[i];
            BOOL seen = NO;
            int j;
            for (j = 0; j < qTail; j++) {
                if (queue[j] == cpid) {
                    seen = YES;
                    break;
                }
            }
            if (seen) continue;
            pid_t cpgid = getpgid(cpid);
            queue[qTail] = cpid;
            inFg[qTail] = childInheritsFg || (cpgid > 0 && cpgid == fgPgrp);
            qTail++;
        }
    }
    return count;
}

@implementation LTSession

- (void)_initVTermWithRows:(int)r cols:(int)c {
    if (vt) {
        vterm_free(vt);
        vt = NULL;
        vstate = NULL;
        vscreen = NULL;
    }

    rows = (r > 0) ? r : 24;
    cols = (c > 0) ? c : 80;

    vt = vterm_new(rows, cols);
    vterm_set_utf8(vt, 1);
    vterm_output_set_callback(vt, lt_vterm_output_cb, self);

    vstate = vterm_obtain_state(vt);
    vscreen = vterm_obtain_screen(vt);

    for (int i = 0; i < 16; i++) {
        VTermColor pal = lt_vterm_rgb(colors.ansi[i]);
        vterm_state_set_palette_color(vstate, i, &pal);
    }
    vterm_state_set_bold_highbright(vstate, 0);

    vterm_screen_enable_altscreen(vscreen, 1);
    vterm_screen_enable_reflow(vscreen, true);
    vterm_screen_set_damage_merge(vscreen, VTERM_DAMAGE_ROW);
    vterm_screen_set_callbacks(vscreen, &LTScreenCallbacks, self);
    vterm_screen_set_unrecognised_fallbacks(vscreen, &LTScreenFallbacks, self);
    VTermColor fg = lt_vterm_rgb(colors.foreground);
    VTermColor bg = lt_vterm_rgb(colors.background);
    vterm_screen_set_default_colors(vscreen, &fg, &bg);
    vterm_screen_reset(vscreen, 1);

    cursorVisible = YES;
    cursorBlink = NO;
    cursorShape = VTERM_PROP_CURSORSHAPE_BLOCK;
    cursorPos.row = 0;
    cursorPos.col = 0;
    altScreen = NO;
    mouseMode = VTERM_PROP_MOUSE_NONE;
    screenReversed = NO;
    focusReporting = NO;
    vterm_state_get_cursorpos(vstate, &cursorPos);
}

- (id)initWithRows:(int)initialRows cols:(int)initialCols maxScrollback:(NSUInteger)maxLines {
    self = [super init];
    if (self) {
        masterFd = -1;
        statusReadFd = -1;
        childPid = -1;
        started = NO;
        running = NO;
        exited = NO;
        elevated = NO;
        exitStatus = 0;
        watchingRead = NO;
        watchingWrite = NO;
        watchedRunLoop = nil;
        pendingWriteData = [[NSMutableData alloc] init];
        reapTimer = nil;
        reapTimerTarget = nil;

        terminalTitle = [@"Terminal" retain];
        pendingTitleBytes = [[NSMutableData alloc] init];
        pendingOscBytes = [[NSMutableData alloc] init];
        pendingOscOverflow = NO;

        sbCapacity = (maxLines > 0) ? maxLines : 10000;
        sbLines = (LTScrollbackLine *)calloc(sbCapacity, sizeof(LTScrollbackLine));
        sbHead = 0;
        sbCount = 0;

        dirtyPending = NO;
        pushedLinesBatch = 0;

        colors = LTClassicColors;
        [self _initVTermWithRows:initialRows cols:initialCols];
    }
    return self;
}

- (void)dealloc {
    delegate = nil;
    [self stopAndNotify:NO];
    [self clearScrollback];
    if (sbLines) {
        free(sbLines);
        sbLines = NULL;
    }
    if (vt) {
        vterm_free(vt);
        vt = NULL;
        vstate = NULL;
        vscreen = NULL;
    }
    [terminalTitle release];
    [pendingTitleBytes release];
    [pendingOscBytes release];
    [pendingWriteData release];
    [containerID release];
    [containerName release];
    [remoteHost release];
    [osc7Host release];
    [osc7Directory release];
    [super dealloc];
}

- (void)setDelegate:(id<LTSessionDelegate>)aDelegate {
    delegate = aDelegate;
}

- (id<LTSessionDelegate>)delegate {
    return delegate;
}

// --- Process Lifecycle ---

+ (NSString *)resolveExecutablePath:(NSString *)program {
    return lt_resolve_executable_path(program);
}

- (BOOL)startDefaultShell {
    NSString *shell = lt_resolve_default_shell();
    return [self startWithShell:shell arguments:nil workingDirectory:nil];
}

- (BOOL)startWithShell:(NSString *)shellPath
             arguments:(NSArray *)args
      workingDirectory:(NSString *)cwd {
    return [self _startProcess:shellPath arguments:args workingDirectory:cwd captureStatus:NO];
}

- (BOOL)startCommand:(NSString *)program
           arguments:(NSArray *)args
    workingDirectory:(NSString *)cwd {
    return [self _startProcess:program arguments:args workingDirectory:cwd captureStatus:YES];
}

- (BOOL)_startProcess:(NSString *)shellPath
            arguments:(NSArray *)args
     workingDirectory:(NSString *)cwd
        captureStatus:(BOOL)captureStatus {
    if (running) {
        return YES;
    }

    // If restarting after a previous run, clean up and reset screen state.
    if (started) {
        [self stopAndNotify:NO];
        [self clearScrollback];
        [self _initVTermWithRows:rows cols:cols];
        [terminalTitle release];
        terminalTitle = [@"Terminal" retain];
        [osc7Host release];
        osc7Host = nil;
        [osc7Directory release];
        osc7Directory = nil;
        [pendingOscBytes setLength:0];
        pendingOscOverflow = NO;
    }

    NSString *resolvedShell = (shellPath && [shellPath length] > 0)
        ? (lt_resolve_executable_path(shellPath) ?: shellPath)
        : lt_resolve_default_shell();

    const char *execPathC = [resolvedShell fileSystemRepresentation];
    if (!execPathC || execPathC[0] == '\0') {
        return NO;
    }
    char *execPathDup = strdup(execPathC);

    NSUInteger argCount = args ? [args count] : 0;
    char **execArgv = (char **)calloc(argCount + 2, sizeof(char *));
    if (!execArgv || !execPathDup) {
        free(execPathDup);
        free(execArgv);
        return NO;
    }

    NSString *baseName = [resolvedShell lastPathComponent];
    const char *argv0 = (baseName && [baseName length] > 0)
        ? [baseName UTF8String]
        : execPathDup;
    execArgv[0] = strdup(argv0);
    NSUInteger i;
    for (i = 0; i < argCount; i++) {
        NSString *a = [args objectAtIndex:i];
        const char *u = [a UTF8String];
        execArgv[i + 1] = strdup(u ? u : "");
    }
    execArgv[argCount + 1] = NULL;

    char *cwdDup = NULL;
    if (cwd && [cwd length] > 0) {
        const char *c = [cwd fileSystemRepresentation];
        if (c && c[0] != '\0') {
            cwdDup = strdup(c);
        }
    }

    char **childEnv = lt_build_child_env();
    long maxFdLong = sysconf(_SC_OPEN_MAX);
    int maxFd = (maxFdLong > 3 && maxFdLong < 65536) ? (int)maxFdLong : 4096;

    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_row = (unsigned short)(rows > 0 ? rows : 24);
    ws.ws_col = (unsigned short)(cols > 0 ? cols : 80);

    int statusPipe[2] = { -1, -1 };
    if (captureStatus) {
        if (pipe2(statusPipe, O_CLOEXEC) != 0) {
            statusPipe[0] = statusPipe[1] = -1;
        }
    }

    int fd = -1;
    pid_t pid = forkpty(&fd, NULL, NULL, &ws);
    if (pid < 0) {
        if (statusPipe[0] >= 0) close(statusPipe[0]);
        if (statusPipe[1] >= 0) close(statusPipe[1]);
        free(execPathDup);
        free(cwdDup);
        lt_free_str_array(execArgv);
        lt_free_str_array(childEnv);
        return NO;
    }

    if (pid == 0) {
        // Child process: async-signal-safe cleanup before execve.
        if (statusPipe[0] >= 0) {
            close(statusPipe[0]);
            statusPipe[0] = -1;
        }
        sigset_t emptyMask;
        sigemptyset(&emptyMask);
        sigprocmask(SIG_SETMASK, &emptyMask, NULL);

        signal(SIGHUP, SIG_DFL);
        signal(SIGINT, SIG_DFL);
        signal(SIGQUIT, SIG_DFL);
        signal(SIGTERM, SIG_DFL);
        signal(SIGPIPE, SIG_DFL);
        signal(SIGTSTP, SIG_DFL);
        signal(SIGTTIN, SIG_DFL);
        signal(SIGTTOU, SIG_DFL);
        signal(SIGCHLD, SIG_DFL);

        if (statusPipe[1] >= 0) {
            // Isolate exit status from GNUstep NSTask's SIGCHLD waitpid(-1) handler.
            int reportFd = statusPipe[1];
            pid_t grand = fork();
            if (grand > 0) {
                signal(SIGINT, SIG_IGN);
                signal(SIGQUIT, SIG_IGN);
                signal(SIGTSTP, SIG_IGN);
                int st = 0;
                pid_t wr;
                do {
                    wr = waitpid(grand, &st, 0);
                } while (wr < 0 && errno == EINTR);
                if (wr == grand) {
                    ssize_t _unused = write(reportFd, &st, sizeof(st));
                    (void)_unused;
                }
                close(reportFd);
                _exit(WIFEXITED(st) ? WEXITSTATUS(st) : 128);
            } else if (grand < 0) {
                int st = (127 << 8);
                ssize_t _unused = write(reportFd, &st, sizeof(st));
                (void)_unused;
                close(reportFd);
                _exit(127);
            }
            close(reportFd);
        }

#ifdef __linux__
        if (close_range(3, ~0U, 0) != 0) {
            int f;
            for (f = 3; f < maxFd; f++) {
                close(f);
            }
        }
#else
        int f;
        for (f = 3; f < maxFd; f++) {
            close(f);
        }
#endif

        if (cwdDup && cwdDup[0] != '\0') {
            // A saved directory can disappear. Keep the inherited directory in that case.
            int changed = chdir(cwdDup);
            (void)changed;
        }

        if (childEnv) {
            execve(execPathDup, execArgv, childEnv);
        } else {
            execv(execPathDup, execArgv);
        }
        _exit(127);
    }

    // Parent process
    if (statusPipe[1] >= 0) {
        close(statusPipe[1]);
        statusPipe[1] = -1;
    }
    if (statusReadFd >= 0) {
        close(statusReadFd);
    }
    statusReadFd = statusPipe[0];
    if (statusReadFd >= 0) {
        int sflags = fcntl(statusReadFd, F_GETFL, 0);
        if (sflags >= 0) fcntl(statusReadFd, F_SETFL, sflags | O_NONBLOCK);
    }
    free(execPathDup);
    free(cwdDup);
    lt_free_str_array(execArgv);
    lt_free_str_array(childEnv);

    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) {
        fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    }
    int fdFlags = fcntl(fd, F_GETFD, 0);
    if (fdFlags >= 0) {
        fcntl(fd, F_SETFD, fdFlags | FD_CLOEXEC);
    }

    masterFd = fd;
    childPid = pid;
    started = YES;
    running = YES;
    exited = NO;
    elevated = NO;
    containerGroup = 0;
    remoteGroup = 0;
    remoteClient = 0;
    exitStatus = 0;
    exitStatusKnown = NO;
    [pendingWriteData setLength:0];

    // Register PTY master fd on current run loop
    NSRunLoop *rl = [NSRunLoop currentRunLoop];
    watchedRunLoop = rl;
    void *fdHandle = (void *)(intptr_t)masterFd;
    [rl addEvent:fdHandle type:ET_RDESC watcher:self forMode:NSDefaultRunLoopMode];
    [rl addEvent:fdHandle type:ET_RDESC watcher:self forMode:LTEventTrackingMode];
    [rl addEvent:fdHandle type:ET_RDESC watcher:self forMode:LTModalPanelMode];
    watchingRead = YES;

    LTWeakTimerTarget *proxy = [[LTWeakTimerTarget alloc] initWithSession:self];
    reapTimerTarget = proxy;
    lastActivity = [NSDate timeIntervalSinceReferenceDate];
    [self _paceReapTimer];
    [self _refreshForegroundNotify:YES];

    return YES;
}

// Periodic lightweight child reap timer. It catches a shell that exits while a background grandchild keeps the
// slave PTY fd open, and a command that becomes elevated. A shell that waits at its prompt starts nothing without
// input, and its echo speeds the timer up again.
- (void)_paceReapTimer {
    if (!reapTimerTarget || !watchedRunLoop) return;
    pid_t shell = paneShellPid ?: childPid;
    BOOL resting = [NSDate timeIntervalSinceReferenceDate] - lastActivity > 2 && !elevated
        && shell > 0 && [self foregroundGroup] == shell;
    NSTimeInterval pace = resting ? 1 : 0.25;
    if (reapTimer && [reapTimer timeInterval] == pace) return;
    [reapTimer invalidate];
    [reapTimer release];
    reapTimer = [[NSTimer timerWithTimeInterval:pace
                                         target:reapTimerTarget
                                       selector:@selector(tick:)
                                       userInfo:nil
                                        repeats:YES] retain];
    [watchedRunLoop addTimer:reapTimer forMode:NSDefaultRunLoopMode];
}

- (void)_unregisterRunLoop {
    if (watchedRunLoop && masterFd >= 0) {
        void *fdHandle = (void *)(intptr_t)masterFd;
        if (watchingRead) {
            [watchedRunLoop removeEvent:fdHandle type:ET_RDESC forMode:NSDefaultRunLoopMode all:YES];
            [watchedRunLoop removeEvent:fdHandle type:ET_RDESC forMode:LTEventTrackingMode all:YES];
            [watchedRunLoop removeEvent:fdHandle type:ET_RDESC forMode:LTModalPanelMode all:YES];
            watchingRead = NO;
        }
        if (watchingWrite) {
            [watchedRunLoop removeEvent:fdHandle type:ET_WDESC forMode:NSDefaultRunLoopMode all:YES];
            [watchedRunLoop removeEvent:fdHandle type:ET_WDESC forMode:LTEventTrackingMode all:YES];
            [watchedRunLoop removeEvent:fdHandle type:ET_WDESC forMode:LTModalPanelMode all:YES];
            watchingWrite = NO;
        }
    }
    watchedRunLoop = nil;
}

- (void)_updateWriteWatcher {
    if (!watchedRunLoop || masterFd < 0) return;
    BOOL needWrite = ([pendingWriteData length] > 0);
    void *fdHandle = (void *)(intptr_t)masterFd;
    if (needWrite && !watchingWrite) {
        [watchedRunLoop addEvent:fdHandle type:ET_WDESC watcher:self forMode:NSDefaultRunLoopMode];
        [watchedRunLoop addEvent:fdHandle type:ET_WDESC watcher:self forMode:LTEventTrackingMode];
        [watchedRunLoop addEvent:fdHandle type:ET_WDESC watcher:self forMode:LTModalPanelMode];
        watchingWrite = YES;
    } else if (!needWrite && watchingWrite) {
        [watchedRunLoop removeEvent:fdHandle type:ET_WDESC forMode:NSDefaultRunLoopMode all:YES];
        [watchedRunLoop removeEvent:fdHandle type:ET_WDESC forMode:LTEventTrackingMode all:YES];
        [watchedRunLoop removeEvent:fdHandle type:ET_WDESC forMode:LTModalPanelMode all:YES];
        watchingWrite = NO;
    }
}

- (void)_stopReapTimer {
    if (reapTimerTarget) {
        [(LTWeakTimerTarget *)reapTimerTarget invalidateTarget];
        [reapTimerTarget release];
        reapTimerTarget = nil;
    }
    if (reapTimer) {
        [reapTimer invalidate];
        [reapTimer release];
        reapTimer = nil;
    }
}

- (void)_readCapturedExitStatus {
    if (statusReadFd < 0) return;
    int captured = 0;
    ssize_t n;
    do {
        n = read(statusReadFd, &captured, sizeof(captured));
    } while (n < 0 && errno == EINTR);
    if (n == (ssize_t)sizeof(captured)) {
        exitStatus = captured;
        exitStatusKnown = YES;
    }
    close(statusReadFd);
    statusReadFd = -1;
}

static void *lt_reap(void *child) {
    while (waitpid((pid_t)(intptr_t)child, NULL, 0) < 0 && errno == EINTR) {}
    return NULL;
}

- (BOOL)_reapChildWithTimeoutMs:(int)timeoutMs {
    if (childPid <= 0) {
        [self _readCapturedExitStatus];
        return YES;
    }
    int status = 0;
    int elapsed = 0;
    while (elapsed <= timeoutMs) {
        pid_t r = waitpid(childPid, &status, WNOHANG);
        if (r == childPid) {
            exitStatus = status;
            exitStatusKnown = YES;
            childPid = -1;
            [self _readCapturedExitStatus];
            return YES;
        }
        if (r < 0 && errno == ECHILD) {
            childPid = -1;
            [self _readCapturedExitStatus];
            return YES;
        }
        if (elapsed >= timeoutMs) break;
        usleep(5000);
        elapsed += 5;
    }
    return NO;
}

// A program that waits for a dead network folder does not die at once, even
// when killed. The window must not wait with it.
- (void)_killChild {
    kill(-childPid, SIGKILL);
    kill(childPid, SIGKILL);
    if ([self _reapChildWithTimeoutMs:200]) return;
    pthread_t thread;
    if (!pthread_create(&thread, NULL, lt_reap, (void *)(intptr_t)childPid)) pthread_detach(thread);
    childPid = -1;
}

- (void)stop {
    [self stopAndNotify:NO];
}

- (void)stopAndNotify:(BOOL)notify {
    BOOL wasRunning = running;

    [self _stopReapTimer];
    [self _unregisterRunLoop];

    if (masterFd >= 0) {
        close(masterFd);
        masterFd = -1;
    }
    [pendingWriteData setLength:0];

    if (childPid > 0) {
        // Send SIGHUP to entire session/process group first (graceful shell exit)
        kill(-childPid, SIGHUP);
        kill(childPid, SIGHUP);
        if (![self _reapChildWithTimeoutMs:100]) {
            kill(-childPid, SIGTERM);
            kill(childPid, SIGTERM);
            if (![self _reapChildWithTimeoutMs:120]) {
                [self _killChild];
            }
        }
    }

    running = NO;
    if (started) {
        exited = YES;
    }
    [self _readCapturedExitStatus];
    [self _setElevated:NO notify:(notify && wasRunning)];
    [self _setContainer:NULL notify:(notify && wasRunning)];
    [self _setRemoteHost:nil notify:(notify && wasRunning)];

    if (notify && wasRunning && delegate &&
        [delegate respondsToSelector:@selector(terminalSessionDidExit:status:)]) {
        [delegate terminalSessionDidExit:self status:exitStatus];
    }
}

- (BOOL)isRunning {
    return running;
}

- (BOOL)hasExited {
    return exited;
}

- (BOOL)isElevated {
    return running && elevated;
}

+ (BOOL)isProcStatusElevated:(NSString *)statusText exePath:(NSString *)exePath {
    if (!statusText || [statusText length] == 0) return NO;
    const char *utf8 = [statusText UTF8String];
    if (!utf8) return NO;
    const char *exeUtf8 = (exePath && [exePath length] > 0) ? [exePath UTF8String] : NULL;
    return lt_parse_proc_status_elevated(utf8, strlen(utf8), exeUtf8, NULL);
}

- (void)_setElevated:(BOOL)next notify:(BOOL)notify {
    if (elevated == next) return;
    elevated = next;
    if (notify && delegate &&
        [delegate respondsToSelector:@selector(terminalSession:didChangeElevated:)]) {
        [delegate terminalSession:self didChangeElevated:elevated];
    }
}

- (NSString *)containerID { return running ? containerID : nil; }
- (NSString *)containerName { return running ? containerName : nil; }
- (NSString *)remoteHost { return running ? remoteHost : nil; }
- (NSString *)osc7Host { return osc7Host; }
- (NSString *)osc7Directory { return osc7Directory; }

static NSCharacterSet *lt_hidden_format_charset(void) {
    static NSCharacterSet *hidden = nil;
    if (!hidden) {
        NSMutableCharacterSet *set = [[NSCharacterSet controlCharacterSet] mutableCopy];
        [set formUnionWithCharacterSet:[NSCharacterSet illegalCharacterSet]];
        [set addCharactersInRange:NSMakeRange(0x200b, 5)];  // ZWSP..RLM
        [set addCharactersInRange:NSMakeRange(0x2028, 7)];  // line/para sep + bidi overrides
        [set addCharactersInRange:NSMakeRange(0x2060, 16)]; // word joiner + bidi isolates
        hidden = set;
    }
    return hidden;
}

static NSString *lt_clean_remote_component(NSString *raw) {
    if (![raw isKindOfClass:[NSString class]] || ![raw length]) return nil;
    if ([raw rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) {
        return nil;
    }
    NSCharacterSet *hidden = lt_hidden_format_charset();
    NSString *cleaned = [[raw componentsSeparatedByCharactersInSet:hidden] componentsJoinedByString:@""];
    if (![cleaned length]) return nil;
    if ([cleaned rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) {
        return nil;
    }
    return cleaned;
}

static BOOL lt_all_ascii_digits(NSString *s) {
    NSUInteger len = [s length];
    if (!len) return NO;
    for (NSUInteger i = 0; i < len; i++) {
        unichar ch = [s characterAtIndex:i];
        if (ch < '0' || ch > '9') return NO;
    }
    return YES;
}

static BOOL lt_split_remote_target(NSString *target, NSString **outUser,
                                   NSString **outHost, BOOL *outBracketed) {
    if (outUser) *outUser = nil;
    if (outHost) *outHost = nil;
    if (outBracketed) *outBracketed = NO;
    if (![target isKindOfClass:[NSString class]] || ![target length]) return NO;

    NSString *work = target;
    BOOL isURI = ([work length] >= 6 &&
        [[work substringToIndex:6] caseInsensitiveCompare:@"ssh://"] == NSOrderedSame);
    if (isURI) {
        work = [work substringFromIndex:6];
        NSRange slash = [work rangeOfString:@"/"];
        if (slash.location != NSNotFound) {
            work = [work substringToIndex:slash.location];
        }
    }
    if ([work rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) {
        return NO;
    }

    NSString *userPart = nil;
    NSString *hostPart = work;
    NSRange at = [work rangeOfString:@"@" options:NSBackwardsSearch];
    if (at.location != NSNotFound) {
        userPart = [work substringToIndex:at.location];
        hostPart = [work substringFromIndex:at.location + 1];
        userPart = lt_clean_remote_component(userPart);
        if (!userPart || [userPart hasPrefix:@"-"]) return NO;
    }

    hostPart = lt_clean_remote_component(hostPart);
    if (!hostPart || ![hostPart length]) return NO;

    BOOL bracketed = NO;
    NSString *host = hostPart;
    if ([hostPart hasPrefix:@"["]) {
        NSRange close = [hostPart rangeOfString:@"]"];
        if (close.location == NSNotFound || close.location <= 1) return NO;
        host = [hostPart substringWithRange:NSMakeRange(1, close.location - 1)];
        NSString *tail = [hostPart substringFromIndex:close.location + 1];
        if ([tail length] > 0) {
            if (![tail hasPrefix:@":"] || !lt_all_ascii_digits([tail substringFromIndex:1])) return NO;
        }
        bracketed = YES;
    } else {
        NSRange firstColon = [hostPart rangeOfString:@":"];
        if (firstColon.location != NSNotFound) {
            NSRange lastColon = [hostPart rangeOfString:@":" options:NSBackwardsSearch];
            if (firstColon.location == lastColon.location) {
                NSString *port = [hostPart substringFromIndex:firstColon.location + 1];
                if (lt_all_ascii_digits(port)) {
                    host = [hostPart substringToIndex:firstColon.location];
                }
            }
        }
    }

    if (![host length] || [host hasPrefix:@"-"]) return NO;
    if (outUser) *outUser = userPart;
    if (outHost) *outHost = host;
    if (outBracketed) *outBracketed = bracketed;
    return YES;
}

static NSString *lt_truncate_middle(NSString *text, NSUInteger limit) {
    if ([text length] <= limit) return text;
    NSUInteger head = [text rangeOfComposedCharacterSequenceAtIndex:limit / 2].location;
    NSUInteger tail = NSMaxRange([text rangeOfComposedCharacterSequenceAtIndex:[text length] - limit / 2]);
    return [NSString stringWithFormat:@"%@…%@",
        [text substringToIndex:MIN(head, limit)],
        [text substringFromIndex:MAX(tail, [text length] - limit)]];
}

+ (NSString *)remoteHostOnlyForTarget:(NSString *)target {
    NSString *host = nil;
    if (!lt_split_remote_target(target, NULL, &host, NULL)) return nil;
    return [host lowercaseString];
}

+ (NSString *)remoteDisplayNameForTarget:(NSString *)target localUser:(NSString *)localUser {
    NSString *user = nil;
    NSString *host = nil;
    BOOL bracketed = NO;
    if (!lt_split_remote_target(target, &user, &host, &bracketed)) return nil;
    NSString *displayHost = bracketed ? [NSString stringWithFormat:@"[%@]", host] : host;
    NSString *shown = ([user length] && !([localUser length] && [user isEqualToString:localUser]))
        ? [NSString stringWithFormat:@"%@@%@", user, displayHost]
        : displayHost;
    return lt_truncate_middle(shown, LTMaxRemoteNameLength);
}

+ (BOOL)parseOsc7URL:(NSString *)url outHost:(NSString **)outHost outDirectory:(NSString **)outDirectory {
    if (outHost) *outHost = nil;
    if (outDirectory) *outDirectory = nil;
    if (![url isKindOfClass:[NSString class]]) return NO;
    if (![url length]) return YES;
    if ([url length] < 8 ||
        [[url substringToIndex:7] caseInsensitiveCompare:@"file://"] != NSOrderedSame) {
        return NO;
    }
    NSRange slash = [url rangeOfString:@"/" options:0 range:NSMakeRange(7, [url length] - 7)];
    if (slash.location == NSNotFound) return NO;
    NSString *host = [url substringWithRange:NSMakeRange(7, slash.location - 7)];
    if ([host length] > 0) {
        host = lt_clean_remote_component(host);
        if (!host) return NO;
    }
    NSString *encodedPath = [url substringFromIndex:slash.location];
    NSString *decoded = [encodedPath stringByRemovingPercentEncoding];
    if (!decoded || ![decoded hasPrefix:@"/"]) return NO;
    if ([decoded rangeOfCharacterFromSet:lt_hidden_format_charset()].location != NSNotFound ||
        [decoded rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location != NSNotFound) {
        return NO;
    }
    while ([decoded length] > 1 && [decoded hasSuffix:@"/"]) {
        decoded = [decoded substringToIndex:[decoded length] - 1];
    }
    if (outHost) *outHost = host;
    if (outDirectory) *outDirectory = decoded;
    return YES;
}

static NSString *lt_ssh_option_user(NSString *option) {
    NSString *trimmed = [option stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if ([trimmed length] < 5) return nil;
    if ([[trimmed substringToIndex:4] caseInsensitiveCompare:@"user"] != NSOrderedSame) return nil;
    unichar sep = [trimmed characterAtIndex:4];
    if (sep != '=' && sep != ' ' && sep != '\t') return nil;
    NSUInteger pos = 5;
    while (pos < [trimmed length]) {
        unichar ch = [trimmed characterAtIndex:pos];
        if (ch == ' ' || ch == '\t' || (sep != '=' && ch == '=')) {
            if (sep != '=' && ch == '=') sep = '=';
            pos++;
        } else {
            break;
        }
    }
    NSString *val = [[trimmed substringFromIndex:pos]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if ([val length] >= 2 && [val hasPrefix:@"\""] && [val hasSuffix:@"\""]) {
        val = [val substringWithRange:NSMakeRange(1, [val length] - 2)];
    }
    return [val length] ? val : nil;
}

+ (NSString *)sshDestinationForArguments:(NSArray *)args {
    if (![args isKindOfClass:[NSArray class]] || [args count] < 2) return nil;
    NSString *prog = [args objectAtIndex:0];
    if (![prog isKindOfClass:[NSString class]] ||
        ![[prog lastPathComponent] isEqualToString:@"ssh"]) {
        return nil;
    }

    static const char *const kValueFlags = "BbcDEeFIiJLlmOoPpQRSWw";
    static const char *const kZeroFlags = "46AaCfGgKkMNnqsTtVvXxYy";
    static const char *const kRejectValueFlags = "OWQ";

    NSString *explicitUser = nil;
    NSString *destination = nil;
    BOOL endOfOptions = NO;

    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *arg = [args objectAtIndex:i];
        if (![arg isKindOfClass:[NSString class]]) return nil;
        if (!endOfOptions && [arg isEqualToString:@"--"]) {
            endOfOptions = YES;
            continue;
        }
        if (!endOfOptions && [arg length] >= 2 && [arg hasPrefix:@"-"]) {
            NSUInteger len = [arg length];
            for (NSUInteger j = 1; j < len; j++) {
                unichar ch = [arg characterAtIndex:j];
                if (ch > 127) return nil;
                char c = (char)ch;
                // Non-interactive, query, background, or tunnel flags never represent a shell on a remote host.
                if (c == 'G' || c == 'V' || c == 'N' || c == 'f' || c == 'n' || c == 's' || c == 'T') {
                    return nil;
                }
                if (strchr(kRejectValueFlags, c) != NULL) {
                    return nil;
                }
                if (strchr(kValueFlags, c) != NULL) {
                    NSString *val = nil;
                    if (j + 1 < len) {
                        val = [arg substringFromIndex:j + 1];
                    } else if (i + 1 < [args count]) {
                        i++;
                        val = [args objectAtIndex:i];
                    } else {
                        return nil;
                    }
                    if (c == 'l' && ![explicitUser length] && [val length]) {
                        explicitUser = val;
                    } else if (c == 'o' && ![explicitUser length]) {
                        NSString *u = lt_ssh_option_user(val);
                        if ([u length]) explicitUser = u;
                    }
                    break; // Remainder of this token was consumed as the option's value.
                }
                if (strchr(kZeroFlags, c) == NULL) {
                    return nil; // Unknown option: fail closed rather than mistaking its argument for a host.
                }
            }
            continue;
        }
        destination = arg;
        break;
    }

    if (![destination length] || [destination hasPrefix:@"-"]) return nil;
    if ([explicitUser length]) {
        NSString *existingUser = nil;
        NSString *parsedHost = nil;
        BOOL bracketed = NO;
        if (!lt_split_remote_target(destination, &existingUser, &parsedHost, &bracketed)) return nil;
        if (![existingUser length]) {
            NSString *cleanUser = lt_clean_remote_component(explicitUser);
            if (!cleanUser || [cleanUser hasPrefix:@"-"]) return nil;
            if ([destination length] >= 6 &&
                [[destination substringToIndex:6] caseInsensitiveCompare:@"ssh://"] == NSOrderedSame) {
                destination = [NSString stringWithFormat:@"ssh://%@@%@",
                    cleanUser, [destination substringFromIndex:6]];
            } else {
                destination = [NSString stringWithFormat:@"%@@%@", cleanUser, destination];
            }
        }
    }
    return [LTSession remoteHostOnlyForTarget:destination] ? destination : nil;
}

static BOOL lt_pid_has_tty_stdio(pid_t pid) {
    for (int fd = 0; fd <= 1; fd++) {
        char path[64];
        struct stat st;
        snprintf(path, sizeof(path), "/proc/%ld/fd/%d", (long)pid, fd);
        if (stat(path, &st) != 0 || !S_ISCHR(st.st_mode)) return NO;
    }
    return YES;
}

static NSArray *lt_read_cmdline_args(pid_t pid) {
    char path[64], buf[8192];
    snprintf(path, sizeof(path), "/proc/%ld/cmdline", (long)pid);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return nil;
    size_t total = 0;
    while (total < sizeof(buf)) {
        ssize_t n = read(fd, buf + total, sizeof(buf) - total);
        if (n > 0) total += (size_t)n;
        else if (n < 0 && errno == EINTR) continue;
        else break;
    }
    close(fd);
    if (total == 0) return nil;
    NSMutableArray *args = [NSMutableArray array];
    size_t pos = 0;
    while (pos < total) {
        size_t start = pos;
        while (pos < total && buf[pos] != '\0') pos++;
        size_t len = pos - start;
        if (len > 0) {
            NSString *arg = [[NSString alloc] initWithBytes:buf + start length:len encoding:NSUTF8StringEncoding];
            if (!arg) arg = [[NSString alloc] initWithBytes:buf + start length:len encoding:NSISOLatin1StringEncoding];
            if (arg) {
                [args addObject:arg];
                [arg release];
            }
        }
        pos++;
    }
    return args;
}

- (void)_setRemoteHost:(NSString *)next notify:(BOOL)notify {
    if (!next) remoteClient = 0;
    if (next == remoteHost || [next isEqual:remoteHost]) return;
    [remoteHost release];
    remoteHost = [next copy];
    if (notify && [delegate respondsToSelector:@selector(terminalSessionDidChangeRemote:)]) {
        [delegate terminalSessionDidChangeRemote:self];
    }
}

- (BOOL)_shouldLookForRemoteInGroup:(pid_t)group {
    if (group != remoteGroup) return YES;
    if (remoteClient) return getpgid(remoteClient) != remoteClientGroup;
    return [NSDate timeIntervalSinceReferenceDate] - remoteLookedAt >= 1 && lastActivity >= remoteLookedAt;
}

- (void)_lookForRemoteIn:(const pid_t *)pids count:(int)count group:(pid_t)group notify:(BOOL)notify {
    remoteGroup = group;
    remoteLookedAt = [NSDate timeIntervalSinceReferenceDate];
    NSString *found = nil;
    pid_t foundPid = 0;
    for (int i = 0; i < count && !found; i++) {
        if (!LMContainerIsProgram(pids[i], "ssh")) continue;
        if (!lt_pid_has_tty_stdio(pids[i])) continue;
        NSString *dest = [LTSession sshDestinationForArguments:lt_read_cmdline_args(pids[i])];
        if (!dest) continue;
        found = dest;
        foundPid = pids[i];
    }
    remoteClient = foundPid;
    remoteClientGroup = foundPid ? getpgid(foundPid) : 0;
    [self _setRemoteHost:found notify:notify];
}

- (void)_setContainer:(const LMContainerHelper *)found notify:(BOOL)notify {
    if (!found) containerClient = 0;
    NSString *next = found ? [NSString stringWithUTF8String:found->container] : nil;
    if (next == containerID || [next isEqual:containerID]) return;
    [containerID release];
    containerID = [next copy];
    [containerName release];
    // A name that is no text, or was cut inside a letter, is not known.
    containerName = found && found->name[0] ? [[NSString alloc] initWithUTF8String:found->name] : nil;
    if (notify && [delegate respondsToSelector:@selector(terminalSessionDidChangeContainer:)])
        [delegate terminalSessionDidChangeContainer:self];
}

// Whether to look for a container again. A program that is joined to one stays so until it ends or leaves the
// foreground. `podman` joins some time after it starts, once an image has come for example, and a script can run
// it at any time, but not without a sign on the screen. A tab at rest is not looked at.
- (BOOL)_shouldLookForContainerInGroup:(pid_t)group {
    if (group != containerGroup) return YES;
    if (containerClient) return getpgid(containerClient) != containerClientGroup;
    return [NSDate timeIntervalSinceReferenceDate] - containerLookedAt >= 1 &&
        (containerExpected || lastActivity >= containerLookedAt);
}

- (void)_lookForContainerIn:(const pid_t *)pids count:(int)count group:(pid_t)group notify:(BOOL)notify {
    LMContainerHelper helper, *found = NULL;
    containerGroup = group;
    containerLookedAt = [NSDate timeIntervalSinceReferenceDate];
    containerExpected = NO;
    for (int i = 0; i < count && !found; i++) {
        if (!LMContainerIsProgram(pids[i], "podman")) continue;
        containerExpected = YES;
        if (!LMContainerOfClient(pids[i], &helper)) continue;
        found = &helper;
        containerClient = pids[i];
        containerClientGroup = getpgid(pids[i]);
    }
    [self _setContainer:found notify:notify];
}

// A persistent shell owns a different PTY from the attached display client.
// Linux exposes its foreground process group in field 8, after the comm field
// (which may itself contain spaces and parentheses).
static BOOL lt_pid_terminal(pid_t pid, int *tty, pid_t *group) {
    if (pid <= 0) return NO;
    char path[64], buf[1024];
    snprintf(path, sizeof(path), "/proc/%ld/stat", (long)pid);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return NO;
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return NO;
    buf[n] = 0;
    char *end = strrchr(buf, ')');
    return end && sscanf(end + 1, " %*c %*d %*d %*d %d %d", tty, group) == 2;
}

+ (pid_t)foregroundGroupForShell:(pid_t)pid {
    int tty;
    pid_t group;
    return lt_pid_terminal(pid, &tty, &group) ? group : -1;
}

- (pid_t)foregroundGroup {
    if (!running || masterFd < 0) return -1;
    return paneShellPid ? [LTSession foregroundGroupForShell:paneShellPid] : tcgetpgrp(masterFd);
}

+ (NSString *)directoryOfProcess:(pid_t)pid {
    if (pid <= 0) return nil;
    NSString *path = [[NSFileManager defaultManager] pathContentOfSymbolicLinkAtPath:
        [NSString stringWithFormat:@"/proc/%d/cwd", (int)pid]];
    return [path isAbsolutePath] ? path : nil;
}

+ (NSString *)commandNameForProcess:(pid_t)pid {
    if (pid <= 0) return nil;
    char path[64], buf[64];
    snprintf(path, sizeof(path), "/proc/%d/comm", (int)pid);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return nil;
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return nil;
    while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r' || buf[n - 1] == ' ' || buf[n - 1] == '\t')) n--;
    buf[n] = 0;
    if (n <= 0) return nil;
    NSString *name = [NSString stringWithUTF8String:buf];
    return [name length] ? name : nil;
}

// The modes of the PTY that the person's keys end up in, and who reads there.
- (BOOL)getModes:(struct termios *)tio group:(pid_t *)group {
    if (!running || masterFd < 0) return NO;
    if (!paneShellPid) {
        if (tcgetattr(masterFd, tio)) return NO;
        *group = tcgetpgrp(masterFd);
        return YES;
    }
    // The attached client keeps its own PTY raw at all times. Only the
    // shell's PTY, on the session server, shows whether input is hidden.
    int tty = 0;
    if (!lt_pid_terminal(paneShellPid, &tty, group)) return NO;
    int major = (tty >> 8) & 0xfff;
    int minor = (tty & 0xff) | ((tty >> 12) & 0xfff00);
    if (major < 136 || major > 143) return NO;
    char path[64];
    snprintf(path, sizeof(path), "/dev/pts/%d", minor + (major - 136) * 256);
    int fd = open(path, O_RDONLY | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return NO;
    int failed = tcgetattr(fd, tio);
    close(fd);
    return !failed;
}

// Readline, ZLE, fish and full-screen programs turn echo off too, because they
// draw the text themselves. They also stop the kernel from turning Return into a
// newline (ZLE swaps the two), which programs that read a password do not.
static BOOL lt_draws_its_input(const struct termios *tio) {
    return !(tio->c_lflag & ICANON) && (!(tio->c_iflag & ICRNL) || (tio->c_iflag & INLCR));
}

- (LTInputState)inputState {
    struct termios tio;
    pid_t group = -1;
    if (![self getModes:&tio group:&group]) return LTInputHidden;
    BOOL shell = lt_pid_is_interactive_shell(group);
    if (tio.c_lflag & ECHO) return shell && (tio.c_lflag & ICANON) ? LTInputPrompt : LTInputBusy;
    return shell && lt_draws_its_input(&tio) ? LTInputPrompt : LTInputHidden;
}

- (BOOL)isReadingPassword {
    if (!running) return NO;
    struct termios tio;
    pid_t group = -1;
    if ([self getModes:&tio group:&group]) {
        if (tio.c_lflag & ECHO) return NO;
        if (!lt_draws_its_input(&tio)) return YES;
        if (lt_pid_is_interactive_shell(group)) return NO;
    }
    // ssh and tmux pass every key on, and the other side alone knows whether it
    // shows them. What it asks for is on the line, before the cursor.
    NSString *line = [self textInVirtualRow:[self scrollbackCount] + cursorPos.row startCol:0
                                     endCol:cursorPos.col - 1 trimTrailing:YES];
    return [line rangeOfString:@"\\b(password|passphrase|passcode|verification code|pin)\\b[^:]{0,80}:[\\s*•]*$"
                       options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].location != NSNotFound;
}

- (void)setPaneShellPid:(pid_t)pid {
    paneShellPid = pid;
}

- (void)_refreshForegroundNotify:(BOOL)notify {
    if (!running || masterFd < 0 || childPid <= 0) {
        [self _setElevated:NO notify:notify];
        [self _setContainer:NULL notify:notify];
        [self _setRemoteHost:nil notify:notify];
        return;
    }
    pid_t shell = paneShellPid ?: childPid;
    pid_t group = [self foregroundGroup];
    if (group <= 0) group = shell;
    BOOL lookContainer = [self _shouldLookForContainerInGroup:group];
    BOOL lookRemote = [self _shouldLookForRemoteInGroup:group];
    // Fast path: the leader alone often tells.
    BOOL next = lt_pid_is_elevated(group, shell);
    if (!next || lookContainer || lookRemote) {
        pid_t pids[kMaxScan];
        int count = lt_foreground_pids(group, shell, pids);
        for (int i = 1; i < count && !next; i++) next = lt_pid_is_elevated(pids[i], shell);
        if (lookContainer) [self _lookForContainerIn:pids count:count group:group notify:notify];
        if (lookRemote) [self _lookForRemoteIn:pids count:count group:group notify:notify];
    }
    [self _setElevated:next notify:notify];
}

- (int)exitStatus {
    return exitStatus;
}

- (BOOL)isExitStatusKnown {
    return exited && exitStatusKnown;
}

- (pid_t)childPid {
    return childPid;
}

- (int)masterFd {
    return masterFd;
}

- (NSString *)terminalPath {
    char path[64];
    if (!running || masterFd < 0 || ptsname_r(masterFd, path, sizeof(path))) return nil;
    return [NSString stringWithUTF8String:path];
}

// --- Geometry & I/O ---

- (int)rows {
    return rows;
}

- (int)cols {
    return cols;
}

// libvterm 0.3.3 reads in front of its cells when the top row continues a line that has
// scrolled off. The scrollback knows that such a line goes on.
- (void)_forgetLineAboveScreen {
    ((VTermLineInfo *)vterm_state_get_lineinfo(vstate, 0))->continuation = 0;
}

// Another number of rows, each kept as it is: reflow would lose what is left of a wrapped
// line that no longer fits, end the whole app if the cursor was in it, and otherwise move
// the cursor up when the row above it is full.
- (void)_setRowCount:(int)count {
    int before = rows;
    if (count == before) return;
    BOOL *joined = calloc((size_t)before, sizeof(BOOL));
    for (int row = 0; joined && row < before; row++) joined[row] = vterm_state_get_lineinfo(vstate, row)->continuation;
    rowsMoved = 0;
    resizing = YES;
    // The shell's screen under another one keeps its line breaks this way.
    vterm_screen_enable_reflow(vscreen, altScreen && count > before);
    vterm_set_size(vt, count, cols);
    vterm_screen_enable_reflow(vscreen, true);
    resizing = NO;
    // Without reflow libvterm forgets which rows continue the one before.
    int shift = count < before ? -rowsMoved : rowsMoved;
    for (int row = 1; joined && !altScreen && row < before; row++)
        if (row + shift > 0 && row + shift < count)
            ((VTermLineInfo *)vterm_state_get_lineinfo(vstate, row + shift))->continuation = joined[row];
    free(joined);
}

// Lines wrap anew on a screen with room for them all.
- (void)_resizeScreenToRows:(int)newRows cols:(int)newCols {
    int oldRows = rows;
    [self _forgetLineAboveScreen];
    if (newCols != cols) {
        keepsScrollback = YES;
        BOOL wrapped = altScreen;
        for (int row = 1; row < oldRows; row++) wrapped |= vterm_state_get_lineinfo(vstate, row)->continuation;
        [self _setRowCount:oldRows * ((cols + newCols - 1) / newCols + 1)];
        if (!wrapped) { // no row is full then, see above
            vterm_screen_enable_reflow(vscreen, false);
            vterm_set_size(vt, rows, cols + 1);
            vterm_screen_enable_reflow(vscreen, true);
        }
        vterm_set_size(vt, rows, newCols);
        keepsScrollback = NO;
        [self _setRowCount:MIN(oldRows, newRows)];
    }
    [self _setRowCount:newRows];
}

- (void)resizeToRows:(int)newRows
                cols:(int)newCols
          pixelWidth:(int)pxWidth
         pixelHeight:(int)pxHeight {
    if (newRows < 1) newRows = 1;
    if (newCols < 2) newCols = 2;
    if (newRows == rows && newCols == cols) {
        return;
    }

    if (vt) {
        [self _resizeScreenToRows:newRows cols:newCols];
        vterm_screen_flush_damage(vscreen);
        vterm_state_get_cursorpos(vstate, &cursorPos);
    }
    rows = newRows;
    cols = newCols;

    if (masterFd >= 0) {
        struct winsize ws;
        memset(&ws, 0, sizeof(ws));
        ws.ws_row = (unsigned short)rows;
        ws.ws_col = (unsigned short)cols;
        ws.ws_xpixel = (unsigned short)(pxWidth > 0 ? pxWidth : 0);
        ws.ws_ypixel = (unsigned short)(pxHeight > 0 ? pxHeight : 0);
        (void)ioctl(masterFd, TIOCSWINSZ, &ws);
    }

    dirtyPending = YES;
    [self _flushDirtyNotifications];
}

- (void)writeBytes:(const char *)bytes length:(size_t)length {
    if (!running || masterFd < 0 || !bytes || length == 0) {
        return;
    }

    if ([pendingWriteData length] > 0) {
        [pendingWriteData appendBytes:bytes length:length];
        [self _flushPendingWrites];
        return;
    }

    size_t offset = 0;
    while (offset < length) {
        ssize_t n = write(masterFd, bytes + offset, length - offset);
        if (n > 0) {
            offset += (size_t)n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            [pendingWriteData appendBytes:(bytes + offset) length:(length - offset)];
            [self _updateWriteWatcher];
            return;
        } else {
            // EIO / EPIPE / EBADF -> child closed slave
            [self _handleEOFOrExit];
            return;
        }
    }
}

- (void)_flushPendingWrites {
    if (!running || masterFd < 0 || [pendingWriteData length] == 0) {
        [self _updateWriteWatcher];
        return;
    }

    const char *buf = (const char *)[pendingWriteData bytes];
    NSUInteger len = [pendingWriteData length];
    NSUInteger offset = 0;

    while (offset < len) {
        ssize_t n = write(masterFd, buf + offset, len - offset);
        if (n > 0) {
            offset += (NSUInteger)n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            break;
        } else {
            [pendingWriteData setLength:0];
            [self _updateWriteWatcher];
            [self _handleEOFOrExit];
            return;
        }
    }

    if (offset > 0) {
        [pendingWriteData replaceBytesInRange:NSMakeRange(0, offset) withBytes:NULL length:0];
    }
    [self _updateWriteWatcher];
}

- (void)writeString:(NSString *)text {
    if (!text || [text length] == 0) return;
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (data && [data length] > 0) {
        [self writeBytes:(const char *)[data bytes] length:[data length]];
    }
}

- (BOOL)typeVisibly:(NSString *)line {
    if (!running || ![line length]) return NO;
    [self pollIO];
    VTermPos at = cursorPos;
    NSUInteger first = NSMaxRange([line rangeOfComposedCharacterSequenceAtIndex:0]);
    NSString *probe = [line substringToIndex:first];
    [self writeString:probe];
    for (int waited = 0; waited < 600 && running; waited += 10) {
        usleep(10000);
        [self pollIO];
        if (cursorPos.row == at.row && cursorPos.col == at.col) continue;
        VTermScreenCell cell;
        if (!vterm_screen_get_cell(vscreen, at, &cell)) continue;
        NSMutableString *shown = [NSMutableString string];
        lt_append_codepoint_utf16(shown, cell.chars[0]);
        // The prompt's own trailing space cannot pass for a leading one.
        if (![shown length] || ![probe hasPrefix:shown]) continue;
        [self writeString:[line substringFromIndex:first]];
        return YES;
    }
    [self writeBytes:"\x7f" length:1];
    return NO;
}

- (void)sendKey:(VTermKey)key modifiers:(VTermModifier)mod {
    if (!vt || !running) return;
    vterm_keyboard_key(vt, key, mod);
}

- (void)sendUnichar:(uint32_t)codepoint modifiers:(VTermModifier)mod {
    if (!vt || !running) return;
    vterm_keyboard_unichar(vt, codepoint, mod);
}

- (void)pasteText:(NSString *)text {
    if (!vt || !running || !text || [text length] == 0) return;

    // Normalize CRLF and LF to CR for terminal input.
    NSMutableString *normalized = [NSMutableString stringWithString:text];
    [normalized replaceOccurrencesOfString:@"\r\n"
                                withString:@"\r"
                                   options:0
                                     range:NSMakeRange(0, [normalized length])];
    [normalized replaceOccurrencesOfString:@"\n"
                                withString:@"\r"
                                   options:0
                                     range:NSMakeRange(0, [normalized length])];

    NSData *utf8 = [normalized dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8 || [utf8 length] == 0) return;

    vterm_keyboard_start_paste(vt);
    [self writeBytes:(const char *)[utf8 bytes] length:[utf8 length]];
    vterm_keyboard_end_paste(vt);
}

- (void)sendMouseMoveRow:(int)row col:(int)col modifiers:(VTermModifier)mod {
    if (!vt || !running || mouseMode == VTERM_PROP_MOUSE_NONE) return;
    vterm_mouse_move(vt, row, col, mod);
}

- (void)sendMouseButton:(int)button pressed:(BOOL)pressed modifiers:(VTermModifier)mod {
    if (!vt || !running || mouseMode == VTERM_PROP_MOUSE_NONE) return;
    vterm_mouse_button(vt, button, pressed ? true : false, mod);
}

- (void)setFocus:(BOOL)focused {
    if (!vstate || !running) return;
    if (focused) {
        vterm_state_focus_in(vstate);
    } else {
        vterm_state_focus_out(vstate);
    }
}

- (void)feedOutputBytes:(const char *)bytes length:(size_t)length {
    if (!vt || !bytes || length == 0) return;
    vterm_input_write(vt, bytes, length);
    vterm_screen_flush_damage(vscreen);
    vterm_state_get_cursorpos(vstate, &cursorPos);
    [self _flushDirtyNotifications];
}

- (void)_drainRead {
    if (!running || masterFd < 0) return;

    char buf[16384];
    int iterations = 0;
    BOOL eofHit = NO;

    // Cap per-turn read to 256 KB so massive output bursts never starve the UI.
    while (iterations < 16) {
        ssize_t n = read(masterFd, buf, sizeof(buf));
        if (n > 0) {
            if (vt) {
                vterm_input_write(vt, buf, (size_t)n);
            }
            iterations++;
        } else if (n == 0) {
            eofHit = YES;
            break;
        } else {
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                break;
            }
            // Linux PTY returns EIO when the slave side closes.
            eofHit = YES;
            break;
        }
    }

    if (vscreen && vstate) {
        vterm_screen_flush_damage(vscreen);
        vterm_state_get_cursorpos(vstate, &cursorPos);
    }
    if (iterations) {
        lastActivity = [NSDate timeIntervalSinceReferenceDate];
        [self _paceReapTimer];
    }
    [self _flushDirtyNotifications];

    if (eofHit) {
        [self _handleEOFOrExit];
    }
}

- (void)_handleEOFOrExit {
    if (!running) return;

    [self _stopReapTimer];
    [self _unregisterRunLoop];

    if (masterFd >= 0) {
        close(masterFd);
        masterFd = -1;
    }
    [pendingWriteData setLength:0];

    if (childPid > 0) {
        // Reap immediately if exited, or briefly wait so zombie never lingers
        if (![self _reapChildWithTimeoutMs:50]) {
            kill(-childPid, SIGHUP);
            if (![self _reapChildWithTimeoutMs:50]) {
                [self _killChild];
            }
        }
    }

    running = NO;
    exited = YES;
    [self _readCapturedExitStatus];
    [self _setElevated:NO notify:YES];
    [self _setContainer:NULL notify:YES];
    [self _setRemoteHost:nil notify:YES];

    if (delegate && [delegate respondsToSelector:@selector(terminalSessionDidExit:status:)]) {
        [delegate terminalSessionDidExit:self status:exitStatus];
    }
}

- (void)_checkChildExitTimer {
    if (!running || childPid <= 0) return;
    int status = 0;
    pid_t r = waitpid(childPid, &status, WNOHANG);
    if (r == childPid) {
        exitStatus = status;
        exitStatusKnown = YES;
        childPid = -1;
        // Drain any remaining buffered output before marking exited
        [self _drainRead];
        if (running) {
            [self _handleEOFOrExit];
        }
    } else if (r < 0 && errno == ECHILD) {
        childPid = -1;
        [self _drainRead];
        if (running) {
            [self _handleEOFOrExit];
        }
    } else {
        [self _refreshForegroundNotify:YES];
        [self _paceReapTimer];
    }
}

- (void)pollIO {
    if (!running) return;
    [self _flushPendingWrites];
    [self _drainRead];
    if (running) {
        [self _checkChildExitTimer];
    }
}

// --- RunLoopEvents protocol ---

- (void)receivedEvent:(void *)data
                 type:(RunLoopEventType)type
                extra:(void *)extra
              forMode:(NSString *)mode {
    (void)data;
    (void)extra;
    (void)mode;
    if (type == ET_RDESC) {
        [self _drainRead];
    } else if (type == ET_WDESC) {
        [self _flushPendingWrites];
    }
}

// --- libvterm callback handlers ---

- (void)_handleVTermOutput:(const char *)bytes length:(size_t)len {
    [self writeBytes:bytes length:len];
}

- (int)_handleDamage:(VTermRect)rect {
    (void)rect;
    dirtyPending = YES;
    return 1;
}

- (int)_handleMoveRect:(VTermRect)dest src:(VTermRect)src {
    (void)dest;
    (void)src;
    dirtyPending = YES;
    return 1;
}

- (int)_handleMoveCursor:(VTermPos)pos oldPos:(VTermPos)oldPos visible:(int)visible {
    (void)oldPos;
    cursorPos = pos;
    cursorVisible = (visible != 0);
    dirtyPending = YES;
    return 1;
}

- (int)_handleSetTermProp:(VTermProp)prop valuePtr:(const void *)valPtr {
    const VTermValue *val = (const VTermValue *)valPtr;
    if (!val) return 0;

    switch (prop) {
        case VTERM_PROP_CURSORVISIBLE:
            cursorVisible = (val->boolean != 0);
            dirtyPending = YES;
            return 1;

        case VTERM_PROP_CURSORBLINK:
            cursorBlink = (val->boolean != 0);
            dirtyPending = YES;
            return 1;

        case VTERM_PROP_CURSORSHAPE:
            cursorShape = val->number;
            dirtyPending = YES;
            return 1;

        case VTERM_PROP_ALTSCREEN: {
            BOOL nextAlt = (val->boolean != 0);
            if (nextAlt != altScreen) {
                // The shell's screen is resized too while another one covers it.
                if (nextAlt) [self _forgetLineAboveScreen];
                altScreen = nextAlt;
                dirtyPending = YES;
                if (delegate &&
                    [delegate respondsToSelector:@selector(terminalSession:didChangeAltScreen:)]) {
                    [delegate terminalSession:self didChangeAltScreen:altScreen];
                }
            }
            return 1;
        }

        case VTERM_PROP_TITLE: {
            if (val->string.initial) {
                [pendingTitleBytes setLength:0];
            }
            // A title that never ends, from a binary file for one, must not fill the memory.
            if (val->string.str && [pendingTitleBytes length] < LTMaxTitleBytes) {
                [pendingTitleBytes appendBytes:val->string.str
                                        length:MIN(val->string.len, LTMaxTitleBytes - [pendingTitleBytes length])];
            }
            if (val->string.final) {
                NSString *newTitle = nil;
                if ([pendingTitleBytes length] > 0) {
                    newTitle = [[NSString alloc] initWithData:pendingTitleBytes
                                                     encoding:NSUTF8StringEncoding];
                    if (!newTitle) {
                        newTitle = [[NSString alloc] initWithData:pendingTitleBytes
                                                         encoding:NSISOLatin1StringEncoding];
                    }
                }
                if (!newTitle || [newTitle length] == 0) {
                    [newTitle release];
                    newTitle = [@"Terminal" retain];
                }
                if (![newTitle isEqualToString:terminalTitle]) {
                    [terminalTitle release];
                    terminalTitle = [newTitle retain];
                    if (delegate &&
                        [delegate respondsToSelector:@selector(terminalSession:didChangeTitle:)]) {
                        [delegate terminalSession:self didChangeTitle:terminalTitle];
                    }
                }
                [newTitle release];
                [pendingTitleBytes setLength:0];
            }
            return 1;
        }

        case VTERM_PROP_MOUSE:
            mouseMode = val->number;
            return 1;

        case VTERM_PROP_REVERSE:
            screenReversed = (val->boolean != 0);
            dirtyPending = YES;
            return 1;

        case VTERM_PROP_FOCUSREPORT:
            focusReporting = (val->boolean != 0);
            return 1;

        default:
            return 0;
    }
}

- (int)_handleOscFallback:(int)command
                      str:(const char *)str
                   length:(size_t)len
                  initial:(BOOL)initial
                    final:(BOOL)final {
    if (command != 7) return 0;
    if (initial) {
        [pendingOscBytes setLength:0];
        pendingOscOverflow = NO;
    }
    if (!pendingOscOverflow && str && len > 0) {
        if ([pendingOscBytes length] + len > LTMaxTitleBytes) {
            pendingOscOverflow = YES;
        } else {
            [pendingOscBytes appendBytes:str length:len];
        }
    }
    if (final) {
        if (!pendingOscOverflow) {
            NSString *url = [pendingOscBytes length] > 0
                ? [[[NSString alloc] initWithData:pendingOscBytes encoding:NSUTF8StringEncoding] autorelease]
                : @"";
            NSString *nextHost = nil;
            NSString *nextDir = nil;
            if (url && [LTSession parseOsc7URL:url outHost:&nextHost outDirectory:&nextDir]) {
                BOOL hostChanged = !(nextHost == osc7Host || [nextHost isEqual:osc7Host]);
                BOOL dirChanged = !(nextDir == osc7Directory || [nextDir isEqual:osc7Directory]);
                if (hostChanged || dirChanged) {
                    [osc7Host release];
                    osc7Host = [nextHost copy];
                    [osc7Directory release];
                    osc7Directory = [nextDir copy];
                    if (delegate &&
                        [delegate respondsToSelector:@selector(terminalSession:didChangeTitle:)]) {
                        [delegate terminalSession:self didChangeTitle:[self terminalTitle]];
                    }
                }
            }
        }
        [pendingOscBytes setLength:0];
        pendingOscOverflow = NO;
    }
    return 1;
}

- (int)_handleBell {
    if (delegate && [delegate respondsToSelector:@selector(terminalSessionDidBell:)]) {
        [delegate terminalSessionDidBell:self];
    }
    return 1;
}

- (int)_handleResizeRows:(int)r cols:(int)c {
    rows = r;
    cols = c;
    dirtyPending = YES;
    return 1;
}

static BOOL lt_blank_cell(const VTermScreenCell *cell) {
    static const VTermScreenCellAttrs plain;
    return !cell->chars[0] && cell->width == 1 && VTERM_COLOR_IS_DEFAULT_BG(&cell->bg) &&
        !memcmp(&cell->attrs, &plain, sizeof(plain));
}

- (NSUInteger)scrollbackCellCount {
    NSUInteger total = 0;
    for (NSUInteger i = 0; i < sbCount; i++) total += (NSUInteger)sbLines[(sbHead + i) % sbCapacity].kept;
    return total;
}

- (int)_handlePushLineCols:(int)lineCols cells:(const VTermScreenCell *)cells {
    if (!sbLines || sbCapacity == 0 || lineCols <= 0 || !cells) {
        return 0;
    }

    // Most lines are mostly empty, and a cell takes 40 bytes. Keep what was written.
    int kept = lineCols;
    while (kept > 0) {
        VTermScreenCell cell = cells[kept - 1];
        cell.attrs.reverse ^= screenReversed;
        if (!lt_blank_cell(&cell)) break;
        kept--;
    }
    VTermScreenCell *copy = (VTermScreenCell *)malloc((size_t)MAX(kept, 1) * sizeof(VTermScreenCell));
    if (!copy) {
        return 0;
    }
    memcpy(copy, cells, (size_t)kept * sizeof(VTermScreenCell));
    // libvterm combines the cell's SGR reverse with the screen mode. Keep
    // the SGR bit alone so history responds to later changes to that mode.
    if (screenReversed) {
        for (int c = 0; c < kept; c++) copy[c].attrs.reverse ^= 1;
    }

    // libvterm has already shifted line info when it pushes the old top
    // row. Row zero tells us whether the *next* row continues this one.
    // Resizing pushes several rows before it moves any.
    BOOL cont = NO;
    int next = resizing ? ++rowsMoved : 0;
    if (vstate && !(resizing && altScreen)) {
        const VTermLineInfo *info = vterm_state_get_lineinfo(vstate, next);
        if (info && info->continuation) {
            cont = YES;
        }
    }

    NSUInteger slot;
    if (sbCount == sbCapacity) {
        slot = sbHead;
        if (sbLines[slot].cells) {
            free(sbLines[slot].cells);
        }
        sbHead = (sbHead + 1) % sbCapacity;
        evictedLines++;
    } else {
        slot = (sbHead + sbCount) % sbCapacity;
        sbCount++;
    }

    sbLines[slot].cols = lineCols;
    sbLines[slot].kept = kept;
    sbLines[slot].continuesToNext = cont;
    sbLines[slot].cells = copy;
    pushedLinesBatch++;
    dirtyPending = YES;
    return 1;
}

- (int)_handlePopLineCols:(int)lineCols cells:(VTermScreenCell *)cells {
    if (!sbLines || sbCount == 0 || !cells || lineCols <= 0) {
        return 0;
    }

    NSUInteger slot = (sbHead + sbCount - 1) % sbCapacity;
    LTScrollbackLine *line = &sbLines[slot];
    if (keepsScrollback || line->kept > lineCols) return 0; // the screen would cut it off
    int copyCols = line->kept;

    if (line->cells && copyCols > 0) {
        memcpy(cells, line->cells, (size_t)copyCols * sizeof(VTermScreenCell));
    }
    int c;
    for (c = copyCols; c < lineCols; c++) {
        memset(&cells[c], 0, sizeof(VTermScreenCell));
        cells[c].width = 1;
        cells[c].fg.type = VTERM_COLOR_DEFAULT_FG;
        cells[c].bg.type = VTERM_COLOR_DEFAULT_BG;
    }
    if (screenReversed) {
        for (int c = 0; c < lineCols; c++) cells[c].attrs.reverse ^= 1;
    }

    if (line->cells) {
        free(line->cells);
        line->cells = NULL;
    }
    line->cols = 0;
    line->continuesToNext = NO;
    sbCount--;
    rowsMoved++;
    dirtyPending = YES;
    return 1;
}

- (int)_handleClearScrollback {
    [self clearScrollback];
    return 1;
}

- (void)_flushDirtyNotifications {
    if (pushedLinesBatch > 0) {
        NSUInteger pushed = pushedLinesBatch;
        pushedLinesBatch = 0;
        if (delegate &&
            [delegate respondsToSelector:@selector(terminalSession:didScrollbackPushLines:)]) {
            [delegate terminalSession:self didScrollbackPushLines:pushed];
        }
    }
    if (dirtyPending) {
        dirtyPending = NO;
        if (delegate && [delegate respondsToSelector:@selector(terminalSessionDidUpdate:)]) {
            [delegate terminalSessionDidUpdate:self];
        }
    }
}

// --- Terminal state accessors ---

- (NSString *)terminalTitle {
    return terminalTitle ? terminalTitle : @"Terminal";
}

- (BOOL)isAltScreen {
    return altScreen;
}

- (BOOL)isCursorVisible {
    return cursorVisible;
}

- (BOOL)isCursorBlink {
    return cursorBlink;
}

- (int)cursorShape {
    return cursorShape;
}

- (VTermPos)cursorPos {
    return cursorPos;
}

- (int)mouseMode {
    return mouseMode;
}

- (BOOL)isScreenReversed {
    return screenReversed;
}

- (BOOL)isFocusReporting {
    return focusReporting;
}

// --- Screen & scrollback inspection ---

- (NSUInteger)evictedLines {
    return evictedLines;
}

- (NSUInteger)scrollbackCount {
    return altScreen ? 0 : sbCount;
}

- (NSUInteger)totalVirtualRows {
    return altScreen ? (NSUInteger)rows : (sbCount + (NSUInteger)rows);
}

- (void)clearScrollback {
    if (sbLines && sbCount > 0) {
        NSUInteger i;
        for (i = 0; i < sbCount; i++) {
            NSUInteger slot = (sbHead + i) % sbCapacity;
            if (sbLines[slot].cells) {
                free(sbLines[slot].cells);
                sbLines[slot].cells = NULL;
            }
            sbLines[slot].cols = 0;
            sbLines[slot].continuesToNext = NO;
        }
    }
    sbHead = 0;
    sbCount = 0;
    pushedLinesBatch = 0;

    if (delegate &&
        [delegate respondsToSelector:@selector(terminalSessionDidClearScrollback:)]) {
        [delegate terminalSessionDidClearScrollback:self];
    }
}

- (void)getCellAtVirtualRow:(NSUInteger)vrow col:(int)col outCell:(VTermScreenCell *)cell {
    if (!cell) return;
    memset(cell, 0, sizeof(VTermScreenCell));
    cell->width = 1;
    cell->fg.type = VTERM_COLOR_DEFAULT_FG;
    cell->bg.type = VTERM_COLOR_DEFAULT_BG;

    if (col < 0) return;

    if (!altScreen && vrow < sbCount) {
        NSUInteger slot = (sbHead + vrow) % sbCapacity;
        LTScrollbackLine *line = &sbLines[slot];
        if (line->cells && col < line->kept) {
            *cell = line->cells[col];
        }
        return;
    }

    NSUInteger screenRow = altScreen ? vrow : (vrow - sbCount);
    if (vscreen && (int)screenRow >= 0 && (int)screenRow < rows && col < cols) {
        VTermPos pos = { (int)screenRow, col };
        vterm_screen_get_cell(vscreen, pos, cell);
        cell->attrs.reverse ^= screenReversed;
    }
}

- (BOOL)isVirtualRowContinuation:(NSUInteger)vrow {
    if (!vrow) return NO;
    if (!altScreen && vrow <= sbCount) {
        NSUInteger slot = (sbHead + vrow - 1) % sbCapacity;
        return sbLines[slot].continuesToNext;
    }
    NSUInteger screenRow = altScreen ? vrow : (vrow - sbCount);
    if (vstate && (int)screenRow >= 0 && (int)screenRow < rows) {
        const VTermLineInfo *info = vterm_state_get_lineinfo(vstate, (int)screenRow);
        if (info && info->continuation) {
            return YES;
        }
    }
    return NO;
}

- (void)setFolioColors:(id)record {
    LTTerminalColors next = lt_folio_colors(record);
    BOOL fgChanged = colors.foreground != next.foreground;
    BOOL bgChanged = colors.background != next.background;
    if (fgChanged || bgChanged) {
        VTermColor fg = lt_vterm_rgb(next.foreground);
        VTermColor bg = lt_vterm_rgb(next.background);
        vterm_screen_set_default_colors(vscreen, fgChanged ? &fg : NULL, bgChanged ? &bg : NULL);
    }
    for (int i = 0; i < 16; i++) {
        if (colors.ansi[i] == next.ansi[i]) continue;
        VTermColor pal = lt_vterm_rgb(next.ansi[i]);
        vterm_state_set_palette_color(vstate, i, &pal);
    }
    colors = next;
}

- (LTTerminalColors)terminalColors {
    return colors;
}

- (unsigned)resolveColor:(VTermColor)color isForeground:(BOOL)isForeground {
    // Default flags and palette indices survive in scrollback, so older
    // output follows the new palette while literal RGB cells keep their color.
    if (VTERM_COLOR_IS_DEFAULT_FG(&color)) return colors.foreground;
    if (VTERM_COLOR_IS_DEFAULT_BG(&color)) return colors.background;
    if (VTERM_COLOR_IS_INDEXED(&color) && vscreen) vterm_screen_convert_color_to_rgb(vscreen, &color);
    if (VTERM_COLOR_IS_RGB(&color)) return (color.rgb.red << 16) | (color.rgb.green << 8) | color.rgb.blue;
    return isForeground ? colors.foreground : colors.background;
}

// --- Text extraction & search ---

- (int)_lineLengthForVirtualRow:(NSUInteger)vrow {
    if (!altScreen && vrow < sbCount) {
        NSUInteger slot = (sbHead + vrow) % sbCapacity;
        return sbLines[slot].cols;
    }
    return cols;
}

- (NSString *)textInVirtualRow:(NSUInteger)vrow
                      startCol:(int)startCol
                        endCol:(int)endCol
                  trimTrailing:(BOOL)trim {
    int lineCols = [self _lineLengthForVirtualRow:vrow];
    if (lineCols <= 0) return @"";

    if (startCol < 0) startCol = 0;
    if (endCol >= lineCols) endCol = lineCols - 1;
    if (startCol > endCol) return @"";

    NSMutableString *out = [NSMutableString stringWithCapacity:(NSUInteger)(endCol - startCol + 1)];
    int c = startCol;
    while (c <= endCol) {
        VTermScreenCell cell;
        [self getCellAtVirtualRow:vrow col:c outCell:&cell];
        int step = (cell.width > 0) ? cell.width : 1;
        if (cell.width == 0 || cell.chars[0] == 0xFFFFFFFF) {
            c += 1;
            continue;
        }
        if (cell.chars[0] == 0) {
            [out appendString:@" "];
        } else {
            int k;
            for (k = 0; k < VTERM_MAX_CHARS_PER_CELL && cell.chars[k] != 0; k++) {
                lt_append_codepoint_utf16(out, cell.chars[k]);
            }
        }
        c += step;
    }

    if (trim) {
        NSUInteger len = [out length];
        while (len > 0 && [out characterAtIndex:(len - 1)] == ' ') {
            len--;
        }
        if (len < [out length]) {
            [out deleteCharactersInRange:NSMakeRange(len, [out length] - len)];
        }
    }

    return out;
}

- (NSString *)textFromVirtualRow:(NSUInteger)startRow
                             col:(int)startCol
                    toVirtualRow:(NSUInteger)endRow
                             col:(int)endCol {
    NSUInteger total = [self totalVirtualRows];
    if (total == 0) return @"";

    if (startRow > endRow || (startRow == endRow && startCol > endCol)) {
        NSUInteger tmpR = startRow;
        int tmpC = startCol;
        startRow = endRow;
        startCol = endCol;
        endRow = tmpR;
        endCol = tmpC;
    }

    if (startRow >= total) return @"";
    if (endRow >= total) endRow = total - 1;

    NSMutableString *result = [NSMutableString string];
    NSUInteger r;
    for (r = startRow; r <= endRow; r++) {
        int lineCols = [self _lineLengthForVirtualRow:r];
        int c0 = (r == startRow) ? startCol : 0;
        int c1 = (r == endRow) ? endCol : (lineCols - 1);
        BOOL nextCont = (r < endRow) && [self isVirtualRowContinuation:(r + 1)];
        BOOL trim = (r < endRow) ? !nextCont : YES;

        NSString *lineText = [self textInVirtualRow:r startCol:c0 endCol:c1 trimTrailing:trim];
        [result appendString:lineText];
        if (r < endRow && !nextCont) {
            [result appendString:@"\n"];
        }
    }
    return result;
}

- (NSString *)recentTextWithLineLimit:(NSUInteger)limit {
    NSUInteger end = [self totalVirtualRows];
    while (end > 0 && ![[self textInVirtualRow:end - 1 startCol:0 endCol:INT_MAX trimTrailing:YES] length]) end--;
    if (!end || !limit) return @"";
    NSUInteger start = end - 1, lines = 0;
    for (;;) {
        while (start > 0 && [self isVirtualRowContinuation:start]) start--;
        if (++lines == limit || !start) break;
        start--;
    }
    return [self textFromVirtualRow:start col:0 toVirtualRow:end - 1 col:INT_MAX];
}

- (NSString *)_buildSearchableRow:(NSUInteger)vrow
                    charStartCols:(int **)outStartCols
                      charEndCols:(int **)outEndCols {
    int lineCols = [self _lineLengthForVirtualRow:vrow];
    if (lineCols <= 0) {
        *outStartCols = NULL;
        *outEndCols = NULL;
        return @"";
    }

    NSMutableString *str = [NSMutableString stringWithCapacity:(NSUInteger)lineCols];
    NSUInteger cap = (NSUInteger)(lineCols * 2 + 16);
    int *sCols = (int *)malloc(cap * sizeof(int));
    int *eCols = (int *)malloc(cap * sizeof(int));
    NSUInteger pos = 0;

    int c = 0;
    while (c < lineCols) {
        VTermScreenCell cell;
        [self getCellAtVirtualRow:vrow col:c outCell:&cell];
        if (cell.width == 0 || cell.chars[0] == 0xFFFFFFFF) {
            c++;
            continue;
        }
        int cellWidth = (cell.width > 0) ? cell.width : 1;
        int endC = c + cellWidth - 1;
        NSUInteger beforeLen = [str length];

        if (cell.chars[0] == 0) {
            [str appendString:@" "];
        } else {
            int k;
            for (k = 0; k < VTERM_MAX_CHARS_PER_CELL && cell.chars[k] != 0; k++) {
                lt_append_codepoint_utf16(str, cell.chars[k]);
            }
        }

        NSUInteger added = [str length] - beforeLen;
        if (pos + added > cap) {
            cap = (pos + added) * 2;
            sCols = (int *)realloc(sCols, cap * sizeof(int));
            eCols = (int *)realloc(eCols, cap * sizeof(int));
        }
        NSUInteger j;
        for (j = 0; j < added; j++) {
            sCols[pos] = c;
            eCols[pos] = endC;
            pos++;
        }
        c += cellWidth;
    }

    *outStartCols = sCols;
    *outEndCols = eCols;
    return str;
}

static BOOL lt_is_url_cell(const VTermScreenCell *cell) {
    uint32_t c = cell->chars[0];
    return c > ' ' && c < 127 && !cell->chars[1] && !strchr("<>\"'{}`\\", (int)c);
}

// A program that breaks a long URL itself, and tmux when it redraws one, moves the
// cursor to the next row, so the terminal never sees a wrap. Only a URL cut at the last
// column can go on at the first one, in the same style.
- (BOOL)_urlMayContinueInVirtualRow:(NSUInteger)vrow {
    if (!vrow || vrow >= [self totalVirtualRows]) return NO;
    VTermScreenCell last, next;
    [self getCellAtVirtualRow:vrow - 1 col:[self _lineLengthForVirtualRow:vrow - 1] - 1 outCell:&last];
    [self getCellAtVirtualRow:vrow col:0 outCell:&next];
    if (!lt_is_url_cell(&last) || !lt_is_url_cell(&next) ||
        last.attrs.underline != next.attrs.underline || !vterm_color_is_equal(&last.fg, &next.fg)) return NO;

    NSString *text = [self textInVirtualRow:vrow startCol:0 endCol:INT_MAX trimTrailing:YES];
    if ([text rangeOfString:@"^https?://" options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].location
        != NSNotFound) return NO;
    // The rest of a URL is alone on its row or does not look like a word of a sentence.
    NSRange space = [text rangeOfString:@" "];
    if (space.location == NSNotFound) return YES;
    return [[text substringToIndex:space.location]
        rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789%&=/_?#"]].location != NSNotFound;
}

- (NSString *)webURLAtVirtualRow:(NSUInteger)row col:(int)col {
    // Bound the work for very long unbroken output.
    NSUInteger first = row, total = [self totalVirtualRows];
    if (row >= total || col < 0 || col >= [self _lineLengthForVirtualRow:row]) return nil;
    while (first && ([self isVirtualRowContinuation:first] || [self _urlMayContinueInVirtualRow:first])) {
        if (row - first >= 256) return nil;
        first--;
    }
    NSMutableString *line = [NSMutableString string];
    NSUInteger index = NSNotFound;
    for (NSUInteger r = first; r < total; r++) {
        if (r != first && ![self isVirtualRowContinuation:r] && ![self _urlMayContinueInVirtualRow:r]) break;
        if (r == row) {
            // A wide glyph occupies two cells and combining marks share a cell.
            int *starts, *ends;
            NSString *text = [self _buildSearchableRow:r charStartCols:&starts charEndCols:&ends];
            for (NSUInteger i = 0; i < [text length]; i++) {
                if (starts[i] <= col && col <= ends[i]) {
                    index = [line length] + i;
                    break;
                }
            }
            free(starts);
            free(ends);
            [line appendString:text];
        } else {
            [line appendString:[self textInVirtualRow:r startCol:0 endCol:INT_MAX trimTrailing:NO]];
        }
        if ([line length] > 16384) return nil;
    }

    NSRegularExpression *links = [NSRegularExpression
        regularExpressionWithPattern:@"\\bhttps?://[^\\s<>\"'‘’“”{}`\\\\]+"
        options:NSRegularExpressionCaseInsensitive error:NULL];
    for (NSTextCheckingResult *match in [links matchesInString:line options:0 range:NSMakeRange(0, [line length])]) {
        NSRange range = [match range];
        if (!NSLocationInRange(index, range)) continue;
        // Keep balanced delimiters in paths and IPv6 hosts, but stop at
        // a closing delimiter from surrounding prose or Markdown.
        int parens = 0, brackets = 0;
        NSUInteger end = range.location;
        for (; end < NSMaxRange(range); end++) {
            unichar ch = [line characterAtIndex:end];
            if (ch == '(') parens++;
            if (ch == '[') brackets++;
            if ((ch == ')' && --parens < 0) || (ch == ']' && --brackets < 0)) break;
        }
        NSCharacterSet *punctuation = [NSCharacterSet characterSetWithCharactersInString:@".,;:!?"];
        while (end > range.location && [punctuation characterIsMember:[line characterAtIndex:end - 1]])
            end--;
        if (index >= end) return nil;
        NSString *url = [line substringWithRange:NSMakeRange(range.location, end - range.location)];
        return [[[NSURL URLWithString:url] host] length] ? url : nil;
    }
    return nil;
}

- (BOOL)findText:(NSString *)needle
       backwards:(BOOL)backwards
  fromVirtualRow:(NSUInteger)startRow
             col:(int)startCol
        matchRow:(NSUInteger *)outRow
        startCol:(int *)outStartCol
          endCol:(int *)outEndCol {
    return [self findText:needle backwards:backwards fromVirtualRow:startRow col:startCol
                 matchRow:outRow startCol:outStartCol endCol:outEndCol position:NULL];
}

- (BOOL)findText:(NSString *)needle
       backwards:(BOOL)backwards
  fromVirtualRow:(NSUInteger)startRow
             col:(int)startCol
        matchRow:(NSUInteger *)outRow
        startCol:(int *)outStartCol
          endCol:(int *)outEndCol
        position:(NSRange *)position {
    NSUInteger rowCount = [self totalVirtualRows];
    if (position) *position = NSMakeRange(0, 0);
    if (![needle length] || !rowCount) return NO;
    startRow = MIN(startRow, rowCount - 1);
    typedef struct { NSUInteger row, index; int first, last; } Hit;
    Hit chosen = {0}, wrap = {0};
    NSUInteger count = 0;
    // Enumerate in document order so both directions use identical match boundaries.
    for (NSUInteger row = 0; row < rowCount; row++) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        int *starts = NULL, *ends = NULL;
        NSString *line = [self _buildSearchableRow:row charStartCols:&starts charEndCols:&ends];
        NSUInteger length = [line length], offset = 0;
        while (starts && ends && offset < length) {
            NSRange r = [line rangeOfString:needle options:NSCaseInsensitiveSearch
                                     range:NSMakeRange(offset, length - offset)];
            if (r.location == NSNotFound || !r.length) break;
            offset = NSMaxRange(r);
            Hit hit = {row, ++count, starts[r.location], ends[offset - 1]};
            if (backwards || !wrap.index) wrap = hit;
            if (backwards) {
                if (row < startRow || (row == startRow && hit.last <= startCol)) chosen = hit;
            } else if (!chosen.index && (row > startRow || (row == startRow && hit.first >= startCol))) {
                chosen = hit;
            }
        }
        free(starts);
        free(ends);
        [pool drain];
    }
    if (!count) return NO;
    if (!chosen.index) chosen = wrap;
    if (outRow) *outRow = chosen.row;
    if (outStartCol) *outStartCol = chosen.first;
    if (outEndCol) *outEndCol = chosen.last;
    if (position) *position = NSMakeRange(chosen.index, count);
    return YES;
}

@end
