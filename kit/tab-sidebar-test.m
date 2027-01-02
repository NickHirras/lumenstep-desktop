// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenTabSidebar.inc>
#import <LumenStep/LumenForm.inc>
#include <assert.h>

@interface Host : NSObject <LMTabSidebarDelegate> {
@public NSInteger chosen, closed, saves;
}
@end
@implementation Host
- (void)newTab:(id)sender {}
- (void)selectTabID:(NSInteger)key { chosen = key; }
- (void)closeTabID:(NSInteger)key { closed = key; }
- (void)tabSidebarLayoutChanged:(LMTabSidebar *)sidebar {}
- (void)tabSidebarPreferencesChanged:(LMTabSidebar *)sidebar { saves++; }
@end

@interface ArchiveHost : Host @end
@implementation ArchiveHost
- (BOOL)isArchivedTabID:(NSInteger)key { return key == 42; }
- (BOOL)canArchiveTabID:(NSInteger)key { return NO; }
@end

@interface IconHost : Host @end
@implementation IconHost
- (NSImage *)tabIconForID:(NSInteger)key {
    return key == 40 ? [[[NSImage alloc] initWithSize:NSMakeSize(16,16)] autorelease] : nil;
}
- (NSString *)tabDetailForID:(NSInteger)key {
    return key == 5 ? @"example.org/posts" : nil;
}
@end

@interface GroupHost : Host { @public NSInteger moved, ungrouped; }
@end
@implementation GroupHost
- (NSString *)tabGroupIDForID:(NSInteger)key { return key == 81 || key == 42 ? @"work" : nil; }
- (NSString *)tabGroupTitleForID:(NSInteger)key { return @"Work"; }
- (NSString *)tabSearchTextForID:(NSInteger)key { return key == 81 ? @"message body" : nil; }
- (void)tabSidebar:(LMTabSidebar *)sidebar moveID:(NSInteger)source ontoID:(NSInteger)target { moved = source * 100 + target; }
- (void)tabSidebar:(LMTabSidebar *)sidebar ungroupID:(NSInteger)source { ungrouped = source; }
@end

@interface FolderHost : GroupHost { @public NSInteger renamed; } @end
@implementation FolderHost
- (void)rename:(NSMenuItem *)item { renamed = [item tag]; }
- (NSMenuItem *)tabRenameItemForID:(NSInteger)key {
    NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:@"Rename…" action:@selector(rename:) keyEquivalent:@""] autorelease];
    [item setTarget:self]; [item setTag:key];
    return item;
}
- (NSMenuItem *)tabRenameItemForGroup:(NSString *)group {
    return [group isEqual:@"work"] ? [self tabRenameItemForID:-1] : nil;
}
- (LMTabActivity)tabActivityForID:(NSInteger)key {
    return key == 19 ? LMTabNeedsAttention : key == 81 ? LMTabWorking : LMTabIdle;
}
@end

// A status whose spoken words differ every time they are asked for, as time passing would.
static int asked;
@interface RestlessStatus : LMRowStatus @end
@implementation RestlessStatus
- (NSString *)spokenAt:(NSTimeInterval)now { return [NSString stringWithFormat:@"asked %d",++asked]; }
@end

// Chats that work, wait, fail and rest, with their states.
@interface ReportHost : FolderHost {
@public
    NSTimeInterval began;
    BOOL calm, restless;
    NSInteger recent;  // when set, the only row that is not weeks old
}
@end
@implementation ReportHost
- (BOOL)isArchivedTabID:(NSInteger)key { return key == 5; }
- (BOOL)canArchiveTabID:(NSInteger)key { return YES; }
- (LMTabActivity)tabActivityForID:(NSInteger)key { return calm ? LMTabIdle : [super tabActivityForID:key]; }
- (LMRowStatus *)tabStatusForID:(NSInteger)key {
    assert(key != 5); // an archived row is never asked
    if (restless) return [RestlessStatus statusWithState:LMRowQuiet since:began-180 words:@"Agent" detail:nil];
    if (recent) return [LMRowStatus statusWithState:LMRowQuiet since:key == recent ? began-180 : began-30*86400
        words:@"Agent" detail:nil];
    if (calm) return [LMRowStatus statusWithState:LMRowQuiet since:began-30*86400 words:@"Agent" detail:nil];
    LMRowState state = key == 81 ? LMRowWorking : key == 42 ? LMRowFailed : key == 19 ? LMRowNeedsYou : LMRowQuiet;
    NSString *words = key == 81 ? @"Working" : key == 42 ? @"Failed" : key == 19 ? @"Needs answer" : @"Agent";
    return [LMRowStatus statusWithState:state since:began-(key == 81 ? 420 : 180) words:words
        detail:key == 81 ? @"Using a tool" : nil];
}
@end

// The same without folders: a plain list with a close button beside each row.
@interface FlatReportHost : ReportHost @end
@implementation FlatReportHost
- (BOOL)respondsToSelector:(SEL)selector {
    return sel_isEqual(selector,@selector(tabActivityForID:)) ? NO : [super respondsToSelector:selector];
}
@end

static NSUInteger refreshed;  // times the rows were brought up to date and said so
@interface TestSidebar : LMTabSidebar
- (void)checkFlatReports;
- (void)checkReports;
- (void)checkOverflowAndSearch;
- (void)checkArchive;
- (void)checkGroups;
- (void)checkFolders;
@end
static BOOL mirrored;
@implementation TestSidebar
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return mirrored ? NSUserInterfaceLayoutDirectionRightToLeft : NSUserInterfaceLayoutDirectionLeftToRight;
}
- (LMTabItem *)itemFor:(NSInteger)key { return [buttons objectForKey:[NSNumber numberWithInteger:key]]; }
- (NSArray *)find:(NSString *)term {
    if (![self isSearching]) [self searchTabs:nil];
    [query setStringValue:term];
    [self controlTextDidChange:nil];
    return matches;
}
- (void)post:(NSString *)name {
    [[NSNotificationCenter defaultCenter] postNotificationName:name object:[self window]];
}
- (void)turnRunLoop { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.2]]; }
- (void)countRefresh:(NSNotification *)note { refreshed++; }
// Only times that can be seen wake the app.
- (void)checkAges {
    ReportHost *host = (ReportHost *)owner;
    NSMutableArray *ids = [NSMutableArray array], *names = [NSMutableArray array];
    for (int i=100; i<140; ++i) {
        [ids addObject:[NSNumber numberWithInt:i]];
        [names addObject:[NSString stringWithFormat:@"Chat %d",i]];
    }
    host->calm = NO; host->recent = 100;
    [self setIDs:ids titles:names selected:100];
    [list scrollPoint:NSZeroPoint];
    assert(agesDue > 0);
    // The one recent chat scrolled out of view: nothing on screen will change.
    [list scrollPoint:NSMakePoint(0,30*LMSizeHeader)];
    assert(!NSIntersectsRect([pane documentVisibleRect],[[self itemFor:100] frame]) && agesDue == 0);
    // Back in view with a time from before it left, it is brought up to date and waited for again.
    [[self itemFor:100] showTime:[[self itemFor:100] timed] text:@"old"];
    [list scrollPoint:NSZeroPoint];
    [self turnRunLoop];
    assert(![[self itemFor:100] timeIsStaleAt:[[NSDate date] timeIntervalSince1970]] && agesDue > 0);
    // Off every screen, minimized or covered, nothing waits, whatever else happens.
    [self post:@"LumenWindowDidLeaveScreens"];
    assert(agesDue == 0);
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LumenKeyboardFocus" object:[NSNumber numberWithInt:0]];
    [self arrange];
    [list scrollPoint:NSMakePoint(0,LMSizeHeader/2)];
    assert(agesDue == 0);
    // A refresh that scrolling asked for does nothing if the list goes out of sight first.
    [self post:@"LumenWindowDidEnterScreens"];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(countRefresh:)
        name:LMAccessibilityCollectionChangedNotification object:self];
    for (int hidden=0; hidden<2; ++hidden) {
        [list scrollPoint:NSMakePoint(0,30*LMSizeHeader)];
        [[self itemFor:100] showTime:[[self itemFor:100] timed] text:@"old"];
        [list scrollPoint:NSZeroPoint];  // the recent row is back in view, out of date
        NSUInteger before = refreshed;
        if (hidden) [self setHidden:YES];
        else [self post:@"LumenWindowDidLeaveScreens"];
        [self turnRunLoop];
        assert(refreshed == before && agesDue == 0);
        if (hidden) [self setHidden:NO];
        else [self post:@"LumenWindowDidEnterScreens"];
    }
    [[NSNotificationCenter defaultCenter] removeObserver:self name:LMAccessibilityCollectionChangedNotification
        object:self];
    [self post:@"LumenWindowDidLeaveScreens"];
    // Seen again, without the keyboard: brought up to date once, and waited for.
    [[self itemFor:100] showTime:[[self itemFor:100] timed] text:@"old"];
    [self post:@"LumenWindowDidEnterScreens"];
    assert(agesDue > 0);
    for (NSView *row in [list subviews]) if ([row isKindOfClass:[LMTabItem class]] && [(LMTabItem *)row timed])
        assert(![(LMTabItem *)row timeIsStaleAt:[[NSDate date] timeIntervalSince1970]] || [row isHidden]);
    host->recent = 0;
    [list scrollPoint:NSZeroPoint];
    [self setIDs:[ids subarrayWithRange:NSMakeRange(0,1)] titles:[names subarrayWithRange:NSMakeRange(0,1)] selected:100];
    assert([buttons count] == 1);
}
- (LMStatusMark *)markOf:(NSView *)row {
    for (NSView *child in [row subviews]) if ([child isKindOfClass:[LMStatusMark class]]) return (LMStatusMark *)child;
    return nil;
}
- (void)checkFlatReports {
    NSNumber *asking = [NSNumber numberWithInt:19];
    [self restoreWidth:LMLayoutNavigationInitial pinned:YES];
    [self setIDs:[NSArray arrayWithObject:asking] titles:[NSArray arrayWithObject:@"Question"] selected:19];
    [self layoutIn:NSMakeRect(0,0,900,700) minimumPage:400];
    assert([[[buttons objectForKey:asking] accessibilityLabel] isEqual:@"Question, Needs answer 3 minutes ago, 1 of 1"]);
    // What the chat is doing is said once: the button beside it would go stale.
    assert([[[closers objectForKey:asking] accessibilityLabel] isEqual:@"Archive Question, 1 of 1"]);
}
- (void)checkReports {
    ReportHost *host = (ReportHost *)owner;
    NSNumber *working = [NSNumber numberWithInt:81], *failed = [NSNumber numberWithInt:42],
        *asking = [NSNumber numberWithInt:19], *quiet = [NSNumber numberWithInt:7], *saved = [NSNumber numberWithInt:5];
    NSArray *ids = [NSArray arrayWithObjects:working,failed,asking,quiet,saved,nil];
    NSArray *labels = [NSArray arrayWithObjects:@"Build",@"Tests",@"Question",@"Trip",@"Old",nil];
    [self restoreWidth:LMLayoutNavigationInitial pinned:YES];
    [self setIDs:ids titles:labels selected:7];
    [self layoutIn:NSMakeRect(0,0,900,700) minimumPage:400];
    [[self window] orderFront:nil];
    [self arrange];
    // Each row says its state in words; two lines; the closed folder keeps the most urgent of its own.
    LMBarButton *question = [buttons objectForKey:asking], *trip = [buttons objectForKey:quiet];
    assert([[question accessibilityLabel] isEqual:@"Question, Needs answer 3 minutes ago, 3 of 5"]);
    // The tooltip says the same, asked for when it is shown.
    assert([(id)question toolTip] == nil && [[[question class] view:question stringForToolTip:0 point:NSZeroPoint
        userData:NULL] isEqual:[question accessibilityLabel]]);
    assert([[trip accessibilityLabel] isEqual:@"Trip, Agent, last active 3 minutes ago, 4 of 5"]);
    assert(NSHeight([question frame]) == LMSizeHeader);
    assert([[self markOf:question] state] == LMRowNeedsYou && [[self markOf:trip] state] == LMRowQuiet);
    LMBarButton *heading = [groupHeadings objectForKey:@"work"], *jump = [shortcuts objectForKey:@"work"];
    assert([[self markOf:heading] state] == LMRowWorking);
    assert([[heading accessibilityLabel] isEqual:@"Open Work, 2 chats, 1 working, 1 failed"]);
    assert([jump tag] == 81);
    assert([[jump accessibilityLabel] isEqual:@"Go to Build, Working for 7 minutes, Using a tool"]);
    // Search finds a chat by what its row says.
    assert([[self find:@"failed"] isEqual:[NSArray arrayWithObject:failed]]);
    assert([[self find:@"needs ans"] isEqual:[NSArray arrayWithObject:asking]]);
    assert([[self find:@"working"] isEqual:[NSArray arrayWithObject:working]]);
    assert([[self find:@"using a tool"] isEqual:[NSArray arrayWithObject:working]]);
    [self endSearch];
    question = [buttons objectForKey:asking]; trip = [buttons objectForKey:quiet];
    heading = [groupHeadings objectForKey:@"work"]; jump = [shortcuts objectForKey:@"work"];
    // Every mark that leads a row keeps one column.
    assert(NSMinX([[self markOf:heading] frame]) == NSMinX([[self markOf:question] frame]));
    assert(NSMinX([[self markOf:jump] frame]) == NSMinX([[self markOf:question] frame]));
    assert(![[self markOf:question] hitTest:NSMakePoint(1,1)]);
    // Arrows walk the rows as they do without states.
    [[self window] makeFirstResponder:question];
    [self step:1];
    assert([[self window] firstResponder] == heading);
    [self step:1];
    assert([[self window] firstResponder] == jump);
    [self step:1];
    assert([[self window] firstResponder] == trip);
    // One timer for the times, none while the list is hidden or when no label will change.
    assert(agesDue > 0);
    [self setHidden:YES];
    assert(agesDue == 0);
    [self setHidden:NO];
    assert(agesDue > 0);
    // Mirrored, the marks lead from the right.
    mirrored = YES;
    [self layoutIn:NSMakeRect(0,0,900,700) minimumPage:400];
    [self arrange];
    assert(NSMinX([[self markOf:question] frame]) > NSWidth([question bounds])/2);
    mirrored = NO;
    // Collapsed, the number keeps its place and the mark sits under it.
    [self togglePin:nil];
    [self layoutIn:NSMakeRect(0,0,900,700) minimumPage:400];
    [self dismiss];
    [self setFrame:NSMakeRect(0,0,LMSizeHeader,700)];
    [self arrange];
    assert(NSHeight([question frame]) == LMSizeHeader);
    assert(NSMinY([[self markOf:question] frame]) >= NSHeight([question bounds])/2);
    assert([[question accessibilityLabel] isEqual:@"Question, Needs answer 3 minutes ago, 3 of 5"]);
    // Collapsed rows are never redrawn for the time, so their names are put together when asked.
    host->restless = YES;
    [self arrange];
    NSString *first = [question accessibilityLabel], *second = [question accessibilityLabel];
    assert(![first isEqual:second] && [second hasPrefix:@"Question, asked "] && agesDue == 0);
    assert(![[[question class] view:question stringForToolTip:0 point:NSZeroPoint userData:NULL] isEqual:second]);
    host->restless = NO;
    // Large text makes rows taller, and a folder never takes its name's room for a mark.
    [[NSUserDefaults standardUserDefaults] setDouble:2 forKey:@"LumenTextScale"];
    [self togglePin:nil];
    [self layoutIn:NSMakeRect(0,0,900,900) minimumPage:400];
    [self setFrame:NSMakeRect(0,0,LMLayoutNavigationInitial,900)];
    [self arrange];
    assert(NSHeight([question frame]) > 2*LMTypeLabelHeight*2);
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenTextScale"];
    [self layoutIn:NSMakeRect(0,0,900,700) minimumPage:400];
    [self setFrame:NSMakeRect(0,0,LMLayoutNavigationInitial,700)];
    // Weeks old, a date never changes: nothing left to wake for.
    host->calm = YES;
    [self setIDs:ids titles:labels selected:7];
    assert([[self markOf:question] isHidden] && agesDue == 0);
    [self checkAges];
    [[self window] orderOut:nil];
}
- (void)checkFolders {
    NSArray *ids = [NSArray arrayWithObjects:[NSNumber numberWithInt:81],[NSNumber numberWithInt:42],
        [NSNumber numberWithInt:19],nil];
    NSArray *labels = [NSArray arrayWithObjects:@"A",@"B",@"Question",nil];
    [self restoreWidth:LMLayoutNavigationMin pinned:YES];
    [self setIDs:ids titles:labels selected:42];
    [self layoutIn:NSMakeRect(0,0,900,500) minimumPage:400];
    LMBarButton *heading = [groupHeadings objectForKey:@"work"];
    LMBarButton *a = [buttons objectForKey:[ids firstObject]], *waiting = [buttons objectForKey:[ids lastObject]];
    assert(heading && ![heading isHidden] && [a isHidden] && ![waiting isHidden]);
    // A list that reports nothing is as it was: one-line rows and no marks.
    assert(NSHeight([waiting frame]) == LMSizeRow && NSHeight([heading frame]) == LMSizeTarget);
    assert(![self markOf:waiting] && ![self markOf:heading] && agesDue == 0);
    assert([[shortcuts objectForKey:@"work"] tag] == 42);
    [self focusSelection];
    assert([[self window] firstResponder] == heading);
    NSEvent *f2 = [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
        windowNumber:[[self window] windowNumber] context:nil characters:@"\uf705"
        charactersIgnoringModifiers:@"\uf705" isARepeat:NO keyCode:0];
    assert([self handleSearchKey:f2] && ((FolderHost *)owner)->renamed == -1);
    assert(!openGroup && selected == 42);
    [self step:-1];
    assert([[self window] firstResponder] == waiting);
    assert([self handleSearchKey:f2] && ((FolderHost *)owner)->renamed == 19);
    [self step:1];
    [heading performClick:nil];
    assert([openGroup isEqual:@"work"] && ![a isHidden] && ![waiting isHidden] && [heading isHidden]);
    assert(selected == 42 && !((Host *)owner)->chosen);
    assert(![folderTitle isHidden] && [othersTitle isHidden]);
    [folderTitle performClick:nil];
    assert(((FolderHost *)owner)->renamed == -1 && selected == 42);
    NSPoint keyPoint = NSMakePoint(-1, -1);
    assert([[self lumenNavigationTitle:-1 at:keyPoint] isEqual:@"All chats"]);
    [self lumenNavigate:-1 at:keyPoint];
    assert([[self window] firstResponder] == heading);
    assert([[self lumenNavigationTitle:1 at:keyPoint] length]);
    [self lumenNavigate:1 at:keyPoint];
    assert([openGroup isEqual:@"work"] && [[self window] firstResponder] == back);
    [back performClick:nil];
    assert([folderTitle isHidden]);
    assert(!openGroup && [a isHidden] && selected == 42);
    [self searchTabs:nil];
    assert(![self lumenNavigationTitle:1 at:keyPoint]);
    [query setStringValue:@"message body"]; [self controlTextDidChange:nil];
    assert([matches count] == 1 && ![a isHidden]);
    [self choose:a];
    assert(((Host *)owner)->chosen == 81 && [openGroup isEqual:@"work"]);
    [self lumenNavigate:-1 at:keyPoint];
    assert([[self lumenNavigationTitle:1 at:keyPoint] length]);
    [self setIDs:[ids subarrayWithRange:NSMakeRange(2,1)] titles:[labels subarrayWithRange:NSMakeRange(2,1)] selected:19];
    assert(!openGroup && ![groupHeadings count] && ![shortcuts count]);
    assert(![self lumenNavigationTitle:1 at:keyPoint]);
}
- (void)checkGroups {
    NSArray *ids = [NSArray arrayWithObjects:[NSNumber numberWithInteger:81],[NSNumber numberWithInteger:42],[NSNumber numberWithInteger:19],nil];
    [self setIDs:ids titles:[NSArray arrayWithObjects:@"Conversation A",@"Conversation B",@"Solo",nil] selected:42];
    [self layoutIn:NSMakeRect(0,0,900,500) minimumPage:400];
    LMBarButton *heading = [groupHeadings objectForKey:@"work"];
    assert(heading && ![heading isHidden]);
    assert(NSMinY([[buttons objectForKey:[NSNumber numberWithInteger:81]] frame]) > NSMinY([heading frame]));
    [heading performClick:nil];
    assert([[collapsedGroups objectForKey:@"work"] boolValue]);
    assert([[buttons objectForKey:[NSNumber numberWithInteger:81]] isHidden] && selected == 42);
    [self searchTabs:nil];
    [[query currentEditor] setString:@"message body"]; [query setStringValue:@"message body"]; [self controlTextDidChange:nil];
    assert([matches count] == 1 && [[matches objectAtIndex:0] integerValue] == 81);
    [self endSearch];
    [heading performClick:nil];
    assert(![[collapsedGroups objectForKey:@"work"] boolValue]);
    [self choose:[buttons objectForKey:[NSNumber numberWithInteger:19]]];
    assert(((Host *)owner)->chosen == 19);
}
- (void)checkArchive {
    [self togglePin:nil];
    [self layoutIn:NSMakeRect(0,0,900,500) minimumPage:400];
    LMBarButton *saved = [buttons objectForKey:[NSNumber numberWithInt:42]];
    assert([archiveHeading superview] == list && ![archiveHeading isHidden]);
    assert([saved isHidden] && ![[closers objectForKey:[NSNumber numberWithInt:81]] isEnabled]);
    [self step:1];
    assert(((Host *)owner)->chosen == 81);
    [archiveHeading performClick:nil];
    assert(![saved isHidden] && [[saved accessibilityLabel] hasPrefix:@"Restore "]);
    [archiveHeading performClick:nil];
    [self searchTabs:nil];
    assert([archiveHeading isHidden] && ![saved isHidden]);
    [saved performClick:nil];
    assert(((Host *)owner)->chosen == 42);
}
- (void)checkOverflowAndSearch {
    NSMutableArray *ids = [NSMutableArray array], *names = [NSMutableArray array];
    for (int i=1; i<=40; ++i) {
        [ids addObject:[NSNumber numberWithInt:i]];
        [names addObject:@"Page"];
    }
    [self setIDs:ids titles:names selected:40];
    [self layoutIn:NSMakeRect(0,0,900,500) minimumPage:400];
    LMBarButton *last = [buttons objectForKey:[ids lastObject]];
    assert([last image] && ![[last title] length]);
    assert([[last accessibilityLabel] isEqual:@"Page, 40 of 40"]);
    assert(NSContainsRect([pane documentVisibleRect],[last frame]));
    [self layoutIn:NSMakeRect(0,0,320,320) minimumPage:400];
    assert(NSContainsRect([pane documentVisibleRect],[last frame]));
    [list scrollPoint:NSMakePoint(0,LMSizeRow*6)];
    CGFloat offset = NSMinY([pane documentVisibleRect]);
    [self searchTabs:nil];
    assert([self isExpanded] && ![last image]);
    [[query currentEditor] setString:@"POSTS"]; [query setStringValue:@"POSTS"]; [self controlTextDidChange:nil];
    assert([matches count]==1 && [candidate intValue]==5 && [last isHidden]);
    [ids removeObjectAtIndex:4]; [names removeObjectAtIndex:4];
    [self setIDs:ids titles:names selected:40];
    assert(![matches count] && !candidate && [mark isHidden]);
    [self endSearch];
    assert(![self isSearching] && ![last isHidden] && NSMinY([pane documentVisibleRect])==offset);
}
@end

static void checkRowTimes(void) {
    NSTimeInterval t = 1800000000;
    assert([LMRowAge(0,t) isEqual:@""] && [LMRowAge(t+90,t) isEqual:@"now"] && [LMRowAge(t-59,t) isEqual:@"now"]);
    assert([LMRowAge(t-16*60,t) isEqual:@"16m"] && [LMRowAge(t-2*3600,t) isEqual:@"2h"]);
    assert([LMRowAge(t-3*86400,t) isEqual:@"3d"] && ![LMRowAge(t-8*86400,t) hasSuffix:@"d"]);
    assert([LMRowElapsed(t-30,t) isEqual:@""] && [LMRowElapsed(t-300,t) isEqual:@"5m"]);
    assert([LMRowElapsed(t-3900,t) isEqual:@"1h 5m"] && [LMRowElapsed(t-7200,t) isEqual:@"2h"]);
    // Spoken, a running time keeps what is shown.
    assert([LMRowSpokenElapsed(3900) isEqual:@"1 hour 5 minutes"] && [LMRowSpokenElapsed(7200) isEqual:@"2 hours"]);
    assert([[[LMRowStatus statusWithState:LMRowWorking since:t-3900 words:@"Working" detail:nil] spokenAt:t]
        isEqual:@"Working for 1 hour 5 minutes"]);
    assert(LMRowNextChange(LMRowWorking,t-65,t) == t-65+120);
    assert(LMRowNextChange(LMRowQuiet,t-7500,t) == t-7500+3*3600);
    assert(LMRowNextChange(LMRowQuiet,t-8*86400,t) == 0 && LMRowNextChange(LMRowQuiet,0,t) == 0);
    assert([[[LMRowStatus statusWithState:LMRowQuiet since:t-7200 words:@"Agent" detail:nil] spokenAt:t]
        isEqual:@"Agent, last active 2 hours ago"]);
    assert([[[LMRowStatus statusWithState:LMRowFinished since:t-5 words:@"Finished" detail:nil] spokenAt:t]
        isEqual:@"Finished just now, not yet seen"]);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    checkRowTimes();
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,900,600)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    // Reporting lists first: they turn the run loop, and a released sidebar whose owner
    // is gone may still be animating until the pool is drained.
    ReportHost *reportHost = [ReportHost new];
    reportHost->began = [[NSDate date] timeIntervalSince1970];
    TestSidebar *reports = [[TestSidebar alloc] initWithOwner:reportHost];
    [[win contentView] addSubview:reports];
    [reports checkReports];
    [reports removeFromSuperview]; [reports release]; [reportHost release];
    FlatReportHost *flatHost = [FlatReportHost new];
    flatHost->began = [[NSDate date] timeIntervalSince1970];
    TestSidebar *flat = [[TestSidebar alloc] initWithOwner:flatHost];
    [[win contentView] addSubview:flat];
    [flat checkFlatReports];
    [flat removeFromSuperview]; [flat release]; [flatHost release];
    Host *host = [Host new];
    LMTabSidebar *tabs = [[LMTabSidebar alloc] initWithOwner:host];
    [[win contentView] addSubview:tabs];
    NSArray *keys = [NSArray arrayWithObjects:[NSNumber numberWithInt:81],[NSNumber numberWithInt:42],nil];
    [tabs setIDs:keys titles:[NSArray arrayWithObjects:@"Same",@"Same",nil] selected:42];
    NSRect wide = NSMakeRect(0,0,900,600), small = NSMakeRect(0,0,320,400);
    assert(NSWidth([tabs layoutIn:wide minimumPage:400]) == 900-LMSizeHeader);
    [tabs focusSelection];
    assert([tabs isExpanded] && [(NSButton *)[win firstResponder] tag]==42);
    [tabs step:1]; assert(host->chosen==81);
    [win makeFirstResponder:nil]; [tabs dismiss];
    assert(![tabs isExpanded]);
    [tabs togglePin:nil];
    assert(NSWidth([tabs layoutIn:wide minimumPage:400]) == 900-LMLayoutNavigationInitial);
    assert(NSWidth([tabs layoutIn:small minimumPage:400]) == 320-LMSizeHeader);
    assert([tabs isPinned] && ![tabs isExpanded] && !host->closed);
    [tabs togglePin:nil]; // compact access overlays the page without changing the dock preference
    assert(NSWidth([tabs layoutIn:small minimumPage:400]) == 320-LMSizeHeader);
    assert([tabs isExpanded] && [tabs isPinned]);
    [tabs resizePane:LMNavigation by:0 finished:NO];
    [tabs resizePane:LMNavigation by:20 finished:YES];
    assert([tabs preferredWidth] == LMLayoutNavigationInitial && host->saves == 1);
    assert([tabs dismissOverlay] && ![tabs isExpanded]);
    assert(NSWidth([tabs layoutIn:wide minimumPage:400]) == 900-LMLayoutNavigationInitial);
    [tabs resizePane:LMNavigation by:0 finished:NO];
    [tabs resizePane:LMNavigation by:50 finished:YES];
    assert(NSWidth([tabs layoutIn:wide minimumPage:400]) == 900-LMLayoutNavigationInitial-50);
    NSRect portrait = NSMakeRect(0,0,900,1300);
    [tabs resizePane:LMNavigation by:0 finished:NO];
    [tabs resizePane:LMNavigation by:-180 finished:NO];
    assert(NSWidth([tabs layoutIn:portrait minimumPage:400]) == 900-LMSizeHeader);
    [tabs resizePane:LMNavigation by:-200 finished:YES]; // rotation interrupted the drag
    assert(![tabs isExpanded] && [tabs isPinned]);
    assert(NSWidth([tabs layoutIn:wide minimumPage:400]) == 900-LMLayoutNavigationInitial-50);
    [tabs resizePane:LMNavigation by:0 finished:NO];
    [tabs resizePane:LMNavigation by:-180 finished:NO];
    CGFloat during = 900-NSWidth([tabs layoutIn:wide minimumPage:400]);
    assert([tabs isPinned] && during>LMSizeHeader && during<LMLayoutNavigationMin);
    [tabs resizePane:LMNavigation by:0 finished:YES]; // cancellation restores the snapshot
    assert([tabs isPinned] && host->saves == 2);
    [tabs resizePane:LMNavigation by:0 finished:NO];
    [tabs resizePane:LMNavigation by:-180 finished:YES];
    assert(NSWidth([tabs layoutIn:wide minimumPage:400]) == 900-LMSizeHeader);
    [tabs resizePane:LMNavigation by:0 finished:NO];
    [tabs resizePane:LMNavigation by:80 finished:YES];
    assert(NSWidth([tabs layoutIn:wide minimumPage:400]) == 900-LMLayoutNavigationInitial-50);
    [tabs togglePin:nil];
    [tabs mouseEntered:nil]; [tabs mouseExited:nil];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.4]];
    assert(![tabs isExpanded]);
    assert(![tabs isOpaque]);
    // LMTabSidebar must not expand when covered by an active LMReview.
    LMReview *cover = [LMReview presentIn:win header:0 title:@"Hold?"
        explanation:@"Sidebar stays retracted behind a sheet." confirm:@"Done"
        target:nil action:NULL];
    assert(cover);
    [tabs trackPointer:[NSEvent mouseEventWithType:NSMouseMoved location:NSMakePoint(12, 300)
        modifierFlags:0 timestamp:0 windowNumber:[win windowNumber] context:nil eventNumber:1 clickCount:0 pressure:0]];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.4]];
    assert(![tabs isExpanded]);
    assert([LMReview cancelActiveIn:win]);
    [tabs removeFromSuperview]; [tabs release]; [host release];
    ArchiveHost *history = [ArchiveHost new];
    TestSidebar *archive = [[TestSidebar alloc] initWithOwner:history];
    [[win contentView] addSubview:archive];
    [archive setIDs:keys titles:[NSArray arrayWithObjects:@"Open",@"Saved",nil] selected:81];
    [archive checkArchive];
    [archive removeFromSuperview]; [archive release]; [history release];
    IconHost *icons = [IconHost new];
    TestSidebar *many = [[TestSidebar alloc] initWithOwner:icons];
    [[win contentView] addSubview:many];
    [many checkOverflowAndSearch];
    [many removeFromSuperview]; [many release]; [icons release];
    GroupHost *groupHost = [GroupHost new];
    TestSidebar *grouped = [[TestSidebar alloc] initWithOwner:groupHost];
    [[win contentView] addSubview:grouped];
    [grouped checkGroups];
    [grouped removeFromSuperview]; [grouped release]; [groupHost release];
    FolderHost *folderHost = [FolderHost new];
    TestSidebar *folders = [[TestSidebar alloc] initWithOwner:folderHost];
    [[win contentView] addSubview:folders];
    [folders checkFolders];
    [folders removeFromSuperview]; [folders release]; [folderHost release];
    [win close]; [pool drain];
    return 0;
}
