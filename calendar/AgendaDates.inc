// SPDX-License-Identifier: GPL-2.0-or-later
// Days and clock times shared by Calendar's window and its reminders.
#define CalendarLog(...) do { if (!getenv("LUMEN_INSTALLED") || getenv("LUMEN_FIXTURE_LOG")) NSLog(__VA_ARGS__); } while (0)

static NSCalendarDate *shift(NSCalendarDate *day, NSInteger months, NSInteger days) {
    return [day dateByAddingYears:0 months:months days:days hours:0 minutes:0 seconds:0];
}

static NSCalendarDate *atDate(NSCalendarDate *day, NSInteger number, NSInteger hour, NSInteger minute) {
    return [NSCalendarDate dateWithYear:[day yearOfCommonEra] month:[day monthOfYear] day:number
      hour:hour minute:minute second:0 timeZone:[NSTimeZone localTimeZone]];
}

static BOOL sameDay(NSCalendarDate *a, NSCalendarDate *b) {
    return [a dayOfCommonEra]==[b dayOfCommonEra];
}

static NSCalendarDate *midnight(NSCalendarDate *day) {
    return atDate(day,[day dayOfMonth],0,0);
}

static NSString *isoDay(NSCalendarDate *day) {
    return [NSString stringWithFormat:@"%04ld-%02ld-%02ld",(long)[day yearOfCommonEra],(long)[day monthOfYear],(long)[day dayOfMonth]];
}

// A detached date of a repeating local event is an event of its own in the same store, with this
// UID. Only its original date is shadowed. Removing it reveals the unmodified rule again.
static NSString *occurrenceUID(id event, NSCalendarDate *day) {
    return [NSString stringWithFormat:@"LumenOccurrence-%@-%@",isoDay(day),[event UID]];
}

static NSString *clockText(NSCalendarDate *date) { return LMFormatTime(date,nil,NO); }

// "9:00 – 10:00"
static NSString *timeRange(NSCalendarDate *start, int minutes, BOOL allDay) {
    if (allDay) return @"All day";
    if (minutes<=0) return clockText(start);
    return [NSString stringWithFormat:@"%@ – %@",clockText(start),
        clockText([start dateByAddingYears:0 months:0 days:0 hours:0 minutes:minutes seconds:0])];
}
