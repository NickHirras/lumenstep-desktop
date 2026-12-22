// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMAgendaStore.h"
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *const kLMCalendarHiddenKey = @"LumenCalendarHidden";
static NSString *const kLMStoreChangedNotification = @"SADataDidChangedInStoreManager";
static NSString *const kLMStoreStatusNotification = @"SAStatusChangedForStore";
static NSString *const kLMReminderNotification = @"SAEventReminderWillRun";

static NSCalendarDate *lmCalMidnight(NSCalendarDate *day) {
    if (!day) return nil;
    return [NSCalendarDate dateWithYear:[day yearOfCommonEra]
                                  month:[day monthOfYear]
                                    day:[day dayOfMonth]
                                   hour:0 minute:0 second:0
                               timeZone:[NSTimeZone localTimeZone]];
}

static NSCalendarDate *lmCalAtDate(NSCalendarDate *day, NSInteger number, NSInteger hour, NSInteger minute) {
    return [NSCalendarDate dateWithYear:[day yearOfCommonEra]
                                  month:[day monthOfYear]
                                    day:number
                                   hour:hour minute:minute second:0
                               timeZone:[NSTimeZone localTimeZone]];
}

static NSInteger lmCalDaysInMonth(NSInteger year, NSInteger month) {
    static const NSInteger days[] = {0, 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    if (month < 1 || month > 12) return 30;
    if (month == 2) {
        BOOL leap = ((year % 4 == 0) && (year % 100 != 0)) || (year % 400 == 0);
        return leap ? 29 : 28;
    }
    return days[month];
}

// ---- Bounded iCalendar (RFC 5545) helpers ----

static NSString *icsReadFileBounded(NSString *path) {
    if (![path isAbsolutePath]) return nil;
    static const size_t kMaxICSSize = 16U * 1024U * 1024U;
    int fd = open([path fileSystemRepresentation], O_RDONLY | O_CLOEXEC);
    if (fd < 0) return nil;
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 || (size_t)st.st_size > kMaxICSSize) {
        close(fd);
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithCapacity:(NSUInteger)st.st_size];
    char buf[32768];
    for (;;) {
        ssize_t n = read(fd, buf, sizeof(buf));
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) { close(fd); return nil; }
        if (n == 0) break;
        if ([data length] + (NSUInteger)n > kMaxICSSize) { close(fd); return nil; }
        [data appendBytes:buf length:(NSUInteger)n];
    }
    close(fd);
    if (![data length]) return nil;
    NSString *text = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    if (!text) text = [[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] autorelease];
    return text;
}

static NSString *icsUnescapeText(NSString *text) {
    if (![text length]) return @"";
    NSMutableString *out = [NSMutableString stringWithCapacity:[text length]];
    NSUInteger len = [text length];
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = [text characterAtIndex:i];
        if (c == '\\' && i + 1 < len) {
            unichar next = [text characterAtIndex:++i];
            if (next == 'n' || next == 'N') [out appendString:@"\n"];
            else [out appendString:[NSString stringWithCharacters:&next length:1]];
        } else {
            [out appendString:[NSString stringWithCharacters:&c length:1]];
        }
    }
    return out;
}

static NSString *icsEscapeText(NSString *text) {
    if (![text length]) return @"";
    NSMutableString *out = [NSMutableString stringWithCapacity:[text length]];
    NSUInteger len = [text length];
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = [text characterAtIndex:i];
        if (c == '\r') {
            if (i + 1 < len && [text characterAtIndex:i + 1] == '\n') i++;
            [out appendString:@"\\n"];
        } else if (c == '\n') {
            [out appendString:@"\\n"];
        } else if (c == '\\' || c == ';' || c == ',') {
            [out appendFormat:@"\\%C", c];
        } else {
            [out appendString:[NSString stringWithCharacters:&c length:1]];
        }
    }
    return out;
}

static NSArray *icsUnfoldLines(NSString *content) {
    NSString *norm = [[content stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
        stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSMutableString *unfolded = [NSMutableString stringWithCapacity:[norm length]];
    NSUInteger len = [norm length];
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = [norm characterAtIndex:i];
        if (c == '\n' && i + 1 < len) {
            unichar next = [norm characterAtIndex:i + 1];
            if (next == ' ' || next == '\t') { i++; continue; }
        }
        [unfolded appendString:[NSString stringWithCharacters:&c length:1]];
    }
    return [unfolded componentsSeparatedByString:@"\n"];
}

static BOOL icsParseDigits(NSString *s, NSUInteger loc, NSUInteger count, NSInteger *out) {
    if (loc + count > [s length]) return NO;
    NSInteger val = 0;
    for (NSUInteger i = 0; i < count; i++) {
        unichar c = [s characterAtIndex:loc + i];
        if (c < '0' || c > '9') return NO;
        val = val * 10 + (c - '0');
    }
    if (out) *out = val;
    return YES;
}

static NSCalendarDate *icsParseDateTime(NSString *rawVal, NSDictionary *params, BOOL *outAllDay) {
    NSString *val = [rawVal stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([val length] < 8) return nil;
    NSString *valueParam = [params objectForKey:@"VALUE"];
    BOOL dateOnly = (valueParam && [valueParam caseInsensitiveCompare:@"DATE"] == NSOrderedSame) || ([val length] == 8);
    NSInteger y = 0, mo = 0, d = 0;
    if (!icsParseDigits(val, 0, 4, &y) || !icsParseDigits(val, 4, 2, &mo) || !icsParseDigits(val, 6, 2, &d)) return nil;
    if (y < 1900 || y > 2200 || mo < 1 || mo > 12 || d < 1 || d > 31) return nil;
    if (dateOnly) {
        NSCalendarDate *dt = [NSCalendarDate dateWithYear:y month:mo day:d hour:0 minute:0 second:0
                                                 timeZone:[NSTimeZone localTimeZone]];
        if (!dt || [dt yearOfCommonEra] != y || [dt monthOfYear] != mo || [dt dayOfMonth] != d) return nil;
        if (outAllDay) *outAllDay = YES;
        return dt;
    }
    if ([val length] < 13) return nil;
    unichar sep = [val characterAtIndex:8];
    if (sep != 'T' && sep != 't') return nil;
    NSInteger h = 0, mi = 0, sec = 0;
    if (!icsParseDigits(val, 9, 2, &h) || !icsParseDigits(val, 11, 2, &mi)) return nil;
    if ([val length] >= 15) {
        unichar c13 = [val characterAtIndex:13];
        if (c13 >= '0' && c13 <= '9') {
            if (!icsParseDigits(val, 13, 2, &sec)) return nil;
        }
    }
    if (h < 0 || h > 23 || mi < 0 || mi > 59 || sec < 0 || sec > 60) return nil;
    if (sec == 60) sec = 59;
    BOOL isUTC = [val hasSuffix:@"Z"] || [val hasSuffix:@"z"];
    NSTimeZone *tz = nil;
    if (isUTC) {
        tz = [NSTimeZone timeZoneForSecondsFromGMT:0];
    } else {
        NSString *tzid = [params objectForKey:@"TZID"];
        if ([tzid length]) tz = [NSTimeZone timeZoneWithName:tzid];
    }
    if (!tz) tz = [NSTimeZone localTimeZone];
    NSCalendarDate *dt = [NSCalendarDate dateWithYear:y month:mo day:d hour:h minute:mi second:sec timeZone:tz];
    if (!dt || [dt yearOfCommonEra] != y || [dt monthOfYear] != mo || [dt dayOfMonth] != d) return nil;
    NSCalendarDate *local = [[[NSCalendarDate alloc] initWithTimeIntervalSinceReferenceDate:[dt timeIntervalSinceReferenceDate]] autorelease];
    [local setTimeZone:[NSTimeZone localTimeZone]];
    if (outAllDay) *outAllDay = NO;
    return local;
}

static BOOL icsParseSignedDurationSeconds(NSString *rawVal, double *outSeconds) {
    NSString *s = [[rawVal stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] uppercaseString];
    if (![s length]) return NO;
    double sign = 1.0;
    NSUInteger i = 0;
    if ([s characterAtIndex:0] == '-') { sign = -1.0; i = 1; }
    else if ([s characterAtIndex:0] == '+') { i = 1; }
    if (i >= [s length] || [s characterAtIndex:i] != 'P') return NO;
    i++;
    double total = 0;
    BOOL hasUnit = NO;
    while (i < [s length]) {
        unichar c = [s characterAtIndex:i];
        if (c == 'T') { i++; continue; }
        if (c < '0' || c > '9') return NO;
        long long num = 0;
        while (i < [s length]) {
            unichar d = [s characterAtIndex:i];
            if (d < '0' || d > '9') break;
            if (num < 10000000) num = num * 10 + (d - '0');
            i++;
        }
        if (i >= [s length]) return NO;
        unichar unit = [s characterAtIndex:i++];
        hasUnit = YES;
        if (unit == 'W') total += (double)num * 7.0 * 86400.0;
        else if (unit == 'D') total += (double)num * 86400.0;
        else if (unit == 'H') total += (double)num * 3600.0;
        else if (unit == 'M') total += (double)num * 60.0;
        else if (unit == 'S') total += (double)num;
        else return NO;
    }
    if (!hasUnit) return NO;
    if (outSeconds) *outSeconds = sign * total;
    return YES;
}

static int icsParseDurationMinutes(NSString *rawVal) {
    NSString *s = [[rawVal stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] uppercaseString];
    if (![s length] || [s hasPrefix:@"-"]) return 0;
    double secs = 0;
    if (!icsParseSignedDurationSeconds(s, &secs) || secs <= 0) return 0;
    long long mins = (long long)((secs + 59.0) / 60.0);
    if (mins > 3660LL * 1440LL) mins = 3660LL * 1440LL;
    return (int)mins;
}

static NSString *icsFormatDurationMinutes(int minutes, BOOL allDay) {
    if (allDay) {
        int days = MAX(1, minutes / 1440);
        return [NSString stringWithFormat:@"P%dD", days];
    }
    int mins = MAX(1, minutes);
    if (mins % 1440 == 0) return [NSString stringWithFormat:@"P%dD", mins / 1440];
    return [NSString stringWithFormat:@"PT%dM", mins];
}

static NSString *icsFormatTriggerSeconds(double seconds) {
    long long total = llround(seconds);
    if (total == 0) return @"PT0S";
    NSString *prefix = (total < 0) ? @"-P" : @"P";
    long long absSecs = llabs(total);
    if (absSecs % 86400 == 0) return [NSString stringWithFormat:@"%@%lldD", prefix, absSecs / 86400];
    if (absSecs % 60 == 0) return [NSString stringWithFormat:@"%@T%lldM", prefix, absSecs / 60];
    return [NSString stringWithFormat:@"%@T%lldS", prefix, absSecs];
}

static void icsSplitPropertyLine(NSString *line, NSString **outProp, NSDictionary **outParams, NSString **outRawVal) {
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSUInteger colon = NSNotFound;
    BOOL inQuotes = NO;
    for (NSUInteger i = 0; i < [line length]; i++) {
        unichar c = [line characterAtIndex:i];
        if (c == '"') inQuotes = !inQuotes;
        else if (c == ':' && !inQuotes) { colon = i; break; }
    }
    if (colon == NSNotFound) {
        if (outProp) *outProp = nil;
        return;
    }
    NSString *left = [line substringToIndex:colon];
    NSString *rawVal = [line substringFromIndex:colon + 1];

    NSMutableArray *parts = [NSMutableArray array];
    NSUInteger start = 0;
    inQuotes = NO;
    for (NSUInteger i = 0; i < [left length]; i++) {
        unichar c = [left characterAtIndex:i];
        if (c == '"') inQuotes = !inQuotes;
        else if (c == ';' && !inQuotes) {
            [parts addObject:[left substringWithRange:NSMakeRange(start, i - start)]];
            start = i + 1;
        }
    }
    [parts addObject:[left substringFromIndex:start]];
    if (![parts count]) {
        if (outProp) *outProp = nil;
        return;
    }
    NSString *propName = [[[parts objectAtIndex:0] stringByTrimmingCharactersInSet:ws] uppercaseString];
    NSMutableDictionary *params = [NSMutableDictionary dictionary];
    for (NSUInteger p = 1; p < [parts count]; p++) {
        NSString *seg = [parts objectAtIndex:p];
        NSRange eq = [seg rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *pk = [[[seg substringToIndex:eq.location] stringByTrimmingCharactersInSet:ws] uppercaseString];
        NSString *pv = [[seg substringFromIndex:eq.location + 1] stringByTrimmingCharactersInSet:ws];
        if ([pv length] >= 2 && [pv hasPrefix:@"\""] && [pv hasSuffix:@"\""])
            pv = [pv substringWithRange:NSMakeRange(1, [pv length] - 2)];
        if ([pk length]) [params setObject:pv forKey:pk];
    }
    if (outProp) *outProp = propName;
    if (outParams) *outParams = params;
    if (outRawVal) *outRawVal = rawVal;
}

static NSArray *icsParseEventsWithOptions(NSString *content, BOOL includeAlarms) {
    if (![content length]) return [NSArray array];
    NSArray *lines = icsUnfoldLines(content);
    NSMutableArray *events = [NSMutableArray array];
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    BOOL inEvent = NO;
    BOOL inAlarm = NO;
    int nested = 0;
    NSString *uid = nil, *summary = nil, *location = nil, *desc = nil, *rruleStr = nil;
    NSCalendarDate *dtStart = nil, *dtEnd = nil;
    BOOL startAllDay = NO, endAllDay = NO;
    int durationMins = 0;
    NSMutableArray *alarms = nil;

    BOOL alarmHasTrigger = NO, alarmIsAbsolute = NO;
    double alarmRelSecs = 0.0;
    NSCalendarDate *alarmAbsDate = nil;
    NSString *alarmAction = nil, *alarmSummary = nil;

    for (NSString *line in lines) {
        if (![line length]) continue;
        NSString *trimmed = [line stringByTrimmingCharactersInSet:ws];
        if (![trimmed length]) continue;
        NSString *upper = [trimmed uppercaseString];
        if (!inEvent) {
            if ([upper isEqualToString:@"BEGIN:VEVENT"]) {
                inEvent = YES;
                inAlarm = NO;
                nested = 0;
                uid = nil; summary = nil; location = nil; desc = nil; rruleStr = nil;
                dtStart = nil; dtEnd = nil; startAllDay = NO; endAllDay = NO; durationMins = 0;
                alarms = includeAlarms ? [NSMutableArray array] : nil;
            }
            continue;
        }
        if ([upper hasPrefix:@"BEGIN:"]) {
            if (includeAlarms && nested == 0 && [upper isEqualToString:@"BEGIN:VALARM"]) {
                inAlarm = YES;
                alarmHasTrigger = NO; alarmIsAbsolute = NO; alarmRelSecs = 0.0;
                alarmAbsDate = nil; alarmAction = @"DISPLAY"; alarmSummary = nil;
            }
            nested++;
            continue;
        }
        if ([upper isEqualToString:@"END:VEVENT"] && nested == 0) {
            if (dtStart) {
                int minutes = 0;
                if (startAllDay) {
                    if (dtEnd) {
                        NSInteger days = [dtEnd dayOfCommonEra] - [dtStart dayOfCommonEra];
                        minutes = (int)MAX(1, MIN(days, 3660)) * 1440;
                    } else if (durationMins >= 1440) {
                        minutes = durationMins;
                    } else {
                        minutes = 1440;
                    }
                } else {
                    if (dtEnd) {
                        double diff = [dtEnd timeIntervalSinceReferenceDate] - [dtStart timeIntervalSinceReferenceDate];
                        if (diff > 0) minutes = (int)MIN(3660.0 * 1440.0, MAX(1.0, round(diff / 60.0)));
                    }
                    if (minutes <= 0 && durationMins > 0) minutes = durationMins;
                    if (minutes <= 0) minutes = 60;
                }
                NSString *cleanSummary = [summary length] ? summary : @"Untitled Event";
                NSMutableDictionary *ev = [NSMutableDictionary dictionaryWithObjectsAndKeys:
                    cleanSummary, @"summary",
                    dtStart, @"start",
                    [NSNumber numberWithBool:startAllDay], @"allDay",
                    [NSNumber numberWithInt:minutes], @"minutes",
                    nil];
                if ([uid length]) [ev setObject:uid forKey:@"uid"];
                if ([location length]) [ev setObject:location forKey:@"location"];
                if ([desc length]) [ev setObject:desc forKey:@"description"];
                if ([rruleStr length]) [ev setObject:rruleStr forKey:@"rrule"];
                if (includeAlarms && [alarms count]) [ev setObject:alarms forKey:@"alarms"];
                [events addObject:ev];
            }
            inEvent = NO;
            inAlarm = NO;
            continue;
        }
        if ([upper hasPrefix:@"END:"]) {
            if (nested > 0) {
                if (inAlarm && nested == 1 && [upper isEqualToString:@"END:VALARM"]) {
                    if (includeAlarms && alarmHasTrigger) {
                        LMCalAlarm *alarm = [LMCalAlarm alarm];
                        if (alarmIsAbsolute && alarmAbsDate) {
                            [alarm setAbsoluteTrigger:[LMCalDate dateWithCalendarDate:alarmAbsDate withTime:YES]];
                        } else {
                            [alarm setRelativeTrigger:alarmRelSecs];
                        }
                        if ([alarmAction length]) [alarm setAction:alarmAction];
                        if ([alarmSummary length]) [alarm setSummary:alarmSummary];
                        [alarms addObject:alarm];
                    }
                    inAlarm = NO;
                }
                nested--;
            }
            continue;
        }
        if (nested > 0 && !inAlarm) continue;

        NSString *propName = nil, *rawVal = nil;
        NSDictionary *params = nil;
        icsSplitPropertyLine(line, &propName, &params, &rawVal);
        if (!propName) continue;

        if (inAlarm && nested == 1) {
            if ([propName isEqualToString:@"TRIGGER"]) {
                NSString *valueParam = [params objectForKey:@"VALUE"];
                if (valueParam && [valueParam caseInsensitiveCompare:@"DATE-TIME"] == NSOrderedSame) {
                    BOOL unused = NO;
                    NSCalendarDate *absDt = icsParseDateTime(rawVal, params, &unused);
                    if (absDt) {
                        alarmHasTrigger = YES;
                        alarmIsAbsolute = YES;
                        alarmAbsDate = absDt;
                    }
                } else {
                    double secs = 0;
                    if (icsParseSignedDurationSeconds(rawVal, &secs)) {
                        alarmHasTrigger = YES;
                        alarmIsAbsolute = NO;
                        alarmRelSecs = secs;
                    }
                }
            } else if ([propName isEqualToString:@"ACTION"]) {
                alarmAction = [[icsUnescapeText(rawVal) stringByTrimmingCharactersInSet:ws] uppercaseString];
            } else if ([propName isEqualToString:@"SUMMARY"] || [propName isEqualToString:@"DESCRIPTION"]) {
                NSString *val = [icsUnescapeText(rawVal) stringByTrimmingCharactersInSet:ws];
                if ([val length]) alarmSummary = val;
            }
            continue;
        }

        if ([propName isEqualToString:@"UID"]) {
            uid = [icsUnescapeText(rawVal) stringByTrimmingCharactersInSet:ws];
        } else if ([propName isEqualToString:@"SUMMARY"]) {
            summary = [icsUnescapeText(rawVal) stringByTrimmingCharactersInSet:ws];
        } else if ([propName isEqualToString:@"LOCATION"]) {
            location = [icsUnescapeText(rawVal) stringByTrimmingCharactersInSet:ws];
        } else if ([propName isEqualToString:@"DESCRIPTION"]) {
            desc = icsUnescapeText(rawVal);
        } else if ([propName isEqualToString:@"DTSTART"]) {
            dtStart = icsParseDateTime(rawVal, params, &startAllDay);
        } else if ([propName isEqualToString:@"DTEND"]) {
            dtEnd = icsParseDateTime(rawVal, params, &endAllDay);
        } else if ([propName isEqualToString:@"DURATION"]) {
            durationMins = icsParseDurationMinutes(rawVal);
        } else if ([propName isEqualToString:@"RRULE"]) {
            rruleStr = [[rawVal stringByTrimmingCharactersInSet:ws] uppercaseString];
        }
    }
    return events;
}

static NSArray *icsParseEvents(NSString *content) {
    return icsParseEventsWithOptions(content, NO);
}

// ---- Storage paths & legacy migration ----

static NSString *lmCalendarRootDir(void) {
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"GNUstep/Library/LumenCalendar"];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path]) {
        NSDictionary *attrs = [NSDictionary dictionaryWithObject:[NSNumber numberWithUnsignedLong:0700] forKey:NSFilePosixPermissions];
        [fm createDirectoryAtPath:path withIntermediateDirectories:YES attributes:attrs error:NULL];
    }
    chmod([path fileSystemRepresentation], 0700);
    return path;
}

static NSString *lmCalendarStoresDir(void) {
    NSString *root = lmCalendarRootDir();
    NSString *stores = [root stringByAppendingPathComponent:@"Stores"];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:stores]) {
        NSDictionary *attrs = [NSDictionary dictionaryWithObject:[NSNumber numberWithUnsignedLong:0700] forKey:NSFilePosixPermissions];
        [fm createDirectoryAtPath:stores withIntermediateDirectories:YES attributes:attrs error:NULL];
    }
    chmod([stores fileSystemRepresentation], 0700);
    return stores;
}

static BOOL lmValidStoreName(NSString *name) {
    if (![name length] || [name length] > 128) return NO;
    for (NSUInteger i = 0; i < [name length]; i++) {
        unichar c = [name characterAtIndex:i];
        BOOL ok = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-';
        if (!ok) return NO;
    }
    return YES;
}

// ---- LMCalDate ----

@implementation LMCalDate
+ (instancetype)dateWithCalendarDate:(NSCalendarDate *)date withTime:(BOOL)time {
    if (!date) return nil;
    LMCalDate *obj = [[[self alloc] init] autorelease];
    NSCalendarDate *local = [[[NSCalendarDate alloc] initWithTimeIntervalSinceReferenceDate:[date timeIntervalSinceReferenceDate]] autorelease];
    [local setTimeZone:[NSTimeZone localTimeZone]];
    if (!time) local = lmCalMidnight(local);
    obj->_date = [local retain];
    obj->_isDate = !time;
    return obj;
}

+ (instancetype)dateWithICalString:(NSString *)str isDate:(BOOL)isDate {
    if (![str length]) return nil;
    BOOL parsedDateOnly = isDate;
    NSDictionary *params = isDate ? [NSDictionary dictionaryWithObject:@"DATE" forKey:@"VALUE"] : [NSDictionary dictionary];
    NSCalendarDate *dt = icsParseDateTime(str, params, &parsedDateOnly);
    if (!dt) return nil;
    return [self dateWithCalendarDate:dt withTime:!parsedDateOnly];
}

- (void)dealloc {
    [_date release];
    [super dealloc];
}

- (id)copyWithZone:(NSZone *)zone {
    LMCalDate *copy = [[LMCalDate allocWithZone:zone] init];
    copy->_date = [_date copyWithZone:zone];
    copy->_isDate = _isDate;
    return copy;
}

- (id)initWithCoder:(NSCoder *)coder {
    if (!(self = [super init])) return nil;
    NSString *ical = [coder decodeObjectForKey:@"icalTime"];
    BOOL dateOnly = [coder containsValueForKey:@"isDate"] ? [coder decodeBoolForKey:@"isDate"] : ([ical length] == 8);
    if ([ical length]) {
        LMCalDate *parsed = [LMCalDate dateWithICalString:ical isDate:dateOnly];
        if (parsed) {
            _date = [parsed->_date retain];
            _isDate = parsed->_isDate;
            return self;
        }
    }
    _date = [[coder decodeObjectForKey:@"date"] retain];
    _isDate = dateOnly;
    if (!_date) _date = [lmCalMidnight([NSCalendarDate calendarDate]) retain];
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:[self icalTime] forKey:@"icalTime"];
    [coder encodeBool:_isDate forKey:@"isDate"];
}

- (NSCalendarDate *)calendarDate { return _date; }
- (BOOL)isDate { return _isDate; }

- (NSString *)icalTime {
    if (!_date) return @"";
    if (_isDate) {
        return [NSString stringWithFormat:@"%04ld%02ld%02ld",
            (long)[_date yearOfCommonEra], (long)[_date monthOfYear], (long)[_date dayOfMonth]];
    }
    return [NSString stringWithFormat:@"%04ld%02ld%02ldT%02ld%02ld%02ld",
        (long)[_date yearOfCommonEra], (long)[_date monthOfYear], (long)[_date dayOfMonth],
        (long)[_date hourOfDay], (long)[_date minuteOfHour], (long)[_date secondOfMinute]];
}

- (NSComparisonResult)compare:(id)other {
    if (![other isKindOfClass:[LMCalDate class]]) return NSOrderedAscending;
    return [_date compare:((LMCalDate *)other)->_date];
}

- (BOOL)isEqual:(id)other {
    if (other == self) return YES;
    if (![other isKindOfClass:[LMCalDate class]]) return NO;
    LMCalDate *o = (LMCalDate *)other;
    return _isDate == o->_isDate && [[self icalTime] isEqual:[o icalTime]];
}

- (NSString *)description { return [self icalTime]; }
@end

// ---- LMCalRecurrenceRule ----

@implementation LMCalRecurrenceRule
- (id)init {
    if ((self = [super init])) {
        _repeatInterval = 1;
    }
    return self;
}

- (id)initWithFrequency:(int)freq {
    if ((self = [self init])) {
        _frequency = freq;
    }
    return self;
}

- (id)initWithFrequency:(int)freq count:(int)count {
    if ((self = [self init])) {
        _frequency = freq;
        _repeatCount = MAX(0, count);
    }
    return self;
}

- (id)initWithFrequency:(int)freq until:(LMCalDate *)until {
    if ((self = [self init])) {
        _frequency = freq;
        _until = [until retain];
    }
    return self;
}

+ (instancetype)ruleWithICalString:(NSString *)rrule {
    if (![rrule length]) return nil;
    int freq = 0, interval = 1, count = 0;
    LMCalDate *until = nil;
    NSMutableArray *byDay = nil;
    for (NSString *chunk in [rrule componentsSeparatedByString:@";"]) {
        NSRange eq = [chunk rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *k = [[chunk substringToIndex:eq.location] uppercaseString];
        NSString *v = [[chunk substringFromIndex:eq.location + 1] uppercaseString];
        if ([k isEqualToString:@"FREQ"]) {
            if ([v isEqualToString:@"DAILY"]) freq = 3;
            else if ([v isEqualToString:@"WEEKLY"]) freq = 4;
            else if ([v isEqualToString:@"MONTHLY"]) freq = 5;
            else if ([v isEqualToString:@"YEARLY"]) freq = 6;
        } else if ([k isEqualToString:@"INTERVAL"]) {
            interval = MAX(1, [v intValue]);
        } else if ([k isEqualToString:@"COUNT"]) {
            count = MAX(0, [v intValue]);
        } else if ([k isEqualToString:@"UNTIL"]) {
            until = [LMCalDate dateWithICalString:v isDate:([v length] == 8)];
        } else if ([k isEqualToString:@"BYDAY"]) {
            byDay = [NSMutableArray array];
            for (NSString *tok in [v componentsSeparatedByString:@","]) {
                if ([tok length] >= 2) [byDay addObject:[tok substringFromIndex:[tok length] - 2]];
            }
        }
    }
    if (freq < 3 || freq > 6) return nil;
    LMCalRecurrenceRule *rule = [[[self alloc] initWithFrequency:freq count:count] autorelease];
    [rule setRepeatInterval:interval];
    [rule setUntil:until];
    [rule setByDay:byDay];
    return rule;
}

- (void)dealloc {
    [_until release];
    [_byDay release];
    [super dealloc];
}

- (id)copyWithZone:(NSZone *)zone {
    LMCalRecurrenceRule *copy = [[LMCalRecurrenceRule allocWithZone:zone] initWithFrequency:_frequency count:_repeatCount];
    copy->_repeatInterval = _repeatInterval;
    copy->_until = [_until copyWithZone:zone];
    copy->_byDay = [_byDay copyWithZone:zone];
    return copy;
}

- (id)initWithCoder:(NSCoder *)coder {
    NSString *ical = [coder decodeObjectForKey:@"rrule"];
    if (![ical length]) ical = [coder decodeObjectForKey:@"icalString"];
    if ([ical length]) {
        LMCalRecurrenceRule *parsed = [LMCalRecurrenceRule ruleWithICalString:ical];
        if (parsed) {
            [self autorelease];
            return [parsed retain];
        }
    }
    if (!(self = [super init])) return nil;
    _frequency = [coder decodeIntForKey:@"frequency"];
    _repeatCount = [coder containsValueForKey:@"repeatCount"] ? [coder decodeIntForKey:@"repeatCount"] : [coder decodeIntForKey:@"count"];
    _repeatInterval = [coder containsValueForKey:@"repeatInterval"] ? [coder decodeIntForKey:@"repeatInterval"] : [coder decodeIntForKey:@"interval"];
    if (_repeatInterval < 1) _repeatInterval = 1;
    _until = [[coder decodeObjectForKey:@"until"] retain];
    _byDay = [[coder decodeObjectForKey:@"byDay"] retain];
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:[self icalString] forKey:@"rrule"];
    [coder encodeInt:_frequency forKey:@"frequency"];
    [coder encodeInt:_repeatCount forKey:@"repeatCount"];
    [coder encodeInt:_repeatInterval forKey:@"repeatInterval"];
    if (_until) [coder encodeObject:_until forKey:@"until"];
    if (_byDay) [coder encodeObject:_byDay forKey:@"byDay"];
}

- (int)frequency { return _frequency; }
- (int)repeatCount { return _repeatCount; }
- (int)count { return _repeatCount; }
- (void)setRepeatCount:(int)count { _repeatCount = MAX(0, count); }
- (int)repeatInterval { return _repeatInterval; }
- (int)interval { return _repeatInterval; }
- (void)setRepeatInterval:(int)interval { _repeatInterval = MAX(1, interval); }
- (LMCalDate *)until { return _until; }
- (void)setUntil:(LMCalDate *)until { [until retain]; [_until release]; _until = until; }
- (NSArray *)byDay { return _byDay; }
- (void)setByDay:(NSArray *)days { [days retain]; [_byDay release]; _byDay = [days copy]; [days release]; }

- (NSString *)icalString {
    NSString *freqName = nil;
    switch (_frequency) {
        case 3: freqName = @"DAILY"; break;
        case 4: freqName = @"WEEKLY"; break;
        case 5: freqName = @"MONTHLY"; break;
        case 6: freqName = @"YEARLY"; break;
        default: return @"";
    }
    NSMutableString *s = [NSMutableString stringWithFormat:@"FREQ=%@", freqName];
    if (_repeatInterval > 1) [s appendFormat:@";INTERVAL=%d", _repeatInterval];
    if (_repeatCount > 0) [s appendFormat:@";COUNT=%d", _repeatCount];
    if (_until) [s appendFormat:@";UNTIL=%@", [_until icalTime]];
    if ([_byDay count]) [s appendFormat:@";BYDAY=%@", [_byDay componentsJoinedByString:@","]];
    return s;
}

static BOOL lmOccurrenceCoversDay(NSCalendarDate *occDay, NSCalendarDate *startDate, int durationMinutes, BOOL allDay, NSCalendarDate *targetDay) {
    NSCalendarDate *first = lmCalMidnight(targetDay);
    NSCalendarDate *next = [first dateByAddingYears:0 months:0 days:1 hours:0 minutes:0 seconds:0];
    if (allDay) {
        NSInteger spanDays = MAX(1, durationMinutes / 1440);
        NSCalendarDate *endDay = [occDay dateByAddingYears:0 months:0 days:spanDays hours:0 minutes:0 seconds:0];
        return [occDay compare:next] == NSOrderedAscending && [endDay compare:first] == NSOrderedDescending;
    }
    NSCalendarDate *occBegin = lmCalAtDate(occDay, [occDay dayOfMonth], [startDate hourOfDay], [startDate minuteOfHour]);
    NSCalendarDate *finish = [occBegin dateByAddingYears:0 months:0 days:0 hours:0 minutes:durationMinutes seconds:0];
    return [occBegin compare:next] == NSOrderedAscending &&
           ([finish compare:first] == NSOrderedDescending || [occBegin dayOfCommonEra] == [targetDay dayOfCommonEra]);
}

- (BOOL)occursOnDay:(NSCalendarDate *)day fromStart:(NSCalendarDate *)startDate durationMinutes:(int)durationMinutes allDay:(BOOL)allDay {
    if (!day || !startDate || _frequency < 3 || _frequency > 6) return NO;
    NSCalendarDate *baseDay = lmCalMidnight(startDate);
    NSCalendarDate *targetDay = lmCalMidnight(day);
    NSInteger baseSerial = [baseDay dayOfCommonEra];
    NSInteger targetSerial = [targetDay dayOfCommonEra];
    if (targetSerial < baseSerial) return NO;

    NSInteger interval = MAX(1, _repeatInterval);
    NSInteger untilSerial = NSIntegerMax;
    if (_until && [_until calendarDate]) {
        untilSerial = [lmCalMidnight([_until calendarDate]) dayOfCommonEra];
    }

    NSInteger spanDays = 1;
    if (allDay) spanDays = MAX(1, durationMinutes / 1440);
    else spanDays = MAX(1, (NSInteger)(([startDate hourOfDay] * 60 + [startDate minuteOfHour] + MAX(1, durationMinutes) + 1439) / 1440));
    NSInteger minCandidate = MAX(baseSerial, targetSerial - (spanDays - 1));

    if (_repeatCount == 0 && !(_frequency == 4 && [_byDay count] > 0)) {
        if (_frequency == 3) {
            for (NSInteger s = minCandidate; s <= targetSerial && s <= untilSerial; s++) {
                if ((s - baseSerial) % interval == 0) {
                    NSCalendarDate *occ = [baseDay dateByAddingYears:0 months:0 days:(s - baseSerial) hours:0 minutes:0 seconds:0];
                    if (lmOccurrenceCoversDay(occ, startDate, durationMinutes, allDay, targetDay)) return YES;
                }
            }
            return NO;
        }
        if (_frequency == 4) {
            NSInteger step = 7 * interval;
            for (NSInteger s = minCandidate; s <= targetSerial && s <= untilSerial; s++) {
                if ((s - baseSerial) % step == 0) {
                    NSCalendarDate *occ = [baseDay dateByAddingYears:0 months:0 days:(s - baseSerial) hours:0 minutes:0 seconds:0];
                    if (lmOccurrenceCoversDay(occ, startDate, durationMinutes, allDay, targetDay)) return YES;
                }
            }
            return NO;
        }
    }

    NSInteger emitted = 0;
    const NSInteger maxSteps = 50000;
    if (_frequency == 3) {
        for (NSInteger step = 0; step < maxSteps; step++) {
            NSInteger delta = step * interval;
            if (baseSerial + delta > untilSerial || baseSerial + delta > targetSerial) break;
            emitted++;
            if (baseSerial + delta >= minCandidate) {
                NSCalendarDate *occ = [baseDay dateByAddingYears:0 months:0 days:delta hours:0 minutes:0 seconds:0];
                if (lmOccurrenceCoversDay(occ, startDate, durationMinutes, allDay, targetDay)) return YES;
            }
            if (_repeatCount > 0 && emitted >= _repeatCount) break;
        }
        return NO;
    }

    if (_frequency == 4) {
        static NSString *const dayCodes[] = {@"SU", @"MO", @"TU", @"WE", @"TH", @"FR", @"SA"};
        NSMutableArray *weekdays = [NSMutableArray array];
        if ([_byDay count]) {
            for (int wd = 0; wd < 7; wd++) {
                if ([_byDay containsObject:dayCodes[wd]]) [weekdays addObject:[NSNumber numberWithInt:wd]];
            }
        }
        if (![weekdays count]) [weekdays addObject:[NSNumber numberWithInteger:[baseDay dayOfWeek]]];
        NSInteger baseWeekSerial = baseSerial - [baseDay dayOfWeek];
        for (NSInteger step = 0; step < maxSteps; step++) {
            NSInteger weekSerial = baseWeekSerial + step * 7 * interval;
            if (weekSerial > targetSerial || weekSerial > untilSerial) break;
            BOOL done = NO;
            for (NSNumber *wdNum in weekdays) {
                NSInteger s = weekSerial + [wdNum integerValue];
                if (s < baseSerial) continue;
                if (s > untilSerial || s > targetSerial) { done = YES; break; }
                emitted++;
                if (s >= minCandidate) {
                    NSCalendarDate *occ = [baseDay dateByAddingYears:0 months:0 days:(s - baseSerial) hours:0 minutes:0 seconds:0];
                    if (lmOccurrenceCoversDay(occ, startDate, durationMinutes, allDay, targetDay)) return YES;
                }
                if (_repeatCount > 0 && emitted >= _repeatCount) { done = YES; break; }
            }
            if (done) break;
        }
        return NO;
    }

    if (_frequency == 5) {
        NSInteger baseY = [baseDay yearOfCommonEra], baseM = [baseDay monthOfYear], baseD = [baseDay dayOfMonth];
        for (NSInteger step = 0; step < maxSteps; step++) {
            NSInteger totalM = (baseY * 12 + (baseM - 1)) + step * interval;
            NSInteger y = totalM / 12, m = (totalM % 12) + 1;
            if (y > 2200) break;
            if (baseD > lmCalDaysInMonth(y, m)) continue;
            NSCalendarDate *occ = [NSCalendarDate dateWithYear:y month:m day:baseD hour:0 minute:0 second:0 timeZone:[NSTimeZone localTimeZone]];
            NSInteger s = [occ dayOfCommonEra];
            if (s > untilSerial || s > targetSerial) break;
            emitted++;
            if (s >= minCandidate && lmOccurrenceCoversDay(occ, startDate, durationMinutes, allDay, targetDay)) return YES;
            if (_repeatCount > 0 && emitted >= _repeatCount) break;
        }
        return NO;
    }

    if (_frequency == 6) {
        NSInteger baseY = [baseDay yearOfCommonEra], baseM = [baseDay monthOfYear], baseD = [baseDay dayOfMonth];
        for (NSInteger step = 0; step < maxSteps; step++) {
            NSInteger y = baseY + step * interval;
            if (y > 2200) break;
            if (baseD > lmCalDaysInMonth(y, baseM)) continue;
            NSCalendarDate *occ = [NSCalendarDate dateWithYear:y month:baseM day:baseD hour:0 minute:0 second:0 timeZone:[NSTimeZone localTimeZone]];
            NSInteger s = [occ dayOfCommonEra];
            if (s > untilSerial || s > targetSerial) break;
            emitted++;
            if (s >= minCandidate && lmOccurrenceCoversDay(occ, startDate, durationMinutes, allDay, targetDay)) return YES;
            if (_repeatCount > 0 && emitted >= _repeatCount) break;
        }
        return NO;
    }
    return NO;
}
@end

// ---- LMCalAlarm ----

@implementation LMCalAlarm
+ (id)alarm {
    return [[[self alloc] init] autorelease];
}

- (id)init {
    if ((self = [super init])) {
        _action = [@"DISPLAY" copy];
        _relativeTrigger = -900.0;
    }
    return self;
}

- (void)dealloc {
    [_absoluteTrigger release];
    [_action release];
    [_summary release];
    [super dealloc];
}

- (id)copyWithZone:(NSZone *)zone {
    LMCalAlarm *copy = [[LMCalAlarm allocWithZone:zone] init];
    copy->_isAbsolute = _isAbsolute;
    copy->_relativeTrigger = _relativeTrigger;
    copy->_absoluteTrigger = [_absoluteTrigger copyWithZone:zone];
    copy->_action = [_action copyWithZone:zone];
    copy->_summary = [_summary copyWithZone:zone];
    return copy;
}

- (id)initWithCoder:(NSCoder *)coder {
    if (!(self = [super init])) return nil;
    _isAbsolute = [coder decodeBoolForKey:@"isAbsolute"];
    _relativeTrigger = [coder decodeDoubleForKey:@"relativeTrigger"];
    _absoluteTrigger = [[coder decodeObjectForKey:@"absoluteTrigger"] retain];
    _action = [([coder decodeObjectForKey:@"action"] ?: @"DISPLAY") copy];
    _summary = [[coder decodeObjectForKey:@"summary"] copy];
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeBool:_isAbsolute forKey:@"isAbsolute"];
    [coder encodeDouble:_relativeTrigger forKey:@"relativeTrigger"];
    if (_absoluteTrigger) [coder encodeObject:_absoluteTrigger forKey:@"absoluteTrigger"];
    [coder encodeObject:_action ?: @"DISPLAY" forKey:@"action"];
    if (_summary) [coder encodeObject:_summary forKey:@"summary"];
}

- (BOOL)isAbsoluteTrigger { return _isAbsolute; }
- (double)relativeTrigger { return _relativeTrigger; }
- (void)setRelativeTrigger:(double)seconds {
    _isAbsolute = NO;
    _relativeTrigger = seconds;
    [_absoluteTrigger release];
    _absoluteTrigger = nil;
}
- (id)absoluteTrigger { return _absoluteTrigger; }
- (void)setAbsoluteTrigger:(LMCalDate *)date {
    [date retain];
    [_absoluteTrigger release];
    _absoluteTrigger = date;
    _isAbsolute = (date != nil);
}
- (id)element { return _element; }
- (void)setElement:(id)element { _element = element; }
- (NSString *)action { return _action; }
- (void)setAction:(NSString *)action { [action retain]; [_action release]; _action = [action copy]; [action release]; }
- (NSString *)summary { return _summary; }
- (void)setSummary:(NSString *)summary { [summary retain]; [_summary release]; _summary = [summary copy]; [summary release]; }
@end

// ---- LMCalEvent ----

@implementation LMCalEvent
- (id)init {
    if ((self = [super init])) {
        uid = [[[NSUUID UUID] UUIDString] copy];
        title = [@"" copy];
        location = [@"" copy];
        alarms = [[NSMutableArray alloc] init];
    }
    return self;
}

- (id)initWithStartDate:(LMCalDate *)date duration:(int)minutes title:(NSString *)aTitle {
    if ((self = [self init])) {
        sdate = [date retain];
        duration = MAX(0, minutes);
        [title release];
        title = [(aTitle ?: @"") copy];
        allDay = [date isDate];
    }
    return self;
}

- (void)dealloc {
    for (LMCalAlarm *alarm in alarms) {
        if ([alarm element] == self) [alarm setElement:nil];
    }
    [uid release];
    [title release];
    [location release];
    [text release];
    [sdate release];
    [rrule release];
    [alarms release];
    [super dealloc];
}

- (id)copyWithZone:(NSZone *)zone {
    LMCalEvent *copy = [[LMCalEvent allocWithZone:zone] initWithStartDate:[[sdate copyWithZone:zone] autorelease]
                                                                duration:duration
                                                                   title:title];
    [copy setUID:uid];
    [copy setLocation:location];
    [copy setText:text];
    [copy setAllDay:allDay];
    [copy setRRule:[[rrule copyWithZone:zone] autorelease]];
    NSMutableArray *clonedAlarms = [NSMutableArray arrayWithCapacity:[alarms count]];
    for (LMCalAlarm *a in alarms) [clonedAlarms addObject:[[a copyWithZone:zone] autorelease]];
    [copy setAlarms:clonedAlarms];
    return copy;
}

- (id)initWithCoder:(NSCoder *)coder {
    if (!(self = [super init])) return nil;
    NSString *decodedUID = [coder decodeObjectForKey:@"uid"];
    if (![decodedUID length]) decodedUID = [coder decodeObjectForKey:@"UID"];
    uid = [(decodedUID ?: [[NSUUID UUID] UUIDString]) copy];
    NSString *decodedTitle = [coder decodeObjectForKey:@"title"];
    if (!decodedTitle) decodedTitle = [coder decodeObjectForKey:@"summary"];
    title = [(decodedTitle ?: @"") copy];
    location = [([coder decodeObjectForKey:@"location"] ?: @"") copy];
    text = [[coder decodeObjectForKey:@"text"] retain];
    sdate = [[coder decodeObjectForKey:@"sdate"] retain];
    duration = [coder decodeIntForKey:@"duration"];
    allDay = [coder decodeBoolForKey:@"allDay"];
    rrule = [[coder decodeObjectForKey:@"rrule"] retain];
    NSArray *decodedAlarms = [coder decodeObjectForKey:@"alarms"];
    alarms = [[NSMutableArray alloc] initWithArray:decodedAlarms ?: [NSArray array]];
    for (LMCalAlarm *alarm in alarms) {
        if ([alarm isKindOfClass:[LMCalAlarm class]]) [alarm setElement:self];
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:uid ?: @"" forKey:@"uid"];
    [coder encodeObject:title ?: @"" forKey:@"title"];
    [coder encodeObject:location ?: @"" forKey:@"location"];
    if (text) [coder encodeObject:text forKey:@"text"];
    if (sdate) [coder encodeObject:sdate forKey:@"sdate"];
    [coder encodeInt:duration forKey:@"duration"];
    [coder encodeBool:allDay forKey:@"allDay"];
    if (rrule) [coder encodeObject:rrule forKey:@"rrule"];
    [coder encodeObject:alarms ?: [NSArray array] forKey:@"alarms"];
}

- (NSString *)UID { return uid; }
- (void)setUID:(NSString *)value {
    if (!value) return;
    [value retain]; [uid release]; uid = [value copy]; [value release];
}
- (NSString *)summary { return title; }
- (void)setSummary:(NSString *)aTitle {
    NSString *next = aTitle ?: @"";
    [next retain]; [title release]; title = [next copy]; [next release];
}
- (LMCalDate *)startDate { return sdate; }
- (void)setStartDate:(LMCalDate *)date { [date retain]; [sdate release]; sdate = date; }
- (int)duration { return duration; }
- (void)setDuration:(int)minutes { duration = MAX(0, minutes); }
- (BOOL)allDay { return allDay; }
- (void)setAllDay:(BOOL)isAllDay { allDay = isAllDay; }
- (NSString *)location { return location; }
- (void)setLocation:(NSString *)loc {
    NSString *next = loc ?: @"";
    [next retain]; [location release]; location = [next copy]; [next release];
}
- (id)text { return text; }
- (void)setText:(id)aText { [aText retain]; [text release]; text = aText; }
- (LMCalRecurrenceRule *)rrule { return rrule; }
- (void)setRRule:(LMCalRecurrenceRule *)rule { [rule retain]; [rrule release]; rrule = rule; }
- (id)store { return store; }
- (void)setStore:(id)aStore { store = aStore; }

- (BOOL)hasAlarms { return [alarms count] > 0; }
- (NSArray *)alarms { return [[alarms copy] autorelease]; }
- (void)setAlarms:(NSArray *)newAlarms {
    for (LMCalAlarm *a in alarms) {
        if ([a element] == self) [a setElement:nil];
    }
    [alarms removeAllObjects];
    for (LMCalAlarm *a in newAlarms) {
        [a setElement:self];
        [alarms addObject:a];
    }
}
- (void)addAlarm:(LMCalAlarm *)alarm {
    if (!alarm) return;
    [alarm setElement:self];
    if ([alarms indexOfObjectIdenticalTo:alarm] == NSNotFound) [alarms addObject:alarm];
}
- (void)removeAlarm:(LMCalAlarm *)alarm {
    if (!alarm) return;
    if ([alarm element] == self) [alarm setElement:nil];
    [alarms removeObjectIdenticalTo:alarm];
}

- (BOOL)occursOnDay:(NSCalendarDate *)day {
    if (!day || !sdate || ![sdate calendarDate]) return NO;
    NSCalendarDate *begin = [sdate calendarDate];
    if (rrule) {
        return [rrule occursOnDay:day fromStart:begin durationMinutes:duration allDay:allDay];
    }
    NSCalendarDate *first = lmCalMidnight(day);
    NSCalendarDate *next = [first dateByAddingYears:0 months:0 days:1 hours:0 minutes:0 seconds:0];
    if (allDay) {
        NSCalendarDate *startDay = lmCalMidnight(begin);
        NSCalendarDate *endDay = [startDay dateByAddingYears:0 months:0 days:MAX(1, duration / 1440) hours:0 minutes:0 seconds:0];
        return [startDay compare:next] == NSOrderedAscending && [endDay compare:first] == NSOrderedDescending;
    }
    NSCalendarDate *finish = [begin dateByAddingYears:0 months:0 days:0 hours:0 minutes:duration seconds:0];
    return [begin compare:next] == NSOrderedAscending &&
           ([finish compare:first] == NSOrderedDescending || [begin dayOfCommonEra] == [day dayOfCommonEra]);
}
@end

// ---- LMLocalStore ----

@implementation LMLocalStore
- (id)initWithName:(NSString *)name path:(NSString *)path {
    if (!(self = [super init])) return nil;
    _name = [name copy];
    _path = [path copy];
    _events = [[NSMutableArray alloc] init];
    _byUID = [[NSMutableDictionary alloc] init];
    _writable = YES;
    NSArray *hidden = [[NSUserDefaults standardUserDefaults] arrayForKey:kLMCalendarHiddenKey];
    NSString *key = [@"local:" stringByAppendingString:_name ?: @""];
    _displayed = ![hidden containsObject:key];
    [self loadFromDisk];
    return self;
}

- (void)dealloc {
    for (LMCalEvent *ev in _events) {
        if ([ev store] == self) [ev setStore:nil];
    }
    [_name release];
    [_path release];
    [_events release];
    [_byUID release];
    [super dealloc];
}

- (void)loadFromDisk {
    struct stat st;
    if (lstat([_path fileSystemRepresentation], &st) != 0) return;
    if (!S_ISREG(st.st_mode)) { _writable = NO; return; }
    NSString *content = icsReadFileBounded(_path);
    if (!content) return;
    [_events removeAllObjects];
    [_byUID removeAllObjects];
    NSArray *parsed = icsParseEventsWithOptions(content, YES);
    for (NSDictionary *dict in parsed) {
        NSCalendarDate *start = [dict objectForKey:@"start"];
        BOOL isAllDay = [[dict objectForKey:@"allDay"] boolValue];
        int minutes = [[dict objectForKey:@"minutes"] intValue];
        NSString *summary = [dict objectForKey:@"summary"];
        LMCalEvent *ev = [[LMCalEvent alloc] initWithStartDate:[LMCalDate dateWithCalendarDate:start withTime:!isAllDay]
                                                      duration:minutes
                                                         title:summary];
        [ev setAllDay:isAllDay];
        NSString *evUID = [dict objectForKey:@"uid"];
        if ([evUID length]) [ev setUID:evUID];
        NSString *loc = [dict objectForKey:@"location"];
        if ([loc length]) [ev setLocation:loc];
        NSString *desc = [dict objectForKey:@"description"];
        if ([desc length]) [ev setText:desc];
        NSString *rr = [dict objectForKey:@"rrule"];
        if ([rr length]) [ev setRRule:[LMCalRecurrenceRule ruleWithICalString:rr]];
        NSArray *evAlarms = [dict objectForKey:@"alarms"];
        if ([evAlarms count]) [ev setAlarms:evAlarms];
        [ev setStore:self];
        [_events addObject:ev];
        if ([ev UID]) [_byUID setObject:ev forKey:[ev UID]];
        [ev release];
    }
}

- (NSString *)description { return _name ?: @""; }
- (NSString *)name { return _name ?: @""; }
- (NSString *)path { return _path; }
- (BOOL)writable { return _writable; }
- (void)setWritable:(BOOL)writable { _writable = writable; }
- (BOOL)displayed { return _displayed; }

- (void)setDisplayed:(BOOL)value {
    if (_displayed == value) return;
    _displayed = value;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableArray *hidden = [NSMutableArray arrayWithArray:[defaults arrayForKey:kLMCalendarHiddenKey] ?: [NSArray array]];
    NSString *key = [@"local:" stringByAppendingString:_name ?: @""];
    if (!value && ![hidden containsObject:key]) [hidden addObject:key];
    else if (value && [hidden containsObject:key]) [hidden removeObject:key];
    [defaults setObject:hidden forKey:kLMCalendarHiddenKey];
    [defaults synchronize];
    [[NSNotificationCenter defaultCenter] postNotificationName:kLMStoreStatusNotification object:self];
}

- (BOOL)modified { return _modified; }

- (void)add:(LMCalEvent *)event {
    if (!event) return;
    if (![[event UID] length]) [event setUID:[[NSUUID UUID] UUIDString]];
    LMCalEvent *existing = [_byUID objectForKey:[event UID]];
    if (existing && existing != event) {
        [existing setStore:nil];
        [_events removeObjectIdenticalTo:existing];
    }
    [event setStore:self];
    if ([_events indexOfObjectIdenticalTo:event] == NSNotFound) [_events addObject:event];
    [_byUID setObject:event forKey:[event UID]];
    _modified = YES;
}

- (void)remove:(LMCalEvent *)event {
    if (!event) return;
    if ([_byUID objectForKey:[event UID]] == event) [_byUID removeObjectForKey:[event UID]];
    [_events removeObjectIdenticalTo:event];
    if ([event store] == self) [event setStore:nil];
    _modified = YES;
}

- (void)update:(LMCalEvent *)event {
    if (!event) return;
    _modified = YES;
}

- (LMCalEvent *)elementWithUID:(NSString *)aUID {
    if (![aUID length]) return nil;
    return [_byUID objectForKey:aUID];
}

- (NSArray *)allEvents {
    return [[_events copy] autorelease];
}

- (NSString *)serializeICS {
    NSMutableString *out = [NSMutableString stringWithString:
        @"BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//LumenStep//LumenCalendar//EN\r\nCALSCALE:GREGORIAN\r\n"];
    for (LMCalEvent *ev in _events) {
        [out appendString:@"BEGIN:VEVENT\r\n"];
        [out appendFormat:@"UID:%@\r\n", icsEscapeText([ev UID] ?: [[NSUUID UUID] UUIDString])];
        [out appendFormat:@"SUMMARY:%@\r\n", icsEscapeText([ev summary] ?: @"")];
        if ([[ev location] length]) [out appendFormat:@"LOCATION:%@\r\n", icsEscapeText([ev location])];
        id rawText = [ev text];
        NSString *desc = [rawText isKindOfClass:[NSAttributedString class]] ? [(NSAttributedString *)rawText string] :
                         ([rawText isKindOfClass:[NSString class]] ? (NSString *)rawText : nil);
        if ([desc length]) [out appendFormat:@"DESCRIPTION:%@\r\n", icsEscapeText(desc)];

        LMCalDate *sd = [ev startDate];
        NSCalendarDate *startCal = [sd calendarDate] ?: [NSCalendarDate calendarDate];
        BOOL isAllDay = [ev allDay];
        if (isAllDay) {
            [out appendFormat:@"DTSTART;VALUE=DATE:%04ld%02ld%02ld\r\n",
                (long)[startCal yearOfCommonEra], (long)[startCal monthOfYear], (long)[startCal dayOfMonth]];
        } else {
            [out appendFormat:@"DTSTART:%04ld%02ld%02ldT%02ld%02ld%02ld\r\n",
                (long)[startCal yearOfCommonEra], (long)[startCal monthOfYear], (long)[startCal dayOfMonth],
                (long)[startCal hourOfDay], (long)[startCal minuteOfHour], (long)[startCal secondOfMinute]];
        }
        [out appendFormat:@"DURATION:%@\r\n", icsFormatDurationMinutes([ev duration], isAllDay)];
        if ([ev rrule]) {
            NSString *rr = [[ev rrule] icalString];
            if ([rr length]) [out appendFormat:@"RRULE:%@\r\n", rr];
        }
        for (LMCalAlarm *alarm in [ev alarms]) {
            [out appendString:@"BEGIN:VALARM\r\n"];
            [out appendFormat:@"ACTION:%@\r\n", [alarm action] ?: @"DISPLAY"];
            [out appendFormat:@"DESCRIPTION:%@\r\n", icsEscapeText([[alarm summary] length] ? [alarm summary] : @"Reminder")];
            if ([alarm isAbsoluteTrigger] && [alarm absoluteTrigger]) {
                [out appendFormat:@"TRIGGER;VALUE=DATE-TIME:%@\r\n", [[alarm absoluteTrigger] icalTime]];
            } else {
                [out appendFormat:@"TRIGGER:%@\r\n", icsFormatTriggerSeconds([alarm relativeTrigger])];
            }
            [out appendString:@"END:VALARM\r\n"];
        }
        [out appendString:@"END:VEVENT\r\n"];
    }
    [out appendString:@"END:VCALENDAR\r\n"];
    return out;
}

- (BOOL)write {
    if (!_modified) return YES;
    if (!_writable || ![_path length]) return NO;
    lmCalendarStoresDir();
    struct stat st;
    if (lstat([_path fileSystemRepresentation], &st) == 0 && !S_ISREG(st.st_mode)) return NO;

    NSData *data = [[self serializeICS] dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return NO;

    NSString *dir = [_path stringByDeletingLastPathComponent];
    NSString *tmpl = [dir stringByAppendingPathComponent:@".store.XXXXXX"];
    const char *cTmpl = [tmpl fileSystemRepresentation];
    size_t len = strlen(cTmpl);
    char *buf = malloc(len + 1);
    if (!buf) return NO;
    memcpy(buf, cTmpl, len + 1);
    int fd = mkstemp(buf);
    if (fd < 0) {
        free(buf);
        return NO;
    }
    const uint8_t *bytes = [data bytes];
    NSUInteger remaining = [data length];
    NSUInteger offset = 0;
    BOOL ok = YES;
    while (remaining > 0) {
        ssize_t n = write(fd, bytes + offset, remaining);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { ok = NO; break; }
        offset += (NSUInteger)n;
        remaining -= (NSUInteger)n;
    }
    if (ok && fchmod(fd, 0600) != 0) ok = NO;
    if (ok && fsync(fd) != 0) ok = NO;
    if (close(fd) != 0) ok = NO;
    if (!ok || rename(buf, [_path fileSystemRepresentation]) != 0) {
        unlink(buf);
        free(buf);
        return NO;
    }
    free(buf);
    _modified = NO;
    NSLog(@"LocalStore written to %@", _path);
    return YES;
}
@end

// ---- LMStoreManager ----

@implementation LMStoreManager
+ (void)initialize {
    if (self == [LMStoreManager class]) {
        [NSKeyedUnarchiver setClass:[LMCalEvent class] forClassName:@"Event"];
        [NSKeyedUnarchiver setClass:[LMCalDate class] forClassName:@"Date"];
        [NSKeyedUnarchiver setClass:[LMCalAlarm class] forClassName:@"Alarm"];
        [NSKeyedUnarchiver setClass:[LMCalRecurrenceRule class] forClassName:@"RecurrenceRule"];
    }
}

+ (id)globalManager {
    static LMStoreManager *shared = nil;
    if (!shared) shared = [[self alloc] init];
    return shared;
}

- (id)init {
    if (!(self = [super init])) return nil;
    _stores = [[NSMutableDictionary alloc] init];
    _order = [[NSMutableArray alloc] init];
    return self;
}

- (void)dealloc {
    [_stores release];
    [_order release];
    [_defaultStoreName release];
    [super dealloc];
}

- (void)migrateLegacySimpleAgendaIfNeeded {
    NSString *storesDir = lmCalendarStoresDir();
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *existing = [fm contentsOfDirectoryAtPath:storesDir error:NULL];
    for (NSString *entry in existing) {
        if ([[entry pathExtension] caseInsensitiveCompare:@"ics"] == NSOrderedSame) return;
    }

    NSString *legacyDir = [NSHomeDirectory() stringByAppendingPathComponent:@"GNUstep/Library/SimpleAgenda"];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:legacyDir isDirectory:&isDir] || !isDir) return;

    NSArray *legacyEntries = [[fm contentsOfDirectoryAtPath:legacyDir error:NULL] sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *entry in legacyEntries) {
        if ([entry hasPrefix:@"."]) continue;
        NSString *storeName = ([[entry pathExtension] caseInsensitiveCompare:@"ics"] == NSOrderedSame)
            ? [entry stringByDeletingPathExtension] : entry;
        if (!lmValidStoreName(storeName)) continue;

        NSString *srcPath = [legacyDir stringByAppendingPathComponent:entry];
        struct stat st;
        if (lstat([srcPath fileSystemRepresentation], &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > 16 * 1024 * 1024) {
            continue;
        }
        NSData *raw = [NSData dataWithContentsOfFile:srcPath];
        if (![raw length]) continue;

        NSString *destPath = [storesDir stringByAppendingPathComponent:[storeName stringByAppendingPathExtension:@"ics"]];
        if ([fm fileExistsAtPath:destPath]) continue;

        NSString *text = [[[NSString alloc] initWithData:raw encoding:NSUTF8StringEncoding] autorelease];
        if (text && [text rangeOfString:@"BEGIN:VEVENT" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            NSArray *parsed = icsParseEventsWithOptions(text, YES);
            if ([parsed count]) {
                LMLocalStore *tmp = [[[LMLocalStore alloc] initWithName:storeName path:destPath] autorelease];
                for (NSDictionary *dict in parsed) {
                    NSCalendarDate *start = [dict objectForKey:@"start"];
                    BOOL isAllDay = [[dict objectForKey:@"allDay"] boolValue];
                    int minutes = [[dict objectForKey:@"minutes"] intValue];
                    LMCalEvent *ev = [[LMCalEvent alloc] initWithStartDate:[LMCalDate dateWithCalendarDate:start withTime:!isAllDay]
                                                                  duration:minutes
                                                                     title:[dict objectForKey:@"summary"]];
                    [ev setAllDay:isAllDay];
                    if ([[dict objectForKey:@"uid"] length]) [ev setUID:[dict objectForKey:@"uid"]];
                    if ([[dict objectForKey:@"location"] length]) [ev setLocation:[dict objectForKey:@"location"]];
                    if ([[dict objectForKey:@"description"] length]) [ev setText:[dict objectForKey:@"description"]];
                    if ([[dict objectForKey:@"rrule"] length]) [ev setRRule:[LMCalRecurrenceRule ruleWithICalString:[dict objectForKey:@"rrule"]]];
                    if ([(NSArray *)[dict objectForKey:@"alarms"] count]) [ev setAlarms:[dict objectForKey:@"alarms"]];
                    [tmp add:ev];
                    [ev release];
                }
                [tmp write];
            }
            continue;
        }

        id archived = nil;
        @try {
            archived = [NSKeyedUnarchiver unarchiveObjectWithData:raw];
        } @catch (NSException *ex) {
            archived = nil;
        }
        if ([archived isKindOfClass:[NSArray class]]) {
            NSMutableArray *imported = [NSMutableArray array];
            for (id obj in (NSArray *)archived) {
                if ([obj isKindOfClass:[LMCalEvent class]]) [imported addObject:obj];
            }
            if ([imported count]) {
                LMLocalStore *tmp = [[[LMLocalStore alloc] initWithName:storeName path:destPath] autorelease];
                for (LMCalEvent *ev in imported) [tmp add:ev];
                [tmp write];
            }
        }
    }
}

- (void)configureStores:(NSArray *)names defaultStore:(NSString *)defaultName personal:(BOOL)personal {
    lmCalendarStoresDir();
    NSMutableArray *resolved = [NSMutableArray array];
    for (id entry in names) {
        if ([entry isKindOfClass:[NSString class]] && lmValidStoreName(entry) && ![resolved containsObject:entry]) {
            [resolved addObject:entry];
        }
    }
    if (![resolved count]) {
        if (personal) {
            [self migrateLegacySimpleAgendaIfNeeded];
            NSString *storesDir = lmCalendarStoresDir();
            NSArray *files = [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:storesDir error:NULL]
                sortedArrayUsingSelector:@selector(compare:)];
            for (NSString *file in files) {
                if ([[file pathExtension] caseInsensitiveCompare:@"ics"] != NSOrderedSame) continue;
                NSString *name = [file stringByDeletingPathExtension];
                if (lmValidStoreName(name) && ![resolved containsObject:name]) [resolved addObject:name];
            }
            if (![resolved count]) [resolved addObject:@"Local"];
        } else {
            [resolved addObjectsFromArray:[NSArray arrayWithObjects:@"Studio", @"Personal", @"Travel", nil]];
        }
    }
    for (NSString *name in resolved) [self addStoreNamed:name];
    [_defaultStoreName release];
    if ([defaultName length] && [_stores objectForKey:defaultName]) {
        _defaultStoreName = [defaultName copy];
    } else {
        _defaultStoreName = [[_order firstObject] copy];
    }
}

- (id)storeForName:(NSString *)name {
    if (![name length]) return nil;
    return [_stores objectForKey:name];
}

- (void)addStoreNamed:(NSString *)name {
    if (!lmValidStoreName(name) || [_stores objectForKey:name]) return;
    NSString *path = [lmCalendarStoresDir() stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"ics"]];
    LMLocalStore *store = [[[LMLocalStore alloc] initWithName:name path:path] autorelease];
    [_stores setObject:store forKey:name];
    [_order addObject:name];
    if (!_defaultStoreName) _defaultStoreName = [name copy];
    NSLog(@"Added %@ to StoreManager", name);
}

- (id)storeEnumerator {
    return [_order objectEnumerator];
}

- (NSArray *)allEvents {
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *name in _order) {
        LMLocalStore *store = [_stores objectForKey:name];
        [all addObjectsFromArray:[store allEvents]];
    }
    return all;
}

- (id)defaultStore {
    if (_defaultStoreName && [_stores objectForKey:_defaultStoreName]) return [_stores objectForKey:_defaultStoreName];
    NSString *first = [_order firstObject];
    return first ? [_stores objectForKey:first] : nil;
}

- (void)synchronise {
    BOOL anyWritten = NO;
    for (NSString *name in _order) {
        LMLocalStore *store = [_stores objectForKey:name];
        if ([store modified] && [store write]) anyWritten = YES;
    }
    if (anyWritten) {
        [[NSNotificationCenter defaultCenter] postNotificationName:kLMStoreChangedNotification object:self];
    }
}

- (NSSet *)visibleAppointmentsForDay:(LMCalDate *)date {
    NSMutableSet *set = [NSMutableSet set];
    NSCalendarDate *day = [date calendarDate];
    if (!day) return set;
    for (NSString *name in _order) {
        LMLocalStore *store = [_stores objectForKey:name];
        if (![store displayed]) continue;
        for (LMCalEvent *ev in [store allEvents]) {
            if ([ev occursOnDay:day]) [set addObject:ev];
        }
    }
    return set;
}
@end

// ---- LMAlarmManager ----

@implementation LMAlarmManager
+ (id)globalManager {
    static LMAlarmManager *shared = nil;
    if (!shared) shared = [[self alloc] init];
    return shared;
}

- (id)init {
    if (!(self = [super init])) return nil;
    _timers = [[NSMutableDictionary alloc] init];
    _alarmsEnabled = NO;
    return self;
}

- (void)dealloc {
    for (NSArray *list in [_timers allValues]) {
        for (NSTimer *t in list) [t invalidate];
    }
    [_timers release];
    [super dealloc];
}

- (BOOL)alarmsEnabled { return _alarmsEnabled; }
- (void)setAlarmsEnabled:(BOOL)enabled { _alarmsEnabled = enabled; }

- (void)fireTimer:(NSTimer *)timer {
    LMCalAlarm *alarm = [timer userInfo];
    if (!alarm || ![alarm element]) return;
    [[NSNotificationCenter defaultCenter] postNotificationName:kLMReminderNotification object:alarm];
}

- (void)removeAlarmsforUID:(NSString *)aUID {
    if (![aUID length]) return;
    NSArray *list = [_timers objectForKey:aUID];
    for (NSTimer *t in list) [t invalidate];
    [_timers removeObjectForKey:aUID];
}

- (void)setAlarmsForElement:(id)element {
    if (![element isKindOfClass:[LMCalEvent class]]) return;
    LMCalEvent *ev = (LMCalEvent *)element;
    [self removeAlarmsforUID:[ev UID]];
    if (!_alarmsEnabled || ![ev hasAlarms]) return;

    NSCalendarDate *start = [[ev startDate] calendarDate];
    if (!start) return;
    NSDate *now = [NSDate date];
    NSMutableArray *scheduled = [NSMutableArray array];
    for (LMCalAlarm *alarm in [ev alarms]) {
        NSDate *fireDate = [alarm isAbsoluteTrigger]
            ? [[alarm absoluteTrigger] calendarDate]
            : [start dateByAddingTimeInterval:[alarm relativeTrigger]];
        if (!fireDate) continue;
        NSTimeInterval delay = [fireDate timeIntervalSinceDate:now];
        if (delay >= 0 && delay <= 86400.0) {
            NSTimer *t = [NSTimer scheduledTimerWithTimeInterval:delay
                                                          target:self
                                                        selector:@selector(fireTimer:)
                                                        userInfo:alarm
                                                         repeats:NO];
            [scheduled addObject:t];
        }
    }
    if ([scheduled count]) [_timers setObject:scheduled forKey:[ev UID]];
}
@end
