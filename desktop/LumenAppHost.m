// SPDX-License-Identifier: GPL-2.0-or-later
// LumenAppHost: standalone native Objective-C / LumenKit runtime host for ~/Apps/<Name>/
#define _GNU_SOURCE
#import "../kit/LumenUtility.inc"
#import "../kit/LumenNavigation.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenReader.inc"
#import "../kit/LumenRowList.h"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenTableColumns.h"
#import "../kit/LumenChart.h"
#import "../kit/LumenChoice.h"
#import "../kit/LumenDate.inc"
#import "../kit/LumenMenu.h"
#import "../kit/LumenIcons.h"
#import "../kit/LumenProgress.inc"
#define LUMEN_PRINT_EXTERNAL_PROGRESS 1
#import "../kit/LumenPrint.inc"
#import "../kit/LumenPrivate.h"
#import "../kit/LumenMarkdown.inc"
#import "../kit/LumenBeside.inc"
#import "../kit/LumenTask.h"
#include "app-icons.h"
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#import "../kit/LumenRowList.inc"
#import "../kit/LumenTableColumns.inc"

// ============================================================================
// Small JSON & String Helpers
// ============================================================================

static NSString *jStr(id d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return @"";
    id v = [(NSDictionary *)d objectForKey:key];
    if ([v isKindOfClass:[NSString class]]) return (NSString *)v;
    if ([v respondsToSelector:@selector(stringValue)]) return [v stringValue];
    return @"";
}

static BOOL jBool(id d, NSString *key, BOOL fallback) {
    if (![d isKindOfClass:[NSDictionary class]]) return fallback;
    id v = [(NSDictionary *)d objectForKey:key];
    return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : fallback;
}

static double jDouble(id d, NSString *key, double fallback) {
    if (![d isKindOfClass:[NSDictionary class]]) return fallback;
    id v = [(NSDictionary *)d objectForKey:key];
    return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : fallback;
}

static NSArray *jArr(id d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return [NSArray array];
    id v = [(NSDictionary *)d objectForKey:key];
    return [v isKindOfClass:[NSArray class]] ? (NSArray *)v : [NSArray array];
}

static NSDictionary *jDict(id d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return [NSDictionary dictionary];
    id v = [(NSDictionary *)d objectForKey:key];
    return [v isKindOfClass:[NSDictionary class]] ? (NSDictionary *)v : [NSDictionary dictionary];
}

static NSString *safeStateString(id v) {
    if (!v || v == [NSNull null]) return @"";
    if ([v isKindOfClass:[NSString class]]) return (NSString *)v;
    if ([v respondsToSelector:@selector(stringValue)]) return [v stringValue];
    return @"";
}

static NSString *rowKeyForEntry(id entry, NSUInteger fallbackIdx) {
    if ([entry isKindOfClass:[NSDictionary class]]) {
        NSString *k = jStr(entry, @"key");
        if (![k length]) k = jStr(entry, @"id");
        if ([k length]) return k;
    }
    return [NSString stringWithFormat:@"%lu", (unsigned long)fallbackIdx];
}

static NSString *rowTitleForDict(NSDictionary *d) {
    NSArray *keys = [NSArray arrayWithObjects:@"title", @"name", @"label", @"item", @"description", @"vehicle", nil];
    for (NSString *k in keys) {
        NSString *v = jStr(d, k);
        if ([v length]) return v;
    }
    return @"";
}

static NSString *rowDetailForDict(NSDictionary *d) {
    NSArray *keys = [NSArray arrayWithObjects:@"detail", @"subtitle", @"summary", @"notes", nil];
    for (NSString *k in keys) {
        NSString *v = jStr(d, k);
        if ([v length]) return v;
    }
    return @"";
}

static NSString *slugify(NSString *name) {
    NSMutableString *out = [NSMutableString string];
    NSString *low = [[name ?: @"app" lowercaseString] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    BOOL dash = NO;
    for (NSUInteger i = 0; i < [low length] && [out length] < 40; i++) {
        unichar c = [low characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
            [out appendFormat:@"%c", (char)c];
            dash = NO;
        } else if (!dash && [out length] > 0) {
            [out appendString:@"-"];
            dash = YES;
        }
    }
    while ([out hasSuffix:@"-"]) [out deleteCharactersInRange:NSMakeRange([out length] - 1, 1)];
    return [out length] ? (NSString *)out : @"app";
}

static const char *svgPathForIconName(NSString *name) {
    static const struct { const char *name; const char *path; } table[] = {
        {"gauge", "M7 21a10 10 0 1 1 18 0 M16 18l5-6 M16 21h.01"},
        {"table", "M6 8h20v16H6z M6 14h20 M6 19h20 M13 14v10 M20 14v10"},
        {"notes", "M23 11V8H7v17h16v-3 M11 6v4 M18 6v4 M7 13h11 M15 22l1-4 8-8 3 3-8 8z"},
        {"folder", "M6 23V9h8l2 3h10v11z M6 15h20"},
        {"camera", "M6 12h5l2-3h6l2 3h5v11H6z M20 17a4 4 0 1 1-8 0 4 4 0 1 1 8 0"},
        {"mic", "M13 10a3 3 0 0 1 6 0v5a3 3 0 0 1-6 0z M10 15a6 6 0 0 0 12 0 M16 21v4 M12.5 25h7"},
        {"share", "M16 19V7 M11 12l5-5 5 5 M7 17v8h18v-8"},
        {"chart", "M6 24h20 M9 24v-6 M15 24V11 M21 24v-10 M8 14l6-6 5 4 5-6"},
        {"contacts", "M19 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0 M8 24q0-7 7-7t7 7 M25 10h2m-2 5h2"},
        {"calendar", "M7 10h18v15H7z M7 14h18 M11 7v4 M21 7v4 M12 18h1m5 0h1"},
        {"globe", "M26 16a10 10 0 1 1-20 0 10 10 0 0 1 20 0 M6 16h20 M16 6a15 15 0 0 1 0 20 M16 6a15 15 0 0 0 0 20"},
        {"code", "M11 11l-5 5 5 5 m10-10 5 5-5 5 M18 8l-4 16"},
        {"layers", "M16 6l10 5-10 5-10-5z M6 16l10 5 10-5 M6 21l10 5 10-5"},
        {"check", "M6 16l7 7 13-14"},
        {"plus", "M16 7v18 M7 16h18"},
        {"search", "M20 14a6 6 0 1 1-12 0 6 6 0 0 1 12 0 M19 19l6 6"},
        {"trash", "M7 10h18 M12 10V7h8v3 M9 10l1 15h12l1-15 M13 14v7 M19 14v7"},
        {"edit", "M7 25h5l13-13-5-5L7 20z M17 10l5 5"},
        {"play", "M10 7l15 9-15 9z"},
        {"settings", "M19.2 16a3.2 3.2 0 1 1-6.4 0 3.2 3.2 0 1 1 6.4 0 M16 6.6v2.6 M16 22.8v2.6 M6.6 16h2.6 M22.8 16h2.6"},
        {"sparkles", "M15 6 Q15 15 24 15 Q15 15 15 24 Q15 15 6 15 Q15 15 15 6 Z M24 6v4m-2-2h4"},
        {"box", "M6 11l10-5 10 5v10l-10 5-10-5z M6 11l10 5 10-5 M16 16v10"},
        {"mail", "M6 10h20v13H6z M6 10l10 8 10-8"},
    };
    const char *key = [name UTF8String] ?: "box";
    for (size_t i = 0; i < sizeof(table) / sizeof(table[0]); i++) {
        if (strcmp(key, table[i].name) == 0) return table[i].path;
    }
    return "M6 11l10-5 10 5v10l-10 5-10-5z M6 11l10 5 10-5 M16 16v10";
}

static NSInteger lmIconEnum(NSString *name) {
    if ([name isEqualToString:@"plus"]) return LMIconPlus;
    if ([name isEqualToString:@"folder"]) return LMIconFolder;
    if ([name isEqualToString:@"search"]) return LMIconSearch;
    if ([name isEqualToString:@"trash"]) return LMIconTrash;
    if ([name isEqualToString:@"share"]) return LMIconSend;
    if ([name isEqualToString:@"camera"]) return LMIconImage;
    if ([name isEqualToString:@"mic"]) return LMIconAudio;
    if ([name isEqualToString:@"globe"]) return LMIconGlobe;
    if ([name isEqualToString:@"check"]) return LMIconCheck;
    if ([name isEqualToString:@"edit"]) return LMIconEdit;
    if ([name isEqualToString:@"play"]) return LMIconPlay;
    if ([name isEqualToString:@"settings"]) return LMIconSliders;
    if ([name isEqualToString:@"notes"]) return LMIconDocument;
    if ([name isEqualToString:@"chart"]) return LMIconHistory;
    if ([name isEqualToString:@"contacts"]) return LMIconPerson;
    if ([name isEqualToString:@"calendar"]) return LMIconCalendar;
    if ([name isEqualToString:@"mail"]) return LMIconMail;
    if ([name isEqualToString:@"sparkles"]) return LMIconStar;
    return LMIconDocument;
}

static LMBarButton *makeBarButton(NSString *label, NSString *tip, id target, SEL action, NSRect frame) {
    LMBarButton *btn = [[[LMBarButton alloc] initWithFrame:frame] autorelease];
    [btn configure:label ?: @"" label:label ?: @"" selected:NO palette:LMPaletteCurrent()];
    [btn setTarget:target];
    [btn setAction:action];
    if ([tip length]) [btn setToolTip:tip];
    return btn;
}

static NSColor *lmToneColor(NSString *tone) {
    LMPalette p = LMPaletteCurrent();
    if ([tone isEqualToString:@"secondary"]) return LMRawColor(p.muted);
    if ([tone isEqualToString:@"accent"]) return LMRawColor(p.accentText);
    if ([tone isEqualToString:@"success"]) return LMRawColor(p.success);
    if ([tone isEqualToString:@"warning"]) return LMRawColor(p.warning);
    if ([tone isEqualToString:@"danger"]) return LMRawColor(p.critical);
    return LMRawColor(p.ink);
}

static CGFloat gAppTextScale = 1.0;

static NSFont *lmRoleFont(NSString *role) {
    CGFloat s = gAppTextScale;
    if ([role isEqualToString:@"display"]) return LMFontWeight(40.0 * s, 600);
    if ([role isEqualToString:@"title"]) return LMFontWeight(26.0 * s, 600);
    if ([role isEqualToString:@"heading"]) return LMFontWeight(18.0 * s, 600);
    if ([role isEqualToString:@"cardTitle"]) return LMFontWeight(16.0 * s, 500);
    if ([role isEqualToString:@"body"]) return LMFontWeight(15.0 * s, 400);
    if ([role isEqualToString:@"action"]) return LMFontWeight(14.0 * s, 600);
    if ([role isEqualToString:@"medium"]) return LMFontWeight(14.0 * s, 500);
    if ([role isEqualToString:@"label"]) return LMFontWeight(14.0 * s, 400);
    if ([role isEqualToString:@"metadata"]) return LMFontWeight(13.0 * s, 400);
    if ([role isEqualToString:@"caption"]) return LMFontWeight(12.0 * s, 400);
    return LMFontWeight(14.0 * s, 400);
}

static NSString *resolveRuntimeDir(void) {
    const char *env = getenv("LUMEN_RUN");
    if (!env || !*env) env = getenv("XDG_RUNTIME_DIR");
    if (env && *env) return [NSString stringWithUTF8String:env];
    return [NSString stringWithFormat:@"/tmp/lumen-runtime-%u", (unsigned)getuid()];
}

static NSString *resolveDesktopSDKDir(void) {
    NSArray *cands = [NSArray arrayWithObjects:
        @"/desktop",
        @"/usr/lib/lumenstep/desktop",
        [[[NSFileManager defaultManager] currentDirectoryPath] stringByAppendingPathComponent:@"desktop"],
        nil];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *dir in cands) {
        if ([fm fileExistsAtPath:[dir stringByAppendingPathComponent:@"lumen_app_worker.py"]])
            return dir;
    }
    return @"/usr/lib/lumenstep/desktop";
}

static NSString *resolveAppBuilderBinary(void) {
    NSArray *cands = [NSArray arrayWithObjects:
        @"/opt/LumenAppBuilder.app/LumenAppBuilder",
        @"/usr/bin/lumen-app-builder",
        @"/usr/lib/lumenstep/opt/LumenAppBuilder.app/LumenAppBuilder",
        nil];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in cands) {
        if ([fm isExecutableFileAtPath:p]) return p;
    }
    return nil;
}

static BOOL sameUserPeer(int fd) {
    struct ucred cred;
    socklen_t len = sizeof(cred);
    if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cred, &len) != 0) return NO;
    return cred.uid == getuid();
}

static BOOL sendJSONOnFD(int fd, NSDictionary *dict) {
    if (fd < 0 || !dict) return NO;
    NSData *data = [NSJSONSerialization dataWithJSONObject:dict options:0 error:NULL];
    if (!data) return NO;
    NSMutableData *buf = [NSMutableData dataWithData:data];
    [buf appendBytes:"\n" length:1];
    const uint8_t *bytes = [buf bytes];
    size_t len = [buf length], off = 0;
    while (off < len) {
        ssize_t n = send(fd, bytes + off, len - off, MSG_NOSIGNAL);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            struct pollfd pfd = {.fd = fd, .events = POLLOUT};
            if (poll(&pfd, 1, 500) <= 0) return NO;
            continue;
        }
        if (n <= 0) return NO;
        off += (size_t)n;
    }
    return YES;
}

static BOOL sendJSONWithFD(int sock, NSDictionary *dict, int passFD) {
    if (sock < 0 || !dict) return NO;
    NSData *data = [NSJSONSerialization dataWithJSONObject:dict options:0 error:NULL];
    if (!data) return NO;
    NSMutableData *buf = [NSMutableData dataWithData:data];
    [buf appendBytes:"\n" length:1];
    if (passFD < 0) return sendJSONOnFD(sock, dict);

    struct iovec iov;
    iov.iov_base = (void *)[buf bytes];
    iov.iov_len = [buf length];
    char cmsgBuf[CMSG_SPACE(sizeof(int))];
    memset(cmsgBuf, 0, sizeof(cmsgBuf));
    struct msghdr msg;
    memset(&msg, 0, sizeof(msg));
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = cmsgBuf;
    msg.msg_controllen = sizeof(cmsgBuf);
    struct cmsghdr *cm = CMSG_FIRSTHDR(&msg);
    cm->cmsg_level = SOL_SOCKET;
    cm->cmsg_type = SCM_RIGHTS;
    cm->cmsg_len = CMSG_LEN(sizeof(int));
    memcpy(CMSG_DATA(cm), &passFD, sizeof(int));

    ssize_t sent;
    do {
        sent = sendmsg(sock, &msg, MSG_NOSIGNAL);
    } while (sent < 0 && errno == EINTR);
    return sent > 0;
}

static NSAttributedString *renderBasicHTML(NSString *html, NSString *previewURL) {
    LMPalette p = LMPaletteCurrent();
    NSMutableAttributedString *out = [[[NSMutableAttributedString alloc] init] autorelease];
    if ([previewURL length]) {
        NSDictionary *ua = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(12, 600), NSFontAttributeName,
            LMRawColor(p.accentText), NSForegroundColorAttributeName, nil];
        [out appendAttributedString:[[[NSAttributedString alloc] initWithString:
            [NSString stringWithFormat:@"Interactive Preview: %@\n\n", previewURL] attributes:ua] autorelease]];
    }
    if (![html length]) return out;

    // Strip <style> and <script> blocks first.
    NSString *src = html;
    NSArray *stripTags = [NSArray arrayWithObjects:@"style", @"script", nil];
    for (NSString *tag in stripTags) {
        NSString *open = [NSString stringWithFormat:@"<%@", tag];
        NSString *close = [NSString stringWithFormat:@"</%@>", tag];
        for (;;) {
            NSRange r1 = [src rangeOfString:open options:NSCaseInsensitiveSearch];
            if (r1.location == NSNotFound) break;
            NSRange r2 = [src rangeOfString:close options:NSCaseInsensitiveSearch range:NSMakeRange(r1.location, [src length] - r1.location)];
            if (r2.location == NSNotFound) {
                src = [src substringToIndex:r1.location];
                break;
            }
            src = [src stringByReplacingCharactersInRange:NSMakeRange(r1.location, NSMaxRange(r2) - r1.location) withString:@""];
        }
    }

    NSUInteger len = [src length], i = 0;
    int heading = 0;
    BOOL bold = NO, italic = NO;
    NSMutableString *buf = [NSMutableString string];

    // Strict GNUstep C/Obj-C without blocks: inline flush helper macro.
#define FLUSH_HTML_BUF() do { \
    if ([buf length]) { \
        NSString *seg = [buf stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"]; \
        seg = [seg stringByReplacingOccurrencesOfString:@"&lt;" withString:@"<"]; \
        seg = [seg stringByReplacingOccurrencesOfString:@"&gt;" withString:@">"]; \
        seg = [seg stringByReplacingOccurrencesOfString:@"&quot;" withString:@"\""]; \
        seg = [seg stringByReplacingOccurrencesOfString:@"&#39;" withString:@"'"]; \
        seg = [seg stringByReplacingOccurrencesOfString:@"&nbsp;" withString:@" "]; \
        CGFloat sz = heading == 1 ? 22.0 : (heading == 2 ? 18.0 : (heading == 3 ? 15.5 : 14.0)); \
        NSInteger wt = (heading > 0 || bold) ? 600 : 400; \
        NSFont *fn = LMFontWeight(sz, wt); \
        if (italic && heading == 0 && !bold) { \
            NSFont *itF = [[NSFontManager sharedFontManager] convertFont:fn toHaveTrait:NSItalicFontMask]; \
            if (itF) fn = itF; \
        } \
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys: \
            fn, NSFontAttributeName, \
            LMRawColor(p.ink), NSForegroundColorAttributeName, nil]; \
        [out appendAttributedString:[[[NSAttributedString alloc] initWithString:seg attributes:attrs] autorelease]]; \
        [buf setString:@""]; \
    } \
} while (0)

    while (i < len) {
        unichar ch = [src characterAtIndex:i];
        if (ch == '<') {
            NSRange gt = [src rangeOfString:@">" options:0 range:NSMakeRange(i, len - i)];
            if (gt.location == NSNotFound) break;
            NSString *rawTag = [[src substringWithRange:NSMakeRange(i + 1, gt.location - i - 1)]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            NSString *low = [rawTag lowercaseString];
            NSRange sp = [low rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            NSString *name = (sp.location != NSNotFound) ? [low substringToIndex:sp.location] : low;
            if ([name hasSuffix:@"/"]) name = [name substringToIndex:[name length] - 1];

            if ([name isEqualToString:@"h1"]) { FLUSH_HTML_BUF(); if ([out length]) [buf appendString:@"\n"]; heading = 1; }
            else if ([name isEqualToString:@"h2"]) { FLUSH_HTML_BUF(); if ([out length]) [buf appendString:@"\n"]; heading = 2; }
            else if ([name isEqualToString:@"h3"] || [name isEqualToString:@"h4"]) { FLUSH_HTML_BUF(); if ([out length]) [buf appendString:@"\n"]; heading = 3; }
            else if ([name isEqualToString:@"/h1"] || [name isEqualToString:@"/h2"] || [name isEqualToString:@"/h3"] || [name isEqualToString:@"/h4"]) {
                [buf appendString:@"\n"]; FLUSH_HTML_BUF(); heading = 0;
            } else if ([name isEqualToString:@"b"] || [name isEqualToString:@"strong"] || [name isEqualToString:@"th"]) { FLUSH_HTML_BUF(); bold = YES; }
            else if ([name isEqualToString:@"/b"] || [name isEqualToString:@"/strong"]) { FLUSH_HTML_BUF(); bold = NO; }
            else if ([name isEqualToString:@"/th"]) { [buf appendString:@"   "]; FLUSH_HTML_BUF(); bold = NO; }
            else if ([name isEqualToString:@"i"] || [name isEqualToString:@"em"]) { FLUSH_HTML_BUF(); italic = YES; }
            else if ([name isEqualToString:@"/i"] || [name isEqualToString:@"/em"]) { FLUSH_HTML_BUF(); italic = NO; }
            else if ([name isEqualToString:@"li"]) { FLUSH_HTML_BUF(); [buf appendString:@"• "]; }
            else if ([name isEqualToString:@"/li"] || [name isEqualToString:@"br"] || [name isEqualToString:@"/tr"] || [name isEqualToString:@"/div"]) {
                [buf appendString:@"\n"];
            } else if ([name isEqualToString:@"hr"]) {
                FLUSH_HTML_BUF();
                [buf appendString:@"\n────────────────────────────────────────\n\n"];
            } else if ([name isEqualToString:@"/p"] || [name isEqualToString:@"/section"] || [name isEqualToString:@"/table"]) {
                [buf appendString:@"\n\n"];
            } else if ([name isEqualToString:@"/td"]) {
                [buf appendString:@"   "];
            }
            i = gt.location + 1;
        } else {
            if (ch == '\r' || ch == '\n' || ch == '\t') {
                if ([buf length] && ![buf hasSuffix:@" "] && ![buf hasSuffix:@"\n"]) [buf appendString:@" "];
            } else {
                [buf appendFormat:@"%C", ch];
            }
            i++;
        }
    }
    FLUSH_HTML_BUF();
#undef FLUSH_HTML_BUF
    return out;
}

static NSTimeInterval monotonicNow(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

static NSString *resolveValue(id raw, NSDictionary *state) {
    if ([raw isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)raw;
        if ([s hasPrefix:@"$"] && [s length] > 1) {
            id val = [state objectForKey:[s substringFromIndex:1]];
            if (!val || val == [NSNull null]) return @"";
            return [val isKindOfClass:[NSString class]] ? (NSString *)val : [val description];
        }
        return s;
    }
    if (!raw || raw == [NSNull null]) return @"";
    return [raw description];
}

static id resolveRawValue(id raw, NSDictionary *state) {
    if ([raw isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)raw;
        if ([s hasPrefix:@"$"] && [s length] > 1) {
            return [state objectForKey:[s substringFromIndex:1]];
        }
    }
    return raw;
}

static BOOL resolveBool(id raw, NSDictionary *state, BOOL fallback) {
    if (!raw) return fallback;
    id v = resolveRawValue(raw, state);
    if (!v || v == [NSNull null]) return NO;
    return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : fallback;
}

static NSString *optionLabel(id opt) {
    if ([opt isKindOfClass:[NSDictionary class]]) {
        NSString *lbl = jStr((NSDictionary *)opt, @"label");
        if ([lbl length]) return lbl;
        NSString *title = jStr((NSDictionary *)opt, @"title");
        if ([title length]) return title;
        NSString *val = jStr((NSDictionary *)opt, @"value");
        if ([val length]) return val;
        return @"";
    }
    return [opt description] ?: @"";
}

static NSString *optionValue(id opt) {
    if ([opt isKindOfClass:[NSDictionary class]]) {
        NSString *val = jStr((NSDictionary *)opt, @"value");
        if ([val length]) return val;
        NSString *key = jStr((NSDictionary *)opt, @"key");
        if ([key length]) return key;
        return optionLabel(opt);
    }
    return [opt description] ?: @"";
}

static NSArray *optionLabels(NSArray *opts) {
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:[opts count]];
    for (id opt in opts) [out addObject:optionLabel(opt)];
    return out;
}

static NSInteger optionIndexForValue(NSArray *opts, NSString *val) {
    if (![val length]) return NSNotFound;
    for (NSUInteger i = 0; i < [opts count]; i++) {
        id opt = [opts objectAtIndex:i];
        if ([optionValue(opt) isEqualToString:val] || [optionLabel(opt) isEqualToString:val]) {
            return (NSInteger)i;
        }
    }
    return NSNotFound;
}

static BOOL nodeIsVisible(NSDictionary *node, NSDictionary *state) {
    if (!node) return NO;
    id vis = [node objectForKey:@"visible"];
    if (!vis) return YES;
    return resolveBool(vis, state, YES);
}

#import "LumenAppExpressive.inc"

// ============================================================================
// Specialized LumenKit Views (Flipped Stack, Split, Stat, Chart, List, Canvas)
// ============================================================================

@class LMAppHostController;

@interface LMFlippedView : NSView
@end
@implementation LMFlippedView
- (BOOL)isFlipped { return YES; }
@end

@interface LMCardView : LMFlippedView {
    NSString *title;
    NSString *tone;
    BOOL drawPlate;
}
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *tone;
@property (nonatomic, assign) BOOL drawPlate;
@end
@implementation LMCardView
@synthesize title, tone, drawPlate;
- (void)dealloc { [title release]; [tone release]; [super dealloc]; }
- (void)setTone:(NSString *)t {
    NSString *clean = t ?: @"";
    if ([clean isEqualToString:tone ?: @""]) return;
    [tone release];
    tone = [clean copy];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    if (!drawPlate) return;
    LMPalette p = LMPaletteCurrent();
    NSRect r = NSInsetRect([self bounds], 0.5, 0.5);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
    BOOL hasSem = ([tone isEqualToString:@"danger"] || [tone isEqualToString:@"warning"] ||
                   [tone isEqualToString:@"success"] || [tone isEqualToString:@"accent"]);
    NSColor *semCol = hasSem ? lmToneColor(tone) : nil;
    [LMRawColor(p.controlBg) setFill];
    [path fill];
    if (semCol) {
        [[semCol colorWithAlphaComponent:p.dark ? 0.16 : 0.10] setFill];
        [path fill];
    }
    [(semCol ? [semCol colorWithAlphaComponent:0.75] : LMRawColor(p.border)) setStroke];
    [path setLineWidth:semCol ? 1.5 : LMStrokeRule];
    [path stroke];
    if ([title length]) {
        NSDictionary *ta = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(13, 600), NSFontAttributeName,
            semCol ?: LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        [title drawInRect:NSMakeRect(12, 8, MAX(0, NSWidth(r) - 24), 18) withAttributes:ta];
    }
}
@end

@interface LMAppStatView : NSView {
    NSString *label, *value, *tone;
}
- (void)setLabel:(NSString *)lbl value:(NSString *)val tone:(NSString *)t;
- (void)setLabel:(NSString *)lbl value:(NSString *)val;
@end
@implementation LMAppStatView
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [label release]; [value release]; [tone release]; [super dealloc]; }
- (void)setLabel:(NSString *)lbl value:(NSString *)val {
    [self setLabel:lbl value:val tone:@""];
}
- (void)setLabel:(NSString *)lbl value:(NSString *)val tone:(NSString *)t {
    NSString *nt = t ?: @"";
    if ([lbl isEqualToString:label] && [val isEqualToString:value] && [nt isEqualToString:tone ?: @""]) return;
    [label release]; label = [(lbl ?: @"") copy];
    [value release]; value = [(val ?: @"—") copy];
    [tone release]; tone = [nt copy];
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"%@: %@", label ?: @"", value ?: @"—"];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = NSInsetRect([self bounds], 0.5, 0.5);
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:b xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
    BOOL hasSem = ([tone isEqualToString:@"danger"] || [tone isEqualToString:@"warning"] ||
                   [tone isEqualToString:@"success"] || [tone isEqualToString:@"accent"]);
    NSColor *semCol = hasSem ? lmToneColor(tone) : nil;
    [LMRawColor(p.controlBg) setFill];
    [card fill];
    if (semCol) {
        [[semCol colorWithAlphaComponent:p.dark ? 0.14 : 0.08] setFill];
        [card fill];
    }
    [(semCol ? [semCol colorWithAlphaComponent:0.65] : LMRawColor(p.border)) setStroke];
    [card setLineWidth:LMStrokeRule];
    [card stroke];

    NSDictionary *la = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(12, 500), NSFontAttributeName,
        LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
    [(label ?: @"") drawInRect:NSMakeRect(14, 10, MAX(0, NSWidth(b) - 28), 16) withAttributes:la];

    NSString *val = [value length] ? value : @"—";
    CGFloat maxW = MAX(20.0, NSWidth(b) - 28.0);
    const CGFloat sizes[] = {24.0, 20.0, 17.0, 14.5, 13.0};
    NSUInteger startIdx = (NSWidth(b) < 140.0) ? 1 : 0;
    CGFloat chosenSize = sizes[4];
    NSDictionary *va = nil;
    NSColor *valCol = semCol ?: LMRawColor(p.ink);
    for (NSUInteger si = startIdx; si < 5; si++) {
        chosenSize = sizes[si];
        va = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(chosenSize, 600), NSFontAttributeName,
            valCol, NSForegroundColorAttributeName, nil];
        if (LMMeasureTabularString(val, va).width <= maxW) break;
    }
    NSString *shown = LMFit(val, maxW, va);
    CGFloat vy = 29.0 + floor((24.0 - chosenSize) * 0.35);
    LMDrawTabularString(shown, NSMakePoint(14, vy), va);
}
@end

@interface LMAppProgressView : NSView {
    NSString *label, *detail, *tone;
    double fraction;
}
- (void)setLabel:(NSString *)lbl fraction:(double)frac detail:(NSString *)det tone:(NSString *)t;
@end
@implementation LMAppProgressView
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [label release]; [detail release]; [tone release]; [super dealloc]; }
- (void)setLabel:(NSString *)lbl fraction:(double)frac detail:(NSString *)det tone:(NSString *)t {
    double clamped = isfinite(frac) ? MAX(0.0, MIN(1.0, frac)) : 0.0;
    NSString *nl = lbl ?: @"";
    NSString *nd = det ?: @"";
    NSString *nt = t ?: @"";
    if ([nl isEqualToString:label ?: @""] && [nd isEqualToString:detail ?: @""] &&
        [nt isEqualToString:tone ?: @""] && fabs(clamped - fraction) < 0.001) return;
    [label release]; label = [nl copy];
    [detail release]; detail = [nd copy];
    [tone release]; tone = [nt copy];
    fraction = clamped;
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel {
    NSString *pct = [detail length] ? detail : [NSString stringWithFormat:@"%d%%", (int)round(fraction * 100.0)];
    return [NSString stringWithFormat:@"%@: %@", label ?: @"Progress", pct];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = NSInsetRect([self bounds], 0.5, 0.5);
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:b xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
    [LMRawColor(p.controlBg) setFill];
    [card fill];
    [LMRawColor(p.border) setStroke];
    [card setLineWidth:LMStrokeRule];
    [card stroke];

    NSString *rightTxt = [detail length] ? detail : [NSString stringWithFormat:@"%d%%", (int)round(fraction * 100.0)];
    NSDictionary *ra = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(12.5, 600), NSFontAttributeName,
        LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
    CGFloat rw = LMMeasureTabularString(rightTxt, ra).width;
    NSDictionary *la = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(13, 500), NSFontAttributeName,
        LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
    [(label ?: @"") drawInRect:NSMakeRect(12, 8, MAX(40.0, NSWidth(b) - rw - 32.0), 18) withAttributes:la];
    LMDrawTabularString(rightTxt, NSMakePoint(MAX(12.0, NSWidth(b) - 12.0 - rw), 8), ra);

    NSRect track = NSMakeRect(12, 32, MAX(20.0, NSWidth(b) - 24.0), 10.0);
    NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:track xRadius:5 yRadius:5];
    [LMRawColor(p.surfaceAltBg) setFill];
    [tp fill];
    if (fraction > 0.005) {
        CGFloat fw = MAX(10.0, floor(NSWidth(track) * (CGFloat)fraction));
        NSRect fillR = NSMakeRect(NSMinX(track), NSMinY(track), MIN(NSWidth(track), fw), NSHeight(track));
        NSBezierPath *fp = [NSBezierPath bezierPathWithRoundedRect:fillR xRadius:5 yRadius:5];
        NSColor *fc = ([tone isEqualToString:@"danger"] || [tone isEqualToString:@"warning"] ||
                       [tone isEqualToString:@"success"]) ? lmToneColor(tone) : LMRawColor(p.accentFill);
        [fc setFill];
        [fp fill];
    }
}
@end

@interface LMAppChartView : NSView {
    NSString *label, *unit, *style;
    NSArray *values;
}
- (void)setLabel:(NSString *)lbl unit:(NSString *)u style:(NSString *)st values:(NSArray *)vals;
@end
@implementation LMAppChartView
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [label release]; [unit release]; [style release]; [values release]; [super dealloc]; }
- (void)setLabel:(NSString *)lbl unit:(NSString *)u style:(NSString *)st values:(NSArray *)vals {
    [label release]; label = [(lbl ?: @"") copy];
    [unit release]; unit = [(u ?: @"") copy];
    [style release]; style = [(st ?: @"area") copy];
    [values release]; values = [(vals ?: [NSArray array]) copy];
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"%@ chart (%lu points)", label ?: @"Data", (unsigned long)[values count]];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = NSInsetRect([self bounds], 0.5, 0.5);
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:b xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
    [LMRawColor(p.controlBg) setFill];
    [card fill];
    [LMRawColor(p.border) setStroke];
    [card setLineWidth:LMStrokeRule];
    [card stroke];

    NSDictionary *la = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(13, 500), NSFontAttributeName,
        LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
    [(label ?: @"") drawInRect:NSMakeRect(16, 10, MAX(0, NSWidth(b) - 110), 18) withAttributes:la];

    NSUInteger n = [values count];
    if (n == 0) {
        [@"No data yet" drawInRect:NSMakeRect(16, NSMidY(b) - 8, NSWidth(b) - 32, 18) withAttributes:la];
        return;
    }
    double *pts = calloc(n, sizeof(double));
    for (NSUInteger i = 0; i < n; i++) {
        id item = [values objectAtIndex:i];
        pts[i] = (item && item != [NSNull null] && [item respondsToSelector:@selector(doubleValue)]) ? [item doubleValue] : NAN;
    }
    LMChartRange rng = LMChartMeasure(pts, n);
    double maxVal = rng.count && rng.maximum > 0 ? rng.maximum * 1.15 : 1.0;
    NSString *latest = rng.count ? [NSString stringWithFormat:@"%.1f%@", pts[n - 1], [unit length] ? [@" " stringByAppendingString:unit] : @""] : @"—";
    NSFont *tf = LMFontWeight(13, 600);
    NSDictionary *ta = [NSDictionary dictionaryWithObjectsAndKeys:
        tf, NSFontAttributeName,
        LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
    CGFloat lw = LMMeasureTabularString(latest, ta).width;
    LMDrawTabularString(latest, NSMakePoint(MAX(16, NSWidth(b) - 16 - lw), 10), ta);

    NSRect plot = NSMakeRect(16, 36, MAX(40, NSWidth(b) - 32), MAX(40, NSHeight(b) - 52));
    [LMRawColor(p.border) setStroke];
    NSBezierPath *base = [NSBezierPath bezierPath];
    [base moveToPoint:NSMakePoint(NSMinX(plot), NSMaxY(plot))];
    [base lineToPoint:NSMakePoint(NSMaxX(plot), NSMaxY(plot))];
    [base setLineWidth:1.0];
    [base stroke];

    if ([style isEqualToString:@"bars"]) {
        CGFloat slot = NSWidth(plot) / (CGFloat)MAX((NSUInteger)1, n);
        CGFloat bw = MAX(8, MIN(48, slot * 0.58));
        for (NSUInteger i = 0; i < n; i++) {
            double v = isfinite(pts[i]) ? MAX(0, pts[i]) : 0;
            CGFloat bh = (CGFloat)((v / maxVal) * NSHeight(plot));
            CGFloat x = NSMinX(plot) + i * slot + (slot - bw) * 0.5;
            NSRect barR = NSMakeRect(x, NSMaxY(plot) - bh, bw, bh);
            NSColor *fill = (i == n - 1) ? LMRawColor(p.accentFill) : [LMRawColor(p.accentFill) colorWithAlphaComponent:0.55];
            [fill setFill];
            [[NSBezierPath bezierPathWithRoundedRect:barR xRadius:4 yRadius:4] fill];
        }
    } else {
        LMChartDraw(plot, pts, n, n, maxVal, LMRawColor(p.accentFill), ![style isEqualToString:@"line"]);
    }
    free(pts);
}
@end

static NSString *resolveSafeAppFile(NSString *appDir, NSString *src) {
    if (![src length] || ![appDir length]) return nil;
    if ([src hasPrefix:@"/"] || [src rangeOfString:@".."].location != NSNotFound) return nil;
    char rootReal[PATH_MAX];
    if (!realpath([appDir UTF8String], rootReal)) return nil;
    NSString *rootStr = [NSString stringWithUTF8String:rootReal];
    NSString *rootPrefix = [rootStr hasSuffix:@"/"] ? rootStr : [rootStr stringByAppendingString:@"/"];
    NSArray *cands = [NSArray arrayWithObjects:
        [[appDir stringByAppendingPathComponent:@"data"] stringByAppendingPathComponent:src],
        [appDir stringByAppendingPathComponent:src],
        nil];
    for (NSString *cand in cands) {
        char candReal[PATH_MAX];
        if (!realpath([cand UTF8String], candReal)) continue;
        NSString *res = [NSString stringWithUTF8String:candReal];
        if (![res hasPrefix:rootPrefix]) continue;
        if (LMPlaceIsPrivate(res)) continue;
        return res;
    }
    return nil;
}

static BOOL parseWavFileInfo(NSString *path, uint32_t *rateOut, uint16_t *chOut, uint16_t *bitsOut,
                             uint64_t *dataOffOut, uint64_t *dataLenOut, double *durOut) {
    if (![path length]) return NO;
    int fd = open([path UTF8String], O_RDONLY | O_CLOEXEC);
    if (fd < 0) return NO;
    uint8_t hdr[12];
    if (read(fd, hdr, 12) != 12 || memcmp(hdr, "RIFF", 4) != 0 || memcmp(hdr + 8, "WAVE", 4) != 0) {
        close(fd);
        return NO;
    }
    uint32_t rate = 0;
    uint16_t channels = 0, bits = 0, audioFmt = 0;
    uint64_t dataOff = 0, dataLen = 0;
    off_t pos = 12;
    for (int guard = 0; guard < 32; guard++) {
        uint8_t chdr[8];
        if (pread(fd, chdr, 8, pos) != 8) break;
        uint32_t csize = (uint32_t)chdr[4] | ((uint32_t)chdr[5] << 8) | ((uint32_t)chdr[6] << 16) | ((uint32_t)chdr[7] << 24);
        pos += 8;
        if (memcmp(chdr, "fmt ", 4) == 0 && csize >= 16) {
            uint8_t fmt[16];
            if (pread(fd, fmt, 16, pos) == 16) {
                audioFmt = (uint16_t)(fmt[0] | (fmt[1] << 8));
                channels = (uint16_t)(fmt[2] | (fmt[3] << 8));
                rate = (uint32_t)fmt[4] | ((uint32_t)fmt[5] << 8) | ((uint32_t)fmt[6] << 16) | ((uint32_t)fmt[7] << 24);
                bits = (uint16_t)(fmt[14] | (fmt[15] << 8));
            }
        } else if (memcmp(chdr, "data", 4) == 0) {
            dataOff = (uint64_t)pos;
            dataLen = (uint64_t)csize;
            break;
        }
        pos += (off_t)csize + (csize & 1);
    }
    close(fd);
    if (audioFmt != 1 || rate == 0 || channels == 0 || bits == 0 || dataLen == 0) return NO;
    double byteRate = (double)rate * (double)channels * ((double)bits / 8.0);
    if (byteRate <= 0.0) return NO;
    if (rateOut) *rateOut = rate;
    if (chOut) *chOut = channels;
    if (bitsOut) *bitsOut = bits;
    if (dataOffOut) *dataOffOut = dataOff;
    if (dataLenOut) *dataLenOut = dataLen;
    if (durOut) *durOut = (double)dataLen / byteRate;
    return YES;
}

static void writeWavHeader(int fd, uint32_t rate, uint16_t channels, uint16_t bits, uint32_t dataBytes) {
    uint8_t h[44];
    uint32_t riffSize = 36 + dataBytes;
    uint32_t byteRate = rate * (uint32_t)channels * (uint32_t)(bits / 8);
    uint16_t blockAlign = (uint16_t)(channels * (bits / 8));
    memcpy(h, "RIFF", 4);
    h[4] = (uint8_t)(riffSize & 0xFF); h[5] = (uint8_t)((riffSize >> 8) & 0xFF);
    h[6] = (uint8_t)((riffSize >> 16) & 0xFF); h[7] = (uint8_t)((riffSize >> 24) & 0xFF);
    memcpy(h + 8, "WAVEfmt ", 8);
    h[16] = 16; h[17] = 0; h[18] = 0; h[19] = 0;
    h[20] = 1; h[21] = 0;
    h[22] = (uint8_t)(channels & 0xFF); h[23] = (uint8_t)((channels >> 8) & 0xFF);
    h[24] = (uint8_t)(rate & 0xFF); h[25] = (uint8_t)((rate >> 8) & 0xFF);
    h[26] = (uint8_t)((rate >> 16) & 0xFF); h[27] = (uint8_t)((rate >> 24) & 0xFF);
    h[28] = (uint8_t)(byteRate & 0xFF); h[29] = (uint8_t)((byteRate >> 8) & 0xFF);
    h[30] = (uint8_t)((byteRate >> 16) & 0xFF); h[31] = (uint8_t)((byteRate >> 24) & 0xFF);
    h[32] = (uint8_t)(blockAlign & 0xFF); h[33] = (uint8_t)((blockAlign >> 8) & 0xFF);
    h[34] = (uint8_t)(bits & 0xFF); h[35] = (uint8_t)((bits >> 8) & 0xFF);
    memcpy(h + 36, "data", 4);
    h[40] = (uint8_t)(dataBytes & 0xFF); h[41] = (uint8_t)((dataBytes >> 8) & 0xFF);
    h[42] = (uint8_t)((dataBytes >> 16) & 0xFF); h[43] = (uint8_t)((dataBytes >> 24) & 0xFF);
    ssize_t wr = pwrite(fd, h, 44, 0);
    (void)wr;
}

static NSString *formatAudioClock(double sec) {
    if (sec < 0.0 || isnan(sec)) sec = 0.0;
    int total = (sec > 0.05 && sec < 1.0) ? 1 : (int)floor(sec + 0.05);
    int mins = total / 60;
    int secs = total % 60;
    return [NSString stringWithFormat:@"%d:%02d", mins, secs];
}

static NSString *findExecutableInPath(NSArray *names) {
    NSArray *dirs = [NSArray arrayWithObjects:@"/usr/bin", @"/bin", @"/usr/local/bin", nil];
    for (NSString *n in names) {
        for (NSString *d in dirs) {
            NSString *cand = [d stringByAppendingPathComponent:n];
            if (access([cand UTF8String], X_OK) == 0) return cand;
        }
    }
    return nil;
}

@class LMAppAudioPlayerView;

@interface LMAppAudioEngine : NSObject {
    pid_t playPID;
    NSString *currentPath;
    double startOffset;
    double startMono;
    double duration;
    BOOL playing;
    NSTimer *tickTimer;
    id activeView;
}
- (BOOL)playFile:(NSString *)absPath fromSeconds:(double)offset view:(id)view;
- (void)pause;
- (void)stop;
- (BOOL)isPlayingPath:(NSString *)absPath;
- (double)currentPositionForPath:(NSString *)absPath;
@end

@implementation LMAppAudioEngine
- (id)init {
    if ((self = [super init])) {
        playPID = -1;
    }
    return self;
}
- (void)dealloc {
    [self stop];
    [currentPath release];
    [super dealloc];
}
- (void)killPlayerProcess {
    if (playPID > 0) {
        kill(playPID, SIGTERM);
        int st = 0;
        for (int i = 0; i < 10; i++) {
            if (waitpid(playPID, &st, WNOHANG) != 0) { playPID = -1; break; }
            usleep(10000);
        }
        if (playPID > 0) {
            kill(playPID, SIGKILL);
            waitpid(playPID, &st, 0);
            playPID = -1;
        }
    }
    if (tickTimer) { [tickTimer invalidate]; [tickTimer release]; tickTimer = nil; }
}
- (void)pause {
    if (!playing) return;
    double elapsed = monotonicNow() - startMono;
    startOffset = MIN(duration > 0.0 ? duration : (startOffset + elapsed), startOffset + MAX(0.0, elapsed));
    playing = NO;
    [self killPlayerProcess];
    if (activeView && [activeView respondsToSelector:@selector(audioEngineDidUpdate)]) {
        [activeView performSelector:@selector(audioEngineDidUpdate)];
    }
}
- (void)stop {
    playing = NO;
    startOffset = 0.0;
    [self killPlayerProcess];
    id prev = activeView;
    activeView = nil;
    [currentPath release]; currentPath = nil;
    if (prev && [prev respondsToSelector:@selector(audioEngineDidUpdate)]) {
        [prev performSelector:@selector(audioEngineDidUpdate)];
    }
}
- (BOOL)playFile:(NSString *)absPath fromSeconds:(double)offset view:(id)view {
    if (![absPath length] || access([absPath UTF8String], R_OK) != 0) return NO;
    id prevView = activeView;
    [self killPlayerProcess];
    playing = NO;
    [currentPath release];
    currentPath = [absPath copy];
    activeView = view;

    uint32_t rate = 0; uint16_t ch = 0, bits = 0;
    uint64_t dataOff = 0, dataLen = 0; double dur = 0.0;
    BOOL isWav = parseWavFileInfo(absPath, &rate, &ch, &bits, &dataOff, &dataLen, &dur);
    duration = isWav ? dur : 0.0;
    if (offset < 0.0) offset = 0.0;
    if (isWav && dur > 0.0 && offset >= dur - 0.05) offset = 0.0;
    startOffset = isWav ? offset : 0.0;

    if (prevView && prevView != view && [prevView respondsToSelector:@selector(audioEngineDidUpdate)]) {
        [prevView performSelector:@selector(audioEngineDidUpdate)];
    }

    if (isWav && bits == 16) {
        NSString *pacat = findExecutableInPath([NSArray arrayWithObjects:@"pacat", nil]);
        NSString *pwplay = findExecutableInPath([NSArray arrayWithObjects:@"pw-play", nil]);
        if (!pacat && !pwplay) {
            if (activeView && [activeView respondsToSelector:@selector(audioEngineDidUpdate)])
                [activeView performSelector:@selector(audioEngineDidUpdate)];
            return NO;
        }
        int fd = open([absPath UTF8String], O_RDONLY | O_CLOEXEC);
        if (fd < 0) return NO;
        uint32_t frameBytes = (uint32_t)ch * 2;
        uint64_t seekBytes = (uint64_t)(startOffset * (double)rate) * (uint64_t)frameBytes;
        if (seekBytes > dataLen) seekBytes = 0;
        lseek(fd, (off_t)(dataOff + seekBytes), SEEK_SET);
        pid_t pid = fork();
        if (pid == 0) {
            dup2(fd, STDIN_FILENO);
            close(fd);
            int devnull = open("/dev/null", O_WRONLY);
            if (devnull >= 0) { dup2(devnull, STDOUT_FILENO); dup2(devnull, STDERR_FILENO); close(devnull); }
            char rbuf[32], cbuf[16];
            snprintf(rbuf, sizeof(rbuf), "%u", rate);
            snprintf(cbuf, sizeof(cbuf), "%u", ch);
            if (pacat) {
                char rarg[48], carg[32];
                snprintf(rarg, sizeof(rarg), "--rate=%s", rbuf);
                snprintf(carg, sizeof(carg), "--channels=%s", cbuf);
                execl([pacat UTF8String], "pacat", "--playback", "--raw", "--format=s16le", rarg, carg, (char *)NULL);
            } else {
                execl([pwplay UTF8String], "pw-play", "--raw", "--format", "s16", "--rate", rbuf, "--channels", cbuf, "-", (char *)NULL);
            }
            _exit(127);
        }
        close(fd);
        if (pid < 0) return NO;
        playPID = pid;
    } else {
        NSString *player = findExecutableInPath([NSArray arrayWithObjects:@"pw-play", @"paplay", @"aplay", nil]);
        if (!player) return NO;
        pid_t pid = fork();
        if (pid == 0) {
            int devnull = open("/dev/null", O_RDWR);
            if (devnull >= 0) { dup2(devnull, STDIN_FILENO); dup2(devnull, STDOUT_FILENO); dup2(devnull, STDERR_FILENO); close(devnull); }
            execl([player UTF8String], [[player lastPathComponent] UTF8String], [absPath UTF8String], (char *)NULL);
            _exit(127);
        }
        if (pid < 0) return NO;
        playPID = pid;
    }
    playing = YES;
    startMono = monotonicNow();
    tickTimer = [[NSTimer scheduledTimerWithTimeInterval:0.125 target:self selector:@selector(tick:) userInfo:nil repeats:YES] retain];
    if (activeView && [activeView respondsToSelector:@selector(audioEngineDidUpdate)]) {
        [activeView performSelector:@selector(audioEngineDidUpdate)];
    }
    return YES;
}
- (void)tick:(NSTimer *)t {
    (void)t;
    if (playPID > 0) {
        int st = 0;
        if (waitpid(playPID, &st, WNOHANG) != 0) {
            playPID = -1;
            playing = NO;
            startOffset = 0.0;
            if (tickTimer) { [tickTimer invalidate]; [tickTimer release]; tickTimer = nil; }
        }
    }
    if (activeView && [activeView respondsToSelector:@selector(audioEngineDidUpdate)]) {
        [activeView performSelector:@selector(audioEngineDidUpdate)];
    }
}
- (BOOL)isPlayingPath:(NSString *)absPath {
    return playing && [absPath length] && [currentPath isEqualToString:absPath];
}
- (double)currentPositionForPath:(NSString *)absPath {
    if (![absPath length] || ![currentPath isEqualToString:absPath]) return 0.0;
    if (!playing) return startOffset;
    double cur = startOffset + MAX(0.0, monotonicNow() - startMono);
    return (duration > 0.0) ? MIN(duration, cur) : cur;
}
@end

@interface LMAppAudioPlayerView : NSView {
    NSString *appDir;
    NSString *audioSrc;
    NSString *resolvedPath;
    NSString *label;
    NSString *placeholder;
    BOOL largeMode;
    double durationSec;
    BOOL wavSeekable;
    LMBarButton *playBtn;
    LMAppAudioEngine *engine;
}
@property (nonatomic, copy) NSString *appDir;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSString *placeholder;
@property (nonatomic, assign) BOOL largeMode;
@property (nonatomic, assign) LMAppAudioEngine *engine;
- (void)setAudioSrc:(NSString *)src;
- (void)syncButtonState;
- (void)audioEngineDidUpdate;
@end

@implementation LMAppAudioPlayerView
@synthesize appDir, label, placeholder, largeMode, engine;
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        playBtn = [[[LMBarButton alloc] initWithFrame:NSMakeRect(10, 10, 44, 34)] autorelease];
        [playBtn configure:@"" label:@"Play audio" selected:NO palette:LMPaletteCurrent()];
        [playBtn setIcon:LMIconPlay];
        [playBtn setPrimary:YES];
        [playBtn setTarget:self];
        [playBtn setAction:@selector(togglePlay:)];
        [self addSubview:playBtn];
    }
    return self;
}
- (void)dealloc {
    [appDir release]; [audioSrc release]; [resolvedPath release];
    [label release]; [placeholder release];
    [super dealloc];
}
- (NSString *)accessibilityLabel {
    NSString *base = [label length] ? label : @"Audio";
    if (![resolvedPath length]) return [NSString stringWithFormat:@"%@, %@", base, [placeholder length] ? placeholder : @"Empty"];
    BOOL playing = engine && [engine isPlayingPath:resolvedPath];
    return [NSString stringWithFormat:@"%@, %@, %@", base, playing ? @"Playing" : @"Paused",
        durationSec > 0.0 ? formatAudioClock(durationSec) : @""];
}
- (void)setAudioSrc:(NSString *)src {
    NSString *clean = src ?: @"";
    NSString *abs = [clean length] ? resolveSafeAppFile(appDir, clean) : nil;
    if ([clean isEqualToString:audioSrc ?: @""] && ((abs == nil && resolvedPath == nil) || [abs isEqualToString:resolvedPath])) {
        return;
    }
    if (resolvedPath && engine && [engine isPlayingPath:resolvedPath]) {
        [engine stop];
    }
    [audioSrc release]; audioSrc = [clean copy];
    [resolvedPath release]; resolvedPath = [abs copy];
    durationSec = 0.0;
    wavSeekable = NO;
    if (resolvedPath) {
        double dur = 0.0;
        if (parseWavFileInfo(resolvedPath, NULL, NULL, NULL, NULL, NULL, &dur)) {
            durationSec = dur;
            wavSeekable = YES;
        }
    }
    [self syncButtonState];
    [self setNeedsDisplay:YES];
}
- (void)syncButtonState {
    BOOL hasFile = [resolvedPath length] > 0;
    BOOL playing = hasFile && engine && [engine isPlayingPath:resolvedPath];
    [playBtn setEnabled:hasFile];
    [playBtn setTitle:largeMode ? (playing ? @"Pause" : @"Play") : @""];
    [playBtn setIcon:playing ? LMIconStop : LMIconPlay];
    [playBtn setToolTip:playing ? @"Pause" : @"Play"];
}
- (void)audioEngineDidUpdate {
    [self syncButtonState];
    [self setNeedsDisplay:YES];
}
- (void)togglePlay:(id)sender {
    (void)sender;
    if (![resolvedPath length] || !engine) return;
    if ([engine isPlayingPath:resolvedPath]) {
        [engine pause];
    } else {
        double pos = [engine currentPositionForPath:resolvedPath];
        [engine playFile:resolvedPath fromSeconds:pos view:self];
    }
}
- (NSRect)trackRect {
    NSRect b = [self bounds];
    CGFloat btnW = largeMode ? 112.0 : 44.0;
    CGFloat left = btnW + 24.0;
    CGFloat right = 92.0;
    CGFloat ty = largeMode ? 44.0 : 34.0;
    return NSMakeRect(left, ty, MAX(40.0, NSWidth(b) - left - right), 6.0);
}
- (void)layoutControls {
    NSRect b = [self bounds];
    CGFloat bh = largeMode ? 48.0 : 34.0;
    CGFloat bw = largeMode ? 112.0 : 44.0;
    CGFloat by = floor((NSHeight(b) - bh) * 0.5);
    [playBtn setFrame:NSMakeRect(12, by, bw, bh)];
    if (largeMode) [playBtn setFont:LMFontWeight(15, 600)];
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    [self layoutControls];
}
- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    if (!wavSeekable || durationSec <= 0.0 || ![resolvedPath length] || !engine) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSRect tr = NSInsetRect([self trackRect], -4, -10);
    if (NSPointInRect(p, tr)) {
        NSRect realTr = [self trackRect];
        double frac = MAX(0.0, MIN(1.0, (p.x - NSMinX(realTr)) / MAX(1.0, NSWidth(realTr))));
        [engine playFile:resolvedPath fromSeconds:frac * durationSec view:self];
    }
}
- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    if (![s length]) { [super keyDown:event]; return; }
    unichar c = [s characterAtIndex:0];
    if (c == ' ' || c == '\r' || c == '\n') { [self togglePlay:nil]; return; }
    if (wavSeekable && durationSec > 0.0 && engine && (c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey)) {
        double cur = [engine currentPositionForPath:resolvedPath];
        double nxt = MAX(0.0, MIN(durationSec, cur + (c == NSRightArrowFunctionKey ? 5.0 : -5.0)));
        [engine playFile:resolvedPath fromSeconds:nxt view:self];
        return;
    }
    [super keyDown:event];
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5) xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
    [LMRawColor(p.controlBg) setFill]; [card fill];
    [LMRawColor(p.border) setStroke]; [card setLineWidth:LMStrokeRule]; [card stroke];

    CGFloat btnW = largeMode ? 112.0 : 44.0;
    CGFloat left = btnW + 24.0;
    NSString *titleText = [label length] ? label : @"Audio";
    if (![resolvedPath length]) {
        NSString *empty = [placeholder length] ? placeholder : @"No audio attached";
        NSDictionary *ta = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(largeMode ? 15 : 13, 500), NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        [empty drawInRect:NSMakeRect(left, floor((NSHeight(b) - 20) * 0.5), MAX(20, NSWidth(b) - left - 16), 20) withAttributes:ta];
        return;
    }
    NSDictionary *ta = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(largeMode ? 15 : 13, 600), NSFontAttributeName,
        LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
    [titleText drawInRect:NSMakeRect(left, largeMode ? 14 : 10, MAX(20, NSWidth(b) - left - 96), 20) withAttributes:ta];

    double pos = engine ? [engine currentPositionForPath:resolvedPath] : 0.0;
    double frac = (durationSec > 0.0) ? MAX(0.0, MIN(1.0, pos / durationSec)) : 0.0;
    NSRect tr = [self trackRect];
    NSBezierPath *bgTrack = [NSBezierPath bezierPathWithRoundedRect:tr xRadius:3 yRadius:3];
    [[LMRawColor(p.ink) colorWithAlphaComponent:0.12] setFill];
    [bgTrack fill];
    if (frac > 0.005) {
        NSRect fillR = NSMakeRect(NSMinX(tr), NSMinY(tr), MAX(6.0, NSWidth(tr) * frac), NSHeight(tr));
        NSBezierPath *fgTrack = [NSBezierPath bezierPathWithRoundedRect:fillR xRadius:3 yRadius:3];
        [LMRawColor(p.accentFill) setFill];
        [fgTrack fill];
    }
    NSString *clock = durationSec > 0.0
        ? [NSString stringWithFormat:@"%@ / %@", formatAudioClock(pos), formatAudioClock(durationSec)]
        : formatAudioClock(pos);
    NSDictionary *ca = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(12, 500), NSFontAttributeName,
        LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
    [clock drawInRect:NSMakeRect(NSWidth(b) - 86, largeMode ? 36 : 26, 76, 18) withAttributes:ca];
}
@end

@protocol LMAppRecordSheetDelegate <NSObject>
- (void)recordSheetDidFinishWithRelPath:(NSString *)relPath
                                   name:(NSString *)name
                               duration:(double)duration
                                   size:(uint64_t)size
                              cancelled:(BOOL)cancelled;
@end

@interface LMAppRecordSheet : NSView {
    id<LMAppRecordSheetDelegate> delegate;
    LMAppAudioEngine *audioEngine;
    NSString *appDir;
    NSString *appSlug;
    NSString *appName;
    NSString *titleText;
    NSString *subdir;
    NSString *subtitleText;
    NSString *warnText;
    NSInteger maxSeconds;
    CGFloat headerInset;
    NSView *panel;
    LMBarButton *cancelBtn;
    LMBarButton *recordBtn;
    LMBarButton *previewBtn;
    LMBarButton *useBtn;
    pid_t recPID;
    int recPipeFD;
    int wavFD;
    NSString *tempWavPath;
    uint32_t dataBytes;
    double elapsedSec;
    double recordedDuration;
    int recState; // 0 = ready, 1 = recording, 2 = recorded
    float bars[7];
    NSTimer *pollTimer;
    BOOL dismissed;
}
+ (instancetype)presentIn:(NSWindow *)owner
                   header:(CGFloat)inset
                   appDir:(NSString *)dir
                  appSlug:(NSString *)slug
                  appName:(NSString *)name
                    title:(NSString *)title
                 subtitle:(NSString *)subtitle
               maxSeconds:(NSInteger)maxSec
                   subdir:(NSString *)sub
              audioEngine:(LMAppAudioEngine *)engine
                 delegate:(id<LMAppRecordSheetDelegate>)del;
- (void)buildControls;
- (void)layoutSheet;
- (void)stopCaptureProcess;
- (void)cancel:(id)sender;
@end

@implementation LMAppRecordSheet
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)lumenBlocksScrollMomentum { return YES; }

static BOOL probeMicMuted(void) {
    NSString *pactl = findExecutableInPath([NSArray arrayWithObjects:@"pactl", nil]);
    if (!pactl) return NO;
    NSTask *t = [[[NSTask alloc] init] autorelease];
    [t setLaunchPath:pactl];
    [t setArguments:[NSArray arrayWithObjects:@"get-source-mute", @"@DEFAULT_SOURCE@", nil]];
    NSPipe *p = [NSPipe pipe];
    [t setStandardOutput:p];
    [t setStandardError:[NSFileHandle fileHandleWithNullDevice]];
    @try {
        [t launch];
        NSData *d = [[p fileHandleForReading] readDataToEndOfFile];
        LMTaskEnded(t);
        NSString *s = [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease];
        return [[s lowercaseString] rangeOfString:@"yes"].location != NSNotFound;
    } @catch (NSException *ex) {
        (void)ex;
        return NO;
    }
}

+ (instancetype)presentIn:(NSWindow *)owner
                   header:(CGFloat)inset
                   appDir:(NSString *)dir
                  appSlug:(NSString *)slug
                  appName:(NSString *)name
                    title:(NSString *)title
                 subtitle:(NSString *)subtitle
               maxSeconds:(NSInteger)maxSec
                   subdir:(NSString *)sub
              audioEngine:(LMAppAudioEngine *)engine
                 delegate:(id<LMAppRecordSheetDelegate>)del {
    NSView *root = [owner contentView];
    LMAppRecordSheet *sheet = [[[self alloc] initWithFrame:[root bounds]] autorelease];
    sheet->headerInset = inset;
    sheet->appDir = [dir copy];
    sheet->appSlug = [slug copy];
    sheet->appName = [name copy];
    sheet->titleText = [([title length] ? title : @"Record Audio") copy];
    sheet->subtitleText = [(subtitle ?: @"") copy];
    sheet->maxSeconds = MAX(5, MIN(300, maxSec));
    sheet->subdir = [([sub length] ? sub : @"audio") copy];
    sheet->audioEngine = engine;
    sheet->delegate = del;
    sheet->recPID = -1;
    sheet->recPipeFD = -1;
    sheet->wavFD = -1;
    if (probeMicMuted()) {
        sheet->warnText = [@"Microphone is muted. Unmute it in Quick Settings to capture audio." copy];
    }
    [sheet setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [sheet buildControls];
    [root addSubview:sheet];
    [sheet layoutSheet];
    [owner makeFirstResponder:sheet];
    return sheet;
}

- (void)dealloc {
    [self stopCaptureProcess];
    if (tempWavPath) unlink([tempWavPath UTF8String]);
    [appDir release]; [appSlug release]; [appName release];
    [titleText release]; [subdir release]; [subtitleText release]; [warnText release];
    [tempWavPath release];
    [super dealloc];
}

- (void)buildControls {
    cancelBtn = makeBarButton(@"Cancel", @"Cancel", self, @selector(cancel:), NSZeroRect);
    [cancelBtn setOutlined:YES];
    [self addSubview:cancelBtn];

    previewBtn = makeBarButton(@"Preview", @"Play recorded preview", self, @selector(previewPressed:), NSZeroRect);
    [previewBtn setIcon:LMIconPlay];
    [previewBtn setTonal:YES];
    [previewBtn setHidden:YES];
    [self addSubview:previewBtn];

    recordBtn = makeBarButton(@"Record", @"Start recording", self, @selector(recordTogglePressed:), NSZeroRect);
    [recordBtn setIcon:LMIconAudio];
    [recordBtn setPrimary:YES];
    [self addSubview:recordBtn];

    useBtn = makeBarButton(@"Use Recording", @"Save and use recording", self, @selector(usePressed:), NSZeroRect);
    [useBtn setIcon:LMIconCheck];
    [useBtn setPrimary:YES];
    [useBtn setHidden:YES];
    [self addSubview:useBtn];
}

- (NSRect)panelRect {
    NSRect b = [self bounds];
    CGFloat pw = MIN(460.0, MAX(288.0, NSWidth(b) - 32.0));
    CGFloat ph = [warnText length] ? 250.0 : 220.0;
    return NSMakeRect(floor((NSWidth(b) - pw) * 0.5), headerInset, pw, ph);
}

- (void)layoutSheet {
    NSRect pr = [self panelRect];
    CGFloat y = NSMaxY(pr) - 48.0;
    CGFloat xRight = NSMaxX(pr) - 16.0;
    if (recState == 2) {
        [useBtn setHidden:NO];
        [previewBtn setHidden:NO];
        [recordBtn setPrimary:NO];
        [recordBtn setTonal:YES];
        [recordBtn setTitle:@"Re-record"];
        CGFloat uw = 136.0, pw = 96.0, rw = 104.0, cw = 84.0;
        [useBtn setFrame:NSMakeRect(xRight - uw, y, uw, 34)];
        [previewBtn setFrame:NSMakeRect(xRight - uw - 8 - pw, y, pw, 34)];
        [recordBtn setFrame:NSMakeRect(xRight - uw - 8 - pw - 8 - rw, y, rw, 34)];
        [cancelBtn setFrame:NSMakeRect(NSMinX(pr) + 16, y, cw, 34)];
    } else if (recState == 1) {
        [useBtn setHidden:YES];
        [previewBtn setHidden:YES];
        [recordBtn setPrimary:NO];
        [recordBtn setTonal:YES];
        [recordBtn setIcon:LMIconStop];
        [recordBtn setTitle:@"Stop"];
        [recordBtn setFrame:NSMakeRect(xRight - 104, y, 104, 34)];
        [cancelBtn setFrame:NSMakeRect(xRight - 104 - 8 - 88, y, 88, 34)];
    } else {
        [useBtn setHidden:YES];
        [previewBtn setHidden:YES];
        [recordBtn setPrimary:YES];
        [recordBtn setTonal:NO];
        [recordBtn setIcon:LMIconAudio];
        [recordBtn setTitle:@"Record"];
        [recordBtn setFrame:NSMakeRect(xRight - 112, y, 112, 34)];
        [cancelBtn setFrame:NSMakeRect(xRight - 112 - 8 - 88, y, 88, 34)];
    }
    [self setNeedsDisplay:YES];
}

- (void)resizeSubviewsWithOldSize:(NSSize)old {
    (void)old;
    [self layoutSheet];
}

- (void)stopCaptureProcess {
    if (pollTimer) { [pollTimer invalidate]; [pollTimer release]; pollTimer = nil; }
    if (recPID > 0) {
        kill(recPID, SIGTERM);
        int st = 0;
        for (int i = 0; i < 10; i++) {
            if (waitpid(recPID, &st, WNOHANG) != 0) { recPID = -1; break; }
            usleep(10000);
        }
        if (recPID > 0) {
            kill(recPID, SIGKILL);
            waitpid(recPID, &st, 0);
            recPID = -1;
        }
    }
    if (recPipeFD >= 0) { close(recPipeFD); recPipeFD = -1; }
    if (wavFD >= 0) {
        writeWavHeader(wavFD, 16000, 1, 16, dataBytes);
        close(wavFD);
        wavFD = -1;
    }
}

- (void)startCapture {
    [audioEngine stop];
    [self stopCaptureProcess];
    if (tempWavPath) { unlink([tempWavPath UTF8String]); [tempWavPath release]; tempWavPath = nil; }
    NSString *parec = findExecutableInPath([NSArray arrayWithObjects:@"parec", nil]);
    if (!parec) {
        [warnText release];
        warnText = [@"Microphone recording (parec) is unavailable on this computer." copy];
        [self layoutSheet];
        return;
    }
    NSString *tmpl = [NSTemporaryDirectory() stringByAppendingPathComponent:@"lumen-rec-XXXXXX.wav"];
    char cbuf[PATH_MAX];
    strncpy(cbuf, [tmpl UTF8String], sizeof(cbuf) - 1);
    cbuf[sizeof(cbuf) - 1] = '\0';
    int fd = mkstemps(cbuf, 4);
    if (fd < 0) return;
    fchmod(fd, 0600);
    writeWavHeader(fd, 16000, 1, 16, 0);
    lseek(fd, 44, SEEK_SET);
    tempWavPath = [[NSString stringWithUTF8String:cbuf] copy];
    wavFD = fd;
    dataBytes = 0;
    elapsedSec = 0.0;
    recordedDuration = 0.0;
    memset(bars, 0, sizeof(bars));

    int pfd[2];
    if (pipe(pfd) != 0) {
        close(wavFD); wavFD = -1;
        return;
    }
    fcntl(pfd[0], F_SETFL, O_NONBLOCK);
    fcntl(pfd[0], F_SETFD, FD_CLOEXEC);
    NSString *propID = [NSString stringWithFormat:@"--property=application.id=userapp.%@", appSlug ?: @"app"];
    NSString *propName = [NSString stringWithFormat:@"--property=application.name=%@", appName ?: @"App"];
    NSString *clientName = [NSString stringWithFormat:@"--client-name=%@", appName ?: @"App"];

    pid_t pid = fork();
    if (pid == 0) {
        close(pfd[0]);
        dup2(pfd[1], STDOUT_FILENO);
        close(pfd[1]);
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) { dup2(devnull, STDIN_FILENO); dup2(devnull, STDERR_FILENO); close(devnull); }
        execl([parec UTF8String], "parec",
              "--format=s16le", "--rate=16000", "--channels=1", "--latency-msec=40",
              [clientName UTF8String], "--stream-name=Recording",
              [propID UTF8String], [propName UTF8String], (char *)NULL);
        _exit(127);
    }
    close(pfd[1]);
    if (pid < 0) {
        close(pfd[0]);
        close(wavFD); wavFD = -1;
        return;
    }
    recPID = pid;
    recPipeFD = pfd[0];
    recState = 1;
    [self layoutSheet];
    pollTimer = [[NSTimer scheduledTimerWithTimeInterval:0.05 target:self selector:@selector(pollCapture:) userInfo:nil repeats:YES] retain];
}

- (void)finishCaptureToReview {
    [self stopCaptureProcess];
    recordedDuration = (double)dataBytes / 32000.0;
    elapsedSec = recordedDuration;
    recState = (dataBytes > 0) ? 2 : 0;
    [self layoutSheet];
}

- (void)pollCapture:(NSTimer *)t {
    (void)t;
    if (recPipeFD < 0 || wavFD < 0) return;
    uint8_t buf[4096];
    double sumSq = 0.0;
    NSUInteger samples = 0;
    for (;;) {
        ssize_t n = read(recPipeFD, buf, sizeof(buf));
        if (n <= 0) break;
        if (write(wavFD, buf, (size_t)n) == n) {
            dataBytes += (uint32_t)n;
        }
        const int16_t *pcm = (const int16_t *)buf;
        size_t cnt = (size_t)n / 2;
        for (size_t i = 0; i < cnt; i++) {
            double v = (double)pcm[i] / 32768.0;
            sumSq += v * v;
            samples++;
        }
    }
    elapsedSec = (double)dataBytes / 32000.0;
    if (samples > 0 && !LMReducedMotion()) {
        float rms = (float)MIN(1.0, sqrt(sumSq / (double)samples) * 4.0);
        for (int i = 0; i < 6; i++) bars[i] = bars[i + 1];
        bars[6] = MAX(0.12f, rms);
    }
    if (elapsedSec >= (double)maxSeconds || (recPID > 0 && waitpid(recPID, NULL, WNOHANG) != 0)) {
        [self finishCaptureToReview];
        return;
    }
    [self setNeedsDisplay:YES];
}

- (void)recordTogglePressed:(id)sender {
    (void)sender;
    if (recState == 1) [self finishCaptureToReview];
    else [self startCapture];
}

- (void)previewPressed:(id)sender {
    (void)sender;
    if (![tempWavPath length] || !audioEngine) return;
    if ([audioEngine isPlayingPath:tempWavPath]) [audioEngine pause];
    else [audioEngine playFile:tempWavPath fromSeconds:0.0 view:nil];
}

- (void)usePressed:(id)sender {
    (void)sender;
    if (dismissed || ![tempWavPath length]) return;
    [audioEngine stop];
    [self stopCaptureProcess];
    NSString *targetDir = [[appDir stringByAppendingPathComponent:@"data"] stringByAppendingPathComponent:subdir];
    [[NSFileManager defaultManager] createDirectoryAtPath:targetDir withIntermediateDirectories:YES attributes:nil error:NULL];
    chmod([targetDir UTF8String], 0700);
    long long ms = (long long)(time(NULL)) * 1000LL;
    NSString *fname = [NSString stringWithFormat:@"%lld-recording.wav", ms];
    NSString *dest = [targetDir stringByAppendingPathComponent:fname];
    NSString *rel = [NSString stringWithFormat:@"%@/%@", subdir, fname];
    NSData *raw = [NSData dataWithContentsOfFile:tempWavPath];
    BOOL ok = raw && [raw writeToFile:dest atomically:YES];
    if (ok) chmod([dest UTF8String], 0600);
    unlink([tempWavPath UTF8String]);
    [tempWavPath release]; tempWavPath = nil;
    dismissed = YES;
    id<LMAppRecordSheetDelegate> del = delegate;
    double dur = recordedDuration;
    uint64_t sz = ok ? (uint64_t)[raw length] : 0;
    [self retain];
    [self removeFromSuperview];
    [del recordSheetDidFinishWithRelPath:ok ? rel : nil name:fname duration:dur size:sz cancelled:!ok];
    [self autorelease];
}

- (void)cancel:(id)sender {
    (void)sender;
    if (dismissed) return;
    dismissed = YES;
    [audioEngine stop];
    [self stopCaptureProcess];
    if (tempWavPath) { unlink([tempWavPath UTF8String]); [tempWavPath release]; tempWavPath = nil; }
    id<LMAppRecordSheetDelegate> del = delegate;
    [self retain];
    [self removeFromSuperview];
    [del recordSheetDidFinishWithRelPath:nil name:@"" duration:0.0 size:0 cancelled:YES];
    [self autorelease];
}

- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    if ([s length] && [s characterAtIndex:0] == 27) { [self cancel:nil]; return; }
    [super keyDown:event];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    [[LMColorInk() colorWithAlphaComponent:p.dark ? LMOpacityScrimDark : LMOpacityScrimLight] setFill];
    NSRectFillUsingOperation([self bounds], NSCompositeSourceOver);

    NSRect pr = [self panelRect];
    NSRect box = NSInsetRect(pr, LMStrokeRule / 2.0, LMStrokeRule / 2.0);
    box.origin.y -= LMRadiusOverlay;
    box.size.height += LMRadiusOverlay;
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
    [LMRawColor(p.dark ? LMPaletteDarkRaised : LMPaletteLightRaised) setFill]; [card fill];
    [LMRawColor(p.dark ? LMPaletteDarkRule : LMPaletteLightRule) setStroke]; [card setLineWidth:LMStrokeRule]; [card stroke];

    NSDictionary *ta = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(18, 600), NSFontAttributeName, LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
    [titleText drawInRect:NSMakeRect(NSMinX(pr) + 20, NSMinY(pr) + 18, NSWidth(pr) - 40, 26) withAttributes:ta];

    NSString *statusLine = (recState == 1) ? @"Recording from microphone…"
        : (recState == 2 ? @"Recording ready — preview or save."
           : ([subtitleText length] ? subtitleText : @"Press Record when you are ready."));
    NSDictionary *sa = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(13, 400), NSFontAttributeName, LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
    [statusLine drawInRect:NSMakeRect(NSMinX(pr) + 20, NSMinY(pr) + 46, NSWidth(pr) - 40, 20) withAttributes:sa];

    CGFloat meterY = NSMinY(pr) + 84;
    // 7-bar voice meter + tabular elapsed / max clock
    CGFloat barStartX = NSMinX(pr) + 20;
    for (int i = 0; i < 7; i++) {
        float lvl = (recState == 1) ? (LMReducedMotion() ? 0.45f : MAX(0.15f, bars[i])) : (recState == 2 ? 0.35f : 0.14f);
        CGFloat h = MAX(6.0, 42.0 * lvl);
        NSRect br = NSMakeRect(barStartX + i * 14, meterY + (42.0 - h) * 0.5, 8, h);
        [LMRawColor(recState == 1 ? p.accentFill : p.border) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:br xRadius:4 yRadius:4] fill];
    }
    NSString *clock = [NSString stringWithFormat:@"%@ / %@", formatAudioClock(elapsedSec), formatAudioClock((double)maxSeconds)];
    NSDictionary *ca = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(22, 600), NSFontAttributeName, LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
    [clock drawInRect:NSMakeRect(barStartX + 116, meterY + 8, NSWidth(pr) - 156, 30) withAttributes:ca];

    if ([warnText length]) {
        NSDictionary *wa = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(12, 500), NSFontAttributeName, LMRawColor(p.warning), NSForegroundColorAttributeName, nil];
        [warnText drawInRect:NSMakeRect(NSMinX(pr) + 20, meterY + 52, NSWidth(pr) - 40, 32) withAttributes:wa];
    }
}
@end

@interface LMAppImageView : NSView {
    NSString *appDir;
    NSString *imageSrc;
    NSString *label;
    NSString *placeholder;
    NSString *fitMode;
    NSString *captionText;
    BOOL fillMode;
    NSString *cachedPath;
    time_t cachedMtime;
    NSImage *cachedImage;
}
@property (nonatomic, copy) NSString *appDir;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSString *placeholder;
@property (nonatomic, copy) NSString *fitMode;
@property (nonatomic, copy) NSString *captionText;
@property (nonatomic, assign) BOOL fillMode;
- (void)setImageSrc:(NSString *)src;
@end
@implementation LMAppImageView
@synthesize appDir, label, placeholder, fitMode, captionText, fillMode;
- (BOOL)isFlipped { return YES; }
- (void)dealloc {
    [appDir release];
    [imageSrc release];
    [label release];
    [placeholder release];
    [fitMode release];
    [captionText release];
    [cachedPath release];
    [cachedImage release];
    [super dealloc];
}
- (void)setCaptionText:(NSString *)cap {
    NSString *clean = cap ?: @"";
    if ([clean isEqualToString:captionText ?: @""]) return;
    [captionText release];
    captionText = [clean copy];
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel {
    if ([captionText length]) return captionText;
    return [label length] ? label : ([placeholder length] ? placeholder : @"Image");
}
- (NSString *)resolvedPathForSrc:(NSString *)src {
    return lmResolveAppAssetPath(appDir, src);
}
- (void)setImageSrc:(NSString *)src {
    NSString *clean = src ?: @"";
    if ([clean isEqualToString:imageSrc ?: @""] && ![clean length]) return;
    [imageSrc release];
    imageSrc = [clean copy];
    if ([clean hasPrefix:@"data:image/"]) {
        NSRange comma = [clean rangeOfString:@","];
        if (comma.location != NSNotFound) {
            NSString *b64 = [clean substringFromIndex:comma.location + 1];
            NSData *raw = [[[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters] autorelease];
            NSImage *img = raw ? [[[NSImage alloc] initWithData:raw] autorelease] : nil;
            [cachedPath release]; cachedPath = [clean copy];
            cachedMtime = 0;
            [cachedImage release]; cachedImage = [img retain];
            [self setNeedsDisplay:YES];
            return;
        }
    }
    NSString *resolved = [self resolvedPathForSrc:clean];
    if (!resolved) {
        [cachedPath release]; cachedPath = nil;
        cachedMtime = 0;
        [cachedImage release]; cachedImage = nil;
        [self setNeedsDisplay:YES];
        return;
    }
    struct stat st;
    time_t mt = (stat([resolved UTF8String], &st) == 0) ? st.st_mtime : 0;
    if (![resolved isEqualToString:cachedPath] || mt != cachedMtime) {
        [cachedPath release]; cachedPath = [resolved copy];
        cachedMtime = mt;
        [cachedImage release];
        cachedImage = [[NSImage alloc] initWithContentsOfFile:resolved];
    }
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSRect b = NSInsetRect([self bounds], 0.5, 0.5);
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:b xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
    [LMRawColor(p.controlBg) setFill];
    [card fill];
    [LMRawColor(p.border) setStroke];
    [card setLineWidth:LMStrokeRule];
    [card stroke];

    BOOL cover = [fitMode isEqualToString:@"cover"];
    CGFloat footerH = (!cover && [label length] && ![captionText length]) ? ceil(20.0 * gAppTextScale) : 0.0;
    CGFloat inset = cover ? 1.0 : 8.0;
    NSRect mediaRect = NSMakeRect(inset, inset, MAX(0, NSWidth(b) - inset * 2.0), MAX(0, NSHeight(b) - inset * 2.0 - footerH));
    if (cachedImage && [cachedImage size].width > 0 && [cachedImage size].height > 0 && NSWidth(mediaRect) > 4 && NSHeight(mediaRect) > 4) {
        NSSize isz = [cachedImage size];
        CGFloat sx = NSWidth(mediaRect) / isz.width;
        CGFloat sy = NSHeight(mediaRect) / isz.height;
        CGFloat sc = cover ? MAX(sx, sy) : MIN(sx, sy);
        CGFloat dw = floor(isz.width * sc);
        CGFloat dh = floor(isz.height * sc);
        NSRect dest = NSMakeRect(floor(NSMinX(mediaRect) + (NSWidth(mediaRect) - dw) * 0.5),
                                 floor(NSMinY(mediaRect) + (NSHeight(mediaRect) - dh) * 0.5),
                                 dw, dh);
        [NSGraphicsContext saveGraphicsState];
        [[NSBezierPath bezierPathWithRoundedRect:(cover ? b : dest) xRadius:(cover ? LMRadiusPlate : 6) yRadius:(cover ? LMRadiusPlate : 6)] addClip];
        [cachedImage drawInRect:dest
                       fromRect:NSZeroRect
                      operation:NSCompositeSourceOver
                       fraction:1.0
                 respectFlipped:YES
                          hints:nil];
        [NSGraphicsContext restoreGraphicsState];
    } else {
        NSString *msg = [placeholder length] ? placeholder : @"No photo attached";
        NSDictionary *pa = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(14.0 * gAppTextScale, 400), NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        NSSize ts = [msg sizeWithAttributes:pa];
        [msg drawAtPoint:NSMakePoint(floor(NSMinX(mediaRect) + (NSWidth(mediaRect) - ts.width) * 0.5),
                                     floor(NSMinY(mediaRect) + (NSHeight(mediaRect) - ts.height) * 0.5))
          withAttributes:pa];
    }
    if ([captionText length]) {
        // High-contrast opaque raised caption plate per HIG over arbitrary imagery.
        NSFont *cf = LMFontWeight(20.0 * gAppTextScale, 600);
        NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
        [ps setAlignment:NSCenterTextAlignment];
        [ps setLineBreakMode:NSLineBreakByWordWrapping];
        NSDictionary *ca = [NSDictionary dictionaryWithObjectsAndKeys:
            cf, NSFontAttributeName,
            LMRawColor(p.ink), NSForegroundColorAttributeName,
            ps, NSParagraphStyleAttributeName, nil];
        CGFloat maxW = MAX(80.0, NSWidth(b) - 48.0);
        CGFloat textH = MAX(ceil(28.0 * gAppTextScale), ceil([captionText boundingRectWithSize:NSMakeSize(maxW, 180.0) options:NSStringDrawingUsesLineFragmentOrigin attributes:ca].size.height));
        CGFloat plateH = MIN(NSHeight(b) * 0.45, textH + 22.0);
        NSRect plateR = NSMakeRect(NSMinX(b) + 12.0, NSMaxY(b) - plateH - 12.0, MAX(40.0, NSWidth(b) - 24.0), plateH);
        NSBezierPath *pp = [NSBezierPath bezierPathWithRoundedRect:plateR xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
        [[LMRawColor(p.controlBg) colorWithAlphaComponent:0.94] setFill];
        [pp fill];
        [LMRawColor(p.border) setStroke];
        [pp setLineWidth:LMStrokeRule];
        [pp stroke];
        [captionText drawInRect:NSMakeRect(NSMinX(plateR) + 14.0, NSMinY(plateR) + 11.0, NSWidth(plateR) - 28.0, plateH - 20.0) withAttributes:ca];
    } else if (!cover && [label length]) {
        NSDictionary *la = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(12.0 * gAppTextScale, 500), NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        [label drawInRect:NSMakeRect(12, NSMaxY(b) - ceil(20.0 * gAppTextScale) - 2.0, MAX(0, NSWidth(b) - 24), ceil(18.0 * gAppTextScale)) withAttributes:la];
    }
}
@end

@interface LMAppDateControl : NSControl <NSTextFieldDelegate> {
    NSTextField *field;
    LMBarButton *calButton;
    NSString *fieldLabel;
    id ctrlTarget;
    SEL ctrlAction;
}
@property (nonatomic, copy) NSString *fieldLabel;
- (NSTextField *)textField;
- (NSString *)isoDateString;
- (void)layoutControls;
@end

@implementation LMAppDateControl
@synthesize fieldLabel;
- (BOOL)isFlipped { return YES; }
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        field = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [[field cell] setPlaceholderString:@"YYYY-MM-DD"];
        [field setDelegate:self];
        [self addSubview:field];
        calButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [calButton configure:@"" label:@"Choose date" selected:NO palette:LMPaletteCurrent()];
        [calButton setIcon:LMIconCalendar];
        [calButton setOutlined:YES];
        [calButton setTarget:self];
        [calButton setAction:@selector(openPicker:)];
        [self addSubview:calButton];
    }
    return self;
}
- (void)dealloc {
    [field setDelegate:nil];
    [fieldLabel release];
    [super dealloc];
}
- (NSTextField *)textField { return field; }
- (void)setTarget:(id)t { ctrlTarget = t; }
- (id)target { return ctrlTarget; }
- (void)setAction:(SEL)a { ctrlAction = a; }
- (SEL)action { return ctrlAction; }
- (void)setFont:(NSFont *)font { [field setFont:font]; }
- (void)setEnabled:(BOOL)flag {
    [super setEnabled:flag];
    [field setEnabled:flag];
    [calButton setEnabled:flag];
}
- (NSString *)accessibilityLabel {
    NSString *val = [self isoDateString];
    if ([fieldLabel length] && [val length]) return [NSString stringWithFormat:@"%@, %@", fieldLabel, val];
    return [fieldLabel length] ? fieldLabel : @"Date";
}
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder {
    return [[self window] makeFirstResponder:field];
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    [self layoutControls];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    (void)old;
    [self layoutControls];
}
- (void)layoutControls {
    NSRect b = [self bounds];
    CGFloat btnW = 34.0;
    CGFloat gap = 6.0;
    CGFloat fw = MAX(40.0, NSWidth(b) - btnW - gap);
    BOOL rtl = LMViewIsRTL(self);
    [field setFrame:LMLogicalRect(b, NSMakeRect(0, 0, fw, NSHeight(b)), rtl)];
    [calButton setFrame:LMLogicalRect(b, NSMakeRect(fw + gap, 0, btnW, NSHeight(b)), rtl)];
}
static NSString *lmISOStringForDay(NSCalendarDate *day) {
    if (!day) return @"";
    return [NSString stringWithFormat:@"%04ld-%02ld-%02ld",
        (long)[day yearOfCommonEra], (long)[day monthOfYear], (long)[day dayOfMonth]];
}
- (NSString *)isoDateString {
    NSString *raw = [[field stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    NSCalendarDate *parsed = LMParseCivilDay(raw);
    return parsed ? lmISOStringForDay(parsed) : raw;
}
- (NSString *)stringValue { return [self isoDateString]; }
- (void)setStringValue:(NSString *)val {
    NSString *clean = val ?: @"";
    NSCalendarDate *parsed = LMParseCivilDay(clean);
    NSString *shown = parsed ? lmISOStringForDay(parsed) : clean;
    if (![[field stringValue] isEqualToString:shown]) [field setStringValue:shown];
}
- (void)openPicker:(id)sender {
    (void)sender;
    LMDatePicker *picker = [[LMDatePicker new] autorelease];
    NSCalendarDate *day = LMParseCivilDay([field stringValue]);
    [picker openFrom:calButton day:day target:self action:@selector(datePicked:)];
}
- (void)datePicked:(LMDatePicker *)picker {
    NSCalendarDate *day = [picker civilDay];
    if (!day) return;
    [field setStringValue:lmISOStringForDay(day)];
    if (ctrlTarget && ctrlAction) [NSApp sendAction:ctrlAction to:ctrlTarget from:self];
}
- (void)controlTextDidEndEditing:(NSNotification *)note {
    (void)note;
    NSCalendarDate *parsed = LMParseCivilDay([field stringValue]);
    if (parsed) [field setStringValue:lmISOStringForDay(parsed)];
    if (ctrlTarget && ctrlAction) [NSApp sendAction:ctrlAction to:ctrlTarget from:self];
}
@end

@interface LMAppChipFlowView : NSView {
    NSArray *items;
    NSMutableSet *checkedKeys;
    NSString *listLabel;
    NSString *checkedBindKey;
    NSString *changeAction;
    NSString *nodeID;
    NSInteger focusIdx;
    NSMutableArray *chipRects;
    id appOwner;
}
@property (nonatomic, assign) id appOwner;
@property (nonatomic, copy) NSString *listLabel;
@property (nonatomic, copy) NSString *checkedBindKey;
@property (nonatomic, copy) NSString *changeAction;
@property (nonatomic, copy) NSString *nodeID;
- (void)updateItems:(NSArray *)newItems checked:(NSArray *)chk;
- (CGFloat)recomputeChipRectsForWidth:(CGFloat)availW;
- (CGFloat)naturalHeightForWidth:(CGFloat)w;
@end

@implementation LMAppChipFlowView
@synthesize appOwner, listLabel, checkedBindKey, changeAction, nodeID;
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        checkedKeys = [NSMutableSet new];
        chipRects = [NSMutableArray new];
        focusIdx = 0;
    }
    return self;
}
- (void)dealloc {
    [items release]; [checkedKeys release]; [listLabel release];
    [checkedBindKey release]; [changeAction release]; [nodeID release];
    [chipRects release];
    [super dealloc];
}
- (NSString *)accessibilityLabel { return listLabel ?: @"Tags"; }
- (void)updateItems:(NSArray *)newItems checked:(NSArray *)chk {
    [items release];
    items = [(newItems ?: [NSArray array]) copy];
    [checkedKeys removeAllObjects];
    for (id k in (chk ?: [NSArray array])) {
        NSString *ks = safeStateString(k);
        if ([ks length]) [checkedKeys addObject:ks];
    }
    if (focusIdx >= (NSInteger)[items count]) focusIdx = MAX(0, (NSInteger)[items count] - 1);
    [self recomputeChipRectsForWidth:NSWidth([self bounds])];
    [self setNeedsDisplay:YES];
}
- (CGFloat)recomputeChipRectsForWidth:(CGFloat)availW {
    [chipRects removeAllObjects];
    CGFloat w = MAX(120.0, availW);
    CGFloat headerH = [listLabel length] ? 22.0 : 0.0;
    CGFloat x = 0.0, y = headerH + 2.0;
    CGFloat chipH = 32.0, gap = 8.0;
    for (NSUInteger i = 0; i < [items count]; i++) {
        id entry = [items objectAtIndex:i];
        NSString *t = [entry isKindOfClass:[NSDictionary class]] ? rowTitleForDict(entry) : [entry description];
        CGFloat textW = [t length] ? LMStableTextWidth(t, 13.0, LMTypeSemiBoldWeight) : 24.0;
        CGFloat cw = MIN(w, MAX(60.0, ceil(textW + 40.0)));
        if (x > 0.0 && x + cw > w) {
            x = 0.0;
            y += chipH + gap;
        }
        [chipRects addObject:[NSValue valueWithRect:NSMakeRect(x, y, cw, chipH)]];
        x += cw + gap;
    }
    return [items count] ? (y + chipH + 4.0) : (headerH + 36.0);
}
- (CGFloat)naturalHeightForWidth:(CGFloat)w {
    return [self recomputeChipRectsForWidth:w];
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    [self recomputeChipRectsForWidth:NSWidth(frame)];
}
- (void)toggleIndex:(NSUInteger)idx {
    if (idx >= [items count]) return;
    NSString *k = rowKeyForEntry([items objectAtIndex:idx], idx);
    BOOL nowChecked = ![checkedKeys containsObject:k];
    if (nowChecked) [checkedKeys addObject:k];
    else [checkedKeys removeObject:k];
    NSMutableArray *ordered = [NSMutableArray array];
    for (NSUInteger i = 0; i < [items count]; i++) {
        NSString *rk = rowKeyForEntry([items objectAtIndex:i], i);
        if ([checkedKeys containsObject:rk]) [ordered addObject:rk];
    }
    if (appOwner && [checkedBindKey length]) {
        [appOwner performSelector:@selector(setStateKey:value:) withObject:checkedBindKey withObject:ordered];
    }
    if (appOwner && [changeAction length]) {
        NSDictionary *args = [NSDictionary dictionaryWithObjectsAndKeys:
            k, @"key", k, @"id",
            [NSNumber numberWithBool:nowChecked], @"checked",
            ordered, @"values",
            nodeID ?: @"", @"source_id", nil];
        [appOwner performSelector:@selector(dispatchActionNamed:args:) withObject:changeAction withObject:args];
    }
    [self setNeedsDisplay:YES];
}
- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSUInteger i = 0; i < [chipRects count]; i++) {
        if (NSPointInRect(pt, [[chipRects objectAtIndex:i] rectValue])) {
            focusIdx = (NSInteger)i;
            [self toggleIndex:i];
            return;
        }
    }
}
- (void)keyDown:(NSEvent *)event {
    if (![items count]) { [super keyDown:event]; return; }
    NSString *chars = [event charactersIgnoringModifiers];
    if (![chars length]) { [super keyDown:event]; return; }
    unichar c = [chars characterAtIndex:0];
    if (c == ' ' || c == '\r' || c == '\n') {
        [self toggleIndex:(NSUInteger)MAX(0, MIN(focusIdx, (NSInteger)[items count] - 1))];
        return;
    }
    if (c == NSRightArrowFunctionKey || c == NSDownArrowFunctionKey) {
        focusIdx = MIN((NSInteger)[items count] - 1, focusIdx + 1);
        [self setNeedsDisplay:YES];
        return;
    }
    if (c == NSLeftArrowFunctionKey || c == NSUpArrowFunctionKey) {
        focusIdx = MAX(0, focusIdx - 1);
        [self setNeedsDisplay:YES];
        return;
    }
    if (c == NSHomeFunctionKey) { focusIdx = 0; [self setNeedsDisplay:YES]; return; }
    if (c == NSEndFunctionKey) { focusIdx = (NSInteger)[items count] - 1; [self setNeedsDisplay:YES]; return; }
    [super keyDown:event];
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    BOOL focused = ([[self window] firstResponder] == self && [[self window] isKeyWindow]);
    if ([listLabel length]) {
        NSDictionary *ha = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(12, 600), NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        [listLabel drawInRect:NSMakeRect(2, 0, MAX(0, NSWidth([self bounds]) - 4), 18) withAttributes:ha];
    }
    if ([chipRects count] != [items count]) [self recomputeChipRectsForWidth:NSWidth([self bounds])];
    for (NSUInteger i = 0; i < [items count] && i < [chipRects count]; i++) {
        NSRect r = [[chipRects objectAtIndex:i] rectValue];
        id entry = [items objectAtIndex:i];
        NSString *k = rowKeyForEntry(entry, i);
        NSString *t = [entry isKindOfClass:[NSDictionary class]] ? rowTitleForDict(entry) : [entry description];
        BOOL on = [checkedKeys containsObject:k];
        CGFloat rad = on ? (CGFloat)LMRadiusControlSelected : MIN((CGFloat)LMRadiusButton, NSHeight(r) * 0.5);
        NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5) xRadius:rad yRadius:rad];
        [LMRawColor(on ? p.accentSoft : p.controlBg) setFill];
        [pill fill];
        BOOL isFocus = focused && (NSInteger)i == focusIdx;
        [LMRawColor(isFocus ? p.accentFocus : (on ? p.accentBorder : p.border)) setStroke];
        [pill setLineWidth:isFocus ? LMStrokeFocus : LMStrokeRule];
        [pill stroke];
        if (on) {
            NSRect chkR = LMLogicalRect(r, NSMakeRect(NSMinX(r) + 10, NSMinY(r) + 9, 14, 14), rtl);
            LMDrawIcon(LMIconCheck, chkR, LMRawColor(p.accentText), rtl);
        }
        NSDictionary *ta = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(13, on ? 600 : 500), NSFontAttributeName,
            LMRawColor(on ? p.accentText : p.ink), NSForegroundColorAttributeName, nil];
        CGFloat tx = on ? (NSMinX(r) + 28) : (NSMinX(r) + 14);
        CGFloat tw = MAX(0, NSMaxX(r) - tx - 10);
        [t drawInRect:LMLogicalRect(r, NSMakeRect(tx, NSMinY(r) + 7, tw, 18), rtl) withAttributes:ta];
    }
}
@end

@interface LMAppRowList : LMRowList {
    NSArray *items;
    NSString *selectedKey;
    NSString *listLabel;
    NSString *selectAction;
    NSString *activateAction;
    NSString *selectedBindKey;
    BOOL multiSelect;
    NSMutableSet *checkedKeys;
    NSString *checkedBindKey;
    NSString *changeAction;
    NSString *nodeID;
    id appOwner;
}
@property (nonatomic, assign) id appOwner;
@property (nonatomic, copy) NSString *selectAction;
@property (nonatomic, copy) NSString *activateAction;
@property (nonatomic, copy) NSString *selectedBindKey;
@property (nonatomic, copy) NSString *listLabel;
@property (nonatomic, assign) BOOL multiSelect;
@property (nonatomic, copy) NSString *checkedBindKey;
@property (nonatomic, copy) NSString *changeAction;
@property (nonatomic, copy) NSString *nodeID;
- (void)updateItems:(NSArray *)newItems selected:(NSString *)sel checked:(NSArray *)chk;
- (NSString *)selectedKey;
@end
@implementation LMAppRowList
@synthesize appOwner, selectAction, activateAction, selectedBindKey, listLabel, multiSelect, checkedBindKey, changeAction, nodeID;
- (BOOL)isFlipped { return YES; }
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        checkedKeys = [NSMutableSet new];
    }
    return self;
}
- (void)dealloc {
    [items release];
    [selectedKey release];
    [listLabel release];
    [selectAction release];
    [activateAction release];
    [selectedBindKey release];
    [checkedKeys release];
    [checkedBindKey release];
    [changeAction release];
    [nodeID release];
    [super dealloc];
}
- (void)updateItems:(NSArray *)newItems selected:(NSString *)sel checked:(NSArray *)chk {
    [items release];
    items = [(newItems ?: [NSArray array]) copy];
    [selectedKey release];
    selectedKey = [(sel ?: @"") copy];
    [checkedKeys removeAllObjects];
    for (id k in (chk ?: [NSArray array])) {
        NSString *ks = safeStateString(k);
        if ([ks length]) [checkedKeys addObject:ks];
    }
    NSMutableArray *keys = [NSMutableArray array];
    for (NSUInteger i = 0; i < [items count]; i++) {
        [keys addObject:rowKeyForEntry([items objectAtIndex:i], i)];
    }
    [self publishRows:keys selected:[selectedKey length] ? selectedKey : nil];
    [self setNeedsDisplay:YES];
}
- (NSString *)selectedKey { return selectedKey; }
- (NSString *)accessibilityLabel { return listLabel ?: @"List"; }
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return multiSelect; }
- (NSString *)findTitleForRow:(NSUInteger)i {
    id entry = i < [items count] ? [items objectAtIndex:i] : nil;
    return [entry isKindOfClass:[NSDictionary class]] ? rowTitleForDict(entry) : [entry description];
}
// Selecting a row of a list with check boxes changes its check. Typing a name only goes there.
- (void)goToFoundRow:(NSUInteger)i {
    if (multiSelect) [self lumenAccessibilityFocusAtIndex:i];
    else [super goToFoundRow:i];
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [items count]) return @"";
    id entry = [items objectAtIndex:i];
    NSString *base = [entry isKindOfClass:[NSDictionary class]]
        ? [NSString stringWithFormat:@"%@ %@", rowTitleForDict(entry), rowDetailForDict(entry)]
        : [entry description];
    if (multiSelect) {
        NSString *k = rowKeyForEntry(entry, i);
        return [base stringByAppendingString:[checkedKeys containsObject:k] ? @", checked" : @", unchecked"];
    }
    return base;
}
- (NSRect)rectForRow:(NSUInteger)i {
    CGFloat headerH = [listLabel length] ? 22.0 : 0.0;
    return NSMakeRect(0, headerH + (CGFloat)i * 48.0, NSWidth([self bounds]), 46.0);
}
- (void)toggleRow:(NSUInteger)i {
    if (i == NSNotFound || i >= [items count]) return;
    NSString *k = rowKeyForEntry([items objectAtIndex:i], i);
    BOOL nowChecked = ![checkedKeys containsObject:k];
    if (nowChecked) [checkedKeys addObject:k];
    else [checkedKeys removeObject:k];
    NSMutableArray *ordered = [NSMutableArray array];
    for (NSUInteger idx = 0; idx < [items count]; idx++) {
        NSString *rk = rowKeyForEntry([items objectAtIndex:idx], idx);
        if ([checkedKeys containsObject:rk]) [ordered addObject:rk];
    }
    if (appOwner && [checkedBindKey length]) {
        [appOwner performSelector:@selector(setStateKey:value:) withObject:checkedBindKey withObject:ordered];
    }
    NSString *act = [changeAction length] ? changeAction : selectAction;
    if (appOwner && [act length]) {
        NSDictionary *args = [NSDictionary dictionaryWithObjectsAndKeys:
            k, @"key", k, @"id",
            [NSNumber numberWithBool:nowChecked], @"checked",
            ordered, @"values",
            nodeID ?: @"", @"source_id", nil];
        [appOwner performSelector:@selector(dispatchActionNamed:args:) withObject:act withObject:args];
    }
    [self setNeedsDisplay:YES];
}
- (BOOL)selectRow:(NSUInteger)i {
    if (multiSelect) {
        if (i != NSNotFound && i < [items count]) [self toggleRow:i];
        return YES;
    }
    if (i == NSNotFound || i >= [items count]) {
        [selectedKey release]; selectedKey = [@"" copy];
        [self publishRows:[rowSelection keys] selected:nil];
        return YES;
    }
    NSString *k = rowKeyForEntry([items objectAtIndex:i], i);
    [selectedKey release]; selectedKey = [k copy];
    [self publishRows:[rowSelection keys] selected:k];
    if (appOwner && [selectedBindKey length]) {
        [appOwner performSelector:@selector(setStateKey:value:) withObject:selectedBindKey withObject:k];
    }
    if (appOwner && [selectAction length]) {
        NSDictionary *args = [NSDictionary dictionaryWithObjectsAndKeys:k, @"key", k, @"id", listLabel ?: @"", @"source_label", nodeID ?: @"", @"source_id", nil];
        [appOwner performSelector:@selector(dispatchActionNamed:args:) withObject:selectAction withObject:args];
    }
    [self setNeedsDisplay:YES];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (multiSelect) {
        if (i != NSNotFound && i < [items count]) [self toggleRow:i];
        return YES;
    }
    if (i == NSNotFound || i >= [items count]) return [self selectRow:i];
    if (![activateAction length] || [activateAction isEqualToString:selectAction]) {
        return [self selectRow:i];
    }
    NSString *k = rowKeyForEntry([items objectAtIndex:i], i);
    [selectedKey release]; selectedKey = [k copy];
    [self publishRows:[rowSelection keys] selected:k];
    if (appOwner && [selectedBindKey length]) {
        [appOwner performSelector:@selector(setStateKey:value:) withObject:selectedBindKey withObject:k];
    }
    if (appOwner) {
        NSDictionary *args = [NSDictionary dictionaryWithObjectsAndKeys:k, @"key", k, @"id", nodeID ?: @"", @"source_id", nil];
        [appOwner performSelector:@selector(dispatchActionNamed:args:) withObject:activateAction withObject:args];
    }
    [self setNeedsDisplay:YES];
    return YES;
}
- (void)keyDown:(NSEvent *)event {
    if ([self findByTyping:event]) return;
    if (multiSelect && [[event charactersIgnoringModifiers] isEqualToString:@" "]) {
        NSUInteger f = [self focusedRow];
        if (f != NSNotFound && f < [items count]) {
            [self toggleRow:f];
            return;
        }
    }
    [super keyDown:event];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    [[self window] makeFirstResponder:self];
    for (NSUInteger i = 0; i < [items count]; i++) {
        if (!NSPointInRect(p, [self rectForRow:i])) continue;
        [self lumenAccessibilityFocusAtIndex:i];
        if (multiSelect) [self toggleRow:i];
        else if ([event clickCount] >= 2) [self activateRow:i];
        else [self selectRow:i];
        return;
    }
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    if ([listLabel length]) {
        NSDictionary *ha = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(12, 600), NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        [listLabel drawInRect:NSMakeRect(10, 2, MAX(0, NSWidth([self bounds]) - 20), 18) withAttributes:ha];
    }
    for (NSUInteger i = 0; i < [items count]; i++) {
        NSRect r = [self rectForRow:i];
        [self drawSelectionForRow:i inRect:r];
        id entry = [items objectAtIndex:i];
        NSString *rk = rowKeyForEntry(entry, i);
        NSString *t = [entry isKindOfClass:[NSDictionary class]] ? rowTitleForDict(entry) : [entry description];
        NSString *d = [entry isKindOfClass:[NSDictionary class]] ? rowDetailForDict(entry) : @"";
        NSString *ic = [entry isKindOfClass:[NSDictionary class]] ? jStr(entry, @"icon") : @"";
        NSString *itemTone = [entry isKindOfClass:[NSDictionary class]] ? jStr(entry, @"tone") : @"";
        BOOL hasTone = ([itemTone isEqualToString:@"danger"] || [itemTone isEqualToString:@"warning"] ||
                        [itemTone isEqualToString:@"success"] || [itemTone isEqualToString:@"accent"]);
        NSColor *toneCol = hasTone ? lmToneColor(itemTone) : nil;
        if (toneCol) {
            [toneCol setFill];
            NSRect barR = LMLogicalRect(r, NSMakeRect(2, NSMinY(r) + 6, 3, NSHeight(r) - 12), rtl);
            [[NSBezierPath bezierPathWithRoundedRect:barR xRadius:1.5 yRadius:1.5] fill];
        }
        CGFloat x = 12;
        if (multiSelect) {
            BOOL isChecked = [checkedKeys containsObject:rk];
            NSRect boxR = LMLogicalRect(r, NSMakeRect(10, NSMinY(r) + 13, 20, 20), rtl);
            NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(boxR, 0.5, 0.5)
                xRadius:LMRadiusCheckbox yRadius:LMRadiusCheckbox];
            [LMRawColor(isChecked ? p.accentFill : p.controlBg) setFill];
            [box fill];
            [LMRawColor(isChecked ? p.accentFill : p.outline) setStroke];
            [box setLineWidth:1.2];
            [box stroke];
            if (isChecked) {
                LMDrawIcon(LMIconCheck, NSInsetRect(boxR, 3, 3), LMRawColor(p.onAccent), rtl);
            }
            x = 38;
        }
        if ([ic length]) {
            NSRect icR = LMLogicalRect(r, NSMakeRect(x, NSMinY(r) + 13, 18, 18), rtl);
            LMDrawIcon(lmIconEnum(ic), icR, toneCol ?: LMRawColor(p.muted), rtl);
            x += 24;
        }
        NSDictionary *ta = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(14, hasTone ? 600 : 500), NSFontAttributeName,
            toneCol ?: LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
        NSDictionary *da = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(12, 400), NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        CGFloat textW = MAX(0, NSWidth(r) - x - 12);
        [t drawInRect:LMLogicalRect(r, NSMakeRect(x, NSMinY(r) + 6, textW, 18), rtl) withAttributes:ta];
        if ([d length]) {
            [d drawInRect:LMLogicalRect(r, NSMakeRect(x, NSMinY(r) + 25, textW, 16), rtl) withAttributes:da];
        }
    }
}
@end

@interface LMUserCanvasView : NSView {
    NSMutableArray *items;
    NSString *selectedID;
    NSString *canvasLabel;
    NSString *selectAction;
    NSString *moveAction;
    NSString *clickAction;
    NSString *backgroundStyle;
    NSString *appDir;
    NSString *nodeID;
    BOOL draggableItems;
    NSString *draggingID;
    NSPoint dragStartMouse;
    NSPoint dragStartOrigin;
    NSMutableDictionary *imageCache;
    NSMutableDictionary *rotAnimFrom;
    NSMutableDictionary *rotAnimTo;
    NSMutableDictionary *rotAnimStart;
    NSTimer *rotFallbackTimer;
    id appOwner;
}
@property (nonatomic, assign) id appOwner;
@property (nonatomic, copy) NSString *appDir;
@property (nonatomic, copy) NSString *nodeID;
@property (nonatomic, copy) NSString *canvasLabel;
@property (nonatomic, copy) NSString *selectAction;
@property (nonatomic, copy) NSString *moveAction;
@property (nonatomic, copy) NSString *clickAction;
@property (nonatomic, copy) NSString *backgroundStyle;
@property (nonatomic, assign) BOOL draggableItems;
- (void)updateItems:(NSArray *)newItems selected:(NSString *)sel;
@end
@implementation LMUserCanvasView
- (BOOL)lumenAllowsNavigationSwipeAt:(NSPoint)point { (void)point; return NO; }
@synthesize appOwner, appDir, nodeID, canvasLabel, selectAction, moveAction, clickAction, backgroundStyle, draggableItems;
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        draggableItems = YES;
        backgroundStyle = [@"dots" copy];
        imageCache = [NSMutableDictionary new];
        rotAnimFrom = [NSMutableDictionary new];
        rotAnimTo = [NSMutableDictionary new];
        rotAnimStart = [NSMutableDictionary new];
    }
    return self;
}
- (void)dealloc {
    [rotFallbackTimer invalidate]; rotFallbackTimer = nil;
    [items release];
    [selectedID release];
    [canvasLabel release];
    [selectAction release];
    [moveAction release];
    [clickAction release];
    [backgroundStyle release];
    [appDir release];
    [nodeID release];
    [draggingID release];
    [imageCache release];
    [rotAnimFrom release];
    [rotAnimTo release];
    [rotAnimStart release];
    [super dealloc];
}
- (NSString *)accessibilityLabel { return canvasLabel ?: @"Canvas"; }
- (void)scheduleRotFrame {
    if (![rotAnimStart count]) {
        [rotFallbackTimer invalidate]; rotFallbackTimer = nil;
        return;
    }
    NSWindow *w = [self window];
    GSDisplayServer *srv = GSCurrentServer();
    if (w && [w windowNumber] > 0 && [srv respondsToSelector:@selector(lumenRedraw:atFrameOfWindow:)] &&
        [srv lumenRedraw:self atFrameOfWindow:(int)[w windowNumber]]) {
        return;
    }
    if (!rotFallbackTimer) {
        rotFallbackTimer = [NSTimer scheduledTimerWithTimeInterval:0.016
                                                            target:self
                                                          selector:@selector(rotTimerTick:)
                                                          userInfo:nil
                                                           repeats:YES];
    }
}
- (void)rotTimerTick:(NSTimer *)t {
    (void)t;
    if (![rotAnimStart count]) {
        [rotFallbackTimer invalidate]; rotFallbackTimer = nil;
        return;
    }
    [self setNeedsDisplay:YES];
}
- (double)currentRotationForID:(NSString *)bid target:(double)target {
    NSNumber *t0Obj = [rotAnimStart objectForKey:bid];
    if (!t0Obj) return target;
    double dt = LMMotionNow() - [t0Obj doubleValue];
    double dur = 1.35;
    if (dt >= dur || LMReducedMotion()) {
        [rotAnimStart removeObjectForKey:bid];
        [rotAnimFrom removeObjectForKey:bid];
        [rotAnimTo removeObjectForKey:bid];
        return target;
    }
    double u = dt / dur;
    double ease = 1.0 - pow(1.0 - u, 3.0);
    double fromV = [[rotAnimFrom objectForKey:bid] doubleValue];
    double toV = [[rotAnimTo objectForKey:bid] doubleValue];
    return fromV + (toV - fromV) * ease;
}
- (void)updateItems:(NSArray *)newItems selected:(NSString *)sel {
    if (draggingID) return;
    NSMutableDictionary *prevRots = [NSMutableDictionary dictionary];
    for (NSDictionary *old in items) {
        NSString *oid = jStr(old, @"id");
        if ([oid length]) {
            double cur = [self currentRotationForID:oid target:jDouble(old, @"rotation", 0.0)];
            [prevRots setObject:[NSNumber numberWithDouble:cur] forKey:oid];
        }
    }
    [items release];
    items = [NSMutableArray new];
    NSTimeInterval now = LMMotionNow();
    BOOL startedAnim = NO;
    for (id it in (newItems ?: [NSArray array])) {
        if ([it isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary *m = [[it mutableCopy] autorelease];
            [items addObject:m];
            NSString *bid = jStr(m, @"id");
            if ([bid length] && !LMReducedMotion()) {
                NSNumber *prevObj = [prevRots objectForKey:bid];
                double nextRot = jDouble(m, @"rotation", 0.0);
                if (prevObj && fabs(nextRot - [prevObj doubleValue]) > 0.5) {
                    [rotAnimFrom setObject:prevObj forKey:bid];
                    [rotAnimTo setObject:[NSNumber numberWithDouble:nextRot] forKey:bid];
                    [rotAnimStart setObject:[NSNumber numberWithDouble:now] forKey:bid];
                    startedAnim = YES;
                }
            }
        }
    }
    [selectedID release];
    selectedID = [(sel ?: @"") copy];
    [self setNeedsDisplay:YES];
    if (startedAnim) [self scheduleRotFrame];
}
- (NSMutableDictionary *)itemAtPoint:(NSPoint)pt {
    for (NSInteger i = (NSInteger)[items count] - 1; i >= 0; i--) {
        NSMutableDictionary *it = [items objectAtIndex:(NSUInteger)i];
        NSRect r = NSMakeRect(jDouble(it, @"x", 0), jDouble(it, @"y", 0), jDouble(it, @"w", 120), jDouble(it, @"h", 60));
        if (NSPointInRect(pt, r)) return it;
    }
    return nil;
}
- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    NSMutableDictionary *hit = [self itemAtPoint:pt];
    if (!hit) {
        if (!draggableItems && appOwner && [clickAction length]) {
            NSDictionary *args = [NSDictionary dictionaryWithObjectsAndKeys:
                @"", @"id",
                [NSNumber numberWithDouble:pt.x], @"x",
                [NSNumber numberWithDouble:pt.y], @"y",
                nodeID ?: @"", @"source_id", nil];
            [appOwner performSelector:@selector(dispatchActionNamed:args:) withObject:clickAction withObject:args];
        }
        return;
    }
    NSString *bid = jStr(hit, @"id");
    [selectedID release]; selectedID = [bid copy];
    dragStartMouse = pt;
    dragStartOrigin = NSMakePoint(jDouble(hit, @"x", 0), jDouble(hit, @"y", 0));
    if (draggableItems) {
        [draggingID release]; draggingID = [bid copy];
    }
    if (appOwner && [selectAction length]) {
        [appOwner performSelector:@selector(dispatchActionNamed:args:) withObject:selectAction
                       withObject:[NSDictionary dictionaryWithObjectsAndKeys:bid, @"id", nodeID ?: @"", @"source_id", nil]];
    }
    if (!draggableItems && appOwner && [clickAction length]) {
        NSDictionary *args = [NSDictionary dictionaryWithObjectsAndKeys:
            bid, @"id",
            [NSNumber numberWithDouble:pt.x], @"x",
            [NSNumber numberWithDouble:pt.y], @"y",
            nodeID ?: @"", @"source_id", nil];
        [appOwner performSelector:@selector(dispatchActionNamed:args:) withObject:clickAction withObject:args];
    }
    [self setNeedsDisplay:YES];
}
- (void)mouseDragged:(NSEvent *)event {
    if (!draggingID || !draggableItems) return;
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    CGFloat nx = MAX(4, dragStartOrigin.x + (pt.x - dragStartMouse.x));
    CGFloat ny = MAX(4, dragStartOrigin.y + (pt.y - dragStartMouse.y));
    for (NSMutableDictionary *it in items) {
        if ([jStr(it, @"id") isEqualToString:draggingID]) {
            [it setObject:[NSNumber numberWithDouble:nx] forKey:@"x"];
            [it setObject:[NSNumber numberWithDouble:ny] forKey:@"y"];
            break;
        }
    }
    [self setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)event {
    if (!draggingID) return;
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    BOOL moved = hypot(pt.x - dragStartMouse.x, pt.y - dragStartMouse.y) > 4.0;
    NSString *bid = [[draggingID retain] autorelease];
    double fx = 0, fy = 0;
    for (NSMutableDictionary *it in items) {
        if ([jStr(it, @"id") isEqualToString:bid]) {
            fx = jDouble(it, @"x", 0);
            fy = jDouble(it, @"y", 0);
            break;
        }
    }
    [draggingID release]; draggingID = nil;
    if (!moved && appOwner && [clickAction length]) {
        NSDictionary *args = [NSDictionary dictionaryWithObjectsAndKeys:
            bid, @"id",
            [NSNumber numberWithDouble:pt.x], @"x",
            [NSNumber numberWithDouble:pt.y], @"y",
            nodeID ?: @"", @"source_id", nil];
        [appOwner performSelector:@selector(dispatchActionNamed:args:) withObject:clickAction withObject:args];
    } else if (appOwner && [moveAction length]) {
        NSDictionary *args = [NSDictionary dictionaryWithObjectsAndKeys:
            bid, @"id",
            [NSNumber numberWithDouble:fx], @"x",
            [NSNumber numberWithDouble:fy], @"y", nil];
        [appOwner performSelector:@selector(dispatchActionNamed:args:) withObject:moveAction withObject:args];
    }
    [self setNeedsDisplay:YES];
}
- (void)keyDown:(NSEvent *)event {
    if (![selectedID length] || !draggableItems) { [super keyDown:event]; return; }
    NSString *chars = [event charactersIgnoringModifiers];
    if (![chars length]) return;
    unichar c = [chars characterAtIndex:0];
    CGFloat step = ([event modifierFlags] & NSShiftKeyMask) ? 16.0 : 4.0;
    CGFloat dx = 0, dy = 0;
    if (c == NSLeftArrowFunctionKey) dx = -step;
    else if (c == NSRightArrowFunctionKey) dx = step;
    else if (c == NSUpArrowFunctionKey) dy = -step;
    else if (c == NSDownArrowFunctionKey) dy = step;
    else { [super keyDown:event]; return; }
    double fx = 0, fy = 0;
    for (NSMutableDictionary *it in items) {
        if ([jStr(it, @"id") isEqualToString:selectedID]) {
            fx = MAX(4, jDouble(it, @"x", 0) + dx);
            fy = MAX(4, jDouble(it, @"y", 0) + dy);
            [it setObject:[NSNumber numberWithDouble:fx] forKey:@"x"];
            [it setObject:[NSNumber numberWithDouble:fy] forKey:@"y"];
            break;
        }
    }
    if (appOwner && [moveAction length]) {
        NSDictionary *args = [NSDictionary dictionaryWithObjectsAndKeys:
            selectedID, @"id",
            [NSNumber numberWithDouble:fx], @"x",
            [NSNumber numberWithDouble:fy], @"y", nil];
        [appOwner performSelector:@selector(dispatchActionNamed:args:) withObject:moveAction withObject:args];
    }
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    if ([backgroundStyle isEqualToString:@"dark"]) {
        [LMRawColor(0x161925) setFill];
        NSRectFill(b);
    } else if ([backgroundStyle isEqualToString:@"clean"]) {
        [LMRawColor(p.controlBg) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5) xRadius:LMRadiusPlate yRadius:LMRadiusPlate] fill];
    } else {
        [LMRawColor(p.windowBg) setFill];
        NSRectFill(b);
        [[LMRawColor(p.border) colorWithAlphaComponent:0.45] setFill];
        for (CGFloat y = 24; y < NSHeight(b); y += 24) {
            for (CGFloat x = 24; x < NSWidth(b); x += 24) {
                NSRectFill(NSMakeRect(x, y, 2, 2));
            }
        }
    }

    for (NSDictionary *it in items) {
        NSRect r = NSMakeRect(jDouble(it, @"x", 16), jDouble(it, @"y", 16), jDouble(it, @"w", 160), jDouble(it, @"h", 72));
        NSString *kind = [jStr(it, @"kind") lowercaseString];
        NSString *tone = jStr(it, @"tone");
        NSString *bid = jStr(it, @"id");
        BOOL isSel = [bid isEqualToString:selectedID];
        double rotDeg = [self currentRotationForID:bid target:jDouble(it, @"rotation", 0.0)];

        unsigned int fillHex = 0, strokeHex = 0, txtHex = 0;
        BOOL hasFill = lmParseHexColor24(jStr(it, @"fill"), &fillHex) || lmParseHexColor24(jStr(it, @"color"), &fillHex);
        BOOL hasStroke = lmParseHexColor24(jStr(it, @"stroke"), &strokeHex);
        BOOL hasTxt = lmParseHexColor24(jStr(it, @"text_color"), &txtHex);

        unsigned int bgHex = hasFill ? fillHex
                           : ([tone isEqualToString:@"accent"] ? p.accentFill
                             : ([tone isEqualToString:@"subtle"] ? p.sidebarBg : p.controlBg));
        NSColor *bg = LMRawColor(bgHex);
        unsigned int autoFgHex = hasTxt ? txtHex : (hasFill ? (LMLuminance(bgHex) > 0.36 ? 0x161925 : 0xffffff)
                                                            : ([tone isEqualToString:@"accent"] ? p.onAccent : p.ink));
        NSColor *fg = LMRawColor(autoFgHex);
        NSColor *sub = hasFill ? [fg colorWithAlphaComponent:0.85]
                               : ([tone isEqualToString:@"accent"] ? [LMRawColor(p.onAccent) colorWithAlphaComponent:0.88] : LMRawColor(p.muted));
        NSColor *borderCol = isSel ? LMRawColor(p.accentFocus) : (hasStroke ? LMRawColor(strokeHex) : LMRawColor(p.border));

        [NSGraphicsContext saveGraphicsState];
        if (fabs(rotDeg) > 0.01) {
            NSAffineTransform *xf = [NSAffineTransform transform];
            [xf translateXBy:NSMidX(r) yBy:NSMidY(r)];
            [xf rotateByDegrees:(CGFloat)rotDeg];
            [xf translateXBy:-NSMidX(r) yBy:-NSMidY(r)];
            [xf concat];
        }

        if ([kind isEqualToString:@"wedge"]) {
            CGFloat cx = NSMidX(r), cy = NSMidY(r);
            CGFloat rad = MAX(8.0, MIN(NSWidth(r), NSHeight(r)) * 0.5);
            double startA = jDouble(it, @"start_angle", 0.0);
            double sweepA = jDouble(it, @"sweep_angle", 60.0);
            NSBezierPath *wp = [NSBezierPath bezierPath];
            [wp moveToPoint:NSMakePoint(cx, cy)];
            [wp appendBezierPathWithArcWithCenter:NSMakePoint(cx, cy) radius:rad startAngle:(CGFloat)startA endAngle:(CGFloat)(startA + sweepA) clockwise:NO];
            [wp closePath];
            [bg setFill];
            [wp fill];
            [borderCol setStroke];
            [wp setLineWidth:hasStroke ? 2.0 : 1.5];
            [wp stroke];
            NSString *lbl = jStr(it, @"title");
            if (![lbl length]) lbl = jStr(it, @"text");
            if ([lbl length]) {
                double midDeg = startA + sweepA * 0.5;
                double midRad = midDeg * M_PI / 180.0;
                CGFloat lx = cx + (CGFloat)(cos(midRad) * rad * 0.62);
                CGFloat ly = cy + (CGFloat)(sin(midRad) * rad * 0.62);
                NSDictionary *la = [NSDictionary dictionaryWithObjectsAndKeys:
                    LMFontWeight((CGFloat)jDouble(it, @"font_size", 13.0) * gAppTextScale, 600), NSFontAttributeName,
                    fg, NSForegroundColorAttributeName, nil];
                NSSize ls = [lbl sizeWithAttributes:la];
                [NSGraphicsContext saveGraphicsState];
                NSAffineTransform *lxf = [NSAffineTransform transform];
                [lxf translateXBy:lx yBy:ly];
                [lxf rotateByDegrees:(CGFloat)midDeg];
                [lxf concat];
                [lbl drawAtPoint:NSMakePoint(-ls.width * 0.5, -ls.height * 0.5) withAttributes:la];
                [NSGraphicsContext restoreGraphicsState];
            }
        } else if ([kind isEqualToString:@"circle"] || [kind isEqualToString:@"pill"]) {
            NSBezierPath *shape = [kind isEqualToString:@"circle"]
                ? [NSBezierPath bezierPathWithOvalInRect:r]
                : [NSBezierPath bezierPathWithRoundedRect:r xRadius:NSHeight(r) * 0.5 yRadius:NSHeight(r) * 0.5];
            [bg setFill];
            [shape fill];
            [borderCol setStroke];
            [shape setLineWidth:isSel ? LMStrokeFocus : (hasStroke ? 2.0 : LMStrokeRule)];
            [shape stroke];
            NSString *lbl = jStr(it, @"title");
            if (![lbl length]) lbl = jStr(it, @"text");
            if ([lbl length]) {
                NSDictionary *la = [NSDictionary dictionaryWithObjectsAndKeys:
                    LMFontWeight((CGFloat)jDouble(it, @"font_size", 15.0) * gAppTextScale, 600), NSFontAttributeName,
                    fg, NSForegroundColorAttributeName, nil];
                NSSize ls = [lbl sizeWithAttributes:la];
                [lbl drawAtPoint:NSMakePoint(floor(NSMidX(r) - ls.width * 0.5), floor(NSMidY(r) - ls.height * 0.5)) withAttributes:la];
            }
        } else if ([kind isEqualToString:@"text"] || [kind isEqualToString:@"emoji"]) {
            NSString *lbl = jStr(it, @"text");
            if (![lbl length]) lbl = jStr(it, @"title");
            CGFloat defSz = [kind isEqualToString:@"emoji"] ? 36.0 : 18.0;
            NSDictionary *la = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFontWeight((CGFloat)jDouble(it, @"font_size", defSz) * gAppTextScale, [kind isEqualToString:@"emoji"] ? 400 : 600), NSFontAttributeName,
                hasTxt ? LMRawColor(txtHex) : ([backgroundStyle isEqualToString:@"dark"] ? LMRawColor(0xffffff) : LMRawColor(p.ink)), NSForegroundColorAttributeName, nil];
            NSSize ls = [lbl sizeWithAttributes:la];
            [lbl drawAtPoint:NSMakePoint(floor(NSMidX(r) - ls.width * 0.5), floor(NSMidY(r) - ls.height * 0.5)) withAttributes:la];
        } else if ([kind isEqualToString:@"image"]) {
            NSImage *img = lmLoadAppImageCached(appDir, jStr(it, @"src"), imageCache);
            if (img && [img size].width > 0 && [img size].height > 0) {
                [[NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusPlate yRadius:LMRadiusPlate] addClip];
                [img drawInRect:r fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0 respectFlipped:YES hints:nil];
            }
        } else {
            NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
            [bg setFill];
            [card fill];
            [borderCol setStroke];
            [card setLineWidth:isSel ? LMStrokeFocus : LMStrokeRule];
            [card stroke];
            NSDictionary *ta = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFontWeight((CGFloat)jDouble(it, @"font_size", 15.0) * gAppTextScale, 600), NSFontAttributeName, fg, NSForegroundColorAttributeName, nil];
            NSDictionary *ba = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFontWeight(12.0 * gAppTextScale, 400), NSFontAttributeName, sub, NSForegroundColorAttributeName, nil];
            [jStr(it, @"title") drawInRect:NSMakeRect(NSMinX(r) + 14, NSMinY(r) + 12, MAX(0, NSWidth(r) - 28), 22 * gAppTextScale) withAttributes:ta];
            [jStr(it, @"body") drawInRect:NSMakeRect(NSMinX(r) + 14, NSMinY(r) + 36, MAX(0, NSWidth(r) - 28), MAX(0, NSHeight(r) - 46)) withAttributes:ba];
        }
        [NSGraphicsContext restoreGraphicsState];
    }
    if ([rotAnimStart count]) [self scheduleRotFrame];
}
@end

// ============================================================================
// Element Picker Overlay ("Pick Element to Change" for App Builder)
// ============================================================================

@interface LMElementPickOverlay : NSView {
    id pickOwner;
    NSString *hoveredNodeID;
    NSString *hoveredLabel;
    NSString *hoveredType;
    NSRect hoveredRect;
}
@property (nonatomic, assign) id pickOwner;
- (void)setHoverNodeID:(NSString *)nid label:(NSString *)lbl type:(NSString *)tp rect:(NSRect)r;
@end
@implementation LMElementPickOverlay
@synthesize pickOwner;
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)dealloc {
    [hoveredNodeID release];
    [hoveredLabel release];
    [hoveredType release];
    [super dealloc];
}
- (void)setHoverNodeID:(NSString *)nid label:(NSString *)lbl type:(NSString *)tp rect:(NSRect)r {
    if ([nid isEqualToString:hoveredNodeID ?: @""] && NSEqualRects(r, hoveredRect)) return;
    [hoveredNodeID release]; hoveredNodeID = [(nid ?: @"") copy];
    [hoveredLabel release]; hoveredLabel = [(lbl ?: @"") copy];
    [hoveredType release]; hoveredType = [(tp ?: @"") copy];
    hoveredRect = r;
    [self setNeedsDisplay:YES];
}
- (void)resetCursorRects {
    [self addCursorRect:[self bounds] cursor:[NSCursor crosshairCursor]];
}
- (void)mouseMoved:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    if (pickOwner) {
        [pickOwner performSelector:@selector(updatePickHoverAtPointValue:)
                        withObject:[NSValue valueWithPoint:pt]];
    }
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    if (pickOwner) {
        [pickOwner performSelector:@selector(updatePickHoverAtPointValue:)
                        withObject:[NSValue valueWithPoint:pt]];
        if ([hoveredNodeID length]) {
            [pickOwner performSelector:@selector(finishPickElementWithNodeID:) withObject:hoveredNodeID];
        } else {
            [pickOwner performSelector:@selector(cancelPickElement)];
        }
    }
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    if ([chars length] && [chars characterAtIndex:0] == 27) {
        if (pickOwner) [pickOwner performSelector:@selector(cancelPickElement)];
        return;
    }
    [super keyDown:event];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    [[LMRawColor(p.accentFill) colorWithAlphaComponent:0.06] setFill];
    NSRectFill(b);

    // Top helper banner
    NSString *hint = @"Click any control, table, or card to edit in App Builder · Esc cancels";
    NSDictionary *ha = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(12.5, 600), NSFontAttributeName,
        LMRawColor(p.onAccent), NSForegroundColorAttributeName, nil];
    NSSize hs = [hint sizeWithAttributes:ha];
    CGFloat bw = MIN(NSWidth(b) - 24.0, ceil(hs.width) + 28.0);
    NSRect br = NSMakeRect(floor((NSWidth(b) - bw) * 0.5), 10.0, bw, 28.0);
    NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:br xRadius:14 yRadius:14];
    [LMRawColor(p.accentFill) setFill];
    [bp fill];
    [hint drawInRect:NSMakeRect(NSMinX(br) + 14.0, NSMinY(br) + 5.0, bw - 28.0, 18.0) withAttributes:ha];

    if ([hoveredNodeID length] && !NSIsEmptyRect(hoveredRect)) {
        NSRect hr = NSInsetRect(hoveredRect, -2.0, -2.0);
        NSBezierPath *hp = [NSBezierPath bezierPathWithRoundedRect:hr xRadius:8 yRadius:8];
        [[LMRawColor(p.accentFill) colorWithAlphaComponent:0.18] setFill];
        [hp fill];
        [LMRawColor(p.accentFocus) setStroke];
        [hp setLineWidth:2.0];
        [hp stroke];

        NSString *tag = [hoveredLabel length]
            ? [NSString stringWithFormat:@"%@ · %@ · %@", hoveredLabel, hoveredType ?: @"", hoveredNodeID]
            : [NSString stringWithFormat:@"%@ · %@", hoveredType ?: @"", hoveredNodeID];
        NSSize ts = [tag sizeWithAttributes:ha];
        CGFloat tw = MIN(NSWidth(b) - 20.0, ceil(ts.width) + 20.0);
        CGFloat tx = MAX(8.0, MIN(NSWidth(b) - tw - 8.0, NSMinX(hr)));
        CGFloat ty = (NSMinY(hr) >= 44.0) ? (NSMinY(hr) - 26.0) : (NSMaxY(hr) + 6.0);
        NSRect tr = NSMakeRect(tx, ty, tw, 22.0);
        NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:tr xRadius:6 yRadius:6];
        [LMRawColor(p.accentFill) setFill];
        [tp fill];
        [tag drawInRect:NSMakeRect(tx + 10.0, ty + 3.0, tw - 20.0, 16.0) withAttributes:ha];
    }
}
@end

// ============================================================================
// QR Code View & Local-LAN Share Sheet
// ============================================================================

@interface LMQRCodeView : NSView {
    NSArray *rows;
    NSInteger qrSize;
}
- (void)setQRRows:(NSArray *)r size:(NSInteger)sz;
@end

@implementation LMQRCodeView
- (BOOL)isFlipped { return YES; }
- (void)dealloc {
    [rows release];
    [super dealloc];
}
- (void)setQRRows:(NSArray *)r size:(NSInteger)sz {
    [rows release];
    rows = [(r ?: [NSArray array]) copy];
    qrSize = sz > 0 ? sz : (NSInteger)[rows count];
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel {
    return @"QR code to open this app on Wi-Fi";
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = NSInsetRect([self bounds], 0.5, 0.5);
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:b xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
    [[NSColor whiteColor] setFill];
    [plate fill];
    [LMRawColor(p.border) setStroke];
    [plate setLineWidth:LMStrokeRule];
    [plate stroke];

    if (qrSize <= 0 || [rows count] < (NSUInteger)qrSize) return;
    NSInteger quiet = 4;
    NSInteger totalMods = qrSize + quiet * 2;
    CGFloat side = MIN(NSWidth(b), NSHeight(b)) - 12.0;
    if (side < (CGFloat)totalMods) return;
    CGFloat mod = floor(side / (CGFloat)totalMods);
    if (mod < 1.0) mod = 1.0;
    CGFloat drawSide = mod * (CGFloat)totalMods;
    CGFloat ox = floor(NSMinX(b) + (NSWidth(b) - drawSide) * 0.5);
    CGFloat oy = floor(NSMinY(b) + (NSHeight(b) - drawSide) * 0.5);
    [[NSColor blackColor] setFill];
    for (NSInteger r = 0; r < qrSize; r++) {
        NSString *rowStr = [rows objectAtIndex:(NSUInteger)r];
        if (![rowStr isKindOfClass:[NSString class]] || [rowStr length] < (NSUInteger)qrSize) continue;
        for (NSInteger c = 0; c < qrSize; c++) {
            if ([rowStr characterAtIndex:(NSUInteger)c] == '1') {
                NSRectFill(NSMakeRect(ox + (CGFloat)(c + quiet) * mod,
                                      oy + (CGFloat)(r + quiet) * mod,
                                      mod, mod));
            }
        }
    }
}
@end

@interface LMLanShareSheet : LMFlippedView {
@public
    id owner;
    LMCardView *card;
    NSTextField *titleLbl;
    NSTextField *subtitleLbl;
    NSTextField *importedNoteLbl;
    LMQRCodeView *qrView;
    NSTextField *urlField;
    LMBarButton *copyBtn;
    NSTextField *pinLbl;
    NSTextField *devicesLbl;
    LMSegments *modeSeg;
    LMBarButton *resetBtn;
    LMBarButton *stopBtn;
    LMBarButton *doneBtn;
    LMBarButton *retryBtn;
    BOOL errorMode;
    BOOL importedNoteVisible;
}
- (id)initWithOwner:(id)target;
- (void)layoutSheet;
@end

@implementation LMLanShareSheet
- (BOOL)acceptsFirstResponder { return YES; }
- (id)initWithOwner:(id)target {
    if ((self = [super initWithFrame:NSZeroRect])) {
        owner = target;
        card = [[[LMCardView alloc] initWithFrame:NSZeroRect] autorelease];
        [card setDrawPlate:YES];
        [self addSubview:card];

        titleLbl = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [titleLbl setEditable:NO]; [titleLbl setBezeled:NO]; [titleLbl setDrawsBackground:NO];
        [titleLbl setFont:LMFontWeight(18, 600)];
        [card addSubview:titleLbl];

        subtitleLbl = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [subtitleLbl setEditable:NO]; [subtitleLbl setBezeled:NO]; [subtitleLbl setDrawsBackground:NO];
        [subtitleLbl setFont:LMFontWeight(13, 400)];
        [card addSubview:subtitleLbl];

        importedNoteLbl = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [importedNoteLbl setEditable:NO]; [importedNoteLbl setBezeled:NO]; [importedNoteLbl setDrawsBackground:NO];
        [importedNoteLbl setFont:LMFontWeight(12, 500)];
        [importedNoteLbl setHidden:YES];
        [card addSubview:importedNoteLbl];

        qrView = [[[LMQRCodeView alloc] initWithFrame:NSZeroRect] autorelease];
        [card addSubview:qrView];

        urlField = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [urlField setEditable:NO]; [urlField setSelectable:YES]; [urlField setBezeled:NO]; [urlField setDrawsBackground:NO];
        [urlField setFont:[NSFont userFixedPitchFontOfSize:13]];
        [card addSubview:urlField];

        copyBtn = makeBarButton(@"Copy Link", @"Copy Wi-Fi link to clipboard", owner, @selector(copyLanLink:), NSZeroRect);
        [copyBtn setIcon:LMIconCopy];
        [copyBtn setTonal:YES];
        [card addSubview:copyBtn];

        pinLbl = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [pinLbl setEditable:NO]; [pinLbl setSelectable:YES]; [pinLbl setBezeled:NO]; [pinLbl setDrawsBackground:NO];
        [pinLbl setFont:LMFontWeight(20, 600)];
        [pinLbl setAlignment:NSCenterTextAlignment];
        [card addSubview:pinLbl];

        devicesLbl = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [devicesLbl setEditable:NO]; [devicesLbl setBezeled:NO]; [devicesLbl setDrawsBackground:NO];
        [devicesLbl setFont:LMFontWeight(13, 500)];
        [devicesLbl setAlignment:NSCenterTextAlignment];
        [card addSubview:devicesLbl];

        modeSeg = [[[LMSegments alloc] initWithFrame:NSZeroRect
                                              labels:[NSArray arrayWithObjects:@"View only", @"Interactive", nil]
                                              target:owner
                                              action:@selector(lanModeChanged:)] autorelease];
        [modeSeg setEqualWidths:YES];
        [card addSubview:modeSeg];

        resetBtn = makeBarButton(@"Reset Code", @"Generate a new QR code and disconnect current devices", owner, @selector(resetLanCode:), NSZeroRect);
        [resetBtn setOutlined:YES];
        [card addSubview:resetBtn];

        stopBtn = makeBarButton(@"Stop Sharing", @"Stop sharing on Wi-Fi immediately", owner, @selector(stopLanSharing:), NSZeroRect);
        [stopBtn setOutlined:YES];
        [stopBtn setDestructive:YES];
        [card addSubview:stopBtn];

        retryBtn = makeBarButton(@"Try Again", @"Retry starting Wi-Fi sharing", owner, @selector(shareOnWifi:), NSZeroRect);
        [retryBtn setPrimary:YES];
        [retryBtn setHidden:YES];
        [card addSubview:retryBtn];

        doneBtn = makeBarButton(@"Done", @"Close this sheet while keeping Wi-Fi sharing active", owner, @selector(dismissLanShareSheet:), NSZeroRect);
        [doneBtn setPrimary:YES];
        [card addSubview:doneBtn];
    }
    return self;
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [[NSColor colorWithCalibratedWhite:p.dark ? 0.0 : 0.12 alpha:p.dark ? 0.62 : 0.36] setFill];
    NSRectFill([self bounds]);
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(pt, [card frame])) {
        [owner performSelector:@selector(dismissLanShareSheet:) withObject:self];
    }
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    if ([chars length] && [chars characterAtIndex:0] == 27) {
        [owner performSelector:@selector(dismissLanShareSheet:) withObject:self];
        return;
    }
    [super keyDown:event];
}
- (void)cancelOperation:(id)sender {
    [owner performSelector:@selector(dismissLanShareSheet:) withObject:sender];
}
- (void)layoutSheet {
    LMPalette p = LMPaletteCurrent();
    [titleLbl setTextColor:LMRawColor(p.ink)];
    [subtitleLbl setTextColor:LMRawColor(p.muted)];
    [importedNoteLbl setTextColor:LMRawColor(p.warning)];
    [urlField setTextColor:LMRawColor(p.accentText)];
    [pinLbl setTextColor:LMRawColor(p.ink)];
    [devicesLbl setTextColor:LMRawColor(p.muted)];

    NSRect b = [self bounds];
    CGFloat cw = MIN(440.0, MAX(288.0, NSWidth(b) - 24.0));
    CGFloat pad = cw < 350.0 ? 14.0 : 20.0;
    CGFloat innerW = cw - pad * 2.0;

    [qrView setHidden:errorMode];
    [urlField setHidden:errorMode];
    [copyBtn setHidden:errorMode];
    [pinLbl setHidden:errorMode];
    [devicesLbl setHidden:errorMode];
    [modeSeg setHidden:errorMode];
    [resetBtn setHidden:errorMode];
    [stopBtn setHidden:errorMode];
    [retryBtn setHidden:!errorMode];
    [importedNoteLbl setHidden:(errorMode || !importedNoteVisible)];

    CGFloat y = pad;
    [titleLbl setFrame:NSMakeRect(pad, y, innerW, 24)]; y += 28;
    [subtitleLbl setFrame:NSMakeRect(pad, y, innerW, 38)]; y += 42;
    if (!errorMode) {
        if (importedNoteVisible) {
            [importedNoteLbl setFrame:NSMakeRect(pad, y, innerW, 32)]; y += 36;
        }
        CGFloat qrSide = (NSHeight(b) < 520.0 || cw < 350.0) ? 132.0 : 156.0;
        [qrView setFrame:NSMakeRect(floor((cw - qrSide) * 0.5), y, qrSide, qrSide)];
        y += qrSide + 12;

        CGFloat copyW = 114.0;
        [urlField setFrame:NSMakeRect(pad, y + 6, MAX(80.0, innerW - copyW - 8.0), 22)];
        [copyBtn setFrame:NSMakeRect(cw - pad - copyW, y, copyW, 32)];
        y += 38;

        [pinLbl setFrame:NSMakeRect(pad, y, innerW, 26)]; y += 28;
        [devicesLbl setFrame:NSMakeRect(pad, y, innerW, 18)]; y += 26;

        CGFloat segW = MIN(innerW, 250.0);
        [modeSeg setFrame:NSMakeRect(floor((cw - segW) * 0.5), y, segW, 32)];
        y += 42;

        CGFloat btnGap = 8.0;
        CGFloat doneW = 78.0;
        CGFloat stopW = cw < 350.0 ? 84.0 : 112.0;
        CGFloat resetW = cw < 350.0 ? 88.0 : 102.0;
        [resetBtn setFrame:NSMakeRect(pad, y, resetW, 32)];
        [stopBtn setFrame:NSMakeRect(cw - pad - doneW - btnGap - stopW, y, stopW, 32)];
        [doneBtn setFrame:NSMakeRect(cw - pad - doneW, y, doneW, 32)];
        y += 36 + pad;
    } else {
        CGFloat doneW = 84.0;
        CGFloat retryW = 104.0;
        [retryBtn setFrame:NSMakeRect(cw - pad - doneW - 8.0 - retryW, y, retryW, 32)];
        [doneBtn setFrame:NSMakeRect(cw - pad - doneW, y, doneW, 32)];
        y += 36 + pad;
    }
    CGFloat ch = MIN(NSHeight(b) - 24.0, y);
    [card setFrame:NSMakeRect(floor((NSWidth(b) - cw) * 0.5), floor((NSHeight(b) - ch) * 0.5), cw, ch)];
}
@end

// ============================================================================
// LumenAppHost Controller
// ============================================================================

@interface LMAppHostController : NSObject <NSApplicationDelegate, NSWindowDelegate,
    LMFormDelegate, LMPrintSheetDelegate, LMAppRecordSheetDelegate, NSTableViewDataSource, NSTableViewDelegate,
    NSTextFieldDelegate, NSTextViewDelegate, RunLoopEvents> {
    NSString *appDir;
    NSString *appSlug;
    NSString *appName;
    NSString *appDesktopID;
    NSString *ipcSocketPath;
    NSDictionary *manifest;
    NSMutableDictionary *state;
    NSMutableDictionary *viewsByID;
    NSMutableDictionary *nodeSpecsByID;
    NSMutableDictionary *tableDataByID;
    NSMutableDictionary *tableColsByID;
    NSMutableDictionary *activeTabByID;
    NSMutableDictionary *splitShowDetailByID;
    NSUInteger contentRevision;
    NSMutableDictionary *bindingActions;
    NSMutableDictionary *menuItemsByAction;
    NSMutableArray *customMenuItems;
    NSMenu *actionsMenu;
    NSMutableDictionary *editorLastSent;
    NSMutableDictionary *controlNodeByView;
    NSMutableDictionary *formFieldByControl;

    LMDocumentWindow *window;
    NSView *contentHost;
    NSView *rootContainer;
    NSView *statusBar;
    LMLoadingIndicator *spinner;
    LMProgress *progressBar;
    NSTextField *statusLabel;
    LMBarButton *stopButton;
    NSView *errorBar;
    NSTextField *errorLabel;
    LMBarButton *errorDetailsBtn;
    LMBarButton *errorFixBtn;
    LMBarButton *errorDismissBtn;
    NSView *toastPill;
    NSTextField *toastLabel;
    LMAppCelebrateOverlay *celebrateOverlay;
    LMBarButton *kioskExitBtn;
    NSString *activeChrome;
    NSString *activeAppearanceMode;
    NSString *activeAccentHex;
    NSNumber *activeTinted;
    LMAppPDFPrintSource *activePrintSource;
    NSInteger lastPrintPages;
    NSString *lastCelebrateStyle;
    NSDictionary *lastError;

    // Local-LAN Companion Web View state
    LMCardView *lanBar;
    NSTextField *lanBarLabel;
    LMBarButton *lanBarQRBtn;
    LMBarButton *lanBarStopBtn;
    LMLanShareSheet *lanSheet;
    LMActivity *lanActivity;
    int lanFD;
    pid_t lanPID;
    NSMutableData *lanBuf;
    BOOL lanActive;
    BOOL lanImportedApproved;
    NSString *lanOrigin;
    NSString *lanMode;
    NSString *lanURL;
    NSString *lanJoinURL;
    NSString *lanPin;
    NSInteger lanDeviceCount;
    NSArray *lanQRRows;
    NSInteger lanQRSize;
    NSMutableArray *pendingEvents;
    NSString *activeRequestOrigin;
    NSString *activeRequestClientID;
    NSString *pendingLanConfirmID;
    NSString *pendingLanConfirmClient;
    NSTimer *lanConfirmTimer;

    int workerFD;
    int workerErrFD;
    pid_t workerPID;
    int listenFD;
    int inotifyFD;
    int inotifyWD;
    NSMutableData *workerBuf;
    NSMutableData *workerErrBuf;
    NSMutableArray *ipcClients;
    NSMutableArray *queuedPanelPaths;
    NSInteger nextReqID;
    NSInteger activeReqID;
    NSInteger rev;
    BOOL requestPending;
    BOOL stoppingWorker;
    BOOL shuttingDown;
    BOOL buildingUI;
    double lastReloadMs;
    double lastReloadAt;
    NSTimer *delayTimer;
    NSTimer *killTimer;
    NSTimer *toastTimer;
    NSMutableDictionary *activeTimers;
    LMActivity *liveActivity;
    NSString *pendingSavePath;
    NSString *pendingSaveTemp;
    NSString *pendingSaveCallID;
    NSInteger pendingPanelReq;
    BOOL previewSandbox;
    NSString *previewDataDir;
    LMElementPickOverlay *pickOverlay;
    NSString *pickReplyFile;
    BOOL pickLaunchedFromMenu;
    NSArray *pendingContacts;
    BOOL pendingPrintPanel;
    LMAppAudioEngine *audioEngine;
    LMAppRecordSheet *activeRecordSheet;
    NSDictionary *pendingReminderReq;
    NSString *launchReminderID;
}
- (void)setLaunchReminderID:(NSString *)rid;
- (void)showSplitDetail:(BOOL)detail button:(LMBarButton *)button;
- (id)initWithAppDir:(NSString *)dir;
- (void)beginPickElement:(id)sender;
- (void)beginPickElementWithReplyFile:(NSString *)replyPath fromMenu:(BOOL)fromMenu;
- (void)updatePickHoverAtPointValue:(NSValue *)val;
- (void)finishPickElementWithNodeID:(NSString *)nid;
- (void)cancelPickElement;
- (void)resetFreshDataPrompt:(id)sender;
- (void)resetFreshDataConfirmed:(LMReview *)sheet;
- (void)contactPickerDone:(LMFormSheet *)sheet;
- (void)dispatchActionNamed:(NSString *)action args:(NSDictionary *)args;
- (void)dispatchActionNamed:(NSString *)action args:(NSDictionary *)args origin:(NSString *)origin clientID:(NSString *)cid statePatch:(NSDictionary *)patch;
- (void)pumpNextPendingEvent;
- (void)setStateKey:(NSString *)key value:(id)value;
- (CGFloat)naturalHeightForNode:(NSDictionary *)node width:(CGFloat)w;
- (void)stopWorker;
- (void)stopAllTimers;
- (void)applyTimerOps:(NSArray *)ops;
- (void)appTimerFired:(NSTimer *)timer;
- (void)layoutChrome;
- (void)showToast:(NSString *)msg;
- (void)clearBusyIndicator;
- (void)armActivityDelay;
- (void)buildMenus;
- (void)reconcileViewTree;
@property (nonatomic, readonly) NSUInteger contentRevision;
- (void)syncAllViewsFromState;
- (NSDictionary *)captureFocusSnapshot;
- (void)restoreFocusSnapshot:(NSDictionary *)snap;
- (void)writeDumpStateIfRequested;
- (void)drainWorkerFrames;
- (void)handleWorkerMessage:(NSDictionary *)msg;
- (void)handlePanelRequest:(NSDictionary *)msg;
- (void)presentPrintWithContent:(NSString *)content
                          title:(NSString *)ptitle
                       subtitle:(NSString *)subtitle
                         format:(NSString *)format
                      landscape:(BOOL)landscape
                        pdfOnly:(BOOL)pdfOnly
                     fromWorker:(BOOL)fromWorker;
- (void)handleServiceRequest:(NSDictionary *)msg;
- (void)showErrorBanner:(NSDictionary *)err;
- (void)drainWorkerErrFD;
- (void)shareOnWifi:(id)sender;
- (void)startLanServerWithMode:(NSString *)mode showSheet:(BOOL)showSheet;
- (void)stopLanSharing:(id)sender;
- (void)reapStoppedLanPID:(NSTimer *)timer;
- (void)showLanShareSheet:(id)sender;
- (void)dismissLanShareSheet:(id)sender;
- (void)copyLanLink:(id)sender;
- (void)resetLanCode:(id)sender;
- (void)lanModeChanged:(id)sender;
- (void)importedLanInteractiveReviewed:(LMReview *)sheet;
- (void)updateLanChrome;
- (void)drainLanFrames;
- (void)handleLanMessage:(NSDictionary *)msg;
- (void)lanConfirmTimedOut:(NSTimer *)timer;
- (void)cancelPendingLanConfirm;
- (BOOL)revealNode:(NSDictionary *)node targetID:(NSString *)cid changed:(BOOL *)changed;
- (CGFloat)measuredFormHeightForNode:(NSDictionary *)node width:(CGFloat)w;
- (CGFloat)toolbarItemWidth:(NSDictionary *)c;
- (CGFloat)toolbarNaturalHeightForNode:(NSDictionary *)node width:(CGFloat)w;
- (void)layoutTableColumns:(NSTableView *)tv availableWidth:(CGFloat)avail;
- (void)focusControlID:(NSString *)cid;
- (void)applyWindowMood;
- (void)presentPrintForHTML:(NSString *)html title:(NSString *)title replyToWorker:(BOOL)replyWorker;
- (void)printCurrentHTML:(id)sender;
- (void)exitKioskMode:(id)sender;
- (void)windowDidLeaveScreens:(NSNotification *)note;
@end

// Only the split under the pointer (or containing keyboard focus) participates.
// Both panes stay alive. Forward reveals the same detail without running app code.
@interface LMAppSplit : LMFlippedView {
@public
    LMBarButton *back;
    BOOL compact;
    NSUInteger returnRevision;
}
@end

@implementation LMAppSplit
- (BOOL)acceptsFirstResponder { return compact; }
- (BOOL)canBecomeKeyView { return NO; }
- (id)lumenNavigationIdentity {
    return [NSNumber numberWithUnsignedInteger:[(LMAppHostController *)[back target] contentRevision]];
}
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    if (!compact || [self isHiddenOrHasHiddenAncestor]) return nil;
    if (direction == LMNavigateBack && ![back isHidden]) return @"List";
    if (direction == LMNavigateForward && [back isHidden] && returnRevision &&
        returnRevision == [(LMAppHostController *)[back target] contentRevision]) return @"Details";
    return nil;
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if ([self lumenNavigationTitle:direction at:point])
        [(LMAppHostController *)[back target] showSplitDetail:direction == LMNavigateForward button:back];
}
@end

@implementation LMAppHostController
@synthesize contentRevision;

- (id)initWithAppDir:(NSString *)dir {
    if ((self = [super init])) {
        appDir = [[dir stringByStandardizingPath] copy];
        state = [NSMutableDictionary new];
        viewsByID = [NSMutableDictionary new];
        nodeSpecsByID = [NSMutableDictionary new];
        tableDataByID = [NSMutableDictionary new];
        tableColsByID = [NSMutableDictionary new];
        activeTabByID = [NSMutableDictionary new];
        splitShowDetailByID = [NSMutableDictionary new];
        bindingActions = [NSMutableDictionary new];
        menuItemsByAction = [NSMutableDictionary new];
        customMenuItems = [NSMutableArray new];
        editorLastSent = [NSMutableDictionary new];
        controlNodeByView = [NSMutableDictionary new];
        formFieldByControl = [NSMutableDictionary new];
        workerFD = -1;
        workerErrFD = -1;
        workerPID = -1;
        lanFD = -1;
        lanPID = -1;
        listenFD = -1;
        inotifyFD = -1;
        inotifyWD = -1;
        workerBuf = [NSMutableData new];
        workerErrBuf = [NSMutableData new];
        lanBuf = [NSMutableData new];
        pendingEvents = [NSMutableArray new];
        activeRequestOrigin = [@"desktop" copy];
        lanOrigin = [@"local" copy];
        lanMode = [@"interactive" copy];
        ipcClients = [NSMutableArray new];
        queuedPanelPaths = [NSMutableArray new];
        activeTimers = [NSMutableDictionary new];
        audioEngine = [LMAppAudioEngine new];
        nextReqID = 1;
        rev = 1;
        const char *pv = getenv("LUMEN_APP_PREVIEW_DATA");
        if (pv && *pv) {
            previewSandbox = YES;
            previewDataDir = [[NSString stringWithUTF8String:pv] copy];
        }
    }
    return self;
}

- (void)dealloc {
    [self stopLanSharing:nil];
    [self stopWorker];
    if (listenFD >= 0) { close(listenFD); listenFD = -1; }
    if (inotifyFD >= 0) { close(inotifyFD); inotifyFD = -1; }
    if (ipcSocketPath) unlink([ipcSocketPath UTF8String]);
    [appDir release]; [appSlug release]; [appName release]; [appDesktopID release];
    [ipcSocketPath release]; [manifest release]; [state release];
    [viewsByID release]; [nodeSpecsByID release]; [tableDataByID release];
    [tableColsByID release]; [activeTabByID release]; [splitShowDetailByID release];
    [bindingActions release]; [menuItemsByAction release]; [customMenuItems release]; [editorLastSent release];
    [controlNodeByView release]; [formFieldByControl release]; [workerBuf release]; [workerErrBuf release]; [lanBuf release];
    [pendingEvents release]; [activeRequestOrigin release]; [activeRequestClientID release];
    [pendingLanConfirmID release]; [pendingLanConfirmClient release];
    [lanOrigin release]; [lanMode release]; [lanURL release]; [lanJoinURL release]; [lanPin release]; [lanQRRows release];
    [ipcClients release]; [queuedPanelPaths release];
    [activeTimers release];
    [activeChrome release]; [activeAppearanceMode release];
    [activeAccentHex release]; [activeTinted release];
    [activePrintSource release]; [lastCelebrateStyle release];
    [audioEngine stop];
    [audioEngine release];
    [pendingReminderReq release];
    [launchReminderID release];
    [lastError release]; [pendingSavePath release]; [pendingSaveTemp release]; [pendingSaveCallID release];
    [previewDataDir release]; [pickReplyFile release]; [pendingContacts release];
    [super dealloc];
}

- (BOOL)loadManifestFromDisk {
    NSString *mpath = [appDir stringByAppendingPathComponent:@"app.json"];
    NSData *data = [NSData dataWithContentsOfFile:mpath];
    if (!data) return NO;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![parsed isKindOfClass:[NSDictionary class]]) return NO;
    [manifest release];
    manifest = [(NSDictionary *)parsed retain];
    NSString *nm = jStr(manifest, @"name");
    [appName release];
    appName = [([nm length] ? nm : [appDir lastPathComponent]) copy];
    [appSlug release];
    appSlug = [slugify(appName) copy];
    [appDesktopID release];
    appDesktopID = [[NSString stringWithFormat:@"userapp.%@.desktop", appSlug] copy];
    NSDictionary *initial = jDict(manifest, @"state");
    for (NSString *k in initial) {
        if (![state objectForKey:k]) {
            [state setObject:[initial objectForKey:k] forKey:k];
        }
    }
    return YES;
}

- (void)setupIPCSocket {
    NSString *sockName = previewSandbox
        ? [NSString stringWithFormat:@"lumen-userapp-%@-preview-%d.sock", appSlug, getpid()]
        : [NSString stringWithFormat:@"lumen-userapp-%@.sock", appSlug];
    ipcSocketPath = [[resolveRuntimeDir() stringByAppendingPathComponent:sockName] copy];
    mkdir([resolveRuntimeDir() UTF8String], 0700);
    unlink([ipcSocketPath UTF8String]);
    listenFD = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if (listenFD < 0) return;
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, [ipcSocketPath UTF8String], sizeof(addr.sun_path) - 1);
    if (bind(listenFD, (struct sockaddr *)&addr, sizeof(addr)) != 0 || listen(listenFD, 8) != 0) {
        close(listenFD);
        listenFD = -1;
        return;
    }
    chmod([ipcSocketPath UTF8String], 0600);
    NSRunLoop *rl = [NSRunLoop currentRunLoop];
    [rl addEvent:(void *)(intptr_t)listenFD type:ET_RDESC watcher:self forMode:NSDefaultRunLoopMode];
    [rl addEvent:(void *)(intptr_t)listenFD type:ET_RDESC watcher:self forMode:NSEventTrackingRunLoopMode];
    [rl addEvent:(void *)(intptr_t)listenFD type:ET_RDESC watcher:self forMode:NSModalPanelRunLoopMode];
}

- (void)setupInotify {
    inotifyFD = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    if (inotifyFD < 0) return;
    inotifyWD = inotify_add_watch(inotifyFD, [appDir UTF8String], IN_CLOSE_WRITE | IN_MOVED_TO);
    if (inotifyWD < 0) {
        close(inotifyFD);
        inotifyFD = -1;
        return;
    }
    [[NSRunLoop currentRunLoop] addEvent:(void *)(intptr_t)inotifyFD
                                    type:ET_RDESC
                                 watcher:self
                                 forMode:NSDefaultRunLoopMode];
}

- (void)spawnWorker {
    [self stopWorker];
    int sv[2] = {-1, -1};
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv) != 0) return;
    fcntl(sv[0], F_SETFD, FD_CLOEXEC);
    fcntl(sv[0], F_SETFL, O_NONBLOCK);
    int errPipe[2] = {-1, -1};
    if (pipe2(errPipe, O_CLOEXEC) != 0) {
        errPipe[0] = -1;
        errPipe[1] = -1;
    }
    NSString *sdkDir = resolveDesktopSDKDir();
    NSString *workerPy = [sdkDir stringByAppendingPathComponent:@"lumen_app_worker.py"];
    const char *workerPyPath = [workerPy fileSystemRepresentation];
    const char *appDirPath = [appDir fileSystemRepresentation];
    pid_t pid = fork();
    if (pid == 0) {
        close(sv[0]);
        if (errPipe[0] >= 0) close(errPipe[0]);
        if (errPipe[1] >= 0) {
            dup2(errPipe[1], STDERR_FILENO);
            close(errPipe[1]);
        }
        char fdBuf[16];
        snprintf(fdBuf, sizeof(fdBuf), "%d", sv[1]);
        char *argv[] = {"/usr/bin/python3", "-B", (char *)workerPyPath,
                        "--launch", (char *)appDirPath, fdBuf, NULL};
        execv("/usr/bin/python3", argv);
        _exit(127);
    }
    close(sv[1]);
    if (errPipe[1] >= 0) close(errPipe[1]);
    if (pid < 0) {
        close(sv[0]);
        if (errPipe[0] >= 0) close(errPipe[0]);
        return;
    }
    workerFD = sv[0];
    workerPID = pid;
    [workerBuf setLength:0];
    [workerErrBuf setLength:0];
    NSRunLoop *rl = [NSRunLoop currentRunLoop];
    [rl addEvent:(void *)(intptr_t)workerFD
            type:ET_RDESC
         watcher:self
         forMode:NSDefaultRunLoopMode];
    if (errPipe[0] >= 0) {
        fcntl(errPipe[0], F_SETFL, O_NONBLOCK);
        workerErrFD = errPipe[0];
        [rl addEvent:(void *)(intptr_t)workerErrFD
                type:ET_RDESC
             watcher:self
             forMode:NSDefaultRunLoopMode];
    }
}

- (void)stopAllTimers {
    for (NSTimer *t in [activeTimers allValues]) {
        [t invalidate];
    }
    [activeTimers removeAllObjects];
}

- (void)applyTimerOps:(NSArray *)ops {
    if (![ops count]) return;
    for (id item in ops) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSString *top = jStr(item, @"op");
        if ([top isEqualToString:@"stop_all"]) {
            [self stopAllTimers];
        } else if ([top isEqualToString:@"stop"]) {
            NSString *act = jStr(item, @"action");
            NSTimer *old = [activeTimers objectForKey:act];
            if (old) {
                [old invalidate];
                [activeTimers removeObjectForKey:act];
            }
        } else if ([top isEqualToString:@"start"]) {
            NSString *act = jStr(item, @"action");
            if (![act length]) continue;
            NSTimer *old = [activeTimers objectForKey:act];
            if (old) [old invalidate];
            double ms = MAX(250.0, MIN(3600000.0, jDouble(item, @"interval_ms", 1000.0)));
            BOOL rep = jBool(item, @"repeat", YES);
            NSDictionary *info = [NSDictionary dictionaryWithObjectsAndKeys:
                act, @"action",
                [NSNumber numberWithBool:rep], @"repeat", nil];
            NSTimer *nt = [NSTimer scheduledTimerWithTimeInterval:(ms / 1000.0)
                                                           target:self
                                                         selector:@selector(appTimerFired:)
                                                         userInfo:info
                                                          repeats:rep];
            [activeTimers setObject:nt forKey:act];
        }
    }
}

- (void)appTimerFired:(NSTimer *)timer {
    NSDictionary *info = [timer userInfo];
    NSString *act = [info isKindOfClass:[NSDictionary class]] ? jStr(info, @"action") : @"";
    BOOL rep = [info isKindOfClass:[NSDictionary class]] ? jBool(info, @"repeat", YES) : NO;
    if (!rep && [act length] && [activeTimers objectForKey:act] == timer) {
        [activeTimers removeObjectForKey:act];
    }
    if (shuttingDown || requestPending || workerFD < 0 || ![act length]) return;
    [self dispatchActionNamed:act args:[NSDictionary dictionaryWithObjectsAndKeys:act, @"timer", act, @"source_id", nil]];
}

- (void)stopWorker {
    [self stopAllTimers];
    [delayTimer invalidate]; delayTimer = nil;
    [killTimer invalidate]; killTimer = nil;
    if (liveActivity) { [liveActivity finish]; [liveActivity release]; liveActivity = nil; }
    requestPending = NO;
    stoppingWorker = NO;
    if (workerFD >= 0) {
        [[NSRunLoop currentRunLoop] removeEvent:(void *)(intptr_t)workerFD type:ET_RDESC forMode:NSDefaultRunLoopMode all:YES];
        sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObject:@"shutdown" forKey:@"op"]);
        close(workerFD);
        workerFD = -1;
    }
    if (workerErrFD >= 0) {
        [[NSRunLoop currentRunLoop] removeEvent:(void *)(intptr_t)workerErrFD type:ET_RDESC forMode:NSDefaultRunLoopMode all:YES];
        close(workerErrFD);
        workerErrFD = -1;
    }
    if (workerPID > 0) {
        int status = 0;
        if (waitpid(workerPID, &status, WNOHANG) == 0) {
            kill(workerPID, SIGKILL);
            waitpid(workerPID, &status, 0);
        }
        workerPID = -1;
    }
}

- (void)drainWorkerErrFD {
    if (workerErrFD < 0) return;
    char buf[4096];
    for (;;) {
        ssize_t n = read(workerErrFD, buf, sizeof(buf));
        if (n > 0) {
            NSUInteger cur = [workerErrBuf length];
            if (cur < 16384) {
                NSUInteger take = MIN((NSUInteger)n, (NSUInteger)(16384 - cur));
                [workerErrBuf appendBytes:buf length:take];
            }
        } else if (n == 0) {
            [[NSRunLoop currentRunLoop] removeEvent:(void *)(intptr_t)workerErrFD type:ET_RDESC forMode:NSDefaultRunLoopMode all:YES];
            close(workerErrFD);
            workerErrFD = -1;
            break;
        } else {
            if (errno == EAGAIN || errno == EWOULDBLOCK) break;
            if (errno == EINTR) continue;
            [[NSRunLoop currentRunLoop] removeEvent:(void *)(intptr_t)workerErrFD type:ET_RDESC forMode:NSDefaultRunLoopMode all:YES];
            close(workerErrFD);
            workerErrFD = -1;
            break;
        }
    }
}

- (void)sendWorkerInit:(BOOL)isReload {
    if (workerFD < 0) return;
    NSInteger req = nextReqID++;
    activeReqID = req;
    requestPending = YES;
    NSMutableDictionary *msg = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        isReload ? @"reload" : @"init", @"op",
        [NSNumber numberWithInteger:req], @"req",
        [NSNumber numberWithInteger:rev], @"rev",
        state, isReload ? @"state_snapshot" : @"state",
        @"24h", @"time_format",
        nil];
    sendJSONOnFD(workerFD, msg);
    [self armActivityDelay];
}

- (void)armActivityDelay {
    [delayTimer invalidate];
    delayTimer = [NSTimer scheduledTimerWithTimeInterval:(LMTimeActivityDelay / 1000.0)
                                                  target:self
                                                selector:@selector(showBusyIndicator:)
                                                userInfo:nil
                                                 repeats:NO];
}

- (void)clearBusyIndicator {
    [delayTimer invalidate]; delayTimer = nil;
    [killTimer invalidate]; killTimer = nil;
    requestPending = NO;
    stoppingWorker = NO;
    if (liveActivity) { [liveActivity finish]; [liveActivity release]; liveActivity = nil; }
    [spinner setWorking:NO];
    [statusBar setHidden:YES];
    [self layoutChrome];
}

- (void)showBusyIndicator:(NSTimer *)timer {
    delayTimer = nil;
    if (!requestPending) return;
    [statusLabel setStringValue:@"Working…"];
    [progressBar setHidden:YES];
    [spinner setHidden:NO];
    [spinner setWorking:YES];
    [statusBar setHidden:NO];
    if (!liveActivity) {
        liveActivity = [[LMActivity begin:[NSString stringWithFormat:@"%@ working", appName]
                                    owner:self
                                     show:@selector(activateApp:)
                                     stop:@selector(stopActiveAction:)] retain];
        [liveActivity setAppIdentifier:appDesktopID];
    }
    [self layoutChrome];
}

- (void)setLaunchReminderID:(NSString *)rid {
    [launchReminderID release];
    launchReminderID = [rid length] ? [rid copy] : nil;
}

- (void)activateApp:(id)sender {
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)stopActiveAction:(id)sender {
    if (!requestPending || stoppingWorker) return;
    stoppingWorker = YES;
    [statusLabel setStringValue:@"Stopping…"];
    if (workerFD >= 0) {
        sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
            @"cancel", @"op",
            [NSNumber numberWithInteger:activeReqID], @"req", nil]);
    }
    [killTimer invalidate];
    killTimer = [NSTimer scheduledTimerWithTimeInterval:0.5
                                                 target:self
                                               selector:@selector(forceRestartWorker:)
                                               userInfo:nil
                                                repeats:NO];
}

- (void)forceRestartWorker:(NSTimer *)timer {
    killTimer = nil;
    if (!stoppingWorker) return;
    [self spawnWorker];
    [self sendWorkerInit:YES];
    [self clearBusyIndicator];
    [self showToast:@"Stopped unresponsive action"];
}

- (void)showToast:(NSString *)msg {
    if (![msg length]) return;
    [toastLabel setStringValue:msg];
    [toastPill setHidden:NO];
    [self layoutChrome];
    [toastTimer invalidate];
    toastTimer = [NSTimer scheduledTimerWithTimeInterval:(LMTimeToast / 1000.0)
                                                  target:self
                                                selector:@selector(hideToast:)
                                                userInfo:nil
                                                 repeats:NO];
}

- (void)hideToast:(NSTimer *)timer {
    toastTimer = nil;
    [toastPill setHidden:YES];
}

- (void)showErrorBanner:(NSDictionary *)err {
    [lastError release];
    lastError = [err retain];
    NSString *msg = jStr(err, @"message");
    NSInteger line = (NSInteger)jDouble(err, @"line", 0);
    NSString *text = line > 0
        ? [NSString stringWithFormat:@"Line %ld: %@", (long)line, msg]
        : msg;
    [errorLabel setStringValue:text];
    [errorBar setHidden:NO];
    [self layoutChrome];
}

- (void)dismissError:(id)sender {
    [errorBar setHidden:YES];
    [self layoutChrome];
}

- (void)showErrorDetails:(id)sender {
    if (!lastError) return;
    NSString *tb = jStr(lastError, @"traceback");
    if (![tb length]) tb = jStr(lastError, @"message");
    LMReview *sheet = [LMReview presentIn:window
                                   header:LMSizeHeader
                                    title:@"Problem details"
                              explanation:tb
                                  confirm:nil
                                   target:self
                                   action:@selector(noopReview:)];
    (void)sheet;
}

- (void)noopReview:(id)sender {}

- (void)fixInAppBuilder:(id)sender {
    NSString *builder = resolveAppBuilderBinary();
    if (!builder) {
        [self showToast:@"App Builder is not installed."];
        return;
    }
    NSString *errPath = [resolveRuntimeDir() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lumen-userapp-err-%@.json", appSlug]];
    if (lastError) {
        NSData *d = [NSJSONSerialization dataWithJSONObject:lastError options:0 error:NULL];
        if (d) {
            [d writeToFile:errPath atomically:YES];
            chmod([errPath UTF8String], 0600);
        }
    }
    NSArray *args = lastError
        ? [NSArray arrayWithObjects:@"--fix", appDir, errPath, nil]
        : [NSArray arrayWithObject:appDir];
    [NSTask launchedTaskWithLaunchPath:builder arguments:args];
}

- (void)editInAppBuilder:(id)sender {
    NSString *builder = resolveAppBuilderBinary();
    if (!builder) {
        [self showToast:@"App Builder is not installed."];
        return;
    }
    [NSTask launchedTaskWithLaunchPath:builder arguments:[NSArray arrayWithObject:appDir]];
}

- (void)shareApp:(id)sender {
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setTitle:@"Share App"];
    [panel setAllowedFileTypes:[NSArray arrayWithObject:@"lumenapp"]];
    [panel setNameFieldStringValue:[NSString stringWithFormat:@"%@.lumenapp", appName]];
    if ([panel runModal] != NSOKButton) return;
    NSString *dest = [[panel URL] path];
    if (![dest length]) return;
    NSString *sdkDir = resolveDesktopSDKDir();
    NSString *py = [NSString stringWithFormat:
        @"import sys; sys.path.insert(0, %@); import personal_apps; "
        @"personal_apps.export_lumenapp(%@, %@)",
        [NSString stringWithFormat:@"'%@'", [sdkDir stringByReplacingOccurrencesOfString:@"'" withString:@"\\'"]],
        [NSString stringWithFormat:@"'%@'", [appDir stringByReplacingOccurrencesOfString:@"'" withString:@"\\'"]],
        [NSString stringWithFormat:@"'%@'", [dest stringByReplacingOccurrencesOfString:@"'" withString:@"\\'"]]];
    NSTask *task = [NSTask launchedTaskWithLaunchPath:@"/usr/bin/python3"
                                            arguments:[NSArray arrayWithObjects:@"-B", @"-c", py, nil]];
    BOOL ended = LMTaskEnded(task);
    if (ended && [task terminationStatus] == 0) {
        [self showToast:[NSString stringWithFormat:@"Exported %@ (personal data stripped)", [dest lastPathComponent]]];
    } else {
        [self showToast:@"Could not export app bundle."];
    }
}

- (void)shareOnWifi:(id)sender {
    (void)sender;
    if (lanActive && lanFD >= 0) {
        [self showLanShareSheet:nil];
        return;
    }
    NSDictionary *comp = jDict(manifest, @"companion");
    NSString *defMode = jStr(comp, @"default_mode");
    if (![defMode isEqualToString:@"read_only"] && ![defMode isEqualToString:@"interactive"]) {
        defMode = @"interactive";
    }
    [self startLanServerWithMode:defMode showSheet:YES];
}

- (void)startLanServerWithMode:(NSString *)mode showSheet:(BOOL)showSheet {
    [self stopLanSharing:nil];
    int sv[2] = {-1, -1};
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv) != 0) {
        [self showToast:@"Could not start Wi-Fi sharing."];
        return;
    }
    fcntl(sv[0], F_SETFD, FD_CLOEXEC);
    fcntl(sv[0], F_SETFL, O_NONBLOCK);
    NSString *sdkDir = resolveDesktopSDKDir();
    NSString *lanPy = [sdkDir stringByAppendingPathComponent:@"lumen_app_lan.py"];
    const char *lanPyPath = [lanPy fileSystemRepresentation];
    const char *appDirPath = [appDir fileSystemRepresentation];
    pid_t pid = fork();
    if (pid == 0) {
        close(sv[0]);
        char fdBuf[16];
        snprintf(fdBuf, sizeof(fdBuf), "%d", sv[1]);
        char *argv[] = {"/usr/bin/python3", "-B", (char *)lanPyPath,
                        "--serve-fd", (char *)appDirPath, fdBuf, NULL};
        execv("/usr/bin/python3", argv);
        _exit(127);
    }
    close(sv[1]);
    if (pid < 0) {
        close(sv[0]);
        [self showToast:@"Could not start Wi-Fi sharing."];
        return;
    }
    lanFD = sv[0];
    lanPID = pid;
    [lanBuf setLength:0];
    lanImportedApproved = NO;
    [[NSRunLoop currentRunLoop] addEvent:(void *)(intptr_t)lanFD
                                    type:ET_RDESC
                                 watcher:self
                                 forMode:NSDefaultRunLoopMode];
    NSDictionary *startMsg = [NSDictionary dictionaryWithObjectsAndKeys:
        @"start", @"op",
        manifest ?: [NSDictionary dictionary], @"manifest",
        state ?: [NSDictionary dictionary], @"state",
        ([mode isEqualToString:@"read_only"] ? @"read_only" : @"interactive"), @"mode",
        nil];
    sendJSONOnFD(lanFD, startMsg);
    if (showSheet) [self showLanShareSheet:nil];
}

- (void)cancelPendingLanConfirm {
    [lanConfirmTimer invalidate];
    lanConfirmTimer = nil;
    if (pendingLanConfirmID) {
        [pendingLanConfirmID release]; pendingLanConfirmID = nil;
        [pendingLanConfirmClient release]; pendingLanConfirmClient = nil;
        if (workerFD >= 0) {
            sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                @"panel_reply", @"op",
                [NSNumber numberWithBool:NO], @"confirmed", nil]);
        }
    }
}

- (void)lanConfirmTimedOut:(NSTimer *)timer {
    (void)timer;
    lanConfirmTimer = nil;
    if (pendingLanConfirmID) {
        NSString *cid = [[pendingLanConfirmClient retain] autorelease];
        [self cancelPendingLanConfirm];
        if (lanFD >= 0 && [cid length]) {
            sendJSONOnFD(lanFD, [NSDictionary dictionaryWithObjectsAndKeys:
                @"client_toast", @"op", cid, @"client_id",
                @"Confirmation timed out.", @"message", nil]);
        }
    }
}

- (void)reapStoppedLanPID:(NSTimer *)timer {
    pid_t pid = (pid_t)[[timer userInfo] intValue];
    if (pid <= 0) return;
    int st = 0;
    if (waitpid(pid, &st, WNOHANG) == 0) {
        kill(pid, SIGKILL);
        waitpid(pid, &st, WNOHANG);
    }
}

- (void)stopLanSharing:(id)sender {
    (void)sender;
    [self cancelPendingLanConfirm];
    BOOL wasActive = lanActive;
    lanActive = NO;
    lanDeviceCount = 0;
    lanImportedApproved = NO;
    [lanURL release]; lanURL = nil;
    [lanJoinURL release]; lanJoinURL = nil;
    [lanPin release]; lanPin = nil;
    [lanQRRows release]; lanQRRows = nil;
    lanQRSize = 0;
    if (lanActivity) {
        [lanActivity finish];
        [lanActivity release];
        lanActivity = nil;
    }
    if (lanFD >= 0) {
        [[NSRunLoop currentRunLoop] removeEvent:(void *)(intptr_t)lanFD type:ET_RDESC forMode:NSDefaultRunLoopMode all:YES];
        sendJSONOnFD(lanFD, [NSDictionary dictionaryWithObject:@"stop" forKey:@"op"]);
        close(lanFD);
        lanFD = -1;
    }
    if (lanPID > 0) {
        pid_t oldPid = lanPID;
        lanPID = -1;
        int st = 0;
        if (waitpid(oldPid, &st, WNOHANG) == 0) {
            if (shuttingDown) {
                kill(oldPid, SIGTERM);
            } else {
                [NSTimer scheduledTimerWithTimeInterval:0.25
                                                 target:self
                                               selector:@selector(reapStoppedLanPID:)
                                               userInfo:[NSNumber numberWithInt:(int)oldPid]
                                                repeats:NO];
            }
        }
    }
    [lanSheet setHidden:YES];
    [self updateLanChrome];
    if (wasActive && !shuttingDown) {
        [self showToast:@"Stopped sharing on Wi-Fi"];
        [self writeDumpStateIfRequested];
    }
}

- (void)showLanShareSheet:(id)sender {
    (void)sender;
    if (!lanSheet) return;
    [self activateApp:nil];
    CGFloat headerH = LMHeaderClass() ? (CGFloat)LMSizeHeader : 0.0;
    NSRect b = [contentHost bounds];
    [lanSheet retain];
    [lanSheet removeFromSuperview];
    [lanSheet setFrame:NSMakeRect(0, headerH, NSWidth(b), MAX(0, NSHeight(b) - headerH))];
    [lanSheet setHidden:NO];
    [contentHost addSubview:lanSheet];
    [lanSheet release];
    [self updateLanChrome];
    [lanSheet layoutSheet];
    [window makeFirstResponder:lanSheet];
}

- (void)dismissLanShareSheet:(id)sender {
    (void)sender;
    [lanSheet setHidden:YES];
    [self updateLanChrome];
    if (rootContainer) [window makeFirstResponder:rootContainer];
}

- (void)copyLanLink:(id)sender {
    (void)sender;
    NSString *link = [lanJoinURL length] ? lanJoinURL : lanURL;
    if (![link length]) return;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:link forType:NSStringPboardType];
    if (getenv("WAYLAND_DISPLAY") && access("/usr/bin/wl-copy", X_OK) == 0) {
        NSTask *cp = [[[NSTask alloc] init] autorelease];
        [cp setLaunchPath:@"/usr/bin/wl-copy"];
        NSPipe *inP = [NSPipe pipe];
        [cp setStandardInput:inP];
        @try {
            [cp launch];
            [[inP fileHandleForWriting] writeData:[link dataUsingEncoding:NSUTF8StringEncoding]];
            [[inP fileHandleForWriting] closeFile];
        } @catch (NSException *ex) { (void)ex; }
    }
    [self showToast:@"Copied Wi-Fi link"];
}

- (void)resetLanCode:(id)sender {
    (void)sender;
    if (lanFD < 0) return;
    sendJSONOnFD(lanFD, [NSDictionary dictionaryWithObject:@"reset_code" forKey:@"op"]);
    [self showToast:@"Generated a new QR code"];
}

- (void)lanModeChanged:(id)sender {
    (void)sender;
    if (!lanSheet || lanFD < 0) return;
    NSInteger idx = [lanSheet->modeSeg selectedIndex];
    NSString *want = (idx == 0) ? @"read_only" : @"interactive";
    if ([want isEqualToString:@"interactive"] && ![lanOrigin isEqualToString:@"local"] && !lanImportedApproved) {
        [lanSheet->modeSeg setSelectedIndex:0];
        LMReview *sheet = [LMReview presentIn:window
                                       header:LMHeaderClass() ? (CGFloat)LMSizeHeader : 0.0
                                        title:@"Allow Interactive Wi-Fi control for this imported app?"
                                  explanation:@"This app was imported from another source. Devices on your Wi-Fi will be able to trigger actions inside this app's own data folder, but can never open or save files on your computer or reach other apps."
                                      confirm:@"Allow Interactive"
                                       target:self
                                       action:@selector(importedLanInteractiveReviewed:)];
        [sheet setConstructive:YES];
        return;
    }
    sendJSONOnFD(lanFD, [NSDictionary dictionaryWithObjectsAndKeys:
        @"set_mode", @"op",
        want, @"mode",
        [NSNumber numberWithBool:lanImportedApproved], @"approved_imported", nil]);
}

- (void)importedLanInteractiveReviewed:(LMReview *)sheet {
    if (![sheet confirmed] || lanFD < 0) return;
    lanImportedApproved = YES;
    sendJSONOnFD(lanFD, [NSDictionary dictionaryWithObjectsAndKeys:
        @"set_mode", @"op",
        @"interactive", @"mode",
        [NSNumber numberWithBool:YES], @"approved_imported", nil]);
}

- (void)updateLanChrome {
    BOOL isRO = [lanMode isEqualToString:@"read_only"];
    NSString *modeWord = isRO ? @"View only" : @"Interactive";
    NSString *devWord = (lanDeviceCount == 0)
        ? @"No devices connected yet"
        : (lanDeviceCount == 1 ? @"1 device connected" : [NSString stringWithFormat:@"%ld devices connected", (long)lanDeviceCount]);

    if (lanBar) {
        BOOL sheetOpen = (lanSheet != nil && ![lanSheet isHidden]);
        [lanBar setHidden:(!lanActive || sheetOpen)];
        if (lanActive && !sheetOpen) {
            NSString *barTxt = (lanDeviceCount == 0)
                ? [NSString stringWithFormat:@"Shared on Wi-Fi · %@ · Waiting for phones", modeWord]
                : [NSString stringWithFormat:@"Shared on Wi-Fi · %@ · %@", modeWord, devWord];
            [lanBarLabel setStringValue:barTxt];
        }
    }
    if (lanActive) {
        if (!lanActivity) {
            lanActivity = [[LMActivity begin:[NSString stringWithFormat:@"Sharing %@ on Wi-Fi", appName]
                                       owner:self
                                        show:@selector(showLanShareSheet:)
                                        stop:@selector(stopLanSharing:)] retain];
            [lanActivity setAppIdentifier:appDesktopID];
        }
        [lanActivity setStatusText:[NSString stringWithFormat:@"%@ · %@", modeWord, devWord]];
    } else if (lanActivity) {
        [lanActivity finish];
        [lanActivity release];
        lanActivity = nil;
    }

    if (lanSheet) {
        [lanSheet->titleLbl setStringValue:[NSString stringWithFormat:@"Share “%@” on Wi-Fi", appName ?: @"App"]];
        if (!lanSheet->errorMode) {
            [lanSheet->subtitleLbl setStringValue:@"Scan with a phone on the same Wi-Fi, or open the address below. Share only on networks you trust."];
            lanSheet->importedNoteVisible = ![lanOrigin isEqualToString:@"local"];
            [lanSheet->importedNoteLbl setStringValue:@"Imported app: starts in View only. Connected phones can never reach your files or other apps."];
            [lanSheet->qrView setQRRows:lanQRRows size:lanQRSize];
            [lanSheet->urlField setStringValue:lanURL ?: @"Starting…"];
            NSString *formattedPin = ([lanPin length] == 6)
                ? [NSString stringWithFormat:@"Code: %@ %@", [lanPin substringToIndex:3], [lanPin substringFromIndex:3]]
                : @"Code: —";
            [lanSheet->pinLbl setStringValue:formattedPin];
            [lanSheet->devicesLbl setStringValue:devWord];
            [lanSheet->modeSeg setSelectedIndex:isRO ? 0 : 1];
        }
        if (![lanSheet isHidden]) [lanSheet layoutSheet];
    }
    [self layoutChrome];
}

- (void)drainLanFrames {
    for (;;) {
        const char *bytes = [lanBuf bytes];
        NSUInteger len = [lanBuf length];
        const char *nl = len ? memchr(bytes, '\n', len) : NULL;
        if (!nl) break;
        NSUInteger lineLen = (NSUInteger)(nl - bytes);
        NSData *line = [NSData dataWithBytes:bytes length:lineLen];
        [lanBuf replaceBytesInRange:NSMakeRange(0, lineLen + 1) withBytes:NULL length:0];
        if (!lineLen) continue;
        id obj = [NSJSONSerialization JSONObjectWithData:line options:0 error:NULL];
        if ([obj isKindOfClass:[NSDictionary class]]) {
            [self handleLanMessage:(NSDictionary *)obj];
        }
    }
}

- (void)handleLanMessage:(NSDictionary *)msg {
    NSString *op = jStr(msg, @"op");
    if ([op isEqualToString:@"lan_ready"]) {
        lanActive = YES;
        [lanURL release]; lanURL = [jStr(msg, @"url") copy];
        [lanJoinURL release]; lanJoinURL = [jStr(msg, @"join_url") copy];
        [lanPin release]; lanPin = [jStr(msg, @"pin") copy];
        [lanMode release]; lanMode = [jStr(msg, @"mode") copy];
        [lanOrigin release]; lanOrigin = [[jStr(msg, @"origin") length] ? jStr(msg, @"origin") : @"local" copy];
        lanDeviceCount = (NSInteger)jDouble(msg, @"device_count", 0);
        NSDictionary *qr = jDict(msg, @"qr");
        [lanQRRows release]; lanQRRows = [jArr(qr, @"rows") copy];
        lanQRSize = (NSInteger)jDouble(qr, @"size", 0);
        if (lanSheet) lanSheet->errorMode = NO;
        [self updateLanChrome];
        [self writeDumpStateIfRequested];
    } else if ([op isEqualToString:@"lan_error"]) {
        lanActive = NO;
        NSString *err = jStr(msg, @"error");
        if (lanSheet) {
            lanSheet->errorMode = YES;
            [lanSheet->subtitleLbl setStringValue:[err length] ? err : @"Connect to Wi-Fi to share this app with nearby devices."];
            if (![lanSheet isHidden]) [lanSheet layoutSheet];
        }
        [self updateLanChrome];
        [self writeDumpStateIfRequested];
    } else if ([op isEqualToString:@"lan_clients"]) {
        lanDeviceCount = (NSInteger)jDouble(msg, @"device_count", 0);
        [self updateLanChrome];
        [self writeDumpStateIfRequested];
    } else if ([op isEqualToString:@"lan_event"]) {
        if (!lanActive || [lanMode isEqualToString:@"read_only"]) return;
        NSString *act = jStr(msg, @"action");
        NSDictionary *args = jDict(msg, @"args");
        NSDictionary *patch = jDict(msg, @"state_patch");
        NSDictionary *client = jDict(msg, @"client");
        NSString *cid = jStr(client, @"id");
        [self dispatchActionNamed:act args:args origin:@"lan" clientID:cid statePatch:patch];
    } else if ([op isEqualToString:@"lan_confirm_reply"]) {
        NSString *cid = jStr(msg, @"call_id");
        NSString *clientID = jStr(msg, @"client_id");
        if (pendingLanConfirmID && [cid isEqualToString:pendingLanConfirmID] &&
            (![pendingLanConfirmClient length] || [clientID isEqualToString:pendingLanConfirmClient])) {
            BOOL confirmed = jBool(msg, @"confirmed", NO);
            [lanConfirmTimer invalidate]; lanConfirmTimer = nil;
            [pendingLanConfirmID release]; pendingLanConfirmID = nil;
            [pendingLanConfirmClient release]; pendingLanConfirmClient = nil;
            if (workerFD >= 0) {
                sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                    @"panel_reply", @"op",
                    [NSNumber numberWithBool:confirmed], @"confirmed", nil]);
            }
        }
    }
}

- (void)reloadAppFromDisk:(id)sender {
    double t0 = monotonicNow();
    NSDictionary *prevFocusInfo = [self captureFocusSnapshot];
    if (![self loadManifestFromDisk]) return;
    [self stopAllTimers];
    rev++;
    [errorBar setHidden:YES];
    [window setTitle:previewSandbox ? [NSString stringWithFormat:@"%@ (Sample Preview)", appName] : appName];
    [self buildMenus];
    [self reconcileViewTree];
    [self restoreFocusSnapshot:prevFocusInfo];
    [self sendWorkerInit:YES];
    if (lanActive && lanFD >= 0) {
        sendJSONOnFD(lanFD, [NSDictionary dictionaryWithObjectsAndKeys:
            @"manifest", @"op",
            [NSNumber numberWithInteger:rev], @"rev",
            manifest ?: [NSDictionary dictionary], @"manifest",
            state ?: [NSDictionary dictionary], @"state", nil]);
    }
    lastReloadAt = monotonicNow();
    lastReloadMs = (lastReloadAt - t0) * 1000.0;
    [self showToast:@"Updated live"];
    [self writeDumpStateIfRequested];
}

- (NSDictionary *)captureFocusSnapshot {
    NSResponder *fr = [window firstResponder];
    NSString *focusID = nil;
    NSString *typedText = nil;
    NSRange selRange = NSMakeRange(0, 0);
    if ([fr isKindOfClass:[NSTextView class]]) {
        NSTextView *tv = (NSTextView *)fr;
        selRange = [tv selectedRange];
        typedText = [[[tv textStorage] string] copy];
        id delegate = [tv delegate];
        for (NSString *nid in viewsByID) {
            id v = [viewsByID objectForKey:nid];
            if (v == tv || v == delegate) { focusID = nid; break; }
            if ([v isKindOfClass:[NSScrollView class]] && [(NSScrollView *)v documentView] == tv) {
                focusID = nid; break;
            }
            if ([v isKindOfClass:[LMForm class]] && [delegate isKindOfClass:[NSTextField class]]) {
                NSTextField *tf = (NSTextField *)delegate;
                NSDictionary *formSpec = [nodeSpecsByID objectForKey:nid];
                for (NSDictionary *fSpec in jArr(formSpec, @"fields")) {
                    NSString *fn = jStr(fSpec, @"key");
                    if ([fn length] && [(LMForm *)v fieldForKey:fn] == tf) {
                        focusID = [NSString stringWithFormat:@"%@::%@", nid, fn];
                        break;
                    }
                }
                if (!focusID) {
                    for (NSString *fn in [state allKeys]) {
                        if ([(LMForm *)v fieldForKey:fn] == tf) {
                            focusID = [NSString stringWithFormat:@"%@::%@", nid, fn];
                            break;
                        }
                    }
                }
                if (focusID) break;
            }
        }
    }
    NSMutableDictionary *snap = [NSMutableDictionary dictionary];
    if (focusID) [snap setObject:focusID forKey:@"id"];
    if (typedText) { [snap setObject:typedText forKey:@"text"]; [typedText release]; }
    [snap setObject:[NSNumber numberWithUnsignedInteger:selRange.location] forKey:@"loc"];
    [snap setObject:[NSNumber numberWithUnsignedInteger:selRange.length] forKey:@"len"];
    return snap;
}

- (void)restoreFocusSnapshot:(NSDictionary *)snap {
    NSString *fid = jStr(snap, @"id");
    if (![fid length]) return;
    NSArray *parts = [fid componentsSeparatedByString:@"::"];
    NSView *targetView = [viewsByID objectForKey:[parts objectAtIndex:0]];
    if ([parts count] == 2 && [targetView isKindOfClass:[LMForm class]]) {
        NSTextField *tf = [(LMForm *)targetView fieldForKey:[parts objectAtIndex:1]];
        if (tf) {
            if ([snap objectForKey:@"text"]) {
                NSString *uncommitted = jStr(snap, @"text");
                [tf setStringValue:uncommitted];
                [state setObject:uncommitted forKey:[parts objectAtIndex:1]];
            }
            [window makeFirstResponder:tf];
            NSText *ed = [window fieldEditor:NO forObject:tf];
            if (ed) {
                if ([snap objectForKey:@"text"]) [ed setString:jStr(snap, @"text")];
                NSUInteger total = [[ed string] length];
                NSUInteger loc = MIN(total, (NSUInteger)jDouble(snap, @"loc", 0));
                NSUInteger len = MIN(total - loc, (NSUInteger)jDouble(snap, @"len", 0));
                [ed setSelectedRange:NSMakeRange(loc, len)];
            }
        }
    } else if ([targetView isKindOfClass:[NSTextField class]]) {
        NSTextField *tf = (NSTextField *)targetView;
        if ([snap objectForKey:@"text"]) [tf setStringValue:jStr(snap, @"text")];
        [window makeFirstResponder:tf];
        NSText *ed = [window fieldEditor:NO forObject:tf];
        if (ed) {
            if ([snap objectForKey:@"text"]) [ed setString:jStr(snap, @"text")];
            NSUInteger total = [[ed string] length];
            NSUInteger loc = MIN(total, (NSUInteger)jDouble(snap, @"loc", 0));
            NSUInteger len = MIN(total - loc, (NSUInteger)jDouble(snap, @"len", 0));
            [ed setSelectedRange:NSMakeRange(loc, len)];
        }
    } else if ([targetView isKindOfClass:[NSScrollView class]] &&
               [[(NSScrollView *)targetView documentView] isKindOfClass:[NSTextView class]]) {
        NSTextView *docTv = (NSTextView *)[(NSScrollView *)targetView documentView];
        if ([snap objectForKey:@"text"]) [docTv setString:jStr(snap, @"text")];
        [window makeFirstResponder:docTv];
        NSUInteger total = [[[docTv textStorage] string] length];
        NSUInteger loc = MIN(total, (NSUInteger)jDouble(snap, @"loc", 0));
        NSUInteger len = MIN(total - loc, (NSUInteger)jDouble(snap, @"len", 0));
        [docTv setSelectedRange:NSMakeRange(loc, len)];
    } else if (targetView) {
        [window makeFirstResponder:targetView];
    }
}

- (void)writeDumpStateIfRequested {
    const char *dumpPath = getenv("LUMEN_USERAPP_DUMP_STATE");
    if (!dumpPath || !*dumpPath) return;
    NSDictionary *focus = [self captureFocusSnapshot];
    NSDictionary *lanDump = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:lanActive], @"active",
        lanURL ?: @"", @"url",
        lanJoinURL ?: @"", @"join_url",
        lanPin ?: @"", @"pin",
        lanMode ?: @"", @"mode",
        lanOrigin ?: @"", @"origin",
        [NSNumber numberWithInteger:lanDeviceCount], @"device_count",
        nil];
    NSDictionary *dump = [NSDictionary dictionaryWithObjectsAndKeys:
        appName ?: @"", @"name",
        appSlug ?: @"", @"slug",
        [NSNumber numberWithDouble:lastReloadMs], @"last_reload_ms",
        [NSNumber numberWithInteger:rev], @"rev",
        focus ?: [NSDictionary dictionary], @"focus",
        activeTabByID ?: [NSDictionary dictionary], @"active_tabs",
        splitShowDetailByID, @"split_details",
        lanDump, @"lan",
        activeChrome ?: @"standard", @"chrome",
        activeAppearanceMode ?: @"system", @"appearance",
        activeAccentHex ?: @"", @"accent",
        [NSNumber numberWithDouble:gAppTextScale], @"text_scale",
        [NSNumber numberWithInteger:lastPrintPages], @"last_print_pages",
        lastCelebrateStyle ?: @"", @"last_celebrate",
        state ?: [NSDictionary dictionary], @"state",
        nil];
    NSData *d = [NSJSONSerialization dataWithJSONObject:dump options:0 error:NULL];
    if (d) [d writeToFile:[NSString stringWithUTF8String:dumpPath] atomically:YES];
}

// ============================================================================
// RunLoopEvents (Worker Socket, IPC Listener, Inotify)
// ============================================================================

- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode {
    int fd = (int)(intptr_t)data;
    if (fd == listenFD) {
        int client = accept4(listenFD, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
        if (client >= 0) {
            if (!sameUserPeer(client)) { close(client); return; }
            char buf[2048];
            ssize_t n = 0;
            struct pollfd pfd = {.fd = client, .events = POLLIN};
            for (int tries = 0; tries < 20; tries++) {
                n = recv(client, buf, sizeof(buf) - 1, 0);
                if (n > 0) break;
                if (n == 0) break;
                if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) break;
                if (poll(&pfd, 1, 10) < 0 && errno != EINTR) break;
            }
            if (n > 0) {
                buf[n] = '\0';
                NSData *d = [NSData dataWithBytes:buf length:(NSUInteger)n];
                id msg = [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
                NSString *op = [msg isKindOfClass:[NSDictionary class]] ? jStr(msg, @"op") : @"";
                if ([op isEqualToString:@"activate"]) {
                    [self activateApp:nil];
                    sendJSONOnFD(client, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"]);
                } else if ([op isEqualToString:@"reminder"]) {
                    [self activateApp:nil];
                    NSString *rid = jStr(msg, @"id");
                    if ([rid length]) {
                        [state setObject:rid forKey:@"_opened_reminder"];
                        [self dispatchActionNamed:@"reminder_opened" args:[NSDictionary dictionaryWithObject:rid forKey:@"id"]];
                    }
                    sendJSONOnFD(client, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"]);
                } else if ([op isEqualToString:@"reload"]) {
                    [self reloadAppFromDisk:nil];
                    sendJSONOnFD(client, [NSDictionary dictionaryWithObjectsAndKeys:
                        [NSNumber numberWithBool:YES], @"ok",
                        [NSNumber numberWithDouble:lastReloadMs], @"reload_ms", nil]);
                } else if ([op isEqualToString:@"test_focus"] && getenv("LUMEN_USERAPP_DUMP_STATE") && *getenv("LUMEN_USERAPP_DUMP_STATE")) {
                    [self restoreFocusSnapshot:(NSDictionary *)msg];
                    [self writeDumpStateIfRequested];
                    sendJSONOnFD(client, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"]);
                } else if ([op isEqualToString:@"queue_panel"] && getenv("LUMEN_USERAPP_DUMP_STATE") && *getenv("LUMEN_USERAPP_DUMP_STATE")) {
                    NSString *qp = jStr(msg, @"path");
                    if ([qp length]) [queuedPanelPaths addObject:qp];
                    sendJSONOnFD(client, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"]);
                } else if ([op isEqualToString:@"test_action"] && getenv("LUMEN_USERAPP_DUMP_STATE") && *getenv("LUMEN_USERAPP_DUMP_STATE")) {
                    NSDictionary *ss = jDict(msg, @"set_state");
                    if ([ss count]) {
                        [state addEntriesFromDictionary:ss];
                        [self syncAllViewsFromState];
                    }
                    NSString *ta = jStr(msg, @"action");
                    if ([ta length]) [self dispatchActionNamed:ta args:jDict(msg, @"args")];
                    sendJSONOnFD(client, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"]);
                } else if ([op isEqualToString:@"test_tab"] && getenv("LUMEN_USERAPP_DUMP_STATE") && *getenv("LUMEN_USERAPP_DUMP_STATE")) {
                    NSString *tid = jStr(msg, @"id");
                    NSInteger idx = (NSInteger)jDouble(msg, @"index", 0);
                    if ([tid length]) {
                        [activeTabByID setObject:[NSNumber numberWithInteger:idx] forKey:tid];
                        id tv = [viewsByID objectForKey:tid];
                        if ([tv isKindOfClass:[NSView class]]) {
                            for (NSView *sub in [(NSView *)tv subviews]) {
                                if ([sub isKindOfClass:[LMSegments class]]) {
                                    [(LMSegments *)sub setSelectedIndex:idx];
                                    break;
                                }
                            }
                        }
                        [self layoutChrome];
                        [self writeDumpStateIfRequested];
                    }
                    sendJSONOnFD(client, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"]);
                } else if ([op isEqualToString:@"pick_element"]) {
                    NSString *rf = jStr((NSDictionary *)msg, @"reply_file");
                    [self beginPickElementWithReplyFile:rf fromMenu:NO];
                    sendJSONOnFD(client, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"]);
                } else if ([op isEqualToString:@"test_pick_element"] && getenv("LUMEN_USERAPP_DUMP_STATE") && *getenv("LUMEN_USERAPP_DUMP_STATE")) {
                    NSString *rf = jStr((NSDictionary *)msg, @"reply_file");
                    NSString *nid = jStr((NSDictionary *)msg, @"node_id");
                    [pickReplyFile release]; pickReplyFile = [[rf length] ? rf : [resolveRuntimeDir() stringByAppendingPathComponent:@"lumen-builder-pick.json"] copy];
                    pickLaunchedFromMenu = NO;
                    [self finishPickElementWithNodeID:nid];
                    sendJSONOnFD(client, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"]);
                } else if ([op isEqualToString:@"test_lan_start"] && getenv("LUMEN_USERAPP_DUMP_STATE") && *getenv("LUMEN_USERAPP_DUMP_STATE")) {
                    NSString *m = jStr(msg, @"mode");
                    if (![m length]) m = @"interactive";
                    [self startLanServerWithMode:m showSheet:jBool(msg, @"show_sheet", NO)];
                    sendJSONOnFD(client, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"]);
                } else if ([op isEqualToString:@"test_lan_show_sheet"] && getenv("LUMEN_USERAPP_DUMP_STATE") && *getenv("LUMEN_USERAPP_DUMP_STATE")) {
                    [self showLanShareSheet:nil];
                    sendJSONOnFD(client, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"]);
                } else if ([op isEqualToString:@"test_lan_mode"] && getenv("LUMEN_USERAPP_DUMP_STATE") && *getenv("LUMEN_USERAPP_DUMP_STATE")) {
                    if (jBool(msg, @"approved_imported", NO)) lanImportedApproved = YES;
                    if (lanFD >= 0) {
                        sendJSONOnFD(lanFD, [NSDictionary dictionaryWithObjectsAndKeys:
                            @"set_mode", @"op",
                            jStr(msg, @"mode"), @"mode",
                            [NSNumber numberWithBool:lanImportedApproved], @"approved_imported", nil]);
                    }
                    sendJSONOnFD(client, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"]);
                } else if ([op isEqualToString:@"test_lan_stop"] && getenv("LUMEN_USERAPP_DUMP_STATE") && *getenv("LUMEN_USERAPP_DUMP_STATE")) {
                    [self stopLanSharing:nil];
                    sendJSONOnFD(client, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"]);
                } else if ([op isEqualToString:@"quit"]) {
                    sendJSONOnFD(client, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"]);
                    [NSApp terminate:nil];
                } else {
                    sendJSONOnFD(client, [NSDictionary dictionaryWithObjectsAndKeys:
                        [NSNumber numberWithBool:YES], @"ok",
                        appSlug, @"slug", appName, @"name", nil]);
                }
            }
            close(client);
        }
        return;
    }
    if (fd == inotifyFD) {
        char buf[4096];
        BOOL relevant = NO;
        ssize_t len;
        while ((len = read(inotifyFD, buf, sizeof(buf))) > 0) {
            ssize_t off = 0;
            while (off < len) {
                struct inotify_event *ev = (struct inotify_event *)(buf + off);
                if (ev->len > 0) {
                    if (strcmp(ev->name, "app.json") == 0 || strcmp(ev->name, "app.py") == 0)
                        relevant = YES;
                }
                off += (ssize_t)sizeof(struct inotify_event) + (ssize_t)ev->len;
            }
        }
        if (relevant && (monotonicNow() - lastReloadAt) >= 0.30) [self reloadAppFromDisk:nil];
        return;
    }
    if (fd == workerErrFD) {
        [self drainWorkerErrFD];
        return;
    }
    if (fd == lanFD) {
        char chunk[65536];
        for (;;) {
            ssize_t n = recv(lanFD, chunk, sizeof(chunk), MSG_DONTWAIT);
            if (n > 0) {
                [lanBuf appendBytes:chunk length:(NSUInteger)n];
            } else if (n == 0) {
                [self stopLanSharing:nil];
                break;
            } else {
                if (errno == EAGAIN || errno == EWOULDBLOCK) break;
                if (errno == EINTR) continue;
                [self stopLanSharing:nil];
                break;
            }
        }
        [self drainLanFrames];
        return;
    }
    if (fd == workerFD) {
        char chunk[65536];
        for (;;) {
            ssize_t n = recv(workerFD, chunk, sizeof(chunk), MSG_DONTWAIT);
            if (n > 0) {
                [workerBuf appendBytes:chunk length:(NSUInteger)n];
            } else if (n == 0) {
                [[NSRunLoop currentRunLoop] removeEvent:(void *)(intptr_t)workerFD type:ET_RDESC forMode:NSDefaultRunLoopMode all:YES];
                close(workerFD);
                workerFD = -1;
                if (requestPending) [self clearBusyIndicator];
                [self drainWorkerErrFD];
                int exitCode = -1;
                if (workerPID > 0) {
                    int status = 0;
                    pid_t reaped = waitpid(workerPID, &status, WNOHANG);
                    if (reaped > 0) {
                        exitCode = WIFEXITED(status) ? WEXITSTATUS(status) : -WTERMSIG(status);
                        workerPID = -1;
                    }
                }
                if (!shuttingDown && !stoppingWorker) {
                    NSString *errText = [workerErrBuf length]
                        ? [[[NSString alloc] initWithData:workerErrBuf encoding:NSUTF8StringEncoding] autorelease]
                        : @"";
                    NSString *trimmed = [(errText ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    NSString *firstLine = [[trimmed componentsSeparatedByString:@"\n"] lastObject] ?: @"";
                    NSString *summary = [firstLine length]
                        ? [NSString stringWithFormat:@"App worker stopped: %@", firstLine]
                        : [NSString stringWithFormat:@"App worker stopped unexpectedly (exit %d).", exitCode];
                    [self showErrorBanner:[NSDictionary dictionaryWithObjectsAndKeys:
                        summary, @"message",
                        [trimmed length] ? trimmed : summary, @"traceback",
                        @"WorkerExit", @"exc_type",
                        nil]];
                }
                break;
            } else {
                if (errno == EAGAIN || errno == EWOULDBLOCK) break;
                if (errno == EINTR) continue;
                break;
            }
        }
        [self drainWorkerFrames];
    }
}

- (void)drainWorkerFrames {
    for (;;) {
        const char *bytes = [workerBuf bytes];
        NSUInteger len = [workerBuf length];
        const char *nl = len ? memchr(bytes, '\n', len) : NULL;
        if (!nl) break;
        NSUInteger lineLen = (NSUInteger)(nl - bytes);
        NSData *line = [NSData dataWithBytes:bytes length:lineLen];
        [workerBuf replaceBytesInRange:NSMakeRange(0, lineLen + 1) withBytes:NULL length:0];
        if (!lineLen) continue;
        id obj = [NSJSONSerialization JSONObjectWithData:line options:0 error:NULL];
        if ([obj isKindOfClass:[NSDictionary class]]) {
            [self handleWorkerMessage:(NSDictionary *)obj];
        }
    }
}

- (void)handleWorkerMessage:(NSDictionary *)msg {
    NSString *op = jStr(msg, @"op");
    if ([op isEqualToString:@"commit"]) {
        [self clearBusyIndicator];
        NSDictionary *nextState = jDict(msg, @"state");
        [state setDictionary:nextState];
        [errorBar setHidden:YES];
        [self syncAllViewsFromState];
        NSDictionary *remedies = jDict(msg, @"remedies");
        if ([remedies count]) {
            for (NSString *nid in viewsByID) {
                id v = [viewsByID objectForKey:nid];
                if ([v isKindOfClass:[LMForm class]]) {
                    for (NSString *fk in remedies) {
                        [(LMForm *)v setHelp:[remedies objectForKey:fk] forKey:fk];
                    }
                }
            }
        }
        NSString *focusID = jStr(msg, @"focus");
        if ([focusID length] && ![activeRequestOrigin isEqualToString:@"lan"]) [self focusControlID:focusID];
        NSString *toast = jStr(msg, @"toast");
        if ([toast length]) [self showToast:toast];
        NSString *cel = jStr(msg, @"celebrate");
        if ([cel length]) {
            [lastCelebrateStyle release]; lastCelebrateStyle = [cel copy];
            if (LMReducedMotion()) {
                if (![toast length]) [self showToast:@"Celebrated!"];
            } else if (celebrateOverlay) {
                [celebrateOverlay setFrame:[contentHost bounds]];
                [celebrateOverlay triggerStyle:cel];
            }
        }
        NSArray *timerOps = jArr(msg, @"timers");
        if ([timerOps count]) [self applyTimerOps:timerOps];
        if (lanActive && lanFD >= 0) {
            NSMutableDictionary *lanOut = [NSMutableDictionary dictionaryWithObjectsAndKeys:
                @"state", @"op",
                [NSNumber numberWithInteger:rev], @"rev",
                state ?: [NSDictionary dictionary], @"state", nil];
            if ([toast length]) [lanOut setObject:toast forKey:@"toast"];
            if ([remedies count]) [lanOut setObject:remedies forKey:@"remedies"];
            sendJSONOnFD(lanFD, lanOut);
        }
        [self writeDumpStateIfRequested];
        [self pumpNextPendingEvent];
        if ([launchReminderID length]) {
            NSString *rid = [[launchReminderID retain] autorelease];
            [launchReminderID release]; launchReminderID = nil;
            [state setObject:rid forKey:@"_opened_reminder"];
            [self dispatchActionNamed:@"reminder_opened" args:[NSDictionary dictionaryWithObject:rid forKey:@"id"]];
        }
    } else if ([op isEqualToString:@"progress"]) {
        NSString *lbl = jStr(msg, @"label");
        if ([lbl length]) [statusLabel setStringValue:lbl];
        id doneObj = [msg objectForKey:@"done"];
        id totalObj = [msg objectForKey:@"total"];
        if (doneObj && totalObj && [totalObj doubleValue] > 0) {
            [spinner setWorking:NO];
            [spinner setHidden:YES];
            [progressBar setHidden:NO];
            [progressBar setCompleted:(NSUInteger)MAX(0, [doneObj doubleValue])
                                total:(NSUInteger)MAX(1, [totalObj doubleValue])
                                label:[lbl length] ? lbl : @"Working…"];
        }
        [statusBar setHidden:NO];
        [self layoutChrome];
    } else if ([op isEqualToString:@"cancelled"]) {
        [self clearBusyIndicator];
        [self showToast:@"Stopped"];
        [self pumpNextPendingEvent];
    } else if ([op isEqualToString:@"error"]) {
        [self clearBusyIndicator];
        [self showErrorBanner:msg];
        [self pumpNextPendingEvent];
    } else if ([op isEqualToString:@"panel"]) {
        [self handlePanelRequest:msg];
    } else if ([op isEqualToString:@"panel_commit"]) {
        BOOL ok = NO;
        if (pendingSaveTemp && pendingSavePath) {
            ok = (rename([pendingSaveTemp UTF8String], [pendingSavePath UTF8String]) == 0);
            if (!ok) unlink([pendingSaveTemp UTF8String]);
        }
        [pendingSaveTemp release]; pendingSaveTemp = nil;
        [pendingSavePath release]; pendingSavePath = nil;
        sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
            @"panel_reply", @"op",
            [NSNumber numberWithBool:ok], @"ok", nil]);
    } else if ([op isEqualToString:@"service"]) {
        [self handleServiceRequest:msg];
    }
}

- (void)handlePanelRequest:(NSDictionary *)msg {
    NSString *kind = jStr(msg, @"kind");
    NSString *title = jStr(msg, @"title");
    if ([activeRequestOrigin isEqualToString:@"lan"]) {
        if ([kind isEqualToString:@"confirm"] && lanActive && lanFD >= 0 && [activeRequestClientID length]) {
            [self cancelPendingLanConfirm];
            pendingLanConfirmID = [[[NSUUID UUID] UUIDString] copy];
            pendingLanConfirmClient = [activeRequestClientID copy];
            NSString *verb = jStr(msg, @"verb");
            sendJSONOnFD(lanFD, [NSDictionary dictionaryWithObjectsAndKeys:
                @"confirm", @"op",
                pendingLanConfirmClient, @"client_id",
                pendingLanConfirmID, @"call_id",
                [title length] ? title : @"Are you sure?", @"title",
                jStr(msg, @"explanation"), @"explanation",
                [verb length] ? verb : @"Confirm", @"verb",
                [NSNumber numberWithBool:jBool(msg, @"destructive", YES)], @"destructive",
                nil]);
            lanConfirmTimer = [NSTimer scheduledTimerWithTimeInterval:45.0
                                                               target:self
                                                             selector:@selector(lanConfirmTimedOut:)
                                                             userInfo:nil
                                                              repeats:NO];
            return;
        }
        // Host filesystem panels (open/save/folder) are strictly blocked for LAN-originated events.
        if (lanActive && lanFD >= 0 && [activeRequestClientID length]) {
            sendJSONOnFD(lanFD, [NSDictionary dictionaryWithObjectsAndKeys:
                @"client_toast", @"op",
                activeRequestClientID, @"client_id",
                @"Available on the host computer only.", @"message", nil]);
        }
        sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
            @"panel_reply", @"op",
            [NSNumber numberWithBool:YES], @"cancelled",
            [NSNumber numberWithBool:NO], @"confirmed", nil]);
        return;
    }
    if ([kind isEqualToString:@"open"]) {
        NSString *path = nil;
        if (getenv("LUMEN_USERAPP_DUMP_STATE") && *getenv("LUMEN_USERAPP_DUMP_STATE") && [queuedPanelPaths count]) {
            path = [[[queuedPanelPaths objectAtIndex:0] retain] autorelease];
            [queuedPanelPaths removeObjectAtIndex:0];
        } else {
            NSOpenPanel *panel = [NSOpenPanel openPanel];
            [panel setTitle:[title length] ? title : @"Open"];
            NSArray *types = jArr(msg, @"types");
            if ([types count]) [panel setAllowedFileTypes:types];
            if ([panel runModal] != NSOKButton) {
                sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                    @"panel_reply", @"op", [NSNumber numberWithBool:YES], @"cancelled", nil]);
                return;
            }
            path = [[panel URL] path];
        }
        if (!path || LMPlaceIsPrivate(path)) {
            [self showToast:@"That private file cannot be opened by this app."];
            sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                @"panel_reply", @"op", [NSNumber numberWithBool:YES], @"cancelled", nil]);
            return;
        }
        int fd = open([path UTF8String], O_RDONLY | O_CLOEXEC);
        if (fd < 0) {
            sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                @"panel_reply", @"op", [NSNumber numberWithBool:YES], @"cancelled", nil]);
            return;
        }
        sendJSONWithFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
            @"panel_reply", @"op",
            [NSNumber numberWithBool:NO], @"cancelled",
            [path lastPathComponent] ?: @"", @"name", nil], fd);
        close(fd);
    } else if ([kind isEqualToString:@"save"]) {
        NSString *dest = nil;
        if (getenv("LUMEN_USERAPP_DUMP_STATE") && *getenv("LUMEN_USERAPP_DUMP_STATE") && [queuedPanelPaths count]) {
            dest = [[[queuedPanelPaths objectAtIndex:0] retain] autorelease];
            [queuedPanelPaths removeObjectAtIndex:0];
        } else {
            NSSavePanel *panel = [NSSavePanel savePanel];
            [panel setTitle:[title length] ? title : @"Save As"];
            NSString *sug = jStr(msg, @"suggested_name");
            if ([sug length]) [panel setNameFieldStringValue:sug];
            if ([panel runModal] != NSOKButton) {
                sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                    @"panel_reply", @"op", [NSNumber numberWithBool:YES], @"cancelled", nil]);
                return;
            }
            dest = [[panel URL] path];
        }
        if (![dest length]) {
            sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                @"panel_reply", @"op", [NSNumber numberWithBool:YES], @"cancelled", nil]);
            return;
        }
        NSString *dir = [dest stringByDeletingLastPathComponent];
        NSString *tmpl = [dir stringByAppendingPathComponent:@".lumenapp-save.XXXXXX"];
        char cbuf[PATH_MAX];
        strncpy(cbuf, [tmpl UTF8String], sizeof(cbuf) - 1);
        cbuf[sizeof(cbuf) - 1] = '\0';
        int fd = mkstemp(cbuf);
        if (fd < 0) {
            sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                @"panel_reply", @"op", [NSNumber numberWithBool:YES], @"cancelled", nil]);
            return;
        }
        fchmod(fd, 0644);
        [pendingSavePath release]; pendingSavePath = [dest copy];
        [pendingSaveTemp release]; pendingSaveTemp = [[NSString stringWithUTF8String:cbuf] copy];
        [pendingSaveCallID release]; pendingSaveCallID = [[[NSUUID UUID] UUIDString] copy];
        sendJSONWithFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
            @"panel_reply", @"op",
            [NSNumber numberWithBool:NO], @"cancelled",
            pendingSaveCallID, @"call_id", nil], fd);
        close(fd);
    } else if ([kind isEqualToString:@"folder"]) {
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        [panel setCanChooseFiles:NO];
        [panel setCanChooseDirectories:YES];
        [panel setTitle:[title length] ? title : @"Choose Folder"];
        if ([panel runModal] != NSOKButton) {
            sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                @"panel_reply", @"op", [NSNumber numberWithBool:YES], @"cancelled", nil]);
            return;
        }
        sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
            @"panel_reply", @"op",
            [NSNumber numberWithBool:NO], @"cancelled",
            [[panel URL] path] ?: @"", @"path", nil]);
    } else if ([kind isEqualToString:@"confirm"]) {
        if (getenv("LUMEN_USERAPP_DUMP_STATE") && *getenv("LUMEN_USERAPP_DUMP_STATE") && [queuedPanelPaths count]) {
            NSString *head = [queuedPanelPaths objectAtIndex:0];
            if ([head isKindOfClass:[NSString class]] && [head hasPrefix:@"confirm:"]) {
                BOOL ok = [head isEqualToString:@"confirm:yes"];
                [queuedPanelPaths removeObjectAtIndex:0];
                sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                    @"panel_reply", @"op",
                    [NSNumber numberWithBool:ok], @"confirmed", nil]);
                return;
            }
        }
        NSAlert *alert = [[[NSAlert alloc] init] autorelease];
        [alert setMessageText:[title length] ? title : @"Are you sure?"];
        [alert setInformativeText:jStr(msg, @"explanation")];
        NSString *verb = jStr(msg, @"verb");
        [alert addButtonWithTitle:@"Cancel"];
        [alert addButtonWithTitle:[verb length] ? verb : @"Confirm"];
        NSInteger res = [alert runModal];
        sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
            @"panel_reply", @"op",
            [NSNumber numberWithBool:(res == NSAlertSecondButtonReturn)], @"confirmed", nil]);
    } else if ([kind isEqualToString:@"pick_contact"]) {
        NSDictionary *svcReq = [NSDictionary dictionaryWithObjectsAndKeys:
            @"search_contacts", @"service",
            jStr(msg, @"query"), @"query",
            appDir, @"app_dir", nil];
        NSData *payload = [NSJSONSerialization dataWithJSONObject:svcReq options:0 error:NULL];
        NSString *workerPy = [resolveDesktopSDKDir() stringByAppendingPathComponent:@"lumen_app_worker.py"];
        NSTask *task = [[[NSTask alloc] init] autorelease];
        [task setLaunchPath:@"/usr/bin/python3"];
        [task setArguments:[NSArray arrayWithObjects:@"-B", workerPy, @"--host-service", nil]];
        NSPipe *inPipe = [NSPipe pipe];
        NSPipe *outPipe = [NSPipe pipe];
        [task setStandardInput:inPipe];
        [task setStandardOutput:outPipe];
        [task launch];
        [[inPipe fileHandleForWriting] writeData:payload];
        [[inPipe fileHandleForWriting] closeFile];
        NSData *outData = [[outPipe fileHandleForReading] readDataToEndOfFile];
        LMTaskEnded(task);
        id replyObj = [NSJSONSerialization JSONObjectWithData:outData options:0 error:NULL];
        NSArray *contacts = [replyObj isKindOfClass:[NSDictionary class]] ? jArr((NSDictionary *)replyObj, @"contacts") : [NSArray array];
        if (![contacts count]) {
            [self showToast:@"No matching contacts found."];
            sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                @"panel_reply", @"op", [NSNumber numberWithBool:YES], @"cancelled", nil]);
            return;
        }
        if (getenv("LUMEN_USERAPP_DUMP_STATE") && *getenv("LUMEN_USERAPP_DUMP_STATE") && [queuedPanelPaths count]) {
            NSString *head = [queuedPanelPaths objectAtIndex:0];
            if ([head isKindOfClass:[NSString class]] && [head hasPrefix:@"contact:"]) {
                NSInteger idx = [[head substringFromIndex:8] integerValue];
                [queuedPanelPaths removeObjectAtIndex:0];
                if (idx >= 0 && idx < (NSInteger)[contacts count]) {
                    sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                        @"panel_reply", @"op",
                        [NSNumber numberWithBool:NO], @"cancelled",
                        [contacts objectAtIndex:(NSUInteger)idx], @"contact", nil]);
                } else {
                    sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                        @"panel_reply", @"op", [NSNumber numberWithBool:YES], @"cancelled", nil]);
                }
                return;
            }
        }
        [pendingContacts release];
        pendingContacts = [contacts retain];
        LMFormSheet *sheet = [LMFormSheet presentFormIn:window
                                                 header:LMSizeHeader
                                                  title:@"Choose Contact"
                                            explanation:@"Only the single contact you pick is shared with this app."
                                                confirm:@"Share Contact"
                                                 target:self
                                                 action:@selector(contactPickerDone:)];
        NSMutableArray *labels = [NSMutableArray array];
        for (NSDictionary *c in contacts) {
            NSString *nm = jStr(c, @"name");
            NSString *em = jStr(c, @"email");
            NSString *ph = jStr(c, @"phone");
            NSString *sub = [em length] ? em : ph;
            [labels addObject:[sub length] ? [NSString stringWithFormat:@"%@ (%@)", [nm length] ? nm : sub, sub] : nm];
        }
        LMChoice *picker = [[[LMChoice alloc] initWithFrame:NSZeroRect] autorelease];
        [picker addItemsWithTitles:labels];
        [sheet addControl:@"contact" label:@"Contact" control:picker help:@"Selected contact details will be returned to the app."];
    } else if ([kind isEqualToString:@"print"]) {
        [self clearBusyIndicator];
        NSString *content = jStr(msg, @"content");
        NSString *ptitle = jStr(msg, @"title");
        NSString *subtitle = jStr(msg, @"subtitle");
        NSString *fmt = jStr(msg, @"format");
        BOOL landscape = jBool(msg, @"landscape", NO);
        BOOL pdfOnly = jBool(msg, @"pdf_only", NO);
        [self presentPrintWithContent:content title:[ptitle length] ? ptitle : appName
                             subtitle:subtitle format:fmt landscape:landscape pdfOnly:pdfOnly fromWorker:YES];
    } else if ([kind isEqualToString:@"record_audio"]) {
        [self clearBusyIndicator];
        NSString *rtitle = jStr(msg, @"title");
        NSInteger maxSec = (NSInteger)jDouble(msg, @"max_seconds", 60);
        NSString *sub = jStr(msg, @"subdir");
        if (![sub length]) sub = @"audio";
        NSString *fixturePath = nil;
        if (getenv("LUMEN_USERAPP_DUMP_STATE") && *getenv("LUMEN_USERAPP_DUMP_STATE") && [queuedPanelPaths count]) {
            NSString *head = [queuedPanelPaths objectAtIndex:0];
            if ([head isKindOfClass:[NSString class]] && [head isEqualToString:@"record:cancel"]) {
                [queuedPanelPaths removeObjectAtIndex:0];
                sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                    @"panel_reply", @"op", [NSNumber numberWithBool:YES], @"cancelled", nil]);
                return;
            }
            if ([head isKindOfClass:[NSString class]] && [head hasPrefix:@"record:"]) {
                fixturePath = [head substringFromIndex:7];
                [queuedPanelPaths removeObjectAtIndex:0];
            }
        }
        if (![fixturePath length]) {
            const char *envFx = getenv("LUMEN_USERAPP_AUDIO_FIXTURE");
            if (envFx && *envFx) fixturePath = [NSString stringWithUTF8String:envFx];
        }
        if ([fixturePath length]) {
            NSData *raw = [NSData dataWithContentsOfFile:fixturePath];
            double dur = 0.0;
            BOOL validWav = raw && parseWavFileInfo(fixturePath, NULL, NULL, NULL, NULL, NULL, &dur);
            if (!raw || !validWav) {
                sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                    @"panel_reply", @"op", [NSNumber numberWithBool:YES], @"cancelled", nil]);
                return;
            }
            NSString *targetDir = [[appDir stringByAppendingPathComponent:@"data"] stringByAppendingPathComponent:sub];
            [[NSFileManager defaultManager] createDirectoryAtPath:targetDir withIntermediateDirectories:YES attributes:nil error:NULL];
            chmod([targetDir UTF8String], 0700);
            long long ms = (long long)(time(NULL)) * 1000LL;
            NSString *fname = [NSString stringWithFormat:@"%lld-recording.wav", ms];
            NSString *dest = [targetDir stringByAppendingPathComponent:fname];
            NSString *rel = [NSString stringWithFormat:@"%@/%@", sub, fname];
            BOOL ok = [raw writeToFile:dest atomically:YES];
            if (ok) chmod([dest UTF8String], 0600);
            sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                @"panel_reply", @"op",
                [NSNumber numberWithBool:!ok], @"cancelled",
                ok ? rel : @"", @"rel_path",
                fname, @"name",
                [NSNumber numberWithDouble:dur], @"duration",
                [NSNumber numberWithUnsignedLongLong:(unsigned long long)[raw length]], @"size", nil]);
            return;
        }
        CGFloat headerH = LMHeaderClass() ? (CGFloat)LMSizeHeader : 0.0;
        activeRecordSheet = [LMAppRecordSheet presentIn:window
                                                 header:headerH
                                                 appDir:appDir
                                                appSlug:appSlug
                                                appName:appName
                                                  title:rtitle
                                               subtitle:@"Saved privately inside this app's folder."
                                             maxSeconds:maxSec
                                                 subdir:sub
                                            audioEngine:audioEngine
                                               delegate:self];
    }
}

- (void)contactPickerDone:(LMFormSheet *)sheet {
    NSArray *list = [[pendingContacts retain] autorelease];
    [pendingContacts release]; pendingContacts = nil;
    if (![sheet confirmed] || ![list count]) {
        sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
            @"panel_reply", @"op", [NSNumber numberWithBool:YES], @"cancelled", nil]);
        return;
    }
    LMChoice *picker = (LMChoice *)[sheet controlForKey:@"contact"];
    NSInteger idx = [picker isKindOfClass:[LMChoice class]] ? [picker indexOfSelectedItem] : 0;
    if (idx < 0 || idx >= (NSInteger)[list count]) idx = 0;
    sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
        @"panel_reply", @"op",
        [NSNumber numberWithBool:NO], @"cancelled",
        [list objectAtIndex:(NSUInteger)idx], @"contact", nil]);
}

- (void)beginPickElement:(id)sender {
    (void)sender;
    [self beginPickElementWithReplyFile:nil fromMenu:YES];
}

- (void)beginPickElementWithReplyFile:(NSString *)replyPath fromMenu:(BOOL)fromMenu {
    [self cancelPickElement];
    [pickReplyFile release];
    pickReplyFile = [[replyPath length] ? replyPath : [resolveRuntimeDir() stringByAppendingPathComponent:@"lumen-builder-pick.json"] copy];
    pickLaunchedFromMenu = fromMenu;
    CGFloat headerH = LMHeaderClass() ? (CGFloat)LMSizeHeader : 0.0;
    NSRect b = [contentHost bounds];
    NSRect ovR = NSMakeRect(0, headerH, NSWidth(b), MAX(0, NSHeight(b) - headerH));
    pickOverlay = [[LMElementPickOverlay alloc] initWithFrame:ovR];
    [pickOverlay setPickOwner:self];
    [contentHost addSubview:pickOverlay];
    [self layoutChrome];
    [contentHost setNeedsDisplay:YES];
    [window setAcceptsMouseMovedEvents:YES];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:pickOverlay];
    [window invalidateCursorRectsForView:pickOverlay];
}

- (void)updatePickHoverAtPointValue:(NSValue *)val {
    if (!pickOverlay) return;
    NSPoint pt = [val pointValue];
    NSString *bestID = nil;
    NSRect bestRect = NSZeroRect;
    double bestScore = 1e18;
    NSSet *containers = [NSSet setWithObjects:@"stack", @"scroll", @"split", @"tabs", @"tab_sidebar", @"toolbar", nil];
    for (NSString *nid in viewsByID) {
        NSView *v = [viewsByID objectForKey:nid];
        if (!v || [v isHiddenOrHasHiddenAncestor]) continue;
        NSRect r = [pickOverlay convertRect:[v bounds] fromView:v];
        if (NSIsEmptyRect(r) || !NSPointInRect(pt, r)) continue;
        NSDictionary *spec = [nodeSpecsByID objectForKey:nid];
        NSString *ntype = jStr(spec, @"type");
        double area = (double)(NSWidth(r) * NSHeight(r));
        double penalty = [containers containsObject:ntype] ? 1e9 : ([ntype isEqualToString:@"group"] ? 1e6 : 0.0);
        double score = area + penalty;
        if (score < bestScore) {
            bestScore = score;
            bestID = nid;
            bestRect = r;
        }
    }
    if (bestID) {
        NSDictionary *spec = [nodeSpecsByID objectForKey:bestID];
        NSString *lbl = jStr(spec, @"label");
        if (![lbl length]) lbl = jStr(spec, @"title");
        if (![lbl length]) lbl = jStr(spec, @"placeholder");
        [pickOverlay setHoverNodeID:bestID label:lbl type:jStr(spec, @"type") rect:bestRect];
    } else {
        [pickOverlay setHoverNodeID:@"" label:@"" type:@"" rect:NSZeroRect];
    }
}

- (void)finishPickElementWithNodeID:(NSString *)nid {
    NSString *cleanID = nid ?: @"";
    NSDictionary *spec = [nodeSpecsByID objectForKey:cleanID];
    NSString *ntype = jStr(spec, @"type");
    NSString *lbl = jStr(spec, @"label");
    if (![lbl length]) lbl = jStr(spec, @"title");
    if (![lbl length]) lbl = jStr(spec, @"placeholder");
    if (![lbl length]) lbl = cleanID;
    NSString *target = [pickReplyFile length] ? pickReplyFile : [resolveRuntimeDir() stringByAppendingPathComponent:@"lumen-builder-pick.json"];
    BOOL launchBuilder = pickLaunchedFromMenu;
    [self cancelPickElement];
    if (![cleanID length]) return;
    NSDictionary *payload = [NSDictionary dictionaryWithObjectsAndKeys:
        appDir ?: @"", @"app_path",
        cleanID, @"node_id",
        ntype ?: @"", @"type",
        lbl ?: @"", @"label", nil];
    NSData *d = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    if (d) {
        NSString *tmp = [target stringByAppendingString:@".tmp"];
        if ([d writeToFile:tmp atomically:YES]) {
            rename([tmp UTF8String], [target UTF8String]);
        }
    }
    [self showToast:[NSString stringWithFormat:@"Sent “%@” to App Builder", lbl]];
    if (launchBuilder) {
        NSString *builder = resolveAppBuilderBinary();
        if (builder) {
            [NSTask launchedTaskWithLaunchPath:builder
                                     arguments:[NSArray arrayWithObjects:@"--pick", target, nil]];
        }
    }
}

- (void)cancelPickElement {
    if (pickOverlay) {
        [pickOverlay removeFromSuperview];
        [pickOverlay release];
        pickOverlay = nil;
        [self layoutChrome];
    }
}

- (void)resetFreshDataPrompt:(id)sender {
    (void)sender;
    if (previewSandbox) {
        [self showToast:@"Preview already uses a clean temporary database."];
        return;
    }
    LMReview *sheet = [LMReview presentIn:window
                                   header:LMSizeHeader
                                    title:[NSString stringWithFormat:@"Reset “%@” to fresh data?", appName]
                              explanation:@"This clears saved records in this app's local database and re-runs initial setup. Your app code is untouched."
                                  confirm:@"Reset Data"
                                   target:self
                                   action:@selector(resetFreshDataConfirmed:)];
    (void)sheet;
}

- (void)resetFreshDataConfirmed:(LMReview *)sheet {
    if (![sheet confirmed]) return;
    [self stopWorker];
    NSString *dataDir = [appDir stringByAppendingPathComponent:@"data"];
    NSArray *dbFiles = [NSArray arrayWithObjects:@"app.sqlite3", @"app.sqlite3-wal", @"app.sqlite3-shm", nil];
    for (NSString *fn in dbFiles) {
        unlink([[dataDir stringByAppendingPathComponent:fn] UTF8String]);
    }
    [state removeAllObjects];
    NSDictionary *initial = jDict(manifest, @"state");
    if ([initial count]) [state addEntriesFromDictionary:initial];
    [self reconcileViewTree];
    [self spawnWorker];
    [self sendWorkerInit:NO];
    [self showToast:@"Reset to fresh data"];
}

- (void)recordSheetDidFinishWithRelPath:(NSString *)relPath
                                   name:(NSString *)name
                               duration:(double)duration
                                   size:(uint64_t)size
                              cancelled:(BOOL)cancelled {
    activeRecordSheet = nil;
    sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
        @"panel_reply", @"op",
        [NSNumber numberWithBool:(cancelled || ![relPath length])], @"cancelled",
        relPath ?: @"", @"rel_path",
        name ?: @"", @"name",
        [NSNumber numberWithDouble:duration], @"duration",
        [NSNumber numberWithUnsignedLongLong:size], @"size", nil]);
}

- (id<LMPrintSource>)buildPrintSourceForContent:(NSString *)content
                                          title:(NSString *)ptitle
                                       subtitle:(NSString *)subtitle
                                         format:(NSString *)format {
    NSString *fmt = [[format ?: @"auto" lowercaseString] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *body = content ?: @"";
    if (![fmt length] || [fmt isEqualToString:@"auto"]) {
        NSString *low = [body lowercaseString];
        if (([low hasSuffix:@".png"] || [low hasSuffix:@".jpg"] || [low hasSuffix:@".jpeg"] ||
             [low hasSuffix:@".webp"] || [low hasSuffix:@".gif"] || [low hasSuffix:@".bmp"]) &&
            [body rangeOfString:@"\n"].location == NSNotFound && resolveSafeAppFile(appDir, body)) {
            fmt = @"image";
        } else if ([low rangeOfString:@"<h1"].location != NSNotFound ||
                   [low rangeOfString:@"<h2"].location != NSNotFound ||
                   [low rangeOfString:@"<table"].location != NSNotFound ||
                   [low rangeOfString:@"<p>"].location != NSNotFound ||
                   [low rangeOfString:@"<html"].location != NSNotFound) {
            fmt = @"html";
        } else if ([body hasPrefix:@"# "] || [body rangeOfString:@"\n# "].location != NSNotFound ||
                   [body rangeOfString:@"\n## "].location != NSNotFound || [body rangeOfString:@"**"].location != NSNotFound) {
            fmt = @"markdown";
        } else {
            fmt = @"text";
        }
    }
    NSString *jobTitle = [ptitle length] ? ptitle : (appName ?: @"Document");
    if ([fmt isEqualToString:@"image"]) {
        NSString *imgPath = resolveSafeAppFile(appDir, body);
        NSImage *img = imgPath ? [[[NSImage alloc] initWithContentsOfFile:imgPath] autorelease] : nil;
        if (img) return [LMImagePrintSource sourceWithTitle:jobTitle image:img];
    }
    if ([fmt isEqualToString:@"html"]) {
        LMTextPrintSource *src = [LMTextPrintSource sourceWithTitle:jobTitle
                                                     attributedText:renderBasicHTML(body, nil)
                                                           subtitle:[subtitle length] ? subtitle : nil];
        [src setShowsRunningHeader:YES];
        return src;
    }
    if ([fmt isEqualToString:@"markdown"]) {
        LMTextPrintSource *src = [LMTextPrintSource sourceWithTitle:jobTitle
                                                     attributedText:renderMarkdown(body)
                                                           subtitle:[subtitle length] ? subtitle : nil];
        [src setShowsRunningHeader:YES];
        return src;
    }
    LMTextPrintSource *src = [LMTextPrintSource sourceWithTitle:jobTitle
                                                      plainText:body
                                                           font:LMFontWeight(11, 400)
                                              lineNumbersOption:NO
                                             defaultLineNumbers:NO];
    [src setShowsRunningHeader:YES];
    return src;
}

- (void)presentPrintWithContent:(NSString *)content
                          title:(NSString *)ptitle
                       subtitle:(NSString *)subtitle
                         format:(NSString *)format
                      landscape:(BOOL)landscape
                        pdfOnly:(BOOL)pdfOnly
                     fromWorker:(BOOL)fromWorker {
    if ([LMPrintSheet activeIn:window]) {
        if (fromWorker) {
            sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                @"panel_reply", @"op",
                [NSNumber numberWithBool:NO], @"ok",
                @"cancelled", @"outcome",
                @"", @"destination",
                [NSNumber numberWithInteger:0], @"pages", nil]);
        }
        return;
    }
    id<LMPrintSource> src = [self buildPrintSourceForContent:content title:ptitle subtitle:subtitle format:format];
    if (!src) {
        if (fromWorker) {
            sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                @"panel_reply", @"op",
                [NSNumber numberWithBool:NO], @"ok",
                @"failed", @"outcome",
                @"", @"destination",
                [NSNumber numberWithInteger:0], @"pages", nil]);
        }
        return;
    }
    CGFloat headerH = LMHeaderClass() ? (CGFloat)LMSizeHeader : 0.0;
    pendingPrintPanel = fromWorker;
    LMPrintSheet *sheet = [LMPrintSheet presentIn:window header:headerH source:src delegate:self];
    if (landscape) [[sheet settings] setLandscape:YES];
    if (pdfOnly) [[sheet settings] setDestinationID:LMPrintDestinationPDF];

    if (getenv("LUMEN_USERAPP_DUMP_STATE") && *getenv("LUMEN_USERAPP_DUMP_STATE") && [queuedPanelPaths count]) {
        NSString *head = [queuedPanelPaths objectAtIndex:0];
        if ([head isKindOfClass:[NSString class]] && [head hasPrefix:@"print:pdf:"]) {
            NSString *destPath = [head substringFromIndex:10];
            [queuedPanelPaths removeObjectAtIndex:0];
            NSString *errStr = nil;
            NSUInteger pageCount = [sheet totalSourcePages];
            BOOL saved = [sheet savePDFToPath:destPath error:&errStr];
            BOOL wasWorker = pendingPrintPanel;
            pendingPrintPanel = NO;
            [sheet cancel:nil];
            if (wasWorker) {
                sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                    @"panel_reply", @"op",
                    [NSNumber numberWithBool:saved], @"ok",
                    saved ? @"saved_pdf" : @"failed", @"outcome",
                    @"Save as PDF", @"destination",
                    [NSNumber numberWithUnsignedInteger:pageCount], @"pages", nil]);
            }
            return;
        }
        if ([head isKindOfClass:[NSString class]] && [head isEqualToString:@"print:cancel"]) {
            [queuedPanelPaths removeObjectAtIndex:0];
            [sheet cancel:nil];
            return;
        }
    }
}

- (void)printCurrentView:(id)sender {
    (void)sender;
    if ([LMPrintSheet activeIn:window]) return;
    if ([menuItemsByAction objectForKey:@"print"]) {
        [self dispatchActionNamed:@"print" args:[NSDictionary dictionaryWithObject:@"menu_print" forKey:@"source_id"]];
        return;
    }
    NSArray *prio = [NSArray arrayWithObjects:@"html_preview", @"markdown", @"reader", @"editor", @"image", nil];
    for (NSString *want in prio) {
        for (NSString *nid in nodeSpecsByID) {
            NSDictionary *spec = [nodeSpecsByID objectForKey:nid];
            if (![jStr(spec, @"type") isEqualToString:want]) continue;
            NSView *v = [viewsByID objectForKey:nid];
            if (!v || [v isHiddenOrHasHiddenAncestor]) continue;
            NSString *title = [jStr(spec, @"label") length] ? jStr(spec, @"label") : appName;
            if ([want isEqualToString:@"html_preview"]) {
                NSString *html = [v isKindOfClass:[LMAppHTMLView class]]
                    ? [(LMAppHTMLView *)v currentHTML]
                    : resolveValue([spec objectForKey:@"html"], state);
                if ([html length]) {
                    [self presentPrintForHTML:html title:title replyToWorker:NO];
                    return;
                }
            } else if ([want isEqualToString:@"markdown"]) {
                NSString *md = resolveValue([spec objectForKey:@"markdown"], state);
                if ([md length]) {
                    [self presentPrintWithContent:md title:title subtitle:@"" format:@"markdown" landscape:NO pdfOnly:NO fromWorker:NO];
                    return;
                }
            } else if ([want isEqualToString:@"editor"]) {
                NSString *txt = resolveValue([spec objectForKey:@"value"], state);
                if ([txt length]) {
                    [self presentPrintWithContent:txt title:title subtitle:@"" format:@"text" landscape:NO pdfOnly:NO fromWorker:NO];
                    return;
                }
            } else if ([want isEqualToString:@"image"]) {
                id rawSrc = [spec objectForKey:@"src"] ?: ([spec objectForKey:@"value"] ?: [spec objectForKey:@"path"]);
                NSString *src = resolveValue(rawSrc, state);
                if ([src length]) {
                    [self presentPrintWithContent:src title:title subtitle:@"" format:@"image" landscape:NO pdfOnly:NO fromWorker:NO];
                    return;
                }
            } else if ([want isEqualToString:@"reader"]) {
                id rawArts = resolveRawValue([spec objectForKey:@"articles"], state);
                NSString *sel = resolveValue([spec objectForKey:@"selected"], state);
                if ([rawArts isKindOfClass:[NSArray class]]) {
                    for (NSDictionary *a in rawArts) {
                        if (![sel length] || [jStr(a, @"key") isEqualToString:sel]) {
                            [self presentPrintWithContent:jStr(a, @"body") title:[jStr(a, @"title") length] ? jStr(a, @"title") : title
                                                 subtitle:@"" format:@"text" landscape:NO pdfOnly:NO fromWorker:NO];
                            return;
                        }
                    }
                }
            }
        }
    }
    [self showToast:@"Nothing printable on screen yet."];
}

- (NSMutableDictionary *)runHostServicePayload:(NSDictionary *)msg {
    NSMutableDictionary *req = [[msg mutableCopy] autorelease];
    [req setObject:appDir forKey:@"app_dir"];
    NSData *payload = [NSJSONSerialization dataWithJSONObject:req options:0 error:NULL];
    NSString *workerPy = [resolveDesktopSDKDir() stringByAppendingPathComponent:@"lumen_app_worker.py"];
    NSTask *task = [[[NSTask alloc] init] autorelease];
    [task setLaunchPath:@"/usr/bin/python3"];
    [task setArguments:[NSArray arrayWithObjects:@"-B", workerPy, @"--host-service", nil]];
    NSPipe *inPipe = [NSPipe pipe];
    NSPipe *outPipe = [NSPipe pipe];
    [task setStandardInput:inPipe];
    [task setStandardOutput:outPipe];
    [task launch];
    [[inPipe fileHandleForWriting] writeData:payload];
    [[inPipe fileHandleForWriting] closeFile];
    NSData *outData = [[outPipe fileHandleForReading] readDataToEndOfFile];
    LMTaskEnded(task);
    id replyObj = [NSJSONSerialization JSONObjectWithData:outData options:0 error:NULL];
    return [replyObj isKindOfClass:[NSDictionary class]]
        ? [[replyObj mutableCopy] autorelease]
        : [NSMutableDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Service error", @"error", nil];
}

- (void)reminderConsentDone:(LMReview *)sheet {
    NSDictionary *orig = [[pendingReminderReq retain] autorelease];
    [pendingReminderReq release]; pendingReminderReq = nil;
    if (!orig) return;
    if (![sheet confirmed]) {
        sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
            @"service_reply", @"op",
            [NSNumber numberWithBool:NO], @"ok",
            [NSNumber numberWithBool:YES], @"denied",
            @"Background reminders are off for this imported app.", @"error", nil]);
        return;
    }
    [self runHostServicePayload:[NSDictionary dictionaryWithObject:@"grant_reminders" forKey:@"service"]];
    NSMutableDictionary *reply = [self runHostServicePayload:orig];
    [reply setObject:@"service_reply" forKey:@"op"];
    sendJSONOnFD(workerFD, reply);
}

- (void)handleServiceRequest:(NSDictionary *)msg {
    NSString *svc = jStr(msg, @"service");
    if ([activeRequestOrigin isEqualToString:@"lan"]) {
        if ([svc isEqualToString:@"copy_text"] || [svc isEqualToString:@"open_url"] ||
            [svc isEqualToString:@"open_attachment"] || [svc isEqualToString:@"send_to_notes"] ||
            [svc isEqualToString:@"add_calendar_event"] || [svc isEqualToString:@"pick_contact"] ||
            [svc isEqualToString:@"compose_mail"]) {
            if (lanActive && lanFD >= 0 && [activeRequestClientID length]) {
                sendJSONOnFD(lanFD, [NSDictionary dictionaryWithObjectsAndKeys:
                    @"client_toast", @"op",
                    activeRequestClientID, @"client_id",
                    @"Available on the host computer only.", @"message", nil]);
            }
            sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                @"service_reply", @"op",
                [NSNumber numberWithBool:NO], @"ok",
                @"Available on the host computer only.", @"error", nil]);
            return;
        }
    }
    if ([svc isEqualToString:@"copy_text"]) {
        NSString *text = jStr(msg, @"text");
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
        BOOL ok = [pb setString:text ?: @"" forType:NSStringPboardType];
        // Also populate Wayland clipboard via wl-copy when available so other Wayland apps receive it.
        if (getenv("WAYLAND_DISPLAY") && access("/usr/bin/wl-copy", X_OK) == 0) {
            NSTask *cp = [[[NSTask alloc] init] autorelease];
            [cp setLaunchPath:@"/usr/bin/wl-copy"];
            NSPipe *inP = [NSPipe pipe];
            [cp setStandardInput:inP];
            @try {
                [cp launch];
                [[inP fileHandleForWriting] writeData:[(text ?: @"") dataUsingEncoding:NSUTF8StringEncoding]];
                [[inP fileHandleForWriting] closeFile];
            } @catch (NSException *ex) {
                (void)ex;
            }
        }
        sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
            @"service_reply", @"op",
            [NSNumber numberWithBool:ok], @"ok", nil]);
        return;
    }
    if ([svc isEqualToString:@"print_html"]) {
        NSString *html = jStr(msg, @"html");
        NSString *title = jStr(msg, @"title");
        [self presentPrintForHTML:html title:[title length] ? title : appName replyToWorker:YES];
        return;
    }
    if ([svc isEqualToString:@"play_audio"]) {
        NSString *rel = jStr(msg, @"rel_path");
        NSString *abs = resolveSafeAppFile(appDir, rel);
        BOOL ok = abs && [audioEngine playFile:abs fromSeconds:0.0 view:nil];
        sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
            @"service_reply", @"op",
            [NSNumber numberWithBool:ok], @"ok", nil]);
        return;
    }
    if ([svc isEqualToString:@"stop_audio"]) {
        [audioEngine stop];
        sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
            @"service_reply", @"op",
            [NSNumber numberWithBool:YES], @"ok", nil]);
        return;
    }
    NSMutableDictionary *reply = [self runHostServicePayload:msg];
    if ([svc isEqualToString:@"schedule_reminder"] && jBool(reply, @"needs_consent", NO)) {
        [self clearBusyIndicator];
        if (getenv("LUMEN_USERAPP_DUMP_STATE") && *getenv("LUMEN_USERAPP_DUMP_STATE") && [queuedPanelPaths count]) {
            NSString *head = [queuedPanelPaths objectAtIndex:0];
            if ([head isKindOfClass:[NSString class]] && [head hasPrefix:@"reminder_consent:"]) {
                BOOL allow = [head isEqualToString:@"reminder_consent:yes"];
                [queuedPanelPaths removeObjectAtIndex:0];
                if (allow) {
                    [self runHostServicePayload:[NSDictionary dictionaryWithObject:@"grant_reminders" forKey:@"service"]];
                    reply = [self runHostServicePayload:msg];
                }
                [reply setObject:@"service_reply" forKey:@"op"];
                sendJSONOnFD(workerFD, reply);
                return;
            }
        }
        [pendingReminderReq release];
        pendingReminderReq = [msg copy];
        CGFloat headerH = LMHeaderClass() ? (CGFloat)LMSizeHeader : 0.0;
        LMReview *sheet = [LMReview presentIn:window
                                       header:headerH
                                        title:[NSString stringWithFormat:@"Allow “%@” to send reminders while closed?", appName]
                                  explanation:@"Scheduled alerts will appear in Notifications even when this app is not open. No app code runs until you click Open."
                                      confirm:@"Allow Reminders"
                                       target:self
                                       action:@selector(reminderConsentDone:)];
        [sheet setConstructive:YES];
        return;
    }
    [reply setObject:@"service_reply" forKey:@"op"];
    sendJSONOnFD(workerFD, reply);
}

// ============================================================================
// Actions & Keyed View Tree Building / Reconciliation
// ============================================================================

- (void)setStateKey:(NSString *)key value:(id)value {
    if ([key length] && value) {
        if (![[state objectForKey:key] isEqual:value]) contentRevision++;
        [state setObject:value forKey:key];
    }
}

- (id)formValueForField:(NSDictionary *)f inForm:(LMForm *)form {
    NSString *fk = jStr(f, @"key");
    NSString *kind = jStr(f, @"kind");
    if ([kind isEqualToString:@"choice"]) {
        NSControl *ctrl = [form controlForKey:fk];
        if ([ctrl isKindOfClass:[LMChoice class]]) {
            id rawOpts = resolveRawValue([f objectForKey:@"options"], state);
            NSArray *opts = [rawOpts isKindOfClass:[NSArray class]] ? rawOpts : [NSArray array];
            NSInteger idx = [(LMChoice *)ctrl indexOfSelectedItem];
            if (idx >= 0 && idx < (NSInteger)[opts count]) return optionValue([opts objectAtIndex:(NSUInteger)idx]);
            return [(LMChoice *)ctrl titleOfSelectedItem] ?: @"";
        }
    } else if ([kind isEqualToString:@"switch"]) {
        NSControl *ctrl = [form controlForKey:fk];
        if ([ctrl isKindOfClass:[NSButton class]]) {
            return [NSNumber numberWithBool:([(NSButton *)ctrl state] == NSOnState)];
        }
    } else if ([kind isEqualToString:@"date"]) {
        NSControl *ctrl = [form controlForKey:fk];
        if ([ctrl isKindOfClass:[LMAppDateControl class]]) {
            return [(LMAppDateControl *)ctrl isoDateString] ?: @"";
        }
    }
    return [form stringForKey:fk] ?: @"";
}

- (void)flushFormFieldsToState {
    for (NSString *nid in viewsByID) {
        id v = [viewsByID objectForKey:nid];
        if (![v isKindOfClass:[LMForm class]]) continue;
        NSDictionary *spec = [nodeSpecsByID objectForKey:nid];
        for (NSDictionary *f in jArr(spec, @"fields")) {
            NSString *fk = jStr(f, @"key");
            if ([fk length]) [state setObject:[self formValueForField:f inForm:(LMForm *)v] forKey:fk];
        }
    }
}

- (void)dispatchActionNamed:(NSString *)action args:(NSDictionary *)args {
    [self dispatchActionNamed:action args:args origin:@"desktop" clientID:nil statePatch:nil];
}

- (void)dispatchActionNamed:(NSString *)action args:(NSDictionary *)args origin:(NSString *)origin clientID:(NSString *)cid statePatch:(NSDictionary *)lanPatch {
    if (![action length] || shuttingDown) return;
    if (requestPending) {
        if ([pendingEvents count] < 32) {
            NSMutableDictionary *ev = [NSMutableDictionary dictionaryWithObjectsAndKeys:
                action, @"action",
                args ?: [NSDictionary dictionary], @"args",
                origin ?: @"desktop", @"origin", nil];
            if ([cid length]) [ev setObject:cid forKey:@"client_id"];
            if ([lanPatch count]) [ev setObject:lanPatch forKey:@"state_patch"];
            [pendingEvents addObject:ev];
        }
        return;
    }
    if (workerFD < 0) {
        [self spawnWorker];
        if (workerFD < 0) return;
        [self sendWorkerInit:YES];
        if ([pendingEvents count] < 32) {
            NSMutableDictionary *ev = [NSMutableDictionary dictionaryWithObjectsAndKeys:
                action, @"action",
                args ?: [NSDictionary dictionary], @"args",
                origin ?: @"desktop", @"origin", nil];
            if ([cid length]) [ev setObject:cid forKey:@"client_id"];
            if ([lanPatch count]) [ev setObject:lanPatch forKey:@"state_patch"];
            [pendingEvents addObject:ev];
        }
        return;
    }
    [activeRequestOrigin release]; activeRequestOrigin = [(origin ?: @"desktop") copy];
    [activeRequestClientID release]; activeRequestClientID = [cid length] ? [cid copy] : nil;
    if ([activeRequestOrigin isEqualToString:@"lan"]) {
        if ([lanPatch count]) {
            for (NSString *k in lanPatch) {
                if ([state objectForKey:k] != nil) {
                    [state setObject:[lanPatch objectForKey:k] forKey:k];
                }
            }
        }
    } else {
        [self flushFormFieldsToState];
    }
    NSInteger req = nextReqID++;
    activeReqID = req;
    requestPending = YES;
    NSMutableDictionary *patch = [NSMutableDictionary dictionaryWithDictionary:state];
    NSDictionary *msg = [NSDictionary dictionaryWithObjectsAndKeys:
        @"event", @"op",
        [NSNumber numberWithInteger:req], @"req",
        [NSNumber numberWithInteger:rev], @"rev",
        action, @"action",
        patch, @"state_patch",
        args ?: [NSDictionary dictionary], @"args",
        nil];
    sendJSONOnFD(workerFD, msg);
    [self armActivityDelay];
}

- (void)pumpNextPendingEvent {
    if (shuttingDown || requestPending || ![pendingEvents count]) return;
    NSDictionary *ev = [[[pendingEvents objectAtIndex:0] retain] autorelease];
    [pendingEvents removeObjectAtIndex:0];
    [self dispatchActionNamed:jStr(ev, @"action")
                         args:jDict(ev, @"args")
                       origin:jStr(ev, @"origin")
                     clientID:jStr(ev, @"client_id")
                   statePatch:jDict(ev, @"state_patch")];
}

- (BOOL)revealNode:(NSDictionary *)node targetID:(NSString *)cid changed:(BOOL *)changed {
    if (![node isKindOfClass:[NSDictionary class]] || ![cid length]) return NO;
    NSString *nid = jStr(node, @"id");
    if ([nid isEqualToString:cid]) return YES;
    NSString *ntype = jStr(node, @"type");
    if ([ntype isEqualToString:@"form"]) {
        for (NSDictionary *f in jArr(node, @"fields")) {
            if ([jStr(f, @"key") isEqualToString:cid]) return YES;
        }
        return NO;
    }
    if ([ntype isEqualToString:@"tabs"] || [ntype isEqualToString:@"tab_sidebar"]) {
        NSArray *pages = jArr(node, @"pages");
        for (NSUInteger i = 0; i < [pages count]; i++) {
            NSDictionary *pg = [pages objectAtIndex:i];
            NSString *pid = jStr(pg, @"id");
            BOOL match = [pid isEqualToString:cid] ||
                [self revealNode:jDict(pg, @"view") targetID:cid changed:changed];
            if (match) {
                NSInteger cur = [[activeTabByID objectForKey:nid] integerValue];
                if (cur != (NSInteger)i) {
                    [activeTabByID setObject:[NSNumber numberWithInteger:(NSInteger)i] forKey:nid];
                    id tv = [viewsByID objectForKey:nid];
                    if ([tv isKindOfClass:[NSView class]]) {
                        for (NSView *sub in [(NSView *)tv subviews]) {
                            if ([sub isKindOfClass:[LMSegments class]]) {
                                [(LMSegments *)sub setSelectedIndex:(NSInteger)i];
                                break;
                            }
                        }
                    }
                    NSString *rawBind = jStr(node, @"selected");
                    if (![rawBind length]) rawBind = jStr(node, @"value");
                    if ([rawBind hasPrefix:@"$"] && [rawBind length] > 1) {
                        NSString *bval = [pid length] ? pid : jStr(pg, @"title");
                        [state setObject:bval forKey:[rawBind substringFromIndex:1]];
                    }
                    if (changed) *changed = YES;
                }
                return YES;
            }
        }
        return NO;
    }
    if ([ntype isEqualToString:@"split"]) {
        if ([self revealNode:jDict(node, @"sidebar") targetID:cid changed:changed]) {
            if ([[splitShowDetailByID objectForKey:nid] boolValue]) {
                [splitShowDetailByID setObject:[NSNumber numberWithBool:NO] forKey:nid];
                if (changed) *changed = YES;
            }
            return YES;
        }
        if ([self revealNode:jDict(node, @"detail") targetID:cid changed:changed]) {
            if (![[splitShowDetailByID objectForKey:nid] boolValue]) {
                [splitShowDetailByID setObject:[NSNumber numberWithBool:YES] forKey:nid];
                if (changed) *changed = YES;
            }
            return YES;
        }
        return NO;
    }
    if ([ntype isEqualToString:@"scroll"]) {
        return [self revealNode:jDict(node, @"child") targetID:cid changed:changed];
    }
    for (NSDictionary *ch in jArr(node, @"children")) {
        if ([self revealNode:ch targetID:cid changed:changed]) return YES;
    }
    return NO;
}

- (void)focusControlID:(NSString *)cid {
    if (![cid length]) return;
    BOOL changed = NO;
    [self revealNode:jDict(manifest, @"root") targetID:cid changed:&changed];
    if (changed) [self layoutChrome];

    NSView *target = [viewsByID objectForKey:cid];
    if (!target) {
        for (NSString *nid in viewsByID) {
            id cand = [viewsByID objectForKey:nid];
            if ([cand isKindOfClass:[LMForm class]]) {
                NSControl *ctrl = [(LMForm *)cand controlForKey:cid];
                if (ctrl) { target = ctrl; break; }
            }
        }
    }
    if (!target) return;
    // Scroll any ancestor scroll views so the revealed field or tab target is visible.
    NSView *cursor = target;
    while (cursor) {
        NSScrollView *sv = [cursor enclosingScrollView];
        if (!sv) break;
        NSView *doc = [sv documentView];
        if (doc && doc != target) {
            NSRect r = [doc convertRect:[target bounds] fromView:target];
            [doc scrollRectToVisible:NSInsetRect(r, 0, -16)];
        }
        cursor = sv;
    }
    [window makeFirstResponder:target];
}

- (void)performMenuCommand:(NSMenuItem *)item {
    NSString *act = [item representedObject];
    if ([act isKindOfClass:[NSString class]] && [act length]) {
        [self dispatchActionNamed:act args:[NSDictionary dictionary]];
    }
}

- (BOOL)validateMenuItem:(id<NSMenuItem>)item {
    SEL sel = [item action];
    if (sel_isEqual(sel, @selector(performMenuCommand:))) {
        NSString *act = [item representedObject];
        NSDictionary *spec = [menuItemsByAction objectForKey:act];
        if (spec && [spec objectForKey:@"enabled"]) {
            return resolveBool([spec objectForKey:@"enabled"], state, YES);
        }
    }
    return YES;
}

static void collectButtonActionsFromNode(NSDictionary *node, NSMutableArray *out, NSMutableSet *seen) {
    if (![node isKindOfClass:[NSDictionary class]] || [out count] >= 8) return;
    NSString *ntype = jStr(node, @"type");
    if ([ntype isEqualToString:@"button"]) {
        NSString *act = jStr(node, @"action");
        NSString *lbl = jStr(node, @"label");
        if ([act length] && [lbl length] && ![seen containsObject:act]) {
            [seen addObject:act];
            [out addObject:node];
        }
        return;
    }
    if ([ntype isEqualToString:@"split"]) {
        collectButtonActionsFromNode(jDict(node, @"sidebar"), out, seen);
        collectButtonActionsFromNode(jDict(node, @"detail"), out, seen);
    } else if ([ntype isEqualToString:@"tabs"] || [ntype isEqualToString:@"tab_sidebar"]) {
        for (NSDictionary *pg in jArr(node, @"pages")) {
            collectButtonActionsFromNode(jDict(pg, @"view"), out, seen);
        }
    } else if ([ntype isEqualToString:@"scroll"]) {
        collectButtonActionsFromNode(jDict(node, @"child"), out, seen);
    } else {
        for (NSDictionary *ch in jArr(node, @"children")) {
            collectButtonActionsFromNode(ch, out, seen);
        }
    }
}

- (void)buildMenus {
    [menuItemsByAction removeAllObjects];
    NSMenu *mainMenu = [NSApp mainMenu];
    if (!mainMenu) {
        NSString *procName = [[NSProcessInfo processInfo] processName];
        actionsMenu = LMUtilityMenu(procName, @"Actions", YES);
        mainMenu = [NSApp mainMenu];
        [[mainMenu itemAtIndex:0] setTitle:appName];
        NSMenu *appMenu = [[mainMenu itemAtIndex:0] submenu];
        for (NSMenuItem *mi in [appMenu itemArray]) {
            if (sel_isEqual([mi action], @selector(terminate:))) {
                [mi setTitle:[NSString stringWithFormat:@"Quit %@", appName]];
            }
        }
    } else {
        for (NSMenuItem *oldItem in customMenuItems) {
            if ([mainMenu indexOfItem:oldItem] != NSNotFound) {
                [mainMenu removeItem:oldItem];
            }
        }
        [customMenuItems removeAllObjects];
    }

    NSArray *customMenus = jArr(manifest, @"menus");
    NSInteger insertAt = MIN(2, [mainMenu numberOfItems]);
    for (NSDictionary *m in customMenus) {
        NSString *mtitle = jStr(m, @"title");
        if (![mtitle length]) continue;
        NSMenuItem *top = [mainMenu insertItemWithTitle:mtitle action:NULL keyEquivalent:@"" atIndex:insertAt++];
        NSMenu *sub = [[[NSMenu alloc] initWithTitle:mtitle] autorelease];
        for (NSDictionary *it in jArr(m, @"items")) {
            NSString *ititle = jStr(it, @"title");
            NSString *act = jStr(it, @"action");
            NSString *key = jStr(it, @"key");
            if ([key isEqualToString:@"backspace"]) key = @"\b";
            NSMenuItem *mi = [sub addItemWithTitle:ititle action:@selector(performMenuCommand:) keyEquivalent:key];
            [mi setTarget:self];
            [mi setRepresentedObject:act];
            if ([act length]) [menuItemsByAction setObject:it forKey:act];
        }
        [mainMenu setSubmenu:sub forItem:top];
        [customMenuItems addObject:top];
    }

    if (actionsMenu) {
        [actionsMenu removeAllItems];
        if (![customMenus count]) {
            NSMutableArray *btnNodes = [NSMutableArray array];
            NSMutableSet *seen = [NSMutableSet set];
            collectButtonActionsFromNode(jDict(manifest, @"root"), btnNodes, seen);
            if ([btnNodes count]) {
                for (NSDictionary *bn in btnNodes) {
                    NSString *ititle = jStr(bn, @"label");
                    NSString *act = jStr(bn, @"action");
                    NSMenuItem *mi = [actionsMenu addItemWithTitle:ititle action:@selector(performMenuCommand:) keyEquivalent:@""];
                    [mi setTarget:self];
                    [mi setRepresentedObject:act];
                    [menuItemsByAction setObject:bn forKey:act];
                }
                [actionsMenu addItem:[NSMenuItem separatorItem]];
            }
        }
        BOOL customHasPrintKey = NO;
        for (NSDictionary *m in customMenus) {
            for (NSDictionary *it in jArr(m, @"items")) {
                if ([[jStr(it, @"key") lowercaseString] isEqualToString:@"p"]) { customHasPrintKey = YES; break; }
            }
        }
        NSMenuItem *printItem = [actionsMenu addItemWithTitle:@"Print…" action:@selector(printCurrentView:) keyEquivalent:customHasPrintKey ? @"" : @"p"];
        [printItem setTarget:self];
        [actionsMenu addItem:[NSMenuItem separatorItem]];
        NSMenuItem *reloadItem = [actionsMenu addItemWithTitle:@"Reload App" action:@selector(reloadAppFromDisk:) keyEquivalent:@"r"];
        [reloadItem setTarget:self];
        NSMenuItem *pickItem = [actionsMenu addItemWithTitle:@"Pick Element to Edit…" action:@selector(beginPickElement:) keyEquivalent:@"P"];
        [pickItem setKeyEquivalentModifierMask:NSCommandKeyMask | NSShiftKeyMask];
        [pickItem setTarget:self];
        NSMenuItem *editItem = [actionsMenu addItemWithTitle:@"Edit in App Builder" action:@selector(editInAppBuilder:) keyEquivalent:@"E"];
        [editItem setKeyEquivalentModifierMask:NSCommandKeyMask | NSShiftKeyMask];
        [editItem setTarget:self];
        if (!previewSandbox) {
            NSMenuItem *resetItem = [actionsMenu addItemWithTitle:@"Reset to Fresh Data…" action:@selector(resetFreshDataPrompt:) keyEquivalent:@""];
            [resetItem setTarget:self];
        }
        [actionsMenu addItem:[NSMenuItem separatorItem]];
        NSMenuItem *wifiItem = [actionsMenu addItemWithTitle:@"Share on Wi-Fi…" action:@selector(shareOnWifi:) keyEquivalent:@""];
        [wifiItem setTarget:self];
        NSMenuItem *shareItem = [actionsMenu addItemWithTitle:@"Export App File…" action:@selector(shareApp:) keyEquivalent:@""];
        [shareItem setTarget:self];
    }
}

- (NSView *)buildNode:(NSDictionary *)node {
    NSString *nid = jStr(node, @"id");
    NSString *ntype = jStr(node, @"type");
    if ([nid length]) [nodeSpecsByID setObject:node forKey:nid];

    NSView *view = nil;
    if ([ntype isEqualToString:@"stack"] || [ntype isEqualToString:@"toolbar"] || [ntype isEqualToString:@"group"]) {
        LMCardView *cv = [[[LMCardView alloc] initWithFrame:NSZeroRect] autorelease];
        [cv setDrawPlate:[ntype isEqualToString:@"group"]];
        [cv setTitle:jStr(node, @"title")];
        if ([ntype isEqualToString:@"group"]) [cv setTone:resolveValue([node objectForKey:@"tone"], state)];
        for (NSDictionary *ch in jArr(node, @"children")) {
            NSView *sub = [self buildNode:ch];
            if (sub) [cv addSubview:sub];
        }
        view = cv;
    } else if ([ntype isEqualToString:@"scroll"]) {
        LMScrollView *sv = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [sv setHasVerticalScroller:YES];
        NSDictionary *ch = jDict(node, @"child");
        if ([ch count]) {
            NSView *doc = [self buildNode:ch];
            if (doc) [sv setDocumentView:doc];
        }
        view = sv;
    } else if ([ntype isEqualToString:@"split"]) {
        LMAppSplit *sp = [[[LMAppSplit alloc] initWithFrame:NSZeroRect] autorelease];
        NSView *sb = [self buildNode:jDict(node, @"sidebar")];
        NSView *dt = [self buildNode:jDict(node, @"detail")];
        if (sb) [sp addSubview:sb];
        if (dt) [sp addSubview:dt];
        LMBarButton *backBtn = makeBarButton(@"Back", @"Back to list", self, @selector(splitBackPressed:), NSMakeRect(0, 0, 88, 32));
        [backBtn setIcon:LMIconBack];
        [backBtn setHidden:YES];
        [controlNodeByView setObject:nid forKey:[NSValue valueWithNonretainedObject:backBtn]];
        [sp addSubview:backBtn];
        sp->back = backBtn;
        view = sp;
    } else if ([ntype isEqualToString:@"tabs"] || [ntype isEqualToString:@"tab_sidebar"]) {
        LMFlippedView *tv = [[[LMFlippedView alloc] initWithFrame:NSZeroRect] autorelease];
        NSArray *pages = jArr(node, @"pages");
        NSMutableArray *labels = [NSMutableArray array];
        for (NSDictionary *pg in pages) [labels addObject:jStr(pg, @"title")];
        LMSegments *seg = [[[LMSegments alloc] initWithFrame:NSMakeRect(0, 0, 320, 32)
                                                      labels:labels
                                                      target:self
                                                      action:@selector(tabSegmentChanged:)] autorelease];
        [seg setEqualWidths:NO];
        [controlNodeByView setObject:nid forKey:[NSValue valueWithNonretainedObject:seg]];
        [tv addSubview:seg];
        NSInteger activeIdx = [[activeTabByID objectForKey:nid] integerValue];
        if (activeIdx < 0 || activeIdx >= (NSInteger)[pages count]) activeIdx = 0;
        [seg setSelectedIndex:activeIdx];
        for (NSUInteger i = 0; i < [pages count]; i++) {
            NSDictionary *pg = [pages objectAtIndex:i];
            NSView *pv = [self buildNode:jDict(pg, @"view")];
            if (pv) {
                [pv setHidden:((NSInteger)i != activeIdx)];
                [tv addSubview:pv];
            }
        }
        view = tv;
    } else if ([ntype isEqualToString:@"form"]) {
        LMForm *form = [[[LMForm alloc] initWithFrame:NSMakeRect(0, 0, 320, 360)
                                                title:jStr(node, @"title")
                                               action:[jStr(node, @"submit_label") length] ? jStr(node, @"submit_label") : @"Submit"
                                        resultExample:@""
                                             delegate:self] autorelease];
        for (NSDictionary *f in jArr(node, @"fields")) {
            NSString *fk = jStr(f, @"key");
            if (![fk length] || [form controlForKey:fk]) continue;
            NSString *lbl = jStr(f, @"label");
            NSString *kind = jStr(f, @"kind");
            NSString *help = jStr(f, @"help");
            if ([kind isEqualToString:@"choice"]) {
                LMChoice *ch = [[[LMChoice alloc] initWithFrame:NSMakeRect(0, 0, 180, 32)] autorelease];
                [ch setTarget:self];
                [ch setAction:@selector(formFieldControlChanged:)];
                id rawOpts = resolveRawValue([f objectForKey:@"options"], state);
                NSArray *opts = [rawOpts isKindOfClass:[NSArray class]] ? rawOpts : [NSArray array];
                [ch addItemsWithTitles:optionLabels(opts)];
                NSString *val = safeStateString([state objectForKey:fk]);
                NSInteger idx = optionIndexForValue(opts, val);
                if (idx != NSNotFound) [ch selectItemAtIndex:idx];
                [form addControl:fk label:lbl control:ch help:help];
                [formFieldByControl setObject:[NSDictionary dictionaryWithObjectsAndKeys:nid, @"node_id", f, @"field", nil]
                                       forKey:[NSValue valueWithNonretainedObject:ch]];
            } else if ([kind isEqualToString:@"switch"]) {
                NSButton *sw = [[[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 180, 32)] autorelease];
                [sw setButtonType:NSSwitchButton];
                [sw setTitle:lbl];
                [sw setState:resolveBool([state objectForKey:fk], state, NO) ? NSOnState : NSOffState];
                [sw setTarget:self];
                [sw setAction:@selector(formFieldControlChanged:)];
                [form addControl:fk label:lbl control:sw help:help];
                [formFieldByControl setObject:[NSDictionary dictionaryWithObjectsAndKeys:nid, @"node_id", f, @"field", nil]
                                       forKey:[NSValue valueWithNonretainedObject:sw]];
            } else if ([kind isEqualToString:@"date"]) {
                LMAppDateControl *dc = [[[LMAppDateControl alloc] initWithFrame:NSMakeRect(0, 0, 180, 32)] autorelease];
                [dc setFieldLabel:lbl];
                [dc setStringValue:safeStateString([state objectForKey:fk])];
                [dc setTarget:self];
                [dc setAction:@selector(formFieldControlChanged:)];
                [form addControl:fk label:lbl control:dc help:help];
                [formFieldByControl setObject:[NSDictionary dictionaryWithObjectsAndKeys:nid, @"node_id", f, @"field", nil]
                                       forKey:[NSValue valueWithNonretainedObject:dc]];
            } else {
                NSString *rem = jStr(f, @"remedy");
                if (![rem length]) {
                    rem = [lbl length] ? [NSString stringWithFormat:@"Enter %@.", [lbl lowercaseString]] : @"Enter a value.";
                }
                NSString *val = safeStateString([state objectForKey:fk]);
                if (jBool(f, @"secret", NO)) {
                    [form addSecureField:fk label:lbl help:help remedy:rem];
                } else {
                    [form addField:fk
                             label:lbl
                          required:jBool(f, @"required", NO)
                             value:val
                              help:help
                            remedy:rem];
                }
            }
        }
        for (NSArray *pair in jArr(node, @"pairs")) {
            if ([pair count] == 2) {
                [form pairField:[pair objectAtIndex:0] withField:[pair objectAtIndex:1]];
            }
        }
        view = form;
    } else if ([ntype isEqualToString:@"button"]) {
        BOOL large = [jStr(node, @"size") isEqualToString:@"large"];
        LMBarButton *btn = makeBarButton(jStr(node, @"label"), jStr(node, @"label"), self, @selector(buttonPressed:), NSMakeRect(0, 0, large ? 132 : 96, large ? 52 : 32));
        if (large) [btn setFont:LMFontWeight(16, 600)];
        NSString *role = jStr(node, @"role");
        if ([role isEqualToString:@"primary"]) [btn setPrimary:YES];
        else if ([role isEqualToString:@"outlined"]) [btn setOutlined:YES];
        else if ([role isEqualToString:@"tonal"]) [btn setTonal:YES];
        if (jBool(node, @"destructive", NO)) [btn setDestructive:YES];
        if ([jStr(node, @"icon") length]) [btn setIcon:lmIconEnum(jStr(node, @"icon"))];
        [controlNodeByView setObject:nid forKey:[NSValue valueWithNonretainedObject:btn]];
        view = btn;
    } else if ([ntype isEqualToString:@"choice"]) {
        LMChoice *ch = [[[LMChoice alloc] initWithFrame:NSMakeRect(0, 0, 160, 32)] autorelease];
        [ch setTarget:self];
        [ch setAction:@selector(choiceChanged:)];
        [controlNodeByView setObject:nid forKey:[NSValue valueWithNonretainedObject:ch]];
        view = ch;
    } else if ([ntype isEqualToString:@"segments"]) {
        LMSegments *seg = [[[LMSegments alloc] initWithFrame:NSMakeRect(0, 0, 260, 32)
                                                      labels:optionLabels(jArr(node, @"options"))
                                                      target:self
                                                      action:@selector(segmentsChanged:)] autorelease];
        [seg setEqualWidths:NO];
        [controlNodeByView setObject:nid forKey:[NSValue valueWithNonretainedObject:seg]];
        view = seg;
    } else if ([ntype isEqualToString:@"search"] || [ntype isEqualToString:@"field"]) {
        BOOL secret = [ntype isEqualToString:@"field"] && jBool(node, @"secret", NO);
        NSTextField *tf = secret
            ? [[[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 0, 180, 32)] autorelease]
            : [[[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 180, 32)] autorelease];
        [[tf cell] setPlaceholderString:jStr(node, @"placeholder")];
        [tf setDelegate:self];
        [controlNodeByView setObject:nid forKey:[NSValue valueWithNonretainedObject:tf]];
        view = tf;
    } else if ([ntype isEqualToString:@"switch"]) {
        NSButton *sw = [[[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 180, 32)] autorelease];
        [sw setButtonType:NSSwitchButton];
        [sw setTitle:jStr(node, @"label")];
        [sw setTarget:self];
        [sw setAction:@selector(switchChanged:)];
        [controlNodeByView setObject:nid forKey:[NSValue valueWithNonretainedObject:sw]];
        view = sw;
    } else if ([ntype isEqualToString:@"text"]) {
        NSTextField *lbl = [[[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 200, 22)] autorelease];
        [lbl setEditable:NO];
        [lbl setSelectable:YES];
        [lbl setBezeled:NO];
        [lbl setDrawsBackground:NO];
        [[lbl cell] setDrawsBackground:NO];
        [lbl setBackgroundColor:[NSColor clearColor]];
        [lbl setFont:lmRoleFont(jStr(node, @"role"))];
        [lbl setTextColor:lmToneColor(jStr(node, @"tone"))];
        view = lbl;
    } else if ([ntype isEqualToString:@"stat"]) {
        view = [[[LMAppStatView alloc] initWithFrame:NSMakeRect(0, 0, 140, 68)] autorelease];
    } else if ([ntype isEqualToString:@"progress"]) {
        view = [[[LMAppProgressView alloc] initWithFrame:NSMakeRect(0, 0, 260, 52)] autorelease];
    } else if ([ntype isEqualToString:@"chart"]) {
        view = [[[LMAppChartView alloc] initWithFrame:NSMakeRect(0, 0, 300, 160)] autorelease];
    } else if ([ntype isEqualToString:@"image"]) {
        LMAppImageView *iv = [[[LMAppImageView alloc] initWithFrame:NSMakeRect(0, 0, 240, (CGFloat)jDouble(node, @"height", 148))] autorelease];
        [iv setAppDir:appDir];
        [iv setLabel:jStr(node, @"label")];
        [iv setPlaceholder:jStr(node, @"placeholder")];
        [iv setFitMode:[jStr(node, @"fit") length] ? jStr(node, @"fit") : @"contain"];
        [iv setFillMode:jBool(node, @"fill", NO)];
        view = iv;
    } else if ([ntype isEqualToString:@"card_grid"]) {
        NSString *layout = [jStr(node, @"layout") length] ? jStr(node, @"layout") : @"grid";
        LMAppCardGridView *cg = [[[LMAppCardGridView alloc] initWithFrame:NSMakeRect(0, 0, 360, 280)] autorelease];
        [cg setAppOwner:self];
        [cg setAppDir:appDir];
        [cg setNodeID:nid];
        [cg setGridLabel:jStr(node, @"label")];
        [cg setLayoutMode:layout];
        id colsObj = [node objectForKey:@"columns"];
        if (colsObj && [colsObj respondsToSelector:@selector(integerValue)] && ![[colsObj description] isEqualToString:@"auto"]) {
            [cg setExplicitColumns:[colsObj integerValue]];
        }
        [cg setClickAction:jStr(node, @"click_action")];
        [cg setSelectAction:jStr(node, @"select_action")];
        [cg setFlipAction:jStr(node, @"flip_action")];
        NSString *rawSel = jStr(node, @"selected");
        if ([rawSel hasPrefix:@"$"] && [rawSel length] > 1) [cg setSelectedBindKey:[rawSel substringFromIndex:1]];
        if ([layout isEqualToString:@"deck"]) {
            view = cg;
        } else {
            LMScrollView *sv = [[[LMScrollView alloc] initWithFrame:NSMakeRect(0, 0, 360, 280)] autorelease];
            [sv setHasVerticalScroller:YES];
            [sv setDocumentView:cg];
            view = sv;
        }
    } else if ([ntype isEqualToString:@"audio"]) {
        BOOL large = [jStr(node, @"size") isEqualToString:@"large"];
        LMAppAudioPlayerView *av = [[[LMAppAudioPlayerView alloc] initWithFrame:NSMakeRect(0, 0, 280, large ? 72 : 54)] autorelease];
        [av setAppDir:appDir];
        [av setLabel:jStr(node, @"label")];
        [av setPlaceholder:jStr(node, @"placeholder")];
        [av setLargeMode:large];
        [av setEngine:audioEngine];
        view = av;
    } else if ([ntype isEqualToString:@"list"]) {
        NSString *lstyle = jStr(node, @"style");
        NSString *rawChk = jStr(node, @"checked");
        BOOL isMulti = ([rawChk length] > 0) || [lstyle isEqualToString:@"chips"];
        if ([lstyle isEqualToString:@"chips"]) {
            LMAppChipFlowView *cf = [[[LMAppChipFlowView alloc] initWithFrame:NSMakeRect(0, 0, 260, 80)] autorelease];
            [cf setAppOwner:self];
            [cf setListLabel:jStr(node, @"label")];
            [cf setChangeAction:[jStr(node, @"change_action") length] ? jStr(node, @"change_action") : jStr(node, @"select_action")];
            [cf setNodeID:nid];
            if ([rawChk hasPrefix:@"$"] && [rawChk length] > 1) [cf setCheckedBindKey:[rawChk substringFromIndex:1]];
            view = cf;
        } else {
            LMAppRowList *rl = [[[LMAppRowList alloc] initWithFrame:NSMakeRect(0, 0, 240, 200)] autorelease];
            [rl setTracksHoveredRow:YES];
            [rl setAppOwner:self];
            [rl setListLabel:jStr(node, @"label")];
            [rl setSelectAction:jStr(node, @"select_action")];
            [rl setActivateAction:jStr(node, @"activate_action")];
            [rl setChangeAction:jStr(node, @"change_action")];
            [rl setMultiSelect:isMulti];
            [rl setNodeID:nid];
            NSString *rawSel = jStr(node, @"selected");
            if ([rawSel hasPrefix:@"$"] && [rawSel length] > 1) [rl setSelectedBindKey:[rawSel substringFromIndex:1]];
            if ([rawChk hasPrefix:@"$"] && [rawChk length] > 1) [rl setCheckedBindKey:[rawChk substringFromIndex:1]];
            view = rl;
        }
    } else if ([ntype isEqualToString:@"table"]) {
        NSScrollView *sv = [[[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 360, 200)] autorelease];
        [sv setHasVerticalScroller:YES];
        [sv setHasHorizontalScroller:YES];
        NSTableView *tv = [[[NSTableView alloc] initWithFrame:NSMakeRect(0, 0, 360, 200)] autorelease];
        [tv setDataSource:self];
        [tv setDelegate:self];
        [tv setUsesAlternatingRowBackgroundColors:NO];
        [tv setRowHeight:28];
        [controlNodeByView setObject:nid forKey:[NSValue valueWithNonretainedObject:tv]];
        [sv setDocumentView:tv];
        view = sv;
    } else if ([ntype isEqualToString:@"reader"]) {
        view = [[[LMReader alloc] initWithFrame:NSMakeRect(0, 0, 480, 320)
                                          title:[jStr(node, @"title") length] ? jStr(node, @"title") : @"Items"
                                  readingSample:@"Reading"] autorelease];
    } else if ([ntype isEqualToString:@"editor"]) {
        LMScrollView *sv = [[[LMScrollView alloc] initWithFrame:NSMakeRect(0, 0, 320, 140)] autorelease];
        [sv setHasVerticalScroller:YES];
        NSTextView *tv = [[[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 320, 140)] autorelease];
        [tv setEditable:YES];
        [tv setRichText:NO];
        [tv setAutoresizingMask:NSViewWidthSizable];
        [tv setFont:jBool(node, @"monospace", NO) ? [NSFont userFixedPitchFontOfSize:13] : LMFontWeight(14, 400)];
        [tv setDelegate:self];
        [controlNodeByView setObject:nid forKey:[NSValue valueWithNonretainedObject:tv]];
        [sv setDocumentView:tv];
        view = sv;
    } else if ([ntype isEqualToString:@"markdown"]) {
        LMScrollView *sv = [[[LMScrollView alloc] initWithFrame:NSMakeRect(0, 0, 360, 240)] autorelease];
        [sv setHasVerticalScroller:YES];
        NSTextView *tv = [[[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 360, 240)] autorelease];
        [tv setEditable:NO];
        [tv setSelectable:YES];
        [tv setAutoresizingMask:NSViewWidthSizable];
        [sv setDocumentView:tv];
        view = sv;
    } else if ([ntype isEqualToString:@"html_preview"]) {
        LMAppHTMLView *hv = [[[LMAppHTMLView alloc] initWithFrame:NSMakeRect(0, 0, 360, 280)] autorelease];
        [hv setAppDir:appDir];
        view = hv;
    } else if ([ntype isEqualToString:@"canvas"]) {
        LMUserCanvasView *cv = [[[LMUserCanvasView alloc] initWithFrame:NSMakeRect(0, 0, 560, 420)] autorelease];
        [cv setAppOwner:self];
        [cv setAppDir:appDir];
        [cv setNodeID:nid];
        [cv setCanvasLabel:jStr(node, @"label")];
        [cv setSelectAction:jStr(node, @"select_action")];
        [cv setMoveAction:jStr(node, @"move_action")];
        [cv setClickAction:jStr(node, @"click_action")];
        [cv setDraggableItems:jBool(node, @"draggable", YES)];
        if ([jStr(node, @"background") length]) [cv setBackgroundStyle:jStr(node, @"background")];
        view = cv;
    }
    if (view && [nid length]) [viewsByID setObject:view forKey:nid];
    return view;
}

- (void)reconcileViewTree {
    buildingUI = YES;
    [viewsByID removeAllObjects];
    [nodeSpecsByID removeAllObjects];
    [controlNodeByView removeAllObjects];
    [formFieldByControl removeAllObjects];
    if (rootContainer) {
        [rootContainer removeFromSuperview];
        rootContainer = nil;
    }
    NSDictionary *rootSpec = jDict(manifest, @"root");
    rootContainer = [self buildNode:rootSpec];
    if (rootContainer) {
        [contentHost addSubview:rootContainer positioned:NSWindowBelow relativeTo:statusBar];
    }
    buildingUI = NO;
    [self syncAllViewsFromState];
    [self layoutChrome];
}

- (void)syncAllViewsFromState {
    // A worker can replace the record behind the same detail view. Never
    // put arbitrary app state (including private form values) into history.
    contentRevision++;
    [self applyWindowMood];
    buildingUI = YES;
    NSResponder *fr = [window firstResponder];
    BOOL visibilityChanged = NO;
    for (NSString *nid in nodeSpecsByID) {
        NSDictionary *node = [nodeSpecsByID objectForKey:nid];
        NSString *ntype = jStr(node, @"type");
        id view = [viewsByID objectForKey:nid];
        if (!view) continue;
        if ([node objectForKey:@"visible"]) {
            BOOL vis = nodeIsVisible(node, state);
            if ([(NSView *)view isHidden] != !vis) {
                [(NSView *)view setHidden:!vis];
                visibilityChanged = YES;
            }
        }
        if ([ntype isEqualToString:@"group"]) {
            [(LMCardView *)view setTone:resolveValue([node objectForKey:@"tone"], state)];
        } else if ([ntype isEqualToString:@"button"]) {
            LMBarButton *b = (LMBarButton *)view;
            [b setTitle:resolveValue([node objectForKey:@"label"], state)];
            [b setEnabled:resolveBool([node objectForKey:@"enabled"], state, YES)];
        } else if ([ntype isEqualToString:@"text"]) {
            NSTextField *lbl = (NSTextField *)view;
            [lbl setStringValue:resolveValue([node objectForKey:@"text"], state)];
            if ([node objectForKey:@"tone"]) {
                [lbl setTextColor:lmToneColor(resolveValue([node objectForKey:@"tone"], state))];
            }
        } else if ([ntype isEqualToString:@"stat"]) {
            [(LMAppStatView *)view setLabel:resolveValue([node objectForKey:@"label"], state)
                                      value:resolveValue([node objectForKey:@"value"], state)
                                       tone:resolveValue([node objectForKey:@"tone"], state)];
        } else if ([ntype isEqualToString:@"progress"]) {
            id rawVal = resolveRawValue([node objectForKey:@"value"], state);
            id rawMax = resolveRawValue([node objectForKey:@"max"], state);
            double v = (rawVal && rawVal != [NSNull null] && [rawVal respondsToSelector:@selector(doubleValue)]) ? [rawVal doubleValue] : 0.0;
            double mx = (rawMax && rawMax != [NSNull null] && [rawMax respondsToSelector:@selector(doubleValue)]) ? [rawMax doubleValue] : 0.0;
            double frac = (mx > 0.0) ? (v / mx) : (v > 1.0 ? v / 100.0 : v);
            [(LMAppProgressView *)view setLabel:resolveValue([node objectForKey:@"label"], state)
                                       fraction:frac
                                         detail:resolveValue([node objectForKey:@"detail"], state)
                                           tone:resolveValue([node objectForKey:@"tone"], state)];
        } else if ([ntype isEqualToString:@"chart"]) {
            id rawVals = resolveRawValue([node objectForKey:@"values"], state);
            [(LMAppChartView *)view setLabel:resolveValue([node objectForKey:@"label"], state)
                                        unit:jStr(node, @"unit")
                                       style:jStr(node, @"style")
                                      values:[rawVals isKindOfClass:[NSArray class]] ? rawVals : [NSArray array]];
        } else if ([ntype isEqualToString:@"image"]) {
            id rawSrc = [node objectForKey:@"src"] ?: ([node objectForKey:@"value"] ?: [node objectForKey:@"path"]);
            NSString *src = resolveValue(rawSrc, state);
            [(LMAppImageView *)view setImageSrc:src];
            if ([node objectForKey:@"caption"]) {
                [(LMAppImageView *)view setCaptionText:resolveValue([node objectForKey:@"caption"], state)];
            }
        } else if ([ntype isEqualToString:@"card_grid"]) {
            LMAppCardGridView *cg = [view isKindOfClass:[NSScrollView class]]
                ? (LMAppCardGridView *)[(NSScrollView *)view documentView]
                : (LMAppCardGridView *)view;
            id rawItems = resolveRawValue([node objectForKey:@"items"], state);
            NSString *sel = resolveValue([node objectForKey:@"selected"], state);
            [cg updateItems:[rawItems isKindOfClass:[NSArray class]] ? rawItems : [NSArray array] selected:sel];
        } else if ([ntype isEqualToString:@"audio"]) {
            id rawSrc = [node objectForKey:@"src"] ?: ([node objectForKey:@"value"] ?: [node objectForKey:@"path"]);
            NSString *src = resolveValue(rawSrc, state);
            [(LMAppAudioPlayerView *)view setAudioSrc:src];
        } else if ([ntype isEqualToString:@"list"]) {
            id rawItems = resolveRawValue([node objectForKey:@"items"], state);
            id rawChk = resolveRawValue([node objectForKey:@"checked"], state);
            NSArray *itemsArr = [rawItems isKindOfClass:[NSArray class]] ? rawItems : [NSArray array];
            NSArray *chkArr = [rawChk isKindOfClass:[NSArray class]] ? rawChk : [NSArray array];
            if ([view isKindOfClass:[LMAppChipFlowView class]]) {
                [(LMAppChipFlowView *)view updateItems:itemsArr checked:chkArr];
                visibilityChanged = YES;
            } else {
                NSString *sel = resolveValue([node objectForKey:@"selected"], state);
                [(LMAppRowList *)view updateItems:itemsArr selected:sel checked:chkArr];
            }
        } else if ([ntype isEqualToString:@"table"]) {
            NSTableView *tv = (NSTableView *)[(NSScrollView *)view documentView];
            id rawCols = resolveRawValue([node objectForKey:@"columns"], state);
            id rawRows = resolveRawValue([node objectForKey:@"rows"], state);
            NSArray *cols = [rawCols isKindOfClass:[NSArray class]] ? rawCols : [NSArray array];
            NSArray *rows = [rawRows isKindOfClass:[NSArray class]] ? rawRows : [NSArray array];
            [tableColsByID setObject:cols forKey:nid];
            [tableDataByID setObject:rows forKey:nid];
            if ((NSInteger)[[tv tableColumns] count] != (NSInteger)[cols count]) {
                while ([[tv tableColumns] count]) [tv removeTableColumn:[[tv tableColumns] lastObject]];
                for (NSDictionary *c in cols) {
                    NSTableColumn *tc = [[[NSTableColumn alloc] initWithIdentifier:jStr(c, @"key")] autorelease];
                    [[tc headerCell] setStringValue:jStr(c, @"label")];
                    [tc setWidth:120];
                    [tv addTableColumn:tc];
                }
            } else {
                for (NSUInteger i = 0; i < [cols count]; i++) {
                    NSTableColumn *tc = [[tv tableColumns] objectAtIndex:i];
                    NSDictionary *c = [cols objectAtIndex:i];
                    [tc setIdentifier:jStr(c, @"key")];
                    [[tc headerCell] setStringValue:jStr(c, @"label")];
                }
            }
            [tv reloadData];
            CGFloat tavail = NSWidth([(NSScrollView *)view frame]) - 18.0;
            if (tavail > 120.0) [self layoutTableColumns:tv availableWidth:tavail];
            NSString *sel = resolveValue([node objectForKey:@"selected"], state);
            if ([sel length]) {
                for (NSUInteger r = 0; r < [rows count]; r++) {
                    if ([rowKeyForEntry([rows objectAtIndex:r], r) isEqualToString:sel]) {
                        [tv selectRowIndexes:[NSIndexSet indexSetWithIndex:r] byExtendingSelection:NO];
                        break;
                    }
                }
            }
        } else if ([ntype isEqualToString:@"reader"]) {
            LMReader *reader = (LMReader *)view;
            id rawArts = resolveRawValue([node objectForKey:@"articles"], state);
            NSMutableArray *arts = [NSMutableArray array];
            if ([rawArts isKindOfClass:[NSArray class]]) {
                for (NSDictionary *a in rawArts) {
                    [arts addObject:[LMArticle articleWithKey:jStr(a, @"key") title:jStr(a, @"title") body:jStr(a, @"body")]];
                }
            }
            [reader setArticles:arts];
            NSString *sel = resolveValue([node objectForKey:@"selected"], state);
            if ([sel length]) [reader selectKey:sel];
        } else if ([ntype isEqualToString:@"choice"]) {
            LMChoice *ch = (LMChoice *)view;
            id rawOpts = resolveRawValue([node objectForKey:@"options"], state);
            NSArray *opts = [rawOpts isKindOfClass:[NSArray class]] ? rawOpts : [NSArray array];
            [ch removeAllItems];
            [ch addItemsWithTitles:optionLabels(opts)];
            NSString *val = resolveValue([node objectForKey:@"value"], state);
            NSInteger idx = optionIndexForValue(opts, val);
            if (idx != NSNotFound) [ch selectItemAtIndex:idx];
        } else if ([ntype isEqualToString:@"tabs"] || [ntype isEqualToString:@"tab_sidebar"]) {
            NSString *rawBind = jStr(node, @"selected");
            if (![rawBind length]) rawBind = jStr(node, @"value");
            if ([rawBind hasPrefix:@"$"] && [rawBind length] > 1) {
                NSString *wanted = resolveValue(rawBind, state);
                NSArray *pages = jArr(node, @"pages");
                if ([wanted length]) {
                    for (NSUInteger pi = 0; pi < [pages count]; pi++) {
                        NSDictionary *pg = [pages objectAtIndex:pi];
                        if ([jStr(pg, @"id") isEqualToString:wanted] || [jStr(pg, @"title") isEqualToString:wanted]) {
                            [activeTabByID setObject:[NSNumber numberWithInteger:(NSInteger)pi] forKey:nid];
                            for (NSView *sv in [(NSView *)view subviews]) {
                                if ([sv isKindOfClass:[LMSegments class]]) {
                                    [(LMSegments *)sv setSelectedIndex:(NSInteger)pi];
                                    break;
                                }
                            }
                            break;
                        }
                    }
                }
            }
        } else if ([ntype isEqualToString:@"segments"]) {
            LMSegments *seg = (LMSegments *)view;
            id rawOpts = resolveRawValue([node objectForKey:@"options"], state);
            NSArray *opts = [rawOpts isKindOfClass:[NSArray class]] ? rawOpts : [NSArray array];
            NSString *val = resolveValue([node objectForKey:@"value"], state);
            NSInteger idx = optionIndexForValue(opts, val);
            if (idx != NSNotFound) [seg setSelectedIndex:idx];
        } else if ([ntype isEqualToString:@"search"] || [ntype isEqualToString:@"field"]) {
            NSTextField *tf = (NSTextField *)view;
            BOOL active = (fr == [window fieldEditor:NO forObject:tf] || fr == tf);
            if (!active) {
                NSString *v = resolveValue([node objectForKey:@"value"], state);
                if (![[tf stringValue] isEqualToString:v]) [tf setStringValue:v];
            }
        } else if ([ntype isEqualToString:@"switch"]) {
            [(NSButton *)view setState:resolveBool([node objectForKey:@"checked"], state, NO) ? NSOnState : NSOffState];
        } else if ([ntype isEqualToString:@"form"]) {
            LMForm *form = (LMForm *)view;
            for (NSDictionary *f in jArr(node, @"fields")) {
                NSString *fk = jStr(f, @"key");
                NSString *kind = jStr(f, @"kind");
                if ([kind isEqualToString:@"choice"]) {
                    NSControl *ctrl = [form controlForKey:fk];
                    if ([ctrl isKindOfClass:[LMChoice class]]) {
                        LMChoice *ch = (LMChoice *)ctrl;
                        id rawOpts = resolveRawValue([f objectForKey:@"options"], state);
                        NSArray *opts = [rawOpts isKindOfClass:[NSArray class]] ? rawOpts : [NSArray array];
                        [ch removeAllItems];
                        [ch addItemsWithTitles:optionLabels(opts)];
                        NSString *val = safeStateString([state objectForKey:fk]);
                        NSInteger idx = optionIndexForValue(opts, val);
                        if (idx != NSNotFound) [ch selectItemAtIndex:idx];
                    }
                } else if ([kind isEqualToString:@"switch"]) {
                    NSControl *ctrl = [form controlForKey:fk];
                    if ([ctrl isKindOfClass:[NSButton class]]) {
                        [(NSButton *)ctrl setState:resolveBool([state objectForKey:fk], state, NO) ? NSOnState : NSOffState];
                    }
                } else if ([kind isEqualToString:@"date"]) {
                    NSControl *ctrl = [form controlForKey:fk];
                    if ([ctrl isKindOfClass:[LMAppDateControl class]]) {
                        NSTextField *tf = [(LMAppDateControl *)ctrl textField];
                        BOOL active = (fr == [window fieldEditor:NO forObject:tf] || fr == tf);
                        if (!active) [(LMAppDateControl *)ctrl setStringValue:safeStateString([state objectForKey:fk])];
                    }
                } else {
                    NSTextField *tf = [form fieldForKey:fk];
                    if (!tf) continue;
                    BOOL active = (fr == [window fieldEditor:NO forObject:tf] || fr == tf);
                    if (!active) {
                        NSString *val = safeStateString([state objectForKey:fk]);
                        if (![[tf stringValue] isEqualToString:val]) [tf setStringValue:val];
                    }
                }
            }
        } else if ([ntype isEqualToString:@"editor"]) {
            NSTextView *tv = (NSTextView *)[(NSScrollView *)view documentView];
            if (fr != tv) {
                NSString *v = resolveValue([node objectForKey:@"value"], state);
                if (![[[tv textStorage] string] isEqualToString:v]) [tv setString:v];
            }
        } else if ([ntype isEqualToString:@"markdown"]) {
            NSTextView *tv = (NSTextView *)[(NSScrollView *)view documentView];
            NSString *md = resolveValue([node objectForKey:@"markdown"], state);
            [[tv textStorage] setAttributedString:renderMarkdown(md)];
        } else if ([ntype isEqualToString:@"html_preview"]) {
            NSString *html = resolveValue([node objectForKey:@"html"], state);
            NSString *url = resolveValue([node objectForKey:@"preview_url"], state);
            [(LMAppHTMLView *)view setHTML:html previewURL:url];
        } else if ([ntype isEqualToString:@"canvas"]) {
            id rawItems = resolveRawValue([node objectForKey:@"items"], state);
            NSString *sel = resolveValue([node objectForKey:@"selected"], state);
            [(LMUserCanvasView *)view updateItems:[rawItems isKindOfClass:[NSArray class]] ? rawItems : [NSArray array] selected:sel];
        }
    }
    buildingUI = NO;
    if (visibilityChanged) [self layoutChrome];
}

static CGFloat measureSegmentsWidth(LMSegments *seg) {
    if (!seg) return 148.0;
    CGFloat minW = [seg minimumSingleLineWidth];
    return MAX(120.0, ceil(minW) + 8.0);
}

static CGFloat measureChoiceWidth(NSDictionary *node, NSDictionary *state) {
    id rawOpts = resolveRawValue([node objectForKey:@"options"], state);
    NSArray *opts = [rawOpts isKindOfClass:[NSArray class]] ? rawOpts : [NSArray array];
    CGFloat best = 96.0;
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFontWeight(13, 500) forKey:NSFontAttributeName];
    for (id opt in opts) {
        NSString *s = optionLabel(opt);
        best = MAX(best, ceil([s sizeWithAttributes:attrs].width));
    }
    return MAX(140.0, MIN(320.0, best + 52.0));
}

static CGFloat measureButtonWidth(NSDictionary *node) {
    NSString *lbl = jStr(node, @"label");
    BOOL large = [jStr(node, @"size") isEqualToString:@"large"];
    CGFloat textW = [lbl length] ? LMStableTextWidth(lbl, large ? 16.0 : 14.0, LMTypeSemiBoldWeight) : 0.0;
    CGFloat pad = [jStr(node, @"icon") length] ? (large ? 64.0 : 54.0) : (large ? 44.0 : 32.0);
    return MAX(large ? 116.0 : 76.0, ceil(textW + pad));
}

- (CGFloat)toolbarItemWidth:(NSDictionary *)c {
    NSString *ct = jStr(c, @"type");
    if ([ct isEqualToString:@"button"]) return measureButtonWidth(c);
    if ([ct isEqualToString:@"segments"]) {
        id v = [viewsByID objectForKey:jStr(c, @"id")];
        if ([v isKindOfClass:[LMSegments class]]) return measureSegmentsWidth((LMSegments *)v);
        return 180.0;
    }
    if ([ct isEqualToString:@"choice"]) return measureChoiceWidth(c, state);
    if ([ct isEqualToString:@"search"]) return 200.0;
    return 148.0;
}

- (CGFloat)toolbarNaturalHeightForNode:(NSDictionary *)node width:(CGFloat)w {
    NSArray *ch = jArr(node, @"children");
    if (![ch count]) return 36.0;
    CGFloat x = 0, y = 4;
    for (NSDictionary *c in ch) {
        CGFloat iw = MIN([self toolbarItemWidth:c], MAX(64.0, w));
        if (x > 0 && x + iw > w) {
            x = 0;
            y += 38.0;
        }
        x += iw + 8.0;
    }
    return y + 36.0;
}

- (void)layoutTableColumns:(NSTableView *)tv availableWidth:(CGFloat)avail {
    NSArray *cols = [tv tableColumns];
    NSUInteger count = [cols count];
    if (!count) return;
    NSDictionary *hdrAttrs = [NSDictionary dictionaryWithObject:LMFontWeight(12, 600) forKey:NSFontAttributeName];
    CGFloat *mins = calloc(count, sizeof(CGFloat));
    CGFloat totalMin = 0.0;
    for (NSUInteger i = 0; i < count; i++) {
        NSTableColumn *tc = [cols objectAtIndex:i];
        NSString *title = [[tc headerCell] stringValue] ?: @"";
        CGFloat w = MAX(88.0, ceil([title sizeWithAttributes:hdrAttrs].width) + 28.0);
        mins[i] = w;
        totalMin += w;
    }
    if (totalMin <= avail && totalMin > 0.0) {
        CGFloat extra = avail - totalMin;
        for (NSUInteger i = 0; i < count; i++) {
            NSTableColumn *tc = [cols objectAtIndex:i];
            CGFloat share = floor(extra * (mins[i] / totalMin));
            [tc setWidth:mins[i] + share];
        }
        [tv sizeLastColumnToFit];
    } else {
        for (NSUInteger i = 0; i < count; i++) {
            NSTableColumn *tc = [cols objectAtIndex:i];
            [tc setWidth:mins[i]];
        }
        NSRect tf = [tv frame];
        [tv setFrame:NSMakeRect(NSMinX(tf), NSMinY(tf), totalMin, NSHeight(tf))];
    }
    free(mins);
}

- (CGFloat)formPreferredHeight:(NSDictionary *)node unbounded:(BOOL)unbounded {
    NSUInteger fields = [jArr(node, @"fields") count];
    NSUInteger pairs = [jArr(node, @"pairs") count];
    NSUInteger rows = fields > pairs ? (fields - pairs) : 1;
    CGFloat h = MAX(172.0, 112.0 + (CGFloat)rows * 74.0);
    return unbounded ? h : MIN(460.0, h);
}

- (CGFloat)measuredFormHeightForNode:(NSDictionary *)node width:(CGFloat)w {
    id v = [viewsByID objectForKey:jStr(node, @"id")];
    if ([v isKindOfClass:[LMForm class]]) {
        CGFloat ch = [(LMForm *)v contentHeightForWidth:MAX(180.0, w)];
        if (ch > 0.0) return ceil(ch) + 6.0;
    }
    return [self formPreferredHeight:node unbounded:YES];
}

- (CGFloat)naturalHeightForNode:(NSDictionary *)node width:(CGFloat)w {
    if (!nodeIsVisible(node, state)) return 0.0;
    NSString *ntype = jStr(node, @"type");
    if ([ntype isEqualToString:@"toolbar"]) return [self toolbarNaturalHeightForNode:node width:w];
    if ([ntype isEqualToString:@"button"]) return [jStr(node, @"size") isEqualToString:@"large"] ? 52.0 : 34.0;
    if ([ntype isEqualToString:@"segments"] || [ntype isEqualToString:@"search"] ||
        [ntype isEqualToString:@"field"] || [ntype isEqualToString:@"choice"] ||
        [ntype isEqualToString:@"switch"]) return 34.0;
    if ([ntype isEqualToString:@"text"]) {
        NSString *role = jStr(node, @"role");
        if ([role isEqualToString:@"display"]) return ceil(50.0 * gAppTextScale);
        if ([role isEqualToString:@"title"]) return ceil(36.0 * gAppTextScale);
        if ([role isEqualToString:@"heading"]) return ceil(28.0 * gAppTextScale);
        return ceil(24.0 * gAppTextScale);
    }
    if ([ntype isEqualToString:@"stat"]) return 68.0;
    if ([ntype isEqualToString:@"progress"]) return 54.0;
    if ([ntype isEqualToString:@"chart"]) return 160.0;
    if ([ntype isEqualToString:@"image"]) return MAX(64.0, MIN(900.0, (CGFloat)jDouble(node, @"height", jBool(node, @"fill", NO) ? 360.0 : 148.0)));
    if ([ntype isEqualToString:@"card_grid"]) {
        id v = [viewsByID objectForKey:jStr(node, @"id")];
        LMAppCardGridView *cg = [v isKindOfClass:[NSScrollView class]] ? (LMAppCardGridView *)[(NSScrollView *)v documentView] : (LMAppCardGridView *)v;
        if ([cg isKindOfClass:[LMAppCardGridView class]]) return MAX(220.0, [cg preferredHeightForWidth:MAX(220.0, w - 18.0)]);
        return 300.0;
    }
    if ([ntype isEqualToString:@"audio"]) return [jStr(node, @"size") isEqualToString:@"large"] ? 72.0 : 54.0;
    if ([ntype isEqualToString:@"form"]) return [self measuredFormHeightForNode:node width:w];
    if ([ntype isEqualToString:@"list"] && [jStr(node, @"style") isEqualToString:@"chips"]) {
        id v = [viewsByID objectForKey:jStr(node, @"id")];
        if ([v isKindOfClass:[LMAppChipFlowView class]]) return [(LMAppChipFlowView *)v naturalHeightForWidth:w];
        return 76.0;
    }
    if ([ntype isEqualToString:@"table"] || [ntype isEqualToString:@"list"]) return 190.0;
    if ([ntype isEqualToString:@"editor"]) return 140.0;
    if ([ntype isEqualToString:@"markdown"] || [ntype isEqualToString:@"html_preview"]) return MAX(360.0, (CGFloat)jDouble(node, @"height", 360.0));
    if ([ntype isEqualToString:@"canvas"]) return MAX(240.0, (CGFloat)jDouble(node, @"height", 360.0));
    if ([ntype isEqualToString:@"stack"]) {
        BOOL horiz = [jStr(node, @"axis") isEqualToString:@"horizontal"];
        CGFloat gap = (CGFloat)jDouble(node, @"gap", 12);
        NSArray *ch = jArr(node, @"children");
        NSMutableArray *visCh = [NSMutableArray array];
        for (NSDictionary *c in ch) if (nodeIsVisible(c, state)) [visCh addObject:c];
        if (![visCh count]) return 0.0;
        if (horiz) {
            CGFloat mx = 34.0;
            for (NSDictionary *c in visCh) mx = MAX(mx, [self naturalHeightForNode:c width:MAX(80.0, w / MAX((NSUInteger)1, [visCh count]))]);
            return mx;
        }
        CGFloat sum = 0;
        for (NSDictionary *c in visCh) sum += [self naturalHeightForNode:c width:w];
        return sum + gap * (CGFloat)([visCh count] - 1);
    }
    if ([ntype isEqualToString:@"group"]) {
        CGFloat topPad = [jStr(node, @"title") length] ? 32.0 : 12.0;
        CGFloat sum = topPad + 12.0;
        NSArray *ch = jArr(node, @"children");
        NSUInteger visCount = 0;
        for (NSDictionary *c in ch) {
            if (!nodeIsVisible(c, state)) continue;
            if (visCount > 0) sum += 10.0;
            sum += [self naturalHeightForNode:c width:MAX(80.0, w - 24.0)];
            visCount++;
        }
        return sum;
    }
    if ([ntype isEqualToString:@"tabs"] || [ntype isEqualToString:@"tab_sidebar"]) {
        NSArray *pages = jArr(node, @"pages");
        NSInteger activeIdx = [[activeTabByID objectForKey:jStr(node, @"id")] integerValue];
        if (activeIdx < 0 || activeIdx >= (NSInteger)[pages count]) activeIdx = 0;
        if ([pages count]) {
            NSDictionary *pSpec = jDict([pages objectAtIndex:(NSUInteger)activeIdx], @"view");
            return 44.0 + [self naturalHeightForNode:pSpec width:w];
        }
        return 120.0;
    }
    return 180.0;
}

- (void)layoutNode:(NSDictionary *)node inRect:(NSRect)rect {
    NSString *nid = jStr(node, @"id");
    NSString *ntype = jStr(node, @"type");
    NSView *view = [viewsByID objectForKey:nid];
    if (!view) return;
    [view setFrame:rect];

    if ([ntype isEqualToString:@"scroll"]) {
        NSDictionary *ch = jDict(node, @"child");
        if ([ch count] && [view isKindOfClass:[NSScrollView class]]) {
            CGFloat docW = MAX(120.0, NSWidth(rect) - 18.0);
            CGFloat natH = [self naturalHeightForNode:ch width:docW];
            [self layoutNode:ch inRect:NSMakeRect(0, 0, docW, MAX(NSHeight(rect), natH))];
        }
    } else if ([ntype isEqualToString:@"stack"]) {
        BOOL horiz = [jStr(node, @"axis") isEqualToString:@"horizontal"];
        CGFloat gap = (CGFloat)jDouble(node, @"gap", 12);
        NSMutableArray *ch = [NSMutableArray array];
        for (NSDictionary *c in jArr(node, @"children")) {
            if (nodeIsVisible(c, state)) [ch addObject:c];
        }
        NSUInteger n = [ch count];
        if (!n) return;
        if (horiz) {
            CGFloat x = 0;
            CGFloat avail = MAX(0, NSWidth(rect) - gap * (n - 1));
            CGFloat fixedTotal = 0;
            NSUInteger flexCount = 0;
            for (NSDictionary *c in ch) {
                NSString *ct = jStr(c, @"type");
                if ([ct isEqualToString:@"button"]) fixedTotal += measureButtonWidth(c);
                else flexCount++;
            }
            CGFloat flexW = flexCount ? MAX(60, (avail - fixedTotal) / flexCount) : 0;
            for (NSDictionary *c in ch) {
                NSString *ct = jStr(c, @"type");
                CGFloat w = [ct isEqualToString:@"button"] ? measureButtonWidth(c) : flexW;
                if ([ct isEqualToString:@"button"]) {
                    CGFloat wantBH = [jStr(c, @"size") isEqualToString:@"large"] ? 52.0 : 34.0;
                    CGFloat bh = MIN(wantBH, NSHeight(rect));
                    CGFloat by = floor((NSHeight(rect) - bh) * 0.5);
                    [self layoutNode:c inRect:NSMakeRect(x, by, w, bh)];
                } else {
                    [self layoutNode:c inRect:NSMakeRect(x, 0, w, NSHeight(rect))];
                }
                x += w + gap;
            }
        } else {
            BOOL insideScroll = ([view enclosingScrollView] != nil);
            CGFloat y = 0;
            CGFloat fixedH = 0;
            NSUInteger flexCount = 0;
            for (NSDictionary *c in ch) {
                NSString *ct = jStr(c, @"type");
                if ([ct isEqualToString:@"toolbar"]) fixedH += [self toolbarNaturalHeightForNode:c width:NSWidth(rect)];
                else if ([ct isEqualToString:@"button"]) fixedH += ([jStr(c, @"size") isEqualToString:@"large"] ? 52.0 : 34.0);
                else if ([ct isEqualToString:@"segments"] || [ct isEqualToString:@"search"] || [ct isEqualToString:@"field"] || [ct isEqualToString:@"choice"] || [ct isEqualToString:@"switch"]) fixedH += 34;
                else if ([ct isEqualToString:@"text"]) fixedH += [self naturalHeightForNode:c width:NSWidth(rect)];
                else if ([ct isEqualToString:@"progress"]) fixedH += 54;
                else if ([ct isEqualToString:@"stat"]) fixedH += 68;
                else if ([ct isEqualToString:@"stack"] && [jStr(c, @"axis") isEqualToString:@"horizontal"]) fixedH += [self naturalHeightForNode:c width:NSWidth(rect)];
                else if ([ct isEqualToString:@"chart"]) fixedH += 160;
                else if ([ct isEqualToString:@"image"] && !jBool(c, @"fill", NO)) fixedH += MAX(64.0, MIN(900.0, (CGFloat)jDouble(c, @"height", 148.0)));
                else if ([ct isEqualToString:@"audio"]) fixedH += ([jStr(c, @"size") isEqualToString:@"large"] ? 72.0 : 54.0);
                else if ([ct isEqualToString:@"group"]) fixedH += [self naturalHeightForNode:c width:NSWidth(rect)];
                else if ([ct isEqualToString:@"list"] && [jStr(c, @"style") isEqualToString:@"chips"]) fixedH += [self naturalHeightForNode:c width:NSWidth(rect)];
                else if ([ct isEqualToString:@"form"] && insideScroll) fixedH += [self measuredFormHeightForNode:c width:NSWidth(rect)];
                else flexCount++;
            }
            CGFloat remain = MAX(0, NSHeight(rect) - gap * (n - 1) - fixedH);
            CGFloat flexH = flexCount ? MAX(100, remain / flexCount) : 0;
            for (NSDictionary *c in ch) {
                NSString *ct = jStr(c, @"type");
                CGFloat h = flexH;
                if ([ct isEqualToString:@"toolbar"]) h = [self toolbarNaturalHeightForNode:c width:NSWidth(rect)];
                else if ([ct isEqualToString:@"button"]) h = ([jStr(c, @"size") isEqualToString:@"large"] ? 52.0 : 34.0);
                else if ([ct isEqualToString:@"segments"] || [ct isEqualToString:@"search"] || [ct isEqualToString:@"field"] || [ct isEqualToString:@"choice"] || [ct isEqualToString:@"switch"]) h = 34;
                else if ([ct isEqualToString:@"text"]) h = [self naturalHeightForNode:c width:NSWidth(rect)];
                else if ([ct isEqualToString:@"progress"]) h = 54;
                else if ([ct isEqualToString:@"stat"]) h = 68;
                else if ([ct isEqualToString:@"stack"] && [jStr(c, @"axis") isEqualToString:@"horizontal"]) h = [self naturalHeightForNode:c width:NSWidth(rect)];
                else if ([ct isEqualToString:@"chart"]) h = 160;
                else if ([ct isEqualToString:@"image"] && !jBool(c, @"fill", NO)) h = MAX(64.0, MIN(900.0, (CGFloat)jDouble(c, @"height", 148.0)));
                else if ([ct isEqualToString:@"audio"]) h = ([jStr(c, @"size") isEqualToString:@"large"] ? 72.0 : 54.0);
                else if ([ct isEqualToString:@"group"]) h = [self naturalHeightForNode:c width:NSWidth(rect)];
                else if ([ct isEqualToString:@"list"] && [jStr(c, @"style") isEqualToString:@"chips"]) h = [self naturalHeightForNode:c width:NSWidth(rect)];
                else if ([ct isEqualToString:@"form"] && insideScroll) h = [self measuredFormHeightForNode:c width:NSWidth(rect)];
                [self layoutNode:c inRect:NSMakeRect(0, y, NSWidth(rect), h)];
                y += h + gap;
            }
        }
    } else if ([ntype isEqualToString:@"toolbar"]) {
        NSArray *ch = jArr(node, @"children");
        CGFloat x = 0, y = 4;
        for (NSDictionary *c in ch) {
            if (!nodeIsVisible(c, state)) continue;
            CGFloat w = MIN([self toolbarItemWidth:c], MAX(64.0, NSWidth(rect)));
            if (x > 0 && x + w > NSWidth(rect)) {
                x = 0; y += 38;
            }
            [self layoutNode:c inRect:NSMakeRect(x, y, w, 32)];
            x += w + 8;
        }
    } else if ([ntype isEqualToString:@"card_grid"]) {
        if ([view isKindOfClass:[NSScrollView class]]) {
            LMAppCardGridView *cg = (LMAppCardGridView *)[(NSScrollView *)view documentView];
            CGFloat docW = MAX(140.0, [(NSScrollView *)view contentSize].width);
            CGFloat natH = MAX(NSHeight(rect), [cg preferredHeightForWidth:docW]);
            [cg setFrame:NSMakeRect(0, 0, docW, natH)];
            [cg setNeedsDisplay:YES];
        } else {
            [view setNeedsDisplay:YES];
        }
    } else if ([ntype isEqualToString:@"table"]) {
        if ([view isKindOfClass:[NSScrollView class]]) {
            NSTableView *tv = (NSTableView *)[(NSScrollView *)view documentView];
            CGFloat avail = MAX(120.0, NSWidth(rect) - 18.0);
            [self layoutTableColumns:tv availableWidth:avail];
        }
    } else if ([ntype isEqualToString:@"form"]) {
        if ([view isKindOfClass:[LMForm class]] && [view enclosingScrollView] != nil) {
            [(LMForm *)view setHasVerticalScroller:NO];
        }
    } else if ([ntype isEqualToString:@"split"]) {
        BOOL compact = NSWidth(rect) < 680.0;
        BOOL showDetail = [[splitShowDetailByID objectForKey:nid] boolValue];
        NSDictionary *sbSpec = jDict(node, @"sidebar");
        NSDictionary *dtSpec = jDict(node, @"detail");
        NSView *sb = [viewsByID objectForKey:jStr(sbSpec, @"id")];
        NSView *dt = [viewsByID objectForKey:jStr(dtSpec, @"id")];
        LMAppSplit *split = (LMAppSplit *)view;
        LMBarButton *backBtn = split->back;
        split->compact = compact;
        if (!compact || showDetail) split->returnRevision = 0;
        if (compact) {
            if (backBtn) [backBtn setHidden:!showDetail];
            if (showDetail) {
                [sb setHidden:YES];
                [dt setHidden:NO];
                if (backBtn) [backBtn setFrame:NSMakeRect(0, 0, 88, 32)];
                [self layoutNode:dtSpec inRect:NSMakeRect(0, 40, NSWidth(rect), MAX(0, NSHeight(rect) - 40))];
            } else {
                [sb setHidden:NO];
                [dt setHidden:YES];
                [self layoutNode:sbSpec inRect:NSMakeRect(0, 0, NSWidth(rect), NSHeight(rect))];
            }
        } else {
            if (backBtn) [backBtn setHidden:YES];
            [sb setHidden:NO];
            [dt setHidden:NO];
            CGFloat sbW = MIN(320, MAX(240, floor(NSWidth(rect) * 0.34)));
            [self layoutNode:sbSpec inRect:NSMakeRect(0, 0, sbW, NSHeight(rect))];
            [self layoutNode:dtSpec inRect:NSMakeRect(sbW + 16, 0, MAX(120, NSWidth(rect) - sbW - 16), NSHeight(rect))];
        }
    } else if ([ntype isEqualToString:@"tabs"] || [ntype isEqualToString:@"tab_sidebar"]) {
        NSArray *pages = jArr(node, @"pages");
        NSInteger activeIdx = [[activeTabByID objectForKey:nid] integerValue];
        if (activeIdx < 0 || activeIdx >= (NSInteger)[pages count]) activeIdx = 0;
        for (NSView *sv in [view subviews]) {
            if ([sv isKindOfClass:[LMSegments class]]) {
                CGFloat sw = MIN(NSWidth(rect), MAX(180.0, measureSegmentsWidth((LMSegments *)sv)));
                [sv setFrame:NSMakeRect(0, 0, sw, 32)];
                break;
            }
        }
        for (NSUInteger i = 0; i < [pages count]; i++) {
            NSDictionary *pSpec = jDict([pages objectAtIndex:i], @"view");
            NSView *pv = [viewsByID objectForKey:jStr(pSpec, @"id")];
            BOOL hidden = ((NSInteger)i != activeIdx);
            [pv setHidden:hidden];
            if (!hidden) {
                [self layoutNode:pSpec inRect:NSMakeRect(0, 44, NSWidth(rect), MAX(0, NSHeight(rect) - 44))];
            }
        }
    } else if ([ntype isEqualToString:@"group"]) {
        NSArray *ch = jArr(node, @"children");
        CGFloat topPad = [jStr(node, @"title") length] ? 32.0 : 12.0;
        CGFloat y = topPad;
        CGFloat innerW = MAX(0, NSWidth(rect) - 24.0);
        for (NSUInteger i = 0; i < [ch count]; i++) {
            NSDictionary *c = [ch objectAtIndex:i];
            if (!nodeIsVisible(c, state)) continue;
            CGFloat chH = [self naturalHeightForNode:c width:innerW];
            [self layoutNode:c inRect:NSMakeRect(12, y, innerW, chH)];
            y += chH + 10.0;
        }
    }
}

- (void)layoutChrome {
    NSRect b = [contentHost bounds];
    BOOL isKiosk = [activeChrome isEqualToString:@"kiosk"];
    BOOL isMinimal = [activeChrome isEqualToString:@"minimal"];
    CGFloat inset = isKiosk ? 8.0 : (isMinimal ? 10.0 : (NSWidth(b) < 420 ? 12.0 : 16.0));
    // Hide LumenHeader in kiosk mode so photo frames / TV displays go edge-to-edge.
    CGFloat headerH = (LMHeaderClass() && !isKiosk) ? (CGFloat)LMSizeHeader : 0.0;
    if (LMHeaderClass()) {
        for (NSView *sub in [contentHost subviews]) {
            if ([sub isKindOfClass:LMHeaderClass()]) [sub setHidden:isKiosk];
        }
    }
    CGFloat topExtra = 0;
    if (lanBar && ![lanBar isHidden]) {
        CGFloat bw = MAX(0, NSWidth(b) - inset * 2);
        [lanBar setFrame:NSMakeRect(inset, headerH + 8, bw, 40)];
        CGFloat stopW = 68.0;
        CGFloat qrW = NSWidth(b) < 420 ? 96.0 : 118.0;
        [lanBarStopBtn setFrame:NSMakeRect(bw - stopW - 8, 4, stopW, 32)];
        [lanBarQRBtn setFrame:NSMakeRect(bw - stopW - qrW - 14, 4, qrW, 32)];
        [lanBarLabel setFrame:NSMakeRect(12, 10, MAX(40.0, bw - stopW - qrW - 34), 20)];
        topExtra = 48.0;
    }
    CGFloat footerH = 0;
    if (![errorBar isHidden]) {
        [errorBar setFrame:NSMakeRect(inset, NSHeight(b) - 52, MAX(0, NSWidth(b) - inset * 2), 44)];
        footerH = 56;
    } else if (![statusBar isHidden]) {
        [statusBar setFrame:NSMakeRect(inset, NSHeight(b) - 48, MAX(0, NSWidth(b) - inset * 2), 40)];
        footerH = 52;
    }
    if (![toastPill isHidden]) {
        CGFloat tw = MIN(NSWidth(b) - 32, 340);
        [toastPill setFrame:NSMakeRect(floor((NSWidth(b) - tw) * 0.5), NSHeight(b) - footerH - 56, tw, 36)];
        [toastLabel setFrame:NSMakeRect(14, 7, tw - 28, 22)];
    }
    if (celebrateOverlay) {
        [celebrateOverlay setFrame:b];
    }
    if (kioskExitBtn) {
        [kioskExitBtn setHidden:!isKiosk];
        if (isKiosk) [kioskExitBtn setFrame:NSMakeRect(MAX(8.0, NSWidth(b) - 138.0), 10.0, 128.0, 32.0)];
    }
    if (rootContainer) {
        CGFloat pickTopPad = pickOverlay ? 40.0 : 0.0;
        CGFloat rootTop = headerH + MAX(topExtra, pickTopPad) + inset;
        NSRect rootR = NSMakeRect(inset, rootTop, MAX(0, NSWidth(b) - inset * 2), MAX(0, NSHeight(b) - rootTop - inset - footerH));
        [self layoutNode:jDict(manifest, @"root") inRect:rootR];
        if (pickOverlay) {
            [pickOverlay setFrame:NSMakeRect(0, headerH, NSWidth(b), MAX(0, NSHeight(b) - headerH))];
            [contentHost setNeedsDisplay:YES];
        }
    }
    if (lanSheet && ![lanSheet isHidden]) {
        [lanSheet setFrame:NSMakeRect(0, headerH, NSWidth(b), MAX(0, NSHeight(b) - headerH))];
        [lanSheet layoutSheet];
    }
}

- (void)applyWindowMood {
    NSDictionary *winSpec = jDict(manifest, @"window");
    NSUserDefaults *defs = [NSUserDefaults standardUserDefaults];
    BOOL themeChanged = NO;

    NSString *appMode = @"system";
    if ([winSpec objectForKey:@"appearance"]) {
        NSString *r = [resolveValue([winSpec objectForKey:@"appearance"], state) lowercaseString];
        if ([r isEqualToString:@"dark"] || [r isEqualToString:@"light"] || [r isEqualToString:@"system"]) appMode = r;
    }
    if (![appMode isEqualToString:activeAppearanceMode ?: @""]) {
        [activeAppearanceMode release]; activeAppearanceMode = [appMode copy];
        if ([appMode isEqualToString:@"dark"]) [defs setObject:@"Dark" forKey:@"LumenApplicationAppearance"];
        else if ([appMode isEqualToString:@"light"]) [defs setObject:@"Light" forKey:@"LumenApplicationAppearance"];
        else [defs removeObjectForKey:@"LumenApplicationAppearance"];
        themeChanged = YES;
    }

    NSString *accHex = @"";
    if ([winSpec objectForKey:@"accent"]) {
        NSString *norm = lmResolveAccentHex(resolveValue([winSpec objectForKey:@"accent"], state));
        if (norm) accHex = norm;
    }
    if (![accHex isEqualToString:activeAccentHex ?: @""]) {
        [activeAccentHex release]; activeAccentHex = [accHex copy];
        if ([accHex length]) [defs setObject:accHex forKey:@"LumenApplicationAccent"];
        else [defs removeObjectForKey:@"LumenApplicationAccent"];
        themeChanged = YES;
    }

    NSNumber *tintVal = nil;
    if ([winSpec objectForKey:@"tinted"] != nil) {
        tintVal = [NSNumber numberWithBool:resolveBool([winSpec objectForKey:@"tinted"], state, NO)];
    }
    BOOL tintSame = (tintVal == nil && activeTinted == nil) || (tintVal != nil && activeTinted != nil && [tintVal boolValue] == [activeTinted boolValue]);
    if (!tintSame) {
        [activeTinted release]; activeTinted = [tintVal retain];
        if (tintVal != nil) [defs setObject:tintVal forKey:@"LumenApplicationTinted"];
        else [defs removeObjectForKey:@"LumenApplicationTinted"];
        themeChanged = YES;
    }

    if (themeChanged) {
        LMAppearanceRefresh();
        if (window) {
            [window setBackgroundColor:LMRawColor(LMPaletteCurrent().windowBg)];
            [contentHost setNeedsDisplay:YES];
        }
    }

    double reqScale = 1.0;
    if ([winSpec objectForKey:@"text_scale"] != nil) {
        id rawScale = resolveRawValue([winSpec objectForKey:@"text_scale"], state);
        if (rawScale && [rawScale respondsToSelector:@selector(doubleValue)]) reqScale = [rawScale doubleValue];
    }
    CGFloat effScale = lmEffectiveTextScale((CGFloat)reqScale);
    if (fabs(effScale - gAppTextScale) > 0.01) {
        gAppTextScale = effScale;
        for (NSString *nid in nodeSpecsByID) {
            NSDictionary *ns = [nodeSpecsByID objectForKey:nid];
            if ([jStr(ns, @"type") isEqualToString:@"text"]) {
                id v = [viewsByID objectForKey:nid];
                if ([v isKindOfClass:[NSTextField class]]) [(NSTextField *)v setFont:lmRoleFont(jStr(ns, @"role"))];
            }
        }
        [self layoutChrome];
    }

    NSString *chrome = @"standard";
    if ([winSpec objectForKey:@"chrome"]) {
        NSString *r = [resolveValue([winSpec objectForKey:@"chrome"], state) lowercaseString];
        if ([r isEqualToString:@"kiosk"] || [r isEqualToString:@"minimal"] || [r isEqualToString:@"standard"]) chrome = r;
    }
    if (![chrome isEqualToString:activeChrome ?: @""]) {
        BOOL wasKiosk = [activeChrome isEqualToString:@"kiosk"];
        [activeChrome release]; activeChrome = [chrome copy];
        BOOL nowKiosk = [chrome isEqualToString:@"kiosk"];
        if (window && wasKiosk != nowKiosk) {
            LMWindowSetFullScreen(window, nowKiosk);
        }
        [self layoutChrome];
    }
}

- (void)exitKioskMode:(id)sender {
    (void)sender;
    if (![activeChrome isEqualToString:@"kiosk"]) return;
    [activeChrome release]; activeChrome = [@"standard" copy];
    if (window) LMWindowSetFullScreen(window, NO);
    [self layoutChrome];
}

- (void)renderPrintThread:(NSDictionary *)job {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *html = [job objectForKey:@"html"];
    NSString *dir = [job objectForKey:@"app_dir"];
    NSData *pdf = lmRunWeasyPrintPDF(html, dir, 612, YES, NO);
    NSMutableDictionary *res = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [job objectForKey:@"title"] ?: @"Document", @"title",
        [job objectForKey:@"reply_worker"] ?: [NSNumber numberWithBool:NO], @"reply_worker",
        nil];
    if (pdf) [res setObject:pdf forKey:@"pdf"];
    [self performSelectorOnMainThread:@selector(finishPrintRender:) withObject:res waitUntilDone:NO];
    [pool drain];
}

- (void)finishPrintRender:(NSDictionary *)res {
    BOOL replyWorker = [[res objectForKey:@"reply_worker"] boolValue];
    NSData *pdf = [res objectForKey:@"pdf"];
    NSString *title = [res objectForKey:@"title"];
    BOOL ok = NO;
    if (pdf && [pdf length]) {
        LMAppPDFPrintSource *src = [[[LMAppPDFPrintSource alloc] initWithPDFData:pdf title:title ?: appName] autorelease];
        NSUInteger pages = [src printPageCountForSettings:nil];
        lastPrintPages = (NSInteger)pages;
        if (pages > 0) {
            [activePrintSource release];
            activePrintSource = [src retain];
            ok = YES;
            if (getenv("LUMEN_USERAPP_DUMP_STATE") && *getenv("LUMEN_USERAPP_DUMP_STATE")) {
                [self writeDumpStateIfRequested];
            } else {
                CGFloat headerH = (LMHeaderClass() && ![activeChrome isEqualToString:@"kiosk"]) ? (CGFloat)LMSizeHeader : 0.0;
                [LMPrintSheet presentIn:window header:headerH source:activePrintSource delegate:self];
            }
        }
    }
    if (!ok) [self showToast:@"Could not format document for printing."];
    if (replyWorker && workerFD >= 0) {
        sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
            @"service_reply", @"op",
            [NSNumber numberWithBool:ok], @"ok", nil]);
    }
}

- (void)presentPrintForHTML:(NSString *)html title:(NSString *)title replyToWorker:(BOOL)replyWorker {
    if (![html length]) {
        if (replyWorker && workerFD >= 0) {
            sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
                @"service_reply", @"op", [NSNumber numberWithBool:NO], @"ok", nil]);
        }
        return;
    }
    NSDictionary *job = [NSDictionary dictionaryWithObjectsAndKeys:
        html, @"html",
        title ?: appName ?: @"Document", @"title",
        appDir ?: @"", @"app_dir",
        [NSNumber numberWithBool:replyWorker], @"reply_worker",
        nil];
    [NSThread detachNewThreadSelector:@selector(renderPrintThread:) toTarget:self withObject:job];
}

- (void)printCurrentHTML:(id)sender {
    (void)sender;
    for (NSString *nid in viewsByID) {
        id v = [viewsByID objectForKey:nid];
        if ([v isKindOfClass:[LMAppHTMLView class]]) {
            NSString *html = [(LMAppHTMLView *)v currentHTML];
            if ([html length]) {
                [self presentPrintForHTML:html title:appName replyToWorker:NO];
                return;
            }
        }
    }
    [self showToast:@"Nothing to print yet."];
}

- (void)printSheetDidFinish:(LMPrintSheet *)sheet outcome:(LMPrintOutcome)outcome
                      jobID:(NSInteger)jobID destination:(NSString *)destinationName pdfPath:(NSString *)savedPath {
    (void)jobID;
    NSString *outStr = @"cancelled";
    BOOL ok = NO;
    if (outcome == LMPrintOutcomeSavedPDF) {
        outStr = @"saved_pdf";
        ok = YES;
        NSString *msg = [savedPath length]
            ? [NSString stringWithFormat:@"Saved PDF: %@", [savedPath lastPathComponent]]
            : @"Saved PDF";
        [LMPrintToast showInWindow:window message:msg actionTitle:nil target:nil action:NULL];
    } else if (outcome == LMPrintOutcomeQueued) {
        outStr = @"printed";
        ok = YES;
        [LMPrintToast showInWindow:window
                           message:[NSString stringWithFormat:@"Sent to %@", [destinationName length] ? destinationName : @"printer"]
                       actionTitle:nil target:nil action:NULL];
    } else if (outcome == LMPrintOutcomeFailed || outcome == LMPrintOutcomeUncertain) {
        outStr = @"failed";
    }
    if (pendingPrintPanel) {
        pendingPrintPanel = NO;
        NSUInteger pageCount = sheet ? [[sheet resolvedPages] count] : 0;
        if (!pageCount && sheet) pageCount = [sheet totalSourcePages];
        sendJSONOnFD(workerFD, [NSDictionary dictionaryWithObjectsAndKeys:
            @"panel_reply", @"op",
            [NSNumber numberWithBool:ok], @"ok",
            outStr, @"outcome",
            destinationName ?: @"", @"destination",
            [NSNumber numberWithUnsignedInteger:pageCount], @"pages", nil]);
    }
}

- (void)windowDidLeaveScreens:(NSNotification *)note {
    if ([note object] == window && celebrateOverlay) {
        [celebrateOverlay stopNow];
    }
}

// ============================================================================
// Control Callbacks
// ============================================================================

- (NSString *)nodeIDForObject:(id)obj {
    if (!obj) return @"";
    return [controlNodeByView objectForKey:[NSValue valueWithNonretainedObject:obj]] ?: @"";
}

- (void)buttonPressed:(id)sender {
    NSString *nid = [self nodeIDForObject:sender];
    NSDictionary *spec = [nodeSpecsByID objectForKey:nid];
    NSString *act = jStr(spec, @"action");
    if ([act length]) [self dispatchActionNamed:act args:[NSDictionary dictionaryWithObject:nid ?: @"" forKey:@"source_id"]];
}

- (void)choiceChanged:(id)sender {
    NSString *nid = [self nodeIDForObject:sender];
    NSDictionary *spec = [nodeSpecsByID objectForKey:nid];
    id rawOpts = resolveRawValue([spec objectForKey:@"options"], state);
    NSArray *opts = [rawOpts isKindOfClass:[NSArray class]] ? rawOpts : [NSArray array];
    NSInteger idx = [(LMChoice *)sender indexOfSelectedItem];
    NSString *val = (idx >= 0 && idx < (NSInteger)[opts count])
        ? optionValue([opts objectAtIndex:(NSUInteger)idx])
        : ([(LMChoice *)sender titleOfSelectedItem] ?: @"");
    NSString *rawBind = jStr(spec, @"value");
    if ([rawBind hasPrefix:@"$"] && [rawBind length] > 1) [state setObject:val forKey:[rawBind substringFromIndex:1]];
    NSString *act = jStr(spec, @"change_action");
    if ([act length]) [self dispatchActionNamed:act args:[NSDictionary dictionaryWithObjectsAndKeys:val, @"value", nid ?: @"", @"source_id", nil]];
}

- (void)segmentsChanged:(id)sender {
    NSString *nid = [self nodeIDForObject:sender];
    NSDictionary *spec = [nodeSpecsByID objectForKey:nid];
    id rawOpts = resolveRawValue([spec objectForKey:@"options"], state);
    NSArray *opts = [rawOpts isKindOfClass:[NSArray class]] ? rawOpts : [NSArray array];
    NSInteger idx = [(LMSegments *)sender selectedIndex];
    NSString *val = (idx >= 0 && idx < (NSInteger)[opts count]) ? optionValue([opts objectAtIndex:(NSUInteger)idx]) : @"";
    NSString *rawBind = jStr(spec, @"value");
    if ([rawBind hasPrefix:@"$"] && [rawBind length] > 1) [state setObject:val forKey:[rawBind substringFromIndex:1]];
    NSString *act = jStr(spec, @"change_action");
    if ([act length]) [self dispatchActionNamed:act args:[NSDictionary dictionaryWithObjectsAndKeys:val, @"value", nid ?: @"", @"source_id", nil]];
}

- (void)tabSegmentChanged:(id)sender {
    NSString *nid = [self nodeIDForObject:sender];
    NSInteger idx = [(LMSegments *)sender selectedIndex];
    [activeTabByID setObject:[NSNumber numberWithInteger:idx] forKey:nid];
    NSDictionary *spec = [nodeSpecsByID objectForKey:nid];
    NSString *rawBind = jStr(spec, @"selected");
    if (![rawBind length]) rawBind = jStr(spec, @"value");
    if ([rawBind hasPrefix:@"$"] && [rawBind length] > 1) {
        NSArray *pages = jArr(spec, @"pages");
        if (idx >= 0 && idx < (NSInteger)[pages count]) {
            NSDictionary *pg = [pages objectAtIndex:(NSUInteger)idx];
            NSString *val = [jStr(pg, @"id") length] ? jStr(pg, @"id") : jStr(pg, @"title");
            [state setObject:val forKey:[rawBind substringFromIndex:1]];
        }
    }
    [self layoutChrome];
}

- (void)splitBackPressed:(id)sender {
    [self showSplitDetail:NO button:sender];
}

- (void)showSplitDetail:(BOOL)detail button:(LMBarButton *)button {
    LMAppSplit *split = (LMAppSplit *)[button superview];
    if (!split->compact || ![window makeFirstResponder:split]) return;
    NSString *nid = [self nodeIDForObject:button];
    split->returnRevision = detail ? 0 : contentRevision;
    [splitShowDetailByID setObject:[NSNumber numberWithBool:detail] forKey:nid];
    [self layoutChrome];
    if (detail) [window makeFirstResponder:button];
    else {
        for (NSView *v in [viewsByID allValues]) {
            if ([v isKindOfClass:[LMAppRowList class]] && [v isDescendantOf:split] &&
                ![v isHiddenOrHasHiddenAncestor] && [window makeFirstResponder:v]) break;
        }
    }
    [self writeDumpStateIfRequested];
}

- (void)switchChanged:(id)sender {
    NSString *nid = [self nodeIDForObject:sender];
    NSDictionary *spec = [nodeSpecsByID objectForKey:nid];
    BOOL on = ([(NSButton *)sender state] == NSOnState);
    NSString *rawBind = jStr(spec, @"checked");
    if ([rawBind hasPrefix:@"$"] && [rawBind length] > 1) {
        [state setObject:[NSNumber numberWithBool:on] forKey:[rawBind substringFromIndex:1]];
    }
    NSString *act = jStr(spec, @"change_action");
    if ([act length]) [self dispatchActionNamed:act args:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:on], @"value", nid ?: @"", @"source_id", nil]];
}

- (void)controlTextDidChange:(NSNotification *)note {
    if (buildingUI) return;
    NSTextField *tf = [note object];
    NSString *nid = [self nodeIDForObject:tf];
    NSDictionary *spec = [nodeSpecsByID objectForKey:nid];
    if (!spec) return;
    NSString *val = [tf stringValue] ?: @"";
    NSString *rawBind = jStr(spec, @"value");
    if ([rawBind hasPrefix:@"$"] && [rawBind length] > 1) {
        [state setObject:val forKey:[rawBind substringFromIndex:1]];
    }
    NSString *act = jStr(spec, @"change_action");
    if ([act length]) [self dispatchActionNamed:act args:[NSDictionary dictionaryWithObjectsAndKeys:val, @"value", nid ?: @"", @"source_id", nil]];
}

- (void)textDidChange:(NSNotification *)note {
    if (buildingUI) return;
    NSTextView *tv = [note object];
    NSString *nid = [self nodeIDForObject:tv];
    NSDictionary *spec = [nodeSpecsByID objectForKey:nid];
    if (!spec) return;
    NSString *val = [[[tv textStorage] string] copy];
    NSString *rawBind = jStr(spec, @"value");
    if ([rawBind hasPrefix:@"$"] && [rawBind length] > 1) {
        [state setObject:val forKey:[rawBind substringFromIndex:1]];
    }
    NSString *act = jStr(spec, @"change_action");
    if ([act length]) [self dispatchActionNamed:act args:[NSDictionary dictionaryWithObjectsAndKeys:val, @"value", nid ?: @"", @"source_id", nil]];
    [val release];
}

- (void)formFieldControlChanged:(id)sender {
    if (buildingUI) return;
    NSDictionary *meta = [formFieldByControl objectForKey:[NSValue valueWithNonretainedObject:sender]];
    if (!meta) return;
    NSString *nid = jStr(meta, @"node_id");
    NSDictionary *f = [meta objectForKey:@"field"];
    NSString *fk = jStr(f, @"key");
    if (![fk length]) return;
    id formView = [viewsByID objectForKey:nid];
    if (![formView isKindOfClass:[LMForm class]]) return;
    id val = [self formValueForField:f inForm:(LMForm *)formView];
    [state setObject:val forKey:fk];
    NSString *act = jStr(f, @"change_action");
    if ([act length]) {
        NSDictionary *args = [NSDictionary dictionaryWithObjectsAndKeys:
            fk, @"key", val, @"value", nid ?: @"", @"source_id", nil];
        [self dispatchActionNamed:act args:args];
    }
}

- (void)submitForm:(LMForm *)form {
    for (NSString *nid in viewsByID) {
        if ([viewsByID objectForKey:nid] == form) {
            NSDictionary *spec = [nodeSpecsByID objectForKey:nid];
            NSMutableDictionary *formArgs = [NSMutableDictionary dictionary];
            for (NSDictionary *f in jArr(spec, @"fields")) {
                NSString *fk = jStr(f, @"key");
                id fv = [self formValueForField:f inForm:form];
                if ([fk length]) {
                    [state setObject:fv forKey:fk];
                    [formArgs setObject:fv forKey:fk];
                }
            }
            NSString *act = jStr(spec, @"action");
            if (![act length]) act = jStr(spec, @"submit_action");
            if ([act length]) [self dispatchActionNamed:act args:formArgs];
            break;
        }
    }
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tv {
    NSString *nid = [self nodeIDForObject:tv];
    return (NSInteger)[[tableDataByID objectForKey:nid] count];
}

- (id)tableView:(NSTableView *)tv objectValueForTableColumn:(NSTableColumn *)col row:(NSInteger)row {
    NSString *nid = [self nodeIDForObject:tv];
    NSArray *rows = [tableDataByID objectForKey:nid];
    if (row < 0 || row >= (NSInteger)[rows count]) return @"";
    return jStr([rows objectAtIndex:(NSUInteger)row], [col identifier]);
}

- (void)tableViewSelectionDidChange:(NSNotification *)note {
    if (buildingUI) return;
    NSTableView *tv = [note object];
    NSString *nid = [self nodeIDForObject:tv];
    NSDictionary *spec = [nodeSpecsByID objectForKey:nid];
    NSArray *rows = [tableDataByID objectForKey:nid];
    NSInteger r = [tv selectedRow];
    NSString *key = (r >= 0 && r < (NSInteger)[rows count]) ? rowKeyForEntry([rows objectAtIndex:(NSUInteger)r], (NSUInteger)r) : @"";
    NSString *rawSel = jStr(spec, @"selected");
    if ([rawSel hasPrefix:@"$"] && [rawSel length] > 1) [self setStateKey:[rawSel substringFromIndex:1] value:key];
    NSString *act = jStr(spec, @"select_action");
    if ([act length]) [self dispatchActionNamed:act args:[NSDictionary dictionaryWithObjectsAndKeys:key, @"key", key, @"id", nid ?: @"", @"source_id", nil]];
}

// ============================================================================
// Application Lifecycle & Chrome Construction
// ============================================================================

- (void)buildChrome {
    NSDictionary *winSpec = jDict(manifest, @"window");
    CGFloat headerH = LMHeaderClass() ? (CGFloat)LMSizeHeader : 0.0;
    CGFloat w = MAX(360, MIN(1440, jDouble(winSpec, @"width", 820)));
    CGFloat h = MAX(280, MIN(960, jDouble(winSpec, @"height", 560))) + headerH;
    NSRect frame = NSMakeRect(0, 0, w, h);
    NSUInteger mask = NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask;
    window = [[LMDocumentWindow alloc] initWithContentRect:frame styleMask:mask backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:previewSandbox ? [NSString stringWithFormat:@"%@ (Sample Preview)", appName] : appName];
    [window setDelegate:self];
    [window setContentMinSize:NSMakeSize(320, 280 + headerH)];
    [[LMLifetime shared] openWindow:window];

    contentHost = [[[LMFlippedView alloc] initWithFrame:frame] autorelease];
    [window setContentView:contentHost];
    if (LMHeaderClass()) [LMHeaderClass() attachTo:contentHost title:previewSandbox ? [NSString stringWithFormat:@"%@ (Sample Preview)", appName] : appName];

    // Non-shifting bottom busy bar (shown only after 300 ms activityDelay).
    statusBar = [[[LMCardView alloc] initWithFrame:NSMakeRect(16, h - 48, w - 32, 40)] autorelease];
    [(LMCardView *)statusBar setDrawPlate:YES];
    [statusBar setHidden:YES];
    spinner = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(12, 10, 20, 20)] autorelease];
    [statusBar addSubview:spinner];
    progressBar = [[[LMProgress alloc] initWithFrame:NSMakeRect(12, 14, 160, 12)] autorelease];
    [progressBar setHidden:YES];
    [statusBar addSubview:progressBar];
    statusLabel = [[[NSTextField alloc] initWithFrame:NSMakeRect(40, 10, 260, 20)] autorelease];
    [statusLabel setEditable:NO]; [statusLabel setBezeled:NO]; [statusLabel setDrawsBackground:NO];
    [statusLabel setFont:LMFontWeight(13, 500)];
    [statusBar addSubview:statusLabel];
    stopButton = makeBarButton(@"Stop", @"Stop running action", self, @selector(stopActiveAction:), NSMakeRect(w - 116, 4, 72, 32));
    [stopButton setOutlined:YES];
    [statusBar addSubview:stopButton];
    [contentHost addSubview:statusBar];

    // Non-shifting inline error card with Fix in App Builder.
    errorBar = [[[LMCardView alloc] initWithFrame:NSMakeRect(16, h - 52, w - 32, 44)] autorelease];
    [(LMCardView *)errorBar setDrawPlate:YES];
    [errorBar setHidden:YES];
    errorLabel = [[[NSTextField alloc] initWithFrame:NSMakeRect(14, 12, 360, 20)] autorelease];
    [errorLabel setEditable:NO]; [errorLabel setBezeled:NO]; [errorLabel setDrawsBackground:NO];
    [errorLabel setTextColor:LMRawColor(LMPaletteCurrent().critical)];
    [errorLabel setFont:LMFontWeight(13, 500)];
    [errorBar addSubview:errorLabel];
    errorFixBtn = makeBarButton(@"Fix in App Builder", @"Open App Builder with this error", self, @selector(fixInAppBuilder:), NSMakeRect(w - 280, 6, 136, 32));
    [errorFixBtn setPrimary:YES];
    [errorBar addSubview:errorFixBtn];
    errorDetailsBtn = makeBarButton(@"Details…", @"Show traceback", self, @selector(showErrorDetails:), NSMakeRect(w - 138, 6, 76, 32));
    [errorDetailsBtn setOutlined:YES];
    [errorBar addSubview:errorDetailsBtn];
    errorDismissBtn = makeBarButton(@"", @"Dismiss", self, @selector(dismissError:), NSMakeRect(w - 58, 6, 32, 32));
    [errorDismissBtn setIcon:LMIconClose];
    [errorBar addSubview:errorDismissBtn];
    [contentHost addSubview:errorBar];

    // Persistent Local-LAN Wi-Fi sharing bar (hidden while not sharing).
    lanBar = [[[LMCardView alloc] initWithFrame:NSMakeRect(16, headerH + 8, w - 32, 40)] autorelease];
    [lanBar setDrawPlate:YES];
    [lanBar setTone:@"accent"];
    [lanBar setHidden:YES];
    lanBarLabel = [[[NSTextField alloc] initWithFrame:NSMakeRect(12, 10, 260, 20)] autorelease];
    [lanBarLabel setEditable:NO]; [lanBarLabel setBezeled:NO]; [lanBarLabel setDrawsBackground:NO];
    [lanBarLabel setFont:LMFontWeight(13, 600)];
    [lanBarLabel setTextColor:lmToneColor(@"accent")];
    [lanBar addSubview:lanBarLabel];
    lanBarQRBtn = makeBarButton(@"Show QR…", @"Show QR code and Wi-Fi sharing controls", self, @selector(showLanShareSheet:), NSMakeRect(w - 200, 4, 94, 32));
    [lanBarQRBtn setIcon:LMIconWifi];
    [lanBarQRBtn setTonal:YES];
    [lanBar addSubview:lanBarQRBtn];
    lanBarStopBtn = makeBarButton(@"Stop", @"Stop sharing on Wi-Fi", self, @selector(stopLanSharing:), NSMakeRect(w - 100, 4, 68, 32));
    [lanBarStopBtn setOutlined:YES];
    [lanBar addSubview:lanBarStopBtn];
    [contentHost addSubview:lanBar];

    // Owner-bound Share on Wi-Fi sheet overlay (hidden until opened).
    lanSheet = [[[LMLanShareSheet alloc] initWithOwner:self] autorelease];
    [lanSheet setHidden:YES];
    [contentHost addSubview:lanSheet];

    // Bottom-center toast overlay.
    toastPill = [[[LMCardView alloc] initWithFrame:NSMakeRect(200, h - 90, 320, 36)] autorelease];
    [(LMCardView *)toastPill setDrawPlate:YES];
    [toastPill setHidden:YES];
    toastLabel = [[[NSTextField alloc] initWithFrame:NSMakeRect(14, 7, 292, 22)] autorelease];
    [toastLabel setEditable:NO]; [toastLabel setBezeled:NO]; [toastLabel setDrawsBackground:NO];
    [toastLabel setAlignment:NSCenterTextAlignment];
    [toastLabel setFont:LMFontWeight(13, 500)];
    [toastPill addSubview:toastLabel];
    [contentHost addSubview:toastPill];

    // Quiet exit pill shown only in kiosk fullscreen mode.
    kioskExitBtn = makeBarButton(@"Exit Full Screen", @"Exit fullscreen mode (Esc)", self, @selector(exitKioskMode:), NSMakeRect(w - 138, 10, 128, 32));
    [kioskExitBtn setOutlined:YES];
    [kioskExitBtn setHidden:YES];
    [contentHost addSubview:kioskExitBtn];

    // Non-hit-testing particle overlay for ctx.celebrate(...).
    celebrateOverlay = [[[LMAppCelebrateOverlay alloc] initWithFrame:frame] autorelease];
    [celebrateOverlay setHidden:YES];
    [contentHost addSubview:celebrateOverlay];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(windowDidLeaveScreens:)
                                                 name:@"LumenWindowDidLeaveScreens"
                                               object:window];
}

- (void)windowDidResize:(NSNotification *)note {
    [self layoutChrome];
}

- (void)windowWillClose:(NSNotification *)note {
    shuttingDown = YES;
    [self cancelPickElement];
    [self stopLanSharing:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (celebrateOverlay) [celebrateOverlay stopNow];
    if (activeRecordSheet) [activeRecordSheet cancel:nil];
    if ([LMPrintSheet activeIn:window]) [LMPrintSheet cancelActiveIn:window];
    [audioEngine stop];
    [self stopWorker];
    if (ipcSocketPath) unlink([ipcSocketPath UTF8String]);
    if (previewSandbox && [previewDataDir hasPrefix:@"/tmp/lumen-preview-"]) {
        [[NSFileManager defaultManager] removeItemAtPath:previewDataDir error:NULL];
    }
}

// GNUstep delivers argv[1] as an open request before launch completes.
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    (void)app;
    (void)filename;
    return YES;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [[LMLifetime shared] handleTerminationOnMainThread];
    [self buildMenus];
    [self buildChrome];
    [self setupIPCSocket];
    [self setupInotify];
    [self reconcileViewTree];
    [self spawnWorker];
    [self sendWorkerInit:NO];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

@end

static BOOL tryForwardToExistingInstance(NSString *slug, NSString *reminderID) {
    NSString *sockPath = [resolveRuntimeDir() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lumen-userapp-%@.sock", slug]];
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return NO;
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, [sockPath UTF8String], sizeof(addr.sun_path) - 1);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return NO;
    }
    if (!sameUserPeer(fd)) { close(fd); return NO; }
    if ([reminderID length]) {
        sendJSONOnFD(fd, [NSDictionary dictionaryWithObjectsAndKeys:@"reminder", @"op", reminderID, @"id", nil]);
    } else {
        sendJSONOnFD(fd, [NSDictionary dictionaryWithObject:@"activate" forKey:@"op"]);
    }
    close(fd);
    return YES;
}

static void __attribute__((constructor)) hConfigureInstalledRuntime(void) {
    const char *cfg = getenv("GNUSTEP_CONFIG_FILE");
    if ((!cfg || !*cfg) && access("/usr/lib/lumenstep/runtime.conf", R_OK) == 0) {
        setenv("GNUSTEP_CONFIG_FILE", "/usr/lib/lumenstep/runtime.conf", 1);
        setenv("LUMEN_INSTALLED", "1", 0);
    }
    const char *inst = getenv("LUMEN_INSTALLED");
    if (inst && *inst) {
        setenv("LUMEN_PERSONAL", "1", 0);
    }
    const char *wl = getenv("WAYLAND_DISPLAY");
    const char *nat = getenv("LUMEN_NATIVE");
    if ((wl && *wl) || (nat && *nat)) {
        setenv("LUMEN_NATIVE", "1", 0);
        setenv("LUMEN_DESKTOP", "1", 0);
    }
}

static NSString *hResolveThemePath(void) {
    NSArray *cands = [NSArray arrayWithObjects:
        @"/usr/lib/lumenstep/work/build/Lumen.theme",
        @"/work/build/Lumen.theme",
        @"/theme/Lumen.theme",
        @"/usr/lib/GNUstep/Themes/Lumen.theme",
        @"/usr/local/lib/GNUstep/Themes/Lumen.theme",
        nil];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in cands) {
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:path isDirectory:&isDir] && isDir) return path;
    }
    return nil;
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *appDir = nil;
    NSString *reminderID = nil;
    for (int i = 1; i < argc; i++) {
        NSString *arg = [NSString stringWithUTF8String:argv[i]];
        if ([arg isEqualToString:@"--reminder"] && i + 1 < argc) {
            reminderID = [NSString stringWithUTF8String:argv[++i]];
            continue;
        }
        if ([arg hasPrefix:@"-"]) {
            if (([arg hasPrefix:@"-GS"] || [arg hasPrefix:@"-NS"] || [arg hasPrefix:@"-Lumen"]) && i + 1 < argc) {
                i++;
            }
            continue;
        }
        if (![appDir length]) appDir = arg;
    }
    if (![appDir length]) {
        fprintf(stderr, "Usage: LumenAppHost <~/Apps/AppFolder>\n");
        [pool drain];
        return 2;
    }
    NSString *manifestPath = [appDir stringByAppendingPathComponent:@"app.json"];
    NSData *mdata = [NSData dataWithContentsOfFile:manifestPath];
    id mobj = mdata ? [NSJSONSerialization JSONObjectWithData:mdata options:0 error:NULL] : nil;
    if (![mobj isKindOfClass:[NSDictionary class]]) {
        fprintf(stderr, "LumenAppHost: invalid or missing app.json at %s\n", [manifestPath UTF8String]);
        [pool drain];
        return 1;
    }
    NSString *name = jStr(mobj, @"name");
    if (![name length]) name = [appDir lastPathComponent];
    NSString *slug = slugify(name);
    NSString *iconName = jStr(mobj, @"icon");
    setenv("LUMEN_USERAPP_ICON_PATH", svgPathForIconName([iconName length] ? iconName : @"box"), 1);

    const char *pv = getenv("LUMEN_APP_PREVIEW_DATA");
    if (!(pv && *pv) && tryForwardToExistingInstance(slug, reminderID)) {
        [pool drain];
        return 0;
    }

    const char *wl = getenv("WAYLAND_DISPLAY");
    const char *disp = getenv("DISPLAY");
    const char *nat = getenv("LUMEN_NATIVE");
    if ((!wl || !*wl) && (!disp || !*disp)) {
        fprintf(stderr, "lumen-app-host: No Wayland session found (WAYLAND_DISPLAY is not set). Run inside a LumenStep Wayland session.\n");
        [pool drain];
        return 1;
    }

    // Set Wayland xdg_toplevel app_id BEFORE NSApplication initializes.
    [[NSProcessInfo processInfo] setProcessName:[NSString stringWithFormat:@"userapp-%@", slug]];

    NSMutableDictionary *defs = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"YES", @"GSSuppressAppIcon",
        @"NSWindows95InterfaceStyle", @"NSInterfaceStyleDefault",
        @"NSWindows95InterfaceStyle", @"NSMenuInterfaceStyle",
        nil];
    if ((wl && *wl) || (nat && *nat) || (!disp || !*disp)) {
        [defs setObject:@"libgnustep-wayland" forKey:@"GSBackend"];
    }
    NSString *themePath = hResolveThemePath();
    if ([themePath length]) {
        [defs setObject:themePath forKey:@"GSTheme"];
    }
    // Pre-seed per-app mood defaults BEFORE NSApplication initializes so the
    // very first painted frame renders with the app's appearance and accent.
    NSDictionary *winInit = jDict(mobj, @"window");
    NSDictionary *stateInit = jDict(mobj, @"state");
    if ([winInit objectForKey:@"appearance"]) {
        NSString *am = [resolveValue([winInit objectForKey:@"appearance"], stateInit) lowercaseString];
        if ([am isEqualToString:@"dark"]) [defs setObject:@"Dark" forKey:@"LumenApplicationAppearance"];
        else if ([am isEqualToString:@"light"]) [defs setObject:@"Light" forKey:@"LumenApplicationAppearance"];
    }
    if ([winInit objectForKey:@"accent"]) {
        NSString *ah = lmResolveAccentHex(resolveValue([winInit objectForKey:@"accent"], stateInit));
        if ([ah length]) [defs setObject:ah forKey:@"LumenApplicationAccent"];
    }
    if ([winInit objectForKey:@"tinted"] != nil) {
        [defs setObject:[NSNumber numberWithBool:resolveBool([winInit objectForKey:@"tinted"], stateInit, NO)] forKey:@"LumenApplicationTinted"];
    }
    if ([winInit objectForKey:@"text_scale"] != nil) {
        id rs = resolveRawValue([winInit objectForKey:@"text_scale"], stateInit);
        if (rs && [rs respondsToSelector:@selector(doubleValue)]) {
            gAppTextScale = lmEffectiveTextScale((CGFloat)[rs doubleValue]);
        }
    }
    [[NSUserDefaults standardUserDefaults] registerDefaults:defs];

    NSApplication *app = [NSApplication sharedApplication];
    LMAppHostController *ctrl = [[LMAppHostController alloc] initWithAppDir:appDir];
    if ([reminderID length]) [ctrl setLaunchReminderID:reminderID];
    if (![ctrl loadManifestFromDisk]) {
        fprintf(stderr, "LumenAppHost: failed to load manifest\n");
        [ctrl release];
        [pool drain];
        return 1;
    }
    [app setDelegate:ctrl];
    [app run];
    [ctrl release];
    [pool drain];
    return 0;
}
