// SPDX-License-Identifier: LGPL-2.1-or-later
// Shared AppKit drawing primitives and live appearance helpers.
// All coordinates are in points.
#pragma once
#import <AppKit/AppKit.h>
#import "LumenTokens.h"
#import "LumenWidgetPin.h"
#import "LumenCast.h"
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

// Wire values from zwp_text_input_v3. Opt in to prose explicitly.
typedef enum {
    LMInputNormal = 0,
    LMInputDigits = 2,
    LMInputNumber = 3,
    LMInputPhone = 4,
    LMInputURL = 5,
    LMInputEmail = 6,
    LMInputName = 7,
    LMInputPassword = 8,
    LMInputPIN = 9,
} LMInputPurpose;

typedef enum {
    LMInputNoHints = 0,
    LMInputAutoCapitalization = 4,
    LMInputHidden = 64,
    LMInputSensitive = 128,
    LMInputMultiline = 512,
} LMInputHints;

enum {
    LMDefaultAccentHex = LMAccentSeed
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
    unsigned int criticalFill;   // Behind white text, on the one button that confirms a permanent loss.
    unsigned int star;
    unsigned int canvas;
    unsigned int outline;
    unsigned int success;
    unsigned int buttonBg;
    unsigned int buttonBorder;
    unsigned int fieldBg;
    unsigned int fieldBorder;
} LMPalette;

// Optional bridge implemented by LumenTheme so every LumenKit translation unit
// observes live appearance updates immediately without extra syscalls.
@interface NSObject (LMLumenThemeBridge)
+ (id)theme;
- (uint32_t)lumenAppearancePacked;
- (uint32_t)lumenRefreshAppearance;
- (NSDictionary *)lumenFolio;
@end

// What a button in a decision is for. Colour follows the role, never the
// keyboard: the safe button keeps focus, Return and Escape without being filled.
typedef enum {
    LMButtonRoleSecondary = 0,          // Ink on outline. Cancel, Back, Stop, Not Now.
    LMButtonRolePrimary,                // Accent fill, trailing. Completes the task.
    LMButtonRoleDestructiveConfirm,     // Red fill, trailing. Confirms a permanent loss.
    LMButtonRoleDestructiveAlternative  // Red ink on outline, leading, beside a safe primary.
} LMButtonRole;

// A themed NSButton that answers this is painted by its role. Any other
// bordered button is primary when Return presses it.
@interface NSObject (LMButtonRoleSource)
- (LMButtonRole)lmButtonRole;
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

// Keep authored RGB values independent of semantic palette remapping.
static inline NSColor *LMColorFromHex(NSString *text) {
    NSString *s = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([s hasPrefix:@"#"]) s = [s substringFromIndex:1];
    NSUInteger length = [s length];
    if (length != 3 && length != 6) return nil;
    unsigned value = 0;
    for (NSUInteger i=0; i<length; i++) {
        unichar ch = [s characterAtIndex:i];
        int digit = ch < 128 ? lmHexVal(ch) : -1;
        if (digit < 0) return nil;
        value = length == 3 ? value*256 + digit*17 : value*16 + digit;
    }
    return LMRawColor(value);
}

static inline NSString *LMHexFromColor(NSColor *color) {
    NSColor *c = [color colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
    return c ? [NSString stringWithFormat:@"#%02X%02X%02X",
        (unsigned)round([c redComponent]*255), (unsigned)round([c greenComponent]*255),
        (unsigned)round([c blueComponent]*255)] : nil;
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

// Resolve against the actual surface. Each trial mixes the original seed,
// so rounded intermediate values never accumulate or change the saved color.
static inline unsigned LMEnsureContrast(unsigned foreground, unsigned background, BOOL dark, double ratio) {
    if (LMContrastRatio(foreground, background) >= ratio) return foreground;
    unsigned end = dark ? 0xffffff : 0;
    if (LMContrastRatio(end, background) < ratio) end ^= 0xffffff;
    for (int step = 1; step * LMAccentAdjustStep < 1; step++) {
        unsigned candidate = LMMixHex(foreground, end, step * LMAccentAdjustStep);
        if (LMContrastRatio(candidate, background) >= ratio) return candidate;
    }
    return end;
}

static inline unsigned LMAccentForWhiteText(unsigned accent) {
    return LMEnsureContrast(accent, 0xffffff, NO, 4.5);
}

static inline unsigned LMAccentForSurfaceText(unsigned accent, unsigned bgHex, BOOL dark) {
    return LMEnsureContrast(accent, bgHex, dark, 4.5);
}

static inline unsigned LMSelectionOnSurface(const LMPalette *p, unsigned surface, BOOL active) {
    return LMMixHex(surface, active ? p->accent : p->muted,
                    p->dark ? LMAccentSelectionDark : LMAccentSelectionLight);
}

static inline NSDictionary *LMCurrentFolio(void) {
    id theme = [NSClassFromString(@"GSTheme") theme];
    return [theme respondsToSelector:@selector(lumenFolio)] ? [theme lumenFolio] : nil;
}

static inline LMPalette LMResolvePalette(LMAppearance app, NSDictionary *folio) {
    LMPalette p = {0};
    p.dark = app.dark;
    p.tinted = app.tinted;
    p.accent = app.accent & 0xffffffu;
    p.onAccent = 0xffffff;
    p.star = 0xf0a42c;
    double tint = !app.tinted ? 0 : app.dark ? LMAccentTintDark : LMAccentTintLight;
#define LM_ROLE(name) (app.dark ? LMPaletteDark##name : LMPaletteLight##name)
    p.windowBg = LMMixHex(LM_ROLE(Window), p.accent, tint);
    p.sidebarBg = LMMixHex(LM_ROLE(Sidebar), p.accent, tint);
    p.headerBg = LMMixHex(LM_ROLE(Header), p.accent, tint);
    p.controlBg = LM_ROLE(Raised);
    p.canvas = LM_ROLE(Canvas);
    p.border = LM_ROLE(Rule);
    if (folio) {
        unsigned paper = [[folio objectForKey:@"paperRGB"] unsignedIntValue];
        double warmth = [[folio objectForKey:@"warmth"] doubleValue];
        paper = LMMixHex(paper, warmth < 0 ? 0x86baff : 0xffac58, fabs(warmth) * .16);
        NSString *finish = [folio objectForKey:@"treatment"];
        double strength = [finish isEqual:@"plain"] ? .85 : [finish isEqual:@"frosted"] ? .45 : .65;
        p.windowBg = LMMixHex(p.windowBg, paper, strength);
        p.sidebarBg = LMMixHex(p.sidebarBg, paper, .55);
        p.headerBg = LMMixHex(p.headerBg, paper, .55);
        p.controlBg = LMMixHex(p.controlBg, paper, .35);
    }
    p.outline = LMEnsureContrast(LM_ROLE(Outline), p.windowBg, p.dark, 3);
    p.ink = folio ? LMEnsureContrast([[folio objectForKey:@"inkRGB"] unsignedIntValue],
                                    p.windowBg, p.dark, 7) : LM_ROLE(Ink);
    p.muted = p.mutedStrong = LMEnsureContrast(LM_ROLE(Secondary), p.windowBg, p.dark, 4.5);
    p.headerInk = p.headerText = LMEnsureContrast(p.ink, p.headerBg, p.dark, 4.5);
    p.warning = LM_ROLE(Warning);
    p.critical = LM_ROLE(Danger);
    p.success = LM_ROLE(Success);
    p.accentFill = LMAccentForWhiteText(p.accent);
    p.criticalFill = LMAccentForWhiteText(LM_ROLE(DangerFill));
    p.accentPressed = LMMixHex(p.accentFill, 0, LMOpacityPressed);
    p.accentSoft = LMSelectionOnSurface(&p, p.controlBg, YES);
    unsigned text = p.accent == LMAccentSeed ? LM_ROLE(AccentText) : p.accent;
    p.accentText = LMAccentForSurfaceText(text, p.controlBg, p.dark);
    p.accentFocus = LMAccentForSurfaceText(text, p.windowBg, p.dark);
    p.accentBorder = LMEnsureContrast(p.accentFill, p.controlBg, p.dark, 3);
    p.buttonBg = LM_ROLE(Button);
    p.buttonBorder = LM_ROLE(ButtonEdge);
    p.fieldBg = LM_ROLE(Field);
    p.fieldBorder = LMEnsureContrast(LM_ROLE(FieldEdge), p.fieldBg, p.dark, 3);
#undef LM_ROLE

    // Additional AppKit parts have no independent tint. Keep their neutral
    // materials stable while the window, sidebar and header change.
    p.surfaceAltBg = p.dark ? 0x2b3140 : 0xf1f4fa;
    p.headerCellBg = p.dark ? 0x202531 : 0xeef2fa;
    p.segmentedBg = p.dark ? 0x1a1e27 : 0xeef1f7;
    p.segmentedSelectedBg = p.dark ? 0x2f3646 : p.controlBg;
    p.segmentedSelectedBorder = p.dark ? 0x454f65 : 0xd7deea;
    p.disabledButtonBg = p.dark ? 0x1e222b : 0xf1f3f7;
    p.disabledButtonBorder = p.dark ? 0x2c3240 : 0xe7eaf1;
    p.scrollerBg = p.dark ? 0x1a1e26 : 0xf4f6fa;
    p.scrollerKnob = p.outline;
    p.scrollerKnobActive = p.muted;
    p.scrollerArrow = p.muted;
    p.borderStrong = p.checkboxBorder = p.outline;
    p.track = p.dark ? 0x313849 : 0xe5eaf3;
    p.switchOffBg = p.outline;
    p.switchDisabledThumb = p.dark ? 0x8a94a8 : 0xffffff;
    p.disabledText = LMMixHex(p.controlBg, p.ink, LMOpacityDisabledInk);
    return p;
}

static inline LMPalette LMPaletteForAppearance(LMAppearance app) {
    return LMResolvePalette(app, nil);
}

static inline LMPalette LMPaletteCurrent(void) {
    static NSDictionary *lastFolio = nil;
    NSDictionary *folio = LMCurrentFolio();
    static BOOL hasCached = NO;
    static LMAppearance cachedApp = { NO, NO, LMDefaultAccentHex };
    static LMPalette cachedPal;
    LMAppearance now = LMAppearanceCurrent();
    if (!hasCached || lastFolio != folio || !LMAppearanceEqual(now, cachedApp)) {
        [lastFolio release];
        lastFolio = [folio retain];
        cachedApp = now;
        cachedPal = LMResolvePalette(now, folio);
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

// Text and line colors taken from this palette are already right for the
// appearance. Read as a literal of a light design, the light ink of dark
// appearance would pass for a pale divider and turn dark. The accent and
// danger fills are left out: as text or a line they do need a lighter tone.
static inline BOOL LMPaletteHasForeground(unsigned int hex, const LMPalette *p) {
    return hex == p->ink || hex == p->headerInk || hex == p->muted || hex == p->mutedStrong ||
        hex == p->headerText || hex == p->disabledText || hex == p->accentText || hex == p->accentFocus ||
        hex == p->warning || hex == p->critical || hex == p->success || hex == p->star;
}

static inline BOOL LMPaletteHasLine(unsigned int hex, const LMPalette *p) {
    return hex == p->border || hex == p->borderStrong || hex == p->outline ||
        hex == p->buttonBorder || hex == p->fieldBorder || LMPaletteHasForeground(hex, p);
}

static inline unsigned int LMMapForegroundHexForPalette(int rawHex, const LMPalette *p) {
    unsigned int hex = (unsigned int)(rawHex & 0xffffff);
    if (!p->dark && !p->tinted && p->accent == LMDefaultAccentHex) return hex;
    if (LMPaletteHasForeground(hex, p)) return hex;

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
    if (LMPaletteHasLine(hex, p)) return hex;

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
    if (hex == 0xffffff || LMPaletteHasForeground(hex, p)) return hex;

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
// The check of a checkbox that fills r. The theme's controls and Editor share it.
static inline NSBezierPath *LMCheckPath(NSRect r, BOOL flipped) {
    CGFloat side = MIN(NSWidth(r), NSHeight(r)), x = NSMidX(r), y = NSMidY(r), d = flipped ? -1 : 1;
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path setLineCapStyle:NSRoundLineCapStyle];
    [path setLineJoinStyle:NSRoundLineJoinStyle];
    [path moveToPoint:NSMakePoint(x-side*.26, y)];
    [path lineToPoint:NSMakePoint(x-side*.07, y-d*side*.18)];
    [path lineToPoint:NSMakePoint(x+side*.27, y+d*side*.20)];
    return path;
}
static inline NSColor *LMColorOnAccent(void) { return LMRawColor(LMPaletteCurrent().onAccent); }
static inline NSColor *LMColorButtonBg(void) { return LMRawColor(LMPaletteCurrent().buttonBg); }
static inline NSColor *LMColorButtonBorder(void) { return LMRawColor(LMPaletteCurrent().buttonBorder); }
static inline NSColor *LMColorFieldBg(void) { return LMRawColor(LMPaletteCurrent().fieldBg); }
static inline NSColor *LMColorFieldBorder(void) { return LMRawColor(LMPaletteCurrent().fieldBorder); }

static inline NSBezierPath *LMAsymmetricRoundedRect(NSRect r, CGFloat tl, CGFloat tr, CGFloat br, CGFloat bl) {
    CGFloat x0 = NSMinX(r), x1 = NSMaxX(r), y0 = NSMinY(r), y1 = NSMaxY(r);
    CGFloat cap = MIN(NSWidth(r), NSHeight(r)) * 0.5;
    tl = MAX(0, MIN(cap, tl));
    tr = MAX(0, MIN(cap, tr));
    br = MAX(0, MIN(cap, br));
    bl = MAX(0, MIN(cap, bl));
    const CGFloat k = 0.55228475;
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint(x0 + tl, y0)];
    [path lineToPoint:NSMakePoint(x1 - tr, y0)];
    if (tr > 0) [path curveToPoint:NSMakePoint(x1, y0 + tr)
        controlPoint1:NSMakePoint(x1 - tr + tr * k, y0)
        controlPoint2:NSMakePoint(x1, y0 + tr - tr * k)];
    [path lineToPoint:NSMakePoint(x1, y1 - br)];
    if (br > 0) [path curveToPoint:NSMakePoint(x1 - br, y1)
        controlPoint1:NSMakePoint(x1, y1 - br + br * k)
        controlPoint2:NSMakePoint(x1 - br + br * k, y1)];
    [path lineToPoint:NSMakePoint(x0 + bl, y1)];
    if (bl > 0) [path curveToPoint:NSMakePoint(x0, y1 - bl)
        controlPoint1:NSMakePoint(x0 + bl - bl * k, y1)
        controlPoint2:NSMakePoint(x0, y1 - bl + bl * k)];
    [path lineToPoint:NSMakePoint(x0, y0 + tl)];
    if (tl > 0) [path curveToPoint:NSMakePoint(x0 + tl, y0)
        controlPoint1:NSMakePoint(x0, y0 + tl - tl * k)
        controlPoint2:NSMakePoint(x0 + tl - tl * k, y0)];
    [path closePath];
    return path;
}

// ---- Existing LumenKit API (preserved signatures, appearance-aware) ----

static inline NSColor *LMColor(int hex) {
    LMPalette p = LMPaletteCurrent();
    return LMRawColor(LMMapDirectColorHexForPalette(hex, &p));
}

enum {
    LMTypeOpticalDisplayMin = LMSizeOpticalDisplayMin,
    LMTypeRegularWeight = LMTypeLabelWeight,
    LMTypeSemiBoldWeight = LMTypeActionWeight,
    LMTypeBoldWeight = 700
};

// Prefer explicit static faces. GNUstep backends need not implement variable axes.
static inline NSFont *LMFontWeight(CGFloat size, int weight) {
    CGFloat pt = size > 0 ? size : (CGFloat)LMTypeLabelSize;
    BOOL display = pt >= LMTypeOpticalDisplayMin;
    static NSString *const text[] = {@"GoogleSansFlex-Regular", @"GoogleSansFlex-Medium",
        @"GoogleSansFlex-SemiBold", @"GoogleSansFlex-Bold"};
    static NSString *const titles[] = {@"GoogleSansFlexDisplay-Regular", @"GoogleSansFlexDisplay-Medium",
        @"GoogleSansFlexDisplay-SemiBold", @"GoogleSansFlexDisplay-Bold"};
    static NSString *const fallback[] = {@"Inter-Regular", @"Inter-Medium", @"Inter-SemiBold", @"Inter-Bold"};
    int i = weight >= 650 ? 3 : weight >= 550 ? 2 : weight >= 450 ? 1 : 0;
    NSString *family = [LMCurrentFolio() objectForKey:display ? @"heading" : @"font"];
    if ([family length] && ![family isEqual:@"Google Sans Flex"]) {
        NSFont *chosen = [[NSFontManager sharedFontManager] fontWithFamily:family
            traits:i >= 2 ? NSBoldFontMask : 0 weight:i >= 2 ? 9 : 5 size:pt];
        if (chosen) return chosen;
    }
    NSFont *font = display ? [NSFont fontWithName:titles[i] size:pt] : nil;
    return font ?: [NSFont fontWithName:text[i] size:pt] ?: [NSFont fontWithName:fallback[i] size:pt]
        ?: (i >= 2 ? [NSFont boldSystemFontOfSize:pt] : [NSFont systemFontOfSize:pt]);
}

static inline NSFont *LMCodeFont(CGFloat size, BOOL bold) {
    return [NSFont fontWithName:bold ? @"GeistMono-Bold" : @"GeistMono-Regular" size:size]
        ?: [NSFont userFixedPitchFontOfSize:size] ?: LMFontWeight(size, LMTypeCodeWeight);
}

static inline NSFont *LMItalicFont(CGFloat size, BOOL bold) {
    return [NSFont fontWithName:bold ? @"GoogleSansFlex-SemiBoldItalic" : @"GoogleSansFlex-Italic" size:size]
        ?: [NSFont fontWithName:bold ? @"Inter-SemiBoldItalic" : @"Inter-Italic" size:size]
        ?: LMFontWeight(size, bold ? LMTypeSemiBoldWeight : LMTypeRegularWeight);
}

static inline NSFont *LMFont(CGFloat size, BOOL bold) {
    return LMFontWeight(size, bold ? LMTypeSemiBoldWeight : LMTypeRegularWeight);
}

// Reserve horizontal label width using the maximum reachable font weight so
// hover, press, and selection weight shifts cause 0.0 units of layout shift.
static inline CGFloat LMStableTextWidth(NSString *text, CGFloat size, int maxWeight) {
    if (![text length]) return 0.0;
    static const int weights[] = { LMTypeRegularWeight, LMTypeMediumWeight, LMTypeSemiBoldWeight, LMTypeBoldWeight };
    int cap = MAX(LMTypeRegularWeight, maxWeight);
    CGFloat widest = 0.0;
    for (size_t i = 0; i < sizeof(weights) / sizeof(weights[0]); i++) {
        if (weights[i] > cap) break;
        NSFont *font = LMFontWeight(size, weights[i]);
        NSDictionary *attrs = [NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName];
        CGFloat w = ceil([text sizeWithAttributes:attrs].width);
        if (w > widest) widest = w;
    }
    return widest;
}

static inline CGFloat LMTabularDigitAdvance(NSFont *font) {
    NSFont *resolved = font ?: LMFont(LMTypeLabelSize, NO);
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:resolved forKey:NSFontAttributeName];
    CGFloat maxW = 0.0;
    for (unichar d = '0'; d <= '9'; d++) {
        NSString *digit = [NSString stringWithCharacters:&d length:1];
        CGFloat w = [digit sizeWithAttributes:attrs].width;
        if (w > maxW) maxW = w;
    }
    return ceil(maxW);
}

static inline BOOL lmIsASCIIDigitRange(NSString *text, NSRange r) {
    if (r.length != 1) return NO;
    unichar c = [text characterAtIndex:r.location];
    return c >= '0' && c <= '9';
}

// Measure live numeric strings with ASCII digits on a uniform tabular cell advance
// while keeping natural kerning across non-digit runs (colons, units, prose).
static inline NSSize LMMeasureTabularString(NSString *text, NSDictionary *attrs) {
    if (![text length]) return NSZeroSize;
    NSFont *font = [attrs objectForKey:NSFontAttributeName] ?: LMFont(LMTypeLabelSize, NO);
    CGFloat digitAdv = LMTabularDigitAdvance(font);
    CGFloat width = 0.0;
    NSUInteger len = [text length];
    NSUInteger idx = 0;
    while (idx < len) {
        NSRange seq = [text rangeOfComposedCharacterSequenceAtIndex:idx];
        if (lmIsASCIIDigitRange(text, seq)) {
            width += digitAdv;
            idx = NSMaxRange(seq);
            continue;
        }
        NSUInteger runStart = idx;
        idx = NSMaxRange(seq);
        while (idx < len) {
            NSRange next = [text rangeOfComposedCharacterSequenceAtIndex:idx];
            if (lmIsASCIIDigitRange(text, next)) break;
            idx = NSMaxRange(next);
        }
        NSString *run = [text substringWithRange:NSMakeRange(runStart, idx - runStart)];
        width += [run sizeWithAttributes:attrs].width;
    }
    CGFloat height = [text sizeWithAttributes:attrs].height;
    if (height <= 0.0) height = [font defaultLineHeightForFont];
    return NSMakeSize(width, height);
}

static inline void LMDrawTabularString(NSString *text, NSPoint point, NSDictionary *attrs) {
    if (![text length]) return;
    NSFont *font = [attrs objectForKey:NSFontAttributeName] ?: LMFont(LMTypeLabelSize, NO);
    CGFloat digitAdv = LMTabularDigitAdvance(font);
    CGFloat x = point.x;
    NSUInteger len = [text length];
    NSUInteger idx = 0;
    while (idx < len) {
        NSRange seq = [text rangeOfComposedCharacterSequenceAtIndex:idx];
        if (lmIsASCIIDigitRange(text, seq)) {
            NSString *digit = [text substringWithRange:seq];
            CGFloat dw = [digit sizeWithAttributes:attrs].width;
            [digit drawAtPoint:NSMakePoint(x + floor((digitAdv - dw) * 0.5), point.y) withAttributes:attrs];
            x += digitAdv;
            idx = NSMaxRange(seq);
            continue;
        }
        NSUInteger runStart = idx;
        idx = NSMaxRange(seq);
        while (idx < len) {
            NSRange next = [text rangeOfComposedCharacterSequenceAtIndex:idx];
            if (lmIsASCIIDigitRange(text, next)) break;
            idx = NSMaxRange(next);
        }
        NSString *run = [text substringWithRange:NSMakeRange(runStart, idx - runStart)];
        [run drawAtPoint:NSMakePoint(x, point.y) withAttributes:attrs];
        x += [run sizeWithAttributes:attrs].width;
    }
}

static inline NSString *LMFitTabular(NSString *s, CGFloat width, NSDictionary *attrs) {
    if (LMMeasureTabularString(s, attrs).width <= width) return s;
    CGFloat remaining = width - LMMeasureTabularString(@"…", attrs).width;
    if (remaining < 0) return @"";
    NSUInteger low = 0, high = [s length];
    while (low < high) {
        NSUInteger mid = low + (high - low + 1) / 2;
        NSUInteger end = NSMaxRange([s rangeOfComposedCharacterSequenceAtIndex:mid - 1]);
        if (LMMeasureTabularString([s substringToIndex:end], attrs).width <= remaining) low = end;
        else high = mid - 1;
    }
    return [[s substringToIndex:low] stringByAppendingString:@"…"];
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

// Strip a trailing prose ellipsis (e.g., from 40-char scratch titles) before
// fitting or soft-fading an overflowing tab label so tabs never show two "…".
static inline NSString *LMTabLabelSanitize(NSString *s, BOOL *outStripped) {
    if (outStripped) *outStripped = NO;
    if (![s length]) return @"";
    NSRange preDot = [s rangeOfString:@"… · " options:NSBackwardsSearch];
    if (preDot.location != NSNotFound) {
        if (outStripped) *outStripped = YES;
        return [NSString stringWithFormat:@"%@%@",
                [s substringToIndex:preDot.location],
                [s substringFromIndex:preDot.location + 1]];
    }
    if ([s hasSuffix:@"…"] && [s length] > 1) {
        if (outStripped) *outStripped = YES;
        return [s substringToIndex:[s length] - 1];
    }
    return s;
}

// Fit a tab title that carries a structured trailing identifier:
//  1. Explicit middle-dot disambiguator ("Untitled · 3", "README.md · docs")
//  2. Terminal ordinal + path/host ("7  nick@z16: ~/Work/terminal") or slash path
//  3. Short file extension ("Historical-Metrics.md") when >= 5 stem chars fit
// Returns nil when the title is plain prose, a single word, or too narrow for an
// extension suffix, allowing LMDrawTabLabel to soft-fade clip without an ellipsis
// and LMFitTabLabel to fall back to leading truncation.
static inline NSString *LMTabLabelFitStructured(NSString *raw, CGFloat width,
                                                CGFloat restingWidth,
                                                NSDictionary *attrs) {
    if (![raw length] || width < 1.0) return @"";
    if ([raw sizeWithAttributes:attrs].width <= width) return raw;
    CGFloat ellW = [@"…" sizeWithAttributes:attrs].width;
    if (width <= ellW + 4.0) return nil;

    BOOL strippedProse = NO;
    NSString *s = LMTabLabelSanitize(raw, &strippedProse);
    NSUInteger len = [s length];
    if (len < 4) return nil;

    NSUInteger ordEnd = 0;
    while (ordEnd < len && ordEnd < 4) {
        unichar ch = [s characterAtIndex:ordEnd];
        if (ch >= '0' && ch <= '9') ordEnd++;
        else break;
    }
    BOOL hasOrd = (ordEnd > 0 && ordEnd < len && [s characterAtIndex:ordEnd] == ' ');

    // 1. Explicit " · <context>" disambiguator (front-heavy stem + preserved suffix).
    // Skip for Terminal ordinal titles whose context carries a path or " — " separator
    // so host/container names keep their full prefix in Branch 2 below.
    NSRange midDot = [s rangeOfString:@" · " options:NSBackwardsSearch];
    NSString *midCtx = (midDot.location != NSNotFound && NSMaxRange(midDot) < len)
        ? [s substringFromIndex:NSMaxRange(midDot)]
        : nil;
    BOOL isOrdPathContext = hasOrd && midCtx &&
        ([midCtx rangeOfString:@"/"].location != NSNotFound ||
         [midCtx rangeOfString:@" — "].location != NSNotFound);
    if (!isOrdPathContext && midDot.location != NSNotFound && midDot.location > 0 && NSMaxRange(midDot) < len) {
        NSString *stem = [s substringToIndex:midDot.location];
        NSString *tail = [s substringFromIndex:midDot.location];
        CGFloat avail = width - ellW;
        if ([tail sizeWithAttributes:attrs].width > avail * 0.52) {
            NSString *ctx = midCtx;
            NSString *lastComp = [ctx lastPathComponent];
            if ([lastComp length] && ![lastComp isEqual:ctx]) {
                tail = [@" · " stringByAppendingString:lastComp];
            }
        }
        if ([tail sizeWithAttributes:attrs].width <= avail) {
            NSUInteger left = 0, stemLen = [stem length];
            while (left < stemLen) {
                NSUInteger next = NSMaxRange([stem rangeOfComposedCharacterSequenceAtIndex:left]);
                NSString *trial = [NSString stringWithFormat:@"%@…%@", [stem substringToIndex:next], tail];
                if ([trial sizeWithAttributes:attrs].width <= width) left = next;
                else break;
            }
            if (left > 0) {
                return [NSString stringWithFormat:@"%@…%@", [stem substringToIndex:left], tail];
            }
        }
    }

    // 2. Terminal ordinal/host/path titles ("7  nick@z16: ~/Work/terminal", "a/b/c").
    BOOL hasPath = ([s rangeOfString:@"/"].location != NSNotFound);
    BOOL isTerminalStyle = !strippedProse && (hasPath ||
        (hasOrd && ([s rangeOfString:@" — "].location != NSNotFound ||
                    [s rangeOfString:@": "].location != NSNotFound)));
    if (isTerminalStyle && width >= 48.0 && len >= 6) {
        CGFloat avail = width - ellW;
        CGFloat prefixBudget = avail * 0.38;
        if (hasOrd) {
            ordEnd++;
            CGFloat ordW = [[s substringToIndex:ordEnd] sizeWithAttributes:attrs].width;
            if (ordW <= avail * 0.55) prefixBudget = MAX(prefixBudget, ordW);
        }
        NSUInteger left = 0;
        while (left < len) {
            NSUInteger next = NSMaxRange([s rangeOfComposedCharacterSequenceAtIndex:left]);
            if (next >= len) break;
            CGFloat w = [[s substringToIndex:next] sizeWithAttributes:attrs].width;
            if (w <= prefixBudget || (left == 0 && w <= avail)) left = next;
            else break;
        }
        NSUInteger right = len;
        NSString *prefix = [s substringToIndex:left];
        while (right > left) {
            NSUInteger prev = [s rangeOfComposedCharacterSequenceAtIndex:right - 1].location;
            if (prev <= left) break;
            NSString *trial = [NSString stringWithFormat:@"%@…%@", prefix, [s substringFromIndex:prev]];
            if ([trial sizeWithAttributes:attrs].width <= width) right = prev;
            else break;
        }
        NSString *suffix = [s substringFromIndex:right];
        while (left < right) {
            NSUInteger next = NSMaxRange([s rangeOfComposedCharacterSequenceAtIndex:left]);
            if (next >= right) break;
            NSString *trial = [NSString stringWithFormat:@"%@…%@", [s substringToIndex:next], suffix];
            if ([trial sizeWithAttributes:attrs].width <= width) left = next;
            else break;
        }
        NSString *result = [NSString stringWithFormat:@"%@…%@", [s substringToIndex:left], suffix];
        if ([result sizeWithAttributes:attrs].width <= width) return result;
    }

    // 3. Filename with a short extension (1-5 ASCII alnum chars, >= 1 letter).
    // Skip middle ellipsis if the title came from truncated scratch prose or if it
    // already fits in restingWidth (so hover-revealing Close soft-fades instead of reflowing).
    if (!strippedProse && !(restingWidth > width && [raw sizeWithAttributes:attrs].width <= restingWidth)) {
        NSRange extDot = [s rangeOfString:@"." options:NSBackwardsSearch];
        if (extDot.location != NSNotFound && extDot.location >= 5 && extDot.location + 1 < len) {
            NSString *ext = [s substringFromIndex:extDot.location + 1];
            NSUInteger extLen = [ext length];
            BOOL validExt = (extLen >= 1 && extLen <= 5);
            BOOL hasLetter = NO;
            for (NSUInteger i = 0; validExt && i < extLen; i++) {
                unichar c = [ext characterAtIndex:i];
                if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) hasLetter = YES;
                else if (!(c >= '0' && c <= '9')) validExt = NO;
            }
            if (validExt && hasLetter) {
                NSString *stem = [s substringToIndex:extDot.location];
                NSString *suffix = [s substringFromIndex:extDot.location];
                NSUInteger left = 0, chars = 0, stemLen = [stem length];
                while (left < stemLen) {
                    NSUInteger next = NSMaxRange([stem rangeOfComposedCharacterSequenceAtIndex:left]);
                    NSString *trial = [NSString stringWithFormat:@"%@…%@", [stem substringToIndex:next], suffix];
                    if ([trial sizeWithAttributes:attrs].width <= width) {
                        left = next;
                        chars++;
                    } else {
                        break;
                    }
                }
                if (chars >= 5) {
                    CGFloat stemW = [[stem substringToIndex:left] sizeWithAttributes:attrs].width;
                    if (stemW >= (width - ellW) * 0.48) {
                        return [NSString stringWithFormat:@"%@…%@", [stem substringToIndex:left], suffix];
                    }
                }
            }
        }
    }
    return nil;
}

static inline NSString *LMFitTabLabel(NSString *s, CGFloat width, NSDictionary *attrs) {
    if (![s length] || width < 1) return @"";
    if ([s sizeWithAttributes:attrs].width <= width) return s;
    NSString *structured = LMTabLabelFitStructured(s, width, 0.0, attrs);
    if (structured) return structured;
    return LMFit(LMTabLabelSanitize(s, NULL), width, attrs);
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

// Draw text using an already-resolved semantic color without legacy hex remapping.
static inline void LMDrawLabel(NSString *s, NSRect rect, NSFont *font, NSColor *color) {
    if (![s length] || NSWidth(rect) < 1 || !color) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font ?: LMFont(LMTypeBodySize, NO), NSFontAttributeName,
        color, NSForegroundColorAttributeName, nil];
    [LMFit(s, NSWidth(rect), attrs) drawInRect:rect withAttributes:attrs];
}

// Loaded in LumenStep sessions.
@interface NSView (LMDesktopHeader)
// Reserve LMSizeHeader once. The runtime header owns window gestures.
- (void)setHeaderStripVisible:(BOOL)visible integrated:(BOOL)integrated;
+ (void)attachTo:(NSView *)surface title:(NSString *)title;
@end

static inline Class LMHeaderClass(void) {
    static Class header;
    if (!header && getenv("LUMEN_DESKTOP"))
        header = [[NSBundle bundleWithPath:(getenv("LUMEN_INSTALLED") ? @"/usr/lib/lumenstep/opt/LumenHeader.bundle" : @"/opt/LumenHeader.bundle")] principalClass];
    return header;
}

// The window owns its identity and optional, non-destructive document actions.
@interface NSWindow (LMHeaderDocument)
- (NSString *)lumenDocumentTitle;
// YES for a title in someone's own words, which shortens at its end. A filename shortens in the middle.
- (BOOL)lumenDocumentTitleIsProse;
- (NSMenu *)lumenDocumentMenu;
@end

// Optional hook implemented by LumenTheme to clear hover on newly occluded views.
@interface NSWindow (LMOccludedTrackingBridge)
- (void)lumenRefreshOccludedTracking;
@end

static inline void LMWindowRefreshOccludedTracking(NSWindow *owner) {
    if (owner && [owner respondsToSelector:@selector(lumenRefreshOccludedTracking)]) {
        [owner lumenRefreshOccludedTracking];
    }
}

static inline BOOL LMViewAcceptsPointerAtWindowPoint(NSView *view, NSPoint windowPoint) {
    NSWindow *owner = view ? [view window] : nil;
    NSView *content = owner ? [owner contentView] : nil;
    if (!content) return NO;
    NSView *frameView = [content superview] ?: content;
    NSPoint cpt = frameView ? [frameView convertPoint:windowPoint fromView:nil] : windowPoint;
    NSView *hit = [content hitTest:cpt];
    return hit != nil && (hit == view || [hit isDescendantOf:view]);
}

@interface NSObject (LMSheetActiveProbe)
+ (id)activeIn:(NSWindow *)owner;
- (NSString *)accessibilityRole;
@end

static inline BOOL LMWindowHasActiveSheet(NSWindow *owner) {
    if (!owner) return NO;
    Class reviewCls = NSClassFromString(@"LMReview");
    if (reviewCls && [reviewCls respondsToSelector:@selector(activeIn:)] && [reviewCls activeIn:owner]) {
        return YES;
    }
    Class printCls = NSClassFromString(@"LMPrintSheet");
    if (printCls && [printCls respondsToSelector:@selector(activeIn:)] && [printCls activeIn:owner]) {
        return YES;
    }
    NSView *content = [owner contentView];
    if (!content) return NO;
    NSArray *subs = [content subviews];
    for (NSUInteger i = [subs count]; i > 0; i--) {
        NSView *sub = [subs objectAtIndex:i - 1];
        if ([sub isHidden]) continue;
        if ((reviewCls && [sub isKindOfClass:reviewCls]) || (printCls && [sub isKindOfClass:printCls])) continue;
        if ([sub respondsToSelector:@selector(accessibilityRole)] &&
            [[sub accessibilityRole] isEqual:NSAccessibilitySheetRole]) {
            return YES;
        }
    }
    return NO;
}

// Leading and trailing horizontal reservations in a 48-unit unified header.
static inline BOOL LMViewIsRTL(NSView *view) {
    for (NSView *v = view; v; v = [v superview]) {
        if ([v userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft) return YES;
    }
    return NO;
}

// Keep a focused field editor synchronized during live Light/Dark switches.
static inline void LMSyncTextFieldEditor(NSTextField *field) {
    NSText *editor = field ? [field currentEditor] : nil;
    if (!editor) return;
    if ([field textColor]) {
        [editor setTextColor:[field textColor]];
        if ([editor respondsToSelector:@selector(setInsertionPointColor:)])
            [(NSTextView *)editor setInsertionPointColor:[field textColor]];
    }
    [editor setDrawsBackground:[field drawsBackground]];
    if ([field backgroundColor]) [editor setBackgroundColor:[field backgroundColor]];
}

// Override GNUstep's default #0000ff link styling so dark/accented surfaces keep contrast.
static inline void LMConfigureTextViewLinks(NSTextView *textView, LMPalette p) {
    if (!textView || ![textView respondsToSelector:@selector(setLinkTextAttributes:)]) return;
    [textView setLinkTextAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
        LMRawColor(p.accentText), NSForegroundColorAttributeName,
        [NSNumber numberWithInt:NSUnderlineStyleSingle], NSUnderlineStyleAttributeName,
        [NSCursor pointingHandCursor], NSCursorAttributeName, nil]];
}

static inline CGFloat LMHeaderLeadingInset(void) {
    return LMSizeHeaderInset + LMSizeTarget + LMSpace2; // 48: 8 + 32 [AppMenu] + 8 gap
}
static inline CGFloat LMHeaderControlsInset(void) {
    return LMSizeHeaderInset + 3*LMSizeTarget + LMSpace3; // 116: 8 + 64 [Min|Max] + 12 gap + 32 [Close]
}

// Keep an uninterrupted drag target between app controls and window controls.
// A strip that cannot fit at its intrinsic height/width uses its ordinary row.
static inline NSRect LMHeaderStripFrame(CGFloat width, CGFloat height, CGFloat minimum, BOOL rtl) {
    CGFloat leading = LMHeaderLeadingInset();
    CGFloat trailing = LMHeaderControlsInset() + LMSizeDragMin;
    CGFloat available = width - leading - trailing;
    if (height > LMSizeHeader || available < minimum) return NSZeroRect;
    return NSMakeRect(rtl ? trailing : leading, floor((LMSizeHeader-height)/2), available, height);
}

// An integrated strip should only claim its controls. Unused space belongs
// to the header below, including the blank part of a scrolling tab list.
static inline NSView *LMHeaderStripHit(NSView *strip, NSView *hit) {
    if (!hit || NSMinY([strip frame]) >= LMSizeHeader || !LMHeaderClass()) return hit;
    if (hit == strip) return nil;
    if ([strip isKindOfClass:[NSScrollView class]]) {
        NSScrollView *scroll = (NSScrollView *)strip;
        if (hit == [scroll contentView] || hit == [scroll documentView]) return nil;
    }
    return hit;
}

// Call on layout, including when hiding tabs. Preserve standalone and older
// runtime layouts. Returns the height consumed BELOW the window header.
static inline CGFloat LMLayoutHeaderStrip(NSView *surface, NSView *strip, BOOL visible,
                                           CGFloat y, CGFloat height, CGFloat minimum) {
    CGFloat width = NSWidth([surface bounds]);
    NSRect frame = NSZeroRect;
    for (NSView *view in [surface subviews]) {
        if (![view respondsToSelector:@selector(setHeaderStripVisible:integrated:)]) continue;
        if (visible)
            frame = LMHeaderStripFrame(width,height,minimum,
                [surface userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft);
        [view setHeaderStripVisible:visible integrated:!NSIsEmptyRect(frame)];
        break;
    }
    [strip setHidden:!visible];
    if (!visible) return 0;
    BOOL separate = NSIsEmptyRect(frame);
    [strip setFrame:separate ? NSMakeRect(0,y,width,height) : frame];
    return separate ? height : 0;
}
