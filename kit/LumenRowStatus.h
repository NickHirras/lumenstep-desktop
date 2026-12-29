// SPDX-License-Identifier: LGPL-2.1-or-later
// What a row of a list says about the work behind it: a state, when it began and the words for it.
// Follow docs/hig/controls.md, "Rows that report on work".
#pragma once
#import "LumenKit.h"
#import "LumenFormats.h"

typedef NS_ENUM(NSInteger, LMRowState) {
    LMRowQuiet,     // nothing to report but when it last changed
    LMRowWorking,   // since is when the work began
    LMRowNeedsYou,  // a question or a permission is waiting
    LMRowFinished,  // the last three are outcomes nobody has looked at yet
    LMRowFailed,
    LMRowStopped
};

// Where one state stands for several rows, the one to show. Zero for quiet.
static inline int LMRowUrgency(LMRowState state) {
    return state == LMRowNeedsYou ? 5 : state == LMRowWorking ? 4 : state == LMRowFailed ? 3 :
        state == LMRowStopped ? 2 : state == LMRowFinished ? 1 : 0;
}

// Times are seconds since 1970. A clock that is behind must not print a negative time.
static inline long LMRowSeconds(NSTimeInterval since, NSTimeInterval now) {
    return now > since ? (long)(now - since) : 0;
}
// How long ago, short enough for a row: "now", "16m", "2h", "3d", then the date.
static inline NSString *LMRowAge(NSTimeInterval since, NSTimeInterval now) {
    long s = LMRowSeconds(since, now);
    if (since <= 0) return @"";
    if (s < 60) return @"now";
    if (s < 3600) return [NSString stringWithFormat:@"%ldm", s / 60];
    if (s < 86400) return [NSString stringWithFormat:@"%ldh", s / 3600];
    if (s < 7 * 86400) return [NSString stringWithFormat:@"%ldd", s / 86400];
    NSDate *date = [NSDate dateWithTimeIntervalSince1970:since];
    NSCalendarDate *then = [NSCalendarDate dateWithTimeIntervalSince1970:since];
    BOOL thisYear = [then yearOfCommonEra] == [[NSCalendarDate dateWithTimeIntervalSince1970:now] yearOfCommonEra];
    return LMFormatDate(date, nil, thisYear ? 0 : LMDateYear);
}
// How long it has run. Nothing for the first minute.
static inline NSString *LMRowElapsed(NSTimeInterval since, NSTimeInterval now) {
    long s = LMRowSeconds(since, now);
    if (since <= 0 || s < 60) return @"";
    if (s < 3600) return [NSString stringWithFormat:@"%ldm", s / 60];
    return (s / 60) % 60 ? [NSString stringWithFormat:@"%ldh %ldm", s / 3600, (s / 60) % 60]
                         : [NSString stringWithFormat:@"%ldh", s / 3600];
}
static inline NSString *LMRowCount(long n, NSString *unit) {
    return [NSString stringWithFormat:@"%ld %@%@", n, unit, n == 1 ? @"" : @"s"];
}
// An age in words: the unit LMRowAge shows.
static inline NSString *LMRowDuration(long s) {
    return s < 3600 ? LMRowCount(s / 60, @"minute") : s < 86400 ? LMRowCount(s / 3600, @"hour") :
        LMRowCount(s / 86400, @"day");
}
// How long it has run, in words: the hours and minutes LMRowElapsed shows.
static inline NSString *LMRowSpokenElapsed(long s) {
    long hours = s / 3600, minutes = s / 60 % 60;
    if (!hours) return LMRowCount(minutes, @"minute");
    NSString *said = LMRowCount(hours, @"hour");
    return minutes ? [NSString stringWithFormat:@"%@ %@", said, LMRowCount(minutes, @"minute")] : said;
}
// When the short label will next read differently, or 0 for never.
static inline NSTimeInterval LMRowNextChange(LMRowState state, NSTimeInterval since, NSTimeInterval now) {
    if (since <= 0) return 0;
    long s = LMRowSeconds(since, now);
    long step = 60;
    if (state == LMRowWorking) return since + (s / 60 + 1) * 60;
    if (s >= 7 * 86400) return 0;
    if (s >= 86400) step = 86400;
    else if (s >= 3600) step = 3600;
    return since + (s / step + 1) * step;
}

@interface LMRowStatus : NSObject {
    LMRowState state;
    NSTimeInterval since;
    NSString *words, *detail;
}
// words are on screen: "Working", "Needs answer", or what tells one quiet row from another.
// detail is only spoken and in the tooltip. Give neither a command, a path or anything a person typed.
+ (id)statusWithState:(LMRowState)value since:(NSTimeInterval)when words:(NSString *)words detail:(NSString *)detail;
- (LMRowState)state;
- (NSTimeInterval)since;
- (NSString *)words;
- (NSString *)detail;
- (NSString *)timeAt:(NSTimeInterval)now;
- (NSString *)spokenAt:(NSTimeInterval)now;
@end

// A small mark for a row, decorative to assistive technology: the row's name says it in words.
// Working turns in eight steps and stands still under Reduce Motion, out of sight, while the
// window is off every screen and while another app has the keyboard. It takes no pointer events.
@interface LMStatusMark : NSView {
    LMRowState state;
    NSTimer *step;
}
- (void)setState:(LMRowState)value;
- (LMRowState)state;
- (BOOL)isMoving;
@end
