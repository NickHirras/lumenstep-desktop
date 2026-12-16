// SPDX-License-Identifier: LGPL-2.1-or-later
// Shared AppKit drawing primitives and live appearance helpers.
// All coordinates are in points.
#pragma once
#import <AppKit/AppKit.h>
#include <ctype.h>
#include <fcntl.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define LMAppearanceDidChangeNotification @"LMAppearanceDidChangeNotification"

enum {
    LMDefaultAccentHex = 0x4263eb
};

typedef struct {
    BOOL dark;
    BOOL tinted;
    unsigned int accent;
} LMAppearance;

typedef struct {
    BOOL dark;
    BOOL tinted;
    unsigned int accent;
    // Surfaces
    unsigned int windowBg;
    unsigned int sidebarBg;
    unsigned int headerBg;
    unsigned int controlBg;
    unsigned int surfaceAltBg;
    unsigned int headerCellBg;
    unsigned int segmentedBg;
    unsigned int segmentedSelectedBg;
    unsigned int segmentedSelectedBorder;
    unsigned int disabledButtonBg;
    unsigned int disabledButtonBorder;
    unsigned int scrollerBg;
    unsigned int scrollerKnob;
    unsigned int scrollerKnobActive;
    unsigned int scrollerArrow;
    // Borders & tracks
    unsigned int border;
    unsigned int borderStrong;
    unsigned int checkboxBorder;
    unsigned int track;
    unsigned int switchOffBg;
    unsigned int switchDisabledThumb;
    // Typography
    unsigned int ink;
    unsigned int headerInk;
    unsigned int muted;
    unsigned int mutedStrong;
    unsigned int headerText;
    unsigned int disabledText;
    // Accent & semantic
    unsigned int accentFill;
    unsigned int accentPressed;
    unsigned int accentText;
    unsigned int accentSoft;
    unsigned int accentBorder;
    unsigned int accentFocus;
    unsigned int onAccent;
    unsigned int warning;
    unsigned int critical;
    unsigned int star;
} LMPalette;

// Optional bridge implemented by LumenTheme so every LumenKit translation unit
// observes live appearance updates immediately without extra syscalls.
@interface NSObject (LMLumenThemeBridge)
+ (id)theme;
- (uint32_t)lumenAppearancePacked;
- (uint32_t)lumenRefreshAppearance;
@end

static inline NSColor *LMRawColor(unsigned int hex) {
    return [NSColor colorWithCalibratedRed:((hex >> 16) & 255) / 255.0
        green:((hex >> 8) & 255) / 255.0 blue:(hex & 255) / 255.0 alpha:1.0];
}

static inline LMAppearance LMAppearanceDefault(void) {
    LMAppearance a;
    a.dark = NO;
    a.tinted = NO;
    a.accent = LMDefaultAccentHex;
    return a;
}

static inline BOOL LMAppearanceEqual(LMAppearance a, LMAppearance b) {
    return a.dark == b.dark && a.tinted == b.tinted && a.accent == b.accent;
}

static inline uint32_t LMAppearancePack(LMAppearance a) {
    return 0x80000000u | ((a.dark ? 1u : 0u) << 25) |
        ((a.tinted ? 1u : 0u) << 24) | (a.accent & 0xffffffu);
}

static inline LMAppearance LMAppearanceUnpack(uint32_t packed) {
    LMAppearance a;
    a.dark = ((packed >> 25) & 1u) != 0;
    a.tinted = ((packed >> 24) & 1u) != 0;
    a.accent = packed & 0xffffffu;
    return a;
}

static inline int lmHexVal(unsigned char c) {
    if (c >= '0' && c <= '9') return (int)(c - '0');
    if (c >= 'a' && c <= 'f') return 10 + (int)(c - 'a');
    if (c >= 'A' && c <= 'F') return 10 + (int)(c - 'A');
    return -1;
}

// Parse a single ASCII line: "<light|dark> <RRGGBB> <0|1>" with optional trailing newline.
static inline BOOL LMAppearanceParseLine(const char *buf, size_t len, LMAppearance *out) {
    if (!buf || !out || len == 0 || len > 128) return NO;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)buf[i];
        if (c == 0 || c > 0x7f) return NO;
        if (c < 0x20 && c != '\n' && c != '\r' && c != '\t') return NO;
    }
    size_t end = len;
    if (end > 0 && buf[end - 1] == '\n') end--;
    if (end > 0 && buf[end - 1] == '\r') end--;
    for (size_t i = 0; i < end; i++) {
        if (buf[i] == '\n' || buf[i] == '\r') return NO;
    }

    size_t pos = 0;
    while (pos < end && (buf[pos] == ' ' || buf[pos] == '\t')) pos++;
    size_t t1Start = pos;
    while (pos < end && buf[pos] != ' ' && buf[pos] != '\t') pos++;
    size_t t1Len = pos - t1Start;
    BOOL dark = NO;
    if (t1Len == 5 && memcmp(buf + t1Start, "light", 5) == 0) dark = NO;
    else if (t1Len == 4 && memcmp(buf + t1Start, "dark", 4) == 0) dark = YES;
    else return NO;

    size_t sep1 = pos;
    while (pos < end && (buf[pos] == ' ' || buf[pos] == '\t')) pos++;
    if (pos == sep1) return NO;

    size_t t2Start = pos;
    while (pos < end && buf[pos] != ' ' && buf[pos] != '\t') pos++;
    size_t t2Len = pos - t2Start;
    if (t2Len != 6) return NO;
    unsigned int accent = 0;
    for (size_t i = 0; i < 6; i++) {
        int v = lmHexVal((unsigned char)buf[t2Start + i]);
        if (v < 0) return NO;
        accent = (accent << 4) | (unsigned int)v;
    }

    size_t sep2 = pos;
    while (pos < end && (buf[pos] == ' ' || buf[pos] == '\t')) pos++;
    if (pos == sep2) return NO;

    size_t t3Start = pos;
    while (pos < end && buf[pos] != ' ' && buf[pos] != '\t') pos++;
    size_t t3Len = pos - t3Start;
    BOOL tinted = NO;
    if (t3Len == 1 && buf[t3Start] == '0') tinted = NO;
    else if (t3Len == 1 && buf[t3Start] == '1') tinted = YES;
    else return NO;

    while (pos < end && (buf[pos] == ' ' || buf[pos] == '\t')) pos++;
    if (pos != end) return NO;

    out->dark = dark;
    out->tinted = tinted;
    out->accent = accent;
    return YES;
}

static inline LMAppearance LMAppearanceReadPath(const char *path) {
    LMAppearance def = LMAppearanceDefault();
    if (!path || path[0] != '/') return def;
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return def;
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > 256) {
        close(fd);
        return def;
    }
    char buf[130];
    ssize_t total = 0;
    while (total < (ssize_t)(sizeof(buf) - 1)) {
        ssize_t n = read(fd, buf + total, (size_t)(sizeof(buf) - 1 - total));
        if (n < 0) {
            close(fd);
            return def;
        }
        if (n == 0) break;
        total += n;
    }
    close(fd);
    if (total <= 0 || total > 128) return def;
    LMAppearance parsed;
    if (!LMAppearanceParseLine(buf, (size_t)total, &parsed)) return def;
    return parsed;
}

static inline LMAppearance LMAppearanceReadCached(BOOL forceStat) {
    static BOOL initialized = NO;
    static struct timespec lastCheck = { 0, 0 };
    static char lastDir[512] = { 0 };
    static BOOL lastHadFile = NO;
    static dev_t lastDev = 0;
    static ino_t lastIno = 0;
    static off_t lastSize = 0;
    static time_t lastMSec = 0, lastCSec = 0;
    static long lastMNsec = 0, lastCNsec = 0;
    static LMAppearance cached = { NO, NO, LMDefaultAccentHex };

    struct timespec now = { 0, 0 };
    if (clock_gettime(CLOCK_MONOTONIC, &now) == 0 && initialized && !forceStat) {
        int64_t elapsedMs = (int64_t)(now.tv_sec - lastCheck.tv_sec) * 1000 +
            (int64_t)(now.tv_nsec - lastCheck.tv_nsec) / 1000000;
        if (elapsedMs >= 0 && elapsedMs < 50) return cached;
    }
    lastCheck = now;

    const char *dir = getenv("XDG_RUNTIME_DIR");
    if (!dir || dir[0] != '/') {
        initialized = YES;
        lastHadFile = NO;
        lastDir[0] = '\0';
        cached = LMAppearanceDefault();
        return cached;
    }

    char path[640];
    int plen = snprintf(path, sizeof(path), "%s/lumen-appearance", dir);
    if (plen <= 0 || (size_t)plen >= sizeof(path)) {
        initialized = YES;
        lastHadFile = NO;
        lastDir[0] = '\0';
        cached = LMAppearanceDefault();
        return cached;
    }

    struct stat st;
    if (stat(path, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > 256) {
        initialized = YES;
        lastHadFile = NO;
        snprintf(lastDir, sizeof(lastDir), "%s", dir);
        cached = LMAppearanceDefault();
        return cached;
    }

    if (initialized && lastHadFile && strcmp(lastDir, dir) == 0 &&
        st.st_dev == lastDev && st.st_ino == lastIno && st.st_size == lastSize &&
        st.st_mtim.tv_sec == lastMSec && st.st_mtim.tv_nsec == lastMNsec &&
        st.st_ctim.tv_sec == lastCSec && st.st_ctim.tv_nsec == lastCNsec) {
        return cached;
    }

    cached = LMAppearanceReadPath(path);
    initialized = YES;
    lastHadFile = YES;
    snprintf(lastDir, sizeof(lastDir), "%s", dir);
    lastDev = st.st_dev;
    lastIno = st.st_ino;
    lastSize = st.st_size;
    lastMSec = st.st_mtim.tv_sec;
    lastMNsec = st.st_mtim.tv_nsec;
    lastCSec = st.st_ctim.tv_sec;
    lastCNsec = st.st_ctim.tv_nsec;
    return cached;
}

static inline LMAppearance LMAppearanceCurrent(void) {
    static Class gsThemeClass = Nil;
    static BOOL lookedUp = NO;
    if (!lookedUp) {
        gsThemeClass = NSClassFromString(@"GSTheme");
        lookedUp = YES;
    }
    if (gsThemeClass) {
        id theme = [gsThemeClass theme];
        if (theme && [theme respondsToSelector:@selector(lumenAppearancePacked)]) {
            uint32_t packed = [theme lumenAppearancePacked];
            if (packed & 0x80000000u) return LMAppearanceUnpack(packed);
        }
    }
    return LMAppearanceReadCached(NO);
}

static inline LMAppearance LMAppearanceRefresh(void) {
    Class gsThemeClass = NSClassFromString(@"GSTheme");
    if (gsThemeClass) {
        id theme = [gsThemeClass theme];
        if (theme && [theme respondsToSelector:@selector(lumenRefreshAppearance)]) {
            uint32_t packed = [theme lumenRefreshAppearance];
            if (packed & 0x80000000u) return LMAppearanceUnpack(packed);
        }
    }
    return LMAppearanceReadCached(YES);
}

static inline BOOL LMIsDark(void) { return LMAppearanceCurrent().dark; }
static inline BOOL LMIsTinted(void) { return LMAppearanceCurrent().tinted; }
static inline unsigned int LMAccentHex(void) { return LMAppearanceCurrent().accent; }

// ---- Color space & contrast helpers ----

static inline double lmClamp01(double v) {
    return v < 0.0 ? 0.0 : (v > 1.0 ? 1.0 : v);
}

static inline unsigned int lmPackRgb(double r, double g, double b) {
    unsigned int ri = (unsigned int)llround(lmClamp01(r) * 255.0);
    unsigned int gi = (unsigned int)llround(lmClamp01(g) * 255.0);
    unsigned int bi = (unsigned int)llround(lmClamp01(b) * 255.0);
    return (ri << 16) | (gi << 8) | bi;
}

static inline unsigned int LMMixHex(unsigned int a, unsigned int b, double t) {
    t = lmClamp01(t);
    double ar = ((a >> 16) & 255) / 255.0, ag = ((a >> 8) & 255) / 255.0, ab = (a & 255) / 255.0;
    double br = ((b >> 16) & 255) / 255.0, bg = ((b >> 8) & 255) / 255.0, bb = (b & 255) / 255.0;
    return lmPackRgb(ar + (br - ar) * t, ag + (bg - ag) * t, ab + (bb - ab) * t);
}

static inline void LMRgbToHsl(unsigned int hex, double *outH, double *outS, double *outL) {
    double r = ((hex >> 16) & 255) / 255.0;
    double g = ((hex >> 8) & 255) / 255.0;
    double b = (hex & 255) / 255.0;
    double mx = fmax(r, fmax(g, b));
    double mn = fmin(r, fmin(g, b));
    double l = (mx + mn) * 0.5;
    double h = 0.0, s = 0.0;
    double d = mx - mn;
    if (d > 1e-6) {
        s = (l > 0.5) ? (d / (2.0 - mx - mn)) : (d / (mx + mn));
        if (mx == r) h = fmod((g - b) / d + (g < b ? 6.0 : 0.0), 6.0);
        else if (mx == g) h = (b - r) / d + 2.0;
        else h = (r - g) / d + 4.0;
        h *= 60.0;
    }
    if (outH) *outH = h;
    if (outS) *outS = s;
    if (outL) *outL = l;
}

static inline double lmHueToRgb(double p, double q, double t) {
    if (t < 0.0) t += 1.0;
    if (t > 1.0) t -= 1.0;
    if (t < 1.0 / 6.0) return p + (q - p) * 6.0 * t;
    if (t < 0.5) return q;
    if (t < 2.0 / 3.0) return p + (q - p) * (2.0 / 3.0 - t) * 6.0;
    return p;
}

static inline unsigned int LMHslToRgb(double h, double s, double l) {
    s = lmClamp01(s);
    l = lmClamp01(l);
    h = fmod(h, 360.0);
    if (h < 0.0) h += 360.0;
    if (s < 1e-6) return lmPackRgb(l, l, l);
    double q = (l < 0.5) ? (l * (1.0 + s)) : (l + s - l * s);
    double p = 2.0 * l - q;
    double hk = h / 360.0;
    return lmPackRgb(
        lmHueToRgb(p, q, hk + 1.0 / 3.0),
        lmHueToRgb(p, q, hk),
        lmHueToRgb(p, q, hk - 1.0 / 3.0));
}

static inline double lmSrgbLinear(double c) {
    return (c <= 0.03928) ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4);
}

static inline double LMLuminance(unsigned int hex) {
    double r = lmSrgbLinear(((hex >> 16) & 255) / 255.0);
    double g = lmSrgbLinear(((hex >> 8) & 255) / 255.0);
    double b = lmSrgbLinear((hex & 255) / 255.0);
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

static inline double LMContrastRatio(unsigned int a, unsigned int b) {
    double ya = LMLuminance(a), yb = LMLuminance(b);
    double hi = fmax(ya, yb), lo = fmin(ya, yb);
    return (hi + 0.05) / (lo + 0.05);
}

// Keep solid accent fills dark enough that pure white text/glyphs stay >= 4.2:1 legible.
static inline unsigned int LMAccentForWhiteText(unsigned int accent) {
    if (LMLuminance(accent) <= 0.20) return accent;
    double h, s, l;
    LMRgbToHsl(accent, &h, &s, &l);
    double lo = 0.08, hi = l;
    for (int i = 0; i < 12; i++) {
        double mid = (lo + hi) * 0.5;
        if (LMLuminance(LMHslToRgb(h, s, mid)) <= 0.195) lo = mid;
        else hi = mid;
    }
    return LMHslToRgb(h, s, lo);
}

// Ensure accent-colored text/glyphs remain readable on light or dark surfaces.
static inline unsigned int LMAccentForSurfaceText(unsigned int accent, unsigned int bgHex, BOOL dark) {
    double target = dark ? 5.0 : 4.5;
    if (LMContrastRatio(accent, bgHex) >= target) return accent;
    double h, s, l;
    LMRgbToHsl(accent, &h, &s, &l);
    if (dark) {
        double lo = l, hi = 0.90;
        double sat = fmin(fmax(s, 0.45), 0.88);
        if (s < 0.08) sat = s;
        for (int i = 0; i < 12; i++) {
            double mid = (lo + hi) * 0.5;
            if (LMContrastRatio(LMHslToRgb(h, sat, mid), bgHex) >= target) hi = mid;
            else lo = mid;
        }
        return LMHslToRgb(h, sat, hi);
    } else {
        double lo = 0.10, hi = l;
        for (int i = 0; i < 12; i++) {
            double mid = (lo + hi) * 0.5;
            if (LMContrastRatio(LMHslToRgb(h, s, mid), bgHex) >= target) lo = mid;
            else hi = mid;
        }
        return LMHslToRgb(h, s, lo);
    }
}

static inline LMPalette LMPaletteForAppearance(LMAppearance app) {
    LMPalette p;
    memset(&p, 0, sizeof(p));
    p.dark = app.dark;
    p.tinted = app.tinted;
    p.accent = app.accent & 0xffffffu;
    p.onAccent = 0xffffff;
    p.warning = 0xe29429;
    p.critical = 0xe35062;
    p.star = 0xf0a42c;

    double ah, as, al;
    LMRgbToHsl(p.accent, &ah, &as, &al);
    BOOL hasChroma = (as >= 0.06);
    p.accentFill = LMAccentForWhiteText(p.accent);
    BOOL isDefaultAccent = (p.accent == LMDefaultAccentHex);

    if (!p.dark) {
        if (!p.tinted || !hasChroma) {
            // Preserve the exact untinted Lumen light look.
            p.windowBg = 0xf6f8fc;
            p.sidebarBg = 0xeef2f7;
            p.headerBg = 0xf6f8fc;
            p.controlBg = 0xffffff;
            p.surfaceAltBg = 0xf1f4fa;
            p.headerCellBg = 0xeef2fa;
            p.segmentedBg = 0xeef1f7;
            p.segmentedSelectedBg = 0xffffff;
            p.segmentedSelectedBorder = 0xd7deea;
            p.disabledButtonBg = 0xf1f3f7;
            p.disabledButtonBorder = 0xe7eaf1;
            p.scrollerBg = 0xf4f6fa;
            p.scrollerKnob = 0xb7c1d3;
            p.scrollerKnobActive = 0x8294b6;
            p.scrollerArrow = 0x8290a9;
            p.border = 0xcbd2e0;
            p.borderStrong = 0xb8c1d2;
            p.checkboxBorder = 0xadb6c8;
            p.track = 0xe5eaf3;
            p.switchOffBg = 0xbcc5d5;
            p.switchDisabledThumb = 0xffffff;
            p.ink = 0x202b43;
            p.headerInk = 0x303c50;
            p.muted = 0x677389;
            p.mutedStrong = 0x45526a;
            p.headerText = 0x3e4d68;
            p.disabledText = 0x919bad;
        } else {
            unsigned int tint = LMHslToRgb(ah, fmin(as, 0.72), 0.52);
            p.windowBg = LMMixHex(0xf7f8fa, tint, 0.08);
            p.sidebarBg = LMMixHex(0xf0f2f5, tint, 0.12);
            p.headerBg = LMMixHex(0xf6f7f9, tint, 0.09);
            p.controlBg = LMMixHex(0xffffff, tint, 0.025);
            p.surfaceAltBg = LMMixHex(0xf2f3f6, tint, 0.10);
            p.headerCellBg = LMMixHex(0xf0f2f5, tint, 0.115);
            p.segmentedBg = LMMixHex(0xeef0f4, tint, 0.115);
            p.segmentedSelectedBg = p.controlBg;
            p.segmentedSelectedBorder = LMMixHex(0xd6dae2, tint, 0.17);
            p.disabledButtonBg = LMMixHex(0xf2f3f6, tint, 0.07);
            p.disabledButtonBorder = LMMixHex(0xe5e7ed, tint, 0.10);
            p.scrollerBg = LMMixHex(0xf4f5f8, tint, 0.085);
            p.scrollerKnob = LMMixHex(0xb8bec9, tint, 0.15);
            p.scrollerKnobActive = LMMixHex(0x8891a1, tint, 0.23);
            p.scrollerArrow = LMMixHex(0x838b99, tint, 0.18);
            p.border = LMMixHex(0xcdd1da, tint, 0.17);
            p.borderStrong = LMMixHex(0xb9bec9, tint, 0.19);
            p.checkboxBorder = LMMixHex(0xadb3bf, tint, 0.21);
            p.track = LMMixHex(0xe6e9ef, tint, 0.15);
            p.switchOffBg = LMMixHex(0xbec3ce, tint, 0.16);
            p.switchDisabledThumb = 0xffffff;
            p.ink = LMMixHex(0x1f2533, tint, 0.06);
            p.headerInk = LMMixHex(0x2d3444, tint, 0.08);
            p.muted = LMMixHex(0x636b7a, tint, 0.10);
            p.mutedStrong = LMMixHex(0x454e5e, tint, 0.10);
            p.headerText = LMMixHex(0x3f4859, tint, 0.12);
            p.disabledText = LMMixHex(0x8e95a3, tint, 0.10);
        }
        p.accentPressed = isDefaultAccent ? 0x304cc6 : LMMixHex(p.accentFill, 0x000000, 0.22);
        p.accentText = LMAccentForSurfaceText(p.accentFill, p.controlBg, NO);
        p.accentSoft = (isDefaultAccent && !p.tinted) ? 0xdce7ff : LMMixHex(p.controlBg, p.accentFill, 0.17);
        p.accentBorder = (isDefaultAccent && !p.tinted) ? 0x98aff9 : LMMixHex(p.controlBg, p.accentFill, 0.48);
        p.accentFocus = (isDefaultAccent && !p.tinted) ? 0x95adff : LMMixHex(p.controlBg, p.accentFill, 0.52);
    } else {
        if (!p.tinted || !hasChroma) {
            p.windowBg = 0x171a21;
            p.sidebarBg = 0x1d212a;
            p.headerBg = 0x1f242e;
            p.controlBg = 0x242935;
            p.surfaceAltBg = 0x2b3140;
            p.headerCellBg = 0x202531;
            p.segmentedBg = 0x1a1e27;
            p.segmentedSelectedBg = 0x2f3646;
            p.segmentedSelectedBorder = 0x454f65;
            p.disabledButtonBg = 0x1e222b;
            p.disabledButtonBorder = 0x2c3240;
            p.scrollerBg = 0x1a1e26;
            p.scrollerKnob = 0x4a5366;
            p.scrollerKnobActive = 0x67738c;
            p.scrollerArrow = 0x7b87a0;
            p.border = 0x373f52;
            p.borderStrong = 0x475168;
            p.checkboxBorder = 0x56627c;
            p.track = 0x313849;
            p.switchOffBg = 0x434c61;
            p.switchDisabledThumb = 0x8a94a8;
            p.ink = 0xe8edf6;
            p.headerInk = 0xe4eaf4;
            p.muted = 0x9aa6bc;
            p.mutedStrong = 0xc3cde0;
            p.headerText = 0xb9c4d8;
            p.disabledText = 0x6f7b92;
        } else {
            double ts = fmin(as * 0.40, 0.26);
            p.windowBg = LMHslToRgb(ah, ts * 0.90, 0.105);
            p.sidebarBg = LMHslToRgb(ah, ts * 1.00, 0.135);
            p.headerBg = LMHslToRgb(ah, ts * 0.95, 0.148);
            p.controlBg = LMHslToRgb(ah, ts * 0.92, 0.172);
            p.surfaceAltBg = LMHslToRgb(ah, ts * 0.90, 0.212);
            p.headerCellBg = LMHslToRgb(ah, ts * 0.95, 0.155);
            p.segmentedBg = LMHslToRgb(ah, ts * 0.92, 0.122);
            p.segmentedSelectedBg = LMHslToRgb(ah, ts * 0.85, 0.232);
            p.segmentedSelectedBorder = LMHslToRgb(ah, ts * 0.80, 0.335);
            p.disabledButtonBg = LMHslToRgb(ah, ts * 0.80, 0.138);
            p.disabledButtonBorder = LMHslToRgb(ah, ts * 0.75, 0.210);
            p.scrollerBg = LMHslToRgb(ah, ts * 0.88, 0.122);
            p.scrollerKnob = LMHslToRgb(ah, ts * 0.65, 0.345);
            p.scrollerKnobActive = LMHslToRgb(ah, ts * 0.70, 0.475);
            p.scrollerArrow = LMHslToRgb(ah, ts * 0.55, 0.555);
            p.border = LMHslToRgb(ah, ts * 0.82, 0.270);
            p.borderStrong = LMHslToRgb(ah, ts * 0.82, 0.345);
            p.checkboxBorder = LMHslToRgb(ah, ts * 0.78, 0.415);
            p.track = LMHslToRgb(ah, ts * 0.85, 0.238);
            p.switchOffBg = LMHslToRgb(ah, ts * 0.72, 0.320);
            p.switchDisabledThumb = LMHslToRgb(ah, ts * 0.30, 0.600);
            p.ink = LMHslToRgb(ah, fmin(ts * 0.45, 0.14), 0.935);
            p.headerInk = LMHslToRgb(ah, fmin(ts * 0.45, 0.14), 0.915);
            p.muted = LMHslToRgb(ah, fmin(ts * 0.55, 0.18), 0.675);
            p.mutedStrong = LMHslToRgb(ah, fmin(ts * 0.50, 0.16), 0.815);
            p.headerText = LMHslToRgb(ah, fmin(ts * 0.50, 0.16), 0.785);
            p.disabledText = LMHslToRgb(ah, fmin(ts * 0.45, 0.15), 0.505);
        }
        p.accentPressed = LMMixHex(p.accentFill, 0x000000, 0.22);
        p.accentSoft = LMMixHex(p.controlBg, p.accentFill, 0.35);
        unsigned int textBg = (LMLuminance(p.accentSoft) > LMLuminance(p.controlBg)) ? p.accentSoft : p.controlBg;
        p.accentText = LMAccentForSurfaceText(p.accent, textBg, YES);
        p.accentBorder = LMMixHex(p.controlBg, p.accentText, 0.65);
        p.accentFocus = p.accentText;
    }
    return p;
}

static inline LMPalette LMPaletteCurrent(void) {
    static BOOL hasCached = NO;
    static LMAppearance cachedApp = { NO, NO, LMDefaultAccentHex };
    static LMPalette cachedPal;
    LMAppearance now = LMAppearanceCurrent();
    if (!hasCached || !LMAppearanceEqual(now, cachedApp)) {
        cachedApp = now;
        cachedPal = LMPaletteForAppearance(now);
        hasCached = YES;
    }
    return cachedPal;
}

// ---- Semantic adaptation for existing LumenKit apps with common hardcoded colors ----

static inline BOOL lmIsLumenBlueHue(double h) {
    return h >= 202.0 && h <= 246.0;
}

static inline double lmChroma(unsigned int hex) {
    double r = ((hex >> 16) & 255) / 255.0;
    double g = ((hex >> 8) & 255) / 255.0;
    double b = (hex & 255) / 255.0;
    return fmax(r, fmax(g, b)) - fmin(r, fmin(g, b));
}

static inline unsigned int LMMapFillHexForPalette(int rawHex, NSRect r, const LMPalette *p) {
    unsigned int hex = (unsigned int)(rawHex & 0xffffff);
    if (!p->dark && !p->tinted && p->accent == LMDefaultAccentHex) return hex;

    // Preserve tiny white indicators (e.g., unread dot on selected accent rows).
    if (hex == 0xffffff && NSWidth(r) <= 12.0 && NSHeight(r) <= 12.0) return hex;

    double h, s, l;
    LMRgbToHsl(hex, &h, &s, &l);
    double chroma = lmChroma(hex);

    // Never invert dark surfaces such as terminal canvases (e.g., 0x141820).
    if (l < 0.25) return hex;

    // Solid Lumen primary blue accents follow the user's accent color.
    if (lmIsLumenBlueHue(h) && s >= 0.60 && l >= 0.30 && l <= 0.64) {
        return (l < 0.45) ? p->accentPressed : p->accentFill;
    }

    // Soft blue selection/badge tints (require real chroma + saturation so
    // cool off-whites like 0xf6f8fc / 0xeef2f7 stay neutral surfaces).
    if (h >= 198.0 && h <= 248.0 && chroma >= 0.075 && s >= 0.65 && l >= 0.76) {
        return p->accentSoft;
    }

    // Thin 1-2px neutral hairlines drawn via LMFill.
    if ((NSWidth(r) <= 2.0 || NSHeight(r) <= 2.0) && l >= 0.72 && (chroma <= 0.065 || s <= 0.46)) {
        return (l < 0.87) ? p->borderStrong : p->border;
    }

    // Pure white card/control/canvas surface.
    if (hex == 0xffffff) return p->controlBg;

    // Soft pastel non-blue semantic fills in dark mode (banners, event pills, badges):
    // preserve hue while lowering luminance so dark-mode text remains legible.
    if (p->dark && l >= 0.78 && !lmIsLumenBlueHue(h) &&
        (chroma >= 0.055 || (chroma >= 0.025 && s >= 0.70))) {
        double targetL = (l >= 0.95) ? 0.175 : ((l >= 0.88) ? 0.215 : 0.285);
        double targetS = fmin(fmax(s * 0.45, 0.22), 0.42);
        return LMHslToRgb(h, targetS, targetL);
    }

    // Neutral & cool-gray surfaces and borders.
    if (l >= 0.74 && (chroma <= 0.065 || s <= 0.46)) {
        if (!p->dark) {
            if (!p->tinted) return hex;
            if (l >= 0.97) return p->windowBg;
            if (l >= 0.935) return p->sidebarBg;
            if (l >= 0.87) return p->track;
            return p->border;
        }
        if (l >= 0.985) return LMMixHex(p->headerBg, p->controlBg, 0.45);
        if (l >= 0.978) return p->headerBg;
        if (l >= 0.973) return p->windowBg;
        if (l >= 0.968) return p->headerBg;
        if (l >= 0.946) return p->sidebarBg;
        if (l >= 0.935) return p->windowBg;
        if (l >= 0.895) return p->border;
        if (l >= 0.82) return p->borderStrong;
        return p->surfaceAltBg;
    }

    // Preserve saturated semantic fills (red, green, amber, purple, avatars).
    return hex;
}

static inline unsigned int LMMapForegroundHexForPalette(int rawHex, const LMPalette *p) {
    unsigned int hex = (unsigned int)(rawHex & 0xffffff);
    if (!p->dark && !p->tinted && p->accent == LMDefaultAccentHex) return hex;

    double h, s, l;
    LMRgbToHsl(hex, &h, &s, &l);

    // Keep white and near-white foreground text/glyphs light (white-on-accent/badge).
    if (l >= 0.88) return hex;

    // Lumen primary blue foreground text/glyphs follow accentText.
    if (lmIsLumenBlueHue(h) && s >= 0.58 && l >= 0.24 && l <= 0.64) {
        return p->accentText;
    }

    if (!p->dark) return hex;

    // Neutral dark & muted text/icons in dark mode.
    if (s <= 0.34) {
        if (l < 0.25) return p->ink;
        if (l < 0.38) return p->mutedStrong;
        if (l < 0.58) return p->muted;
        if (l < 0.78) return LMMixHex(p->disabledText, p->muted, 0.45);
        return p->ink;
    }

    // Semantic chromatic foreground (red, green, purple, teal, etc.) in dark mode:
    // keep its semantic hue and raise lightness for crisp contrast on dark surfaces.
    if (l < 0.64) {
        double sat = fmin(fmax(s, 0.46), 0.82);
        return LMHslToRgb(h, sat, fmax(l, 0.68));
    }
    return hex;
}

static inline unsigned int LMMapLineHexForPalette(int rawHex, const LMPalette *p) {
    unsigned int hex = (unsigned int)(rawHex & 0xffffff);
    if (!p->dark && !p->tinted && p->accent == LMDefaultAccentHex) return hex;

    double h, s, l;
    LMRgbToHsl(hex, &h, &s, &l);
    double chroma = lmChroma(hex);

    // Keep white strokes (e.g., checkmarks on colored chips).
    if (hex == 0xffffff || l >= 0.96) return hex;

    // Light neutral dividers/rules.
    if (l >= 0.74 && (chroma <= 0.065 || s <= 0.46)) {
        return (l < 0.87) ? p->borderStrong : p->border;
    }

    return LMMapForegroundHexForPalette(rawHex, p);
}

static inline unsigned int LMMapDirectColorHexForPalette(int rawHex, const LMPalette *p) {
    unsigned int hex = (unsigned int)(rawHex & 0xffffff);
    if (!p->dark && !p->tinted && p->accent == LMDefaultAccentHex) return hex;

    // Keep literal white intact for white-on-accent text, glyphs, and translucent highlights.
    if (hex == 0xffffff) return hex;

    double h, s, l;
    LMRgbToHsl(hex, &h, &s, &l);
    double chroma = lmChroma(hex);

    // Light neutral surfaces/borders passed to setBackgroundColor:/setStroke (e.g., kCanvasBg, Border).
    if (l >= 0.76 && (chroma <= 0.065 || s <= 0.46)) {
        if (!p->dark) {
            if (!p->tinted) return hex;
            if (l >= 0.97) return p->windowBg;
            if (l >= 0.935) return p->sidebarBg;
            return p->border;
        }
        if (l >= 0.96) return p->windowBg;
        if (l >= 0.935) return p->sidebarBg;
        return p->border;
    }

    // Soft pastel colors passed directly to gradients or badges.
    if (l >= 0.78 && chroma >= 0.055) {
        return LMMapFillHexForPalette(rawHex, NSMakeRect(0, 0, 32, 32), p);
    }

    // Solid Lumen blue accents passed to gradients/strokes/text.
    if (lmIsLumenBlueHue(h) && s >= 0.58 && l >= 0.24 && l <= 0.64) {
        return p->dark ? LMMixHex(p->accentFill, p->accentText, 0.45) : p->accentFill;
    }

    return LMMapForegroundHexForPalette(rawHex, p);
}

// ---- Public semantic color accessors ----

static inline NSColor *LMColorWindowBg(void) { return LMRawColor(LMPaletteCurrent().windowBg); }
static inline NSColor *LMColorSidebarBg(void) { return LMRawColor(LMPaletteCurrent().sidebarBg); }
static inline NSColor *LMColorHeaderBg(void) { return LMRawColor(LMPaletteCurrent().headerBg); }
static inline NSColor *LMColorSurfaceBg(void) { return LMRawColor(LMPaletteCurrent().controlBg); }
static inline NSColor *LMColorBorder(void) { return LMRawColor(LMPaletteCurrent().border); }
static inline NSColor *LMColorInk(void) { return LMRawColor(LMPaletteCurrent().ink); }
static inline NSColor *LMColorMuted(void) { return LMRawColor(LMPaletteCurrent().muted); }
static inline NSColor *LMColorAccent(void) { return LMRawColor(LMPaletteCurrent().accentFill); }
static inline NSColor *LMColorAccentText(void) { return LMRawColor(LMPaletteCurrent().accentText); }
static inline NSColor *LMColorAccentSoft(void) { return LMRawColor(LMPaletteCurrent().accentSoft); }
static inline NSColor *LMColorOnAccent(void) { return LMRawColor(LMPaletteCurrent().onAccent); }

// ---- Existing LumenKit API (preserved signatures, appearance-aware) ----

static inline NSColor *LMColor(int hex) {
    LMPalette p = LMPaletteCurrent();
    return LMRawColor(LMMapDirectColorHexForPalette(hex, &p));
}

static inline NSFont *LMFont(CGFloat size, BOOL bold) {
    NSFont *font = [NSFont fontWithName:bold ? @"Inter-SemiBold" : @"Inter" size:size];
    return font ?: (bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size]);
}

static inline void LMFill(NSRect r, int hex, CGFloat radius) {
    if (NSIsEmptyRect(r)) return;
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(LMMapFillHexForPalette(hex, r, &p)) setFill];
    if (radius <= 0) NSRectFill(r);
    else [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
}

static inline void LMLine(CGFloat x, CGFloat y, CGFloat x2, CGFloat y2, int hex, CGFloat width) {
    LMPalette p = LMPaletteCurrent();
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint(x, y)];
    [path lineToPoint:NSMakePoint(x2, y2)];
    [path setLineWidth:width];
    [path setLineCapStyle:NSRoundLineCapStyle];
    [LMRawColor(LMMapLineHexForPalette(hex, &p)) setStroke];
    [path stroke];
}

// GNUstep 0.32 can clip text despite NSLineBreakByTruncatingTail. Measure
// individual labels and keep a composed character intact at the cutoff.
static inline NSString *LMFit(NSString *s, CGFloat width, NSDictionary *attrs) {
    if ([s sizeWithAttributes:attrs].width <= width) return s;
    CGFloat remaining = width - [@"…" sizeWithAttributes:attrs].width;
    if (remaining < 0) return @"";
    NSUInteger low = 0, high = [s length];
    while (low < high) {
        NSUInteger mid = low + (high - low + 1) / 2;
        NSUInteger end = NSMaxRange([s rangeOfComposedCharacterSequenceAtIndex:mid - 1]);
        if ([[s substringToIndex:end] sizeWithAttributes:attrs].width <= remaining) low = end;
        else high = mid - 1;
    }
    return [[s substringToIndex:low] stringByAppendingString:@"…"];
}

static inline void LMLabel(NSString *s, CGFloat x, CGFloat y, CGFloat width,
                           CGFloat size, BOOL bold, int hex) {
    if (![s length] || width < 1) return;
    LMPalette p = LMPaletteCurrent();
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(size, bold), NSFontAttributeName,
        LMRawColor(LMMapForegroundHexForPalette(hex, &p)), NSForegroundColorAttributeName, nil];
    [LMFit(s, width, attrs) drawInRect:NSMakeRect(x, y, width, size + 6) withAttributes:attrs];
}

// Loaded in LumenStep sessions. Standalone builds need no X11 headers.
@interface NSView (LMDesktopHeader)
+ (void)attachTo:(NSView *)surface title:(NSString *)title menuX:(CGFloat)x;
@end

static inline Class LMHeaderClass(void) {
    static Class header;
    if (!header && getenv("LUMEN_DESKTOP"))
        header = [[NSBundle bundleWithPath:(getenv("LUMEN_INSTALLED") ? @"/usr/lib/lumenstep/opt/LumenHeader.bundle" : @"/opt/LumenHeader.bundle")] principalClass];
    return header;
}
