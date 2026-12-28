// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#import "../kit/LumenKit.h"
#import "../kit/LumenIcons.h"
#import "../kit/LumenChoice.h"
#import "../kit/LumenDate.inc"
#import "../kit/LumenFormats.h"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenTransition.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenLayout.h"
#import "../kit/LumenLifetime.inc"
#import "../kit/LumenCheckpoint.inc"
#define LUMEN_PRINT_EXTERNAL_PROGRESS 1
#import "../kit/LumenPrint.inc"
#import "../kit/LumenLoad.inc"
#import "../kit/LumenSend.inc"
#import "../kit/GoogleView.h"
#import "../kit/AccountClient.h"
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
#import "LMAgendaStore.h"
#include "LMAgendaStore.inc"
#include "AgendaNotify.inc"

#define CalendarLog(...) do { if (!getenv("LUMEN_INSTALLED") || getenv("LUMEN_FIXTURE_LOG")) NSLog(__VA_ARGS__); } while (0)

static const int paper=0xffffff, rule=0xe5e8ee;
static const int ink=0x252934, muted=0x656b78, light=0x838996, red=0xd63e4c;
static const CGFloat timeGutter=58, hourHeight=56;

typedef enum { AgendaMonthView=0, AgendaWeekView=1, AgendaDayView=2, AgendaListView=3 } AgendaViewMode;

// The preview build and its tests ship three demo calendars.
static NSArray *legacyCalendarNames(void) {
    return [NSArray arrayWithObjects:@"Studio", @"Personal", @"Travel", nil];
}

static NSCalendarDate *shift(NSCalendarDate *day, NSInteger months, NSInteger days) {
    return [day dateByAddingYears:0 months:months days:days hours:0 minutes:0 seconds:0];
}

static NSCalendarDate *atDate(NSCalendarDate *day, NSInteger number, NSInteger hour, NSInteger minute) {
    return [NSCalendarDate dateWithYear:[day yearOfCommonEra] month:[day monthOfYear] day:number
      hour:hour minute:minute second:0 timeZone:[NSTimeZone localTimeZone]];
}

static NSString *format(NSCalendarDate *day, NSString *pattern) {
    return [day descriptionWithCalendarFormat:pattern];
}

static BOOL sameDay(NSCalendarDate *a, NSCalendarDate *b) {
    return [a dayOfCommonEra]==[b dayOfCommonEra];
}

static NSCalendarDate *midnight(NSCalendarDate *day) {
    return atDate(day,[day dayOfMonth],0,0);
}

static NSCalendarDate *calDate(NSTimeInterval seconds) {
    NSCalendarDate *date=[[[NSCalendarDate alloc] initWithTimeIntervalSinceReferenceDate:seconds-NSTimeIntervalSince1970] autorelease];
    [date setTimeZone:[NSTimeZone localTimeZone]];
    return date;
}

static NSCalendarDate *parseDay(NSString *text) {
    NSCalendarDate *day=LMParseCivilDay(text);
    return day && [day yearOfCommonEra]>=1900 && [day yearOfCommonEra]<=2200 ? midnight(day):nil;
}

static NSString *isoDay(NSCalendarDate *day) {
    return [NSString stringWithFormat:@"%04ld-%02ld-%02ld",(long)[day yearOfCommonEra],(long)[day monthOfYear],(long)[day dayOfMonth]];
}

static NSString *isoMoment(NSCalendarDate *date) {
    int offset=(int)[[date timeZone] secondsFromGMTForDate:date];
    char sign=offset<0?'-':'+';
    offset=abs(offset);
    return [NSString stringWithFormat:@"%@T%02ld:%02ld:%02ld%c%02d:%02d",isoDay(date),(long)[date hourOfDay],
        (long)[date minuteOfHour],(long)[date secondOfMinute],sign,offset/3600,(offset%3600)/60];
}

typedef struct { int mark, fill, text, selected, darkText; } CalendarPalette;
static const CalendarPalette palettes[]={
    {0x507ed1,0xeaf1ff,0x2c5194,0xd8e6fc,0xe1efff},
    {0xae67bd,0xf5eafa,0x704280,0xeedaf7,0xf5e6ff},
    {0x3c9b81,0xe6f4ef,0x266e5b,0xd6ece4,0xd9fff0},
    {0xd9822b,0xfdf1e3,0x8a4f10,0xf9e1c4,0xffeed8},
    {0xd0506e,0xfdeaf0,0x8e2a45,0xf8d5e0,0xffe3ec},
    {0x2b9db8,0xe3f4f8,0x17687d,0xcbe9f1,0xd6f6ff},
    {0x7d8f2c,0xf0f4df,0x56631a,0xe3ebc2,0xf1f8d0},
    {0x6a5fd0,0xeeecfb,0x453b9a,0xdcd8f6,0xebe8ff},
    {0xb5703a,0xf6ece4,0x7a4620,0xecd9c8,0xfae9d8},
    {0x667389,0xeceff3,0x434d5e,0xdce1e8,0xe4e9f1}
};
#define PaletteCount (sizeof(palettes)/sizeof(*palettes))

static int eventLabelColor(CalendarPalette palette) {
    return LMIsDark() ? palette.darkText : palette.text;
}

// Calendar colors and online visibility are remembered per calendar key.
static NSString *const kColorsKey=@"LumenCalendarColors", *const kHiddenKey=@"LumenCalendarHidden";
static NSMutableDictionary *colorMap(void) {
    static NSMutableDictionary *map=nil;
    if (!map) {
        NSDictionary *saved=[[NSUserDefaults standardUserDefaults] dictionaryForKey:kColorsKey];
        map=[[NSMutableDictionary alloc] initWithDictionary:saved?:[NSDictionary dictionary]];
    }
    return map;
}

static NSString *storeDisplayName(id store) {
    return [store description];
}

static NSUInteger colorIndexForKey(NSString *key, NSIndexSet *reserved) {
    if ([key hasPrefix:@"local:"]) {
        NSUInteger legacy=[legacyCalendarNames() indexOfObject:[key substringFromIndex:6]];
        if (legacy!=NSNotFound && ![colorMap() objectForKey:key]) return legacy;
        if (legacy==NSNotFound && ![LMAccountClient available]) return 0;
    }
    NSNumber *known=[colorMap() objectForKey:key];
    if (known) return [known unsignedIntegerValue]%PaletteCount;
    NSUInteger counts[PaletteCount]={0};
    for (NSNumber *number in [colorMap() allValues]) counts[[number unsignedIntegerValue]%PaletteCount]++;
    for (NSUInteger i=0;i<PaletteCount;i++) if ([reserved containsIndex:i]) counts[i]++;
    NSUInteger best=0;
    for (NSUInteger i=1;i<PaletteCount;i++) if (counts[i]<counts[best]) best=i;
    [colorMap() setObject:[NSNumber numberWithUnsignedInteger:best] forKey:key];
    [[NSUserDefaults standardUserDefaults] setObject:colorMap() forKey:kColorsKey];
    return best;
}

static void setColorIndexForKey(NSString *key, NSUInteger index) {
    [colorMap() setObject:[NSNumber numberWithUnsignedInteger:index%PaletteCount] forKey:key];
    [[NSUserDefaults standardUserDefaults] setObject:colorMap() forKey:kColorsKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

static BOOL storeHiddenKey(NSString *key, BOOL set, BOOL hide) {
    NSMutableArray *hidden=[NSMutableArray arrayWithArray:[[NSUserDefaults standardUserDefaults] arrayForKey:kHiddenKey]?:[NSArray array]];
    BOOL present=[hidden containsObject:key];
    if (!set) return present;
    if (hide && !present) [hidden addObject:key];
    if (!hide && present) [hidden removeObject:key];
    [[NSUserDefaults standardUserDefaults] setObject:hidden forKey:kHiddenKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
    return hide;
}

// SimpleAgenda stores a rule on a single Event. A detached local occurrence
// has a deterministic UID in that same store. Only its original date is
// shadowed. Removing the exception reveals the unmodified rule again.
static NSString *occurrenceUID(id event, NSCalendarDate *day) {
    return [NSString stringWithFormat:@"LumenOccurrence-%@-%@",isoDay(day),[event UID]];
}

// ---- Unified calendar entries and events ----

@interface AgendaCalendar : NSObject {
@public
    NSString *key, *name, *account, *status, *kind, *error;
    BOOL online, readonly, loading, loaded, hidden;
    NSUInteger sid, colorIndex;
    id store;
    NSMutableArray *pending;
    NSDictionary *byDay;
    NSUInteger offset, pages;
    NSTimeInterval requestStart, requestEnd, loadedStart, loadedEnd;
}
- (BOOL)visible;
- (void)setVisible:(BOOL)visible;
- (BOOL)writable;
@end

@interface AgendaItem : NSObject {
@public
    id event;
    NSDictionary *row;
    AgendaCalendar *calendar;
    NSString *itemKey, *rowTitle, *rowLocation, *rowNotes;
    NSCalendarDate *rowStart;
    int rowMinutes;
    BOOL rowAllDay, rowRestricted;
}
+ (AgendaItem *)localEvent:(id)event;
+ (AgendaItem *)onlineRow:(NSDictionary *)row calendar:(AgendaCalendar *)calendar;
- (BOOL)isOnline;
- (BOOL)editable;
- (BOOL)restricted;
- (id)event;
- (NSDictionary *)row;
- (AgendaCalendar *)calendar;
- (NSString *)summary;
- (BOOL)allDay;
- (BOOL)hasAlarms;
- (NSCalendarDate *)start;
- (int)durationMinutes;
- (NSString *)location;
- (NSString *)notes;
- (NSString *)calendarKey;
- (NSString *)calendarName;
- (NSString *)accountName;
- (NSString *)itemKey;
- (NSString *)recordID;
- (NSUInteger)colorIndex;
- (BOOL)occursOnDay:(NSCalendarDate *)day;
- (int)startMinuteOnDay:(NSCalendarDate *)day;
- (int)endMinuteOnDay:(NSCalendarDate *)day;
@end

static CalendarPalette itemPalette(AgendaItem *item) {
    return palettes[[item colorIndex]%PaletteCount];
}

@implementation AgendaCalendar
- (void)dealloc {
    [key release]; [name release]; [account release]; [status release]; [kind release]; [error release];
    [pending release]; [byDay release];
    [super dealloc];
}
- (BOOL)visible {
    return online ? !hidden : [store displayed];
}
- (void)setVisible:(BOOL)visible {
    if (online) { hidden=!visible; storeHiddenKey(key,YES,hidden); }
    else [store setDisplayed:visible];
}
- (BOOL)writable {
    if (online) return !readonly;
    return ![store respondsToSelector:@selector(writable)] || [store writable];
}
@end

@implementation AgendaItem
+ (AgendaItem *)localEvent:(id)event {
    AgendaItem *item=[[[AgendaItem alloc] init] autorelease];
    item->event=[event retain];
    NSString *uid=[event UID];
    item->itemKey=[[NSString stringWithFormat:@"local:%@:%@",[event store],uid?:[NSString stringWithFormat:@"%p",event]] retain];
    return item;
}
+ (AgendaItem *)onlineRow:(NSDictionary *)row calendar:(AgendaCalendar *)calendar {
    NSString *identifier=[row objectForKey:@"id"];
    if (![identifier isKindOfClass:[NSString class]]) return nil;
    AgendaItem *item=[[[AgendaItem alloc] init] autorelease];
    item->row=[row retain];
    item->calendar=calendar;
    item->itemKey=[[NSString stringWithFormat:@"%@\x1f%@",calendar->key,identifier] retain];
    NSArray *values=[row objectForKey:@"values"];
    if (![values isKindOfClass:[NSArray class]]) values=[NSArray array];
    NSString *title=[row objectForKey:@"title"];
    if (![title isKindOfClass:[NSString class]] || ![title length])
        title=[values count] && [[values objectAtIndex:0] isKindOfClass:[NSString class]]?[values objectAtIndex:0]:@"";
    item->rowTitle=[([title length]?title:@"(No title)") retain];
    NSString *where=[values count]>3 ? [values objectAtIndex:3] : nil;
    item->rowLocation=[([where isKindOfClass:[NSString class]]?where:@"") retain];
    NSString *detail=[row objectForKey:@"detail"];
    item->rowNotes=[([detail isKindOfClass:[NSString class]]?detail:@"") retain];
    item->rowRestricted=[[row objectForKey:@"restricted"] boolValue];
    item->rowAllDay=[[row objectForKey:@"allDay"] boolValue];
    NSTimeInterval from=[[row objectForKey:@"start"] doubleValue], to=[[row objectForKey:@"end"] doubleValue];
    if (item->rowAllDay) {
        NSCalendarDate *first=[values count]>1 && [[values objectAtIndex:1] isKindOfClass:[NSString class]]?parseDay([values objectAtIndex:1]):nil;
        NSCalendarDate *last=[values count]>2 && [[values objectAtIndex:2] isKindOfClass:[NSString class]]?parseDay([values objectAtIndex:2]):nil;
        if (!first) first=midnight(calDate(from));
        if (!last) last=midnight(calDate(to));
        NSInteger days=[last dayOfCommonEra]-[first dayOfCommonEra];
        if (days<1) days=1;
        item->rowStart=[first retain];
        item->rowMinutes=(int)MIN(days,3660)*1440;
    } else {
        item->rowStart=[calDate(from) retain];
        item->rowMinutes=to>from ? (int)MIN((to-from)/60.0,3660*1440) : 0;
    }
    return item;
}
- (void)dealloc {
    [event release]; [row release]; [itemKey release]; [rowTitle release]; [rowLocation release];
    [rowNotes release]; [rowStart release];
    [super dealloc];
}
- (BOOL)isEqual:(id)other {
    return other==self || ([other isKindOfClass:[AgendaItem class]] && [itemKey isEqual:((AgendaItem *)other)->itemKey]);
}
- (NSUInteger)hash { return [itemKey hash]; }
- (BOOL)isOnline { return row!=nil; }
- (BOOL)restricted { return rowRestricted; }
- (BOOL)editable { return !row || (!rowRestricted && !calendar->readonly); }
- (id)event { return event; }
- (NSDictionary *)row { return row; }
- (AgendaCalendar *)calendar { return calendar; }
- (NSString *)summary { return row?rowTitle:[event summary]; }
- (BOOL)allDay { return row?rowAllDay:[event allDay]; }
- (BOOL)hasAlarms { return row?NO:[event hasAlarms]; }
- (NSCalendarDate *)start { return rowStart?:[[(LMCalEvent *)event startDate] calendarDate]; }
- (int)durationMinutes {
    if (row) return rowMinutes;
    id value=[event valueForKey:@"duration"];
    return value?[value intValue]:0;
}
- (NSString *)location {
    if (row) return rowLocation;
    id value=[event valueForKey:@"location"];
    return [value isKindOfClass:[NSString class]]?value:@"";
}
- (NSString *)notes {
    if (row) return rowNotes;
    id raw=[event text];
    if ([raw isKindOfClass:[NSAttributedString class]]) return [raw string];
    if ([raw isKindOfClass:[NSString class]]) return raw;
    return @"";
}
- (NSString *)calendarKey {
    return row?calendar->key:[NSString stringWithFormat:@"local:%@",[[event store] description]];
}
- (NSString *)calendarName { return row?calendar->name:storeDisplayName([event store]); }
- (NSString *)accountName { return row?calendar->account:@""; }
- (NSString *)itemKey { return itemKey; }
// The iCalendar UID, or the account's own id. A whole series shares one.
- (NSString *)recordID { return (row?[row objectForKey:@"id"]:[event UID])?:@""; }
- (NSUInteger)colorIndex {
    if (row) return calendar->colorIndex;
    return colorIndexForKey([self calendarKey],nil);
}
- (BOOL)occursOnDay:(NSCalendarDate *)day {
    NSCalendarDate *first=midnight(day), *next=shift(first,0,1);
    NSCalendarDate *begin=[self start];
    if ([self allDay]) {
        NSCalendarDate *startDay=midnight(begin);
        NSCalendarDate *endDay=shift(startDay,0,MAX(1,[self durationMinutes]/1440));
        return [startDay compare:next]==NSOrderedAscending && [endDay compare:first]==NSOrderedDescending;
    }
    NSCalendarDate *finish=[begin dateByAddingYears:0 months:0 days:0 hours:0 minutes:[self durationMinutes] seconds:0];
    return [begin compare:next]==NSOrderedAscending && ([finish compare:first]==NSOrderedDescending || sameDay(begin,day));
}
- (int)startMinuteOnDay:(NSCalendarDate *)day {
    NSCalendarDate *begin=[self start];
    return sameDay(begin,day) ? (int)([begin hourOfDay]*60+[begin minuteOfHour]) : 0;
}
- (int)endMinuteOnDay:(NSCalendarDate *)day {
    NSCalendarDate *begin=[self start];
    NSCalendarDate *finish=[begin dateByAddingYears:0 months:0 days:0 hours:0 minutes:[self durationMinutes] seconds:0];
    if ([finish dayOfCommonEra]>[day dayOfCommonEra]) return 24*60;
    return (int)([finish hourOfDay]*60+[finish minuteOfHour]);
}
@end

static NSString *reminderLabelForOffset(double seconds) {
    NSInteger mins=(NSInteger)llround(-seconds/60.0);
    if (mins<=0) return @"At start";
    if (mins%1440==0) return [NSString stringWithFormat:@"%ldd before",(long)(mins/1440)];
    if (mins%60==0) return [NSString stringWithFormat:@"%ldh before",(long)(mins/60)];
    return [NSString stringWithFormat:@"%ldm before",(long)mins];
}

static NSString *reminderCompact(AgendaItem *item) {
    if (!item || ![item hasAlarms]) return nil;
    NSArray *alarms=[[item event] alarms];
    if (![alarms count]) return nil;
    id alarm=[alarms objectAtIndex:0];
    if ([alarm isAbsoluteTrigger]) return @"Alert";
    NSInteger mins=(NSInteger)llround(-[alarm relativeTrigger]/60.0);
    if (mins<=0) return @"At start";
    if (mins%1440==0) return [NSString stringWithFormat:@"%ldd",(long)(mins/1440)];
    if (mins%60==0) return [NSString stringWithFormat:@"%ldh",(long)(mins/60)];
    return [NSString stringWithFormat:@"%ldm",(long)mins];
}

static NSString *reminderSummary(AgendaItem *item) {
    if (!item || ![item hasAlarms]) return nil;
    NSArray *alarms=[[item event] alarms];
    if (![alarms count]) return nil;
    id alarm=[alarms objectAtIndex:0];
    if ([alarm isAbsoluteTrigger]) {
        id absDate=[alarm absoluteTrigger];
        if (absDate && [absDate respondsToSelector:@selector(calendarDate)])
            return LMFormatDateTime([absDate calendarDate],nil,0);
        return @"Scheduled";
    }
    return reminderLabelForOffset([alarm relativeTrigger]);
}

static NSInteger eventReminderMinutes(AgendaItem *item) {
    if (!item || ![item hasAlarms]) return -1;
    NSArray *alarms=[[item event] alarms];
    if (![alarms count]) return -1;
    id alarm=[alarms objectAtIndex:0];
    if ([alarm isAbsoluteTrigger]) return -2;
    return (NSInteger)llround(-[alarm relativeTrigger]/60.0);
}

static NSString *clockText(NSCalendarDate *date) { return LMFormatTime(date,nil,NO); }

static NSString *eventTime(AgendaItem *item) {
    return [item allDay] ? @"All day" : clockText([item start]);
}

static int eventDuration(AgendaItem *item) { return [item durationMinutes]; }
static NSString *eventLocation(AgendaItem *item) { return [item location]; }
static NSString *eventNotes(AgendaItem *item) { return [item notes]; }

static NSString *eventTimeRange(AgendaItem *item) {
    if ([item allDay]) return @"All day";
    NSCalendarDate *start=[item start];
    int dur=eventDuration(item);
    if (dur<=0) return eventTime(item);
    NSCalendarDate *end=[start dateByAddingYears:0 months:0 days:0 hours:0 minutes:dur seconds:0];
    return [NSString stringWithFormat:@"%@ – %@",clockText(start),clockText(end)];
}

static void seedCalendars(id manager, NSCalendarDate *month) {
    NSUserDefaults *defaults=[NSUserDefaults standardUserDefaults];
    if ([defaults boolForKey:@"LumenCalendarSeeded"]) return;
    struct { int day, hour, minute, duration, calendar; BOOL allDay; int reminderMinutes; const char *title, *location; } samples[]={
        {1,9,30,45,0,NO,0,"Studio planning","Studio 02"},
        {2,10,0,45,2,NO,30,"Train to Montréal","Central Station"},
        {3,16,30,60,1,NO,0,"Climbing session","The Junction"},
        {4,11,0,60,0,NO,15,"Design critique","Workshop"},
        {5,0,0,1440,1,YES,0,"Christmas market","Old Town"},
        {7,10,0,45,0,NO,0,"Monday stand-up","Studio 02"},
        {8,14,0,60,0,NO,0,"Photo selects","Editing Suite"},
        {10,9,0,30,1,NO,0,"Coffee with Maya","Juniper Coffee"},
        {11,0,0,1440,2,YES,0,"Montréal arrival","Montréal"},
        {12,15,0,60,1,NO,0,"Ceramics class","Clay Room"},
        {14,9,30,45,0,NO,15,"Creative review","Studio 02"},
        {14,12,30,60,1,NO,0,"Lunch with Nora","Juniper Café"},
        {14,16,0,30,0,NO,10,"Print check-in","Press Room"},
        {15,11,0,45,0,NO,15,"Website handoff","Studio 02"},
        {16,10,0,30,0,NO,0,"Team sync","Studio 02"},
        {17,18,30,90,1,NO,30,"Winter concert","Assembly Hall"},
        {18,0,0,1440,0,YES,0,"Studio off-site","North Workshop"},
        {19,10,0,60,2,NO,30,"Train to Hudson","Penn Station"},
        {21,9,30,45,0,NO,0,"Sprint planning","Studio 02"},
        {22,17,0,60,1,NO,0,"Dinner at Elise’s","Elise’s"},
        {23,14,0,60,0,NO,0,"Year-end review","Workshop"},
        {24,0,0,1440,1,YES,0,"Holiday break",""},
        {27,10,0,90,2,NO,60,"Cabin checkout","Pine House"},
        {28,10,0,45,0,NO,0,"January roadmap","Studio 02"},
        {29,18,0,90,1,NO,0,"Movie night","Rialto"},
        {30,11,30,45,0,NO,0,"Archive project files","Studio 02"},
        {33,9,30,45,0,NO,0,"Studio planning","Studio 02"}
    };
    for (NSUInteger i=0;i<sizeof(samples)/sizeof(*samples);i++) {
        NSCalendarDate *day=shift(month,0,samples[i].day-1);
        NSCalendarDate *start=atDate(day,[day dayOfMonth],samples[i].hour,samples[i].minute);
        NSString *title=[NSString stringWithUTF8String:samples[i].title];
        LMCalEvent *event=[[LMCalEvent alloc] initWithStartDate:[LMCalDate dateWithCalendarDate:start withTime:!samples[i].allDay]
            duration:samples[i].duration title:title];
        [event setAllDay:samples[i].allDay];
        [event setLocation:[NSString stringWithUTF8String:samples[i].location]];
        if (samples[i].reminderMinutes>0) {
            LMCalAlarm *alarm=[LMCalAlarm alarm];
            [alarm setRelativeTrigger:-(double)samples[i].reminderMinutes*60.0];
            [event addAlarm:alarm];
        }
        [[manager storeForName:[legacyCalendarNames() objectAtIndex:samples[i].calendar]] add:event];
        [event release];
    }
    [manager synchronise];
    [defaults setBool:YES forKey:@"LumenCalendarSeeded"];
    [defaults synchronize];
}

static id agendaDate(NSCalendarDate *date, BOOL time) {
    return [LMCalDate dateWithCalendarDate:date withTime:time];
}

static void miniBell(CGFloat x, CGFloat y, int color) {
    NSBezierPath *path=[NSBezierPath bezierPath];
    [path setLineWidth:1.15];
    [path setLineJoinStyle:NSRoundLineJoinStyle];
    [path setLineCapStyle:NSRoundLineCapStyle];
    [path moveToPoint:NSMakePoint(x+2,y+8)];
    [path lineToPoint:NSMakePoint(x+3,y+6.5)];
    [path lineToPoint:NSMakePoint(x+3,y+4)];
    [path curveToPoint:NSMakePoint(x+8,y+4) controlPoint1:NSMakePoint(x+3,y+1.2) controlPoint2:NSMakePoint(x+8,y+1.2)];
    [path lineToPoint:NSMakePoint(x+8,y+6.5)];
    [path lineToPoint:NSMakePoint(x+9,y+8)];
    [path lineToPoint:NSMakePoint(x+2,y+8)];
    [path moveToPoint:NSMakePoint(x+4.5,y+9.5)];
    [path lineToPoint:NSMakePoint(x+6.5,y+9.5)];
    [LMColor(color) setStroke];
    [path stroke];
}

// Marks events the account does not allow to be changed.
static void miniLock(CGFloat x, CGFloat y, int color) {
    NSBezierPath *path=[NSBezierPath bezierPath];
    [path setLineWidth:1.15];
    [path setLineJoinStyle:NSRoundLineJoinStyle];
    [path appendBezierPathWithRect:NSMakeRect(x+2,y+5,7,5)];
    [path moveToPoint:NSMakePoint(x+3.5,y+5)];
    [path lineToPoint:NSMakePoint(x+3.5,y+3.5)];
    [path curveToPoint:NSMakePoint(x+7.5,y+3.5) controlPoint1:NSMakePoint(x+3.5,y+0.4) controlPoint2:NSMakePoint(x+7.5,y+0.4)];
    [path lineToPoint:NSMakePoint(x+7.5,y+5)];
    [LMColor(color) setStroke];
    [path stroke];
}

static void wrappedLabel(NSString *text, CGFloat x, CGFloat y, CGFloat width, CGFloat height, CGFloat size, int hex) {
    if (![text length]) return;
    LMPalette p=LMPaletteCurrent();
    NSMutableParagraphStyle *style=[[[NSMutableParagraphStyle alloc] init] autorelease];
    [style setLineBreakMode:NSLineBreakByWordWrapping];
    NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:LMFont(size,NO),NSFontAttributeName,
        LMRawColor(LMMapForegroundHexForPalette(hex,&p)),NSForegroundColorAttributeName,style,NSParagraphStyleAttributeName,nil];
    [text drawInRect:NSMakeRect(x,y,width,height) withAttributes:attrs];
}

static void drawBellGlyph(NSRect iconBox, NSColor *strokeColor) {
    if (NSIsEmptyRect(iconBox) || !strokeColor) return;
    CGFloat scale=MIN(NSWidth(iconBox),NSHeight(iconBox))/LMSizeIcon;
    NSBezierPath *path=[NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint(10,2.8)];
    [path lineToPoint:NSMakePoint(10,4.2)];
    [path moveToPoint:NSMakePoint(5.8,8.5)];
    [path curveToPoint:NSMakePoint(14.2,8.5) controlPoint1:NSMakePoint(5.8,4.0) controlPoint2:NSMakePoint(14.2,4.0)];
    [path lineToPoint:NSMakePoint(14.2,12.2)];
    [path lineToPoint:NSMakePoint(16.0,14.2)];
    [path lineToPoint:NSMakePoint(4.0,14.2)];
    [path lineToPoint:NSMakePoint(5.8,12.2)];
    [path closePath];
    [path moveToPoint:NSMakePoint(8.2,16.2)];
    [path curveToPoint:NSMakePoint(11.8,16.2) controlPoint1:NSMakePoint(9.0,17.4) controlPoint2:NSMakePoint(11.0,17.4)];
    NSAffineTransform *transform=[NSAffineTransform transform];
    [transform translateXBy:NSMidX(iconBox) yBy:NSMidY(iconBox)];
    [transform scaleBy:scale];
    [transform translateXBy:-LMSizeIcon/2.0 yBy:-LMSizeIcon/2.0];
    [path transformUsingAffineTransform:transform];
    [path setLineWidth:LMStrokeIcon*scale];
    [path setLineJoinStyle:NSRoundLineJoinStyle];
    [path setLineCapStyle:NSRoundLineCapStyle];
    [NSGraphicsContext saveGraphicsState];
    [strokeColor setStroke];
    [path stroke];
    [NSGraphicsContext restoreGraphicsState];
}

static void drawCalendarChipGlyph(NSRect iconBox, NSColor *strokeColor) {
    if (NSIsEmptyRect(iconBox) || !strokeColor) return;
    CGFloat scale=MIN(NSWidth(iconBox),NSHeight(iconBox))/LMSizeIcon;
    NSBezierPath *path=[NSBezierPath bezierPath];
    [path appendBezierPathWithRoundedRect:NSMakeRect(3.2,4.8,13.6,12.2) xRadius:2.4 yRadius:2.4];
    [path moveToPoint:NSMakePoint(6.6,2.8)]; [path lineToPoint:NSMakePoint(6.6,6.4)];
    [path moveToPoint:NSMakePoint(13.4,2.8)]; [path lineToPoint:NSMakePoint(13.4,6.4)];
    [path moveToPoint:NSMakePoint(3.4,8.8)]; [path lineToPoint:NSMakePoint(16.6,8.8)];
    NSAffineTransform *transform=[NSAffineTransform transform];
    [transform translateXBy:NSMidX(iconBox) yBy:NSMidY(iconBox)];
    [transform scaleBy:scale];
    [transform translateXBy:-LMSizeIcon/2.0 yBy:-LMSizeIcon/2.0];
    [path transformUsingAffineTransform:transform];
    [path setLineWidth:1.55*scale];
    [path setLineJoinStyle:NSRoundLineJoinStyle];
    [path setLineCapStyle:NSRoundLineCapStyle];
    [NSGraphicsContext saveGraphicsState];
    [strokeColor setStroke];
    [path stroke];
    [NSGraphicsContext restoreGraphicsState];
}

@interface AgendaBarButton : LMBarButton {
@public
    BOOL drawsBell;
    BOOL badged;
}
@end
@implementation AgendaBarButton
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    if (!drawsBell && !badged) return;
    NSRect box=[self bounds];
    BOOL enabled=[self isEnabled];
    CGFloat press=MAX(0,motion.press.value);
    CGFloat iconScale=1.0-(LMReducedMotion()?0.0:LMSpringCompression*press);
    unsigned fg=!enabled?palette.disabledText:primary?palette.onAccent:
        barDestructive?palette.critical:marked?palette.accentText:palette.ink;
    if (drawsBell) {
        CGFloat side=LMSizeIcon*iconScale;
        NSRect iconBox=NSMakeRect(NSMidX(box)-side/2.0,NSMidY(box)-side/2.0,side,side);
        drawBellGlyph(iconBox,LMRawColor(fg));
    }
    if (badged && enabled) {
        BOOL rtl=LMViewIsRTL(self);
        CGFloat dotX=rtl?5.5:(NSWidth(box)-11.5);
        NSRect dot=NSMakeRect(dotX,5.5,6.0,6.0);
        [LMRawColor(marked?palette.accentSoft:palette.controlBg) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(dot,-1.2,-1.2)] fill];
        [LMRawColor(palette.accentFill) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
    }
}
@end

@interface AgendaModeSegmentButton : LMSegmentButton
@end
@implementation AgendaModeSegmentButton
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)canBecomeKeyView {
    NSView *parent=[self superview];
    if ([parent isKindOfClass:[LMSegments class]])
        return [(LMSegments *)parent selectedButton]==self && [super canBecomeKeyView];
    return [super canBecomeKeyView];
}
- (void)keyDown:(NSEvent *)event {
    NSString *s=[event charactersIgnoringModifiers];
    NSInteger key=[s length]?[s characterAtIndex:0]:0;
    BOOL rtl=LMViewIsRTL(self);
    NSInteger delta=0;
    if (key==NSLeftArrowFunctionKey) delta=rtl?1:-1;
    else if (key==NSRightArrowFunctionKey) delta=rtl?-1:1;
    else if (key==NSUpArrowFunctionKey) delta=-1;
    else if (key==NSDownArrowFunctionKey) delta=1;
    if (!delta) { [super keyDown:event]; return; }
    LMSegments *group=(LMSegments *)[self superview];
    NSInteger count=(NSInteger)[[group subviews] count];
    if (count<=0) return;
    NSInteger next=([self tag]+delta+count)%count;
    [(LMSegmentButton *)[group buttonAtIndex:next] accessibilityPerformPress];
}
@end

@interface AgendaModeSegments : LMSegments
- (void)acknowledgeModeShortcut;
- (void)refreshPalette;
@end
@implementation AgendaModeSegments
- (id)initWithFrame:(NSRect)frame labels:(NSArray *)labels target:(id)target action:(SEL)action {
    if (!(self=[super initWithFrame:frame])) return nil;
    receiver=target;
    command=action;
    for (NSString *label in labels) {
        AgendaModeSegmentButton *button=[[AgendaModeSegmentButton alloc] initWithFrame:NSZeroRect];
        [button setTag:[[self subviews] count]];
        [button setTitle:label];
        [button setFont:LMFont(LMTypeActionSize,NO)];
        [button setTarget:self];
        [button setAction:@selector(choose:)];
        [self addSubview:button];
        [button release];
    }
    [self resizeSubviewsWithOldSize:NSZeroSize];
    [self setSelectedIndex:0];
    return self;
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    NSUInteger count=[[self subviews] count];
    if (!count) return;
    BOOL rtl=LMViewIsRTL(self);
    NSRect bounds=[self bounds];
    CGFloat width=NSWidth(bounds)/count;
    for (NSUInteger i=0;i<count;i++) {
        NSRect logical=NSMakeRect(round(width*i),0,round(width*(i+1))-round(width*i),NSHeight(bounds));
        [[self buttonAtIndex:i] setFrame:LMLogicalRect(bounds,logical,rtl)];
    }
    [self setNeedsDisplay:YES];
}
- (void)refreshPalette {
    LMPalette pal=LMPaletteCurrent();
    for (AgendaModeSegmentButton *button in [self subviews])
        [button configure:[button title] label:[button title] selected:[button tag]==selected palette:pal];
    [self setNeedsDisplay:YES];
}
- (void)acknowledgeModeShortcut {
    NSButton *btn=[self selectedButton];
    if ([btn isKindOfClass:[LMBarButton class]]) [(LMBarButton *)btn acknowledgePress];
}
- (void)drawRect:(NSRect)dirtyRect {
    LMPalette p=LMPaletteCurrent();
    NSRect track=[self bounds];
    NSBezierPath *trackPath=[NSBezierPath bezierPathWithRoundedRect:track xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.segmentedBg) setFill];
    [trackPath fill];
    [LMRawColor(p.border) setStroke];
    [trackPath setLineWidth:LMStrokeRule];
    [trackPath stroke];
    NSRect target=NSInsetRect([[self selectedButton] frame],LMStrokeFocus,LMStrokeFocus);
    NSRect pill=LMSegmentMarkRect(&mark,self,track,target);
    if (NSWidth(pill)<2 || NSHeight(pill)<2) return;
    CGFloat stretch=NSWidth(target)>0?MAX(0,(NSWidth(pill)-NSWidth(target))/NSWidth(target)):0;
    CGFloat radius=LMInterpolateRadius(LMRadiusSelection,LMRadiusControlSelected,MIN(1.0,stretch*2.5));
    NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:pill xRadius:radius yRadius:radius];
    [LMRawColor(p.controlBg) setFill];
    [path fill];
    [LMRawColor(p.accentBorder) setStroke];
    [path setLineWidth:LMStrokeRule];
    [path stroke];
    CGFloat cueW=MIN(LMSpace6,MAX(0,NSWidth(pill)-LMSpace3));
    if (cueW>=LMStrokeFocus) {
        NSRect cue=NSMakeRect(floor(NSMidX(pill)-cueW*0.5),NSMaxY(pill)-LMStrokeFocus,cueW,LMStrokeFocus);
        [LMRawColor(p.accentText) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:cue xRadius:LMStrokeRule yRadius:LMStrokeRule] fill];
    }
}
@end

// Keep sync feedback click-through when integrated in the 48-unit header so
// dragging over the indicator still moves the window cleanly.
@interface AgendaSyncProgress : LMProgress
@end
@implementation AgendaSyncProgress
- (NSView *)hitTest:(NSPoint)point { return nil; }
@end

// ---- Online accounts ----

@interface NSObject (AgendaOnlineDelegate)
- (void)onlineChanged;
- (void)showToast:(NSString *)text error:(BOOL)failed;
@end

@interface AgendaAccounts : NSObject <LMAccountObserver> {
    LMAccountClient *client;
    id delegate;
    NSMutableArray *calendars;
    NSString *sourcesError;
    BOOL sourcesLoaded, sourcesLoading, forceFetch;
    NSTimeInterval rangeStart, rangeEnd;
    NSUInteger serial;
    NSMutableDictionary *writes;
    NSTimer *timer;
}
- (id)initWithDelegate:(id)owner;
- (void)connect;
- (void)reloadSources;
- (void)fetch:(AgendaCalendar *)calendar;
- (NSUInteger)countEvents:(AgendaCalendar *)calendar;
- (void)invalidate;
- (NSArray *)calendars;
- (NSString *)sourcesError;
- (BOOL)loadedSources;
- (BOOL)loading;
- (void)syncCountsDone:(NSUInteger *)outDone total:(NSUInteger *)outTotal;
- (void)setRangeFrom:(NSTimeInterval)start to:(NSTimeInterval)end;
- (void)refresh;
- (void)syncCalendar:(NSString *)key;
- (void)retryFailed;
- (NSArray *)itemsOn:(NSCalendarDate *)day;
- (BOOL)deletePending;
- (void)writeCalendar:(AgendaCalendar *)calendar action:(NSString *)action item:(AgendaItem *)item
    values:(NSArray *)values target:(id)target selector:(SEL)selector;
@end

// The hub reports a declined review through the error field. Treat that as a
// normal return to the current selection or editor, without refetching.
static BOOL reviewCancelled(NSDictionary *reply) {
    return [[reply objectForKey:@"error"] isEqual:@"Change cancelled."];
}

@implementation AgendaAccounts
- (id)initWithDelegate:(id)owner {
    if ((self=[super init])) {
        delegate=owner;
        client=[[LMAccountClient alloc] initWithService:@"calendar" target:self];
        calendars=[[NSMutableArray alloc] init];
        writes=[[NSMutableDictionary alloc] init];
    }
    return self;
}
- (void)dealloc {
    [self invalidate];
    [client release]; [calendars release]; [sourcesError release]; [writes release];
    [super dealloc];
}
- (void)invalidate {
    for (NSDictionary *job in [writes allValues]) [[job objectForKey:@"activity"] finish];
    delegate=nil;
    [timer invalidate]; timer=nil;
    [client invalidate];
}
- (NSArray *)calendars { return calendars; }
- (NSString *)sourcesError { return sourcesError; }
- (BOOL)loadedSources { return sourcesLoaded; }
- (BOOL)loading {
    if (sourcesLoading) return YES;
    for (AgendaCalendar *calendar in calendars) if (calendar->loading) return YES;
    return NO;
}
- (void)syncCountsDone:(NSUInteger *)outDone total:(NSUInteger *)outTotal {
    if (sourcesLoading && !sourcesLoaded) {
        if (outDone) *outDone=0;
        if (outTotal) *outTotal=0;
        return;
    }
    NSUInteger done=0, total=[calendars count];
    for (AgendaCalendar *calendar in calendars) {
        if (!calendar->loading && (calendar->loaded || calendar->error)) done++;
    }
    if (outDone) *outDone=done;
    if (outTotal) *outTotal=sourcesLoading?0:total;
}
- (void)connect {
    [self reloadSources];
    // Remote changes made elsewhere appear without a manual refresh.
    timer=[NSTimer scheduledTimerWithTimeInterval:300 target:self selector:@selector(refresh) userInfo:nil repeats:YES];
}
- (void)reloadSources {
    sourcesLoading=YES;
    [client request:[NSDictionary dictionaryWithObject:@"sources" forKey:@"op"] tag:@"sources"];
    [delegate onlineChanged];
}
- (void)setRangeFrom:(NSTimeInterval)start to:(NSTimeInterval)end {
    if (start==rangeStart && end==rangeEnd) return;
    rangeStart=start; rangeEnd=end;
    if (!sourcesLoaded) return;
    for (AgendaCalendar *calendar in calendars) [self fetch:calendar];
}
- (void)syncCalendar:(NSString *)key {
    if (![key length]) return;
    for (AgendaCalendar *calendar in calendars) {
        if (![calendar->key isEqual:key] || ![calendar visible]) continue;
        NSDictionary *request=[NSDictionary dictionaryWithObjectsAndKeys:@"sync",@"op",key,@"source",nil];
        [client request:request tag:@"sync"];
        break;
    }
}
- (void)refresh {
    forceFetch=YES;
    [self reloadSources];
}
- (void)retryFailed {
    BOOL again=sourcesError!=nil;
    for (AgendaCalendar *calendar in calendars) if (calendar->error) [self fetch:calendar];
    if (again) [self reloadSources]; else [delegate onlineChanged];
}
- (void)accountsChanged {
    CalendarLog(@"Calendar accounts changed");
    [self refresh];
}
- (void)sendList:(AgendaCalendar *)calendar {
    NSDictionary *request=[NSDictionary dictionaryWithObjectsAndKeys:@"list",@"op",calendar->key,@"source",
        [NSNumber numberWithUnsignedInteger:calendar->offset],@"offset",[NSNumber numberWithInt:2000],@"limit",
        [NSNumber numberWithLongLong:(long long)calendar->requestStart],@"start",
        [NSNumber numberWithLongLong:(long long)calendar->requestEnd],@"end",nil];
    [client request:request tag:[NSString stringWithFormat:@"list%lu",(unsigned long)calendar->sid]];
}
- (void)fetch:(AgendaCalendar *)calendar {
    if (rangeEnd<=rangeStart) return;
    calendar->requestStart=rangeStart; calendar->requestEnd=rangeEnd;
    calendar->offset=0; calendar->pages=0;
    [calendar->pending release]; calendar->pending=[[NSMutableArray alloc] init];
    calendar->loading=YES;
    [calendar->error release]; calendar->error=nil;
    CalendarLog(@"Calendar fetch %@ %@ to %@",calendar->name,format(calDate(rangeStart),@"%Y-%m-%d"),format(calDate(rangeEnd),@"%Y-%m-%d"));
    [self sendList:calendar];
    [delegate onlineChanged];
}
- (void)sourcesReply:(NSDictionary *)reply {
    sourcesLoading=NO;
    NSString *failure=[reply objectForKey:@"error"];
    NSArray *list=[reply objectForKey:@"sources"];
    if ([failure isKindOfClass:[NSString class]] || ![list isKindOfClass:[NSArray class]]) {
        [sourcesError release];
        sourcesError=[([failure isKindOfClass:[NSString class]]?failure:@"Couldn’t read your calendars from Online Accounts. Try again in a moment.") copy];
        CalendarLog(@"Calendar sources error: %@",sourcesError);
        [delegate onlineChanged];
        return;
    }
    [sourcesError release]; sourcesError=nil;
    NSMutableArray *fresh=[NSMutableArray array];
    BOOL force=forceFetch;
    forceFetch=NO;
    static NSUInteger nextSid=1;
    for (NSDictionary *source in list) {
        if (![source isKindOfClass:[NSDictionary class]]) continue;
        NSString *key=[source objectForKey:@"source"];
        if (![key isKindOfClass:[NSString class]] || ![key length]) continue;
        AgendaCalendar *calendar=nil;
        NSString *account=[source objectForKey:@"account"];
        if (![account isKindOfClass:[NSString class]]) account=@"";
        for (AgendaCalendar *known in calendars)
            if ([known->key isEqual:key] && [known->account isEqual:account]) { calendar=known; break; }
        if (!calendar) {
            calendar=[[[AgendaCalendar alloc] init] autorelease];
            calendar->online=YES; calendar->sid=nextSid++;
            calendar->key=[key copy];
            calendar->colorIndex=colorIndexForKey(key,nil);
            calendar->hidden=storeHiddenKey(key,NO,NO);
        }
        id value;
        [calendar->name release]; value=[source objectForKey:@"name"];
        calendar->name=[([value isKindOfClass:[NSString class]]&&[value length]?value:@"Calendar") copy];
        if (!calendar->account) calendar->account=[account copy];
        [calendar->status release]; value=[source objectForKey:@"status"];
        calendar->status=[([value isKindOfClass:[NSString class]]?value:@"") copy];
        [calendar->kind release]; value=[source objectForKey:@"kind"];
        calendar->kind=[([value isKindOfClass:[NSString class]]?value:@"") copy];
        calendar->readonly=[[source objectForKey:@"readonly"] boolValue];
        [fresh addObject:calendar];
    }
    [calendars setArray:fresh];
    sourcesLoaded=YES;
    CalendarLog(@"Calendar sources: %lu",(unsigned long)[calendars count]);
    for (AgendaCalendar *calendar in calendars) {
        if (force || !calendar->loaded || calendar->loadedStart!=rangeStart || calendar->loadedEnd!=rangeEnd) [self fetch:calendar];
    }
    [delegate onlineChanged];
}
- (void)commit:(AgendaCalendar *)calendar {
    NSMutableDictionary *days=[NSMutableDictionary dictionary];
    NSInteger from=[calDate(calendar->requestStart) dayOfCommonEra], to=[calDate(calendar->requestEnd-1) dayOfCommonEra];
    for (AgendaItem *item in calendar->pending) {
        NSCalendarDate *begin=[item start];
        NSInteger first=[begin dayOfCommonEra];
        NSCalendarDate *finish=[begin dateByAddingYears:0 months:0 days:0 hours:0 minutes:MAX(0,[item durationMinutes]-([item allDay]?0:1)) seconds:0];
        NSInteger last=[item allDay]?first+MAX(1,[item durationMinutes]/1440)-1:[finish dayOfCommonEra];
        if (first<from) first=from;
        if (last>to) last=to;
        for (NSInteger day=first;day<=last;day++) {
            NSNumber *key=[NSNumber numberWithInteger:day];
            NSMutableArray *list=[days objectForKey:key];
            if (!list) { list=[NSMutableArray array]; [days setObject:list forKey:key]; }
            [list addObject:item];
        }
    }
    [calendar->byDay release]; calendar->byDay=[days retain];
    [calendar->pending release]; calendar->pending=nil;
    calendar->loadedStart=calendar->requestStart; calendar->loadedEnd=calendar->requestEnd;
    calendar->loaded=YES; calendar->loading=NO;
}
- (void)listReply:(NSDictionary *)reply tag:(NSString *)tag {
    NSUInteger sid=(NSUInteger)[[tag substringFromIndex:4] longLongValue];
    AgendaCalendar *calendar=nil;
    for (AgendaCalendar *known in calendars) if (known->sid==sid) { calendar=known; break; }
    if (!calendar) return;
    if ([reply objectForKey:@"readonly"]) calendar->readonly=[[reply objectForKey:@"readonly"] boolValue];
    NSString *failure=[reply objectForKey:@"error"];
    NSArray *rows=[reply objectForKey:@"rows"];
    if ([failure isKindOfClass:[NSString class]] || ![rows isKindOfClass:[NSArray class]]) {
        calendar->loading=NO;
        [calendar->error release];
        calendar->error=[([failure isKindOfClass:[NSString class]]?failure:@"Couldn’t read this calendar. Try again in a moment.") copy];
        [calendar->pending release]; calendar->pending=nil;
        CalendarLog(@"Calendar load failed: %@ — %@",calendar->name,calendar->error);
        [delegate onlineChanged];
        return;
    }
    for (NSDictionary *row in rows) {
        if (![row isKindOfClass:[NSDictionary class]]) continue;
        AgendaItem *item=[AgendaItem onlineRow:row calendar:calendar];
        if (item) [calendar->pending addObject:item];
    }
    if ([[reply objectForKey:@"more"] boolValue] && [rows count] && ++calendar->pages<100) {
        calendar->offset+=[rows count];
        [self sendList:calendar];
        return;
    }
    [self commit:calendar];
    CalendarLog(@"Calendar loaded %@: %lu events",calendar->name,(unsigned long)[self countEvents:calendar]);
    [delegate onlineChanged];
}
- (NSUInteger)countEvents:(AgendaCalendar *)calendar {
    NSMutableSet *seen=[NSMutableSet set];
    for (NSArray *list in [calendar->byDay allValues]) [seen addObjectsFromArray:list];
    return [seen count];
}
- (NSArray *)itemsOn:(NSCalendarDate *)day {
    NSNumber *key=[NSNumber numberWithInteger:[day dayOfCommonEra]];
    NSMutableArray *list=nil;
    for (AgendaCalendar *calendar in calendars) {
        NSArray *found=[calendar->byDay objectForKey:key];
        if (!found || ![calendar visible]) continue;
        if (!list) list=[NSMutableArray array];
        [list addObjectsFromArray:found];
    }
    return list;
}
// The account service owns the single confirmation window. Don't open a
// second one from a different surface while it is waiting for a decision.
- (BOOL)deletePending {
    for (NSDictionary *job in [writes allValues])
        if ([[job objectForKey:@"action"] isEqual:@"delete"]) return YES;
    return NO;
}
- (void)writeCalendar:(AgendaCalendar *)calendar action:(NSString *)action item:(AgendaItem *)item
    values:(NSArray *)values target:(id)target selector:(SEL)selector {
    // Save and Delete share one final check, including review replies
    // whose source may have been replaced while the editor was open.
    if (![calendars containsObject:calendar] || ![calendar writable] ||
        (item && ([item calendar]!=calendar || ![item editable] || ![[item row] objectForKey:@"version"]))) {
        [target performSelector:selector withObject:[NSDictionary dictionaryWithObject:
            @"The source or permissions changed. Reopen the event before continuing." forKey:@"error"]];
        return;
    }
    NSMutableDictionary *request=[NSMutableDictionary dictionaryWithObjectsAndKeys:@"write",@"op",
        calendar->key,@"source",action,@"action",nil];
    if (item) {
        [request setObject:[[item row] objectForKey:@"id"] forKey:@"id"];
        id version=[[item row] objectForKey:@"version"];
        if (version) [request setObject:version forKey:@"version"];
    }
#ifdef CALENDAR_DELIVERY_FIXTURE
    if ([action isEqual:@"fixtureUpdate"]) {
        [request setObject:values forKey:@"guests"];
        [request setObject:calendar->account forKey:@"account"];
    } else
#endif
    if (values) {
        [request setObject:values forKey:@"values"];
        [request setObject:[NSNumber numberWithBool:YES] forKey:@"calendarSave"];
    }
    NSString *tag=[NSString stringWithFormat:@"write%lu",(unsigned long)++serial];
    LMActivity *activity=[LMActivity begin:@"Updating Calendar" owner:delegate show:@selector(showCalendarActivity:) stop:NULL];
    [writes setObject:[NSDictionary dictionaryWithObjectsAndKeys:activity,@"activity",target?:[NSNull null],@"target",
        NSStringFromSelector(selector),@"selector",calendar,@"calendar",action,@"action",nil] forKey:tag];
    CalendarLog(@"Calendar write %@ in %@",action,calendar->name);
    [client request:request tag:tag];
}
- (void)writeReply:(NSDictionary *)reply tag:(NSString *)tag {
    NSDictionary *job=[[[writes objectForKey:tag] retain] autorelease];
    [writes removeObjectForKey:tag];
    if (!job) return;
    [[job objectForKey:@"activity"] finish];
    id target=[job objectForKey:@"target"];
    BOOL cancelled=reviewCancelled(reply);
    BOOL failed=[reply objectForKey:@"error"]!=nil;
#ifdef CALENDAR_DELIVERY_FIXTURE
    if ([[job objectForKey:@"action"] isEqual:@"fixtureUpdate"]) {
        [target performSelector:NSSelectorFromString([job objectForKey:@"selector"]) withObject:reply];
        return;
    }
#endif
    if (cancelled) CalendarLog(@"Calendar write cancelled");
    else CalendarLog(@"Calendar write %@: %@",failed?@"failed":@"accepted",failed?[reply objectForKey:@"error"]:[reply objectForKey:@"status"]);
    if (target!=(id)[NSNull null]) [target performSelector:NSSelectorFromString([job objectForKey:@"selector"]) withObject:reply];
    AgendaCalendar *calendar=[job objectForKey:@"calendar"];
    if (!cancelled && [calendars containsObject:calendar]) [self fetch:calendar];
}
- (void)accountReply:(NSDictionary *)reply tag:(NSString *)tag {
    if ([tag isEqualToString:@"sources"]) [self sourcesReply:reply];
    else if ([tag hasPrefix:@"list"]) [self listReply:reply tag:tag];
    else if ([tag hasPrefix:@"write"]) [self writeReply:reply tag:tag];
}
@end

typedef enum { PreviousPeriod, NextPeriod, GoToday, NewEvent } AgendaAction;

@class AgendaSurface, AgendaEventEditor, AgendaScheduleView, AgendaInspectorView;

@interface AgendaTimelineView : NSView {
    AgendaSurface *surface;
}
- (id)initWithSurface:(AgendaSurface *)owner;
@end

@interface AgendaScheduleView : NSView {
    AgendaSurface *surface;
    NSTrackingRectTag hoverTracking;
    NSInteger hoveredRow, pressedRow;
    LMSpring hoverWash, pressWash;
    NSTimeInterval hoverRequested;
}
- (id)initWithSurface:(AgendaSurface *)owner;
- (void)reloadLayout;
@end

@interface AgendaInspectorView : NSView {
    AgendaSurface *surface;
}
- (id)initWithSurface:(AgendaSurface *)owner;
@end

@interface AgendaActionBarView : NSView
@end

@interface AgendaRemindersPopover : NSView {
    AgendaSurface *surface;
    NSArray *upcoming;
    NSTrackingRectTag hoverTracking;
    NSInteger hoveredSpot;
    LMSpring hoverWash;
    NSTimeInterval hoverRequested;
}
- (id)initWithSurface:(AgendaSurface *)owner;
- (void)reloadUpcoming;
@end

@interface AgendaSurface : NSView <LMAccessibleCollection, LMTransitionLayout> {
    NSMutableArray *undoHistory, *redoHistory;
    NSSet *reviewedTrashTokens;
    NSDictionary *reviewedDeleteRecord;
    NSMutableDictionary *delivered, *snoozes;
    NSMutableArray *reminderQueue;
#ifdef CALENDAR_TEST_FIXTURES
    BOOL failNextSync, failTrashCleanup, failDraftSave;
    NSMutableDictionary *fixtureSchedule;
    NSTimeInterval fixtureLastPriority;
#endif
    NSMenuItem *trashMenu, *inspectorMenuItem;
    CGFloat side, toolbarBottom;
    NSRect detailPane;
    BOOL compact, splitToolbar, twoRowToolbar, agendaFocus;
    NSInteger filterIndex;
    AgendaModeSegments *modeSegments;
    LMBarButton *inspectorButton, *prevButton, *nextButton, *todayButton, *newEventButton;
    AgendaBarButton *reminderButton;
    LMBarButton *bannerSecondaryButton, *bannerPrimaryButton;
    LMRevealView *actionDrawer;
    AgendaActionBarView *actionBarContent;
    LMBarButton *editActionButton, *reminderActionButton, *deleteActionButton;
    LMTransition *actionTransition;
    BOOL actionDrawerOpen, actionTransitionReady;
    LMRevealView *inspectorDrawer;
    AgendaInspectorView *inspectorContent;
    LMBarButton *inspectorCloseButton, *inspectorEditButton, *inspectorReminderButton, *inspectorDeleteButton;
    LMTransition *inspectorTransition;
    BOOL inspectorVisible, inspectorOpenState, inspectorTransitionReady;
    LMTransition *modeTransition;
    CGFloat modeSettleOffset;
    AgendaSyncProgress *syncProgress;
    LMSpring haloX, haloY, haloW, haloH;
    BOOL haloReady;
    NSRect nextAnchor;
    NSTimeInterval requested;
    NSView *halo;
    NSString *hoveredSidebarKey, *pressedSidebarKey;
    LMSpring sidebarHoverWash, sidebarPressWash;
    NSTimeInterval sidebarRequested;
    id controller, manager;
    NSCalendarDate *today, *month, *selectedDay;
    NSDate *clockRead;
    AgendaItem *selectedEvent;
    AgendaViewMode viewMode;
    NSScrollView *sidebarScroll, *timelineScroll, *agendaViewScroll;
    AgendaTimelineView *timelineView;
    AgendaScheduleView *agendaScheduleView;
    AgendaRemindersPopover *remindersPopover;
    BOOL remindersOpen;
    AgendaNotifier *notifier;
    NSDictionary *activeReminder;
    AgendaItem *activeReminderEvent;
    NSString *activeReminderText;
    AgendaAccounts *accounts;
    NSString *toastText;
    BOOL toastFailed;
    NSMutableArray *eventEditors;
    NSMutableArray *appointmentEditors;
    LMCheckpoint *draftCheckpoint;
    NSMutableDictionary *savedDrafts;
    NSMutableArray *pendingOnlineDrafts;
    NSString *pendingDeleteItemKey;
    NSDictionary *pendingOpen;
    BOOL discardRecoveryOnQuit, closingMainWindow, restoredOnlineRangeFetch;
    NSMenuItem *locationAskMenuItem, *locationAlwaysMenuItem, *locationNeverMenuItem;
}
- (id)initWithFrame:(NSRect)frame controller:(id)anApp manager:(id)aManager day:(NSCalendarDate *)day;
- (void)recordChange:(id)event previous:(NSData *)previous name:(NSString *)name;
- (void)storeChanged:(NSNotification *)note;
- (void)formatsChanged:(NSNotification *)note;
- (void)updateTrash;
- (BOOL)saveTrash:(NSArray *)entries;
#ifdef CALENDAR_TEST_FIXTURES
- (void)fixtureReplaceAlarm:(id)original with:(id)replacement;
#endif
- (BOOL)replaceLocal:(id)live with:(id)candidate inStore:(id)store;
- (void)retriggerReminder:(NSDictionary *)request;
- (void)startClock;
- (void)clockReached:(id)sender;
- (void)drawSidebarContent;
- (void)updateSidebarHoverPoint:(NSPoint)winPt active:(BOOL)inside;
- (void)setSidebarPressedPoint:(NSPoint)winPt down:(BOOL)down;
- (NSRect)selectionFrame;
- (CGFloat)contentGridTop;
- (CGFloat)agendaRowHeight:(AgendaItem *)event;
- (CGFloat)dayHeight;
- (NSUInteger)eventCapacity;
- (void)alignSelection:(BOOL)animate;
- (void)editSelected;
- (void)toggleInspector:(id)sender;
- (void)closeInspector:(id)sender;
- (void)dismissReminderBanner;
- (void)snoozeReminderBanner;
- (void)deleteSelectedEvent:(id)sender;
- (NSArray *)reminderKey:(id)alarm event:(id)event;
- (void)raiseReminder:(id)alarm event:(id)ev occurrence:(NSCalendarDate *)occurrence;
- (void)presentReminder:(NSDictionary *)alert;
- (void)finishReminder:(NSDictionary *)alert;
- (void)snoozeReminder:(NSDictionary *)alert;
- (void)clearToast;
- (void)scrollTimelineToSensibleHour;
- (void)setCalendar:(AgendaCalendar *)calendar visible:(BOOL)visible;
- (void)selectDay:(NSCalendarDate *)day event:(AgendaItem *)event;
- (void)setViewMode:(AgendaViewMode)mode;
- (AgendaViewMode)viewMode;
- (NSCalendarDate *)today;
- (NSCalendarDate *)selectedDay;
- (NSCalendarDate *)month;
- (AgendaItem *)selectedEvent;
- (id)controller;
- (id)manager;
- (NSArray *)eventsOn:(NSCalendarDate *)day;
- (NSArray *)timedEventsOn:(NSCalendarDate *)day;
- (NSArray *)allDayEventsOn:(NSCalendarDate *)day;
- (NSCalendarDate *)weekStartFor:(NSCalendarDate *)day;
- (NSArray *)upcomingRemindersLimit:(NSUInteger)limit;
- (void)applyReminderMinutes:(NSInteger)minutes toEvent:(AgendaItem *)event;
- (void)openCustomAlarmsForSelected:(id)sender;
- (void)closeRemindersPopover;
- (void)timelineSelectDay:(NSCalendarDate *)day event:(AgendaItem *)event clickCount:(NSInteger)clicks minute:(NSInteger)minute;
- (void)openDay:(NSCalendarDate *)day;
- (AgendaAccounts *)accounts;
- (CGFloat)bannerHeight;
- (CGFloat)statusY;
- (void)layoutControls;
- (void)layoutControlsAnimatedInspector:(BOOL)animateInspector;
- (void)syncRange;
- (NSCalendarDate *)firstVisibleDay;
- (NSUInteger)weeksShown;
- (void)presentEditorFor:(AgendaItem *)item day:(NSCalendarDate *)day minute:(NSInteger)minute;
- (void)revealSelectedEvent;
- (void)showToast:(NSString *)text error:(BOOL)failed;
- (NSArray *)writableCalendars;
- (NSArray *)localCalendars;
- (BOOL)createLocalEventIn:(AgendaCalendar *)calendar title:(NSString *)title start:(NSCalendarDate *)start
    minutes:(int)minutes allDay:(BOOL)allDay location:(NSString *)location;
- (BOOL)importICSURLs:(NSArray *)urls;
- (BOOL)importICSTexts:(NSArray *)texts;
- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options;
- (BOOL)lumenActivateWithOptions:(NSDictionary *)options;
- (NSDictionary *)openEvent:(NSString *)identifier query:(NSString *)query date:(NSString *)date;
- (void)retryPendingOpen;
- (void)editorClosed:(AgendaEventEditor *)editor;
- (NSDictionary *)loadDraftMap;
- (BOOL)hasSavedDraftForKey:(NSString *)key;
- (BOOL)saveDraftFromEditor:(AgendaEventEditor *)editor synchronous:(BOOL)sync;
- (BOOL)clearDraftForKey:(NSString *)key;
- (BOOL)flushAllEditorDrafts;
- (BOOL)prepareSessionExit;
- (BOOL)validateSessionExit;
- (void)forceDiscardRecoveryAndTerminate;
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender;
- (void)applicationWillTerminate;
- (BOOL)prepareMainWindowClose;
- (void)restoreSavedDrafts;
- (void)setLocationSuggestionMenuAsk:(NSMenuItem *)askItem always:(NSMenuItem *)alwaysItem never:(NSMenuItem *)neverItem;
- (void)menuLocationAsk:(id)sender;
- (void)menuLocationAlways:(id)sender;
- (void)menuLocationNever:(id)sender;
- (BOOL)restorePendingOnlineDrafts;
- (BOOL)replaceLocal:(id)live with:(id)candidate inStore:(id)store;
- (void)recordChange:(id)event previous:(NSData *)previous name:(NSString *)name;
- (void)presentAppointmentEditorFor:(LMCalEvent *)event;
- (void)appointmentEditorClosed:(id)editor;
- (void)setInspectorMenuItem:(NSMenuItem *)item;
- (void)setTrashMenu:(NSMenuItem *)item;
- (void)printCalendar:(id)sender;
@end

@interface LMCalendarPrintSource : NSObject <LMPrintSource> {
@public
    NSString *jobTitle;
    NSString *monthLabel;
    NSString *yearLabel;
    NSArray *legendItems;
    NSArray *gridDays;
    NSUInteger weeksCount;
    LMTextPrintSource *agendaSource;
    NSInteger defaultOption;
}
@end

@implementation LMCalendarPrintSource
- (void)dealloc {
    [jobTitle release];
    [monthLabel release];
    [yearLabel release];
    [legendItems release];
    [gridDays release];
    [agendaSource release];
    [super dealloc];
}
- (NSString *)printJobTitle { return [jobTitle length] ? jobTitle : @"Calendar"; }
- (NSString *)appOptionLabel { return @"Format"; }
- (NSArray *)appOptionChoices { return [NSArray arrayWithObjects:@"Month Calendar", @"Agenda Schedule", nil]; }
- (NSInteger)defaultAppOptionIndex { return defaultOption; }
- (NSUInteger)printPageCountForSettings:(LMPrintSettings *)settings {
    if ([settings appOptionIndex] == 1) return [agendaSource printPageCountForSettings:settings];
    return 1;
}
static NSColor *calPrintHexColor(int hex, BOOL mono) {
    CGFloat r = ((hex >> 16) & 0xff) / 255.0;
    CGFloat g = ((hex >> 8) & 0xff) / 255.0;
    CGFloat b = (hex & 0xff) / 255.0;
    if (mono) {
        CGFloat lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
        return [NSColor colorWithCalibratedWhite:lum alpha:1.0];
    }
    return [NSColor colorWithCalibratedRed:r green:g blue:b alpha:1.0];
}
- (void)drawPrintPage:(NSUInteger)oneBasedPage inRect:(NSRect)paperRect settings:(LMPrintSettings *)settings {
    if ([settings appOptionIndex] == 1) {
        [agendaSource drawPrintPage:oneBasedPage inRect:paperRect settings:settings];
        return;
    }
    if (oneBasedPage != 1 || ![gridDays count]) return;
    BOOL mono = [settings monochrome];
    NSRect box = NSInsetRect(paperRect, 28.0, 28.0);
    if (NSWidth(box) < 120.0 || NSHeight(box) < 120.0) return;

    NSColor *inkCol = calPrintHexColor(0x1e2636, mono);
    NSColor *mutedCol = calPrintHexColor(0x5c687e, mono);
    NSColor *dimCol = calPrintHexColor(0x9ca3af, mono);
    NSColor *borderCol = [NSColor colorWithCalibratedWhite:0.82 alpha:1.0];
    NSColor *weekendBg = [NSColor colorWithCalibratedWhite:0.975 alpha:1.0];
    NSColor *otherMonthBg = [NSColor colorWithCalibratedWhite:0.955 alpha:1.0];

    // Header: Month Year on left, visible calendar legend on right
    CGFloat y = NSMinY(box);
    NSDictionary *mAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(20.0, YES), NSFontAttributeName, inkCol, NSForegroundColorAttributeName, nil];
    NSDictionary *yAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(20.0, NO), NSFontAttributeName, mutedCol, NSForegroundColorAttributeName, nil];
    NSSize ms = [monthLabel sizeWithAttributes:mAttrs];
    [monthLabel drawAtPoint:NSMakePoint(NSMinX(box), y) withAttributes:mAttrs];
    [yearLabel drawAtPoint:NSMakePoint(NSMinX(box) + ms.width + 7.0, y) withAttributes:yAttrs];

    NSDictionary *legAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(8.5, YES), NSFontAttributeName, mutedCol, NSForegroundColorAttributeName, nil];
    CGFloat legRight = NSMaxX(box);
    for (NSInteger li = (NSInteger)[legendItems count] - 1; li >= 0; li--) {
        NSDictionary *leg = [legendItems objectAtIndex:(NSUInteger)li];
        NSString *cname = [leg objectForKey:@"name"];
        int markHex = [[leg objectForKey:@"mark"] intValue];
        NSSize cs = [cname sizeWithAttributes:legAttrs];
        if (legRight - cs.width - 20.0 < NSMinX(box) + ms.width + 70.0) break;
        [cname drawAtPoint:NSMakePoint(legRight - cs.width, y + 7.0) withAttributes:legAttrs];
        [calPrintHexColor(markHex, mono) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(legRight - cs.width - 10.0, y + 9.5, 6.0, 6.0)] fill];
        legRight -= (cs.width + 20.0);
    }
    y += 30.0;

    // Weekday column headers
    static NSString *const wk[] = { @"SUN", @"MON", @"TUE", @"WED", @"THU", @"FRI", @"SAT" };
    CGFloat colW = NSWidth(box) / 7.0;
    NSDictionary *wkAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(8.5, YES), NSFontAttributeName, mutedCol, NSForegroundColorAttributeName, nil];
    for (int c = 0; c < 7; c++) {
        [wk[(c + LMWeekStart()) % 7] drawAtPoint:NSMakePoint(NSMinX(box) + c * colW + 5.0, y) withAttributes:wkAttrs];
    }
    y += 15.0;

    NSUInteger rows = MAX((NSUInteger)4, weeksCount);
    CGFloat gridH = MAX(80.0, NSMaxY(box) - y);
    CGFloat rowH = gridH / (CGFloat)rows;
    NSRect gridRect = NSMakeRect(NSMinX(box), y, NSWidth(box), gridH);

    NSDictionary *dayInAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(9.5, YES), NSFontAttributeName, inkCol, NSForegroundColorAttributeName, nil];
    NSDictionary *dayOutAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(9.5, NO), NSFontAttributeName, dimCol, NSForegroundColorAttributeName, nil];
    NSDictionary *moreAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(7.5, YES), NSFontAttributeName, mutedCol, NSForegroundColorAttributeName, nil];

    for (NSUInteger idx = 0; idx < [gridDays count] && idx < rows * 7; idx++) {
        NSDictionary *cell = [gridDays objectAtIndex:idx];
        NSUInteger c = idx % 7, r = idx / 7;
        NSRect cellRect = NSMakeRect(NSMinX(gridRect) + c * colW, NSMinY(gridRect) + r * rowH, colW, rowH);
        BOOL inMonth = [[cell objectForKey:@"inMonth"] boolValue];
        if (!inMonth) {
            [otherMonthBg setFill];
            NSRectFill(cellRect);
        } else if (c == 0 || c == 6) {
            [weekendBg setFill];
            NSRectFill(cellRect);
        }

        NSString *dayNum = [cell objectForKey:@"dayNumber"];
        [dayNum drawAtPoint:NSMakePoint(NSMinX(cellRect) + 5.0, NSMinY(cellRect) + 3.5)
             withAttributes:(inMonth ? dayInAttrs : dayOutAttrs)];

        NSArray *evs = [cell objectForKey:@"events"];
        CGFloat evY = NSMinY(cellRect) + 18.0;
        CGFloat pillH = 12.5;
        NSUInteger maxSlots = (rowH > 34.0) ? (NSUInteger)floor((rowH - 20.0) / (pillH + 2.0)) : 1;
        if (maxSlots < 1) maxSlots = 1;
        BOOL overflow = [evs count] > maxSlots;
        NSUInteger drawCount = overflow ? (maxSlots > 1 ? maxSlots - 1 : 0) : [evs count];

        for (NSUInteger ei = 0; ei < drawCount; ei++) {
            NSDictionary *ev = [evs objectAtIndex:ei];
            int fillHex = [[ev objectForKey:@"fill"] intValue];
            int textHex = [[ev objectForKey:@"text"] intValue];
            int markHex = [[ev objectForKey:@"mark"] intValue];
            NSRect pill = NSMakeRect(NSMinX(cellRect) + 3.0, evY, MAX(10.0, colW - 6.0), pillH);
            [calPrintHexColor(fillHex, mono) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:2.5 yRadius:2.5] fill];
            [calPrintHexColor(markHex, mono) setFill];
            NSRectFill(NSMakeRect(NSMinX(pill) + 1.5, NSMinY(pill) + 2.0, 2.0, pillH - 4.0));

            NSDictionary *evAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(7.5, YES), NSFontAttributeName,
                calPrintHexColor(textHex, mono), NSForegroundColorAttributeName, nil];
            NSString *evLabel = LMFit([ev objectForKey:@"label"], MAX(8.0, NSWidth(pill) - 7.0), evAttrs);
            [evLabel drawAtPoint:NSMakePoint(NSMinX(pill) + 5.5, NSMinY(pill) + 1.5) withAttributes:evAttrs];
            evY += pillH + 2.0;
        }
        if (overflow) {
            NSString *moreStr = [NSString stringWithFormat:@"+%lu more", (unsigned long)([evs count] - drawCount)];
            [moreStr drawAtPoint:NSMakePoint(NSMinX(cellRect) + 5.0, evY) withAttributes:moreAttrs];
        }
    }

    // Crisp outer & inner grid lines
    [borderCol setFill];
    for (NSUInteger r = 0; r <= rows; r++) {
        CGFloat ly = (r == rows) ? (NSMaxY(gridRect) - 0.5) : (NSMinY(gridRect) + r * rowH);
        NSRectFill(NSMakeRect(NSMinX(gridRect), ly, NSWidth(gridRect), 0.5));
    }
    for (NSUInteger c = 0; c <= 7; c++) {
        CGFloat lx = (c == 7) ? (NSMaxX(gridRect) - 0.5) : (NSMinX(gridRect) + c * colW);
        NSRectFill(NSMakeRect(lx, NSMinY(gridRect), 0.5, NSHeight(gridRect)));
    }
}
@end

static NSComparisonResult compareItems(AgendaItem *a, AgendaItem *b, void *context) {
    if ([a allDay]!=[b allDay]) return [a allDay]?NSOrderedAscending:NSOrderedDescending;
    int x=[a startMinuteOnDay:(NSCalendarDate *)context], y=[b startMinuteOnDay:(NSCalendarDate *)context];
    if (x!=y) return x<y?NSOrderedAscending:NSOrderedDescending;
    NSComparisonResult order=[[a start] compare:[b start]];
    return order==NSOrderedSame?[[a summary] compare:[b summary]]:order;
}

// A positioned timed event. Events past the lane limit collapse into one "+N" chip.
typedef struct {
    AgendaItem *event;
    int startMin;
    int endMin;
    NSUInteger lane;
    NSUInteger laneCount;
    NSUInteger overflow;
    CGFloat reserve;
} TimelineSlot;
static const CGFloat chipWidth=34;

// slots needs room for 2*count+1 entries; returns the number of entries written.
static NSUInteger layoutTimedEvents(NSArray *events, NSCalendarDate *day, NSUInteger maxLanes, TimelineSlot *slots) {
    NSUInteger count=[events count];
    for (NSUInteger i=0;i<count;i++) {
        AgendaItem *ev=[events objectAtIndex:i];
        int start=[ev startMinuteOnDay:day];
        int end=[ev endMinuteOnDay:day];
        if (end-start<25) end=start+30;
        if (end>24*60) end=24*60;
        if (start>=end) start=MAX(0,end-30);
        slots[i].event=ev;
        slots[i].startMin=start;
        slots[i].endMin=end;
        slots[i].lane=0;
        slots[i].laneCount=1;
        slots[i].overflow=0;
        slots[i].reserve=0;
    }
    NSUInteger total=count;
    NSUInteger i=0;
    while (i<count) {
        NSUInteger clusterEnd=i+1;
        int maxEnd=slots[i].endMin;
        while (clusterEnd<count && slots[clusterEnd].startMin<maxEnd) {
            if (slots[clusterEnd].endMin>maxEnd) maxEnd=slots[clusterEnd].endMin;
            clusterEnd++;
        }
        int laneEnds[64];
        NSUInteger numLanes=0;
        for (NSUInteger j=i;j<clusterEnd;j++) {
            NSUInteger chosen=numLanes;
            for (NSUInteger l=0;l<numLanes;l++) {
                if (laneEnds[l]<=slots[j].startMin) { chosen=l; break; }
            }
            if (chosen==numLanes && numLanes<64) numLanes++;
            if (chosen>=64) chosen=63;
            laneEnds[chosen]=slots[j].endMin;
            slots[j].lane=chosen;
        }
        BOOL crowded=numLanes>maxLanes;
        NSUInteger shown=crowded?MAX(1,maxLanes-1):numLanes;
        NSUInteger hidden=0;
        int chipStart=24*60;
        for (NSUInteger j=i;j<clusterEnd;j++) {
            if (crowded && slots[j].lane>=shown) {
                hidden++;
                chipStart=MIN(chipStart,slots[j].startMin);
                slots[j].event=nil;
            } else {
                slots[j].laneCount=MAX(1,shown);
                slots[j].reserve=crowded?chipWidth+4:0;
            }
        }
        if (hidden) {
            slots[total].event=nil;
            slots[total].startMin=chipStart;
            slots[total].endMin=MIN(24*60,chipStart+30);
            slots[total].lane=0;
            slots[total].laneCount=1;
            slots[total].overflow=hidden;
            slots[total].reserve=0;
            total++;
        }
        i=clusterEnd;
    }
    return total;
}

static NSRect slotRect(const TimelineSlot *slot, CGFloat colX, CGFloat colWidth) {
    if (slot->overflow) return NSMakeRect(colX+colWidth-5-chipWidth,(slot->startMin/60.0)*hourHeight+1,chipWidth,20);
    CGFloat laneW=(colWidth-10-slot->reserve)/slot->laneCount;
    CGFloat ex=colX+5+slot->lane*laneW;
    CGFloat ew=MAX(24,laneW-(slot->laneCount>1?3:0));
    CGFloat ey=(slot->startMin/60.0)*hourHeight+1;
    CGFloat eh=MAX(24,((slot->endMin-slot->startMin)/60.0)*hourHeight-2);
    return NSMakeRect(ex,ey,ew,eh);
}

// Lanes shown beside the "+N" chip; narrower columns show fewer overlapping events.
static NSUInteger timelineMaxLanes(CGFloat colWidth) {
    return MAX(2,MIN(8,(NSUInteger)(MAX(0,colWidth-10)/65)));
}

@implementation AgendaTimelineView
- (id)initWithSurface:(AgendaSurface *)owner {
    if ((self=[super initWithFrame:NSMakeRect(0,0,600,24*hourHeight)])) {
        surface=owner;
    }
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (NSUInteger)columnCount {
    return [surface viewMode]==AgendaWeekView?7:1;
}

- (NSCalendarDate *)dayForColumn:(NSUInteger)col {
    if ([surface viewMode]==AgendaWeekView)
        return shift([surface weekStartFor:[surface selectedDay]],0,(NSInteger)col);
    return [surface selectedDay];
}

- (void)drawRect:(NSRect)dirty {
    NSRect bounds=[self bounds];
    CGFloat width=NSWidth(bounds), height=NSHeight(bounds);
    NSUInteger cols=[self columnCount];
    CGFloat colWidth=(width-timeGutter)/cols;
    LMFill(bounds,paper,0);
    LMFill(NSMakeRect(0,0,timeGutter,height),0xfafbfd,0);

    // Subtle day column backgrounds
    LMPalette themePal=LMPaletteCurrent();
    for (NSUInteger c=0;c<cols;c++) {
        NSCalendarDate *day=[self dayForColumn:c];
        CGFloat x=timeGutter+c*colWidth;
        BOOL selected=sameDay(day,[surface selectedDay]);
        BOOL weekend=[day dayOfWeek]==0 || [day dayOfWeek]==6;
        if (cols==7 && selected) {
            if (themePal.dark) {
                [LMRawColor(LMMixHex(themePal.controlBg, themePal.surfaceAltBg, 0.55)) setFill];
                NSRectFill(NSMakeRect(x,0,colWidth,height));
            } else {
                LMFill(NSMakeRect(x,0,colWidth,height),0xfff9fa,0);
            }
        } else if (cols==7 && weekend) LMFill(NSMakeRect(x,0,colWidth,height),0xfcfcfd,0);
    }

    // Hour & half-hour grid lines + gutter labels
    for (int h=0;h<24;h++) {
        CGFloat y=h*hourHeight;
        LMLine(timeGutter,y+.5,width,y+.5,rule,1);
        LMLine(timeGutter,y+hourHeight/2+.5,width,y+hourHeight/2+.5,themePal.dark?0xe6eaf0:0xf2f4f8,1);
        if (h>0) LMLabel(LMFormatHour(h),8,y-7,timeGutter-14,10,NO,muted);
    }
    for (NSUInteger c=0;c<cols;c++) {
        CGFloat x=timeGutter+c*colWidth;
        LMLine(x+.5,0,x+.5,height,rule,1);
    }

    // Events per column
    BOOL dayMode=(cols==1);
    AgendaItem *sel=[surface selectedEvent];
    for (NSUInteger c=0;c<cols;c++) {
        NSCalendarDate *day=[self dayForColumn:c];
        NSArray *events=[surface timedEventsOn:day];
        TimelineSlot *slots=malloc(sizeof(TimelineSlot)*(2*[events count]+1));
        NSUInteger n=layoutTimedEvents(events,day,timelineMaxLanes(colWidth),slots);
        CGFloat colX=timeGutter+c*colWidth;
        for (NSUInteger i=0;i<n;i++) {
            NSRect card=slotRect(&slots[i],colX,colWidth);
            if (slots[i].overflow) {
                LMFill(card,0xd4dae4,6);
                LMFill(NSInsetRect(card,1,1),0xf2f4f8,5);
                LMLabel([NSString stringWithFormat:@"+%lu",(unsigned long)slots[i].overflow],NSMinX(card)+6,NSMinY(card)+3,NSWidth(card)-8,11,YES,muted);
                continue;
            }
            AgendaItem *ev=slots[i].event;
            if (!ev) continue;
            CalendarPalette pal=itemPalette(ev);
            CGFloat ex=NSMinX(card), ey=NSMinY(card), ew=NSWidth(card), eh=NSHeight(card);
            BOOL chosen=[ev isEqual:sel];
            if (chosen) LMFill(card,pal.mark,6);
            LMFill(chosen?NSInsetRect(card,1.5,1.5):card,chosen?pal.selected:pal.fill,chosen?5:6);
            LMFill(NSMakeRect(ex+3,ey+4,3.5,MAX(10,eh-8)),pal.mark,1.75);

            BOOL locked=[ev isOnline] && ![ev editable];
            BOOL hasBell=[ev hasAlarms] || locked;
            NSString *remText=dayMode?reminderSummary(ev):nil;
            CGFloat remW=remText?72:0;
            CGFloat textX=ex+11, textW=ew-(hasBell?(26+remW):16);
            LMLabel([ev summary],textX,ey+4,textW,dayMode?12.5:11,YES,eventLabelColor(pal));
            if (hasBell) {
                if (remText && ew>180) LMLabel(remText,ex+ew-remW-16,ey+5,remW-2,10.5,YES,pal.mark);
                if (locked) miniLock(ex+ew-15,ey+5,pal.mark); else miniBell(ex+ew-15,ey+5,pal.mark);
            }
            if (eh>=36) {
                NSString *loc=eventLocation(ev);
                NSString *sub=dayMode?eventTimeRange(ev):eventTime(ev);
                if ([loc length]) sub=[NSString stringWithFormat:@"%@  ·  %@",sub,loc];
                LMLabel(sub,textX,ey+(dayMode?22:19),ew-16,dayMode?11:10,NO,muted);
            }
            if (dayMode && eh>=58) {
                NSString *storeName=[ev calendarName];
                NSString *rem=reminderSummary(ev);
                NSString *meta=rem?[NSString stringWithFormat:@"%@  ·  Reminder: %@",storeName,rem]:storeName;
                if (locked) meta=[meta stringByAppendingString:@"  ·  Read only"];
                LMLabel(meta,textX,ey+39,ew-16,10.5,YES,pal.mark);
                NSString *notes=eventNotes(ev);
                if (eh>=80 && [notes length])
                    LMLabel(notes,textX,ey+57,ew-18,11,NO,ink);
            }
        }
        free(slots);
    }

    // Current time indicator line on Today
    NSCalendarDate *now=getenv("LUMEN_CALENDAR_TEST_DATE")
        ?[NSCalendarDate dateWithYear:2026 month:12 day:14 hour:10 minute:15 second:0 timeZone:[NSTimeZone localTimeZone]]
        :[NSCalendarDate calendarDate];
    CGFloat nowY=([now hourOfDay]+[now minuteOfHour]/60.0)*hourHeight;
    for (NSUInteger c=0;c<cols;c++) {
        if (sameDay([self dayForColumn:c],[surface today])) {
            CGFloat x=timeGutter+c*colWidth;
            LMFill(NSMakeRect(x-3,nowY-3.5,7,7),red,3.5);
            LMLine(x,nowY,x+colWidth,nowY,red,1.6);
            break;
        }
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt=[self convertPoint:[event locationInWindow] fromView:nil];
    if (pt.x<timeGutter) return;
    NSUInteger cols=[self columnCount];
    CGFloat colWidth=(NSWidth([self bounds])-timeGutter)/cols;
    NSUInteger col=MIN(cols-1,(NSUInteger)((pt.x-timeGutter)/colWidth));
    NSCalendarDate *day=[self dayForColumn:col];
    NSArray *events=[surface timedEventsOn:day];
    TimelineSlot *slots=malloc(sizeof(TimelineSlot)*(2*[events count]+1));
    NSUInteger n=layoutTimedEvents(events,day,timelineMaxLanes(colWidth),slots);
    CGFloat colX=timeGutter+col*colWidth;
    AgendaItem *hit=nil;
    BOOL chip=NO;
    for (NSUInteger i=0;i<n;i++) {
        if (!slots[i].event && !slots[i].overflow) continue;
        if (NSPointInRect(pt,slotRect(&slots[i],colX,colWidth))) {
            hit=slots[i].event;
            chip=slots[i].overflow>0;
            break;
        }
    }
    free(slots);
    if (chip) { [surface openDay:day]; return; }
    NSInteger minute=(NSInteger)((pt.y/hourHeight)*60.0);
    minute=(minute/30)*30;
    if (minute<0) minute=0;
    if (minute>23*60) minute=23*60;
    [surface timelineSelectDay:day event:hit clickCount:[event clickCount] minute:minute];
}
@end

@implementation AgendaActionBarView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    NSRect b=[self bounds];
    [LMRawColor(p.sidebarBg) setFill];
    NSRectFill(b);
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(LMSpace3,0,MAX(0,NSWidth(b)-2*LMSpace3),LMStrokeRule));
}
@end

@implementation AgendaInspectorView
- (id)initWithSurface:(AgendaSurface *)owner {
    if ((self=[super initWithFrame:NSMakeRect(0,0,LMLayoutInspector,400)])) {
        surface=owner;
    }
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    NSRect b=[self bounds];
    CGFloat w=NSWidth(b), h=NSHeight(b);
    BOOL rtl=LMViewIsRTL(self);
    [LMRawColor(p.controlBg) setFill];
    NSRectFill(b);
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(rtl?w-LMStrokeRule:0,0,LMStrokeRule,h));
    NSRectFill(NSMakeRect(LMSpace4,46,MAX(0,w-2*LMSpace4),LMStrokeRule));

    AgendaItem *sel=[surface selectedEvent];
    NSCalendarDate *day=[surface selectedDay];
    LMDrawLabel(sel?@"Event Inspector":@"Day Summary",
        LMLogicalRect(b,NSMakeRect(LMSpace4,14,w-72,22),rtl),
        LMFont(LMTypeActionSize,YES),LMRawColor(p.ink));

    if (!sel) {
        if (!day) return;
        LMDrawLabel(format(day,@"%A"),
            LMLogicalRect(b,NSMakeRect(LMSpace4,62,w-2*LMSpace4,18),rtl),
            LMFont(LMTypeCaptionSize,YES),LMRawColor(p.accentText));
        LMDrawLabel(LMFormatDate(day,nil,LMDateLong|LMDateYear),
            LMLogicalRect(b,NSMakeRect(LMSpace4,82,w-2*LMSpace4,26),rtl),
            LMFont(LMTypeHeadingSize,YES),LMRawColor(p.ink));
        NSArray *events=[surface eventsOn:day];
        NSString *countStr=[NSString stringWithFormat:@"%lu %@ scheduled",
            (unsigned long)[events count],[events count]==1?@"event":@"events"];
        LMDrawLabel(countStr,
            LMLogicalRect(b,NSMakeRect(LMSpace4,114,w-2*LMSpace4,20),rtl),
            LMFont(LMTypeLabelSize,NO),LMRawColor(p.muted));
        LMDrawLabel(@"Select an event to inspect its details, reminder, and actions.",
            LMLogicalRect(b,NSMakeRect(LMSpace4,146,w-2*LMSpace4,44),rtl),
            LMFont(LMTypeCaptionSize,NO),LMRawColor(p.muted));
        return;
    }

    CalendarPalette pal=itemPalette(sel);
    NSRect pill=LMLogicalRect(b,NSMakeRect(LMSpace4,62,10,10),rtl);
    LMFill(pill,pal.mark,5);
    NSString *calMeta=[[sel accountName] length]
        ?[NSString stringWithFormat:@"%@ · %@",[sel calendarName],[sel accountName]]
        :[sel calendarName];
    LMDrawLabel(calMeta,
        LMLogicalRect(b,NSMakeRect(LMSpace4+18,58,w-2*LMSpace4-18,18),rtl),
        LMFont(LMTypeCaptionSize,YES),LMRawColor(p.muted));

    wrappedLabel([sel summary],LMSpace4,84,w-2*LMSpace4,44,LMTypeHeadingSize,ink);

    CGFloat y=134;
    LMDrawLabel(@"WHEN",LMLogicalRect(b,NSMakeRect(LMSpace4,y,w-2*LMSpace4,16),rtl),
        LMFont(10.5,YES),LMRawColor(p.muted));
    y+=18;
    LMDrawLabel(LMFormatDate([sel start],nil,LMDateWeekday|LMDateLong|LMDateYear),
        LMLogicalRect(b,NSMakeRect(LMSpace4,y,w-2*LMSpace4,20),rtl),
        LMFont(LMTypeLabelSize,YES),LMRawColor(p.ink));
    y+=20;
    LMDrawLabel(eventTimeRange(sel),
        LMLogicalRect(b,NSMakeRect(LMSpace4,y,w-2*LMSpace4,18),rtl),
        LMFont(LMTypeCaptionSize,NO),LMRawColor(p.muted));
    y+=28;

    NSString *loc=eventLocation(sel);
    if ([loc length]) {
        LMDrawLabel(@"LOCATION",LMLogicalRect(b,NSMakeRect(LMSpace4,y,w-2*LMSpace4,16),rtl),
            LMFont(10.5,YES),LMRawColor(p.muted));
        y+=18;
        LMDrawLabel(loc,LMLogicalRect(b,NSMakeRect(LMSpace4,y,w-2*LMSpace4,20),rtl),
            LMFont(LMTypeLabelSize,NO),LMRawColor(p.ink));
        y+=28;
    }

    LMDrawLabel(@"REMINDER",LMLogicalRect(b,NSMakeRect(LMSpace4,y,w-2*LMSpace4,16),rtl),
        LMFont(10.5,YES),LMRawColor(p.muted));
    y+=18;
    NSString *rem=[sel isOnline]?@"Managed by online account":(reminderSummary(sel)?:@"None");
    LMDrawLabel(rem,LMLogicalRect(b,NSMakeRect(LMSpace4,y,w-2*LMSpace4,20),rtl),
        LMFont(LMTypeLabelSize,NO),LMRawColor(p.ink));
    y+=28;

    NSString *notes=eventNotes(sel);
    if ([notes length] && y+48<h-56) {
        LMDrawLabel(@"NOTES",LMLogicalRect(b,NSMakeRect(LMSpace4,y,w-2*LMSpace4,16),rtl),
            LMFont(10.5,YES),LMRawColor(p.muted));
        y+=18;
        wrappedLabel(notes,LMSpace4,y,w-2*LMSpace4,MAX(24,h-64-y),LMTypeCaptionSize,ink);
    }

    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(LMSpace4,MAX(48,h-52),MAX(0,w-2*LMSpace4),LMStrokeRule));
}
@end

@implementation AgendaScheduleView
- (id)initWithSurface:(AgendaSurface *)owner {
    if ((self=[super initWithFrame:NSMakeRect(0,0,600,480)])) {
        surface=owner;
        hoveredRow=pressedRow=-1;
    }
    return self;
}
- (void)dealloc {
    if (hoverTracking) [self removeTrackingRect:hoverTracking];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)refreshTracking {
    if (hoverTracking) { [self removeTrackingRect:hoverTracking]; hoverTracking=0; }
    if ([self window] && !NSIsEmptyRect([self bounds]))
        hoverTracking=[self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)resetCursorRects { [super resetCursorRects]; [self refreshTracking]; }
- (void)setFrame:(NSRect)frame { [super setFrame:frame]; if (hoverTracking) [self refreshTracking]; }
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; if (hoverTracking) [self refreshTracking]; }

- (NSArray *)scheduleRows:(CGFloat *)outHeight {
    NSMutableArray *rows=[NSMutableArray array];
    NSCalendarDate *base=[surface selectedDay];
    if (!base) { if (outHeight) *outHeight=120; return rows; }
    CGFloat y=LMSpace4;
    for (int offset=0;offset<21;offset++) {
        NSCalendarDate *d=shift(base,0,offset);
        NSArray *events=[surface eventsOn:d];
        if (![events count] && offset>0) continue;
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"header",@"kind",d,@"day",[NSNumber numberWithDouble:y],@"y",[NSNumber numberWithDouble:34],@"h",nil]];
        y+=34;
        if (![events count]) {
            [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                @"empty",@"kind",d,@"day",[NSNumber numberWithDouble:y],@"y",[NSNumber numberWithDouble:44],@"h",nil]];
            y+=52;
            continue;
        }
        for (AgendaItem *ev in events) {
            [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                @"event",@"kind",d,@"day",ev,@"event",[NSNumber numberWithDouble:y],@"y",[NSNumber numberWithDouble:52],@"h",nil]];
            y+=56;
        }
        y+=8;
    }
    if (outHeight) *outHeight=MAX(180,y+LMSpace4);
    return rows;
}

- (void)reloadLayout {
    CGFloat contentH=0;
    [self scheduleRows:&contentH];
    NSScrollView *sv=[self enclosingScrollView];
    CGFloat minH=sv?NSHeight([[sv contentView] bounds]):0;
    CGFloat w=sv?NSWidth([[sv contentView] bounds]):NSWidth([self bounds]);
    [self setFrameSize:NSMakeSize(MAX(120,w),MAX(contentH,minH))];
    [self setNeedsDisplay:YES];
}

- (NSInteger)rowIndexAtPoint:(NSPoint)pt rows:(NSArray *)rows {
    for (NSUInteger i=0;i<[rows count];i++) {
        NSDictionary *row=[rows objectAtIndex:i];
        if (![[row objectForKey:@"kind"] isEqual:@"event"]) continue;
        CGFloat y=[[row objectForKey:@"y"] doubleValue], h=[[row objectForKey:@"h"] doubleValue];
        if (pt.y>=y && pt.y<y+h) return (NSInteger)i;
    }
    return -1;
}

- (void)updateHoverFromEvent:(NSEvent *)event {
    if (![[self window] isKeyWindow] || LMWindowHasActiveSheet([self window]) ||
        !LMViewAcceptsPointerAtWindowPoint(self, [event locationInWindow])) {
        if (hoveredRow>=0) {
            hoveredRow=-1;
            LMSpringTargetSpec(&hoverWash,0,LMMotionNow(),LMSpringEffectsFast,LMReducedMotion());
            [self setNeedsDisplay:YES];
        }
        return;
    }
    NSArray *rows=[self scheduleRows:NULL];
    NSPoint pt=[self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger found=[self rowIndexAtPoint:pt rows:rows];
    if (found!=hoveredRow) {
        hoveredRow=found;
        LMSpringTargetSpec(&hoverWash,found>=0?LMOpacityHover:0,LMMotionNow(),LMSpringEffectsFast,LMReducedMotion());
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseEntered:(NSEvent *)event { [self updateHoverFromEvent:event]; }
- (void)mouseMoved:(NSEvent *)event { [self updateHoverFromEvent:event]; }
- (void)mouseExited:(NSEvent *)event {
    if (hoveredRow>=0) {
        hoveredRow=-1;
        LMSpringTargetSpec(&hoverWash,0,LMMotionNow(),LMSpringEffectsFast,LMReducedMotion());
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseDown:(NSEvent *)event {
    NSArray *rows=[self scheduleRows:NULL];
    NSPoint pt=[self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger hit=[self rowIndexAtPoint:pt rows:rows];
    pressedRow=hit;
    LMSpringTargetSpec(&pressWash,hit>=0?LMOpacityPressed:0,LMMotionNow(),LMSpringEffectsFast,LMReducedMotion());
    [self setNeedsDisplay:YES];
    if (hit>=0 && hit<(NSInteger)[rows count]) {
        NSDictionary *row=[rows objectAtIndex:hit];
        [surface timelineSelectDay:[row objectForKey:@"day"] event:[row objectForKey:@"event"] clickCount:[event clickCount] minute:-1];
        return;
    }
    for (NSDictionary *row in rows) {
        CGFloat y=[[row objectForKey:@"y"] doubleValue], h=[[row objectForKey:@"h"] doubleValue];
        if (pt.y>=y && pt.y<y+h) {
            [surface timelineSelectDay:[row objectForKey:@"day"] event:nil clickCount:[event clickCount] minute:-1];
            return;
        }
    }
}
- (void)mouseUp:(NSEvent *)event {
    if (pressedRow>=0) {
        pressedRow=-1;
        LMSpringTargetSpec(&pressWash,0,LMMotionNow(),LMSpringEffectsFast,LMReducedMotion());
        [self setNeedsDisplay:YES];
    }
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    NSRect bounds=[self bounds];
    [LMRawColor(p.canvas) setFill];
    NSRectFill(bounds);
    NSTimeInterval now=LMMotionNow();
    BOOL moving=LMSpringAdvance(&hoverWash,now);
    moving |= LMSpringAdvance(&pressWash,now);
    if (moving) LMRequestFrame(self,&hoverRequested);

    CGFloat inset=LMPageInset(NSWidth(bounds));
    CGFloat cardW=MAX(220,MIN(NSWidth(bounds)-2*inset,LMLayoutSettingsFormMax+120));
    BOOL rtl=LMViewIsRTL(self);
    NSArray *rows=[self scheduleRows:NULL];
    AgendaItem *sel=[surface selectedEvent];
    for (NSUInteger i=0;i<[rows count];i++) {
        NSDictionary *row=[rows objectAtIndex:i];
        NSString *kind=[row objectForKey:@"kind"];
        NSCalendarDate *day=[row objectForKey:@"day"];
        CGFloat y=[[row objectForKey:@"y"] doubleValue], h=[[row objectForKey:@"h"] doubleValue];
        if ([kind isEqual:@"header"]) {
            BOOL isToday=sameDay(day,[surface today]);
            NSString *heading=LMFormatDate(day,nil,LMDateWeekday|LMDateLong);
            if (isToday) heading=[heading stringByAppendingString:@" · Today"];
            LMDrawLabel(heading,LMLogicalRect(bounds,NSMakeRect(inset,y+6,cardW,20),rtl),
                LMFont(LMTypeActionSize,YES),LMRawColor(isToday?p.accentText:p.ink));
            [LMRawColor(p.border) setFill];
            NSRectFill(LMLogicalRect(bounds,NSMakeRect(inset,y+h-2,cardW,LMStrokeRule),rtl));
        } else if ([kind isEqual:@"empty"]) {
            LMDrawLabel(@"No events scheduled — double-click to add one.",
                LMLogicalRect(bounds,NSMakeRect(inset+12,y+12,cardW-24,20),rtl),
                LMFont(LMTypeLabelSize,NO),LMRawColor(p.muted));
        } else {
            AgendaItem *ev=[row objectForKey:@"event"];
            CalendarPalette pal=itemPalette(ev);
            BOOL chosen=[ev isEqual:sel] && sameDay(day,[surface selectedDay]);
            NSRect card=LMLogicalRect(bounds,NSMakeRect(inset,y,cardW,h),rtl);
            if (chosen) {
                [LMRawColor(p.accentSoft) setFill];
                NSBezierPath *cp=[NSBezierPath bezierPathWithRoundedRect:card xRadius:LMRadiusControl yRadius:LMRadiusControl];
                [cp fill];
                [LMRawColor(p.accentBorder) setStroke];
                [cp setLineWidth:LMStrokeRule];
                [cp stroke];
            } else {
                CGFloat wash=((NSInteger)i==pressedRow)?pressWash.value:(((NSInteger)i==hoveredRow)?hoverWash.value:0);
                if (wash>0.001) {
                    [[LMRawColor(p.ink) colorWithAlphaComponent:wash] setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:card xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
                }
            }
            NSRect bar=LMLogicalRect(bounds,NSMakeRect(inset+10,y+10,4,h-20),rtl);
            LMFill(bar,pal.mark,2);
            CGFloat timeW=128;
            LMDrawLabel(eventTimeRange(ev),
                LMLogicalRect(bounds,NSMakeRect(inset+24,y+8,timeW,18),rtl),
                LMFont(LMTypeCaptionSize,YES),LMRawColor(p.muted));
            LMDrawLabel([ev calendarName],
                LMLogicalRect(bounds,NSMakeRect(inset+24,y+27,timeW,16),rtl),
                LMFont(11,NO),LMRawColor(p.muted));
            CGFloat titleX=inset+24+timeW+12;
            CGFloat titleW=MAX(60,cardW-(24+timeW+12)-36);
            LMDrawLabel([ev summary],
                LMLogicalRect(bounds,NSMakeRect(titleX,y+7,titleW,20),rtl),
                LMFont(LMTypeActionSize,YES),LMRawColor(p.ink));
            NSString *loc=eventLocation(ev);
            NSString *rem=reminderSummary(ev);
            NSString *meta=[loc length]?loc:@"";
            if ([rem length]) meta=[meta length]?[NSString stringWithFormat:@"%@  ·  %@",meta,rem]:rem;
            if (![meta length]) meta=[ev isOnline]?([ev accountName]?:@"Online calendar"):@"On this device";
            LMDrawLabel(meta,
                LMLogicalRect(bounds,NSMakeRect(titleX,y+27,titleW,16),rtl),
                LMFont(LMTypeCaptionSize,NO),LMRawColor(p.muted));
            BOOL locked=[ev isOnline] && ![ev editable];
            if (locked) miniLock(NSMaxX(card)-22,y+10,pal.mark);
            else if ([ev hasAlarms]) miniBell(NSMaxX(card)-22,y+10,pal.mark);
        }
    }
}
@end

@implementation AgendaRemindersPopover
- (id)initWithSurface:(AgendaSurface *)owner {
    if ((self=[super initWithFrame:NSMakeRect(0,0,292,330)])) {
        surface=owner;
        hoveredSpot=-1;
    }
    return self;
}
- (void)dealloc {
    if (hoverTracking) [self removeTrackingRect:hoverTracking];
    [upcoming release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)refreshTracking {
    if (hoverTracking) { [self removeTrackingRect:hoverTracking]; hoverTracking=0; }
    if ([self window] && !NSIsEmptyRect([self bounds]))
        hoverTracking=[self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)resetCursorRects { [super resetCursorRects]; [self refreshTracking]; }
- (void)setFrame:(NSRect)frame { [super setFrame:frame]; if (hoverTracking) [self refreshTracking]; }
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; if (hoverTracking) [self refreshTracking]; }

- (void)reloadUpcoming {
    [upcoming release];
    upcoming=[[surface upcomingRemindersLimit:4] retain];
    [self setNeedsDisplay:YES];
}

static const int presetMins[]={-1, 0, 10, 15, 30, 60};
static NSString *const presetTitles[]={@"None", @"At start", @"10 min", @"15 min", @"30 min", @"1 hour"};

- (NSInteger)spotAtPoint:(NSPoint)pt {
    CGFloat w=NSWidth([self bounds]);
    if (pt.x>=w-38 && pt.y<=36) return 100;
    AgendaItem *sel=[surface selectedEvent];
    if ([sel isOnline]) sel=nil;
    CGFloat y=48;
    if (sel) {
        y+=42;
        for (int i=0;i<6;i++) {
            int col=i%3, row=i/3;
            if (NSPointInRect(pt,NSMakeRect(16+col*88,y+row*32,82,25))) return i;
        }
        y+=72;
        if (NSPointInRect(pt,NSMakeRect(16,y,w-32,26))) return 50;
        y+=36;
    } else y+=32;
    y+=48;
    for (NSUInteger i=0;i<[upcoming count];i++) {
        if (NSPointInRect(pt,NSMakeRect(14,y+i*39,w-28,34))) return 200+(NSInteger)i;
    }
    return -1;
}

- (void)updateHover:(NSEvent *)event {
    NSInteger next=[self spotAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
    if (next!=hoveredSpot) {
        hoveredSpot=next;
        LMSpringTargetSpec(&hoverWash,next>=0?LMOpacityHover:0,LMMotionNow(),LMSpringEffectsFast,LMReducedMotion());
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseEntered:(NSEvent *)event { [self updateHover:event]; }
- (void)mouseMoved:(NSEvent *)event { [self updateHover:event]; }
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }
- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)mouseExited:(NSEvent *)event {
    if (hoveredSpot>=0) {
        hoveredSpot=-1;
        LMSpringTargetSpec(&hoverWash,0,LMMotionNow(),LMSpringEffectsFast,LMReducedMotion());
        [self setNeedsDisplay:YES];
    }
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    NSTimeInterval now=LMMotionNow();
    if (LMSpringAdvance(&hoverWash,now)) LMRequestFrame(self,&hoverRequested);
    NSRect b=[self bounds];
    CGFloat w=NSWidth(b);
    NSBezierPath *outer=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,0.5,0.5)
        xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
    [LMRawColor(p.controlBg) setFill];
    [outer fill];
    [LMRawColor(p.border) setStroke];
    [outer setLineWidth:LMStrokeRule];
    [outer stroke];

    LMDrawLabel(@"Reminders on this device",NSMakeRect(16,12,232,20),LMFont(LMTypeActionSize,YES),LMRawColor(p.ink));
    NSRect closeRect=NSMakeRect(w-36,8,28,28);
    if (hoveredSpot==100 && hoverWash.value>0.001) {
        [[LMRawColor(p.ink) colorWithAlphaComponent:hoverWash.value] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:closeRect xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    }
    LMDrawIcon(LMIconClose,NSInsetRect(closeRect,6,6),LMRawColor(p.muted),NO);
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(14,40,w-28,LMStrokeRule));

    AgendaItem *sel=[surface selectedEvent];
    BOOL online=[sel isOnline];
    if (online) sel=nil;
    CGFloat y=48;
    if (sel) {
        CalendarPalette pal=itemPalette(sel);
        LMFill(NSMakeRect(16,y+4,4,28),pal.mark,2);
        LMDrawLabel([sel summary],NSMakeRect(27,y,w-43,18),LMFont(12.5,YES),LMRawColor(p.ink));
        NSString *rem=reminderSummary(sel);
        LMDrawLabel(rem?[NSString stringWithFormat:@"Alert: %@",rem]:@"No reminder set",
            NSMakeRect(27,y+17,w-43,16),LMFont(10.5,NO),LMRawColor(rem?p.accentText:p.muted));
        y+=42;
        NSInteger curMin=eventReminderMinutes(sel);
        for (int i=0;i<6;i++) {
            int col=i%3, row=i/3;
            NSRect chip=NSMakeRect(16+col*88,y+row*32,82,25);
            BOOL active=(curMin==presetMins[i]);
            NSBezierPath *cp=[NSBezierPath bezierPathWithRoundedRect:chip xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
            [LMRawColor(active?p.accentSoft:p.windowBg) setFill];
            [cp fill];
            if (hoveredSpot==i && !active && hoverWash.value>0.001) {
                [[LMRawColor(p.ink) colorWithAlphaComponent:hoverWash.value] setFill];
                [cp fill];
            }
            [LMRawColor(active?p.accentBorder:p.border) setStroke];
            [cp setLineWidth:LMStrokeRule];
            [cp stroke];
            LMDrawLabel([NSString stringWithFormat:@"%d  %@",i+1,presetTitles[i]],
                NSMakeRect(NSMinX(chip)+6,NSMinY(chip)+5,70,16),
                LMFont(11,active),LMRawColor(active?p.accentText:p.ink));
        }
        y+=72;
        NSRect customRect=NSMakeRect(16,y,w-32,26);
        NSBezierPath *cust=[NSBezierPath bezierPathWithRoundedRect:customRect xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
        [LMRawColor(p.windowBg) setFill];
        [cust fill];
        if (hoveredSpot==50 && hoverWash.value>0.001) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:hoverWash.value] setFill];
            [cust fill];
        }
        [LMRawColor(p.border) setStroke];
        [cust setLineWidth:LMStrokeRule];
        [cust stroke];
        LMDrawLabel(@"C   Configure custom alarms…",NSMakeRect(28,y+5,w-56,16),LMFont(11,YES),LMRawColor(p.accentText));
        y+=36;
    } else {
        LMDrawLabel(online?@"Reminders are not available for online events.":@"Select an event to set a reminder.",
            NSMakeRect(16,y+4,w-32,18),LMFont(11.5,NO),LMRawColor(p.muted));
        y+=32;
    }
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(14,y,w-28,LMStrokeRule));
    y+=10;
    LMDrawLabel(@"Scheduled reminders",NSMakeRect(16,y,w-32,16),LMFont(11.5,YES),LMRawColor(p.muted));
    y+=17;
    LMDrawLabel(@"Given while Calendar is open, even minimized.",NSMakeRect(16,y,w-32,16),LMFont(10.5,NO),LMRawColor(p.muted));
    y+=21;
    if (![upcoming count]) {
        LMDrawLabel(@"No reminders scheduled",NSMakeRect(16,y+4,w-32,18),LMFont(11.5,NO),LMRawColor(p.muted));
        return;
    }
    for (NSUInteger i=0;i<[upcoming count];i++) {
        if (y+36>NSHeight(b)-8) break;
        NSDictionary *item=[upcoming objectAtIndex:i];
        AgendaItem *ev=[item objectForKey:@"event"];
        NSCalendarDate *day=[item objectForKey:@"day"];
        CalendarPalette pal=itemPalette(ev);
        NSRect rowRect=NSMakeRect(14,y,w-28,34);
        NSBezierPath *rp=[NSBezierPath bezierPathWithRoundedRect:rowRect xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
        [LMRawColor(p.windowBg) setFill];
        [rp fill];
        if (hoveredSpot==(NSInteger)(200+i) && hoverWash.value>0.001) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:hoverWash.value] setFill];
            [rp fill];
        }
        LMFill(NSMakeRect(19,y+7,3,20),pal.mark,1.5);
        LMDrawLabel([ev summary],NSMakeRect(28,y+3,w-110,16),LMFont(11.5,YES),LMRawColor(p.ink));
        NSString *sub=[NSString stringWithFormat:@"%@ · %@",LMFormatDate(day,nil,0),eventTime(ev)];
        LMDrawLabel(sub,NSMakeRect(28,y+18,w-110,14),LMFont(9.5,NO),LMRawColor(p.muted));
        NSString *rem=reminderSummary(ev)?:@"";
        LMDrawLabel(rem,NSMakeRect(w-82,y+10,64,14),LMFont(10,YES),LMRawColor(p.accentText));
        y+=39;
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt=[self convertPoint:[event locationInWindow] fromView:nil];
    CGFloat w=NSWidth([self bounds]);
    if (pt.x>=w-38 && pt.y<=36) {
        [surface closeRemindersPopover];
        return;
    }
    AgendaItem *sel=[surface selectedEvent];
    if ([sel isOnline]) sel=nil;
    CGFloat y=48;
    if (sel) {
        y+=42;
        for (int i=0;i<6;i++) {
            int col=i%3, row=i/3;
            NSRect r=NSMakeRect(16+col*88,y+row*32,82,25);
            if (NSPointInRect(pt,r)) {
                [surface applyReminderMinutes:presetMins[i] toEvent:sel];
                [self reloadUpcoming];
                return;
            }
        }
        y+=72;
        if (NSPointInRect(pt,NSMakeRect(16,y,w-32,26))) {
            [surface openCustomAlarmsForSelected:self];
            return;
        }
        y+=36;
    } else {
        y+=32;
    }
    y+=32;
    for (NSUInteger i=0;i<[upcoming count];i++) {
        NSRect row=NSMakeRect(14,y+i*39,w-28,34);
        if (NSPointInRect(pt,row)) {
            NSDictionary *item=[upcoming objectAtIndex:i];
            [surface selectDay:[item objectForKey:@"day"] event:[item objectForKey:@"event"]];
            [surface closeRemindersPopover];
            return;
        }
    }
}
@end

@interface AgendaSidebar : NSView {
    NSTrackingRectTag hoverTracking;
}
@end
@implementation AgendaSidebar
- (void)dealloc {
    if (hoverTracking) [self removeTrackingRect:hoverTracking];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (AgendaSurface *)agendaSurface {
    return (AgendaSurface *)[[self enclosingScrollView] superview];
}
- (void)refreshTracking {
    if (hoverTracking) { [self removeTrackingRect:hoverTracking]; hoverTracking=0; }
    if ([self window] && !NSIsEmptyRect([self bounds]))
        hoverTracking=[self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)resetCursorRects { [super resetCursorRects]; [self refreshTracking]; }
- (void)setFrame:(NSRect)frame { [super setFrame:frame]; if (hoverTracking) [self refreshTracking]; }
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; if (hoverTracking) [self refreshTracking]; }
- (void)mouseEntered:(NSEvent *)event { [[self agendaSurface] updateSidebarHoverPoint:[event locationInWindow] active:YES]; }
- (void)mouseMoved:(NSEvent *)event { [[self agendaSurface] updateSidebarHoverPoint:[event locationInWindow] active:YES]; }
- (void)mouseExited:(NSEvent *)event { [[self agendaSurface] updateSidebarHoverPoint:NSZeroPoint active:NO]; }
- (void)drawRect:(NSRect)dirty {
    [[self agendaSurface] drawSidebarContent];
}
- (void)mouseDown:(NSEvent *)event {
    AgendaSurface *owner=[self agendaSurface];
    [owner setSidebarPressedPoint:[event locationInWindow] down:YES];
    [owner mouseDown:event];
}
- (void)mouseUp:(NSEvent *)event {
    [[self agendaSurface] setSidebarPressedPoint:NSZeroPoint down:NO];
}
- (void)rightMouseDown:(NSEvent *)event {
    [[self agendaSurface] rightMouseDown:event];
}
@end

#include "AgendaLocations.inc"

@interface AgendaEditorWindow : NSWindow {
@public
    AgendaLocationController *locationController;
}
@end

@implementation AgendaEditorWindow
- (void)sendEvent:(NSEvent *)event {
    if (locationController && !LMWindowHasActiveSheet(self)) {
        NSEventType type=[event type];
        if (type==NSKeyDown && [locationController handleKeyDown:event]) return;
        if (type==NSMouseMoved) {
            [locationController updateHoverForEvent:event];
        } else if ((type==NSLeftMouseDown || type==NSRightMouseDown) &&
                   [locationController isPopoverVisible] &&
                   ![locationController eventHitsPopoverOrField:event]) {
            [locationController dismiss];
        }
    }
    [super sendEvent:event];
}
@end

@interface LMAppointmentPanel : NSPanel {
@public
    AgendaLocationController *locationController;
}
@end

@implementation LMAppointmentPanel
- (void)sendEvent:(NSEvent *)event {
    if (locationController && !LMWindowHasActiveSheet(self)) {
        NSEventType type=[event type];
        if (type==NSKeyDown && [locationController handleKeyDown:event]) return;
        if (type==NSMouseMoved) {
            [locationController updateHoverForEvent:event];
        } else if ((type==NSLeftMouseDown || type==NSRightMouseDown) &&
                   [locationController isPopoverVisible] &&
                   ![locationController eventHitsPopoverOrField:event]) {
            [locationController dismiss];
        }
    }
    [super sendEvent:event];
}
@end

@interface LMAppointmentEditorView : NSView {
@public
    AgendaLocationController *locationController;
}
@end

@implementation LMAppointmentEditorView
- (void)drawRect:(NSRect)dirty {
    [LMColorWindowBg() setFill];
    NSRectFill(dirty);
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    id responder=[[self window] firstResponder];
    if ([responder isKindOfClass:[LMChoiceMenu class]] || [responder isKindOfClass:[LMDatePicker class]]) {
        [responder keyDown:event];
        return YES;
    }
    if (locationController && [locationController handleKeyEquivalent:event]) return YES;
    return [super performKeyEquivalent:event];
}
@end

@interface AgendaEventEditor : NSObject <AgendaLocationOwner> {
    AgendaSurface *surface;
    AgendaItem *item;
    NSArray *targets;
    NSCalendarDate *seedDay;
    NSInteger seedMinute;
    NSWindow *window;
    AgendaLocationController *locationController;
    NSTextField *titleField, *locationField, *startDayField, *endDayField, *messageLabel, *detailLabel;
    NSPopUpButton *calendarPop, *startHour, *startMinute, *startPeriod, *endHour, *endMinute, *endPeriod;
    NSButton *allDayButton;
    LMBarButton *saveButton, *cancelButton, *deleteButton;
    LMLoadingIndicator *editorProgress;
    NSMutableArray *labels, *chrome;
    NSCalendarDate *lastStart;
    NSTextField *dateTarget;
    NSPopUpButton *zonePop, *startFold, *endFold;
    AgendaCalendar *source;
    NSString *baseAccount;
    NSData *baseLocal;
    NSString *draftKey, *draftNotes, *pendingFocusField;
    NSRange pendingFocusRange;
    NSDictionary *initialFormState;
    NSTimer *draftTimer;
    BOOL readOnly, saving, syncing, deleting, discardingDraft, checkpointFailTerminates;
#ifdef CALENDAR_DELIVERY_FIXTURE
    AgendaItem *savedInvitation;
    NSArray *remainingGuests;
    NSMutableDictionary *guestResults;
    NSTextField *guestLabels[2];
#endif
}
- (id)initWithSurface:(AgendaSurface *)owner item:(AgendaItem *)event day:(NSCalendarDate *)day minute:(NSInteger)minute;
- (id)initWithSurface:(AgendaSurface *)owner item:(AgendaItem *)event day:(NSCalendarDate *)day minute:(NSInteger)minute draft:(NSDictionary *)draft;
- (NSString *)draftKey;
- (NSWindow *)window;
- (BOOL)isReadOnly;
- (BOOL)isSaving;
- (BOOL)isDirty;
- (BOOL)isNewEvent;
- (NSDictionary *)formValuesSnapshot;
- (void)applyDraft:(NSDictionary *)draft;
- (void)prefillURIParams:(NSDictionary *)params;
- (NSDictionary *)draftRecord;
- (void)markDraftDirty;
- (void)show;
- (void)bringToFront;
- (void)close;
- (void)closePreservingDraft;
- (void)presentCheckpointFailureTerminating:(BOOL)terminate;
- (BOOL)lumenPrepareSessionExit;
- (BOOL)lumenValidateSessionExit;
- (void)seedControls;
- (void)applyTheme;
- (void)updateEnabled;
- (void)startChanged:(id)sender;
- (void)endChanged:(id)sender;
- (void)allDayChanged:(id)sender;
@end

static AgendaSurface *activeAgendaSurface=nil;

static NSComparisonResult compareStores(id a, id b, void *context) {
    NSArray *legacy=legacyCalendarNames();
    NSUInteger x=[legacy indexOfObject:[a description]], y=[legacy indexOfObject:[b description]];
    if (x!=y) return x<y?NSOrderedAscending:NSOrderedDescending;
    return [[a description] compare:[b description]];
}

// The destination owns all hits immediately. Only the outline travels.
@interface AgendaHalo : NSView
@end
@implementation AgendaHalo
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (void)drawRect:(NSRect)dirty {
    NSRect r=[(AgendaSurface *)[self superview] selectionFrame];
    if (NSIsEmptyRect(r) || NSWidth(r)<3 || NSHeight(r)<3) return;
    [LMRawColor(LMPaletteCurrent().accentFocus) setStroke];
    NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r,1,1)
        xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
    [path setLineWidth:LMStrokeFocus]; [path stroke];
}
@end

@interface LMAlarmEditor : NSObject {
    NSWindow *window;
    NSMutableArray *alarms;
    NSPopUpButton *presetPop;
    NSTextField *listLabel;
    LMBarButton *addButton, *clearButton, *cancelButton, *saveButton;
    BOOL confirmed;
}
+ (NSArray *)editAlarms:(NSArray *)initialAlarms parentWindow:(NSWindow *)parent;
@end

@interface LMAppointmentEditor : NSObject <AgendaLocationOwner> {
    AgendaSurface *surface;
    LMCalEvent *event;
    NSCalendarDate *baseDay;
    NSWindow *window;
    AgendaLocationController *locationController;
    LMBarField *titleField, *locationField, *untilField;
    NSPopUpButton *hourPop, *minutePop, *periodPop, *durationPop, *freqPop, *storePop;
    NSStepper *durationStepper;
    NSButton *allDayBtn, *untilCheck;
    LMBarButton *alarmsBtn, *cancelBtn, *saveBtn;
    NSTextField *colonLabel, *endLabel;
    NSMutableArray *labels;
    NSScrollView *notesScroll;
    NSTextView *notesView;
    NSMutableArray *draftAlarms;
    NSMutableArray *localStores;
    BOOL syncing;
}
- (id)initWithSurface:(AgendaSurface *)owner event:(LMCalEvent *)anEvent day:(NSCalendarDate *)day;
- (LMCalEvent *)event;
- (void)show;
- (void)bringToFront;
- (void)close;
@end

@implementation AgendaSurface
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (LMBarButton *)makeBarButton:(NSString *)name label:(NSString *)label icon:(NSInteger)icon
                      outlined:(BOOL)outlined primary:(BOOL)primary
                           tag:(NSInteger)tag action:(SEL)action {
    LMBarButton *btn=[[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    if (icon>=0) [btn setIcon:icon];
    [btn setOutlined:outlined];
    [btn setPrimary:primary];
    if (primary) [btn setFont:LMFont(LMTypeActionSize,YES)];
    [btn configure:name label:label selected:NO palette:LMPaletteCurrent()];
    [btn setTag:tag];
    [btn setTarget:self];
    [btn setAction:action];
    return btn;
}

- (id)initWithFrame:(NSRect)frame controller:(id)anApp manager:(id)aManager day:(NSCalendarDate *)day {
    if ((self=[super initWithFrame:frame])) {
        controller=anApp;
        manager=aManager;
        today=[day retain];
        viewMode=AgendaMonthView;
        toolbarBottom=LMSizeHeader;
        delivered=[NSMutableDictionary new]; snoozes=[NSMutableDictionary new];
        reminderQueue=[NSMutableArray new];
        undoHistory=[NSMutableArray new]; redoHistory=[NSMutableArray new];
        eventEditors=[NSMutableArray new];
        appointmentEditors=[NSMutableArray new];
        savedDrafts=[NSMutableDictionary new];
        pendingOnlineDrafts=[NSMutableArray new];
        filterIndex=-1;

        NSArray *modeLabels=[NSArray arrayWithObjects:@"Month",@"Week",@"Day",@"Agenda",nil];
        modeSegments=[[[AgendaModeSegments alloc] initWithFrame:NSMakeRect(0,0,264,LMSizeControl)
            labels:modeLabels target:self action:@selector(modeSegmentChanged:)] autorelease];
        [self addSubview:modeSegments];

        syncProgress=[[[AgendaSyncProgress alloc] initWithFrame:NSMakeRect(0,0,112,LMSizeProgressHeight)] autorelease];
        [syncProgress setWavy:YES];
        [syncProgress setHidden:YES];
        [self addSubview:syncProgress];

        inspectorButton=[self makeBarButton:@"Event Inspector" label:@"" icon:LMIconInfo
            outlined:YES primary:NO tag:0 action:@selector(toggleInspector:)];
        [self addSubview:inspectorButton];

        reminderButton=[[[AgendaBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        reminderButton->drawsBell=YES;
        [reminderButton setOutlined:YES];
        [reminderButton configure:@"Reminders" label:@"" selected:NO palette:LMPaletteCurrent()];
        [reminderButton setTarget:self];
        [reminderButton setAction:@selector(toggleRemindersPopover:)];
        [self addSubview:reminderButton];

        prevButton=[self makeBarButton:@"Previous month" label:@"" icon:LMIconBack
            outlined:YES primary:NO tag:PreviousPeriod action:@selector(performAction:)];
        nextButton=[self makeBarButton:@"Next month" label:@"" icon:LMIconForward
            outlined:YES primary:NO tag:NextPeriod action:@selector(performAction:)];
        todayButton=[self makeBarButton:@"Today" label:@"Today" icon:-1
            outlined:YES primary:NO tag:GoToday action:@selector(performAction:)];
        newEventButton=[self makeBarButton:@"New event" label:@"New Event" icon:LMIconPlus
            outlined:NO primary:YES tag:NewEvent action:@selector(performAction:)];
        [self addSubview:prevButton];
        [self addSubview:nextButton];
        [self addSubview:todayButton];
        [self addSubview:newEventButton];

        bannerSecondaryButton=[self makeBarButton:@"Settings" label:@"Settings" icon:-1
            outlined:YES primary:NO tag:0 action:@selector(bannerSecondaryClicked:)];
        bannerPrimaryButton=[self makeBarButton:@"Dismiss" label:@"Dismiss" icon:-1
            outlined:YES primary:NO tag:0 action:@selector(bannerPrimaryClicked:)];
        [bannerSecondaryButton setHidden:YES];
        [bannerPrimaryButton setHidden:YES];
        [self addSubview:bannerSecondaryButton];
        [self addSubview:bannerPrimaryButton];

        sidebarScroll=[[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [sidebarScroll setBorderType:NSNoBorder];
        [sidebarScroll setVerticalLineScroll:32];
        [sidebarScroll setDocumentView:[[[AgendaSidebar alloc] initWithFrame:NSZeroRect] autorelease]];
        [self addSubview:sidebarScroll];

        actionDrawer=[[[LMRevealView alloc] initWithFrame:NSZeroRect] autorelease];
        [actionDrawer setHidden:YES];
        actionBarContent=[[[AgendaActionBarView alloc] initWithFrame:NSMakeRect(0,0,233,48)] autorelease];
        editActionButton=[self makeBarButton:@"Edit event" label:@"Edit" icon:-1
            outlined:YES primary:NO tag:0 action:@selector(openSelected:)];
        reminderActionButton=[self makeBarButton:@"Event reminders" label:@"Reminder" icon:-1
            outlined:YES primary:NO tag:0 action:@selector(toggleRemindersPopover:)];
        deleteActionButton=[self makeBarButton:@"Delete event" label:@"Delete" icon:-1
            outlined:YES primary:NO tag:0 action:@selector(deleteSelectedEvent:)];
        [actionBarContent addSubview:editActionButton];
        [actionBarContent addSubview:reminderActionButton];
        [actionBarContent addSubview:deleteActionButton];
        [actionDrawer addSubview:actionBarContent];
        [self addSubview:actionDrawer];

        timelineView=[[[AgendaTimelineView alloc] initWithSurface:self] autorelease];
        timelineScroll=[[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [timelineScroll setBorderType:NSNoBorder];
        [timelineScroll setHasVerticalScroller:YES];
        [timelineScroll setHasHorizontalScroller:NO];
        [timelineScroll setAutohidesScrollers:NO];
        [timelineScroll setDrawsBackground:YES];
        [timelineScroll setBackgroundColor:LMColorSurfaceBg()];
        [timelineScroll setDocumentView:timelineView];
        [timelineScroll setHidden:YES];
        [self addSubview:timelineScroll];

        agendaScheduleView=[[[AgendaScheduleView alloc] initWithSurface:self] autorelease];
        agendaViewScroll=[[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [agendaViewScroll setBorderType:NSNoBorder];
        [agendaViewScroll setHasVerticalScroller:YES];
        [agendaViewScroll setHasHorizontalScroller:NO];
        [agendaViewScroll setAutohidesScrollers:YES];
        [agendaViewScroll setDrawsBackground:YES];
        [agendaViewScroll setBackgroundColor:LMColorSurfaceBg()];
        [agendaViewScroll setDocumentView:agendaScheduleView];
        [agendaViewScroll setHidden:YES];
        [self addSubview:agendaViewScroll];

        halo=[[[AgendaHalo alloc] initWithFrame:frame] autorelease];
        [self addSubview:halo];

        inspectorDrawer=[[[LMRevealView alloc] initWithFrame:NSZeroRect] autorelease];
        [inspectorDrawer setHidden:YES];
        inspectorContent=[[[AgendaInspectorView alloc] initWithSurface:self] autorelease];
        inspectorCloseButton=[self makeBarButton:@"Close Inspector" label:@"" icon:LMIconClose
            outlined:NO primary:NO tag:0 action:@selector(closeInspector:)];
        inspectorEditButton=[self makeBarButton:@"Edit event" label:@"Edit" icon:-1
            outlined:YES primary:NO tag:0 action:@selector(openSelected:)];
        inspectorReminderButton=[self makeBarButton:@"Event reminders" label:@"Reminders" icon:-1
            outlined:YES primary:NO tag:0 action:@selector(toggleRemindersPopover:)];
        inspectorDeleteButton=[self makeBarButton:@"Delete event" label:@"Delete" icon:LMIconTrash
            outlined:YES primary:NO tag:0 action:@selector(deleteSelectedEvent:)];
        [inspectorContent addSubview:inspectorCloseButton];
        [inspectorContent addSubview:inspectorEditButton];
        [inspectorContent addSubview:inspectorReminderButton];
        [inspectorContent addSubview:inspectorDeleteButton];
        [inspectorDrawer addSubview:inspectorContent];
        [self addSubview:inspectorDrawer];

        [[timelineScroll contentView] setPostsBoundsChangedNotifications:YES];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(scrolled:)
            name:NSViewBoundsDidChangeNotification object:[timelineScroll contentView]];
        remindersPopover=[[[AgendaRemindersPopover alloc] initWithSurface:self] autorelease];
        [remindersPopover setHidden:YES];
        [self addSubview:remindersPopover];

        [self resizeSubviewsWithOldSize:NSZeroSize];
        [self selectDay:day event:nil];

        NSNotificationCenter *center=[NSNotificationCenter defaultCenter];
        [center addObserver:self selector:@selector(storeChanged:) name:@"SADataDidChangedInStoreManager" object:nil];
        [center addObserver:self selector:@selector(storeChanged:) name:@"SAStatusChangedForStore" object:nil];
        [center addObserver:self selector:@selector(reminderFired:) name:kLMReminderNotification object:nil];
        [center addObserver:self selector:@selector(clockReached:) name:NSWindowDidBecomeKeyNotification object:nil];
        [center addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(appearanceChanged:) name:@"GSThemeDidActivateNotification" object:nil];
        [center addObserver:self selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(locationModeChanged:) name:AgendaLocationModeDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(formatsChanged:) name:LMFormatsDidChangeNotification object:nil];

        // Online calendars exist only in an installed personal session.
        if ([LMAccountClient available]) {
            accounts=[[AgendaAccounts alloc] initWithDelegate:self];
            [self syncRange];
            [center addObserver:self selector:@selector(calendarFocused:) name:NSWindowDidBecomeKeyNotification object:nil];
            [accounts connect];
        }
    }
    return self;
}

- (void)refreshButtonPalettes {
    LMPalette pal=LMPaletteCurrent();
    [modeSegments refreshPalette];
    [inspectorButton configure:@"Event Inspector" label:@"" selected:inspectorVisible palette:pal];
    [reminderButton configure:@"Reminders" label:@"" selected:remindersOpen palette:pal];
    [prevButton configure:[prevButton command]?:@"Previous" label:@"" selected:NO palette:pal];
    [nextButton configure:[nextButton command]?:@"Next" label:@"" selected:NO palette:pal];
    [todayButton configure:@"Today" label:@"Today" selected:NO palette:pal];
    [newEventButton configure:@"New event" label:[newEventButton title] selected:NO palette:pal];
    [bannerSecondaryButton configure:[bannerSecondaryButton command]?:@"Action" label:[bannerSecondaryButton title] selected:NO palette:pal];
    [bannerPrimaryButton configure:[bannerPrimaryButton command]?:@"Action" label:[bannerPrimaryButton title] selected:NO palette:pal];
    BOOL ro=selectedEvent && [selectedEvent isOnline] && ![selectedEvent editable];
    NSString *editVerb=ro?@"View":@"Edit";
    [editActionButton configure:editVerb label:editVerb selected:NO palette:pal];
    [reminderActionButton configure:@"Event reminders" label:@"Reminder" selected:remindersOpen palette:pal];
    [deleteActionButton configure:@"Delete event" label:@"Delete" selected:NO palette:pal];
    [inspectorCloseButton configure:@"Close Inspector" label:@"" selected:NO palette:pal];
    [inspectorEditButton configure:editVerb label:editVerb selected:NO palette:pal];
    [inspectorReminderButton configure:@"Event reminders" label:@"Reminders" selected:remindersOpen palette:pal];
    [inspectorDeleteButton configure:@"Delete event" label:@"Delete" selected:NO palette:pal];
}

- (void)appearanceChanged:(NSNotification *)note {
    LMAppearanceRefresh();
    [self refreshButtonPalettes];
    [halo setNeedsDisplay:YES];
    [timelineScroll setBackgroundColor:LMColorSurfaceBg()];
    [agendaViewScroll setBackgroundColor:LMColorSurfaceBg()];
    [self setNeedsDisplay:YES];
    [timelineView setNeedsDisplay:YES];
    [agendaScheduleView setNeedsDisplay:YES];
    [actionBarContent setNeedsDisplay:YES];
    [inspectorContent setNeedsDisplay:YES];
    [[sidebarScroll documentView] setNeedsDisplay:YES];
    [remindersPopover setNeedsDisplay:YES];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [actionTransition stop]; [actionTransition release];
    [inspectorTransition setLayoutDelegate:nil]; [inspectorTransition stop]; [inspectorTransition release];
    [modeTransition setLayoutDelegate:nil]; [modeTransition stop]; [modeTransition release];
    if (activeAgendaSurface==self) activeAgendaSurface=nil;
    [accounts invalidate];
    for (AgendaEventEditor *ed in [NSArray arrayWithArray:eventEditors]) [ed closePreservingDraft];
    for (id ed in [NSArray arrayWithArray:appointmentEditors]) [ed close];
    [eventEditors release]; [appointmentEditors release]; [draftCheckpoint release]; [savedDrafts release];
    [pendingOnlineDrafts release]; [pendingDeleteItemKey release]; [pendingOpen release];
    [accounts release]; [toastText release];
    [reviewedTrashTokens release]; [reviewedDeleteRecord release];
    [hoveredSidebarKey release]; [pressedSidebarKey release];
    [reminderQueue release]; [snoozes release]; [delivered release]; [activeReminder release];
    [undoHistory release]; [redoHistory release];
    [today release]; [month release]; [selectedDay release]; [selectedEvent release];
    [activeReminderEvent release]; [activeReminderText release];
    [super dealloc];
}

- (AgendaViewMode)viewMode { return viewMode; }
- (NSCalendarDate *)today { return today; }
- (NSCalendarDate *)selectedDay { return selectedDay; }
- (NSCalendarDate *)month { return month; }
- (AgendaItem *)selectedEvent { return selectedEvent; }
- (id)controller { return controller; }
- (id)manager { return manager; }
- (AgendaAccounts *)accounts { return accounts; }
- (CGFloat)contentGridTop { return toolbarBottom + 88; }

- (NSCalendarDate *)weekStartFor:(NSCalendarDate *)day {
    return shift(day,0,-LMWeekColumn([day dayOfWeek]));
}

// ---- Events and calendars ----

- (NSArray *)localCalendars {
    NSMutableArray *stores=[NSMutableArray array];
    for (id entry in [manager storeEnumerator]) {
        id store=[entry isKindOfClass:[NSString class]]?[manager storeForName:entry]:entry;
        if (store && ![stores containsObject:store]) [stores addObject:store];
    }
    if (![stores count])
        for (NSString *name in legacyCalendarNames()) {
            id store=[manager storeForName:name];
            if (store) [stores addObject:store];
        }
    [stores sortUsingFunction:compareStores context:NULL];
    NSMutableArray *list=[NSMutableArray array];
    for (id store in stores) {
        if ([NSStringFromClass([store class]) isEqualToString:@"ABStore"]) continue;
        AgendaCalendar *calendar=[[[AgendaCalendar alloc] init] autorelease];
        calendar->store=store;
        calendar->name=[storeDisplayName(store) copy];
        calendar->key=[[NSString stringWithFormat:@"local:%@",[store description]] retain];
        calendar->colorIndex=colorIndexForKey(calendar->key,nil);
        [list addObject:calendar];
    }
    return list;
}

- (NSArray *)writableCalendars {
    NSMutableArray *list=[NSMutableArray array];
    for (AgendaCalendar *calendar in [accounts calendars]) if ([calendar writable]) [list addObject:calendar];
    for (AgendaCalendar *calendar in [self localCalendars]) if ([calendar writable]) [list addObject:calendar];
    return list;
}

- (NSArray *)eventsOn:(NSCalendarDate *)day {
    NSMutableArray *list=[NSMutableArray array];
    for (id event in [manager visibleAppointmentsForDay:agendaDate(day,NO)]) {
        AgendaItem *local=[AgendaItem localEvent:event];
        if ([event rrule]) {
            NSString *uid=occurrenceUID(event,day);
            if ([[event store] elementWithUID:uid]) continue;
            NSCalendarDate *time=[local start];
            local->rowStart=[atDate(day,[day dayOfMonth],[time hourOfDay],[time minuteOfHour]) retain];
            [local->itemKey release];
            local->itemKey=[[NSString stringWithFormat:@"series:%@:%@",[local calendarKey],uid] copy];
        }
        [list addObject:local];
    }
    NSArray *online=[accounts itemsOn:day];
    if (online) [list addObjectsFromArray:online];
    [list sortUsingFunction:compareItems context:day];
    return list;
}

- (NSArray *)timedEventsOn:(NSCalendarDate *)day {
    NSMutableArray *list=[NSMutableArray array];
    for (AgendaItem *ev in [self eventsOn:day])
        if (![ev allDay]) [list addObject:ev];
    return list;
}

- (NSArray *)allDayEventsOn:(NSCalendarDate *)day {
    NSMutableArray *list=[NSMutableArray array];
    for (AgendaItem *ev in [self eventsOn:day])
        if ([ev allDay]) [list addObject:ev];
    return list;
}

- (NSArray *)localLocationCandidates {
    NSMutableDictionary *counts=[NSMutableDictionary dictionary];
    NSMutableDictionary *canonical=[NSMutableDictionary dictionary];
    NSMutableDictionary *calNames=[NSMutableDictionary dictionary];

    for (LMCalEvent *ev in [manager allEvents]) {
        NSString *loc=agendaNormalizeWhitespace([ev location]);
        if (![loc length]) continue;
        NSString *key=[loc lowercaseString];
        NSUInteger c=[[counts objectForKey:key] unsignedIntegerValue]+1;
        [counts setObject:[NSNumber numberWithUnsignedInteger:c] forKey:key];
        if (![canonical objectForKey:key]) {
            [canonical setObject:loc forKey:key];
            NSString *stName=[[ev store] description]?:@"";
            if ([stName length]) [calNames setObject:stName forKey:key];
        }
    }

    NSMutableSet *seenOnline=[NSMutableSet set];
    for (AgendaCalendar *cal in [accounts calendars]) {
        for (NSArray *dayList in [cal->byDay allValues]) {
            for (AgendaItem *it in dayList) {
                if (!it->itemKey || [seenOnline containsObject:it->itemKey]) continue;
                [seenOnline addObject:it->itemKey];
                NSString *loc=agendaNormalizeWhitespace([it location]);
                if (![loc length]) continue;
                NSString *key=[loc lowercaseString];
                NSUInteger c=[[counts objectForKey:key] unsignedIntegerValue]+1;
                [counts setObject:[NSNumber numberWithUnsignedInteger:c] forKey:key];
                if (![canonical objectForKey:key]) {
                    [canonical setObject:loc forKey:key];
                    if ([cal->name length]) [calNames setObject:cal->name forKey:key];
                }
            }
        }
    }

    NSMutableArray *out=[NSMutableArray arrayWithCapacity:[canonical count]];
    NSUInteger idx=0;
    for (NSString *key in canonical) {
        NSString *full=[canonical objectForKey:key];
        NSUInteger freq=[[counts objectForKey:key] unsignedIntegerValue];
        NSString *title=full;
        NSString *sub=[calNames objectForKey:key]?:@"Saved calendar place";
        NSRange comma=[full rangeOfString:@","];
        if (comma.location!=NSNotFound && comma.location>0 && comma.location+1<[full length]) {
            NSString *head=agendaNormalizeWhitespace([full substringToIndex:comma.location]);
            NSString *tail=agendaNormalizeWhitespace([full substringFromIndex:comma.location+1]);
            if ([head length] && [tail length]) {
                title=head;
                sub=tail;
            }
        }
        NSString *cid=[NSString stringWithFormat:@"cal:%lu",(unsigned long)idx++];
        [out addObject:[AgendaLocationCandidate candidateWithID:cid title:title subtitle:sub
            value:full source:AgendaLocationSourceCalendar frequency:freq]];
    }
    return out;
}

#include "AgendaRecovery.inc"

// ---- All-day strip: one row per overlapping event, three rows at most ----

- (NSArray *)allDayCells {
    if (viewMode!=AgendaWeekView && viewMode!=AgendaDayView) return [NSArray array];
    CGFloat dLeft=NSMinX(detailPane), dWidth=NSWidth(detailPane);
    if (dWidth<=timeGutter+24) return [NSArray array];
    CGFloat top=[self contentGridTop]+[self bannerHeight];
    NSMutableArray *cells=[NSMutableArray array];
    if (viewMode==AgendaWeekView) {
        NSCalendarDate *start=[self weekStartFor:selectedDay];
        CGFloat colWidth=(dWidth-timeGutter-16)/7;
        NSUInteger rows=0;
        NSMutableArray *columns=[NSMutableArray array];
        for (int col=0;col<7;col++) {
            NSArray *list=[self allDayEventsOn:shift(start,0,col)];
            [columns addObject:list];
            rows=MAX(rows,[list count]);
        }
        rows=MIN(rows,3);
        for (int col=0;col<7;col++) {
            NSArray *list=[columns objectAtIndex:col];
            CGFloat x=dLeft+timeGutter+col*colWidth+4;
            NSUInteger shown=[list count]>rows?rows-1:[list count];
            for (NSUInteger r=0;r<shown;r++)
                [cells addObject:[NSDictionary dictionaryWithObjectsAndKeys:[list objectAtIndex:r],@"item",
                    [NSValue valueWithRect:NSMakeRect(x,top+6+25*r,colWidth-8,22)],@"rect",shift(start,0,col),@"day",nil]];
            if ([list count]>rows)
                [cells addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithUnsignedInteger:[list count]-shown],@"more",
                    [NSValue valueWithRect:NSMakeRect(x,top+6+25*(rows-1),colWidth-8,22)],@"rect",shift(start,0,col),@"day",nil]];
        }
        return cells;
    }
    NSArray *list=[self allDayEventsOn:selectedDay];
    CGFloat first=dLeft+timeGutter+6, cx=first, dRight=NSMaxX(detailPane);
    NSUInteger row=0, placed=0;
    for (AgendaItem *ev in list) {
        CGFloat pw=MIN(240,MAX(130,36+[[ev summary] sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11,YES) forKey:NSFontAttributeName]].width));
        if (cx+pw>dRight-16 && cx>first) { row++; cx=first; }
        if (row>=3) break;
        [cells addObject:[NSDictionary dictionaryWithObjectsAndKeys:ev,@"item",
            [NSValue valueWithRect:NSMakeRect(cx,top+6+25*row,pw,22)],@"rect",selectedDay,@"day",nil]];
        cx+=pw+8; placed++;
    }
    if (placed<[list count]) {
        NSDictionary *last=[cells lastObject];
        NSRect r=[[last objectForKey:@"rect"] rectValue];
        [cells removeLastObject];
        [cells addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithUnsignedInteger:[list count]-placed+1],@"more",
            [NSValue valueWithRect:NSMakeRect(NSMinX(r),NSMinY(r),MAX(90,NSWidth(r)),22)],@"rect",selectedDay,@"day",nil]];
    }
    return cells;
}

- (CGFloat)allDayStripHeight {
    NSArray *cells=[self allDayCells];
    if (![cells count]) return 0;
    CGFloat bottom=0, top=[self contentGridTop]+[self bannerHeight];
    for (NSDictionary *cell in cells) bottom=MAX(bottom,NSMaxY([[cell objectForKey:@"rect"] rectValue]));
    return bottom-top+6;
}

- (BOOL)hasVisibleAllDayEvents {
    return [self allDayStripHeight]>0;
}

// ---- Banners and sync status ----

- (NSString *)bannerMessage:(BOOL *)failed retry:(BOOL *)retry {
    *failed=NO; *retry=NO;
    if (toastText) { *failed=toastFailed; return toastText; }
    if (!accounts) return nil;
    if ([accounts sourcesError]) {
        *failed=YES; *retry=YES;
        return [NSString stringWithFormat:@"Couldn’t reach online calendars. %@",[accounts sourcesError]];
    }
    NSMutableArray *bad=[NSMutableArray array];
    for (AgendaCalendar *calendar in [accounts calendars]) if (calendar->error) [bad addObject:calendar];
    if ([bad count]) {
        AgendaCalendar *first=[bad objectAtIndex:0];
        *failed=YES; *retry=YES;
        NSString *more=[bad count]>1?[NSString stringWithFormat:@" (+%lu more)",(unsigned long)([bad count]-1)]:@"";
        return [NSString stringWithFormat:@"Couldn’t load “%@”: %@%@",first->name,first->error,more];
    }
    return nil;
}

- (CGFloat)statusBannerHeight { return LMSizeRow; }
- (CGFloat)bannerHeight { return [self statusBannerHeight]; }
- (CGFloat)statusY { return toolbarBottom; }

- (void)bannerSecondaryClicked:(id)sender {
    if (activeReminderEvent) {
        [self snoozeReminderBanner];
        return;
    }
    BOOL failed, retry;
    [self bannerMessage:&failed retry:&retry];
    if (retry) {
        CalendarLog(@"Calendar opening account settings");
        [LMAccountClient openSettings];
    }
}

- (void)bannerPrimaryClicked:(id)sender {
    if (activeReminderEvent) {
        [self dismissReminderBanner];
        return;
    }
    BOOL failed, retry;
    [self bannerMessage:&failed retry:&retry];
    if (retry) [accounts retryFailed];
    [self clearToast];
}

- (void)updateSyncProgress {
    if (accounts && [accounts loading]) {
        NSUInteger done=0, total=0;
        [accounts syncCountsDone:&done total:&total];
        [syncProgress setCompleted:done total:total label:@"Syncing calendars"];
        [syncProgress setWorkingDelayed:YES];
    } else {
        [syncProgress setWorkingDelayed:NO];
    }
}

- (void)showToast:(NSString *)text error:(BOOL)failed {
    [toastText release]; toastText=[text copy]; toastFailed=failed;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(clearToast) object:nil];
    if (!failed) [self performSelector:@selector(clearToast) withObject:nil afterDelay:4];
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)clearToast {
    [toastText release]; toastText=nil; toastFailed=NO;
    [self layoutControls];
    [self setNeedsDisplay:YES];
    [timelineView setNeedsDisplay:YES];
}

- (void)onlineChanged {
    if ([selectedEvent isOnline]) {
        NSArray *now=[self eventsOn:selectedDay];
        NSUInteger index=[now indexOfObject:selectedEvent];
        if (index==NSNotFound) { [selectedEvent release]; selectedEvent=nil; }
        else { [selectedEvent release]; selectedEvent=[[now objectAtIndex:index] retain]; }
    }
    [self updateSyncProgress];
    [self restorePendingOnlineDrafts];
    [self retryPendingOpen];
    [self layoutControls];
    [self setNeedsDisplay:YES];
    [timelineView setNeedsDisplay:YES];
    [agendaScheduleView reloadLayout];
    [inspectorContent setNeedsDisplay:YES];
    [[sidebarScroll documentView] setNeedsDisplay:YES];
}

- (void)syncRange {
    if (!accounts) return;
    NSCalendarDate *first=midnight([self firstVisibleDay]);
    NSCalendarDate *end=shift(first,0,7*[self weeksShown]);
    if (viewMode==AgendaListView && selectedDay) {
        NSCalendarDate *agendaEnd=shift(midnight(selectedDay),0,21);
        if ([agendaEnd compare:end]==NSOrderedDescending) end=agendaEnd;
    }
    [accounts setRangeFrom:[first timeIntervalSince1970] to:[end timeIntervalSince1970]];
}

- (void)updateReminderBadge {
    BOOL has=(selectedEvent && [selectedEvent hasAlarms]) || [[self upcomingRemindersLimit:1] count]>0;
    reminderButton->badged=has;
    [reminderButton configure:@"Reminders" label:@"" selected:remindersOpen palette:LMPaletteCurrent()];
}

- (CGFloat)timelineTop {
    return [self contentGridTop]+[self bannerHeight]+[self allDayStripHeight];
}

// ---- Sidebar layout shared by drawing, hit testing and scrolling ----

typedef enum { SideGroup, SideCalendar, SideNote } SideKind;
static NSString *const SideSettings=@"settings", *const SideRetry=@"retry";

- (CGFloat)dateControlBottom {
    if (!compact) return 317;
    if (viewMode==AgendaMonthView) return 145+[self weeksShown]*LMSizeTarget+LMSizeRow;
    return viewMode==AgendaWeekView?192:106;
}

- (CGFloat)filtersTop {
    if (!compact) return 317;
    CGFloat y=[self dateControlBottom]+LMSizeMessageRow;
    NSArray *events=[self eventsOn:selectedDay];
    if (![events count]) y+=45;
    for (AgendaItem *event in events) y+=[self agendaRowHeight:event];
    return y;
}
- (NSArray *)calendarRows:(CGFloat *)endY {
    NSMutableArray *rows=[NSMutableArray array];
    NSArray *locals=[self localCalendars];
    NSArray *online=accounts?[accounts calendars]:[NSArray array];
    BOOL grouped=[online count]>0;
    CGFloat y=[self filtersTop]+(grouped?0:4);
    NSMutableArray *groups=[NSMutableArray array];
    if (grouped) {
        [groups addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"On this computer",@"title",locals,@"calendars",nil]];
        NSMutableArray *names=[NSMutableArray array];
        for (AgendaCalendar *calendar in online) if (![names containsObject:calendar->account]) [names addObject:calendar->account];
        for (NSString *name in names) {
            NSMutableArray *members=[NSMutableArray array];
            for (AgendaCalendar *calendar in online) if ([calendar->account isEqual:name]) [members addObject:calendar];
            [groups addObject:[NSDictionary dictionaryWithObjectsAndKeys:[name length]?name:@"Online calendars",@"title",members,@"calendars",nil]];
        }
    } else [groups addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"",@"title",locals,@"calendars",nil]];
    for (NSDictionary *group in groups) {
        NSArray *members=[group objectForKey:@"calendars"];
        if (grouped) {
            NSString *status=@"";
            for (AgendaCalendar *calendar in members) if (calendar->online && calendar->loading) status=@"Loading…";
            for (AgendaCalendar *calendar in members) if (calendar->error) { status=@"Unavailable"; break; }
            [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:SideGroup],@"kind",
                [NSNumber numberWithDouble:y],@"y",[NSNumber numberWithDouble:23],@"h",[group objectForKey:@"title"],@"text",status,@"status",nil]];
            y+=23;
        }
        for (AgendaCalendar *calendar in members) {
            // Grouped lists are denser so several accounts leave room for the day's agenda.
            CGFloat rowHeight=grouped?27:31;
            [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:SideCalendar],@"kind",
                [NSNumber numberWithDouble:y],@"y",[NSNumber numberWithDouble:rowHeight],@"h",calendar,@"calendar",nil]];
            y+=rowHeight;
        }
    }
    if (accounts) {
        NSString *text=nil, *action=nil;
        CGFloat height=0;
        if ([accounts sourcesError] && ![online count]) { text=@"Online calendars could not be loaded."; action=SideRetry; height=76; }
        else if (![accounts loadedSources]) { text=@"Loading online calendars…"; height=30; }
        else if (![online count]) { text=@"Add a Google account in Settings to see its calendars here."; action=SideSettings; height=84; }
        if (text) {
            [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:SideNote],@"kind",
                [NSNumber numberWithDouble:y],@"y",[NSNumber numberWithDouble:height],@"h",text,@"text",action?:(NSString *)@"",@"action",nil]];
            y+=height;
        }
    }
    if (endY) *endY=y;
    return rows;
}

- (CGFloat)agendaRowHeight:(AgendaItem *)event {
    return [event isOnline] && [event isEqual:selectedEvent] ? 60 : 45;
}

- (CGFloat)agendaListTop {
    if (compact) return [self dateControlBottom]+32;
    CGFloat endY;
    [self calendarRows:&endY];
    return endY+12+71;
}

- (NSString *)sidebarKeyAtDocumentPoint:(NSPoint)point {
    point.y+=62;
    CGFloat endY=0;
    NSArray *rows=[self calendarRows:&endY];
    CGFloat width=NSWidth([[sidebarScroll documentView] bounds]);
    CGFloat dx=compact?(width-36)/7:28, dy=compact?LMSizeTarget:23;
    if (compact && viewMode==AgendaWeekView && point.x>=8 && point.x<width-8 && point.y>=95 && point.y<147) {
        NSInteger col=floor((point.x-8)*7/(width-16));
        return [NSString stringWithFormat:@"wday:%@",isoDay(shift([self weekStartFor:selectedDay],0,col))];
    }
    if ((!compact || viewMode==AgendaMonthView) && point.x>=18 && point.x<18+7*dx &&
        point.y>=132 && point.y<132+dy*[self weeksShown]) {
        NSInteger day=(NSInteger)floor((point.y-132)/dy)*7+(NSInteger)floor((point.x-18)/dx);
        return [NSString stringWithFormat:@"day:%@",isoDay(shift([self firstVisibleDay],0,day))];
    }
    if (point.y>=[self filtersTop] && point.y<endY) {
        for (NSDictionary *row in rows) {
            CGFloat y=[[row objectForKey:@"y"] doubleValue], h=[[row objectForKey:@"h"] doubleValue];
            if (point.y<y || point.y>=y+h) continue;
            AgendaCalendar *calendar=[row objectForKey:@"calendar"];
            if (calendar) return [@"cal:" stringByAppendingString:calendar->key];
            NSString *action=[row objectForKey:@"action"];
            if ([action length] && point.y>=y+h-32 && point.x<150)
                return [@"note:" stringByAppendingString:action];
            break;
        }
    } else if (point.y>=[self agendaListTop]) {
        CGFloat y=[self agendaListTop];
        for (AgendaItem *ev in [self eventsOn:selectedDay]) {
            CGFloat rh=[self agendaRowHeight:ev];
            if (point.y<y+rh) return [@"ev:" stringByAppendingString:[ev itemKey]];
            y+=rh;
        }
    }
    return nil;
}

- (void)updateSidebarHoverPoint:(NSPoint)winPt active:(BOOL)inside {
    NSString *next=nil;
    if (inside && [[self window] isKeyWindow] && !LMWindowHasActiveSheet([self window]) &&
        LMViewAcceptsPointerAtWindowPoint(sidebarScroll, winPt)) {
        NSView *doc=[sidebarScroll documentView];
        NSPoint local=[doc convertPoint:winPt fromView:nil];
        if (NSPointInRect([self convertPoint:winPt fromView:nil],[sidebarScroll frame]))
            next=[self sidebarKeyAtDocumentPoint:local];
    }
    if (next!=hoveredSidebarKey && ![next isEqual:hoveredSidebarKey]) {
        [hoveredSidebarKey release];
        hoveredSidebarKey=[next copy];
        LMSpringTargetSpec(&sidebarHoverWash,next?LMOpacityHover:0,LMMotionNow(),LMSpringEffectsFast,LMReducedMotion());
        [[sidebarScroll documentView] setNeedsDisplay:YES];
    }
}

- (void)setSidebarPressedPoint:(NSPoint)winPt down:(BOOL)down {
    NSString *next=nil;
    if (down && ![LMReview activeIn:[self window]]) {
        NSView *doc=[sidebarScroll documentView];
        next=[self sidebarKeyAtDocumentPoint:[doc convertPoint:winPt fromView:nil]];
    }
    if (next!=pressedSidebarKey && ![next isEqual:pressedSidebarKey]) {
        [pressedSidebarKey release];
        pressedSidebarKey=[next copy];
    }
    LMSpringTargetSpec(&sidebarPressWash,next?LMOpacityPressed:0,LMMotionNow(),LMSpringEffectsFast,LMReducedMotion());
    [[sidebarScroll documentView] setNeedsDisplay:YES];
}

- (void)retireFocusFrom:(NSView *)container {
    NSResponder *resp=[[self window] firstResponder];
    if ([resp isKindOfClass:[NSView class]] && [(NSView *)resp isDescendantOf:container])
        [[self window] makeFirstResponder:self];
}

- (void)layoutDetailViews {
    NSRect bounds=[self bounds];
    CGFloat height=NSHeight(bounds);
    if (!compact && (viewMode==AgendaWeekView || viewMode==AgendaDayView)) {
        CGFloat top=[self timelineTop];
        NSRect tf=NSMakeRect(NSMinX(detailPane)+1,top+modeSettleOffset,
            MAX(100,NSWidth(detailPane)-1),MAX(100,height-top-modeSettleOffset));
        [timelineScroll setFrame:tf];
        [timelineView setFrameSize:NSMakeSize(NSWidth([[timelineScroll contentView] bounds]),24*hourHeight)];
        [timelineScroll setHidden:NO];
        [timelineView setNeedsDisplay:YES];
    } else {
        [timelineScroll setHidden:YES];
    }
    if (!compact && viewMode==AgendaListView) {
        CGFloat top=[self statusY]+[self bannerHeight];
        NSRect af=NSMakeRect(NSMinX(detailPane)+1,top+modeSettleOffset,
            MAX(100,NSWidth(detailPane)-1),MAX(100,height-top-modeSettleOffset));
        [agendaViewScroll setFrame:af];
        [agendaScheduleView reloadLayout];
        [agendaViewScroll setHidden:NO];
    } else {
        [agendaViewScroll setHidden:YES];
    }
}

- (void)transition:(LMTransition *)change layoutAtProgress:(CGFloat)progress {
    if (change==inspectorTransition) {
        NSRect bounds=[self bounds];
        BOOL rtl=LMViewIsRTL(self);
        LMLayout closedPanes=LMColumns(bounds,(LMColumnOptions){
            .hasNavigation=YES,.navigationWidth=233,.navigationMin=233,
            .detailMin=7*LMSizeMessageRow+timeGutter,.inspector=NO,.rtl=rtl,.page=LMNavigation });
        LMLayout openPanes=LMColumns(bounds,(LMColumnOptions){
            .hasNavigation=YES,.navigationWidth=233,.navigationMin=233,
            .detailMin=7*LMSizeMessageRow+timeGutter,.inspector=YES,.rtl=rtl,.page=LMNavigation });
        if (openPanes.inspectorMode==LMInspectorDocked && !compact) {
            CGFloat t=MIN(1.0,MAX(0.0,progress));
            CGFloat x0=NSMinX(closedPanes.detail), x1=NSMinX(openPanes.detail);
            CGFloat mx0=NSMaxX(closedPanes.detail), mx1=NSMaxX(openPanes.detail);
            CGFloat left=round(x0+(x1-x0)*t), right=round(mx0+(mx1-mx0)*t);
            detailPane=NSMakeRect(left,0,MAX(0,right-left),NSHeight(bounds));
            [self layoutDetailViews];
            [self alignSelection:NO];
            [self setNeedsDisplay:YES];
        }
    } else if (change==modeTransition) {
        CGFloat t=MIN(1.0,MAX(0.0,progress));
        modeSettleOffset=LMReducedMotion()?0.0:round((1.0-t)*6.0);
        [self layoutDetailViews];
        [self setNeedsDisplay:YES];
    }
}

- (void)toggleInspector:(id)sender {
    if (LMWindowHasActiveSheet([self window])) return;
    inspectorVisible=!inspectorVisible;
    if (!inspectorVisible) {
        [self retireFocusFrom:inspectorDrawer];
        [inspectorDrawer setAcceptingInput:NO];
    }
    [inspectorMenuItem setTitle:inspectorVisible?@"Hide Event Inspector":@"Show Event Inspector"];
    [self layoutControlsAnimatedInspector:YES];
    [self setNeedsDisplay:YES];
}

- (void)closeInspector:(id)sender {
    if (!inspectorVisible) return;
    [self toggleInspector:sender];
}

- (void)layoutControls {
    [self layoutControlsAnimatedInspector:NO];
}

- (void)layoutControlsAnimatedInspector:(BOOL)animateInspector {
    NSRect bounds=[self bounds];
    CGFloat width=NSWidth(bounds), height=NSHeight(bounds);
    if (width<64 || height<64) return;
    BOOL rtl=LMViewIsRTL(self);
    LMPalette pal=LMPaletteCurrent();

    LMLayout closedPanes=LMColumns(bounds,(LMColumnOptions){
        .hasNavigation=YES,.navigationWidth=233,.navigationMin=233,
        .detailMin=7*LMSizeMessageRow+timeGutter,.inspector=NO,.rtl=rtl,.page=LMNavigation });
    LMLayout activePanes=LMColumns(bounds,(LMColumnOptions){
        .hasNavigation=YES,.navigationWidth=233,.navigationMin=233,
        .detailMin=7*LMSizeMessageRow+timeGutter,.inspector=inspectorVisible,.rtl=rtl,.page=LMNavigation });
    compact=NSIsEmptyRect(closedPanes.detail) || height<(LMSizeHeader+88+LMSizeRow+6*LMSizeTarget*2);
    side=compact?width:NSWidth(closedPanes.navigation);

    CGFloat leadStart=compact?(LMHeaderLeadingInset()+92):MAX(side+16,LMHeaderLeadingInset()+92);
    CGFloat trailEnd=width-(LMHeaderControlsInset()+LMSizeDragMin);
    BOOL wideNew=(trailEnd-leadStart)>=668;
    CGFloat newW=wideNew?124:LMSizeTarget;
    CGFloat segW=wideNew?296:272;
    CGFloat clusterW=32+8+32+8+32+4+32+8+68+8+newW;
    splitToolbar=compact || (trailEnd-leadStart < segW+12+clusterW);
    twoRowToolbar=splitToolbar && width<560;
    toolbarBottom=!splitToolbar?LMSizeHeader:(twoRowToolbar?LMSizeHeader+78:LMSizeHeader+44);

    if (!splitToolbar) {
        CGFloat y=floor((LMSizeHeader-LMSizeControl)/2.0);
        [modeSegments setFrame:LMLogicalRect(bounds,NSMakeRect(leadStart,y,segW,LMSizeControl),rtl)];
        NSString *newTitle=wideNew?@"New Event":@"";
        if (![[newEventButton title] isEqual:newTitle])
            [newEventButton configure:@"New event" label:newTitle selected:NO palette:pal];
        CGFloat cursor=trailEnd;
        cursor-=newW;
        [newEventButton setFrame:LMLogicalRect(bounds,NSMakeRect(cursor,y,newW,LMSizeControl),rtl)];
        cursor-=LMSpace2+68;
        [todayButton setFrame:LMLogicalRect(bounds,NSMakeRect(cursor,y,68,LMSizeControl),rtl)];
        cursor-=LMSpace2+32;
        [nextButton setFrame:LMLogicalRect(bounds,NSMakeRect(cursor,y,32,LMSizeControl),rtl)];
        cursor-=LMSpace1+32;
        [prevButton setFrame:LMLogicalRect(bounds,NSMakeRect(cursor,y,32,LMSizeControl),rtl)];
        cursor-=LMSpace2+32;
        [reminderButton setFrame:LMLogicalRect(bounds,NSMakeRect(cursor,y,32,LMSizeControl),rtl)];
        cursor-=LMSpace2+32;
        [inspectorButton setFrame:LMLogicalRect(bounds,NSMakeRect(cursor,y,32,LMSizeControl),rtl)];

        CGFloat syncAvail=cursor-(leadStart+segW)-24;
        if (syncAvail>=72) {
            CGFloat pw=MIN(116,syncAvail);
            [syncProgress setFrame:LMLogicalRect(bounds,
                NSMakeRect(leadStart+segW+12,floor((LMSizeHeader-LMSizeProgressHeight)/2.0),pw,LMSizeProgressHeight),rtl)];
        } else {
            [syncProgress setFrame:LMLogicalRect(bounds,
                NSMakeRect(width-112,toolbarBottom+floor((LMSizeRow-LMSizeProgressHeight)/2.0),96,LMSizeProgressHeight),rtl)];
        }
    } else if (!twoRowToolbar) {
        CGFloat y=LMSizeHeader+6;
        CGFloat subSegW=MIN(296,MAX(272,width-284));
        [modeSegments setFrame:LMLogicalRect(bounds,NSMakeRect(12,y,subSegW,LMSizeControl),rtl)];
        if (![[newEventButton title] isEqual:@""])
            [newEventButton configure:@"New event" label:@"" selected:NO palette:pal];
        CGFloat cursor=width-12;
        cursor-=32;
        [newEventButton setFrame:LMLogicalRect(bounds,NSMakeRect(cursor,y,32,LMSizeControl),rtl)];
        cursor-=LMSpace2+64;
        [todayButton setFrame:LMLogicalRect(bounds,NSMakeRect(cursor,y,64,LMSizeControl),rtl)];
        cursor-=LMSpace1+32;
        [nextButton setFrame:LMLogicalRect(bounds,NSMakeRect(cursor,y,32,LMSizeControl),rtl)];
        cursor-=LMSpace1+32;
        [prevButton setFrame:LMLogicalRect(bounds,NSMakeRect(cursor,y,32,LMSizeControl),rtl)];
        cursor-=LMSpace1+32;
        [reminderButton setFrame:LMLogicalRect(bounds,NSMakeRect(cursor,y,32,LMSizeControl),rtl)];
        cursor-=LMSpace1+32;
        [inspectorButton setFrame:LMLogicalRect(bounds,NSMakeRect(cursor,y,32,LMSizeControl),rtl)];
        [syncProgress setFrame:LMLogicalRect(bounds,
            NSMakeRect(width-108,toolbarBottom+floor((LMSizeRow-LMSizeProgressHeight)/2.0),92,LMSizeProgressHeight),rtl)];
    } else {
        CGFloat row1Y=LMSizeHeader+5, row2Y=LMSizeHeader+41;
        [modeSegments setFrame:LMLogicalRect(bounds,NSMakeRect(12,row1Y,MAX(128,width-24),LMSizeControl),rtl)];
        if (![[newEventButton title] isEqual:@""])
            [newEventButton configure:@"New event" label:@"" selected:NO palette:pal];
        [prevButton setFrame:LMLogicalRect(bounds,NSMakeRect(12,row2Y,32,LMSizeControl),rtl)];
        [todayButton setFrame:LMLogicalRect(bounds,NSMakeRect(48,row2Y,68,LMSizeControl),rtl)];
        [nextButton setFrame:LMLogicalRect(bounds,NSMakeRect(120,row2Y,32,LMSizeControl),rtl)];
        CGFloat cursor=width-12;
        cursor-=34;
        [newEventButton setFrame:LMLogicalRect(bounds,NSMakeRect(cursor,row2Y,34,LMSizeControl),rtl)];
        cursor-=LMSpace1+32;
        [reminderButton setFrame:LMLogicalRect(bounds,NSMakeRect(cursor,row2Y,32,LMSizeControl),rtl)];
        cursor-=LMSpace1+32;
        [inspectorButton setFrame:LMLogicalRect(bounds,NSMakeRect(cursor,row2Y,32,LMSizeControl),rtl)];
        [syncProgress setFrame:LMLogicalRect(bounds,
            NSMakeRect(width-96,toolbarBottom+floor((LMSizeRow-LMSizeProgressHeight)/2.0),80,LMSizeProgressHeight),rtl)];
    }
    [modeSegments resizeSubviewsWithOldSize:NSZeroSize];
    if ([modeSegments selectedIndex]!=(NSInteger)viewMode) [modeSegments setSelectedIndex:viewMode];

    // Status / reminder banner tactile buttons
    BOOL failed=NO, retry=NO;
    NSString *banner=[self bannerMessage:&failed retry:&retry];
    CGFloat sy=[self statusY];
    if (activeReminderEvent) {
        [bannerSecondaryButton setHidden:NO];
        [bannerSecondaryButton configure:@"Snooze reminder 5 minutes" label:@"Snooze 5m" selected:NO palette:pal];
        [bannerSecondaryButton setFrame:LMLogicalRect(bounds,NSMakeRect(width-190,sy+2,90,LMSizeControl),rtl)];
        [bannerPrimaryButton setHidden:NO];
        [bannerPrimaryButton setPrimary:YES];
        [bannerPrimaryButton setOutlined:NO];
        [bannerPrimaryButton configure:@"Dismiss reminder" label:@"Dismiss" selected:NO palette:pal];
        [bannerPrimaryButton setFrame:LMLogicalRect(bounds,NSMakeRect(width-94,sy+2,80,LMSizeControl),rtl)];
    } else if (banner) {
        if (retry) {
            [bannerSecondaryButton setHidden:NO];
            [bannerSecondaryButton configure:@"Account settings" label:@"Settings" selected:NO palette:pal];
            [bannerSecondaryButton setFrame:LMLogicalRect(bounds,NSMakeRect(width-190,sy+2,90,LMSizeControl),rtl)];
            [bannerPrimaryButton setHidden:NO];
            [bannerPrimaryButton setPrimary:YES];
            [bannerPrimaryButton setOutlined:NO];
            [bannerPrimaryButton configure:@"Retry calendar sync" label:@"Retry" selected:NO palette:pal];
            [bannerPrimaryButton setFrame:LMLogicalRect(bounds,NSMakeRect(width-94,sy+2,80,LMSizeControl),rtl)];
        } else {
            [bannerSecondaryButton setHidden:YES];
            [bannerPrimaryButton setHidden:NO];
            [bannerPrimaryButton setPrimary:NO];
            [bannerPrimaryButton setOutlined:YES];
            [bannerPrimaryButton configure:@"Dismiss notice" label:@"Dismiss" selected:NO palette:pal];
            [bannerPrimaryButton setFrame:LMLogicalRect(bounds,NSMakeRect(width-94,sy+2,80,LMSizeControl),rtl)];
        }
    } else {
        [bannerSecondaryButton setHidden:YES];
        [bannerPrimaryButton setHidden:YES];
    }

    // Sidebar + selected-event action drawer transition (LMSpringSpatialDefault)
    CGFloat topBar=compact?([self statusY]+LMSizeRow):toolbarBottom;
    CGFloat sideX=compact?0:(rtl?width-side:0);
    CGFloat sideW=compact?width:(side-1);
    CGFloat drawerH=48;
    BOOL wantActionDrawer=(selectedEvent!=nil);
    if (!wantActionDrawer && actionDrawerOpen) {
        [self retireFocusFrom:actionDrawer];
        [actionDrawer setAcceptingInput:NO];
    }
    if (selectedEvent) {
        BOOL online=[selectedEvent isOnline], editable=[selectedEvent editable];
        NSString *editLabel=(online && !editable)?@"View":@"Edit";
        [editActionButton configure:editLabel label:editLabel selected:NO palette:pal];
        [reminderActionButton setEnabled:!online];
        [reminderActionButton configure:@"Event reminders" label:@"Reminder" selected:remindersOpen palette:pal];
        [deleteActionButton setEnabled:editable];
        [deleteActionButton configure:@"Delete event" label:@"Delete" selected:NO palette:pal];
    }
    [actionBarContent setFrame:NSMakeRect(0,0,sideW,drawerH)];
    CGFloat actLead=MAX(9,floor((sideW-214)/2.0));
    if (sideW<=240) actLead=9;
    [editActionButton setFrame:LMLogicalRect(NSMakeRect(0,0,sideW,drawerH),NSMakeRect(actLead,8,54,LMSizeControl),rtl)];
    [reminderActionButton setFrame:LMLogicalRect(NSMakeRect(0,0,sideW,drawerH),NSMakeRect(actLead+60,8,84,LMSizeControl),rtl)];
    [deleteActionButton setFrame:LMLogicalRect(NSMakeRect(0,0,sideW,drawerH),NSMakeRect(actLead+150,8,64,LMSizeControl),rtl)];

    NSRect scrollClosed=NSMakeRect(sideX,topBar,sideW,MAX(1,height-topBar));
    NSRect scrollOpen=NSMakeRect(sideX,topBar,sideW,MAX(1,height-topBar-drawerH));
    NSRect drawerOpenRect=NSMakeRect(sideX,MAX(topBar,height-drawerH),sideW,drawerH);
    BOOL animateAction=(actionTransitionReady && wantActionDrawer!=actionDrawerOpen && [[self window] isVisible]);
    if (!animateAction) {
        [actionTransition stop];
        [actionTransition release];
        actionTransition=[[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
        [actionTransition move:sidebarScroll from:scrollClosed to:scrollOpen];
        [actionTransition reveal:actionDrawer frame:drawerOpenRect edge:NSMaxYEdge];
        [actionTransition setExpanded:wantActionDrawer animated:NO];
        actionTransitionReady=YES;
    } else if (wantActionDrawer!=actionDrawerOpen) {
        if (![actionTransition isRunning]) {
            [actionTransition release];
            actionTransition=[[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
            [actionTransition move:sidebarScroll from:scrollClosed to:scrollOpen];
            [actionTransition reveal:actionDrawer frame:drawerOpenRect edge:NSMaxYEdge];
            [actionTransition setExpanded:actionDrawerOpen animated:NO];
        }
        [actionTransition setExpanded:wantActionDrawer animated:YES];
    }
    actionDrawerOpen=wantActionDrawer;

    CGFloat availScroll=NSHeight([sidebarScroll frame]);
    CGFloat needed=[self agendaListTop]-62+10;
    NSArray *events=selectedDay?[self eventsOn:selectedDay]:[NSArray array];
    if (![events count]) needed+=45;
    for (AgendaItem *ev in events) needed+=[self agendaRowHeight:ev];
    if (compact) {
        CGFloat end=0;
        [self calendarRows:&end];
        needed=end-62+LMSpace3;
    }
    [sidebarScroll setHasVerticalScroller:needed>availScroll];
    [[sidebarScroll documentView] setFrameSize:NSMakeSize([sidebarScroll contentSize].width,MAX(needed,availScroll))];
    [[sidebarScroll documentView] setNeedsDisplay:YES];

    // Trailing Event Inspector Drawer (LMTransition with LMSpringSpatialDefault)
    CGFloat inspTop=toolbarBottom+[self bannerHeight];
    CGFloat inspH=MAX(120,height-inspTop);
    CGFloat inspW=(activePanes.inspectorMode==LMInspectorPage)?width:MIN(LMLayoutInspector,MAX(220,width-16));
    CGFloat inspX=rtl?0:(width-inspW);
    NSRect inspOpenRect=NSMakeRect(inspX,inspTop,inspW,inspH);
    [inspectorContent setFrame:NSMakeRect(0,0,inspW,inspH)];
    [inspectorCloseButton setFrame:LMLogicalRect(NSMakeRect(0,0,inspW,inspH),NSMakeRect(inspW-40,7,32,32),rtl)];
    BOOL hasSel=(selectedEvent!=nil);
    [inspectorEditButton setHidden:!hasSel];
    [inspectorReminderButton setHidden:!hasSel];
    [inspectorDeleteButton setHidden:!hasSel];
    if (hasSel) {
        BOOL online=[selectedEvent isOnline], editable=[selectedEvent editable];
        NSString *editLabel=(online && !editable)?@"View":@"Edit";
        [inspectorEditButton configure:editLabel label:editLabel selected:NO palette:pal];
        [inspectorReminderButton setEnabled:!online];
        [inspectorDeleteButton setEnabled:editable];
        CGFloat btnY=MAX(54,inspH-42);
        [inspectorEditButton setFrame:LMLogicalRect(NSMakeRect(0,0,inspW,inspH),NSMakeRect(14,btnY,58,32),rtl)];
        [inspectorReminderButton setFrame:LMLogicalRect(NSMakeRect(0,0,inspW,inspH),NSMakeRect(78,btnY,92,32),rtl)];
        [inspectorDeleteButton setFrame:LMLogicalRect(NSMakeRect(0,0,inspW,inspH),NSMakeRect(inspW-14-88,btnY,88,32),rtl)];
    }
    [inspectorContent setNeedsDisplay:YES];
    [inspectorButton configure:@"Event Inspector" label:@"" selected:inspectorVisible palette:pal];

    NSRect targetDetail=compact?NSZeroRect:
        ((inspectorVisible && activePanes.inspectorMode==LMInspectorDocked)?activePanes.detail:closedPanes.detail);
    BOOL doAnimInsp=animateInspector && inspectorTransitionReady && [[self window] isVisible];
    if (!doAnimInsp) {
        [inspectorTransition setLayoutDelegate:nil];
        [inspectorTransition stop];
        [inspectorTransition release];
        inspectorTransition=[[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
        [inspectorTransition setLayoutDelegate:self];
        [inspectorTransition reveal:inspectorDrawer frame:inspOpenRect edge:rtl?NSMinXEdge:NSMaxXEdge];
        detailPane=targetDetail;
        [inspectorTransition setExpanded:inspectorVisible animated:NO];
        inspectorTransitionReady=YES;
    } else if (inspectorVisible!=inspectorOpenState) {
        if (![inspectorTransition isRunning]) {
            [inspectorTransition setLayoutDelegate:nil];
            [inspectorTransition release];
            inspectorTransition=[[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
            [inspectorTransition setLayoutDelegate:self];
            [inspectorTransition reveal:inspectorDrawer frame:inspOpenRect edge:rtl?NSMinXEdge:NSMaxXEdge];
            [inspectorTransition setExpanded:inspectorOpenState animated:NO];
        }
        [inspectorTransition setExpanded:inspectorVisible animated:YES];
    }
    if (![inspectorTransition isRunning]) detailPane=targetDetail;
    inspectorOpenState=inspectorVisible;

    [self layoutDetailViews];

    CGFloat popW=292, popH=MIN(376,height-76);
    NSRect remFrame=[reminderButton frame];
    CGFloat popX=MIN(MAX(8,NSMaxX(remFrame)-popW+64),MAX(8,width-popW-12));
    CGFloat popY=NSMaxY(remFrame)+LMSpace1;
    [remindersPopover setFrame:NSMakeRect(popX,popY,popW,MIN(popH,MAX(160,height-popY-12)))];
    [remindersPopover setHidden:!remindersOpen];
    [self updateReminderBadge];
    [halo setFrame:bounds];
    [self alignSelection:NO];
    if (selectedDay) LMAccessibilityCollectionDidChange(self);
}

- (void)resizeSubviewsWithOldSize:(NSSize)old {
    if (LMHeaderClass()) [super resizeSubviewsWithOldSize:old];
    BOOL wasCompact=compact;
    [self layoutControls];
    if (wasCompact!=compact) {
        if (compact) [[sidebarScroll documentView] scrollPoint:NSMakePoint(0,MAX(0,[self agendaListTop]-145))];
        else [[sidebarScroll documentView] scrollPoint:NSZeroPoint];
        [self revealSelectedEvent];
    }
}

- (void)scrollTimelineToSensibleHour {
    if (compact || (viewMode!=AgendaWeekView && viewMode!=AgendaDayView)) return;
    int earliest=8*60;
    NSArray *events=[self timedEventsOn:selectedDay];
    if ([events count]) {
        int first=[[events objectAtIndex:0] startMinuteOnDay:selectedDay];
        if (first<earliest) earliest=MAX(0,first-30);
    }
    if (selectedEvent && ![selectedEvent allDay]) earliest=MAX(0,[selectedEvent startMinuteOnDay:selectedDay]-90);
    CGFloat targetY=MAX(0,(earliest/60.0-0.5)*hourHeight);
    CGFloat maxY=MAX(0,NSHeight([timelineView bounds])-NSHeight([[timelineScroll contentView] bounds]));
    [[timelineScroll contentView] scrollToPoint:NSMakePoint(0,MIN(targetY,maxY))];
    [timelineScroll reflectScrolledClipView:[timelineScroll contentView]];
}

- (void)modeSegmentChanged:(id)sender {
    if (LMWindowHasActiveSheet([self window])) return;
    NSInteger idx=[modeSegments selectedIndex];
    if (idx>=0 && idx<=3) [self setViewMode:(AgendaViewMode)idx];
    [[self window] makeFirstResponder:self];
}

- (void)setViewMode:(AgendaViewMode)mode {
    if (viewMode==mode) {
        if (compact) [[sidebarScroll documentView] scrollPoint:NSZeroPoint];
        return;
    }
    // Retire focus from outgoing mode scroll views before hiding them.
    if (mode!=AgendaWeekView && mode!=AgendaDayView) [self retireFocusFrom:timelineScroll];
    if (mode!=AgendaListView) [self retireFocusFrom:agendaViewScroll];
    viewMode=mode;
    if ([modeSegments selectedIndex]!=(NSInteger)mode) [modeSegments setSelectedIndex:mode];
    NSString *prevTip=mode==AgendaMonthView?@"Previous month":mode==AgendaWeekView?@"Previous week":
        mode==AgendaDayView?@"Previous day":@"Previous week";
    NSString *nextTip=mode==AgendaMonthView?@"Next month":mode==AgendaWeekView?@"Next week":
        mode==AgendaDayView?@"Next day":@"Next week";
    [prevButton configure:prevTip label:@"" selected:NO palette:LMPaletteCurrent()];
    [nextButton configure:nextTip label:@"" selected:NO palette:LMPaletteCurrent()];
    [self syncRange];
    [self layoutControls];
    if (compact) [[sidebarScroll documentView] scrollPoint:NSZeroPoint];
    [self scrollTimelineToSensibleHour];
    if (viewMode==AgendaListView) [agendaScheduleView reloadLayout];

    [modeTransition setLayoutDelegate:nil];
    [modeTransition stop];
    [modeTransition release];
    modeTransition=[[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
    [modeTransition setLayoutDelegate:self];
    [modeTransition setExpanded:NO animated:NO];
    [modeTransition setExpanded:YES animated:[[self window] isVisible] && !LMReducedMotion()];

    [self alignSelection:YES];
    [self setNeedsDisplay:YES];
    static NSString *const names[]={@"Month",@"Week",@"Day",@"Agenda"};
    CalendarLog(@"Calendar view: %@, selected %@",names[mode],format(selectedDay,@"%Y-%m-%d"));
}

- (void)openDay:(NSCalendarDate *)day {
    [self selectDay:day event:nil];
    [self setViewMode:AgendaDayView];
}

- (NSUInteger)weeksShown {
    NSUInteger offset=LMWeekColumn([month dayOfWeek]);
    NSUInteger last=[shift(shift(month,1,0),0,-1) dayOfMonth];
    return (offset+last+6)/7;
}

- (NSCalendarDate *)firstVisibleDay {
    return shift(month,0,-LMWeekColumn([month dayOfWeek]));
}

- (void)selectDay:(NSCalendarDate *)day event:(AgendaItem *)event {
    // Choosing anything else ends the wait for an event from an online calendar.
    [pendingOpen release]; pendingOpen=nil;
    NSCalendarDate *first=atDate(day,1,0,0);
    [first retain]; [month release]; month=first;
    [day retain]; [selectedDay release]; selectedDay=day;
    if (!event) agendaFocus=NO;
    [event retain]; [selectedEvent release]; selectedEvent=event;
    [[self window] setTitle:@"Calendar"];
    [self syncRange];
    [self layoutControls];
    [self revealSelectedEvent];
    [self alignSelection:YES];
    if (remindersOpen) [remindersPopover reloadUpcoming];
    if (viewMode==AgendaListView) [agendaScheduleView reloadLayout];
    [inspectorContent setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
    [timelineView setNeedsDisplay:YES];
    CalendarLog(@"Calendar month %@, selected %@%@",format(month,@"%Y-%m"),format(day,@"%Y-%m-%d"),
        event?[NSString stringWithFormat:@", %@",[event summary]]:@"");
}

// A selection made in the grid can sit below the visible part of a long agenda.
- (void)revealSelectedEvent {
    if (!selectedEvent) {
        if (compact && selectedDay) [[sidebarScroll documentView] scrollRectToVisible:NSMakeRect(0,[self agendaListTop]-130,1,126)];
        return;
    }
    CGFloat y=[self agendaListTop];
    for (AgendaItem *item in [self eventsOn:selectedDay]) {
        CGFloat rowHeight=[self agendaRowHeight:item];
        if ([item isEqual:selectedEvent]) {
            [[sidebarScroll documentView] scrollRectToVisible:NSMakeRect(0,y-62-6,side,rowHeight+12)];
            return;
        }
        y+=rowHeight;
    }
}

- (NSArray *)upcomingRemindersLimit:(NSUInteger)limit {
    if (!selectedDay) return [NSArray array];
    NSMutableArray *list=[NSMutableArray array];
    NSMutableSet *seen=[NSMutableSet set];
    NSCalendarDate *base=atDate(selectedDay,[selectedDay dayOfMonth],0,0);
    for (int offset=0;offset<45 && [list count]<limit;offset++) {
        NSCalendarDate *d=shift(base,0,offset);
        for (AgendaItem *ev in [self eventsOn:d]) {
            if (![ev hasAlarms]) continue;
            NSString *key=[NSString stringWithFormat:@"%@-%@",[ev itemKey],format(d,@"%Y%m%d")];
            if ([seen containsObject:key]) continue;
            [seen addObject:key];
            [list addObject:[NSDictionary dictionaryWithObjectsAndKeys:ev,@"event",d,@"day",nil]];
            if ([list count]>=limit) break;
        }
    }
    return list;
}

- (BOOL)canChangeAlarms:(id)event {
    if (!event) return NO;
    if ([event rrule]) {
        [self closeRemindersPopover];
        [self showToast:@"Save this occurrence separately before changing its reminder." error:YES];
        return NO;
    }
    if (![[event store] writable] || [[event store] elementWithUID:[event UID]]!=event) {
        [self showToast:@"This event changed or is read only. Reopen it to check." error:YES];
        return NO;
    }
    return YES;
}

- (BOOL)changeAlarms:(NSArray *)alarms event:(id)event previous:(NSData *)before {
    id copy=unarchiveEvent(before);
    if (!copy || ![eventArchive(event) isEqual:before]) {
        [self showToast:@"Couldn’t verify the event. Reopen it to check." error:YES]; return NO;
    }
    [copy setAlarms:alarms];
    if (![self replaceLocal:event with:copy inStore:[event store]]) {
        [self showToast:@"Couldn’t write the reminder. Check storage and try again." error:YES]; return NO;
    }
    [self recordChange:copy previous:before name:@"Change Reminder"];
    [self selectDay:selectedDay event:[AgendaItem localEvent:copy]];
    [self showToast:[alarms count]?@"Reminder updated on this device.":@"Reminder removed on this device." error:NO];
    [self updateReminderBadge];
    [self setNeedsDisplay:YES];
    [timelineView setNeedsDisplay:YES];
    return YES;
}

- (void)applyReminderMinutes:(NSInteger)minutes toEvent:(AgendaItem *)item {
    id event=[item event];
    if (![self canChangeAlarms:event]) return;
    NSArray *alarms=[NSArray array];
    if (minutes>=0) {
        id alarm=[LMCalAlarm alarm];
        [alarm setRelativeTrigger:-(double)minutes*60.0];
        alarms=[NSArray arrayWithObject:alarm];
    }
    NSString *title=[[[item summary] copy] autorelease];
    if ([self changeAlarms:alarms event:event previous:eventArchive(event)])
        CalendarLog(@"Calendar reminder: %@ -> %@",title,minutes<0?@"None":reminderLabelForOffset(-(double)minutes*60.0));
}

- (void)openCustomAlarmsForSelected:(id)sender {
    id event=[selectedEvent event];
    if (![self canChangeAlarms:event]) return;
    [self closeRemindersPopover];
    NSData *before=eventArchive(event);
    id draft=unarchiveEvent(before);
    if (!draft) { [self showToast:@"Couldn’t copy this event. Reopen it to check." error:YES]; return; }
    NSArray *edited=[LMAlarmEditor editAlarms:[draft alarms] parentWindow:[self window]];
    if (edited) [self changeAlarms:edited event:event previous:before];
}

- (void)toggleRemindersPopover:(id)sender {
    if (LMWindowHasActiveSheet([self window])) return;
    remindersOpen=!remindersOpen;
    if (remindersOpen) [remindersPopover reloadUpcoming];
    [self layoutControls];
    [[self window] makeFirstResponder:self];
    [self setNeedsDisplay:YES];
}

- (void)closeRemindersPopover {
    if (!remindersOpen) return;
    remindersOpen=NO;
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

// Every alert due after one moment and up to another, the earliest first.
- (NSArray *)remindersAfter:(NSDate *)from until:(NSDate *)to {
    NSMutableArray *found=[NSMutableArray array];
    for (LMCalEvent *ev in [manager allEvents]) {
        if (![ev hasAlarms]) continue;
        NSCalendarDate *start=[[ev startDate] calendarDate];
        if (!start) continue;
        for (LMCalAlarm *alarm in [ev alarms]) {
            NSTimeInterval lead=[alarm relativeTrigger];
            NSMutableArray *starts=[NSMutableArray array];
            if ([alarm isAbsoluteTrigger] || ![ev rrule]) [starts addObject:start];
            else {
                NSCalendarDate *day=midnight([NSCalendarDate dateWithTimeIntervalSinceReferenceDate:
                    [from timeIntervalSinceReferenceDate]-lead]);
                NSDate *last=[to dateByAddingTimeInterval:-lead];
                for (;[day compare:last]!=NSOrderedDescending;day=shift(day,0,1))
                    // A date changed on its own is an event of its own, with its own alerts.
                    if ([[ev rrule] occursOnDay:day fromStart:midnight(start) durationMinutes:1440 allDay:YES] &&
                        ![[ev store] elementWithUID:occurrenceUID(ev,day)])
                        [starts addObject:[NSCalendarDate dateWithYear:[day yearOfCommonEra] month:[day monthOfYear]
                            day:[day dayOfMonth] hour:[start hourOfDay] minute:[start minuteOfHour]
                            second:[start secondOfMinute] timeZone:[day timeZone]]];
            }
            for (NSCalendarDate *occurrence in starts) {
                NSDate *due=[alarm isAbsoluteTrigger]?[[alarm absoluteTrigger] calendarDate]:
                    [occurrence dateByAddingTimeInterval:lead];
                if (!due || [due compare:from]!=NSOrderedDescending || [due compare:to]==NSOrderedDescending) continue;
                [found addObject:[NSDictionary dictionaryWithObjectsAndKeys:due,@"due",alarm,@"alarm",
                    occurrence,@"occurrence",nil]];
            }
        }
    }
    [found sortUsingDescriptors:[NSArray arrayWithObject:
        [[[NSSortDescriptor alloc] initWithKey:@"due" ascending:YES] autorelease]]];
    return found;
}

- (void)startClock {
    if (clockRead) return;
    clockRead=[[NSDate date] retain];
    [self clockReached:nil];
}

// Gives the alerts that have come due and moves Today on at midnight, then waits
// for whichever comes next. A timer does not count the time a computer sleeps,
// so with an alert ahead of it today the clock is read again each minute.
- (void)clockReached:(id)sender {
    if (!clockRead) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(clockReached:) object:nil];
    NSDate *now=[NSDate date];
    // What came due more than a day ago, over a long sleep, is no longer news.
    NSDate *from=[clockRead laterDate:[now dateByAddingTimeInterval:-86400]];
    NSArray *due=[self remindersAfter:from until:now];
    [clockRead release]; clockRead=[now retain];
    for (NSDictionary *alert in due)
        [[NSNotificationCenter defaultCenter] postNotificationName:kLMReminderNotification
            object:[alert objectForKey:@"alarm"] userInfo:alert];

    NSCalendarDate *day=midnight([NSCalendarDate calendarDate]);
    if (!sameDay(day,today)) {
        [today release]; today=[day retain];
        CalendarLog(@"Calendar today is %@",isoDay(today));
        [self formatsChanged:nil];
    }
    NSDate *tomorrow=shift(day,0,1);
    NSDictionary *next=[[self remindersAfter:now until:tomorrow] firstObject];
    NSTimeInterval wait=next?MIN(60,[[next objectForKey:@"due"] timeIntervalSinceDate:now]):
        [tomorrow timeIntervalSinceDate:now];
    [self performSelector:_cmd withObject:nil afterDelay:MAX(.05,wait)];
}

- (void)reminderFired:(NSNotification *)note {
    if (![NSThread isMainThread]) {
        [self performSelectorOnMainThread:_cmd withObject:note waitUntilDone:NO];
        return;
    }
    id alarm=[note object];
    // Alarm.element is a non-owning link. Establish membership by identity
    // before messaging an event that may already have been deleted.
    if (![alarm isKindOfClass:[LMCalAlarm class]]) return;
    id ev=[alarm element];
    if (!ev || [[manager allEvents] indexOfObjectIdenticalTo:ev]==NSNotFound ||
        [[ev store] elementWithUID:[ev UID]]!=ev || [[ev alarms] indexOfObjectIdenticalTo:alarm]==NSNotFound) return;
    // A repeating event alerts once for each occurrence, so the clock says which.
    NSDate *occurrence=[[note userInfo] objectForKey:@"occurrence"];
    if ([ev rrule] && ![alarm isAbsoluteTrigger] && !occurrence) return;
    NSArray *key=[self reminderKey:alarm event:ev];
    if (occurrence) key=[key arrayByAddingObject:occurrence];
    if ([delivered objectForKey:key]) return;
    [delivered setObject:alarm forKey:key];
    [self raiseReminder:alarm event:ev occurrence:[ev rrule]?(NSCalendarDate *)occurrence:nil];
}

- (NSArray *)reminderKey:(id)alarm event:(id)event {
    return [NSArray arrayWithObjects:[[event store] description],[event UID],isoMoment([[(LMCalEvent *)event startDate] calendarDate]),
        [NSValue valueWithPointer:alarm],nil];
}

// "9:00 – 10:00", with the day when that is not today.
- (NSString *)reminderTime:(NSDictionary *)alert {
    AgendaItem *item=[AgendaItem localEvent:[alert objectForKey:@"event"]];
    NSCalendarDate *day=midnight([alert objectForKey:@"occurrence"]), *now=midnight([NSCalendarDate calendarDate]);
    NSString *time=eventTimeRange(item);
    if (sameDay(day,now)) return time;
    return [NSString stringWithFormat:@"%@, %@",sameDay(day,shift(now,0,1))?@"Tomorrow":
        LMFormatDate(day,nil,LMDateWeekday),time];
}

// An alert is said twice, in this window and as a desktop notification, and answered once.
- (void)raiseReminder:(id)alarm event:(id)ev occurrence:(NSCalendarDate *)occurrence {
    if (!notifier && getenv("DBUS_SESSION_BUS_ADDRESS")) notifier=[[AgendaNotifier alloc] initWithTarget:self];
    NSDictionary *alert=[NSDictionary dictionaryWithObjectsAndKeys:ev,@"event",alarm,@"alarm",
        eventArchive(ev),@"revision",occurrence?:[[(LMCalEvent *)ev startDate] calendarDate],@"occurrence",
        [[NSUUID UUID] UUIDString],@"token",nil];
    AgendaItem *item=[AgendaItem localEvent:ev];
    NSString *place=[item location], *time=[self reminderTime:alert];
    [notifier postToken:[alert objectForKey:@"token"] title:[item summary]
        body:[place length]?[NSString stringWithFormat:@"%@ · %@",time,place]:time];
    [self presentReminder:alert];
}

- (void)presentReminder:(NSDictionary *)alert {
    if (activeReminder) {
        [reminderQueue addObject:alert];
        [self setNeedsDisplay:YES];
        LMAccessibilityCollectionDidChange(self);
        return;
    }
    activeReminder=[alert retain];
    activeReminderEvent=[[AgendaItem localEvent:[alert objectForKey:@"event"]] retain];
    activeReminderText=[[NSString stringWithFormat:@"Reminder: %@ (%@)",[activeReminderEvent summary],
        [self reminderTime:alert]] retain];
    [self layoutControls];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    CalendarLog(@"Calendar reminder alert: %@",[activeReminderEvent summary]);
}

// Whether the event an alert speaks of is still there, unchanged.
static BOOL reminderStands(NSDictionary *alert) {
    id event=[alert objectForKey:@"event"];
    return [[event store] elementWithUID:[event UID]]==event &&
        [[event alarms] indexOfObjectIdenticalTo:[alert objectForKey:@"alarm"]]!=NSNotFound &&
        [[alert objectForKey:@"revision"] isEqual:eventArchive(event)];
}

- (void)finishReminder:(NSDictionary *)alert {
    if (!alert) return;
    [notifier withdrawToken:[alert objectForKey:@"token"]];
    CalendarLog(@"Calendar reminder finished: %@",[[alert objectForKey:@"event"] summary]);
    if (alert!=activeReminder) {
        [reminderQueue removeObjectIdenticalTo:alert];
        [self setNeedsDisplay:YES];
        LMAccessibilityCollectionDidChange(self);
        return;
    }
    [activeReminder release]; activeReminder=nil;
    [activeReminderEvent release]; activeReminderEvent=nil;
    [activeReminderText release]; activeReminderText=nil;
    while ([reminderQueue count]) {
        NSDictionary *next=[[[reminderQueue firstObject] retain] autorelease];
        [reminderQueue removeObjectAtIndex:0];
        if (!reminderStands(next)) { [notifier withdrawToken:[next objectForKey:@"token"]]; continue; }
        [self presentReminder:next];
        return;
    }
    LMAccessibilityCollectionDidChange(self);
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)dismissReminderBanner { [self finishReminder:activeReminder]; }

- (void)snoozeReminder:(NSDictionary *)alert {
    if (!alert) return;
    id event=[alert objectForKey:@"event"];
    if (reminderStands(alert)) {
        NSArray *key=[self reminderKey:[alert objectForKey:@"alarm"] event:event];
        NSMutableDictionary *request=[NSMutableDictionary dictionaryWithDictionary:alert];
        [request setObject:key forKey:@"key"];
        [snoozes setObject:request forKey:key];
        [self performSelector:@selector(retriggerReminder:) withObject:request afterDelay:300.0];
        CalendarLog(@"Calendar reminder snoozed 5m");
    }
    [self finishReminder:alert];
}

- (void)snoozeReminderBanner { [self snoozeReminder:activeReminder]; }

- (void)reminderAnswered:(NSDictionary *)answer {
    NSString *token=[answer objectForKey:@"token"], *action=[answer objectForKey:@"action"];
    NSDictionary *alert=[[activeReminder objectForKey:@"token"] isEqual:token]?activeReminder:nil;
    for (NSDictionary *waiting in reminderQueue) if ([[waiting objectForKey:@"token"] isEqual:token]) alert=waiting;
    if (!alert) return;
    [[alert retain] autorelease];
    CalendarLog(@"Calendar reminder answered from its notification: %@",action);
    if ([action isEqual:@"snooze"]) { [self snoozeReminder:alert]; return; }
    BOOL open=[action isEqual:@"open"] && reminderStands(alert);
    [self finishReminder:alert];
    if (!open) return;
    [self lumenActivateWithOptions:nil];
    [self openEvent:[[alert objectForKey:@"event"] UID] query:nil date:isoDay([alert objectForKey:@"occurrence"])];
}

- (void)retriggerReminder:(NSDictionary *)request {
    NSArray *key=[request objectForKey:@"key"];
    if ([snoozes objectForKey:key]!=request) return;
    id event=[request objectForKey:@"event"], alarm=[request objectForKey:@"alarm"];
    [snoozes removeObjectForKey:key];
    if (reminderStands(request)) [self raiseReminder:alarm event:event occurrence:[request objectForKey:@"occurrence"]];
}

- (void)newEventAtMinute:(NSInteger)minute {
    [self presentEditorFor:nil day:selectedDay minute:minute];
}

- (void)editSelected {
    [self presentEditorFor:selectedEvent day:selectedDay minute:-1];
}

- (NSDictionary *)parkedNewDraft {
    NSMutableArray *candidates=[NSMutableArray array];
    for (NSDictionary *entry in [savedDrafts allValues]) {
        if (![[entry objectForKey:@"kind"] isEqual:@"new"]) continue;
        NSString *key=[entry objectForKey:@"draftKey"];
        BOOL alreadyOpen=NO;
        for (AgendaEventEditor *ed in eventEditors)
            if ([[ed draftKey] isEqual:key]) { alreadyOpen=YES; break; }
        if (!alreadyOpen) [candidates addObject:entry];
    }
    [candidates sortUsingFunction:compareDraftRecords context:NULL];
    return [candidates lastObject];
}

- (void)presentAppointmentEditorFor:(LMCalEvent *)event {
    if (event) {
        for (LMAppointmentEditor *existing in appointmentEditors) {
            if ([existing event]==event) {
                [existing bringToFront];
                return;
            }
        }
    }
    LMAppointmentEditor *ed=[[[LMAppointmentEditor alloc] initWithSurface:self event:event day:selectedDay] autorelease];
    [appointmentEditors addObject:ed];
    [ed show];
}

- (void)presentEditorFor:(AgendaItem *)item day:(NSCalendarDate *)day minute:(NSInteger)minute {
    if ([LMReview activeIn:[self window]]) return;
    if (item) {
        NSString *key=[item itemKey];
        for (AgendaEventEditor *ed in eventEditors) {
            if ([[ed draftKey] isEqual:key]) { [ed bringToFront]; return; }
        }
        NSDictionary *parked=[item editable]?[savedDrafts objectForKey:key]:nil;
        AgendaEventEditor *editor=[[[AgendaEventEditor alloc] initWithSurface:self item:item day:day minute:minute draft:parked] autorelease];
        [eventEditors addObject:editor];
        [editor show];
        return;
    }
    for (AgendaEventEditor *ed in eventEditors) {
        if ([ed isNewEvent]) { [ed bringToFront]; return; }
    }
    NSDictionary *parked=[self parkedNewDraft];
    NSCalendarDate *openDay=parked?(parseDay([parked objectForKey:@"seedDay"])?:day):day;
    NSInteger openMinute=parked?[[parked objectForKey:@"seedMinute"] integerValue]:minute;
    AgendaEventEditor *editor=[[[AgendaEventEditor alloc] initWithSurface:self item:nil day:openDay minute:openMinute draft:parked] autorelease];
    [eventEditors addObject:editor];
    [editor show];
}

- (void)editorClosed:(AgendaEventEditor *)editor {
    if (![eventEditors containsObject:editor]) return;
    [editor retain];
    [eventEditors removeObjectIdenticalTo:editor];
    [editor autorelease];
    if (![eventEditors count] && !closingMainWindow && [[self window] isVisible]) {
        [[self window] makeKeyAndOrderFront:nil];
        [[self window] makeFirstResponder:self];
    }
}

static int icsHexDigit(unsigned char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static NSString *agendaPathFromURI(NSString *raw) {
    if (![raw isKindOfClass:[NSString class]]) return nil;
    NSString *s = [raw stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\r\n"]];
    if (![s length]) return nil;
    if ([s length] >= 7 && [[s substringToIndex:7] caseInsensitiveCompare:@"file://"] == NSOrderedSame) {
        NSString *rest = [s substringFromIndex:7];
        NSRange slash = [rest rangeOfString:@"/"];
        if (slash.location == NSNotFound) return nil;
        NSString *host = [rest substringToIndex:slash.location];
        if ([host length] && [host caseInsensitiveCompare:@"localhost"] != NSOrderedSame) return nil;
        NSString *encoded = [rest substringFromIndex:slash.location];
        NSData *utf8 = [encoded dataUsingEncoding:NSUTF8StringEncoding];
        if (!utf8) return nil;
        const unsigned char *bytes = (const unsigned char *)[utf8 bytes];
        NSUInteger len = [utf8 length];
        NSMutableData *out = [NSMutableData dataWithCapacity:len];
        for (NSUInteger i = 0; i < len; i++) {
            unsigned char b = bytes[i];
            if (b == '%' && i + 2 < len) {
                int hi = icsHexDigit(bytes[i + 1]), lo = icsHexDigit(bytes[i + 2]);
                if (hi >= 0 && lo >= 0) {
                    unsigned char decoded = (unsigned char)((hi << 4) | lo);
                    if (decoded == 0) return nil;
                    [out appendBytes:&decoded length:1];
                    i += 2;
                    continue;
                }
            }
            if (b == 0) return nil;
            [out appendBytes:&b length:1];
        }
        NSString *decodedPath = [[[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding] autorelease];
        return [decodedPath hasPrefix:@"/"] ? decodedPath : nil;
    }
    return [s hasPrefix:@"/"] ? s : nil;
}

- (BOOL)createLocalEventIn:(AgendaCalendar *)calendar title:(NSString *)title start:(NSCalendarDate *)start
    minutes:(int)minutes allDay:(BOOL)allDay location:(NSString *)location {
    if (!calendar->store) return NO;
    LMCalEvent *event=[[LMCalEvent alloc] initWithStartDate:agendaDate(start,!allDay) duration:minutes title:title];
    [event setAllDay:allDay];
    [event setLocation:location?:@""];
    if (![self replaceLocal:nil with:event inStore:calendar->store]) { [event release]; return NO; }
    [self recordChange:event previous:nil name:@"Create Event"];
    [self selectDay:midnight(start) event:[AgendaItem localEvent:event]];
    [event release];
    CalendarLog(@"Calendar local event created: %@ in %@",title,calendar->name);
    return YES;
}

// The text of each chosen calendar file, on a reader thread: any of them may
// be on a drive that answers late. context: the paths.
static id agendaReadICSFiles(NSString *first, id context, LMDiskAsk *ask) {
    (void)first;
    NSMutableArray *texts = [NSMutableArray array];
    for (NSString *path in context) {
        if ([ask isCancelled]) return nil;
        [texts addObject:icsReadFileBounded(path) ?: @""];
    }
    return texts;
}

- (BOOL)importICSURLs:(NSArray *)urls {
    if (![urls isKindOfClass:[NSArray class]] || ![urls count]) return NO;
    NSMutableArray *paths = [NSMutableArray array];
    for (id item in urls) {
        NSString *p = agendaPathFromURI(item);
        if (p) [paths addObject:p];
    }
    if (![paths count]) return NO;
    [LMLoad open:[paths objectAtIndex:0] work:agendaReadICSFiles context:paths in:[self window]
          target:self action:@selector(icsFilesRead:)];
    return YES;
}

- (void)icsFilesRead:(LMLoad *)load {
    if ([load isStopped]) return;
    if (![load result]) {
        [self showToast:[load failureMessage] error:YES];
        return;
    }
    [self importICSTexts:[load result]];
}

// Whether Calendar shows a rule on the days the file means. It knows an interval, a
// count, an end and the days of a week, not "the second Tuesday of the month".
static BOOL icsRuleIsShown(NSString *rule, NSCalendarDate *start) {
    NSMutableDictionary *parts = [NSMutableDictionary dictionary];
    for (NSString *part in [[rule uppercaseString] componentsSeparatedByString:@";"]) {
        NSArray *pair = [part componentsSeparatedByString:@"="];
        if ([pair count] == 2) [parts setObject:[pair objectAtIndex:1] forKey:[pair objectAtIndex:0]];
    }
    NSString *often = [parts objectForKey:@"FREQ"];
    if (![[NSArray arrayWithObjects:@"DAILY", @"WEEKLY", @"MONTHLY", @"YEARLY", nil] containsObject:often ?: @""]) return NO;
    for (NSString *key in parts) {
        NSString *value = [parts objectForKey:key];
        if ([[NSArray arrayWithObjects:@"FREQ", @"INTERVAL", @"COUNT", @"UNTIL", @"WKST", nil] containsObject:key]) continue;
        if ([key isEqual:@"BYMONTHDAY"] && [often isEqual:@"MONTHLY"] &&
            [value isEqual:[NSString stringWithFormat:@"%ld", (long)[start dayOfMonth]]]) continue;
        if (![key isEqual:@"BYDAY"] || ![often isEqual:@"WEEKLY"]) return NO;
        for (NSString *day in [value componentsSeparatedByString:@","]) if ([day length] != 2) return NO;
    }
    return YES;
}

// What the chosen files held, "" for one that could not be read.
- (BOOL)importICSTexts:(NSArray *)paths {
    NSArray *locals = [self localCalendars];
    AgendaCalendar *target = nil;
    for (AgendaCalendar *cal in locals) {
        if ([cal writable] && cal->store) { target = cal; break; }
    }
    if (!target) {
        for (AgendaCalendar *cal in [self writableCalendars]) {
            if (!cal->online && cal->store) { target = cal; break; }
        }
    }
    if (!target) {
        [self showToast:@"No writable local calendar is available." error:YES];
        return NO;
    }

    NSMutableArray *added = [NSMutableArray array];
    AgendaItem *firstExisting = nil;
    BOOL hadReadError = NO;
    NSUInteger firstOnly = 0;
    for (NSString *content in paths) {
        if (![content length]) { hadReadError = YES; continue; }
        NSArray *parsed = icsParseEvents(content);
        for (NSDictionary *ev in parsed) {
            NSString *uid = [ev objectForKey:@"uid"];
            if ([uid length]) {
                id existing = nil;
                for (AgendaCalendar *cal in locals) {
                    if (cal->store) {
                        existing = [cal->store elementWithUID:uid];
                        if (existing) break;
                    }
                }
                if (existing) {
                    if (!firstExisting) firstExisting = [AgendaItem localEvent:existing];
                    continue;
                }
            }
            NSCalendarDate *start = [ev objectForKey:@"start"];
            BOOL allDay = [[ev objectForKey:@"allDay"] boolValue];
            int minutes = [[ev objectForKey:@"minutes"] intValue];
            NSString *summary = [ev objectForKey:@"summary"];
            NSString *location = [ev objectForKey:@"location"];
            NSString *desc = [ev objectForKey:@"description"];
            NSString *repeats = [ev objectForKey:@"rrule"];
            LMCalEvent *event = [[LMCalEvent alloc] initWithStartDate:agendaDate(start, !allDay)
                                                              duration:minutes
                                                                 title:summary];
            if (!event) continue;
            [event setAllDay:allDay];
            if ([uid length]) [event setUID:uid];
            if ([location length]) [event setLocation:location];
            if ([desc length]) {
                NSAttributedString *attr = [[[NSAttributedString alloc] initWithString:desc] autorelease];
                [event setText:attr];
            }
            if ([repeats length]) {
                if (![[ev objectForKey:@"exceptions"] boolValue] && icsRuleIsShown(repeats, start))
                    [event setRRule:[LMCalRecurrenceRule ruleWithICalString:repeats]];
                else firstOnly++;
            }
            [target->store add:event];
            [added addObject:event];
            [event release];
        }
    }

    if ([added count]) {
        if (![target->store displayed]) [target->store setDisplayed:YES];
        [manager synchronise];
        if ([target->store modified]) {
            for (id ev in added) [target->store remove:ev];
            [self showToast:@"Couldn’t save imported calendar events." error:YES];
            return NO;
        }
        AgendaItem *firstItem = [AgendaItem localEvent:[added objectAtIndex:0]];
        NSCalendarDate *day = midnight([firstItem start]);
        [self openDay:day];
        [self selectDay:day event:firstItem];
        NSUInteger n = [added count];
        NSString *msg = (n == 1) ? @"Imported 1 event" : [NSString stringWithFormat:@"Imported %lu events", (unsigned long)n];
        if (firstOnly) msg = [msg stringByAppendingString:(n == 1)
            ? @". It repeats in a way Calendar can’t show, so only the first date was added."
            : [NSString stringWithFormat:@". %lu of them %@ in a way Calendar can’t show, so only the first date was added.", (unsigned long)firstOnly,
                firstOnly == 1 ? @"repeats" : @"repeat"]];
        if (hadReadError) msg = [msg stringByAppendingString:@" Another file couldn’t be read."];
        [self showToast:msg error:firstOnly || hadReadError];
        CalendarLog(@"Imported ICS: %lu event(s) into %@ (%@)", (unsigned long)n, target->name, [firstItem summary]);
        return YES;
    }
    if (firstExisting) {
        id st = [[firstExisting event] store];
        if (st && ![st displayed]) [st setDisplayed:YES];
        NSCalendarDate *day = midnight([firstExisting start]);
        [self openDay:day];
        [self selectDay:day event:firstExisting];
        [self showToast:@"Event is already in your calendar." error:NO];
        CalendarLog(@"Imported ICS: existing event selected (%@)", [firstExisting summary]);
        return YES;
    }
    if (hadReadError) {
        [self showToast:@"This calendar file can’t be read. It may be damaged or larger than 16 MB." error:YES];
        return NO;
    }
    [self showToast:@"This file has no events to add." error:YES];
    return NO;
}

static NSString *agendaPercentDecode(NSString *raw) {
    if (![raw length]) return @"";
    NSString *plusFixed = [raw stringByReplacingOccurrencesOfString:@"+" withString:@" "];
    NSString *decoded = [plusFixed stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
    return decoded ?: plusFixed;
}

- (void)presentPrefilledNewEventOnDay:(NSCalendarDate *)day minute:(NSInteger)minute params:(NSDictionary *)params {
    if ([LMReview activeIn:[self window]] || !day) return;
    [self selectDay:day event:nil];
    AgendaEventEditor *editor=[[[AgendaEventEditor alloc] initWithSurface:self item:nil day:day minute:minute draft:nil] autorelease];
    if ([params count]) [editor prefillURIParams:params];
    [eventEditors addObject:editor];
    [editor show];
}

- (void)presentPrefilledNewEventOnDay:(NSCalendarDate *)day minute:(NSInteger)minute {
    [self presentPrefilledNewEventOnDay:day minute:minute params:nil];
}

- (BOOL)openDraftURIs:(NSArray *)urls {
    if (![urls isKindOfClass:[NSArray class]] || ![urls count]) return NO;
    BOOL opened=NO;
    for (id item in urls) {
        if (![item isKindOfClass:[NSString class]]) continue;
        NSString *s=[item stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![[s lowercaseString] hasPrefix:@"lumen-calendar-draft:"]) continue;
        NSRange q=[s rangeOfString:@"?"];
        if (q.location==NSNotFound) continue;
        NSString *query=[s substringFromIndex:q.location+1];
        NSString *dateStr=nil;
        NSInteger minute=-1;
        NSMutableDictionary *params=[NSMutableDictionary dictionary];
        for (NSString *pair in [query componentsSeparatedByString:@"&"]) {
            NSRange eq=[pair rangeOfString:@"="];
            if (eq.location==NSNotFound) continue;
            NSString *k=[[pair substringToIndex:eq.location] lowercaseString];
            NSString *v=[pair substringFromIndex:eq.location+1];
            if ([k isEqualToString:@"date"]) {
                dateStr=agendaPercentDecode(v);
            } else if ([k isEqualToString:@"minute"] && [v length]>0 && [v length]<=4) {
                BOOL digitsOnly=YES;
                for (NSUInteger i=0;i<[v length];i++) {
                    unichar ch=[v characterAtIndex:i];
                    if (ch<'0' || ch>'9') { digitsOnly=NO; break; }
                }
                if (digitsOnly) {
                    NSInteger m=[v integerValue];
                    if (m>=0 && m<1440) minute=m;
                }
            } else if ([k isEqualToString:@"title"] || [k isEqualToString:@"summary"]) {
                [params setObject:agendaPercentDecode(v) forKey:@"title"];
            } else if ([k isEqualToString:@"location"]) {
                [params setObject:agendaPercentDecode(v) forKey:@"location"];
            } else if ([k isEqualToString:@"notes"] || [k isEqualToString:@"description"]) {
                [params setObject:agendaPercentDecode(v) forKey:@"notes"];
            } else if ([k isEqualToString:@"duration"]) {
                NSInteger dur=[agendaPercentDecode(v) integerValue];
                if (dur>=5 && dur<=1440) [params setObject:[NSNumber numberWithInteger:dur] forKey:@"duration"];
            } else if ([k isEqualToString:@"all_day"] || [k isEqualToString:@"allday"]) {
                BOOL ad=[v isEqualToString:@"1"] || [[v lowercaseString] isEqualToString:@"true"] || [[v lowercaseString] isEqualToString:@"yes"];
                [params setObject:[NSNumber numberWithBool:ad] forKey:@"allDay"];
            }
        }
        NSCalendarDate *day=dateStr?parseDay(dateStr):nil;
        if (day) {
            [self presentPrefilledNewEventOnDay:day minute:minute params:params];
            opened=YES;
        }
    }
    return opened;
}

// The next row on the selected day. Never skip a restricted event and
// silently describe a different one, or query an account for more events.
- (NSDictionary *)consoleNextEvent {
    if (!selectedDay || remindersOpen || [selectedEvent restricted]) return nil;
    NSArray *events = [self eventsOn:selectedDay];
    NSUInteger index = selectedEvent ? [events indexOfObject:selectedEvent] : 0;
    if (index == NSNotFound) return nil;
    if (selectedEvent) index++;
    if (index >= [events count]) return nil;
    AgendaItem *item = [events objectAtIndex:index];
    if ([item restricted]) return nil;
    int minute = [item startMinuteOnDay:selectedDay];
    NSString *time = [item allDay] ? @"All day" : [NSString stringWithFormat:@"%02d:%02d", minute/60, minute%60];
    NSString *text = [NSString stringWithFormat:@"%@  %@  %@", isoDay(selectedDay), time, [item summary]];
    return [NSDictionary dictionaryWithObjectsAndKeys:text, @"text", [item itemKey], @"event",
        (selectedEvent ? [selectedEvent itemKey] : @""), @"after", nil];
}

- (NSDictionary *)lumenMCPContext {
    NSString *modeName = (viewMode == AgendaWeekView) ? @"week"
        : (viewMode == AgendaDayView) ? @"day"
        : (viewMode == AgendaListView) ? @"list" : @"month";
    NSString *selDate = selectedDay ? isoDay(selectedDay) : (today ? isoDay(today) : @"");
    NSMutableDictionary *ctx = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        modeName, @"view_mode",
        selDate, @"selected_date",
        [NSNumber numberWithUnsignedInteger:[eventEditors count]], @"open_drafts_count",
        nil];
    if (selectedEvent) {
        [ctx setObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [selectedEvent recordID], @"uid",
            ([selectedEvent summary] ?: @""), @"title",
            ([selectedEvent location] ?: @""), @"location",
            ([selectedEvent calendarName] ?: @""), @"calendar",
            [NSNumber numberWithBool:[selectedEvent allDay]], @"all_day",
            ([selectedEvent start] ? isoDay([selectedEvent start]) : @""), @"date",
            nil] forKey:@"selected_event"];
    }
    return ctx;
}

// The day to show for an event: the wanted one when it happens then, otherwise
// the day it starts. A rule may skip its own start date.
- (NSCalendarDate *)dayShowing:(AgendaItem *)item near:(NSCalendarDate *)wanted {
    id event=[item event];
    BOOL series=[event rrule]!=nil;
    if (wanted && (series?[event occursOnDay:wanted]:[item occursOnDay:wanted])) return wanted;
    NSCalendarDate *start=midnight([item start]);
    for (int days=0;series && days<=366;days++) {
        NSCalendarDate *day=shift(start,0,days);
        if ([event occursOnDay:day]) return day;
    }
    return start;
}

// An exact id beats a title, an exact title beats a partial one, and the
// nearest day settles the rest.
- (AgendaItem *)eventWithID:(NSString *)identifier query:(NSString *)query near:(NSCalendarDate *)wanted {
    NSMutableArray *all=[NSMutableArray array];
    for (AgendaCalendar *calendar in [self localCalendars])
        for (id event in [calendar->store allEvents]) [all addObject:[AgendaItem localEvent:event]];
    for (AgendaCalendar *calendar in [accounts calendars])
        for (NSArray *day in [calendar->byDay allValues]) [all addObjectsFromArray:day];

    AgendaItem *best=nil;
    NSInteger bestScore=NSIntegerMax;
    for (AgendaItem *item in all) {
        NSString *title=[item summary]?:@"";
        BOOL sameTitle=[query length] && [title caseInsensitiveCompare:query]==NSOrderedSame;
        NSInteger rank;
        if ([identifier length] && ([[item recordID] isEqual:identifier] || [[item itemKey] isEqual:identifier])) rank=sameTitle?0:1;
        else if (sameTitle) rank=2;
        else if ([query length] && [title rangeOfString:query options:NSCaseInsensitiveSearch].location!=NSNotFound) rank=3;
        else continue;
        NSInteger away=labs((long)([[self dayShowing:item near:wanted] dayOfCommonEra]-[(wanted?:today) dayOfCommonEra]));
        NSInteger score=rank*10000000+MIN(away,9999999);
        if (score<bestScore) { best=item; bestScore=score; }
    }
    return best;
}

- (NSDictionary *)openFailure:(NSString *)reason {
    [self showToast:reason error:YES];
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO],@"ok",reason,@"error",nil];
}

// Shows one event from a citation, Activities or the command line. Online
// calendars load by range, so an event there can arrive after the answer.
- (NSDictionary *)openEvent:(NSString *)identifier query:(NSString *)query date:(NSString *)date {
    if ([LMReview activeIn:[self window]] || [LMPrintSheet activeIn:[self window]])
        return [self openFailure:@"Finish the open review in Calendar first."];
    NSCalendarDate *wanted=[date length]?parseDay(date):nil;
    // An occurrence is named by its day and the UID of its series.
    NSRange mark=[identifier rangeOfString:@"LumenOccurrence-"];
    if (mark.location!=NSNotFound && [identifier length]>NSMaxRange(mark)+11 &&
        ![self eventWithID:identifier query:nil near:wanted]) {
        NSString *rest=[identifier substringFromIndex:NSMaxRange(mark)];
        NSCalendarDate *day=parseDay([rest substringToIndex:10]);
        if (day) { wanted=day; identifier=[rest substringFromIndex:11]; }
    }

    AgendaItem *found=[self eventWithID:identifier query:query near:wanted];
    if (!found) {
        if (wanted && ([accounts loading] || [[accounts calendars] count]) && !sameDay(wanted,selectedDay))
            [self selectDay:wanted event:nil];
        if (![accounts loading]) return [self openFailure:@"Event not found."];
        NSMutableDictionary *later=[NSMutableDictionary dictionary];
        if (identifier) [later setObject:identifier forKey:@"event_id"];
        if (query) [later setObject:query forKey:@"query"];
        if (wanted) [later setObject:isoDay(wanted) forKey:@"date"];
        [pendingOpen release]; pendingOpen=[later copy];
        [self lumenActivateWithOptions:nil];
        return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"ok",
            [NSNumber numberWithBool:YES],@"pending",identifier?:@"",@"uid",query?:@"",@"title",
            wanted?isoDay(wanted):@"",@"date",nil];
    }

    NSCalendarDate *day=[self dayShowing:found near:wanted];
    if ([[found event] rrule]) {
        // This occurrence may have been saved separately, even on another day.
        id detached=[[[found event] store] elementWithUID:occurrenceUID([found event],day)];
        if (detached) { found=[AgendaItem localEvent:detached]; day=midnight([found start]); }
    }
    for (AgendaCalendar *calendar in [[accounts calendars] arrayByAddingObjectsFromArray:[self localCalendars]]?:[self localCalendars])
        if ([calendar->key isEqual:[found calendarKey]] && ![calendar visible]) [self setCalendar:calendar visible:YES];
    for (AgendaItem *shown in [self eventsOn:day])
        if ([shown isEqual:found] || ([found event] && [shown event]==[found event])) { found=shown; break; }

    [self closeRemindersPopover];
    filterIndex=-1;
    agendaFocus=YES;
    [self selectDay:day event:found];
    [self revealSelectedEvent];
    [self alignSelection:NO];
    [self scrollTimelineToSensibleHour];
    [[self window] makeFirstResponder:self];
    [self lumenActivateWithOptions:nil];
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"ok",
        [found recordID],@"uid",[found summary]?:@"",@"title",isoDay(day),@"date",nil];
}

- (void)retryPendingOpen {
    if (!pendingOpen) return;
    NSDictionary *wanted=[[pendingOpen retain] autorelease];
    NSString *identifier=[wanted objectForKey:@"event_id"], *query=[wanted objectForKey:@"query"], *date=[wanted objectForKey:@"date"];
    if ([accounts loading] && ![self eventWithID:identifier query:nil near:nil]) return;
    [pendingOpen release]; pendingOpen=nil;
    [self openEvent:identifier query:query date:date];
}

- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    if ([op isEqualToString:@"open_event"]) {
        NSMutableDictionary *text=[NSMutableDictionary dictionary];
        for (NSString *key in [NSArray arrayWithObjects:@"event_id",@"uid",@"date",@"query",nil]) {
            id value=[args objectForKey:key];
            if ([value isKindOfClass:[NSString class]] && [value length]) [text setObject:value forKey:key];
        }
        return [self openEvent:[text objectForKey:@"event_id"]?:[text objectForKey:@"uid"]
            query:[text objectForKey:@"query"] date:[text objectForKey:@"date"]];
    }
    if ([op isEqualToString:@"reload_stores"]) {
        for (AgendaCalendar *cal in [self localCalendars]) {
            if (cal->store) [cal->store loadFromDisk];
        }
        if (accounts) [accounts reloadSources];
        [self storeChanged:nil];
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Unknown Calendar MCP operation.", @"error", nil];
}

- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    if ([self openDraftURIs:urls]) return YES;
    return [self importICSURLs:urls];
}

- (BOOL)lumenActivateWithOptions:(NSDictionary *)options {
    NSWindow *win = [self window];
    if (win) {
        [[LMLifetime shared] openWindow:win];
        [win makeKeyAndOrderFront:nil];
    }
    return YES;
}

- (void)deleteFinished:(NSDictionary *)reply {
    NSString *deletedKey=[[pendingDeleteItemKey retain] autorelease];
    [pendingDeleteItemKey release]; pendingDeleteItemKey=nil;
    NSString *failure=[reply objectForKey:@"error"];
    if (reviewCancelled(reply)) return;
    if (failure) [self showToast:failure error:YES];
    else {
        if ([deletedKey length]) [self clearDraftForKey:deletedKey];
        NSString *status=[reply objectForKey:@"status"];
        [self showToast:[status isKindOfClass:[NSString class]]&&[status length]?status:@"Event deleted." error:NO];
    }
}

- (void)deleteSelectedEvent:(id)sender {
    if (!selectedEvent || LMWindowHasActiveSheet([self window])) return;
    if ([selectedEvent isOnline]) {
        if (![selectedEvent editable]) { [self showToast:@"This event is read-only and can’t be deleted." error:YES]; return; }
        if ([accounts deletePending]) return;
        [pendingDeleteItemKey release];
        pendingDeleteItemKey=[[selectedEvent itemKey] copy];
        CalendarLog(@"Calendar online event delete: %@",[selectedEvent summary]);
        [accounts writeCalendar:[selectedEvent calendar] action:@"delete" item:selectedEvent values:nil target:self selector:@selector(deleteFinished:)];
        return;
    }
    NSString *title=[[[selectedEvent summary] copy] autorelease];
    NSString *deletedKey=[[[selectedEvent itemKey] copy] autorelease];
    NSArray *siblings=[self eventsOn:selectedDay];
    NSUInteger index=[siblings indexOfObject:selectedEvent];
    if (![self trashEvent:[selectedEvent event]]) return;
    [self clearDraftForKey:deletedKey];
    [self updateTrash];
    siblings=[self eventsOn:selectedDay];
    [self selectDay:selectedDay event:[siblings count]?[siblings objectAtIndex:MIN(index,[siblings count]-1)]:nil];
    CalendarLog(@"Calendar event deleted: %@",title);
}

- (void)timelineSelectDay:(NSCalendarDate *)day event:(AgendaItem *)event clickCount:(NSInteger)clicks minute:(NSInteger)minute {
    [self closeRemindersPopover];
    [[self window] makeFirstResponder:self];
    [self selectDay:day event:event];
    if (clicks>1) {
        if (event) [self editSelected];
        else [self newEventAtMinute:minute];
    }
}

// The account's formats changed while Calendar is open (System Settings, Formats or Clock format). The week may
// start on another day, and every title and label that was written is written again.
- (void)formatsChanged:(NSNotification *)note {
    if (remindersOpen) [remindersPopover reloadUpcoming];
    [self layoutControls];
    [self setNeedsDisplay:YES];
    [timelineView setNeedsDisplay:YES];
}
- (void)storeChanged:(NSNotification *)note {
    if (![NSThread isMainThread]) {
        [self performSelectorOnMainThread:_cmd withObject:note waitUntilDone:NO];
        return;
    }
    if ([[note name] isEqualToString:@"SADataDidChangedInStoreManager"]) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(saveCalendars) object:nil];
        [self performSelector:@selector(saveCalendars) withObject:nil afterDelay:.2];
    }
    if (selectedEvent && ![[self eventsOn:selectedDay] containsObject:selectedEvent])
        [self selectDay:selectedDay event:nil];
    [self clockReached:nil];
    if (remindersOpen) [remindersPopover reloadUpcoming];
    [self layoutControls];
    [self setNeedsDisplay:YES];
    [timelineView setNeedsDisplay:YES];
    [agendaScheduleView reloadLayout];
    [inspectorContent setNeedsDisplay:YES];
}

- (void)saveCalendars {
    [manager synchronise];
}

- (void)performAction:(NSButton *)sender {
    if ([LMReview activeIn:[self window]] || [LMPrintSheet activeIn:[self window]]) return;
    [self closeRemindersPopover];
    switch ([sender tag]) {
        case PreviousPeriod:
            if (viewMode==AgendaMonthView) [self selectDay:shift(month,-1,0) event:nil];
            else if (viewMode==AgendaWeekView || viewMode==AgendaListView) [self selectDay:shift(selectedDay,0,-7) event:nil];
            else [self selectDay:shift(selectedDay,0,-1) event:nil];
            break;
        case NextPeriod:
            if (viewMode==AgendaMonthView) [self selectDay:shift(month,1,0) event:nil];
            else if (viewMode==AgendaWeekView || viewMode==AgendaListView) [self selectDay:shift(selectedDay,0,7) event:nil];
            else [self selectDay:shift(selectedDay,0,1) event:nil];
            break;
        case GoToday:
            [self selectDay:today event:nil];
            [self scrollTimelineToSensibleHour];
            break;
        case NewEvent:
            [self newEventAtMinute:-1];
            break;
    }
}

- (void)menuToday:(id)sender { [todayButton acknowledgePress]; [self selectDay:today event:nil]; [self scrollTimelineToSensibleHour]; }
- (void)menuPrevDay:(id)sender { [prevButton acknowledgePress]; [self selectDay:shift(selectedDay,0,-1) event:nil]; }
- (void)menuNextDay:(id)sender { [nextButton acknowledgePress]; [self selectDay:shift(selectedDay,0,1) event:nil]; }
- (void)menuPrevWeek:(id)sender { [prevButton acknowledgePress]; [self selectDay:shift(selectedDay,0,-7) event:nil]; }
- (void)menuNextWeek:(id)sender { [nextButton acknowledgePress]; [self selectDay:shift(selectedDay,0,7) event:nil]; }
- (void)syncActiveCalendar {
    if (![[self window] isVisible] || [[self window] isMiniaturized] || [eventEditors count]) return;
    AgendaCalendar *selected=[selectedEvent isOnline]?[selectedEvent calendar]:nil;
    NSString *last=[[NSUserDefaults standardUserDefaults] stringForKey:@"LumenCalendarLastWritable"];
    [accounts syncCalendar:selected?selected->key:last];
}
- (void)calendarFocused:(NSNotification *)note {
    if ([note object]!=[self window]) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(syncActiveCalendar) object:nil];
    [self performSelector:@selector(syncActiveCalendar) withObject:nil afterDelay:0.4];
    [self performSelector:@selector(syncActiveCalendar) withObject:nil afterDelay:80];
}
- (void)showCalendarActivity:(id)sender {
    if ([eventEditors count]) [[eventEditors lastObject] bringToFront];
    else [[self window] makeKeyAndOrderFront:nil];
}
- (void)menuRefresh:(id)sender { [self syncActiveCalendar]; [accounts refresh]; }

- (void)setInspectorMenuItem:(NSMenuItem *)item { inspectorMenuItem = item; }
- (void)setTrashMenu:(NSMenuItem *)item { trashMenu = item; [self updateTrash]; }

- (void)refreshLocationSuggestionMenu {
    AgendaOnlineLocationMode mode=agendaOnlineLocationMode();
    [locationAskMenuItem setState:(mode==AgendaOnlineLocationAsk)?NSOnState:NSOffState];
    [locationAlwaysMenuItem setState:(mode==AgendaOnlineLocationAlways)?NSOnState:NSOffState];
    [locationNeverMenuItem setState:(mode==AgendaOnlineLocationNever)?NSOnState:NSOffState];
}

- (void)setLocationSuggestionMenuAsk:(NSMenuItem *)askItem always:(NSMenuItem *)alwaysItem never:(NSMenuItem *)neverItem {
    locationAskMenuItem=askItem;
    locationAlwaysMenuItem=alwaysItem;
    locationNeverMenuItem=neverItem;
    [self refreshLocationSuggestionMenu];
}

- (void)locationModeChanged:(NSNotification *)note { [self refreshLocationSuggestionMenu]; }
- (void)menuLocationAsk:(id)sender { agendaSetOnlineLocationMode(AgendaOnlineLocationAsk); }
- (void)menuLocationAlways:(id)sender { agendaSetOnlineLocationMode(AgendaOnlineLocationAlways); }
- (void)menuLocationNever:(id)sender { agendaSetOnlineLocationMode(AgendaOnlineLocationNever); }

- (void)openSelected:(id)sender { [self editSelected]; }
- (void)editSeries:(id)sender {
    if ([[selectedEvent event] rrule]) [self presentAppointmentEditorFor:[selectedEvent event]];
}
- (void)newEvent:(id)sender { [newEventButton acknowledgePress]; [self newEventAtMinute:-1]; }
- (void)advancedNew:(id)sender { [self presentAppointmentEditorFor:nil]; }
- (void)advancedEdit:(id)sender {
    if (![selectedEvent event] || ![[[selectedEvent event] store] writable]) {
        [self showToast:@"Choose a writable local event to edit its notes or repeat rule." error:YES];
    } else if ([[selectedEvent event] rrule]) {
        [self showToast:@"Use Edit Entire Local Series to change the repeating rule." error:YES];
    } else {
        [self presentAppointmentEditorFor:[selectedEvent event]];
    }
}
- (void)menuViewMonth:(id)sender { [self setViewMode:AgendaMonthView]; [modeSegments acknowledgeModeShortcut]; }
- (void)menuViewWeek:(id)sender { [self setViewMode:AgendaWeekView]; [modeSegments acknowledgeModeShortcut]; }
- (void)menuViewDay:(id)sender { [self setViewMode:AgendaDayView]; [modeSegments acknowledgeModeShortcut]; }
- (void)menuViewAgenda:(id)sender { [self setViewMode:AgendaListView]; [modeSegments acknowledgeModeShortcut]; }
- (void)appointmentEditorClosed:(id)editor { [appointmentEditors removeObjectIdenticalTo:editor]; }

- (void)printCalendar:(id)sender {
    (void)sender;
    if (![self window] || [LMReview activeIn:[self window]] || [LMPrintSheet activeIn:[self window]]) return;
    [self closeRemindersPopover];

    NSCalendarDate *first = [self firstVisibleDay];
    NSUInteger weeks = [self weeksShown];
    NSMutableArray *cells = [NSMutableArray arrayWithCapacity:weeks * 7];
    for (NSUInteger i = 0; i < weeks * 7; i++) {
        NSCalendarDate *day = shift(first, 0, (NSInteger)i);
        BOOL inMonth = ([day monthOfYear] == [month monthOfYear]);
        NSArray *dayEvents = [self eventsOn:day];
        NSMutableArray *frozenEvs = [NSMutableArray arrayWithCapacity:[dayEvents count]];
        for (AgendaItem *ev in dayEvents) {
            CalendarPalette pal = itemPalette(ev);
            NSString *lbl = [ev allDay]
                ? ([ev summary] ?: @"Event")
                : [NSString stringWithFormat:@"%@ %@", eventTime(ev), ([ev summary] ?: @"Event")];
            [frozenEvs addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                lbl, @"label",
                [NSNumber numberWithInt:pal.fill], @"fill",
                [NSNumber numberWithInt:pal.text], @"text",
                [NSNumber numberWithInt:pal.mark], @"mark", nil]];
        }
        [cells addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSString stringWithFormat:@"%ld", (long)[day dayOfMonth]], @"dayNumber",
            [NSNumber numberWithBool:inMonth], @"inMonth",
            frozenEvs, @"events", nil]];
    }

    NSMutableArray *legends = [NSMutableArray array];
    for (AgendaCalendar *cal in [self localCalendars]) {
        if (![cal visible]) continue;
        CalendarPalette pal = palettes[cal->colorIndex % PaletteCount];
        [legends addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            (cal->name ?: @"Calendar"), @"name",
            [NSNumber numberWithInt:pal.mark], @"mark", nil]];
    }
    for (AgendaCalendar *cal in ([accounts calendars] ?: [NSArray array])) {
        if (![cal visible]) continue;
        CalendarPalette pal = palettes[cal->colorIndex % PaletteCount];
        [legends addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            (cal->name ?: @"Calendar"), @"name",
            [NSNumber numberWithInt:pal.mark], @"mark", nil]];
    }

    // Build chronological Agenda Schedule across the active view range
    NSCalendarDate *rangeStart = (viewMode == AgendaDayView) ? selectedDay
        : ((viewMode == AgendaWeekView) ? [self weekStartFor:selectedDay] : atDate(month, 1, 0, 0));
    NSInteger spanDays = (viewMode == AgendaDayView) ? 1
        : ((viewMode == AgendaWeekView) ? 7
        : ((viewMode == AgendaListView) ? 30 : 32));

    NSColor *inkCol = [NSColor colorWithCalibratedRed:0.10 green:0.13 blue:0.19 alpha:1.0];
    NSColor *mutedCol = [NSColor colorWithCalibratedRed:0.36 green:0.41 blue:0.50 alpha:1.0];
    NSMutableAttributedString *sched = [[[NSMutableAttributedString alloc] init] autorelease];
    NSMutableParagraphStyle *dayHeadPara = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [dayHeadPara setParagraphSpacingBefore:8.0];
    [dayHeadPara setParagraphSpacing:3.0];
    NSMutableParagraphStyle *evPara = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [evPara setFirstLineHeadIndent:10.0];
    [evPara setHeadIndent:10.0];
    [evPara setParagraphSpacing:4.0];
    [evPara setLineSpacing:1.5];

    NSUInteger totalScheduled = 0;
    for (NSInteger d = 0; d < spanDays; d++) {
        NSCalendarDate *day = shift(rangeStart, 0, d);
        if (viewMode == AgendaMonthView && [day monthOfYear] != [month monthOfYear]) continue;
        NSArray *evs = [self eventsOn:day];
        if (![evs count] && viewMode != AgendaDayView) continue;
        [sched appendAttributedString:[[[NSAttributedString alloc]
            initWithString:[NSString stringWithFormat:@"%@\n", LMFormatDate(day, nil, LMDateWeekday | LMDateLong | LMDateYear)]
                attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(12.0, YES), NSFontAttributeName, inkCol, NSForegroundColorAttributeName,
                    dayHeadPara, NSParagraphStyleAttributeName, nil]] autorelease]];
        if (![evs count]) {
            [sched appendAttributedString:[[[NSAttributedString alloc]
                initWithString:@"No events scheduled\n"
                    attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                        LMFont(10.5, NO), NSFontAttributeName, mutedCol, NSForegroundColorAttributeName,
                        evPara, NSParagraphStyleAttributeName, nil]] autorelease]];
            continue;
        }
        for (AgendaItem *ev in evs) {
            totalScheduled++;
            NSString *timeStr = [ev allDay] ? @"All day" : eventTimeRange(ev);
            NSString *loc = eventLocation(ev);
            NSString *calName = [ev calendarName];
            NSMutableString *line = [NSMutableString stringWithFormat:@"%@   ·   %@", timeStr, [ev summary] ?: @"Event"];
            if ([loc length]) [line appendFormat:@"   ·   %@", loc];
            if ([calName length]) [line appendFormat:@"   [%@]", calName];
            [line appendString:@"\n"];
            [sched appendAttributedString:[[[NSAttributedString alloc]
                initWithString:line
                    attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                        LMFont(10.5, NO), NSFontAttributeName, inkCol, NSForegroundColorAttributeName,
                        evPara, NSParagraphStyleAttributeName, nil]] autorelease]];
        }
    }
    if (!totalScheduled && ![sched length]) {
        [sched appendAttributedString:[[[NSAttributedString alloc]
            initWithString:@"No events scheduled in this period.\n"
                attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(11.0, NO), NSFontAttributeName, mutedCol, NSForegroundColorAttributeName, nil]] autorelease]];
    }

    NSString *titleStr = [NSString stringWithFormat:@"Calendar — %@", format(month, @"%B %Y")];
    LMCalendarPrintSource *src = [[[LMCalendarPrintSource alloc] init] autorelease];
    src->jobTitle = [titleStr copy];
    src->monthLabel = [format(month, @"%B") copy];
    src->yearLabel = [format(month, @"%Y") copy];
    src->legendItems = [legends copy];
    src->gridDays = [cells copy];
    src->weeksCount = weeks;
    src->agendaSource = [[LMTextPrintSource sourceWithTitle:titleStr
                                             attributedText:sched
                                                   subtitle:@"Schedule"] retain];
    src->defaultOption = (viewMode == AgendaMonthView) ? 0 : 1;

    LMPrintSheet *ps = [LMPrintSheet presentIn:[self window]
                                        header:(LMHeaderClass() ? LMSizeHeader : 0)
                                        source:src
                                      delegate:nil];
    if (ps) {
        if (viewMode == AgendaMonthView) {
            [[ps settings] setLandscape:YES];
            [ps performSelector:@selector(recomputePaginationAndControls)];
            [ps setNeedsDisplay:YES];
        }
        CGFloat sc = MAX(1.0, MIN(2.0, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
        [ps setTextScale:sc touch:NO rightToLeft:LMViewIsRTL(self)];
    }
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if ([LMReview activeIn:[self window]] || [LMPrintSheet activeIn:[self window]]) return NO;
    if (sel_isEqual([item action],@selector(keepOnDesktop:))) return selectedEvent!=nil;
    return YES;
}

- (void)keepOnDesktop:(id)sender {
    (void)sender;
    if (!selectedEvent) return;
    NSCalendarDate *start=[selectedEvent start];
    // A local series stores its first date; keep the occurrence that is selected.
    if (![selectedEvent isOnline] && [[selectedEvent event] rrule])
        start=[NSCalendarDate dateWithYear:[selectedDay yearOfCommonEra] month:[selectedDay monthOfYear]
            day:[selectedDay dayOfMonth] hour:[start hourOfDay] minute:[start minuteOfHour] second:0
            timeZone:[start timeZone]];
    NSString *stamp=[start descriptionWithCalendarFormat:@"%Y-%m-%dT%H:%M:%S%z"];
    if ([stamp length]==24)
        stamp=[NSString stringWithFormat:@"%@:%@",[stamp substringToIndex:22],[stamp substringFromIndex:22]];
    [LMSend widget:LMWidgetPinRequest(@"event",[NSDictionary dictionaryWithObjectsAndKeys:
        [selectedEvent summary]?:@"",@"title",
        stamp?:@"",@"start_iso", [selectedEvent location]?:@"",@"location", nil])
             target:self then:@selector(keptOnDesktop:)];
}

- (void)keptOnDesktop:(LMSend *)sent {
    int result=[sent widgetResult];
    [self showToast:LMWidgetSendMessage(result) error:result==LMWidgetSendFailed];
    CalendarLog(@"Calendar keep on desktop: result %d",result);
}

#ifdef CALENDAR_TEST_FIXTURES
#include "ReminderFixture.inc"
#endif
#include "AgendaNavigation.inc"

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    LMPrintSheet *printSheet=[LMPrintSheet activeIn:[self window]];
    if (printSheet) {
        NSString *k=[[event charactersIgnoringModifiers] lowercaseString];
        if (([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) && [k isEqual:@"w"]) {
            [printSheet cancel:self];
            return YES;
        }
        return [printSheet performKeyEquivalent:event];
    }
    LMReview *review=[LMReview activeIn:[self window]];
    if (review) return [review performKeyEquivalent:event];
    NSString *chars=[event charactersIgnoringModifiers];
    if (([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) && !([event modifierFlags] & NSAlternateKeyMask)) {
        if (!([event modifierFlags] & NSShiftKeyMask) && ([chars isEqual:@"p"] || [chars isEqual:@"P"])) {
            [self printCalendar:self];
            return YES;
        }
        if ([chars isEqual:@"i"] || [chars isEqual:@"I"]) {
            [inspectorButton acknowledgePress];
            [self toggleInspector:self];
            return YES;
        }
    }
    return [super performKeyEquivalent:event];
}

- (void)keyDown:(NSEvent *)event {
    LMPrintSheet *printSheet=[LMPrintSheet activeIn:[self window]];
    if (printSheet) { [printSheet keyDown:event]; return; }
    LMReview *review=[LMReview activeIn:[self window]];
    if (review) { [review keyDown:event]; return; }
    NSString *text=[event charactersIgnoringModifiers];
    if (![text length]) return;
    unichar ch=[text characterAtIndex:0];
    if (([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) && (ch=='z'||ch=='Z')) {
        [self historyBack:!([event modifierFlags]&NSShiftKeyMask)]; return;
    }
    if (ch==NSF5FunctionKey && accounts) {
        [bannerPrimaryButton acknowledgePress];
        [accounts retryFailed];
        return;
    }
    if (activeReminderEvent && (ch=='s' || ch=='S')) {
        [bannerSecondaryButton acknowledgePress];
        [self snoozeReminderBanner];
        return;
    }
    if (remindersOpen) {
        if (ch==27 || ch=='r') [self closeRemindersPopover];
        else if (ch>='1' && ch<='6' && [selectedEvent event]) {
            [self applyReminderMinutes:presetMins[ch-'1'] toEvent:selectedEvent];
            [remindersPopover reloadUpcoming];
        } else if (ch=='c') [self openCustomAlarmsForSelected:self];
        return;
    }
    if (ch==NSF6FunctionKey || ch=='\t') {
        if (filterIndex>=0) {
            filterIndex=-1; [self selectDay:selectedDay event:nil]; agendaFocus=NO;
        } else if (!agendaFocus && [[self eventsOn:selectedDay] count]) [self enterAgenda:0];
        else [self focusFilter:0];
        return;
    }
    if (filterIndex>=0) {
        if (ch==NSDownArrowFunctionKey || ch==NSUpArrowFunctionKey) {
            [self focusFilter:filterIndex+(ch==NSDownArrowFunctionKey?1:-1)]; return;
        }
        if (ch==' ' || ch=='\r') {
            [self lumenAccessibilityActivateAtIndex:[self lumenAccessibilityFocusIndex]]; return;
        }
        filterIndex=-1;
        [[sidebarScroll documentView] setNeedsDisplay:YES];
        if (ch==27) return;
    }
    if (agendaFocus && (ch==NSUpArrowFunctionKey || ch==NSDownArrowFunctionKey)) {
        [self enterAgenda:(NSInteger)[self lumenAccessibilityFocusIndex]-1+(ch==NSDownArrowFunctionKey?1:-1)];
        return;
    }
    if (ch==27) {
        if (agendaFocus) { agendaFocus=NO; [self selectDay:selectedDay event:nil]; return; }
        if (activeReminderEvent) { [bannerPrimaryButton acknowledgePress]; [self dismissReminderBanner]; return; }
        if (toastText) { [bannerPrimaryButton acknowledgePress]; [self clearToast]; return; }
        if (inspectorVisible) { [inspectorCloseButton acknowledgePress]; [self closeInspector:self]; return; }
    }
    NSInteger delta=0;
    BOOL rtl=LMViewIsRTL(self);
    switch (ch) {
        case NSLeftArrowFunctionKey: delta=rtl?1:-1; break;
        case NSRightArrowFunctionKey: delta=rtl?-1:1; break;
        case NSUpArrowFunctionKey: delta=(viewMode==AgendaDayView || viewMode==AgendaListView)?-1:-7; break;
        case NSDownArrowFunctionKey: delta=(viewMode==AgendaDayView || viewMode==AgendaListView)?1:7; break;
        case '1': case 'm': case 'M': [self setViewMode:AgendaMonthView]; [modeSegments acknowledgeModeShortcut]; return;
        case '2': case 'w': case 'W': [self setViewMode:AgendaWeekView]; [modeSegments acknowledgeModeShortcut]; return;
        case '3': case 'd': case 'D': [self setViewMode:AgendaDayView]; [modeSegments acknowledgeModeShortcut]; return;
        case '4': [self setViewMode:AgendaListView]; [modeSegments acknowledgeModeShortcut]; return;
        case 't': case 'T':
            [todayButton acknowledgePress];
            [self selectDay:today event:nil];
            [self scrollTimelineToSensibleHour];
            return;
        case 'r': case 'R':
            [reminderButton acknowledgePress];
            [self toggleRemindersPopover:self];
            return;
        case NSDeleteCharacter:
        case NSBackspaceCharacter:
        case NSDeleteFunctionKey:
            if (selectedEvent && ![event isARepeat]) {
                [deleteActionButton acknowledgePress];
                if (([event modifierFlags] & NSShiftKeyMask) && ![selectedEvent isOnline])
                    [self requestPermanentDeleteSelected:self];
                else
                    [self deleteSelectedEvent:self];
            }
            return;
        case 'a': case 'A': [self advancedEdit:self]; return;
        case 'e': case 'E':
            [editActionButton acknowledgePress];
            [self editSelected];
            return;
        case '+': case 'n': case 'N':
            [newEventButton acknowledgePress];
            [self presentEditorFor:nil day:selectedDay minute:-1];
            return;
        case '\r':
            if (!selectedEvent && [[self eventsOn:selectedDay] count]) [self enterAgenda:0];
            else [self editSelected];
            return;
        default: [super keyDown:event]; return;
    }
    agendaFocus=NO;
    [self selectDay:shift(selectedDay,0,delta) event:nil];
}

// ---- Drawing ----

- (CGFloat)sidebarWashForKey:(NSString *)key {
    if (![key length]) return 0;
    if (pressedSidebarKey && [pressedSidebarKey isEqual:key]) return sidebarPressWash.value;
    if (hoveredSidebarKey && [hoveredSidebarKey isEqual:key]) return sidebarHoverWash.value;
    return 0;
}

- (void)drawMiniCalendar {
    LMPalette p=LMPaletteCurrent();
    LMDrawLabel(format(month,@"%B %Y"),NSMakeRect(19,80,195,20),LMFont(14,YES),LMRawColor(p.ink));
    CGFloat dx=compact?(NSWidth([[sidebarScroll documentView] bounds])-36)/7:28;
    CGFloat dy=compact?LMSizeTarget:23;
    static NSString *const shortDays[]={@"S",@"M",@"T",@"W",@"T",@"F",@"S"};
    for (int col=0;col<7;col++)
        LMDrawLabel(shortDays[(col+LMWeekStart())%7],NSMakeRect(24+dx*col,112,20,14),LMFont(10,YES),LMRawColor(p.muted));
    NSCalendarDate *first=[self firstVisibleDay];
    for (NSUInteger i=0;i<7*[self weeksShown];i++) {
        NSCalendarDate *day=shift(first,0,i);
        BOOL current=[day monthOfYear]==[month monthOfYear];
        BOOL selected=sameDay(day,selectedDay), now=sameDay(day,today);
        CGFloat x=18+(i%7)*dx, y=132+(i/7)*dy;
        NSRect pill=NSMakeRect(x,y,22,21);
        NSString *key=[NSString stringWithFormat:@"day:%@",isoDay(day)];
        CGFloat wash=[self sidebarWashForKey:key];
        if (now) {
            [LMRawColor(p.accentFill) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x+0.5,y,21,21)] fill];
        } else if (selected) {
            NSBezierPath *sp=[NSBezierPath bezierPathWithRoundedRect:pill xRadius:10.5 yRadius:10.5];
            [LMRawColor(p.accentSoft) setFill];
            [sp fill];
            [LMRawColor(p.accentBorder) setStroke];
            [sp setLineWidth:LMStrokeRule];
            [sp stroke];
        } else if (wash>0.001) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:wash] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:8 yRadius:8] fill];
        }
        NSInteger n=[day dayOfMonth];
        NSColor *numCol=now?LMRawColor(p.onAccent):selected?LMRawColor(p.accentText):
            current?LMRawColor(p.ink):LMRawColor(p.disabledText);
        LMDrawLabel([NSString stringWithFormat:@"%ld",(long)n],
            NSMakeRect(x+(n<10?7.5:4.5),y+3,18,15),LMFont(11,selected||now),numCol);
        if (!now && !selected && current && [[self eventsOn:day] count]) {
            [LMRawColor(p.accentText) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x+9.75,y+19.5,2.5,2.5)] fill];
        }
    }
}

- (void)drawCalendarRows:(NSArray *)rows width:(CGFloat)width {
    LMPalette p=LMPaletteCurrent();
    NSInteger filter=0;
    for (NSDictionary *row in rows) {
        CGFloat y=[[row objectForKey:@"y"] doubleValue], h=[[row objectForKey:@"h"] doubleValue];
        switch ([[row objectForKey:@"kind"] intValue]) {
            case SideGroup: {
                NSString *status=[row objectForKey:@"status"];
                LMDrawLabel([row objectForKey:@"text"],NSMakeRect(19,y+5,width-([status length]?100:48),15),
                    LMFont(10.5,YES),LMRawColor(p.muted));
                if ([status length])
                    LMDrawLabel(status,NSMakeRect(width-80,y+5,64,15),
                        LMFont(10,NO),LMRawColor([status isEqual:@"Unavailable"]?p.critical:p.muted));
                break;
            }
            case SideCalendar: {
                AgendaCalendar *calendar=[row objectForKey:@"calendar"];
                BOOL shown=[calendar visible];
                NSRect rowRect=NSMakeRect(10,y,width-20,h-1);
                CGFloat wash=[self sidebarWashForKey:[@"cal:" stringByAppendingString:calendar->key]];
                if (wash>0.001) {
                    [[LMRawColor(p.ink) colorWithAlphaComponent:wash] setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:rowRect xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
                }
                if (filter++==filterIndex) {
                    [LMRawColor(p.accentFocus) setStroke];
                    NSBezierPath *ring=[NSBezierPath bezierPathWithRoundedRect:rowRect
                        xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
                    [ring setLineWidth:LMStrokeFocus];
                    [ring stroke];
                }
                CalendarPalette palette=palettes[calendar->colorIndex%PaletteCount];
                NSRect markBox=NSMakeRect(19,y+floor((h-16)/2.0),16,16);
                if (shown) {
                    LMFill(markBox,palette.mark,4.5);
                    NSBezierPath *chk=[NSBezierPath bezierPath];
                    [chk setLineWidth:1.6];
                    [chk setLineCapStyle:NSRoundLineCapStyle];
                    [chk setLineJoinStyle:NSRoundLineJoinStyle];
                    [chk moveToPoint:NSMakePoint(NSMinX(markBox)+3.5,NSMinY(markBox)+8.2)];
                    [chk lineToPoint:NSMakePoint(NSMinX(markBox)+6.7,NSMinY(markBox)+11.4)];
                    [chk lineToPoint:NSMakePoint(NSMinX(markBox)+12.5,NSMinY(markBox)+5.0)];
                    [[NSColor whiteColor] setStroke];
                    [chk stroke];
                } else {
                    NSBezierPath *unchk=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(markBox,0.5,0.5)
                        xRadius:4.5 yRadius:4.5];
                    [LMRawColor(p.sidebarBg) setFill];
                    [unchk fill];
                    [LMRawColor(p.outline) setStroke];
                    [unchk setLineWidth:1.25];
                    [unchk stroke];
                }
                BOOL marked=calendar->online && (calendar->readonly || calendar->error);
                LMDrawLabel(calendar->name,NSMakeRect(45,y+floor((h-18)/2.0),marked?width-82:width-62,18),
                    LMFont(13,NO),LMRawColor(shown?p.ink:p.muted));
                if (calendar->online && calendar->error) {
                    [LMRawColor(p.critical) setFill];
                    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(width-27,y+floor((h-7)/2.0),7,7)] fill];
                } else if (calendar->online && calendar->readonly) {
                    miniLock(width-31,y+floor((h-13)/2.0),light);
                }
                break;
            }
            default: {
                wrappedLabel([row objectForKey:@"text"],19,y+4,width-38,h-32,11.5,muted);
                NSString *action=[row objectForKey:@"action"];
                if ([action length]) {
                    BOOL settings=[action isEqual:SideSettings];
                    NSRect button=NSMakeRect(19,y+h-30,settings?126:76,26);
                    CGFloat wash=[self sidebarWashForKey:[@"note:" stringByAppendingString:action]];
                    NSBezierPath *bp=[NSBezierPath bezierPathWithRoundedRect:button
                        xRadius:LMRadiusControl yRadius:LMRadiusControl];
                    [LMRawColor(p.controlBg) setFill];
                    [bp fill];
                    if (wash>0.001) {
                        [[LMRawColor(p.ink) colorWithAlphaComponent:wash] setFill];
                        [bp fill];
                    }
                    [LMRawColor(p.outline) setStroke];
                    [bp setLineWidth:LMStrokeRule];
                    [bp stroke];
                    LMDrawLabel(settings?@"Add account…":@"Retry",
                        NSMakeRect(NSMinX(button)+12,NSMinY(button)+5,NSWidth(button)-20,16),
                        LMFont(11.5,YES),LMRawColor(p.accentText));
                }
            }
        }
    }
}

- (void)drawSidebarContent {
    LMPalette p=LMPaletteCurrent();
    NSTimeInterval now=LMMotionNow();
    BOOL moving=LMSpringAdvance(&sidebarHoverWash,now);
    moving |= LMSpringAdvance(&sidebarPressWash,now);
    if (moving) LMRequestFrame([sidebarScroll documentView],&sidebarRequested);

    NSRect bounds=[[sidebarScroll documentView] bounds];
    CGFloat width=NSWidth(bounds);
    [LMRawColor(p.sidebarBg) setFill];
    NSRectFill(bounds);
    NSAffineTransform *offset=[NSAffineTransform transform];
    [offset translateXBy:0 yBy:-62]; [offset concat];
    if (compact && viewMode==AgendaWeekView) {
        NSCalendarDate *first=[self weekStartFor:selectedDay];
        LMDrawLabel([NSString stringWithFormat:@"%@ – %@",LMFormatDate(first,nil,0),LMFormatDate(shift(first,0,6),nil,0)],
            NSMakeRect(16,70,width-32,20),LMFont(LMTypeLabelSize,YES),LMRawColor(p.ink));
        for (NSInteger i=0;i<7;i++) {
            NSCalendarDate *date=shift(first,0,i);
            CGFloat x=8+i*(width-16)/7;
            NSRect cell=NSMakeRect(x,95,(width-16)/7-2,52);
            CGFloat wash=[self sidebarWashForKey:[NSString stringWithFormat:@"wday:%@",isoDay(date)]];
            if (sameDay(selectedDay,date)) {
                NSBezierPath *sp=[NSBezierPath bezierPathWithRoundedRect:cell xRadius:LMRadiusControl yRadius:LMRadiusControl];
                [LMRawColor(p.accentSoft) setFill];
                [sp fill];
                [LMRawColor(p.accentBorder) setStroke];
                [sp setLineWidth:LMStrokeRule];
                [sp stroke];
            } else if (wash>0.001) {
                [[LMRawColor(p.ink) colorWithAlphaComponent:wash] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:cell xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
            }
            LMDrawLabel(format(date,@"%a"),NSMakeRect(x+6,101,35,16),LMFont(LMTypeCaptionSize,YES),LMRawColor(p.muted));
            LMDrawLabel(format(date,@"%d"),NSMakeRect(x+9,121,30,20),LMFont(LMTypeLabelSize,YES),
                LMRawColor(sameDay(selectedDay,date)?p.accentText:p.ink));
        }
    } else if (!compact || viewMode==AgendaMonthView) [self drawMiniCalendar];
    CGFloat top=[self filtersTop];
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(17,top-39,MAX(0,width-34),LMStrokeRule));
    LMDrawLabel(@"Calendars",NSMakeRect(19,top-23,190,18),LMFont(12,YES),LMRawColor(p.muted));
    CGFloat endY;
    NSArray *rows=[self calendarRows:&endY];
    [self drawCalendarRows:rows width:width];
    CGFloat divider=[self agendaListTop]-71;
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(17,divider,MAX(0,width-34),LMStrokeRule));
    LMDrawLabel(format(selectedDay,@"%A"),NSMakeRect(19,divider+15,width-38,16),
        LMFont(12,YES),LMRawColor(p.accentText));
    NSString *dayLabel=LMFormatDate(selectedDay,nil,LMDateLong);
    LMDrawLabel(dayLabel,NSMakeRect(18,divider+32,width-36,30),
        LMFont(LMTypeTitleSize,YES),LMRawColor(p.ink));
    NSArray *events=[self eventsOn:selectedDay];
    CGFloat y=divider+71;
    if (![events count]) {
        BOOL waiting=[accounts loading];
        LMDrawLabel(waiting?@"Loading events…":@"No events scheduled",NSMakeRect(19,y+4,width-38,18),
            LMFont(12,NO),LMRawColor(p.muted));
    }
    for (AgendaItem *event in events) {
        CalendarPalette colors=itemPalette(event);
        CGFloat rowHeight=[self agendaRowHeight:event];
        BOOL chosen=[event isEqual:selectedEvent];
        NSRect rowBox=NSMakeRect(10,y-3,width-20,rowHeight-2);
        CGFloat wash=[self sidebarWashForKey:[@"ev:" stringByAppendingString:[event itemKey]]];
        if (chosen) {
            LMFill(rowBox,colors.selected,LMRadiusControl);
        } else if (wash>0.001) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:wash] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:rowBox xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
        }
        LMFill(NSMakeRect(19,y+4,3.5,rowHeight-18),colors.mark,1.75);
        BOOL locked=[event isOnline] && ![event editable];
        BOOL hasBell=[event hasAlarms] || locked;
        LMDrawLabel([event summary],NSMakeRect(31,y,width-(hasBell?66:45),18),
            LMFont(13,YES),LMRawColor(p.ink));
        if (locked) miniLock(width-31,y+3,colors.mark); else if (hasBell) miniBell(width-31,y+3,colors.mark);
        NSString *loc=eventLocation(event);
        NSString *rem=reminderCompact(event);
        NSString *detail=[loc length]?[NSString stringWithFormat:@"%@ · %@",eventTime(event),loc]:eventTime(event);
        if (rem) detail=[NSString stringWithFormat:@"%@ · %@",detail,rem];
        LMDrawLabel(detail,NSMakeRect(31,y+18,width-46,15),LMFont(11,NO),LMRawColor(p.muted));
        if ([event isOnline] && chosen) {
            NSString *where=[[event accountName] length]?[NSString stringWithFormat:@"%@ · %@",[event calendarName],[event accountName]]:[event calendarName];
            if (locked) where=[where stringByAppendingString:@" · Read only"];
            LMLabel(where,31,y+33,width-46,10,YES,colors.mark);
        }
        y+=rowHeight;
    }
}

- (void)drawStandaloneHeaderTitle {
    if (LMHeaderClass()) return;
    LMPalette p=LMPaletteCurrent();
    BOOL rtl=LMViewIsRTL(self);
    NSRect bounds=[self bounds];
    BOOL active=[[self window] isKeyWindow];
    NSRect chip=LMLogicalRect(bounds,NSMakeRect(11,11,26,26),rtl);
    unsigned chipHex=active?p.accentText:p.ink;
    CGFloat alpha=active?(p.dark?0.14:0.11):(p.dark?0.06:0.045);
    [[LMRawColor(chipHex) colorWithAlphaComponent:alpha] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:chip xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    drawCalendarChipGlyph(NSInsetRect(chip,4.2,4.2),
        active?LMRawColor(p.accentText):LMRawColor(p.muted));
    LMDrawLabel(@"Calendar",
        LMLogicalRect(bounds,NSMakeRect(LMHeaderLeadingInset(),14,84,20),rtl),
        LMFont(LMTypeActionSize,YES),active?LMRawColor(p.ink):LMRawColor(p.mutedStrong));
}

- (void)scrolled:(NSNotification *)note { [self alignSelection:NO]; }

- (NSRect)selectionFrame {
    if (!haloReady || NSIsEmptyRect(nextAnchor)) return nextAnchor;
    NSTimeInterval now=LMMotionNow();
    BOOL moving=LMSpringAdvance(&haloX,now);
    moving |= LMSpringAdvance(&haloY,now);
    moving |= LMSpringAdvance(&haloW,now);
    moving |= LMSpringAdvance(&haloH,now);
    if (moving) LMRequestFrame(halo,&requested);
    return NSMakeRect(round(haloX.value),round(haloY.value),MAX(0,round(haloW.value)),MAX(0,round(haloH.value)));
}

- (NSRect)destination {
    if (!selectedDay || compact || remindersOpen || viewMode==AgendaListView) return NSZeroRect;
    CGFloat dLeft=NSMinX(detailPane), w=NSWidth(detailPane);
    if (w<=0) return NSZeroRect;
    CGFloat top=[self contentGridTop]+[self bannerHeight];
    if (viewMode==AgendaMonthView) {
        NSInteger i=[selectedDay dayOfCommonEra]-[[self firstVisibleDay] dayOfCommonEra];
        NSRect cell=NSMakeRect(dLeft+(i%7)*w/7,top+(i/7)*[self dayHeight],w/7,[self dayHeight]);
        if (selectedEvent) {
            NSArray *rows=[self eventsOn:selectedDay];
            NSUInteger n=[rows indexOfObject:selectedEvent], cap=[self eventCapacity];
            if (n<cap-([rows count]>cap)) return NSMakeRect(NSMinX(cell)+4,NSMinY(cell)+33+22*n,w/7-8,21);
        }
        return NSInsetRect(cell,2,2);
    }
    BOOL week=viewMode==AgendaWeekView;
    CGFloat col=(w-timeGutter-16)/(week?7:1);
    NSInteger index=week?LMWeekColumn([selectedDay dayOfWeek]):0;
    if ([selectedEvent allDay]) {
        for (NSDictionary *entry in [self allDayCells])
            if ([[entry objectForKey:@"item"] isEqual:selectedEvent] && sameDay([entry objectForKey:@"day"],selectedDay))
                return [[entry objectForKey:@"rect"] rectValue];
    } else if (selectedEvent) {
        NSArray *events=[self timedEventsOn:selectedDay];
        TimelineSlot *slots=calloc(2*[events count]+1,sizeof(TimelineSlot));
        if (!slots) return NSZeroRect;
        col=(NSWidth([timelineView bounds])-timeGutter)/(week?7:1);
        NSUInteger n=layoutTimedEvents(events,selectedDay,timelineMaxLanes(col),slots);
        NSRect card=NSZeroRect;
        for (NSUInteger i=0;i<n;i++) if ([slots[i].event isEqual:selectedEvent])
            card=slotRect(slots+i,timeGutter+index*col,col);
        free(slots);
        if (!NSIsEmptyRect(card)) return NSIntersectionRect([timelineScroll frame],[self convertRect:card fromView:timelineView]);
    }
    return week?NSMakeRect(dLeft+timeGutter+index*col+4,top-36,col-8,30):NSZeroRect;
}

- (void)alignSelection:(BOOL)animate {
    NSRect dest=[self destination];
    nextAnchor=dest;
    if (NSIsEmptyRect(dest)) {
        haloReady=NO;
        [halo setNeedsDisplay:YES];
        return;
    }
    BOOL instant=!animate || !haloReady || LMReducedMotion() || ![[self window] isVisible];
    NSTimeInterval now=LMMotionNow();
    LMSpringTargetSpatial(&haloX,NSMinX(dest),now,LMSpringSpatialDefault,0.25,instant);
    LMSpringTargetSpatial(&haloY,NSMinY(dest),now,LMSpringSpatialDefault,0.25,instant);
    LMSpringTargetSpatial(&haloW,NSWidth(dest),now,LMSpringSpatialDefault,0.25,instant);
    LMSpringTargetSpatial(&haloH,NSHeight(dest),now,LMSpringSpatialDefault,0.25,instant);
    haloReady=YES;
    [halo setNeedsDisplay:YES];
}

- (void)drawStatusBanner {
    LMPalette p=LMPaletteCurrent();
    BOOL rtl=LMViewIsRTL(self);
    BOOL failed, retry;
    NSString *text=[self bannerMessage:&failed retry:&retry];
    NSRect bounds=[self bounds];
    CGFloat width=NSWidth(bounds), sy=[self statusY], sh=[self statusBannerHeight];
    CGFloat edge=compact?0:(rtl?0:side);
    CGFloat span=compact?width:(width-side);
    if (!text) {
        [LMRawColor(p.windowBg) setFill];
        NSRectFill(NSMakeRect(edge,sy,span,sh));
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(edge,sy+sh-LMStrokeRule,span,LMStrokeRule));
        NSArray *list=[self eventsOn:selectedDay];
        NSString *summary=selectedEvent?[NSString stringWithFormat:@"%@   ·   %@   ·   %@",eventTimeRange(selectedEvent),
            [selectedEvent summary],[selectedEvent calendarName]]:[NSString stringWithFormat:@"%@   ·   %lu %@",
            LMFormatDate(selectedDay,nil,LMDateWeekday|LMDateLong),(unsigned long)[list count],[list count]==1?@"event":@"events"];
        CGFloat trailPad=(![syncProgress isHidden] && NSMinY([syncProgress frame])>=sy)?116:LMSpace5;
        LMDrawLabel(summary,
            LMLogicalRect(bounds,NSMakeRect((compact?0:side)+LMSpace5,sy+10,MAX(40,span-LMSpace5-trailPad),18),rtl),
            LMFont(LMTypeCaptionSize,selectedEvent!=nil),LMRawColor(p.muted));
        return;
    }
    unsigned bannerBg=failed?LMMixHex(p.windowBg,p.critical,p.dark?0.18:0.09)
                            :LMMixHex(p.windowBg,p.success,p.dark?0.18:0.09);
    unsigned bannerRule=failed?LMMixHex(p.border,p.critical,0.35):LMMixHex(p.border,p.success,0.35);
    [LMRawColor(bannerBg) setFill];
    NSRectFill(NSMakeRect(edge,sy,span,sh));
    [LMRawColor(bannerRule) setFill];
    NSRectFill(NSMakeRect(edge,sy+sh-LMStrokeRule,span,LMStrokeRule));
    NSRect dot=LMLogicalRect(bounds,NSMakeRect((compact?0:side)+17,sy+14,8,8),rtl);
    [LMRawColor(failed?p.critical:p.success) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
    CGFloat reserve=retry?196:106;
    LMDrawLabel(text,
        LMLogicalRect(bounds,NSMakeRect((compact?0:side)+34,sy+9,MAX(40,span-34-reserve),18),rtl),
        LMFont(12,YES),LMRawColor(p.ink));
}

- (void)drawReminderBanner {
    if (!activeReminderEvent) return;
    LMPalette p=LMPaletteCurrent();
    BOOL rtl=LMViewIsRTL(self);
    NSRect bounds=[self bounds];
    CGFloat width=NSWidth(bounds), sy=[self statusY], sh=[self statusBannerHeight];
    CGFloat edge=compact?0:(rtl?0:side);
    CGFloat span=compact?width:(width-side);
    [LMRawColor(LMMixHex(p.windowBg,p.accent,p.dark?0.20:0.10)) setFill];
    NSRectFill(NSMakeRect(edge,sy,span,sh));
    [LMRawColor(p.accentBorder) setFill];
    NSRectFill(NSMakeRect(edge,sy+sh-LMStrokeRule,span,LMStrokeRule));
    NSRect bellBox=LMLogicalRect(bounds,NSMakeRect((compact?0:side)+14,sy+9,18,18),rtl);
    drawBellGlyph(bellBox,LMRawColor(p.accentText));
    NSString *text=[reminderQueue count]?[NSString stringWithFormat:@"1 of %lu · %@",(unsigned long)[reminderQueue count]+1,
        [activeReminderEvent summary]]:(compact?[activeReminderEvent summary]:activeReminderText);
    LMDrawLabel(text,
        LMLogicalRect(bounds,NSMakeRect((compact?0:side)+38,sy+9,MAX(40,span-228),18),rtl),
        LMFont(12.5,YES),LMRawColor(p.ink));
}

- (CGFloat)dayHeight {
    return (NSHeight([self bounds])-([self contentGridTop]+[self bannerHeight]))/[self weeksShown];
}

- (NSUInteger)eventCapacity {
    return MAX(1,(NSInteger)floor(([self dayHeight]-35)/22));
}

- (void)drawMonthGrid {
    LMPalette p=LMPaletteCurrent();
    CGFloat dLeft=NSMinX(detailPane), dWidth=NSWidth(detailPane);
    if (dWidth<=0) return;
    CGFloat yOffset=[self bannerHeight]+modeSettleOffset;
    CGFloat top=[self contentGridTop]+[self bannerHeight]+modeSettleOffset;
    CGFloat colWidth=dWidth/7.0, rowHeight=[self dayHeight];
    CGFloat headBase=[self statusY]+yOffset;
    NSString *monthName=format(month,@"%B");
    LMDrawLabel(monthName,NSMakeRect(dLeft+22,headBase+12,MAX(40,dWidth-115),38),
        LMFont(32,YES),LMRawColor(p.ink));
    CGFloat titleWidth=[monthName sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(32,YES)
        forKey:NSFontAttributeName]].width;
    LMDrawLabel(format(month,@"%Y"),NSMakeRect(dLeft+32+titleWidth,headBase+15,95,34),
        LMFont(28,NO),LMRawColor(p.muted));
    static NSString *const weekNames[]={@"Sun",@"Mon",@"Tue",@"Wed",@"Thu",@"Fri",@"Sat"};
    for (int col=0;col<7;col++) {
        CGFloat x=dLeft+col*colWidth;
        NSInteger weekday=(col+LMWeekStart())%7;
        LMDrawLabel(weekNames[weekday],NSMakeRect(x+10,headBase+60,colWidth-18,16),
            LMFont(12,YES),LMRawColor((weekday==0||weekday==6)?p.muted:p.mutedStrong));
    }

    NSCalendarDate *first=[self firstVisibleDay];
    for (NSUInteger i=0;i<7*[self weeksShown];i++) {
        NSCalendarDate *day=shift(first,0,i);
        NSUInteger col=i%7, row=i/7;
        CGFloat x=dLeft+col*colWidth, y=top+row*rowHeight;
        BOOL current=[day monthOfYear]==[month monthOfYear], selected=sameDay(day,selectedDay), now=sameDay(day,today);
        NSRect cellRect=NSMakeRect(x,y,colWidth,rowHeight);
        unsigned cellBg=p.canvas;
        if (selected) cellBg=LMMixHex(p.canvas,p.accent,p.dark?0.14:0.06);
        else if (!current) cellBg=p.windowBg;
        else if (col==0 || col==6) cellBg=LMMixHex(p.canvas,p.windowBg,0.55);
        [LMRawColor(cellBg) setFill];
        NSRectFill(cellRect);

        if (now) {
            [LMRawColor(p.accentFill) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x+8,y+7,23,23)] fill];
        }
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(x,y,colWidth,LMStrokeRule));
        NSRectFill(NSMakeRect(x,y,LMStrokeRule,rowHeight));
        NSInteger number=[day dayOfMonth];
        NSColor *numColor=now?LMRawColor(p.onAccent):selected?LMRawColor(p.accentText):
            current?LMRawColor(p.ink):LMRawColor(p.disabledText);
        LMDrawLabel([NSString stringWithFormat:@"%ld",(long)number],
            NSMakeRect(x+(now?(number<10?16:12):10),y+10,30,16),
            LMFont(12,selected||now),numColor);

        NSArray *events=[self eventsOn:day];
        NSUInteger capacity=[self eventCapacity];
        BOOL overflow=[events count]>capacity;
        NSUInteger eventSlots=overflow?capacity-1:capacity;
        for (NSUInteger n=0;n<MIN(eventSlots,[events count]);n++) {
            AgendaItem *event=[events objectAtIndex:n];
            CalendarPalette colors=itemPalette(event);
            CGFloat eventY=y+34+22*n;
            BOOL allDay=[event allDay], chosen=[event isEqual:selectedEvent];
            BOOL locked=[event isOnline] && ![event editable], hasBell=[event hasAlarms] || locked;
            LMFill(NSMakeRect(x+5,eventY,colWidth-10,19),chosen?colors.selected:colors.fill,5);
            LMFill(NSMakeRect(x+10,eventY+5,allDay?3:5,allDay?9:5),colors.mark,allDay?1.5:2.5);
            LMLabel([event summary],x+20,eventY+2,colWidth-(hasBell?42:28),10,allDay||chosen,eventLabelColor(colors));
            if (locked) miniLock(x+colWidth-20,eventY+4,colors.mark);
            else if (hasBell) miniBell(x+colWidth-20,eventY+4,colors.mark);
        }
        if (overflow)
            LMDrawLabel([NSString stringWithFormat:eventSlots?@"+%lu more":@"%lu events",(unsigned long)([events count]-eventSlots)],
                NSMakeRect(x+11,y+35+22*eventSlots,colWidth-17,14),LMFont(10,YES),LMRawColor(p.accentText));
    }
}

- (void)drawWeekOrDayHeader {
    LMPalette p=LMPaletteCurrent();
    CGFloat dLeft=NSMinX(detailPane), dRight=NSMaxX(detailPane), dWidth=NSWidth(detailPane);
    if (dWidth<=0) return;
    CGFloat headBase=[self statusY]+[self bannerHeight]+modeSettleOffset;
    CGFloat top=[self contentGridTop]+[self bannerHeight]+modeSettleOffset;
    if (viewMode==AgendaWeekView) {
        NSCalendarDate *start=[self weekStartFor:selectedDay];
        NSCalendarDate *end=shift(start,0,6);
        // December 20 – 26, or 20 – 26 December where the day comes first.
        BOOL dayFirst=[LMFormatDate(start,nil,0) hasPrefix:[NSString stringWithFormat:@"%ld",(long)[start dayOfMonth]]];
        NSString *range=([start monthOfYear]!=[end monthOfYear])
            ?[NSString stringWithFormat:@"%@ – %@",LMFormatDate(start,nil,0),LMFormatDate(end,nil,0)]
            :dayFirst?[NSString stringWithFormat:@"%ld – %ld %@",(long)[start dayOfMonth],(long)[end dayOfMonth],format(start,@"%B")]
            :[NSString stringWithFormat:@"%@ %ld – %ld",format(start,@"%B"),(long)[start dayOfMonth],(long)[end dayOfMonth]];
        LMDrawLabel(range,NSMakeRect(dLeft+22,headBase+10,MAX(40,dWidth-140),34),
            LMFont(28,YES),LMRawColor(p.ink));
        CGFloat rw=[range sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(28,YES) forKey:NSFontAttributeName]].width;
        LMDrawLabel(format(end,@"%Y"),NSMakeRect(dLeft+32+rw,headBase+13,85,30),
            LMFont(25,NO),LMRawColor(p.muted));

        CGFloat colWidth=(dWidth-timeGutter-16)/7.0;
        static NSString *const weekNames[]={@"Sun",@"Mon",@"Tue",@"Wed",@"Thu",@"Fri",@"Sat"};
        for (int col=0;col<7;col++) {
            NSCalendarDate *d=shift(start,0,col);
            CGFloat x=dLeft+timeGutter+col*colWidth;
            BOOL now=sameDay(d,today), sel=sameDay(d,selectedDay);
            if (sel && !now) {
                [LMRawColor(p.accentSoft) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x+4,headBase+52,colWidth-8,30) xRadius:8 yRadius:8] fill];
            }
            BOOL narrow=colWidth<82;
            NSInteger weekday=[d dayOfWeek];
            LMDrawLabel(weekNames[weekday],NSMakeRect(x+(narrow?2:12),headBase+59,32,16),
                LMFont(narrow?10:11.5,YES),LMRawColor((weekday==0||weekday==6)?p.muted:p.mutedStrong));
            if (now) {
                [LMRawColor(p.accentFill) setFill];
                [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x+(narrow?29:46),headBase+55,24,24)] fill];
            }
            NSInteger num=[d dayOfMonth];
            LMDrawLabel([NSString stringWithFormat:@"%ld",(long)num],
                NSMakeRect(x+(now?(num<10?55:51):50)-(narrow?17:0),headBase+59,28,16),
                LMFont(12,now||sel),LMRawColor(now?p.onAccent:(sel?p.accentText:p.ink)));
        }
    } else {
        NSString *title=LMFormatDate(selectedDay,nil,LMDateWeekday|LMDateLong);
        LMDrawLabel(title,NSMakeRect(dLeft+22,headBase+12,MAX(40,dWidth-160),34),
            LMFont(28,YES),LMRawColor(p.ink));
        CGFloat tw=[title sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(28,YES) forKey:NSFontAttributeName]].width;
        LMDrawLabel(format(selectedDay,@"%Y"),NSMakeRect(dLeft+32+tw,headBase+15,85,30),
            LMFont(25,NO),LMRawColor(p.muted));
        NSArray *all=[self eventsOn:selectedDay];
        NSUInteger remCount=0;
        for (AgendaItem *ev in all) if ([ev hasAlarms]) remCount++;
        NSString *sub=[NSString stringWithFormat:@"%lu %@%@",
            (unsigned long)[all count],[all count]==1?@"event":@"events",
            remCount?[NSString stringWithFormat:@"  ·  %lu %@", (unsigned long)remCount, remCount==1?@"reminder":@"reminders"]:@""];
        LMDrawLabel(sub,NSMakeRect(dLeft+22,headBase+56,MAX(40,dWidth-160),18),
            LMFont(12.5,NO),LMRawColor(p.muted));
        if (sameDay(selectedDay,today)) {
            NSRect badge=NSMakeRect(dRight-86,headBase+54,62,22);
            [LMRawColor(p.accentSoft) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:badge xRadius:11 yRadius:11] fill];
            LMDrawLabel(@"Today",NSMakeRect(dRight-72,headBase+57,44,16),
                LMFont(11,YES),LMRawColor(p.accentText));
        }
    }
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(dLeft+1,top-LMStrokeRule,dWidth-1,LMStrokeRule));

    // All-day strip when applicable
    NSArray *cells=[self allDayCells];
    if ([cells count]) {
        CGFloat strip=[self allDayStripHeight];
        [LMRawColor(p.windowBg) setFill];
        NSRectFill(NSMakeRect(dLeft+1,top,dWidth-1,strip));
        LMDrawLabel(@"All day",NSMakeRect(dLeft+8,top+10,timeGutter-12,14),LMFont(10,YES),LMRawColor(p.muted));
        for (NSDictionary *cell in cells) {
            NSRect r=[[cell objectForKey:@"rect"] rectValue];
            AgendaItem *ev=[cell objectForKey:@"item"];
            if (!ev) {
                LMFill(r,0xe3e7ee,5);
                LMFill(NSInsetRect(r,1,1),0xf2f4f8,4);
                LMLabel([NSString stringWithFormat:@"+%@ more",[cell objectForKey:@"more"]],NSMinX(r)+9,NSMinY(r)+3,NSWidth(r)-14,10.5,YES,muted);
                continue;
            }
            CalendarPalette pal=itemPalette(ev);
            LMFill(r,[ev isEqual:selectedEvent]?pal.selected:pal.fill,5);
            LMFill(NSMakeRect(NSMinX(r)+5,NSMinY(r)+5,3,12),pal.mark,1.5);
            BOOL locked=[ev isOnline] && ![ev editable];
            LMLabel([ev summary],NSMinX(r)+13,NSMinY(r)+3,NSWidth(r)-(locked?36:24),10.5,YES,eventLabelColor(pal));
            if (locked) miniLock(NSMaxX(r)-15,NSMinY(r)+5,pal.mark);
        }
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(dLeft+1,top+strip-LMStrokeRule,dWidth-1,LMStrokeRule));
    }
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    BOOL rtl=LMViewIsRTL(self);
    NSRect bounds=[self bounds];
    CGFloat width=NSWidth(bounds), height=NSHeight(bounds);
    BOOL active=[[self window] isKeyWindow];

    [LMRawColor(p.canvas) setFill];
    NSRectFill(bounds);

    // Sidebar surface below header
    CGFloat sideX=compact?0:(rtl?width-side:0);
    [LMRawColor(p.sidebarBg) setFill];
    NSRectFill(NSMakeRect(sideX,toolbarBottom,side,MAX(0,height-toolbarBottom)));

    // 48-unit unified header band (overpainted by LumenHeader when LUMEN_DESKTOP=1)
    [LMRawColor(LMMixHex(p.headerBg,p.accent,active?LMOpacityHeaderTint:0.0)) setFill];
    NSRectFill(NSMakeRect(0,0,width,LMSizeHeader));
    [LMRawColor(LMMixHex(p.border,p.accent,active?LMOpacityHeaderEdge:0.0)) setFill];
    NSRectFill(NSMakeRect(0,LMSizeHeader-LMStrokeRule,width,LMStrokeRule));
    [self drawStandaloneHeaderTitle];

    // Optional responsive sub-bar below y = 48 at compact/narrow widths
    if (splitToolbar && toolbarBottom>LMSizeHeader) {
        [LMRawColor(p.headerBg) setFill];
        NSRectFill(NSMakeRect(0,LMSizeHeader,width,toolbarBottom-LMSizeHeader));
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(0,toolbarBottom-LMStrokeRule,width,LMStrokeRule));
    }

    // Crisp 1-unit rule between sidebar and detail work area
    if (!compact) {
        [LMRawColor(p.border) setFill];
        CGFloat divX=rtl?(width-side):(side-LMStrokeRule);
        NSRectFill(NSMakeRect(divX,toolbarBottom,LMStrokeRule,MAX(0,height-toolbarBottom)));
    }

    if (activeReminderEvent) [self drawReminderBanner];
    else [self drawStatusBanner];

    if (compact) return;
    if (viewMode==AgendaMonthView) [self drawMonthGrid];
    else if (viewMode==AgendaWeekView || viewMode==AgendaDayView) [self drawWeekOrDayHeader];
}

// ---- Mouse ----

- (void)cycleColorAt:(NSPoint)point {
    if (!NSPointInRect(point,[sidebarScroll frame])) return;
    point=[[sidebarScroll documentView] convertPoint:point fromView:self];
    point.y+=62;
    for (NSDictionary *row in [self calendarRows:NULL]) {
        CGFloat y=[[row objectForKey:@"y"] doubleValue], h=[[row objectForKey:@"h"] doubleValue];
        AgendaCalendar *calendar=[row objectForKey:@"calendar"];
        if (!calendar || point.y<y || point.y>=y+h) continue;
        setColorIndexForKey(calendar->key,calendar->colorIndex+1);
        calendar->colorIndex=colorIndexForKey(calendar->key,nil);
        CalendarLog(@"Calendar %@ color %lu",calendar->name,(unsigned long)calendar->colorIndex);
        [self setNeedsDisplay:YES];
        [timelineView setNeedsDisplay:YES];
        [agendaScheduleView setNeedsDisplay:YES];
        [inspectorContent setNeedsDisplay:YES];
        [[sidebarScroll documentView] setNeedsDisplay:YES];
        return;
    }
}

- (void)rightMouseDown:(NSEvent *)event {
    if ([LMReview activeIn:[self window]] || [LMPrintSheet activeIn:[self window]]) return;
    [self cycleColorAt:[self convertPoint:[event locationInWindow] fromView:nil]];
}

- (void)setCalendar:(AgendaCalendar *)calendar visible:(BOOL)visible {
    [calendar setVisible:visible];
    CalendarLog(@"Calendar %@ %@",calendar->name,visible?@"visible":@"hidden");
    if (selectedEvent && ![[self eventsOn:selectedDay] containsObject:selectedEvent]) [self selectDay:selectedDay event:nil];
    [self layoutControls];
    [self setNeedsDisplay:YES];
    [timelineView setNeedsDisplay:YES];
    [agendaScheduleView reloadLayout];
    [inspectorContent setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event {
    if ([LMReview activeIn:[self window]] || [LMPrintSheet activeIn:[self window]]) return;
    NSPoint point=[self convertPoint:[event locationInWindow] fromView:nil];
    [[self window] makeFirstResponder:self];
    filterIndex=-1;
    if (remindersOpen) {
        if (!NSPointInRect(point,[remindersPopover frame])) [self closeRemindersPopover];
        return;
    }

    if (NSPointInRect(point,[sidebarScroll frame])) {
        point=[[sidebarScroll documentView] convertPoint:[event locationInWindow] fromView:nil];
        point.y+=62;
        CGFloat endY;
        NSArray *rows=[self calendarRows:&endY];
        CGFloat width=NSWidth([[sidebarScroll documentView] bounds]);
        CGFloat dx=compact?(width-36)/7:28, dy=compact?LMSizeTarget:23;
        if (compact && viewMode==AgendaWeekView && point.x>=8 && point.x<width-8 && point.y>=95 && point.y<147) {
            [self selectDay:shift([self weekStartFor:selectedDay],0,floor((point.x-8)*7/(width-16))) event:nil];
        } else if ((!compact || viewMode==AgendaMonthView) && point.x>=18 && point.x<18+7*dx &&
                   point.y>=132 && point.y<132+dy*[self weeksShown]) {
            NSInteger day=(NSInteger)floor((point.y-132)/dy)*7+(NSInteger)floor((point.x-18)/dx);
            [self selectDay:shift([self firstVisibleDay],0,day) event:nil];
        } else if (point.y>=[self filtersTop] && point.y<endY) {
            for (NSDictionary *row in rows) {
                CGFloat y=[[row objectForKey:@"y"] doubleValue], h=[[row objectForKey:@"h"] doubleValue];
                if (point.y<y || point.y>=y+h) continue;
                AgendaCalendar *calendar=[row objectForKey:@"calendar"];
                if (calendar) [self setCalendar:calendar visible:![calendar visible]];
                NSString *action=[row objectForKey:@"action"];
                if ([action length] && point.y>=y+h-32 && point.x<150) {
                    if ([action isEqual:SideSettings]) { CalendarLog(@"Calendar opening account settings"); [LMAccountClient openSettings]; }
                    else [accounts retryFailed];
                }
                break;
            }
        } else if (point.y>=[self agendaListTop]) {
            CGFloat y=[self agendaListTop];
            for (AgendaItem *item in [self eventsOn:selectedDay]) {
                CGFloat rowHeight=[self agendaRowHeight:item];
                if (point.y<y+rowHeight) {
                    agendaFocus=YES;
                    [self selectDay:selectedDay event:item];
                    if ([event clickCount]>1) [self editSelected];
                    break;
                }
                y+=rowHeight;
            }
        }
        return;
    }

    if (compact || !NSPointInRect(point,NSMakeRect(NSMinX(detailPane),toolbarBottom,NSWidth(detailPane),NSHeight([self bounds])-toolbarBottom)))
        return;

    CGFloat dLeft=NSMinX(detailPane), dWidth=NSWidth(detailPane);
    CGFloat top=[self contentGridTop]+[self bannerHeight];

    if (viewMode==AgendaListView) return;

    if (viewMode!=AgendaMonthView) {
        // Week view column header click selects day (double-click switches to Day view)
        if (viewMode==AgendaWeekView && point.y>=top-42 && point.y<top && point.x>=dLeft+timeGutter) {
            CGFloat colWidth=(dWidth-timeGutter-16)/7.0;
            NSUInteger col=MIN(6,(NSUInteger)((point.x-dLeft-timeGutter)/colWidth));
            [self selectDay:shift([self weekStartFor:selectedDay],0,(NSInteger)col) event:nil];
            if ([event clickCount]>1) [self setViewMode:AgendaDayView];
            return;
        }
        // All-day strip clicks
        CGFloat strip=[self allDayStripHeight];
        if (strip>0 && point.y>=top && point.y<top+strip && point.x>=dLeft+timeGutter) {
            for (NSDictionary *cell in [self allDayCells]) {
                if (!NSPointInRect(point,[[cell objectForKey:@"rect"] rectValue])) continue;
                AgendaItem *hit=[cell objectForKey:@"item"];
                if (!hit) { [self openDay:[cell objectForKey:@"day"]]; return; }
                [self selectDay:[cell objectForKey:@"day"] event:hit];
                if ([event clickCount]>1) [self editSelected];
                return;
            }
            if (viewMode==AgendaWeekView) {
                CGFloat colWidth=(dWidth-timeGutter-16)/7.0;
                NSUInteger col=MIN(6,(NSUInteger)((point.x-dLeft-timeGutter)/colWidth));
                [self selectDay:shift([self weekStartFor:selectedDay],0,(NSInteger)col) event:nil];
            }
            return;
        }
        return;
    }

    if (point.y<top) return;
    CGFloat colWidth=dWidth/7.0, rowHeight=[self dayHeight];
    NSUInteger col=(point.x-dLeft)/colWidth, row=(point.y-top)/rowHeight;
    if (col>=7 || row>=[self weeksShown]) return;
    NSCalendarDate *day=shift([self firstVisibleDay],0,7*row+col);
    CGFloat within=point.y-top-row*rowHeight;
    NSArray *events=[self eventsOn:day];
    NSUInteger cap=[self eventCapacity];
    BOOL crowded=[events count]>cap;
    NSUInteger slots=crowded?cap-1:cap;
    AgendaItem *selected=nil;
    if (within>=34) {
        NSUInteger index=(within-34)/22;
        if (index<slots && index<[events count]) selected=[events objectAtIndex:index];
        else if (crowded && index==slots) { [self openDay:day]; return; }
    }
    [self selectDay:day event:selected];
    if ([event clickCount]>1) {
        if (selected) [self editSelected];
        else if (within<34 || [events count]<=cap) [self newEventAtMinute:-1];
    }
}
@end
// ---- Native Light/Dark LMAlarmEditor & LMAppointmentEditor (Edit appointment) ----

static NSString *lmFormatClockMinutes(int totalMinutes) {
    int clamped=totalMinutes%1440;
    if (clamped<0) clamped+=1440;
    int h24=clamped/60, m=clamped%60;
    return LMFormatClock(h24,m);
}

// The hour of an event is chosen on the clock of the place: 1 to 12 with AM or
// PM beside it, or 00 to 23 with nothing beside it. The menu holds which it was
// filled as, so a sheet that is open keeps its clock.
static void fillClockHours(NSPopUpButton *hour, NSPopUpButton *period) {
    BOOL full=LMClock24();
    for (int h=full?0:1;h<=(full?23:12);h++) {
        [hour addItemWithTitle:[NSString stringWithFormat:full?@"%02d":@"%d",h]];
        [[hour lastItem] setTag:h];
    }
    [period addItemWithTitle:@"AM"]; [[period lastItem] setTag:0];
    [period addItemWithTitle:@"PM"]; [[period lastItem] setTag:1];
    [period setHidden:full];
}
static BOOL clockHoursFull(NSPopUpButton *hour) { return [hour numberOfItems]==24; }
// The hour chosen, from 0 to 23.
static NSInteger clockHour(NSPopUpButton *hour, NSPopUpButton *period) {
    NSInteger tag=[[hour selectedItem] tag];
    return clockHoursFull(hour)?tag:tag%12+([[period selectedItem] tag]?12:0);
}
static void selectClockHour(NSPopUpButton *hour, NSPopUpButton *period, NSInteger h24) {
    [hour selectItemWithTag:clockHoursFull(hour)?h24:(h24%12?:12)];
    [period selectItemWithTag:h24>=12];
}

static NSString *lmFormatDurationMinutes(int minutes) {
    if (minutes<1) minutes=1;
    int hrs=minutes/60, mins=minutes%60;
    if (hrs==0) return [NSString stringWithFormat:@"%d min",mins];
    NSString *hrUnit=(hrs==1)?@"hr":@"hrs";
    if (mins==0) return [NSString stringWithFormat:@"%d %@",hrs,hrUnit];
    return [NSString stringWithFormat:@"%d %@ %d min",hrs,hrUnit,mins];
}

static void refreshPopUpChevron(NSPopUpButton *pop) {
    if (!pop) return;
    NSImage *nibble=[NSImage imageNamed:@"common_Nibble"];
    if (!nibble) return;
    NSMenuItem *sel=[pop selectedItem];
    if (!sel && [pop numberOfItems]>0) sel=[pop itemAtIndex:0];
    for (NSMenuItem *item in [pop itemArray]) {
        [item setImage:(item==sel)?nibble:nil];
    }
    [[pop cell] setUsesItemFromMenu:YES];
    [[pop cell] setArrowPosition:NSPopUpArrowAtBottom];
    [pop setNeedsDisplay:YES];
}

static void refreshSwitchButton(NSButton *btn, NSString *title) {
    if (!btn) return;
    NSInteger st=[btn state];
    [btn setButtonType:NSSwitchButton];
    [btn setImagePosition:NSImageLeft];
    [btn setBordered:NO];
    [btn setTitle:title];
    [btn setFont:LMFont(12.5,NO)];
    NSImage *offImg=[NSImage imageNamed:@"GSSwitch"];
    NSImage *onImg=[NSImage imageNamed:@"GSSwitchSelected"];
    if (offImg) [btn setImage:offImg];
    if (onImg) [btn setAlternateImage:onImg];
    [btn setState:st];
    [btn setNeedsDisplay:YES];
}

static void themeAppointmentField(NSTextField *field, NSColor *bg, NSColor *fg) {
    if (!field) return;
    [field setDrawsBackground:YES];
    [field setBackgroundColor:bg];
    [field setTextColor:fg];
    // The active field draws through the window's shared editor.
    NSWindow *window=[field window];
    NSTextView *editor=[window isVisible]?(NSTextView *)[field currentEditor]:nil;
    if ([editor isKindOfClass:[NSTextView class]] && [editor window]==window) {
        LMSyncTextFieldEditor(field);
    }
    [field setNeedsDisplay:YES];
}

static void themeAppointmentTextView(NSScrollView *sv) {
    NSColor *bg=LMColorSurfaceBg();
    NSColor *fg=LMColorInk();
    [sv setBorderType:NSBezelBorder];
    [sv setDrawsBackground:YES];
    [sv setBackgroundColor:bg];
    NSClipView *clip=[sv contentView];
    if ([clip isKindOfClass:[NSClipView class]]) {
        [clip setDrawsBackground:YES];
        [clip setBackgroundColor:bg];
    }
    id doc=[sv documentView];
    if ([doc isKindOfClass:[NSTextView class]]) {
        NSTextView *tv=(NSTextView *)doc;
        NSFont *bodyFont=LMFont(13,NO);
        [tv setDrawsBackground:YES];
        [tv setBackgroundColor:bg];
        [tv setTextColor:fg];
        [tv setInsertionPointColor:fg];
        [tv setFont:bodyFont];
        [tv setTextContainerInset:NSMakeSize(6,6)];
        NSMutableDictionary *typing=[NSMutableDictionary dictionaryWithDictionary:[tv typingAttributes]?:[NSDictionary dictionary]];
        [typing setObject:fg forKey:NSForegroundColorAttributeName];
        [typing setObject:bodyFont forKey:NSFontAttributeName];
        [tv setTypingAttributes:typing];
        NSTextStorage *storage=[tv textStorage];
        if (storage && [storage length]>0) {
            [storage addAttribute:NSForegroundColorAttributeName value:fg range:NSMakeRange(0,[storage length])];
        }
        [tv setNeedsDisplay:YES];
    }
    [sv setNeedsDisplay:YES];
}

@interface LMAppointmentStepper : NSStepper
@end

@implementation LMAppointmentStepper
- (void)drawRect:(NSRect)dirty {
    if ([self isEnabled]) {
        [super drawRect:dirty];
        return;
    }
    LMPalette p=LMPaletteCurrent();
    NSRect r=[self bounds];
    NSBezierPath *bg=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r,0.5,0.5) xRadius:6 yRadius:6];
    [LMRawColor(p.disabledButtonBg) setFill];
    [bg fill];
    [LMRawColor(p.disabledButtonBorder) setStroke];
    [bg setLineWidth:1.0];
    [bg stroke];
    CGFloat x=NSMidX(r);
    [LMRawColor(p.disabledText) setStroke];
    for (int i=-1;i<=1;i+=2) {
        CGFloat y=NSMidY(r)+i*NSHeight(r)/4.0;
        NSBezierPath *path=[NSBezierPath bezierPath];
        [path setLineWidth:1.5];
        [path moveToPoint:NSMakePoint(x-3,y-i)];
        [path lineToPoint:NSMakePoint(x,y+2*i)];
        [path lineToPoint:NSMakePoint(x+3,y-i)];
        [path stroke];
    }
}
@end

@implementation LMAlarmEditor
- (void)refreshSummary {
    if (![alarms count]) {
        [listLabel setStringValue:@"No alarms configured."];
        return;
    }
    NSMutableArray *parts=[NSMutableArray array];
    for (LMCalAlarm *a in alarms) {
        if ([a isAbsoluteTrigger]) [parts addObject:@"Scheduled alert"];
        else [parts addObject:reminderLabelForOffset([a relativeTrigger])];
    }
    [listLabel setStringValue:[parts componentsJoinedByString:@", "]];
}

- (id)initWithAlarms:(NSArray *)initialAlarms {
    if (!(self=[super init])) return nil;
    alarms=[[NSMutableArray alloc] init];
    for (LMCalAlarm *a in initialAlarms) {
        [alarms addObject:[[a copy] autorelease]];
    }
    window=[[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,360,210)
        styleMask:NSTitledWindowMask|NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setTitle:@"Alarms"];
    [window setDelegate:(id)self];
    [window setBackgroundColor:LMColorWindowBg()];
    NSView *content=[window contentView];
    LMPalette pal=LMPaletteCurrent();

    NSTextField *head=[[[NSTextField alloc] initWithFrame:NSMakeRect(16,174,328,20)] autorelease];
    [head setStringValue:@"Device reminders"];
    [head setEditable:NO]; [head setSelectable:NO]; [head setBezeled:NO]; [head setDrawsBackground:NO];
    [head setFont:LMFont(13,YES)]; [head setTextColor:LMColorInk()];
    [content addSubview:head];

    listLabel=[[[NSTextField alloc] initWithFrame:NSMakeRect(16,112,328,54)] autorelease];
    [listLabel setEditable:NO]; [listLabel setSelectable:NO]; [listLabel setBezeled:NO]; [listLabel setDrawsBackground:NO];
    [listLabel setFont:LMFont(12,NO)]; [listLabel setTextColor:LMColorMuted()];
    [[listLabel cell] setWraps:YES];
    [content addSubview:listLabel];

    presetPop=[[[LMChoice alloc] initWithFrame:NSMakeRect(16,72,156,26) pullsDown:NO] autorelease];
    [presetPop setFont:LMFont(12.5,NO)];
    int mins[]={0,5,10,15,30,60,120,1440};
    NSString *titles[]={@"At start",@"5 minutes before",@"10 minutes before",@"15 minutes before",
        @"30 minutes before",@"1 hour before",@"2 hours before",@"1 day before"};
    for (int i=0;i<8;i++) {
        [presetPop addItemWithTitle:titles[i]];
        [[presetPop lastItem] setTag:mins[i]];
    }
    [presetPop selectItemWithTag:15];
    refreshPopUpChevron(presetPop);
    [content addSubview:presetPop];

    addButton=[[[LMBarButton alloc] initWithFrame:NSMakeRect(180,72,76,26)] autorelease];
    [addButton setOutlined:YES];
    [addButton configure:@"Add" label:@"Add" selected:NO palette:pal];
    [addButton setTarget:self]; [addButton setAction:@selector(addPreset:)];
    [content addSubview:addButton];

    clearButton=[[[LMBarButton alloc] initWithFrame:NSMakeRect(264,72,80,26)] autorelease];
    [clearButton setOutlined:YES];
    [clearButton configure:@"Clear" label:@"Clear" selected:NO palette:pal];
    [clearButton setTarget:self]; [clearButton setAction:@selector(clearAlarms:)];
    [content addSubview:clearButton];

    cancelButton=[[[LMBarButton alloc] initWithFrame:NSMakeRect(172,14,82,28)] autorelease];
    [cancelButton setOutlined:YES];
    [cancelButton configure:@"Cancel" label:@"Cancel" selected:NO palette:pal];
    [cancelButton setKeyEquivalent:@"\033"];
    [cancelButton setTarget:self]; [cancelButton setAction:@selector(cancel:)];
    [content addSubview:cancelButton];

    saveButton=[[[LMBarButton alloc] initWithFrame:NSMakeRect(262,14,82,28)] autorelease];
    [saveButton setPrimary:YES];
    [saveButton configure:@"Save" label:@"Save" selected:NO palette:pal];
    [saveButton setKeyEquivalent:@"\r"];
    [saveButton setTarget:self]; [saveButton setAction:@selector(save:)];
    [content addSubview:saveButton];

    [self refreshSummary];
    return self;
}

- (void)dealloc {
    [window setDelegate:nil];
    [window close];
    [window release];
    [alarms release];
    [super dealloc];
}

- (void)addPreset:(id)sender {
    NSInteger m=[[presetPop selectedItem] tag];
    LMCalAlarm *alarm=[LMCalAlarm alarm];
    [alarm setRelativeTrigger:-(double)m*60.0];
    [alarms addObject:alarm];
    [self refreshSummary];
}

- (void)clearAlarms:(id)sender {
    [alarms removeAllObjects];
    [self refreshSummary];
}

- (void)cancel:(id)sender { confirmed=NO; [NSApp stopModalWithCode:NSCancelButton]; [window orderOut:nil]; }
- (void)save:(id)sender { confirmed=YES; [NSApp stopModalWithCode:NSOKButton]; [window orderOut:nil]; }
- (BOOL)windowShouldClose:(id)sender { [self cancel:nil]; return NO; }

- (NSArray *)runModal {
    [window center];
    [NSApp runModalForWindow:window];
    return confirmed ? [[alarms copy] autorelease] : nil;
}

+ (NSArray *)editAlarms:(NSArray *)initialAlarms parentWindow:(NSWindow *)parent {
    LMAlarmEditor *ed=[[[LMAlarmEditor alloc] initWithAlarms:initialAlarms] autorelease];
    return [ed runModal];
}
@end

@implementation LMAppointmentEditor
- (NSTextField *)makeLabel:(NSRect)frame text:(NSString *)text align:(NSTextAlignment)align size:(CGFloat)size bold:(BOOL)bold {
    NSTextField *tf=[[[NSTextField alloc] initWithFrame:frame] autorelease];
    [tf setStringValue:text?:@""];
    [tf setEditable:NO]; [tf setSelectable:NO]; [tf setBezeled:NO]; [tf setDrawsBackground:NO];
    [tf setAlignment:align];
    [tf setFont:LMFont(size,bold)];
    return tf;
}

- (NSPopUpButton *)makePopUp:(NSRect)frame action:(SEL)action {
    NSPopUpButton *pop=[[[LMChoice alloc] initWithFrame:frame pullsDown:NO] autorelease];
    [pop setFont:LMFont(12.5,NO)];
    [pop setTarget:self];
    [pop setAction:action];
    return pop;
}

- (LMBarField *)makeField:(NSRect)frame text:(NSString *)text fontSize:(CGFloat)size {
    LMBarField *tf=[[[LMBarField alloc] initWithFrame:frame] autorelease];
    [tf setStringValue:text?:@""];
    [tf setFont:LMFont(size,NO)];
    [tf setEditable:YES];
    return tf;
}

- (void)selectMinute:(int)minute {
    if (minute<0) minute=0;
    if (minute>59) minute=59;
    if ([minutePop indexOfItemWithTag:minute]==-1) {
        NSInteger idx=[minutePop numberOfItems];
        for (NSInteger i=0;i<[minutePop numberOfItems];i++) {
            if ([[minutePop itemAtIndex:i] tag]>minute) { idx=i; break; }
        }
        [minutePop insertItemWithTitle:[NSString stringWithFormat:@"%02d",minute] atIndex:idx];
        [[minutePop itemAtIndex:idx] setTag:minute];
    }
    [minutePop selectItemWithTag:minute];
}

- (void)selectDurationMinutes:(int)minutes {
    if (minutes<1) minutes=1;
    if ([durationPop indexOfItemWithTag:minutes]==-1) {
        NSInteger idx=[durationPop numberOfItems];
        for (NSInteger i=0;i<[durationPop numberOfItems];i++) {
            if ([[durationPop itemAtIndex:i] tag]>minutes) { idx=i; break; }
        }
        [durationPop insertItemWithTitle:lmFormatDurationMinutes(minutes) atIndex:idx];
        [[durationPop itemAtIndex:idx] setTag:minutes];
    }
    [durationPop selectItemWithTag:minutes];
    [durationStepper setIntValue:MAX(15,minutes)];
}

- (int)selectedStartMinutes {
    int h24=[hourPop selectedItem]?(int)clockHour(hourPop,periodPop):9;
    int m=(int)[[minutePop selectedItem] tag];
    if (m<0 || m>59) m=0;
    return h24*60+m;
}

- (int)selectedDurationMinutes {
    int d=(int)[[durationPop selectedItem] tag];
    return d>=1?d:60;
}

- (void)applyTheme {
    LMPalette pal=LMPaletteCurrent();
    NSColor *winBg=LMColorWindowBg(), *fieldBg=LMColorSurfaceBg(), *inkColor=LMColorInk(), *mutedColor=LMColorMuted();
    [window setBackgroundColor:winBg];
    for (NSTextField *lbl in labels) {
        [lbl setTextColor:mutedColor];
        [lbl setNeedsDisplay:YES];
    }
    BOOL allDay=([allDayBtn state]==NSOnState);
    NSColor *timeCol=allDay?LMRawColor(pal.disabledText):mutedColor;
    [colonLabel setTextColor:timeCol]; [colonLabel setNeedsDisplay:YES];
    [endLabel setTextColor:timeCol]; [endLabel setNeedsDisplay:YES];

    themeAppointmentField(titleField,fieldBg,inkColor);
    themeAppointmentField(locationField,fieldBg,inkColor);
    themeAppointmentField(untilField,fieldBg,[untilField isEnabled]?inkColor:LMRawColor(pal.disabledText));
    themeAppointmentTextView(notesScroll);

    for (NSPopUpButton *pop in [NSArray arrayWithObjects:hourPop,minutePop,periodPop,durationPop,freqPop,storePop,nil]) {
        refreshPopUpChevron(pop);
    }
    refreshSwitchButton(allDayBtn,@"All day");
    refreshSwitchButton(untilCheck,@"Until");
    [durationStepper setNeedsDisplay:YES];

    [alarmsBtn configure:@"Alarms…" label:@"Alarms…" selected:NO palette:pal];
    [cancelBtn configure:@"Cancel" label:@"Cancel" selected:NO palette:pal];
    [saveBtn configure:@"Save" label:@"Save" selected:NO palette:pal];
    [locationController applyTheme];
    [[window contentView] setNeedsDisplay:YES];
}

- (void)updateControlStates {
    BOOL allDay=([allDayBtn state]==NSOnState);
    BOOL timeEnabled=!allDay;
    [hourPop setEnabled:timeEnabled];
    [minutePop setEnabled:timeEnabled];
    [periodPop setEnabled:timeEnabled];
    [durationPop setEnabled:timeEnabled];
    [durationStepper setEnabled:timeEnabled];

    if (allDay) {
        [endLabel setStringValue:@"All day"];
    } else {
        int startMin=[self selectedStartMinutes];
        int durMin=[self selectedDurationMinutes];
        int endTotal=startMin+durMin;
        int dayDelta=endTotal/1440;
        NSString *endClock=lmFormatClockMinutes(endTotal);
        if (dayDelta>0) [endLabel setStringValue:[NSString stringWithFormat:@"Ends %@ (+%dd)",endClock,dayDelta]];
        else [endLabel setStringValue:[NSString stringWithFormat:@"Ends %@",endClock]];
    }

    int freq=(int)[[freqPop selectedItem] tag];
    BOOL repeats=(freq>=3 && freq<=6);
    [untilCheck setEnabled:repeats];
    [untilField setEditable:repeats && ([untilCheck state]==NSOnState)];
    [untilField setEnabled:repeats && ([untilCheck state]==NSOnState)];
    [self applyTheme];
}

- (void)seedFromEvent {
    syncing=YES;
    int startMin=9*60, durMin=60;
    BOOL isAllDay=NO;
    if (event) {
        isAllDay=[event allDay];
        NSCalendarDate *sd=[[event startDate] calendarDate];
        if (sd && !isAllDay) startMin=(int)([sd hourOfDay]*60+[sd minuteOfHour]);
        if (!isAllDay && [event duration]>0) durMin=[event duration];
    }
    int h24=startMin/60, m=startMin%60;
    selectClockHour(hourPop,periodPop,h24);
    [self selectMinute:m];
    [self selectDurationMinutes:durMin];
    [allDayBtn setState:isAllDay?NSOnState:NSOffState];

    LMCalRecurrenceRule *rr=[event rrule];
    int freq=rr?[rr frequency]:0;
    if ([freqPop indexOfItemWithTag:freq]==-1) freq=0;
    [freqPop selectItemWithTag:freq];
    if (rr && [rr until] && [[rr until] calendarDate]) {
        [untilCheck setState:NSOnState];
        [untilField setStringValue:LMFormatCivilDay([[rr until] calendarDate])];
    } else {
        [untilCheck setState:NSOffState];
        [untilField setStringValue:LMFormatCivilDay(shift(baseDay,1,0))];
    }
    [self updateControlStates];
    CalendarLog(@"Calendar appointment opened: %@ (%@)%@",
        lmFormatClockMinutes(startMin), lmFormatDurationMinutes(durMin), isAllDay?@" [All day]":@"");
    syncing=NO;
}

- (id)initWithSurface:(AgendaSurface *)owner event:(LMCalEvent *)anEvent day:(NSCalendarDate *)day {
    if (!(self=[super init])) return nil;
    surface=owner;
    event=[anEvent retain];
    NSCalendarDate *eventDay=[[anEvent startDate] calendarDate];
    baseDay=[(eventDay?:(day?:[owner selectedDay])) retain];
    labels=[[NSMutableArray alloc] init];
    draftAlarms=[[NSMutableArray alloc] init];
    for (LMCalAlarm *a in [anEvent alarms]) {
        [draftAlarms addObject:[[a copy] autorelease]];
    }
    localStores=[[NSMutableArray alloc] init];
    for (AgendaCalendar *cal in [owner localCalendars]) {
        if (cal->store && [cal->store writable]) [localStores addObject:cal->store];
    }
    if ([anEvent store] && ![localStores containsObject:[anEvent store]]) {
        [localStores insertObject:[anEvent store] atIndex:0];
    }

    window=[[LMAppointmentPanel alloc] initWithContentRect:NSMakeRect(0,0,437,409)
        styleMask:NSTitledWindowMask|NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setTitle:anEvent?@"Edit appointment":@"New appointment"];
    [window setDelegate:(id)self];
    LMAppointmentEditorView *content=[[[LMAppointmentEditorView alloc] initWithFrame:NSMakeRect(0,0,437,409)] autorelease];
    [window setContentView:content];

    struct { CGFloat y; NSString *text; } rowLabels[]={
        {375, @"Title"}, {341, @"Starts"}, {307, @"Duration"},
        {273, @"Location"}, {239, @"Repeat"}, {204, @"Calendar"}, {168, @"Notes"}
    };
    for (int i=0;i<7;i++) {
        NSTextField *lbl=[self makeLabel:NSMakeRect(12,rowLabels[i].y,76,20) text:rowLabels[i].text
            align:NSRightTextAlignment size:12.5 bold:YES];
        [content addSubview:lbl];
        [labels addObject:lbl];
    }

    titleField=[self makeField:NSMakeRect(96,372,321,26) text:[anEvent summary] fontSize:13];
    [titleField setDelegate:(id)self];
    [titleField setTarget:self]; [titleField setAction:@selector(save:)];
    [content addSubview:titleField];

    hourPop=[self makePopUp:NSMakeRect(96,338,58,26) action:@selector(startTimeChanged:)];
    [content addSubview:hourPop];

    colonLabel=[self makeLabel:NSMakeRect(154,341,10,20) text:@":" align:NSCenterTextAlignment size:13 bold:YES];
    [content addSubview:colonLabel];

    minutePop=[self makePopUp:NSMakeRect(164,338,62,26) action:@selector(startTimeChanged:)];
    for (int m=0;m<60;m+=5) {
        [minutePop addItemWithTitle:[NSString stringWithFormat:@"%02d",m]];
        [[minutePop lastItem] setTag:m];
    }
    [content addSubview:minutePop];

    periodPop=[self makePopUp:NSMakeRect(232,338,68,26) action:@selector(startTimeChanged:)];
    fillClockHours(hourPop,periodPop);
    [content addSubview:periodPop];

    allDayBtn=[[[NSButton alloc] initWithFrame:NSMakeRect(338,340,79,22)] autorelease];
    [allDayBtn setTarget:self]; [allDayBtn setAction:@selector(allDayToggled:)];
    [allDayBtn setState:[anEvent allDay]?NSOnState:NSOffState];
    refreshSwitchButton(allDayBtn,@"All day");
    [content addSubview:allDayBtn];

    durationPop=[self makePopUp:NSMakeRect(96,304,138,26) action:@selector(durationPopChanged:)];
    static const int presets[]={15,30,45,60,75,90,120,150,180,240,360,480,720,1440};
    for (NSUInteger i=0;i<sizeof(presets)/sizeof(presets[0]);i++) {
        [durationPop addItemWithTitle:lmFormatDurationMinutes(presets[i])];
        [[durationPop lastItem] setTag:presets[i]];
    }
    [content addSubview:durationPop];

    durationStepper=[[[LMAppointmentStepper alloc] initWithFrame:NSMakeRect(240,304,20,26)] autorelease];
    [durationStepper setMinValue:15];
    [durationStepper setMaxValue:1440];
    [durationStepper setIncrement:15];
    [durationStepper setValueWraps:NO];
    [durationStepper setAutorepeat:YES];
    [durationStepper setTarget:self];
    [durationStepper setAction:@selector(durationStepperChanged:)];
    [content addSubview:durationStepper];

    endLabel=[self makeLabel:NSMakeRect(268,307,149,20) text:@"" align:NSRightTextAlignment size:12 bold:NO];
    [content addSubview:endLabel];

    locationField=[self makeField:NSMakeRect(96,270,321,26) text:[anEvent location] fontSize:13];
    [locationField setDelegate:(id)self];
    [content addSubview:locationField];

    freqPop=[self makePopUp:NSMakeRect(96,236,108,26) action:@selector(repeatChanged:)];
    struct { int tag; NSString *name; } freqs[]={
        {0,@"Never"}, {3,@"Daily"}, {4,@"Weekly"}, {5,@"Monthly"}, {6,@"Yearly"}
    };
    for (int i=0;i<5;i++) {
        [freqPop addItemWithTitle:freqs[i].name];
        [[freqPop lastItem] setTag:freqs[i].tag];
    }
    [content addSubview:freqPop];

    untilCheck=[[[NSButton alloc] initWithFrame:NSMakeRect(214,238,64,22)] autorelease];
    [untilCheck setTarget:self]; [untilCheck setAction:@selector(repeatChanged:)];
    refreshSwitchButton(untilCheck,@"Until");
    [content addSubview:untilCheck];

    untilField=[self makeField:NSMakeRect(280,236,137,26) text:@"" fontSize:12.5];
    [untilField setDelegate:(id)self];
    [content addSubview:untilField];

    storePop=[self makePopUp:NSMakeRect(96,201,214,26) action:@selector(storeChanged:)];
    for (LMLocalStore *st in localStores) {
        [storePop addItemWithTitle:[st description]];
    }
    id targetStore=[anEvent store]?:[[owner manager] defaultStore];
    NSUInteger storeIdx=[localStores indexOfObjectIdenticalTo:targetStore];
    if (storeIdx!=NSNotFound) [storePop selectItemAtIndex:(NSInteger)storeIdx];
    [content addSubview:storePop];

    LMPalette pal=LMPaletteCurrent();
    alarmsBtn=[[[LMBarButton alloc] initWithFrame:NSMakeRect(318,201,99,26)] autorelease];
    [alarmsBtn setOutlined:YES];
    [alarmsBtn configure:@"Alarms…" label:@"Alarms…" selected:NO palette:pal];
    [alarmsBtn setFont:LMFont(12.5,NO)];
    [alarmsBtn setTarget:self]; [alarmsBtn setAction:@selector(editAlarms:)];
    [content addSubview:alarmsBtn];

    notesScroll=[[[NSScrollView alloc] initWithFrame:NSMakeRect(96,48,321,142)] autorelease];
    [notesScroll setHasVerticalScroller:YES];
    [notesScroll setHasHorizontalScroller:NO];
    notesView=[[[NSTextView alloc] initWithFrame:[[notesScroll contentView] bounds]] autorelease];
    [notesView setRichText:NO];
    [notesView setAutoresizingMask:NSViewWidthSizable];
    id rawText=[anEvent text];
    NSString *notesStr=[rawText isKindOfClass:[NSAttributedString class]]?[(NSAttributedString *)rawText string]:
                       ([rawText isKindOfClass:[NSString class]]?(NSString *)rawText:@"");
    [notesScroll setDocumentView:notesView];
    [notesView setString:notesStr?:@""];
    [content addSubview:notesScroll];

    cancelBtn=[[[LMBarButton alloc] initWithFrame:NSMakeRect(242,8,84,28)] autorelease];
    [cancelBtn setOutlined:YES];
    [cancelBtn configure:@"Cancel" label:@"Cancel" selected:NO palette:pal];
    [cancelBtn setFont:LMFont(13,NO)];
    [cancelBtn setKeyEquivalent:@"\033"];
    [cancelBtn setTarget:self]; [cancelBtn setAction:@selector(cancel:)];
    [content addSubview:cancelBtn];

    saveBtn=[[[LMBarButton alloc] initWithFrame:NSMakeRect(334,8,83,28)] autorelease];
    [saveBtn setPrimary:YES];
    [saveBtn setFont:LMFont(13,YES)];
    [saveBtn configure:@"Save" label:@"Save" selected:NO palette:pal];
    [saveBtn setKeyEquivalent:@"\r"];
    [saveBtn setTarget:self]; [saveBtn setAction:@selector(save:)];
    [content addSubview:saveBtn];

    [self seedFromEvent];
    locationController=[[AgendaLocationController alloc] initWithWindow:window field:locationField surface:owner owner:self];
    ((LMAppointmentPanel *)window)->locationController=locationController;
    content->locationController=locationController;
    [locationController resetAcceptedToCurrent];

    NSNotificationCenter *nc=[NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:@"GSThemeDidActivateNotification" object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (window) ((LMAppointmentPanel *)window)->locationController=nil;
    [locationController invalidate]; [locationController release]; locationController=nil;
    [window setDelegate:nil];
    [window makeFirstResponder:nil];
    [window endEditingFor:nil];
    [window release];
    [event release]; [baseDay release];
    [labels release]; [draftAlarms release]; [localStores release];
    [super dealloc];
}

- (LMCalEvent *)event { return event; }

- (void)appearanceChanged:(NSNotification *)note {
    LMAppearanceRefresh();
    [self applyTheme];
}

- (void)startTimeChanged:(id)sender {
    if (syncing) return;
    [self updateControlStates];
    CalendarLog(@"Calendar appointment time: %@ (%@)",
        lmFormatClockMinutes([self selectedStartMinutes]),
        lmFormatDurationMinutes([self selectedDurationMinutes]));
}

- (void)durationPopChanged:(id)sender {
    if (syncing) return;
    [durationStepper setIntValue:MAX(15,[self selectedDurationMinutes])];
    [self updateControlStates];
    CalendarLog(@"Calendar appointment time: %@ (%@)",
        lmFormatClockMinutes([self selectedStartMinutes]),
        lmFormatDurationMinutes([self selectedDurationMinutes]));
}

- (void)durationStepperChanged:(id)sender {
    if (syncing) return;
    int mins=[durationStepper intValue];
    [self selectDurationMinutes:mins];
    [self updateControlStates];
    CalendarLog(@"Calendar appointment time: %@ (%@)",
        lmFormatClockMinutes([self selectedStartMinutes]),
        lmFormatDurationMinutes([self selectedDurationMinutes]));
}

- (void)allDayToggled:(id)sender {
    if (syncing) return;
    [self updateControlStates];
    CalendarLog(@"Calendar appointment all-day: %@",([allDayBtn state]==NSOnState)?@"ON":@"OFF");
}

- (void)repeatChanged:(id)sender {
    if (syncing) return;
    [self updateControlStates];
}

- (void)storeChanged:(id)sender {}

- (void)editAlarms:(id)sender {
    NSArray *edited=[LMAlarmEditor editAlarms:draftAlarms parentWindow:window];
    if (edited) {
        [draftAlarms setArray:edited];
    }
}

- (NSString *)activeLocationZoneName { return [[NSTimeZone localTimeZone] name]; }
- (void)locationSuggestionDidApply {}

- (void)controlTextDidChange:(NSNotification *)note {
    if ([note object]==locationField) [locationController textDidChange];
    else [locationController dismiss];
}

- (void)controlTextDidEndEditing:(NSNotification *)note {
    if ([note object]==locationField) {
        NSInteger mov=[[[note userInfo] objectForKey:@"NSTextMovement"] integerValue];
        [locationController textDidEndEditingWithMovement:mov];
    }
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)commandSelector {
    if (control==locationField && locationController) {
        if ([locationController handleCommandSelector:commandSelector textView:textView]) return YES;
    }
    return NO;
}

- (void)cancel:(id)sender {
    [locationController dismiss];
    [self close];
}

- (void)saveFailed {
    [surface showToast:@"Couldn’t save the appointment. It is still open. Check storage and try again." error:YES];
    NSBeep();
}

- (void)save:(id)sender {
    [locationController dismiss];
    [window makeFirstResponder:nil];
    [window endEditingFor:nil];

    NSString *title=[[titleField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![title length]) title=@"Untitled Event";
    NSString *location=[[locationField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *notes=[[[notesView string] copy] autorelease];

    BOOL isAllDay=([allDayBtn state]==NSOnState);
    int startMin=[self selectedStartMinutes];
    // This form has no field for the length of an all-day event, so it keeps the one it has.
    int durMin=!isAllDay?[self selectedDurationMinutes]:[event allDay]?MAX(1440,[event duration]):1440;
    NSCalendarDate *startCal=isAllDay?midnight(baseDay):atDate(baseDay,[baseDay dayOfMonth],startMin/60,startMin%60);

    int freq=(int)[[freqPop selectedItem] tag];
    LMCalRecurrenceRule *rule=nil;
    if (freq>=3 && freq<=6) {
        LMCalRecurrenceRule *existingRule=[event rrule];
        if ([untilCheck state]==NSOnState) {
            NSCalendarDate *untilDay=parseDay([untilField stringValue]);
            if (untilDay) rule=[[[LMCalRecurrenceRule alloc] initWithFrequency:freq until:[LMCalDate dateWithCalendarDate:untilDay withTime:NO]] autorelease];
        }
        if (!rule) {
            int keepCount=(existingRule && [existingRule frequency]==freq && [untilCheck state]!=NSOnState)?[existingRule repeatCount]:0;
            rule=[[[LMCalRecurrenceRule alloc] initWithFrequency:freq count:keepCount] autorelease];
        }
    }

    NSInteger storeIdx=[storePop indexOfSelectedItem];
    LMLocalStore *targetStore=(storeIdx>=0 && (NSUInteger)storeIdx<[localStores count])
        ?[localStores objectAtIndex:(NSUInteger)storeIdx]:[[surface manager] defaultStore];
    if (!targetStore || ![targetStore writable]) return;

    if (event) {
        LMLocalStore *oldStore=[event store];
        NSData *before=eventArchive(event);
        LMCalEvent *candidate=unarchiveEvent(before);
        if (!candidate) return;
        [candidate setSummary:title];
        [candidate setLocation:location];
        [candidate setText:notes];
        [candidate setAllDay:isAllDay];
        [candidate setStartDate:agendaDate(startCal,!isAllDay)];
        [candidate setDuration:durMin];
        [candidate setRRule:rule];
        [candidate setAlarms:draftAlarms];

        if (oldStore==targetStore) {
            if (![surface replaceLocal:event with:candidate inStore:targetStore]) { [self saveFailed]; return; }
            [surface recordChange:candidate previous:before name:@"Edit Event"];
        } else {
            if (oldStore) [oldStore remove:event];
            [targetStore add:candidate];
            [[surface manager] synchronise];
            if ([targetStore modified] || (oldStore && [oldStore modified])) {
                [targetStore remove:candidate];
                if (oldStore) [oldStore add:event];
                [[surface manager] synchronise];
                [self saveFailed];
                return;
            }
        }
        [surface selectDay:midnight(startCal) event:[AgendaItem localEvent:candidate]];
    } else {
        LMCalEvent *created=[[LMCalEvent alloc] initWithStartDate:agendaDate(startCal,!isAllDay) duration:durMin title:title];
        [created setAllDay:isAllDay];
        [created setLocation:location];
        [created setText:notes];
        [created setRRule:rule];
        [created setAlarms:draftAlarms];
        if (![surface replaceLocal:nil with:created inStore:targetStore]) {
            [created release];
            [self saveFailed];
            return;
        }
        [surface recordChange:created previous:nil name:@"Create Event"];
        [surface selectDay:midnight(startCal) event:[AgendaItem localEvent:created]];
        [created release];
    }
    [self close];
}

- (void)show {
    [[LMLifetime shared] openWindow:window];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [window setInitialFirstResponder:titleField];
    [window makeFirstResponder:titleField];
    [titleField selectText:nil];
}

- (void)bringToFront { [window makeKeyAndOrderFront:nil]; }

- (void)close {
    if (window) [window close];
}

- (BOOL)windowShouldClose:(id)sender { return YES; }

- (void)windowWillClose:(NSNotification *)note {
    if ([note object]!=window) return;
    NSWindow *closing=window;
    window=nil;
    ((LMAppointmentPanel *)closing)->locationController=nil;
    if ([[closing contentView] isKindOfClass:[LMAppointmentEditorView class]])
        ((LMAppointmentEditorView *)[closing contentView])->locationController=nil;
    [locationController invalidate];
    [titleField setDelegate:nil]; [locationField setDelegate:nil]; [untilField setDelegate:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [closing setDelegate:nil];
    [closing makeFirstResponder:nil];
    [closing endEditingFor:nil];
    [[LMLifetime shared] retireWindow:closing];
    [closing autorelease];
    AgendaSurface *owner=surface;
    surface=nil;
    [owner appointmentEditorClosed:self];
}
@end

// ---- Event editor for online calendars (and local creation beside them) ----

@interface AgendaEditorView : NSView {
@public
    AgendaLocationController *locationController;
}
@end
@implementation AgendaEditorView
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    LMReview *review=[LMReview activeIn:[self window]];
    if (review) return [review performKeyEquivalent:event];
    id responder=[[self window] firstResponder];
    if ([responder isKindOfClass:[LMChoiceMenu class]] || [responder isKindOfClass:[LMDatePicker class]]) {
        [responder keyDown:event];
        return YES;
    }
    if (locationController && [locationController handleKeyEquivalent:event]) return YES;
    NSString *chars=[event charactersIgnoringModifiers];
    if (([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) &&
        !([event modifierFlags] & (NSAlternateKeyMask|NSShiftKeyMask)) &&
        ([chars isEqual:@"w"] || [chars isEqual:@"W"])) {
        [[self window] performClose:self];
        return YES;
    }
    // GNUstep spins the default run loop while the default button is down.
    // Keep a session shutdown from releasing its window before Save runs.
    LMLifetime *lifetime=[LMLifetime shared];
    [lifetime beginCommand];
#ifdef CALENDAR_TEST_FIXTURES
    if ([[event charactersIgnoringModifiers] isEqual:@"\r"]) CalendarLog(@"Calendar tracking Return");
#endif
    @try { return [super performKeyEquivalent:event]; }
    @finally { [lifetime endCommand]; }
}
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    [LMColorWindowBg() setFill];
    NSRectFill(dirty);
}
@end

static NSString *liveFieldString(NSTextField *field) {
    if (!field) return @"";
    NSText *editor=[field currentEditor];
    if (editor) return [NSString stringWithString:[editor string]?:@""];
    return [field stringValue]?:@"";
}

@implementation AgendaEventEditor
- (NSTextField *)labelAt:(NSRect)frame text:(NSString *)text align:(NSTextAlignment)align bold:(BOOL)bold {
    NSTextField *field=[[[NSTextField alloc] initWithFrame:frame] autorelease];
    [field setStringValue:text?:@""];
    [field setEditable:NO]; [field setSelectable:NO]; [field setBezeled:NO]; [field setDrawsBackground:NO];
    [field setAlignment:align];
    [field setFont:LMFont(12.5,bold)];
    return field;
}

- (NSTextField *)fieldAt:(NSRect)frame text:(NSString *)text {
    LMBarField *field=[[[LMBarField alloc] initWithFrame:frame] autorelease];
    [field setStringValue:text?:@""];
    [field setFont:LMFont(13,NO)];
    [field setEditable:!readOnly];
    return field;
}

- (NSPopUpButton *)popupAt:(NSRect)frame action:(SEL)action {
    NSPopUpButton *pop=[[[LMChoice alloc] initWithFrame:frame pullsDown:NO] autorelease];
    [pop setFont:LMFont(12.5,NO)];
    [pop setTarget:self];
    [pop setAction:action];
    return pop;
}

- (void)fillHours:(NSPopUpButton *)hour minutes:(NSPopUpButton *)minute period:(NSPopUpButton *)period {
    fillClockHours(hour,period);
    for (int m=0;m<60;m+=5) { [minute addItemWithTitle:[NSString stringWithFormat:@"%02d",m]]; [[minute lastItem] setTag:m]; }
}

- (void)selectMinute:(int)value in:(NSPopUpButton *)pop {
    if ([pop indexOfItemWithTag:value]==-1) {
        NSInteger at=[pop numberOfItems];
        for (NSInteger i=0;i<[pop numberOfItems];i++) if ([[pop itemAtIndex:i] tag]>value) { at=i; break; }
        [pop insertItemWithTitle:[NSString stringWithFormat:@"%02d",value] atIndex:at];
        [[pop itemAtIndex:at] setTag:value];
    }
    [pop selectItemWithTag:value];
}

- (void)setTimeOf:(NSCalendarDate *)date hour:(NSPopUpButton *)hour minute:(NSPopUpButton *)minute period:(NSPopUpButton *)period {
    selectClockHour(hour,period,[date hourOfDay]);
    [self selectMinute:(int)[date minuteOfHour] in:minute];
}

#include "AgendaTime.inc"

- (id)initWithSurface:(AgendaSurface *)owner item:(AgendaItem *)event day:(NSCalendarDate *)day minute:(NSInteger)minute {
    return [self initWithSurface:owner item:event day:day minute:minute draft:nil];
}

- (id)initWithSurface:(AgendaSurface *)owner item:(AgendaItem *)event day:(NSCalendarDate *)day minute:(NSInteger)minute draft:(NSDictionary *)draft {
    if (!(self=[super init])) return nil;
    surface=owner;
    item=[event retain];
    source=[[event calendar] retain];
    baseAccount=[[event accountName] copy];
    if ([event event]) {
        for (AgendaCalendar *local in [owner localCalendars]) if (local->store==[[event event] store]) source=[local retain];
        baseLocal=[eventArchive([event event]) retain];
    }
    readOnly=event && (![event editable] || ![source writable]);
    targets=event?nil:[[owner writableCalendars] retain];
    seedDay=[(day?:[owner selectedDay]) retain];
    seedMinute=minute;
    if (event) draftKey=[[event itemKey] copy];
    else if ([[draft objectForKey:@"draftKey"] isKindOfClass:[NSString class]] && [[draft objectForKey:@"draftKey"] length])
        draftKey=[[draft objectForKey:@"draftKey"] copy];
    else draftKey=[[@"new:" stringByAppendingString:[[NSUUID UUID] UUIDString]] copy];
    NSString *itemNotes=[event notes]?:@"";
    NSString *savedNotes=[[draft objectForKey:@"notes"] isKindOfClass:[NSString class]]?[draft objectForKey:@"notes"]:@"";
    draftNotes=[([itemNotes length]?itemNotes:savedNotes) copy];
    labels=[[NSMutableArray alloc] init];
    chrome=[[NSMutableArray alloc] init];

    BOOL hasDetail=[[event notes] length]>0;
    CGFloat height=hasDetail?464:412;
    window=[[AgendaEditorWindow alloc] initWithContentRect:NSMakeRect(0,0,470,height)
        styleMask:NSTitledWindowMask|NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setTitle:!event?@"New event":readOnly?@"Event details":@"Edit event"];
    [window setDelegate:(id)self];
    AgendaEditorView *content=[[[AgendaEditorView alloc] initWithFrame:NSMakeRect(0,0,470,height)] autorelease];
    [window setContentView:content];

    NSString *names[]={@"Title",@"Calendar",@"",@"Starts",@"Ends",@"Location"};
    CGFloat rows[]={20,56,0,128,164,202};
    for (int i=0;i<6;i++) {
        if (!rows[i] || ![names[i] length]) continue;
        NSTextField *label=[self labelAt:NSMakeRect(10,rows[i]+4,80,20) text:names[i] align:NSRightTextAlignment bold:YES];
        [content addSubview:label]; [labels addObject:label];
    }

    titleField=[self fieldAt:NSMakeRect(98,20,318,26) text:[event summary]];
    [titleField setDelegate:(id)self];
    [titleField setTarget:self]; [titleField setAction:@selector(save:)];
    [content addSubview:titleField];

    calendarPop=[self popupAt:NSMakeRect(98,56,318,26) action:@selector(calendarChanged:)];
    if (event) {
        NSString *name=[event accountName].length?[NSString stringWithFormat:@"%@ — %@",[event calendarName],[event accountName]]:[event calendarName];
        [calendarPop addItemWithTitle:name];
        [calendarPop setEnabled:NO];
    } else {
        for (AgendaCalendar *calendar in targets) {
            NSString *title=calendar->online && [calendar->account length]?[NSString stringWithFormat:@"%@ — %@",calendar->name,calendar->account]:calendar->name;
            [calendarPop addItemWithTitle:title];
        }
        NSString *last=[[NSUserDefaults standardUserDefaults] stringForKey:@"LumenCalendarLastWritable"];
        for (NSUInteger i=0;i<[targets count];i++)
            if ([((AgendaCalendar *)[targets objectAtIndex:i])->key isEqual:last]) [calendarPop selectItemAtIndex:i];
    }
    [calendarPop setToolTip:@"Calendar and account"];
    [content addSubview:calendarPop];

    allDayButton=[[[NSButton alloc] initWithFrame:NSMakeRect(98,92,120,22)] autorelease];
    [allDayButton setTarget:self]; [allDayButton setAction:@selector(allDayChanged:)];
    refreshSwitchButton(allDayButton,@"All day");
    [allDayButton setEnabled:!readOnly];
    [content addSubview:allDayButton];

    startDayField=[self fieldAt:NSMakeRect(98,128,112,26) text:@""];
    endDayField=[self fieldAt:NSMakeRect(98,164,112,26) text:@""];
    [startDayField setDelegate:(id)self]; [endDayField setDelegate:(id)self];
    [content addSubview:startDayField]; [content addSubview:endDayField];
    NSPopUpButton **pops[]={&startHour,&startMinute,&startPeriod,&endHour,&endMinute,&endPeriod};
    NSString *timeNames[]={@"Start hour",@"Start minute",@"Start AM or PM",@"End hour",@"End minute",@"End AM or PM"};
    CGFloat rowY[]={128,128,128,164,164,164}, popX[]={214,282,346,214,282,346}, popW[]={58,58,70,58,58,70};
    for (int i=0;i<6;i++) {
        *pops[i]=[self popupAt:NSMakeRect(popX[i],rowY[i],popW[i],26) action:i<3?@selector(startChanged:):@selector(endChanged:)];
        [*pops[i] setToolTip:timeNames[i]];
        [content addSubview:*pops[i]];
    }
    [self fillHours:startHour minutes:startMinute period:startPeriod];
    [self fillHours:endHour minutes:endMinute period:endPeriod];
    for (int row=0;row<2;row++) {
        NSTextField *colon=[self labelAt:NSMakeRect(272,rowY[row*3]+3,10,20) text:@":" align:NSCenterTextAlignment bold:YES];
        [content addSubview:colon]; [labels addObject:colon];
    }

    locationField=[self fieldAt:NSMakeRect(98,202,318,26) text:[event location]];
    [locationField setDelegate:(id)self];
    [content addSubview:locationField];

    [self installDateControls:content];
    [titleField setToolTip:@"Title (required)"]; [locationField setToolTip:@"Location"];
    [startDayField setToolTip:@"Start date"]; [endDayField setToolTip:@"Last date"];
    CGFloat y=312;
    if (hasDetail) {
        NSTextField *label=[self labelAt:NSMakeRect(10,y+2,80,20) text:@"Details" align:NSRightTextAlignment bold:YES];
        [content addSubview:label]; [labels addObject:label];
        detailLabel=[self labelAt:NSMakeRect(98,y+2,318,50) text:[event notes] align:NSLeftTextAlignment bold:NO];
        [[detailLabel cell] setWraps:YES];
        [content addSubview:detailLabel];
        y+=58;
    }
    messageLabel=[self labelAt:NSMakeRect(98,y,318,34) text:@"" align:NSLeftTextAlignment bold:NO];
    [[messageLabel cell] setWraps:YES];
    [messageLabel setFont:LMFont(11.5,NO)];
    [content addSubview:messageLabel];
    if ([[event event] rrule]) [messageLabel setStringValue:@"This occurrence only. The rest of the series stays unchanged."];
    if (readOnly) [messageLabel setStringValue:[event restricted]?@"This event is restricted by its owner and can’t be changed here.":@"This calendar is read only."];

    editorProgress=[[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(98,y+34,LMSizeLoading,LMSizeLoading)] autorelease];
    [editorProgress setHidden:YES];
    [content addSubview:editorProgress];

    LMPalette pal=LMPaletteCurrent();
    CGFloat by=height-46;
    cancelButton=[[[LMBarButton alloc] initWithFrame:NSMakeRect(238,by,86,LMSizeControl)] autorelease];
    [cancelButton setOutlined:YES];
    NSString *cancelVerb=readOnly?@"Close":@"Cancel";
    [cancelButton configure:cancelVerb label:cancelVerb selected:NO palette:pal];
    [cancelButton setKeyEquivalent:@"\033"];
    [cancelButton setTarget:self]; [cancelButton setAction:@selector(cancel:)];
    [content addSubview:cancelButton];

    saveButton=[[[LMBarButton alloc] initWithFrame:NSMakeRect(332,by,88,LMSizeControl)] autorelease];
    [saveButton setPrimary:YES];
    [saveButton setFont:LMFont(LMTypeActionSize,YES)];
    [saveButton configure:@"Save" label:@"Save" selected:NO palette:pal];
    [saveButton setKeyEquivalent:@"\r"];
    [saveButton setTarget:self]; [saveButton setAction:@selector(save:)];
    [saveButton setEnabled:!readOnly];
    if (readOnly) [saveButton setHidden:YES];
    [content addSubview:saveButton];

    if (event && !readOnly && ([event isOnline] || ![[event event] rrule])) {
        deleteButton=[[[LMBarButton alloc] initWithFrame:NSMakeRect(16,by,96,LMSizeControl)] autorelease];
        [deleteButton setOutlined:YES];
        [deleteButton setIcon:LMIconTrash];
        [deleteButton configure:@"Delete" label:@"Delete" selected:NO palette:pal];
        [deleteButton setTarget:self]; [deleteButton setAction:@selector(remove:)];
        [content addSubview:deleteButton];
    }

    [self seedControls];
    if (!readOnly) {
        locationController=[[AgendaLocationController alloc] initWithWindow:window field:locationField surface:owner owner:self];
        ((AgendaEditorWindow *)window)->locationController=locationController;
        content->locationController=locationController;
    }
    initialFormState=[[self formValuesSnapshot] retain];
    if (draft && !readOnly) [self applyDraft:draft];
    [locationController resetAcceptedToCurrent];
    [self applyTheme];
    NSNotificationCenter *nc=[NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:@"GSThemeDidActivateNotification" object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (window) ((AgendaEditorWindow *)window)->locationController=nil;
    [locationController invalidate]; [locationController release]; locationController=nil;
    [draftTimer invalidate]; [draftTimer release]; draftTimer=nil;
#ifdef CALENDAR_DELIVERY_FIXTURE
    [savedInvitation release]; [remainingGuests release]; [guestResults release];
#endif
    [draftKey release]; [draftNotes release]; [pendingFocusField release]; [initialFormState release];
    [source release]; [baseAccount release]; [baseLocal release];
    [item release]; [targets release]; [seedDay release]; [window release]; [labels release]; [chrome release]; [lastStart release];
    [super dealloc];
}

- (NSString *)draftKey { return draftKey; }
- (NSWindow *)window { return window; }
- (BOOL)isReadOnly { return readOnly; }
- (BOOL)isSaving { return saving; }
- (BOOL)isNewEvent { return item==nil; }

- (NSString *)selectedCalendarKey {
    if (item) return [item calendarKey]?:@"";
    NSInteger idx=[calendarPop indexOfSelectedItem];
    if (idx>=0 && (NSUInteger)idx<[targets count])
        return ((AgendaCalendar *)[targets objectAtIndex:(NSUInteger)idx])->key?:@"";
    return @"";
}

- (NSDictionary *)formValuesSnapshot {
    NSString *sf=(![startFold isHidden] && [startFold indexOfSelectedItem]>0)?([startFold titleOfSelectedItem]?:@""):@"";
    NSString *ef=(![endFold isHidden] && [endFold indexOfSelectedItem]>0)?([endFold titleOfSelectedItem]?:@""):@"";
    return [NSDictionary dictionaryWithObjectsAndKeys:
        liveFieldString(titleField),@"title",
        liveFieldString(locationField),@"location",
        [self selectedCalendarKey],@"calendarKey",
        [NSNumber numberWithBool:[allDayButton state]==NSOnState],@"allDay",
        [zonePop titleOfSelectedItem]?:[[NSTimeZone localTimeZone] name],@"zone",
        liveFieldString(startDayField),@"startDay",
        liveFieldString(endDayField),@"endDay",
        [NSNumber numberWithInteger:clockHour(startHour,startPeriod)%12?:12],@"startHour",
        [NSNumber numberWithInteger:[[startMinute selectedItem] tag]],@"startMinute",
        [NSNumber numberWithInteger:clockHour(startHour,startPeriod)>=12],@"startPeriod",
        [NSNumber numberWithInteger:clockHour(endHour,endPeriod)%12?:12],@"endHour",
        [NSNumber numberWithInteger:[[endMinute selectedItem] tag]],@"endMinute",
        [NSNumber numberWithInteger:clockHour(endHour,endPeriod)>=12],@"endPeriod",
        sf,@"startFold",
        ef,@"endFold",nil];
}

- (BOOL)isDirty {
    if (readOnly || !initialFormState) return NO;
    return ![[self formValuesSnapshot] isEqual:initialFormState];
}

- (void)captureFocusedField:(NSString **)outField selection:(NSRange *)outRange {
    NSResponder *fr=[window firstResponder];
    NSString *name=@"";
    NSRange range=NSMakeRange(0,0);
    NSTextField *textFields[]={titleField,locationField,startDayField,endDayField};
    NSString *textNames[]={@"title",@"location",@"startDay",@"endDay"};
    for (int i=0;i<4;i++) {
        NSText *ed=[textFields[i] currentEditor];
        if (fr==textFields[i] || (ed && fr==ed)) {
            name=textNames[i];
            if (ed) range=[ed selectedRange];
            break;
        }
    }
    if (![name length]) {
        id controls[]={calendarPop,allDayButton,zonePop,startHour,startMinute,startPeriod,
            endHour,endMinute,endPeriod,startFold,endFold};
        NSString *controlNames[]={@"calendar",@"allDay",@"zone",@"startHour",@"startMinute",@"startPeriod",
            @"endHour",@"endMinute",@"endPeriod",@"startFold",@"endFold"};
        for (int i=0;i<11;i++) {
            if (fr==controls[i]) { name=controlNames[i]; break; }
        }
    }
    if (outField) *outField=name;
    if (outRange) *outRange=range;
}

- (NSDictionary *)draftRecord {
    if (readOnly) return nil;
    NSMutableDictionary *rec=[NSMutableDictionary dictionaryWithDictionary:[self formValuesSnapshot]];
    NSString *focus=@"";
    NSRange sel=NSMakeRange(0,0);
    [self captureFocusedField:&focus selection:&sel];
    [rec setObject:draftKey?:@"" forKey:@"draftKey"];
    [rec setObject:[NSDate date] forKey:@"updated"];
    [rec setObject:draftNotes?:@"" forKey:@"notes"];
    [rec setObject:focus forKey:@"focusedField"];
    [rec setObject:[NSNumber numberWithUnsignedInteger:sel.location] forKey:@"selectionLocation"];
    [rec setObject:[NSNumber numberWithUnsignedInteger:sel.length] forKey:@"selectionLength"];
    [rec setObject:[NSNumber numberWithInteger:item && ![item isOnline]?eventReminderMinutes(item):-1] forKey:@"alarmMinutes"];
    if (!item) {
        [rec setObject:@"new" forKey:@"kind"];
        [rec setObject:@"" forKey:@"recurrence"];
        [rec setObject:seedDay?isoDay(seedDay):@"" forKey:@"seedDay"];
        [rec setObject:[NSNumber numberWithInteger:seedMinute] forKey:@"seedMinute"];
    } else if ([item isOnline]) {
        [rec setObject:@"online" forKey:@"kind"];
        [rec setObject:@"" forKey:@"recurrence"];
        [rec setObject:[item calendarKey]?:@"" forKey:@"calendarKey"];
        [rec setObject:[item accountName]?:@"" forKey:@"account"];
        NSString *eventId=[[item row] objectForKey:@"id"];
        NSString *eventVer=[[item row] objectForKey:@"version"];
        [rec setObject:[eventId isKindOfClass:[NSString class]]?eventId:@"" forKey:@"eventId"];
        [rec setObject:[eventVer isKindOfClass:[NSString class]]?eventVer:@"" forKey:@"eventVersion"];
        [rec setObject:[item start]?isoDay([item start]):@"" forKey:@"eventDay"];
    } else if ([[item event] rrule]) {
        [rec setObject:@"occurrence" forKey:@"kind"];
        [rec setObject:@"occurrence" forKey:@"recurrence"];
        [rec setObject:[[[item event] store] description]?:@"" forKey:@"store"];
        [rec setObject:[[item event] UID]?:@"" forKey:@"uid"];
        [rec setObject:[item start]?isoDay([item start]):@"" forKey:@"occurrenceDay"];
    } else {
        [rec setObject:@"local" forKey:@"kind"];
        [rec setObject:@"" forKey:@"recurrence"];
        [rec setObject:[[[item event] store] description]?:@"" forKey:@"store"];
        [rec setObject:[[item event] UID]?:@"" forKey:@"uid"];
    }
    return rec;
}

- (void)applyDraft:(NSDictionary *)draft {
    syncing=YES;
    if (!item) {
        NSString *calKey=[draft objectForKey:@"calendarKey"];
        BOOL matched=NO;
        for (NSUInteger i=0;i<[targets count] && !matched;i++) {
            if (![((AgendaCalendar *)[targets objectAtIndex:i])->key isEqual:calKey]) continue;
            [calendarPop selectItemAtIndex:i];
            matched=YES;
        }
        NSString *notice=[draft objectForKey:@"notice"];
        if (!matched && [targets count]) {
            // Never pick another calendar for the person.
            [calendarPop addItemWithTitle:@"Choose a calendar"];
            [calendarPop selectItemAtIndex:[targets count]];
            if (!notice) notice=@"Original calendar unavailable. Choose a calendar before saving.";
        }
        if (notice) [messageLabel setStringValue:notice];
    }
    [titleField setStringValue:[draft objectForKey:@"title"]?:@""];
    [locationField setStringValue:[draft objectForKey:@"location"]?:@""];
    [allDayButton setState:[[draft objectForKey:@"allDay"] boolValue]?NSOnState:NSOffState];
    NSString *zoneName=[draft objectForKey:@"zone"];
    if ([zoneName length] && [zonePop indexOfItemWithTitle:zoneName]>=0)
        [zonePop selectItemWithTitle:zoneName];
    [startDayField setStringValue:[draft objectForKey:@"startDay"]?:@""];
    [endDayField setStringValue:[draft objectForKey:@"endDay"]?:@""];
    selectClockHour(startHour,startPeriod,[[draft objectForKey:@"startHour"] integerValue]%12
        +([[draft objectForKey:@"startPeriod"] integerValue]?12:0));
    [self selectMinute:[[draft objectForKey:@"startMinute"] intValue] in:startMinute];
    selectClockHour(endHour,endPeriod,[[draft objectForKey:@"endHour"] integerValue]%12
        +([[draft objectForKey:@"endPeriod"] integerValue]?12:0));
    [self selectMinute:[[draft objectForKey:@"endMinute"] intValue] in:endMinute];
    [self refreshOffsets:YES preserving:nil];
    [self refreshOffsets:NO preserving:nil];
    NSString *sf=[draft objectForKey:@"startFold"];
    if ([sf length] && ![startFold isHidden] && [startFold indexOfItemWithTitle:sf]>0)
        [startFold selectItemWithTitle:sf];
    NSString *ef=[draft objectForKey:@"endFold"];
    if ([ef length] && ![endFold isHidden] && [endFold indexOfItemWithTitle:ef]>0)
        [endFold selectItemWithTitle:ef];
    [lastStart release]; lastStart=[[self resolveStart:YES] retain];
    [pendingFocusField release];
    pendingFocusField=[[draft objectForKey:@"focusedField"] copy];
    pendingFocusRange=NSMakeRange([[draft objectForKey:@"selectionLocation"] unsignedIntegerValue],
        [[draft objectForKey:@"selectionLength"] unsignedIntegerValue]);
    syncing=NO;
    [self updateEnabled];
    CalendarLog(@"Calendar draft restored: %@",draftKey);
}

- (void)prefillURIParams:(NSDictionary *)params {
    if (readOnly || ![params count]) return;
    syncing=YES;
    NSString *t=[params objectForKey:@"title"];
    if ([t isKindOfClass:[NSString class]] && [t length]) [titleField setStringValue:t];
    NSString *loc=[params objectForKey:@"location"];
    if ([loc isKindOfClass:[NSString class]] && [loc length]) [locationField setStringValue:loc];
    NSString *nts=[params objectForKey:@"notes"];
    if ([nts isKindOfClass:[NSString class]] && [nts length]) {
        [draftNotes release]; draftNotes=[nts copy];
    }
    if ([params objectForKey:@"allDay"]) {
        [allDayButton setState:[[params objectForKey:@"allDay"] boolValue]?NSOnState:NSOffState];
    }
    NSNumber *durNum=[params objectForKey:@"duration"];
    if (durNum && [allDayButton state]!=NSOnState) {
        NSDate *st=[self resolveStart:YES];
        if (st) {
            NSDate *en=[st dateByAddingTimeInterval:[durNum integerValue]*60.0];
            NSCalendarDate *endCal=[en dateWithCalendarFormat:nil timeZone:[NSTimeZone localTimeZone]];
            [endDayField setStringValue:LMFormatCivilDay(endCal)];
            [self setTimeOf:endCal hour:endHour minute:endMinute period:endPeriod];
        }
    }
    [self refreshOffsets:YES preserving:nil];
    [self refreshOffsets:NO preserving:nil];
    syncing=NO;
    [self updateEnabled];
    [self markDraftDirty];
}

- (void)restoreInitialFocus {
    id target=titleField;
    BOOL isText=YES;
    if ([pendingFocusField isEqual:@"location"]) target=locationField;
    else if ([pendingFocusField isEqual:@"startDay"]) target=startDayField;
    else if ([pendingFocusField isEqual:@"endDay"]) target=endDayField;
    else if ([pendingFocusField isEqual:@"calendar"] && [calendarPop isEnabled]) { target=calendarPop; isText=NO; }
    else if ([pendingFocusField isEqual:@"allDay"] && [allDayButton isEnabled]) { target=allDayButton; isText=NO; }
    else if ([pendingFocusField isEqual:@"zone"] && ![zonePop isHidden] && [zonePop isEnabled]) { target=zonePop; isText=NO; }
    else if ([pendingFocusField isEqual:@"startHour"] && ![startHour isHidden] && [startHour isEnabled]) { target=startHour; isText=NO; }
    else if ([pendingFocusField isEqual:@"startMinute"] && ![startMinute isHidden] && [startMinute isEnabled]) { target=startMinute; isText=NO; }
    else if ([pendingFocusField isEqual:@"startPeriod"] && ![startPeriod isHidden] && [startPeriod isEnabled]) { target=startPeriod; isText=NO; }
    else if ([pendingFocusField isEqual:@"endHour"] && ![endHour isHidden] && [endHour isEnabled]) { target=endHour; isText=NO; }
    else if ([pendingFocusField isEqual:@"endMinute"] && ![endMinute isHidden] && [endMinute isEnabled]) { target=endMinute; isText=NO; }
    else if ([pendingFocusField isEqual:@"endPeriod"] && ![endPeriod isHidden] && [endPeriod isEnabled]) { target=endPeriod; isText=NO; }
    else if ([pendingFocusField isEqual:@"startFold"] && ![startFold isHidden] && [startFold isEnabled]) { target=startFold; isText=NO; }
    else if ([pendingFocusField isEqual:@"endFold"] && ![endFold isHidden] && [endFold isEnabled]) { target=endFold; isText=NO; }
    [window makeFirstResponder:target];
    if (isText && [pendingFocusField length]) {
        NSText *ed=[target currentEditor];
        if (ed) {
            NSUInteger len=[[ed string] length];
            NSUInteger loc=MIN(pendingFocusRange.location,len);
            NSUInteger slen=MIN(pendingFocusRange.length,len-loc);
            [ed setSelectedRange:NSMakeRange(loc,slen)];
        }
    }
}

- (void)checkpointDraftTick:(NSTimer *)timer {
    [draftTimer invalidate]; [draftTimer release]; draftTimer=nil;
    if (!window || saving || discardingDraft || readOnly) return;
    if ([self isDirty]) [surface saveDraftFromEditor:self synchronous:NO];
    else if ([surface hasSavedDraftForKey:draftKey]) [surface clearDraftForKey:draftKey];
}

- (void)markDraftDirty {
    if (syncing || readOnly || saving || discardingDraft || !window) return;
    if (!draftTimer) {
        draftTimer=[[NSTimer scheduledTimerWithTimeInterval:LMTimeCheckpoint/1000.0
            target:self selector:@selector(checkpointDraftTick:) userInfo:nil repeats:NO] retain];
    }
}

- (void)seedControls {
    NSCalendarDate *start, *end;
    BOOL allDay=NO;
    if (item) {
        allDay=[item allDay];
        start=[item start];
        if (allDay) {
            end=shift(midnight(start),0,MAX(1,[item durationMinutes]/1440)-1);
        } else {
            int dur=MAX(1,[item durationMinutes]);
            NSDictionary *context=[[NSUserDefaults standardUserDefaults] dictionaryForKey:[@"LumenCalendarZone." stringByAppendingString:[item itemKey]]];
            if ([[context objectForKey:@"wall"] isEqual:format(start,@"%Y-%m-%d %H:%M")]) {
                NSString *name=[context objectForKey:@"zone"];
                if ([zonePop indexOfItemWithTitle:name]>=0) [zonePop selectItemWithTitle:name];
                if ([item event]) start=calDate([[context objectForKey:@"instant"] doubleValue]);
            }
            start=LMInZone(start,[self zone]);
            end=LMInZone([start addTimeInterval:dur*60],[self zone]);
        }
    } else {
        NSInteger minute;
        if (seedMinute>=0) {
            minute=MIN(23*60+55,seedMinute);
        } else {
            minute=getenv("LUMEN_CALENDAR_TEST_DATE")?10*60:(NSInteger)([[NSCalendarDate calendarDate] hourOfDay]*60+60);
            if (minute>=23*60) minute=23*60;
            minute=(minute/30)*30;
        }
        start=atDate(seedDay,[seedDay dayOfMonth],(int)(minute/60),(int)(minute%60));
        end=[start dateByAddingYears:0 months:0 days:0 hours:1 minutes:0 seconds:0];
    }
    syncing=YES;
    [allDayButton setState:allDay?NSOnState:NSOffState];
    [startDayField setStringValue:LMFormatCivilDay(start)];
    [endDayField setStringValue:LMFormatCivilDay(end)];
    [self setTimeOf:start hour:startHour minute:startMinute period:startPeriod];
    [self setTimeOf:end hour:endHour minute:endMinute period:endPeriod];
    [self refreshOffsets:YES preserving:item?start:nil];
    [self refreshOffsets:NO preserving:item?end:nil];
    syncing=NO;
    lastStart=[start retain];
    [self updateEnabled];
}

- (void)updateEnabled {
    BOOL allDay=[allDayButton state]==NSOnState;
    BOOL timed=!allDay && !readOnly && !saving;
    [zonePop setEnabled:timed]; [zonePop setHidden:allDay];
    for (NSButton *button in chrome) [button setEnabled:!readOnly && !saving];
    [calendarPop setEnabled:!item && !saving];
    [startFold setEnabled:timed]; [endFold setEnabled:timed];
    for (NSTextField *label in labels) if ([[label stringValue] isEqual:@"Time zone"] || [[label stringValue] isEqual:@":"]) [label setHidden:allDay];
    for (NSPopUpButton *pop in [NSArray arrayWithObjects:startHour,startMinute,startPeriod,endHour,endMinute,endPeriod,nil]) {
        [pop setEnabled:timed];
        // A clock of 24 hours has no AM or PM to choose.
        [pop setHidden:allDay || ((pop==startPeriod || pop==endPeriod) && clockHoursFull(startHour))];
    }
    [self applyTheme];
}

- (void)applyTheme {
    LMPalette pal=LMPaletteCurrent();
    NSColor *bg=LMColorSurfaceBg(), *fg=LMColorInk(), *dim=LMColorMuted();
    [window setBackgroundColor:LMColorWindowBg()];
    for (NSTextField *label in labels) { [label setTextColor:dim]; [label setNeedsDisplay:YES]; }
    [detailLabel setTextColor:fg];
    for (NSTextField *field in [NSArray arrayWithObjects:titleField,locationField,startDayField,endDayField,nil]) {
        themeAppointmentField(field,bg,fg);
    }
    for (NSView *btn in chrome) {
        if ([btn isKindOfClass:[LMBarButton class]])
            [(LMBarButton *)btn configure:[(LMBarButton *)btn command]?:@"…" label:[((LMBarButton *)btn) title] selected:NO palette:pal];
    }
    if (cancelButton) [cancelButton configure:[cancelButton title] label:[cancelButton title] selected:NO palette:pal];
    if (saveButton) [saveButton configure:[saveButton title] label:[saveButton title] selected:NO palette:pal];
    if (deleteButton) [deleteButton configure:@"Delete" label:[deleteButton title] selected:NO palette:pal];
    for (NSPopUpButton *pop in [NSArray arrayWithObjects:zonePop,calendarPop,startHour,startMinute,startPeriod,endHour,endMinute,endPeriod,nil])
        refreshPopUpChevron(pop);
    refreshSwitchButton(allDayButton,@"All day");
    [locationController applyTheme];
    [[window contentView] setNeedsDisplay:YES];
}

- (void)appearanceChanged:(NSNotification *)note {
    LMAppearanceRefresh();
    [self applyTheme];
}

- (void)show {
    [[LMLifetime shared] openWindow:window];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [self restoreInitialFocus];
    CalendarLog(@"Calendar editor time: %@ %@",isoMoment(lastStart),[[self zone] name]);
    CalendarLog(@"Calendar editor opened: %@",item?[item summary]:@"new event");
}

- (void)bringToFront { [window makeKeyAndOrderFront:nil]; }

- (void)close {
    // A real close tears down the shared field editor's undo session.
    // Merely hiding the window leaves that session pointing at a dead view.
    if (window) [window close];
}

- (void)closePreservingDraft {
    [draftTimer invalidate]; [draftTimer release]; draftTimer=nil;
    [self close];
}

- (void)windowWillClose:(NSNotification *)note {
    if ([note object]!=window) return;
    NSWindow *closing=window;
    window=nil;
    ((AgendaEditorWindow *)closing)->locationController=nil;
    if ([[closing contentView] isKindOfClass:[AgendaEditorView class]])
        ((AgendaEditorView *)[closing contentView])->locationController=nil;
    [locationController invalidate];
    [draftTimer invalidate]; [draftTimer release]; draftTimer=nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [closing setDelegate:nil];
    [titleField setDelegate:nil]; [locationField setDelegate:nil];
    [startDayField setDelegate:nil]; [endDayField setDelegate:nil];
    [closing makeFirstResponder:nil];
    [closing endEditingFor:nil];
    [[LMLifetime shared] retireWindow:closing];
    [closing autorelease];
    AgendaSurface *owner=surface;
    surface=nil;
    [owner editorClosed:self];
}

- (void)windowDidResignKey:(NSNotification *)note {
    if ([note object]!=window || readOnly || saving || discardingDraft) return;
    [draftTimer invalidate]; [draftTimer release]; draftTimer=nil;
    if ([self isDirty]) [surface saveDraftFromEditor:self synchronous:YES];
}

- (BOOL)lumenPrepareSessionExit {
    if (saving || [LMReview activeIn:window]) return NO;
    if (readOnly) return YES;
    [draftTimer invalidate]; [draftTimer release]; draftTimer=nil;
    if ([self isDirty]) return [surface saveDraftFromEditor:self synchronous:YES];
    [surface clearDraftForKey:draftKey];
    return YES;
}

- (BOOL)lumenValidateSessionExit {
    return !saving && ![LMReview activeIn:window];
}

- (void)presentCheckpointFailureTerminating:(BOOL)terminate {
    if (!window || [LMReview activeIn:window]) return;
    checkpointFailTerminates=terminate;
    CalendarLog(@"Calendar draft save failed: %@",draftKey);
    LMReview *sheet=[LMReview presentCheckpointFailureIn:window header:0
        explanation:@"Calendar couldn’t save this appointment draft. Cancel to keep editing, or close without saving."
        target:self action:@selector(checkpointFailureDecision:)];
    if (sheet) [sheet setTextScale:1 touch:NO rightToLeft:LMViewIsRTL([window contentView])];
    else checkpointFailTerminates=NO;
}

- (void)checkpointFailureDecision:(LMReview *)sheet {
    BOOL terminate=checkpointFailTerminates;
    checkpointFailTerminates=NO;
    if (![sheet confirmed]) return;
    discardingDraft=YES;
    if (terminate) {
        [surface forceDiscardRecoveryAndTerminate];
        return;
    }
    [self close];
}

- (BOOL)windowShouldClose:(id)sender {
    if ([LMReview cancelActiveIn:window]) return NO;
    if (saving) return NO;
    if (readOnly || discardingDraft) return YES;
    [draftTimer invalidate]; [draftTimer release]; draftTimer=nil;
    if ([self isDirty]) {
        if (![surface saveDraftFromEditor:self synchronous:YES]) {
            [self presentCheckpointFailureTerminating:NO];
            return NO;
        }
        return YES;
    }
    [surface clearDraftForKey:draftKey];
    return YES;
}

- (void)cancel:(id)sender {
    if ([LMReview activeIn:window]) return;
    if (saving) return;
    [locationController dismiss];
    discardingDraft=YES;
    [draftTimer invalidate]; [draftTimer release]; draftTimer=nil;
    if (!readOnly && ([self isDirty] || [surface hasSavedDraftForKey:draftKey])) {
        [surface clearDraftForKey:draftKey];
        CalendarLog(@"Calendar draft discarded: %@",draftKey);
    }
    [self close];
}

- (void)calendarChanged:(id)sender { [self markDraftDirty]; }

- (void)allDayChanged:(id)sender {
    [self zoneChanged:sender];
    [self updateEnabled];
    [self markDraftDirty];
}

// Moving the start keeps the duration, as in most calendars.
- (void)startChanged:(id)sender {
    if (syncing) return;
    BOOL allDay=[allDayButton state]==NSOnState;
    if (sender!=startFold) [self refreshOffsets:YES preserving:nil];
    NSCalendarDate *start=[self resolveStart:YES];
    NSCalendarDate *end=[self resolveStart:NO];
    if (!start || !end || !lastStart) return;
    NSTimeInterval delta=[start timeIntervalSinceDate:lastStart];
    NSCalendarDate *moved=allDay?shift(end,0,[start dayOfCommonEra]-[lastStart dayOfCommonEra]):
        LMInZone([end addTimeInterval:delta],[self zone]);
    [lastStart release]; lastStart=[start retain];
    syncing=YES;
    [endDayField setStringValue:LMFormatCivilDay(moved)];
    [self setTimeOf:moved hour:endHour minute:endMinute period:endPeriod];
    [self refreshOffsets:NO preserving:moved];
    syncing=NO;
    [self markDraftDirty];
}

- (void)endChanged:(id)sender {
    if (sender!=endFold) [self refreshOffsets:NO preserving:nil];
    [self markDraftDirty];
}

- (NSString *)activeLocationZoneName { return [[self zone] name]; }
- (void)locationSuggestionDidApply { [self markDraftDirty]; }

- (void)controlTextDidChange:(NSNotification *)note {
    if ([note object]==locationField) [locationController textDidChange];
    else [locationController dismiss];
    [self markDraftDirty];
}

- (void)controlTextDidEndEditing:(NSNotification *)note {
    if ([note object]==startDayField) [self startChanged:nil];
    if ([note object]==endDayField) [self endChanged:nil];
    if ([note object]==locationField) {
        NSInteger mov=[[[note userInfo] objectForKey:@"NSTextMovement"] integerValue];
        [locationController textDidEndEditingWithMovement:mov];
    }
    [self markDraftDirty];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)commandSelector {
    if (control==locationField && locationController) {
        if ([locationController handleCommandSelector:commandSelector textView:textView]) return YES;
    }
    return NO;
}

- (void)setBusy:(BOOL)busy message:(NSString *)text failed:(BOOL)failed {
    saving=busy;
    if (failed) CalendarLog(@"Calendar editor error: %@",text);
    [cancelButton setEnabled:!busy];
    [saveButton setEnabled:!busy && !readOnly];
    [deleteButton setEnabled:!busy];
    [titleField setEditable:!busy && !readOnly];
    [locationField setEditable:!busy && !readOnly];
    [startDayField setEditable:!busy && !readOnly];
    [endDayField setEditable:!busy && !readOnly];
    [allDayButton setEnabled:!busy && !readOnly];
    [messageLabel setStringValue:text?:@""];
    [messageLabel setTextColor:failed?LMRawColor(LMPaletteCurrent().critical):LMColorMuted()];
    if (busy && !readOnly) {
        [editorProgress setLabel:text?:@"Saving"];
        [editorProgress setWorkingDelayed:YES];
    } else {
        [editorProgress setWorkingDelayed:NO];
    }
    [self updateEnabled];
}

- (NSString *)gather:(NSString **)title start:(NSCalendarDate **)start end:(NSCalendarDate **)end allDay:(BOOL *)allDay {
    *allDay=[allDayButton state]==NSOnState;
    *title=[[titleField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![*title length]) { [window makeFirstResponder:titleField]; return @"Enter a title for the event."; }
    if ([*title length]>512 || [[locationField stringValue] length]>512) return @"The title and location can be 512 characters at most.";
    *start=[self resolveStart:YES];
    *end=[self resolveStart:NO];
    if (!*start) return [self timeProblem:YES];
    if (!*end) return [self timeProblem:NO];
    if (*allDay) {
        if ([*end compare:*start]==NSOrderedAscending) return @"The last day can’t be before the first day.";
        *end=shift(*end,0,1);
    } else if ([*end compare:*start]!=NSOrderedDescending) return @"The event must end after it starts.";
    return nil;
}

- (void)rememberZone:(NSCalendarDate *)start forItem:(AgendaItem *)event {
    if (!event || !start) return;
    NSString *key=[@"LumenCalendarZone." stringByAppendingString:[event itemKey]];
    NSUserDefaults *defaults=[NSUserDefaults standardUserDefaults];
    if ([allDayButton state]==NSOnState) [defaults removeObjectForKey:key];
    else [defaults setObject:[NSDictionary dictionaryWithObjectsAndKeys:[[self zone] name],@"zone",
        format(calDate([start timeIntervalSince1970]),@"%Y-%m-%d %H:%M"),@"wall",
        [NSNumber numberWithDouble:[start timeIntervalSince1970]],@"instant",nil] forKey:key];
    [defaults synchronize];
}

- (void)save:(id)sender {
    CalendarLog(@"Calendar editor submitted");
    if (readOnly) { [self close]; return; }
    if (saving) return;
    [locationController dismiss];
    NSString *title; NSCalendarDate *start, *end; BOOL allDay;
    NSString *problem=[self gather:&title start:&start end:&end allDay:&allDay];
    if (problem) { CalendarLog(@"Calendar validation: %@",problem); [self setBusy:NO message:problem failed:YES]; return; }
    NSString *location=[[locationField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!item && ![[self selectedCalendarKey] length]) { [self setBusy:NO message:@"Choose a calendar to save this event in." failed:YES]; return; }
    AgendaCalendar *target=item?source:[targets objectAtIndex:[calendarPop indexOfSelectedItem]];
    if (![target writable] || (target->online && (![[[surface accounts] calendars] containsObject:target] ||
        (item && ![baseAccount isEqual:target->account])))) {
        [self setBusy:NO message:@"This calendar changed. Keep these edits and check the account." failed:YES]; return;
    }
    if (!item) {
        [[NSUserDefaults standardUserDefaults] setObject:target->key forKey:@"LumenCalendarLastWritable"];
    }
    int minutes=allDay?1440*([end dayOfCommonEra]-[start dayOfCommonEra]):(int)MAX(1,llround([end timeIntervalSinceDate:start]/60.0));
    if (item && [item isOnline] && [title isEqual:[item summary]] && [location isEqual:[item location]] && allDay==[item allDay]
        && [start isEqual:[item start]] && minutes==[item durationMinutes]) {
        discardingDraft=YES;
        [surface clearDraftForKey:draftKey];
        [self close]; return;
    }
    if (!target->online) {
        if (allDay && minutes!=1440) {
            [self setBusy:NO message:@"Local all-day events cover one date. Choose the same last date." failed:YES]; return;
        }
        NSCalendarDate *local=allDay?start:calDate([start timeIntervalSince1970]);
        if (item) {
            id ev=[item event];
            BOOL detach=[ev rrule]!=nil;
            NSString *exceptionID=detach?occurrenceUID(ev,[item start]):nil;
            if ([target->store elementWithUID:[ev UID]]!=ev || ![eventArchive(ev) isEqual:baseLocal] ||
                (detach && [target->store elementWithUID:exceptionID])) {
                [self setBusy:NO message:@"The event changed or repeats. Your draft is still here." failed:YES]; return;
            }
            id original=detach?nil:ev;
            ev=unarchiveEvent(baseLocal);
            if (!ev) { [self setBusy:NO message:@"Couldn’t copy this event." failed:YES]; return; }
            if (detach) {
                [ev setUID:exceptionID]; [ev setRRule:nil];
                // Absolute alarms belong to the parent, never duplicate them.
                NSMutableArray *relative=[NSMutableArray array];
                for (id alarm in [ev alarms]) if (![alarm isAbsoluteTrigger]) [relative addObject:alarm];
                [ev setAlarms:relative];
            }
            [ev setSummary:title]; [ev setLocation:location]; [ev setStartDate:agendaDate(local,!allDay)];
            [ev setAllDay:allDay]; [(LMCalEvent *)ev setDuration:minutes];
            if (![surface replaceLocal:original with:ev inStore:target->store]) {
                [self setBusy:NO message:@"Couldn’t save. Check storage and retry this draft." failed:YES]; return;
            }
            [surface recordChange:ev previous:detach?nil:baseLocal name:detach?@"Edit Occurrence":@"Edit Event"];
            [surface selectDay:midnight(local) event:[AgendaItem localEvent:ev]];
        } else if (![surface createLocalEventIn:target title:title start:local minutes:minutes allDay:allDay location:location]) {
            [self setBusy:NO message:@"The calendar could not store this event." failed:YES]; return;
        }
        [self rememberZone:start forItem:[surface selectedEvent]];
        discardingDraft=YES;
        [surface clearDraftForKey:draftKey];
        [self close]; return;
    }
    NSArray *values=[NSArray arrayWithObjects:title,allDay?isoDay(start):isoMoment(start),allDay?isoDay(end):isoMoment(end),location,nil];
    [self setBusy:YES message:@"Saving…" failed:NO];
    [[surface accounts] writeCalendar:target action:item?@"edit":@"create" item:item values:values target:self selector:@selector(writeFinished:)];
}

- (void)confirmLocalEditorDelete:(LMReview *)sheet {
    if (![sheet confirmed] || !item || [item isOnline] || !surface) return;
    id ev=[item event];
    if (!source || !source->store || [source->store elementWithUID:[ev UID]]!=ev ||
        ![eventArchive(ev) isEqual:baseLocal]) {
        [self setBusy:NO message:@"The event changed before confirmation. Nothing was deleted." failed:YES];
        return;
    }
    AgendaSurface *owner=surface;
    discardingDraft=YES;
    [owner clearDraftForKey:draftKey];
    [owner selectDay:midnight([item start]) event:item];
    [self close];
    [owner deleteSelectedEvent:self];
}

- (void)remove:(id)sender {
    if (saving || !item || readOnly || [LMReview activeIn:window]) return;
    [locationController dismiss];
    if (![item isOnline]) {
        NSString *heading=[NSString stringWithFormat:@"Move “%@” to Trash?",[item summary]?:@"Event"];
        LMReview *sheet=[LMReview presentIn:window header:0 title:heading
            explanation:@"You can undo this deletion or restore the event from View → Trash for 30 days."
            confirm:@"Move to Trash" target:self action:@selector(confirmLocalEditorDelete:)];
        // Trash keeps the event for 30 days.
        [sheet setConstructive:YES];
        [sheet setTextScale:1 touch:NO rightToLeft:LMViewIsRTL([window contentView])];
        return;
    }
    if ([[surface accounts] deletePending]) return;
    deleting=YES;
    [self setBusy:YES message:@"Waiting for confirmation…" failed:NO];
    [[surface accounts] writeCalendar:[item calendar] action:@"delete" item:item values:nil target:self selector:@selector(writeFinished:)];
}

#ifdef CALENDAR_DELIVERY_FIXTURE
#include "DeliveryFixture.inc"
#endif

- (void)writeFinished:(NSDictionary *)reply {
    AgendaSurface *owner=surface;
    NSString *failure=[reply objectForKey:@"error"];
    if (failure) {
        deleting=NO;
        if (reviewCancelled(reply)) {
            if (window) [self setBusy:NO message:nil failed:NO];
            return;
        }
        if (!window) { [owner showToast:failure error:YES]; return; }
        [self setBusy:NO message:failure failed:YES];
        return;
    }
    NSString *status=[reply objectForKey:@"status"];
    if (item && !deleting) [self rememberZone:[self resolveStart:YES] forItem:item];
    discardingDraft=YES;
    [owner clearDraftForKey:draftKey];
#ifdef CALENDAR_DELIVERY_FIXTURE
    if ([self offerFixtureUpdate:reply]) return;
#endif
    [self close];
    [owner showToast:[status isKindOfClass:[NSString class]]&&[status length]?status:@"Change sent to the calendar." error:NO];
}
@end

@interface LumenCalendarAppDelegate : NSObject {
    NSWindow *mainWindow;
    AgendaSurface *surface;
}
@end

@implementation LumenCalendarAppDelegate
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [mainWindow release];
    [super dealloc];
}

- (void)buildMenuBarForSurface:(AgendaSurface *)owner {
    NSMenu *main=[[[NSMenu alloc] initWithTitle:@"Calendar"] autorelease];

    NSMenuItem *appItem=(id)[main addItemWithTitle:@"Calendar" action:NULL keyEquivalent:@""];
    NSMenu *appMenu=[[[NSMenu alloc] initWithTitle:@"Calendar"] autorelease];
    [appItem setSubmenu:appMenu];
    [[appMenu addItemWithTitle:@"About Calendar" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""] setTarget:NSApp];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [[appMenu addItemWithTitle:@"Quit Calendar" action:@selector(terminate:) keyEquivalent:@"q"] setTarget:NSApp];

    NSMenuItem *fileItem=(id)[main addItemWithTitle:@"File" action:NULL keyEquivalent:@""];
    NSMenu *fileMenu=[[[NSMenu alloc] initWithTitle:@"File"] autorelease];
    [fileItem setSubmenu:fileMenu];
    [[fileMenu addItemWithTitle:@"New Event…" action:@selector(newEvent:) keyEquivalent:@""] setTarget:owner];
    [[fileMenu addItemWithTitle:@"New Local Appointment with Notes or Repeat…" action:@selector(advancedNew:) keyEquivalent:@""] setTarget:owner];
    [[fileMenu addItemWithTitle:@"Refresh" action:@selector(menuRefresh:) keyEquivalent:@""] setTarget:owner];
    [[fileMenu addItemWithTitle:@"Keep on Desktop" action:@selector(keepOnDesktop:) keyEquivalent:@""] setTarget:owner];
    [fileMenu addItem:[NSMenuItem separatorItem]];
    [[fileMenu addItemWithTitle:@"Print…" action:@selector(printCalendar:) keyEquivalent:@"p"] setTarget:owner];
    [fileMenu addItem:[NSMenuItem separatorItem]];
    [fileMenu addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];

    NSMenuItem *editItem=(id)[main addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""];
    NSMenu *editMenu=[[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [editItem setSubmenu:editMenu];
    [[editMenu addItemWithTitle:@"Undo Calendar Change" action:@selector(undoEvent:) keyEquivalent:@"z"] setTarget:owner];
    [[editMenu addItemWithTitle:@"Redo Calendar Change" action:@selector(redoEvent:) keyEquivalent:@"Z"] setTarget:owner];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];

    NSMenuItem *viewItem=(id)[main addItemWithTitle:@"View" action:NULL keyEquivalent:@""];
    NSMenu *viewMenu=[[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    [viewItem setSubmenu:viewMenu];
    [[viewMenu addItemWithTitle:@"Month" action:@selector(menuViewMonth:) keyEquivalent:@""] setTarget:owner];
    [[viewMenu addItemWithTitle:@"Week" action:@selector(menuViewWeek:) keyEquivalent:@""] setTarget:owner];
    [[viewMenu addItemWithTitle:@"Day" action:@selector(menuViewDay:) keyEquivalent:@""] setTarget:owner];
    [[viewMenu addItemWithTitle:@"Agenda" action:@selector(menuViewAgenda:) keyEquivalent:@""] setTarget:owner];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    [[viewMenu addItemWithTitle:@"Go to Today" action:@selector(menuToday:) keyEquivalent:@""] setTarget:owner];
    [[viewMenu addItemWithTitle:@"Previous Day" action:@selector(menuPrevDay:) keyEquivalent:@""] setTarget:owner];
    [[viewMenu addItemWithTitle:@"Next Day" action:@selector(menuNextDay:) keyEquivalent:@""] setTarget:owner];
    [[viewMenu addItemWithTitle:@"Previous Week" action:@selector(menuPrevWeek:) keyEquivalent:@""] setTarget:owner];
    [[viewMenu addItemWithTitle:@"Next Week" action:@selector(menuNextWeek:) keyEquivalent:@""] setTarget:owner];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *inspItem=(id)[viewMenu addItemWithTitle:@"Show Event Inspector" action:@selector(toggleInspector:) keyEquivalent:@"i"];
    [inspItem setTarget:owner];
    [owner setInspectorMenuItem:inspItem];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    [[viewMenu addItemWithTitle:@"Edit Local Notes and Repeat…" action:@selector(advancedEdit:) keyEquivalent:@""] setTarget:owner];
    [[viewMenu addItemWithTitle:@"Edit Entire Local Series…" action:@selector(editSeries:) keyEquivalent:@""] setTarget:owner];
    NSMenuItem *trashItem=(id)[viewMenu addItemWithTitle:@"Trash" action:NULL keyEquivalent:@""];
    [owner setTrashMenu:trashItem];

    NSMenuItem *eventItem=(id)[main addItemWithTitle:@"Event" action:NULL keyEquivalent:@""];
    NSMenu *eventMenu=[[[NSMenu alloc] initWithTitle:@"Event"] autorelease];
    [eventItem setSubmenu:eventMenu];
    [[eventMenu addItemWithTitle:@"New Event…" action:@selector(newEvent:) keyEquivalent:@""] setTarget:owner];
    [[eventMenu addItemWithTitle:@"Edit Event…" action:@selector(openSelected:) keyEquivalent:@""] setTarget:owner];
    [[eventMenu addItemWithTitle:@"Delete Event" action:@selector(deleteSelectedEvent:) keyEquivalent:@""] setTarget:owner];
    [eventMenu addItem:[NSMenuItem separatorItem]];
    [[eventMenu addItemWithTitle:@"Reminders…" action:@selector(toggleRemindersPopover:) keyEquivalent:@""] setTarget:owner];
    NSMenuItem *locMenuRoot=(id)[eventMenu addItemWithTitle:@"Online Location Suggestions" action:NULL keyEquivalent:@""];
    NSMenu *locMenu=[[[NSMenu alloc] initWithTitle:@"Online Location Suggestions"] autorelease];
    [locMenuRoot setSubmenu:locMenu];
    NSMenuItem *locAsk=(id)[locMenu addItemWithTitle:@"Ask First" action:@selector(menuLocationAsk:) keyEquivalent:@""];
    NSMenuItem *locAlways=(id)[locMenu addItemWithTitle:@"Always Look Up Places" action:@selector(menuLocationAlways:) keyEquivalent:@""];
    NSMenuItem *locNever=(id)[locMenu addItemWithTitle:@"Never (Local Only)" action:@selector(menuLocationNever:) keyEquivalent:@""];
    [locAsk setTarget:owner]; [locAlways setTarget:owner]; [locNever setTarget:owner];
    [owner setLocationSuggestionMenuAsk:locAsk always:locAlways never:locNever];

    NSMenuItem *winItem=(id)[main addItemWithTitle:@"Window" action:NULL keyEquivalent:@""];
    NSMenu *winMenu=[[[NSMenu alloc] initWithTitle:@"Window"] autorelease];
    [winItem setSubmenu:winMenu];
    [winMenu addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [winMenu addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];

    [NSApp setMainMenu:main];
    [NSApp setWindowsMenu:winMenu];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSUserDefaults *defaults=[NSUserDefaults standardUserDefaults];
    NSArray *argStores=[defaults arrayForKey:@"stores"];
    NSString *defaultStore=[defaults stringForKey:@"defaultStore"];
    BOOL personal=(getenv("LUMEN_PERSONAL")!=NULL);

    LMStoreManager *manager=[LMStoreManager globalManager];
    [manager configureStores:argStores defaultStore:defaultStore personal:personal];

    NSCalendarDate *today=[NSCalendarDate calendarDate];
    if (getenv("LUMEN_CALENDAR_TEST_DATE"))
        today=[NSCalendarDate dateWithYear:2026 month:12 day:14 hour:0 minute:0 second:0
          timeZone:[NSTimeZone localTimeZone]];
#ifdef CALENDAR_TEST_FIXTURES
    if (getenv("LUMEN_CALENDAR_CIVIL_DAY")) today=parseDay([NSString stringWithUTF8String:getenv("LUMEN_CALENDAR_CIVIL_DAY")]);
    if (getenv("LUMEN_CALENDAR_SERIES")) {
        id store=[manager defaultStore];
        if (![store elementWithUID:@"sample-series"]) {
            LMCalEvent *ev=[[LMCalEvent alloc] initWithStartDate:agendaDate(atDate(today,12,11,0),YES)
                duration:60 title:@"Five sessions"];
            [ev setUID:@"sample-series"];
            LMCalAlarm *alarm=[LMCalAlarm alarm];
            [alarm setRelativeTrigger:-900]; [ev addAlarm:alarm];
            [ev setRRule:[[[LMCalRecurrenceRule alloc] initWithFrequency:3 count:5] autorelease]];
            [store add:ev]; [manager synchronise]; [ev release];
        }
    }
#endif
    today=atDate(today,[today dayOfMonth],0,0);
    if (!personal) seedCalendars(manager,atDate(today,1,0,0));

    NSRect screen=[[NSScreen mainScreen] visibleFrame];
    if (NSIsEmptyRect(screen)) screen=NSMakeRect(0,0,1280,800);
    CGFloat w=MIN(1260,MAX(640,NSWidth(screen)-36));
    CGFloat h=MIN(790,MAX(480,NSHeight(screen)-105));
    mainWindow=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,w,h)
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [mainWindow setReleasedWhenClosed:NO];
    [mainWindow setTitle:@"Calendar"];
    [mainWindow setContentMinSize:NSMakeSize(LMLayoutCompactMin,360)];
    [mainWindow setResizeIncrements:NSMakeSize(1,1)];
    [mainWindow setAcceptsMouseMovedEvents:YES];
    [mainWindow setDelegate:(id)self];

    NSView *root=[mainWindow contentView];
    surface=[[[AgendaSurface alloc] initWithFrame:[root bounds] controller:self manager:manager day:today] autorelease];
    activeAgendaSurface=surface;
    [surface setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [root addSubview:surface];
    [[LMLifetime shared] openWindow:mainWindow];
    [self buildMenuBarForSurface:surface];

#ifdef CALENDAR_TEST_FIXTURES
    if (getenv("LUMEN_CALENDAR_ALARM_TEST")) [surface testReminders];
    if (getenv("LUMEN_CALENDAR_CLOCK_TEST")) [surface testClock];
    if (getenv("LUMEN_CALENDAR_SERIES")) {
        [surface testSeriesAlarm];
        for (NSInteger i=-2;i<=2;i++) {
            NSArray *events=[surface eventsOn:shift(today,0,i)];
            CalendarLog(@"Series day %ld count %lu: %@",(long)i+3,(unsigned long)[events count],[[events firstObject] summary]);
        }
    }
#endif
    [LMGoogleView install:@"calendar" title:@"Google Calendar"];
    [LMHeaderClass() attachTo:surface title:@"Calendar"];
    if (![[LMLifetime shared] handleTerminationOnMainThread])
        CalendarLog(@"Calendar could not install main-thread termination handling");
    [mainWindow setInitialFirstResponder:surface];
    [mainWindow makeFirstResponder:surface];
    [mainWindow center];
    [mainWindow makeKeyAndOrderFront:nil];
    [surface restoreSavedDrafts];
    // Tests that pin the day have no clock to follow.
    if (!getenv("LUMEN_CALENDAR_TEST_DATE")) [surface startClock];
    for (NSString *name in [manager storeEnumerator]) {
        if (![[manager storeForName:name] unreadable]) continue;
        [surface showToast:[NSString stringWithFormat:
            @"The calendar “%@” couldn’t be read, so it looks empty. Its file is kept when you add events.",name] error:YES];
        CalendarLog(@"Calendar unreadable: %@",name);
    }

    const char *openEnv=getenv("LUMEN_CALENDAR_OPEN");
    if (openEnv && openEnv[0]) {
        NSString *raw=[NSString stringWithUTF8String:openEnv];
        unsetenv("LUMEN_CALENDAR_OPEN");
        NSMutableArray *items=[NSMutableArray array];
        for (NSString *line in [raw componentsSeparatedByString:@"\n"])
            if ([line length]) [items addObject:line];
        if ([items count]) [surface lumenOpenURLs:items action:nil options:nil];
    }
    // Read the arguments themselves. User defaults would parse a UID that
    // starts with a bracket or a dash.
    NSArray *arguments=[[NSProcessInfo processInfo] arguments];
    NSString *event=nil, *date=nil;
    for (NSUInteger i=1;i+1<[arguments count];i++) {
        NSString *flag=[arguments objectAtIndex:i];
        if ([flag isEqual:@"-SelectEvent"]) event=[arguments objectAtIndex:++i];
        else if ([flag isEqual:@"-SelectDate"]) date=[arguments objectAtIndex:++i];
    }
    if ([event length]) [surface openEvent:event query:event date:date];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    return NO;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    return surface?[surface applicationShouldTerminate:sender]:NSTerminateNow;
}

- (void)applicationWillTerminate:(NSNotification *)note {
    [surface applicationWillTerminate];
}

- (BOOL)application:(NSApplication *)sender openFile:(NSString *)filename {
    return surface && filename ? [surface importICSURLs:[NSArray arrayWithObject:filename]] : NO;
}

- (BOOL)lumenPrepareSessionExit {
    return surface?[surface prepareSessionExit]:YES;
}

- (BOOL)lumenValidateSessionExit {
    return surface?[surface validateSessionExit]:YES;
}

- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    return surface?[surface lumenOpenURLs:urls action:action options:options]:NO;
}

- (BOOL)lumenActivateWithOptions:(NSDictionary *)options {
    return surface?[surface lumenActivateWithOptions:options]:NO;
}

- (NSDictionary *)lumenConsoleSelection {
    return [surface consoleNextEvent];
}

- (NSDictionary *)lumenMCPContext {
    return surface?[surface lumenMCPContext]:nil;
}

- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    return surface?[surface lumenMCPPerform:op arguments:args]:nil;
}

- (BOOL)windowShouldClose:(id)sender {
    if (sender!=mainWindow) return YES;
    if ([LMPrintSheet cancelActiveIn:sender]) return NO;
    if ([LMReview cancelActiveIn:sender]) return NO;
    return surface?[surface prepareMainWindowClose]:YES;
}

- (void)windowWillClose:(NSNotification *)note {
    if ([note object]==mainWindow) {
        activeAgendaSurface=nil;
        surface=nil;
        [mainWindow setDelegate:nil];
    }
}
@end

int main(int argc, char **argv) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [NSApplication sharedApplication];
    LumenCalendarAppDelegate *delegate=[LumenCalendarAppDelegate new];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
