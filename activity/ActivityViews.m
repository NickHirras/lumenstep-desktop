// SPDX-License-Identifier: GPL-2.0-or-later
#import "ActivityViews.h"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenMenu.h"
#import "../kit/LumenClipboard.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#include <signal.h>

enum { Overview, Processes, Resources };
static NSString *modes[] = {@"Overview",@"Processes",@"Resources"};
static NSString *scopes[] = {@"All processes",@"My processes",@"Active"};
static NSString *columns[] = {@"CPU",@"Memory",@"PID",@"Process",@"User",@"Threads",@"CPU time"};
enum { ColumnCount = 7 };

@interface LAWindow : LMUtilityWindow @end
@class LAProcessList;
@interface LAMonitor : NSView <NSWindowDelegate,NSTextFieldDelegate> {
    LAProcSampler *sample;
    LAProcessDetail *detail;
    NSString *detailKey;
    NSOperationQueue *worker;
    NSTimer *timer;
    double interval;
    BOOL sampling, paused, closed, unavailable, manualPending, restartSeries;
    LAProcessReview *review;
    NSString *receipt;
    CGFloat scale, target, header;
    BOOL touch, rtl, showDetail, page, animatingMark;
    int mode;
    LASortColumn sort;
    LAProcessScope scope;
    BOOL ascending;
    LMBarButton *tabs[3], *modeMenu, *pause, *refresh, *scopeMenu, *sortMenu, *inspect, *clear;
    LMBarButton *titles[ColumnCount], *copyInfo, *quit, *force;
    LMBarMark *mark;
    NSView *popup; // Non-owning, cleared on removal.
    LMBarField *search;
    LMScrollView *listScroll, *resourcesScroll, *inspectorScroll;
    LAStats *overview, *resources;
    LAInspector *inspector;
    LAProcessList *list;
    NSTextField *status;
    NSString *message;
    BOOL problem;
    NSRect pane;
}
- (void)start;
- (void)appearance:(NSNotification *)note;
- (void)interval:(id)sender;
- (void)reviewed:(LMReview *)sheet;
- (void)requestSignal:(int)number;
- (void)layout;
- (void)selectionChanged;
- (void)requestDetail;
- (void)openDetail;
- (void)copyInfo:(id)sender;
- (void)refresh:(id)sender;
- (void)clear:(id)sender;
- (void)toggleDetail:(id)sender;
@end

// Hold the model and viewport of the unfiltered collection separately from
// the live result set. An item can move while its inspector or search is open.
@interface LAProcessList : LMRowList {
    LAMonitor *owner;
    NSArray *rows;
    LMSelection *saved;
    NSString *savedAnchor;
    CGFloat savedOffset;
    CGFloat rowHeight, scale;
    NSRect cells[ColumnCount];
    NSString *sortLabel;
    BOOL filtered, twoLines;
}
- (id)initWithOwner:(LAMonitor *)monitor;
- (LAProcessEntry *)selected;
- (void)replace:(NSArray *)results filtered:(BOOL)narrowed reset:(BOOL)reset;
- (void)layout:(LMBarButton **)buttons scale:(CGFloat)size target:(CGFloat)target
         sort:(LASortColumn)column ascending:(BOOL)asc rtl:(BOOL)rtl;
@end

@implementation LAProcessList
- (id)initWithOwner:(LAMonitor *)monitor {
    if ((self = [super initWithFrame:NSZeroRect])) owner = monitor;
    return self;
}
- (void)dealloc {
    [rows release]; [saved release]; [savedAnchor release]; [sortLabel release];
    [super dealloc];
}
- (NSString *)accessibilityLabel { return sortLabel; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [rows count]) return nil;
    LAProcessEntry *entry = [rows objectAtIndex:i];
    return [NSString stringWithFormat:@"%@, PID %d, %@, %@, CPU %@, memory %@, %ld threads, CPU time %@",
        [entry name],[entry pid],[entry user],[entry stateLabel],LAPercent([entry cpuPercent]),
        LABytes([entry rssBytes]),(long)[entry threads],[entry formattedCPUTime]];
}
- (NSRect)rectForRow:(NSUInteger)i {
    return NSMakeRect(0,rowHeight*i,NSWidth([self bounds]),rowHeight);
}
- (LAProcessEntry *)selected {
    NSUInteger index = [[rowSelection indexes] firstIndex];
    return index < [rows count] ? [rows objectAtIndex:index] : nil;
}
- (BOOL)selectRow:(NSUInteger)i {
    if ([LMReview activeIn:[self window]] || (i!=NSNotFound && i>=[rows count])) return NO;
    [rowSelection setIndexes:i==NSNotFound ? [NSIndexSet indexSet] : [NSIndexSet indexSetWithIndex:i]];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    if (i!=NSNotFound) [self scrollRectToVisible:[self rectForRow:i]];
    [owner selectionChanged];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i] || i==NSNotFound) return NO;
    [owner openDetail];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = floor(point.y/rowHeight);
    if (i >= [rows count]) return;
    [[self window] makeFirstResponder:self];
    if ([event clickCount]==2) [self activateRow:i];
    else [self selectRow:i];
}
- (void)copy:(id)sender { [owner copyInfo:sender]; }
- (void)fitRows {
    NSSize page = [[[self enclosingScrollView] contentView] bounds].size;
    NSSize size = NSMakeSize(page.width,MAX(page.height,rowHeight*[rows count]));
    if (!NSEqualSizes(size,[self frame].size)) [self setFrameSize:size];
}
- (void)replace:(NSArray *)results filtered:(BOOL)narrowed reset:(BOOL)reset {
    NSRect visible = [[[self enclosingScrollView] contentView] bounds];
    CGFloat y = NSMinY(visible);
    NSUInteger focus = [rowSelection focusIndex];
    BOOL follow = focus < [rows count] && NSIntersectsRect(visible,[self rectForRow:focus]);
    NSUInteger first = follow ? focus : (rowHeight ? floor(y/rowHeight) : 0);
    NSString *anchor = first<[rows count] ? [[rows objectAtIndex:first] identity] : nil;
    CGFloat offset = y-first*rowHeight;
    if (narrowed && !filtered) {
        saved = [rowSelection copy];
        savedAnchor = [anchor copy];
        savedOffset = rowHeight ? offset/rowHeight : 0;
    } else if (!narrowed && filtered) {
        [rowSelection release]; rowSelection = saved; saved = nil;
        anchor = [savedAnchor autorelease]; savedAnchor = nil;
        offset = savedOffset*rowHeight;
        reset = NO;
    }
    filtered = narrowed;
    [results retain]; [rows release]; rows = results;
    NSArray *keys = [rows valueForKey:@"identity"];
    if (reset) {
        anchor = nil;
        y = 0;
        [rowSelection setIndexes:[NSIndexSet indexSet]];
    }
    [rowSelection publish:keys];
    if ([keys count] && ![[rowSelection indexes] count] && (reset || ![rowSelection focusedKey]))
        [rowSelection setIndexes:[NSIndexSet indexSetWithIndex:0]];
    [self fitRows];
    NSUInteger index = anchor ? [keys indexOfObject:anchor] : NSNotFound;
    if (index == NSNotFound && follow && !reset) index = [rowSelection focusIndex];
    if (index != NSNotFound) y = index*rowHeight+offset;
    y = MAX(0,MIN(y,NSHeight([self frame])-NSHeight(visible)));
    if (y != NSMinY([[[self enclosingScrollView] contentView] bounds])) [self scrollPoint:NSMakePoint(0,y)];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (void)layout:(LMBarButton **)buttons scale:(CGFloat)size target:(CGFloat)target
          sort:(LASortColumn)column ascending:(BOOL)asc rtl:(BOOL)rtl {
    scale = size;
    CGFloat old = rowHeight;
    CGFloat scroll = NSMinY([[[self enclosingScrollView] contentView] bounds]);
    twoLines = NSWidth([[[self enclosingScrollView] contentView] bounds]) < LMLayoutListMax*scale;
    rowHeight = MAX(target,ceil((twoLines ? LMSizeRow+LMTypeCaptionHeight : LMSizeRow)*scale));
    [self fitRows];
    if (old && old!=rowHeight) [self scrollPoint:NSMakePoint(0,scroll*rowHeight/old)];
    [sortLabel release];
    sortLabel = [[NSString alloc] initWithFormat:@"Processes by %@, %@",columns[column],asc ? @"ascending" : @"descending"];
    CGFloat width = NSWidth([self bounds]), free = width;
    // Reserve identity first. Reintroduce measurements in priority order.
    CGFloat widths[ColumnCount] = {0};
    int priority[] = {LASortByCPU,LASortByMemory,LASortByPID,LASortByUser,LASortByThreads,LASortByCPUTime};
    NSString *examples[] = {@"100.0%",@"999.9 MiB",@"4194304",@"Process",@"systemd",@"Threads ↓",@"CPU time ↓"};
    for (int i=0;i<ColumnCount-1;i++) {
        int k = priority[i];
        CGFloat preferred = ceil([LMFont(LMTypeLabelSize*scale,YES) widthOfString:examples[k]])+2*LMSpace3;
        if (k==LASortByMemory || k==LASortByUser || k==LASortByPID) preferred += LMSpace3;
        if (k==LASortByPID && twoLines) continue;
        if (free < preferred+(LMLayoutNavigationMin-LMSpace10)*scale) break;
        widths[k] = preferred;
        free -= preferred;
    }
    widths[LASortByName] = free;
    int order[] = {LASortByName,LASortByPID,LASortByUser,LASortByCPU,LASortByMemory,LASortByThreads,LASortByCPUTime};
    CGFloat x = 0;
    NSRect clip = [[self enclosingScrollView] frame];
    for (int i=0;i<ColumnCount;i++) {
        int k = order[i];
        cells[k] = LMLogicalRect([self bounds],NSMakeRect(x,0,widths[k],rowHeight),rtl);
        [buttons[k] setHidden:widths[k]==0 || [self isHiddenOrHasHiddenAncestor]];
        if (widths[k]) {
            NSString *label = k==column ? [columns[k] stringByAppendingString:asc ? @" ↑" : @" ↓"] : columns[k];
            [buttons[k] configure:k==column ? sortLabel : [@"Sort by " stringByAppendingString:label]
                label:label selected:k==column palette:LMPaletteCurrent()];
            CGFloat width = k==LASortByName ? MIN(widths[k],LMLayoutListMin*scale/2) : widths[k];
            [buttons[k] setFrame:NSMakeRect(NSMinX(clip)+NSMinX(cells[k]),NSMinY(clip)-target,width,target)];
        }
        x += widths[k];
    }
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    LAFill(dirty,p.canvas);
    if (!rowHeight) return;
    if (![rows count] && filtered) {
        LAText(@"No matches · Clear filters",NSMakeRect(0,LMSpace4,NSWidth([self bounds]),rowHeight),
            LMTypeLabelSize*scale,YES,p.muted,NSCenterTextAlignment);
    }
    for (NSUInteger i=floor(MAX(0,NSMinY(dirty))/rowHeight);i<[rows count] && i*rowHeight<NSMaxY(dirty);i++) {
        LAProcessEntry *e = [rows objectAtIndex:i];
        NSRect row = [self rectForRow:i];
        [self drawSelectionForRow:i inRect:NSInsetRect(row,LMSpace1,0)];
        NSString *values[] = {LAPercent([e cpuPercent]),LABytes([e rssBytes]),
            [NSString stringWithFormat:@"%d",[e pid]],[e name],[e user],
            [NSString stringWithFormat:@"%ld",(long)[e threads]],[e formattedCPUTime]};
        for (int k=0;k<ColumnCount;k++) {
            if (!NSWidth(cells[k])) continue;
            NSRect field = NSOffsetRect(cells[k],0,NSMinY(row));
            if (k == LASortByName) {
                unsigned ink = [e stateChar]=='R' ? p.success : [e stateChar]=='D' ? p.warning :
                    [e stateChar]=='Z' || [e stateChar]=='T' ? p.critical : p.outline;
                [LMRawColor(ink) set];
                NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(
                    NSMinX(field)+LMSpace4,NSMidY(row)-LMSpace1,LMSpace2,LMSpace2)];
                if ([e stateChar]=='S' || [e stateChar]=='I') [dot stroke]; else [dot fill];
                field.origin.x += LMSpace7;
                field.size.width -= LMSpace7+LMSpace2;
                if (twoLines) {
                    NSRect second = field;
                    second.origin.y = NSMidY(row);
                    second.size.height = LMTypeLabelHeight*scale;
                    second.size.width = NSWidth([self bounds])-second.origin.x-LMSpace2;
                    NSString *caption = [NSString stringWithFormat:@"PID %d   ·   %@   ·   %@",[e pid],[e stateLabel],[e user]];
                    LAText(caption,second,LMTypeCaptionSize*scale,NO,p.muted,NSLeftTextAlignment);
                } else if (NSWidth(field)>LMLayoutNavigationMin*scale) {
                    CGFloat state = LMSpace10*scale+LMSpace6;
                    LAText([e stateLabel],field,LMTypeCaptionSize*scale,NO,p.muted,NSRightTextAlignment);
                    field.size.width -= state;
                }
            } else {
                if (k==LASortByCPU && [e cpuPercent]>0)
                    LAFill(NSMakeRect(NSMinX(field)+LMSpace2,NSMaxY(field)-LMSpace1,
                        (NSWidth(field)-2*LMSpace2)*[e cpuPercent]/100,LMStrokeFocus),p.accentText);
                field = NSInsetRect(field,LMSpace2,0);
            }
            if (twoLines) {
                field.size.height = LMTypeLabelHeight*scale;
                field.origin.y += LMSpace1;
            }
            LAText(values[k],field,LMTypeLabelSize*scale,k==LASortByName,
                k==LASortByCPU && [e cpuPercent]>0 ? p.accentText : p.ink,
                k==LASortByName ? NSLeftTextAlignment : NSCenterTextAlignment);
        }
    }
}
@end

@implementation LAMonitor
- (BOOL)isFlipped { return YES; }
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [sample release]; [detail release]; [detailKey release];
    [worker release]; [review release]; [receipt release]; [message release];
    [super dealloc];
}
- (LMBarButton *)button:(NSString *)label action:(SEL)action tag:(NSInteger)tag {
    LMBarButton *button = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [button setTarget:self]; [button setAction:action]; [button setTag:tag];
    [button setFont:LMFont(LMTypeLabelSize*scale,NO)];
    [button configure:label label:label selected:NO palette:LMPaletteCurrent()];
    [self addSubview:button];
    return button;
}
- (LMScrollView *)scroll:(NSView *)document {
    LMScrollView *scroll = [[[LMScrollView alloc] initWithFrame:[self bounds]] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setHasVerticalScroller:YES];
    [scroll setScrollTextScale:scale];
    [scroll setDocumentView:document];
    [self addSubview:scroll];
    return scroll;
}
- (void)add:(NSString *)title to:(NSMenu *)menu action:(SEL)selector key:(NSString *)key tag:(int)tag {
    id item = [menu addItemWithTitle:title action:selector keyEquivalent:key];
    [item setTarget:self]; [item setTag:tag];
}
- (void)choices:(NSMenu *)menu action:(SEL)selector {
    BOOL isSort = selector == @selector(sort:), isMode = selector == @selector(mode:);
    for (int i=0;i<(isSort ? ColumnCount : 3);i++) {
        NSString *name = isSort ? columns[i] : isMode ? modes[i] : scopes[i];
        [self add:name to:menu action:selector key:isMode ? [NSString stringWithFormat:@"%d",i+1] : @"" tag:i];
    }
}
- (void)menu:(LMBarButton *)sender {
    if (review) return;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:[sender command]] autorelease];
    [self choices:menu action:sender==modeMenu ? @selector(mode:) : sender==sortMenu ? @selector(sort:) : @selector(scope:)];
    [menu update];
    // A live clip view can repaint over the theme's in-window menu. Leave
    // the visible snapshot in place until that particular overlay closes.
    NSView *previous = [[self subviews] lastObject];
    [sender showMenu:menu];
    NSView *top = [[self subviews] lastObject];
    if (top != previous) popup = top;
}
- (void)willRemoveSubview:(NSView *)view {
    if (view==popup) popup = nil;
    [super willRemoveSubview:view];
}
- (void)installMenu {
    NSMenu *view = LMUtilityMenu(@"Activity Monitor",@"View",YES);
    NSMenu *edit = [[[NSApp mainMenu] itemAtIndex:1] submenu];
    [edit addItem:[NSMenuItem separatorItem]];
    [self add:@"Find Processes" to:edit action:@selector(find:) key:@"f" tag:0];
    [self add:@"Clear Filters" to:edit action:@selector(clear:) key:@"" tag:0];
    [self choices:view action:@selector(mode:)];
    [view addItem:[NSMenuItem separatorItem]];
    [self add:@"Process Details" to:view action:@selector(toggleDetail:) key:@"i" tag:0];
    [self choices:LMSubmenu(view,@"Filter") action:@selector(scope:)];
    [self choices:LMSubmenu(view,@"Sort By") action:@selector(sort:)];
    [view addItem:[NSMenuItem separatorItem]];
    [self add:@"Refresh Now" to:view action:@selector(refresh:) key:@"r" tag:0];
    [self add:@"Pause Updates" to:view action:@selector(pause:) key:@"p" tag:0];
    NSMenu *frequency = LMSubmenu(view,@"Update Interval");
    int ms[] = {500,1000,2000,5000};
    for (int i=0;i<4;i++) [self add:[NSString stringWithFormat:@"%g s",ms[i]/1000.]
        to:frequency action:@selector(interval:) key:@"" tag:ms[i]];
    NSMenu *process = [[[NSMenu alloc] initWithTitle:@"Process"] autorelease];
    [[NSApp mainMenu] setSubmenu:process forItem:[[NSApp mainMenu] insertItemWithTitle:@"Process"
        action:NULL keyEquivalent:@"" atIndex:3]];
    [self add:@"Copy Info" to:process action:@selector(copyInfo:) key:@"" tag:0];
    [self add:@"Quit Process…" to:process action:@selector(signal:) key:@"k" tag:SIGTERM];
    [self add:@"Force Quit Process…" to:process action:@selector(signal:) key:@"K" tag:SIGKILL];
}
- (BOOL)validateMenuItem:(id)item {
    if (review) return NO;
    SEL action = [item action];
    if (action==@selector(mode:)) [item setState:[item tag]==mode];
    if (action==@selector(scope:)) [item setState:[item tag]==scope];
    if (action==@selector(sort:)) [item setState:[item tag]==sort];
    if (action==@selector(interval:)) [item setState:[item tag]==round(interval*1000)];
    if (action==@selector(pause:)) [item setTitle:paused ? @"Resume Updates" : @"Pause Updates"];
    if (action==@selector(signal:)) return mode!=Resources && [list selected] && ![[list selected] signalRestriction];
    if (action==@selector(copyInfo:)) return mode!=Resources && [list selected]!=nil;
    if (action==@selector(toggleDetail:)) return mode!=Resources && ([list selected] || showDetail);
    if (action==@selector(clear:)) return scope || [[search stringValue] length];
    return YES;
}

- (void)start {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    scale = MAX(1,MIN(2,[defaults doubleForKey:@"LumenTextScale"]));
    touch = [defaults boolForKey:@"LumenTouch"];
    rtl = [defaults boolForKey:@"LumenRightToLeft"] ||
        [self userInterfaceLayoutDirection]==NSUserInterfaceLayoutDirectionRightToLeft;
    interval = [defaults doubleForKey:@"Interval"];
    if (!(interval>=.25 && interval<=10)) interval = 1;
    target = MAX(touch ? LMSizeTouchTarget : LMSizeTarget,ceil(LMTypeLabelHeight*scale)+LMSpace3);
    NSString *initial = [[defaults stringForKey:@"View"] lowercaseString];
    mode = [initial isEqual:@"processes"] ? Processes : [initial isEqual:@"resources"] ? Resources : Overview;
    worker = [NSOperationQueue new];
    [worker setMaxConcurrentOperationCount:1];
    [self installMenu];
    NSWindow *window = [self window];
    [window setDelegate:self];
    [window setAcceptsMouseMovedEvents:YES];
    header = LMHeaderClass() ? LMSizeHeader : 0;
    [LMHeaderClass() attachTo:self title:@"Activity Monitor"];
    for (int i=0;i<3;i++) tabs[i] = [self button:modes[i] action:@selector(mode:) tag:i];
    mark = [[[LMBarMark alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:mark];
    modeMenu = [self button:@"View" action:@selector(menu:) tag:0];
    pause = [self button:@"Pause" action:@selector(pause:) tag:0];
    refresh = [self button:@"Refresh" action:@selector(refresh:) tag:0];
    overview = [[[LAStats alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:overview];
    search = [[[LMBarField alloc] initWithFrame:NSMakeRect(0,0,LMLayoutListMin,target)] autorelease];
    [search setToolTip:@"Find processes by name, user, command or PID (Ctrl+F)"];
    [[search cell] setPlaceholderString:@"Find processes"];
    [search setFont:LMFont(LMTypeLabelSize*scale,NO)];
    [search setDelegate:self]; [search setTarget:self]; [search setAction:@selector(submit:)];
    [[search cell] setScrollable:YES];
    [self addSubview:search];
    clear = [self button:@"Clear" action:@selector(clear:) tag:0];
    scopeMenu = [self button:@"Filter" action:@selector(menu:) tag:0];
    sortMenu = [self button:@"Sort" action:@selector(menu:) tag:0];
    inspect = [self button:@"Details" action:@selector(toggleDetail:) tag:0];
    for (int i=0;i<ColumnCount;i++) titles[i] = [self button:columns[i] action:@selector(sort:) tag:i];
    list = [[[LAProcessList alloc] initWithOwner:self] autorelease];
    listScroll = [self scroll:list];
    inspector = [[[LAInspector alloc] initWithFrame:NSZeroRect] autorelease];
    inspectorScroll = [self scroll:inspector];
    resources = [[[LAStats alloc] initWithFrame:NSZeroRect] autorelease];
    // Resources must accept keyboard focus before the first sample arrives.
    [resources update:nil scale:scale expanded:YES];
    resourcesScroll = [self scroll:resources];
    copyInfo = [self button:@"Copy Info" action:@selector(copyInfo:) tag:0];
    quit = [self button:@"Quit…" action:@selector(signal:) tag:SIGTERM];
    force = [self button:@"Force Quit…" action:@selector(signal:) tag:SIGKILL];
    status = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [status setEditable:NO]; [status setBezeled:NO]; [status setBordered:NO];
    [[status cell] setWraps:NO];
    [status setDrawsBackground:NO]; [status setFont:LMFont(LMTypeCaptionSize*scale,NO)];
    [self addSubview:status];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearance:)
        name:LMAppearanceDidChangeNotification object:nil];
    [window setAutorecalculatesKeyViewLoop:YES];
    [window setContentMinSize:NSMakeSize(ceil(LMLayoutCompactMin*scale),header+target*9+LMSpace10)];
    [self appearance:nil];
    [window recalculateKeyViewLoop];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:mode==Resources ? (NSView *)resources : (NSView *)list];
    [self interval:nil];
    [self refresh:nil];
}
- (void)appearance:(NSNotification *)note {
    LMPalette p = LMPaletteCurrent();
    [search setTextColor:LMRawColor(p.ink)];
    [search setBackgroundColor:LMRawColor(p.canvas)];
    for (NSView *view in [self subviews]) {
        if ([view isKindOfClass:[LMBarButton class]]) {
            LMBarButton *button = (LMBarButton *)view;
            [button configure:[button command] label:[button title] selected:NO palette:p];
        }
        [view setNeedsDisplay:YES];
    }
    [listScroll setBackgroundColor:LMRawColor(p.canvas)];
    [inspectorScroll setBackgroundColor:LMRawColor(p.windowBg)];
    [resourcesScroll setBackgroundColor:LMRawColor(p.canvas)];
    [self layout];
}
- (void)status {
    NSString *text = !sample ? @"Reading processes…" : [NSString stringWithFormat:
        @"%lu of %lu processes   ·   %lu threads   ·   %@   ·   Every %g s",
        (unsigned long)[[list lumenAccessibilityItemIDs] count],(unsigned long)[sample totalProcesses],
        (unsigned long)[sample totalThreads],[LAProcSampler formatUptime:[sample uptimeSeconds]],interval];
    if (NSWidth([status frame]) < LMLayoutListMax*scale && sample)
        text = [NSString stringWithFormat:@"%lu of %lu processes   ·   %lu threads",
            (unsigned long)[[list lumenAccessibilityItemIDs] count],(unsigned long)[sample totalProcesses],
            (unsigned long)[sample totalThreads]];
    if (mode==Resources) text = [NSString stringWithFormat:@"Last %lu sample%@   ·   Every %g s",
        (unsigned long)[sample historyCount],[sample historyCount] == 1 ? @"" : @"s",interval];
    if (paused) text = [@"Paused   ·   " stringByAppendingString:text];
    if (unavailable) text = @"Cannot read /proc. Refresh to retry.";
    else if (message) text = message;
    else if (showDetail && mode!=Resources && [[list selected] signalRestriction]) text = [[list selected] signalRestriction];
    [status setTextColor:LMRawColor(unavailable || problem ? LMPaletteCurrent().critical : LMPaletteCurrent().muted)];
    if (![[status toolTip] isEqual:text]) [status setToolTip:text];
    [status setStringValue:LMFit(text,NSWidth([status frame])-LMSpace2,
        [NSDictionary dictionaryWithObject:[status font] forKey:NSFontAttributeName])];
}
- (void)feedback:(NSString *)text error:(BOOL)error {
    [message release]; message = [text copy]; problem = error;
    [self status];
    if (message) LMAnnounce(self,message);
}
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    if (!status) return;
    NSResponder *focus = [[self window] firstResponder];
    [self layout];
    if ([focus isKindOfClass:[NSView class]] && [(NSView *)focus isHiddenOrHasHiddenAncestor] && !review)
        [[self window] makeFirstResponder:mode==Resources ? (NSView *)resources :
            [listScroll isHidden] ? (NSView *)inspector : (NSView *)list];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    LAFill(dirty,p.windowBg);
    if (!NSIsEmptyRect(pane)) {
        CGFloat x = rtl ? NSMaxX(pane) : NSMinX(pane);
        LAFill(NSMakeRect(x,NSMinY(pane),LMStrokeRule,NSHeight(pane)),p.border);
    }
}
- (void)place:(NSView *)view x:(CGFloat)x y:(CGFloat)y width:(CGFloat)w {
    [view setFrame:LMLogicalRect([self bounds],NSMakeRect(x,y,w,target),rtl)];
}
- (void)fit:(LMScrollView *)scroll frame:(NSRect)frame {
    if (!NSEqualRects(frame,[scroll frame])) [scroll setFrame:frame];
    NSSize size = [[scroll contentView] bounds].size;
    id doc = [scroll documentView];
    size.height = MAX(size.height,[doc heightForWidth:size.width]);
    if (!NSEqualSizes(size,[doc frame].size)) [doc setFrameSize:size];
}
- (void)layout {
    LMPalette p = LMPaletteCurrent();
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]), gap = LMSpace2;
    CGFloat inset = LMSpace4, y = header+gap;
    CGFloat unit = ceil(LMSpace10*scale), tab = unit+LMSpace8*scale;
    BOOL compact = w < 3*tab+3*unit+2*inset+4*gap;
    [modeMenu setHidden:!compact];
    [modeMenu configure:[@"View · " stringByAppendingString:modes[mode]] label:modes[mode] selected:YES palette:p];
    [self place:modeMenu x:inset y:y width:tab+gap];
    [mark setHidden:compact];
    for (int i=0;i<3;i++) {
        [tabs[i] setHidden:compact];
        [tabs[i] configure:modes[i] label:modes[i] selected:i==mode palette:p];
        [self place:tabs[i] x:inset+i*(tab+gap) y:y width:tab];
    }
    [mark setFrame:NSMakeRect(0,y,w,target)];
    [mark selectRect:NSMakeRect(NSMinX([tabs[mode] frame]),0,tab,target) color:p.accentText animated:animatingMark];
    animatingMark = NO;
    [pause configure:paused ? @"Resume updates (Ctrl+P)" : @"Pause updates (Ctrl+P)"
        label:paused ? @"Resume" : @"Pause" selected:paused palette:p];
    CGFloat action = unit+LMSpace4;
    [self place:pause x:w-inset-2*action-gap y:y width:action];
    [self place:refresh x:w-inset-action y:y width:action];
    y += target+gap;
    CGFloat bottom = h-MAX(target,LMTypeCaptionHeight*scale+LMSpace3);
    [status setFrame:NSMakeRect(inset,bottom+gap,w-2*inset,h-bottom-gap)];
    BOOL stats = mode==Resources;
    [resourcesScroll setHidden:!stats];
    [overview setHidden:mode!=Overview];
    if (stats) [self fit:resourcesScroll frame:NSMakeRect(0,y,w,bottom-y)];
    if (mode==Overview) {
        CGFloat height = [overview heightForWidth:w];
        if (bottom-y-height < 5*target) height = 0;
        [overview setFrame:NSMakeRect(0,y,w,height)];
        y += height;
    }
    CGFloat filter = 2*unit+gap;
    BOOL wrap = w < 2*filter+2*action+LMLayoutNavigationMin*scale+2*inset+4*gap;
    CGFloat query = wrap ? w-2*inset-action-gap :
        MIN(LMLayoutDetailMin*scale,w-2*inset-2*filter-2*action-4*gap);
    [search setHidden:stats]; [clear setHidden:stats];
    [scopeMenu setHidden:stats]; [sortMenu setHidden:stats]; [inspect setHidden:stats];
    y += gap;
    [self place:search x:inset y:y width:query];
    [self place:clear x:inset+query+gap y:y width:action];
    if (wrap) y += target+gap;
    CGFloat start = wrap ? inset : inset+query+action+2*gap;
    filter = MIN(filter,floor((w-inset-start-action-2*gap)/2));
    [self place:scopeMenu x:start y:y width:filter];
    [self place:sortMenu x:start+filter+gap y:y width:filter];
    [self place:inspect x:w-inset-action y:y width:action];
    NSString *filterLabel = filter < 2*unit ? (scope==LAFilterAll ? @"All" : scope==LAFilterMine ? @"Mine" : @"Active") : scopes[scope];
    [scopeMenu configure:scopes[scope] label:scope ? filterLabel : [filterLabel stringByAppendingString:@" ▾"] selected:scope!=0 palette:p];
    NSString *order = [NSString stringWithFormat:@"%@ %@",columns[sort],ascending ? @"↑" : @"↓"];
    NSString *sortTitle = [@"Sort by " stringByAppendingString:order];
    [sortMenu configure:sortTitle label:filter < 2*unit || sort==LASortByCPUTime ? order : sortTitle selected:NO palette:p];
    y += target+gap;
    NSRect area = NSMakeRect(0,y,w,MAX(1,bottom-y));
    CGFloat min = LMLayoutDetailMin*scale;
    BOOL dock = w >= min+LMLayoutListMin*scale;
    BOOL detailVisible = !stats && (dock ? showDetail : page);
    BOOL listVisible = !stats && (dock || !page);
    LMUtilityLayout split = LMUtilitySplitForSize(area,min,showDetail,detailVisible ? 1 : 0,min,scale,rtl);
    pane = detailVisible ? (dock ? split.pane : area) : NSZeroRect;
    [inspect configure:@"Toggle process details (Ctrl+I)" label:!dock && page ? @"Back" : @"Details"
        selected:detailVisible palette:p];
    [listScroll setHidden:!listVisible];
    if (listVisible) {
        NSRect r = split.work;
        r.origin.y += target; r.size.height = MAX(1,r.size.height-target);
        if (!NSEqualRects([listScroll frame],r)) [listScroll setFrame:r];
        [list layout:titles scale:scale target:target sort:sort ascending:ascending rtl:rtl];
    } else for (int i=0;i<ColumnCount;i++) [titles[i] setHidden:YES];
    [inspectorScroll setHidden:!detailVisible];
    LMBarButton *actions[] = {copyInfo,quit,force};
    for (int i=0;i<3;i++) [actions[i] setHidden:!detailVisible];
    if (detailVisible) {
        NSRect body = NSInsetRect(pane,LMStrokeRule,0);
        body.size.height -= target+2*gap;
        [self fit:inspectorScroll frame:body];
        CGFloat widths[] = {ceil(NSWidth(pane)*.32),ceil(NSWidth(pane)*.22),0};
        CGFloat x = NSMinX(pane)+gap;
        for (int i=0;i<3;i++) {
            CGFloat size = i==2 ? NSMaxX(pane)-gap-x : widths[i];
            [actions[i] setFrame:LMLogicalRect(pane,NSMakeRect(x,bottom-target-gap,size,target),rtl)];
            x += size+gap;
        }
    }
    [inspect setEnabled:detailVisible || [list selected]!=nil];
    [copyInfo setEnabled:[list selected]!=nil];
    BOOL allowed = [list selected] && ![[list selected] signalRestriction];
    [quit setEnabled:allowed]; [force setEnabled:allowed];
    [clear setEnabled:scope || [[search stringValue] length]];
    [self status];
    [self setNeedsDisplay:YES];
}

- (void)replaceRows:(BOOL)reset {
    NSString *query = [search stringValue];
    NSArray *rows = [sample filteredProcessesWithScope:scope query:query sortBy:sort ascending:ascending];
    [list replace:rows filtered:scope || [query length] reset:reset];
}
- (void)rebuild:(BOOL)reset {
    [self replaceRows:reset];
    [self selectionChanged];
}
- (void)selectionChanged {
    LAProcessEntry *entry = [list selected];
    if (entry ? ![[entry identity] isEqual:detailKey] : detailKey!=nil) {
        [detailKey release]; detailKey = [[entry identity] copy];
        [detail release]; detail = nil;
        [inspector scrollPoint:NSZeroPoint];
    }
    [inspector update:entry detail:detail scale:scale];
    [self layout];
    if (!detail && entry) [self requestDetail];
}
- (void)mode:(id)sender {
    if (review || [sender tag]==mode) return;
    mode = [sender tag];
    animatingMark = YES;
    [self layout];
    if (![inspectorScroll isHidden]) [self requestDetail];
    [[self window] makeFirstResponder:mode==Resources ? (NSView *)resources :
        [listScroll isHidden] ? (NSView *)inspector : (NSView *)list];
}
- (void)scope:(id)sender {
    if (review) return;
    scope = [sender tag];
    [self rebuild:YES];
}
- (void)sort:(id)sender {
    if (review) return;
    LASortColumn field = [sender tag];
    ascending = sort==field ? !ascending : field==LASortByName || field==LASortByUser || field==LASortByPID;
    sort = field;
    [self rebuild:NO];
    LMAnnounce(self,[list accessibilityLabel]);
}
- (void)openDetail {
    if (review || ![list selected]) return;
    showDetail = page = YES;
    [self layout];
    [[self window] makeFirstResponder:inspector];
    [self requestDetail];
}
- (void)toggleDetail:(id)sender {
    if (review || mode==Resources) return;
    if ([inspectorScroll isHidden]) [self openDetail];
    else {
        showDetail = page = NO;
        [self layout];
        [[self window] makeFirstResponder:list];
    }
}
- (void)find:(id)sender {
    if (review) return;
    if (mode==Resources) [self mode:tabs[Processes]];
    page = NO;
    [self layout];
    [[self window] makeFirstResponder:search];
    [search selectText:nil];
}
- (void)clear:(id)sender {
    if (review) return;
    if (mode==Resources) [self mode:tabs[Processes]];
    [[self window] makeFirstResponder:list];
    [search setStringValue:@""];
    scope = LAFilterAll;
    page = NO;
    [self rebuild:NO];
    [[self window] makeFirstResponder:list];
}
- (void)controlTextDidChange:(NSNotification *)note {
    if (!review) {
        page = NO;
        [self rebuild:YES];
    }
}
- (void)submit:(id)sender {
    if (review || ![[list lumenAccessibilityItemIDs] count]) return;
    page = NO;
    [self layout];
    [[self window] makeFirstResponder:list];
    [list selectRow:0];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)action {
    if (action==@selector(cancelOperation:)) { [self clear:nil]; return YES; }
    return NO;
}
- (void)cancelOperation:(id)sender {
    if (mode==Resources) [self mode:tabs[Overview]];
    else if (![inspectorScroll isHidden]) [self toggleDetail:nil];
    else [self clear:nil];
}
- (void)copyInfo:(id)sender {
    LAProcessEntry *entry = [list selected];
    if (review || !entry || mode==Resources) return;
    NSString *text = [NSString stringWithFormat:@"%@ (PID %d, PPID %d, User %@, State %@, CPU %@, RSS %@, Threads %ld) · %@",
        [entry name],[entry pid],[entry ppid],[entry user],[entry stateLabel],LAPercent([entry cpuPercent]),
        LABytes([entry rssBytes]),(long)[entry threads],[entry commandLine]];
    NSView *source = [copyInfo isHidden] ? (NSView *)list : (NSView *)copyInfo;
    if (!LMCopyPlainText(text,source,[source visibleRect])) [self feedback:@"Copy failed. Try Copy Info again." error:YES];
}
- (void)signal:(id)sender {
    [self requestSignal:[sender tag]];
}
- (void)requestSignal:(int)number {
    if (review || mode==Resources) return;
    LAProcessEntry *entry = [list selected];
    NSString *error = nil;
    review = [[LAProcessReview alloc] initWithEntry:entry signal:number error:&error];
    if (!review) { [self feedback:error error:YES]; return; }
    BOOL hard = number==SIGKILL;
    NSString *verb = hard ? @"Force Quit" : @"Quit";
    NSString *title = [NSString stringWithFormat:@"%@ %@?",verb,[entry name]];
    struct timespec boot;
    clock_gettime(CLOCK_BOOTTIME,&boot);
    NSDate *start = [NSDate dateWithTimeIntervalSinceNow:
        (double)[entry startTimeTicks]/sysconf(_SC_CLK_TCK)-boot.tv_sec-boot.tv_nsec/1e9];
    NSString *started = [NSDateFormatter localizedStringFromDate:start dateStyle:NSDateFormatterShortStyle
        timeStyle:NSDateFormatterMediumStyle];
    NSString *body = [NSString stringWithFormat:@"PID %d   ·   %@\nStarted %@\n\n%@",
        [entry pid],[entry user],started,hard ?
        @"SIGKILL stops this process immediately. Unsaved work will be lost." :
        @"SIGTERM asks this process to quit. Unsaved work may be lost. The process can ignore the request."];
    receipt = [[NSString alloc] initWithFormat:@"%@ sent to PID %d. Refresh to check its state.",
        hard ? @"SIGKILL" : @"SIGTERM",[entry pid]];
    LMReview *sheet = [LMReview presentIn:[self window] header:header title:title explanation:body
        confirm:verb target:self action:@selector(reviewed:)];
    if (sheet) [sheet setTextScale:scale touch:touch rightToLeft:rtl];
    else [self reviewed:nil];
}
- (void)reviewed:(LMReview *)sheet {
    if ([sheet confirmed]) {
        NSString *failure = [review sendOnce];
        [self feedback:failure ?: receipt error:failure!=nil];
    }
    [receipt release]; receipt = nil;
    [review release]; review = nil;
    if (!paused) [self refresh:nil];
}
- (BOOL)windowShouldClose:(id)sender {
    if (!review) return YES;
    [[LMReview activeIn:[self window]] cancel:nil];
    return NO;
}
- (void)windowWillClose:(NSNotification *)note {
    closed = YES;
    [worker cancelAllOperations];
    [timer invalidate]; timer = nil;
}
- (void)interval:(id)sender {
    if (review) return;
    if (sender && [sender tag] != round(interval*1000)) {
        interval = [sender tag]/1000.;
        restartSeries = YES;
        if (!paused) [self refresh:nil];
    }
    [timer invalidate];
    timer = [NSTimer scheduledTimerWithTimeInterval:interval target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [self status];
}
- (void)pause:(id)sender {
    if (review) return;
    paused = !paused;
    manualPending = NO;
    if (!paused) restartSeries = YES;
    [self layout];
    if (!paused) [self refresh:nil];
}
- (void)tick:(id)sender { if (!paused) [self refresh:nil]; }

// One sampler at a time. Workers never access views. Detail jobs carry the
// exact process and are discarded on a selection change, even when paused.
- (void)readDetail:(NSArray *)request {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    LAProcessEntry *entry = [request objectAtIndex:1];
    LAProcessDetail *info = [[request objectAtIndex:0] inspectDetailForPID:[entry pid]];
    if (info && [entry stillMatches])
        [self performSelectorOnMainThread:@selector(publishDetail:) withObject:
            [NSArray arrayWithObjects:[entry identity],info,nil] waitUntilDone:NO];
    [pool drain];
}
- (void)requestDetail {
    if ([inspectorScroll isHidden] || !sample || ![list selected]) return;
    NSArray *request = [NSArray arrayWithObjects:sample,[list selected],nil];
    [worker addOperation:[[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(readDetail:)
        object:request] autorelease]];
}
- (void)publishDetail:(NSArray *)result {
    if (closed || review || popup || ![detailKey isEqual:[result objectAtIndex:0]]) return;
    [detail release]; detail = [[result objectAtIndex:1] retain];
    [inspector update:[list selected] detail:detail scale:scale];
    [self fit:inspectorScroll frame:[inspectorScroll frame]];
}
- (void)readSample:(LAProcSampler *)previous {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    LAProcSampler *next = [[LAProcSampler alloc] initWithPrevious:previous];
    [self performSelectorOnMainThread:@selector(publish:) withObject:next waitUntilDone:NO];
    [next release];
    [pool drain];
}
- (void)refresh:(id)sender {
    if (closed || review || popup) return;
    if (sender) {
        manualPending = YES;
        [self feedback:nil error:NO];
    }
    if (sampling) return;
    sampling = YES;
    // Start with a clean CPU baseline. Keep the old snapshot visible until
    // a new one arrives so selection and the viewport remain anchored.
    LAProcSampler *previous = restartSeries ? nil : sample;
    [worker addOperation:[[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(readSample:)
        object:previous] autorelease]];
}
- (void)publish:(LAProcSampler *)next {
    sampling = NO;
    if (closed || review || popup || (sample && paused && !manualPending)) return;
    // A worker from the previous interval may still have been in flight.
    if (restartSeries && [next sampleCount] != 1) { [self refresh:nil]; return; }
    manualPending = NO;
    unavailable = ![next available];
    if (unavailable) { restartSeries = YES; [self status]; return; }
    restartSeries = NO;
    [sample release]; sample = [next retain];
    [resources update:sample scale:scale expanded:YES];
    [overview update:sample scale:scale expanded:NO];
    // Reconcile using the current query, never the one from dispatch time.
    // Avoid moving and refocusing controls on every sample.
    [self replaceRows:NO];
    LAProcessEntry *entry = [list selected];
    if ([next sampleCount]==1 || ![[entry identity] isEqual:detailKey]) {
        [self selectionChanged];
    } else {
        if (mode==Resources) [self fit:resourcesScroll frame:[resourcesScroll frame]];
        if (![inspectorScroll isHidden]) {
            [inspector update:entry detail:detail scale:scale];
            [self requestDetail];
        }
        [self status];
    }
}
@end

@implementation LAWindow
// GNUstep can consume Escape inside the field editor before it asks its
// delegate. Leave composition, popup tracking and modal keys with AppKit.
- (void)sendEvent:(NSEvent *)event {
    if ([event type]==NSKeyDown && [[event charactersIgnoringModifiers] isEqual:@"\033"] &&
        ![LMReview activeIn:self]) {
        id focus = [self firstResponder];
        if ([focus isKindOfClass:[NSTextView class]] && [focus isFieldEditor] && ![focus hasMarkedText]) {
            [(LAMonitor *)[self contentView] clear:nil];
            return;
        }
        if ([focus isKindOfClass:[LAReadout class]] || [focus isKindOfClass:[LAProcessList class]]) {
            [(LAMonitor *)[self contentView] cancelOperation:nil];
            return;
        }
    }
    [super sendEvent:event];
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSUInteger flags = [event modifierFlags];
    NSString *key = [[event charactersIgnoringModifiers] lowercaseString];
    if ([LMReview activeIn:self] && (flags & (NSCommandKeyMask|NSControlKeyMask))) {
        if ([key isEqual:@"w"]) [self performClose:self];
        return YES;
    }
    if ([LMReview activeIn:self]) return [[LMReview activeIn:self] performKeyEquivalent:event];
    if ((flags & (NSCommandKeyMask|NSControlKeyMask)) && [key isEqual:@"k"]) {
        if (![event isARepeat]) [(LAMonitor *)[self contentView] requestSignal:
            (flags & NSShiftKeyMask) ? SIGKILL : SIGTERM];
        return YES;
    }
    return [super performKeyEquivalent:event];
}
@end

void LAStartMonitor(void) {
    [[LMLifetime shared] handleTerminationOnMainThread];
    NSRect bounds = NSMakeRect(0,0,1180,740);
    LAWindow *window = [[[LAWindow alloc] initWithContentRect:bounds styleMask:NSTitledWindowMask |
        NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO] autorelease];
    [window setTitle:@"Activity Monitor"];
    [window setReleasedWhenClosed:NO];
    LAMonitor *view = [[[LAMonitor alloc] initWithFrame:bounds] autorelease];
    [view setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [window setContentView:view];
    [view start];
}
