// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <Foundation/Foundation.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#import "LumenFormatsTable.h"

// The formats of the place: how this account writes a date, a time and a
// number, and its paper and units. Show and read every date, time and grouped
// number a person sees through these, so an app, the panel and the rest of the
// desktop agree. A date written for a machine (a file format, a protocol, a
// log, a sort key) is not a person's and stays as it is.
//
// One table decides: LumenFormatsTable.h, generated with the panel's copy
// (desktop/formats-locales.tsv) by desktop/formats.py. The locale is the one
// named by LC_ALL, then the one the person chose for their account in System
// Settings (Formats), then the category (LC_TIME, LC_NUMERIC, LC_PAPER,
// LC_MEASUREMENT), then LANG, as the session was given them, and the
// computer's when it was given none. No locale anywhere, the C locale and a
// name the table does not have are written the way the language is: the
// United States'. Nothing here asks the C library or ICU, so a locale need
// not be installed, and Foundation's own NSLocale is left alone.
//
// The 12 or 24 hour clock is the place's unless the person chose one in
// System Settings (Clock format), which this reads too.
//
// Both choices are small files in the account's settings folder, written by
// the shell (desktop/account_formats.py, desktop/clock_format.py). Each is
// read again when it changes, so the next thing an open app writes is in the
// new formats. The theme watches the same files, draws every window again
// and posts LMFormatsDidChangeNotification for an app that keeps what it wrote.
#define LMFormatsDidChangeNotification @"LMFormatsDidChangeNotification"

static inline const LMFormatsLocale *LMFormatsNamed(const char *name) {
    static const LMFormatsLocale unitedStates = {"en_US", 'M', '/', 12, 0, ".", ",", 3, 1, 1};
    char base[32];
    size_t length = name ? strcspn(name, ".@") : 0;
    if (!length || length >= sizeof base) return &unitedStates;
    memcpy(base, name, length);
    base[length] = '\0';
    size_t low = 0, high = sizeof LMFormatsLocales / sizeof *LMFormatsLocales;
    while (low < high) {
        size_t middle = (low + high) / 2;
        int order = strcmp(base, LMFormatsLocales[middle].name);
        if (!order) return &LMFormatsLocales[middle];
        if (order < 0) high = middle; else low = middle + 1;
    }
    return &unitedStates;
}

// The NAME=value lines of a file such as /etc/locale.conf: the LC_ variables, LANG and COUNTRY.
static inline NSDictionary *LMFormatsLines(NSString *file) {
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    NSCharacterSet *space = [NSCharacterSet whitespaceCharacterSet];
    NSCharacterSet *quotes = [NSCharacterSet characterSetWithCharactersInString:@"\"' \t"];
    NSString *text = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        NSRange equals = [line rangeOfString:@"="];
        if (equals.location == NSNotFound) continue;
        NSString *key = [[line substringToIndex:equals.location] stringByTrimmingCharactersInSet:space];
        NSString *value = [[line substringFromIndex:NSMaxRange(equals)] stringByTrimmingCharactersInSet:quotes];
        if (([key hasPrefix:@"LC_"] || [key isEqual:@"LANG"] || [key isEqual:@"COUNTRY"]) && [value length])
            [found setObject:value forKey:key];
    }
    return found;
}

// A session that was started with no locale at all is the computer's, as the
// panel has it: the same three names in /etc/locale.conf, read again at most
// every other second. LUMEN_LOCALE_FILE names another file, for tests.
static inline const LMFormatsLocale *LMFormatsOfComputer(const char *category) {
    static NSTimeInterval read;
    static NSDictionary *said;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (!read || now - read >= 2 || now < read) {
        read = now;
        const char *other = getenv("LUMEN_LOCALE_FILE");
        NSArray *files = other && *other ? [NSArray arrayWithObject:[NSString stringWithUTF8String:other]]
            : [NSArray arrayWithObjects:@"/etc/locale.conf", @"/etc/default/locale", nil];
        NSDictionary *found = nil;
        for (NSString *file in files) if ([(found = LMFormatsLines(file)) count]) break;
        [said release];
        said = [found copy];
    }
    NSString *name = [said objectForKey:@"LC_ALL"] ?: [said objectForKey:[NSString stringWithUTF8String:category]]
        ?: [said objectForKey:@"LANG"];
    return LMFormatsNamed([name UTF8String]);
}

// Where an account keeps a setting of the desktop's: file in its settings
// folder, or the path in the variable called named when a test sets one.
static inline void LMFormatsSettingsPath(char *path, size_t size, const char *named, const char *file) {
    const char *given = named ? getenv(named) : NULL, *config = getenv("XDG_CONFIG_HOME"), *home = getenv("HOME");
    if (given && *given) snprintf(path, size, "%s", given);
    else if (config && *config) snprintf(path, size, "%s/%s", config, file);
    else snprintf(path, size, "%s/.config/%s", home && *home ? home : [NSHomeDirectory() fileSystemRepresentation], file);
}
// Whether a file is another than when it was last asked about. One stat, so asking often is cheap.
typedef struct { long long seconds, nanoseconds, size, inode; } LMFormatsStamp;
static inline BOOL LMFormatsChanged(const char *path, LMFormatsStamp *seen) {
    struct stat now;
    LMFormatsStamp next = {0, 0, 0, 0};
    if (!stat(path, &now))
        next = (LMFormatsStamp){now.st_mtim.tv_sec, now.st_mtim.tv_nsec + 1, now.st_size, now.st_ino};
    if (next.seconds == seen->seconds && next.nanoseconds == seen->nanoseconds && next.size == seen->size
        && next.inode == seen->inode) return NO;
    *seen = next;
    return YES;
}

enum { LMFormatsTime, LMFormatsNumeric, LMFormatsPaper, LMFormatsMeasurement, LMFormatsCategories };
static inline int LMFormatsCategory(const char *category) {
    return !strcmp(category, "LC_TIME") ? LMFormatsTime : !strcmp(category, "LC_NUMERIC") ? LMFormatsNumeric
        : !strcmp(category, "LC_PAPER") ? LMFormatsPaper : LMFormatsMeasurement;
}
static inline NSString *LMFormatsCategoryName(int category) {
    return category == LMFormatsTime ? @"LC_TIME" : category == LMFormatsNumeric ? @"LC_NUMERIC"
        : category == LMFormatsPaper ? @"LC_PAPER" : @"LC_MEASUREMENT";
}

// What the person chose under Formats in System Settings: a locale for each
// category, or NULL while they leave it to the computer. LUMEN_FORMATS_FILE
// names another file, for tests.
static inline const LMFormatsLocale **LMFormatsOfAccount(void) {
    static LMFormatsStamp seen;
    static const LMFormatsLocale *chosen[LMFormatsCategories];
    char path[PATH_MAX];
    LMFormatsSettingsPath(path, sizeof path, "LUMEN_FORMATS_FILE", "lumenstep-formats.conf");
    if (LMFormatsChanged(path, &seen)) {
        NSDictionary *said = LMFormatsLines([NSString stringWithUTF8String:path]);
        for (int category = 0; category < LMFormatsCategories; category++) {
            NSString *name = [said objectForKey:LMFormatsCategoryName(category)];
            chosen[category] = name ? LMFormatsNamed([name UTF8String]) : NULL;
        }
    }
    return chosen;
}

// Another place's formats, to show what a choice would look like before it is
// made, as the Formats sheet of System Settings does. Until it is ended,
// everything this file writes is in the formats of those locale names.
static inline const LMFormatsLocale **LMFormatsShown(void) {
    static const LMFormatsLocale *shown[LMFormatsCategories];
    return shown;
}
static inline void LMFormatsPreview(NSString *time, NSString *numeric, NSString *paper, NSString *measurement) {
    const LMFormatsLocale **shown = LMFormatsShown();
    shown[LMFormatsTime] = LMFormatsNamed([time UTF8String]);
    shown[LMFormatsNumeric] = LMFormatsNamed([numeric UTF8String]);
    shown[LMFormatsPaper] = LMFormatsNamed([paper UTF8String]);
    shown[LMFormatsMeasurement] = LMFormatsNamed([measurement UTF8String]);
}
static inline void LMFormatsEndPreview(void) {
    memset(LMFormatsShown(), 0, LMFormatsCategories * sizeof(const LMFormatsLocale *));
}

// category is "LC_TIME", "LC_NUMERIC", "LC_PAPER" or "LC_MEASUREMENT".
static inline const LMFormatsLocale *LMFormatsFor(const char *category) {
    int which = LMFormatsCategory(category);
    const LMFormatsLocale *found = LMFormatsShown()[which];
    if (found) return found;
    const char *name = getenv("LC_ALL");
    if (name && *name) return LMFormatsNamed(name);
    // Before the session's own variables, so that an app that was open when the choice was made follows it.
    if ((found = LMFormatsOfAccount()[which])) return found;
    name = getenv(category);
    if (!name || !*name) name = getenv("LANG");
    return name && *name ? LMFormatsNamed(name) : LMFormatsOfComputer(category);
}

// 12 or 24 when the person chose a clock in System Settings, 0 when they left
// it to the place. The shell writes the choice (desktop/clock_format.py). It
// is read again when it changes, so an open app follows.
static inline int LMClockChoice(void) {
    static LMFormatsStamp seen;
    static int choice;
    char path[PATH_MAX];
    LMFormatsSettingsPath(path, sizeof path, NULL, "lumenstep-clock.json");
    if (!LMFormatsChanged(path, &seen)) return choice;
    choice = 0;
    NSData *data = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:path]];
    id saved = [data length] ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    id mode = [saved isKindOfClass:[NSDictionary class]] ? [saved objectForKey:@"clock_format"] : nil;
    if ([mode isEqual:@"12h"]) choice = 12;
    else if ([mode isEqual:@"24h"]) choice = 24;
    return choice;
}

static inline BOOL LMClock24(void) {
    int choice = LMClockChoice();
    return (choice ?: LMFormatsFor("LC_TIME")->hours) == 24;
}
// The day a week starts on: 0 for Sunday to 6 for Saturday.
static inline NSInteger LMWeekStart(void) { return LMFormatsFor("LC_TIME")->weekStart; }
// The column of a day in a week that starts where the place starts it. weekday is 0 for Sunday.
static inline NSInteger LMWeekColumn(NSInteger weekday) { return ((weekday - LMWeekStart()) % 7 + 7) % 7; }
static inline BOOL LMUnitsUS(void) { return LMFormatsFor("LC_MEASUREMENT")->us; }
static inline BOOL LMPaperLetter(void) { return LMFormatsFor("LC_PAPER")->letter; }

// An instant on the calendar of a zone. nil is the date's own zone when it
// carries one, and this computer's otherwise.
static inline NSCalendarDate *LMFormatsDay(NSDate *date, NSTimeZone *zone) {
    if (!date) return nil;
    if (!zone && [date isKindOfClass:[NSCalendarDate class]]) return (NSCalendarDate *)date;
    return [date dateWithCalendarFormat:nil timeZone:zone ?: [NSTimeZone localTimeZone]];
}

// 2:05 PM on a clock of 12 hours and 14:05 on one of 24, for the few places that
// show a clock other than the account's. A second of 0 to 59 is written too: 14:05:09.
static inline NSString *LMFormatClockOf(int hours, NSInteger hour, NSInteger minute, NSInteger second) {
    NSString *tail = second < 0 ? [NSString stringWithFormat:@":%02ld", (long)minute]
        : [NSString stringWithFormat:@":%02ld:%02ld", (long)minute, (long)second];
    if (hours == 24) return [NSString stringWithFormat:@"%02ld%@", (long)hour, tail];
    return [NSString stringWithFormat:@"%ld%@ %@", (long)(hour % 12 ?: 12), tail, hour < 12 ? @"AM" : @"PM"];
}
// 2:05 PM or 14:05 on the clock of the place.
static inline NSString *LMFormatClockSeconds(NSInteger hour, NSInteger minute, NSInteger second) {
    return LMFormatClockOf(LMClock24() ? 24 : 12, hour, minute, second);
}
static inline NSString *LMFormatClock(NSInteger hour, NSInteger minute) { return LMFormatClockSeconds(hour, minute, -1); }
static inline NSString *LMFormatTime(NSDate *date, NSTimeZone *zone, BOOL seconds) {
    NSCalendarDate *day = LMFormatsDay(date, zone);
    return day ? LMFormatClockSeconds([day hourOfDay], [day minuteOfHour], seconds ? [day secondOfMinute] : -1) : @"";
}
// An hour on its own, for the edge of a day's timetable: 2 PM or 14:00.
static inline NSString *LMFormatHour(NSInteger hour) {
    if (LMClock24()) return [NSString stringWithFormat:@"%02ld:00", (long)hour];
    return [NSString stringWithFormat:@"%ld %@", (long)(hour % 12 ?: 12), hour < 12 ? @"AM" : @"PM"];
}

// What a date in words holds beyond the day and the month.
enum {
    LMDateYear = 1,         // 25 Dec 2026, or Dec 25, 2026
    LMDateWeekday = 2,      // Fri 25 Dec, or Fri, Dec 25
    LMDateLong = 4,         // 25 December, or December 25: the names in full
};

// A date in words, in the order the place writes one. A place that puts the
// year first keeps the month before the day, as the panel does.
static inline NSString *LMFormatDate(NSDate *date, NSTimeZone *zone, unsigned parts) {
    NSCalendarDate *day = LMFormatsDay(date, zone);
    if (!day) return @"";
    BOOL full = (parts & LMDateLong) != 0;
    NSString *month = [day descriptionWithCalendarFormat:full ? @"%B" : @"%b"];
    NSString *name = parts & LMDateWeekday ? [day descriptionWithCalendarFormat:full ? @"%A" : @"%a"] : nil;
    NSString *text;
    if (LMFormatsFor("LC_TIME")->order == 'D') {
        text = [NSString stringWithFormat:@"%ld %@", (long)[day dayOfMonth], month];
        if (parts & LMDateYear) text = [text stringByAppendingFormat:@" %ld", (long)[day yearOfCommonEra]];
        return name ? [NSString stringWithFormat:full ? @"%@, %@" : @"%@ %@", name, text] : text;
    }
    text = [NSString stringWithFormat:@"%@ %ld", month, (long)[day dayOfMonth]];
    if (parts & LMDateYear) text = [text stringByAppendingFormat:@", %ld", (long)[day yearOfCommonEra]];
    return name ? [NSString stringWithFormat:@"%@, %@", name, text] : text;
}

// A date in figures: 25/12/2026, 12/25/2026 or 2026-12-25. The year is
// always written in full, so no place's date can be read as another's.
static inline NSString *LMFormatFigures(NSInteger year, NSInteger month, NSInteger day) {
    const LMFormatsLocale *place = LMFormatsFor("LC_TIME");
    char mark = place->separator;
    if (place->order == 'Y') return [NSString stringWithFormat:@"%04ld%c%02ld%c%02ld", (long)year, mark, (long)month, mark, (long)day];
    long first = place->order == 'D' ? day : month, second = place->order == 'D' ? month : day;
    return [NSString stringWithFormat:@"%02ld%c%02ld%c%04ld", first, mark, second, mark, (long)year];
}
static inline NSString *LMFormatDateFigures(NSDate *date, NSTimeZone *zone) {
    NSCalendarDate *day = LMFormatsDay(date, zone);
    return day ? LMFormatFigures([day yearOfCommonEra], [day monthOfYear], [day dayOfMonth]) : @"";
}

// A date and a time together: 25 Dec 2026, 14:05. Pass LMDateFigures in
// parts for 25/12/2026, 14:05, and LMDateSeconds for the seconds.
enum { LMDateFigures = 8, LMDateSeconds = 16 };
static inline NSString *LMFormatDateTime(NSDate *date, NSTimeZone *zone, unsigned parts) {
    NSCalendarDate *day = LMFormatsDay(date, zone);
    if (!day) return @"";
    return [NSString stringWithFormat:@"%@, %@",
        parts & LMDateFigures ? LMFormatDateFigures(day, nil) : LMFormatDate(day, nil, parts & 7),
        LMFormatTime(day, nil, (parts & LMDateSeconds) != 0)];
}

// 1,234,567, or 12,34,567 where digits are grouped that way.
static inline NSString *LMFormatInteger(long long value) {
    const LMFormatsLocale *place = LMFormatsFor("LC_NUMERIC");
    NSString *digits = [NSString stringWithFormat:@"%llu", value < 0 ? -(unsigned long long)value : (unsigned long long)value];
    NSString *mark = [NSString stringWithUTF8String:place->thousands];
    NSMutableString *text = [NSMutableString string];
    NSInteger left = [digits length], size = 3;
    while (left > size && [mark length]) {
        [text insertString:[digits substringWithRange:NSMakeRange(left - size, size)] atIndex:0];
        [text insertString:mark atIndex:0];
        left -= size;
        size = place->group == 2 ? 2 : 3;
    }
    [text insertString:[digits substringToIndex:left] atIndex:0];
    if (value < 0) [text insertString:@"-" atIndex:0];
    return text;
}
// 1,234.50 with places digits after the decimal mark of the place.
static inline NSString *LMFormatNumber(double value, int places) {
    if (places <= 0) return LMFormatInteger(llround(value));
    NSString *plain = [NSString stringWithFormat:@"%.*f", places, value < 0 ? -value : value];
    NSRange point = [plain rangeOfString:@"."];
    if (point.location == NSNotFound) return plain;      // not a number
    NSString *whole = LMFormatInteger([[plain substringToIndex:point.location] longLongValue]);
    BOOL negative = value < 0 && [plain rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"123456789"]].location != NSNotFound;
    return [NSString stringWithFormat:@"%@%@%s%@", negative ? @"-" : @"", whole, LMFormatsFor("LC_NUMERIC")->decimal,
        [plain substringFromIndex:point.location + 1]];
}

// Reading what a person typed. Each takes what the matching LMFormat… writes,
// and the forms no place can mistake: 2026-12-25, 25 Dec 2026, Dec 25, 2026.

// The parts of a typed date. Figures are read in the order of the place, with
// /, - or . between them, a year of two digits as this century's and a first
// part of four digits as the year. NO when it is no date at all. Whether the
// day exists in that month is the caller's to check (LMCivilDay does).
static inline BOOL LMParseDateParts(NSString *typed, NSInteger *year, NSInteger *month, NSInteger *day) {
    static NSString *const months[] = {@"january", @"february", @"march", @"april", @"may", @"june", @"july",
        @"august", @"september", @"october", @"november", @"december"};
    static NSString *const days[] = {@"sunday", @"monday", @"tuesday", @"wednesday", @"thursday", @"friday", @"saturday"};
    NSInteger figures[3], digits[3], count = 0, named = 0;
    NSScanner *scanner = [NSScanner scannerWithString:[typed ?: @"" lowercaseString]];
    [scanner setCharactersToBeSkipped:nil];
    NSCharacterSet *numerals = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"];
    NSCharacterSet *letters = [NSCharacterSet letterCharacterSet];
    NSCharacterSet *between = [NSCharacterSet characterSetWithCharactersInString:@" ,./-\u00a0"];
    while (![scanner isAtEnd]) {
        NSString *word = nil;
        if ([scanner scanCharactersFromSet:between intoString:NULL]) continue;
        if ([scanner scanCharactersFromSet:numerals intoString:&word]) {
            if (count == 3 || [word length] > 4) return NO;
            digits[count] = [word length];
            figures[count++] = [word integerValue];
        } else if ([scanner scanCharactersFromSet:letters intoString:&word] && [word length] >= 3) {
            // Dec or December. The name of a day says nothing the figures do not.
            NSInteger month = 0, weekday = 0;
            for (NSInteger i = 0; i < 12; i++) if ([months[i] hasPrefix:word]) month = i + 1;
            for (NSInteger i = 0; i < 7; i++) if ([days[i] hasPrefix:word]) weekday = i + 1;
            if (month) { if (named) return NO; named = month; }
            else if (!weekday) return NO;
        } else return NO;
    }
    NSInteger y, m, d;
    if (named) {
        if (count != 2) return NO;
        BOOL yearFirst = digits[0] > 2 || figures[0] > 31;
        y = figures[yearFirst ? 0 : 1], d = figures[yearFirst ? 1 : 0], m = named;
        if (digits[yearFirst ? 0 : 1] <= 2) y += 2000;
    } else {
        if (count != 3) return NO;
        char order = LMFormatsFor("LC_TIME")->order;
        int at = digits[0] == 4 ? 0 : order == 'Y' ? 0 : 2;
        y = figures[at];
        if (digits[at] <= 2) y += 2000;
        else if (digits[at] == 3) return NO;
        if (at == 0) m = figures[1], d = figures[2];
        else if (order == 'M') m = figures[0], d = figures[1];
        else d = figures[0], m = figures[1];
    }
    if (m < 1 || m > 12 || d < 1 || d > 31 || y < 1 || y > 9999) return NO;
    if (year) *year = y;
    if (month) *month = m;
    if (day) *day = d;
    return YES;
}

// The hour and minute of a typed time: 14:05, 2:05 PM, 2.05pm, 2 pm, 1405.
// A time with no AM or PM is read on the 24-hour clock, wherever the place.
static inline BOOL LMParseClock(NSString *typed, NSInteger *hour, NSInteger *minute) {
    NSString *text = [[typed ?: @"" lowercaseString] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    int half = 0;       // 1 before noon, 2 after
    for (NSString *mark in [NSArray arrayWithObjects:@"a.m.", @"p.m.", @"am", @"pm", @"a", @"p", nil]) {
        if (![text hasSuffix:mark]) continue;
        half = [mark hasPrefix:@"a"] ? 1 : 2;
        text = [[text substringToIndex:[text length] - [mark length]]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        break;
    }
    NSScanner *scanner = [NSScanner scannerWithString:text];
    [scanner setCharactersToBeSkipped:nil];
    NSCharacterSet *numerals = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"];
    NSString *first = nil, *second = nil;
    if (![scanner scanCharactersFromSet:numerals intoString:&first]) return NO;
    NSInteger h, m = 0;
    if ([scanner isAtEnd]) {
        if ([first length] <= 2) h = [first integerValue];
        else if ([first length] <= 4) h = [first integerValue] / 100, m = [first integerValue] % 100;
        else return NO;
    } else {
        if ([first length] > 2 || !([scanner scanString:@":" intoString:NULL] || [scanner scanString:@"." intoString:NULL])
            || ![scanner scanCharactersFromSet:numerals intoString:&second] || [second length] != 2 || ![scanner isAtEnd]) return NO;
        h = [first integerValue], m = [second integerValue];
    }
    if (half) {
        if (h < 1 || h > 12) return NO;
        h = h % 12 + (half == 2 ? 12 : 0);
    }
    if (h > 23 || m > 59) return NO;
    if (hour) *hour = h;
    if (minute) *minute = m;
    return YES;
}

// A typed number: 1,234.5 as LMFormatNumber writes it, with or without the
// thousands marks. NO for anything else, such as the other place's 1.234,5
// where that could be read two ways.
static inline BOOL LMParseNumber(NSString *typed, double *value) {
    const LMFormatsLocale *place = LMFormatsFor("LC_NUMERIC");
    NSString *text = [typed ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *decimal = [NSString stringWithUTF8String:place->decimal], *mark = [NSString stringWithUTF8String:place->thousands];
    BOOL negative = [text hasPrefix:@"-"] || [text hasPrefix:@"\u2212"];
    if (negative || [text hasPrefix:@"+"]) text = [text substringFromIndex:1];
    NSArray *halves = [text componentsSeparatedByString:decimal];
    if ([halves count] > 2 || ![text length]) return NO;
    NSString *whole = [halves objectAtIndex:0], *part = [halves count] == 2 ? [halves objectAtIndex:1] : @"";
    if ([mark length]) {
        // Marks only where they belong: between groups, each of the size the place writes.
        NSArray *groups = [whole componentsSeparatedByString:mark];
        for (NSUInteger i = 0; i < [groups count] && [groups count] > 1; i++) {
            NSUInteger length = [[groups objectAtIndex:i] length], last = [groups count] - 1;
            NSUInteger size = i == last ? 3 : place->group == 2 ? 2 : 3;
            if (i == 0 ? (length < 1 || length > size) : length != size) return NO;
        }
        whole = [groups componentsJoinedByString:@""];
    }
    NSCharacterSet *other = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet];
    if ([whole rangeOfCharacterFromSet:other].location != NSNotFound || [part rangeOfCharacterFromSet:other].location != NSNotFound
        || !([whole length] + [part length])) return NO;
    double result = 0, scale = 1;
    for (NSUInteger i = 0; i < [whole length]; i++) result = result * 10 + ([whole characterAtIndex:i] - '0');
    for (NSUInteger i = 0; i < [part length]; i++) result += ([part characterAtIndex:i] - '0') * (scale /= 10);
    if (value) *value = negative ? -result : result;
    return YES;
}
