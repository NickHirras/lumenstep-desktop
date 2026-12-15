// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>
#import "../kit/LumenKit.h"
#import "../kit/GoogleView.h"

// The Debian app owns the event model, stores, alarms, selection and editor.
@interface NSObject (SimpleAgendaAPI)
+ (id)globalManager;
+ (id)alarm;
+ (id)editAlarms:(NSArray *)alarms;
+ (id)dateWithCalendarDate:(NSCalendarDate *)date withTime:(BOOL)time;
- (id)initWithStartDate:(id)date duration:(int)minutes title:(NSString *)title;
- (NSSet *)visibleAppointmentsForDay:(id)date;
- (id)storeForName:(NSString *)name;
- (void)synchronise;
- (void)add:(id)event;
- (void)remove:(id)event;
- (void)update:(id)event;
- (void)setAllDay:(BOOL)allDay;
- (BOOL)allDay;
- (void)setDuration:(int)minutes;
- (id)store;
- (BOOL)displayed;
- (void)setDisplayed:(BOOL)value;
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
static const CGFloat side=233, gridTop=150, timeGutter=58, hourHeight=56;

typedef enum { AgendaMonthView=0, AgendaWeekView=1, AgendaDayView=2 } AgendaViewMode;

static NSArray *calendarNames(void) {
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

static id agendaDate(NSCalendarDate *date, BOOL time) {
    return [NSClassFromString(@"Date") dateWithCalendarDate:date withTime:time];
}

static NSUInteger calendarIndex(id store) {
    NSUInteger index=[calendarNames() indexOfObject:[store description]];
    return index==NSNotFound?0:index;
}

typedef struct { int mark, fill, text, selected; } CalendarPalette;
static const CalendarPalette palettes[]={
    {0x507ed1,0xeaf1ff,0x2c5194,0xd8e6fc},
    {0xae67bd,0xf5eafa,0x704280,0xeedaf7},
    {0x3c9b81,0xe6f4ef,0x266e5b,0xd6ece4}
};

static NSString *reminderLabelForOffset(double seconds) {
    NSInteger mins=(NSInteger)llround(-seconds/60.0);
    if (mins<=0) return @"At start";
    if (mins%1440==0) return [NSString stringWithFormat:@"%ldd before",(long)(mins/1440)];
    if (mins%60==0) return [NSString stringWithFormat:@"%ldh before",(long)(mins/60)];
    return [NSString stringWithFormat:@"%ldm before",(long)mins];
}

static NSString *reminderCompact(id event) {
    if (!event || ![event hasAlarms]) return nil;
    NSArray *alarms=[event alarms];
    if (![alarms count]) return nil;
    id alarm=[alarms objectAtIndex:0];
    if ([alarm isAbsoluteTrigger]) return @"Alert";
    NSInteger mins=(NSInteger)llround(-[alarm relativeTrigger]/60.0);
    if (mins<=0) return @"At start";
    if (mins%1440==0) return [NSString stringWithFormat:@"%ldd",(long)(mins/1440)];
    if (mins%60==0) return [NSString stringWithFormat:@"%ldh",(long)(mins/60)];
    return [NSString stringWithFormat:@"%ldm",(long)mins];
}

static NSString *reminderSummary(id event) {
    if (!event || ![event hasAlarms]) return nil;
    NSArray *alarms=[event alarms];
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

static NSInteger eventReminderMinutes(id event) {
    if (!event || ![event hasAlarms]) return -1;
    NSArray *alarms=[event alarms];
    if (![alarms count]) return -1;
    id alarm=[alarms objectAtIndex:0];
    if ([alarm isAbsoluteTrigger]) return -2;
    return (NSInteger)llround(-[alarm relativeTrigger]/60.0);
}

static NSString *eventTime(id event) {
    if ([event allDay]) return @"All day";
    NSCalendarDate *start=[[event startDate] calendarDate];
    NSString *time=format(start,@"%I:%M %p");
    return [time hasPrefix:@"0"]?[time substringFromIndex:1]:time;
}

static int eventDuration(id event) {
    id v=[event valueForKey:@"duration"];
    return v?[v intValue]:0;
}

static NSString *eventLocation(id event) {
    id v=[event valueForKey:@"location"];
    return [v isKindOfClass:[NSString class]]?v:@"";
}

static NSString *eventTimeRange(id event) {
    if ([event allDay]) return @"All day";
    NSCalendarDate *start=[[event startDate] calendarDate];
    int dur=eventDuration(event);
    if (dur<=0) return eventTime(event);
    NSCalendarDate *end=[start dateByAddingYears:0 months:0 days:0 hours:0 minutes:dur seconds:0];
    NSString *s=format(start,@"%I:%M %p");
    NSString *e=format(end,@"%I:%M %p");
    if ([s hasPrefix:@"0"]) s=[s substringFromIndex:1];
    if ([e hasPrefix:@"0"]) e=[e substringFromIndex:1];
    return [NSString stringWithFormat:@"%@ – %@",s,e];
}

static NSString *eventNotes(id event) {
    id raw=[event text];
    if ([raw isKindOfClass:[NSAttributedString class]]) return [raw string];
    if ([raw isKindOfClass:[NSString class]]) return raw;
    return @"";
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
        id event=[[NSClassFromString(@"Event") alloc] initWithStartDate:agendaDate(start,!samples[i].allDay)
            duration:samples[i].duration title:title];
        [event setAllDay:samples[i].allDay];
        [event setLocation:[NSString stringWithUTF8String:samples[i].location]];
        if (samples[i].reminderMinutes>0) {
            id alarm=[NSClassFromString(@"Alarm") alarm];
            [alarm setRelativeTrigger:-(double)samples[i].reminderMinutes*60.0];
            [event addAlarm:alarm];
        }
        [[manager storeForName:[calendarNames() objectAtIndex:samples[i].calendar]] add:event];
        [event release];
    }
    [manager synchronise];
    [defaults setBool:YES forKey:@"LumenCalendarSeeded"];
    [defaults synchronize];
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

typedef enum { PreviousPeriod, NextPeriod, GoToday, NewEvent } AgendaAction;

@class AgendaSurface;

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

@interface AgendaSurface : NSView {
    id controller, manager;
    NSCalendarDate *today, *month, *selectedDay;
    id selectedEvent;
    AgendaViewMode viewMode;
    NSMutableArray *buttons;
    AgendaButton *reminderButton;
    NSScrollView *sidebarScroll, *timelineScroll;
    AgendaTimelineView *timelineView;
    AgendaRemindersPopover *remindersPopover;
    BOOL remindersOpen;
    id activeReminderEvent;
    NSString *activeReminderText;
}
- (id)initWithFrame:(NSRect)frame controller:(id)anApp manager:(id)aManager day:(NSCalendarDate *)day;
- (void)drawSidebarContent;
- (void)selectDay:(NSCalendarDate *)day event:(id)event;
- (void)setViewMode:(AgendaViewMode)mode;
- (AgendaViewMode)viewMode;
- (NSCalendarDate *)today;
- (NSCalendarDate *)selectedDay;
- (NSCalendarDate *)month;
- (id)selectedEvent;
- (id)controller;
- (id)manager;
- (NSArray *)eventsOn:(NSCalendarDate *)day;
- (NSArray *)timedEventsOn:(NSCalendarDate *)day;
- (NSArray *)allDayEventsOn:(NSCalendarDate *)day;
- (NSCalendarDate *)weekStartFor:(NSCalendarDate *)day;
- (NSArray *)upcomingRemindersLimit:(NSUInteger)limit;
- (void)applyReminderMinutes:(NSInteger)minutes toEvent:(id)event;
- (void)openCustomAlarmsForSelected:(id)sender;
- (void)closeRemindersPopover;
- (void)timelineSelectDay:(NSCalendarDate *)day event:(id)event clickCount:(NSInteger)clicks minute:(NSInteger)minute;
- (void)connectMenu:(NSMenu *)menu;
@end

static NSComparisonResult compareEvents(id a, id b, void *unused) {
    if ([a allDay]!=[b allDay]) return [a allDay]?NSOrderedAscending:NSOrderedDescending;
    NSComparisonResult order=[[[a startDate] calendarDate] compare:[[b startDate] calendarDate]];
    return order==NSOrderedSame?[[a summary] compare:[b summary]]:order;
}

typedef struct {
    id event;
    int startMin;
    int endMin;
    NSUInteger lane;
    NSUInteger laneCount;
} TimelineSlot;

static NSUInteger layoutTimedEvents(NSArray *events, TimelineSlot *slots, NSUInteger maxSlots) {
    NSUInteger count=MIN([events count], maxSlots);
    for (NSUInteger i=0;i<count;i++) {
        id ev=[events objectAtIndex:i];
        NSCalendarDate *sd=[[ev startDate] calendarDate];
        int start=(int)([sd hourOfDay]*60+[sd minuteOfHour]);
        int dur=eventDuration(ev);
        if (dur<25) dur=30;
        int end=MIN(24*60, start+dur);
        slots[i].event=ev;
        slots[i].startMin=start;
        slots[i].endMin=end;
        slots[i].lane=0;
        slots[i].laneCount=1;
    }
    NSUInteger i=0;
    while (i<count) {
        NSUInteger clusterEnd=i+1;
        int maxEnd=slots[i].endMin;
        while (clusterEnd<count && slots[clusterEnd].startMin<maxEnd) {
            if (slots[clusterEnd].endMin>maxEnd) maxEnd=slots[clusterEnd].endMin;
            clusterEnd++;
        }
        int laneEnds[16];
        NSUInteger numLanes=0;
        for (NSUInteger j=i;j<clusterEnd;j++) {
            NSUInteger chosen=numLanes;
            for (NSUInteger l=0;l<numLanes;l++) {
                if (laneEnds[l]<=slots[j].startMin) { chosen=l; break; }
            }
            if (chosen==numLanes && numLanes<16) numLanes++;
            if (chosen>=16) chosen=15;
            laneEnds[chosen]=slots[j].endMin;
            slots[j].lane=chosen;
        }
        for (NSUInteger j=i;j<clusterEnd;j++) slots[j].laneCount=MAX(1,numLanes);
        i=clusterEnd;
    }
    return count;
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
    for (NSUInteger c=0;c<cols;c++) {
        NSCalendarDate *day=[self dayForColumn:c];
        CGFloat x=timeGutter+c*colWidth;
        BOOL selected=sameDay(day,[surface selectedDay]);
        BOOL weekend=[day dayOfWeek]==0 || [day dayOfWeek]==6;
        if (cols==7 && selected) LMFill(NSMakeRect(x,0,colWidth,height),0xfff9fa,0);
        else if (cols==7 && weekend) LMFill(NSMakeRect(x,0,colWidth,height),0xfcfcfd,0);
    }

    // Hour & half-hour grid lines + gutter labels
    for (int h=0;h<24;h++) {
        CGFloat y=h*hourHeight;
        LMLine(timeGutter,y+.5,width,y+.5,rule,1);
        LMLine(timeGutter,y+hourHeight/2+.5,width,y+hourHeight/2+.5,0xf2f4f8,1);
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
    id sel=[surface selectedEvent];
    for (NSUInteger c=0;c<cols;c++) {
        NSCalendarDate *day=[self dayForColumn:c];
        NSArray *events=[surface timedEventsOn:day];
        TimelineSlot slots[64];
        NSUInteger n=layoutTimedEvents(events,slots,64);
        CGFloat colX=timeGutter+c*colWidth;
        for (NSUInteger i=0;i<n;i++) {
            id ev=slots[i].event;
            CalendarPalette pal=palettes[calendarIndex([ev store])];
            CGFloat laneW=(colWidth-10)/slots[i].laneCount;
            CGFloat ex=colX+5+slots[i].lane*laneW;
            CGFloat ew=MAX(24,laneW-(slots[i].laneCount>1?3:0));
            CGFloat ey=(slots[i].startMin/60.0)*hourHeight+1;
            CGFloat eh=MAX(24,((slots[i].endMin-slots[i].startMin)/60.0)*hourHeight-2);
            BOOL chosen=(ev==sel);
            NSRect card=NSMakeRect(ex,ey,ew,eh);
            if (chosen) LMFill(card,pal.mark,6);
            LMFill(chosen?NSInsetRect(card,1.5,1.5):card,chosen?pal.selected:pal.fill,chosen?5:6);
            LMFill(NSMakeRect(ex+3,ey+4,3.5,MAX(10,eh-8)),pal.mark,1.75);

            BOOL hasBell=[ev hasAlarms];
            NSString *remText=dayMode?reminderSummary(ev):nil;
            CGFloat remW=remText?72:0;
            CGFloat textX=ex+11, textW=ew-(hasBell?(26+remW):16);
            LMLabel([ev summary],textX,ey+4,textW,dayMode?12.5:11,YES,pal.text);
            if (hasBell) {
                if (remText && ew>180) LMLabel(remText,ex+ew-remW-16,ey+5,remW-2,10.5,YES,pal.mark);
                miniBell(ex+ew-15,ey+5,pal.mark);
            }
            if (eh>=36) {
                NSString *loc=eventLocation(ev);
                NSString *sub=dayMode?eventTimeRange(ev):eventTime(ev);
                if ([loc length]) sub=[NSString stringWithFormat:@"%@  ·  %@",sub,loc];
                LMLabel(sub,textX,ey+(dayMode?22:19),ew-16,dayMode?11:10,NO,muted);
            }
            if (dayMode && eh>=58) {
                NSString *storeName=[[ev store] description];
                NSString *rem=reminderSummary(ev);
                NSString *meta=rem?[NSString stringWithFormat:@"%@  ·  Reminder: %@",storeName,rem]:storeName;
                LMLabel(meta,textX,ey+39,ew-16,10.5,YES,pal.mark);
                NSString *notes=eventNotes(ev);
                if (eh>=80 && [notes length])
                    LMLabel(notes,textX,ey+57,ew-18,11,NO,ink);
            }
        }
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
    TimelineSlot slots[64];
    NSUInteger n=layoutTimedEvents(events,slots,64);
    CGFloat colX=timeGutter+col*colWidth;
    id hit=nil;
    for (NSUInteger i=0;i<n;i++) {
        CGFloat laneW=(colWidth-10)/slots[i].laneCount;
        CGFloat ex=colX+5+slots[i].lane*laneW;
        CGFloat ew=MAX(24,laneW-(slots[i].laneCount>1?3:0));
        CGFloat ey=(slots[i].startMin/60.0)*hourHeight+1;
        CGFloat eh=MAX(24,((slots[i].endMin-slots[i].startMin)/60.0)*hourHeight-2);
        if (NSPointInRect(pt,NSMakeRect(ex,ey,ew,eh))) { hit=slots[i].event; break; }
    }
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
    LMLabel(@"Reminders",16,13,180,14,YES,ink);
    LMFill(NSMakeRect(w-34,10,22,22),0xf2f4f8,6);
    glyph(CloseIcon,w-33,11,muted);
    LMLine(14,40,w-14,40,rule,1);

    id sel=[surface selectedEvent];
    CGFloat y=48;
    if (sel) {
        CalendarPalette pal=palettes[calendarIndex([sel store])];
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
            LMLabel(presetTitles[i],px+10,py+5,64,11,active,active?red:ink);
        }
        y+=72;
        LMFill(NSMakeRect(16,y,w-32,26),0xe3e7ee,6);
        LMFill(NSMakeRect(17,y+1,w-34,24),0xf8f9fc,5);
        LMLabel(@"Configure custom alarms…",28,y+6,w-56,11,YES,0x2c5194);
        y+=36;
    } else {
        LMLabel(@"Select an event to set a reminder.",16,y+4,w-32,11.5,NO,muted);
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
        id ev=[item objectForKey:@"event"];
        NSCalendarDate *day=[item objectForKey:@"day"];
        CalendarPalette pal=palettes[calendarIndex([ev store])];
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
    id sel=[surface selectedEvent];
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
        buttons=[NSMutableArray new];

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

        sidebarScroll=[[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [sidebarScroll setBorderType:NSNoBorder];
        [sidebarScroll setVerticalLineScroll:32];
        [sidebarScroll setDocumentView:[[[AgendaSidebar alloc] initWithFrame:NSZeroRect] autorelease]];
        [self addSubview:sidebarScroll];

        timelineView=[[[AgendaTimelineView alloc] initWithSurface:self] autorelease];
        timelineScroll=[[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [timelineScroll setBorderType:NSNoBorder];
        [timelineScroll setHasVerticalScroller:YES];
        [timelineScroll setHasHorizontalScroller:NO];
        [timelineScroll setAutohidesScrollers:NO];
        [timelineScroll setDrawsBackground:YES];
        [timelineScroll setBackgroundColor:LMColor(paper)];
        [timelineScroll setDocumentView:timelineView];
        [timelineScroll setHidden:YES];
        [self addSubview:timelineScroll];

        remindersPopover=[[[AgendaRemindersPopover alloc] initWithSurface:self] autorelease];
        [remindersPopover setHidden:YES];
        [self addSubview:remindersPopover];

        [self resizeSubviewsWithOldSize:NSZeroSize];
        [self selectDay:day event:nil];

        NSNotificationCenter *center=[NSNotificationCenter defaultCenter];
        [center addObserver:self selector:@selector(storeChanged:) name:@"SADataDidChangedInStoreManager" object:nil];
        [center addObserver:self selector:@selector(storeChanged:) name:@"SAStatusChangedForStore" object:nil];
        [center addObserver:self selector:@selector(reminderFired:) name:@"SAEventReminderWillRun" object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [buttons release]; [today release]; [month release]; [selectedDay release]; [selectedEvent release];
    [activeReminderEvent release]; [activeReminderText release];
    [super dealloc];
}

- (AgendaViewMode)viewMode { return viewMode; }
- (NSCalendarDate *)today { return today; }
- (NSCalendarDate *)selectedDay { return selectedDay; }
- (NSCalendarDate *)month { return month; }
- (id)selectedEvent { return selectedEvent; }
- (id)controller { return controller; }
- (id)manager { return manager; }

- (NSCalendarDate *)weekStartFor:(NSCalendarDate *)day {
    return shift(day,0,-[day dayOfWeek]);
}

- (NSArray *)eventsOn:(NSCalendarDate *)day {
    NSSet *events=[manager visibleAppointmentsForDay:agendaDate(day,NO)];
    return [[events allObjects] sortedArrayUsingFunction:compareEvents context:NULL];
}

- (NSArray *)timedEventsOn:(NSCalendarDate *)day {
    NSMutableArray *list=[NSMutableArray array];
    for (id ev in [self eventsOn:day])
        if (![ev allDay]) [list addObject:ev];
    return list;
}

- (NSArray *)allDayEventsOn:(NSCalendarDate *)day {
    NSMutableArray *list=[NSMutableArray array];
    for (id ev in [self eventsOn:day])
        if ([ev allDay]) [list addObject:ev];
    return list;
}

- (BOOL)hasVisibleAllDayEvents {
    if (viewMode==AgendaDayView) return [[self allDayEventsOn:selectedDay] count]>0;
    if (viewMode==AgendaWeekView) {
        NSCalendarDate *start=[self weekStartFor:selectedDay];
        for (int i=0;i<7;i++)
            if ([[self allDayEventsOn:shift(start,0,i)] count]>0) return YES;
    }
    return NO;
}

- (CGFloat)bannerHeight {
    return activeReminderEvent?38:0;
}

- (CGFloat)timelineTop {
    CGFloat top=gridTop+[self bannerHeight];
    if ([self hasVisibleAllDayEvents]) top+=34;
    return top;
}

- (void)updateReminderBadge {
    BOOL has=(selectedEvent && [selectedEvent hasAlarms]) || [[self upcomingRemindersLimit:1] count]>0;
    reminderButton->badged=has;
    reminderButton->activeStyle=remindersOpen;
    [reminderButton setNeedsDisplay:YES];
}

- (void)layoutControls {
    CGFloat width=NSWidth([self bounds]), height=NSHeight([self bounds]);
    // Keep the header and selected-event actions pinned while scrolling.
    CGFloat available=MAX(1,height-62-(selectedEvent ? 54 : 0));
    NSUInteger count=selectedDay ? [[self eventsOn:selectedDay] count] : 0;
    CGFloat needed=497-62+MAX(1,count)*45+10;
    [sidebarScroll setFrame:NSMakeRect(0,62,side-1,available)];
    [sidebarScroll setHasVerticalScroller:needed>available];
    [[sidebarScroll documentView] setFrameSize:NSMakeSize([sidebarScroll contentSize].width,MAX(needed,available))];
    [[sidebarScroll documentView] setNeedsDisplay:YES];
    [reminderButton setFrame:NSMakeRect(width-213,17,29,29)];
    CGFloat x=width-175;
    CGFloat widths[]={29,29,58,29};
    for (NSUInteger i=0;i<[buttons count];i++) {
        [[buttons objectAtIndex:i] setFrame:NSMakeRect(x,17,widths[i],29)];
        x+=widths[i]+(i==0?3:7);
    }
    if (viewMode!=AgendaMonthView) {
        CGFloat top=[self timelineTop];
        [timelineScroll setFrame:NSMakeRect(side+1,top,MAX(100,width-side-1),MAX(100,height-top))];
        [timelineView setFrameSize:NSMakeSize(NSWidth([[timelineScroll contentView] bounds]),24*hourHeight)];
        [timelineScroll setHidden:NO];
        [timelineView setNeedsDisplay:YES];
    } else {
        [timelineScroll setHidden:YES];
    }
    CGFloat popW=292, popH=MIN(360,height-76);
    [remindersPopover setFrame:NSMakeRect(MAX(side+12,width-popW-18),56,popW,popH)];
    [remindersPopover setHidden:!remindersOpen];
    [self updateReminderBadge];
}

- (void)resizeSubviewsWithOldSize:(NSSize)old {
    if (LMHeaderClass()) [super resizeSubviewsWithOldSize:old];
    [self layoutControls];
}

- (void)scrollTimelineToSensibleHour {
    if (viewMode==AgendaMonthView) return;
    int earliest=8*60;
    NSArray *events=[self timedEventsOn:selectedDay];
    if ([events count]) {
        NSCalendarDate *sd=[[[events objectAtIndex:0] startDate] calendarDate];
        int first=(int)([sd hourOfDay]*60+[sd minuteOfHour]);
        if (first<earliest) earliest=MAX(0,first-30);
    }
    CGFloat targetY=MAX(0,(earliest/60.0-0.5)*hourHeight);
    CGFloat maxY=MAX(0,NSHeight([timelineView bounds])-NSHeight([[timelineScroll contentView] bounds]));
    [[timelineScroll contentView] scrollToPoint:NSMakePoint(0,MIN(targetY,maxY))];
    [timelineScroll reflectScrolledClipView:[timelineScroll contentView]];
}

- (void)setViewMode:(AgendaViewMode)mode {
    if (viewMode==mode) return;
    viewMode=mode;
    NSString *prevTip=mode==AgendaMonthView?@"Previous month":mode==AgendaWeekView?@"Previous week":@"Previous day";
    NSString *nextTip=mode==AgendaMonthView?@"Next month":mode==AgendaWeekView?@"Next week":@"Next day";
    [[buttons objectAtIndex:0] setToolTip:prevTip];
    [[buttons objectAtIndex:1] setToolTip:nextTip];
    [self layoutControls];
    [self scrollTimelineToSensibleHour];
    [self setNeedsDisplay:YES];
    static NSString *const names[]={@"Month",@"Week",@"Day"};
    NSLog(@"Calendar view: %@, selected %@",names[mode],format(selectedDay,@"%Y-%m-%d"));
}

- (NSUInteger)weeksShown {
    NSUInteger offset=[month dayOfWeek];
    NSUInteger last=[shift(shift(month,1,0),0,-1) dayOfMonth];
    return (offset+last+6)/7;
}

- (NSCalendarDate *)firstVisibleDay {
    return shift(month,0,-[month dayOfWeek]);
}

- (void)selectDay:(NSCalendarDate *)day event:(id)event {
    NSCalendarDate *first=atDate(day,1,0,0);
    [first retain]; [month release]; month=first;
    [day retain]; [selectedDay release]; selectedDay=day;
    [event retain]; [selectedEvent release]; selectedEvent=event;
    id selection=[NSClassFromString(@"SelectionManager") globalManager];
    [selection clear];
    if (event) [selection select:event];
    [[controller valueForKey:@"calendar"] setDate:agendaDate(day,NO)];
    [[self window] setTitle:@"Calendar — SimpleAgenda"];
    [self layoutControls];
    if (remindersOpen) [remindersPopover reloadUpcoming];
    [self setNeedsDisplay:YES];
    [timelineView setNeedsDisplay:YES];
    NSLog(@"Calendar month %@, selected %@%@",format(month,@"%Y-%m"),format(day,@"%Y-%m-%d"),
        event?[NSString stringWithFormat:@", %@",[event summary]]:@"");
}

- (BOOL)ownsHeaderPoint:(NSPoint)point {
    return NSPointInRect(point, NSMakeRect(side+20,17,186,29));
}

- (NSArray *)upcomingRemindersLimit:(NSUInteger)limit {
    if (!selectedDay) return [NSArray array];
    NSMutableArray *list=[NSMutableArray array];
    NSMutableSet *seen=[NSMutableSet set];
    NSCalendarDate *base=atDate(selectedDay,[selectedDay dayOfMonth],0,0);
    for (int offset=0;offset<45 && [list count]<limit;offset++) {
        NSCalendarDate *d=shift(base,0,offset);
        for (id ev in [self eventsOn:d]) {
            if (![ev hasAlarms]) continue;
            NSString *uid=[ev UID]?:[NSString stringWithFormat:@"%p",ev];
            NSString *key=[NSString stringWithFormat:@"%@-%@",uid,format(d,@"%Y%m%d")];
            if ([seen containsObject:key]) continue;
            [seen addObject:key];
            [list addObject:[NSDictionary dictionaryWithObjectsAndKeys:ev,@"event",d,@"day",nil]];
            if ([list count]>=limit) break;
        }
    }
    return list;
}

- (void)applyReminderMinutes:(NSInteger)minutes toEvent:(id)event {
    if (!event) return;
    if (minutes<0) {
        [event setAlarms:[NSArray array]];
    } else {
        id alarm=[NSClassFromString(@"Alarm") alarm];
        [alarm setRelativeTrigger:-(double)minutes*60.0];
        [event setAlarms:[NSArray arrayWithObject:alarm]];
    }
    [[event store] update:event];
    id alarmMgr=[NSClassFromString(@"AlarmManager") globalManager];
    if (alarmMgr) {
        if (minutes<0 && [event UID]) [alarmMgr removeAlarmsforUID:[event UID]];
        else [alarmMgr setAlarmsForElement:event];
    }
    [manager synchronise];
    [self updateReminderBadge];
    [self setNeedsDisplay:YES];
    [timelineView setNeedsDisplay:YES];
    NSLog(@"Calendar reminder: %@ -> %@",[event summary],minutes<0?@"None":reminderLabelForOffset(-(double)minutes*60.0));
}

- (void)openCustomAlarmsForSelected:(id)sender {
    if (!selectedEvent) return;
    [self closeRemindersPopover];
    NSArray *edited=[NSClassFromString(@"AlarmEditor") editAlarms:[selectedEvent alarms]];
    if (edited) {
        [selectedEvent setAlarms:edited];
        [[selectedEvent store] update:selectedEvent];
        id alarmMgr=[NSClassFromString(@"AlarmManager") globalManager];
        if (alarmMgr) [alarmMgr setAlarmsForElement:selectedEvent];
        [manager synchronise];
        [self updateReminderBadge];
        [self setNeedsDisplay:YES];
        [timelineView setNeedsDisplay:YES];
        NSLog(@"Calendar reminder updated via editor: %@ (%lu alarms)",
            [selectedEvent summary],(unsigned long)[[selectedEvent alarms] count]);
    }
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
    id ev=[note object];
    if (!ev) return;
    [activeReminderEvent release];
    activeReminderEvent=[ev retain];
    [activeReminderText release];
    activeReminderText=[[NSString stringWithFormat:@"Reminder: %@ (%@)",[ev summary],eventTime(ev)] retain];
    [self layoutControls];
    [self setNeedsDisplay:YES];
    NSLog(@"Calendar reminder alert: %@",[ev summary]);
}

- (void)dismissReminderBanner {
    [activeReminderEvent release]; activeReminderEvent=nil;
    [activeReminderText release]; activeReminderText=nil;
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)snoozeReminderBanner {
    if (activeReminderEvent) {
        id ev=[activeReminderEvent retain];
        [self dismissReminderBanner];
        [self performSelector:@selector(retriggerReminder:) withObject:ev afterDelay:300.0];
        [ev release];
        NSLog(@"Calendar reminder snoozed 5m");
    }
}

- (void)retriggerReminder:(id)ev {
    [self reminderFired:[NSNotification notificationWithName:@"SAEventReminderWillRun" object:ev]];
}

- (void)deleteSelectedEvent:(id)sender {
    if (!selectedEvent) return;
    NSString *title=[[[selectedEvent summary] copy] autorelease];
    id ev=[selectedEvent retain];
    [self selectDay:selectedDay event:nil];
    [[ev store] remove:ev];
    [manager synchronise];
    [ev release];
    [self layoutControls];
    [self setNeedsDisplay:YES];
    [timelineView setNeedsDisplay:YES];
    NSLog(@"Calendar event deleted: %@",title);
}

- (void)timelineSelectDay:(NSCalendarDate *)day event:(id)event clickCount:(NSInteger)clicks minute:(NSInteger)minute {
    [self closeRemindersPopover];
    [[self window] makeFirstResponder:self];
    [self selectDay:day event:event];
    if (clicks>1) {
        if (event) [controller editAppointment:self];
        else if ([controller respondsToSelector:@selector(viewCreateEventFrom:to:)])
            [controller viewCreateEventFrom:(int)minute to:(int)MIN(24*60,minute+60)];
        else [controller addAppointment:self];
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
            [controller addAppointment:sender];
            break;
    }
}

- (void)menuToday:(id)sender { [self selectDay:today event:nil]; [self scrollTimelineToSensibleHour]; }
- (void)menuPrevDay:(id)sender { [self selectDay:shift(selectedDay,0,-1) event:nil]; }
- (void)menuNextDay:(id)sender { [self selectDay:shift(selectedDay,0,1) event:nil]; }
- (void)menuPrevWeek:(id)sender { [self selectDay:shift(selectedDay,0,-7) event:nil]; }
- (void)menuNextWeek:(id)sender { [self selectDay:shift(selectedDay,0,7) event:nil]; }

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
        else if (sel_isEqual(action,@selector(delAppointment:))) { [item setTarget:self]; [item setAction:@selector(deleteSelectedEvent:)]; }
    }
}

- (void)keyDown:(NSEvent *)event {
    NSString *text=[event charactersIgnoringModifiers];
    if (![text length]) return;
    unichar ch=[text characterAtIndex:0];
    if (ch==27) {
        if (remindersOpen) { [self closeRemindersPopover]; return; }
        if (activeReminderEvent) { [self dismissReminderBanner]; return; }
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
            if (selectedEvent) { [self deleteSelectedEvent:self]; return; }
            return;
        case '\r':
            if (selectedEvent) [controller editAppointment:self];
            else [controller addAppointment:self];
            return;
        default: [super keyDown:event]; return;
    }
    [self selectDay:shift(selectedDay,0,delta) event:nil];
}

- (void)drawMiniCalendar {
    LMLabel(format(month,@"%B %Y"),19,82,195,14,YES,ink);
    static NSString *const shortDays[]={@"S",@"M",@"T",@"W",@"T",@"F",@"S"};
    for (int col=0;col<7;col++) LMLabel(shortDays[col],22+28*col,112,22,10,YES,muted);
    NSCalendarDate *first=[self firstVisibleDay];
    for (NSUInteger i=0;i<7*[self weeksShown];i++) {
        NSCalendarDate *day=shift(first,0,i);
        BOOL current=[day monthOfYear]==[month monthOfYear];
        BOOL selected=sameDay(day,selectedDay), now=sameDay(day,today);
        CGFloat x=18+(i%7)*28, y=132+(i/7)*23;
        if (selected || now) LMFill(NSMakeRect(x,y,20,20),now?red:0xdce3ee,10);
        NSInteger n=[day dayOfMonth];
        LMLabel([NSString stringWithFormat:@"%ld",(long)n],
           x+(n<10?7:4),y+3,19,11,selected||now,now?paper:current?ink:light);
        if (!now && !selected && current && [[self eventsOn:day] count])
            LMFill(NSMakeRect(x+8.75,y+19.5,2.5,2.5),0x9eb2d4,1.25);
    }
}

- (void)drawSidebarContent {
    NSRect bounds=[[sidebarScroll documentView] bounds];
    CGFloat width=NSWidth(bounds);
    LMFill(bounds,sidebar,0);
    NSAffineTransform *offset=[NSAffineTransform transform];
    [offset translateXBy:0 yBy:-62]; [offset concat];
    [self drawMiniCalendar];
    LMLine(17,278,width-17,278,0xdfe4ec,1);
    LMLabel(@"Calendars",19,295,190,12,YES,muted);
    NSArray *names=calendarNames();
    for (NSUInteger i=0;i<[names count];i++) {
        NSString *name=[names objectAtIndex:i];
        BOOL shown=[[manager storeForName:name] displayed];
        CalendarPalette palette=palettes[i];
        CGFloat y=321+31*i;
        LMFill(NSMakeRect(19,y+5,15,15),shown?palette.mark:0xc2c9d3,4);
        if (shown) {
            LMLine(22,y+12,25,y+15,paper,1.4);
            LMLine(25,y+15,31,y+9,paper,1.4);
        } else LMFill(NSMakeRect(20,y+6,13,13),sidebar,3);
        LMLabel(name,45,y+3,164,13,NO,shown?ink:muted);
    }
    LMLine(17,426,width-17,426,0xdfe4ec,1);
    LMLabel(format(selectedDay,@"%A"),19,443,186,12,YES,red);
    NSString *dayLabel=[NSString stringWithFormat:@"%@ %ld",format(selectedDay,@"%B"),(long)[selectedDay dayOfMonth]];
    LMLabel(dayLabel,18,460,194,24,YES,ink);
    NSArray *events=[self eventsOn:selectedDay];
    if (![events count]) LMLabel(@"No events scheduled",19,501,192,12,NO,muted);
    CGFloat y=497;
    for (id event in events) {
        CalendarPalette colors=palettes[calendarIndex([event store])];
        if (event==selectedEvent) LMFill(NSMakeRect(12,y-3,width-24,45),colors.selected,7);
        LMFill(NSMakeRect(19,y+4,3,27),colors.mark,1.5);
        BOOL hasBell=[event hasAlarms];
        LMLabel([event summary],31,y,hasBell?166:183,12,YES,ink);
        if (hasBell) miniBell(width-31,y+3,colors.mark);
        NSString *loc=eventLocation(event);
        NSString *rem=reminderCompact(event);
        NSString *detail=[loc length]?[NSString stringWithFormat:@"%@ · %@",eventTime(event),loc]:eventTime(event);
        if (rem) detail=[NSString stringWithFormat:@"%@ · %@",detail,rem];
        LMLabel(detail,31,y+18,186,10,NO,muted);
        y+=45;
    }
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
        static NSString *const labels[]={@"Edit",@"Reminder",@"Delete"};
        CGFloat bx[]={14,76,154}, bw[]={56,72,65};
        for (int i=0;i<3;i++) {
            LMFill(NSMakeRect(bx[i],fy,bw[i],26),0xd9dfe9,6);
            LMFill(NSMakeRect(bx[i]+1,fy+1,bw[i]-2,24),paper,5);
            NSSize sz=[labels[i] sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11,YES) forKey:NSFontAttributeName]];
            LMLabel(labels[i],bx[i]+(bw[i]-sz.width)/2,fy+5,bw[i]-4,11,YES,i==2?red:ink);
        }
    }
}

- (void)drawViewSwitcher {
    LMFill(NSMakeRect(side+20,17,186,29),0xe2e6ee,8);
    LMFill(NSMakeRect(side+21,18,184,27),0xf1f3f8,7);
    static NSString *const labels[]={@"Month",@"Week",@"Day"};
    for (int i=0;i<3;i++) {
        CGFloat sx=side+22+i*61;
        BOOL active=((AgendaViewMode)i==viewMode);
        if (active) {
            LMFill(NSMakeRect(sx,19,60,25),0xdce1ea,6);
            LMFill(NSMakeRect(sx+1,20,58,23),paper,5);
        }
        NSSize sz=[labels[i] sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(12,active) forKey:NSFontAttributeName]];
        LMLabel(labels[i],sx+(60-sz.width)/2,24,56,12,active,active?ink:muted);
    }
}

- (void)drawReminderBanner {
    if (!activeReminderEvent) return;
    CGFloat width=NSWidth([self bounds]);
    LMFill(NSMakeRect(side+1,62,width-side-1,38),0xfff1f3,0);
    LMLine(side+1,99.5,width,99.5,0xf1cfd5,1);
    miniBell(side+20,75,red);
    LMLabel(activeReminderText?:@"Event reminder",side+38,73,width-side-220,12.5,YES,ink);
    LMFill(NSMakeRect(width-170,68,78,25),0xe6ccd1,6);
    LMFill(NSMakeRect(width-169,69,76,23),paper,5);
    LMLabel(@"Snooze 5m",width-160,74,64,11,YES,ink);
    LMFill(NSMakeRect(width-84,68,68,25),red,6);
    LMLabel(@"Dismiss",width-72,74,52,11,YES,paper);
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
    for (NSUInteger i=0;i<7*[self weeksShown];i++) {
        NSCalendarDate *day=shift(first,0,i);
        NSUInteger col=i%7, row=i/7;
        CGFloat x=side+col*colWidth, y=top+row*rowHeight;
        BOOL current=[day monthOfYear]==[month monthOfYear], selected=sameDay(day,selectedDay), now=sameDay(day,today);
        int bg=selected?0xfff6f7:!current?0xf8f9fb:(col==0||col==6)?0xfcfcfd:paper;
        LMFill(NSMakeRect(x,y,colWidth,rowHeight),bg,0);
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
            id event=[events objectAtIndex:n];
            CalendarPalette colors=palettes[calendarIndex([event store])];
            CGFloat eventY=y+34+22*n;
            BOOL allDay=[event allDay], chosen=event==selectedEvent, hasBell=[event hasAlarms];
            LMFill(NSMakeRect(x+5,eventY,colWidth-10,19),chosen?colors.selected:colors.fill,5);
            LMFill(NSMakeRect(x+10,eventY+5,allDay?3:5,allDay?9:5),colors.mark,allDay?1.5:2.5);
            LMLabel([event summary],x+20,eventY+2,colWidth-(hasBell?42:28),10,allDay||chosen,colors.text);
            if (hasBell) miniBell(x+colWidth-20,eventY+4,colors.mark);
        }
        if (overflow) LMLabel([NSString stringWithFormat:@"+%lu more",(unsigned long)([events count]-eventSlots)],
          x+11,y+35+22*eventSlots,colWidth-17,10,YES,muted);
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
        for (int col=0;col<7;col++) {
            NSCalendarDate *d=shift(start,0,col);
            CGFloat x=side+timeGutter+col*colWidth;
            BOOL now=sameDay(d,today), sel=sameDay(d,selectedDay);
            if (sel && !now) LMFill(NSMakeRect(x+4,114+yOffset,colWidth-8,30),0xfcebef,8);
            LMLabel(weekNames[col],x+12,121+yOffset,36,11.5,YES,col==0||col==6?light:muted);
            if (now) LMFill(NSMakeRect(x+46,117+yOffset,24,24),red,12);
            NSInteger num=[d dayOfMonth];
            LMLabel([NSString stringWithFormat:@"%ld",(long)num],
                x+(now?(num<10?55:51):50),121+yOffset,28,12,now||sel,now?paper:ink);
        }
    } else {
        NSString *title=[NSString stringWithFormat:@"%@, %@ %ld",format(selectedDay,@"%A"),format(selectedDay,@"%B"),(long)[selectedDay dayOfMonth]];
        LMLabel(title,side+22,74+yOffset,width-side-160,28,YES,ink);
        CGFloat tw=[title sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(28,YES) forKey:NSFontAttributeName]].width;
        LMLabel(format(selectedDay,@"%Y"),side+32+tw,77+yOffset,85,25,NO,muted);
        NSArray *all=[self eventsOn:selectedDay];
        NSUInteger remCount=0;
        for (id ev in all) if ([ev hasAlarms]) remCount++;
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
    if ([self hasVisibleAllDayEvents]) {
        LMFill(NSMakeRect(side+1,top,width-side-1,34),0xfafbfd,0);
        LMLabel(@"All day",side+8,top+10,timeGutter-12,10,YES,muted);
        if (viewMode==AgendaWeekView) {
            NSCalendarDate *start=[self weekStartFor:selectedDay];
            CGFloat colWidth=(width-side-timeGutter-16)/7;
            for (int col=0;col<7;col++) {
                NSArray *ad=[self allDayEventsOn:shift(start,0,col)];
                if (![ad count]) continue;
                id ev=[ad objectAtIndex:0];
                CalendarPalette pal=palettes[calendarIndex([ev store])];
                CGFloat x=side+timeGutter+col*colWidth+4;
                LMFill(NSMakeRect(x,top+6,colWidth-8,22),ev==selectedEvent?pal.selected:pal.fill,5);
                LMFill(NSMakeRect(x+5,top+11,3,12),pal.mark,1.5);
                LMLabel([ev summary],x+13,top+9,colWidth-24,10.5,YES,pal.text);
            }
        } else {
            NSArray *ad=[self allDayEventsOn:selectedDay];
            CGFloat cx=side+timeGutter+6;
            for (id ev in ad) {
                CalendarPalette pal=palettes[calendarIndex([ev store])];
                CGFloat pw=MIN(240,MAX(130,36+[[ev summary] sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11,YES) forKey:NSFontAttributeName]].width));
                if (cx+pw>width-16) break;
                LMFill(NSMakeRect(cx,top+6,pw,22),ev==selectedEvent?pal.selected:pal.fill,5);
                LMFill(NSMakeRect(cx+5,top+11,3,12),pal.mark,1.5);
                LMLabel([ev summary],cx+14,top+9,pw-22,11,YES,pal.text);
                cx+=pw+8;
            }
        }
        LMLine(side+1,top+33.5,width,top+33.5,rule,1);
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
    [self drawViewSwitcher];
    [self drawReminderBanner];
    if (viewMode==AgendaMonthView) [self drawMonthGrid];
    else [self drawWeekOrDayHeader];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint point=[self convertPoint:[event locationInWindow] fromView:nil];
    [[self window] makeFirstResponder:self];
    if (remindersOpen) {
        if (!NSPointInRect(point,[remindersPopover frame])) [self closeRemindersPopover];
        return;
    }

    // View switcher clicks (Month | Week | Day)
    if (point.x>=side+20 && point.x<side+206 && point.y>=17 && point.y<46) {
        NSInteger seg=(NSInteger)((point.x-(side+22))/61);
        if (seg<0) seg=0;
        if (seg>2) seg=2;
        [self setViewMode:(AgendaViewMode)seg];
        return;
    }

    // Reminder banner actions
    if (activeReminderEvent && point.x>=side && point.y>=62 && point.y<100) {
        CGFloat width=NSWidth([self bounds]);
        if (point.x>=width-84 && point.x<=width-16) { [self dismissReminderBanner]; return; }
        if (point.x>=width-170 && point.x<=width-92) { [self snoozeReminderBanner]; return; }
        return;
    }

    if (point.x<side) {
        CGFloat height=NSHeight([self bounds]);
        if (selectedEvent && point.y>=height-46 && point.y<=height-14) {
            if (point.x>=14 && point.x<70) [controller editAppointment:self];
            else if (point.x>=76 && point.x<148) [self toggleRemindersPopover:self];
            else if (point.x>=154 && point.x<219) [self deleteSelectedEvent:self];
            return;
        }
        if (!NSPointInRect(point,[sidebarScroll frame])) return;
        point=[[sidebarScroll documentView] convertPoint:[event locationInWindow] fromView:nil];
        point.y+=62;
        if (point.x>=18 && point.x<214 && point.y>=132 && point.y<132+23*[self weeksShown]) {
            NSInteger day=((NSInteger)(point.y-132)/23)*7+(NSInteger)(point.x-18)/28;
            [self selectDay:shift([self firstVisibleDay],0,day) event:nil];
        } else if (point.y>=321 && point.y<414) {
            NSUInteger index=(point.y-321)/31;
            id store=[manager storeForName:[calendarNames() objectAtIndex:index]];
            [store setDisplayed:![store displayed]];
            NSLog(@"Calendar %@ %@",[store description],[store displayed]?@"visible":@"hidden");
            [self layoutControls];
            [self setNeedsDisplay:YES];
            [timelineView setNeedsDisplay:YES];
        } else if (point.y>=497) {
            NSArray *events=[self eventsOn:selectedDay];
            NSUInteger index=(point.y-497)/45;
            if (index<[events count]) {
                [self selectDay:selectedDay event:[events objectAtIndex:index]];
                if ([event clickCount]>1) [controller editAppointment:self];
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
        if ([self hasVisibleAllDayEvents] && point.y>=top && point.y<top+34 && point.x>=side+timeGutter) {
            if (viewMode==AgendaWeekView) {
                CGFloat colWidth=(width-side-timeGutter-16)/7;
                NSUInteger col=MIN(6,(NSUInteger)((point.x-side-timeGutter)/colWidth));
                NSCalendarDate *d=shift([self weekStartFor:selectedDay],0,(NSInteger)col);
                NSArray *ad=[self allDayEventsOn:d];
                id hit=[ad count]?[ad objectAtIndex:0]:nil;
                [self selectDay:d event:hit];
                if (hit && [event clickCount]>1) [controller editAppointment:self];
            } else {
                NSArray *ad=[self allDayEventsOn:selectedDay];
                CGFloat cx=side+timeGutter+6;
                for (id ev in ad) {
                    CGFloat pw=MIN(240,MAX(130,36+[[ev summary] sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11,YES) forKey:NSFontAttributeName]].width));
                    if (point.x>=cx && point.x<=cx+pw) {
                        [self selectDay:selectedDay event:ev];
                        if ([event clickCount]>1) [controller editAppointment:self];
                        return;
                    }
                    cx+=pw+8;
                }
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
    NSUInteger slots=[events count]>cap?cap-1:cap;
    id selected=nil;
    if (within>=34) {
        NSUInteger index=(within-34)/22;
        if (index<slots && index<[events count]) selected=[events objectAtIndex:index];
    }
    [self selectDay:day event:selected];
    if ([event clickCount]>1) {
        if (selected) [controller editAppointment:self];
        else if (within<34 || [events count]<=cap) [controller addAppointment:self];
    }
}
@end

@interface AgendaDemo : NSObject
@end

@implementation AgendaDemo
- (id)init {
    if ((self=[super init])) [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(started:)
          name:NSApplicationDidFinishLaunchingNotification object:nil];
    return self;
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
    today=atDate(today,[today dayOfMonth],0,0);
    if (!getenv("LUMEN_PERSONAL")) seedCalendars(manager,atDate(today,1,0,0));
    NSRect screen=[[window screen] visibleFrame];
    // SimpleAgenda maps its stock window while it finishes launching. Recreate
    // its final native toplevel only after the replacement surface is ready.
    BOOL native=getenv("LUMEN_NATIVE")!=NULL;
    if (native) [window orderOut:nil];
    [window setContentMinSize:NSMakeSize(900,500)];
    [window setContentSize:NSMakeSize(MIN(1260,NSWidth(screen)-36),MIN(790,NSHeight(screen)-105))];
    [window setResizeIncrements:NSMakeSize(1,1)];
    NSView *root=[window contentView];
    for (NSView *view in [root subviews]) [view setHidden:YES];
    AgendaSurface *surface=[[[AgendaSurface alloc] initWithFrame:[root bounds] controller:controller
      manager:manager day:today] autorelease];
    [surface setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [root addSubview:surface];
    [surface connectMenu:[NSApp mainMenu]];
    [window setTitle:@"Calendar — SimpleAgenda"];
    [LMGoogleView install:@"calendar" title:@"Google Calendar"];
    [LMHeaderClass() attachTo:surface title:@"Calendar" menuX:208];
    [window setInitialFirstResponder:surface];
    [window makeFirstResponder:surface];
    [window center];
    [window makeKeyAndOrderFront:nil];
}
@end
