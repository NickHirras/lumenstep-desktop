// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>
#import "../kit/LumenKit.h"
#import "../kit/GoogleView.h"

// The Debian app owns the event model, stores, selection and editor.
@interface NSObject (SimpleAgendaAPI)
+ (id)globalManager;
+ (id)dateWithCalendarDate:(NSCalendarDate *)date withTime:(BOOL)time;
- (id)initWithStartDate:(id)date duration:(int)minutes title:(NSString *)title;
- (NSSet *)visibleAppointmentsForDay:(id)date;
- (id)storeForName:(NSString *)name;
- (void)synchronise;
- (void)add:(id)event;
- (void)setAllDay:(BOOL)allDay;
- (BOOL)allDay;
- (id)store;
- (BOOL)displayed;
- (void)setDisplayed:(BOOL)value;
- (NSString *)summary;
- (NSCalendarDate *)calendarDate;
- (void)setDate:(id)date;
- (id)startDate;
- (void)setLocation:(NSString *)location;
- (void)select:(id)event;
- (void)clear;
- (void)addAppointment:(id)sender;
- (void)editAppointment:(id)sender;
@end

static const int paper=0xffffff, sidebar=0xeff2f7, rule=0xe5e8ee;
static const int ink=0x252934, muted=0x656b78, light=0x838996, red=0xd63e4c;
static const CGFloat side=233, gridTop=150;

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

static void seedCalendars(id manager, NSCalendarDate *month) {
    NSUserDefaults *defaults=[NSUserDefaults standardUserDefaults];
    if ([defaults boolForKey:@"LumenCalendarSeeded"]) return;
    struct { int day, hour, minute, duration, calendar; BOOL allDay; const char *title, *location; } samples[]={
        {1,9,30,45,0,NO,"Studio planning","Studio 02"},
        {2,10,0,45,2,NO,"Train to Montréal","Central Station"},
        {3,16,30,60,1,NO,"Climbing session","The Junction"},
        {4,11,0,60,0,NO,"Design critique","Workshop"},
        {5,0,0,1440,1,YES,"Christmas market","Old Town"},
        {7,10,0,45,0,NO,"Monday stand-up","Studio 02"},
        {8,14,0,60,0,NO,"Photo selects","Editing Suite"},
        {10,9,0,30,1,NO,"Coffee with Maya","Juniper Coffee"},
        {11,0,0,1440,2,YES,"Montréal arrival","Montréal"},
        {12,15,0,60,1,NO,"Ceramics class","Clay Room"},
        {14,9,30,45,0,NO,"Creative review","Studio 02"},
        {14,12,30,60,1,NO,"Lunch with Nora","Juniper Café"},
        {14,16,0,30,0,NO,"Print check-in","Press Room"},
        {15,11,0,45,0,NO,"Website handoff","Studio 02"},
        {16,10,0,30,0,NO,"Team sync","Studio 02"},
        {17,18,30,90,1,NO,"Winter concert","Assembly Hall"},
        {18,0,0,1440,0,YES,"Studio off-site","North Workshop"},
        {19,10,0,60,2,NO,"Train to Hudson","Penn Station"},
        {21,9,30,45,0,NO,"Sprint planning","Studio 02"},
        {22,17,0,60,1,NO,"Dinner at Elise’s","Elise’s"},
        {23,14,0,60,0,NO,"Year-end review","Workshop"},
        {24,0,0,1440,1,YES,"Holiday break",""},
        {27,10,0,90,2,NO,"Cabin checkout","Pine House"},
        {28,10,0,45,0,NO,"January roadmap","Studio 02"},
        {29,18,0,90,1,NO,"Movie night","Rialto"},
        {30,11,30,45,0,NO,"Archive project files","Studio 02"},
        {33,9,30,45,0,NO,"Studio planning","Studio 02"}
    };
    for (NSUInteger i=0;i<sizeof(samples)/sizeof(*samples);i++) {
        NSCalendarDate *day=shift(month,0,samples[i].day-1);
        NSCalendarDate *start=atDate(day,[day dayOfMonth],samples[i].hour,samples[i].minute);
        NSString *title=[NSString stringWithUTF8String:samples[i].title];
        id event=[[NSClassFromString(@"Event") alloc] initWithStartDate:agendaDate(start,!samples[i].allDay)
            duration:samples[i].duration title:title];
        [event setAllDay:samples[i].allDay];
        [event setLocation:[NSString stringWithUTF8String:samples[i].location]];
        [[manager storeForName:[calendarNames() objectAtIndex:samples[i].calendar]] add:event];
        [event release];
    }
    [manager synchronise];
    [defaults setBool:YES forKey:@"LumenCalendarSeeded"];
    [defaults synchronize];
}

enum { CalendarIcon, PlusIcon, PreviousIcon, NextIcon };
static void glyph(int icon, CGFloat x, CGFloat y, int color) {
    static const int coords[][47]={
        {3,5,17,5,17,17,3,17,3,5,-1,6,3,6,7,-1,14,3,14,7,-1,3,9,17,9,-2},
        {10,4,10,16,-1,4,10,16,10,-2},
        {12,5,7,10,12,15,-2},
        {8,5,13,10,8,15,-2}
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

@interface AgendaButton : NSButton {
@public NSInteger symbol;
}
@end
@implementation AgendaButton
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    NSRect bounds=[self bounds];
    BOOL accent=symbol==PlusIcon;
    LMFill(bounds,[[self cell] isHighlighted]?0xe1e4ea:0xe6e9ef,7);
    LMFill(NSInsetRect(bounds,1,1),accent?0xffe8eb:0xffffff,6);
    if (symbol>=0) glyph(symbol,(NSWidth(bounds)-20)/2,(NSHeight(bounds)-20)/2,accent?red:muted);
    else LMLabel([self title],11,6,48,12,YES,ink);
}
@end

typedef enum { PreviousMonth, NextMonth, GoToday, NewEvent } AgendaAction;

@interface AgendaSurface : NSView {
    id controller, manager;
    NSCalendarDate *today, *month, *selectedDay;
    id selectedEvent;
    NSMutableArray *buttons;
}
- (id)initWithFrame:(NSRect)frame controller:(id)anApp manager:(id)aManager day:(NSCalendarDate *)day;
- (void)selectDay:(NSCalendarDate *)day event:(id)event;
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
        buttons=[NSMutableArray new];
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
        [self resizeSubviewsWithOldSize:NSZeroSize];
        [self selectDay:day event:nil];
        NSNotificationCenter *center=[NSNotificationCenter defaultCenter];
        [center addObserver:self selector:@selector(storeChanged:) name:@"SADataDidChangedInStoreManager" object:nil];
        [center addObserver:self selector:@selector(storeChanged:) name:@"SAStatusChangedForStore" object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [buttons release]; [today release]; [month release]; [selectedDay release]; [selectedEvent release];
    [super dealloc];
}

- (void)resizeSubviewsWithOldSize:(NSSize)old {
    if (LMHeaderClass()) [super resizeSubviewsWithOldSize:old];
    CGFloat x=NSWidth([self bounds])-175;
    CGFloat widths[]={29,29,58,29};
    for (NSUInteger i=0;i<[buttons count];i++) {
        [[buttons objectAtIndex:i] setFrame:NSMakeRect(x,17,widths[i],29)];
        x+=widths[i]+(i==0?3:7);
    }
}

static NSComparisonResult compareEvents(id a, id b, void *unused) {
    if ([a allDay]!=[b allDay]) return [a allDay]?NSOrderedAscending:NSOrderedDescending;
    NSComparisonResult order=[[[a startDate] calendarDate] compare:[[b startDate] calendarDate]];
    return order==NSOrderedSame?[[a summary] compare:[b summary]]:order;
}

- (NSArray *)eventsOn:(NSCalendarDate *)day {
    NSSet *events=[manager visibleAppointmentsForDay:agendaDate(day,NO)];
    return [[events allObjects] sortedArrayUsingFunction:compareEvents context:NULL];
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
    [self setNeedsDisplay:YES];
    NSLog(@"Calendar month %@, selected %@%@",format(month,@"%Y-%m"),format(day,@"%Y-%m-%d"),
        event?[NSString stringWithFormat:@", %@",[event summary]]:@"");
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
    [self setNeedsDisplay:YES];
}

- (void)saveCalendars {
    [manager synchronise];
}

- (void)performAction:(AgendaButton *)sender {
    switch ([sender tag]) {
        case PreviousMonth: [self selectDay:shift(month,-1,0) event:nil]; break;
        case NextMonth: [self selectDay:shift(month,1,0) event:nil]; break;
        case GoToday: [self selectDay:today event:nil]; break;
        case NewEvent: [controller addAppointment:sender]; break;
    }
}

- (void)keyDown:(NSEvent *)event {
    NSString *text=[event charactersIgnoringModifiers];
    if (![text length]) return;
    NSInteger delta=0;
    switch ([text characterAtIndex:0]) {
        case NSLeftArrowFunctionKey: delta=-1; break;
        case NSRightArrowFunctionKey: delta=1; break;
        case NSUpArrowFunctionKey: delta=-7; break;
        case NSDownArrowFunctionKey: delta=7; break;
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
    }
}

static NSString *eventTime(id event) {
    if ([event allDay]) return @"All day";
    NSCalendarDate *start=[[event startDate] calendarDate];
    NSString *time=format(start,@"%I:%M %p");
    return [time hasPrefix:@"0"]?[time substringFromIndex:1]:time;
}

- (void)drawSidebar {
    if (!LMHeaderClass()) {
        LMFill(NSMakeRect(17,14,31,31),0xfce1e5,8);
        glyph(CalendarIcon,22,19,red);
        LMLabel(@"Calendar",58,16,145,19,YES,ink);
    }
    [self drawMiniCalendar];
    LMLine(17,278,side-17,278,0xdfe4ec,1);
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
    LMLine(17,426,side-17,426,0xdfe4ec,1);
    LMLabel(format(selectedDay,@"%A"),19,443,186,12,YES,red);
    NSString *dayLabel=[NSString stringWithFormat:@"%@ %ld",format(selectedDay,@"%B"),(long)[selectedDay dayOfMonth]];
    LMLabel(dayLabel,18,460,194,24,YES,ink);
    NSArray *events=[self eventsOn:selectedDay];
    if (![events count]) LMLabel(@"No events scheduled",19,501,192,12,NO,muted);
    CGFloat y=497;
    for (id event in events) {
        if (y+44>NSHeight([self bounds])-14) break;
        CalendarPalette colors=palettes[calendarIndex([event store])];
        if (event==selectedEvent) LMFill(NSMakeRect(12,y-3,side-24,45),colors.selected,7);
        LMFill(NSMakeRect(19,y+4,3,27),colors.mark,1.5);
        LMLabel([event summary],31,y,183,12,YES,ink);
        NSString *loc=[event valueForKey:@"location"];
        NSString *detail=[loc length]?[NSString stringWithFormat:@"%@  ·  %@",eventTime(event),loc]:eventTime(event);
        LMLabel(detail,31,y+18,183,10,NO,muted);
        y+=45;
    }
}

- (CGFloat)dayHeight {
    return (NSHeight([self bounds])-gridTop)/[self weeksShown];
}

- (NSUInteger)eventCapacity {
    return MAX(1,(NSInteger)floor(([self dayHeight]-35)/22));
}

- (void)drawRect:(NSRect)dirty {
    CGFloat width=NSWidth([self bounds]), height=NSHeight([self bounds]);
    CGFloat colWidth=(width-side)/7, rowHeight=[self dayHeight];
    LMFill([self bounds],paper,0);
    LMFill(NSMakeRect(0,0,side,height),sidebar,0);
    LMFill(NSMakeRect(side,0,width-side,62),0xf8f9fc,0);
    LMLine(side+.5,0,side+.5,height,0xdce1e9,1);
    LMLine(0,61.5,width,61.5,0xe0e4ec,1);
    [self drawSidebar];

    NSString *monthName=format(month,@"%B");
    LMLabel(monthName,side+22,76,width-side-115,34,YES,ink);
    CGFloat titleWidth=[monthName sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(34,YES)
        forKey:NSFontAttributeName]].width;
    LMLabel(format(month,@"%Y"),side+33+titleWidth,79,95,30,NO,muted);
    LMLabel(@"Month",side+22,23,110,13,YES,ink);
    static NSString *const weekNames[]={@"Sun",@"Mon",@"Tue",@"Wed",@"Thu",@"Fri",@"Sat"};
    for (int col=0;col<7;col++) {
        CGFloat x=side+col*colWidth;
        LMLabel(weekNames[col],x+10,125,colWidth-18,12,YES,col==0||col==6?light:muted);
    }

    NSCalendarDate *first=[self firstVisibleDay];
    for (NSUInteger i=0;i<7*[self weeksShown];i++) {
        NSCalendarDate *day=shift(first,0,i);
        NSUInteger col=i%7, row=i/7;
        CGFloat x=side+col*colWidth, y=gridTop+row*rowHeight;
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
            BOOL allDay=[event allDay], chosen=event==selectedEvent;
            LMFill(NSMakeRect(x+5,eventY,colWidth-10,19),chosen?colors.selected:colors.fill,5);
            LMFill(NSMakeRect(x+10,eventY+5,allDay?3:5,allDay?9:5),colors.mark,allDay?1.5:2.5);
            LMLabel([event summary],x+20,eventY+2,colWidth-28,10,allDay||chosen,colors.text);
        }
        if (overflow) LMLabel([NSString stringWithFormat:@"+%lu more",(unsigned long)([events count]-eventSlots)],
          x+11,y+35+22*eventSlots,colWidth-17,10,YES,muted);
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint point=[self convertPoint:[event locationInWindow] fromView:nil];
    [[self window] makeFirstResponder:self];
    if (point.x<side) {
        if (point.x>=18 && point.x<214 && point.y>=132 && point.y<132+23*[self weeksShown]) {
            NSInteger day=((NSInteger)(point.y-132)/23)*7+(NSInteger)(point.x-18)/28;
            [self selectDay:shift([self firstVisibleDay],0,day) event:nil];
        } else if (point.y>=321 && point.y<414) {
            NSUInteger index=(point.y-321)/31;
            id store=[manager storeForName:[calendarNames() objectAtIndex:index]];
            [store setDisplayed:![store displayed]];
            NSLog(@"Calendar %@ %@",[store description],[store displayed]?@"visible":@"hidden");
            [self setNeedsDisplay:YES];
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
    if (point.y<gridTop) return;
    CGFloat colWidth=(NSWidth([self bounds])-side)/7, rowHeight=[self dayHeight];
    NSUInteger col=(point.x-side)/colWidth, row=(point.y-gridTop)/rowHeight;
    if (col>=7 || row>=[self weeksShown]) return;
    NSCalendarDate *day=shift([self firstVisibleDay],0,7*row+col);
    CGFloat within=point.y-gridTop-row*rowHeight;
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
    seedCalendars(manager,atDate(today,1,0,0));
    NSRect screen=[[window screen] visibleFrame];
    // SimpleAgenda maps its stock window while it finishes launching. Recreate
    // its final native toplevel only after the replacement surface is ready.
    BOOL native=getenv("LUMEN_NATIVE")!=NULL;
    if (native) [window orderOut:nil];
    [window setContentMinSize:NSMakeSize(900,600)];
    [window setContentSize:NSMakeSize(MIN(1260,NSWidth(screen)-36),MIN(790,NSHeight(screen)-105))];
    [window setResizeIncrements:NSMakeSize(1,1)];
    NSView *root=[window contentView];
    for (NSView *view in [root subviews]) [view setHidden:YES];
    AgendaSurface *surface=[[[AgendaSurface alloc] initWithFrame:[root bounds] controller:controller
      manager:manager day:today] autorelease];
    [surface setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [root addSubview:surface];
    [window setTitle:@"Calendar — SimpleAgenda"];
    [LMGoogleView install:@"calendar" title:@"Google Calendar"];
    [LMHeaderClass() attachTo:surface title:@"Calendar" menuX:208];
    [window setInitialFirstResponder:surface];
    [window makeFirstResponder:surface];
    [window center];
    [window makeKeyAndOrderFront:nil];
}
@end
