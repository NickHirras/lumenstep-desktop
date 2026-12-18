// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import "../kit/LumenKit.h"
#import "../kit/LumenChoice.h"
#import "../kit/LumenDate.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenLayout.h"
#import "../kit/LumenScroll.inc"
#import "../kit/LumenLifetime.inc"
#import "../kit/LumenCheckpoint.inc"
#import "../kit/GoogleView.h"
#import "../kit/AccountClient.h"

#define CalendarLog(...) do { if (!getenv("LUMEN_INSTALLED") || getenv("LUMEN_FIXTURE_LOG")) NSLog(__VA_ARGS__); } while (0)

// The Debian app owns the event model, stores, alarms, selection and editor.
@interface NSObject (SimpleAgendaAPI)
+ (id)globalManager;
+ (id)alarm;
+ (id)editAlarms:(NSArray *)alarms;
+ (id)dateWithCalendarDate:(NSCalendarDate *)date withTime:(BOOL)time;
- (id)initWithStartDate:(id)date duration:(int)minutes title:(NSString *)title;
- (NSSet *)visibleAppointmentsForDay:(id)date;
- (id)storeForName:(NSString *)name;
- (void)addStoreNamed:(NSString *)name;
- (id)storeEnumerator;
- (NSArray *)allEvents;
- (id)defaultStore;
- (void)synchronise;
- (void)add:(id)event;
- (void)remove:(id)event;
- (void)update:(id)event;
- (void)setAllDay:(BOOL)allDay;
- (id)elementWithUID:(NSString *)uid;
- (id)element;
- (id)rrule;
- (void)setUID:(NSString *)value;
- (id)initWithFrequency:(int)freq count:(int)count;
- (void)setRRule:(id)rule;
- (void)setSummary:(NSString *)title;
- (void)setStartDate:(id)date;
- (BOOL)modified;
- (BOOL)allDay;
- (void)setDuration:(int)minutes;
- (id)store;
- (BOOL)displayed;
- (void)setDisplayed:(BOOL)value;
- (BOOL)writable;
- (NSString *)summary;
- (id)text;
- (NSCalendarDate *)calendarDate;
- (void)setDate:(id)date;
- (id)startDate;
- (void)setLocation:(NSString *)location;
- (BOOL)hasAlarms;
- (NSArray *)alarms;
- (void)setAlarms:(NSArray *)alarms;
- (void)addAlarm:(id)alarm;
- (void)removeAlarm:(id)alarm;
- (BOOL)isAbsoluteTrigger;
- (double)relativeTrigger;
- (void)setRelativeTrigger:(double)seconds;
- (id)absoluteTrigger;
- (BOOL)alarmsEnabled;
- (void)setAlarmsEnabled:(BOOL)enabled;
- (void)setAlarmsForElement:(id)element;
- (void)removeAlarmsforUID:(NSString *)uid;
- (NSString *)UID;
- (void)select:(id)event;
- (void)clear;
- (void)addAppointment:(id)sender;
- (void)editAppointment:(id)sender;
- (void)delAppointment:(id)sender;
- (void)viewCreateEventFrom:(int)start to:(int)end;
@end

static const int paper=0xffffff, sidebar=0xeff2f7, rule=0xe5e8ee;
static const int ink=0x252934, muted=0x656b78, light=0x838996, red=0xd63e4c;
static const CGFloat gridTop=150, timeGutter=58, hourHeight=56;

typedef enum { AgendaMonthView=0, AgendaWeekView=1, AgendaDayView=2 } AgendaViewMode;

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

// The Address Book store lists contact birthdays; the preview never offered it as a calendar.
static NSString *storeDisplayName(id store) {
    return [NSStringFromClass([store class]) isEqualToString:@"ABStore"] ? @"Birthdays" : [store description];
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
- (NSCalendarDate *)start { return rowStart?:[[event startDate] calendarDate]; }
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
            return format([absDate calendarDate],@"%b %e %I:%M %p");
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

static NSString *clockText(NSCalendarDate *date) {
    NSString *time=format(date,@"%I:%M %p");
    return [time hasPrefix:@"0"]?[time substringFromIndex:1]:time;
}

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
        id event=[[NSClassFromString(@"Event") alloc] initWithStartDate:[NSClassFromString(@"Date") dateWithCalendarDate:start withTime:!samples[i].allDay]
            duration:samples[i].duration title:title];
        [event setAllDay:samples[i].allDay];
        [event setLocation:[NSString stringWithUTF8String:samples[i].location]];
        if (samples[i].reminderMinutes>0) {
            id alarm=[NSClassFromString(@"Alarm") alarm];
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
    return [NSClassFromString(@"Date") dateWithCalendarDate:date withTime:time];
}

enum { CalendarIcon, PlusIcon, PreviousIcon, NextIcon, BellIcon, CloseIcon };
static void glyph(int icon, CGFloat x, CGFloat y, int color) {
    static const int coords[][47]={
        {3,5,17,5,17,17,3,17,3,5,-1,6,3,6,7,-1,14,3,14,7,-1,3,9,17,9,-2},
        {10,4,10,16,-1,4,10,16,10,-2},
        {12,5,7,10,12,15,-2},
        {8,5,13,10,8,15,-2},
        {10,3,10,4,-1,6,8,7,5,10,4,13,5,14,8,14,12,16,14,4,14,6,12,6,8,-1,8,16,10,17,12,16,-2},
        {6,6,14,14,-1,14,6,6,14,-2}
    };
    NSBezierPath *path=[NSBezierPath bezierPath];
    [path setLineWidth:1.5]; [path setLineJoinStyle:NSRoundLineJoinStyle]; [path setLineCapStyle:NSRoundLineCapStyle];
    BOOL move=YES;
    for (const int *p=coords[icon];*p!=-2;) {
        if (*p==-1) { move=YES; p++; continue; }
        NSPoint point=NSMakePoint(x+p[0],y+p[1]); p+=2;
        if (move) [path moveToPoint:point]; else [path lineToPoint:point];
        move=NO;
    }
    [LMColor(color) setStroke];
    [path stroke];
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

@interface AgendaButton : NSButton {
@public
    NSInteger symbol;
    BOOL badged;
    BOOL activeStyle;
}
@end
@implementation AgendaButton
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    NSRect bounds=[self bounds];
    BOOL accent=symbol==PlusIcon;
    int border=[[self cell] isHighlighted]?0xd7dce5:activeStyle?0xd6a6ae:0xe6e9ef;
    int fill=accent?0xffe8eb:activeStyle?0xfff1f3:0xffffff;
    LMFill(bounds,border,7);
    LMFill(NSInsetRect(bounds,1,1),fill,6);
    if (symbol>=0) {
        glyph(symbol,(NSWidth(bounds)-20)/2,(NSHeight(bounds)-20)/2,(accent||activeStyle)?red:muted);
        if (badged) LMFill(NSMakeRect(NSWidth(bounds)-9,5,5,5),red,2.5);
    } else {
        NSSize sz=[[self title] sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(12,YES) forKey:NSFontAttributeName]];
        LMLabel([self title],MAX(6,(NSWidth(bounds)-sz.width)/2),6,NSWidth(bounds)-12,12,YES,activeStyle?red:ink);
    }
}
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
        sourcesError=[([failure isKindOfClass:[NSString class]]?failure:@"Online Accounts returned an unexpected answer.") copy];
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
        calendar->error=[([failure isKindOfClass:[NSString class]]?failure:@"The calendar returned an unexpected answer.") copy];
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

@class AgendaSurface, AgendaEventEditor;

@interface AgendaTimelineView : NSView {
    AgendaSurface *surface;
}
- (id)initWithSurface:(AgendaSurface *)owner;
@end

@interface AgendaRemindersPopover : NSView {
    AgendaSurface *surface;
    NSArray *upcoming;
}
- (id)initWithSurface:(AgendaSurface *)owner;
- (void)reloadUpcoming;
@end

@interface AgendaSurface : NSView <LMAccessibleCollection> {
    NSMutableArray *undoHistory, *redoHistory;
    NSMutableDictionary *delivered, *snoozes;
    NSMutableArray *reminderQueue;
    id activeAlarm;
#ifdef CALENDAR_TEST_FIXTURES
    BOOL failNextSync, failTrashCleanup;
    NSMutableDictionary *fixtureSchedule;
    NSTimeInterval fixtureLastPriority;
#endif
    NSMenuItem *trashMenu;
    CGFloat side;
    BOOL compact, agendaFocus, changingMode;
    NSInteger filterIndex;
    LMBarButton *modes[3];
    LMBarMark *modeMark;
    NSRect lastAnchor, nextAnchor;
    LMMotion travel;
    NSTimeInterval requested;
    NSView *halo;
    id controller, manager;
    NSCalendarDate *today, *month, *selectedDay;
    AgendaItem *selectedEvent;
    AgendaViewMode viewMode;
    NSMutableArray *buttons;
    AgendaButton *reminderButton;
    NSScrollView *sidebarScroll, *timelineScroll;
    AgendaTimelineView *timelineView;
    AgendaRemindersPopover *remindersPopover;
    BOOL remindersOpen;
    AgendaItem *activeReminderEvent;
    NSString *activeReminderText;
    AgendaAccounts *accounts;
    NSString *toastText;
    BOOL toastFailed;
    AgendaEventEditor *eventEditor;
}
- (id)initWithFrame:(NSRect)frame controller:(id)anApp manager:(id)aManager day:(NSCalendarDate *)day;
- (void)recordChange:(id)event previous:(NSData *)previous name:(NSString *)name;
- (void)updateTrash;
- (BOOL)saveTrash:(NSArray *)entries;
#ifdef CALENDAR_TEST_FIXTURES
- (void)fixtureReplaceAlarm:(id)original with:(id)replacement;
#endif
- (BOOL)replaceLocal:(id)live with:(id)candidate inStore:(id)store;
- (void)retriggerReminder:(NSDictionary *)request;
- (void)drawSidebarContent;
- (NSRect)selectionFrame;
- (CGFloat)agendaRowHeight:(AgendaItem *)event;
- (CGFloat)dayHeight;
- (NSUInteger)eventCapacity;
- (void)alignSelection:(BOOL)animate;
- (void)layoutModes:(BOOL)animate;
- (void)editSelected;
- (void)dismissReminderBanner;
- (NSArray *)reminderKey:(id)alarm event:(id)event;
- (void)presentReminder:(id)alarm event:(id)event;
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
- (void)connectMenu:(NSMenu *)menu;
- (AgendaAccounts *)accounts;
- (CGFloat)bannerHeight;
- (void)layoutControls;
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
- (void)editorClosed:(AgendaEventEditor *)editor;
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
        if (h>0) {
            int hr12=h%12; if (hr12==0) hr12=12;
            NSString *ampm=h<12?@"AM":@"PM";
            LMLabel([NSString stringWithFormat:@"%d %@",hr12,ampm],8,y-7,timeGutter-14,10,NO,muted);
        }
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

@implementation AgendaRemindersPopover
- (id)initWithSurface:(AgendaSurface *)owner {
    if ((self=[super initWithFrame:NSMakeRect(0,0,292,330)])) {
        surface=owner;
    }
    return self;
}
- (void)dealloc {
    [upcoming release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (void)reloadUpcoming {
    [upcoming release];
    upcoming=[[surface upcomingRemindersLimit:4] retain];
    [self setNeedsDisplay:YES];
}

static const int presetMins[]={-1, 0, 10, 15, 30, 60};
static NSString *const presetTitles[]={@"None", @"At start", @"10 min", @"15 min", @"30 min", @"1 hour"};

- (void)drawRect:(NSRect)dirty {
    NSRect b=[self bounds];
    CGFloat w=NSWidth(b);
    LMFill(b,0xd4dae4,11);
    LMFill(NSInsetRect(b,1,1),paper,10);
    LMLabel(@"Reminders on this device",16,13,236,14,YES,ink);
    LMFill(NSMakeRect(w-34,10,22,22),0xf2f4f8,6);
    glyph(CloseIcon,w-33,11,muted);
    LMLine(14,40,w-14,40,rule,1);

    AgendaItem *sel=[surface selectedEvent];
    BOOL online=[sel isOnline];
    if (online) sel=nil;
    CGFloat y=48;
    if (sel) {
        CalendarPalette pal=itemPalette(sel);
        LMFill(NSMakeRect(16,y+4,4,28),pal.mark,2);
        LMLabel([sel summary],27,y,w-43,12.5,YES,ink);
        NSString *rem=reminderSummary(sel);
        LMLabel(rem?[NSString stringWithFormat:@"Alert: %@",rem]:@"No reminder set",27,y+17,w-43,10.5,NO,rem?red:muted);
        y+=42;
        NSInteger curMin=eventReminderMinutes(sel);
        for (int i=0;i<6;i++) {
            int col=i%3, row=i/3;
            CGFloat px=16+col*88, py=y+row*32;
            BOOL active=(curMin==presetMins[i]);
            LMFill(NSMakeRect(px,py,82,25),active?0xd63e4c:0xe4e8ef,6);
            LMFill(NSMakeRect(px+1,py+1,80,23),active?0xfff0f2:0xf8f9fc,5);
            LMLabel([NSString stringWithFormat:@"%d  %@",i+1,presetTitles[i]],px+6,py+5,72,11,active,active?red:ink);
        }
        y+=72;
        LMFill(NSMakeRect(16,y,w-32,26),0xe3e7ee,6);
        LMFill(NSMakeRect(17,y+1,w-34,24),0xf8f9fc,5);
        LMLabel(@"C   Configure custom alarms…",28,y+6,w-56,11,YES,0x2c5194);
        y+=36;
    } else {
        LMLabel(online?@"Reminders are not available for online events.":@"Select an event to set a reminder.",16,y+4,w-32,11.5,NO,muted);
        y+=32;
    }
    LMLine(14,y,w-14,y,rule,1);
    y+=10;
    LMLabel(@"Scheduled reminders",16,y,w-32,11.5,YES,muted);
    y+=22;
    if (![upcoming count]) {
        LMLabel(@"No reminders scheduled",16,y+4,w-32,11.5,NO,muted);
        return;
    }
    for (NSUInteger i=0;i<[upcoming count];i++) {
        if (y+36>NSHeight(b)-8) break;
        NSDictionary *item=[upcoming objectAtIndex:i];
        AgendaItem *ev=[item objectForKey:@"event"];
        NSCalendarDate *day=[item objectForKey:@"day"];
        CalendarPalette pal=itemPalette(ev);
        LMFill(NSMakeRect(14,y,w-28,34),0xf8f9fc,6);
        LMFill(NSMakeRect(19,y+7,3,20),pal.mark,1.5);
        LMLabel([ev summary],28,y+3,w-110,11.5,YES,ink);
        NSString *sub=[NSString stringWithFormat:@"%@ · %@",format(day,@"%b %e"),eventTime(ev)];
        LMLabel(sub,28,y+18,w-110,9.5,NO,muted);
        NSString *rem=reminderSummary(ev)?:@"";
        LMLabel(rem,w-82,y+10,64,10,YES,red);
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

@interface AgendaSidebar : NSView
@end
@implementation AgendaSidebar
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    [(AgendaSurface *)[[self enclosingScrollView] superview] drawSidebarContent];
}
- (void)mouseDown:(NSEvent *)event {
    [[[self enclosingScrollView] superview] mouseDown:event];
}
- (void)rightMouseDown:(NSEvent *)event {
    [[[self enclosingScrollView] superview] rightMouseDown:event];
}
@end

@interface AgendaEventEditor : NSObject {
    AgendaSurface *surface;
    AgendaItem *item;
    NSArray *targets;
    NSCalendarDate *seedDay;
    NSInteger seedMinute;
    NSWindow *window;
    NSTextField *titleField, *locationField, *startDayField, *endDayField, *messageLabel, *detailLabel;
    NSPopUpButton *calendarPop, *startHour, *startMinute, *startPeriod, *endHour, *endMinute, *endPeriod;
    NSButton *allDayButton, *saveButton, *cancelButton, *deleteButton;
    NSMutableArray *labels, *chrome;
    NSCalendarDate *lastStart;
    NSTextField *dateTarget;
    NSPopUpButton *zonePop, *startFold, *endFold;
    AgendaCalendar *source;
    NSString *baseAccount;
    NSData *baseLocal;
    BOOL readOnly, saving, syncing, deleting;
#ifdef CALENDAR_DELIVERY_FIXTURE
    AgendaItem *savedInvitation;
    NSArray *remainingGuests;
    NSMutableDictionary *guestResults;
    NSTextField *guestLabels[2];
#endif
}
- (id)initWithSurface:(AgendaSurface *)owner item:(AgendaItem *)event day:(NSCalendarDate *)day minute:(NSInteger)minute;
- (void)show;
- (void)bringToFront;
- (void)close;
- (void)seedControls;
- (void)applyTheme;
- (void)updateEnabled;
- (void)startChanged:(id)sender;
- (void)endChanged:(id)sender;
@end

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
    if (NSIsEmptyRect(r)) return;
    [LMRawColor(LMPaletteCurrent().accentFocus) setStroke];
    NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r,1,1)
        xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
    [path setLineWidth:LMStrokeFocus]; [path stroke];
}
@end

@implementation AgendaSurface
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (id)initWithFrame:(NSRect)frame controller:(id)anApp manager:(id)aManager day:(NSCalendarDate *)day {
    if ((self=[super initWithFrame:frame])) {
        controller=anApp;
        manager=aManager;
        today=[day retain];
        viewMode=AgendaMonthView;
        delivered=[NSMutableDictionary new]; snoozes=[NSMutableDictionary new];
        reminderQueue=[NSMutableArray new];
        undoHistory=[NSMutableArray new]; redoHistory=[NSMutableArray new];
        buttons=[NSMutableArray new];
        filterIndex=-1;
        for (int i=0;i<3;i++) {
            modes[i]=[[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
            [modes[i] setTarget:self]; [modes[i] setAction:@selector(changeMode:)];
            [modes[i] setTag:i]; [self addSubview:modes[i]];
        }
        modeMark=[[[LMBarMark alloc] initWithFrame:NSZeroRect] autorelease];
        [self addSubview:modeMark];

        reminderButton=[[[AgendaButton alloc] initWithFrame:NSZeroRect] autorelease];
        reminderButton->symbol=BellIcon;
        [reminderButton setTitle:@"Reminders"];
        [reminderButton setToolTip:@"Reminders"];
        [reminderButton setBordered:NO];
        [reminderButton setTarget:self];
        [reminderButton setAction:@selector(toggleRemindersPopover:)];
        [self addSubview:reminderButton];

        NSArray *titles=[NSArray arrayWithObjects:@"Previous month",@"Next month",@"Today",@"New event",nil];
        int icons[]={PreviousIcon,NextIcon,-1,PlusIcon};
        for (int i=0;i<4;i++) {
            AgendaButton *button=[[[AgendaButton alloc] initWithFrame:NSZeroRect] autorelease];
            button->symbol=icons[i];
            [button setTitle:[titles objectAtIndex:i]];
            [button setToolTip:[button title]];
            [button setBordered:NO];
            [button setTag:i];
            [button setTarget:self];
            [button setAction:@selector(performAction:)];
            [self addSubview:button]; [buttons addObject:button];
        }

        sidebarScroll=[[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [sidebarScroll setBorderType:NSNoBorder];
        [sidebarScroll setVerticalLineScroll:32];
        [sidebarScroll setDocumentView:[[[AgendaSidebar alloc] initWithFrame:NSZeroRect] autorelease]];
        [self addSubview:sidebarScroll];

        timelineView=[[[AgendaTimelineView alloc] initWithSurface:self] autorelease];
        timelineScroll=[[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [timelineScroll setBorderType:NSNoBorder];
        [timelineScroll setHasVerticalScroller:YES];
        [timelineScroll setHasHorizontalScroller:NO];
        [timelineScroll setAutohidesScrollers:NO];
        [timelineScroll setDrawsBackground:YES];
        [timelineScroll setBackgroundColor:LMColor(paper)];
        [timelineScroll setDocumentView:timelineView];
        [timelineScroll setHidden:YES];
        [self addSubview:timelineScroll];

        halo=[[[AgendaHalo alloc] initWithFrame:frame] autorelease];
        [self addSubview:halo];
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
        [center addObserver:self selector:@selector(reminderFired:) name:@"SAEventReminderWillRun" object:nil];
        [center addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];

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

- (void)appearanceChanged:(NSNotification *)note {
    [self layoutModes:NO];
    [halo setNeedsDisplay:YES];
    [timelineScroll setBackgroundColor:LMColorSurfaceBg()];
    [self setNeedsDisplay:YES];
    [timelineView setNeedsDisplay:YES];
    [[sidebarScroll documentView] setNeedsDisplay:YES];
    [remindersPopover setNeedsDisplay:YES];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [accounts invalidate];
    [eventEditor close];
    [eventEditor release]; [accounts release]; [toastText release];
    [reminderQueue release]; [snoozes release]; [delivered release]; [activeAlarm release];
    [undoHistory release]; [redoHistory release];
    [buttons release]; [today release]; [month release]; [selectedDay release]; [selectedEvent release];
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

- (NSCalendarDate *)weekStartFor:(NSCalendarDate *)day {
    return shift(day,0,-[day dayOfWeek]);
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

#include "AgendaRecovery.inc"

// ---- All-day strip: one row per overlapping event, three rows at most ----

- (NSArray *)allDayCells {
    if (viewMode==AgendaMonthView) return [NSArray array];
    CGFloat width=NSWidth([self bounds]), top=gridTop+[self bannerHeight];
    NSMutableArray *cells=[NSMutableArray array];
    if (viewMode==AgendaWeekView) {
        NSCalendarDate *start=[self weekStartFor:selectedDay];
        CGFloat colWidth=(width-side-timeGutter-16)/7;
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
            CGFloat x=side+timeGutter+col*colWidth+4;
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
    CGFloat first=side+timeGutter+6, cx=first;
    NSUInteger row=0, placed=0;
    for (AgendaItem *ev in list) {
        CGFloat pw=MIN(240,MAX(130,36+[[ev summary] sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11,YES) forKey:NSFontAttributeName]].width));
        if (cx+pw>width-16 && cx>first) { row++; cx=first; }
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
    CGFloat bottom=0, top=gridTop+[self bannerHeight];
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
- (CGFloat)statusY { return compact?100:62; }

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
    [self layoutControls];
    [self setNeedsDisplay:YES];
    [timelineView setNeedsDisplay:YES];
    [[sidebarScroll documentView] setNeedsDisplay:YES];
}

- (void)syncRange {
    if (!accounts) return;
    NSCalendarDate *first=midnight([self firstVisibleDay]);
    NSCalendarDate *end=shift(first,0,7*[self weeksShown]);
    [accounts setRangeFrom:[first timeIntervalSince1970] to:[end timeIntervalSince1970]];
}

- (void)updateReminderBadge {
    BOOL has=(selectedEvent && [selectedEvent hasAlarms]) || [[self upcomingRemindersLimit:1] count]>0;
    reminderButton->badged=has;
    reminderButton->activeStyle=remindersOpen;
    [reminderButton setNeedsDisplay:YES];
}

- (CGFloat)timelineTop {
    return gridTop+[self bannerHeight]+[self allDayStripHeight];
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

- (void)layoutControls {
    CGFloat width=NSWidth([self bounds]), height=NSHeight([self bounds]);
    // Keep the header and selected-event actions pinned while scrolling.
    LMLayout panes=LMColumns([self bounds],(LMColumnOptions){
        .hasNavigation=YES,.navigationWidth=233,.navigationMin=233,
        .detailMin=7*LMSizeMessageRow+timeGutter,.page=LMNavigation });
    compact=NSIsEmptyRect(panes.detail) || height<gridTop+LMSizeRow+6*LMSizeTarget*2;
    side=compact?width:NSWidth(panes.navigation);
    CGFloat topBar=compact?[self statusY]+LMSizeRow:62;
    CGFloat available=MAX(1,height-topBar-54);
    [self layoutModes:changingMode];
    CGFloat needed=[self agendaListTop]-62+10;
    NSArray *events=selectedDay ? [self eventsOn:selectedDay] : [NSArray array];
    if (![events count]) needed+=45;
    for (AgendaItem *event in events) needed+=[self agendaRowHeight:event];
    if (compact) {
        CGFloat end;
        [self calendarRows:&end];
        needed=end-62+LMSpace3;
    }
    [sidebarScroll setFrame:NSMakeRect(0,topBar,side-1,available)];
    [sidebarScroll setHasVerticalScroller:needed>available];
    [[sidebarScroll documentView] setFrameSize:NSMakeSize([sidebarScroll contentSize].width,MAX(needed,available))];
    [[sidebarScroll documentView] setNeedsDisplay:YES];
    [reminderButton setFrame:NSMakeRect(width-215,compact?60:15,LMSizeTarget,LMSizeTarget)];
    CGFloat x=width-175;
    CGFloat widths[]={32,32,54,32};
    for (NSUInteger i=0;i<[buttons count];i++) {
        [[buttons objectAtIndex:i] setFrame:NSMakeRect(x,compact?60:15,widths[i],LMSizeTarget)];
        x+=widths[i]+(i==0?3:7);
    }
    if (!compact && viewMode!=AgendaMonthView) {
        CGFloat top=[self timelineTop];
        [timelineScroll setFrame:NSMakeRect(side+1,top,MAX(100,width-side-1),MAX(100,height-top))];
        [timelineView setFrameSize:NSMakeSize(NSWidth([[timelineScroll contentView] bounds]),24*hourHeight)];
        [timelineScroll setHidden:NO];
        [timelineView setNeedsDisplay:YES];
    } else {
        [timelineScroll setHidden:YES];
    }
    CGFloat popW=292, popH=MIN(360,height-76);
    [remindersPopover setFrame:NSMakeRect(MAX(4,width-popW-12),compact?95:56,popW,MIN(popH,height-98))];
    [remindersPopover setHidden:!remindersOpen];
    [self updateReminderBadge];
    [halo setFrame:[self bounds]];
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
    if (compact || viewMode==AgendaMonthView) return;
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

- (void)setViewMode:(AgendaViewMode)mode {
    if (viewMode==mode) {
        if (compact) [[sidebarScroll documentView] scrollPoint:NSZeroPoint];
        return;
    }
    NSRect from=[self selectionFrame];
    viewMode=mode;
    NSString *prevTip=mode==AgendaMonthView?@"Previous month":mode==AgendaWeekView?@"Previous week":@"Previous day";
    NSString *nextTip=mode==AgendaMonthView?@"Next month":mode==AgendaWeekView?@"Next week":@"Next day";
    [[buttons objectAtIndex:0] setToolTip:prevTip];
    [[buttons objectAtIndex:1] setToolTip:nextTip];
    changingMode=YES;
    [self layoutControls];
    changingMode=NO;
    if (compact) [[sidebarScroll documentView] scrollPoint:NSZeroPoint];
    [self scrollTimelineToSensibleHour];
    lastAnchor=from;
    [self alignSelection:YES];
    [self setNeedsDisplay:YES];
    static NSString *const names[]={@"Month",@"Week",@"Day"};
    CalendarLog(@"Calendar view: %@, selected %@",names[mode],format(selectedDay,@"%Y-%m-%d"));
}

- (void)openDay:(NSCalendarDate *)day {
    [self selectDay:day event:nil];
    [self setViewMode:AgendaDayView];
}

- (NSUInteger)weeksShown {
    NSUInteger offset=[month dayOfWeek];
    NSUInteger last=[shift(shift(month,1,0),0,-1) dayOfMonth];
    return (offset+last+6)/7;
}

- (NSCalendarDate *)firstVisibleDay {
    return shift(month,0,-[month dayOfWeek]);
}

- (void)selectDay:(NSCalendarDate *)day event:(AgendaItem *)event {
    NSRect from=[self selectionFrame];
    NSCalendarDate *first=atDate(day,1,0,0);
    [first retain]; [month release]; month=first;
    [day retain]; [selectedDay release]; selectedDay=day;
    if (!event) agendaFocus=NO;
    [event retain]; [selectedEvent release]; selectedEvent=event;
    id selection=[NSClassFromString(@"SelectionManager") globalManager];
    [selection clear];
    if ([event event]) [selection select:[event event]];
    [[controller valueForKey:@"calendar"] setDate:agendaDate(day,NO)];
    [[self window] setTitle:@"Calendar — SimpleAgenda"];
    [self syncRange];
    [self layoutControls];
    [self revealSelectedEvent];
    lastAnchor=from;
    [self alignSelection:YES];
    if (remindersOpen) [remindersPopover reloadUpcoming];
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

- (BOOL)ownsHeaderPoint:(NSPoint)point {
    return !compact && NSPointInRect(point, NSMakeRect(side+20,12,190,40));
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
        id alarm=[NSClassFromString(@"Alarm") alarm];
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
    NSArray *edited=[NSClassFromString(@"AlarmEditor") editAlarms:[draft alarms]];
    if (edited) [self changeAlarms:edited event:event previous:before];
}

- (void)toggleRemindersPopover:(id)sender {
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

- (void)reminderFired:(NSNotification *)note {
    if (![NSThread isMainThread]) {
        [self performSelectorOnMainThread:_cmd withObject:note waitUntilDone:NO];
        return;
    }
    id alarm=[note object];
    // Alarm.element is a non-owning link. Establish membership by identity
    // before messaging an event that may already have been deleted.
    if (![alarm isKindOfClass:NSClassFromString(@"Alarm")]) return;
    id ev=[alarm element];
    if (!ev || [[manager allEvents] indexOfObjectIdenticalTo:ev]==NSNotFound ||
        [[ev store] elementWithUID:[ev UID]]!=ev || [[ev alarms] indexOfObjectIdenticalTo:alarm]==NSNotFound) return;
    // SimpleAgenda has no activation date for a recurring relative alarm.
    // Only a detached instance carries a verifiable start for that alert.
    if ([ev rrule] && ![alarm isAbsoluteTrigger]) return;
    NSArray *key=[self reminderKey:alarm event:ev];
    if ([delivered objectForKey:key]) return;
    [delivered setObject:alarm forKey:key];
    [self presentReminder:alarm event:ev];
}

- (NSArray *)reminderKey:(id)alarm event:(id)event {
    return [NSArray arrayWithObjects:[[event store] description],[event UID],isoMoment([[event startDate] calendarDate]),
        [NSValue valueWithPointer:alarm],nil];
}

- (void)presentReminder:(id)alarm event:(id)ev {
    if (activeReminderEvent) {
        [reminderQueue addObject:[NSArray arrayWithObjects:ev,alarm,eventArchive(ev),nil]];
        [self setNeedsDisplay:YES];
        LMAccessibilityCollectionDidChange(self);
        return;
    }
    [activeAlarm release]; activeAlarm=[alarm retain];
    AgendaItem *item=[AgendaItem localEvent:ev];
    [activeReminderEvent release];
    activeReminderEvent=[item retain];
    [activeReminderText release];
    activeReminderText=[[NSString stringWithFormat:@"Reminder: %@ (%@)",[item summary],eventTime(item)] retain];
    [self layoutControls];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    CalendarLog(@"Calendar reminder alert: %@",[item summary]);
}

- (void)dismissReminderBanner {
    [activeAlarm release]; activeAlarm=nil;
    [activeReminderEvent release]; activeReminderEvent=nil;
    [activeReminderText release]; activeReminderText=nil;
    while ([reminderQueue count]) {
        NSArray *next=[[[reminderQueue firstObject] retain] autorelease];
        [reminderQueue removeObjectAtIndex:0];
        id event=[next firstObject], alarm=[next objectAtIndex:1];
        if ([[event store] elementWithUID:[event UID]]!=event || [[event alarms] indexOfObjectIdenticalTo:alarm]==NSNotFound ||
            ![[next lastObject] isEqual:eventArchive(event)]) continue;
        [self presentReminder:alarm event:event];
        return;
    }
    LMAccessibilityCollectionDidChange(self);
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)snoozeReminderBanner {
    id event=[activeReminderEvent event];
    NSData *revision=eventArchive(event);
    if (!revision || !activeAlarm) return;
    NSArray *key=[self reminderKey:activeAlarm event:event];
    NSDictionary *request=[NSDictionary dictionaryWithObjectsAndKeys:key,@"key",event,@"event",
        activeAlarm,@"alarm",revision,@"revision",nil];
    [snoozes setObject:request forKey:key];
    [self dismissReminderBanner];
    [self performSelector:@selector(retriggerReminder:) withObject:request afterDelay:300.0];
    CalendarLog(@"Calendar reminder snoozed 5m");
}

- (void)retriggerReminder:(NSDictionary *)request {
    NSArray *key=[request objectForKey:@"key"];
    if ([snoozes objectForKey:key]!=request) return;
    id event=[request objectForKey:@"event"], alarm=[request objectForKey:@"alarm"];
    [snoozes removeObjectForKey:key];
    if ([[event store] elementWithUID:[event UID]]!=event || ![[request objectForKey:@"revision"] isEqual:eventArchive(event)] ||
        [[event alarms] indexOfObjectIdenticalTo:alarm]==NSNotFound) return;
    [self presentReminder:alarm event:event];
}

- (void)newEventAtMinute:(NSInteger)minute {
    [self presentEditorFor:nil day:selectedDay minute:minute];
}

- (void)editSelected {
    [self presentEditorFor:selectedEvent day:selectedDay minute:-1];
}

- (void)presentEditorFor:(AgendaItem *)item day:(NSCalendarDate *)day minute:(NSInteger)minute {
    if (eventEditor) { [eventEditor bringToFront]; return; }
    eventEditor=[[AgendaEventEditor alloc] initWithSurface:self item:item day:day minute:minute];
    [eventEditor show];
}

- (void)editorClosed:(AgendaEventEditor *)editor {
    if (eventEditor!=editor) return;
    [eventEditor autorelease]; eventEditor=nil;
    [[self window] makeKeyAndOrderFront:nil];
    [[self window] makeFirstResponder:self];
}

- (BOOL)createLocalEventIn:(AgendaCalendar *)calendar title:(NSString *)title start:(NSCalendarDate *)start
    minutes:(int)minutes allDay:(BOOL)allDay location:(NSString *)location {
    if (!calendar->store) return NO;
    id event=[[NSClassFromString(@"Event") alloc] initWithStartDate:agendaDate(start,!allDay) duration:minutes title:title];
    [event setAllDay:allDay];
    [event setLocation:location?:@""];
    if (![self replaceLocal:nil with:event inStore:calendar->store]) { [event release]; return NO; }
    [self recordChange:event previous:nil name:@"Create Event"];
    [self selectDay:midnight(start) event:[AgendaItem localEvent:event]];
    [event release];
    CalendarLog(@"Calendar local event created: %@ in %@",title,calendar->name);
    return YES;
}

- (void)deleteFinished:(NSDictionary *)reply {
    NSString *failure=[reply objectForKey:@"error"];
    if (reviewCancelled(reply)) return;
    if (failure) [self showToast:failure error:YES];
    else {
        NSString *status=[reply objectForKey:@"status"];
        [self showToast:[status isKindOfClass:[NSString class]]&&[status length]?status:@"Event deleted." error:NO];
    }
}

- (void)deleteSelectedEvent:(id)sender {
    if (!selectedEvent) return;
    if ([selectedEvent isOnline]) {
        if (![selectedEvent editable]) { [self showToast:@"This event is read-only and can’t be deleted." error:YES]; return; }
        if ([accounts deletePending]) return;
        CalendarLog(@"Calendar online event delete: %@",[selectedEvent summary]);
        [accounts writeCalendar:[selectedEvent calendar] action:@"delete" item:selectedEvent values:nil target:self selector:@selector(deleteFinished:)];
        return;
    }
    if ([[selectedEvent event] rrule]) {
        [self showToast:@"This appointment repeats. Open the occurrence to change it." error:YES]; return;
    }
    NSString *title=[[[selectedEvent summary] copy] autorelease];
    NSArray *siblings=[self eventsOn:selectedDay];
    NSUInteger index=[siblings indexOfObject:selectedEvent];
    if (![self trashEvent:[selectedEvent event]]) return;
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
    if (remindersOpen) [remindersPopover reloadUpcoming];
    [self layoutControls];
    [self setNeedsDisplay:YES];
    [timelineView setNeedsDisplay:YES];
}

- (void)saveCalendars {
    [manager synchronise];
}

- (void)performAction:(AgendaButton *)sender {
    [self closeRemindersPopover];
    switch ([sender tag]) {
        case PreviousPeriod:
            if (viewMode==AgendaMonthView) [self selectDay:shift(month,-1,0) event:nil];
            else if (viewMode==AgendaWeekView) [self selectDay:shift(selectedDay,0,-7) event:nil];
            else [self selectDay:shift(selectedDay,0,-1) event:nil];
            break;
        case NextPeriod:
            if (viewMode==AgendaMonthView) [self selectDay:shift(month,1,0) event:nil];
            else if (viewMode==AgendaWeekView) [self selectDay:shift(selectedDay,0,7) event:nil];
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

- (void)menuToday:(id)sender { [self selectDay:today event:nil]; [self scrollTimelineToSensibleHour]; }
- (void)menuPrevDay:(id)sender { [self selectDay:shift(selectedDay,0,-1) event:nil]; }
- (void)menuNextDay:(id)sender { [self selectDay:shift(selectedDay,0,1) event:nil]; }
- (void)menuPrevWeek:(id)sender { [self selectDay:shift(selectedDay,0,-7) event:nil]; }
- (void)menuNextWeek:(id)sender { [self selectDay:shift(selectedDay,0,7) event:nil]; }
- (void)syncActiveCalendar {
    if (![[self window] isVisible] || [[self window] isMiniaturized] || eventEditor) return;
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
    if (eventEditor) [eventEditor bringToFront];
    else [[self window] makeKeyAndOrderFront:nil];
}
- (void)menuRefresh:(id)sender { [self syncActiveCalendar]; [accounts refresh]; }

- (void)connectMenu:(NSMenu *)menu {
    for (NSMenuItem *item in [menu itemArray]) {
        if ([item hasSubmenu]) [self connectMenu:[item submenu]];
        SEL action=[item action];
        if (!action) continue;
        if (sel_isEqual(action,@selector(today:))) { [item setTarget:self]; [item setAction:@selector(menuToday:)]; }
        else if (sel_isEqual(action,@selector(previousDay:))) { [item setTarget:self]; [item setAction:@selector(menuPrevDay:)]; }
        else if (sel_isEqual(action,@selector(nextDay:))) { [item setTarget:self]; [item setAction:@selector(menuNextDay:)]; }
        else if (sel_isEqual(action,@selector(previousWeek:))) { [item setTarget:self]; [item setAction:@selector(menuPrevWeek:)]; }
        else if (sel_isEqual(action,@selector(nextWeek:))) { [item setTarget:self]; [item setAction:@selector(menuNextWeek:)]; }
        else if (sel_isEqual(action,@selector(addAppointment:))) { [item setTarget:self]; [item setAction:@selector(newEvent:)]; }
        else if (sel_isEqual(action,@selector(editAppointment:))) { [item setTarget:self]; [item setAction:@selector(openSelected:)]; }
        else if (sel_isEqual(action,@selector(delAppointment:))) { [item setTarget:self]; [item setAction:@selector(deleteSelectedEvent:)]; }
        else if (sel_isEqual(action,@selector(reloadAll:)) && accounts) { [item setTarget:self]; [item setAction:@selector(menuRefresh:)]; }
    }
}

- (void)openSelected:(id)sender { [self editSelected]; }
- (void)editSeries:(id)sender {
    if ([[selectedEvent event] rrule]) [controller editAppointment:self];
}
- (void)newEvent:(id)sender { [self newEventAtMinute:-1]; }
- (void)advancedNew:(id)sender { [controller addAppointment:self]; }
- (void)advancedEdit:(id)sender {
    if (![selectedEvent event] || ![[[selectedEvent event] store] writable]) {
        [self showToast:@"Choose a writable local event to edit its notes or repeat rule." error:YES];
    } else if ([[selectedEvent event] rrule]) {
        [self showToast:@"Use Edit Entire Local Series to change the repeating rule." error:YES];
    } else [controller editAppointment:self];
}
- (void)addCalendarMenu {
    NSMenu *main=[NSApp mainMenu];
    NSMenu *edit=[[main itemWithTitle:@"Edit"] submenu];
    if (!edit) edit=main;
    [edit addItem:[NSMenuItem separatorItem]];
    [[edit addItemWithTitle:@"Undo Calendar Change" action:@selector(undoEvent:) keyEquivalent:@"z"] setTarget:self];
    [[edit addItemWithTitle:@"Redo Calendar Change" action:@selector(redoEvent:) keyEquivalent:@"Z"] setTarget:self];
    NSMenuItem *view=(id)[main addItemWithTitle:@"View" action:NULL keyEquivalent:@""];
    NSMenu *commands=[[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    [view setSubmenu:commands];
    [[commands addItemWithTitle:@"New Local Appointment with Notes or Repeat…" action:@selector(advancedNew:) keyEquivalent:@""] setTarget:self];
    [[commands addItemWithTitle:@"Edit Local Notes and Repeat…" action:@selector(advancedEdit:) keyEquivalent:@""] setTarget:self];
    [[commands addItemWithTitle:@"Edit Entire Local Series…" action:@selector(editSeries:) keyEquivalent:@""] setTarget:self];
    trashMenu=(id)[commands addItemWithTitle:@"Trash" action:NULL keyEquivalent:@""];
    [self updateTrash];
}

#ifdef CALENDAR_TEST_FIXTURES
#include "ReminderFixture.inc"
#endif
#include "AgendaNavigation.inc"

- (void)keyDown:(NSEvent *)event {
    NSString *text=[event charactersIgnoringModifiers];
    if (![text length]) return;
    unichar ch=[text characterAtIndex:0];
    if (([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) && (ch=='z'||ch=='Z')) {
        [self historyBack:!([event modifierFlags]&NSShiftKeyMask)]; return;
    }
    if (ch==NSF5FunctionKey && accounts) { [accounts retryFailed]; return; }
    if (activeReminderEvent && (ch=='s' || ch=='S')) { [self snoozeReminderBanner]; return; }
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
        if (activeReminderEvent) { [self dismissReminderBanner]; return; }
        if (toastText) { [self clearToast]; return; }
    }
    NSInteger delta=0;
    switch (ch) {
        case NSLeftArrowFunctionKey: delta=-1; break;
        case NSRightArrowFunctionKey: delta=1; break;
        case NSUpArrowFunctionKey: delta=(viewMode==AgendaDayView)?-1:-7; break;
        case NSDownArrowFunctionKey: delta=(viewMode==AgendaDayView)?1:7; break;
        case '1': case 'm': case 'M': [self setViewMode:AgendaMonthView]; return;
        case '2': case 'w': case 'W': [self setViewMode:AgendaWeekView]; return;
        case '3': case 'd': case 'D': [self setViewMode:AgendaDayView]; return;
        case 't': case 'T': [self selectDay:today event:nil]; [self scrollTimelineToSensibleHour]; return;
        case 'r': case 'R': [self toggleRemindersPopover:self]; return;
        case NSDeleteCharacter:
        case NSBackspaceCharacter:
        case NSDeleteFunctionKey:
            if (selectedEvent && ![event isARepeat]) [self deleteSelectedEvent:self];
            return;
        case 'a': case 'A': [self advancedEdit:self]; return;
        case 'e': case 'E': [self editSelected]; return;
        case 'n': case 'N': [self presentEditorFor:nil day:selectedDay minute:-1]; return;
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

- (void)drawMiniCalendar {
    LMLabel(format(month,@"%B %Y"),19,82,195,14,YES,ink);
    CGFloat dx=compact?(NSWidth([[sidebarScroll documentView] bounds])-36)/7:28;
    CGFloat dy=compact?LMSizeTarget:23;
    static NSString *const shortDays[]={@"S",@"M",@"T",@"W",@"T",@"F",@"S"};
    for (int col=0;col<7;col++) LMLabel(shortDays[col],22+dx*col,112,22,10,YES,muted);
    NSCalendarDate *first=[self firstVisibleDay];
    for (NSUInteger i=0;i<7*[self weeksShown];i++) {
        NSCalendarDate *day=shift(first,0,i);
        BOOL current=[day monthOfYear]==[month monthOfYear];
        BOOL selected=sameDay(day,selectedDay), now=sameDay(day,today);
        CGFloat x=18+(i%7)*dx, y=132+(i/7)*dy;
        if (selected || now) LMFill(NSMakeRect(x,y,20,20),now?red:0xdce3ee,10);
        NSInteger n=[day dayOfMonth];
        LMLabel([NSString stringWithFormat:@"%ld",(long)n],
           x+(n<10?7:4),y+3,19,11,selected||now,now?paper:current?ink:light);
        if (!now && !selected && current && [[self eventsOn:day] count])
            LMFill(NSMakeRect(x+8.75,y+19.5,2.5,2.5),0x9eb2d4,1.25);
    }
}

- (void)drawCalendarRows:(NSArray *)rows width:(CGFloat)width {
    NSInteger filter=0;
    for (NSDictionary *row in rows) {
        CGFloat y=[[row objectForKey:@"y"] doubleValue], h=[[row objectForKey:@"h"] doubleValue];
        switch ([[row objectForKey:@"kind"] intValue]) {
            case SideGroup: {
                NSString *status=[row objectForKey:@"status"];
                LMLabel([row objectForKey:@"text"],19,y+6,width-([status length]?100:48),10.5,YES,muted);
                if ([status length]) LMLabel(status,width-80,y+6,64,10,NO,[status isEqual:@"Unavailable"]?red:light);
                break;
            }
            case SideCalendar: {
                AgendaCalendar *calendar=[row objectForKey:@"calendar"];
                BOOL shown=[calendar visible];
                if (filter++==filterIndex) {
                    [LMRawColor(LMPaletteCurrent().accentFocus) setStroke];
                    NSFrameRectWithWidth(NSMakeRect(8,y,width-16,h-1),LMStrokeFocus);
                }
                CalendarPalette palette=palettes[calendar->colorIndex%PaletteCount];
                LMFill(NSMakeRect(19,y+5,15,15),shown?palette.mark:0xc2c9d3,4);
                if (shown) {
                    LMLine(22,y+12,25,y+15,paper,1.4);
                    LMLine(25,y+15,31,y+9,paper,1.4);
                } else LMFill(NSMakeRect(20,y+6,13,13),sidebar,3);
                BOOL marked=calendar->online && (calendar->readonly || calendar->error);
                LMLabel(calendar->name,45,y+3,marked?144:164,13,NO,shown?ink:muted);
                if (calendar->online && calendar->error) LMFill(NSMakeRect(width-27,y+8,7,7),red,3.5);
                else if (calendar->online && calendar->readonly) miniLock(width-31,y+5,light);
                break;
            }
            default: {
                wrappedLabel([row objectForKey:@"text"],19,y+4,width-38,h-30,11.5,muted);
                NSString *action=[row objectForKey:@"action"];
                if ([action length]) {
                    BOOL settings=[action isEqual:SideSettings];
                    NSRect button=NSMakeRect(19,y+h-30,settings?122:70,24);
                    LMFill(button,0xd9dfe9,6);
                    LMFill(NSInsetRect(button,1,1),paper,5);
                    LMLabel(settings?@"Add account…":@"Retry",NSMinX(button)+12,NSMinY(button)+6,NSWidth(button)-18,11,YES,0x2c5194);
                }
            }
        }
    }
}

- (void)drawSidebarContent {
    NSRect bounds=[[sidebarScroll documentView] bounds];
    CGFloat width=NSWidth(bounds);
    LMFill(bounds,sidebar,0);
    NSAffineTransform *offset=[NSAffineTransform transform];
    [offset translateXBy:0 yBy:-62]; [offset concat];
    if (compact && viewMode==AgendaWeekView) {
        NSCalendarDate *first=[self weekStartFor:selectedDay];
        LMLabel([NSString stringWithFormat:@"%@ – %@",format(first,@"%b %e"),format(shift(first,0,6),@"%b %e")],
            16,70,width-32,LMTypeLabelSize,YES,ink);
        for (NSInteger i=0;i<7;i++) {
            NSCalendarDate *date=shift(first,0,i);
            CGFloat x=8+i*(width-16)/7;
            if (sameDay(selectedDay,date)) LMFill(NSMakeRect(x,95,(width-16)/7-2,52),0xd8e6fc,LMRadiusControl);
            LMLabel(format(date,@"%a"),x+6,101,35,LMTypeCaptionSize,YES,muted);
            LMLabel(format(date,@"%d"),x+9,121,30,LMTypeLabelSize,YES,ink);
        }
    } else if (!compact || viewMode==AgendaMonthView) [self drawMiniCalendar];
    CGFloat top=[self filtersTop];
    LMLine(17,top-39,width-17,top-39,0xdfe4ec,1);
    LMLabel(@"Calendars",19,top-22,190,12,YES,muted);
    CGFloat endY;
    NSArray *rows=[self calendarRows:&endY];
    [self drawCalendarRows:rows width:width];
    CGFloat divider=[self agendaListTop]-71;
    LMLine(17,divider,width-17,divider,0xdfe4ec,1);
    LMLabel(format(selectedDay,@"%A"),19,divider+17,186,12,YES,red);
    NSString *dayLabel=[NSString stringWithFormat:@"%@ %ld",format(selectedDay,@"%B"),(long)[selectedDay dayOfMonth]];
    LMLabel(dayLabel,18,divider+34,194,24,YES,ink);
    NSArray *events=[self eventsOn:selectedDay];
    CGFloat y=divider+71;
    if (![events count]) {
        BOOL waiting=[accounts loading];
        LMLabel(waiting?@"Loading events…":@"No events scheduled",19,y+4,192,12,NO,muted);
    }
    for (AgendaItem *event in events) {
        CalendarPalette colors=itemPalette(event);
        CGFloat rowHeight=[self agendaRowHeight:event];
        BOOL chosen=[event isEqual:selectedEvent];
        if (chosen) LMFill(NSMakeRect(12,y-3,width-24,rowHeight),colors.selected,7);
        LMFill(NSMakeRect(19,y+4,3,rowHeight-18),colors.mark,1.5);
        BOOL locked=[event isOnline] && ![event editable];
        BOOL hasBell=[event hasAlarms] || locked;
        LMLabel([event summary],31,y,width-(hasBell?66:45),13,YES,ink);
        if (locked) miniLock(width-31,y+3,colors.mark); else if (hasBell) miniBell(width-31,y+3,colors.mark);
        NSString *loc=eventLocation(event);
        NSString *rem=reminderCompact(event);
        NSString *detail=[loc length]?[NSString stringWithFormat:@"%@ · %@",eventTime(event),loc]:eventTime(event);
        if (rem) detail=[NSString stringWithFormat:@"%@ · %@",detail,rem];
        LMLabel(detail,31,y+18,width-46,11,NO,muted);
        if ([event isOnline] && chosen) {
            NSString *where=[[event accountName] length]?[NSString stringWithFormat:@"%@ · %@",[event calendarName],[event accountName]]:[event calendarName];
            if (locked) where=[where stringByAppendingString:@" · Read only"];
            LMLabel(where,31,y+33,186,10,YES,colors.mark);
        }
        y+=rowHeight;
    }
}

- (void)drawActionButtonAt:(CGFloat)x width:(CGFloat)w y:(CGFloat)fy label:(NSString *)label color:(int)color fill:(int)fill {
    LMFill(NSMakeRect(x,fy,w,26),fill==paper?0xd9dfe9:fill,6);
    LMFill(NSMakeRect(x+1,fy+1,w-2,24),fill,5);
    NSSize sz=[label sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11,YES) forKey:NSFontAttributeName]];
    LMLabel(label,x+(w-sz.width)/2,fy+5,w-4,11,YES,color);
}

- (void)drawSidebar {
    CGFloat height=NSHeight([self bounds]);
    if (!LMHeaderClass()) {
        LMFill(NSMakeRect(17,14,31,31),0xfce1e5,8);
        glyph(CalendarIcon,22,19,red);
        LMLabel(@"Calendar",58,16,145,19,YES,ink);
    }
    if (selectedEvent) {
        CGFloat fy=height-44;
        LMLine(17,fy-8,side-17,fy-8,0xdfe4ec,1);
        BOOL online=[selectedEvent isOnline], editable=[selectedEvent editable];
        [self drawActionButtonAt:14 width:56 y:fy label:online&&!editable?@"View":@"Edit" color:ink fill:paper];
        [self drawActionButtonAt:76 width:72 y:fy label:@"Reminder" color:online?light:ink fill:paper];
        [self drawActionButtonAt:154 width:65 y:fy label:@"Delete" color:online&&!editable?light:red fill:paper];
    }
}

- (void)changeMode:(NSButton *)button {
    [self setViewMode:[button tag]];
    [[self window] makeFirstResponder:self];
}

- (void)layoutModes:(BOOL)animate {
    static NSString *const titles[]={@"Month",@"Week",@"Day"};
    CGFloat w=MAX(LMSizeTarget,MIN(61,floor((NSWidth([self bounds])-224)/3)));
    for (NSInteger i=0;i<3;i++) {
        NSRect r=compact?NSMakeRect(3+i*w,59,w,LMSizeRow):NSMakeRect(side+22+i*61,13,61,LMSizeRow);
        [modes[i] setFrame:r];
        NSString *title=titles[i];
        [modes[i] configure:title label:compact && w<54?[title substringToIndex:1]:title
            selected:i==viewMode palette:LMPaletteCurrent()];
    }
    [modeMark setFrame:[self bounds]];
    [modeMark selectRect:NSInsetRect([modes[viewMode] frame],LMSpace1,0)
        color:LMPaletteCurrent().accentFill animated:animate];
}

- (void)scrolled:(NSNotification *)note { [self alignSelection:NO]; }

- (NSRect)selectionFrame {
    if (!travel.duration) return nextAnchor;
    if (LMMotionTick(&travel)) LMRequestFrame(halo,&requested);
    CGFloat t=travel.value;
    return NSMakeRect(NSMinX(lastAnchor)*(1-t)+NSMinX(nextAnchor)*t,
        NSMinY(lastAnchor)*(1-t)+NSMinY(nextAnchor)*t,
        NSWidth(lastAnchor)*(1-t)+NSWidth(nextAnchor)*t,
        NSHeight(lastAnchor)*(1-t)+NSHeight(nextAnchor)*t);
}

- (NSRect)destination {
    if (!selectedDay || compact || remindersOpen) return NSZeroRect;
    CGFloat w=NSWidth([self bounds])-side;
    CGFloat top=gridTop+[self bannerHeight];
    if (viewMode==AgendaMonthView) {
        NSInteger i=[selectedDay dayOfCommonEra]-[[self firstVisibleDay] dayOfCommonEra];
        NSRect cell=NSMakeRect(side+(i%7)*w/7,top+(i/7)*[self dayHeight],w/7,[self dayHeight]);
        if (selectedEvent) {
            NSArray *rows=[self eventsOn:selectedDay];
            NSUInteger n=[rows indexOfObject:selectedEvent], cap=[self eventCapacity];
            if (n<cap-([rows count]>cap)) return NSMakeRect(NSMinX(cell)+4,NSMinY(cell)+33+22*n,w/7-8,21);
        }
        return NSInsetRect(cell,2,2);
    }
    BOOL week=viewMode==AgendaWeekView;
    CGFloat col=(w-timeGutter-16)/(week?7:1);
    NSInteger index=week?[selectedDay dayOfWeek]:0;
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
    return week?NSMakeRect(side+timeGutter+index*col+2,top-38,col-4,LMSizeTarget):
        NSMakeRect(side+16,top-40,MIN(w-32,220),LMSizeTarget);
}

- (void)alignSelection:(BOOL)animate {
    nextAnchor=[self destination];
    travel=(LMMotion){0};
    LMMotionStart(&travel,1,LMMotionMode,!animate || LMReducedMotion() || NSIsEmptyRect(lastAnchor) ||
        NSIsEmptyRect(nextAnchor) || NSEqualRects(lastAnchor,nextAnchor));
    [halo setNeedsDisplay:YES];
}

- (void)drawSyncChip {
    if (![[accounts calendars] count]) return;
    CGFloat x=side+224, available=NSWidth([self bounds])-213-x-10;
    if (available<90) return;
    NSString *text;
    int dot=0x3c9b81;
    BOOL failed=NO;
    for (AgendaCalendar *calendar in [accounts calendars]) {
        if (calendar->error) failed=YES;
    }
    if ([accounts loading]) { text=@"Loading…"; dot=0x507ed1; }
    else if (failed) { text=@"Some calendars unavailable"; dot=0xd63e4c; }
    else return;
    LMFill(NSMakeRect(x,29,7,7),dot,3.5);
    LMLabel(text,x+14,25,available-14,11,NO,muted);
}

- (void)drawStatusBanner {
    BOOL failed, retry;
    NSString *text=[self bannerMessage:&failed retry:&retry];
    CGFloat width=NSWidth([self bounds]), edge=compact?0:side;
    if (!text) {
        NSArray *list=[self eventsOn:selectedDay];
        NSString *summary=selectedEvent?[NSString stringWithFormat:@"%@   ·   %@   ·   %@",eventTimeRange(selectedEvent),
            [selectedEvent summary],[selectedEvent calendarName]]:[NSString stringWithFormat:@"%@   ·   %lu %@",
            format(selectedDay,@"%A, %B %e"),(unsigned long)[list count],[list count]==1?@"event":@"events"];
        LMLabel(summary,edge+LMSpace5,72,width-edge-2*LMSpace5,LMTypeCaptionSize,selectedEvent!=nil,muted);
        return;
    }
    LMFill(NSMakeRect(edge+1,62,width-edge-1,34),failed?0xfff1f3:0xedf7f1,0);
    LMLine(edge+1,95.5,width,95.5,failed?0xf1cfd5:0xcde5d5,1);
    LMFill(NSMakeRect(edge+17,75,8,8),failed?red:0x3c9b81,4);
    LMLabel(text,edge+36,72,width-edge-(retry?240:150),12,YES,ink);
    if (retry) {
        LMFill(NSMakeRect(width-170,67,78,25),0xe6ccd1,6);
        LMFill(NSMakeRect(width-169,68,76,23),paper,5);
        LMLabel(@"Settings",width-158,73,60,11,YES,ink);
        LMFill(NSMakeRect(width-84,67,68,25),red,6);
        LMLabel(@"Retry",width-72,73,52,11,YES,paper);
    } else {
        LMFill(NSMakeRect(width-84,67,68,25),0xd9dfe9,6);
        LMFill(NSMakeRect(width-83,68,66,23),paper,5);
        LMLabel(@"Dismiss",width-72,73,52,11,YES,ink);
    }
}

- (void)drawReminderBanner {
    if (!activeReminderEvent) return;
    CGFloat width=NSWidth([self bounds]), base=62, edge=compact?0:side;
    LMFill(NSMakeRect(edge+1,base,width-edge-1,38),0xfff1f3,0);
    LMLine(edge+1,base+37.5,width,base+37.5,0xf1cfd5,1);
    miniBell(edge+20,base+13,red);
    NSString *text=[reminderQueue count]?[NSString stringWithFormat:@"1 of %lu · %@",(unsigned long)[reminderQueue count]+1,
        [activeReminderEvent summary]]:(compact?[activeReminderEvent summary]:activeReminderText);
    LMLabel(text,edge+38,base+11,width-edge-215,12.5,YES,ink);
    LMFill(NSMakeRect(width-170,base+6,78,25),0xe6ccd1,6);
    LMFill(NSMakeRect(width-169,base+7,76,23),paper,5);
    LMLabel(@"Snooze 5m",width-160,base+12,64,11,YES,ink);
    LMFill(NSMakeRect(width-84,base+6,68,25),red,6);
    LMLabel(@"Dismiss",width-72,base+12,52,11,YES,paper);
}

- (CGFloat)dayHeight {
    return (NSHeight([self bounds])-(gridTop+[self bannerHeight]))/[self weeksShown];
}

- (NSUInteger)eventCapacity {
    return MAX(1,(NSInteger)floor(([self dayHeight]-35)/22));
}

- (void)drawMonthGrid {
    CGFloat width=NSWidth([self bounds]), yOffset=[self bannerHeight];
    CGFloat top=gridTop+yOffset;
    CGFloat colWidth=(width-side)/7, rowHeight=[self dayHeight];
    NSString *monthName=format(month,@"%B");
    LMLabel(monthName,side+22,76+yOffset,width-side-115,34,YES,ink);
    CGFloat titleWidth=[monthName sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(34,YES)
        forKey:NSFontAttributeName]].width;
    LMLabel(format(month,@"%Y"),side+33+titleWidth,79+yOffset,95,30,NO,muted);
    static NSString *const weekNames[]={@"Sun",@"Mon",@"Tue",@"Wed",@"Thu",@"Fri",@"Sat"};
    for (int col=0;col<7;col++) {
        CGFloat x=side+col*colWidth;
        LMLabel(weekNames[col],x+10,125+yOffset,colWidth-18,12,YES,col==0||col==6?light:muted);
    }

    NSCalendarDate *first=[self firstVisibleDay];
    LMPalette themePal=LMPaletteCurrent();
    for (NSUInteger i=0;i<7*[self weeksShown];i++) {
        NSCalendarDate *day=shift(first,0,i);
        NSUInteger col=i%7, row=i/7;
        CGFloat x=side+col*colWidth, y=top+row*rowHeight;
        BOOL current=[day monthOfYear]==[month monthOfYear], selected=sameDay(day,selectedDay), now=sameDay(day,today);
        NSRect cellRect=NSMakeRect(x,y,colWidth,rowHeight);
        if (themePal.dark && (selected || now)) {
            unsigned int fillHex=selected
                ? LMMixHex(themePal.controlBg, themePal.surfaceAltBg, 0.78)
                : LMMixHex(themePal.controlBg, themePal.surfaceAltBg, 0.42);
            [LMRawColor(fillHex) setFill];
            NSRectFill(cellRect);
        } else {
            int bg=selected?0xfff6f7:!current?0xf8f9fb:(col==0||col==6)?0xfcfcfd:paper;
            LMFill(cellRect,bg,0);
        }
        if (now) LMFill(NSMakeRect(x+8,y+7,23,23),red,11.5);
        LMLine(x,y,x+colWidth,y,rule,1);
        LMLine(x,y,x,y+rowHeight,rule,1);
        NSInteger number=[day dayOfMonth];
        LMLabel([NSString stringWithFormat:@"%ld",(long)number],
            x+(now?(number<10?16:12):10),y+10,30,12,selected||now,now?paper:current?ink:light);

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
        if (overflow) LMLabel([NSString stringWithFormat:eventSlots?@"+%lu more":@"%lu events",(unsigned long)([events count]-eventSlots)],
          x+11,y+35+22*eventSlots,colWidth-17,10,YES,0x2c5194);
    }
}

- (void)drawWeekOrDayHeader {
    CGFloat width=NSWidth([self bounds]), yOffset=[self bannerHeight];
    CGFloat top=gridTop+yOffset;
    if (viewMode==AgendaWeekView) {
        NSCalendarDate *start=[self weekStartFor:selectedDay];
        NSCalendarDate *end=shift(start,0,6);
        NSString *range=([start monthOfYear]==[end monthOfYear])
            ?[NSString stringWithFormat:@"%@ %ld – %ld",format(start,@"%B"),(long)[start dayOfMonth],(long)[end dayOfMonth]]
            :[NSString stringWithFormat:@"%@ %ld – %@ %ld",format(start,@"%b"),(long)[start dayOfMonth],format(end,@"%b"),(long)[end dayOfMonth]];
        LMLabel(range,side+22,72+yOffset,width-side-140,28,YES,ink);
        CGFloat rw=[range sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(28,YES) forKey:NSFontAttributeName]].width;
        LMLabel(format(end,@"%Y"),side+32+rw,75+yOffset,85,25,NO,muted);

        CGFloat colWidth=(width-side-timeGutter-16)/7;
        static NSString *const weekNames[]={@"Sun",@"Mon",@"Tue",@"Wed",@"Thu",@"Fri",@"Sat"};
        LMPalette themePal=LMPaletteCurrent();
        for (int col=0;col<7;col++) {
            NSCalendarDate *d=shift(start,0,col);
            CGFloat x=side+timeGutter+col*colWidth;
            BOOL now=sameDay(d,today), sel=sameDay(d,selectedDay);
            if (sel && !now) {
                if (themePal.dark) {
                    [LMRawColor(themePal.surfaceAltBg) setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x+4,114+yOffset,colWidth-8,30) xRadius:8 yRadius:8] fill];
                } else {
                    LMFill(NSMakeRect(x+4,114+yOffset,colWidth-8,30),0xfcebef,8);
                }
            }
            BOOL narrow=colWidth<82;
            LMLabel(weekNames[col],x+(narrow?2:12),121+yOffset,32,narrow?10:11.5,YES,col==0||col==6?light:muted);
            if (now) LMFill(NSMakeRect(x+(narrow?29:46),117+yOffset,24,24),red,12);
            NSInteger num=[d dayOfMonth];
            LMLabel([NSString stringWithFormat:@"%ld",(long)num],
                x+(now?(num<10?55:51):50)-(narrow?17:0),121+yOffset,28,12,now||sel,now?paper:ink);
        }
    } else {
        NSString *title=[NSString stringWithFormat:@"%@, %@ %ld",format(selectedDay,@"%A"),format(selectedDay,@"%B"),(long)[selectedDay dayOfMonth]];
        LMLabel(title,side+22,74+yOffset,width-side-160,28,YES,ink);
        CGFloat tw=[title sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(28,YES) forKey:NSFontAttributeName]].width;
        LMLabel(format(selectedDay,@"%Y"),side+32+tw,77+yOffset,85,25,NO,muted);
        NSArray *all=[self eventsOn:selectedDay];
        NSUInteger remCount=0;
        for (AgendaItem *ev in all) if ([ev hasAlarms]) remCount++;
        NSString *sub=[NSString stringWithFormat:@"%lu %@%@",
            (unsigned long)[all count],[all count]==1?@"event":@"events",
            remCount?[NSString stringWithFormat:@"  ·  %lu %@", (unsigned long)remCount, remCount==1?@"reminder":@"reminders"]:@""];
        LMLabel(sub,side+22,118+yOffset,width-side-160,12.5,NO,muted);
        if (sameDay(selectedDay,today)) {
            LMFill(NSMakeRect(width-86,116+yOffset,62,22),0xffe8eb,11);
            LMLabel(@"Today",width-73,120+yOffset,44,11,YES,red);
        }
    }
    LMLine(side+1,top-.5,width,top-.5,rule,1);

    // All-day strip when applicable
    NSArray *cells=[self allDayCells];
    if ([cells count]) {
        CGFloat strip=[self allDayStripHeight];
        LMFill(NSMakeRect(side+1,top,width-side-1,strip),0xfafbfd,0);
        LMLabel(@"All day",side+8,top+10,timeGutter-12,10,YES,muted);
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
        LMLine(side+1,top+strip-.5,width,top+strip-.5,rule,1);
    }
}

- (void)drawRect:(NSRect)dirty {
    CGFloat width=NSWidth([self bounds]), height=NSHeight([self bounds]);
    LMFill([self bounds],paper,0);
    LMFill(NSMakeRect(0,0,side,height),sidebar,0);
    LMFill(NSMakeRect(side,0,width-side,62),0xf8f9fc,0);
    LMLine(side+.5,0,side+.5,height,0xdce1e9,1);
    LMLine(0,61.5,width,61.5,0xe0e4ec,1);
    [self drawSidebar];
    if (!compact) [self drawSyncChip];
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *offset=[NSAffineTransform transform];
    [offset translateXBy:0 yBy:[self statusY]-62];
    [offset concat];
    if (activeReminderEvent) [self drawReminderBanner];
    else [self drawStatusBanner];
    [NSGraphicsContext restoreGraphicsState];
    if (compact) return;
    if (viewMode==AgendaMonthView) [self drawMonthGrid];
    else [self drawWeekOrDayHeader];
}

// ---- Mouse ----

- (void)cycleColorAt:(NSPoint)point {
    if (point.x>=side || !NSPointInRect(point,[sidebarScroll frame])) return;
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
        [[sidebarScroll documentView] setNeedsDisplay:YES];
        return;
    }
}

- (void)rightMouseDown:(NSEvent *)event {
    [self cycleColorAt:[self convertPoint:[event locationInWindow] fromView:nil]];
}

- (void)setCalendar:(AgendaCalendar *)calendar visible:(BOOL)visible {
    [calendar setVisible:visible];
    CalendarLog(@"Calendar %@ %@",calendar->name,visible?@"visible":@"hidden");
    if (selectedEvent && ![[self eventsOn:selectedDay] containsObject:selectedEvent]) [self selectDay:selectedDay event:nil];
    [self layoutControls];
    [self setNeedsDisplay:YES];
    [timelineView setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint point=[self convertPoint:[event locationInWindow] fromView:nil];
    [[self window] makeFirstResponder:self];
    filterIndex=-1;
    if (remindersOpen) {
        if (!NSPointInRect(point,[remindersPopover frame])) [self closeRemindersPopover];
        return;
    }

    if (point.x>=(compact?0:side) && point.y>=[self statusY] && point.y<[self statusY]+[self statusBannerHeight]) {
        CGFloat width=NSWidth([self bounds]);
        BOOL failed, retry;
        [self bannerMessage:&failed retry:&retry];
        if (point.x>=width-84 && point.x<=width-16) {
            if (activeReminderEvent) [self dismissReminderBanner];
            else { if (retry) [accounts retryFailed]; [self clearToast]; }
        } else if (point.x>=width-170 && point.x<=width-92) {
            if (activeReminderEvent) [self snoozeReminderBanner];
            else if (retry) { CalendarLog(@"Calendar opening account settings"); [LMAccountClient openSettings]; }
        }
        return;
    }

    if (point.x<side) {
        CGFloat height=NSHeight([self bounds]);
        if (selectedEvent && point.y>=height-46 && point.y<=height-14) {
            BOOL online=[selectedEvent isOnline];
            if (point.x>=14 && point.x<70) [self editSelected];
            else if (point.x>=76 && point.x<148) { if (!online) [self toggleRemindersPopover:self]; }
            else if (point.x>=154 && point.x<219) [self deleteSelectedEvent:self];
            return;
        }
        if (!NSPointInRect(point,[sidebarScroll frame])) return;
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

    CGFloat yOffset=[self bannerHeight];
    CGFloat top=gridTop+yOffset;

    if (viewMode!=AgendaMonthView) {
        CGFloat width=NSWidth([self bounds]);
        // Week view column header click selects day (double-click switches to Day view)
        if (viewMode==AgendaWeekView && point.y>=112+yOffset && point.y<top && point.x>=side+timeGutter) {
            CGFloat colWidth=(width-side-timeGutter-16)/7;
            NSUInteger col=MIN(6,(NSUInteger)((point.x-side-timeGutter)/colWidth));
            [self selectDay:shift([self weekStartFor:selectedDay],0,(NSInteger)col) event:nil];
            if ([event clickCount]>1) [self setViewMode:AgendaDayView];
            return;
        }
        // All-day strip clicks
        CGFloat strip=[self allDayStripHeight];
        if (strip>0 && point.y>=top && point.y<top+strip && point.x>=side+timeGutter) {
            for (NSDictionary *cell in [self allDayCells]) {
                if (!NSPointInRect(point,[[cell objectForKey:@"rect"] rectValue])) continue;
                AgendaItem *hit=[cell objectForKey:@"item"];
                if (!hit) { [self openDay:[cell objectForKey:@"day"]]; return; }
                [self selectDay:[cell objectForKey:@"day"] event:hit];
                if ([event clickCount]>1) [self editSelected];
                return;
            }
            if (viewMode==AgendaWeekView) {
                CGFloat colWidth=(width-side-timeGutter-16)/7;
                NSUInteger col=MIN(6,(NSUInteger)((point.x-side-timeGutter)/colWidth));
                [self selectDay:shift([self weekStartFor:selectedDay],0,(NSInteger)col) event:nil];
            }
            return;
        }
        return;
    }

    if (point.y<top) return;
    CGFloat colWidth=(NSWidth([self bounds])-side)/7, rowHeight=[self dayHeight];
    NSUInteger col=(point.x-side)/colWidth, row=(point.y-top)/rowHeight;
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
// ---- Modernized Light/Dark styling & locale time controls for Edit Appointment ----

static NSMutableSet *styledAppointmentWindows(void) {
    static NSMutableSet *set=nil;
    if (!set) set=[[NSMutableSet alloc] init];
    return set;
}

static NSMutableDictionary *appointmentTimeControllers(void) {
    static NSMutableDictionary *map=nil;
    if (!map) map=[[NSMutableDictionary alloc] init];
    return map;
}

static BOOL isAppointmentWindow(NSWindow *window) {
    return window && [[window title] isEqualToString:@"Edit appointment"];
}

static NSString *lmFormatClockMinutes(int totalMinutes) {
    int clamped=totalMinutes%1440;
    if (clamped<0) clamped+=1440;
    int h24=clamped/60, m=clamped%60;
    int h12=h24%12;
    if (h12==0) h12=12;
    return [NSString stringWithFormat:@"%d:%02d %@",h12,m,(h24>=12)?@"PM":@"AM"];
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
    [field setDrawsBackground:YES];
    [field setBackgroundColor:bg];
    [field setTextColor:fg];
    // The active field draws through the window's shared editor.
    NSWindow *window=[field window];
    NSTextView *editor=[window isVisible]?(NSTextView *)[field currentEditor]:nil;
    if ([editor isKindOfClass:[NSTextView class]] && [editor window]==window) {
        [editor setBackgroundColor:bg];
        [editor setTextColor:fg];
        [editor setInsertionPointColor:fg];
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

@interface LMAppointmentTimeController : NSObject {
    NSWindow *window;
    NSSlider *timeSlider;
    NSSlider *durSlider;
    NSTextField *timeText;
    NSTextField *durText;
    NSButton *allDayBtn;
    NSButton *okBtn;
    id origAllDayTarget;
    SEL origAllDayAction;

    NSPopUpButton *hourPop;
    NSTextField *colonLabel;
    NSPopUpButton *minutePop;
    NSPopUpButton *periodPop;
    NSPopUpButton *durationPop;
    NSStepper *durationStepper;
    NSTextField *endLabel;
    BOOL syncing;
}
- (id)initWithWindow:(NSWindow *)win
          timeSlider:(NSSlider *)tSlider
           durSlider:(NSSlider *)dSlider
            timeText:(NSTextField *)tText
             durText:(NSTextField *)dText
              allDay:(NSButton *)allDay
                  ok:(NSButton *)ok;
- (BOOL)ownsView:(NSView *)view;
- (void)syncFromSliders;
- (void)applyTheme;
- (void)detach;
@end

@implementation LMAppointmentTimeController
- (NSPopUpButton *)makePopUp:(NSRect)frame action:(SEL)action {
    NSPopUpButton *pop=[[[LMChoice alloc] initWithFrame:frame pullsDown:NO] autorelease];
    [pop setFont:LMFont(12.5,NO)];
    [pop setTarget:self];
    [pop setAction:action];
    return pop;
}

- (NSTextField *)makeLabel:(NSRect)frame text:(NSString *)text align:(NSTextAlignment)align size:(CGFloat)size bold:(BOOL)bold {
    NSTextField *tf=[[[NSTextField alloc] initWithFrame:frame] autorelease];
    [tf setStringValue:text?:@""];
    [tf setEditable:NO];
    [tf setSelectable:NO];
    [tf setBezeled:NO];
    [tf setDrawsBackground:NO];
    [tf setAlignment:align];
    [tf setFont:LMFont(size,bold)];
    return tf;
}

- (id)initWithWindow:(NSWindow *)win
          timeSlider:(NSSlider *)tSlider
           durSlider:(NSSlider *)dSlider
            timeText:(NSTextField *)tText
             durText:(NSTextField *)dText
              allDay:(NSButton *)allDay
                  ok:(NSButton *)ok {
    if (!(self=[super init])) return nil;
    window=win;
    timeSlider=tSlider;
    durSlider=dSlider;
    timeText=tText;
    durText=dText;
    allDayBtn=allDay;
    okBtn=ok;

    // Preserve initial values before widening slider bounds for fine-grained sync.
    int initStartSecs=timeSlider?[timeSlider intValue]:(9*3600);
    int initDurSecs=durSlider?[durSlider intValue]:3600;
    if (timeSlider) {
        [timeSlider setAllowsTickMarkValuesOnly:NO];
        [timeSlider setMinValue:0];
        [timeSlider setMaxValue:86340];
        [timeSlider setIntValue:initStartSecs];
        [timeSlider setHidden:YES];
    }
    if (durSlider) {
        [durSlider setAllowsTickMarkValuesOnly:NO];
        [durSlider setMinValue:60];
        [durSlider setMaxValue:86400];
        [durSlider setIntValue:initDurSecs];
        [durSlider setHidden:YES];
    }
    if (timeText) [timeText setHidden:YES];
    if (durText) [durText setHidden:YES];

    if (allDayBtn && [allDayBtn target]!=self) {
        origAllDayTarget=[allDayBtn target];
        origAllDayAction=[allDayBtn action];
        [allDayBtn setTarget:self];
        [allDayBtn setAction:@selector(allDayToggled:)];
    }

    NSView *content=[window contentView];
    hourPop=[[self makePopUp:NSMakeRect(96,338,58,26) action:@selector(startTimeChanged:)] retain];
    for (int h=1;h<=12;h++) {
        [hourPop addItemWithTitle:[NSString stringWithFormat:@"%d",h]];
        [[hourPop lastItem] setTag:h];
    }
    [content addSubview:hourPop];

    colonLabel=[[self makeLabel:NSMakeRect(154,341,10,20) text:@":" align:NSCenterTextAlignment size:13 bold:YES] retain];
    [content addSubview:colonLabel];

    minutePop=[[self makePopUp:NSMakeRect(164,338,62,26) action:@selector(startTimeChanged:)] retain];
    for (int m=0;m<60;m+=5) {
        [minutePop addItemWithTitle:[NSString stringWithFormat:@"%02d",m]];
        [[minutePop lastItem] setTag:m];
    }
    [content addSubview:minutePop];

    periodPop=[[self makePopUp:NSMakeRect(232,338,68,26) action:@selector(startTimeChanged:)] retain];
    [periodPop addItemWithTitle:@"AM"];
    [[periodPop lastItem] setTag:0];
    [periodPop addItemWithTitle:@"PM"];
    [[periodPop lastItem] setTag:1];
    [content addSubview:periodPop];

    durationPop=[[self makePopUp:NSMakeRect(96,304,138,26) action:@selector(durationPopChanged:)] retain];
    static const int presets[]={15,30,45,60,75,90,120,150,180,240,360,480,720,1440};
    for (NSUInteger i=0;i<sizeof(presets)/sizeof(presets[0]);i++) {
        [durationPop addItemWithTitle:lmFormatDurationMinutes(presets[i])];
        [[durationPop lastItem] setTag:presets[i]];
    }
    [content addSubview:durationPop];

    durationStepper=[[LMAppointmentStepper alloc] initWithFrame:NSMakeRect(240,304,20,26)];
    [durationStepper setMinValue:15];
    [durationStepper setMaxValue:1440];
    [durationStepper setIncrement:15];
    [durationStepper setValueWraps:NO];
    [durationStepper setAutorepeat:YES];
    [durationStepper setTarget:self];
    [durationStepper setAction:@selector(durationStepperChanged:)];
    [content addSubview:durationStepper];

    endLabel=[[self makeLabel:NSMakeRect(268,307,149,20) text:@"" align:NSRightTextAlignment size:12 bold:NO] retain];
    [content addSubview:endLabel];

    [self syncFromSliders];
    return self;
}

- (void)dealloc {
    [self detach];
    [hourPop release];
    [colonLabel release];
    [minutePop release];
    [periodPop release];
    [durationPop release];
    [durationStepper release];
    [endLabel release];
    [super dealloc];
}

- (BOOL)ownsView:(NSView *)view {
    return view==hourPop || view==colonLabel || view==minutePop || view==periodPop ||
           view==durationPop || view==durationStepper || view==endLabel;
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
    if (minutes>1440) minutes=1440;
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
    int h12=(int)[[hourPop selectedItem] tag];
    if (h12<1 || h12>12) h12=9;
    int m=(int)[[minutePop selectedItem] tag];
    if (m<0 || m>59) m=0;
    BOOL pm=([[periodPop selectedItem] tag]==1);
    return ((h12%12)+(pm?12:0))*60+m;
}

- (int)selectedDurationMinutes {
    int d=(int)[[durationPop selectedItem] tag];
    return (d>=1 && d<=1440)?d:60;
}

- (void)updateEndLabelAndState {
    BOOL allDay=(allDayBtn && [allDayBtn state]==NSOnState);
    BOOL editable=(!okBtn || [okBtn isEnabled]);
    BOOL timeEnabled=(editable && !allDay);

    [hourPop setEnabled:timeEnabled];
    [minutePop setEnabled:timeEnabled];
    [periodPop setEnabled:timeEnabled];
    [durationPop setEnabled:timeEnabled];
    [durationStepper setEnabled:timeEnabled];
    if (timeSlider) [timeSlider setEnabled:timeEnabled];
    if (durSlider) [durSlider setEnabled:timeEnabled];

    if (allDay) {
        [endLabel setStringValue:@"All day"];
    } else {
        int startMin=[self selectedStartMinutes];
        int durMin=[self selectedDurationMinutes];
        int endTotal=startMin+durMin;
        int dayDelta=endTotal/1440;
        NSString *endClock=lmFormatClockMinutes(endTotal);
        if (dayDelta>0)
            [endLabel setStringValue:[NSString stringWithFormat:@"Ends %@ (+%dd)",endClock,dayDelta]];
        else
            [endLabel setStringValue:[NSString stringWithFormat:@"Ends %@",endClock]];
    }
    [self applyTheme];
}

- (void)applyTheme {
    BOOL allDay=(allDayBtn && [allDayBtn state]==NSOnState);
    BOOL editable=(!okBtn || [okBtn isEnabled]);
    BOOL timeEnabled=(editable && !allDay);
    LMPalette pal=LMPaletteCurrent();
    NSColor *labelCol=timeEnabled?LMColorMuted():LMRawColor(pal.disabledText);
    [colonLabel setTextColor:labelCol];
    [endLabel setTextColor:labelCol];
    refreshPopUpChevron(hourPop);
    refreshPopUpChevron(minutePop);
    refreshPopUpChevron(periodPop);
    refreshPopUpChevron(durationPop);
    [durationStepper setNeedsDisplay:YES];
    [colonLabel setNeedsDisplay:YES];
    [endLabel setNeedsDisplay:YES];
}

- (void)syncFromSliders {
    if (syncing) return;
    syncing=YES;
    int startSecs=timeSlider?[timeSlider intValue]:(9*3600);
    int durSecs=durSlider?[durSlider intValue]:3600;
    int startMin=(startSecs+30)/60;
    if (startMin<0) startMin=0;
    if (startMin>1439) startMin=1439;
    int h24=startMin/60, m=startMin%60;
    int h12=h24%12;
    if (h12==0) h12=12;
    int pm=(h24>=12)?1:0;
    int durMin=(durSecs+30)/60;
    if (durMin<1) durMin=15;
    if (durMin>1440) durMin=1440;

    [hourPop selectItemWithTag:h12];
    [self selectMinute:m];
    [periodPop selectItemWithTag:pm];
    [self selectDurationMinutes:durMin];
    [self updateEndLabelAndState];
    BOOL allDay=(allDayBtn && [allDayBtn state]==NSOnState);
    CalendarLog(@"Calendar appointment opened: %@ (%@)%@",
        lmFormatClockMinutes(startMin), lmFormatDurationMinutes(durMin), allDay?@" [All day]":@"");
    syncing=NO;
}

- (void)syncToSliders {
    int startMin=[self selectedStartMinutes];
    int durMin=[self selectedDurationMinutes];
    int startSecs=startMin*60;
    int durSecs=durMin*60;
    if (timeSlider) {
        [timeSlider setIntValue:startSecs];
        if (timeText) [timeText takeFloatValueFrom:timeSlider];
    }
    if (durSlider) {
        [durSlider setIntValue:durSecs];
        if (durText) [durText takeFloatValueFrom:durSlider];
    }
    [self updateEndLabelAndState];
    CalendarLog(@"Calendar appointment time: %@ (%@)",lmFormatClockMinutes(startMin),lmFormatDurationMinutes(durMin));
}

- (void)startTimeChanged:(id)sender {
    if (syncing) return;
    [self syncToSliders];
}

- (void)durationPopChanged:(id)sender {
    if (syncing) return;
    [durationStepper setIntValue:MAX(15,[self selectedDurationMinutes])];
    [self syncToSliders];
}

- (void)durationStepperChanged:(id)sender {
    if (syncing) return;
    int mins=[durationStepper intValue];
    [self selectDurationMinutes:mins];
    [self syncToSliders];
}

- (void)allDayToggled:(id)sender {
    if (origAllDayTarget && origAllDayAction) {
        [origAllDayTarget performSelector:origAllDayAction withObject:sender];
    }
    [self updateEndLabelAndState];
    CalendarLog(@"Calendar appointment all-day: %@",([allDayBtn state]==NSOnState)?@"ON":@"OFF");
}

- (void)detach {
    if (allDayBtn && [allDayBtn target]==self) {
        [allDayBtn setTarget:origAllDayTarget];
        [allDayBtn setAction:origAllDayAction];
    }
    [hourPop setTarget:nil];
    [minutePop setTarget:nil];
    [periodPop setTarget:nil];
    [durationPop setTarget:nil];
    [durationStepper setTarget:nil];
    [hourPop removeFromSuperview];
    [colonLabel removeFromSuperview];
    [minutePop removeFromSuperview];
    [periodPop removeFromSuperview];
    [durationPop removeFromSuperview];
    [durationStepper removeFromSuperview];
    [endLabel removeFromSuperview];
    window=nil;
    timeSlider=nil;
    durSlider=nil;
    timeText=nil;
    durText=nil;
    allDayBtn=nil;
    okBtn=nil;
    origAllDayTarget=nil;
    origAllDayAction=NULL;
}
@end

static void cleanupAppointmentWindow(NSWindow *window) {
    if (!window) return;
    NSValue *key=[NSValue valueWithPointer:window];
    LMAppointmentTimeController *tc=[appointmentTimeControllers() objectForKey:key];
    if (tc) {
        [tc detach];
        [appointmentTimeControllers() removeObjectForKey:key];
    }
    [styledAppointmentWindows() removeObject:key];
    if (isAppointmentWindow(window)) {
        // End any active field editor cleanly so closed/hidden dialogs never keep
        // a stale _text_object when live Light/Dark updates traverse open windows.
        [window makeFirstResponder:nil];
        [window endEditingFor:nil];
    }
}

static void styleAppointmentWindow(NSWindow *window, BOOL allowHidden) {
    if (!isAppointmentWindow(window)) return;
    if (!allowHidden && ![window isVisible]) return;
    NSView *content=[window contentView];
    if (!content) return;
    NSValue *key=[NSValue valueWithPointer:window];
    NSMutableSet *styled=styledAppointmentWindows();
    BOOL firstLayout=(![styled containsObject:key]);
    if (firstLayout) [styled addObject:key];

    LMAppointmentTimeController *tc=[appointmentTimeControllers() objectForKey:key];

    NSColor *winBg=LMColorWindowBg();
    NSColor *fieldBg=LMColorSurfaceBg();
    NSColor *inkColor=LMColorInk();
    NSColor *mutedColor=LMColorMuted();
    [window setBackgroundColor:winBg];

    NSSlider *timeSlider=nil, *durSlider=nil;
    NSTextField *timeText=nil, *durText=nil;
    NSButton *allDayBtn=nil, *okBtn=nil;

    id editor=[window windowController];
    Class editorCls=NSClassFromString(@"AppointmentEditor");
    if (editor && editorCls && [editor isKindOfClass:editorCls]) {
        id v=nil;
        v=[editor valueForKey:@"time"];
        if ([v isKindOfClass:[NSSlider class]]) timeSlider=(NSSlider *)v;
        v=[editor valueForKey:@"duration"];
        if ([v isKindOfClass:[NSSlider class]]) durSlider=(NSSlider *)v;
        v=[editor valueForKey:@"timeText"];
        if ([v isKindOfClass:[NSTextField class]]) timeText=(NSTextField *)v;
        v=[editor valueForKey:@"durationText"];
        if ([v isKindOfClass:[NSTextField class]]) durText=(NSTextField *)v;
        v=[editor valueForKey:@"allDay"];
        if ([v isKindOfClass:[NSButton class]]) allDayBtn=(NSButton *)v;
        v=[editor valueForKey:@"ok"];
        if ([v isKindOfClass:[NSButton class]]) okBtn=(NSButton *)v;
    }

    for (NSView *view in [NSArray arrayWithArray:[content subviews]]) {
        if (tc && [tc ownsView:view]) continue;
        NSRect f=[view frame];
        if ([view isKindOfClass:[NSScrollView class]]) {
            NSScrollView *sv=(NSScrollView *)view;
            if (firstLayout) [sv setFrame:NSMakeRect(96,48,321,142)];
            themeAppointmentTextView(sv);
        } else if ([view isKindOfClass:[NSPopUpButton class]]) {
            NSPopUpButton *pop=(NSPopUpButton *)view;
            SEL act=[pop action];
            if (firstLayout) {
                if (sel_isEqual(act,@selector(selectFrequency:))) [pop setFrame:NSMakeRect(96,236,108,26)];
                else [pop setFrame:NSMakeRect(96,201,214,26)];
                [pop setFont:LMFont(12.5,NO)];
            }
            refreshPopUpChevron(pop);
        } else if ([view isKindOfClass:[NSButton class]]) {
            NSButton *btn=(NSButton *)view;
            SEL act=[btn action];
            if (sel_isEqual(act,@selector(toggleAllDay:)) || sel_isEqual(act,@selector(allDayToggled:))) {
                if (!allDayBtn) allDayBtn=btn;
                if (firstLayout) [btn setFrame:NSMakeRect(338,340,79,22)];
                refreshSwitchButton(btn,@"All day");
            } else if (sel_isEqual(act,@selector(toggleUntil:))) {
                if (firstLayout) [btn setFrame:NSMakeRect(214,238,64,22)];
                refreshSwitchButton(btn,@"Until");
            } else if (sel_isEqual(act,@selector(validate:))) {
                if (!okBtn) okBtn=btn;
                // Keep Save button covering (378, 389) top-down for automated test compatibility.
                if (firstLayout) {
                    [btn setFrame:NSMakeRect(334,8,83,28)];
                    [btn setTitle:@"Save"];
                    [btn setFont:LMFont(13,YES)];
                    [btn setKeyEquivalent:@"\r"];
                    [btn setImagePosition:NSNoImage];
                    [btn setImage:nil];
                }
                [btn setNeedsDisplay:YES];
            } else if (sel_isEqual(act,@selector(cancel:))) {
                if (firstLayout) {
                    [btn setFrame:NSMakeRect(242,8,84,28)];
                    [btn setTitle:@"Cancel"];
                    [btn setFont:LMFont(13,NO)];
                    [btn setKeyEquivalent:@"\033"];
                }
                [btn setNeedsDisplay:YES];
            } else if (sel_isEqual(act,@selector(editAlarms:))) {
                if (firstLayout) {
                    [btn setFrame:NSMakeRect(318,201,99,26)];
                    [btn setTitle:@"Alarms…"];
                    [btn setFont:LMFont(12.5,NO)];
                }
                [btn setNeedsDisplay:YES];
            }
        } else if ([view isKindOfClass:[NSSlider class]]) {
            NSSlider *sl=(NSSlider *)view;
            if (!timeSlider && f.origin.y>=335) timeSlider=sl;
            else if (!durSlider && f.origin.y<335) durSlider=sl;
            [sl setHidden:YES];
        } else if ([view isKindOfClass:[NSTextField class]]) {
            NSTextField *tf=(NSTextField *)view;
            if (![tf isEditable] && ![tf isBezeled]) {
                NSString *s=[tf stringValue]?:@"";
                if (firstLayout) {
                    if ([s hasPrefix:@"Summary"] || [s isEqualToString:@"Title"]) { [tf setStringValue:@"Title"]; [tf setFrame:NSMakeRect(12,375,76,20)]; [tf setAlignment:NSRightTextAlignment]; [tf setFont:LMFont(12.5,YES)]; }
                    else if ([s hasPrefix:@"Time"] || [s isEqualToString:@"Starts"]) { [tf setStringValue:@"Starts"]; [tf setFrame:NSMakeRect(12,341,76,20)]; [tf setAlignment:NSRightTextAlignment]; [tf setFont:LMFont(12.5,YES)]; }
                    else if ([s hasPrefix:@"Duration"]) { [tf setStringValue:@"Duration"]; [tf setFrame:NSMakeRect(12,307,76,20)]; [tf setAlignment:NSRightTextAlignment]; [tf setFont:LMFont(12.5,YES)]; }
                    else if ([s hasPrefix:@"hour"] || [s isEqualToString:@"hrs"]) { [tf setHidden:YES]; continue; }
                    else if ([s hasPrefix:@"Location"]) { [tf setStringValue:@"Location"]; [tf setFrame:NSMakeRect(12,273,76,20)]; [tf setAlignment:NSRightTextAlignment]; [tf setFont:LMFont(12.5,YES)]; }
                    else if ([s hasPrefix:@"Repeat"]) { [tf setStringValue:@"Repeat"]; [tf setFrame:NSMakeRect(12,239,76,20)]; [tf setAlignment:NSRightTextAlignment]; [tf setFont:LMFont(12.5,YES)]; }
                    else if ([s hasPrefix:@"Store"] || [s isEqualToString:@"Calendar"]) { [tf setStringValue:@"Calendar"]; [tf setFrame:NSMakeRect(12,204,76,20)]; [tf setAlignment:NSRightTextAlignment]; [tf setFont:LMFont(12.5,YES)]; }
                    else if ([s hasPrefix:@"Description"] || [s isEqualToString:@"Notes"]) { [tf setStringValue:@"Notes"]; [tf setFrame:NSMakeRect(12,168,76,20)]; [tf setAlignment:NSRightTextAlignment]; [tf setFont:LMFont(12.5,YES)]; }
                }
                if ([tf isHidden]) continue;
                [tf setDrawsBackground:NO];
                [tf setTextColor:mutedColor];
                [tf setNeedsDisplay:YES];
            } else if (![tf isEditable]) {
                if (!timeText && f.origin.y>=335) timeText=tf;
                else if (!durText && f.origin.y<335) durText=tf;
                [tf setHidden:YES];
            } else {
                if (firstLayout) {
                    if (f.origin.y>=360) {
                        [tf setFrame:NSMakeRect(96,372,321,26)];
                        [tf setFont:LMFont(13,NO)];
                    } else if (f.origin.y>=270) {
                        [tf setFrame:NSMakeRect(96,270,321,26)];
                        [tf setFont:LMFont(13,NO)];
                    } else {
                        [tf setFrame:NSMakeRect(280,236,137,26)];
                        [tf setFont:LMFont(12.5,NO)];
                    }
                }
                if ([tf isHidden]) continue;
                themeAppointmentField(tf,fieldBg,inkColor);
            }
        }
    }

    if (firstLayout && !tc && (timeSlider || durSlider)) {
        tc=[[[LMAppointmentTimeController alloc] initWithWindow:window
            timeSlider:timeSlider durSlider:durSlider
            timeText:timeText durText:durText
            allDay:allDayBtn ok:okBtn] autorelease];
        if (tc) [appointmentTimeControllers() setObject:tc forKey:key];
    } else if (tc) {
        [tc applyTheme];
    }
    [content setNeedsDisplay:YES];
}

static NSInteger (*origRunModalForWindow)(id, SEL, NSWindow *);
static NSInteger lmRunModalForWindow(id self, SEL _cmd, NSWindow *window) {
    styleAppointmentWindow(window,YES);
    NSInteger res=origRunModalForWindow(self,_cmd,window);
    if (isAppointmentWindow(window) && ![window isVisible]) {
        cleanupAppointmentWindow(window);
    }
    return res;
}

static void installAppointmentDialogHook(void) {
    static BOOL installed=NO;
    if (installed) return;
    installed=YES;
    Method m=class_getInstanceMethod([NSApplication class],@selector(runModalForWindow:));
    if (m) {
        origRunModalForWindow=(NSInteger (*)(id, SEL, NSWindow *))method_getImplementation(m);
        method_setImplementation(m,(IMP)lmRunModalForWindow);
    }
}

// ---- Event editor for online calendars (and local creation beside them) ----

@interface AgendaEditorView : NSView
@end
@implementation AgendaEditorView
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    id responder=[[self window] firstResponder];
    if ([responder isKindOfClass:[LMChoiceMenu class]] || [responder isKindOfClass:[LMDatePicker class]]) {
        [responder keyDown:event];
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
    NSTextField *field=[[[NSTextField alloc] initWithFrame:frame] autorelease];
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
    for (int h=1;h<=12;h++) { [hour addItemWithTitle:[NSString stringWithFormat:@"%d",h]]; [[hour lastItem] setTag:h]; }
    for (int m=0;m<60;m+=5) { [minute addItemWithTitle:[NSString stringWithFormat:@"%02d",m]]; [[minute lastItem] setTag:m]; }
    [period addItemWithTitle:@"AM"]; [[period lastItem] setTag:0];
    [period addItemWithTitle:@"PM"]; [[period lastItem] setTag:1];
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
    int h24=(int)[date hourOfDay], h12=h24%12;
    [hour selectItemWithTag:h12==0?12:h12];
    [self selectMinute:(int)[date minuteOfHour] in:minute];
    [period selectItemWithTag:h24>=12?1:0];
}

#include "AgendaTime.inc"

- (id)initWithSurface:(AgendaSurface *)owner item:(AgendaItem *)event day:(NSCalendarDate *)day minute:(NSInteger)minute {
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
    labels=[[NSMutableArray alloc] init];
    chrome=[[NSMutableArray alloc] init];

    BOOL hasDetail=[[event notes] length]>0;
    CGFloat height=hasDetail?464:412;
    window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,470,height)
        styleMask:NSTitledWindowMask|NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setTitle:!event?@"New event":readOnly?@"Event details":@"Edit event"];
    [window setDelegate:(id)self];
    NSView *content=[[[AgendaEditorView alloc] initWithFrame:NSMakeRect(0,0,470,height)] autorelease];
    [window setContentView:content];

    NSString *names[]={@"Title",@"Calendar",@"",@"Starts",@"Ends",@"Location"};
    CGFloat rows[]={20,56,0,128,164,202};
    for (int i=0;i<6;i++) {
        if (!rows[i] || ![names[i] length]) continue;
        NSTextField *label=[self labelAt:NSMakeRect(10,rows[i]+4,80,20) text:names[i] align:NSRightTextAlignment bold:YES];
        [content addSubview:label]; [labels addObject:label];
    }

    titleField=[self fieldAt:NSMakeRect(98,20,318,26) text:[event summary]];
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

    CGFloat by=height-46;
    cancelButton=[[[NSButton alloc] initWithFrame:NSMakeRect(238,by,84,28)] autorelease];
    [cancelButton setTitle:readOnly?@"Close":@"Cancel"]; [cancelButton setKeyEquivalent:@"\033"];
    [cancelButton setTarget:self]; [cancelButton setAction:@selector(cancel:)];
    [content addSubview:cancelButton];
    saveButton=[[[NSButton alloc] initWithFrame:NSMakeRect(332,by,84,28)] autorelease];
    [saveButton setTitle:@"Save"]; [saveButton setKeyEquivalent:@"\r"];
    [saveButton setTarget:self]; [saveButton setAction:@selector(save:)];
    [saveButton setEnabled:!readOnly];
    if (readOnly) [saveButton setHidden:YES];
    [content addSubview:saveButton];
    if ([event isOnline] && !readOnly) {
        deleteButton=[[[NSButton alloc] initWithFrame:NSMakeRect(16,by,84,28)] autorelease];
        [deleteButton setTitle:@"Delete"];
        [deleteButton setTarget:self]; [deleteButton setAction:@selector(remove:)];
        [content addSubview:deleteButton];
    }

    [self seedControls];
    [self applyTheme];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
#ifdef CALENDAR_DELIVERY_FIXTURE
    [savedInvitation release]; [remainingGuests release]; [guestResults release];
#endif
    [source release]; [baseAccount release]; [baseLocal release];
    [item release]; [targets release]; [seedDay release]; [window release]; [labels release]; [chrome release]; [lastStart release];
    [super dealloc];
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
        NSInteger minute=seedMinute>=0?seedMinute:(getenv("LUMEN_CALENDAR_TEST_DATE")?10*60:(NSInteger)([[NSCalendarDate calendarDate] hourOfDay]*60+60));
        if (minute>=23*60) minute=23*60;
        minute=(minute/30)*30;
        start=atDate(seedDay,[seedDay dayOfMonth],(int)(minute/60),(int)(minute%60));
        end=[start dateByAddingYears:0 months:0 days:0 hours:1 minutes:0 seconds:0];
    }
    syncing=YES;
    [allDayButton setState:allDay?NSOnState:NSOffState];
    [startDayField setStringValue:isoDay(start)];
    [endDayField setStringValue:isoDay(end)];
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
        [pop setHidden:allDay];
    }
    [self applyTheme];
}

- (void)applyTheme {
    NSColor *bg=LMColorSurfaceBg(), *fg=LMColorInk(), *dim=LMColorMuted();
    [window setBackgroundColor:LMColorWindowBg()];
    for (NSTextField *label in labels) { [label setTextColor:dim]; [label setNeedsDisplay:YES]; }
    [detailLabel setTextColor:fg];
    for (NSTextField *field in [NSArray arrayWithObjects:titleField,locationField,startDayField,endDayField,nil]) {
        themeAppointmentField(field,bg,fg);
    }
    for (NSPopUpButton *pop in [NSArray arrayWithObjects:zonePop,calendarPop,startHour,startMinute,startPeriod,endHour,endMinute,endPeriod,nil])
        refreshPopUpChevron(pop);
    refreshSwitchButton(allDayButton,@"All day");
    [[window contentView] setNeedsDisplay:YES];
}

- (void)appearanceChanged:(NSNotification *)note { [self applyTheme]; }

- (void)show {
    [[LMLifetime shared] openWindow:window];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:titleField];
    CalendarLog(@"Calendar editor time: %@ %@",isoMoment(lastStart),[[self zone] name]);
    CalendarLog(@"Calendar editor opened: %@",item?[item summary]:@"new event");
}

- (void)bringToFront { [window makeKeyAndOrderFront:nil]; }

- (void)close {
    // A real close tears down the shared field editor's undo session.
    // Merely hiding the window leaves that session pointing at a dead view.
    if (window) [window close];
}

- (void)windowWillClose:(NSNotification *)note {
    if ([note object]!=window) return;
    NSWindow *closing=window;
    window=nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [closing setDelegate:nil];
    [startDayField setDelegate:nil]; [endDayField setDelegate:nil];
    [closing makeFirstResponder:nil];
    [closing endEditingFor:nil];
    [[LMLifetime shared] retireWindow:closing];
    [closing autorelease];
    AgendaSurface *owner=surface;
    surface=nil;
    [owner editorClosed:self];
}

// Open event editors require explicit Save or Cancel before ending the session.
- (BOOL)lumenPrepareSessionExit { return NO; }
- (BOOL)windowShouldClose:(id)sender { return !saving; }
- (void)cancel:(id)sender { if (!saving) [self close]; }

- (void)calendarChanged:(id)sender {}

- (void)allDayChanged:(id)sender {
    [self zoneChanged:sender];
    [self updateEnabled];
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
    [endDayField setStringValue:isoDay(moved)];
    [self setTimeOf:moved hour:endHour minute:endMinute period:endPeriod];
    [self refreshOffsets:NO preserving:moved];
    syncing=NO;
}

- (void)endChanged:(id)sender { if (sender!=endFold) [self refreshOffsets:NO preserving:nil]; }

- (void)controlTextDidEndEditing:(NSNotification *)note {
    if ([note object]==startDayField) [self startChanged:nil];
    if ([note object]==endDayField) [self endChanged:nil];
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
    [messageLabel setTextColor:failed?LMRawColor(0xd63e4c):LMColorMuted()];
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
    NSString *title; NSCalendarDate *start, *end; BOOL allDay;
    NSString *problem=[self gather:&title start:&start end:&end allDay:&allDay];
    if (problem) { CalendarLog(@"Calendar validation: %@",problem); [self setBusy:NO message:problem failed:YES]; return; }
    NSString *location=[[locationField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!item && [calendarPop indexOfSelectedItem]<0) { [self setBusy:NO message:@"Choose a writable calendar." failed:YES]; return; }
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
        && [start isEqual:[item start]] && minutes==[item durationMinutes]) { [self close]; return; }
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
            [ev setAllDay:allDay]; [(NSObject *)ev setDuration:minutes];
            if (![surface replaceLocal:original with:ev inStore:target->store]) {
                [self setBusy:NO message:@"Couldn’t save. Check storage and retry this draft." failed:YES]; return;
            }
            [surface recordChange:ev previous:detach?nil:baseLocal name:detach?@"Edit Occurrence":@"Edit Event"];
            [surface selectDay:midnight(local) event:[AgendaItem localEvent:ev]];
        } else if (![surface createLocalEventIn:target title:title start:local minutes:minutes allDay:allDay location:location]) {
            [self setBusy:NO message:@"The calendar could not store this event." failed:YES]; return;
        }
        [self rememberZone:start forItem:[surface selectedEvent]];
        [self close]; return;
    }
    NSArray *values=[NSArray arrayWithObjects:title,allDay?isoDay(start):isoMoment(start),allDay?isoDay(end):isoMoment(end),location,nil];
    [self setBusy:YES message:@"Saving…" failed:NO];
    [[surface accounts] writeCalendar:target action:item?@"edit":@"create" item:item values:values target:self selector:@selector(writeFinished:)];
}

- (void)remove:(id)sender {
    if (saving || !item || readOnly || [[surface accounts] deletePending]) return;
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
#ifdef CALENDAR_DELIVERY_FIXTURE
    if ([self offerFixtureUpdate:reply]) return;
#endif
    [self close];
    [owner showToast:[status isKindOfClass:[NSString class]]&&[status length]?status:@"Change sent to the calendar." error:NO];
}
@end

@interface AgendaDemo : NSObject
@end

@implementation AgendaDemo
- (id)init {
    if ((self=[super init])) {
        NSNotificationCenter *nc=[NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(started:)
            name:NSApplicationDidFinishLaunchingNotification object:nil];
        [nc addObserver:self selector:@selector(windowBecameKey:)
            name:NSWindowDidBecomeKeyNotification object:nil];
        [nc addObserver:self selector:@selector(windowWillClose:)
            name:NSWindowWillCloseNotification object:nil];
        [nc addObserver:self selector:@selector(appearanceDidChange:)
            name:LMAppearanceDidChangeNotification object:nil];
        installAppointmentDialogHook();
    }
    return self;
}
- (void)windowBecameKey:(NSNotification *)note {
    styleAppointmentWindow([note object],NO);
}
- (void)windowWillClose:(NSNotification *)note {
    cleanupAppointmentWindow([note object]);
}
- (void)appearanceDidChange:(NSNotification *)note {
    for (NSWindow *w in [NSArray arrayWithArray:[NSApp windows]]) {
        if ([w isVisible]) styleAppointmentWindow(w,NO);
    }
}
- (void)started:(NSNotification *)note {
    [self performSelector:@selector(install) withObject:nil afterDelay:.1];
}
- (void)install {
    id controller=[NSApp delegate];
    NSWindow *window=[controller valueForKey:@"window"];
    id manager=[NSClassFromString(@"StoreManager") globalManager];
    NSCalendarDate *today=[NSCalendarDate calendarDate];
    if (getenv("LUMEN_CALENDAR_TEST_DATE"))
        today=[NSCalendarDate dateWithYear:2026 month:12 day:14 hour:0 minute:0 second:0
          timeZone:[NSTimeZone localTimeZone]];
#ifdef CALENDAR_TEST_FIXTURES
    if (getenv("LUMEN_CALENDAR_CIVIL_DAY")) today=parseDay([NSString stringWithUTF8String:getenv("LUMEN_CALENDAR_CIVIL_DAY")]);
    if (getenv("LUMEN_CALENDAR_SERIES")) {
        id store=[manager defaultStore];
        if (![store elementWithUID:@"sample-series"]) {
            id ev=[[NSClassFromString(@"Event") alloc] initWithStartDate:agendaDate(atDate(today,12,11,0),YES)
                duration:60 title:@"Five sessions"];
            [ev setUID:@"sample-series"];
            id alarm=[NSClassFromString(@"Alarm") alarm];
            [alarm setRelativeTrigger:-900]; [ev addAlarm:alarm];
            [ev setRRule:[[[NSClassFromString(@"RecurrenceRule") alloc] initWithFrequency:3 count:5] autorelease]];
            [store add:ev]; [manager synchronise]; [ev release];
        }
    }
#endif
    today=atDate(today,[today dayOfMonth],0,0);
    if (!getenv("LUMEN_PERSONAL")) seedCalendars(manager,atDate(today,1,0,0));
    NSRect screen=[[window screen] visibleFrame];
    // SimpleAgenda maps its stock window while it finishes launching. Recreate
    // its final native toplevel only after the replacement surface is ready.
    BOOL native=getenv("LUMEN_NATIVE")!=NULL;
    if (native) [window orderOut:nil];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,360)];
    [window setContentSize:NSMakeSize(MIN(1260,NSWidth(screen)-36),MIN(790,NSHeight(screen)-105))];
    [window setResizeIncrements:NSMakeSize(1,1)];
    NSView *root=[window contentView];
    for (NSView *view in [root subviews]) [view setHidden:YES];
    AgendaSurface *surface=[[[AgendaSurface alloc] initWithFrame:[root bounds] controller:controller
      manager:manager day:today] autorelease];
    [surface setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [root addSubview:surface];
#ifdef CALENDAR_TEST_FIXTURES
    if (getenv("LUMEN_CALENDAR_ALARM_TEST")) [surface testReminders];
    if (getenv("LUMEN_CALENDAR_SERIES")) {
        [surface testSeriesAlarm];
        for (NSInteger i=-2;i<=2;i++) {
            NSArray *events=[surface eventsOn:shift(today,0,i)];
            CalendarLog(@"Series day %ld count %lu: %@",(long)i+3,(unsigned long)[events count],[[events firstObject] summary]);
        }
    }
#endif
    [surface connectMenu:[NSApp mainMenu]];
    [surface addCalendarMenu];
    [window setTitle:@"Calendar — SimpleAgenda"];
    [LMGoogleView install:@"calendar" title:@"Google Calendar"];
    [LMHeaderClass() attachTo:surface title:@"Calendar" menuX:208];
    [[LMLifetime shared] openWindow:window];
    if (![[LMLifetime shared] handleTerminationOnMainThread])
        CalendarLog(@"Calendar could not install main-thread termination handling");
    [window setInitialFirstResponder:surface];
    [window makeFirstResponder:surface];
    [window center];
    [window makeKeyAndOrderFront:nil];
}
@end
