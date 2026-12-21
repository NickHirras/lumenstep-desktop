// SPDX-License-Identifier: GPL-2.0-or-later
// Caret-anchored Quick Insert utility for Emoji, Unicode Symbols,
// Recent Captures, and Inline Math & Unit Conversions.
#define _GNU_SOURCE
#import "../kit/LumenUtility.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenMenu.h"
#include <cairo/cairo.h>
#include <ctype.h>
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <png.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif
#ifndef M_E
#define M_E 2.71828182845904523536
#endif

typedef enum {
    QIModeAll = 0,
    QIModeSymbols = 1,
    QIModeEmoji = 2,
    QIModeCaptures = 3
} QIMode;

typedef enum {
    QIItemSymbol = 0,
    QIItemEmoji = 1,
    QIItemCapture = 2
} QIItemKind;

// ============================================================================
// 1. Safe Inline Math, Unit & Base Conversion Evaluator
// ============================================================================

typedef struct {
    BOOL matched;
    char value[128];
    char equation[400];
    char detail[128];
} QICalcResult;

typedef enum {
    UFNone = 0,
    UFTemp,
    UFLength,
    UFMass,
    UFData,
    UFVolume,
    UFTime,
    UFSpeed,
    UFAngle
} UnitFamily;

typedef struct {
    const char *token;
    const char *canonical;
    UnitFamily family;
    double scale;      // To family base unit (ignored for temp)
    BOOL caseSensitive;
} UnitDef;

static const UnitDef kUnits[] = {
    // Temperature (converted explicitly)
    {"c", "°C", UFTemp, 1.0, NO},
    {"°c", "°C", UFTemp, 1.0, NO},
    {"celsius", "°C", UFTemp, 1.0, NO},
    {"f", "°F", UFTemp, 1.0, NO},
    {"°f", "°F", UFTemp, 1.0, NO},
    {"fahrenheit", "°F", UFTemp, 1.0, NO},
    {"k", "K", UFTemp, 1.0, NO},
    {"kelvin", "K", UFTemp, 1.0, NO},

    // Length (base: meter)
    {"mm", "mm", UFLength, 0.001, NO},
    {"millimeter", "mm", UFLength, 0.001, NO},
    {"millimeters", "mm", UFLength, 0.001, NO},
    {"cm", "cm", UFLength, 0.01, NO},
    {"centimeter", "cm", UFLength, 0.01, NO},
    {"centimeters", "cm", UFLength, 0.01, NO},
    {"m", "m", UFLength, 1.0, NO},
    {"meter", "m", UFLength, 1.0, NO},
    {"meters", "m", UFLength, 1.0, NO},
    {"km", "km", UFLength, 1000.0, NO},
    {"kilometer", "km", UFLength, 1000.0, NO},
    {"kilometers", "km", UFLength, 1000.0, NO},
    {"in", "in", UFLength, 0.0254, NO},
    {"inch", "in", UFLength, 0.0254, NO},
    {"inches", "in", UFLength, 0.0254, NO},
    {"ft", "ft", UFLength, 0.3048, NO},
    {"foot", "ft", UFLength, 0.3048, NO},
    {"feet", "ft", UFLength, 0.3048, NO},
    {"yd", "yd", UFLength, 0.9144, NO},
    {"yard", "yd", UFLength, 0.9144, NO},
    {"yards", "yd", UFLength, 0.9144, NO},
    {"mi", "mi", UFLength, 1609.344, NO},
    {"mile", "mi", UFLength, 1609.344, NO},
    {"miles", "mi", UFLength, 1609.344, NO},
    {"nmi", "nmi", UFLength, 1852.0, NO},

    // Mass (base: kilogram)
    {"mg", "mg", UFMass, 1e-6, NO},
    {"g", "g", UFMass, 0.001, NO},
    {"gram", "g", UFMass, 0.001, NO},
    {"grams", "g", UFMass, 0.001, NO},
    {"kg", "kg", UFMass, 1.0, NO},
    {"kilogram", "kg", UFMass, 1.0, NO},
    {"kilograms", "kg", UFMass, 1.0, NO},
    {"oz", "oz", UFMass, 0.028349523125, NO},
    {"ounce", "oz", UFMass, 0.028349523125, NO},
    {"ounces", "oz", UFMass, 0.028349523125, NO},
    {"lb", "lb", UFMass, 0.45359237, NO},
    {"lbs", "lb", UFMass, 0.45359237, NO},
    {"pound", "lb", UFMass, 0.45359237, NO},
    {"pounds", "lb", UFMass, 0.45359237, NO},
    {"t", "t", UFMass, 1000.0, NO},
    {"tonne", "t", UFMass, 1000.0, NO},
    {"tonnes", "t", UFMass, 1000.0, NO},

    // Data (base: byte; SI vs IEC)
    {"b", "b", UFData, 0.125, YES},
    {"bit", "b", UFData, 0.125, NO},
    {"bits", "b", UFData, 0.125, NO},
    {"Kb", "Kb", UFData, 125.0, YES},
    {"Mb", "Mb", UFData, 125000.0, YES},
    {"Gb", "Gb", UFData, 125000000.0, YES},
    {"B", "B", UFData, 1.0, YES},
    {"byte", "B", UFData, 1.0, NO},
    {"bytes", "B", UFData, 1.0, NO},
    {"KB", "KB", UFData, 1000.0, YES},
    {"kB", "KB", UFData, 1000.0, YES},
    {"MB", "MB", UFData, 1e6, YES},
    {"GB", "GB", UFData, 1e9, YES},
    {"TB", "TB", UFData, 1e12, YES},
    {"KiB", "KiB", UFData, 1024.0, NO},
    {"MiB", "MiB", UFData, 1048576.0, NO},
    {"GiB", "GiB", UFData, 1073741824.0, NO},
    {"TiB", "TiB", UFData, 1099511627776.0, NO},

    // Volume (base: liter)
    {"ml", "mL", UFVolume, 0.001, NO},
    {"l", "L", UFVolume, 1.0, NO},
    {"liter", "L", UFVolume, 1.0, NO},
    {"liters", "L", UFVolume, 1.0, NO},
    {"floz", "fl oz", UFVolume, 0.0295735295625, NO},
    {"cup", "cup", UFVolume, 0.2365882365, NO},
    {"cups", "cup", UFVolume, 0.2365882365, NO},
    {"pt", "pt", UFVolume, 0.473176473, NO},
    {"qt", "qt", UFVolume, 0.946352946, NO},
    {"gal", "gal", UFVolume, 3.785411784, NO},
    {"gallon", "gal", UFVolume, 3.785411784, NO},
    {"gallons", "gal", UFVolume, 3.785411784, NO},

    // Time (base: second)
    {"ms", "ms", UFTime, 0.001, NO},
    {"s", "s", UFTime, 1.0, NO},
    {"sec", "s", UFTime, 1.0, NO},
    {"secs", "s", UFTime, 1.0, NO},
    {"min", "min", UFTime, 60.0, NO},
    {"mins", "min", UFTime, 60.0, NO},
    {"h", "h", UFTime, 3600.0, NO},
    {"hr", "h", UFTime, 3600.0, NO},
    {"hrs", "h", UFTime, 3600.0, NO},
    {"d", "d", UFTime, 86400.0, NO},
    {"day", "d", UFTime, 86400.0, NO},
    {"days", "d", UFTime, 86400.0, NO},

    // Speed (base: m/s)
    {"m/s", "m/s", UFSpeed, 1.0, NO},
    {"km/h", "km/h", UFSpeed, 1000.0 / 3600.0, NO},
    {"kph", "km/h", UFSpeed, 1000.0 / 3600.0, NO},
    {"mph", "mph", UFSpeed, 1609.344 / 3600.0, NO},
    {"kn", "kn", UFSpeed, 1852.0 / 3600.0, NO},
    {"knot", "kn", UFSpeed, 1852.0 / 3600.0, NO},
    {"knots", "kn", UFSpeed, 1852.0 / 3600.0, NO},

    // Angle (base: degree)
    {"deg", "°", UFAngle, 1.0, NO},
    {"rad", "rad", UFAngle, 180.0 / M_PI, NO},
};

static const UnitDef *qiFindUnit(const char *tok) {
    if (!tok || !*tok) return NULL;
    for (size_t i = 0; i < sizeof(kUnits) / sizeof(kUnits[0]); i++) {
        if (kUnits[i].caseSensitive) {
            if (strcmp(tok, kUnits[i].token) == 0) return &kUnits[i];
        } else {
            if (strcasecmp(tok, kUnits[i].token) == 0) return &kUnits[i];
        }
    }
    return NULL;
}

static int qiFindBase(const char *tok) {
    if (!tok || !*tok) return 0;
    if (!strcasecmp(tok, "hex") || !strcasecmp(tok, "hexadecimal")) return 16;
    if (!strcasecmp(tok, "dec") || !strcasecmp(tok, "decimal")) return 10;
    if (!strcasecmp(tok, "bin") || !strcasecmp(tok, "binary")) return 2;
    if (!strcasecmp(tok, "oct") || !strcasecmp(tok, "octal")) return 8;
    return 0;
}

typedef struct {
    const char *p;
    BOOL ok;
    BOOL hasOp;
    BOOL hasBaseLiteral;
    int depth;
} MathParser;

static void mpSkip(MathParser *mp) {
    while (*mp->p && isspace((unsigned char)*mp->p)) mp->p++;
}

static double mpExpr(MathParser *mp);

static double mpNumber(MathParser *mp) {
    mpSkip(mp);
    const char *start = mp->p;
    if (start[0] == '0' && (start[1] == 'x' || start[1] == 'X')) {
        mp->p += 2;
        const char *digits = mp->p;
        unsigned long long v = 0;
        while (isxdigit((unsigned char)*mp->p)) {
            char c = *mp->p++;
            unsigned d = (c <= '9') ? (unsigned)(c - '0') : (unsigned)(tolower((unsigned char)c) - 'a' + 10);
            if (v > (0x1ffffffffffffULL)) { mp->ok = NO; return 0; }
            v = v * 16ULL + d;
        }
        if (mp->p == digits) { mp->ok = NO; return 0; }
        mp->hasBaseLiteral = YES;
        return (double)v;
    }
    if (start[0] == '0' && (start[1] == 'b' || start[1] == 'B')) {
        mp->p += 2;
        const char *digits = mp->p;
        unsigned long long v = 0;
        while (*mp->p == '0' || *mp->p == '1') {
            if (v > (0x1ffffffffffffULL)) { mp->ok = NO; return 0; }
            v = v * 2ULL + (unsigned)(*mp->p++ - '0');
        }
        if (mp->p == digits) { mp->ok = NO; return 0; }
        mp->hasBaseLiteral = YES;
        return (double)v;
    }
    if (start[0] == '0' && (start[1] == 'o' || start[1] == 'O')) {
        mp->p += 2;
        const char *digits = mp->p;
        unsigned long long v = 0;
        while (*mp->p >= '0' && *mp->p <= '7') {
            if (v > (0x1ffffffffffffULL)) { mp->ok = NO; return 0; }
            v = v * 8ULL + (unsigned)(*mp->p++ - '0');
        }
        if (mp->p == digits) { mp->ok = NO; return 0; }
        mp->hasBaseLiteral = YES;
        return (double)v;
    }
    char *end = NULL;
    double v = strtod(start, &end);
    if (end == start || !isfinite(v)) {
        mp->ok = NO;
        return 0;
    }
    mp->p = end;
    return v;
}

static double mpPrimary(MathParser *mp) {
    if (!mp->ok || ++mp->depth > 48) { mp->ok = NO; return 0; }
    mpSkip(mp);
    double res = 0.0;
    if (*mp->p == '(') {
        mp->p++;
        mp->hasOp = YES;
        res = mpExpr(mp);
        mpSkip(mp);
        if (*mp->p != ')') { mp->ok = NO; mp->depth--; return 0; }
        mp->p++;
        mp->depth--;
        return res;
    }
    // UTF-8 π (0xCF 0x80)
    if ((unsigned char)mp->p[0] == 0xCF && (unsigned char)mp->p[1] == 0x80) {
        mp->p += 2;
        mp->depth--;
        return M_PI;
    }
    if (isalpha((unsigned char)*mp->p)) {
        char ident[32];
        size_t len = 0;
        while ((isalnum((unsigned char)*mp->p) || *mp->p == '_') && len < sizeof(ident) - 1) {
            ident[len++] = (char)tolower((unsigned char)*mp->p++);
        }
        ident[len] = '\0';
        mpSkip(mp);
        if (*mp->p == '(') {
            mp->p++;
            mp->hasOp = YES;
            double a = mpExpr(mp);
            mpSkip(mp);
            if (!strcmp(ident, "pow") || !strcmp(ident, "min") || !strcmp(ident, "max")) {
                if (*mp->p != ',') { mp->ok = NO; mp->depth--; return 0; }
                mp->p++;
                double b = mpExpr(mp);
                mpSkip(mp);
                if (*mp->p != ')') { mp->ok = NO; mp->depth--; return 0; }
                mp->p++;
                if (!strcmp(ident, "pow")) res = pow(a, b);
                else if (!strcmp(ident, "min")) res = fmin(a, b);
                else res = fmax(a, b);
            } else {
                if (*mp->p != ')') { mp->ok = NO; mp->depth--; return 0; }
                mp->p++;
                if (!strcmp(ident, "sqrt")) {
                    if (a < 0.0) { mp->ok = NO; mp->depth--; return 0; }
                    res = sqrt(a);
                } else if (!strcmp(ident, "cbrt")) res = cbrt(a);
                else if (!strcmp(ident, "abs")) res = fabs(a);
                else if (!strcmp(ident, "sin")) res = sin(a);
                else if (!strcmp(ident, "cos")) res = cos(a);
                else if (!strcmp(ident, "tan")) res = tan(a);
                else if (!strcmp(ident, "asin")) { if (a < -1.0 || a > 1.0) { mp->ok = NO; } res = asin(a); }
                else if (!strcmp(ident, "acos")) { if (a < -1.0 || a > 1.0) { mp->ok = NO; } res = acos(a); }
                else if (!strcmp(ident, "atan")) res = atan(a);
                else if (!strcmp(ident, "sind")) res = sin(a * M_PI / 180.0);
                else if (!strcmp(ident, "cosd")) res = cos(a * M_PI / 180.0);
                else if (!strcmp(ident, "tand")) res = tan(a * M_PI / 180.0);
                else if (!strcmp(ident, "ln")) { if (a <= 0.0) { mp->ok = NO; } res = log(a); }
                else if (!strcmp(ident, "log") || !strcmp(ident, "log10")) { if (a <= 0.0) { mp->ok = NO; } res = log10(a); }
                else if (!strcmp(ident, "log2")) { if (a <= 0.0) { mp->ok = NO; } res = log2(a); }
                else if (!strcmp(ident, "exp")) res = exp(a);
                else if (!strcmp(ident, "floor")) res = floor(a);
                else if (!strcmp(ident, "ceil")) res = ceil(a);
                else if (!strcmp(ident, "round")) res = round(a);
                else { mp->ok = NO; }
            }
            if (!isfinite(res)) mp->ok = NO;
            mp->depth--;
            return res;
        }
        if (!strcmp(ident, "pi")) res = M_PI;
        else if (!strcmp(ident, "e")) res = M_E;
        else if (!strcmp(ident, "tau")) res = 2.0 * M_PI;
        else if (!strcmp(ident, "phi")) res = 1.6180339887498949;
        else mp->ok = NO;
        mp->depth--;
        return res;
    }
    res = mpNumber(mp);
    mp->depth--;
    return res;
}

static double mpUnary(MathParser *mp);

static double mpPower(MathParser *mp) {
    double base = mpPrimary(mp);
    mpSkip(mp);
    if (mp->ok && (*mp->p == '^' || (mp->p[0] == '*' && mp->p[1] == '*'))) {
        mp->p += (*mp->p == '^') ? 1 : 2;
        mp->hasOp = YES;
        double expv = mpUnary(mp); // Right-associative: 2^3^2 == 512
        double res = pow(base, expv);
        if (!isfinite(res)) mp->ok = NO;
        return res;
    }
    return base;
}

static double mpUnary(MathParser *mp) {
    mpSkip(mp);
    if (*mp->p == '+') { mp->p++; return mpUnary(mp); }
    if (*mp->p == '-') { mp->p++; mp->hasOp = YES; return -mpUnary(mp); }
    return mpPower(mp);
}

static double mpMul(MathParser *mp) {
    double left = mpUnary(mp);
    while (mp->ok) {
        mpSkip(mp);
        char op = *mp->p;
        if (op == '*' && mp->p[1] == '*') break;
        if (op != '*' && op != '/' && op != '%') break;
        mp->p++;
        mp->hasOp = YES;
        double right = mpUnary(mp);
        if (!mp->ok) return 0;
        if (op == '*') left *= right;
        else if (op == '/') {
            if (right == 0.0) { mp->ok = NO; return 0; }
            left /= right;
        } else {
            if (right == 0.0) { mp->ok = NO; return 0; }
            left = fmod(left, right);
        }
        if (!isfinite(left)) { mp->ok = NO; return 0; }
    }
    return left;
}

static double mpExpr(MathParser *mp) {
    double left = mpMul(mp);
    while (mp->ok) {
        mpSkip(mp);
        char op = *mp->p;
        if (op != '+' && op != '-') break;
        mp->p++;
        mp->hasOp = YES;
        double right = mpMul(mp);
        if (!mp->ok) return 0;
        left = (op == '+') ? (left + right) : (left - right);
        if (!isfinite(left)) { mp->ok = NO; return 0; }
    }
    return left;
}

static void qiTrim(char *s) {
    size_t len = strlen(s);
    while (len > 0 && isspace((unsigned char)s[len - 1])) s[--len] = '\0';
    size_t start = 0;
    while (s[start] && isspace((unsigned char)s[start])) start++;
    if (start > 0) memmove(s, s + start, strlen(s + start) + 1);
}

static void qiNormalizeOps(const char *src, char *dst, size_t cap) {
    size_t j = 0;
    for (size_t i = 0; src[i] && j + 4 < cap; ) {
        unsigned char c0 = (unsigned char)src[i];
        unsigned char c1 = (unsigned char)src[i + 1];
        unsigned char c2 = (unsigned char)src[i + 2];
        if (c0 == 0xC3 && c1 == 0x97) { dst[j++] = '*'; i += 2; continue; } // ×
        if (c0 == 0xC3 && c1 == 0xB7) { dst[j++] = '/'; i += 2; continue; } // ÷
        if (c0 == 0xE2 && c1 == 0x88 && c2 == 0x92) { dst[j++] = '-'; i += 3; continue; } // −
        if (c0 == 0xE2 && c1 == 0x86 && c2 == 0x92) { dst[j++] = '-'; dst[j++] = '>'; i += 3; continue; } // →
        dst[j++] = src[i++];
    }
    dst[j] = '\0';
    qiTrim(dst);
}

static void qiFormatDouble(double v, int maxDecimals, char *out, size_t cap) {
    if (fabs(v) < 1e-12) v = 0.0;
    if (fabs(v) >= 1e15 || (v != 0.0 && fabs(v) < 1e-7)) {
        snprintf(out, cap, "%.6g", v);
        return;
    }
    double roundedInt = round(v);
    if (fabs(v - roundedInt) < 1e-9 && fabs(roundedInt) < 1e15) {
        snprintf(out, cap, "%.0f", roundedInt);
        if (strcmp(out, "-0") == 0) snprintf(out, cap, "0");
        return;
    }
    char fmt[16];
    snprintf(fmt, sizeof(fmt), "%%.%df", maxDecimals);
    snprintf(out, cap, fmt, v);
    char *dot = strchr(out, '.');
    if (dot) {
        size_t len = strlen(out);
        while (len > 0 && out[len - 1] == '0') out[--len] = '\0';
        if (len > 0 && out[len - 1] == '.') out[--len] = '\0';
    }
    if (strcmp(out, "-0") == 0) snprintf(out, cap, "0");
}

static BOOL qiFormatBase(double v, int base, char *out, size_t cap) {
    if (!isfinite(v) || fabs(v - round(v)) > 1e-9 || fabs(v) > 9007199254740991.0) return NO;
    long long n = llround(v);
    BOOL neg = n < 0;
    unsigned long long u = neg ? (unsigned long long)(-n) : (unsigned long long)n;
    if (base == 10) {
        snprintf(out, cap, "%lld", n);
        return YES;
    }
    if (base == 16) {
        snprintf(out, cap, "%s0x%llX", neg ? "-" : "", u);
        return YES;
    }
    if (base == 8) {
        snprintf(out, cap, "%s0o%llo", neg ? "-" : "", u);
        return YES;
    }
    if (base == 2) {
        char bits[80];
        size_t k = 0;
        if (u == 0) bits[k++] = '0';
        else while (u > 0 && k < sizeof(bits) - 1) { bits[k++] = (char)('0' + (u & 1ULL)); u >>= 1; }
        size_t j = 0;
        if (neg && j + 1 < cap) out[j++] = '-';
        if (j + 2 < cap) { out[j++] = '0'; out[j++] = 'b'; }
        while (k > 0 && j + 1 < cap) out[j++] = bits[--k];
        out[j] = '\0';
        return YES;
    }
    return NO;
}

static double qiConvertTemp(double v, const char *fromCanon, const char *toCanon) {
    double c = v;
    if (strcmp(fromCanon, "°F") == 0) c = (v - 32.0) * 5.0 / 9.0;
    else if (strcmp(fromCanon, "K") == 0) c = v - 273.15;
    if (strcmp(toCanon, "°F") == 0) return c * 9.0 / 5.0 + 32.0;
    if (strcmp(toCanon, "K") == 0) return c + 273.15;
    return c;
}

static QICalcResult LMEvaluateQuickInsert(NSString *rawQuery) {
    QICalcResult res;
    memset(&res, 0, sizeof(res));
    if (!rawQuery || ![rawQuery length]) return res;
    const char *raw = [rawQuery UTF8String];
    if (!raw || strlen(raw) > 220) return res;

    char norm[256];
    qiNormalizeOps(raw, norm, sizeof(norm));
    if (!norm[0]) return res;

    // Look for the last conversion separator: " to ", " in ", or "->"
    const char *sepPos = NULL;
    size_t sepLen = 0;
    for (const char *p = norm; *p; p++) {
        if ((p[0] == ' ' && (p[1] == 't' || p[1] == 'T') && (p[2] == 'o' || p[2] == 'O') && p[3] == ' ') ||
            (p[0] == ' ' && (p[1] == 'i' || p[1] == 'I') && (p[2] == 'n' || p[2] == 'N') && p[3] == ' ')) {
            sepPos = p;
            sepLen = 4;
        } else if (p[0] == '-' && p[1] == '>') {
            sepPos = p;
            sepLen = 2;
        }
    }

    if (sepPos) {
        char lhs[256], rhs[64];
        size_t lLen = (size_t)(sepPos - norm);
        if (lLen == 0 || lLen >= sizeof(lhs)) return res;
        memcpy(lhs, norm, lLen);
        lhs[lLen] = '\0';
        qiTrim(lhs);
        snprintf(rhs, sizeof(rhs), "%s", sepPos + sepLen);
        qiTrim(rhs);
        if (!lhs[0] || !rhs[0]) return res;

        // 1) Base conversion: "<expr> to hex|dec|bin|oct"
        int base = qiFindBase(rhs);
        if (base) {
            MathParser mp = { .p = lhs, .ok = YES };
            double val = mpExpr(&mp);
            mpSkip(&mp);
            if (!mp.ok || *mp.p != '\0') return res;
            if (!qiFormatBase(val, base, res.value, sizeof(res.value))) return res;
            res.matched = YES;
            snprintf(res.equation, sizeof(res.equation), "%s = %s", norm, res.value);
            snprintf(res.detail, sizeof(res.detail), "Base %d conversion", base);
            return res;
        }

        // 2) Unit conversion: "<expr> <unit> to <unit>"
        const UnitDef *toUnit = qiFindUnit(rhs);
        if (!toUnit) return res;
        // Split trailing unit token from lhs
        char *end = lhs + strlen(lhs);
        while (end > lhs && isspace((unsigned char)end[-1])) end--;
        char *uStart = end;
        while (uStart > lhs && !isspace((unsigned char)uStart[-1]) &&
               !isdigit((unsigned char)uStart[-1]) && uStart[-1] != ')') {
            uStart--;
        }
        // Allow "fl oz"
        char fromTok[48];
        if (strlen(uStart) >= sizeof(fromTok)) return res;
        memcpy(fromTok, uStart, strlen(uStart) + 1);
        qiTrim(fromTok);
        if (strcasecmp(fromTok, "oz") == 0 && uStart > lhs) {
            char *p = uStart;
            while (p > lhs && isspace((unsigned char)p[-1])) p--;
            if (p >= lhs + 2 && strncasecmp(p - 2, "fl", 2) == 0 &&
                (p - 2 == lhs || isspace((unsigned char)p[-3]) || isdigit((unsigned char)p[-3]))) {
                uStart = p - 2;
                snprintf(fromTok, sizeof(fromTok), "floz");
            }
        }
        const UnitDef *fromUnit = qiFindUnit(fromTok);
        if (!fromUnit || fromUnit->family != toUnit->family) return res;
        *uStart = '\0';
        qiTrim(lhs);
        if (!lhs[0]) return res;
        MathParser mp = { .p = lhs, .ok = YES };
        double num = mpExpr(&mp);
        mpSkip(&mp);
        if (!mp.ok || *mp.p != '\0') return res;

        double converted = (fromUnit->family == UFTemp)
            ? qiConvertTemp(num, fromUnit->canonical, toUnit->canonical)
            : (num * fromUnit->scale / toUnit->scale);
        if (!isfinite(converted)) return res;

        char numBuf[96];
        qiFormatDouble(converted, fromUnit->family == UFTemp ? 2 : 4, numBuf, sizeof(numBuf));
        res.matched = YES;
        snprintf(res.value, sizeof(res.value), "%s %s", numBuf, toUnit->canonical);
        snprintf(res.equation, sizeof(res.equation), "%s = %s", norm, res.value);
        snprintf(res.detail, sizeof(res.detail), "%s to %s", fromUnit->canonical, toUnit->canonical);
        return res;
    }

    // 3) Pure math expression or standalone base literal (0xFF, 0b101010, 0o377)
    MathParser mp = { .p = norm, .ok = YES };
    double val = mpExpr(&mp);
    mpSkip(&mp);
    if (!mp.ok || *mp.p != '\0') return res;
    if (!mp.hasOp && !mp.hasBaseLiteral) return res;
    qiFormatDouble(val, 6, res.value, sizeof(res.value));
    res.matched = YES;
    snprintf(res.equation, sizeof(res.equation), "%s = %s", norm, res.value);
    snprintf(res.detail, sizeof(res.detail),
             (!mp.hasOp && mp.hasBaseLiteral) ? "Decimal value" : "Calculation");
    return res;
}

// ============================================================================
// 2. Curated Offline Symbol & Emoji Catalogs
// ============================================================================

typedef struct {
    const char *glyph;
    const char *name;
    const char *keywords;
    const char *code;
} QICatalogDef;

static const QICatalogDef kSymbols[] = {
    // Punctuation & Typography
    {"—", "Em Dash", "dash long punctuation pause", "U+2014"},
    {"–", "En Dash", "dash range medium punctuation", "U+2013"},
    {"…", "Horizontal Ellipsis", "dots three more punctuation", "U+2026"},
    {"“", "Left Double Quote", "curly quotation open smart quote", "U+201C"},
    {"”", "Right Double Quote", "curly quotation close smart quote", "U+201D"},
    {"‘", "Left Single Quote", "curly apostrophe open quote", "U+2018"},
    {"’", "Right Single Quote", "curly apostrophe close quote", "U+2019"},
    {"«", "Left Guillemet", "angle quote french open", "U+00AB"},
    {"»", "Right Guillemet", "angle quote french close", "U+00BB"},
    {"·", "Middle Dot", "interpunct bullet separator dot", "U+00B7"},
    {"•", "Bullet", "list dot round circle", "U+2022"},
    {"◦", "White Bullet", "list circle hollow bullet", "U+25E6"},
    {"‣", "Triangular Bullet", "list pointer triangle", "U+2023"},
    {"§", "Section Sign", "legal paragraph section", "U+00A7"},
    {"¶", "Pilcrow", "paragraph mark newline", "U+00B6"},
    {"†", "Dagger", "footnote obelisk mark", "U+2020"},
    {"‡", "Double Dagger", "footnote diesis mark", "U+2021"},
    {"′", "Prime", "feet minutes arcminute", "U+2032"},
    {"″", "Double Prime", "inches seconds arcsecond", "U+2033"},
    {"№", "Numero Sign", "number no.", "U+2116"},
    {"©", "Copyright", "symbol ip legal c", "U+00A9"},
    {"®", "Registered", "trademark legal r", "U+00AE"},
    {"™", "Trademark", "tm brand legal", "U+2122"},
    {"¿", "Inverted Question", "spanish question mark", "U+00BF"},
    {"¡", "Inverted Exclamation", "spanish exclamation mark", "U+00A1"},
    {"‰", "Per Mille", "permil thousandth percent", "U+2030"},
    {"⁄", "Fraction Slash", "solidus ratio slash", "U+2044"},
    {"¦", "Broken Bar", "pipe vertical bar", "U+00A6"},

    // Lumen & Decorative Marks
    {"✦", "Lumen Star", "lumenstep sparkle four point star", "U+2726"},
    {"✧", "White Four Point Star", "lumen hollow star sparkle", "U+2727"},
    {"★", "Black Star", "star favorite rating solid", "U+2605"},
    {"☆", "White Star", "star favorite outline", "U+2606"},
    {"◆", "Black Diamond", "diamond rhombus shape", "U+25C6"},
    {"◇", "White Diamond", "diamond outline shape", "U+25C7"},
    {"●", "Black Circle", "circle dot filled", "U+25CF"},
    {"○", "White Circle", "circle ring hollow", "U+25CB"},
    {"■", "Black Square", "square block stop", "U+25A0"},
    {"□", "White Square", "square checkbox hollow", "U+25A1"},
    {"▲", "Black Triangle Up", "triangle up pointer", "U+25B2"},
    {"▼", "Black Triangle Down", "triangle down dropdown", "U+25BC"},
    {"▸", "Small Triangle Right", "disclosure triangle right", "U+25B8"},
    {"▾", "Small Triangle Down", "disclosure triangle down", "U+25BE"},
    {"✓", "Check Mark", "tick yes done ok check", "U+2713"},
    {"✔", "Heavy Check Mark", "tick bold yes done", "U+2714"},
    {"✗", "Ballot X", "cross no cancel fail wrong", "U+2717"},
    {"✘", "Heavy Ballot X", "cross bold no fail", "U+2718"},
    {"⌘", "Command Key", "looped square mac cmd", "U+2318"},
    {"⌥", "Option Key", "alt modifier mac", "U+2325"},
    {"⇧", "Shift Key", "arrow up shift modifier", "U+21E7"},
    {"⌃", "Control Key", "ctrl caret modifier", "U+2303"},
    {"⌫", "Delete Backspace", "erase key back", "U+232B"},
    {"⎋", "Escape Key", "esc cancel key", "U+238B"},
    {"␣", "Space Symbol", "open box whitespace", "U+2423"},
    {"♪", "Eighth Note", "music audio tone", "U+266A"},
    {"♫", "Beamed Eighth Notes", "music song audio", "U+266B"},
    {"♠", "Spade Suit", "cards poker", "U+2660"},
    {"♥", "Heart Suit", "cards love", "U+2665"},
    {"♦", "Diamond Suit", "cards", "U+2666"},
    {"♣", "Club Suit", "cards", "U+2663"},
    {"⚑", "Black Flag", "flag mark pin", "U+2691"},
    {"⚐", "White Flag", "flag outline", "U+2690"},

    // Math, Science & Greek
    {"°", "Degree Sign", "temperature angle celsius fahrenheit", "U+00B0"},
    {"µ", "Micro Sign", "mu micron unit", "U+00B5"},
    {"×", "Multiplication Sign", "times multiply cross", "U+00D7"},
    {"÷", "Division Sign", "divide slash obelus", "U+00F7"},
    {"±", "Plus-Minus", "tolerance error pm", "U+00B1"},
    {"∓", "Minus-Plus", "math sign", "U+2213"},
    {"≠", "Not Equal To", "neq inequality different", "U+2260"},
    {"≈", "Almost Equal To", "approx roughly about", "U+2248"},
    {"≡", "Identical To", "equivalent triple bar", "U+2261"},
    {"≤", "Less-Than or Equal", "leq lte math", "U+2264"},
    {"≥", "Greater-Than or Equal", "geq gte math", "U+2265"},
    {"≪", "Much Less-Than", "math shift", "U+226A"},
    {"≫", "Much Greater-Than", "math shift", "U+226B"},
    {"∞", "Infinity", "infinite forever loop", "U+221E"},
    {"√", "Square Root", "sqrt radical math", "U+221A"},
    {"∛", "Cube Root", "cbrt radical math", "U+221B"},
    {"∑", "Summation", "sigma sum total", "U+2211"},
    {"∏", "Product", "n-ary pi multiply", "U+220F"},
    {"∫", "Integral", "calculus math area", "U+222B"},
    {"∂", "Partial Differential", "derivative calculus", "U+2202"},
    {"∇", "Nabla", "gradient del vector", "U+2207"},
    {"∆", "Increment", "delta triangle change", "U+2206"},
    {"∈", "Element Of", "set member in", "U+2208"},
    {"∉", "Not an Element Of", "set not in", "U+2209"},
    {"⊂", "Subset Of", "set contained", "U+2282"},
    {"⊆", "Subset or Equal", "set contained", "U+2286"},
    {"∪", "Union", "set or merge", "U+222A"},
    {"∩", "Intersection", "set and overlap", "U+2229"},
    {"∅", "Empty Set", "null zero void", "U+2205"},
    {"∀", "For All", "universal quantifier logic", "U+2200"},
    {"∃", "There Exists", "existential quantifier logic", "U+2203"},
    {"¬", "Not Sign", "logical negation", "U+00AC"},
    {"∧", "Logical And", "conjunction math", "U+2227"},
    {"∨", "Logical Or", "disjunction math", "U+2228"},
    {"⊕", "Circled Plus", "xor direct sum", "U+2295"},
    {"⊗", "Circled Times", "tensor product", "U+2297"},
    {"∴", "Therefore", "proof logic conclusion", "U+2234"},
    {"∵", "Because", "proof logic reason", "U+2235"},
    {"∝", "Proportional To", "math ratio", "U+221D"},
    {"⊥", "Perpendicular", "orthogonal right angle", "U+22A5"},
    {"∥", "Parallel To", "lines geometry", "U+2225"},
    {"∠", "Angle", "geometry degrees", "U+2220"},
    {"π", "Greek Small Pi", "pi 3.14 circle", "U+03C0"},
    {"α", "Greek Small Alpha", "alpha angle", "U+03B1"},
    {"β", "Greek Small Beta", "beta test", "U+03B2"},
    {"γ", "Greek Small Gamma", "gamma radiation", "U+03B3"},
    {"δ", "Greek Small Delta", "delta change small", "U+03B4"},
    {"ε", "Greek Small Epsilon", "epsilon small", "U+03B5"},
    {"θ", "Greek Small Theta", "theta angle", "U+03B8"},
    {"λ", "Greek Small Lambda", "lambda wavelength function", "U+03BB"},
    {"σ", "Greek Small Sigma", "sigma deviation", "U+03C3"},
    {"φ", "Greek Small Phi", "phi golden ratio", "U+03C6"},
    {"ω", "Greek Small Omega", "omega angular frequency", "U+03C9"},
    {"Ω", "Greek Capital Omega", "ohm resistance omega", "U+03A9"},
    {"Σ", "Greek Capital Sigma", "sigma sum", "U+03A3"},

    // Arrows
    {"←", "Leftwards Arrow", "arrow left back prev", "U+2190"},
    {"→", "Rightwards Arrow", "arrow right next to", "U+2192"},
    {"↑", "Upwards Arrow", "arrow up north", "U+2191"},
    {"↓", "Downwards Arrow", "arrow down south", "U+2193"},
    {"↔", "Left Right Arrow", "arrow both horizontal", "U+2194"},
    {"↕", "Up Down Arrow", "arrow vertical both", "U+2195"},
    {"↖", "North West Arrow", "diagonal arrow up left", "U+2196"},
    {"↗", "North East Arrow", "external link arrow up right", "U+2197"},
    {"↘", "South East Arrow", "diagonal arrow down right", "U+2198"},
    {"↙", "South West Arrow", "diagonal arrow down left", "U+2199"},
    {"↵", "Return Symbol", "enter newline carriage", "U+21B5"},
    {"⇥", "Tab Right", "tab indent key", "U+21E5"},
    {"⇤", "Tab Left", "shift tab outdent", "U+21E4"},
    {"⇐", "Double Left Arrow", "implied by double", "U+21D0"},
    {"⇒", "Double Right Arrow", "implies arrow fat", "U+21D2"},
    {"⇔", "Double Left Right", "iff equivalence", "U+21D4"},
    {"↻", "Clockwise Arrow", "refresh reload rotate", "U+21BB"},
    {"↺", "Counterclockwise Arrow", "undo revert rotate", "U+21BA"},
    {"⇄", "Right Over Left Arrows", "swap exchange sync", "U+21C4"},
    {"⇅", "Up and Down Arrows", "sort toggle swap", "U+21C5"},

    // Currency
    {"$", "Dollar Sign", "usd currency money", "U+0024"},
    {"€", "Euro Sign", "eur currency money europe", "U+20AC"},
    {"£", "Pound Sign", "gbp currency sterling uk", "U+00A3"},
    {"¥", "Yen Sign", "jpy cny currency japan china", "U+00A5"},
    {"¢", "Cent Sign", "cents currency coin", "U+00A2"},
    {"₹", "Indian Rupee Sign", "inr currency india", "U+20B9"},
    {"₩", "Won Sign", "krw currency korea", "U+20A9"},
    {"₿", "Bitcoin Sign", "btc crypto currency", "U+20BF"},
    {"CHF", "Swiss Franc", "chf currency switzerland", "U+0043"},

    // Fractions & Superscripts
    {"½", "One Half", "fraction 1/2 half", "U+00BD"},
    {"⅓", "One Third", "fraction 1/3 third", "U+2153"},
    {"⅔", "Two Thirds", "fraction 2/3 thirds", "U+2154"},
    {"¼", "One Quarter", "fraction 1/4 quarter", "U+00BC"},
    {"¾", "Three Quarters", "fraction 3/4 quarters", "U+00BE"},
    {"⅛", "One Eighth", "fraction 1/8 eighth", "U+215B"},
    {"⁰", "Superscript Zero", "power 0 exponent", "U+2070"},
    {"¹", "Superscript One", "power 1 exponent", "U+00B9"},
    {"²", "Superscript Two", "squared power 2", "U+00B2"},
    {"³", "Superscript Three", "cubed power 3", "U+00B3"},
    {"⁴", "Superscript Four", "power 4 exponent", "U+2074"},
    {"ⁿ", "Superscript n", "power n exponent", "U+207F"},
    {"₀", "Subscript Zero", "sub 0 index", "U+2080"},
    {"₁", "Subscript One", "sub 1 index", "U+2081"},
    {"₂", "Subscript Two", "sub 2 h2o index", "U+2082"},
};

static const QICatalogDef kEmoji[] = {
    // Smileys & Expressive
    {"😀", "Grinning Face", "smile happy grin joy", "U+1F600"},
    {"😃", "Grinning Big Eyes", "happy smile excited", "U+1F603"},
    {"😄", "Grinning Smiling Eyes", "happy laugh glad", "U+1F604"},
    {"😁", "Beaming Face", "grin cheese smile", "U+1F601"},
    {"😅", "Grinning Sweat", "phew nervous relief laugh", "U+1F605"},
    {"😂", "Tears of Joy", "laugh lol funny cry", "U+1F602"},
    {"🤣", "Rolling Laughing", "rofl lol hilarious", "U+1F923"},
    {"😊", "Smiling Face", "warm blush happy polite", "U+1F60A"},
    {"😇", "Smiling Halo", "angel innocent good", "U+1F607"},
    {"🙂", "Slightly Smiling", "smile ok fine", "U+1F642"},
    {"🙃", "Upside Down Face", "sarcasm silly playful", "U+1F643"},
    {"😉", "Winking Face", "wink joke playful", "U+1F609"},
    {"😌", "Relieved Face", "calm peaceful relief", "U+1F60C"},
    {"😍", "Heart Eyes", "love adore crush", "U+1F60D"},
    {"🥰", "Smiling With Hearts", "love warm affection", "U+1F970"},
    {"😘", "Blowing a Kiss", "kiss love thanks", "U+1F618"},
    {"😋", "Savoring Food", "yum delicious tasty", "U+1F60B"},
    {"😛", "Tongue Out", "playful silly joke", "U+1F61B"},
    {"😜", "Winking Tongue", "crazy playful wink", "U+1F61C"},
    {"🤪", "Zany Face", "wild goofy silly", "U+1F92A"},
    {"🤨", "Raised Eyebrow", "skeptical doubt hmm", "U+1F928"},
    {"🧐", "Monocle Face", "inspect analyze curious", "U+1F9D0"},
    {"🤓", "Nerd Face", "geek smart glasses code", "U+1F913"},
    {"😎", "Sunglasses Face", "cool awesome chill", "U+1F60E"},
    {"🤩", "Star-Struck", "wow amazed excited", "U+1F929"},
    {"🥳", "Partying Face", "party celebrate birthday yay", "U+1F973"},
    {"😏", "Smirking Face", "smirk sly grin", "U+1F60F"},
    {"😒", "Unamused Face", "meh annoyed sideeye", "U+1F612"},
    {"😞", "Disappointed Face", "sad down sorry", "U+1F61E"},
    {"😔", "Pensive Face", "thoughtful sad sorry", "U+1F614"},
    {"😟", "Worried Face", "concerned anxious", "U+1F61F"},
    {"😕", "Confused Face", "unsure puzzled", "U+1F615"},
    {"🙁", "Slightly Frowning", "sad frown", "U+1F641"},
    {"😣", "Persevering Face", "struggle effort", "U+1F623"},
    {"😖", "Confounded Face", "frustrated", "U+1F616"},
    {"😫", "Tired Face", "exhausted sigh", "U+1F62B"},
    {"😩", "Weary Face", "tired stressed", "U+1F629"},
    {"🥺", "Pleading Face", "please puppy eyes", "U+1F97A"},
    {"😢", "Crying Face", "sad tear cry", "U+1F622"},
    {"😭", "Loudly Crying", "sob cry tears", "U+1F62D"},
    {"😤", "Triumph Steam", "proud hmph annoyed", "U+1F624"},
    {"😠", "Angry Face", "mad upset", "U+1F620"},
    {"😡", "Enraged Face", "furious angry red", "U+1F621"},
    {"🤯", "Exploding Head", "mind blown wow shocked", "U+1F92F"},
    {"😳", "Flushed Face", "shy embarrassed surprised", "U+1F633"},
    {"🥵", "Hot Face", "sweat warm heat", "U+1F975"},
    {"🥶", "Cold Face", "freezing ice chill", "U+1F976"},
    {"😱", "Screaming Fear", "shock scared omg", "U+1F631"},
    {"🤗", "Hugging Face", "hug warm welcome", "U+1F917"},
    {"🤔", "Thinking Face", "think hmm idea wonder", "U+1F914"},
    {"🫡", "Saluting Face", "yes sir respect ack", "U+1FAE1"},
    {"🤫", "Shushing Face", "quiet secret shh", "U+1F92B"},
    {"🤭", "Hand Over Mouth", "oops giggle surprise", "U+1F92D"},
    {"😐", "Neutral Face", "blank deadpan ok", "U+1F610"},
    {"😑", "Expressionless", "blank unimpressed", "U+1F611"},
    {"🙄", "Rolling Eyes", "eyeroll whatever", "U+1F644"},
    {"😬", "Grimacing Face", "awkward yikes oops", "U+1F62C"},
    {"😴", "Sleeping Face", "zzz sleep tired nap", "U+1F634"},
    {"🥱", "Yawning Face", "sleepy bored tired", "U+1F971"},
    {"🫠", "Melting Face", "melt embarrassed heat", "U+1FAE0"},
    {"🤐", "Zipper Mouth", "secret quiet sealed", "U+1F910"},
    {"🥴", "Woozy Face", "dizzy tired", "U+1F974"},
    {"😵", "Dizzy Face", "knocked out stunned", "U+1F635"},
    {"🤒", "Thermometer Face", "sick fever ill", "U+1F912"},
    {"🤧", "Sneezing Face", "cold sick tissue", "U+1F927"},
    {"🤠", "Cowboy Face", "hat yeehaw western", "U+1F920"},
    {"😇", "Angel Face", "innocent halo saint", "U+1F607"},
    {"🤖", "Robot", "ai bot machine code", "U+1F916"},
    {"👻", "Ghost", "spooky boo halloween", "U+1F47B"},
    {"💀", "Skull", "dead funny rip", "U+1F480"},
    {"👽", "Alien", "space ufo sci-fi", "U+1F47D"},

    // Hands & Gestures
    {"👍", "Thumbs Up", "thumbs up yes ok good approve lgtm", "U+1F44D"},
    {"👎", "Thumbs Down", "thumbs down no bad reject", "U+1F44E"},
    {"👏", "Clapping Hands", "clap applause bravo congrats", "U+1F44F"},
    {"🙌", "Raising Hands", "hooray celebrate praise yay", "U+1F64C"},
    {"🙏", "Folded Hands", "please thanks grateful namaste", "U+1F64F"},
    {"🤝", "Handshake", "deal agree partner welcome", "U+1F91D"},
    {"👌", "OK Hand", "ok perfect nice good", "U+1F44C"},
    {"🤌", "Pinched Fingers", "italian chef kiss", "U+1F90C"},
    {"✌️", "Victory Hand", "peace two win", "U+270C"},
    {"🤞", "Crossed Fingers", "luck hope wish", "U+1F91E"},
    {"🤟", "Love-You Gesture", "ily rock hand", "U+1F91F"},
    {"🤘", "Sign of the Horns", "rock metal", "U+1F918"},
    {"🤙", "Call Me Hand", "shaka phone call", "U+1F919"},
    {"👋", "Waving Hand", "hi hello wave bye", "U+1F44B"},
    {"🫡", "Salute", "respect ack done", "U+1FAE1"},
    {"🫶", "Heart Hands", "love support care", "U+1FAF6"},
    {"💪", "Flexed Biceps", "strong power gym effort", "U+1F4AA"},
    {"☝️", "Index Pointing Up", "one note idea point", "U+261D"},
    {"👆", "Backhand Pointing Up", "up above scroll", "U+1F446"},
    {"👇", "Backhand Pointing Down", "down below", "U+1F447"},
    {"👈", "Pointing Left", "left prev back", "U+1F448"},
    {"👉", "Pointing Right", "right next look", "U+1F449"},
    {"✍️", "Writing Hand", "write note edit author", "U+270D"},
    {"👀", "Eyes", "look watch see review", "U+1F440"},
    {"🧠", "Brain", "smart think mind memory", "U+1F9E0"},
    {"🫂", "People Hugging", "hug care support", "U+1FAC2"},

    // Hearts, Status & Feedback
    {"❤️", "Red Heart", "heart love like favorite", "U+2764"},
    {"🧡", "Orange Heart", "heart warm love", "U+1F9E1"},
    {"💛", "Yellow Heart", "heart friend bright", "U+1F49B"},
    {"💚", "Green Heart", "heart nature ok", "U+1F49A"},
    {"💙", "Blue Heart", "heart lumen blue trust", "U+1F499"},
    {"💜", "Purple Heart", "heart violet", "U+1F49C"},
    {"🖤", "Black Heart", "heart dark", "U+1F5A4"},
    {"🤍", "White Heart", "heart pure clean", "U+1F90D"},
    {"💔", "Broken Heart", "sad heartbreak", "U+1F494"},
    {"❤️‍🔥", "Heart on Fire", "passion love flame", "U+2764"},
    {"✨", "Sparkles", "sparkles stars shine magic new clean", "U+2728"},
    {"🌟", "Glowing Star", "star shine bright", "U+1F31F"},
    {"⭐", "Star", "star favorite rating", "U+2B50"},
    {"💫", "Dizzy Star", "sparkle orbit", "U+1F4AB"},
    {"🔥", "Fire", "hot flame lit awesome streak", "U+1F525"},
    {"💯", "Hundred Points", "100 perfect score full", "U+1F4AF"},
    {"💥", "Collision", "boom bang explosion", "U+1F4A5"},
    {"🎉", "Party Popper", "tada celebrate launch congrats", "U+1F389"},
    {"🎊", "Confetti Ball", "celebrate party", "U+1F38A"},
    {"🎈", "Balloon", "party birthday", "U+1F388"},
    {"🏆", "Trophy", "win award prize champion", "U+1F3C6"},
    {"🥇", "Gold Medal", "first winner 1st", "U+1F947"},
    {"✅", "Check Mark Button", "check done yes green ok pass", "U+2705"},
    {"☑️", "Check Box", "check done tick", "U+2611"},
    {"❌", "Cross Mark", "no error fail wrong x", "U+274C"},
    {"⚠️", "Warning", "warning alert caution danger", "U+26A0"},
    {"🚨", "Police Light", "alert urgent siren", "U+1F6A8"},
    {"🛑", "Stop Sign", "stop halt block", "U+1F6D1"},
    {"🚫", "Prohibited", "no ban block forbidden", "U+1F6AB"},
    {"ℹ️", "Information", "info help about", "U+2139"},
    {"❓", "Question Mark", "help what ask", "U+2753"},
    {"❗", "Exclamation Mark", "alert important bang", "U+2757"},
    {"🔴", "Red Circle", "status red record live", "U+1F534"},
    {"🟠", "Orange Circle", "status orange warning", "U+1F7E0"},
    {"🟡", "Yellow Circle", "status yellow pending", "U+1F7E1"},
    {"🟢", "Green Circle", "status green online ok", "U+1F7E2"},
    {"🔵", "Blue Circle", "status blue info", "U+1F535"},
    {"🟣", "Purple Circle", "status purple", "U+1F7E3"},
    {"⚪", "White Circle", "status white idle", "U+26AA"},
    {"⚫", "Black Circle", "status black", "U+26AB"},
    {"➕", "Plus", "add new math", "U+2795"},
    {"➖", "Minus", "remove subtract", "U+2796"},
    {"♻️", "Recycling", "recycle green reuse", "U+267B"},

    // Work, Tech, Media & Objects
    {"🚀", "Rocket", "rocket launch ship deploy fast", "U+1F680"},
    {"💡", "Light Bulb", "idea tip insight", "U+1F4A1"},
    {"💻", "Laptop", "computer code dev mac", "U+1F4BB"},
    {"🖥️", "Desktop Computer", "screen monitor pc", "U+1F5A5"},
    {"⌨️", "Keyboard", "typing input shortcut", "U+2328"},
    {"🖱️", "Computer Mouse", "click pointer", "U+1F5B1"},
    {"📱", "Mobile Phone", "phone smartphone app", "U+1F4F1"},
    {"⚙️", "Gear", "settings config cog", "U+2699"},
    {"🔧", "Wrench", "tool fix repair", "U+1F527"},
    {"🔨", "Hammer", "build construct tool", "U+1F528"},
    {"🛠️", "Hammer and Wrench", "tools devops fix", "U+1F6E0"},
    {"🧪", "Test Tube", "experiment lab test science", "U+1F9EA"},
    {"🔬", "Microscope", "debug inspect research", "U+1F52C"},
    {"🐛", "Bug", "defect issue debug insect", "U+1F41B"},
    {"📦", "Package", "box shipping release deb", "U+1F4E6"},
    {"📁", "File Folder", "directory files open", "U+1F4C1"},
    {"📂", "Open File Folder", "directory browse", "U+1F4C2"},
    {"📄", "Page Facing Up", "document file note", "U+1F4C4"},
    {"📝", "Memo", "note write draft edit", "U+1F4DD"},
    {"📋", "Clipboard", "paste copy list", "U+1F4CB"},
    {"📌", "Pushpin", "pin save bookmark", "U+1F4CC"},
    {"📎", "Paperclip", "attach file link", "U+1F4CE"},
    {"🔗", "Link", "url hyperlink chain", "U+1F517"},
    {"🔒", "Locked", "lock security private password", "U+1F512"},
    {"🔓", "Unlocked", "unlock open access", "U+1F513"},
    {"🔑", "Key", "password secret auth login", "U+1F511"},
    {"🛡️", "Shield", "security protect safe", "U+1F6E1"},
    {"🔍", "Magnifying Glass", "search find zoom", "U+1F50D"},
    {"📅", "Calendar", "date schedule event", "U+1F4C5"},
    {"⏰", "Alarm Clock", "time reminder wake", "U+23F0"},
    {"⏱️", "Stopwatch", "timer speed benchmark", "U+23F1"},
    {"📊", "Bar Chart", "analytics metrics stats graph", "U+1F4CA"},
    {"📈", "Chart Increasing", "growth up trend", "U+1F4C8"},
    {"📉", "Chart Decreasing", "drop down trend", "U+1F4C9"},
    {"📧", "Email", "mail inbox message", "U+1F4E7"},
    {"💬", "Speech Balloon", "chat message comment", "U+1F4AC"},
    {"🔔", "Bell", "notification alert ring", "U+1F514"},
    {"🔕", "Bell Slashed", "mute dnd silent", "U+1F515"},
    {"📷", "Camera", "photo picture screenshot", "U+1F4F7"},
    {"🎬", "Clapper Board", "video film movie", "U+1F3AC"},
    {"🎧", "Headphones", "music audio listen", "U+1F3A7"},
    {"🎵", "Musical Note", "music song sound", "U+1F3B5"},
    {"🎨", "Artist Palette", "color theme design art", "U+1F3A8"},
    {"🎯", "Direct Hit", "target goal focus bullseye", "U+1F3AF"},
    {"🧩", "Puzzle Piece", "plugin extension module", "U+1F9E9"},
    {"⚡", "High Voltage", "lightning fast power bolt", "U+26A1"},
    {"🔋", "Battery", "power energy charge", "U+1F50B"},
    {"🔌", "Electric Plug", "power connect cable", "U+1F50C"},
    {"🗑️", "Wastebasket", "trash delete bin", "U+1F5D1"},
    {"🔖", "Bookmark", "save tag read", "U+1F516"},
    {"🏷️", "Label", "tag price", "U+1F3F7"},

    // Nature, Weather, Food & Travel
    {"☀️", "Sun", "weather light day bright", "U+2600"},
    {"🌤️", "Sun Behind Cloud", "weather partly cloudy", "U+1F324"},
    {"☁️", "Cloud", "weather sync backup", "U+2601"},
    {"🌧️", "Cloud with Rain", "weather rain shower", "U+1F327"},
    {"⛈️", "Thunder Cloud", "storm lightning weather", "U+26C8"},
    {"❄️", "Snowflake", "cold winter freeze ice", "U+2744"},
    {"🌈", "Rainbow", "colors pride sky", "U+1F308"},
    {"🌙", "Crescent Moon", "night dark mode sleep", "U+1F319"},
    {"🌍", "Globe Europe-Africa", "world earth web global", "U+1F30D"},
    {"🌎", "Globe Americas", "world earth web global", "U+1F30E"},
    {"🌱", "Seedling", "grow plant sprout new", "U+1F331"},
    {"🌿", "Herb", "leaf nature green", "U+1F33F"},
    {"🍀", "Four Leaf Clover", "luck green irish", "U+1F340"},
    {"🌲", "Evergreen Tree", "forest pine nature", "U+1F332"},
    {"🌸", "Cherry Blossom", "flower spring pink", "U+1F338"},
    {"🌻", "Sunflower", "flower yellow bright", "U+1F33B"},
    {"🐶", "Dog Face", "puppy pet animal", "U+1F436"},
    {"🐱", "Cat Face", "kitten pet animal", "U+1F431"},
    {"🦊", "Fox", "animal clever", "U+1F98A"},
    {"🐧", "Penguin", "linux debian tux bird", "U+1F427"},
    {"🦉", "Owl", "bird night wise", "U+1F989"},
    {"🐝", "Honeybee", "bee busy bug", "U+1F41D"},
    {"☕", "Hot Beverage", "coffee tea cafe morning", "U+2615"},
    {"🍵", "Teacup", "tea matcha drink", "U+1F375"},
    {"🍕", "Pizza", "food slice dinner", "U+1F355"},
    {"🍔", "Hamburger", "food burger lunch", "U+1F354"},
    {"🍣", "Sushi", "food japanese", "U+1F363"},
    {"🥐", "Croissant", "food bakery breakfast", "U+1F950"},
    {"🍎", "Red Apple", "fruit food", "U+1F34E"},
    {"🥑", "Avocado", "fruit toast green", "U+1F951"},
    {"🍰", "Shortcake", "cake dessert birthday", "U+1F370"},
    {"🎂", "Birthday Cake", "party celebrate", "U+1F382"},
    {"🍺", "Beer Mug", "drink cheers pub", "U+1F37A"},
    {"🥂", "Clinking Glasses", "toast cheers celebrate", "U+1F942"},
    {"✈️", "Airplane", "travel flight trip", "U+2708"},
    {"🚗", "Automobile", "car drive travel", "U+1F697"},
    {"🚲", "Bicycle", "bike cycle commute", "U+1F6B2"},
    {"🏠", "House", "home main", "U+1F3E0"},
    {"🏢", "Office Building", "work company", "U+1F3E2"},
    {"🗺️", "World Map", "map navigation travel", "U+1F5FA"},
    {"🧭", "Compass", "explore navigate direction", "U+1F9ED"},
};

static const size_t kSymbolCount = sizeof(kSymbols) / sizeof(kSymbols[0]);
static const size_t kEmojiCount = sizeof(kEmoji) / sizeof(kEmoji[0]);

@interface QICaptureItem : NSObject {
@public
    NSString *path;
    NSString *filename;
    NSString *stem;
    NSString *detail;
    NSImage *thumbnail;
    unsigned width, height;
    time_t mtime;
}
@end
@implementation QICaptureItem
- (void)dealloc {
    [path release]; [filename release]; [stem release];
    [detail release]; [thumbnail release];
    [super dealloc];
}
@end

@interface QIDisplayItem : NSObject {
@public
    QIItemKind kind;
    NSString *glyph;
    NSString *name;
    NSString *code;
    NSString *keywords;
    NSInteger score;
    NSUInteger order;
    BOOL recent;
    QICaptureItem *capture;
}
@end
@implementation QIDisplayItem
- (void)dealloc {
    [glyph release]; [name release]; [code release];
    [keywords release]; [capture release];
    [super dealloc];
}
@end

static NSInteger qiScoreDef(const QICatalogDef *def, NSString *queryLower, NSArray *tokens, BOOL exactCodeMatch) {
    if (![queryLower length]) return 10;
    NSString *glyph = [NSString stringWithUTF8String:def->glyph];
    NSString *name = [[NSString stringWithUTF8String:def->name] lowercaseString];
    NSString *kw = [[NSString stringWithUTF8String:def->keywords] lowercaseString];
    NSString *code = [[NSString stringWithUTF8String:def->code] lowercaseString];

    if ([glyph isEqualToString:queryLower]) return 10000;
    if (exactCodeMatch && [code isEqualToString:queryLower]) return 9500;
    if ([name isEqualToString:queryLower]) return 9000;

    NSInteger total = 0;
    for (NSString *tok in tokens) {
        if (![tok length]) continue;
        NSInteger best = 0;
        if ([glyph isEqualToString:tok]) best = 5000;
        else if ([code isEqualToString:tok]) best = 4500;
        else if ([name hasPrefix:tok]) best = 1200;
        else if ([name rangeOfString:[@" " stringByAppendingString:tok]].location != NSNotFound) best = 950;
        else if ([name rangeOfString:tok].location != NSNotFound) best = 600;
        else if ([code hasPrefix:tok]) best = 500;
        else {
            NSArray *kwWords = [kw componentsSeparatedByString:@" "];
            for (NSString *w in kwWords) {
                if ([w isEqualToString:tok]) { best = MAX(best, 850); break; }
                if ([w hasPrefix:tok]) { best = MAX(best, 520); }
                else if ([w rangeOfString:tok].location != NSNotFound) { best = MAX(best, 260); }
            }
        }
        if (best == 0) return -1;
        total += best;
    }
    if ([name hasPrefix:queryLower]) total += 800;
    else if ([name rangeOfString:queryLower].location != NSNotFound) total += 300;
    return total;
}

static NSInteger qiCompareSearchResults(id objA, id objB, void *ctx) {
    QIDisplayItem *a = objA;
    QIDisplayItem *b = objB;
    if (a->score != b->score) return a->score > b->score ? NSOrderedAscending : NSOrderedDescending;
    if (a->kind != b->kind) return a->kind < b->kind ? NSOrderedAscending : NSOrderedDescending;
    if (a->order != b->order) return a->order < b->order ? NSOrderedAscending : NSOrderedDescending;
    return [a->name compare:b->name options:NSCaseInsensitiveSearch];
}

static NSInteger qiCompareEmojiRecents(id objA, id objB, void *ctx) {
    QIDisplayItem *a = objA;
    QIDisplayItem *b = objB;
    if (a->recent != b->recent) return a->recent ? NSOrderedAscending : NSOrderedDescending;
    if (a->recent && b->recent) return a->score > b->score ? NSOrderedAscending : NSOrderedDescending;
    return NSOrderedSame;
}

static NSArray *qiSearchCatalog(QIMode mode, NSString *rawQuery, NSArray *recents) {
    NSString *trimmed = [(rawQuery ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *qLower = [trimmed lowercaseString];
    NSMutableArray *tokens = [NSMutableArray array];
    for (NSString *part in [qLower componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]) {
        if ([part length]) [tokens addObject:part];
    }
    BOOL exactCode = ([qLower hasPrefix:@"u+"] && [qLower length] >= 4);
    NSMutableArray *results = [NSMutableArray array];
    NSSet *recentSet = [NSSet setWithArray:recents ?: [NSArray array]];

    if (mode == QIModeAll || mode == QIModeSymbols) {
        for (size_t i = 0; i < kSymbolCount; i++) {
            NSInteger s = qiScoreDef(&kSymbols[i], qLower, tokens, exactCode);
            if (s < 0) continue;
            if (mode == QIModeAll && [qLower length] > 0) s += 20;
            QIDisplayItem *it = [QIDisplayItem new];
            it->kind = QIItemSymbol;
            it->glyph = [[NSString stringWithUTF8String:kSymbols[i].glyph] retain];
            it->name = [[NSString stringWithUTF8String:kSymbols[i].name] retain];
            it->code = [[NSString stringWithUTF8String:kSymbols[i].code] retain];
            it->keywords = [[NSString stringWithUTF8String:kSymbols[i].keywords] retain];
            it->score = s;
            it->order = i;
            [results addObject:it];
            [it release];
        }
    }

    if (mode == QIModeAll || mode == QIModeEmoji) {
        if (mode == QIModeEmoji && ![qLower length] && [recents count] > 0) {
            // Put session-only recents first in order
            for (NSString *rg in recents) {
                for (size_t i = 0; i < kEmojiCount; i++) {
                    if (strcmp(kEmoji[i].glyph, [rg UTF8String]) == 0) {
                        QIDisplayItem *it = [QIDisplayItem new];
                        it->kind = QIItemEmoji;
                        it->glyph = [[NSString stringWithUTF8String:kEmoji[i].glyph] retain];
                        it->name = [[NSString stringWithUTF8String:kEmoji[i].name] retain];
                        it->code = [[NSString stringWithUTF8String:kEmoji[i].code] retain];
                        it->keywords = [[NSString stringWithUTF8String:kEmoji[i].keywords] retain];
                        it->recent = YES;
                        it->score = 20000 - (NSInteger)[results count];
                        [results addObject:it];
                        [it release];
                        break;
                    }
                }
            }
        }
        NSMutableSet *seenEmoji = [NSMutableSet set];
        for (size_t i = 0; i < kEmojiCount; i++) {
            NSString *g = [NSString stringWithUTF8String:kEmoji[i].glyph];
            if ([seenEmoji containsObject:g]) continue;
            [seenEmoji addObject:g];
            if (mode == QIModeEmoji && ![qLower length] && [recentSet containsObject:g]) {
                // Already emitted in the Recents section above
                continue;
            }
            NSInteger s = qiScoreDef(&kEmoji[i], qLower, tokens, exactCode);
            if (s < 0) continue;
            if (![qLower length] && [recentSet containsObject:g]) s += 500;
            QIDisplayItem *it = [QIDisplayItem new];
            it->kind = QIItemEmoji;
            it->glyph = [g retain];
            it->name = [[NSString stringWithUTF8String:kEmoji[i].name] retain];
            it->code = [[NSString stringWithUTF8String:kEmoji[i].code] retain];
            it->keywords = [[NSString stringWithUTF8String:kEmoji[i].keywords] retain];
            it->recent = [recentSet containsObject:g];
            it->score = s;
            it->order = i;
            [results addObject:it];
            [it release];
        }
    }

    if ([qLower length] > 0) {
        [results sortUsingFunction:qiCompareSearchResults context:NULL];
    } else if (mode == QIModeEmoji && [recents count] > 0) {
        // Keep recents pinned at the front, catalog order after
        [results sortUsingFunction:qiCompareEmojiRecents context:NULL];
    }
    return results;
}

// ============================================================================
// 3. PangoCairo HiDPI Glyph Renderer (Color Emoji + Crisp Symbols)
// ============================================================================

typedef struct { int x, y, width, height; } QIPangoRect;
typedef void *(*PangoCreateLayoutFn)(cairo_t *);
typedef void *(*PangoFontDescFromStrFn)(const char *);
typedef void (*PangoFontDescFreeFn)(void *);
typedef void (*PangoLayoutSetFontDescFn)(void *, const void *);
typedef void (*PangoLayoutSetTextFn)(void *, const char *, int);
typedef void (*PangoLayoutGetPixelExtentsFn)(void *, QIPangoRect *, QIPangoRect *);
typedef void (*PangoShowLayoutFn)(cairo_t *, void *);
typedef void (*GObjectUnrefFn)(void *);

typedef struct {
    BOOL tried;
    BOOL ready;
    PangoCreateLayoutFn createLayout;
    PangoFontDescFromStrFn fontDescFromStr;
    PangoFontDescFreeFn fontDescFree;
    PangoLayoutSetFontDescFn setFontDesc;
    PangoLayoutSetTextFn setText;
    PangoLayoutGetPixelExtentsFn getPixelExtents;
    PangoShowLayoutFn showLayout;
    GObjectUnrefFn unref;
} QIPangoBridge;

static QIPangoBridge *qiPango(void) {
    static QIPangoBridge b;
    if (b.tried) return b.ready ? &b : NULL;
    b.tried = YES;
    void *pc = dlopen("libpangocairo-1.0.so.0", RTLD_LAZY | RTLD_LOCAL);
    void *p = dlopen("libpango-1.0.so.0", RTLD_LAZY | RTLD_LOCAL);
    void *go = dlopen("libgobject-2.0.so.0", RTLD_LAZY | RTLD_LOCAL);
    if (!pc || !p || !go) return NULL;
    b.createLayout = dlsym(pc, "pango_cairo_create_layout");
    b.showLayout = dlsym(pc, "pango_cairo_show_layout");
    b.fontDescFromStr = dlsym(p, "pango_font_description_from_string");
    b.fontDescFree = dlsym(p, "pango_font_description_free");
    b.setFontDesc = dlsym(p, "pango_layout_set_font_description");
    b.setText = dlsym(p, "pango_layout_set_text");
    b.getPixelExtents = dlsym(p, "pango_layout_get_pixel_extents");
    b.unref = dlsym(go, "g_object_unref");
    b.ready = b.createLayout && b.showLayout && b.fontDescFromStr && b.fontDescFree &&
              b.setFontDesc && b.setText && b.getPixelExtents && b.unref;
    return b.ready ? &b : NULL;
}

static NSImage *qiRenderGlyphImage(NSString *glyph, BOOL isEmoji, CGFloat ptSize, unsigned int inkHex,
                                   NSMutableDictionary *cache) {
    if (![glyph length]) return nil;
    NSString *key = [NSString stringWithFormat:@"%d:%.0f:%06x:%@",
        isEmoji ? 1 : 0, ptSize, isEmoji ? 0u : (inkHex & 0xffffffu), glyph];
    NSImage *cached = [cache objectForKey:key];
    if (cached) return cached;

    QIPangoBridge *pb = qiPango();
    if (!pb) return nil;

    int boxPt = (int)ceil(ptSize * 1.45);
    int pix = boxPt * 2; // 2x HiDPI crisp rasterization
    cairo_surface_t *surf = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, pix, pix);
    if (cairo_surface_status(surf) != CAIRO_STATUS_SUCCESS) {
        cairo_surface_destroy(surf);
        return nil;
    }
    cairo_t *cr = cairo_create(surf);
    cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
    cairo_set_source_rgba(cr, 0, 0, 0, 0);
    cairo_paint(cr);
    cairo_set_operator(cr, CAIRO_OPERATOR_OVER);

    double r = ((inkHex >> 16) & 255) / 255.0;
    double g = ((inkHex >> 8) & 255) / 255.0;
    double bl = (inkHex & 255) / 255.0;
    cairo_set_source_rgba(cr, r, g, bl, 1.0);

    void *layout = pb->createLayout(cr);
    char fontStr[128];
    if (isEmoji) {
        snprintf(fontStr, sizeof(fontStr), "Noto Color Emoji, FreeSans, DejaVu Sans %.1f", ptSize * 1.5);
    } else {
        snprintf(fontStr, sizeof(fontStr), "Inter, DejaVu Sans, FreeSans %.1f", ptSize * 1.5);
    }
    void *desc = pb->fontDescFromStr(fontStr);
    pb->setFontDesc(layout, desc);
    const char *utf8 = [glyph UTF8String];
    pb->setText(layout, utf8, -1);

    QIPangoRect ink, logical;
    pb->getPixelExtents(layout, &ink, &logical);
    int contentW = MAX(1, MAX(ink.width, logical.width));
    int contentH = MAX(1, MAX(ink.height, logical.height));
    double maxDim = pix - 4.0;
    double scale = 1.0;
    if (contentW > maxDim) scale = fmin(scale, maxDim / contentW);
    if (contentH > maxDim) scale = fmin(scale, maxDim / contentH);

    cairo_save(cr);
    double drawW = logical.width * scale;
    double drawH = logical.height * scale;
    if (ink.width > 0 && ink.height > 0 && isEmoji) {
        double ix = (pix - ink.width * scale) * 0.5 - ink.x * scale;
        double iy = (pix - ink.height * scale) * 0.5 - ink.y * scale;
        cairo_translate(cr, ix, iy);
    } else {
        cairo_translate(cr, (pix - drawW) * 0.5, (pix - drawH) * 0.5);
    }
    cairo_scale(cr, scale, scale);
    pb->showLayout(cr, layout);
    cairo_restore(cr);

    pb->fontDescFree(desc);
    pb->unref(layout);
    cairo_destroy(cr);
    cairo_surface_flush(surf);

    const unsigned char *src = cairo_image_surface_get_data(surf);
    int stride = cairo_image_surface_get_stride(surf);
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:pix pixelsHigh:pix
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSCalibratedRGBColorSpace
        bytesPerRow:pix * 4 bitsPerPixel:32] autorelease];
    unsigned char *dst = [rep bitmapData];
    for (int y = 0; y < pix; y++) {
        const unsigned char *row = src + y * stride;
        unsigned char *out = dst + y * pix * 4;
        for (int x = 0; x < pix; x++) {
            uint8_t b0 = row[x * 4 + 0];
            uint8_t g0 = row[x * 4 + 1];
            uint8_t r0 = row[x * 4 + 2];
            uint8_t a0 = row[x * 4 + 3];
            if (a0 == 0) {
                out[x * 4 + 0] = out[x * 4 + 1] = out[x * 4 + 2] = out[x * 4 + 3] = 0;
            } else if (a0 == 255) {
                out[x * 4 + 0] = r0;
                out[x * 4 + 1] = g0;
                out[x * 4 + 2] = b0;
                out[x * 4 + 3] = 255;
            } else {
                out[x * 4 + 0] = (uint8_t)MIN(255, ((int)r0 * 255 + a0 / 2) / a0);
                out[x * 4 + 1] = (uint8_t)MIN(255, ((int)g0 * 255 + a0 / 2) / a0);
                out[x * 4 + 2] = (uint8_t)MIN(255, ((int)b0 * 255 + a0 / 2) / a0);
                out[x * 4 + 3] = a0;
            }
        }
    }
    cairo_surface_destroy(surf);

    NSImage *img = [[[NSImage alloc] initWithSize:NSMakeSize(boxPt, boxPt)] autorelease];
    [img addRepresentation:rep];
    [img setSize:NSMakeSize(boxPt, boxPt)];
    if ([cache count] > 512) [cache removeAllObjects];
    [cache setObject:img forKey:key];
    return img;
}

// ============================================================================
// 4. Verified Recent Captures Loader (libpng + bounds + IEND verification)
// ============================================================================

static NSString *qiRelativeTime(time_t mtime, time_t now) {
    long diff = (long)(now - mtime);
    if (diff < 60) return @"Just now";
    if (diff < 3600) return [NSString stringWithFormat:@"%ldm ago", diff / 60];
    if (diff < 86400) return [NSString stringWithFormat:@"%ldh ago", diff / 3600];
    if (diff < 172800) return @"Yesterday";
    struct tm tmBuf;
    if (localtime_r(&mtime, &tmBuf)) {
        char buf[32];
        strftime(buf, sizeof(buf), "%b %d", &tmBuf);
        return [NSString stringWithUTF8String:buf];
    }
    return @"Recent";
}

static QICaptureItem *qiLoadVerifiedPNG(NSString *fullPath, NSString *filename, time_t mtime, time_t now) {
    int fd = open([fullPath fileSystemRepresentation], O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return nil;
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 64 || st.st_size > (off_t)LMClipboardImageBytes) {
        close(fd);
        return nil;
    }
    size_t len = (size_t)st.st_size;
    uint8_t *buf = malloc(len);
    if (!buf) { close(fd); return nil; }
    size_t pos = 0;
    while (pos < len) {
        ssize_t n = read(fd, buf + pos, len - pos);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { free(buf); close(fd); return nil; }
        pos += (size_t)n;
    }
    close(fd);

    static const uint8_t sig[8] = {137, 80, 78, 71, 13, 10, 26, 10};
    static const uint8_t end[12] = {0, 0, 0, 0, 'I', 'E', 'N', 'D', 174, 66, 96, 130};
    if (memcmp(buf, sig, sizeof(sig)) != 0 || memcmp(buf + len - sizeof(end), end, sizeof(end)) != 0) {
        free(buf);
        return nil;
    }
    png_image in;
    memset(&in, 0, sizeof(in));
    in.version = PNG_IMAGE_VERSION;
    if (!png_image_begin_read_from_memory(&in, buf, len)) {
        free(buf);
        return nil;
    }
    unsigned w = in.width, h = in.height;
    if (!w || !h || w > (unsigned)LMClipboardImageEdge || h > (unsigned)LMClipboardImageEdge ||
        (uint64_t)w * h > (uint64_t)LMClipboardImagePixels) {
        png_image_free(&in);
        free(buf);
        return nil;
    }
    in.format = PNG_FORMAT_RGBA;
    uint8_t *rgba = malloc((size_t)w * h * 4);
    if (!rgba || !png_image_finish_read(&in, NULL, rgba, 0, NULL)) {
        png_image_free(&in);
        free(rgba);
        free(buf);
        return nil;
    }
    free(buf);

    // Area-average downscale to max 144x96 (72x48 pt at 2x)
    double scale = 1.0;
    if (w > 144) scale = 144.0 / w;
    if (scale * h > 96) scale = 96.0 / h;
    unsigned tw = MAX(1u, (unsigned)(scale * w + 0.5));
    unsigned th = MAX(1u, (unsigned)(scale * h + 0.5));
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)tw pixelsHigh:(NSInteger)th
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSCalibratedRGBColorSpace
        bytesPerRow:(NSInteger)(tw * 4) bitsPerPixel:32] autorelease];
    uint8_t *dest = [rep bitmapData];
    for (unsigned y = 0; y < th; y++) {
        for (unsigned x = 0; x < tw; x++) {
            uint64_t sum[4] = {0, 0, 0, 0};
            unsigned count = 0;
            unsigned v0 = y * h / th, v1 = MAX(v0 + 1, (y + 1) * h / th);
            unsigned u0 = x * w / tw, u1 = MAX(u0 + 1, (x + 1) * w / tw);
            for (unsigned v = v0; v < v1 && v < h; v++) {
                for (unsigned u = u0; u < u1 && u < w; u++) {
                    const uint8_t *p = rgba + 4 * ((size_t)v * w + u);
                    for (int i = 0; i < 3; i++) sum[i] += (uint64_t)p[i] * p[3];
                    sum[3] += p[3];
                    count++;
                }
            }
            uint8_t *d = dest + 4 * ((size_t)y * tw + x);
            for (int i = 0; i < 3; i++) d[i] = sum[3] ? (uint8_t)(sum[i] / sum[3]) : 0;
            d[3] = count ? (uint8_t)(sum[3] / count) : 255;
        }
    }
    free(rgba);

    NSSize logical = NSMakeSize(tw * 0.5, th * 0.5);
    NSImage *thumb = [[[NSImage alloc] initWithSize:logical] autorelease];
    [thumb addRepresentation:rep];
    [thumb setSize:logical];

    QICaptureItem *item = [QICaptureItem new];
    item->path = [fullPath copy];
    item->filename = [filename copy];
    item->stem = [[filename stringByDeletingPathExtension] copy];
    item->width = w;
    item->height = h;
    item->mtime = mtime;
    item->thumbnail = [thumb retain];
    item->detail = [[NSString stringWithFormat:@"%u × %u   ·   %@", w, h, qiRelativeTime(mtime, now)] retain];
    return [item autorelease];
}

typedef struct {
    char *path;
    char *name;
    time_t mtime;
} QICandFile;

static int qiCmpCand(const void *a, const void *b) {
    const QICandFile *ca = a, *cb = b;
    if (ca->mtime != cb->mtime) return cb->mtime > ca->mtime ? 1 : -1;
    return strcmp(ca->name, cb->name);
}

static NSArray *qiLoadRecentCaptures(NSString *dirPath) {
    NSMutableArray *captures = [NSMutableArray array];
    if (![dirPath length]) return captures;
    DIR *dir = opendir([dirPath fileSystemRepresentation]);
    if (!dir) return captures;
    QICandFile *cands = NULL;
    size_t count = 0, cap = 0;
    struct dirent *ent;
    while ((ent = readdir(dir)) != NULL) {
        if (ent->d_name[0] == '.') continue;
        size_t nlen = strlen(ent->d_name);
        if (nlen < 5 || strcasecmp(ent->d_name + nlen - 4, ".png") != 0) continue;
        NSString *name = [NSString stringWithUTF8String:ent->d_name];
        if (!name) continue;
        NSString *full = [dirPath stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat([full fileSystemRepresentation], &st) != 0 || !S_ISREG(st.st_mode)) continue;
        if (count == cap) {
            cap = cap ? cap * 2 : 16;
            cands = realloc(cands, cap * sizeof(QICandFile));
        }
        cands[count].path = strdup([full fileSystemRepresentation]);
        cands[count].name = strdup(ent->d_name);
        cands[count].mtime = st.st_mtime;
        count++;
    }
    closedir(dir);
    if (!count) { free(cands); return captures; }
    qsort(cands, count, sizeof(QICandFile), qiCmpCand);
    time_t now = time(NULL);
    for (size_t i = 0; i < count && [captures count] < 8; i++) {
        NSString *full = [NSString stringWithUTF8String:cands[i].path];
        NSString *name = [NSString stringWithUTF8String:cands[i].name];
        QICaptureItem *capItem = qiLoadVerifiedPNG(full, name, cands[i].mtime, now);
        if (capItem) [captures addObject:capItem];
    }
    for (size_t i = 0; i < count; i++) { free(cands[i].path); free(cands[i].name); }
    free(cands);
    return captures;
}

// ============================================================================
// 5. Minimal JSON helpers & IPC globals
// ============================================================================

static int gDestFD = -1;
static char gInsertMode = 'C'; // 'P' = direct caret insert, 'X' = protected field, 'C' = foreign/copy
static int gOutW = 0, gOutH = 0;
static NSString *gPicturesDir = nil;
static NSMutableArray *gRecents = nil;
static NSString *gLockPath = nil;
static BOOL gAIWriteReady = NO;

static NSString *qiExtractWritePrompt(NSString *rawQuery) {
    if (!gAIWriteReady || ![rawQuery length]) return nil;
    NSString *trimmed = [rawQuery stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([trimmed hasPrefix:@"?"]) {
        NSString *p = [[trimmed substringFromIndex:1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        return [p length] ? p : nil;
    }
    NSString *low = [trimmed lowercaseString];
    if ([low hasPrefix:@"write:"]) {
        NSString *p = [[trimmed substringFromIndex:6] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        return [p length] ? p : nil;
    }
    if ([low hasPrefix:@"draft:"]) {
        NSString *p = [[trimmed substringFromIndex:6] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        return [p length] ? p : nil;
    }
    return nil;
}

static NSString *qiJSONString(NSDictionary *dict, NSString *key) {
    id v = [dict objectForKey:key];
    return [v isKindOfClass:[NSString class]] ? v : nil;
}

static void qiSendShellJSON(NSDictionary *payload) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    if (!data || ![data length]) return;
    send(0, [data bytes], [data length], MSG_NOSIGNAL);
}

static BOOL qiCopyTextWithWlCopy(NSString *text) {
    if (![text length]) return NO;
    const char *utf8 = [text UTF8String];
    size_t len = strlen(utf8);
    int pipefd[2];
    if (pipe2(pipefd, O_CLOEXEC) != 0) return NO;
    pid_t pid = fork();
    if (pid < 0) { close(pipefd[0]); close(pipefd[1]); return NO; }
    if (pid == 0) {
        dup2(pipefd[0], STDIN_FILENO);
        int devnull = open("/dev/null", O_WRONLY | O_CLOEXEC);
        if (devnull >= 0) { dup2(devnull, STDOUT_FILENO); dup2(devnull, STDERR_FILENO); }
        char *const argv[] = {"/usr/bin/wl-copy", "--type", "text/plain;charset=utf-8", NULL};
        execv(argv[0], argv);
        _exit(127);
    }
    close(pipefd[0]);
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(pipefd[1], utf8 + off, len - off);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        off += (size_t)n;
    }
    close(pipefd[1]);
    int status = 0;
    waitpid(pid, &status, 0);
    return WIFEXITED(status) && WEXITSTATUS(status) == 0 && off == len;
}

static BOOL qiCopyPNGWithWlCopy(NSString *path) {
    int fd = open([path fileSystemRepresentation], O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return NO;
    pid_t pid = fork();
    if (pid < 0) { close(fd); return NO; }
    if (pid == 0) {
        dup2(fd, STDIN_FILENO);
        int devnull = open("/dev/null", O_WRONLY | O_CLOEXEC);
        if (devnull >= 0) { dup2(devnull, STDOUT_FILENO); dup2(devnull, STDERR_FILENO); }
        char *const argv[] = {"/usr/bin/wl-copy", "--type", "image/png", NULL};
        execv(argv[0], argv);
        _exit(127);
    }
    close(fd);
    int status = 0;
    waitpid(pid, &status, 0);
    return WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

static void qiConnectTarget(int pid) {
    if (pid <= 1) { gInsertMode = 'C'; return; }
    int fd = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (fd < 0) { gInsertMode = 'C'; return; }
    struct sockaddr_un addr = { .sun_family = AF_UNIX };
    int len = snprintf(addr.sun_path + 1, sizeof(addr.sun_path) - 1, "lumen-quick-insert-%d", pid);
    struct ucred peer;
    socklen_t psize = sizeof(peer);
    if (connect(fd, (struct sockaddr *)&addr, (socklen_t)(offsetof(struct sockaddr_un, sun_path) + 1 + len)) != 0 ||
        getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &peer, &psize) != 0 ||
        peer.pid != pid || peer.uid != getuid()) {
        close(fd);
        gInsertMode = 'C';
        return;
    }
    struct pollfd pfd = { .fd = fd, .events = POLLIN };
    if (poll(&pfd, 1, 250) <= 0 || !(pfd.revents & POLLIN)) {
        close(fd);
        gInsertMode = 'C';
        return;
    }
    unsigned char buf[32];
    ssize_t n = recv(fd, buf, sizeof(buf), MSG_DONTWAIT);
    if (n == 1 && buf[0] == 'X') {
        close(fd);
        gInsertMode = 'X';
        return;
    }
    if (n >= 4 && buf[0] == 'P') {
        gDestFD = fd;
        gInsertMode = 'P';
        return;
    }
    close(fd);
    gInsertMode = 'C';
}

// ============================================================================
// 6. Quick Insert UI (LMUtilityWindow 420x460, Calc Card, Grid & Captures)
// ============================================================================

@class QuickInsertView;

@interface QuickCalcCard : NSView {
@public
    BOOL selected;
    BOOL isAIDraft;
    BOOL aiDraftPending;
    BOOL aiDraftReady;
    NSString *expr;
    NSString *value;
    NSString *detail;
    id target;
    SEL action;
}
@end

@implementation QuickCalcCard
- (void)dealloc {
    [expr release]; [value release]; [detail release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (NSString *)accessibilityRole { return NSAccessibilityButtonRole; }
- (NSString *)accessibilityLabel {
    if (isAIDraft) return [value length] ? [NSString stringWithFormat:@"Help Me Write: %@", value] : @"Help Me Write";
    return [value length] ? [NSString stringWithFormat:@"= %@", value] : @"";
}
- (BOOL)accessibilityPerformPress {
    if (target && action) [NSApp sendAction:action to:target from:self];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    if (target && action) [NSApp sendAction:action to:target from:self];
}
- (void)drawRect:(NSRect)dirty {
    if (![value length]) return;
    LMPalette p = LMPaletteCurrent();
    NSRect card = NSInsetRect([self bounds], 0.5, 0.5);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:card
        xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(selected ? p.accentSoft : p.controlBg) setFill];
    [path fill];
    [LMRawColor(selected ? p.accentBorder : p.border) setStroke];
    [path setLineWidth:selected ? LMStrokeFocus : LMStrokeRule];
    [path stroke];

    NSString *hint = isAIDraft
        ? (aiDraftPending ? @"On this device…" : (aiDraftReady ? (gInsertMode == 'P' ? @"Enter to Insert" : @"Enter to Copy") : @"Enter to Draft"))
        : (gInsertMode == 'P' ? @"Enter · Shift+Enter" : @"Enter to Copy");
    NSDictionary *hintAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(11, LMTypeMediumWeight), NSFontAttributeName,
        LMRawColor(selected ? p.accentText : p.muted), NSForegroundColorAttributeName, nil];
    CGFloat hw = ceil([hint sizeWithAttributes:hintAttrs].width) + 12.0;
    NSRect pill = NSMakeRect(NSMaxX(card) - hw - LMSpace3, isAIDraft ? 10.0 : 21.0, hw, 22.0);
    CGFloat textMaxW = MAX(60.0, NSMinX(pill) - LMSpace4 - LMSpace2);

    if (isAIDraft) {
        LMDrawLabel(@"Help Me Write · Gemma On this device",
                    NSMakeRect(LMSpace4, 8.0, textMaxW, LMTypeCaptionHeight + 2),
                    LMFontWeight(11, LMTypeSemiBoldWeight),
                    LMRawColor(selected ? p.accentText : p.mutedStrong));
        NSDictionary *bodyAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(LMTypeLabelSize, aiDraftReady ? LMTypeRegularWeight : LMTypeMediumWeight), NSFontAttributeName,
            LMRawColor(aiDraftReady ? p.ink : p.muted), NSForegroundColorAttributeName, nil];
        [value drawInRect:NSMakeRect(LMSpace4, 28.0, NSWidth(card) - 2 * LMSpace4, MAX(24.0, NSHeight(card) - 36.0))
           withAttributes:bodyAttrs];
    } else {
        NSString *display = [NSString stringWithFormat:@"= %@", value];
        NSDictionary *valAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(22, LMTypeSemiBoldWeight), NSFontAttributeName,
            LMRawColor(selected ? p.accentText : p.ink), NSForegroundColorAttributeName, nil];
        NSString *fitted = LMFitTabular(display, textMaxW, valAttrs);
        LMDrawTabularString(fitted, NSMakePoint(LMSpace4, 10.0), valAttrs);

        NSString *sub = [detail length] ? [NSString stringWithFormat:@"%@   ·   %@", expr ?: @"", detail] : (expr ?: @"");
        LMDrawLabel(sub, NSMakeRect(LMSpace4, 40.0, textMaxW, LMTypeCaptionHeight + 2),
                    LMFontWeight(LMTypeCaptionSize, LMTypeRegularWeight), LMRawColor(p.muted));
    }

    NSBezierPath *pillPath = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:6 yRadius:6];
    [LMRawColor(selected ? p.controlBg : p.surfaceAltBg) setFill];
    [pillPath fill];
    [LMRawColor(selected ? p.accentBorder : p.border) setStroke];
    [pillPath setLineWidth:LMStrokeRule];
    [pillPath stroke];
    [hint drawAtPoint:NSMakePoint(NSMinX(pill) + 6.0, NSMinY(pill) + 4.0) withAttributes:hintAttrs];
}
@end

enum {
    QISymbolRowH = 46,
    QICaptureRowH = 62,
    QIEmojiCols = 6,
    QIEmojiCellW = 62,
    QIEmojiCellH = 54,
    QIEmojiPadX = 12,
    QIEmojiHeaderH = 22
};

@interface QuickInsertResults : LMRowList {
@public
    NSArray *items;
    NSArray *keys;
    QIMode mode;
    NSUInteger current;
    BOOL hasRecentsHeader;
    NSUInteger recentCount;
    BOOL suppressSelection;
    NSMutableDictionary *glyphCache;
    id owner;
}
- (void)reloadItems:(NSArray *)newItems mode:(QIMode)newMode hasRecentHeader:(BOOL)hdr recentCount:(NSUInteger)rc;
- (CGFloat)contentHeightForWidth:(CGFloat)w;
@end

@interface QuickInsertView : NSView <NSTextFieldDelegate> {
@public
    LMBarField *search;
    LMSegments *segments;
    QuickCalcCard *calcCard;
    LMScrollView *scroll;
    QuickInsertResults *results;
    NSTextField *emptyLabel;
    NSTextField *statusLabel;
    LMBarButton *altButton;
    LMBarButton *primaryButton;
    NSArray *captures;
    QICalcResult calc;
    BOOL calcSelected;
    NSString *aiPrompt;
    NSString *aiDraftText;
    NSString *aiDraftError;
    BOOL aiDraftPending;
    int aiReqId;
    QIMode mode;
    BOOL committing;
    BOOL copiedFeedback;
    NSTimer *lockTimer;
}
- (void)layoutUI;
- (void)syncAICard;
- (void)refreshAppearance:(NSNotification *)note;
- (void)updateQuery;
- (void)selectionChanged;
- (void)commitPrimary:(BOOL)shift;
- (void)commitSecondary;
- (BOOL)handleKey:(NSEvent *)event;
@end

@implementation QuickInsertResults
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        glyphCache = [NSMutableDictionary new];
        [self setTracksHoveredRow:YES];
    }
    return self;
}
- (void)dealloc {
    [items release]; [keys release]; [glyphCache release];
    [super dealloc];
}
- (BOOL)isEmojiGrid { return mode == QIModeEmoji; }
- (CGFloat)gridOffsetY:(NSUInteger)i {
    if (!hasRecentsHeader || i < recentCount) return hasRecentsHeader ? QIEmojiHeaderH : 0.0;
    NSUInteger recentRows = (recentCount + QIEmojiCols - 1) / QIEmojiCols;
    return QIEmojiHeaderH + recentRows * QIEmojiCellH + QIEmojiHeaderH;
}
- (CGFloat)contentHeightForWidth:(CGFloat)w {
    NSUInteger n = [items count];
    if (!n) return 0;
    if (mode == QIModeCaptures) return n * QICaptureRowH;
    if (mode == QIModeEmoji) {
        if (hasRecentsHeader) {
            NSUInteger recentRows = (recentCount + QIEmojiCols - 1) / QIEmojiCols;
            NSUInteger rest = n > recentCount ? (n - recentCount) : 0;
            NSUInteger restRows = (rest + QIEmojiCols - 1) / QIEmojiCols;
            return QIEmojiHeaderH + recentRows * QIEmojiCellH + (rest ? (QIEmojiHeaderH + restRows * QIEmojiCellH) : 0) + LMSpace2;
        }
        NSUInteger rows = (n + QIEmojiCols - 1) / QIEmojiCols;
        return rows * QIEmojiCellH + LMSpace2;
    }
    return n * QISymbolRowH;
}
- (NSRect)rectForRow:(NSUInteger)i {
    if (i >= [items count]) return NSZeroRect;
    CGFloat w = NSWidth([self bounds]);
    if (mode == QIModeCaptures) {
        return NSMakeRect(0, i * QICaptureRowH, w, QICaptureRowH);
    }
    if (mode == QIModeEmoji) {
        CGFloat cellW = floor((w - 2 * QIEmojiPadX) / QIEmojiCols);
        if (hasRecentsHeader && i >= recentCount) {
            NSUInteger j = i - recentCount;
            CGFloat base = [self gridOffsetY:i];
            NSUInteger r = j / QIEmojiCols, c = j % QIEmojiCols;
            return NSMakeRect(QIEmojiPadX + c * cellW, base + r * QIEmojiCellH, cellW, QIEmojiCellH);
        }
        CGFloat base = hasRecentsHeader ? QIEmojiHeaderH : 0.0;
        NSUInteger r = i / QIEmojiCols, c = i % QIEmojiCols;
        return NSMakeRect(QIEmojiPadX + c * cellW, base + r * QIEmojiCellH, cellW, QIEmojiCellH);
    }
    return NSMakeRect(0, i * QISymbolRowH, w, QISymbolRowH);
}
- (NSUInteger)indexAtPoint:(NSPoint)p {
    for (NSUInteger i = 0; i < [items count]; i++) {
        if (NSPointInRect(p, [self rectForRow:i])) return i;
    }
    return NSNotFound;
}
- (void)reloadItems:(NSArray *)newItems mode:(QIMode)newMode hasRecentHeader:(BOOL)hdr recentCount:(NSUInteger)rc {
    [items release];
    items = [newItems retain];
    mode = newMode;
    hasRecentsHeader = hdr;
    recentCount = rc;
    NSMutableArray *newKeys = [NSMutableArray arrayWithCapacity:[items count]];
    for (NSUInteger i = 0; i < [items count]; i++) {
        QIDisplayItem *it = [items objectAtIndex:i];
        if (it->kind == QIItemCapture && it->capture)
            [newKeys addObject:it->capture->path];
        else
            [newKeys addObject:[NSString stringWithFormat:@"%lu:%@:%@", (unsigned long)i, it->code ?: @"", it->glyph ?: @""]];
    }
    [keys release];
    keys = [newKeys retain];
    if (current >= [items count]) current = 0;
    [self publishRows:keys selected:(suppressSelection || ![keys count]) ? nil : [keys objectAtIndex:current]];
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel { return @"Quick Insert results"; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [items count]) return nil;
    QIDisplayItem *it = [items objectAtIndex:i];
    if (it->kind == QIItemCapture && it->capture) {
        return [NSString stringWithFormat:@"%@, %@", it->capture->stem, it->capture->detail];
    }
    return [NSString stringWithFormat:@"%@ · %@", it->name, it->code];
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i >= [items count]) return NO;
    suppressSelection = NO;
    current = i;
    [self publishRows:keys selected:[keys objectAtIndex:i]];
    [self scrollRectToVisible:[self rectForRow:i]];
    [(QuickInsertView *)owner selectionChanged];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i]) return NO;
    [(QuickInsertView *)owner commitPrimary:NO];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = [self indexAtPoint:p];
    if (i == NSNotFound) return;
    if ([event clickCount] == 2) [self activateRow:i];
    else {
        QuickInsertView *qv = owner;
        if (qv && qv->calcSelected) {
            qv->calcSelected = NO;
            qv->calcCard->selected = NO;
            [qv->calcCard setNeedsDisplay:YES];
        }
        [self selectRow:i];
    }
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    if (mode == QIModeEmoji && hasRecentsHeader && [items count] > 0) {
        LMDrawLabel(@"RECENT", NSMakeRect(QIEmojiPadX + 4, 4, 120, 16),
                    LMFontWeight(11, LMTypeSemiBoldWeight), LMRawColor(p.muted));
        if ([items count] > recentCount) {
            CGFloat hdrY = [self gridOffsetY:recentCount] - QIEmojiHeaderH + 4;
            LMDrawLabel(@"ALL EMOJI", NSMakeRect(QIEmojiPadX + 4, hdrY, 120, 16),
                        LMFontWeight(11, LMTypeSemiBoldWeight), LMRawColor(p.muted));
        }
    }
    for (NSUInteger i = 0; i < [items count]; i++) {
        NSRect row = [self rectForRow:i];
        if (!NSIntersectsRect(row, dirty)) continue;
        QIDisplayItem *it = [items objectAtIndex:i];
        BOOL drawSel = !suppressSelection;
        if (drawSel) {
            [self drawSelectionForRow:i inRect:NSInsetRect(row, mode == QIModeEmoji ? 2 : 4, mode == QIModeEmoji ? 2 : 2)];
        }
        if (it->kind == QIItemCapture && it->capture) {
            QICaptureItem *cap = it->capture;
            NSRect tile = NSMakeRect(LMSpace3, NSMinY(row) + 7, 72, 48);
            NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:tile xRadius:6 yRadius:6];
            [LMRawColor(p.surfaceAltBg) setFill];
            [tp fill];
            if (cap->thumbnail) {
                NSSize sz = [cap->thumbnail size];
                CGFloat sc = MIN(NSWidth(tile) / MAX(1, sz.width), NSHeight(tile) / MAX(1, sz.height));
                NSRect dest = NSMakeRect(round(NSMidX(tile) - sz.width * sc * 0.5),
                                         round(NSMidY(tile) - sz.height * sc * 0.5),
                                         MAX(1, round(sz.width * sc)),
                                         MAX(1, round(sz.height * sc)));
                [NSGraphicsContext saveGraphicsState];
                [tp addClip];
                [cap->thumbnail drawInRect:dest fromRect:NSZeroRect operation:NSCompositeSourceOver
                                  fraction:1.0 respectFlipped:YES hints:nil];
                [NSGraphicsContext restoreGraphicsState];
            }
            [LMRawColor(p.border) setStroke];
            [tp setLineWidth:LMStrokeRule];
            [tp stroke];
            CGFloat tx = NSMaxX(tile) + LMSpace3;
            CGFloat tw = NSWidth(row) - tx - LMSpace3;
            LMDrawLabel(cap->stem, NSMakeRect(tx, NSMinY(row) + 12, tw, LMTypeLabelHeight + 2),
                        LMFontWeight(LMTypeLabelSize, LMTypeMediumWeight), LMRawColor(p.ink));
            LMDrawLabel(cap->detail, NSMakeRect(tx, NSMinY(row) + 32, tw, LMTypeCaptionHeight + 2),
                        LMFontWeight(LMTypeCaptionSize, LMTypeRegularWeight), LMRawColor(p.muted));
            continue;
        }
        if (mode == QIModeEmoji) {
            NSImage *img = qiRenderGlyphImage(it->glyph, YES, 22.0, p.ink, glyphCache);
            if (img) {
                NSSize sz = [img size];
                CGFloat side = MIN(34.0, MIN(NSWidth(row) - 6.0, NSHeight(row) - 6.0));
                NSRect dst = NSMakeRect(round(NSMidX(row) - side * 0.5), round(NSMidY(row) - side * 0.5), side, side);
                (void)sz;
                [img drawInRect:dst fromRect:NSZeroRect operation:NSCompositeSourceOver
                       fraction:1.0 respectFlipped:YES hints:nil];
            } else {
                NSDictionary *ga = [NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(22, NO), NSFontAttributeName, LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
                NSSize sz = [it->glyph sizeWithAttributes:ga];
                [it->glyph drawAtPoint:NSMakePoint(NSMidX(row) - sz.width * 0.5, NSMidY(row) - sz.height * 0.5)
                        withAttributes:ga];
            }
            continue;
        }
        // Row layout for All / Symbols
        NSRect badge = NSMakeRect(LMSpace3, NSMinY(row) + 6, 34, 34);
        NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:badge xRadius:7 yRadius:7];
        [LMRawColor(p.surfaceAltBg) setFill];
        [bp fill];
        [LMRawColor(p.border) setStroke];
        [bp setLineWidth:LMStrokeRule];
        [bp stroke];
        BOOL isEmoji = (it->kind == QIItemEmoji);
        NSImage *img = qiRenderGlyphImage(it->glyph, isEmoji, isEmoji ? 18.0 : 17.0, p.ink, glyphCache);
        if (img) {
            CGFloat side = isEmoji ? 26.0 : 25.0;
            NSRect dst = NSMakeRect(round(NSMidX(badge) - side * 0.5), round(NSMidY(badge) - side * 0.5), side, side);
            [img drawInRect:dst fromRect:NSZeroRect operation:NSCompositeSourceOver
                   fraction:1.0 respectFlipped:YES hints:nil];
        } else {
            NSDictionary *ga = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(18, NO), NSFontAttributeName, LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
            NSSize sz = [it->glyph sizeWithAttributes:ga];
            [it->glyph drawAtPoint:NSMakePoint(NSMidX(badge) - sz.width * 0.5, NSMidY(badge) - sz.height * 0.5)
                    withAttributes:ga];
        }
        CGFloat tx = NSMaxX(badge) + LMSpace3;
        CGFloat codeW = 62.0;
        CGFloat tw = NSWidth(row) - tx - codeW - LMSpace3;
        LMDrawLabel(it->name, NSMakeRect(tx, NSMinY(row) + 13, tw, LMTypeLabelHeight + 2),
                    LMFontWeight(LMTypeLabelSize, LMTypeMediumWeight), LMRawColor(p.ink));
        NSDictionary *ca = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(11, LMTypeRegularWeight), NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        NSSize csz = [it->code sizeWithAttributes:ca];
        [it->code drawAtPoint:NSMakePoint(NSWidth(row) - LMSpace3 - csz.width, NSMinY(row) + 16)
               withAttributes:ca];
    }
}
@end

@interface QuickInsertWindow : LMUtilityWindow
@end
@implementation QuickInsertWindow
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown &&
        [(QuickInsertView *)[self contentView] handleKey:event]) return;
    [super sendEvent:event];
}
@end

@implementation QuickInsertView
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(refreshAppearance:)
            name:LMAppearanceDidChangeNotification object:nil];
        [nc addObserver:self selector:@selector(refreshAppearance:)
            name:GSThemeDidActivateNotification object:nil];
        captures = [qiLoadRecentCaptures(gPicturesDir) retain];
        lockTimer = [[NSTimer scheduledTimerWithTimeInterval:0.08 target:self
            selector:@selector(checkLock:) userInfo:nil repeats:YES] retain];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [lockTimer invalidate]; [lockTimer release];
    [captures release];
    [aiPrompt release]; [aiDraftText release]; [aiDraftError release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (void)checkLock:(NSTimer *)timer {
    if (gLockPath && access([gLockPath fileSystemRepresentation], F_OK) == 0) {
        if (gDestFD >= 0) { close(gDestFD); gDestFD = -1; }
        _exit(0);
    }
    if (aiDraftPending && !committing) {
        char buf[65536];
        ssize_t n = recv(0, buf, sizeof(buf) - 1, MSG_DONTWAIT);
        if (n > 0) {
            buf[n] = '\0';
            id obj = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:buf length:(NSUInteger)n]
                                                     options:0 error:NULL];
            if ([obj isKindOfClass:[NSDictionary class]]) {
                NSDictionary *msg = obj;
                if ([[msg objectForKey:@"op"] isEqualToString:@"ai_draft_reply"] &&
                    [[msg objectForKey:@"req_id"] intValue] == aiReqId) {
                    aiDraftPending = NO;
                    if ([[msg objectForKey:@"ok"] boolValue]) {
                        [aiDraftText release];
                        aiDraftText = [[msg objectForKey:@"text"] copy];
                        [aiDraftError release];
                        aiDraftError = nil;
                    } else {
                        [aiDraftText release];
                        aiDraftText = nil;
                        [aiDraftError release];
                        aiDraftError = [[msg objectForKey:@"error"] copy] ?: [@"Draft failed." retain];
                    }
                    [self syncAICard];
                    [self layoutUI];
                    [self selectionChanged];
                }
            }
        }
    }
}
- (void)syncAICard {
    if ([aiPrompt length]) {
        calcCard->isAIDraft = YES;
        calcCard->aiDraftPending = aiDraftPending;
        calcCard->aiDraftReady = ([aiDraftText length] > 0);
        [calcCard->expr release];
        calcCard->expr = [aiPrompt copy];
        [calcCard->value release];
        if (aiDraftPending) calcCard->value = [@"Drafting locally with Gemma…" retain];
        else if ([aiDraftText length]) calcCard->value = [aiDraftText copy];
        else if ([aiDraftError length]) calcCard->value = [aiDraftError copy];
        else calcCard->value = [[NSString stringWithFormat:@"“%@” — Press Enter to draft", aiPrompt] retain];
        [calcCard->detail release];
        calcCard->detail = nil;
        [calcCard setNeedsDisplay:YES];
    } else {
        calcCard->isAIDraft = NO;
        calcCard->aiDraftPending = NO;
        calcCard->aiDraftReady = NO;
    }
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.windowBg) setFill];
    NSRectFill([self bounds]);
    if (scroll) {
        NSRect card = NSInsetRect([scroll frame], -LMStrokeRule * 0.5, -LMStrokeRule * 0.5);
        NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:card
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [LMRawColor(p.controlBg) setFill];
        [path fill];
        [LMRawColor(p.border) setStroke];
        [path setLineWidth:LMStrokeRule];
        [path stroke];
    }
}
- (void)calcClicked:(id)sender {
    calcSelected = YES;
    calcCard->selected = YES;
    results->suppressSelection = YES;
    [calcCard setNeedsDisplay:YES];
    [results setNeedsDisplay:YES];
    [self selectionChanged];
    [self commitPrimary:NO];
}
- (void)modeChanged:(id)sender {
    mode = (QIMode)[segments selectedIndex];
    [self updateQuery];
}
- (void)primaryPressed:(id)sender { [self commitPrimary:NO]; }
- (void)altPressed:(id)sender { [self commitSecondary]; }
- (void)layoutUI {
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    CGFloat pad = LMSpace3;
    CGFloat colW = MAX(220.0, w - 2 * pad);
    [search setFrame:NSMakeRect(pad, pad, colW, 34)];
    [segments setFrame:NSMakeRect(pad, 54, colW, 32)];
    CGFloat y = 94;
    if (calc.matched || [aiPrompt length]) {
        [calcCard setHidden:NO];
        CGFloat cardH = [aiPrompt length] ? ([aiDraftText length] ? 116 : 74) : 64;
        [calcCard setFrame:NSMakeRect(pad, y, colW, cardH)];
        y += cardH + 8;
    } else {
        [calcCard setHidden:YES];
    }
    CGFloat footerH = 48;
    CGFloat scrollH = MAX(80.0, (h - footerH) - y);
    NSRect sf = NSMakeRect(pad, y, colW, scrollH);
    [scroll setFrame:sf];
    [emptyLabel setFrame:NSInsetRect(sf, LMSpace4, LMSpace4)];
    NSSize cs = [scroll contentSize];
    CGFloat ch = MAX(cs.height, [results contentHeightForWidth:cs.width]);
    [results setFrameSize:NSMakeSize(cs.width, ch)];

    CGFloat btnY = h - 40;
    BOOL capMode = (mode == QIModeCaptures) && !calcSelected;
    CGFloat primaryW = capMode ? (gInsertMode == 'P' ? 92 : 96) : 76;
    CGFloat altW = capMode ? (gInsertMode == 'P' ? 96 : 86) : 68;
    BOOL showAlt = capMode || (gInsertMode == 'P');
    [primaryButton setFrame:NSMakeRect(w - pad - primaryW, btnY, primaryW, LMSizeTarget)];
    [altButton setHidden:!showAlt];
    if (showAlt) {
        [altButton setFrame:NSMakeRect(w - pad - primaryW - 6 - altW, btnY, altW, LMSizeTarget)];
    }
    CGFloat statusRight = showAlt ? (NSMinX([altButton frame]) - LMSpace2) : (NSMinX([primaryButton frame]) - LMSpace2);
    [statusLabel setFrame:NSMakeRect(pad, btnY + 7, MAX(60.0, statusRight - pad), LMTypeCaptionHeight + 4)];
    [self setNeedsDisplay:YES];
}
- (void)refreshAppearance:(NSNotification *)note {
    LMAppearanceRefresh();
    LMPalette p = LMPaletteCurrent();
    if ([self window]) [[self window] setBackgroundColor:LMRawColor(p.windowBg)];
    [search setDrawsBackground:YES];
    [search setTextColor:LMRawColor(p.ink)];
    [search setBackgroundColor:LMRawColor(p.controlBg)];
    LMSyncTextFieldEditor(search);
    [search setNeedsDisplay:YES];
    [segments setSelectedIndex:[segments selectedIndex]];
    [segments setNeedsDisplay:YES];
    [statusLabel setTextColor:LMRawColor(copiedFeedback ? p.success : (gInsertMode == 'X' ? p.warning : p.muted))];
    [emptyLabel setTextColor:LMRawColor(p.muted)];
    [primaryButton configure:[primaryButton title] label:[primaryButton title] selected:NO palette:p];
    [altButton configure:[altButton title] label:[altButton title] selected:NO palette:p];
    if (results) {
        [results->glyphCache removeAllObjects];
        [results setNeedsDisplay:YES];
    }
    [calcCard setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}
- (void)selectionChanged {
    if (copiedFeedback) return;
    LMPalette p = LMPaletteCurrent();
    BOOL hasAI = ([aiPrompt length] > 0) && calcSelected;
    BOOL hasCalc = !hasAI && calc.matched && calcSelected;
    QIDisplayItem *sel = (!hasAI && !hasCalc && results->current < [results->items count])
        ? [results->items objectAtIndex:results->current] : nil;
    BOOL isCap = sel && sel->kind == QIItemCapture && sel->capture;
    BOOL enabled = hasAI ? !aiDraftPending : (hasCalc || (sel != nil));

    NSString *primTitle = hasAI
        ? (aiDraftPending ? @"Drafting…" : ([aiDraftText length] ? (gInsertMode == 'P' ? @"Insert" : @"Copy") : @"Draft"))
        : (isCap ? (gInsertMode == 'P' ? @"Insert Link" : @"Copy Image")
                 : (gInsertMode == 'P' ? @"Insert" : @"Copy"));
    NSString *altTitle = isCap ? (gInsertMode == 'P' ? @"Copy Image" : @"Copy Link")
                               : @"Copy";
    [primaryButton configure:primTitle label:primTitle selected:NO palette:p];
    [primaryButton setEnabled:enabled];
    [altButton configure:altTitle label:altTitle selected:NO palette:p];
    [altButton setEnabled:hasAI ? ([aiDraftText length] > 0 && !aiDraftPending) : enabled];

    NSString *status = @"";
    if (gInsertMode == 'X') {
        status = @"Protected field — Copy only";
        [statusLabel setTextColor:LMRawColor(p.warning)];
    } else if (hasAI) {
        status = aiDraftPending ? @"Generating locally on this device…"
               : ([aiDraftText length] ? @"Ready — Enter inserts draft" : @"Gemma · On this device");
        [statusLabel setTextColor:LMRawColor(p.accentText)];
    } else if (hasCalc) {
        status = [NSString stringWithFormat:@"= %s", calc.value];
        [statusLabel setTextColor:LMRawColor(p.accentText)];
    } else if (isCap) {
        status = sel->capture->detail;
        [statusLabel setTextColor:LMRawColor(p.muted)];
    } else if (sel) {
        status = [NSString stringWithFormat:@"%@ · %@", sel->name, sel->code];
        [statusLabel setTextColor:LMRawColor(p.muted)];
    } else if (mode == QIModeCaptures) {
        status = @"No verified PNG captures found";
        [statusLabel setTextColor:LMRawColor(p.muted)];
    } else {
        status = gAIWriteReady ? @"Try “em dash”, 72 F to C, or “? 3-item agenda”"
                               : @"Try “em dash”, “rocket”, or 72 F to C";
        [statusLabel setTextColor:LMRawColor(p.muted)];
    }
    [statusLabel setStringValue:status];
    [statusLabel setToolTip:status];
    [self layoutUI];
}
- (void)updateQuery {
    copiedFeedback = NO;
    NSString *query = [search stringValue] ?: @"";
    NSString *extractedPrompt = qiExtractWritePrompt(query);
    if (![extractedPrompt isEqualToString:aiPrompt]) {
        [aiPrompt release];
        aiPrompt = [extractedPrompt copy];
        [aiDraftText release]; aiDraftText = nil;
        [aiDraftError release]; aiDraftError = nil;
        aiDraftPending = NO;
        aiReqId++;
    }
    if ([aiPrompt length]) {
        memset(&calc, 0, sizeof(calc));
        [self syncAICard];
        calcSelected = YES;
        calcCard->selected = YES;
        results->suppressSelection = YES;
    } else {
        calc = LMEvaluateQuickInsert(query);
        [self syncAICard];
        [calcCard->expr release]; [calcCard->value release]; [calcCard->detail release];
        calcCard->expr = calc.matched ? [[NSString stringWithUTF8String:query ? [query UTF8String] : ""] copy] : nil;
        calcCard->value = calc.matched ? [[NSString stringWithUTF8String:calc.value] copy] : nil;
        calcCard->detail = calc.matched ? [[NSString stringWithUTF8String:calc.detail] copy] : nil;
        calcSelected = calc.matched;
        calcCard->selected = calcSelected;
        results->suppressSelection = calcSelected;
    }

    NSArray *list = nil;
    BOOL hdr = NO;
    NSUInteger rc = 0;
    if (mode == QIModeCaptures) {
        NSString *q = [[query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
        NSMutableArray *capItems = [NSMutableArray array];
        for (QICaptureItem *cap in captures) {
            if (![q length] || [[cap->filename lowercaseString] rangeOfString:q].location != NSNotFound ||
                [[cap->detail lowercaseString] rangeOfString:q].location != NSNotFound) {
                QIDisplayItem *it = [QIDisplayItem new];
                it->kind = QIItemCapture;
                it->name = [cap->stem retain];
                it->code = [@"PNG" retain];
                it->capture = [cap retain];
                [capItems addObject:it];
                [it release];
            }
        }
        list = capItems;
    } else {
        NSString *trimmed = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        list = qiSearchCatalog(mode, query, gRecents);
        if (mode == QIModeEmoji && ![trimmed length] && [gRecents count] > 0) {
            for (QIDisplayItem *it in list) {
                if (it->recent) rc++;
            }
            hdr = (rc > 0);
        }
    }
    results->current = 0;
    [results reloadItems:list mode:mode hasRecentHeader:hdr recentCount:rc];
    [emptyLabel setHidden:([list count] > 0)];
    if ([aiPrompt length] && ![list count]) {
        [emptyLabel setStringValue:gInsertMode == 'P'
            ? @"Runs locally offline on this device with Gemma.\n\nPress Enter to draft or insert directly at the cursor, or edit your prompt above to draft again."
            : @"Runs locally offline on this device with Gemma.\n\nPress Enter to draft or copy to the clipboard, or edit your prompt above to draft again."];
    } else if (calc.matched && ![list count]) {
        [emptyLabel setStringValue:gInsertMode == 'P'
            ? @"Enter inserts the result directly at the cursor without changing the clipboard.\n\nShift+Enter inserts the full equation.\n\nMore examples:\n• 72 F to C\n• 64 MiB to MB\n• 0xFF to dec  ·  42 to bin"
            : @"Enter copies the result to the clipboard.\n\nShift+Enter copies the full equation.\n\nMore examples:\n• 72 F to C\n• 64 MiB to MB\n• 0xFF to dec  ·  42 to bin"];
    } else {
        [emptyLabel setStringValue:mode == QIModeCaptures
            ? @"Take a screenshot to see verified PNG captures here."
            : @"No matches. Try another word or type math like 128 * 1.0825."];
    }
    [self layoutUI];
    [scroll scrollPoint:NSZeroPoint];
    [self selectionChanged];
}
- (void)controlTextDidChange:(NSNotification *)note {
    [self updateQuery];
}
- (void)showCopiedAndClose {
    copiedFeedback = YES;
    LMPalette p = LMPaletteCurrent();
    [statusLabel setTextColor:LMRawColor(p.success)];
    [statusLabel setStringValue:@"Copied — paste with Ctrl+V"];
    [statusLabel display];
    [self performSelector:@selector(finishClose) withObject:nil afterDelay:0.15];
}
- (void)finishClose {
    committing = YES;
    [[self window] close];
    _exit(0);
}
- (void)insertTextAtTarget:(NSString *)text recentEmoji:(NSString *)emoji {
    if (![text length]) return;
    if (emoji) {
        qiSendShellJSON([NSDictionary dictionaryWithObjectsAndKeys:
            @"recent", @"op", emoji, @"glyph", nil]);
    }
    if (gInsertMode != 'P' || gDestFD < 0) {
        if (qiCopyTextWithWlCopy(text)) [self showCopiedAndClose];
        return;
    }
    committing = YES;
    [[self window] orderOut:nil];
    [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                             beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.015]];
    qiSendShellJSON([NSDictionary dictionaryWithObject:@"commit" forKey:@"op"]);
    struct pollfd pfd = { .fd = 0, .events = POLLIN };
    char answer = 'N';
    if (poll(&pfd, 1, 1000) > 0 && (pfd.revents & POLLIN)) {
        if (recv(0, &answer, 1, MSG_DONTWAIT) != 1) answer = 'N';
    }
    if (answer == 'Y' && (!gLockPath || access([gLockPath fileSystemRepresentation], F_OK) != 0)) {
        const char *utf8 = [text UTF8String];
        size_t len = strlen(utf8);
        if (len > 0 && len < 65536) {
            send(gDestFD, utf8, len, MSG_NOSIGNAL);
        }
    }
    close(gDestFD);
    gDestFD = -1;
    _exit(0);
}
- (void)commitPrimary:(BOOL)shift {
    if (committing) return;
    if ([aiPrompt length] && calcSelected) {
        if (aiDraftPending) return;
        if ([aiDraftText length]) {
            [self insertTextAtTarget:aiDraftText recentEmoji:nil];
            return;
        }
        aiDraftPending = YES;
        [aiDraftError release]; aiDraftError = nil;
        aiReqId++;
        [self syncAICard];
        [self selectionChanged];
        qiSendShellJSON([NSDictionary dictionaryWithObjectsAndKeys:
            @"ai_draft", @"op",
            aiPrompt, @"prompt",
            [NSNumber numberWithInt:aiReqId], @"req_id", nil]);
        return;
    }
    if (calc.matched && calcSelected) {
        NSString *out = [NSString stringWithUTF8String:shift ? calc.equation : calc.value];
        [self insertTextAtTarget:out recentEmoji:nil];
        return;
    }
    if (results->current >= [results->items count]) return;
    QIDisplayItem *it = [results->items objectAtIndex:results->current];
    if (it->kind == QIItemCapture && it->capture) {
        if (gInsertMode == 'P') {
            NSString *payload = shift
                ? it->capture->path
                : [NSString stringWithFormat:@"![%@](%@)", it->capture->stem, it->capture->path];
            [self insertTextAtTarget:payload recentEmoji:nil];
        } else {
            if (qiCopyPNGWithWlCopy(it->capture->path)) [self showCopiedAndClose];
        }
        return;
    }
    [self insertTextAtTarget:it->glyph recentEmoji:(it->kind == QIItemEmoji ? it->glyph : nil)];
}
- (void)commitSecondary {
    if (committing) return;
    if ([aiPrompt length] && calcSelected) {
        if ([aiDraftText length] && qiCopyTextWithWlCopy(aiDraftText)) [self showCopiedAndClose];
        return;
    }
    if (calc.matched && calcSelected) {
        if (qiCopyTextWithWlCopy([NSString stringWithUTF8String:calc.value])) [self showCopiedAndClose];
        return;
    }
    if (results->current >= [results->items count]) return;
    QIDisplayItem *it = [results->items objectAtIndex:results->current];
    if (it->kind == QIItemCapture && it->capture) {
        if (gInsertMode == 'P') {
            if (qiCopyPNGWithWlCopy(it->capture->path)) [self showCopiedAndClose];
        } else {
            NSString *md = [NSString stringWithFormat:@"![%@](%@)", it->capture->stem, it->capture->path];
            if (qiCopyTextWithWlCopy(md)) [self showCopiedAndClose];
        }
        return;
    }
    if (it->kind == QIItemEmoji) {
        qiSendShellJSON([NSDictionary dictionaryWithObjectsAndKeys:
            @"recent", @"op", it->glyph, @"glyph", nil]);
    }
    if (qiCopyTextWithWlCopy(it->glyph)) [self showCopiedAndClose];
}
- (void)cycleMode:(NSInteger)delta {
    NSInteger next = ((NSInteger)mode + delta + 4) % 4;
    [segments setSelectedIndex:next];
    mode = (QIMode)next;
    [self updateQuery];
    [[self window] makeFirstResponder:search];
}
- (BOOL)handleKey:(NSEvent *)event {
    id fr = [[self window] firstResponder];
    if ([fr isKindOfClass:[NSTextView class]] && [(NSTextView *)fr hasMarkedText]) return NO;
    NSString *chars = [event charactersIgnoringModifiers];
    if ([chars length] != 1) return NO;
    unichar c = [chars characterAtIndex:0];
    NSUInteger flags = [event modifierFlags];
    BOOL ctrl = (flags & (NSControlKeyMask | NSCommandKeyMask)) != 0;
    BOOL shift = (flags & NSShiftKeyMask) != 0;

    if (c == 27) {
        if (gDestFD >= 0) { close(gDestFD); gDestFD = -1; }
        _exit(0);
    }
    if (c == '\r' || c == 3) {
        if (![event isARepeat]) [self commitPrimary:shift];
        return YES;
    }
    if (ctrl && (c == NSRightArrowFunctionKey || c == NSLeftArrowFunctionKey)) {
        [self cycleMode:(c == NSRightArrowFunctionKey) ? 1 : -1];
        return YES;
    }
    if (c == NSTabCharacter) {
        [self cycleMode:shift ? -1 : 1];
        return YES;
    }
    if (c == NSBackTabCharacter) {
        [self cycleMode:-1];
        return YES;
    }
    if (c == 'f' && ctrl) {
        [[self window] makeFirstResponder:search];
        [search selectText:nil];
        return YES;
    }
    NSUInteger count = [results->items count];
    if (c == NSDownArrowFunctionKey) {
        if (calc.matched && calcSelected) {
            if (count > 0) {
                calcSelected = NO;
                calcCard->selected = NO;
                [calcCard setNeedsDisplay:YES];
                [results selectRow:0];
            }
            return YES;
        }
        if (count > 0) {
            NSUInteger step = (mode == QIModeEmoji) ? QIEmojiCols : 1;
            NSUInteger next = MIN(count - 1, results->current + step);
            [results selectRow:next];
        }
        return YES;
    }
    if (c == NSUpArrowFunctionKey) {
        if (calc.matched && calcSelected) return YES;
        NSUInteger step = (mode == QIModeEmoji) ? QIEmojiCols : 1;
        if (results->current < step || count == 0) {
            if (calc.matched) {
                calcSelected = YES;
                calcCard->selected = YES;
                results->suppressSelection = YES;
                [calcCard setNeedsDisplay:YES];
                [results setNeedsDisplay:YES];
                [self selectionChanged];
            } else if (count > 0) {
                [results selectRow:0];
            }
        } else {
            [results selectRow:results->current - step];
        }
        return YES;
    }
    return NO;
}
- (void)windowDidResignKey:(NSNotification *)note {
    if (!committing) {
        if (gDestFD >= 0) { close(gDestFD); gDestFD = -1; }
        _exit(0);
    }
}
- (void)buildUI {
    LMPalette p = LMPaletteCurrent();
    search = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [search setFont:LMFont(LMTypeLabelSize, NO)];
    NSString *placeholder = gAIWriteReady
        ? @"Find emoji, symbols, math, or ? to draft…"
        : @"Find emoji, symbols, captures, or type math…";
    [[search cell] setPlaceholderString:placeholder];
    [search setToolTip:placeholder];
    [search setDelegate:self];
    [self addSubview:search];

    segments = [[[LMSegments alloc] initWithFrame:NSZeroRect
        labels:[NSArray arrayWithObjects:@"All", @"Symbols", @"Emoji", @"Captures", nil]
        target:self action:@selector(modeChanged:)] autorelease];
    [segments setSegmentFont:LMFontWeight(13, LMTypeMediumWeight)];
    [self addSubview:segments];

    calcCard = [[[QuickCalcCard alloc] initWithFrame:NSZeroRect] autorelease];
    calcCard->target = self;
    calcCard->action = @selector(calcClicked:);
    [calcCard setHidden:YES];
    [self addSubview:calcCard];

    scroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setHasVerticalScroller:YES];
    [scroll setDrawsBackground:NO];
    [scroll setVerticalLineScroll:QISymbolRowH];
    results = [[[QuickInsertResults alloc] initWithFrame:NSZeroRect] autorelease];
    results->owner = self;
    [scroll setDocumentView:results];
    [self addSubview:scroll];

    emptyLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [emptyLabel setEditable:NO]; [emptyLabel setSelectable:NO];
    [emptyLabel setBezeled:NO]; [emptyLabel setDrawsBackground:NO];
    [emptyLabel setFont:LMFont(LMTypeLabelSize, NO)];
    [emptyLabel setTextColor:LMRawColor(p.muted)];
    [[emptyLabel cell] setWraps:YES];
    [self addSubview:emptyLabel];

    statusLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [statusLabel setEditable:NO]; [statusLabel setSelectable:NO];
    [statusLabel setBezeled:NO]; [statusLabel setDrawsBackground:NO];
    [statusLabel setFont:LMFontWeight(LMTypeCaptionSize, LMTypeMediumWeight)];
    [statusLabel setTextColor:LMRawColor(p.muted)];
    [self addSubview:statusLabel];

    altButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [altButton setOutlined:YES];
    [altButton configure:@"Copy" label:@"Copy" selected:NO palette:p];
    [altButton setTarget:self]; [altButton setAction:@selector(altPressed:)];
    [self addSubview:altButton];

    primaryButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [primaryButton setPrimary:YES];
    [primaryButton configure:@"Insert" label:@"Insert" selected:NO palette:p];
    [primaryButton setTarget:self]; [primaryButton setAction:@selector(primaryPressed:)];
    [self addSubview:primaryButton];

    [self updateQuery];
    [[self window] makeFirstResponder:search];
    [self refreshAppearance:nil];
}
@end

@interface QuickInsertApp : NSObject
@end
@implementation QuickInsertApp
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSRect screen = [[NSScreen mainScreen] visibleFrame];
    CGFloat maxW = gOutW ? (CGFloat)gOutW - 24.0 : NSWidth(screen) - 24.0;
    CGFloat maxH = gOutH ? (CGFloat)gOutH - 96.0 : NSHeight(screen) - 96.0;
    CGFloat w = MAX(320.0, MIN(420.0, maxW));
    CGFloat h = MAX(340.0, MIN(460.0, maxH));
    NSRect r = NSMakeRect(0, 0, w, h);
    QuickInsertWindow *window = [[QuickInsertWindow alloc] initWithContentRect:r
        styleMask:NSTitledWindowMask | NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setContentMinSize:r.size];
    [window setContentMaxSize:r.size];
    [window setTitle:@"Quick Insert"];
    [window setAcceptsMouseMovedEvents:YES];
    QuickInsertView *view = [[QuickInsertView alloc] initWithFrame:r];
    [window setContentView:view];
    [window setDelegate:view];
    LMUtilityMenu(@"Quick Insert", @"Insert", YES);
    [window center];
    [window makeKeyAndOrderFront:nil];
    [view buildUI];
}
@end

static int qiRunCLI(int argc, char **argv) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    if (argc >= 3 && strcmp(argv[1], "--eval") == 0) {
        NSString *expr = [NSString stringWithUTF8String:argv[2]];
        QICalcResult r = LMEvaluateQuickInsert(expr);
        NSDictionary *dict = r.matched
            ? [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:YES], @"matched",
                [NSString stringWithUTF8String:r.value], @"value",
                [NSString stringWithUTF8String:r.equation], @"equation",
                [NSString stringWithUTF8String:r.detail], @"detail", nil]
            : [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"matched"];
        NSData *json = [NSJSONSerialization dataWithJSONObject:dict options:0 error:NULL];
        fwrite([json bytes], 1, [json length], stdout);
        fputc('\n', stdout);
        [pool drain];
        return 0;
    }
    if (argc >= 2 && strcmp(argv[1], "--catalog-counts") == 0) {
        printf("{\"symbols\":%zu,\"emoji\":%zu}\n", kSymbolCount, kEmojiCount);
        [pool drain];
        return 0;
    }
    if (argc >= 4 && strcmp(argv[1], "--search") == 0) {
        QIMode mode = QIModeAll;
        if (strcasecmp(argv[2], "symbols") == 0) mode = QIModeSymbols;
        else if (strcasecmp(argv[2], "emoji") == 0) mode = QIModeEmoji;
        NSString *query = [NSString stringWithUTF8String:argv[3]];
        NSArray *hits = qiSearchCatalog(mode, query, nil);
        NSMutableArray *arr = [NSMutableArray array];
        for (NSUInteger i = 0; i < [hits count] && i < 20; i++) {
            QIDisplayItem *it = [hits objectAtIndex:i];
            [arr addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                it->glyph, @"glyph",
                it->name, @"name",
                it->code, @"code",
                it->kind == QIItemEmoji ? @"emoji" : @"symbol", @"kind", nil]];
        }
        NSData *json = [NSJSONSerialization dataWithJSONObject:arr options:0 error:NULL];
        fwrite([json bytes], 1, [json length], stdout);
        fputc('\n', stdout);
        [pool drain];
        return 0;
    }
    [pool drain];
    return -1;
}

int main(int argc, char **argv) {
    if (argc >= 2 && strncmp(argv[1], "--", 2) == 0) {
        int rc = qiRunCLI(argc, argv);
        if (rc >= 0) return rc;
    }
    prctl(PR_SET_PDEATHSIG, SIGKILL);
    signal(SIGPIPE, SIG_IGN);
    struct timeval tv = {2, 0};
    setsockopt(0, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    const char *runtime = getenv("LUMEN_RUN") ?: getenv("XDG_RUNTIME_DIR");
    if (runtime && *runtime) {
        gLockPath = [[[NSString stringWithUTF8String:runtime] stringByAppendingPathComponent:@"locked"] retain];
        if (access([gLockPath fileSystemRepresentation], F_OK) == 0) _exit(0);
    }

    char buf[8192];
    ssize_t n = recv(0, buf, sizeof(buf) - 1, 0);
    int targetPid = 0;
    gRecents = [NSMutableArray new];
    if (n > 0) {
        buf[n] = '\0';
        NSData *data = [NSData dataWithBytes:buf length:(NSUInteger)n];
        id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if ([obj isKindOfClass:[NSDictionary class]]) {
            NSDictionary *cfg = obj;
            targetPid = [[cfg objectForKey:@"pid"] intValue];
            gOutW = [[cfg objectForKey:@"width"] intValue];
            gOutH = [[cfg objectForKey:@"height"] intValue];
            NSString *pic = qiJSONString(cfg, @"pictures_dir");
            if ([pic length]) gPicturesDir = [pic copy];
            gAIWriteReady = [[cfg objectForKey:@"ai_write_ready"] boolValue];
            id rec = [cfg objectForKey:@"recents"];
            if ([rec isKindOfClass:[NSArray class]]) {
                for (id g in rec) {
                    if ([g isKindOfClass:[NSString class]] && [g length] && [gRecents count] < 12)
                        [gRecents addObject:g];
                }
            }
        }
    }
    if (!gPicturesDir) {
        const char *envPic = getenv("LUMEN_PICTURES");
        gPicturesDir = envPic && *envPic
            ? [[NSString stringWithUTF8String:envPic] retain]
            : [[NSHomeDirectory() stringByAppendingPathComponent:@"Pictures"] retain];
    }

    qiConnectTarget(targetPid);

    [NSApplication sharedApplication];
    [NSApp setDelegate:[QuickInsertApp new]];
    [NSApp run];
    [pool drain];
    return 0;
}
