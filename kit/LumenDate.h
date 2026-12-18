// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenAccessibleCollection.h"

// A civil day is represented by its Gregorian components in UTC. Only
// LMWallTimes gives a wall clock reading an instant in a named zone.
static inline NSCalendarDate *LMCivilDay(NSInteger year, NSInteger month, NSInteger day) {
    if (year<1 || year>9999 || month<1 || month>12 || day<1 || day>31) return nil;
    static const int days[]={31,28,31,30,31,30,31,31,30,31,30,31};
    BOOL leap=year%4==0 && (year%100!=0 || year%400==0);
    if (day>days[month-1]+(month==2 && leap)) return nil;
    NSCalendarDate *date=[NSCalendarDate dateWithYear:year month:month day:day hour:0 minute:0 second:0
        timeZone:[NSTimeZone timeZoneForSecondsFromGMT:0]];
    return [date dayOfMonth]==day && [date monthOfYear]==month ? date : nil;
}

static inline NSCalendarDate *LMInZone(NSDate *instant, NSTimeZone *zone) {
    NSCalendarDate *date=[NSCalendarDate dateWithTimeIntervalSinceReferenceDate:[instant timeIntervalSinceReferenceDate]];
    [date setTimeZone:zone];
    return date;
}

static inline NSDateFormatter *LMCivilFormatter(void) {
    NSDateFormatter *formatter=[[[NSDateFormatter alloc] init] autorelease];
    [formatter setLocale:[NSLocale currentLocale]];
    [formatter setDateStyle:NSDateFormatterShortStyle];
    [formatter setTimeZone:[NSTimeZone timeZoneForSecondsFromGMT:0]];
    [formatter setLenient:NO];
    return formatter;
}

static inline NSCalendarDate *LMParseCivilDay(NSString *input) {
    NSString *s=[input stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    int y,m,d,n=0;
    if ([s length]==10 && [s characterAtIndex:4]=='-' && [s characterAtIndex:7]=='-') {
        for (NSUInteger i=0;i<10;i++) {
            if (i==4 || i==7) continue;
            unichar ch=[s characterAtIndex:i];
            if (ch<'0' || ch>'9') return nil;
        }
    }
    if ([s length]==10 && sscanf([s UTF8String],"%4d-%2d-%2d%n",&y,&m,&d,&n)==3 && n==10)
        return LMCivilDay(y,m,d);
    NSDateFormatter *formatter=LMCivilFormatter();
    NSDate *date=[formatter dateFromString:s];
    // Some formatters accept a valid prefix and ignore the trailing input.
    if (!date || ![[formatter stringFromDate:date] isEqual:s]) return nil;
    return LMInZone(date,[formatter timeZone]);
}

static inline NSArray *LMWallTimes(NSCalendarDate *day, NSInteger hour, NSInteger minute, NSTimeZone *zone) {
    NSMutableArray *times=[NSMutableArray array];
    if (!day || !zone || hour<0 || hour>23 || minute<0 || minute>59) return times;
    NSDate *wall=[LMCivilDay([day yearOfCommonEra],[day monthOfYear],[day dayOfMonth])
        addTimeInterval:hour*3600+minute*60];
    // Sample both sides of the transition. Round-trip every offset, including
    // half-hour transitions and skipped days. Never let a formatter pick a fold.
    for (int i=-1;i<=1;i++) {
        NSInteger offset=[zone secondsFromGMTForDate:[wall addTimeInterval:i*86400]];
        NSDate *candidate=[wall addTimeInterval:-offset];
        if ([zone secondsFromGMTForDate:candidate]==offset && ![times containsObject:candidate])
            [times addObject:LMInZone(candidate,zone)];
    }
    [times sortUsingSelector:@selector(compare:)];
    return times;
}

static inline NSString *LMUTCOffset(NSCalendarDate *date) {
    int offset=(int)[[date timeZone] secondsFromGMTForDate:date];
    return [NSString stringWithFormat:@"UTC%c%02d:%02d",offset<0?'-':'+',abs(offset)/3600,abs(offset)/60%60];
}

// Import LumenDate.inc once. Present over the owner's content, never in a
// separate popup window. The target reads civilDay only on explicit acceptance.
@interface LMDatePicker : NSView <LMAccessibleCollection> {
    NSCalendarDate *cursor, *first;
    NSView *invoker;
    id target;
    SEL action;
    NSRect panel;
    CGFloat slot;
}
- (void)openFrom:(NSView *)view day:(NSCalendarDate *)day target:(id)owner action:(SEL)selector;
- (NSCalendarDate *)civilDay;
@end
