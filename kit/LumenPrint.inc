// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenPrint.h"
#import "LumenFormats.h"
#import "LumenChoice.h"
#import "LumenScroll.inc"
#import "LumenField.inc"
#import "LumenBar.inc"
#import "LumenSegments.inc"
#import "LumenForm.inc"
#import "LumenLifetime.inc"
#ifndef LUMEN_PRINT_EXTERNAL_PROGRESS
#import "LumenProgress.inc"
#endif

#import <objc/runtime.h>
#include <ctype.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <locale.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

NSString *const LMPrintDestinationPDF = @"__pdf__";

// ============================================================================
// Paper Presets & Geometry
// ============================================================================

static const LMPaperSpec kLMPaperPresets[] = {
    { "letter",  "US Letter", "8.5 × 11 in",   "Letter",  612.0,  792.0  },
    { "a4",      "A4",        "210 × 297 mm",  "A4",      595.28, 841.89 },
    { "legal",   "US Legal",  "8.5 × 14 in",   "Legal",   612.0,  1008.0 },
    { "tabloid", "Tabloid",   "11 × 17 in",    "Tabloid", 792.0,  1224.0 },
    { "a5",      "A5",        "148 × 210 mm",  "A5",      419.53, 595.28 },
    { "4x6",     "4 × 6 in",  "102 × 152 mm",  "4x6",     288.0,  432.0  }
};

const LMPaperSpec *LMPaperPresets(NSUInteger *countOut) {
    if (countOut) *countOut = sizeof(kLMPaperPresets) / sizeof(kLMPaperPresets[0]);
    return kLMPaperPresets;
}

const LMPaperSpec *LMPaperSpecForID(NSString *paperID) {
    NSString *needle = [paperID lowercaseString];
    NSUInteger count = 0;
    const LMPaperSpec *list = LMPaperPresets(&count);
    for (NSUInteger i = 0; i < count; i++) {
        if ([needle isEqualToString:[NSString stringWithUTF8String:list[i].identifier]]) {
            return &list[i];
        }
    }
    return &list[0];
}

NSString *LMDefaultPaperID(void) {
    const char *envPaper = getenv("LUMEN_DEFAULT_PAPER");
    if (envPaper && *envPaper) {
        NSString *cand = [[NSString stringWithUTF8String:envPaper] lowercaseString];
        NSUInteger count = 0;
        const LMPaperSpec *list = LMPaperPresets(&count);
        for (NSUInteger i = 0; i < count; i++) {
            if ([cand isEqualToString:[NSString stringWithUTF8String:list[i].identifier]]) return cand;
        }
    }
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:@"LumenPrintPaperID"];
    if ([saved length]) {
        NSString *cand = [saved lowercaseString];
        NSUInteger count = 0;
        const LMPaperSpec *list = LMPaperPresets(&count);
        for (NSUInteger i = 0; i < count; i++) {
            if ([cand isEqualToString:[NSString stringWithUTF8String:list[i].identifier]]) return cand;
        }
    }
    // The paper of the place: Letter in the United States, Canada, Mexico, Chile and a few more.
    return LMPaperLetter() ? @"letter" : @"a4";
}

NSSize LMPaperSizeForID(NSString *paperID, BOOL landscape) {
    const LMPaperSpec *spec = LMPaperSpecForID(paperID);
    CGFloat w = spec->widthPoints;
    CGFloat h = spec->heightPoints;
    return landscape ? NSMakeSize(h, w) : NSMakeSize(w, h);
}

NSRect LMPrintableRectForPaper(NSString *paperID, BOOL landscape, CGFloat marginPoints) {
    NSSize sz = LMPaperSizeForID(paperID, landscape);
    CGFloat m = marginPoints >= 0 ? marginPoints : (MIN(sz.width, sz.height) < 360.0 ? 20.0 : 44.0);
    m = MIN(m, floor(MIN(sz.width, sz.height) * 0.25));
    return NSMakeRect(m, m, MAX(1.0, sz.width - 2.0 * m), MAX(1.0, sz.height - 2.0 * m));
}

// ============================================================================
// Page Range Parser & Sheet Counter
// ============================================================================

static NSString *lmNormalizeDashes(NSString *s) {
    if (![s length]) return @"";
    NSMutableString *m = [NSMutableString stringWithString:s];
    [m replaceOccurrencesOfString:@"\u2013" withString:@"-" options:0 range:NSMakeRange(0, [m length])];
    [m replaceOccurrencesOfString:@"\u2014" withString:@"-" options:0 range:NSMakeRange(0, [m length])];
    [m replaceOccurrencesOfString:@"\u2212" withString:@"-" options:0 range:NSMakeRange(0, [m length])];
    return m;
}

static BOOL lmParsePositiveNumber(NSString *token, NSUInteger *valueOut) {
    NSString *t = [token stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![t length] || [t length] > 6) return NO;
    NSUInteger val = 0;
    for (NSUInteger i = 0; i < [t length]; i++) {
        unichar c = [t characterAtIndex:i];
        if (c < '0' || c > '9') return NO;
        val = val * 10 + (NSUInteger)(c - '0');
    }
    *valueOut = val;
    return YES;
}

BOOL LMParsePageRange(NSString *input, NSUInteger totalPages, NSArray **pagesOut, NSString **errorOut) {
    if (pagesOut) *pagesOut = nil;
    if (errorOut) *errorOut = nil;
    if (totalPages == 0) totalPages = 1;

    NSString *norm = [lmNormalizeDashes(input ?: @"")
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![norm length]) {
        if (errorOut) *errorOut = @"Enter page numbers or ranges, such as 1–3, 5.";
        return NO;
    }

    NSArray *parts = [norm componentsSeparatedByCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@",;"]];
    NSMutableIndexSet *chosen = [NSMutableIndexSet indexSet];
    BOOL sawToken = NO;

    for (NSString *rawPart in parts) {
        NSString *part = [rawPart stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![part length]) {
            if (errorOut) *errorOut = @"Enter page numbers or ranges, such as 1–3, 5.";
            return NO;
        }
        sawToken = YES;
        NSRange dash = [part rangeOfString:@"-"];
        if (dash.location == NSNotFound) {
            NSUInteger page = 0;
            if (!lmParsePositiveNumber(part, &page)) {
                if (errorOut) *errorOut = @"Enter page numbers or ranges, such as 1–3, 5.";
                return NO;
            }
            if (page < 1 || page > totalPages) {
                if (errorOut) {
                    *errorOut = (totalPages == 1)
                        ? [NSString stringWithFormat:@"Page %lu is out of range. This document has 1 page.",
                           (unsigned long)page]
                        : [NSString stringWithFormat:@"Page %lu is out of range. Enter pages between 1 and %lu.",
                           (unsigned long)page, (unsigned long)totalPages];
                }
                return NO;
            }
            [chosen addIndex:page];
        } else {
            NSString *lhs = [part substringToIndex:dash.location];
            NSString *rhs = [part substringFromIndex:NSMaxRange(dash)];
            if ([rhs rangeOfString:@"-"].location != NSNotFound) {
                if (errorOut) *errorOut = @"Enter page numbers or ranges, such as 1–3, 5.";
                return NO;
            }
            NSUInteger startPage = 0, endPage = 0;
            if (!lmParsePositiveNumber(lhs, &startPage) || !lmParsePositiveNumber(rhs, &endPage)) {
                if (errorOut) *errorOut = @"Enter page numbers or ranges, such as 1–3, 5.";
                return NO;
            }
            if (startPage < 1 || endPage < 1 || startPage > totalPages || endPage > totalPages) {
                NSUInteger bad = (startPage < 1 || startPage > totalPages) ? startPage : endPage;
                if (errorOut) {
                    *errorOut = (totalPages == 1)
                        ? [NSString stringWithFormat:@"Page %lu is out of range. This document has 1 page.",
                           (unsigned long)bad]
                        : [NSString stringWithFormat:@"Page %lu is out of range. Enter pages between 1 and %lu.",
                           (unsigned long)bad, (unsigned long)totalPages];
                }
                return NO;
            }
            if (startPage > endPage) {
                if (errorOut) {
                    *errorOut = [NSString stringWithFormat:@"Start of range %lu–%lu must not exceed the end page.",
                                 (unsigned long)startPage, (unsigned long)endPage];
                }
                return NO;
            }
            [chosen addIndexesInRange:NSMakeRange(startPage, endPage - startPage + 1)];
        }
    }

    if (!sawToken || ![chosen count]) {
        if (errorOut) *errorOut = @"Enter page numbers or ranges, such as 1–3, 5.";
        return NO;
    }

    NSMutableArray *result = [NSMutableArray arrayWithCapacity:[chosen count]];
    NSUInteger idx = [chosen firstIndex];
    while (idx != NSNotFound) {
        [result addObject:[NSNumber numberWithUnsignedInteger:idx]];
        idx = [chosen indexGreaterThanIndex:idx];
    }
    if (pagesOut) *pagesOut = result;
    return YES;
}

NSUInteger LMPrintPhysicalSheets(NSUInteger selectedPages, LMPrintDuplexMode duplex, NSInteger copies, BOOL isPDF) {
    if (selectedPages == 0) return 0;
    if (isPDF) return selectedPages;
    NSUInteger c = (NSUInteger)MAX(1, copies);
    if (duplex != LMPrintDuplexNone) {
        NSUInteger perCopy = (selectedPages + 1) / 2;
        return perCopy * c;
    }
    return selectedPages * c;
}

BOOL LMPrintShouldUsePortal(void) {
    const char *force = getenv("LUMEN_USE_PRINT_PORTAL");
    if (force && *force) return strcmp(force, "0") != 0;
    struct stat st;
    return stat("/.flatpak-info", &st) == 0;
}

BOOL LMOpenPrintersSettings(void) {
    const char *fixturePath = getenv("LUMEN_PRINT_FIXTURE");
    if (fixturePath && *fixturePath) {
        NSData *raw = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:fixturePath]];
        if (raw) {
            NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:raw options:0 error:NULL];
            if ([dict isKindOfClass:[NSDictionary class]]) {
                NSString *spoolDir = [dict objectForKey:@"spoolDir"];
                if ([spoolDir isKindOfClass:[NSString class]] && [spoolDir length]) {
                    [[NSFileManager defaultManager] createDirectoryAtPath:spoolDir
                                              withIntermediateDirectories:YES
                                                               attributes:nil
                                                                    error:NULL];
                    NSString *marker = [spoolDir stringByAppendingPathComponent:@"opened-printers-settings.txt"];
                    [@"printers\n" writeToFile:marker atomically:YES encoding:NSUTF8StringEncoding error:NULL];
                }
            }
        }
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *outDir = nil;
    const char *lumenOut = getenv("LUMEN_OUT");
    const char *lumenRun = getenv("LUMEN_RUN");
    if (lumenOut && *lumenOut) {
        outDir = [NSString stringWithUTF8String:lumenOut];
    } else if (lumenRun && *lumenRun) {
        outDir = [[NSString stringWithUTF8String:lumenRun] stringByAppendingPathComponent:@"out"];
    }
    BOOL isDir = NO;
    if ([outDir length] && [fm fileExistsAtPath:outDir isDirectory:&isDir] && isDir) {
        NSString *tmpl = [outDir stringByAppendingPathComponent:@".settings.XXXXXX"];
        char *buf = strdup([tmpl fileSystemRepresentation]);
        if (buf) {
            int fd = mkstemp(buf);
            if (fd >= 0) {
                const char *payload = "printers\n";
                ssize_t w = write(fd, payload, strlen(payload));
                close(fd);
                NSString *dest = [outDir stringByAppendingPathComponent:@"show-settings"];
                if (w == (ssize_t)strlen(payload) &&
                    rename(buf, [dest fileSystemRepresentation]) == 0) {
                    free(buf);
                    return YES;
                }
                unlink(buf);
            }
            free(buf);
        }
    }

    NSArray *candidates = [NSArray arrayWithObjects:
        @"/usr/bin/lumen-settings",
        @"/usr/lib/lumenstep/show-apps",
        nil];
    for (NSString *bin in candidates) {
        if ([fm isExecutableFileAtPath:bin]) {
            @try {
                NSTask *task = [[[NSTask alloc] init] autorelease];
                [task setLaunchPath:bin];
                if ([bin hasSuffix:@"show-apps"]) {
                    [task setArguments:[NSArray arrayWithObjects:@"--settings", @"printers", nil]];
                } else {
                    [task setArguments:[NSArray arrayWithObject:@"printers"]];
                }
                [task setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
                [task setStandardOutput:[NSFileHandle fileHandleWithNullDevice]];
                [task setStandardError:[NSFileHandle fileHandleWithNullDevice]];
                [task launch];
                return YES;
            } @catch (NSException *ex) {
                (void)ex;
            }
        }
    }
    return fixturePath != NULL;
}

// ============================================================================
// LMPrintDestination & LMPrintSettings
// ============================================================================

@implementation LMPrintDestination

+ (instancetype)pdfDestination {
    return [[[self alloc] initWithID:LMPrintDestinationPDF
                                name:@"Save as PDF"
                              status:@"PDF document"
                              detail:@""
                            severity:0
                           isDefault:NO
                               isPDF:YES
                              duplex:NO
                               color:YES] autorelease];
}

- (id)initWithID:(NSString *)destID
            name:(NSString *)name
          status:(NSString *)status
          detail:(NSString *)detail
        severity:(NSInteger)sev
       isDefault:(BOOL)def
           isPDF:(BOOL)pdf
          duplex:(BOOL)duplex
           color:(BOOL)color {
    if (!(self = [super init])) return nil;
    identifier = [([destID length] ? destID : LMPrintDestinationPDF) copy];
    displayName = [([name length] ? name : identifier) copy];
    statusText = [(status ?: @"Ready") copy];
    detailText = [(detail ?: @"") copy];
    severity = sev;
    isDefault = def;
    isPDF = pdf;
    supportsDuplex = duplex;
    supportsColor = color;
    return self;
}

- (void)dealloc {
    [identifier release];
    [displayName release];
    [statusText release];
    [detailText release];
    [super dealloc];
}

- (NSString *)identifier { return identifier; }
- (NSString *)displayName { return displayName; }
- (NSString *)statusText { return statusText; }
- (NSString *)detailText { return detailText; }
- (NSInteger)severity { return severity; }
- (BOOL)isDefault { return isDefault; }
- (BOOL)isPDF { return isPDF; }
- (BOOL)supportsDuplex { return supportsDuplex; }
- (BOOL)supportsColor { return supportsColor; }

@end

@implementation LMPrintSettings

- (id)init {
    if (!(self = [super init])) return nil;
    destinationID = [LMPrintDestinationPDF copy];
    paperID = [LMDefaultPaperID() copy];
    landscape = NO;
    pageMode = LMPrintPagesAll;
    rangeString = [@"" copy];
    currentPage = 1;
    copies = 1;
    collate = YES;
    duplex = LMPrintDuplexNone;
    monochrome = NO;
    scaleMode = LMPrintScaleActual;
    scalePercent = 100;
    appOptionIndex = 0;
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    LMPrintSettings *copy = [[LMPrintSettings allocWithZone:zone] init];
    [copy setDestinationID:destinationID];
    [copy setPaperID:paperID];
    [copy setLandscape:landscape];
    [copy setPageMode:pageMode];
    [copy setRangeString:rangeString];
    [copy setCurrentPage:currentPage];
    [copy setCopies:copies];
    [copy setCollate:collate];
    [copy setDuplex:duplex];
    [copy setMonochrome:monochrome];
    [copy setScaleMode:scaleMode];
    [copy setScalePercent:scalePercent];
    [copy setAppOptionIndex:appOptionIndex];
    return copy;
}

- (void)dealloc {
    [destinationID release];
    [paperID release];
    [rangeString release];
    [super dealloc];
}

- (NSString *)destinationID { return destinationID; }
- (void)setDestinationID:(NSString *)value {
    NSString *next = [([value length] ? value : LMPrintDestinationPDF) copy];
    [destinationID release];
    destinationID = next;
}
- (NSString *)paperID { return paperID; }
- (void)setPaperID:(NSString *)value {
    NSString *next = [([value length] ? value : LMDefaultPaperID()) copy];
    [paperID release];
    paperID = next;
}
- (BOOL)landscape { return landscape; }
- (void)setLandscape:(BOOL)value { landscape = value; }
- (LMPrintPageMode)pageMode { return pageMode; }
- (void)setPageMode:(LMPrintPageMode)value { pageMode = value; }
- (NSString *)rangeString { return rangeString; }
- (void)setRangeString:(NSString *)value {
    NSString *next = [(value ?: @"") copy];
    [rangeString release];
    rangeString = next;
}
- (NSUInteger)currentPage { return currentPage; }
- (void)setCurrentPage:(NSUInteger)value { currentPage = MAX((NSUInteger)1, value); }
- (NSInteger)copies { return copies; }
- (void)setCopies:(NSInteger)value { copies = MAX(1, MIN(999, value)); }
- (BOOL)collate { return collate; }
- (void)setCollate:(BOOL)value { collate = value; }
- (LMPrintDuplexMode)duplex { return duplex; }
- (void)setDuplex:(LMPrintDuplexMode)value { duplex = value; }
- (BOOL)monochrome { return monochrome; }
- (void)setMonochrome:(BOOL)value { monochrome = value; }
- (LMPrintScaleMode)scaleMode { return scaleMode; }
- (void)setScaleMode:(LMPrintScaleMode)value { scaleMode = value; }
- (NSInteger)scalePercent { return scalePercent; }
- (void)setScalePercent:(NSInteger)value { scalePercent = MAX(25, MIN(200, value)); }
- (NSInteger)appOptionIndex { return appOptionIndex; }
- (void)setAppOptionIndex:(NSInteger)value { appOptionIndex = value; }

- (NSSize)orientedPaperSize {
    return LMPaperSizeForID(paperID, landscape);
}

- (NSRect)printableRectWithMargin:(CGFloat)marginPoints {
    return LMPrintableRectForPaper(paperID, landscape, marginPoints);
}

@end

// ============================================================================
// CUPS Dynamic Discovery & Spooler + Deterministic Fixture Backend
// ============================================================================

typedef struct {
    char *name;
    char *value;
} lm_cups_option_t;

typedef struct {
    char *name;
    char *instance;
    int is_default;
    int num_options;
    lm_cups_option_t *options;
} lm_cups_dest_t;

typedef const char *(*lm_cups_pw_cb_t)(const char *);
typedef void (*lm_cupsSetPasswordCB_fn)(lm_cups_pw_cb_t);
typedef int (*lm_cupsGetDests_fn)(lm_cups_dest_t **);
typedef void (*lm_cupsFreeDests_fn)(int, lm_cups_dest_t *);
typedef const char *(*lm_cupsGetOption_fn)(const char *, int, lm_cups_option_t *);
typedef int (*lm_cupsAddOption_fn)(const char *, const char *, int, lm_cups_option_t **);
typedef void (*lm_cupsFreeOptions_fn)(int, lm_cups_option_t *);
typedef int (*lm_cupsPrintFile_fn)(const char *, const char *, const char *, int, lm_cups_option_t *);
typedef int (*lm_cupsLastError_fn)(void);
typedef const char *(*lm_cupsLastErrorString_fn)(void);

static const char *lmEmptyCupsPasswordCB(const char *prompt) {
    (void)prompt;
    return "";
}

typedef struct {
    void *handle;
    BOOL loaded;
    lm_cupsSetPasswordCB_fn setPasswordCB;
    lm_cupsGetDests_fn getDests;
    lm_cupsFreeDests_fn freeDests;
    lm_cupsGetOption_fn getOption;
    lm_cupsAddOption_fn addOption;
    lm_cupsFreeOptions_fn freeOptions;
    lm_cupsPrintFile_fn printFile;
    lm_cupsLastError_fn lastError;
    lm_cupsLastErrorString_fn lastErrorString;
} LMCupsSymbols;

static LMCupsSymbols *lmLoadCups(void) {
    static LMCupsSymbols syms;
    static BOOL tried = NO;
    if (tried) return syms.loaded ? &syms : NULL;
    tried = YES;
    void *h = dlopen("libcups.so.2", RTLD_LAZY | RTLD_LOCAL);
    if (!h) return NULL;
    syms.handle = h;
    syms.setPasswordCB = (lm_cupsSetPasswordCB_fn)dlsym(h, "cupsSetPasswordCB");
    syms.getDests = (lm_cupsGetDests_fn)dlsym(h, "cupsGetDests");
    syms.freeDests = (lm_cupsFreeDests_fn)dlsym(h, "cupsFreeDests");
    syms.getOption = (lm_cupsGetOption_fn)dlsym(h, "cupsGetOption");
    syms.addOption = (lm_cupsAddOption_fn)dlsym(h, "cupsAddOption");
    syms.freeOptions = (lm_cupsFreeOptions_fn)dlsym(h, "cupsFreeOptions");
    syms.printFile = (lm_cupsPrintFile_fn)dlsym(h, "cupsPrintFile");
    syms.lastError = (lm_cupsLastError_fn)dlsym(h, "cupsLastError");
    syms.lastErrorString = (lm_cupsLastErrorString_fn)dlsym(h, "cupsLastErrorString");
    if (syms.getDests && syms.freeDests && syms.getOption &&
        syms.addOption && syms.freeOptions && syms.printFile) {
        syms.loaded = YES;
    }
    return syms.loaded ? &syms : NULL;
}

static NSString *lmCleanPrintLine(NSString *raw, NSString *fallback) {
    if (![raw isKindOfClass:[NSString class]] || ![raw length]) return fallback ?: @"";
    NSMutableString *clean = [NSMutableString stringWithCapacity:[raw length]];
    BOOL prevSpace = YES;
    for (NSUInteger i = 0; i < [raw length] && [clean length] < 127; i++) {
        unichar c = [raw characterAtIndex:i];
        if (c < 32 || c == 127) c = ' ';
        if (c == ' ') {
            if (!prevSpace) [clean appendString:@" "];
            prevSpace = YES;
        } else {
            [clean appendFormat:@"%C", c];
            prevSpace = NO;
        }
    }
    NSString *trimmed = [clean stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    return [trimmed length] ? trimmed : (fallback ?: @"");
}

// Match desktop/printers.py plain-word IPP state & reason translation.
static void lmDescribeIPPPrinter(int state, NSString *reasonsCSV, BOOL accepting,
                                 NSString **statusOut, NSInteger *severityOut) {
    NSString *bestReason = nil;
    NSInteger bestScore = -1;
    BOOL blocked = NO;
    BOOL offline = NO;
    BOOL connecting = NO;

    NSArray *reasons = [reasonsCSV length] ? [reasonsCSV componentsSeparatedByString:@","] : [NSArray array];
    for (NSString *rawKw in reasons) {
        NSString *kw = [[rawKw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
        if (![kw length] || [kw isEqualToString:@"none"] || [kw hasPrefix:@"cups-"]) continue;
        NSString *base = kw;
        NSString *suffix = @"error";
        NSRange dash = [kw rangeOfString:@"-" options:NSBackwardsSearch];
        if (dash.location != NSNotFound) {
            NSString *tail = [kw substringFromIndex:dash.location + 1];
            if ([tail isEqualToString:@"report"] || [tail isEqualToString:@"warning"] || [tail isEqualToString:@"error"]) {
                base = [kw substringToIndex:dash.location];
                suffix = tail;
            }
        }
        if ([base isEqualToString:@"connecting-to-device"]) { connecting = YES; continue; }
        if ([base isEqualToString:@"paused"] || [base isEqualToString:@"moving-to-paused"] ||
            [base isEqualToString:@"stopping"] || [base isEqualToString:@"stopped-partly"] ||
            [base isEqualToString:@"hold-new-jobs"] || [base isEqualToString:@"identify-printer-requested"]) {
            continue;
        }
        if ([base isEqualToString:@"offline"] || [base isEqualToString:@"shutdown"] || [base isEqualToString:@"timed-out"]) {
            offline = YES;
            continue;
        }
        NSString *words = nil;
        BOOL stops = NO;
        if ([base isEqualToString:@"media-empty"] || [base isEqualToString:@"media-needed"]) { words = @"Out of paper"; stops = YES; }
        else if ([base isEqualToString:@"media-jam"]) { words = @"Paper jam"; stops = YES; }
        else if ([base isEqualToString:@"media-low"]) { words = @"Low paper"; stops = NO; }
        else if ([base isEqualToString:@"input-tray-missing"]) { words = @"Paper tray missing"; stops = YES; }
        else if ([base isEqualToString:@"output-tray-missing"]) { words = @"Output tray missing"; stops = YES; }
        else if ([base isEqualToString:@"output-area-full"]) { words = @"Output tray full"; stops = YES; }
        else if ([base isEqualToString:@"cover-open"] || [base isEqualToString:@"door-open"] || [base isEqualToString:@"interlock-open"]) { words = @"Cover open"; stops = YES; }
        else if ([base isEqualToString:@"marker-supply-low"]) { words = @"Low ink"; stops = NO; }
        else if ([base isEqualToString:@"marker-supply-empty"]) { words = @"Out of ink"; stops = YES; }
        else if ([base isEqualToString:@"toner-low"]) { words = @"Low toner"; stops = NO; }
        else if ([base isEqualToString:@"toner-empty"]) { words = @"Out of toner"; stops = YES; }
        else if ([base isEqualToString:@"spool-area-full"]) { words = @"Print queue full"; stops = YES; }
        else if ([suffix isEqualToString:@"report"]) continue;
        else { words = @"Check the printer"; stops = [suffix isEqualToString:@"error"]; }

        NSInteger sev = [suffix isEqualToString:@"report"] ? 0 : ([suffix isEqualToString:@"warning"] || !stops ? 1 : 2);
        if (stops && sev > 0) blocked = YES;
        NSInteger score = sev + 3 * ((stops && sev > 0) ? 1 : 0);
        if (score > bestScore) {
            bestScore = score;
            bestReason = words;
        }
    }

    NSString *status = @"Ready";
    NSInteger sev = (bestScore > 0) ? (bestScore % 3) : 0;
    if (state == 5) {
        status = @"Paused";
        if (sev == 0) sev = 1;
    } else if (!accepting) {
        status = @"Not accepting documents";
        if (sev == 0) sev = 1;
    } else if (offline) {
        status = @"Offline";
        if (sev == 0) sev = 1;
    } else if (blocked && [bestReason length]) {
        status = bestReason;
        if (sev < 2) sev = 2;
    } else if (state == 4) {
        status = connecting ? @"Connecting" : @"Printing";
    } else if ([bestReason length]) {
        status = bestReason;
    }

    if (statusOut) *statusOut = status;
    if (severityOut) *severityOut = sev;
}

static NSString *lmPersonalLpoptionsDefault(void) {
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@".cups/lpoptions"];
    NSString *contents = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (![contents length]) return nil;
    for (NSString *line in [contents componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (![trimmed length]) continue;
        NSArray *words = [trimmed componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSMutableArray *nonEmpty = [NSMutableArray array];
        for (NSString *w in words) if ([w length]) [nonEmpty addObject:w];
        if ([nonEmpty count] >= 2 && [[[nonEmpty objectAtIndex:0] lowercaseString] isEqualToString:@"default"]) {
            NSString *queue = [nonEmpty objectAtIndex:1];
            NSRange slash = [queue rangeOfString:@"/"];
            return (slash.location != NSNotFound) ? [queue substringToIndex:slash.location] : queue;
        }
    }
    return nil;
}

static NSInteger lmCompareDestinations(id lhs, id rhs, void *ctx) {
    (void)ctx;
    LMPrintDestination *a = (LMPrintDestination *)lhs;
    LMPrintDestination *b = (LMPrintDestination *)rhs;
    if ([a isDefault] != [b isDefault]) return [a isDefault] ? NSOrderedAscending : NSOrderedDescending;
    return [[a displayName] localizedCaseInsensitiveCompare:[b displayName]];
}

NSArray *LMPrintDiscoverDestinations(NSString **defaultIDOut, NSString **serviceNoteOut) {
    if (defaultIDOut) *defaultIDOut = nil;
    if (serviceNoteOut) *serviceNoteOut = nil;

    const char *fixtureEnv = getenv("LUMEN_PRINT_FIXTURE");
    if (fixtureEnv && *fixtureEnv) {
        NSMutableArray *result = [NSMutableArray array];
        NSData *raw = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:fixtureEnv]];
        NSDictionary *dict = raw ? [NSJSONSerialization JSONObjectWithData:raw options:0 error:NULL] : nil;
        if ([dict isKindOfClass:[NSDictionary class]]) {
            NSString *defID = [dict objectForKey:@"default"];
            if (![defID isKindOfClass:[NSString class]]) defID = nil;
            NSString *note = [dict objectForKey:@"serviceNote"];
            if ([note isKindOfClass:[NSString class]] && [note length] && serviceNoteOut) {
                *serviceNoteOut = note;
            }
            NSArray *items = [dict objectForKey:@"printers"];
            if ([items isKindOfClass:[NSArray class]]) {
                for (NSDictionary *p in items) {
                    if (![p isKindOfClass:[NSDictionary class]]) continue;
                    NSString *pid = lmCleanPrintLine([p objectForKey:@"id"], nil);
                    if (![pid length]) continue;
                    NSString *pname = lmCleanPrintLine([p objectForKey:@"name"], [pid stringByReplacingOccurrencesOfString:@"_" withString:@" "]);
                    NSString *pstatus = lmCleanPrintLine([p objectForKey:@"status"], nil);
                    NSInteger psev = [[p objectForKey:@"severity"] respondsToSelector:@selector(integerValue)]
                        ? [[p objectForKey:@"severity"] integerValue] : 0;
                    if (![pstatus length]) {
                        int st = [[p objectForKey:@"stateNumber"] respondsToSelector:@selector(intValue)]
                            ? [[p objectForKey:@"stateNumber"] intValue] : 3;
                        NSString *reasons = [p objectForKey:@"reasons"];
                        if ([reasons isKindOfClass:[NSArray class]]) reasons = [(NSArray *)reasons componentsJoinedByString:@","];
                        lmDescribeIPPPrinter(st, [reasons isKindOfClass:[NSString class]] ? reasons : @"",
                                             YES, &pstatus, &psev);
                    }
                    NSString *detail = lmCleanPrintLine([p objectForKey:@"detail"] ?: [p objectForKey:@"location"], @"");
                    BOOL isDef = ([defID length] && [pid isEqualToString:defID]) ||
                        ([[p objectForKey:@"default"] respondsToSelector:@selector(boolValue)] && [[p objectForKey:@"default"] boolValue]);
                    if (isDef && ![defID length]) defID = pid;
                    BOOL duplex = ([p objectForKey:@"duplex"] == nil) ? YES : [[p objectForKey:@"duplex"] boolValue];
                    BOOL color = ([p objectForKey:@"color"] == nil) ? YES : [[p objectForKey:@"color"] boolValue];
                    [result addObject:[[[LMPrintDestination alloc] initWithID:pid
                                                                         name:pname
                                                                       status:pstatus
                                                                       detail:detail
                                                                     severity:psev
                                                                    isDefault:isDef
                                                                        isPDF:NO
                                                                       duplex:duplex
                                                                        color:color] autorelease]];
                }
            }
            if (defaultIDOut && [defID length]) *defaultIDOut = defID;
        }
        [result addObject:[LMPrintDestination pdfDestination]];
        return result;
    }

    // Preview sessions stay offline and do not touch the host spooler.
    const char *previewSession = getenv("LUMEN_PREVIEW_SESSION");
    if (previewSession && strcmp(previewSession, "1") == 0) {
        if (serviceNoteOut) *serviceNoteOut = @"Preview session saves to PDF without contacting host printers.";
        return [NSArray arrayWithObject:[LMPrintDestination pdfDestination]];
    }

    LMCupsSymbols *cups = lmLoadCups();
    if (!cups) {
        return [NSArray arrayWithObject:[LMPrintDestination pdfDestination]];
    }
    if (cups->setPasswordCB) cups->setPasswordCB(lmEmptyCupsPasswordCB);

    lm_cups_dest_t *dests = NULL;
    int numDests = cups->getDests(&dests);
    if (numDests <= 0 || !dests) {
        if (dests && cups->freeDests) cups->freeDests(numDests, dests);
        return [NSArray arrayWithObject:[LMPrintDestination pdfDestination]];
    }

    NSString *personalDefault = lmPersonalLpoptionsDefault();
    NSString *resolvedDefault = nil;
    NSMutableArray *printers = [NSMutableArray array];

    for (int i = 0; i < numDests; i++) {
        lm_cups_dest_t *d = &dests[i];
        if (!d->name || !*d->name || d->instance != NULL) continue;
        NSString *qid = [NSString stringWithUTF8String:d->name];

        const char *infoC = cups->getOption("printer-info", d->num_options, d->options);
        const char *locC = cups->getOption("printer-location", d->num_options, d->options);
        const char *stateC = cups->getOption("printer-state", d->num_options, d->options);
        const char *reasonsC = cups->getOption("printer-state-reasons", d->num_options, d->options);
        const char *acceptC = cups->getOption("printer-is-accepting-jobs", d->num_options, d->options);
        const char *sidesC = cups->getOption("sides-supported", d->num_options, d->options);
        const char *colorC = cups->getOption("color-supported", d->num_options, d->options);

        NSString *fallbackName = [qid stringByReplacingOccurrencesOfString:@"_" withString:@" "];
        NSString *name = lmCleanPrintLine(infoC ? [NSString stringWithUTF8String:infoC] : nil, fallbackName);
        NSString *loc = lmCleanPrintLine(locC ? [NSString stringWithUTF8String:locC] : nil, @"");
        int stateNum = stateC ? atoi(stateC) : 3;
        BOOL accepting = !acceptC || strcasecmp(acceptC, "false") != 0;
        NSString *reasons = reasonsC ? [NSString stringWithUTF8String:reasonsC] : @"";

        NSString *status = @"Ready";
        NSInteger sev = 0;
        lmDescribeIPPPrinter(stateNum, reasons, accepting, &status, &sev);

        BOOL duplex = YES;
        if (sidesC && *sidesC) {
            NSString *sidesStr = [[NSString stringWithUTF8String:sidesC] lowercaseString];
            duplex = ([sidesStr rangeOfString:@"two-sided"].location != NSNotFound);
        }
        BOOL color = YES;
        if (colorC && *colorC) {
            color = (strcasecmp(colorC, "false") != 0);
        }

        BOOL isDef = [personalDefault length] ? [qid isEqualToString:personalDefault] : (d->is_default != 0);
        if (isDef) resolvedDefault = qid;

        [printers addObject:[[[LMPrintDestination alloc] initWithID:qid
                                                               name:name
                                                             status:status
                                                             detail:loc
                                                           severity:sev
                                                          isDefault:isDef
                                                              isPDF:NO
                                                             duplex:duplex
                                                              color:color] autorelease]];
    }
    cups->freeDests(numDests, dests);

    [printers sortUsingFunction:lmCompareDestinations context:NULL];

    if (defaultIDOut && [resolvedDefault length]) *defaultIDOut = resolvedDefault;
    [printers addObject:[LMPrintDestination pdfDestination]];
    return printers;
}

LMPrintOutcome LMPrintSubmitPDFData(NSData *pdfData, NSString *jobTitle,
                                    LMPrintDestination *destination,
                                    LMPrintSettings *settings,
                                    NSInteger *jobIDOut,
                                    NSString **messageOut) {
    if (jobIDOut) *jobIDOut = 0;
    if (messageOut) *messageOut = nil;
    if (![pdfData length] || !destination || [destination isPDF]) {
        if (messageOut) *messageOut = @"Could not prepare printable PDF data.";
        return LMPrintOutcomeFailed;
    }

    NSString *safeTitle = lmCleanPrintLine(jobTitle, @"Untitled document");
    const LMPaperSpec *paper = LMPaperSpecForID([settings paperID]);

    const char *fixtureEnv = getenv("LUMEN_PRINT_FIXTURE");
    if (fixtureEnv && *fixtureEnv) {
        NSData *raw = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:fixtureEnv]];
        NSDictionary *dict = raw ? [NSJSONSerialization JSONObjectWithData:raw options:0 error:NULL] : nil;
        if (![dict isKindOfClass:[NSDictionary class]]) {
            if (messageOut) *messageOut = @"Print fixture could not be read.";
            return LMPrintOutcomeFailed;
        }
        NSInteger delayMs = [[dict objectForKey:@"delayMs"] respondsToSelector:@selector(integerValue)]
            ? [[dict objectForKey:@"delayMs"] integerValue] : 0;
        if (delayMs > 0 && delayMs <= 10000) {
            usleep((useconds_t)(delayMs * 1000));
        }

        NSString *spoolDir = [dict objectForKey:@"spoolDir"];
        NSInteger seq = 41;
        BOOL lostAckOncePending = NO;
        if ([spoolDir isKindOfClass:[NSString class]] && [spoolDir length]) {
            NSFileManager *fm = [NSFileManager defaultManager];
            [fm createDirectoryAtPath:spoolDir withIntermediateDirectories:YES attributes:nil error:NULL];
            NSString *seqPath = [spoolDir stringByAppendingPathComponent:@"seq.txt"];
            NSString *prevSeq = [NSString stringWithContentsOfFile:seqPath encoding:NSUTF8StringEncoding error:NULL];
            if ([prevSeq integerValue] > 0) seq = [prevSeq integerValue] + 1;
            [[NSString stringWithFormat:@"%ld\n", (long)seq] writeToFile:seqPath
                                                              atomically:YES
                                                                encoding:NSUTF8StringEncoding
                                                                   error:NULL];

            if ([[dict objectForKey:@"lostAckOnce"] respondsToSelector:@selector(boolValue)] &&
                [[dict objectForKey:@"lostAckOnce"] boolValue]) {
                NSString *onceFlag = [spoolDir stringByAppendingPathComponent:@"lost-ack-triggered.flag"];
                if (![fm fileExistsAtPath:onceFlag]) {
                    [@"1\n" writeToFile:onceFlag atomically:YES encoding:NSUTF8StringEncoding error:NULL];
                    lostAckOncePending = YES;
                }
            }
        }

        NSString *outcomeStr = [[dict objectForKey:@"outcome"] isKindOfClass:[NSString class]]
            ? [[dict objectForKey:@"outcome"] lowercaseString] : @"queued";
        if (lostAckOncePending || [outcomeStr isEqualToString:@"uncertain"] || [outcomeStr isEqualToString:@"lost_ack"]) {
            if (messageOut) {
                *messageOut = [NSString stringWithFormat:
                    @"The print service stopped responding after “%@” was sent to %@. Check the print queue before printing another copy.",
                    safeTitle, [destination displayName]];
            }
            return LMPrintOutcomeUncertain;
        }
        if ([outcomeStr isEqualToString:@"failed"] || [outcomeStr isEqualToString:@"error"]) {
            NSString *err = [dict objectForKey:@"error"];
            if (messageOut) {
                *messageOut = ([err isKindOfClass:[NSString class]] && [err length])
                    ? err : @"Could not send this document to the printer. Try again.";
            }
            return LMPrintOutcomeFailed;
        }

        if ([spoolDir isKindOfClass:[NSString class]] && [spoolDir length]) {
            NSString *pdfOut = [spoolDir stringByAppendingPathComponent:
                [NSString stringWithFormat:@"job-%ld.pdf", (long)seq]];
            [pdfData writeToFile:pdfOut atomically:YES];
            NSString *duplexName = ([settings duplex] == LMPrintDuplexLongEdge) ? @"two-sided-long-edge"
                                 : ([settings duplex] == LMPrintDuplexShortEdge) ? @"two-sided-short-edge"
                                 : @"one-sided";
            NSDictionary *meta = [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithInteger:seq], @"jobId",
                [destination identifier], @"printer",
                [destination displayName], @"printerName",
                safeTitle, @"title",
                [NSNumber numberWithInteger:[settings copies]], @"copies",
                [NSNumber numberWithBool:[settings collate]], @"collate",
                [NSString stringWithUTF8String:paper->identifier], @"paper",
                [NSString stringWithUTF8String:paper->cupsMedia], @"cupsMedia",
                [NSNumber numberWithBool:[settings landscape]], @"landscape",
                duplexName, @"sides",
                [settings monochrome] ? @"monochrome" : @"color", @"colorMode",
                [NSNumber numberWithInteger:[settings scaleMode]], @"scaleMode",
                [NSNumber numberWithInteger:[settings scalePercent]], @"scalePercent",
                [NSNumber numberWithInteger:[settings appOptionIndex]], @"appOptionIndex",
                [NSNumber numberWithUnsignedInteger:[pdfData length]], @"pdfBytes",
                nil];
            NSData *metaJSON = [NSJSONSerialization dataWithJSONObject:meta options:NSJSONWritingPrettyPrinted error:NULL];
            NSString *metaOut = [spoolDir stringByAppendingPathComponent:
                [NSString stringWithFormat:@"job-%ld.json", (long)seq]];
            [metaJSON writeToFile:metaOut atomically:YES];
        }

        if (jobIDOut) *jobIDOut = seq;
        if (messageOut) *messageOut = [NSString stringWithFormat:@"Queued on %@", [destination displayName]];
        return LMPrintOutcomeQueued;
    }

    LMCupsSymbols *cups = lmLoadCups();
    if (!cups) {
        if (messageOut) *messageOut = @"Printing support (libcups) is not installed on this computer.";
        return LMPrintOutcomeFailed;
    }
    if (cups->setPasswordCB) cups->setPasswordCB(lmEmptyCupsPasswordCB);

    NSString *tmpDir = NSTemporaryDirectory() ?: @"/tmp";
    NSString *tmpl = [tmpDir stringByAppendingPathComponent:@".lumen-spool-XXXXXX"];
    char *tmpPath = strdup([tmpl fileSystemRepresentation]);
    if (!tmpPath) {
        if (messageOut) *messageOut = @"Could not allocate a temporary spool buffer.";
        return LMPrintOutcomeFailed;
    }
    int fd = mkstemp(tmpPath);
    if (fd < 0) {
        free(tmpPath);
        if (messageOut) *messageOut = @"Could not write temporary print file.";
        return LMPrintOutcomeFailed;
    }
    fchmod(fd, 0600);
    const uint8_t *bytes = (const uint8_t *)[pdfData bytes];
    NSUInteger rem = [pdfData length];
    NSUInteger off = 0;
    BOOL wroteAll = YES;
    while (off < rem) {
        ssize_t n = write(fd, bytes + off, rem - off);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { wroteAll = NO; break; }
        off += (NSUInteger)n;
    }
    close(fd);
    if (!wroteAll) {
        unlink(tmpPath);
        free(tmpPath);
        if (messageOut) *messageOut = @"Could not write temporary print file.";
        return LMPrintOutcomeFailed;
    }

    lm_cups_option_t *opts = NULL;
    int numOpts = 0;
    NSString *copiesStr = [NSString stringWithFormat:@"%ld", (long)MAX(1, [settings copies])];
    numOpts = cups->addOption("copies", [copiesStr UTF8String], numOpts, &opts);
    if ([settings copies] > 1) {
        numOpts = cups->addOption("multiple-document-handling",
                                  [settings collate] ? "separate-documents-collated-copies"
                                                     : "separate-documents-uncollated-copies",
                                  numOpts, &opts);
        numOpts = cups->addOption("Collate", [settings collate] ? "True" : "False", numOpts, &opts);
    }
    numOpts = cups->addOption("media", paper->cupsMedia, numOpts, &opts);
    if ([destination supportsDuplex]) {
        const char *sides = ([settings duplex] == LMPrintDuplexLongEdge) ? "two-sided-long-edge"
                          : ([settings duplex] == LMPrintDuplexShortEdge) ? "two-sided-short-edge"
                          : "one-sided";
        numOpts = cups->addOption("sides", sides, numOpts, &opts);
    }
    numOpts = cups->addOption("print-color-mode", [settings monochrome] ? "monochrome" : "color", numOpts, &opts);

    int jobID = cups->printFile([[destination identifier] UTF8String],
                                tmpPath,
                                [safeTitle UTF8String],
                                numOpts,
                                opts);
    int errCode = cups->lastError ? cups->lastError() : 0;
    cups->freeOptions(numOpts, opts);
    unlink(tmpPath);
    free(tmpPath);

    if (jobID > 0) {
        if (jobIDOut) *jobIDOut = jobID;
        if (messageOut) *messageOut = [NSString stringWithFormat:@"Queued on %@", [destination displayName]];
        return LMPrintOutcomeQueued;
    }

    // IPP_STATUS_ERROR_SERVICE_UNAVAILABLE (0x0502) or broken HTTP pipe (-1 / 0x0500)
    // after sending file bytes can leave job acceptance uncertain.
    if (errCode == -1 || errCode == 0x0502 || errCode == 0x0504) {
        if (messageOut) {
            *messageOut = [NSString stringWithFormat:
                @"The print service stopped responding after “%@” was sent to %@. Check the print queue before printing another copy.",
                safeTitle, [destination displayName]];
        }
        return LMPrintOutcomeUncertain;
    }

    if (errCode == 0x0401 || errCode == 0x0403) {
        if (messageOut) *messageOut = @"Your account is not allowed to print on this printer.";
    } else if (errCode == 0x0406) {
        if (messageOut) *messageOut = @"That printer could not be found. Check System Settings → Printers.";
    } else {
        if (messageOut) *messageOut = @"Could not queue this document. Check that the printer service is running and try again.";
    }
    return LMPrintOutcomeFailed;
}

// ============================================================================
// Vector Multi-Page PDF Engine & Grayscale Helpers
// ============================================================================

@interface NSObject (LMCairoPDFSurfaceSize)
- (void)setSize:(NSSize)size;
@end

static void lmSyncCairoPDFPageSize(NSSize sz) {
    NSGraphicsContext *ctx = [NSGraphicsContext currentContext];
    if (!ctx || [ctx isDrawingToScreen]) return;
    Ivar gsIvar = class_getInstanceVariable([ctx class], "gstate");
    if (!gsIvar) return;
    id gs = object_getIvar(ctx, gsIvar);
    if (!gs) return;
    Ivar surfIvar = class_getInstanceVariable([gs class], "_surface");
    if (!surfIvar) return;
    id surf = object_getIvar(gs, surfIvar);
    if (surf && [surf respondsToSelector:@selector(setSize:)]) {
        [surf setSize:sz];
    }
}

static NSColor *lmPaperColor(NSColor *src, BOOL monochrome, BOOL forceReadableText) {
    if (!src) return [NSColor colorWithCalibratedRed:0.11 green:0.15 blue:0.21 alpha:1.0];
    NSColor *rgb = [src colorUsingColorSpaceName:NSCalibratedRGBColorSpace]
                ?: [src colorUsingColorSpaceName:NSDeviceRGBColorSpace];
    if (!rgb) return [NSColor colorWithCalibratedRed:0.11 green:0.15 blue:0.21 alpha:1.0];
    CGFloat r = 0, g = 0, b = 0, a = 1;
    [rgb getRed:&r green:&g blue:&b alpha:&a];
    if (forceReadableText) {
        // Light-on-dark UI colors must invert/darken cleanly against white paper.
        CGFloat lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
        CGFloat maxC = MAX(r, MAX(g, b)), minC = MIN(r, MIN(g, b));
        CGFloat sat = (maxC > 0.01) ? ((maxC - minC) / maxC) : 0.0;
        if (sat < 0.16) {
            // Neutral ink or muted text: map to crisp dark ink or readable slate.
            if (lum > 0.65) { r = 0.11; g = 0.15; b = 0.21; }
            else if (lum > 0.42) { r = 0.28; g = 0.33; b = 0.42; }
        } else if (lum > 0.52) {
            // Darken bright dark-mode syntax/link accents for >= 4.5:1 on white.
            CGFloat factor = 0.45 / lum;
            r *= factor; g *= factor; b *= factor;
        }
    }
    if (monochrome) {
        CGFloat y = 0.2126 * r + 0.7152 * g + 0.0722 * b;
        return [NSColor colorWithCalibratedRed:y green:y blue:y alpha:a];
    }
    return [NSColor colorWithCalibratedRed:r green:g blue:b alpha:a];
}

static NSBitmapImageRep *lmGrayscaleBitmapRep(NSBitmapImageRep *src) {
    if (!src) return nil;
    NSInteger w = [src pixelsWide], h = [src pixelsHigh];
    if (w <= 0 || h <= 0) return src;
    NSBitmapImageRep *dst = [[[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL
                      pixelsWide:w
                      pixelsHigh:h
                   bitsPerSample:8
                 samplesPerPixel:4
                        hasAlpha:YES
                        isPlanar:NO
                  colorSpaceName:NSCalibratedRGBColorSpace
                     bytesPerRow:w * 4
                    bitsPerPixel:32] autorelease];
    unsigned char *dpx = [dst bitmapData];
    if (!dst || !dpx) return src;

    NSInteger sbpp = [src bitsPerPixel];
    NSInteger sspp = [src samplesPerPixel];
    NSInteger sbpr = [src bytesPerRow];
    unsigned char *spx = [src bitmapData];
    BOOL direct8 = (spx != NULL && ![src isPlanar] && [src bitsPerSample] == 8 &&
                    (sspp == 3 || sspp == 4) && (sbpp == 24 || sbpp == 32));
    NSInteger step = sbpp / 8;

    for (NSInteger y = 0; y < h; y++) {
        unsigned char *drow = dpx + y * (w * 4);
        if (direct8) {
            const unsigned char *srow = spx + y * sbpr;
            for (NSInteger x = 0; x < w; x++) {
                const unsigned char *sp = srow + x * step;
                unsigned int lum = (unsigned int)(0.2126 * sp[0] + 0.7152 * sp[1] + 0.0722 * sp[2] + 0.5);
                if (lum > 255) lum = 255;
                unsigned char *dp = drow + x * 4;
                dp[0] = dp[1] = dp[2] = (unsigned char)lum;
                dp[3] = (sspp == 4) ? sp[3] : 255;
            }
        } else {
            for (NSInteger x = 0; x < w; x++) {
                NSColor *c = [[src colorAtX:x y:y] colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
                CGFloat r = 0, g = 0, b = 0, a = 1;
                if (c) [c getRed:&r green:&g blue:&b alpha:&a];
                unsigned int lum = (unsigned int)((0.2126 * r + 0.7152 * g + 0.0722 * b) * 255.0 + 0.5);
                if (lum > 255) lum = 255;
                unsigned int alp = (unsigned int)(a * 255.0 + 0.5);
                if (alp > 255) alp = 255;
                unsigned char *dp = drow + x * 4;
                dp[0] = dp[1] = dp[2] = (unsigned char)lum;
                dp[3] = (unsigned char)alp;
            }
        }
    }
    return dst;
}

@interface LMPrintRenderView : NSView {
@public
    id<LMPrintSource> source;
    NSArray *pages;
    LMPrintSettings *settings;
    NSSize pageSize;
}
@end

@implementation LMPrintRenderView
- (BOOL)isFlipped { return YES; }
- (BOOL)knowsPageRange:(NSRangePointer)range {
    NSUInteger count = MAX((NSUInteger)1, [pages count]);
    *range = NSMakeRange(1, count);
    return YES;
}
- (NSRect)rectForPage:(NSInteger)pageNumber {
    NSInteger idx = MAX((NSInteger)1, pageNumber) - 1;
    return NSMakeRect(0, idx * pageSize.height, pageSize.width, pageSize.height);
}
- (void)beginDocument {
    [super beginDocument];
    lmSyncCairoPDFPageSize(pageSize);
}
- (void)beginPageInRect:(NSRect)aRect atPlacement:(NSPoint)location {
    lmSyncCairoPDFPageSize(pageSize);
    [super beginPageInRect:aRect atPlacement:location];
}
- (void)drawRect:(NSRect)dirtyRect {
    if (pageSize.width <= 0 || pageSize.height <= 0) return;
    NSInteger idx = (NSInteger)floor(NSMidY(dirtyRect) / pageSize.height);
    if (idx < 0) idx = 0;
    if ((NSUInteger)idx >= [pages count]) idx = (NSInteger)[pages count] - 1;
    NSUInteger oneBased = (idx >= 0 && (NSUInteger)idx < [pages count])
        ? [[pages objectAtIndex:(NSUInteger)idx] unsignedIntegerValue] : 1;
    NSRect slot = NSMakeRect(0, idx * pageSize.height, pageSize.width, pageSize.height);

    [NSGraphicsContext saveGraphicsState];
    [[NSColor whiteColor] setFill];
    NSRectFill(slot);
    NSRectClip(slot);
    NSAffineTransform *xf = [NSAffineTransform transform];
    [xf translateXBy:0.0 yBy:slot.origin.y];
    [xf concat];
    [source drawPrintPage:oneBased inRect:NSMakeRect(0, 0, pageSize.width, pageSize.height) settings:settings];
    [NSGraphicsContext restoreGraphicsState];
}
@end

NSData *LMRenderPrintPDFData(id<LMPrintSource> source, NSArray *oneBasedPages,
                             LMPrintSettings *settings, NSString **errorOut) {
    if (errorOut) *errorOut = nil;
    if (!source || !settings) {
        if (errorOut) *errorOut = @"Missing printable document.";
        return nil;
    }
    NSArray *pages = [oneBasedPages count] ? oneBasedPages : [NSArray arrayWithObject:[NSNumber numberWithUnsignedInteger:1]];
    if ([source respondsToSelector:@selector(printPDFDataForPages:settings:error:)]) {
        NSString *customErr = nil;
        NSData *custom = [source printPDFDataForPages:pages settings:settings error:&customErr];
        if ([custom length] >= 5 && memcmp([custom bytes], "%PDF-", 5) == 0) {
            return custom;
        }
        if ([customErr length]) {
            if (errorOut) *errorOut = customErr;
            return nil;
        }
    }

    NSSize pageSize = [settings orientedPaperSize];
    if (pageSize.width < 36.0 || pageSize.height < 36.0) pageSize = NSMakeSize(612.0, 792.0);

    NSString *tmpDir = NSTemporaryDirectory() ?: @"/tmp";
    NSString *tmpl = [tmpDir stringByAppendingPathComponent:@".lumen-pdf-XXXXXX.pdf"];
    char *tmpPath = strdup([tmpl fileSystemRepresentation]);
    if (!tmpPath) {
        if (errorOut) *errorOut = @"Could not allocate PDF output path.";
        return nil;
    }
    int fd = mkstemps(tmpPath, 4);
    if (fd < 0) {
        free(tmpPath);
        if (errorOut) *errorOut = @"Could not create temporary PDF file.";
        return nil;
    }
    fchmod(fd, 0600);
    close(fd);
    NSString *savePath = [NSString stringWithUTF8String:tmpPath];

    NSPrintInfo *pi = [[[NSPrintInfo sharedPrintInfo] copy] autorelease];
    [pi setLeftMargin:0];
    [pi setRightMargin:0];
    [pi setTopMargin:0];
    [pi setBottomMargin:0];
    [pi setHorizontallyCentered:NO];
    [pi setVerticallyCentered:NO];
    [pi setHorizontalPagination:NSClipPagination];
    [pi setVerticalPagination:NSClipPagination];
    [pi setJobDisposition:NSPrintSaveJob];
    [[pi dictionary] setObject:[NSValue valueWithSize:pageSize] forKey:NSPrintPaperSize];
    [[pi dictionary] setObject:[NSNumber numberWithInt:NSPortraitOrientation] forKey:NSPrintOrientation];
    [[pi dictionary] setObject:savePath forKey:NSPrintSavePath];
    [[pi dictionary] setObject:@"NSPrintJobFormatPDF" forKey:@"NSPrintJobFormat"];

    CGFloat totalH = pageSize.height * MAX((NSUInteger)1, [pages count]);
    LMPrintRenderView *renderView = [[[LMPrintRenderView alloc]
        initWithFrame:NSMakeRect(0, 0, pageSize.width, totalH)] autorelease];
    renderView->source = source;
    renderView->pages = pages;
    renderView->settings = settings;
    renderView->pageSize = pageSize;

    BOOL ok = NO;
    @try {
        NSPrintOperation *op = [NSPrintOperation printOperationWithView:renderView printInfo:pi];
        [op setShowPanels:NO];
        ok = [op runOperation];
    } @catch (NSException *ex) {
        (void)ex;
        ok = NO;
    }

    NSData *pdf = ok ? [NSData dataWithContentsOfFile:savePath] : nil;
    unlink(tmpPath);
    free(tmpPath);

    if (![pdf length] || [pdf length] < 8 || memcmp([pdf bytes], "%PDF-", 5) != 0) {
        if (errorOut) *errorOut = @"Could not render document pages to PDF.";
        return nil;
    }
    return pdf;
}

// ============================================================================
// LMTextPrintSource — Paginated Attributed / Plain / Markdown Text
// ============================================================================

@interface NSObject (LMMarkdownTableLayoutHook)
- (NSSize)layoutForWidth:(CGFloat)width;
@end

@implementation LMTextPrintSource

+ (instancetype)sourceWithTitle:(NSString *)title
                      plainText:(NSString *)text
                           font:(NSFont *)font
              lineNumbersOption:(BOOL)offerLineNumbers
             defaultLineNumbers:(BOOL)lineNumbersOn {
    LMTextPrintSource *src = [[[self alloc] init] autorelease];
    src->jobTitle = [([title length] ? title : @"Untitled") copy];
    src->rawPlainText = [(text ?: @"") copy];
    src->plainFont = [(font ?: LMCodeFont(11.0, NO)) retain];
    src->lineNumbersMode = offerLineNumbers;
    src->defaultLineNumbers = lineNumbersOn;
    src->showHeader = YES;
    if (offerLineNumbers) {
        src->optionLabel = [@"Options" copy];
        src->optionChoices = [[NSArray alloc] initWithObjects:@"Include line numbers", nil];
        src->defaultOption = lineNumbersOn ? 1 : 0;
    }
    return src;
}

+ (instancetype)sourceWithTitle:(NSString *)title
                 attributedText:(NSAttributedString *)text
                       subtitle:(NSString *)subtitle {
    LMTextPrintSource *src = [[[self alloc] init] autorelease];
    src->jobTitle = [([title length] ? title : @"Document") copy];
    src->primaryText = [(text ?: [[[NSAttributedString alloc] initWithString:@""] autorelease]) copy];
    src->subtitleText = [(subtitle ?: @"") copy];
    src->showHeader = YES;
    return src;
}

- (void)setAlternateAttributedText:(NSAttributedString *)alternate
                       optionLabel:(NSString *)label
                      primaryTitle:(NSString *)firstChoice
                    alternateTitle:(NSString *)secondChoice
                      defaultIndex:(NSInteger)index {
    [secondaryText release];
    secondaryText = [alternate copy];
    [optionLabel release];
    optionLabel = [([label length] ? label : @"Format") copy];
    [optionChoices release];
    optionChoices = [[NSArray alloc] initWithObjects:
        ([firstChoice length] ? firstChoice : @"Formatted"),
        ([secondChoice length] ? secondChoice : @"Plain Text"),
        nil];
    defaultOption = (index == 1) ? 1 : 0;
    lineNumbersMode = NO;
    [cachedSignature release];
    cachedSignature = nil;
}

- (void)setLayoutManagerClass:(Class)manager {
    layoutManagerClass = manager;
    [cachedSignature release];
    cachedSignature = nil;
}

- (void)setShowsRunningHeader:(BOOL)flag {
    showHeader = flag;
    [cachedSignature release];
    cachedSignature = nil;
}

- (void)dealloc {
    [jobTitle release];
    [subtitleText release];
    [primaryText release];
    [secondaryText release];
    [rawPlainText release];
    [plainFont release];
    [optionLabel release];
    [optionChoices release];
    [cachedSignature release];
    [cachedStorage release];
    [cachedLayout release];
    [cachedContainers release];
    [super dealloc];
}

- (NSString *)printJobTitle { return jobTitle ?: @"Document"; }
- (LMPrintScaleMode)defaultScaleMode { return LMPrintScaleActual; }
- (NSString *)appOptionLabel { return optionLabel; }
- (NSArray *)appOptionChoices { return optionChoices; }
- (NSInteger)defaultAppOptionIndex { return defaultOption; }

- (NSAttributedString *)effectiveAttributedStringForSettings:(LMPrintSettings *)settings
                                              columnWidth:(CGFloat)colWidth
                                          showLineNumbers:(BOOL *)lineNumsOut {
    BOOL mono = [settings monochrome];
    CGFloat scale = ([settings scaleMode] == LMPrintScaleCustom) ? ([settings scalePercent] / 100.0) : 1.0;
    scale = MAX(0.25, MIN(2.0, scale));

    BOOL showLines = NO;
    if (lineNumbersMode) {
        showLines = ([optionChoices count] == 1) ? ([settings appOptionIndex] != 0) : defaultLineNumbers;
    }
    if (lineNumsOut) *lineNumsOut = showLines;

    NSAttributedString *baseAttr = nil;
    if (secondaryText && [optionChoices count] >= 2 && [settings appOptionIndex] == 1) {
        baseAttr = secondaryText;
    } else if (primaryText) {
        baseAttr = primaryText;
    }

    if (!baseAttr) {
        NSString *txt = [rawPlainText length] ? rawPlainText : @" ";
        CGFloat basePt = [plainFont pointSize] > 4.0 ? [plainFont pointSize] : 11.0;
        NSFont *scaledFont = [NSFont fontWithName:[plainFont fontName] size:round(basePt * scale * 10.0) / 10.0]
                          ?: LMFont(round(basePt * scale), NO);
        NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
        [ps setLineBreakMode:NSLineBreakByWordWrapping];
        [ps setLineSpacing:2.0 * scale];
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            scaledFont, NSFontAttributeName,
            [NSColor colorWithCalibratedRed:0.11 green:0.15 blue:0.21 alpha:1.0], NSForegroundColorAttributeName,
            ps, NSParagraphStyleAttributeName,
            nil];
        return [[[NSAttributedString alloc] initWithString:txt attributes:attrs] autorelease];
    }

    NSMutableAttributedString *normalized = [[[NSMutableAttributedString alloc]
        initWithAttributedString:baseAttr] autorelease];
    if (![normalized length]) {
        NSAttributedString *space = [[[NSAttributedString alloc] initWithString:@" "] autorelease];
        [normalized appendAttributedString:space];
    }

    NSUInteger len = [normalized length];
    NSRange idxRange = NSMakeRange(0, 0);
    while (NSMaxRange(idxRange) < len) {
        NSDictionary *attrs = [normalized attributesAtIndex:NSMaxRange(idxRange) effectiveRange:&idxRange];
        NSColor *fg = [attrs objectForKey:NSForegroundColorAttributeName];
        [normalized addAttribute:NSForegroundColorAttributeName
                           value:lmPaperColor(fg, mono, YES)
                           range:idxRange];
        NSColor *bg = [attrs objectForKey:NSBackgroundColorAttributeName];
        if (bg) {
            NSColor *rgbBg = [bg colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
            if (rgbBg) {
                CGFloat r = 1, g = 1, b = 1, a = 1;
                [rgbBg getRed:&r green:&g blue:&b alpha:&a];
                CGFloat lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
                if (lum < 0.35 && a > 0.2) {
                    // Dark-theme code background -> soft light-paper tint
                    [normalized addAttribute:NSBackgroundColorAttributeName
                                       value:[NSColor colorWithCalibratedWhite:0.95 alpha:1.0]
                                       range:idxRange];
                } else if (mono) {
                    [normalized addAttribute:NSBackgroundColorAttributeName
                                       value:lmPaperColor(rgbBg, YES, NO)
                                       range:idxRange];
                }
            }
        }
        NSFont *f = [attrs objectForKey:NSFontAttributeName];
        if (f && fabs(scale - 1.0) > 0.01) {
            CGFloat sz = MAX(6.0, round([f pointSize] * scale * 10.0) / 10.0);
            NSFont *sf = [NSFont fontWithName:[f fontName] size:sz] ?: LMFont(sz, NO);
            [normalized addAttribute:NSFontAttributeName value:sf range:idxRange];
        }
        NSTextAttachment *att = [attrs objectForKey:NSAttachmentAttributeName];
        if (att && [[att attachmentCell] respondsToSelector:@selector(layoutForWidth:)]) {
            [(id)[att attachmentCell] layoutForWidth:MAX(80.0, colWidth - 16.0)];
        }
    }
    return normalized;
}

- (void)ensurePaginationForSettings:(LMPrintSettings *)settings {
    NSSize paper = [settings orientedPaperSize];
    NSString *sig = [NSString stringWithFormat:@"%.1fx%.1f|m=%d|s=%ld:%ld|opt=%ld|hdr=%d",
                     paper.width, paper.height, (int)[settings monochrome],
                     (long)[settings scaleMode], (long)[settings scalePercent],
                     (long)[settings appOptionIndex], (int)showHeader];
    if (cachedSignature && [cachedSignature isEqualToString:sig] && [cachedContainers count] > 0) {
        return;
    }

    NSRect area = LMPrintableRectForPaper([settings paperID], [settings landscape], -1);
    CGFloat headerH = showHeader ? 28.0 : 0.0;
    BOOL showLines = NO;
    CGFloat gutterW = (lineNumbersMode && (([optionChoices count] == 1 && [settings appOptionIndex] != 0) ||
                                           ([optionChoices count] != 1 && defaultLineNumbers))) ? 38.0 : 0.0;
    NSRect body = NSMakeRect(area.origin.x + gutterW,
                             area.origin.y + headerH,
                             MAX(60.0, area.size.width - gutterW),
                             MAX(60.0, area.size.height - headerH));

    NSAttributedString *attr = [self effectiveAttributedStringForSettings:settings
                                                              columnWidth:body.size.width
                                                          showLineNumbers:&showLines];

    [cachedSignature release];
    cachedSignature = [sig copy];
    cachedBodyRect = body;
    cachedShowLineNumbers = showLines;

    [cachedStorage release];
    [cachedLayout release];
    [cachedContainers release];

    cachedStorage = [[NSTextStorage alloc] initWithAttributedString:attr];
    cachedLayout = [[layoutManagerClass ?: [NSLayoutManager class] alloc] init];
    [cachedStorage addLayoutManager:cachedLayout];
    cachedContainers = [[NSMutableArray alloc] init];

    NSUInteger totalGlyphs = [cachedLayout numberOfGlyphs];
    NSUInteger safety = 0;
    do {
        NSTextContainer *tc = [[[NSTextContainer alloc] initWithContainerSize:body.size] autorelease];
        [tc setLineFragmentPadding:0.0];
        [cachedLayout addTextContainer:tc];
        [cachedContainers addObject:tc];
        NSRange gr = [cachedLayout glyphRangeForTextContainer:tc];
        totalGlyphs = [cachedLayout numberOfGlyphs];
        safety++;
        if (gr.length == 0 && safety > 1) {
            [cachedLayout removeTextContainerAtIndex:[cachedContainers count] - 1];
            [cachedContainers removeLastObject];
            break;
        }
        if (NSMaxRange(gr) >= totalGlyphs) break;
    } while (safety < 2000);

    if (![cachedContainers count]) {
        NSTextContainer *tc = [[[NSTextContainer alloc] initWithContainerSize:body.size] autorelease];
        [tc setLineFragmentPadding:0.0];
        [cachedLayout addTextContainer:tc];
        [cachedContainers addObject:tc];
    }
}

- (NSUInteger)printPageCountForSettings:(LMPrintSettings *)settings {
    [self ensurePaginationForSettings:settings];
    return MAX((NSUInteger)1, [cachedContainers count]);
}

static void lmDrawMarkdownDecorationsForPage(NSTextStorage *storage,
                                             NSLayoutManager *lm,
                                             NSTextContainer *tc,
                                             NSRange glyphRange,
                                             NSPoint origin,
                                             CGFloat containerWidth) {
    NSColor *codeBg = [NSColor colorWithCalibratedRed:0.955 green:0.963 blue:0.978 alpha:1.0];
    NSColor *codeBorder = [NSColor colorWithCalibratedRed:0.82 green:0.85 blue:0.90 alpha:1.0];
    NSColor *quoteBar = [NSColor colorWithCalibratedRed:0.62 green:0.68 blue:0.78 alpha:1.0];
    NSColor *ruleColor = [NSColor colorWithCalibratedRed:0.80 green:0.84 blue:0.89 alpha:1.0];

    NSRange chars = [lm characterRangeForGlyphRange:glyphRange actualGlyphRange:NULL];
    NSUInteger i = chars.location;
    while (i < NSMaxRange(chars)) {
        NSRange run = NSMakeRange(0, 0);
        id codeAttr = [storage attribute:@"LumenMDCode" atIndex:i longestEffectiveRange:&run inRange:chars];
        if ([codeAttr isKindOfClass:[NSArray class]] && [(NSArray *)codeAttr count] >= 1) {
            NSRange gr = [lm glyphRangeForCharacterRange:run actualCharacterRange:NULL];
            gr = NSIntersectionRange(gr, glyphRange);
            if (gr.length > 0) {
                NSRect box = [lm boundingRectForGlyphRange:gr inTextContainer:tc];
                CGFloat left = [[[codeAttr objectAtIndex:0] description] doubleValue];
                NSRect r = NSMakeRect(origin.x + left,
                                      origin.y + NSMinY(box) - 5.0,
                                      MAX(24.0, containerWidth - left),
                                      NSHeight(box) + 10.0);
                NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:r xRadius:5.0 yRadius:5.0];
                [codeBg setFill]; [bp fill];
                [codeBorder setStroke]; [bp setLineWidth:0.75]; [bp stroke];
            }
        }
        i = MAX(i + 1, NSMaxRange(run));
    }

    i = chars.location;
    while (i < NSMaxRange(chars)) {
        NSRange run = NSMakeRange(0, 0);
        id quoteAttr = [storage attribute:@"LumenMDQuote" atIndex:i longestEffectiveRange:&run inRange:chars];
        if ([quoteAttr isKindOfClass:[NSArray class]] && [(NSArray *)quoteAttr count] > 0) {
            NSRange gr = NSIntersectionRange([lm glyphRangeForCharacterRange:run actualCharacterRange:NULL], glyphRange);
            if (gr.length > 0) {
                NSRect box = [lm boundingRectForGlyphRange:gr inTextContainer:tc];
                [quoteBar setFill];
                for (id barX in (NSArray *)quoteAttr) {
                    CGFloat x = [barX respondsToSelector:@selector(doubleValue)] ? [barX doubleValue] : 0.0;
                    NSBezierPath *bar = [NSBezierPath bezierPathWithRoundedRect:
                        NSMakeRect(origin.x + x, origin.y + NSMinY(box), 2.5, NSHeight(box))
                        xRadius:1.25 yRadius:1.25];
                    [bar fill];
                }
            }
        }
        id ruleAttr = [storage attribute:@"LumenMDRule" atIndex:i effectiveRange:NULL];
        if (ruleAttr) {
            NSRange ruleGlyphs = [lm glyphRangeForCharacterRange:NSMakeRange(i, 1) actualCharacterRange:NULL];
            NSUInteger gi = ruleGlyphs.location;
            if (ruleGlyphs.length > 0 && NSLocationInRange(gi, glyphRange)) {
                NSRect line = [lm lineFragmentRectForGlyphAtIndex:gi effectiveRange:NULL];
                CGFloat left = [ruleAttr respondsToSelector:@selector(doubleValue)] ? [ruleAttr doubleValue] : 0.0;
                [ruleColor setFill];
                NSRectFill(NSMakeRect(origin.x + left, origin.y + round(NSMidY(line)),
                                      MAX(16.0, containerWidth - left), 1.0));
            }
        }
        i = MAX(i + 1, NSMaxRange(run));
    }
}

- (void)drawPrintPage:(NSUInteger)oneBasedPage inRect:(NSRect)paperRect settings:(LMPrintSettings *)settings {
    [self ensurePaginationForSettings:settings];
    [[NSColor whiteColor] setFill];
    NSRectFill(paperRect);

    NSUInteger count = MAX((NSUInteger)1, [cachedContainers count]);
    NSUInteger pageIdx = (oneBasedPage >= 1 && oneBasedPage <= count) ? (oneBasedPage - 1) : (count - 1);
    NSTextContainer *tc = [cachedContainers objectAtIndex:pageIdx];
    NSRect area = LMPrintableRectForPaper([settings paperID], [settings landscape], -1);

    NSColor *headerInk = [NSColor colorWithCalibratedWhite:0.35 alpha:1.0];
    NSColor *ruleInk = [NSColor colorWithCalibratedWhite:0.84 alpha:1.0];
    if (showHeader) {
        NSFont *hf = LMFont(9.5, YES);
        NSFont *pf = LMFont(9.5, NO);
        NSDictionary *ha = [NSDictionary dictionaryWithObjectsAndKeys:
            hf, NSFontAttributeName, headerInk, NSForegroundColorAttributeName, nil];
        NSDictionary *pa = [NSDictionary dictionaryWithObjectsAndKeys:
            pf, NSFontAttributeName, headerInk, NSForegroundColorAttributeName, nil];
        NSString *pageStr = [NSString stringWithFormat:@"Page %lu of %lu",
                             (unsigned long)(pageIdx + 1), (unsigned long)count];
        CGFloat pageW = ceil(LMMeasureTabularString(pageStr, pa).width);
        NSString *leftTitle = (pageIdx == 0 && [subtitleText length])
            ? [NSString stringWithFormat:@"%@ · %@", jobTitle, subtitleText]
            : jobTitle;
        NSString *fitLeft = LMFit(leftTitle ?: @"", MAX(40.0, area.size.width - pageW - 12.0), ha);
        [fitLeft drawAtPoint:NSMakePoint(area.origin.x, area.origin.y) withAttributes:ha];
        LMDrawTabularString(pageStr, NSMakePoint(NSMaxX(area) - pageW, area.origin.y), pa);
        [ruleInk setFill];
        NSRectFill(NSMakeRect(area.origin.x, area.origin.y + 17.0, area.size.width, 0.6));
    }

    NSRange glyphRange = [cachedLayout glyphRangeForTextContainer:tc];
    if (glyphRange.length == 0) return;

    NSPoint origin = cachedBodyRect.origin;
    lmDrawMarkdownDecorationsForPage(cachedStorage, cachedLayout, tc, glyphRange, origin, cachedBodyRect.size.width);
    if ([cachedLayout respondsToSelector:@selector(drawBlocksInRect:container:atPoint:)])
        [(id<LMTextPrintBlocks>)cachedLayout drawBlocksInRect:NSMakeRect(0, 0, cachedBodyRect.size.width, cachedBodyRect.size.height)
                                                    container:tc atPoint:origin];
    [cachedLayout drawBackgroundForGlyphRange:glyphRange atPoint:origin];
    [cachedLayout drawGlyphsForGlyphRange:glyphRange atPoint:origin];

    if (cachedShowLineNumbers) {
        NSString *fullStr = [cachedStorage string];
        NSRange charRange = [cachedLayout characterRangeForGlyphRange:glyphRange actualGlyphRange:NULL];
        NSUInteger lineNo = 1;
        for (NSUInteger c = 0; c < charRange.location && c < [fullStr length]; c++) {
            if ([fullStr characterAtIndex:c] == '\n') lineNo++;
        }
        NSFont *lnFont = LMCodeFont(8.5, NO);
        NSColor *lnColor = [NSColor colorWithCalibratedWhite:0.52 alpha:1.0];
        NSDictionary *lnAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            lnFont, NSFontAttributeName, lnColor, NSForegroundColorAttributeName, nil];
        [ruleInk setFill];
        NSRectFill(NSMakeRect(origin.x - 7.0, origin.y, 0.5, cachedBodyRect.size.height));

        NSUInteger gi = glyphRange.location;
        NSUInteger prevChar = NSNotFound;
        while (gi < NSMaxRange(glyphRange)) {
            NSRange lineGlyphs = NSMakeRange(0, 0);
            NSRect frag = [cachedLayout lineFragmentRectForGlyphAtIndex:gi effectiveRange:&lineGlyphs];
            NSUInteger ci = [cachedLayout characterIndexForGlyphAtIndex:gi];
            BOOL isNewLine = (prevChar == NSNotFound) ||
                             (ci > 0 && ci <= [fullStr length] && [fullStr characterAtIndex:ci - 1] == '\n');
            if (isNewLine) {
                NSString *numStr = [NSString stringWithFormat:@"%lu", (unsigned long)lineNo];
                CGFloat nw = ceil(LMMeasureTabularString(numStr, lnAttrs).width);
                CGFloat rightEdge = origin.x - 11.0;
                LMDrawTabularString(numStr,
                                    NSMakePoint(MAX(area.origin.x, rightEdge - nw), origin.y + frag.origin.y + 1.0),
                                    lnAttrs);
                lineNo++;
            }
            prevChar = ci;
            if (lineGlyphs.length == 0) break;
            gi = NSMaxRange(lineGlyphs);
        }
    }
}

@end

// ============================================================================
// LMImagePrintSource — Single Image Printable Source
// ============================================================================

@implementation LMImagePrintSource

+ (instancetype)sourceWithTitle:(NSString *)title image:(NSImage *)image {
    if (!image) return nil;
    NSBitmapImageRep *rep = nil;
    for (NSImageRep *r in [image representations]) {
        if ([r isKindOfClass:[NSBitmapImageRep class]]) {
            rep = (NSBitmapImageRep *)r;
            break;
        }
    }
    if (!rep) {
        NSData *tiff = [image TIFFRepresentation];
        if (tiff) rep = [NSBitmapImageRep imageRepWithData:tiff];
    }
    NSSize sz = [image size];
    if (sz.width <= 0 || sz.height <= 0) {
        sz = NSMakeSize([rep pixelsWide], [rep pixelsHigh]);
    }
    return [self sourceWithTitle:title bitmap:rep pointSize:sz];
}

+ (instancetype)sourceWithTitle:(NSString *)title bitmap:(NSBitmapImageRep *)rep pointSize:(NSSize)pts {
    if (!rep) return nil;
    LMImagePrintSource *src = [[[self alloc] init] autorelease];
    src->jobTitle = [([title length] ? title : @"Image") copy];
    src->bitmap = [rep retain];
    src->pointSize = (pts.width > 0 && pts.height > 0)
        ? pts : NSMakeSize(MAX(1, [rep pixelsWide]), MAX(1, [rep pixelsHigh]));
    return src;
}

- (void)dealloc {
    [jobTitle release];
    [bitmap release];
    [super dealloc];
}

- (NSString *)printJobTitle { return jobTitle ?: @"Image"; }
- (LMPrintScaleMode)defaultScaleMode { return LMPrintScaleFit; }
- (NSUInteger)printPageCountForSettings:(LMPrintSettings *)settings {
    (void)settings;
    return 1;
}

- (void)drawPrintPage:(NSUInteger)oneBasedPage inRect:(NSRect)paperRect settings:(LMPrintSettings *)settings {
    (void)oneBasedPage;
    [[NSColor whiteColor] setFill];
    NSRectFill(paperRect);
    if (!bitmap) return;

    NSRect usable = LMPrintableRectForPaper([settings paperID], [settings landscape], 22.0);
    CGFloat iw = MAX(1.0, pointSize.width);
    CGFloat ih = MAX(1.0, pointSize.height);
    CGFloat drawW = iw, drawH = ih;

    if ([settings scaleMode] == LMPrintScaleFit) {
        CGFloat s = MIN(usable.size.width / iw, usable.size.height / ih);
        drawW = iw * s;
        drawH = ih * s;
    } else if ([settings scaleMode] == LMPrintScaleCustom) {
        CGFloat s = [settings scalePercent] / 100.0;
        drawW = iw * s;
        drawH = ih * s;
    }

    NSRect target = NSMakeRect(NSMidX(usable) - drawW * 0.5,
                               NSMidY(usable) - drawH * 0.5,
                               drawW, drawH);
    NSBitmapImageRep *toDraw = [settings monochrome] ? lmGrayscaleBitmapRep(bitmap) : bitmap;

    [NSGraphicsContext saveGraphicsState];
    NSRectClip(usable);
    [toDraw drawInRect:target
              fromRect:NSZeroRect
             operation:NSCompositeSourceOver
              fraction:1.0
        respectFlipped:YES
                 hints:nil];
    [NSGraphicsContext restoreGraphicsState];
}

@end

// ============================================================================
// LMPrintToast — Non-Shifting Window Overlay Confirmation Toast
// ============================================================================

@interface LMPrintToast (LMPrivate)
- (void)layoutInRoot;
- (void)tickAnim:(NSTimer *)t;
- (void)hold;
- (void)timeUp:(NSTimer *)t;
- (void)windowChanged:(NSNotification *)note;
- (void)invokeToastAction:(id)sender;
- (void)rootResized:(NSNotification *)note;
@end

@implementation LMPrintToast

- (BOOL)isFlipped { return YES; }

+ (instancetype)showInWindow:(NSWindow *)window
                     message:(NSString *)message
                 actionTitle:(NSString *)verb
                      target:(id)target
                      action:(SEL)selector {
    NSView *root = [window contentView];
    if (!root || ![message length]) return nil;

    for (NSView *sub in [[[root subviews] copy] autorelease]) {
        if ([sub isKindOfClass:[LMPrintToast class]]) {
            [(LMPrintToast *)sub dismissAnimated:NO];
        }
    }

    LMPrintToast *toast = [[[self alloc] initWithFrame:NSZeroRect] autorelease];
    toast->messageText = [message copy];
    toast->actionTitle = [verb length] ? [verb copy] : nil;
    toast->actionTarget = target;
    toast->actionSelector = selector;
    toast->remainingSeconds = LMTimeToast / 1000.0;
    toast->lastTick = LMMotionNow();

    if (toast->actionTitle) {
        LMBarButton *btn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [btn setTitle:toast->actionTitle];
        [btn setTonal:YES];
        [btn setTarget:toast];
        [btn setAction:@selector(invokeToastAction:)];
        [toast addSubview:btn];
        toast->actionButton = btn;
    }

    [root addSubview:toast];
    [toast layoutInRoot];

    BOOL instant = LMReducedMotion() || ![window isVisible];
    LMSpringTargetSpec(&toast->entrance, 1.0, LMMotionNow(), LMSpringSpatialDefault, instant);
    if (toast->entrance.end) {
        toast->animTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60.0
                                                            target:toast
                                                          selector:@selector(tickAnim:)
                                                          userInfo:nil
                                                           repeats:YES];
    }
    for (NSString *change in [NSArray arrayWithObjects:NSWindowDidBecomeKeyNotification,
             NSWindowDidResignKeyNotification, NSWindowDidUpdateNotification, nil])
        [[NSNotificationCenter defaultCenter] addObserver:toast selector:@selector(windowChanged:)
            name:change object:window];
    [toast hold];
    [[NSNotificationCenter defaultCenter] addObserver:toast
                                             selector:@selector(rootResized:)
                                                 name:NSViewFrameDidChangeNotification
                                               object:root];
    [root setPostsFrameChangedNotifications:YES];
    LMAnnounce(toast, message);
    return toast;
}

- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow && trackingTag) {
        [self removeTrackingRect:trackingTag];
        trackingTag = 0;
        hovered = NO;
    }
    [super viewWillMoveToWindow:newWindow];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (trackingTag) { [self removeTrackingRect:trackingTag]; trackingTag = 0; }
    [animTimer invalidate];
    [holdTimer invalidate];
    [messageText release];
    [actionTitle release];
    [super dealloc];
}

- (void)rootResized:(NSNotification *)note {
    (void)note;
    [self layoutInRoot];
}

- (void)layoutInRoot {
    NSView *root = [self superview];
    if (!root) return;
    NSRect rb = [root bounds];
    CGFloat maxW = MIN((CGFloat)LMSizeToast, MAX(180.0, NSWidth(rb) - 2.0 * LMSpace4));
    NSFont *font = LMFontWeight(LMTypeLabelSize, LMTypeMediumWeight);
    CGFloat btnW = 0.0;
    if (actionButton) {
        btnW = LMStableTextWidth(actionTitle, LMTypeActionSize, LMTypeActionWeight) + 2.0 * LMSpace3;
    }
    CGFloat textMax = MAX(80.0, maxW - 2.0 * LMSpace4 - (btnW > 0 ? btnW + LMSpace3 : 0.0));
    CGFloat textW = MIN(textMax, ceil([messageText sizeWithAttributes:
        [NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName]].width) + 4.0);
    CGFloat textH = MAX(20.0, LMTextHeight(messageText, font, textMax));
    CGFloat w = MIN(maxW, 2.0 * LMSpace4 + textW + (btnW > 0 ? btnW + LMSpace3 : 0.0));
    CGFloat h = MAX(44.0, textH + 2.0 * LMSpace3);

    CGFloat slide = (1.0 - entrance.value) * 10.0;
    CGFloat bottomPad = LMSpace8;
    CGFloat x = floor((NSWidth(rb) - w) * 0.5);
    CGFloat y = [root isFlipped]
        ? (NSHeight(rb) - bottomPad - h + round(slide))
        : (bottomPad - round(slide));
    [self setFrame:NSMakeRect(x, y, w, h)];
    if (actionButton) {
        [actionButton setFrame:NSMakeRect(w - LMSpace3 - btnW, floor((h - LMSizeControl) * 0.5), btnW, LMSizeControl)];
    }
    if (trackingTag) [self removeTrackingRect:trackingTag];
    trackingTag = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
    [self setNeedsDisplay:YES];
}

- (void)mouseEntered:(NSEvent *)event { (void)event; hovered = YES; [self hold]; }
- (void)mouseExited:(NSEvent *)event { (void)event; hovered = NO; [self hold]; }
- (void)mouseDown:(NSEvent *)event { (void)event; }
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }
- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)mouseMoved:(NSEvent *)event { (void)event; }

- (void)tickAnim:(NSTimer *)t {
    (void)t;
    BOOL running = LMSpringAdvance(&entrance, LMMotionNow());
    [self layoutInRoot];
    if (!running) {
        [animTimer invalidate];
        animTimer = nil;
        if (closing) [self removeFromSuperview];
    }
}

- (void)windowChanged:(NSNotification *)note {
    (void)note;
    [self hold];
}

// The time runs only while the person can see the notice and is not using it.
// One timer waits for what is left of it, and none while it stands still.
- (void)hold {
    if (closing) return;
    NSWindow *w = [self window];
    BOOL runs = !hovered && !(actionButton && [w firstResponder] == actionButton) && [w isVisible] && [w isKeyWindow];
    if (runs == (holdTimer != nil)) return;
    NSTimeInterval now = LMMotionNow();
    if (runs) {
        lastTick = now;
        holdTimer = [NSTimer scheduledTimerWithTimeInterval:MAX(0.0, remainingSeconds)
                                                     target:self
                                                   selector:@selector(timeUp:)
                                                   userInfo:nil
                                                    repeats:NO];
    } else {
        remainingSeconds -= now - lastTick;
        [holdTimer invalidate];
        holdTimer = nil;
    }
}

- (void)timeUp:(NSTimer *)t {
    (void)t;
    holdTimer = nil;
    [self dismissAnimated:YES];
}

- (void)invokeToastAction:(id)sender {
    (void)sender;
    id tgt = actionTarget;
    SEL sel = actionSelector;
    [self dismissAnimated:NO];
    if (tgt && sel) [NSApp sendAction:sel to:tgt from:self];
}

- (void)dismissAnimated:(BOOL)animated {
    if (closing) return;
    closing = YES;
    [holdTimer invalidate];
    holdTimer = nil;
    if (!animated || LMReducedMotion() || ![[self window] isVisible]) {
        [animTimer invalidate];
        animTimer = nil;
        [self removeFromSuperview];
        return;
    }
    LMSpringTargetSpec(&entrance, 0.0, LMMotionNow(), LMSpringEffectsFast, NO);
    if (!animTimer) {
        animTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60.0
                                                     target:self
                                                   selector:@selector(tickAnim:)
                                                   userInfo:nil
                                                    repeats:YES];
    }
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSRect b = NSInsetRect([self bounds], 0.5, 0.5);
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:b
                                                         xRadius:LMRadiusOverlay
                                                         yRadius:LMRadiusOverlay];
    [LMRawColor(p.dark ? LMPaletteDarkRaised : LMPaletteLightRaised) setFill];
    [card fill];
    [LMRawColor(p.borderStrong) setStroke];
    [card setLineWidth:LMStrokeRule];
    [card stroke];

    NSFont *font = LMFontWeight(LMTypeLabelSize, LMTypeMediumWeight);
    CGFloat rightReserve = actionButton ? (NSWidth([actionButton frame]) + LMSpace4 + LMSpace2) : LMSpace4;
    NSRect tr = NSMakeRect(LMSpace4, 0, MAX(40.0, NSWidth([self bounds]) - LMSpace4 - rightReserve), NSHeight([self bounds]));
    CGFloat th = LMTextHeight(messageText, font, tr.size.width);
    tr.origin.y = floor((NSHeight([self bounds]) - th) * 0.5);
    tr.size.height = th + 2.0;
    NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [ps setLineBreakMode:NSLineBreakByWordWrapping];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName,
        LMRawColor(p.ink), NSForegroundColorAttributeName,
        ps, NSParagraphStyleAttributeName,
        nil];
    [messageText drawInRect:tr withAttributes:attrs];
}

- (NSString *)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSString *)accessibilityLabel { return messageText; }

@end

// ============================================================================
// Internal Sheet Views: Surface Card & Live Physical-Paper Preview Stage
// ============================================================================

@interface LMPrintSheetSurface : NSView
@end

@implementation LMPrintSheetSurface
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    CGFloat r = LMRadiusOverlay;
    NSRect bounds = [self bounds];
    NSRect body = NSInsetRect(bounds, 0.5, 0.5);
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint(NSMinX(body), NSMinY(body))];
    [path lineToPoint:NSMakePoint(NSMaxX(body), NSMinY(body))];
    [path lineToPoint:NSMakePoint(NSMaxX(body), NSMaxY(body) - r)];
    [path appendBezierPathWithArcWithCenter:NSMakePoint(NSMaxX(body) - r, NSMaxY(body) - r)
                                     radius:r
                                 startAngle:0
                                   endAngle:90
                                  clockwise:NO];
    [path lineToPoint:NSMakePoint(NSMinX(body) + r, NSMaxY(body))];
    [path appendBezierPathWithArcWithCenter:NSMakePoint(NSMinX(body) + r, NSMaxY(body) - r)
                                     radius:r
                                 startAngle:90
                                   endAngle:180
                                  clockwise:NO];
    [path closePath];
    [LMRawColor(p.dark ? LMPaletteDarkRaised : LMPaletteLightRaised) setFill];
    [path fill];
    [LMRawColor(p.border) setStroke];
    [path setLineWidth:LMStrokeRule];
    [path stroke];
}
@end

@interface LMPrintPreviewStage : NSView {
@public
    LMPrintSheet *ownerSheet;
}
@end

@interface LMPrintSheet (PreviewInternal)
- (void)drawPreviewStage:(NSRect)bounds;
@end

@implementation LMPrintPreviewStage
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    [ownerSheet drawPreviewStage:[self bounds]];
}
- (NSString *)accessibilityRole { return NSAccessibilityImageRole; }
- (NSString *)accessibilityLabel {
    return [ownerSheet summaryString];
}
@end

@interface LMPrintMoreButton : LMBarButton {
@public
    CGFloat chevronProgress;
}
@end

@implementation LMPrintMoreButton
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    LMPalette p = LMPaletteCurrent();
    BOOL r = LMViewIsRTL(self);
    CGFloat iconSide = 16.0;
    NSRect b = [self bounds];
    NSRect ir = NSMakeRect(r ? LMSpace3 : NSMaxX(b) - LMSpace3 - iconSide,
                           floor((NSHeight(b) - iconSide) * 0.5),
                           iconSide, iconSide);
    LMDrawAnimatedIcon(LMIconChevronDown, ir, LMRawColor(p.mutedStrong), r, chevronProgress, 0.0);
}
@end

// ============================================================================
// LMPrintSheet Implementation
// ============================================================================

// A thread keeps its target until it ends, and may be the last to let go. A
// view must not go away there, so each question runs on an object of its own
// and the main thread alone keeps and releases the sheet.
@interface LMPrintSpoolTask : NSObject {
@public
    LMPrintSheet *sheet;
    NSData *pdfData;
    NSString *jobTitle;
    LMPrintDestination *destination;
    LMPrintSettings *settings;
    LMPrintOutcome outcome;
    NSInteger jobID;
    NSString *message;
}
@end

@interface LMPrintDiscovery : NSObject {
@public
    LMPrintSheet *sheet;
    NSUInteger gen;
}
@end

@interface LMPrintSheet (LMPrivate)
- (LMPrintDestination *)selectedDestination;
- (void)buildSubviews;
- (void)refreshDestinationsAsync;
- (void)discoverFinished:(NSDictionary *)payload;
- (void)applyDiscoveredDestinations:(NSArray *)list defaultID:(NSString *)defID serviceNote:(NSString *)note;
- (void)recomputePaginationAndControls;
- (void)applyPalette;
- (CGFloat)layoutControlsColumnWidth:(CGFloat)colW;
- (void)layoutPreviewCardBounds:(NSRect)b;
- (void)startSpoolSubmission;
- (void)spoolFinished:(LMPrintSpoolTask *)task;
- (void)focusOwnerFromActivity:(id)sender;
- (NSArray *)focusableControls;
- (void)updateKeyViewLoop;
- (void)advanceMotion:(NSTimer *)sender;
- (void)animatePresentation:(BOOL)show;
- (void)finishWithOutcome:(LMPrintOutcome)outcome jobID:(NSInteger)jid pdfPath:(NSString *)savedPath;
- (void)finishWithOutcome:(LMPrintOutcome)outcome jobID:(NSInteger)jid pdfPath:(NSString *)savedPath closing:(BOOL)closing;
- (void)ownerWillClose:(NSNotification *)note;
- (void)appearanceChanged:(NSNotification *)note;
- (void)resubmitAfterUncertain:(id)sender;
+ (void)openQueueFromToast:(id)sender;
@end

@implementation LMPrintSpoolTask
- (void)run:(id)unused {
    (void)unused;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *text = nil;
    outcome = LMPrintSubmitPDFData(pdfData, jobTitle, destination, settings, &jobID, &text);
    message = [text copy];
    [self performSelectorOnMainThread:@selector(finished:) withObject:nil waitUntilDone:NO];
    [pool drain];
}
- (void)finished:(id)unused {
    (void)unused;
    [sheet spoolFinished:self];
    [sheet release]; sheet = nil;
}
- (void)dealloc {
    [pdfData release];
    [jobTitle release];
    [destination release];
    [settings release];
    [message release];
    [super dealloc];
}
@end

@implementation LMPrintDiscovery
- (void)run:(id)unused {
    (void)unused;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *defID = nil, *note = nil;
    NSArray *found = LMPrintDiscoverDestinations(&defID, &note);
    NSDictionary *payload = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithUnsignedInteger:gen], @"gen",
        found ?: [NSArray arrayWithObject:[LMPrintDestination pdfDestination]], @"destinations",
        defID ?: @"", @"defaultID",
        note ?: @"", @"note",
        nil];
    [self performSelectorOnMainThread:@selector(finished:) withObject:payload waitUntilDone:NO];
    [pool drain];
}
- (void)finished:(NSDictionary *)payload {
    [sheet discoverFinished:payload];
    [sheet release]; sheet = nil;
}
@end

@implementation LMPrintSheet

static NSTextField *lmSheetLabel(NSView *parent, NSString *text, CGFloat size, int weight) {
    NSTextField *label = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [label setStringValue:text ?: @""];
    [label setBezeled:NO];
    [label setBordered:NO];
    [label setDrawsBackground:NO];
    [label setEditable:NO];
    [label setSelectable:NO];
    [label setFont:LMFontWeight(size, weight)];
    [[label cell] setWraps:YES];
    if (parent) [parent addSubview:label];
    return label;
}

static NSPopUpButton *lmSheetChoice(NSView *parent, NSString *tip, id target, SEL action) {
    LMChoice *choice = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [choice setToolTip:tip];
    [choice setTarget:target];
    [choice setAction:action];
    [parent addSubview:choice];
    return choice;
}

static NSTextField *lmSheetInput(NSView *parent, NSString *placeholder, NSString *tip, id<NSTextFieldDelegate> delegate) {
    LMLabeledField *field = [[[LMLabeledField alloc] initWithFrame:NSZeroRect] autorelease];
    [field setBezeled:YES];
    [field setDrawsBackground:YES];
    [field setEditable:YES];
    [field setSelectable:YES];
    [[field cell] setScrollable:YES];
    [[field cell] setWraps:NO];
    if ([placeholder length] && [[field cell] respondsToSelector:@selector(setPlaceholderString:)]) {
        [(id)[field cell] setPlaceholderString:placeholder];
    }
    if ([tip length]) [field setToolTip:tip];
    [field setDelegate:delegate];
    [parent addSubview:field];
    return field;
}

+ (instancetype)activeIn:(NSWindow *)owner {
    for (NSView *view in [[owner contentView] subviews]) {
        if ([view isKindOfClass:self] && !((LMPrintSheet *)view)->dismissed) {
            return (LMPrintSheet *)view;
        }
    }
    return nil;
}

+ (BOOL)cancelActiveIn:(NSWindow *)owner {
    LMPrintSheet *sheet = [self activeIn:owner];
    if (!sheet) return NO;
    [sheet cancel:owner];
    return YES;
}

+ (instancetype)presentIn:(NSWindow *)owner
                   header:(CGFloat)inset
                   source:(id<LMPrintSource>)printSource
                 delegate:(id<LMPrintSheetDelegate>)delegate {
    NSView *root = [owner contentView];
    if (!root || !printSource) return nil;
    if ([self activeIn:owner] || [LMReview activeIn:owner]) return nil;

    NSRect frame = [root bounds];
    inset = MAX(0.0, MIN(inset, NSHeight(frame)));
    if ([root isFlipped]) frame.origin.y += inset;
    frame.size.height = MAX(1.0, frame.size.height - inset);

    LMPrintSheet *sheet = [[[self alloc] initWithFrame:frame] autorelease];
    sheet->headerInset = inset;
    sheet->source = [printSource retain];
    sheet->sheetDelegate = delegate;
    sheet->textScale = MAX(1.0, MIN(2.0, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
    if (sheet->textScale <= 0) sheet->textScale = 1.0;
    sheet->rtl = [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenRightToLeft"] || LMViewIsRTL(root);
    sheet->settings = [[LMPrintSettings alloc] init];

    if ([printSource respondsToSelector:@selector(defaultLandscape)]) {
        [sheet->settings setLandscape:[printSource defaultLandscape]];
    }
    if ([printSource respondsToSelector:@selector(defaultScaleMode)]) {
        [sheet->settings setScaleMode:[printSource defaultScaleMode]];
    }
    if ([printSource respondsToSelector:@selector(defaultAppOptionIndex)]) {
        [sheet->settings setAppOptionIndex:[printSource defaultAppOptionIndex]];
    }
    if ([printSource respondsToSelector:@selector(initialCurrentPage)]) {
        NSUInteger cp = [printSource initialCurrentPage];
        if (cp >= 1) {
            sheet->hasCurrentPageChoice = YES;
            [sheet->settings setCurrentPage:cp];
        }
    }

    NSResponder *focus = [owner firstResponder];
    sheet->previousSelection = NSMakeRange(NSNotFound, 0);
    if ([focus isKindOfClass:[NSText class]] && [(NSText *)focus isFieldEditor]) {
        sheet->previousSelection = [(NSText *)focus selectedRange];
        focus = [(NSText *)focus delegate];
    }
    if ([focus isKindOfClass:[NSView class]]) sheet->previousFocus = [(NSView *)focus retain];
    sheet->previousDefault = [[owner defaultButtonCell] retain];
    sheet->previousKey = [[sheet->previousDefault keyEquivalent] copy];
    [sheet->previousDefault setKeyEquivalent:@""];

    [sheet setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [sheet buildSubviews];
    [root addSubview:sheet];
    LMWindowRefreshOccludedTracking(owner);

    const char *fixtureEnv = getenv("LUMEN_PRINT_FIXTURE");
    const char *previewEnv = getenv("LUMEN_PREVIEW_SESSION");
    if ((fixtureEnv && *fixtureEnv) || (previewEnv && strcmp(previewEnv, "1") == 0)) {
        NSString *defID = nil, *note = nil;
        NSArray *found = LMPrintDiscoverDestinations(&defID, &note);
        [sheet applyDiscoveredDestinations:found defaultID:defID serviceNote:note];
    } else {
        // Start responsive immediately with Save as PDF, then discover CUPS off-thread.
        [sheet applyDiscoveredDestinations:[NSArray arrayWithObject:[LMPrintDestination pdfDestination]]
                                 defaultID:nil
                               serviceNote:nil];
        [sheet refreshDestinationsAsync];
    }

    [sheet recomputePaginationAndControls];
    [sheet setTextScale:sheet->textScale touch:NO rightToLeft:sheet->rtl];
    [owner setDefaultButtonCell:[sheet->commitButton cell]];
    [sheet->commitButton setKeyEquivalent:@"\r"];
    [owner makeFirstResponder:sheet->commitButton];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:sheet selector:@selector(ownerWillClose:) name:NSWindowWillCloseNotification object:owner];
    [nc addObserver:sheet selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [sheet animatePresentation:YES];
    LMAnnounce(sheet, [NSString stringWithFormat:@"Print %@. %@", [printSource printJobTitle], [sheet summaryString]]);
    return sheet;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [motionTimer invalidate];
    [spoolActivity finish];
    [spoolActivity release];
    [source release];
    [settings release];
    [destinations release];
    [resolvedPages release];
    [rangeError release];
    [statusError release];
    [serviceNote release];
    [previousFocus release];
    [previousDefault release];
    [previousKey release];
    [departure release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)lumenBlocksScrollMomentum { return YES; }
- (LMPrintSettings *)settings { return settings; }
- (NSArray *)destinations { return destinations; }
- (NSArray *)resolvedPages { return resolvedPages; }
- (NSUInteger)totalSourcePages { return totalSourcePages; }
- (BOOL)isUncertainAcknowledgement { return uncertainAck; }

- (LMPrintDestination *)selectedDestination {
    NSString *want = [settings destinationID];
    for (LMPrintDestination *d in destinations) {
        if ([[d identifier] isEqualToString:want]) return d;
    }
    return [destinations lastObject] ?: [LMPrintDestination pdfDestination];
}

- (NSString *)summaryString {
    LMPrintDestination *dest = [self selectedDestination];
    const LMPaperSpec *paper = LMPaperSpecForID([settings paperID]);
    NSString *orient = [settings landscape] ? @"Landscape" : @"Portrait";
    NSUInteger selCount = [resolvedPages count];
    if ([rangeError length] || selCount == 0) {
        return [NSString stringWithFormat:@"%lu %@ total · %s · %@",
                (unsigned long)totalSourcePages,
                totalSourcePages == 1 ? @"page" : @"pages",
                paper->title, orient];
    }
    NSString *pageSpan = nil;
    if (selCount == totalSourcePages && totalSourcePages > 0) {
        pageSpan = [NSString stringWithFormat:@"%lu %@",
                    (unsigned long)totalSourcePages,
                    totalSourcePages == 1 ? @"page" : @"pages"];
    } else if (selCount == 1) {
        pageSpan = [NSString stringWithFormat:@"Page %lu of %lu",
                    (unsigned long)[[resolvedPages objectAtIndex:0] unsignedIntegerValue],
                    (unsigned long)totalSourcePages];
    } else {
        pageSpan = [NSString stringWithFormat:@"%lu of %lu pages",
                    (unsigned long)selCount, (unsigned long)totalSourcePages];
    }

    if ([dest isPDF]) {
        return [NSString stringWithFormat:@"%@ · PDF · %s · %@",
                pageSpan, paper->title, orient];
    }
    NSUInteger sheets = LMPrintPhysicalSheets(selCount,
                                              [dest supportsDuplex] ? [settings duplex] : LMPrintDuplexNone,
                                              [settings copies],
                                              NO);
    NSString *sheetStr = [NSString stringWithFormat:@"%lu %@",
                          (unsigned long)sheets,
                          sheets == 1 ? @"sheet" : @"sheets"];
    if (sheets == selCount && [settings copies] == 1) {
        return [NSString stringWithFormat:@"%@ · %s · %@", sheetStr, paper->title, orient];
    }
    return [NSString stringWithFormat:@"%@ (%@) · %s · %@",
            sheetStr, pageSpan, paper->title, orient];
}

- (void)buildSubviews {
    LMPrintSheetSurface *surf = [[[LMPrintSheetSurface alloc] initWithFrame:NSZeroRect] autorelease];
    [surf setAutoresizesSubviews:NO];
    panel = surf;
    [self addSubview:surf];

    headingLabel = lmSheetLabel(surf, @"Print", LMTypeHeadingSize, LMTypeHeadingWeight);
    summaryLabel = lmSheetLabel(surf, @"", LMTypeCaptionSize, LMTypeMediumWeight);

    controlsScroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [controlsScroll setBorderType:NSNoBorder];
    [controlsScroll setDrawsBackground:NO];
    controlsDoc = [[[LMFormPage alloc] initWithFrame:NSZeroRect] autorelease];
    [controlsDoc setAutoresizesSubviews:NO];
    [controlsScroll setDocumentView:controlsDoc];
    [surf addSubview:controlsScroll];

    destLabel = lmSheetLabel(controlsDoc, @"Destination", LMTypeLabelSize, LMTypeMediumWeight);
    destChoice = lmSheetChoice(controlsDoc, @"Destination printer or Save as PDF", self, @selector(destinationChanged:));
    destStatusLabel = lmSheetLabel(controlsDoc, @"", LMTypeCaptionSize, LMTypeCaptionWeight);

    pagesLabel = lmSheetLabel(controlsDoc, @"Pages", LMTypeLabelSize, LMTypeMediumWeight);
    NSArray *pageModes = hasCurrentPageChoice
        ? [NSArray arrayWithObjects:@"All", @"Current", @"Range", nil]
        : [NSArray arrayWithObjects:@"All", @"Range", nil];
    pagesSegments = [[[LMSegments alloc] initWithFrame:NSZeroRect
                                                labels:pageModes
                                                target:self
                                                action:@selector(pagesModeChanged:)] autorelease];
    [controlsDoc addSubview:pagesSegments];
    rangeField = lmSheetInput(controlsDoc, @"e.g. 1–3, 5", @"Page range, such as 1–3, 5", self);
    if ([rangeField isKindOfClass:[LMLabeledField class]]) {
        [(LMLabeledField *)rangeField setFieldLabel:pagesLabel];
    }
    rangeErrorLabel = lmSheetLabel(controlsDoc, @"", LMTypeCaptionSize, LMTypeMediumWeight);

    copiesLabel = lmSheetLabel(controlsDoc, @"Copies", LMTypeLabelSize, LMTypeMediumWeight);
    copiesMinusButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [copiesMinusButton setIcon:LMIconMinus];
    [copiesMinusButton setTitle:@""];
    [copiesMinusButton setOutlined:YES];
    [copiesMinusButton setToolTip:@"Decrease copies"];
    [copiesMinusButton setTarget:self];
    [copiesMinusButton setAction:@selector(decreaseCopies:)];
    [controlsDoc addSubview:copiesMinusButton];

    copiesField = lmSheetInput(controlsDoc, @"1", @"Number of copies", self);
    [copiesField setStringValue:@"1"];
    [copiesField setAlignment:NSCenterTextAlignment];
    if ([copiesField isKindOfClass:[LMLabeledField class]]) {
        [(LMLabeledField *)copiesField setFieldLabel:copiesLabel];
    }

    copiesPlusButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [copiesPlusButton setIcon:LMIconPlus];
    [copiesPlusButton setTitle:@""];
    [copiesPlusButton setOutlined:YES];
    [copiesPlusButton setToolTip:@"Increase copies"];
    [copiesPlusButton setTarget:self];
    [copiesPlusButton setAction:@selector(increaseCopies:)];
    [controlsDoc addSubview:copiesPlusButton];

    collateCheck = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [collateCheck setButtonType:NSSwitchButton];
    [collateCheck setTitle:@"Collate"];
    [collateCheck setState:NSOnState];
    [collateCheck setTarget:self];
    [collateCheck setAction:@selector(collateChanged:)];
    [controlsDoc addSubview:collateCheck];

    layoutLabel = lmSheetLabel(controlsDoc, @"Layout", LMTypeLabelSize, LMTypeMediumWeight);
    layoutSegments = [[[LMSegments alloc] initWithFrame:NSZeroRect
                                                 labels:[NSArray arrayWithObjects:@"Portrait", @"Landscape", nil]
                                                 target:self
                                                 action:@selector(layoutChanged:)] autorelease];
    [controlsDoc addSubview:layoutSegments];

    LMPrintMoreButton *mb = [[[LMPrintMoreButton alloc] initWithFrame:NSZeroRect] autorelease];
    [mb setTitle:@"More Options"];
    [mb setTonal:YES];
    [mb setToolTip:@"Show paper size, two-sided, color and scaling options"];
    [mb setTarget:self];
    [mb setAction:@selector(toggleMoreOptions:)];
    moreButton = mb;
    [controlsDoc addSubview:mb];

    paperLabel = lmSheetLabel(controlsDoc, @"Paper size", LMTypeLabelSize, LMTypeMediumWeight);
    paperChoice = lmSheetChoice(controlsDoc, @"Paper size", self, @selector(paperChanged:));
    NSUInteger paperCount = 0;
    const LMPaperSpec *papers = LMPaperPresets(&paperCount);
    NSInteger selPaperIdx = 0;
    for (NSUInteger i = 0; i < paperCount; i++) {
        NSString *title = [NSString stringWithFormat:@"%s (%s)", papers[i].title, papers[i].dimensionsLabel];
        [paperChoice addItemWithTitle:title];
        [[paperChoice lastItem] setRepresentedObject:
            [NSString stringWithUTF8String:papers[i].dimensionsLabel]];
        if ([[settings paperID] isEqualToString:[NSString stringWithUTF8String:papers[i].identifier]]) {
            selPaperIdx = (NSInteger)i;
        }
    }
    [paperChoice selectItemAtIndex:selPaperIdx];

    duplexLabel = lmSheetLabel(controlsDoc, @"Two-sided", LMTypeLabelSize, LMTypeMediumWeight);
    duplexChoice = lmSheetChoice(controlsDoc, @"Two-sided duplex printing", self, @selector(duplexChanged:));
    [duplexChoice addItemWithTitle:@"Off (One-sided)"];
    [duplexChoice addItemWithTitle:@"Long-edge (Standard)"];
    [duplexChoice addItemWithTitle:@"Short-edge (Flip)"];
    [duplexChoice selectItemAtIndex:0];

    colorLabel = lmSheetLabel(controlsDoc, @"Color", LMTypeLabelSize, LMTypeMediumWeight);
    colorSegments = [[[LMSegments alloc] initWithFrame:NSZeroRect
                                                labels:[NSArray arrayWithObjects:@"Color", @"Black & White", nil]
                                                target:self
                                                action:@selector(colorChanged:)] autorelease];
    [controlsDoc addSubview:colorSegments];

    scaleLabel = lmSheetLabel(controlsDoc, @"Scale", LMTypeLabelSize, LMTypeMediumWeight);
    scaleChoice = lmSheetChoice(controlsDoc, @"Page scaling", self, @selector(scaleModeChanged:));
    [scaleChoice addItemWithTitle:@"Fit to Printable Area"];
    [scaleChoice addItemWithTitle:@"Actual Size (100%)"];
    [scaleChoice addItemWithTitle:@"Custom Scale…"];
    [scaleChoice selectItemAtIndex:(NSInteger)[settings scaleMode]];

    scaleField = lmSheetInput(controlsDoc, @"100", @"Scale percentage (25–200%)", self);
    [scaleField setStringValue:@"100%"];
    [scaleField setAlignment:NSCenterTextAlignment];
    if ([scaleField isKindOfClass:[LMLabeledField class]]) {
        [(LMLabeledField *)scaleField setFieldLabel:scaleLabel];
    }

    if ([source respondsToSelector:@selector(appOptionChoices)]) {
        NSArray *choices = [source appOptionChoices];
        if ([choices count] == 1) {
            appOptionCheck = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
            [appOptionCheck setButtonType:NSSwitchButton];
            [appOptionCheck setTitle:[choices objectAtIndex:0]];
            [appOptionCheck setState:[settings appOptionIndex] ? NSOnState : NSOffState];
            [appOptionCheck setTarget:self];
            [appOptionCheck setAction:@selector(appOptionChanged:)];
            [controlsDoc addSubview:appOptionCheck];
        } else if ([choices count] >= 2) {
            NSString *lbl = ([source respondsToSelector:@selector(appOptionLabel)] && [[source appOptionLabel] length])
                ? [source appOptionLabel] : @"Content";
            appOptionLabel = lmSheetLabel(controlsDoc, lbl, LMTypeLabelSize, LMTypeMediumWeight);
            appOptionChoice = lmSheetChoice(controlsDoc, lbl, self, @selector(appOptionChanged:));
            for (NSString *c in choices) [appOptionChoice addItemWithTitle:c];
            NSInteger defIdx = MAX(0, MIN((NSInteger)[choices count] - 1, [settings appOptionIndex]));
            [appOptionChoice selectItemAtIndex:defIdx];
        }
    }

    previewCard = [[[NSView alloc] initWithFrame:NSZeroRect] autorelease];
    [previewCard setAutoresizesSubviews:NO];
    [surf addSubview:previewCard];

    LMPrintPreviewStage *stage = [[[LMPrintPreviewStage alloc] initWithFrame:NSZeroRect] autorelease];
    stage->ownerSheet = self;
    previewCanvas = stage;
    [previewCard addSubview:stage];

    prevPageButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [prevPageButton setIcon:LMIconBack];
    [prevPageButton setTitle:@""];
    [prevPageButton setOutlined:YES];
    [prevPageButton setToolTip:@"Previous preview page"];
    [prevPageButton setTarget:self];
    [prevPageButton setAction:@selector(previousPreviewPage:)];
    [previewCard addSubview:prevPageButton];

    pageReadoutLabel = lmSheetLabel(previewCard, @"Page 1 of 1", LMTypeCaptionSize, LMTypeMediumWeight);
    [pageReadoutLabel setAlignment:NSCenterTextAlignment];

    nextPageButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [nextPageButton setIcon:LMIconForward];
    [nextPageButton setTitle:@""];
    [nextPageButton setOutlined:YES];
    [nextPageButton setToolTip:@"Next preview page"];
    [nextPageButton setTarget:self];
    [nextPageButton setAction:@selector(nextPreviewPage:)];
    [previewCard addSubview:nextPageButton];

    uncertainBox = [[[NSView alloc] initWithFrame:NSZeroRect] autorelease];
    [uncertainBox setAutoresizesSubviews:NO];
    [uncertainBox setHidden:YES];
    uncertainHeading = lmSheetLabel(uncertainBox, @"Confirm whether your document was queued",
                                    LMTypeHeadingSize, LMTypeHeadingWeight);
    uncertainBody = lmSheetLabel(uncertainBox, @"", LMTypeBodySize, LMTypeBodyWeight);
    [surf addSubview:uncertainBox];

    busyIndicator = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, LMSizeLoading, LMSizeLoading)] autorelease];
    [busyIndicator setContained:NO];
    [busyIndicator setLabel:@"Sending to printer"];
    [busyIndicator setHidden:YES];
    [surf addSubview:busyIndicator];

    errorBannerLabel = lmSheetLabel(surf, @"", LMTypeCaptionSize, LMTypeMediumWeight);

    printersButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [printersButton setIcon:LMIconPrinter];
    [printersButton setTitle:@"Printers…"];
    [printersButton setOutlined:YES];
    [printersButton setToolTip:@"Open System Settings → Printers"];
    [printersButton setTarget:self];
    [printersButton setAction:@selector(openPrintersSettingsAction:)];
    [surf addSubview:printersButton];

    resubmitButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [resubmitButton setTitle:@"Print Again"];
    [resubmitButton setOutlined:YES];
    [resubmitButton setHidden:YES];
    [resubmitButton setTarget:self];
    [resubmitButton setAction:@selector(resubmitAfterUncertain:)];
    [surf addSubview:resubmitButton];

    cancelButton = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [cancelButton setButtonType:NSMomentaryPushInButton];
    [cancelButton setBezelStyle:NSRoundedBezelStyle];
    [cancelButton setTitle:@"Cancel"];
    [cancelButton setTarget:self];
    [cancelButton setAction:@selector(cancel:)];
    [surf addSubview:cancelButton];

    commitButton = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [commitButton setButtonType:NSMomentaryPushInButton];
    [commitButton setBezelStyle:NSRoundedBezelStyle];
    [commitButton setTitle:@"Print"];
    [commitButton setTarget:self];
    [commitButton setAction:@selector(submitPrint:)];
    [surf addSubview:commitButton];
}

- (void)refreshDestinationsAsync {
    LMPrintDiscovery *task = [[[LMPrintDiscovery alloc] init] autorelease];
    task->sheet = [self retain];
    task->gen = ++discoveryGen;
    [NSThread detachNewThreadSelector:@selector(run:) toTarget:task withObject:nil];
}

- (void)discoverFinished:(NSDictionary *)payload {
    if (dismissed) return;
    if ([[payload objectForKey:@"gen"] unsignedIntegerValue] != discoveryGen) return;
    NSString *defID = [payload objectForKey:@"defaultID"];
    NSString *note = [payload objectForKey:@"note"];
    [self applyDiscoveredDestinations:[payload objectForKey:@"destinations"]
                            defaultID:[defID length] ? defID : nil
                          serviceNote:[note length] ? note : nil];
    [self recomputePaginationAndControls];
    [self resizeSubviewsWithOldSize:NSZeroSize];
}

- (void)applyDiscoveredDestinations:(NSArray *)list
                          defaultID:(NSString *)defID
                        serviceNote:(NSString *)note {
    [destinations release];
    destinations = [([list count] ? list : [NSArray arrayWithObject:[LMPrintDestination pdfDestination]]) retain];
    [serviceNote release];
    serviceNote = [note copy];

    NSString *remembered = [[NSUserDefaults standardUserDefaults] stringForKey:@"LumenPrintLastDestination"];
    NSString *chosenID = nil;
    if ([defID length]) {
        for (LMPrintDestination *d in destinations) {
            if ([[d identifier] isEqualToString:defID]) { chosenID = defID; break; }
        }
    }
    if (![chosenID length] && [remembered length] && ![remembered isEqualToString:LMPrintDestinationPDF]) {
        for (LMPrintDestination *d in destinations) {
            if ([[d identifier] isEqualToString:remembered]) { chosenID = remembered; break; }
        }
    }
    if (![chosenID length]) {
        for (LMPrintDestination *d in destinations) {
            if (![d isPDF] && [d severity] == 0) { chosenID = [d identifier]; break; }
        }
    }
    if (![chosenID length]) {
        for (LMPrintDestination *d in destinations) {
            if (![d isPDF]) { chosenID = [d identifier]; break; }
        }
    }
    if (![chosenID length]) chosenID = LMPrintDestinationPDF;
    [settings setDestinationID:chosenID];

    [destChoice removeAllItems];
    [(LMChoice *)destChoice setShowsNotes:YES];
    NSInteger selIdx = 0;
    for (NSUInteger i = 0; i < [destinations count]; i++) {
        LMPrintDestination *d = [destinations objectAtIndex:i];
        [destChoice addItemWithTitle:[d displayName]];
        NSMenuItem *item = [destChoice lastItem];
        if ([d isPDF]) {
            [item setRepresentedObject:@"PDF"];
        } else if ([d isDefault]) {
            [item setRepresentedObject:@"Default"];
        } else if ([[d statusText] length]) {
            [item setRepresentedObject:[d statusText]];
        }
        if ([[d identifier] isEqualToString:chosenID]) selIdx = (NSInteger)i;
    }
    [destChoice selectItemAtIndex:selIdx];
}

- (void)recomputePaginationAndControls {
    totalSourcePages = MAX((NSUInteger)1, [source printPageCountForSettings:settings]);
    if ([settings currentPage] > totalSourcePages) {
        [settings setCurrentPage:totalSourcePages];
    }

    [rangeError release];
    rangeError = nil;
    NSArray *pages = nil;

    if ([settings pageMode] == LMPrintPagesAll) {
        NSMutableArray *all = [NSMutableArray arrayWithCapacity:totalSourcePages];
        for (NSUInteger i = 1; i <= totalSourcePages; i++) {
            [all addObject:[NSNumber numberWithUnsignedInteger:i]];
        }
        pages = all;
    } else if ([settings pageMode] == LMPrintPagesCurrent) {
        pages = [NSArray arrayWithObject:[NSNumber numberWithUnsignedInteger:[settings currentPage]]];
    } else {
        NSString *err = nil;
        if (!LMParsePageRange([settings rangeString], totalSourcePages, &pages, &err)) {
            rangeError = [err copy];
            pages = [NSArray array];
        }
    }

    [resolvedPages release];
    resolvedPages = [(pages ?: [NSArray array]) retain];
    if (previewCursor >= [resolvedPages count]) {
        previewCursor = [resolvedPages count] > 0 ? ([resolvedPages count] - 1) : 0;
    }

    LMPrintDestination *dest = [self selectedDestination];
    BOOL isPDF = [dest isPDF];
    if (![dest supportsDuplex] && [settings duplex] != LMPrintDuplexNone) {
        [settings setDuplex:LMPrintDuplexNone];
        [duplexChoice selectItemAtIndex:0];
    }
    if (![dest supportsColor] && ![settings monochrome]) {
        [settings setMonochrome:YES];
        [colorSegments setSelectedIndex:1];
    }

    [summaryLabel setStringValue:[self summaryString]];
    [layoutSegments setSelectedIndex:[settings landscape] ? 1 : 0];
    [colorSegments setSelectedIndex:[settings monochrome] ? 1 : 0];

    NSString *destLine = @"";
    if (isPDF) {
        destLine = [serviceNote length] ? serviceNote : @"Saves a vector PDF file without using a printer.";
    } else {
        NSMutableArray *bits = [NSMutableArray array];
        if ([dest isDefault]) [bits addObject:@"Default"];
        if ([[dest statusText] length]) [bits addObject:[dest statusText]];
        if ([[dest detailText] length]) [bits addObject:[dest detailText]];
        destLine = [bits componentsJoinedByString:@" · "];
    }
    [destStatusLabel setStringValue:destLine];

    [rangeField setHidden:[settings pageMode] != LMPrintPagesRange];
    [rangeErrorLabel setStringValue:rangeError ?: @""];
    [rangeErrorLabel setHidden:![rangeError length]];

    [copiesLabel setHidden:isPDF];
    [copiesMinusButton setHidden:isPDF];
    [copiesField setHidden:isPDF];
    [copiesPlusButton setHidden:isPDF];
    [copiesMinusButton setEnabled:!spooling && [settings copies] > 1];
    [copiesPlusButton setEnabled:!spooling && [settings copies] < 999];
    BOOL showCollate = !isPDF && [settings copies] > 1 && [resolvedPages count] > 1;
    [collateCheck setHidden:!showCollate];
    [collateCheck setState:[settings collate] ? NSOnState : NSOffState];

    [paperLabel setHidden:!moreExpanded];
    [paperChoice setHidden:!moreExpanded];
    BOOL showDuplex = moreExpanded && !isPDF;
    [duplexLabel setHidden:!showDuplex];
    [duplexChoice setHidden:!showDuplex];
    [duplexChoice setEnabled:!spooling && [dest supportsDuplex]];
    [colorLabel setHidden:!moreExpanded];
    [colorSegments setHidden:!moreExpanded];
    [colorSegments setEnabled:!spooling && (isPDF || [dest supportsColor])];
    [scaleLabel setHidden:!moreExpanded];
    [scaleChoice setHidden:!moreExpanded];
    [scaleField setHidden:!moreExpanded || [settings scaleMode] != LMPrintScaleCustom];
    if (appOptionLabel) [appOptionLabel setHidden:!moreExpanded];
    if (appOptionChoice) [appOptionChoice setHidden:!moreExpanded];
    if (appOptionCheck) [appOptionCheck setHidden:!moreExpanded];

    NSUInteger selCount = [resolvedPages count];
    if (selCount > 0) {
        NSUInteger actualPage = [[resolvedPages objectAtIndex:previewCursor] unsignedIntegerValue];
        if (selCount == totalSourcePages) {
            [pageReadoutLabel setStringValue:[NSString stringWithFormat:@"Page %lu of %lu",
                                              (unsigned long)actualPage, (unsigned long)totalSourcePages]];
        } else {
            [pageReadoutLabel setStringValue:[NSString stringWithFormat:@"Page %lu (%lu of %lu)",
                                              (unsigned long)actualPage,
                                              (unsigned long)(previewCursor + 1),
                                              (unsigned long)selCount]];
        }
    } else {
        [pageReadoutLabel setStringValue:@"Check page range"];
    }
    [prevPageButton setEnabled:selCount > 1 && previewCursor > 0];
    [nextPageButton setEnabled:selCount > 1 && (previewCursor + 1) < selCount];

    [controlsScroll setHidden:uncertainAck];
    [previewCard setHidden:uncertainAck];
    [uncertainBox setHidden:!uncertainAck];
    [resubmitButton setHidden:!uncertainAck];
    [printersButton setHidden:uncertainAck];

    [errorBannerLabel setStringValue:statusError ?: @""];
    [errorBannerLabel setHidden:uncertainAck || ![statusError length]];

    if (uncertainAck) {
        [commitButton setTitle:@"Check Queue"];
        [commitButton setEnabled:!spooling];
    } else {
        [commitButton setTitle:isPDF ? @"Save PDF…" : @"Print"];
        [commitButton setEnabled:!spooling && ![rangeError length] && [resolvedPages count] > 0];
    }
    [cancelButton setEnabled:!spooling];

    [self applyPalette];
    [previewCanvas setNeedsDisplay:YES];
}

- (void)applyPalette {
    LMPalette p = LMPaletteCurrent();
    [headingLabel setTextColor:LMRawColor(p.ink)];
    [summaryLabel setTextColor:LMRawColor(p.mutedStrong)];
    for (NSTextField *lbl in [NSArray arrayWithObjects:
            destLabel, pagesLabel, copiesLabel, layoutLabel,
            paperLabel, duplexLabel, colorLabel, scaleLabel, appOptionLabel, nil]) {
        [lbl setTextColor:LMRawColor(p.ink)];
    }

    LMPrintDestination *dest = [self selectedDestination];
    unsigned destColor = ([dest severity] >= 2) ? p.critical
                       : ([dest severity] == 1) ? p.warning
                       : p.muted;
    [destStatusLabel setTextColor:LMRawColor(destColor)];
    [rangeErrorLabel setTextColor:LMRawColor(p.critical)];
    [errorBannerLabel setTextColor:LMRawColor(p.critical)];
    [pageReadoutLabel setTextColor:LMRawColor(p.mutedStrong)];
    [uncertainHeading setTextColor:LMRawColor(p.ink)];
    [uncertainBody setTextColor:LMRawColor(p.ink)];

    for (NSTextField *fld in [NSArray arrayWithObjects:rangeField, copiesField, scaleField, nil]) {
        [fld setBackgroundColor:LMRawColor(p.canvas)];
        [fld setTextColor:LMRawColor(p.ink)];
        LMSyncTextFieldEditor(fld);
    }

    NSMutableParagraphStyle *center = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [center setAlignment:NSCenterTextAlignment];
    [[cancelButton cell] setBackgroundColor:LMRawColor(p.controlBg)];
    [cancelButton setAttributedTitle:[[[NSAttributedString alloc]
        initWithString:[cancelButton title]
            attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                [cancelButton font] ?: LMFont(LMTypeActionSize * textScale, YES), NSFontAttributeName,
                LMRawColor(p.ink), NSForegroundColorAttributeName,
                center, NSParagraphStyleAttributeName, nil]] autorelease]];

    unsigned fill = p.accentFill;
    unsigned textOnFill = [commitButton isEnabled] ? p.onAccent : p.disabledText;
    [[commitButton cell] setBackgroundColor:[commitButton isEnabled] ? LMRawColor(fill) : LMRawColor(p.controlBg)];
    [commitButton setAttributedTitle:[[[NSAttributedString alloc]
        initWithString:[commitButton title]
            attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                [commitButton font] ?: LMFont(LMTypeActionSize * textScale, YES), NSFontAttributeName,
                LMRawColor(textOnFill), NSForegroundColorAttributeName,
                center, NSParagraphStyleAttributeName, nil]] autorelease]];
}

- (void)setTextScale:(CGFloat)scale touch:(BOOL)coarse rightToLeft:(BOOL)rightToLeft {
    textScale = scale > 0 ? scale : 1.0;
    touch = coarse;
    rtl = rightToLeft;
    [controlsScroll setScrollTextScale:textScale];

    [headingLabel setFont:LMFontWeight(LMTypeHeadingSize * textScale, LMTypeHeadingWeight)];
    [summaryLabel setFont:LMFontWeight(LMTypeCaptionSize * textScale, LMTypeMediumWeight)];
    [headingLabel setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [summaryLabel setAlignment:rtl ? NSLeftTextAlignment : NSRightTextAlignment];

    for (NSTextField *lbl in [NSArray arrayWithObjects:
            destLabel, pagesLabel, copiesLabel, layoutLabel,
            paperLabel, duplexLabel, colorLabel, scaleLabel, appOptionLabel, nil]) {
        [lbl setFont:LMFontWeight(LMTypeLabelSize * textScale, LMTypeMediumWeight)];
        [lbl setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    }
    for (NSTextField *cap in [NSArray arrayWithObjects:destStatusLabel, rangeErrorLabel, errorBannerLabel, nil]) {
        [cap setFont:LMFontWeight(LMTypeCaptionSize * textScale, LMTypeMediumWeight)];
        [cap setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    }
    [pageReadoutLabel setFont:LMFontWeight(LMTypeCaptionSize * textScale, LMTypeMediumWeight)];
    [uncertainHeading setFont:LMFontWeight(LMTypeHeadingSize * textScale, LMTypeHeadingWeight)];
    [uncertainBody setFont:LMFontWeight(LMTypeBodySize * textScale, LMTypeBodyWeight)];

    NSFont *ctrlFont = LMFontWeight(LMTypeLabelSize * textScale, LMTypeRegularWeight);
    NSControl *ctrls[] = {
        destChoice, rangeField, copiesField, collateCheck,
        paperChoice, duplexChoice, scaleChoice, scaleField,
        appOptionChoice, appOptionCheck
    };
    for (size_t i = 0; i < sizeof(ctrls) / sizeof(ctrls[0]); i++) {
        if (ctrls[i]) [ctrls[i] setFont:ctrlFont];
    }
    NSFont *segFont = LMFontWeight(LMTypeLabelSize * textScale, LMTypeMediumWeight);
    [pagesSegments setSegmentFont:segFont];
    [layoutSegments setSegmentFont:segFont];
    [colorSegments setSegmentFont:segFont];

    NSFont *actFont = LMFontWeight(LMTypeActionSize * textScale, LMTypeActionWeight);
    [moreButton setFont:actFont];
    [printersButton setFont:actFont];
    [resubmitButton setFont:actFont];
    [cancelButton setFont:actFont];
    [commitButton setFont:actFont];

    [self applyPalette];
    [self resizeSubviewsWithOldSize:NSZeroSize];
}

- (CGFloat)layoutControlsColumnWidth:(CGFloat)colW {
    CGFloat minTarget = MAX(touch ? (CGFloat)LMSizeTouchTarget : (CGFloat)LMSizeTarget,
                            ceil(LMTypeActionHeight * textScale) + LMSpace3);
    CGFloat y = 0.0;
    LMPrintDestination *dest = [self selectedDestination];
    BOOL isPDF = [dest isPDF];

    #define PLACE_LABEL(lbl) do { \
        CGFloat lh = MAX(18.0 * textScale, LMTextHeight([lbl stringValue], [lbl font], colW)); \
        [lbl setFrame:LMLogicalRect(NSMakeRect(0, 0, colW, 1), NSMakeRect(0, y, colW, lh), rtl)]; \
        y += lh + LMSpace1; \
    } while (0)

    // 1. Destination
    PLACE_LABEL(destLabel);
    [destChoice setFrame:NSMakeRect(0, y, colW, minTarget)];
    y += minTarget + LMSpace1;
    if ([[destStatusLabel stringValue] length]) {
        CGFloat sh = MAX(16.0 * textScale, LMTextHeight([destStatusLabel stringValue], [destStatusLabel font], colW));
        [destStatusLabel setFrame:NSMakeRect(0, y, colW, sh)];
        y += sh;
    }
    y += LMSpace3;

    // 2. Pages
    PLACE_LABEL(pagesLabel);
    [pagesSegments setFrame:NSMakeRect(0, y, colW, minTarget)];
    y += minTarget;
    if (![rangeField isHidden]) {
        y += LMSpace2;
        [rangeField setFrame:NSMakeRect(0, y, colW, minTarget)];
        y += minTarget;
        if (![rangeErrorLabel isHidden] && [[rangeErrorLabel stringValue] length]) {
            y += LMSpace1;
            CGFloat eh = MAX(16.0 * textScale, LMTextHeight([rangeErrorLabel stringValue], [rangeErrorLabel font], colW));
            [rangeErrorLabel setFrame:NSMakeRect(0, y, colW, eh)];
            y += eh;
        }
    }
    y += LMSpace3;

    // 3. Copies (physical printers only)
    if (!isPDF) {
        PLACE_LABEL(copiesLabel);
        CGFloat btnW = minTarget;
        CGFloat fldW = MIN(76.0 * textScale, MAX(52.0, colW - 2.0 * btnW - 2.0 * LMSpace2));
        NSRect rowBox = NSMakeRect(0, y, colW, minTarget);
        [copiesMinusButton setFrame:LMLogicalRect(rowBox, NSMakeRect(0, y, btnW, minTarget), rtl)];
        [copiesField setFrame:LMLogicalRect(rowBox, NSMakeRect(btnW + LMSpace1, y, fldW, minTarget), rtl)];
        [copiesPlusButton setFrame:LMLogicalRect(rowBox, NSMakeRect(btnW + fldW + 2.0 * LMSpace1, y, btnW, minTarget), rtl)];
        CGFloat usedW = 2.0 * btnW + fldW + 2.0 * LMSpace1;
        if (![collateCheck isHidden]) {
            CGFloat cw = ceil([[collateCheck cell] cellSize].width) + LMSpace2;
            if (usedW + LMSpace3 + cw <= colW) {
                [collateCheck setFrame:LMLogicalRect(rowBox,
                    NSMakeRect(usedW + LMSpace3, y, colW - usedW - LMSpace3, minTarget), rtl)];
                y += minTarget;
            } else {
                y += minTarget + LMSpace1;
                [collateCheck setFrame:NSMakeRect(0, y, colW, minTarget)];
                y += minTarget;
            }
        } else {
            y += minTarget;
        }
        y += LMSpace3;
    }

    // 4. Layout (Orientation)
    PLACE_LABEL(layoutLabel);
    [layoutSegments setFrame:NSMakeRect(0, y, colW, minTarget)];
    y += minTarget + LMSpace3;

    // 5. More Options disclosure
    [moreButton setFrame:NSMakeRect(0, y, colW, minTarget)];
    y += minTarget;

    if (moreExpanded) {
        y += LMSpace3;
        PLACE_LABEL(paperLabel);
        [paperChoice setFrame:NSMakeRect(0, y, colW, minTarget)];
        y += minTarget + LMSpace3;

        if (!isPDF) {
            PLACE_LABEL(duplexLabel);
            [duplexChoice setFrame:NSMakeRect(0, y, colW, minTarget)];
            y += minTarget + LMSpace3;
        }

        PLACE_LABEL(colorLabel);
        [colorSegments setFrame:NSMakeRect(0, y, colW, minTarget)];
        y += minTarget + LMSpace3;

        PLACE_LABEL(scaleLabel);
        if (![scaleField isHidden]) {
            CGFloat pctW = MIN(84.0 * textScale, floor(colW * 0.34));
            CGFloat popW = MAX(80.0, colW - pctW - LMSpace2);
            NSRect sBox = NSMakeRect(0, y, colW, minTarget);
            [scaleChoice setFrame:LMLogicalRect(sBox, NSMakeRect(0, y, popW, minTarget), rtl)];
            [scaleField setFrame:LMLogicalRect(sBox, NSMakeRect(popW + LMSpace2, y, pctW, minTarget), rtl)];
        } else {
            [scaleChoice setFrame:NSMakeRect(0, y, colW, minTarget)];
        }
        y += minTarget;

        if (appOptionCheck && ![appOptionCheck isHidden]) {
            y += LMSpace3;
            [appOptionCheck setFrame:NSMakeRect(0, y, colW, minTarget)];
            y += minTarget;
        } else if (appOptionChoice && ![appOptionChoice isHidden]) {
            y += LMSpace3;
            PLACE_LABEL(appOptionLabel);
            [appOptionChoice setFrame:NSMakeRect(0, y, colW, minTarget)];
            y += minTarget;
        }
    }
    #undef PLACE_LABEL
    return y;
}

- (void)resizeSubviewsWithOldSize:(NSSize)old {
    (void)old;
    if (!panel || dismissed) return;
    NSRect bounds = [self bounds];
    CGFloat maxSheetW = uncertainAck ? (CGFloat)LMSizeSheet : (CGFloat)LMSizePrintSheet;
    CGFloat width = MAX(1.0, MIN(maxSheetW, NSWidth(bounds) - 2.0 * LMSpace4));
    if (NSWidth(bounds) <= LMLayoutCompactMin + 2.0 * LMSpace4) {
        width = MAX(1.0, NSWidth(bounds) - 2.0 * LMSpace2);
    }
    CGFloat maxH = MAX(180.0, NSHeight(bounds) - LMSpace4);
    CGFloat inset = (width < 460.0) ? (CGFloat)LMLayoutCompactInset : (CGFloat)LMLayoutPageInset;
    CGFloat innerW = MAX(120.0, width - 2.0 * inset);
    CGFloat minTarget = MAX(touch ? (CGFloat)LMSizeTouchTarget : (CGFloat)LMSizeTarget,
                            ceil(LMTypeActionHeight * textScale) + LMSpace3);

    // Header row: Print title + live tabular summary
    CGFloat titleH = ceil(LMTypeHeadingHeight * textScale);
    CGFloat sumW = MIN(floor(innerW * 0.65),
                       ceil([[summaryLabel stringValue] sizeWithAttributes:
                            [NSDictionary dictionaryWithObject:[summaryLabel font] forKey:NSFontAttributeName]].width) + 8.0);
    if (innerW >= 360.0 && !uncertainAck) {
        NSRect hBox = NSMakeRect(inset, inset, innerW, titleH);
        [headingLabel setFrame:LMLogicalRect(hBox, NSMakeRect(inset, inset, MAX(60.0, innerW - sumW - LMSpace2), titleH), rtl)];
        [summaryLabel setHidden:NO];
        [summaryLabel setAlignment:rtl ? NSLeftTextAlignment : NSRightTextAlignment];
        [summaryLabel setFrame:LMLogicalRect(hBox, NSMakeRect(inset + innerW - sumW, inset + 3.0, sumW, titleH), rtl)];
        titleH += LMSpace3;
    } else {
        [headingLabel setFrame:NSMakeRect(inset, inset, innerW, titleH)];
        if (uncertainAck) {
            [summaryLabel setHidden:YES];
            titleH += LMSpace2;
        } else {
            [summaryLabel setHidden:NO];
            [summaryLabel setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
            CGFloat sh = MAX(18.0 * textScale, LMTextHeight([summaryLabel stringValue], [summaryLabel font], innerW));
            [summaryLabel setFrame:NSMakeRect(inset, inset + titleH + 2.0, innerW, sh)];
            titleH += sh + LMSpace3;
        }
    }

    // Footer buttons measurement
    CGFloat cancelW = MAX(minTarget, LMStableTextWidth([cancelButton title], LMTypeActionSize * textScale, LMTypeActionWeight) + 2.0 * LMSpace4);
    CGFloat commitW = MAX(minTarget, LMStableTextWidth([commitButton title], LMTypeActionSize * textScale, LMTypeActionWeight) + 2.0 * LMSpace4);
    NSView *leadingBtn = uncertainAck ? (NSView *)resubmitButton : (NSView *)printersButton;
    CGFloat leadW = 0.0;
    if (![leadingBtn isHidden]) {
        NSString *lt = [(NSButton *)leadingBtn title];
        CGFloat iconExtra = (leadingBtn == printersButton) ? 22.0 : 0.0;
        leadW = MAX(minTarget, LMStableTextWidth(lt, LMTypeActionSize * textScale, LMTypeActionWeight) + 2.0 * LMSpace3 + iconExtra);
    }
    BOOL stackFooter = (leadW + (leadW > 0 ? LMSpace2 : 0) + cancelW + LMSpace2 + commitW) > innerW;
    CGFloat footerH = stackFooter
        ? (minTarget * (leadW > 0 ? 3.0 : 2.0) + LMSpace2 * (leadW > 0 ? 2.0 : 1.0))
        : minTarget;

    CGFloat errH = 0.0;
    if (![errorBannerLabel isHidden] && [[errorBannerLabel stringValue] length]) {
        errH = MAX(18.0 * textScale, LMTextHeight([errorBannerLabel stringValue], [errorBannerLabel font], innerW)) + LMSpace2;
    }

    CGFloat topY = inset + titleH;
    CGFloat availBodyH = MAX(96.0, maxH - topY - inset - footerH - errH - LMSpace3);

    CGFloat chosenBodyH = 0.0;
    if (uncertainAck) {
        [headingLabel setHidden:YES];
        topY = inset;
        availBodyH = MAX(80.0, maxH - topY - inset - footerH - LMSpace4);
        CGFloat uh = LMTextHeight([uncertainHeading stringValue], [uncertainHeading font], innerW);
        CGFloat bh = LMTextHeight([uncertainBody stringValue], [uncertainBody font], innerW);
        [uncertainHeading setFrame:NSMakeRect(0, 0, innerW, uh)];
        [uncertainBody setFrame:NSMakeRect(0, uh + LMSpace3, innerW, bh)];
        chosenBodyH = MIN(availBodyH, uh + LMSpace3 + bh);
        [uncertainBox setFrame:NSMakeRect(inset, topY, innerW, chosenBodyH)];
    } else {
        [headingLabel setHidden:NO];
        BOOL split = (width >= LMSizePrintSplitMin && textScale <= 1.65);
        if (split) {
            CGFloat gap = LMSpace5;
            CGFloat leftW = floor((innerW - gap) * 0.52);
            CGFloat rightW = innerW - gap - leftW;
            NSRect splitBox = NSMakeRect(inset, topY, innerW, 1.0);

            // First measure without scroller, then re-measure if vertical scroller appears.
            [controlsScroll setFrame:LMLogicalRect(splitBox, NSMakeRect(inset, topY, leftW, availBodyH), rtl)];
            [controlsScroll setHasVerticalScroller:NO];
            [controlsScroll tile];
            CGFloat docW = [controlsScroll contentSize].width;
            CGFloat docH = [self layoutControlsColumnWidth:docW];
            CGFloat desiredH = MIN(availBodyH, MAX(docH, 300.0));
            BOOL needScroll = docH > desiredH + 1.0;
            [controlsScroll setFrame:LMLogicalRect(splitBox, NSMakeRect(inset, topY, leftW, desiredH), rtl)];
            [controlsScroll setHasVerticalScroller:needScroll];
            [controlsScroll tile];
            docW = [controlsScroll contentSize].width;
            docH = [self layoutControlsColumnWidth:docW];
            [controlsDoc setFrameSize:NSMakeSize(docW, MAX(docH, desiredH))];

            NSRect prevFrame = LMLogicalRect(splitBox, NSMakeRect(inset + leftW + gap, topY, rightW, desiredH), rtl);
            [previewCard setFrame:prevFrame];
            [self layoutPreviewCardBounds:[previewCard bounds]];
            chosenBodyH = desiredH;
        } else {
            // Compact single-column layout: compact preview card above scrollable controls.
            CGFloat prevH = MIN(176.0, MAX(118.0, floor(availBodyH * 0.36)));
            [previewCard setFrame:NSMakeRect(inset, topY, innerW, prevH)];
            [self layoutPreviewCardBounds:[previewCard bounds]];

            CGFloat ctrlTop = topY + prevH + LMSpace3;
            CGFloat remH = MAX(80.0, availBodyH - prevH - LMSpace3);
            [controlsScroll setFrame:NSMakeRect(inset, ctrlTop, innerW, remH)];
            [controlsScroll setHasVerticalScroller:NO];
            [controlsScroll tile];
            CGFloat docW = [controlsScroll contentSize].width;
            CGFloat docH = [self layoutControlsColumnWidth:docW];
            CGFloat ctrlH = MIN(remH, docH);
            BOOL needScroll = docH > ctrlH + 1.0;
            [controlsScroll setFrame:NSMakeRect(inset, ctrlTop, innerW, ctrlH)];
            [controlsScroll setHasVerticalScroller:needScroll];
            [controlsScroll tile];
            docW = [controlsScroll contentSize].width;
            docH = [self layoutControlsColumnWidth:docW];
            [controlsDoc setFrameSize:NSMakeSize(docW, MAX(docH, ctrlH))];
            chosenBodyH = prevH + LMSpace3 + ctrlH;
        }
    }

    CGFloat footerTop = topY + chosenBodyH + LMSpace3;
    if (errH > 0) {
        [errorBannerLabel setFrame:NSMakeRect(inset, footerTop, innerW, errH - LMSpace2)];
        footerTop += errH;
    }

    if (stackFooter) {
        CGFloat fy = footerTop;
        [commitButton setFrame:NSMakeRect(inset, fy, innerW, minTarget)];
        fy += minTarget + LMSpace2;
        [cancelButton setFrame:NSMakeRect(inset, fy, innerW, minTarget)];
        fy += minTarget;
        if (leadW > 0) {
            fy += LMSpace2;
            [leadingBtn setFrame:NSMakeRect(inset, fy, innerW, minTarget)];
        }
    } else {
        NSRect fBox = NSMakeRect(inset, footerTop, innerW, minTarget);
        if (leadW > 0) {
            [leadingBtn setFrame:LMLogicalRect(fBox, NSMakeRect(inset, footerTop, leadW, minTarget), rtl)];
        }
        [cancelButton setFrame:LMLogicalRect(fBox,
            NSMakeRect(inset + innerW - commitW - LMSpace2 - cancelW, footerTop, cancelW, minTarget), rtl)];
        [commitButton setFrame:LMLogicalRect(fBox,
            NSMakeRect(inset + innerW - commitW, footerTop, commitW, minTarget), rtl)];
    }

    if (![busyIndicator isHidden]) {
        CGFloat bx = rtl ? (NSMaxX([commitButton frame]) + LMSpace2)
                         : (NSMinX([cancelButton frame]) - LMSizeLoading - LMSpace2);
        [busyIndicator setFrame:NSMakeRect(bx, footerTop + floor((minTarget - LMSizeLoading) * 0.5),
                                           LMSizeLoading, LMSizeLoading)];
    }

    CGFloat totalH = MIN(maxH, footerTop + footerH + inset);
    CGFloat slideY = MIN(0.0, round((travel.value - 1.0) * LMSpace5));
    [panel setFrame:NSMakeRect(floor((NSWidth(bounds) - width) * 0.5), slideY, width, totalH)];
    [self updateKeyViewLoop];
    [self setNeedsDisplay:YES];
}

- (void)layoutPreviewCardBounds:(NSRect)b {
    CGFloat navH = MAX((CGFloat)LMSizeControl, ceil(LMTypeCaptionHeight * textScale) + LMSpace2);
    CGFloat stageH = MAX(48.0, NSHeight(b) - navH - LMSpace2);
    [previewCanvas setFrame:NSMakeRect(0, 0, NSWidth(b), stageH)];

    CGFloat navY = stageH + LMSpace2;
    CGFloat btnW = navH;
    CGFloat navTotalW = MIN(NSWidth(b), MAX(164.0, 2.0 * btnW + 132.0 * textScale));
    CGFloat startX = floor((NSWidth(b) - navTotalW) * 0.5);
    NSRect navBox = NSMakeRect(startX, navY, navTotalW, navH);
    [prevPageButton setFrame:LMLogicalRect(navBox, NSMakeRect(startX, navY, btnW, navH), rtl)];
    [pageReadoutLabel setFrame:NSMakeRect(startX + btnW + LMSpace1,
                                          navY + floor((navH - ceil(LMTypeCaptionHeight * textScale)) * 0.5) - 1.0,
                                          MAX(40.0, navTotalW - 2.0 * (btnW + LMSpace1)),
                                          ceil(LMTypeCaptionHeight * textScale) + 2.0)];
    [nextPageButton setFrame:LMLogicalRect(navBox, NSMakeRect(startX + navTotalW - btnW, navY, btnW, navH), rtl)];
}

- (void)drawPreviewStage:(NSRect)bounds {
    if (NSIsEmptyRect(bounds)) return;
    LMPalette p = LMPaletteCurrent();
    NSRect stage = NSInsetRect(bounds, 0.5, 0.5);
    NSBezierPath *well = [NSBezierPath bezierPathWithRoundedRect:stage
                                                         xRadius:LMRadiusControlSelected
                                                         yRadius:LMRadiusControlSelected];
    [LMRawColor(p.dark ? LMPaletteDarkSidebar : LMPaletteLightSidebar) setFill];
    [well fill];
    [LMRawColor(p.border) setStroke];
    [well setLineWidth:LMStrokeRule];
    [well stroke];

    NSSize paper = [settings orientedPaperSize];
    if (paper.width <= 1.0 || paper.height <= 1.0) paper = NSMakeSize(612.0, 792.0);
    CGFloat pad = (MIN(NSWidth(bounds), NSHeight(bounds)) < 150.0) ? 10.0 : 16.0;
    CGFloat availW = MAX(24.0, NSWidth(bounds) - 2.0 * pad);
    CGFloat availH = MAX(24.0, NSHeight(bounds) - 2.0 * pad);
    CGFloat scale = MIN(availW / paper.width, availH / paper.height);
    CGFloat sheetW = MAX(16.0, round(paper.width * scale));
    CGFloat sheetH = MAX(16.0, round(paper.height * scale));
    NSRect sheetRect = NSMakeRect(floor(NSMidX(bounds) - sheetW * 0.5),
                                  floor(NSMidY(bounds) - sheetH * 0.5),
                                  sheetW, sheetH);

    // Soft physical paper elevation shadow
    [[NSColor colorWithCalibratedWhite:0.0 alpha:p.dark ? 0.36 : 0.12] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(sheetRect, 0.0, 2.0) xRadius:2.0 yRadius:2.0] fill];

    if ([resolvedPages count] == 0) {
        [[NSColor colorWithCalibratedWhite:0.98 alpha:1.0] setFill];
        NSRectFill(sheetRect);
        [[NSColor colorWithCalibratedWhite:0.78 alpha:1.0] setStroke];
        [NSBezierPath strokeRect:NSInsetRect(sheetRect, 0.5, 0.5)];
        return;
    }

    NSUInteger oneBased = [[resolvedPages objectAtIndex:MIN(previewCursor, [resolvedPages count] - 1)] unsignedIntegerValue];

    if ([settings monochrome]) {
        // Render page to bitmap and convert to true BT.709 grayscale so the
        // user sees exact Black & White output live in the preview!
        NSInteger bw = MAX(32, (NSInteger)round(sheetW * 2.0));
        NSInteger bh = MAX(32, (NSInteger)round(sheetH * 2.0));
        NSBitmapImageRep *off = [[[NSBitmapImageRep alloc]
            initWithBitmapDataPlanes:NULL
                          pixelsWide:bw
                          pixelsHigh:bh
                       bitsPerSample:8
                     samplesPerPixel:4
                            hasAlpha:YES
                            isPlanar:NO
                      colorSpaceName:NSCalibratedRGBColorSpace
                         bytesPerRow:bw * 4
                        bitsPerPixel:32] autorelease];
        NSGraphicsContext *bctx = off ? [NSGraphicsContext graphicsContextWithBitmapImageRep:off] : nil;
        if (bctx) {
            NSGraphicsContext *prevCtx = [[NSGraphicsContext currentContext] retain];
            [NSGraphicsContext setCurrentContext:bctx];
            [[NSColor whiteColor] setFill];
            NSRectFill(NSMakeRect(0, 0, bw, bh));
            NSAffineTransform *xf = [NSAffineTransform transform];
            [xf translateXBy:0.0 yBy:bh];
            [xf scaleXBy:(CGFloat)bw / paper.width yBy:-(CGFloat)bh / paper.height];
            [xf concat];
            [source drawPrintPage:oneBased inRect:NSMakeRect(0, 0, paper.width, paper.height) settings:settings];
            [bctx flushGraphics];
            [NSGraphicsContext setCurrentContext:prevCtx];
            [prevCtx release];
            NSBitmapImageRep *gray = lmGrayscaleBitmapRep(off);
            [gray drawInRect:sheetRect];
        }
    } else {
        [NSGraphicsContext saveGraphicsState];
        [[NSColor whiteColor] setFill];
        NSRectFill(sheetRect);
        NSRectClip(sheetRect);
        NSAffineTransform *xf = [NSAffineTransform transform];
        [xf translateXBy:sheetRect.origin.x yBy:sheetRect.origin.y];
        [xf scaleXBy:sheetW / paper.width yBy:sheetH / paper.height];
        [xf concat];
        [source drawPrintPage:oneBased inRect:NSMakeRect(0, 0, paper.width, paper.height) settings:settings];
        [NSGraphicsContext restoreGraphicsState];
    }

    [[NSColor colorWithCalibratedRed:0.76 green:0.80 blue:0.86 alpha:1.0] setStroke];
    [NSBezierPath strokeRect:NSInsetRect(sheetRect, 0.5, 0.5)];
}

// ============================================================================
// Actions & Control Handlers
// ============================================================================

- (void)destinationChanged:(id)sender {
    NSInteger idx = [(NSPopUpButton *)sender indexOfSelectedItem];
    if (idx >= 0 && (NSUInteger)idx < [destinations count]) {
        LMPrintDestination *d = [destinations objectAtIndex:(NSUInteger)idx];
        [settings setDestinationID:[d identifier]];
        [[NSUserDefaults standardUserDefaults] setObject:[d identifier] forKey:@"LumenPrintLastDestination"];
    }
    [statusError release]; statusError = nil;
    [self recomputePaginationAndControls];
    [self resizeSubviewsWithOldSize:NSZeroSize];
}

- (void)pagesModeChanged:(id)sender {
    NSInteger seg = [(LMSegments *)sender selectedIndex];
    if (hasCurrentPageChoice) {
        [settings setPageMode:(seg == 1) ? LMPrintPagesCurrent : (seg == 2) ? LMPrintPagesRange : LMPrintPagesAll];
    } else {
        [settings setPageMode:(seg == 1) ? LMPrintPagesRange : LMPrintPagesAll];
    }
    if ([settings pageMode] == LMPrintPagesRange && ![[settings rangeString] length]) {
        NSString *defRange = (totalSourcePages > 1)
            ? [NSString stringWithFormat:@"1–%lu", (unsigned long)totalSourcePages]
            : @"1";
        [settings setRangeString:defRange];
        [rangeField setStringValue:defRange];
    }
    previewCursor = 0;
    [self recomputePaginationAndControls];
    [self resizeSubviewsWithOldSize:NSZeroSize];
    if ([settings pageMode] == LMPrintPagesRange) {
        [[self window] makeFirstResponder:rangeField];
        [rangeField selectText:self];
    }
}

- (void)decreaseCopies:(id)sender {
    (void)sender;
    [settings setCopies:[settings copies] - 1];
    [copiesField setStringValue:[NSString stringWithFormat:@"%ld", (long)[settings copies]]];
    [self recomputePaginationAndControls];
    [self resizeSubviewsWithOldSize:NSZeroSize];
}

- (void)increaseCopies:(id)sender {
    (void)sender;
    [settings setCopies:[settings copies] + 1];
    [copiesField setStringValue:[NSString stringWithFormat:@"%ld", (long)[settings copies]]];
    [self recomputePaginationAndControls];
    [self resizeSubviewsWithOldSize:NSZeroSize];
}

- (void)collateChanged:(id)sender {
    [settings setCollate:[(NSButton *)sender state] == NSOnState];
    [self recomputePaginationAndControls];
}

- (void)layoutChanged:(id)sender {
    [settings setLandscape:[(LMSegments *)sender selectedIndex] == 1];
    [self recomputePaginationAndControls];
}

- (void)toggleMoreOptions:(id)sender {
    (void)sender;
    moreExpanded = !moreExpanded;
    BOOL instant = LMReducedMotion() || ![[self window] isVisible];
    LMSpringTargetSpec(&moreChevron, moreExpanded ? 1.0 : 0.0, LMMotionNow(), LMSpringSpatialFast, instant);
    ((LMPrintMoreButton *)moreButton)->chevronProgress = moreChevron.value;
    if (moreChevron.end && !motionTimer) {
        motionTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60.0
                                                       target:self
                                                     selector:@selector(advanceMotion:)
                                                     userInfo:nil
                                                      repeats:YES];
    }
    [self recomputePaginationAndControls];
    [self resizeSubviewsWithOldSize:NSZeroSize];
}

- (void)paperChanged:(id)sender {
    NSInteger idx = [(NSPopUpButton *)sender indexOfSelectedItem];
    NSUInteger count = 0;
    const LMPaperSpec *papers = LMPaperPresets(&count);
    if (idx >= 0 && (NSUInteger)idx < count) {
        NSString *pid = [NSString stringWithUTF8String:papers[idx].identifier];
        [settings setPaperID:pid];
        [[NSUserDefaults standardUserDefaults] setObject:pid forKey:@"LumenPrintPaperID"];
    }
    [self recomputePaginationAndControls];
}

- (void)duplexChanged:(id)sender {
    NSInteger idx = [(NSPopUpButton *)sender indexOfSelectedItem];
    [settings setDuplex:(idx == 1) ? LMPrintDuplexLongEdge
                      : (idx == 2) ? LMPrintDuplexShortEdge
                      : LMPrintDuplexNone];
    [self recomputePaginationAndControls];
}

- (void)colorChanged:(id)sender {
    [settings setMonochrome:[(LMSegments *)sender selectedIndex] == 1];
    [self recomputePaginationAndControls];
}

- (void)scaleModeChanged:(id)sender {
    NSInteger idx = [(NSPopUpButton *)sender indexOfSelectedItem];
    [settings setScaleMode:(idx == 0) ? LMPrintScaleFit
                         : (idx == 2) ? LMPrintScaleCustom
                         : LMPrintScaleActual];
    [scaleField setStringValue:[NSString stringWithFormat:@"%ld%%", (long)[settings scalePercent]]];
    [self recomputePaginationAndControls];
    [self resizeSubviewsWithOldSize:NSZeroSize];
    if ([settings scaleMode] == LMPrintScaleCustom) {
        [[self window] makeFirstResponder:scaleField];
        [scaleField selectText:self];
    }
}

- (void)appOptionChanged:(id)sender {
    if (sender == appOptionCheck) {
        [settings setAppOptionIndex:[(NSButton *)sender state] == NSOnState ? 1 : 0];
    } else if (sender == appOptionChoice) {
        [settings setAppOptionIndex:[(NSPopUpButton *)sender indexOfSelectedItem]];
    }
    previewCursor = 0;
    [self recomputePaginationAndControls];
}

- (void)previousPreviewPage:(id)sender {
    (void)sender;
    if (previewCursor > 0) {
        previewCursor--;
        [self recomputePaginationAndControls];
    }
}

- (void)nextPreviewPage:(id)sender {
    (void)sender;
    if (previewCursor + 1 < [resolvedPages count]) {
        previewCursor++;
        [self recomputePaginationAndControls];
    }
}

- (void)openPrintersSettingsAction:(id)sender {
    (void)sender;
    LMOpenPrintersSettings();
}

- (void)controlTextDidChange:(NSNotification *)note {
    NSTextField *fld = [note object];
    if (fld == rangeField) {
        [settings setRangeString:[rangeField stringValue] ?: @""];
        previewCursor = 0;
        [self recomputePaginationAndControls];
        [self resizeSubviewsWithOldSize:NSZeroSize];
    } else if (fld == copiesField) {
        NSInteger val = [[copiesField stringValue] integerValue];
        if (val >= 1 && val <= 999) {
            [settings setCopies:val];
            [self recomputePaginationAndControls];
        }
    } else if (fld == scaleField) {
        NSString *digits = [[scaleField stringValue] stringByReplacingOccurrencesOfString:@"%" withString:@""];
        NSInteger val = [digits integerValue];
        if (val >= 25 && val <= 200) {
            [settings setScalePercent:val];
            [self recomputePaginationAndControls];
        }
    }
}

- (void)controlTextDidEndEditing:(NSNotification *)note {
    NSTextField *fld = [note object];
    if (fld == copiesField) {
        NSInteger val = [[copiesField stringValue] integerValue];
        if (val >= 1) [settings setCopies:val];
        [copiesField setStringValue:[NSString stringWithFormat:@"%ld", (long)[settings copies]]];
        [self recomputePaginationAndControls];
    } else if (fld == scaleField) {
        NSString *digits = [[scaleField stringValue] stringByReplacingOccurrencesOfString:@"%" withString:@""];
        NSInteger val = [digits integerValue];
        if (val > 0) [settings setScalePercent:val];
        [scaleField setStringValue:[NSString stringWithFormat:@"%ld%%", (long)[settings scalePercent]]];
        [self recomputePaginationAndControls];
    }
}

// ============================================================================
// Save as PDF, Spooling, Uncertain Ack Recovery & Lifecycle
// ============================================================================

- (BOOL)savePDFToPath:(NSString *)destPath error:(NSString **)errorOut {
    if (errorOut) *errorOut = nil;
    if (![destPath isAbsolutePath]) {
        if (errorOut) *errorOut = @"Choose a valid file destination.";
        return NO;
    }
    struct stat st;
    if (lstat([destPath fileSystemRepresentation], &st) == 0) {
        if (!S_ISREG(st.st_mode) || st.st_nlink > 1) {
            if (errorOut) *errorOut = @"Cannot overwrite a symbolic link or special file. Choose a new filename.";
            return NO;
        }
    }
    if ([rangeError length] || ![resolvedPages count]) {
        if (errorOut) *errorOut = rangeError ?: @"No pages selected.";
        return NO;
    }
    NSString *renderErr = nil;
    NSData *pdf = LMRenderPrintPDFData(source, resolvedPages, settings, &renderErr);
    if (![pdf length]) {
        if (errorOut) *errorOut = renderErr ?: @"Could not render PDF.";
        return NO;
    }

    NSString *dir = [destPath stringByDeletingLastPathComponent];
    NSString *tmpl = [dir stringByAppendingPathComponent:@".lumen-savepdf-XXXXXX"];
    char *tmpBuf = strdup([tmpl fileSystemRepresentation]);
    if (!tmpBuf) {
        if (errorOut) *errorOut = @"Could not stage PDF output.";
        return NO;
    }
    int fd = mkstemp(tmpBuf);
    if (fd < 0) {
        free(tmpBuf);
        if (errorOut) *errorOut = @"Could not write to the selected folder.";
        return NO;
    }
    fchmod(fd, 0644);
    const uint8_t *bytes = (const uint8_t *)[pdf bytes];
    NSUInteger rem = [pdf length], off = 0;
    BOOL ok = YES;
    while (off < rem) {
        ssize_t n = write(fd, bytes + off, rem - off);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { ok = NO; break; }
        off += (NSUInteger)n;
    }
    if (ok && fsync(fd) != 0) ok = NO;
    close(fd);

    if (!ok || rename(tmpBuf, [destPath fileSystemRepresentation]) != 0) {
        unlink(tmpBuf);
        free(tmpBuf);
        if (errorOut) *errorOut = @"Could not save PDF to the selected folder.";
        return NO;
    }
    free(tmpBuf);
    return YES;
}

static NSString *lmSuggestedPDFFilename(NSString *title) {
    NSString *clean = lmCleanPrintLine(title, @"Document");
    NSString *ext = [[clean pathExtension] lowercaseString];
    if ([ext length] > 0 && [ext length] <= 6) {
        clean = [clean stringByDeletingPathExtension];
    }
    NSMutableString *safe = [NSMutableString stringWithCapacity:[clean length]];
    for (NSUInteger i = 0; i < [clean length]; i++) {
        unichar c = [clean characterAtIndex:i];
        if (c == '/' || c == '\\' || c == ':' || c == '\0') [safe appendString:@"-"];
        else [safe appendFormat:@"%C", c];
    }
    NSString *stem = [safe stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (![stem length]) stem = @"Document";
    return [stem stringByAppendingPathExtension:@"pdf"];
}

- (void)submitPrint:(id)sender {
    (void)sender;
    if (dismissed || spooling) return;

    if (uncertainAck) {
        LMOpenPrintersSettings();
        [self finishWithOutcome:LMPrintOutcomeUncertain jobID:0 pdfPath:nil];
        return;
    }

    [[self window] makeFirstResponder:commitButton];
    if ([rangeError length] || ![resolvedPages count]) return;

    LMPrintDestination *dest = [self selectedDestination];
    if ([dest isPDF]) {
        NSString *directPath = nil;
        const char *autoSaveEnv = getenv("LUMEN_PRINT_SAVE_PDF_PATH");
        if (autoSaveEnv && *autoSaveEnv) {
            directPath = [NSString stringWithUTF8String:autoSaveEnv];
        } else {
            NSSavePanel *save = [NSSavePanel savePanel];
            [save setTitle:@"Save as PDF"];
            [save setRequiredFileType:@"pdf"];
            NSString *lastDir = [[NSUserDefaults standardUserDefaults] stringForKey:@"LumenPrintPDFDirectory"];
            NSString *suggested = lmSuggestedPDFFilename([source printJobTitle]);
            if ([save runModalForDirectory:([lastDir length] ? lastDir : nil) file:suggested] != NSOKButton) return;
            directPath = [save filename];
            if ([directPath length]) {
                if (![[[directPath pathExtension] lowercaseString] isEqualToString:@"pdf"]) {
                    directPath = [directPath stringByAppendingPathExtension:@"pdf"];
                }
                [[NSUserDefaults standardUserDefaults] setObject:[directPath stringByDeletingLastPathComponent]
                                                          forKey:@"LumenPrintPDFDirectory"];
            }
        }
        if (![directPath length]) return;

        NSString *err = nil;
        if (![self savePDFToPath:directPath error:&err]) {
            [statusError release];
            statusError = [(err ?: @"Could not save PDF.") copy];
            [self recomputePaginationAndControls];
            [self resizeSubviewsWithOldSize:NSZeroSize];
            LMAnnounce(self, statusError);
            return;
        }
        NSWindow *owner = [self window];
        [self finishWithOutcome:LMPrintOutcomeSavedPDF jobID:0 pdfPath:directPath];
        [LMPrintToast showInWindow:owner
                           message:[NSString stringWithFormat:@"Saved %@", [directPath lastPathComponent]]
                       actionTitle:nil
                            target:nil
                            action:NULL];
        return;
    }

    [self startSpoolSubmission];
}

- (void)resubmitAfterUncertain:(id)sender {
    (void)sender;
    if (dismissed || spooling) return;
    uncertainAck = NO;
    [statusError release];
    statusError = nil;
    [self recomputePaginationAndControls];
    [self resizeSubviewsWithOldSize:NSZeroSize];
    [self startSpoolSubmission];
}

- (void)startSpoolSubmission {
    NSString *renderErr = nil;
    LMPrintSettings *frozenSettings = [[settings copy] autorelease];
    NSData *pdf = LMRenderPrintPDFData(source, resolvedPages, frozenSettings, &renderErr);
    if (![pdf length]) {
        [statusError release];
        statusError = [(renderErr ?: @"Could not prepare pages for printing.") copy];
        [self recomputePaginationAndControls];
        [self resizeSubviewsWithOldSize:NSZeroSize];
        LMAnnounce(self, statusError);
        return;
    }

    LMPrintDestination *dest = [self selectedDestination];
    spooling = YES;
    [statusError release];
    statusError = nil;
    [busyIndicator setHidden:NO];
    [busyIndicator setWorkingDelayed:YES];
    [self recomputePaginationAndControls];
    [self resizeSubviewsWithOldSize:NSZeroSize];

    [spoolActivity finish];
    [spoolActivity release];
    spoolActivity = [[LMActivity begin:[NSString stringWithFormat:@"Printing %@", [source printJobTitle]]
                                 owner:self
                                  show:@selector(focusOwnerFromActivity:)
                                  stop:NULL] retain];
    [spoolActivity setStatusText:[NSString stringWithFormat:@"Sending to %@", [dest displayName]]];

    LMPrintSpoolTask *task = [[[LMPrintSpoolTask alloc] init] autorelease];
    task->pdfData = [pdf retain];
    task->jobTitle = [[source printJobTitle] copy];
    task->destination = [dest retain];
    task->settings = [frozenSettings retain];

    task->sheet = [self retain];
    [NSThread detachNewThreadSelector:@selector(run:) toTarget:task withObject:nil];
}

- (void)focusOwnerFromActivity:(id)sender {
    (void)sender;
    [[self window] makeKeyAndOrderFront:nil];
}

- (void)spoolFinished:(LMPrintSpoolTask *)task {
    spooling = NO;
    [busyIndicator setWorkingDelayed:NO];
    [busyIndicator setHidden:YES];
    [spoolActivity finish];
    [spoolActivity release];
    spoolActivity = nil;

    if (!dismissed) {
        if (task->outcome == LMPrintOutcomeQueued) {
            NSWindow *owner = [self window];
            NSString *printerName = [task->destination displayName];
            [self finishWithOutcome:LMPrintOutcomeQueued jobID:task->jobID pdfPath:nil];
            [LMPrintToast showInWindow:owner
                               message:[NSString stringWithFormat:@"Queued on %@", printerName]
                           actionTitle:@"Open Queue"
                                target:[LMPrintSheet class]
                                action:@selector(openQueueFromToast:)];
        } else if (task->outcome == LMPrintOutcomeUncertain) {
            uncertainAck = YES;
            [uncertainBody setStringValue:task->message ?:
                @"The print service stopped responding before confirming receipt. Check the print queue before printing another copy."];
            [self recomputePaginationAndControls];
            [self resizeSubviewsWithOldSize:NSZeroSize];
            [[self window] makeFirstResponder:commitButton];
            LMAnnounce(self, [uncertainHeading stringValue]);
        } else {
            [statusError release];
            statusError = [(task->message ?: @"Could not queue document.") copy];
            [self recomputePaginationAndControls];
            [self resizeSubviewsWithOldSize:NSZeroSize];
            LMAnnounce(self, statusError);
        }
    }
}

+ (void)openQueueFromToast:(id)sender {
    (void)sender;
    LMOpenPrintersSettings();
}

// ============================================================================
// Motion, Keyboard Focus Loop & Dismissal
// ============================================================================

- (NSArray *)focusableControls {
    if (uncertainAck) {
        return [NSArray arrayWithObjects:resubmitButton, cancelButton, commitButton, nil];
    }
    NSMutableArray *list = [NSMutableArray array];
    NSView *candidates[] = {
        destChoice,
        [pagesSegments selectedButton],
        rangeField,
        copiesMinusButton,
        copiesField,
        copiesPlusButton,
        collateCheck,
        [layoutSegments selectedButton],
        moreButton,
        paperChoice,
        duplexChoice,
        [colorSegments selectedButton],
        scaleChoice,
        scaleField,
        appOptionChoice,
        appOptionCheck,
        prevPageButton,
        nextPageButton,
        printersButton,
        cancelButton,
        commitButton
    };
    for (size_t i = 0; i < sizeof(candidates) / sizeof(candidates[0]); i++) {
        NSView *v = candidates[i];
        if (!v || [v isHiddenOrHasHiddenAncestor]) continue;
        if ([v isKindOfClass:[NSControl class]] && ![(NSControl *)v isEnabled]) continue;
        [list addObject:v];
    }
    return list;
}

- (void)updateKeyViewLoop {
    NSArray *list = [self focusableControls];
    NSUInteger n = [list count];
    for (NSUInteger i = 0; i < n; i++) {
        NSView *cur = [list objectAtIndex:i];
        NSView *nxt = [list objectAtIndex:(i + 1) % n];
        [cur setNextKeyView:nxt];
    }
}

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (dismissed || [event type] != NSKeyDown) return NO;
    NSWindow *owner = [self window];
    id first = [owner firstResponder];
    if ([first isKindOfClass:[LMChoiceMenu class]]) return NO;

    NSString *key = [event charactersIgnoringModifiers];
    if ([key isEqualToString:@"\033"]) {
        if (![event isARepeat] && !spooling) [self cancel:self];
        return YES;
    }
    if ([key isEqualToString:@"\r"] || [key isEqualToString:@"\n"] || [key isEqualToString:@"\003"]) {
        if ([first isKindOfClass:[NSText class]] && [(NSText *)first isFieldEditor]) {
            [owner makeFirstResponder:commitButton];
        }
        if (![event isARepeat] && [commitButton isEnabled] && !spooling) {
            [self submitPrint:self];
        }
        return YES;
    }
    if ([key isEqualToString:@"\t"] || [key isEqualToString:@"\031"]) {
        BOOL reverse = (([event modifierFlags] & NSShiftKeyMask) != 0) || [key isEqualToString:@"\031"];
        NSArray *list = [self focusableControls];
        if (![list count]) return YES;
        id activeControl = first;
        if ([first isKindOfClass:[NSText class]] && [(NSText *)first isFieldEditor]) {
            activeControl = [(NSText *)first delegate];
        }
        NSUInteger idx = [list indexOfObjectIdenticalTo:activeControl];
        NSUInteger nextIdx = (idx == NSNotFound)
            ? 0
            : (idx + (reverse ? [list count] - 1 : 1)) % [list count];
        NSView *nextView = [list objectAtIndex:nextIdx];
        [owner makeFirstResponder:nextView];
        if ([nextView isDescendantOf:controlsDoc]) {
            NSRect r = [controlsDoc convertRect:[nextView bounds] fromView:nextView];
            [controlsDoc scrollRectToVisible:NSInsetRect(r, 0, -8.0)];
        }
        return YES;
    }
    return NO;
}

- (void)keyDown:(NSEvent *)event {
    if ([self performKeyEquivalent:event]) return;
}

- (NSView *)hitTest:(NSPoint)point { return dismissed ? nil : [super hitTest:point]; }
- (void)mouseDown:(NSEvent *)event { (void)event; }
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }
- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)mouseMoved:(NSEvent *)event { (void)event; }

- (void)advanceMotion:(NSTimer *)sender {
    NSTimeInterval now = LMMotionNow();
    if (LMReducedMotion()) {
        LMSpringTargetSpec(&travel, travel.destination, now, travel.spec, YES);
        LMSpringTargetSpec(&scrim, scrim.destination, now, scrim.spec, YES);
        LMSpringTargetSpec(&moreChevron, moreChevron.destination, now, moreChevron.spec, YES);
    }
    BOOL running = LMSpringAdvance(&travel, now) |
                   LMSpringAdvance(&scrim, now) |
                   LMSpringAdvance(&moreChevron, now);
    ((LMPrintMoreButton *)moreButton)->chevronProgress = moreChevron.value;
    [moreButton setNeedsDisplay:YES];
    [panel setFrameOrigin:NSMakePoint(NSMinX([panel frame]), MIN(0.0, round((travel.value - 1.0) * LMSpace5)))];
    [self setNeedsDisplay:YES];
    if (!running) {
        [motionTimer invalidate];
        motionTimer = nil;
        if (dismissed) [self removeFromSuperview];
    }
    if (sender) [[self window] displayIfNeeded];
}

- (void)animatePresentation:(BOOL)show {
    [motionTimer invalidate];
    motionTimer = nil;
    NSTimeInterval now = LMMotionNow();
    BOOL instant = LMReducedMotion() || ![[self window] isVisible];
    if (show) {
        LMSpringTargetSpec(&travel, 1.0, now, LMSpringSpatialDefault, instant);
        LMSpringTargetSpec(&scrim, 1.0, now, LMSpringEffectsDefault, instant);
    } else {
        departFrom = MAX(0.01, scrim.value);
        if (!instant && scrim.value > 0) {
            NSRect rect = [panel visibleRect];
            NSBitmapImageRep *rep = NSIsEmptyRect(rect) ? nil : [panel bitmapImageRepForCachingDisplayInRect:rect];
            if (rep) {
                [panel cacheDisplayInRect:rect toBitmapImageRep:rep];
                departure = [[NSImage alloc] initWithSize:rect.size];
                [departure addRepresentation:rep];
                [panel setHidden:YES];
            }
        }
        LMSpringTargetSpec(&travel, 0.0, now, LMSpringEffectsFast, instant);
        LMSpringTargetSpec(&scrim, 0.0, now, LMSpringEffectsFast, instant);
    }
    if (travel.end || scrim.end || moreChevron.end) {
        motionTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60.0
                                                       target:self
                                                     selector:@selector(advanceMotion:)
                                                     userInfo:nil
                                                      repeats:YES];
    }
    [self advanceMotion:nil];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    BOOL dark = LMIsDark();
    CGFloat alpha = dark ? LMOpacityScrimDark : LMOpacityScrimLight;
    CGFloat fade = MIN(1.0, MAX(0.0, scrim.value));
    [[NSColor colorWithCalibratedWhite:0.0 alpha:fade * alpha] setFill];
    NSRectFillUsingOperation([self bounds], NSCompositeSourceOver);
    if (departure) {
        NSRect rect = [panel frame];
        rect.origin.y += NSHeight(rect) - [departure size].height;
        rect.size = [departure size];
        [departure drawInRect:rect
                     fromRect:NSZeroRect
                    operation:NSCompositeSourceOver
                     fraction:MIN(1.0, MAX(0.0, scrim.value / MAX(0.01, departFrom)))
               respectFlipped:YES
                        hints:nil];
    }
}

- (void)finishWithOutcome:(LMPrintOutcome)outcome jobID:(NSInteger)jid pdfPath:(NSString *)savedPath {
    [self finishWithOutcome:outcome jobID:jid pdfPath:savedPath closing:NO];
}

- (void)finishWithOutcome:(LMPrintOutcome)outcome
                    jobID:(NSInteger)jid
                  pdfPath:(NSString *)savedPath
                  closing:(BOOL)closing {
    if (dismissed || ![self superview]) return;
    [[self retain] autorelease];
    dismissed = YES;
    NSString *destName = [[[self selectedDestination] displayName] copy];

    [[NSNotificationCenter defaultCenter] removeObserver:self];
    NSWindow *owner = [self window];
    [owner setDefaultButtonCell:previousDefault];
    [previousDefault setKeyEquivalent:previousKey];

    if (!closing && previousFocus && [previousFocus window] == owner &&
        ![previousFocus isHiddenOrHasHiddenAncestor] && [owner makeFirstResponder:previousFocus]) {
        if (previousSelection.location != NSNotFound && [previousFocus isKindOfClass:[NSControl class]]) {
            NSText *ed = [(NSControl *)previousFocus currentEditor];
            if (NSMaxRange(previousSelection) <= [[ed string] length]) {
                [ed setSelectedRange:previousSelection];
            }
        }
    } else if (!closing) {
        [owner makeFirstResponder:nil];
    }

    if (closing) {
        [motionTimer invalidate];
        motionTimer = nil;
        [self removeFromSuperview];
    } else {
        [self animatePresentation:NO];
    }

    if ([sheetDelegate respondsToSelector:@selector(printSheetDidFinish:outcome:jobID:destination:pdfPath:)]) {
        [sheetDelegate printSheetDidFinish:self
                                   outcome:outcome
                                     jobID:jid
                               destination:destName
                                   pdfPath:savedPath];
    }
    [destName release];
}

- (void)ownerWillClose:(NSNotification *)note {
    (void)note;
    [self finishWithOutcome:LMPrintOutcomeCanceled jobID:0 pdfPath:nil closing:YES];
}

- (void)appearanceChanged:(NSNotification *)note {
    (void)note;
    [self applyPalette];
    [previewCanvas setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}

- (void)cancelOperation:(id)sender { [self cancel:sender]; }
- (void)cancel:(id)sender {
    (void)sender;
    if (spooling) return;
    [self finishWithOutcome:LMPrintOutcomeCanceled jobID:0 pdfPath:nil closing:NO];
}

- (NSString *)accessibilityRole { return NSAccessibilitySheetRole; }
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"Print %@", [source printJobTitle]];
}
- (NSString *)accessibilityHelp {
    return [self summaryString];
}

@end
