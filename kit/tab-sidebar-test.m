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

@interface TestSidebar : LMTabSidebar
- (void)checkOverflowAndSearch;
- (void)checkArchive;
- (void)checkGroups;
- (void)checkFolders;
@end
@implementation TestSidebar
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
    [back performClick:nil];
    assert([folderTitle isHidden]);
    assert(!openGroup && [a isHidden] && selected == 42);
    [self searchTabs:nil];
    [query setStringValue:@"message body"]; [self controlTextDidChange:nil];
    assert([matches count] == 1 && ![a isHidden]);
    [self choose:a];
    assert(((Host *)owner)->chosen == 81 && [openGroup isEqual:@"work"]);
    [self setIDs:[ids subarrayWithRange:NSMakeRange(2,1)] titles:[labels subarrayWithRange:NSMakeRange(2,1)] selected:19];
    assert(!openGroup && ![groupHeadings count] && ![shortcuts count]);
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

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    Host *host = [Host new];
    LMTabSidebar *tabs = [[LMTabSidebar alloc] initWithOwner:host];
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,900,600)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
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
    assert(![tabs isPinned]);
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
