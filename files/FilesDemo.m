// SPDX-License-Identifier: GPL-2.0-or-later
// Presentation for the Debian GWorkspace viewer in the Lumen demo.
#import "../kit/LumenKit.h"
#import <FSNode.h>
#import <objc/runtime.h>
#import "FilesTypes.inc"
#import "FilesMedia.inc"
#import "FilesMarkdown.inc"
#import "FilesQuickLook.inc"

@interface NSObject (WorkspaceViewer)
- (id)viewerForNode:(FSNode *)node showType:(int)type showSelection:(BOOL)restore
           forceNew:(BOOL)newWindow withKey:(NSString *)key;
- (NSWindow *)win;
- (id)nodeView;
- (FSNode *)shownNode;
- (void)showContentsOfNode:(FSNode *)node;
- (void)selectRepsOfSubnodes:(NSArray *)nodes;
- (void)unselectAllReps;
@end

@interface FilesDemo : NSView <NSTextFieldDelegate>
{
    id viewer;
    NSMutableArray *tabs;
    NSUInteger activeTabIndex;
    NSMutableArray *pinnedFavorites;
    BOOL inspectorVisible;
    BOOL showTabBar;
    BOOL showHidden;
    BOOL restoreTabs;

    NSArray *items;
    FSNode *selection;
    NSMutableSet *selectedPaths;
    NSString *selectionAnchorPath;
    NSImage *thumbnail;
    NSString *textSnippet;
    NSUInteger textLineCount;
    NSUInteger mediaProbeGeneration;
    double mediaDuration;
    int mediaWidth;
    int mediaHeight;
    BOOL mediaThumbnailIsVideo;
    NSString *mediaArtist;
    LumenQuickLookWindow *previewWindow;
    NSTextField *searchField;
    BOOL suppressSearchNotify;

    NSTextField *pathField;
    BOOL pathEditing;
    BOOL pathEditError;
    BOOL committingPathEdit;
    BOOL suppressNextPathCommit;
    BOOL titleHovered;
    NSTrackingRectTag titleTrackTag;

    NSTextField *inlineEditField;
    NSString *renamingPath;
    NSRect renamingRect;
    BOOL renameError;
    BOOL committingRename;
    BOOL suppressNextRenameCommit;

    NSMutableArray *clipboardPaths;
    BOOL clipboardIsCut;
    NSInteger clipboardChangeCount;
    NSString *contextTargetPath;

    NSArray *contextMenuItems;
    NSRect contextMenuRect;
    NSInteger contextMenuHoverIndex;
    BOOL savedAcceptsMouseMoved;

    BOOL dragArmed;
    NSPoint dragStart;
    NSString *dragCandidatePath;
    NSArray *activeDragPaths;

    FilesDropTargetKind dropTargetKind;
    NSString *dropTargetPath;
    NSRect dropTargetRect;

    NSString *statusMessage;
    NSTimer *statusTimer;
    NSUInteger remoteNavigation;
    NSOperationQueue *directoryReads;
}
- (id)initWithFrame:(NSRect)frame viewer:(id)controller;
- (void)refresh;
- (void)select:(FSNode *)node;
- (void)scrollSelectionIntoView:(NSUInteger)index;
- (void)ensureColumnVisible;
- (void)clearSearch:(id)sender;
- (CGFloat)columnWidth;
- (NSArray *)columnPaths;
- (void)openSelected:(id)sender;
- (void)toggleInspector:(id)sender;
- (void)switchViewMode:(FilesViewMode)mode;
- (void)applySortKey:(FilesSortKey)key toggleIfSame:(BOOL)toggle;
- (void)navigate:(NSString *)path record:(BOOL)record;
- (void)enterDirectory:(NSString *)path record:(BOOL)record;
- (void)goUp:(id)sender;
- (void)beginPathEdit:(id)sender;
- (void)endPathEditAndFocusSelf:(BOOL)focusSelf;
- (void)commitPathEdit:(id)sender;
- (void)beginRenameSelected:(id)sender;
- (void)endRenameAndFocusSelf:(BOOL)focusSelf;
- (void)commitRename:(id)sender;
- (void)createNewFolder:(id)sender;
- (void)copyPath:(id)sender;
- (void)cut:(id)sender;
- (void)copy:(id)sender;
- (void)paste:(id)sender;
- (void)duplicateSelected:(id)sender;
- (void)trashSelected:(id)sender;
- (void)deleteSelectedPermanently:(id)sender;
- (void)toggleHiddenFiles:(id)sender;
- (void)toggleRestoreTabs:(id)sender;
- (void)selectAll:(id)sender;
- (void)updateTitleTrackingRect;
- (void)setPrimarySelection:(FSNode *)node preserveSet:(BOOL)preserve;
- (NSRect)pathBarRectForWidth:(CGFloat)width;
- (void)completePathInput;
- (void)copyPathString:(NSString *)text label:(NSString *)label;
- (BOOL)hasClipboardFiles;
- (void)drawContextMenu;
- (void)dismissContextMenu;
@end

@implementation FilesDemo

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (FilesTab *)activeTab
{
    if (![tabs count]) return nil;
    if (activeTabIndex >= [tabs count]) activeTabIndex = 0;
    return [tabs objectAtIndex:activeTabIndex];
}

- (NSString *)currentPath
{
    FilesTab *tab = [self activeTab];
    if (tab && tab->currentPath) return tab->currentPath;
    return [[[viewer nodeView] shownNode] path] ?: documentsRoot();
}

- (BOOL)shouldPersist
{
    return getenv("LUMEN_PERSONAL") != NULL || getenv("LUMEN_FILES_PERSIST") != NULL;
}

- (CGFloat)tabBarHeight
{
    return ([tabs count] > 1 || showTabBar) ? TabBarHeight : 0;
}

- (CGFloat)contentTop
{
    return Toolbar + [self tabBarHeight];
}

- (CGFloat)inspectorWidth
{
    return inspectorVisible && NSWidth([self bounds]) >= 875 ? Preview : 0;
}

- (CGFloat)bodyWidth
{
    return MAX(200, NSWidth([self bounds]) - Rail - [self inspectorWidth]);
}

- (NSUInteger)columns
{
    return MAX(2, (NSUInteger)(([self bodyWidth] - 24) / 120));
}

- (void)persistState
{
    if (![self shouldPersist]) return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:pinnedFavorites forKey:@"LumenFilesPinnedFavorites"];
    [defaults setBool:inspectorVisible forKey:@"LumenFilesInspectorVisible"];
    [defaults setBool:showTabBar forKey:@"LumenFilesShowTabBar"];
    [defaults setBool:showHidden forKey:@"LumenFilesShowHidden"];
    [defaults setBool:restoreTabs forKey:@"LumenFilesRestoreTabs"];
    FilesTab *active = [self activeTab];
    if (active) {
        [defaults setInteger:(NSInteger)active->viewMode forKey:@"LumenFilesViewMode"];
        [defaults setInteger:(NSInteger)active->sortKey forKey:@"LumenFilesSortKey"];
        [defaults setBool:active->sortAscending forKey:@"LumenFilesSortAscending"];
    }
    [defaults setInteger:(NSInteger)activeTabIndex forKey:@"LumenFilesActiveTab"];
    NSMutableArray *serializedTabs = [NSMutableArray array];
    NSMutableArray *navigation = [NSMutableArray array];
    for (FilesTab *tab in tabs) {
        // Keep a bounded slice on both sides of the current folder.
        NSUInteger first = MAX(0, tab->historyIndex - 16);
        NSRange range = NSMakeRange(first, MIN(33, [tab->history count] - first));
        [navigation addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [tab->history subarrayWithRange:range], @"history",
            [NSNumber numberWithInteger:tab->historyIndex - first], @"historyIndex", nil]];
        NSDictionary *entry = [NSDictionary dictionaryWithObjectsAndKeys:
            tab->currentPath ?: documentsRoot(), @"path",
            [NSNumber numberWithInt:(int)tab->viewMode], @"viewMode",
            [NSNumber numberWithInt:(int)tab->sortKey], @"sortKey",
            [NSNumber numberWithBool:tab->sortAscending], @"sortAscending",
            nil];
        [serializedTabs addObject:entry];
    }
    // Keep navigation history in the private login runtime. Only the shell
    // carries it across an explicitly requested session restore.
    NSString *runtime = [[[NSProcessInfo processInfo] environment] objectForKey:@"XDG_RUNTIME_DIR"];
    if ([runtime isAbsolutePath] && getenv("LUMEN_DESKTOP")) {
        NSString *name = [NSString stringWithFormat:@"lumen-files-%d.plist", getpid()];
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:navigation
            format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
        [data writeToFile:[runtime stringByAppendingPathComponent:name] atomically:YES];
    }
    [defaults setObject:serializedTabs forKey:@"LumenFilesTabs"];
    [defaults synchronize];
}

- (void)loadPersistedState
{
    if (![self shouldPersist]) return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSFileManager *fm = [NSFileManager defaultManager];

    restoreTabs = [defaults boolForKey:@"LumenFilesRestoreTabs"];
    if ([defaults objectForKey:@"LumenFilesInspectorVisible"] != nil) {
        inspectorVisible = [defaults boolForKey:@"LumenFilesInspectorVisible"];
    }
    if ([defaults objectForKey:@"LumenFilesShowTabBar"] != nil) {
        showTabBar = [defaults boolForKey:@"LumenFilesShowTabBar"];
    }
    if ([defaults objectForKey:@"LumenFilesShowHidden"] != nil) {
        showHidden = [defaults boolForKey:@"LumenFilesShowHidden"];
    }

    NSArray *savedPins = [defaults arrayForKey:@"LumenFilesPinnedFavorites"];
    if ([savedPins isKindOfClass:[NSArray class]]) {
        for (id obj in savedPins) {
            if (![obj isKindOfClass:[NSString class]]) continue;
            NSString *real = [(NSString *)obj stringByResolvingSymlinksInPath];
            BOOL isDir = NO;
            if (isStrictlyInsideRoot(real) && !isBuiltInFavoritePath(real) &&
                [fm fileExistsAtPath:real isDirectory:&isDir] && isDir &&
                ![pinnedFavorites containsObject:real]) {
                [pinnedFavorites addObject:real];
            }
        }
    }

    NSArray *savedTabs = [defaults arrayForKey:@"LumenFilesTabs"];
    FilesTab *initialTab = [self activeTab];
    if (initialTab) {
        NSDictionary *fallbackDict = nil;
        if ([savedTabs isKindOfClass:[NSArray class]] && [savedTabs count]) {
            NSInteger savedActiveIdx = [defaults integerForKey:@"LumenFilesActiveTab"];
            if (savedActiveIdx < 0 || (NSUInteger)savedActiveIdx >= [savedTabs count]) {
                savedActiveIdx = 0;
            }
            id candidate = [savedTabs objectAtIndex:(NSUInteger)savedActiveIdx];
            if ([candidate isKindOfClass:[NSDictionary class]]) {
                fallbackDict = (NSDictionary *)candidate;
            }
        }
        if ([defaults objectForKey:@"LumenFilesViewMode"] != nil) {
            int v = (int)[defaults integerForKey:@"LumenFilesViewMode"];
            if (v >= ViewList && v <= ViewColumns) initialTab->viewMode = (FilesViewMode)v;
        } else if (fallbackDict) {
            NSNumber *vm = [fallbackDict objectForKey:@"viewMode"];
            if ([vm isKindOfClass:[NSNumber class]]) {
                int v = [vm intValue];
                if (v >= ViewList && v <= ViewColumns) initialTab->viewMode = (FilesViewMode)v;
            }
        }
        if ([defaults objectForKey:@"LumenFilesSortKey"] != nil) {
            int s = (int)[defaults integerForKey:@"LumenFilesSortKey"];
            if (s >= SortByName && s <= SortByDate) initialTab->sortKey = (FilesSortKey)s;
        } else if (fallbackDict) {
            NSNumber *sk = [fallbackDict objectForKey:@"sortKey"];
            if ([sk isKindOfClass:[NSNumber class]]) {
                int s = [sk intValue];
                if (s >= SortByName && s <= SortByDate) initialTab->sortKey = (FilesSortKey)s;
            }
        }
        if ([defaults objectForKey:@"LumenFilesSortAscending"] != nil) {
            initialTab->sortAscending = [defaults boolForKey:@"LumenFilesSortAscending"];
        } else if (fallbackDict) {
            NSNumber *sa = [fallbackDict objectForKey:@"sortAscending"];
            if ([sa isKindOfClass:[NSNumber class]]) initialTab->sortAscending = [sa boolValue];
        }
    }

    const char *token = getenv("LUMEN_FILES_LAYOUT");
    NSArray *navigation = nil;
    if (token) {
        NSString *name = [NSString stringWithUTF8String:token];
        NSString *runtime = [[[NSProcessInfo processInfo] environment] objectForKey:@"XDG_RUNTIME_DIR"];
        if ([runtime isAbsolutePath] && [name hasPrefix:@"login-"] && [name isEqual:[name lastPathComponent]]) {
            NSString *path = [runtime stringByAppendingPathComponent:name];
            navigation = [NSArray arrayWithContentsOfFile:path];
            [fm removeItemAtPath:path error:NULL];
        }
        unsetenv("LUMEN_FILES_LAYOUT");
    }
    if ((restoreTabs || navigation) && [savedTabs isKindOfClass:[NSArray class]] && [savedTabs count]) {
        NSMutableArray *restored = [NSMutableArray array];
        NSUInteger originalIndex = 0;
        NSInteger savedActive = [defaults integerForKey:@"LumenFilesActiveTab"];
        for (id obj in savedTabs) {
            NSUInteger i = originalIndex++;
            if (![obj isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *d = (NSDictionary *)obj;
            NSString *p = [d objectForKey:@"path"];
            if (![p isKindOfClass:[NSString class]]) continue;
            NSString *real = [p stringByResolvingSymlinksInPath];
            BOOL isDir = NO;
            if (!isInsideRoot(real) || ![fm fileExistsAtPath:real isDirectory:&isDir] || !isDir) continue;
            FilesTab *tab = [[[FilesTab alloc] initWithPath:real] autorelease];
            id record = i < [navigation count] ? [navigation objectAtIndex:i] : nil;
            if (![record isKindOfClass:[NSDictionary class]]) record = nil;
            NSArray *history = [record objectForKey:@"history"];
            NSNumber *index = [record objectForKey:@"historyIndex"];
            if ([history isKindOfClass:[NSArray class]] && [history count] <= 33 &&
                [index isKindOfClass:[NSNumber class]] && [index unsignedIntegerValue] < [history count] &&
                [[history objectAtIndex:[index unsignedIntegerValue]] isEqual:real]) {
                BOOL valid = YES;
                for (id path in history)
                    if (![path isKindOfClass:[NSString class]] || !isInsideRoot(path)) { valid = NO; break; }
                if (valid) {
                    [tab->history setArray:history];
                    tab->historyIndex = [index integerValue];
                }
            }
            NSNumber *vm = [d objectForKey:@"viewMode"];
            if ([vm isKindOfClass:[NSNumber class]]) {
                int v = [vm intValue];
                if (v >= ViewList && v <= ViewColumns) tab->viewMode = (FilesViewMode)v;
            }
            NSNumber *sk = [d objectForKey:@"sortKey"];
            if ([sk isKindOfClass:[NSNumber class]]) {
                int s = [sk intValue];
                if (s >= SortByName && s <= SortByDate) tab->sortKey = (FilesSortKey)s;
            }
            NSNumber *sa = [d objectForKey:@"sortAscending"];
            if ([sa isKindOfClass:[NSNumber class]]) tab->sortAscending = [sa boolValue];
            if (i == (NSUInteger)savedActive) activeTabIndex = [restored count];
            [restored addObject:tab];
            if ([restored count] >= 8) break;
        }
        if ([restored count]) [tabs setArray:restored];
        // A second logout can happen before the user navigates again.
        if (navigation) [self persistState];
    }

    if (getenv("LUMEN_FILES_TEST")) {
        FilesTab *cur = [self activeTab];
        NSString *vmName = cur
            ? (cur->viewMode == ViewColumns ? @"columns" : (cur->viewMode == ViewGrid ? @"grid" : @"list"))
            : @"list";
        NSLog(@"FilesState: tabs=%lu active=%lu view=%@ inspector=%@ restoreTabs=%@",
              (unsigned long)[tabs count], (unsigned long)(activeTabIndex + 1),
              vmName, inspectorVisible ? @"shown" : @"hidden", restoreTabs ? @"on" : @"off");
    }
}

- (void)showStatus:(NSString *)message
{
    [statusTimer invalidate];
    statusTimer = nil;
    [message retain];
    [statusMessage release];
    statusMessage = message;
    if (statusMessage) {
        statusTimer = [NSTimer scheduledTimerWithTimeInterval:3.2
                                                       target:self
                                                     selector:@selector(clearStatus:)
                                                     userInfo:nil
                                                      repeats:NO];
    }
    [self setNeedsDisplay:YES];
}

- (void)clearStatus:(NSTimer *)timer
{
    statusTimer = nil;
    [statusMessage release];
    statusMessage = nil;
    [self setNeedsDisplay:YES];
}

- (id)initWithFrame:(NSRect)frame viewer:(id)controller
{
    self = [super initWithFrame:frame];
    if (!self) return nil;
    viewer = controller;
    inspectorVisible = YES;
    showTabBar = NO;
    showHidden = NO;
    restoreTabs = NO;
    pinnedFavorites = [[NSMutableArray alloc] init];
    selectedPaths = [[NSMutableSet alloc] init];
    clipboardPaths = [[NSMutableArray alloc] init];
    clipboardChangeCount = -1;
    tabs = [[NSMutableArray alloc] initWithObjects:
        [[[FilesTab alloc] initWithPath:documentsRoot()] autorelease], nil];
    activeTabIndex = 0;
    if (installedSession()) {
        updateDriveRoots();
        [NSTimer scheduledTimerWithTimeInterval:3 target:self selector:@selector(checkDrives:)
            userInfo:nil repeats:YES];
    }
    [self loadPersistedState];

    searchField = [[NSTextField alloc] initWithFrame:NSMakeRect(NSWidth(frame) - 172, 22, 132, 21)];
    [searchField setBezeled:NO];
    [searchField setBordered:NO];
    [searchField setDrawsBackground:NO];
    [searchField setFont:LMFont(12, NO)];
    [searchField setTextColor:LMColor(Ink)];
    [[searchField cell] setFocusRingType:NSFocusRingTypeNone];
    [searchField setToolTip:@"Search this folder (Ctrl+F) or include subfolders (Ctrl+Shift+F)"];
    [searchField setTarget:self];
    [searchField setAction:@selector(finishSearch:)];
    [searchField setDelegate:self];
    [self addSubview:searchField];

    pathField = [[NSTextField alloc] initWithFrame:NSMakeRect(Rail + 152, 22, 240, 21)];
    [pathField setBezeled:NO];
    [pathField setBordered:NO];
    [pathField setDrawsBackground:NO];
    [pathField setFont:LMFont(12.5, NO)];
    [pathField setTextColor:LMColor(Ink)];
    [[pathField cell] setFocusRingType:NSFocusRingTypeNone];
    [[pathField cell] setWraps:NO];
    [[pathField cell] setScrollable:YES];
    [pathField setTarget:self];
    [pathField setAction:@selector(commitPathEdit:)];
    [pathField setDelegate:self];
    [pathField setHidden:YES];
    [self addSubview:pathField];

    inlineEditField = [[NSTextField alloc] initWithFrame:NSMakeRect(Rail + 60, 100, 180, 22)];
    [inlineEditField setBezeled:NO];
    [inlineEditField setBordered:NO];
    [inlineEditField setDrawsBackground:NO];
    [inlineEditField setFont:LMFont(13, NO)];
    [inlineEditField setTextColor:LMColor(Ink)];
    [[inlineEditField cell] setFocusRingType:NSFocusRingTypeNone];
    [[inlineEditField cell] setWraps:NO];
    [[inlineEditField cell] setScrollable:YES];
    [inlineEditField setTarget:self];
    [inlineEditField setAction:@selector(commitRename:)];
    [inlineEditField setDelegate:self];
    [inlineEditField setHidden:YES];
    [self addSubview:inlineEditField];

    [self registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(contentsChanged:)
        name:NSControlTextDidChangeNotification object:searchField];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(pathTextChanged:)
        name:NSControlTextDidChangeNotification object:pathField];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(renameTextChanged:)
        name:NSControlTextDidChangeNotification object:inlineEditField];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(filesChanged:)
        name:@"GWFileWatcherFileDidChangeNotification" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearanceChanged:)
        name:LMAppearanceDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearanceChanged:)
        name:@"GSThemeDidActivateNotification" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearanceChanged:)
        name:NSSystemColorsDidChangeNotification object:nil];

    FSNode *startNode = [NSClassFromString(@"FSNode") nodeWithPath:[self currentPath]];
    if (startNode && [startNode isValid] && [startNode isDirectory]) {
        [[viewer nodeView] showContentsOfNode:startNode];
    }
    [self refresh];
    [self ensureColumnVisible];
    if ([[self currentPath] isEqual:documentsRoot()]) {
        for (FSNode *node in items) {
            if ([[node name] isEqual:@"Afterglow.png"]) {
                [self select:node];
                break;
            }
        }
    }
    return self;
}

- (void)dealloc
{
    [directoryReads release];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (titleTrackTag) [self removeTrackingRect:titleTrackTag];
    [statusTimer invalidate];
    [statusMessage release];
    [tabs release];
    [pinnedFavorites release];
    [selection release];
    [selectedPaths release];
    [selectionAnchorPath release];
    [items release];
    [thumbnail release];
    [textSnippet release];
    [mediaArtist release];
    [dragCandidatePath release];
    [activeDragPaths release];
    [dropTargetPath release];
    [renamingPath release];
    [clipboardPaths release];
    [contextTargetPath release];
    [contextMenuItems release];
    [previewWindow close];
    [previewWindow release];
    [searchField release];
    [pathField release];
    [inlineEditField release];
    [super dealloc];
}

- (NSArray *)rawSubnodesOfPath:(NSString *)dirPath
{
    if (![dirPath length]) return [NSArray array];
    if (!showHidden) {
        FSNode *dirNode = [NSClassFromString(@"FSNode") nodeWithPath:dirPath];
        if (!dirNode || ![dirNode isValid] || ![dirNode isDirectory]) return [NSArray array];
        return [dirNode subNodes] ?: [NSArray array];
    }
    NSArray *entries = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dirPath error:NULL];
    if (![entries count]) return [NSArray array];
    Class fsNodeClass = NSClassFromString(@"FSNode");
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:[entries count]];
    for (NSString *name in entries) {
        if ([name isEqual:@"."] || [name isEqual:@".."]) continue;
        NSString *full = [dirPath stringByAppendingPathComponent:name];
        FSNode *n = [fsNodeClass nodeWithPath:full];
        if (n && [n isValid]) [result addObject:n];
    }
    return result;
}

- (NSArray *)sortedSubnodesOfPath:(NSString *)dirPath
{
    NSMutableArray *visible = [NSMutableArray array];
    for (FSNode *node in [self rawSubnodesOfPath:dirPath]) {
        if ([node isLink] || (!showHidden && [[node name] hasPrefix:@"."]) || !isStrictlyInsideRoot([node path])) continue;
        [visible addObject:node];
    }
    FilesTab *tab = [self activeTab];
    SortContext sc = { tab ? tab->sortKey : SortByName, tab ? tab->sortAscending : YES };
    return [visible sortedArrayUsingFunction:compareNodes context:&sc];
}

- (void)collectRecursiveMatchesInPath:(NSString *)dirPath query:(NSString *)query into:(NSMutableArray *)results depth:(int)depth
{
    if (installedSession() && depth > 0 && [[self currentPath] isEqual:@"/"]) return;
    if (driveRoot(dirPath)) return;
    if (depth > 8 || [results count] >= 500) return;
    for (FSNode *node in [self rawSubnodesOfPath:dirPath]) {
        if ([node isLink] || (!showHidden && [[node name] hasPrefix:@"."]) || !isStrictlyInsideRoot([node path])) continue;
        BOOL matched = ([displayNodeName(node) rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound)
                    || ([kind(node) rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound);
        if (matched) [results addObject:node];
        if ([node isDirectory]) {
            [self collectRecursiveMatchesInPath:[node path] query:query into:results depth:depth + 1];
        }
    }
}

- (void)checkDrives:(NSTimer *)timer
{
    if (!installedSession()) { [timer invalidate]; return; }
    BOOL wasDrive=driveRoot([self currentPath]) != nil;
    if (updateDriveRoots()) {
        remoteNavigation++;
        if (wasDrive && !driveRoot([self currentPath])) [self navigate:NSHomeDirectory() record:YES];
        [self setNeedsDisplay:YES];
    }
}

- (void)refresh
{
    loadDriveNames([self currentPath]);
    FilesTab *tab = [self activeTab];
    NSString *query = [searchField stringValue] ?: @"";
    if (tab) {
        [tab->searchQuery release];
        tab->searchQuery = [query copy];
    }

    NSMutableArray *visible = [NSMutableArray array];
    if (tab && tab->searchRecursive && driveRoot([self currentPath])) {
        tab->searchRecursive = NO;
        [self showStatus:@"Drive searches this folder only"];
    }
    if ([query length] && tab && tab->searchRecursive) {
        [self collectRecursiveMatchesInPath:[self currentPath] query:query into:visible depth:0];
    } else {
        NSArray *sourceNodes = nil;
        if (showHidden) {
            sourceNodes = [self rawSubnodesOfPath:[self currentPath]];
        } else {
            FSNode *shown = [[viewer nodeView] shownNode];
            if (!shown || ![[shown path] isEqual:[self currentPath]]) {
                shown = [NSClassFromString(@"FSNode") nodeWithPath:[self currentPath]];
            }
            sourceNodes = [shown subNodes];
        }
        for (FSNode *node in sourceNodes) {
            NSString *path = [node path];
            if ([node isLink] || (!showHidden && [[node name] hasPrefix:@"."]) || !isStrictlyInsideRoot(path)) continue;
            if (![query length] ||
                [displayNodeName(node) rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound ||
                ([query length] >= 3 && [kind(node) rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound)) {
                [visible addObject:node];
            }
        }
    }

    SortContext sc = { tab ? tab->sortKey : SortByName, tab ? tab->sortAscending : YES };
    [items release];
    items = [[visible sortedArrayUsingFunction:compareNodes context:&sc] retain];

    NSMutableSet *presentPaths = [NSMutableSet setWithCapacity:[items count]];
    for (FSNode *n in items) {
        [presentPaths addObject:[[n path] stringByResolvingSymlinksInPath]];
    }
    [selectedPaths intersectSet:presentPaths];

    if (selection) {
        NSString *selReal = [[selection path] stringByResolvingSymlinksInPath];
        FSNode *matching = nil;
        for (FSNode *n in items) {
            if ([[[n path] stringByResolvingSymlinksInPath] isEqual:selReal]) { matching = n; break; }
        }
        if (matching) {
            [matching retain]; [selection release]; selection = matching;
            [selectedPaths addObject:selReal];
        } else if ([selectedPaths count] > 0) {
            FSNode *fallback = nil;
            for (FSNode *n in items) {
                if ([selectedPaths containsObject:[[n path] stringByResolvingSymlinksInPath]]) { fallback = n; break; }
            }
            [self setPrimarySelection:fallback preserveSet:YES];
        } else {
            [self select:nil];
        }
    }

    [self updateTitleTrackingRect];

    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"Files: %@, %lu items, query <%@>",
              displayPathName([self currentPath]), (unsigned long)[items count], query);
    }
    [self setNeedsDisplay:YES];
}

- (void)appearanceChanged:(NSNotification *)note
{
    NSColor *ink = LMColor(Ink);
    [searchField setTextColor:ink];
    [pathField setTextColor:ink];
    [inlineEditField setTextColor:ink];
    [self setNeedsDisplay:YES];
}

- (void)pathTextChanged:(NSNotification *)note
{
    if (pathEditError) {
        pathEditError = NO;
        [self setNeedsDisplay:YES];
    }
}

- (void)renameTextChanged:(NSNotification *)note
{
    if (renameError) {
        renameError = NO;
        [self setNeedsDisplay:YES];
    }
}

- (void)contentsChanged:(NSNotification *)note
{
    if (suppressSearchNotify) return;
    FilesTab *tab = [self activeTab];
    if (tab) tab->scrollOffset = 0;
    [self refresh];
}

- (void)filesChanged:(NSNotification *)note
{
    [self refresh];
}

- (void)resizeSubviewsWithOldSize:(NSSize)old
{
    [super resizeSubviewsWithOldSize:old];
    CGFloat w = NSWidth([self bounds]);
    [searchField setFrameOrigin:NSMakePoint(w - 172, 22)];
    if (pathEditing) {
        NSRect pr = [self pathBarRectForWidth:w];
        [pathField setFrame:NSMakeRect(NSMinX(pr) + 32, 22, MAX(60, NSWidth(pr) - 64), 21)];
    }
    if (renamingPath) {
        [self endRenameAndFocusSelf:NO];
    }
    if (contextMenuItems) {
        [self dismissContextMenu];
    }
    [self updateTitleTrackingRect];
}

- (void)controlTextDidBeginEditing:(NSNotification *)note { [self setNeedsDisplay:YES]; }

- (void)controlTextDidEndEditing:(NSNotification *)note
{
    id obj = [note object];
    int movement = [[[note userInfo] objectForKey:@"NSTextMovement"] intValue];
    if (obj == pathField && pathEditing) {
        if (movement == NSTabTextMovement) {
            suppressNextPathCommit = YES;
            [self completePathInput];
            [self performSelector:@selector(refocusPathField) withObject:nil afterDelay:0.0];
            return;
        }
        if (movement == NSReturnTextMovement) {
            return;
        }
        if (!committingPathEdit && !pathEditError) {
            suppressNextPathCommit = YES;
            [self endPathEditAndFocusSelf:NO];
        }
        return;
    }
    if (obj == inlineEditField && renamingPath) {
        if (movement == NSReturnTextMovement) {
            return;
        }
        if (!committingRename && !renameError) {
            suppressNextRenameCommit = YES;
            [self endRenameAndFocusSelf:NO];
        }
        return;
    }
    [self setNeedsDisplay:YES];
}

- (void)finishSearch:(id)sender
{
    [[self window] makeFirstResponder:self];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command
{
    if (control == searchField && sel_isEqual(command, @selector(cancelOperation:))) {
        [self clearSearch:self];
        return YES;
    }
    if (control == pathField) {
        if (sel_isEqual(command, @selector(cancelOperation:))) {
            [self endPathEditAndFocusSelf:YES];
            return YES;
        }
        if (sel_isEqual(command, @selector(insertTab:))) {
            [self completePathInput];
            return YES;
        }
    }
    if (control == inlineEditField && sel_isEqual(command, @selector(cancelOperation:))) {
        [self endRenameAndFocusSelf:YES];
        return YES;
    }
    return NO;
}

- (void)clearSearch:(id)sender
{
    FilesTab *tab = [self activeTab];
    if (tab) {
        tab->searchRecursive = NO;
        tab->scrollOffset = 0;
    }
    suppressSearchNotify = YES;
    [[self window] makeFirstResponder:self];
    [searchField setStringValue:@""];
    suppressSearchNotify = NO;
    [self refresh];
}

- (void)applyMediaProbeResult:(LumenMediaProbeResult *)res
{
    if (!res || res->generation != mediaProbeGeneration) return;
    if (!selection || ![[selection path] isEqual:res->path]) return;

    mediaDuration = res->duration;
    mediaWidth = res->width;
    mediaHeight = res->height;
    [mediaArtist release];
    mediaArtist = [res->artist copy];

    if (res->isVideo && res->posterRGB && res->posterWidth > 0 && res->posterHeight > 0) {
        NSImage *poster = lumenImageFromRGBCopy((const unsigned char *)[res->posterRGB bytes],
                                                res->posterWidth, res->posterHeight);
        if (poster) {
            [thumbnail release];
            thumbnail = [poster retain];
            mediaThumbnailIsVideo = YES;
        }
    } else if (!res->isVideo && res->coverArtData) {
        NSImage *art = [[NSImage alloc] initWithData:res->coverArtData];
        if (art && [art size].width > 0 && [art size].height > 0) {
            [thumbnail release];
            thumbnail = art;
            mediaThumbnailIsVideo = NO;
        } else {
            [art release];
        }
    }
    [self setNeedsDisplay:YES];
}

- (void)updateQuickLookIfVisible
{
    if (!previewWindow || ![previewWindow isVisible]) return;
    FSNode *target = selection ?: [NSClassFromString(@"FSNode") nodeWithPath:[self currentPath]];
    if (!target || ![target isValid]) return;
    NSArray *children = [target isDirectory] ? [self sortedSubnodesOfPath:[target path]] : nil;
    NSImage *img = nil;
    if (![target isDirectory] && isImageExtension(extension(target))) {
        img = (selection && [target isEqual:selection]) ? thumbnail : nil;
        if (!img) img = [[[NSImage alloc] initWithContentsOfFile:[target path]] autorelease];
    }
    [previewWindow displayNode:target image:img folderChildren:children];
}

- (BOOL)isNodeSelected:(FSNode *)node
{
    if (!node) return NO;
    NSString *real = [[node path] stringByResolvingSymlinksInPath];
    if ([selectedPaths containsObject:real]) return YES;
    return selection && [[[selection path] stringByResolvingSymlinksInPath] isEqual:real];
}

- (NSArray *)selectedNodes
{
    NSMutableArray *result = [NSMutableArray array];
    for (FSNode *node in items) {
        NSString *real = [[node path] stringByResolvingSymlinksInPath];
        if ([selectedPaths containsObject:real]) [result addObject:node];
    }
    if (![result count] && selection) [result addObject:selection];
    return result;
}

- (void)setPrimarySelection:(FSNode *)node preserveSet:(BOOL)preserve
{
    [node retain]; [selection release]; selection = node;
    if (!preserve) {
        [selectedPaths removeAllObjects];
        [selectionAnchorPath release];
        selectionAnchorPath = nil;
    }
    if (node) {
        NSString *real = [[node path] stringByResolvingSymlinksInPath];
        [selectedPaths addObject:real];
        if (!preserve) selectionAnchorPath = [real copy];
    }
    FilesTab *tab = [self activeTab];
    if (tab) {
        [tab->selectionPath release];
        tab->selectionPath = [[node path] copy];
    }
    [thumbnail release]; thumbnail = nil;
    [textSnippet release]; textSnippet = nil;
    textLineCount = 0;
    mediaProbeGeneration++;
    mediaDuration = 0.0;
    mediaWidth = 0;
    mediaHeight = 0;
    mediaThumbnailIsVideo = NO;
    [mediaArtist release]; mediaArtist = nil;

    if (node && [selectedPaths count] <= 1) {
        if ([[[node path] stringByDeletingLastPathComponent] isEqual:[self currentPath]]) {
            [[viewer nodeView] selectRepsOfSubnodes:[NSArray arrayWithObject:node]];
        }
        NSString *ext = extension(node);
        if (driveRoot([node path])) {
            // Selecting a cloud item should never download its contents.
            // Space or Open explicitly requests the file.
        } else if (![node isDirectory] && isImageExtension(ext)) {
            thumbnail = [[NSImage alloc] initWithContentsOfFile:[node path]];
        } else if (![node isDirectory] && isMediaExtension(ext)) {
            if (!(previewWindow && [previewWindow isVisible])) {
                lumenStartMediaProbeAsync([node path], isVideoExtension(ext), mediaProbeGeneration, self);
            }
        } else if (![node isDirectory]) {
            textSnippet = [extractTextPreview(node, &textLineCount) copy];
        }
    } else if (!node) {
        [viewer unselectAllReps];
    }
    [self updateQuickLookIfVisible];
    [self setNeedsDisplay:YES];
}

- (void)select:(FSNode *)node
{
    [self setPrimarySelection:node preserveSet:NO];
}

- (void)selectNodeAtIndex:(NSUInteger)idx extend:(BOOL)extend toggle:(BOOL)toggle
{
    if (idx >= [items count]) return;
    FSNode *node = [items objectAtIndex:idx];
    NSString *real = [[node path] stringByResolvingSymlinksInPath];

    if (extend) {
        NSUInteger anchorIdx = NSNotFound;
        if (selectionAnchorPath) {
            for (NSUInteger i = 0; i < [items count]; i++) {
                if ([[[[items objectAtIndex:i] path] stringByResolvingSymlinksInPath] isEqual:selectionAnchorPath]) {
                    anchorIdx = i;
                    break;
                }
            }
        }
        if (anchorIdx == NSNotFound) anchorIdx = idx;
        [selectedPaths removeAllObjects];
        NSUInteger lo = MIN(anchorIdx, idx), hi = MAX(anchorIdx, idx);
        for (NSUInteger i = lo; i <= hi; i++) {
            [selectedPaths addObject:[[[items objectAtIndex:i] path] stringByResolvingSymlinksInPath]];
        }
        [self setPrimarySelection:node preserveSet:YES];
    } else if (toggle) {
        if ([selectedPaths containsObject:real]) {
            [selectedPaths removeObject:real];
            FSNode *nextLead = nil;
            for (FSNode *n in items) {
                if ([selectedPaths containsObject:[[n path] stringByResolvingSymlinksInPath]]) { nextLead = n; break; }
            }
            [self setPrimarySelection:nextLead preserveSet:YES];
        } else {
            [selectedPaths addObject:real];
            [selectionAnchorPath release];
            selectionAnchorPath = [real copy];
            [self setPrimarySelection:node preserveSet:YES];
        }
    } else {
        [self select:node];
    }

    if (getenv("LUMEN_FILES_TEST") && [selectedPaths count] > 1) {
        NSLog(@"FilesSelect: count=%lu", (unsigned long)[selectedPaths count]);
    }
}

- (void)selectAll:(id)sender
{
    if (![items count]) return;
    [selectedPaths removeAllObjects];
    for (FSNode *n in items) {
        [selectedPaths addObject:[[n path] stringByResolvingSymlinksInPath]];
    }
    FSNode *lead = selection ?: [items objectAtIndex:0];
    if (!selectionAnchorPath && [items count]) {
        selectionAnchorPath = [[[[items objectAtIndex:0] path] stringByResolvingSymlinksInPath] copy];
    }
    [self setPrimarySelection:lead preserveSet:YES];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesSelect: all count=%lu", (unsigned long)[selectedPaths count]);
    }
}

- (void)ensureColumnVisible
{
    FilesTab *tab = [self activeTab];
    if (!tab || tab->viewMode != ViewColumns) return;
    NSArray *colPaths = [self columnPaths];
    CGFloat colW = [self columnWidth];
    CGFloat totalW = [colPaths count] * colW;
    CGFloat bw = [self bodyWidth];
    if (totalW <= bw) {
        tab->columnScrollX = 0;
    } else {
        tab->columnScrollX = MAX(0, totalW - bw);
    }
}

// Prime rclone's directory cache off the main thread. GWorkspace and
// its FSNode viewer must only be touched on the main AppKit thread.
- (void)readRemoteDirectory:(NSArray *)job
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    BOOL ok = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:[job objectAtIndex:0] error:NULL] != nil;
    [self performSelectorOnMainThread:@selector(directoryReady:) withObject:
        [job arrayByAddingObject:[NSNumber numberWithBool:ok]] waitUntilDone:NO];
    [pool drain];
}

- (void)directoryReady:(NSArray *)job
{
    if (remoteNavigation != [[job objectAtIndex:2] unsignedIntegerValue]) return;
    NSString *path = [job objectAtIndex:0];
    if (!driveRoot(path) || ![[job lastObject] boolValue]) {
        [self showStatus:@"Could not open Drive. Check your connection."];
        return;
    }
    [self showStatus:nil];
    [self enterDirectory:path record:[[job objectAtIndex:1] boolValue]];
}

- (void)navigate:(NSString *)path record:(BOOL)record
{
    remoteNavigation++;
    [directoryReads cancelAllOperations];
    if (driveRoot(path)) {
        if (!directoryReads) {
            directoryReads = [NSOperationQueue new];
            [directoryReads setMaxConcurrentOperationCount:2];
        }
        [self showStatus:@"Opening Drive…"];
        NSArray *job = [NSArray arrayWithObjects:path,[NSNumber numberWithBool:record],
            [NSNumber numberWithUnsignedInteger:remoteNavigation],nil];
        NSInvocationOperation *op = [[NSInvocationOperation alloc] initWithTarget:self
            selector:@selector(readRemoteDirectory:) object:job];
        [directoryReads addOperation:op];
        [op release];
        return;
    }
    [self enterDirectory:path record:record];
}

- (void)enterDirectory:(NSString *)path record:(BOOL)record
{
    if (![path length]) return;
    [self dismissContextMenu];
    [self endPathEditAndFocusSelf:NO];
    [self endRenameAndFocusSelf:NO];
    NSString *real = [[[path stringByResolvingSymlinksInPath] copy] autorelease];
    if (!isInsideRoot(real)) return;
    FSNode *node = [NSClassFromString(@"FSNode") nodeWithPath:real];
    if (![node isValid] || ![node isDirectory]) return;
    FilesTab *tab = [self activeTab];
    if (tab) {
        if (record && ![real isEqual:tab->currentPath]) {
            NSUInteger removeAt = tab->historyIndex + 1;
            if (removeAt < [tab->history count]) {
                [tab->history removeObjectsInRange:NSMakeRange(removeAt, [tab->history count] - removeAt)];
            }
            [tab->history addObject:real];
            tab->historyIndex = (NSInteger)[tab->history count] - 1;
        }
        [tab->currentPath release];
        tab->currentPath = [real copy];
        tab->scrollOffset = 0;
        tab->searchRecursive = NO;
    }
    [[viewer nodeView] showContentsOfNode:node];
    suppressSearchNotify = YES;
    [searchField setStringValue:@""];
    suppressSearchNotify = NO;
    [self select:nil];
    [self refresh];
    [self ensureColumnVisible];
    [self persistState];
}

- (void)step:(NSInteger)delta
{
    FilesTab *tab = [self activeTab];
    if (!tab) return;
    NSInteger next = tab->historyIndex + delta;
    if (next < 0 || next >= (NSInteger)[tab->history count]) return;
    tab->historyIndex = next;
    [self navigate:[tab->history objectAtIndex:(NSUInteger)next] record:NO];
}

// --- Tabs ---

- (void)selectTabAtIndex:(NSUInteger)index
{
    if (index >= [tabs count] || index == activeTabIndex) return;
    remoteNavigation++;
    activeTabIndex = index;
    FilesTab *tab = [self activeTab];
    FSNode *node = [NSClassFromString(@"FSNode") nodeWithPath:tab->currentPath];
    if (!node || ![node isValid] || ![node isDirectory]) {
        [tab->currentPath release];
        tab->currentPath = [documentsRoot() copy];
        node = [NSClassFromString(@"FSNode") nodeWithPath:tab->currentPath];
    }
    [[viewer nodeView] showContentsOfNode:node];
    suppressSearchNotify = YES;
    [searchField setStringValue:tab->searchQuery ?: @""];
    suppressSearchNotify = NO;
    [selection release]; selection = nil;
    [self refresh];
    if (tab->selectionPath) {
        for (FSNode *item in items) {
            if ([[item path] isEqual:tab->selectionPath]) {
                [self select:item];
                break;
            }
        }
    }
    [self ensureColumnVisible];
    [self persistState];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesTab: switched to tab %lu/%lu (%@)",
              (unsigned long)(activeTabIndex + 1), (unsigned long)[tabs count],
              displayPathName(tab->currentPath));
    }
    [self setNeedsDisplay:YES];
}

- (void)openNewTabAtPath:(NSString *)path
{
    NSString *real = [path stringByResolvingSymlinksInPath];
    if (!isInsideRoot(real)) real = documentsRoot();
    FSNode *node = [NSClassFromString(@"FSNode") nodeWithPath:real];
    if (!node || ![node isValid] || ![node isDirectory]) real = documentsRoot();

    FilesTab *current = [self activeTab];
    FilesTab *created = [[[FilesTab alloc] initWithPath:real] autorelease];
    if (current) {
        created->viewMode = current->viewMode;
        created->sortKey = current->sortKey;
        created->sortAscending = current->sortAscending;
    }
    NSUInteger insertIdx = MIN([tabs count], activeTabIndex + 1);
    [tabs insertObject:created atIndex:insertIdx];
    activeTabIndex = insertIdx;
    [[viewer nodeView] showContentsOfNode:[NSClassFromString(@"FSNode") nodeWithPath:real]];
    suppressSearchNotify = YES;
    [searchField setStringValue:@""];
    suppressSearchNotify = NO;
    [self select:nil];
    [self refresh];
    [self ensureColumnVisible];
    [self persistState];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesTab: opened tab %lu/%lu (%@)",
              (unsigned long)(activeTabIndex + 1), (unsigned long)[tabs count], [real lastPathComponent]);
    }
    [self setNeedsDisplay:YES];
}

- (void)closeTabAtIndex:(NSUInteger)index
{
    if ([tabs count] <= 1 || index >= [tabs count]) return;
    [tabs removeObjectAtIndex:index];
    if (activeTabIndex >= [tabs count]) activeTabIndex = [tabs count] - 1;
    else if (index < activeTabIndex) activeTabIndex--;
    FilesTab *tab = [self activeTab];
    [[viewer nodeView] showContentsOfNode:[NSClassFromString(@"FSNode") nodeWithPath:tab->currentPath]];
    suppressSearchNotify = YES;
    [searchField setStringValue:tab->searchQuery ?: @""];
    suppressSearchNotify = NO;
    [selection release]; selection = nil;
    [self refresh];
    if (tab->selectionPath) {
        for (FSNode *item in items) {
            if ([[item path] isEqual:tab->selectionPath]) { [self select:item]; break; }
        }
    }
    [self persistState];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesTab: closed tab, remaining %lu (%@)",
              (unsigned long)[tabs count], displayPathName(tab->currentPath));
    }
    [self setNeedsDisplay:YES];
}

- (void)newTab:(id)sender
{
    NSString *target = (selection && [selection isDirectory]) ? [selection path] : [self currentPath];
    [self openNewTabAtPath:target];
}

- (void)closeTab:(id)sender
{
    if ([tabs count] > 1) {
        [self closeTabAtIndex:activeTabIndex];
    } else {
        [[self window] performClose:sender];
    }
}

- (void)nextTab:(id)sender
{
    if ([tabs count] > 1) [self selectTabAtIndex:(activeTabIndex + 1) % [tabs count]];
}

- (void)previousTab:(id)sender
{
    if ([tabs count] > 1) [self selectTabAtIndex:(activeTabIndex + [tabs count] - 1) % [tabs count]];
}

- (void)toggleTabBar:(id)sender
{
    showTabBar = !showTabBar;
    [self persistState];
    [self setNeedsDisplay:YES];
}

// --- Pinned Favorites ---

- (NSString *)pinnableFolderPath
{
    NSString *candidate = (selection && [selection isDirectory]) ? [selection path] : [self currentPath];
    if (!candidate) return nil;
    NSString *real = [candidate stringByResolvingSymlinksInPath];
    if (!isStrictlyInsideRoot(real) || isBuiltInFavoritePath(real)) return nil;
    return real;
}

- (BOOL)pinFolderPath:(NSString *)path
{
    NSString *real = [path stringByResolvingSymlinksInPath];
    BOOL isDir = NO;
    if (!isStrictlyInsideRoot(real) || isBuiltInFavoritePath(real)) return NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:real isDirectory:&isDir] || !isDir) return NO;
    if ([pinnedFavorites containsObject:real]) return NO;
    [pinnedFavorites addObject:real];
    [self persistState];
    [self showStatus:[NSString stringWithFormat:@"Pinned %@ to Favorites", [real lastPathComponent]]];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesPin: pinned %@ (count=%lu)", [real lastPathComponent], (unsigned long)[pinnedFavorites count]);
    }
    return YES;
}

- (BOOL)unpinFolderPath:(NSString *)path
{
    NSString *real = [path stringByResolvingSymlinksInPath];
    if (![pinnedFavorites containsObject:real]) return NO;
    [pinnedFavorites removeObject:real];
    [self persistState];
    [self showStatus:[NSString stringWithFormat:@"Removed %@ from Favorites", [real lastPathComponent]]];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesPin: unpinned %@ (count=%lu)", [real lastPathComponent], (unsigned long)[pinnedFavorites count]);
    }
    return YES;
}

- (void)togglePinFavorite:(id)sender
{
    NSString *path = [self pinnableFolderPath];
    if (!path) return;
    if ([pinnedFavorites containsObject:path]) [self unpinFolderPath:path];
    else [self pinFolderPath:path];
}

// --- Quick Look & Open ---

- (void)showQuickLookForNode:(FSNode *)target
{
    if (!target || ![target isValid]) return;
    if ([target isLink] || !isInsideRoot([target path])) return;

    NSArray *children = [target isDirectory] ? [self sortedSubnodesOfPath:[target path]] : nil;
    NSImage *img = nil;
    if (![target isDirectory] && isImageExtension(extension(target))) {
        img = (selection && [[target path] isEqual:[selection path]]) ? thumbnail : nil;
        if (!img) img = [[[NSImage alloc] initWithContentsOfFile:[target path]] autorelease];
    }

    if (previewWindow && [previewWindow isVisible]) {
        [previewWindow displayNode:target image:img folderChildren:children];
        [previewWindow makeKeyAndOrderFront:self];
    } else {
        [previewWindow close];
        [previewWindow release];
        previewWindow = [[LumenQuickLookWindow alloc] initWithOwner:self];
        [previewWindow displayNode:target image:img folderChildren:children];
        [previewWindow center];
        [previewWindow makeKeyAndOrderFront:self];
    }
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesQuickLook: open %@", [target name]);
    }
}

- (void)quickLookClose
{
    if (previewWindow && [previewWindow isVisible]) {
        [previewWindow close];
        [[self window] makeKeyAndOrderFront:self];
        [[self window] makeFirstResponder:self];
        if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesQuickLook: close");
    }
}

- (void)moveSelectionBy:(NSInteger)delta extend:(BOOL)extend
{
    if (![items count]) return;
    NSUInteger current = selection ? [items indexOfObject:selection] : NSNotFound;
    NSInteger next = current == NSNotFound ? 0 : (NSInteger)current + delta;
    if (next < 0 || next >= (NSInteger)[items count]) return;
    if (extend) {
        [self selectNodeAtIndex:(NSUInteger)next extend:YES toggle:NO];
    } else {
        [self select:[items objectAtIndex:(NSUInteger)next]];
    }
    [self scrollSelectionIntoView:(NSUInteger)next];
    [self ensureColumnVisible];
}

- (void)moveSelectionBy:(NSInteger)delta
{
    [self moveSelectionBy:delta extend:NO];
}

- (void)moveSelectionByRow:(NSInteger)direction extend:(BOOL)extend
{
    FilesTab *tab = [self activeTab];
    NSInteger stride = tab && tab->viewMode == ViewGrid ? [self columns] : 1;
    [self moveSelectionBy:direction * stride extend:extend];
}

- (void)moveSelectionByRow:(NSInteger)direction
{
    [self moveSelectionByRow:direction extend:NO];
}

- (void)quickLookActivateCurrent
{
    if (!selection) { [self quickLookClose]; return; }
    if ([selection isDirectory]) {
        NSString *p = [[[selection path] copy] autorelease];
        [self quickLookClose];
        [self navigate:p record:YES];
        return;
    }
    if (getenv("LUMEN_PERSONAL")) {
        [self openSelected:self];
    } else {
        [self quickLookClose];
    }
}

- (void)toggleQuickLook:(id)sender
{
    if (previewWindow && [previewWindow isVisible]) {
        [self quickLookClose];
        return;
    }
    FSNode *target = selection ?: [NSClassFromString(@"FSNode") nodeWithPath:[self currentPath]];
    [self showQuickLookForNode:target];
}

- (void)openSelected:(id)sender
{
    if (!selection) return;
    NSString *path = [[[selection path] copy] autorelease];
    if ([selection isDirectory]) {
        if (sender == nil) {
            [self toggleQuickLook:self];
        } else {
            [self navigate:path record:YES];
        }
        return;
    }
    if ([selection isLink] || !isStrictlyInsideRoot(path)) return;
    NSString *ext = [[path pathExtension] lowercaseString];
    if (installedSession() && sender != nil && [ext isEqual:@"url"] && driveRoot(path)) {
        NSURL *url=driveDocumentURL(path);
        if (url) [NSTask launchedTaskWithLaunchPath:@"/usr/bin/gio"
               arguments:[NSArray arrayWithObjects:@"open", @"--", [url absoluteString], nil]];
        else NSRunAlertPanel(@"Cannot open this shortcut", @"Only links to Google Docs and Drive can open here.", @"OK", nil, nil);
        return;
    }
    if (getenv("LUMEN_PERSONAL") && sender != nil &&
        ([ext isEqual:@"txt"] || isMarkdownExtension(ext))) {
        NSString *launcher = installedSession() ? @"/usr/bin/lumen-editor" : @"/work/editor/start";
        if ([[NSFileManager defaultManager] isExecutableFileAtPath:launcher]) {
            NSArray *args = installedSession() ? [NSArray arrayWithObject:path] :
                [NSArray arrayWithObjects:@"-GSBackend", @"libgnustep-wayland", path, nil];
            [NSTask launchedTaskWithLaunchPath:launcher arguments:args];
            return;
        }
    }
    if (installedSession() && sender != nil) {
        [NSTask launchedTaskWithLaunchPath:@"/usr/bin/gio" arguments:[NSArray arrayWithObjects:@"open", @"--", path, nil]];
        return;
    }
    if (sender == nil && previewWindow && [previewWindow isVisible]) {
        [self quickLookClose];
        return;
    }
    [self showQuickLookForNode:selection];
}

// --- Column View Geometry ---

- (CGFloat)columnWidth
{
    CGFloat bw = [self bodyWidth];
    if (bw < 460) return MAX(170, floor(bw / 2.0));
    return 216;
}

- (NSArray *)columnPaths
{
    NSMutableArray *chain = [NSMutableArray array];
    NSString *cur = [[self currentPath] stringByResolvingSymlinksInPath];
    NSString *root = driveRoot(cur) ?: navigationRoot();
    FilesTab *tab = [self activeTab];
    if (tab && [tab->searchQuery length] > 0) {
        [chain addObject:cur];
        if (selection && [selection isDirectory] && ![[selection path] isEqual:cur]) {
            [chain addObject:[[selection path] stringByResolvingSymlinksInPath]];
        }
        return chain;
    }

    [chain addObject:root];
    if (![cur isEqual:root] && (installedSession() || [cur hasPrefix:[root stringByAppendingString:@"/"]])) {
        NSString *rel = [cur substringFromIndex:[root isEqual:@"/"] ? 1 : [root length] + 1];
        NSString *accum = root;
        for (NSString *part in [rel pathComponents]) {
            if (![part length] || [part isEqual:@"/"]) continue;
            accum = [accum stringByAppendingPathComponent:part];
            [chain addObject:accum];
        }
    }
    if (selection && [selection isDirectory]) {
        NSString *selReal = [[selection path] stringByResolvingSymlinksInPath];
        if (![chain containsObject:selReal] && isInsideRoot(selReal)) {
            [chain addObject:selReal];
        }
    }
    return chain;
}

- (NSArray *)nodesForColumnPath:(NSString *)dirPath atIndex:(NSUInteger)colIdx
{
    FilesTab *tab = [self activeTab];
    if (tab && [tab->searchQuery length] > 0 && colIdx == 0) {
        return items;
    }
    if ([dirPath isEqual:[[self currentPath] stringByResolvingSymlinksInPath]]) {
        return items;
    }
    return [self sortedSubnodesOfPath:dirPath];
}

- (CGFloat)columnOffsetForPath:(NSString *)dirPath
{
    FilesTab *tab = [self activeTab];
    if (!tab) return 0;
    NSNumber *n = [tab->columnOffsets objectForKey:dirPath];
    return n ? [n doubleValue] : 0;
}

- (void)setColumnOffset:(CGFloat)val forPath:(NSString *)dirPath
{
    FilesTab *tab = [self activeTab];
    if (!tab || !dirPath) return;
    [tab->columnOffsets setObject:[NSNumber numberWithDouble:MAX(0, val)] forKey:dirPath];
}

// --- Breadcrumb Geometry ---

- (NSArray *)breadcrumbSegmentsForWidth:(CGFloat)width height:(CGFloat)height
{
    NSMutableArray *result = [NSMutableArray array];
    CGFloat y = height - Footer;
    NSString *cur = [[self currentPath] stringByResolvingSymlinksInPath];
    NSString *remote = driveRoot(cur);
    NSString *root = remote ?: navigationRoot();
    NSMutableArray *allParts = [NSMutableArray array];
    [allParts addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        remote ? displayPathName(remote) : [root lastPathComponent], @"name", root, @"path", nil]];
    if (![cur isEqual:root] && (installedSession() || [cur hasPrefix:[root stringByAppendingString:@"/"]])) {
        NSString *rel = [cur substringFromIndex:[root isEqual:@"/"] ? 1 : [root length] + 1];
        NSString *accum = root;
        for (NSString *part in [rel pathComponents]) {
            if (![part length] || [part isEqual:@"/"]) continue;
            accum = [accum stringByAppendingPathComponent:part];
            [allParts addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                displayPathName(accum), @"name", accum, @"path", nil]];
        }
    }

    CGFloat maxX = width - 185;
    NSDictionary *fontAttrs = [NSDictionary dictionaryWithObject:LMFont(11, YES) forKey:NSFontAttributeName];

    // Measure total width; if overflow, elide middle segments while keeping root + tail.
    NSArray *displayParts = allParts;
    CGFloat total = Rail + 40;
    for (NSUInteger i = 0; i < [allParts count]; i++) {
        NSString *name = [[allParts objectAtIndex:i] objectForKey:@"name"];
        total += [name sizeWithAttributes:fontAttrs].width + 12;
        if (i + 1 < [allParts count]) total += 21;
    }
    if (total > maxX && [allParts count] > 2) {
        NSMutableArray *elided = [NSMutableArray array];
        [elided addObject:[allParts objectAtIndex:0]];
        [elided addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"…", @"name", @"", @"path",
            [NSNumber numberWithBool:YES], @"ellipsis", nil]];
        CGFloat used = Rail + 40
            + [[[allParts objectAtIndex:0] objectForKey:@"name"] sizeWithAttributes:fontAttrs].width + 12 + 21
            + [@"…" sizeWithAttributes:fontAttrs].width + 12 + 21;
        NSMutableArray *tail = [NSMutableArray array];
        for (NSInteger i = (NSInteger)[allParts count] - 1; i >= 1; i--) {
            NSDictionary *entry = [allParts objectAtIndex:(NSUInteger)i];
            CGFloat pw = [[entry objectForKey:@"name"] sizeWithAttributes:fontAttrs].width + 12;
            CGFloat extra = ([tail count] > 0) ? 21 : 0;
            if (used + pw + extra > maxX && [tail count] > 0) break;
            used += pw + extra;
            [tail insertObject:entry atIndex:0];
        }
        [elided addObjectsFromArray:tail];
        displayParts = elided;
    }

    CGFloat x = Rail + 40;
    for (NSUInteger i = 0; i < [displayParts count]; i++) {
        NSDictionary *entry = [displayParts objectAtIndex:i];
        NSString *part = [entry objectForKey:@"name"];
        CGFloat textW = [part sizeWithAttributes:fontAttrs].width + 5;
        NSRect rect = NSMakeRect(x - 4, y + 4, textW + 8, Footer - 8);
        [result addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            part, @"name",
            [entry objectForKey:@"path"], @"path",
            [NSValue valueWithRect:rect], @"rect",
            [NSNumber numberWithDouble:x], @"textX",
            [NSNumber numberWithDouble:textW], @"textW",
            [NSNumber numberWithBool:[[entry objectForKey:@"ellipsis"] boolValue]], @"ellipsis",
            [NSNumber numberWithBool:(i + 1 == [displayParts count])], @"isLast",
            nil]];
        x += textW + 7;
        if (i + 1 < [displayParts count]) x += 21;
    }
    return result;
}

// --- Toolbar / Tab / Inspector Geometry Helpers ---

- (NSRect)searchScopeRect
{
    CGFloat w = NSWidth([self bounds]);
    NSString *title = displayPathName([self currentPath]) ?: @"";
    CGFloat titleW = [title sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(21, YES) forKey:NSFontAttributeName]].width;
    if (w < 865 || driveRoot([self currentPath])) return NSZeroRect;
    // Keep the scope control clear of New Tab even at minimum width.
    CGFloat x = MIN(Rail + 128 + titleW + 14, w - 538);
    return NSMakeRect(x, 18, 158, 27);
}

- (NSRect)titleHitRectForWidth:(CGFloat)width
{
    NSString *query = [searchField stringValue] ?: @"";
    CGFloat x = Rail + 16;
    CGFloat titleMaxW = ([query length] && !NSIsEmptyRect([self searchScopeRect])) ? NSMinX([self searchScopeRect]) - (x + 120) : (width - x - 486);
    if (titleMaxW < 48) return NSZeroRect;
    NSString *title = displayPathName([self currentPath]) ?: @"";
    CGFloat titleW = [title sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(21, YES) forKey:NSFontAttributeName]].width;
    CGFloat pillW = MIN(titleMaxW + 16, MAX(48, ceil(titleW) + 18));
    return NSMakeRect(x + 104, 15, pillW, 33);
}

- (NSRect)titleCopyButtonRectForWidth:(CGFloat)width
{
    NSRect tr = [self titleHitRectForWidth:width];
    if (NSIsEmptyRect(tr)) return NSZeroRect;
    NSString *query = [searchField stringValue] ?: @"";
    CGFloat rightLimit = ([query length] && !NSIsEmptyRect([self searchScopeRect])) ? NSMinX([self searchScopeRect]) - 6 : (width - 379);
    CGFloat bx = NSMaxX(tr) + 4;
    if (bx + 26 > rightLimit) return NSZeroRect;
    return NSMakeRect(bx, 19, 26, 25);
}

- (NSRect)pathBarRectForWidth:(CGFloat)width
{
    CGFloat left = Rail + 120;
    CGFloat right = width - 383;
    return NSMakeRect(left, 15, MAX(52, right - left), 33);
}

- (NSRect)pathBarCopyRectForWidth:(CGFloat)width
{
    NSRect pr = [self pathBarRectForWidth:width];
    return NSMakeRect(NSMaxX(pr) - 30, 18, 26, 27);
}

- (void)updateTitleTrackingRect
{
    if (titleTrackTag) {
        [self removeTrackingRect:titleTrackTag];
        titleTrackTag = 0;
    }
    if (![self window]) return;
    CGFloat w = NSWidth([self bounds]);
    NSRect tr = [self titleHitRectForWidth:w];
    NSRect cr = [self titleCopyButtonRectForWidth:w];
    NSRect track = NSIsEmptyRect(cr) ? tr : NSUnionRect(tr, cr);
    if (!NSIsEmptyRect(track)) {
        titleTrackTag = [self addTrackingRect:track owner:self userData:NULL assumeInside:NO];
    }
}

- (void)viewDidMoveToWindow
{
    [super viewDidMoveToWindow];
    [self updateTitleTrackingRect];
}

- (void)mouseEntered:(NSEvent *)event
{
    if ([event trackingNumber] == titleTrackTag) {
        titleHovered = YES;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseExited:(NSEvent *)event
{
    if ([event trackingNumber] == titleTrackTag) {
        titleHovered = NO;
        [self setNeedsDisplay:YES];
    }
}

- (BOOL)isPathCut:(NSString *)path
{
    if (!clipboardIsCut || ![clipboardPaths count] || ![path length]) return NO;
    if (clipboardChangeCount != [[NSPasteboard generalPasteboard] changeCount]) return NO;
    return [clipboardPaths containsObject:[path stringByResolvingSymlinksInPath]];
}

- (NSRect)tabRectAtIndex:(NSUInteger)idx width:(CGFloat)width
{
    NSUInteger count = [tabs count];
    if (!count) return NSZeroRect;
    CGFloat avail = width - Rail - 34;
    CGFloat tabW = MIN(220, MAX(84, floor(avail / (CGFloat)count)));
    return NSMakeRect(Rail + idx * tabW, Toolbar, tabW, TabBarHeight);
}

- (NSRect)tabPlusRectForWidth:(CGFloat)width
{
    return NSMakeRect(width - 34, Toolbar, 34, TabBarHeight);
}

- (NSRect)inspectorQuickLookRect:(CGFloat)width height:(CGFloat)height
{
    CGFloat x = width - Preview + 17;
    BOOL hasSecondary = ([self pinnableFolderPath] != nil);
    CGFloat maxY = height - Footer - (hasSecondary ? 74 : 40);
    CGFloat y = MIN(maxY, [self contentTop] + 445);
    return NSMakeRect(x, y, Preview - 34, 28);
}

- (NSRect)inspectorSecondaryActionRect:(CGFloat)width height:(CGFloat)height
{
    NSRect ql = [self inspectorQuickLookRect:width height:height];
    return NSMakeRect(NSMinX(ql), NSMinY(ql) + 34, NSWidth(ql), 28);
}

// --- Drawing ---

- (void)drawDropOutline:(NSRect)rect radius:(CGFloat)radius
{
    if (NSIsEmptyRect(rect)) return;
    [[LMColor(Blue) colorWithAlphaComponent:0.14] setFill];
    NSBezierPath *fillPath = (radius > 0)
        ? [NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius]
        : [NSBezierPath bezierPathWithRect:rect];
    [fillPath fill];
    NSBezierPath *strokePath = (radius > 0)
        ? [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rect, 1, 1) xRadius:radius yRadius:radius]
        : [NSBezierPath bezierPathWithRect:NSInsetRect(rect, 1, 1)];
    stroke(strokePath, Blue, 1.8);
}

- (void)drawSidebar:(CGFloat)height
{
    LMFill(NSMakeRect(0, 0, Rail, height), 0xeef2f7, 0);
    LMFill(NSMakeRect(Rail - 1, 0, 1, height), Border, 0);
    LMLabel(@"Favorites", 20, LMHeaderClass() ? 73 : 27, 140, 11, YES, Muted);
    LMLabel(@"Locations", 20, LMHeaderClass() ? 259 : 213, 140, 11, YES, Muted);

    NSArray *names = favorites();
    const Glyph icons[] = { Home, Folder, Image, Document, Archive };
    for (NSUInteger i = 0; i < [names count]; i++) {
        NSString *name = [names objectAtIndex:i];
        NSString *path = [favoritePath(name) stringByResolvingSymlinksInPath];
        CGFloat y = favoriteY(i);
        NSRect pill = NSMakeRect(11, y, Rail - 23, 31);
        BOOL remote = [driveRoots objectForKey:name] != nil;
        BOOL active = remote ? [driveRoot([self currentPath]) isEqual:path] :
            [[[self currentPath] stringByResolvingSymlinksInPath] isEqual:path];
        if (active) LMFill(pill, 0xdceafd, 7);
        if (dropTargetKind == DropTargetFolder && [dropTargetPath isEqual:path] && NSPointInRect(NSMakePoint(20, y + 10), dropTargetRect)) {
            [self drawDropOutline:pill radius:7];
        }
        glyph(i < 5 ? icons[i] : Folder, 21, y + 7, active ? Blue : 0x55718d);
        if (remote && [name hasPrefix:@"Google Drive · "]) {
            NSString *account = [name substringFromIndex:[@"Google Drive · " length]];
            LMLabel(@"Google Drive", 47, y, Rail - 56, 12, YES, active ? 0x175da4 : Ink);
            LMLabel(account, 47, y + 15, Rail - 56, 10, NO, active ? 0x175da4 : Muted);
        } else {
            LMLabel(name, 47, y + 6, Rail - 56, 13, active, active ? 0x175da4 : Ink);
        }
    }

    // Custom Pinned Favorites section (below Archive, never shifts default items 0..4)
    if ([pinnedFavorites count] > 0 || dropTargetKind == DropTargetPinFavorite) {
        CGFloat headerY = pinnedSectionY();
        LMLabel(@"Pinned", 20, headerY, 140, 11, YES, Muted);
        for (NSUInteger k = 0; k < [pinnedFavorites count]; k++) {
            NSString *path = [pinnedFavorites objectAtIndex:k];
            CGFloat y = pinnedItemY(k);
            if (y + 31 > height - 10) break;
            NSRect pill = NSMakeRect(11, y, Rail - 23, 31);
            BOOL active = [[[self currentPath] stringByResolvingSymlinksInPath] isEqual:path];
            if (active) LMFill(pill, 0xdceafd, 7);
            if (dropTargetKind == DropTargetFolder && [dropTargetPath isEqual:path] && NSPointInRect(NSMakePoint(20, y + 10), dropTargetRect)) {
                [self drawDropOutline:pill radius:7];
            }
            glyph(Pin, 21, y + 7, active ? Blue : 0x55718d);
            LMLabel([path lastPathComponent], 47, y + 6, Rail - 76, 13, active, active ? 0x175da4 : Ink);
            // Subtle unpin button
            glyph(Close, Rail - 32, y + 7, Muted);
        }
        if (dropTargetKind == DropTargetPinFavorite) {
            CGFloat dropY = pinnedItemY([pinnedFavorites count]);
            if (dropY + 34 < height - 10) {
                NSRect dropZone = NSMakeRect(11, dropY, Rail - 23, 32);
                [self drawDropOutline:dropZone radius:7];
                LMLabel(@"Drop folder to pin", 26, dropY + 8, Rail - 50, 11, YES, Blue);
            }
        }
    }
}

- (void)drawToolbar:(CGFloat)width
{
    FilesTab *tab = [self activeTab];
    FilesViewMode vm = tab ? tab->viewMode : ViewList;
    NSString *query = [searchField stringValue] ?: @"";

    LMFill(NSMakeRect(Rail, 0, width - Rail, Toolbar), 0xf9fbfd, 0);
    LMFill(NSMakeRect(Rail, Toolbar - 1, width - Rail, 1), Border, 0);

    CGFloat x = Rail + 16;
    glyph(Back, x + 6, 23, (tab && tab->historyIndex > 0) ? Ink : 0xaab5c4);
    glyph(Forward, x + 37, 23, (tab && tab->historyIndex + 1 < (NSInteger)[tab->history count]) ? Ink : 0xaab5c4);
    glyph(Up, x + 68, 23, [[[self currentPath] stringByResolvingSymlinksInPath] isEqual:(driveRoot([self currentPath]) ?: navigationRoot())] ? 0xaab5c4 : Ink);
    LMLine(x + 96, 19, x + 96, 43, Border, 1);

    if (pathEditing) {
        NSRect pr = [self pathBarRectForWidth:width];
        LMFill(pr, 0xffffff, 8);
        NSColor *strokeCol = pathEditError ? LMRawColor(LMPaletteCurrent().critical) : LMColor(Blue);
        [strokeCol setStroke];
        NSBezierPath *pOutline = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(pr, 0.5, 0.5) xRadius:8 yRadius:8];
        [pOutline setLineWidth:1.5];
        [pOutline stroke];
        glyph(Folder, NSMinX(pr) + 10, 23, pathEditError ? 0xdc2626 : Blue);
        NSRect copyR = [self pathBarCopyRectForWidth:width];
        glyph(Copy, NSMinX(copyR) + 5, 23, Muted);
    } else {
        CGFloat titleMaxW = ([query length] && !NSIsEmptyRect([self searchScopeRect])) ? NSMinX([self searchScopeRect]) - (x + 120) : (width - x - 486);
        NSRect tr = [self titleHitRectForWidth:width];
        if (titleHovered && !NSIsEmptyRect(tr)) {
            LMFill(tr, 0xeaf0f7, 7);
            NSRect copyR = [self titleCopyButtonRectForWidth:width];
            if (!NSIsEmptyRect(copyR)) {
                LMFill(copyR, 0xeaf0f7, 6);
                glyph(Copy, NSMinX(copyR) + 5, NSMinY(copyR) + 4.5, Muted);
            }
        }
        BOOL shortDriveTitle = titleMaxW < 126 && [[self currentPath] isEqual:driveRoot([self currentPath])];
        if (titleMaxW >= 48) LMLabel(shortDriveTitle ? @"Drive" : displayPathName([self currentPath]),
            x + 112, shortDriveTitle ? 21 : 17, titleMaxW, shortDriveTitle ? 15 : 21, YES, Ink);

        // Search scope segmented pill (visible only while searching)
        if ([query length] > 0 && !NSIsEmptyRect([self searchScopeRect])) {
            NSRect sr = [self searchScopeRect];
            LMFill(sr, 0xeaf0f7, 7);
            BOOL rec = tab && tab->searchRecursive;
            NSRect activePill = rec
                ? NSMakeRect(NSMinX(sr) + 79, NSMinY(sr) + 2, 77, NSHeight(sr) - 4)
                : NSMakeRect(NSMinX(sr) + 2, NSMinY(sr) + 2, 77, NSHeight(sr) - 4);
            LMFill(activePill, 0xffffff, 5);
            LMLabel(@"This Folder", NSMinX(sr) + 9, NSMinY(sr) + 6, 66, 11, !rec, !rec ? Blue : Muted);
            LMLabel(@"Subfolders", NSMinX(sr) + 87, NSMinY(sr) + 6, 66, 11, rec, rec ? Blue : Muted);
        }
    }

    // New Tab (+) button at [w-371, w-342]
    LMFill(NSMakeRect(width - 371, 15, 29, 33), 0xeaf0f7, 8);
    glyph(Plus, width - 364.5, 23, Ink);

    // Inspector toggle button at [w-337, w-308]
    LMFill(NSMakeRect(width - 337, 15, 29, 33), [self inspectorWidth] ? 0xdceafd : 0xeaf0f7, 8);
    glyph(SidebarRight, width - 330.5, 23, [self inspectorWidth] ? Blue : Muted);

    // 3-way View Switcher: Columns [w-301..w-271], List [w-271..w-241], Grid [w-241..w-212]
    // Preserves exact List (w-269) and Grid (w-241) pill coordinates for all desktop tests!
    LMFill(NSMakeRect(width - 301, 15, 89, 33), 0xeaf0f7, 8);
    CGFloat pillX = (vm == ViewColumns) ? (width - 299) : (vm == ViewGrid ? (width - 241) : (width - 269));
    LMFill(NSMakeRect(pillX, 17, 27, 29), 0xffffff, 6);
    glyph(Columns, width - 293, 23, vm == ViewColumns ? Blue : Muted);
    glyph(List, width - 263, 23, vm == ViewList ? Blue : Muted);
    glyph(Grid, width - 235, 23, vm == ViewGrid ? Blue : Muted);

    // Search input pill [w-198..w-16]
    LMFill(NSMakeRect(width - 198, 15, 182, 33), 0xffffff, 8);
    BOOL focused = [searchField currentEditor] != nil;
    [LMColor(focused ? Blue : Border) setStroke];
    NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(width - 197.5, 15.5, 181, 32) xRadius:8 yRadius:8];
    [outline setLineWidth:focused ? 1.5 : 1];
    [outline stroke];
    glyph(Search, width - 188, 23, focused ? Blue : Muted);
    if ([query length] > 0) {
        glyph(Close, width - 37, 23.5, Muted);
    } else if (![searchField currentEditor]) {
        LMLabel(@"Search this folder", width - 169, 24, 144, 12, NO, Muted);
    }
}

- (void)drawTabBar:(CGFloat)width
{
    CGFloat tbh = [self tabBarHeight];
    if (tbh <= 0) return;

    LMFill(NSMakeRect(Rail, Toolbar, width - Rail, tbh), 0xf1f4f9, 0);
    LMFill(NSMakeRect(Rail, Toolbar + tbh - 1, width - Rail, 1), Border, 0);

    for (NSUInteger i = 0; i < [tabs count]; i++) {
        FilesTab *tab = [tabs objectAtIndex:i];
        NSRect r = [self tabRectAtIndex:i width:width];
        BOOL active = (i == activeTabIndex);
        if (active) {
            LMFill(NSMakeRect(NSMinX(r), NSMinY(r), NSWidth(r), NSHeight(r)), 0xffffff, 0);
            LMFill(NSMakeRect(NSMinX(r), NSMinY(r), NSWidth(r), 2), Blue, 0);
        }
        if (dropTargetKind == DropTargetFolder && NSIntersectsRect(r, dropTargetRect)) {
            [self drawDropOutline:NSInsetRect(r, 2, 2) radius:5];
        }
        LMLine(NSMaxX(r) - 0.5, NSMinY(r) + 5, NSMaxX(r) - 0.5, NSMaxY(r) - 5, Border, 1);
        glyph(Folder, NSMinX(r) + 10, NSMinY(r) + 8, active ? Blue : 0x55718d);
        CGFloat labelW = NSWidth(r) - ([tabs count] > 1 ? 54 : 36);
        LMLabel(displayPathName(tab->currentPath), NSMinX(r) + 31, NSMinY(r) + 8, MAX(20, labelW), 12, active, active ? Ink : Muted);
        if ([tabs count] > 1) {
            glyph(Close, NSMaxX(r) - 22, NSMinY(r) + 8, Muted);
        }
    }

    NSRect plusR = [self tabPlusRectForWidth:width];
    glyph(Plus, NSMinX(plusR) + 9, NSMinY(plusR) + 8, Muted);
}

- (NSRect)itemRect:(NSUInteger)i
{
    FilesTab *tab = [self activeTab];
    CGFloat w = [self bodyWidth];
    CGFloat top = [self contentTop];
    CGFloat offset = tab ? tab->scrollOffset : 0;
    if (!tab || tab->viewMode == ViewList) {
        return NSMakeRect(Rail + 10, top + 37 + i * 43 - offset, w - 20, 41);
    }
    NSUInteger cols = [self columns];
    CGFloat cell = (w - 22) / cols;
    return NSMakeRect(Rail + 11 + (i % cols) * cell, top + 15 + (i / cols) * 124 - offset, cell - 5, 116);
}

- (void)drawSortIndicatorAtX:(CGFloat)x y:(CGFloat)y ascending:(BOOL)asc
{
    NSBezierPath *p = [NSBezierPath bezierPath];
    if (asc) {
        [p moveToPoint:NSMakePoint(x, y + 6)];
        [p lineToPoint:NSMakePoint(x + 3.5, y + 2)];
        [p lineToPoint:NSMakePoint(x + 7, y + 6)];
    } else {
        [p moveToPoint:NSMakePoint(x, y + 2)];
        [p lineToPoint:NSMakePoint(x + 3.5, y + 6)];
        [p lineToPoint:NSMakePoint(x + 7, y + 2)];
    }
    stroke(p, Blue, 1.3);
}

- (void)drawColumnView:(CGFloat)height
{
    FilesTab *tab = [self activeTab];
    CGFloat bw = [self bodyWidth];
    CGFloat top = [self contentTop];
    CGFloat bodyH = height - top - Footer;
    CGFloat colW = [self columnWidth];
    CGFloat scrollX = tab ? tab->columnScrollX : 0;
    NSArray *colPaths = [self columnPaths];
    NSString *curReal = [[self currentPath] stringByResolvingSymlinksInPath];

    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSMakeRect(Rail, top, bw, bodyH));

    for (NSUInteger c = 0; c < [colPaths count]; c++) {
        NSString *dirPath = [colPaths objectAtIndex:c];
        CGFloat colX = Rail + c * colW - scrollX;
        if (colX + colW < Rail || colX > Rail + bw) continue;

        NSRect colRect = NSMakeRect(colX, top, colW, bodyH);
        LMFill(colRect, 0xffffff, 0);
        // Column header strip
        LMFill(NSMakeRect(colX, top, colW, 28), 0xf9fbfd, 0);
        LMLine(colX, top + 28, colX + colW, top + 28, Border, 1);

        NSArray *colNodes = [self nodesForColumnPath:dirPath atIndex:c];
        NSString *headerName = (tab && [tab->searchQuery length] > 0 && c == 0)
            ? [NSString stringWithFormat:@"Search: %@", tab->searchQuery]
            : [dirPath lastPathComponent];
        NSString *cntStr = [NSString stringWithFormat:@"%lu", (unsigned long)[colNodes count]];
        CGFloat cntW = [cntStr sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(10, NO) forKey:NSFontAttributeName]].width + 4;
        LMLabel(headerName, colX + 12, top + 7, colW - 28 - cntW, 11, YES, Muted);
        LMLabel(cntStr, colX + colW - 10 - cntW, top + 8, cntW, 10, NO, 0x8d99ab);

        // Drop highlight for column body
        if (dropTargetKind == DropTargetFolder && [dropTargetPath isEqual:dirPath] &&
            NSEqualRects(dropTargetRect, NSMakeRect(colX + 2, top + 30, colW - 4, bodyH - 32))) {
            [self drawDropOutline:dropTargetRect radius:6];
        }

        CGFloat rowYStart = top + 32;
        CGFloat colOff = [self columnOffsetForPath:dirPath];
        NSString *nextPath = (c + 1 < [colPaths count]) ? [colPaths objectAtIndex:c + 1] : nil;

        [NSGraphicsContext saveGraphicsState];
        NSRectClip(NSMakeRect(colX, top + 29, colW - 1, bodyH - 29));

        if (![colNodes count]) {
            BOOL searching = c == 0 && tab && [tab->searchQuery length];
            LMLabel(searching ? @"No matching items" : @"Empty folder", colX + 14, rowYStart + 10, colW - 28, 12, YES, Muted);
            if (searching) LMLabel(@"Esc clears the search", colX + 14, rowYStart + 32, colW - 28, 12, NO, Muted);
        }
        for (NSUInteger i = 0; i < [colNodes count]; i++) {
            FSNode *node = [colNodes objectAtIndex:i];
            NSRect rowR = NSMakeRect(colX + 6, rowYStart + i * 34 - colOff, colW - 13, 31);
            if (NSMaxY(rowR) <= top + 29 || NSMinY(rowR) >= height - Footer) continue;
            NSString *nodeReal = [[node path] stringByResolvingSymlinksInPath];
            BOOL isSelected = [self isNodeSelected:node];
            BOOL isAncestor = (nextPath && [nextPath isEqual:nodeReal]);
            BOOL isCurrentHighlight = isSelected || ([curReal isEqual:nodeReal] && !selection);
            BOOL isCut = [self isPathCut:nodeReal];
            BOOL isHidden = [[node name] hasPrefix:@"."];
            BOOL isRenaming = (renamingPath && [renamingPath isEqual:nodeReal]);

            if (isCurrentHighlight) {
                LMFill(rowR, 0xdceafd, 6);
            } else if (isAncestor) {
                LMFill(rowR, 0xeaf1fa, 6);
            }
            if (dropTargetKind == DropTargetFolder && [dropTargetPath isEqual:nodeReal] && NSIntersectsRect(rowR, dropTargetRect)) {
                [self drawDropOutline:rowR radius:6];
            }

            nodeIcon(node, NSMinX(rowR) + 6, NSMinY(rowR) + 5.5, 20);
            if (!isRenaming) {
                CGFloat textMaxW = NSWidth(rowR) - ([node isDirectory] ? 52 : 36);
                int nameColor = (isCut || isHidden) ? Muted : (isCurrentHighlight ? 0x175da4 : Ink);
                LMLabel(displayNodeName(node), NSMinX(rowR) + 32, NSMinY(rowR) + 7, MAX(30, textMaxW), 12,
                        isCurrentHighlight || isAncestor, nameColor);
            }
            if ([node isDirectory]) {
                glyph(Chevron, NSMaxX(rowR) - 18, NSMinY(rowR) + 7.5, isCurrentHighlight ? Blue : Muted);
            }
        }
        [NSGraphicsContext restoreGraphicsState];

        // Column separator line
        LMLine(colX + colW - 0.5, top, colX + colW - 0.5, height - Footer, Border, 1);
    }

    [NSGraphicsContext restoreGraphicsState];
}

- (void)drawItems:(CGFloat)height
{
    FilesTab *tab = [self activeTab];
    FilesViewMode vm = tab ? tab->viewMode : ViewList;
    if (vm == ViewColumns) {
        [self drawColumnView:height];
        return;
    }

    CGFloat w = [self bodyWidth];
    CGFloat contentTop = [self contentTop];
    BOOL gridView = (vm == ViewGrid);
    CGFloat kindX = Rail + w * .53, dateX = Rail + w * .77;

    if (!gridView) {
        FilesSortKey sk = tab ? tab->sortKey : SortByName;
        BOOL asc = tab ? tab->sortAscending : YES;
        LMLabel(@"Name", Rail + 24, contentTop + 10, w * .40, 11, YES, sk == SortByName ? Ink : Muted);
        if (sk == SortByName && !asc) [self drawSortIndicatorAtX:Rail + 62 y:contentTop + 13 ascending:NO];
        LMLabel(@"Kind", kindX, contentTop + 10, w * .22, 11, YES, sk == SortByKind ? Ink : Muted);
        if (sk == SortByKind) [self drawSortIndicatorAtX:kindX + 32 y:contentTop + 13 ascending:asc];
        LMLabel(@"Date modified", dateX, contentTop + 10, w * .23 - 9, 11, YES, sk == SortByDate ? Ink : Muted);
        if (sk == SortByDate) [self drawSortIndicatorAtX:dateX + 86 y:contentTop + 13 ascending:asc];
        LMLine(Rail + 14, contentTop + 32, Rail + w - 14, contentTop + 32, Border, 1);
    }

    CGFloat top = contentTop + (gridView ? 1 : 34);
    NSRect paneRect = NSMakeRect(Rail, top, w, height - top - Footer);

    [NSGraphicsContext saveGraphicsState];
    NSRectClip(paneRect);

    if (dropTargetKind == DropTargetFolder && NSEqualRects(dropTargetRect, NSInsetRect(paneRect, 6, 6))) {
        [self drawDropOutline:dropTargetRect radius:10];
    }

    if (![items count]) {
        BOOL searching = [searchField.stringValue length] > 0;
        CGFloat left = Rail + 26, y = top + 34;
        LMFill(NSMakeRect(left, y, 40, 40), 0xdceafd, 12);
        glyph(searching ? Search : Folder, left + 12, y + 12, Blue);
        LMLabel(searching ? @"No matching items" : @"This folder is empty",
                left + 54, y - 2, w - 100, 16, YES, Ink);
        NSString *hint = !searching ? @"Drag files here to add them to this folder." :
            ((driveRoot([self currentPath]) || (tab && tab->searchRecursive)) ? @"Try a shorter search, or press Esc to clear." :
                                          @"Try Subfolders, or press Esc to clear.");
        LMLabel(hint, left + 54, y + 23, w - 100, 13, NO, Muted);
    }

    BOOL showRelFolder = tab && tab->searchRecursive && [tab->searchQuery length] > 0;
    NSString *curReal = [[self currentPath] stringByResolvingSymlinksInPath];

    // Limit layout work to the viewport, including partially visible rows.
    NSUInteger across = gridView ? [self columns] : 1;
    CGFloat step = gridView ? 124 : 43;
    CGFloat startY = contentTop + (gridView ? 15 : 37) - (tab ? tab->scrollOffset : 0);
    NSUInteger first = (NSUInteger)MAX(0, floor((top - startY) / step)) * across;
    NSUInteger end = (NSUInteger)MAX(0, ceil((height - Footer - startY) / step)) * across;
    end = MIN(end, [items count]);
    for (NSUInteger i = first; i < end; i++) {
        FSNode *node = [items objectAtIndex:i];
        NSRect r = [self itemRect:i];
        if (NSMaxY(r) <= top || NSMinY(r) >= height - Footer) continue;
        NSString *nodeReal = [[node path] stringByResolvingSymlinksInPath];
        BOOL active = [self isNodeSelected:node];
        BOOL isCut = [self isPathCut:nodeReal];
        BOOL isHidden = [[node name] hasPrefix:@"."];
        BOOL isRenaming = (renamingPath && [renamingPath isEqual:nodeReal]);
        if (active || (!gridView && i % 2 == 1)) LMFill(r, active ? 0xe0edff : 0xf7f9fc, 7);
        if (dropTargetKind == DropTargetFolder && [node isDirectory] &&
            [dropTargetPath isEqual:nodeReal] &&
            NSIntersectsRect(r, dropTargetRect)) {
            [self drawDropOutline:r radius:7];
        }
        int labelColor = (isCut || isHidden) ? Muted : Ink;
        if (gridView) {
            nodeIcon(node, NSMidX(r) - 28, NSMinY(r) + 11, 56);
            if (!isRenaming) LMLabel(displayNodeName(node), NSMinX(r) + 8, NSMinY(r) + 77, NSWidth(r) - 16, 12, active, labelColor);
            LMLabel(kind(node), NSMinX(r) + 8, NSMinY(r) + 94, NSWidth(r) - 16, 10, NO, Muted);
        } else {
            nodeIcon(node, Rail + 23, NSMinY(r) + 7, 27);
            if (!isRenaming) {
                NSString *label = displayNodeName(node);
                if (showRelFolder) {
                    NSString *parent = [[[node path] stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath];
                    if (![parent isEqual:curReal] && [parent hasPrefix:[curReal stringByAppendingString:@"/"]]) {
                        NSString *rel = [parent substringFromIndex:[curReal length] + 1];
                        label = [NSString stringWithFormat:@"%@  —  %@", [node name], rel];
                    }
                }
                LMLabel(label, Rail + 61, NSMinY(r) + 11, kindX - Rail - 71, 13, active, labelColor);
            }
            LMLabel(kind(node), kindX, NSMinY(r) + 12, dateX - kindX - 6, 12, NO, Muted);
            LMLabel(formatDate(node, NO), dateX, NSMinY(r) + 12, Rail + w - dateX - 12, 12, NO, Muted);
        }
    }
    [NSGraphicsContext restoreGraphicsState];
}

- (void)drawInspector:(CGFloat)width height:(CGFloat)height
{
    if (![self inspectorWidth]) return;
    CGFloat top = [self contentTop];
    CGFloat x = width - Preview, inset = 17;
    LMFill(NSMakeRect(x, top, Preview, height - top - Footer), 0xf8fafd, 0);
    LMFill(NSMakeRect(x, top, 1, height - top - Footer), Border, 0);
    LMLabel(@"Preview", x + inset, top + 13, Preview - 34, 11, YES, Muted);

    // Keep all metadata above the fixed actions, including when tabs are open.
    NSRect qlRect = [self inspectorQuickLookRect:width height:height];
    CGFloat available = NSMinY(qlRect) - top;
    CGFloat cardHeight = MIN(188, available - 257);
    NSRect card = NSMakeRect(x + inset, top + 39, Preview - 2 * inset, MAX(0,cardHeight));
    NSArray *selList = [self selectedNodes];
    if ([selList count] > 1) {
        if (cardHeight >= 64) {
            LMFill(card, 0xeaf0f8, 10);
            LMFill(NSMakeRect(NSMidX(card) - 26, NSMidY(card) - 26, 52, 52), 0xdceafd, 12);
            glyph(Copy, NSMidX(card) - 8, NSMidY(card) - 8, Blue);
        }
        CGFloat y = cardHeight >= 64 ? NSMaxY(card) + 14 : top + 34;
        NSUInteger folderCount = 0, fileCount = 0;
        unsigned long long totalBytes = 0;
        for (FSNode *n in selList) {
            if ([n isDirectory]) folderCount++;
            else {
                fileCount++;
                totalBytes += [n fileSize];
            }
        }
        LMLabel([NSString stringWithFormat:@"%lu items selected", (unsigned long)[selList count]],
                x + inset, y, Preview - 2 * inset, 16, YES, Ink);
        NSString *summary = [NSString stringWithFormat:@"%lu %@, %lu %@",
            (unsigned long)folderCount, folderCount == 1 ? @"folder" : @"folders",
            (unsigned long)fileCount, fileCount == 1 ? @"file" : @"files"];
        LMLabel(summary, x + inset, y + 24, Preview - 2 * inset, 12, NO, Muted);
        LMLine(x + inset, y + 48, width - inset, y + 48, Border, 1);
        LMLabel(@"Selection", x + inset, y + 59, Preview - 2 * inset, 12, YES, Ink);
        CGFloat rowY = y + 84;
        LMLabel(@"Files size", x + inset, rowY, 78, 12, NO, Muted);
        LMLabel(fileCount ? formatByteSize(totalBytes) : @"—", x + 100, rowY, Preview - 114, 12, NO, Ink);
        rowY += 23;
        LMLabel(@"Where", x + inset, rowY, 78, 12, NO, Muted);
        LMLabel(relativeDisplayPath([self currentPath]), x + 100, rowY, Preview - 114, 12, NO, Ink);
        return;
    }

    FSNode *inspected = selection ?: [NSClassFromString(@"FSNode") nodeWithPath:[self currentPath]];
    if (cardHeight >= 64) {
        LMFill(card, 0xeaf0f8, 10);

        if (selection && thumbnail) {
            NSSize imageSize = [thumbnail size];
            if (imageSize.width > 0 && imageSize.height > 0) {
                CGFloat scale = MIN((NSWidth(card) - 24) / imageSize.width, (NSHeight(card) - 24) / imageSize.height);
                NSRect dest = NSMakeRect(NSMidX(card) - imageSize.width * scale / 2,
                                         NSMidY(card) - imageSize.height * scale / 2,
                                         imageSize.width * scale, imageSize.height * scale);
                LMFill(NSOffsetRect(NSInsetRect(dest, -3, -3), 0, 1), 0xffffff, 4);
                [NSGraphicsContext saveGraphicsState];
                if (imageSize.width <= 320 && imageSize.height <= 320) {
                    [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationNone];
                }
                [thumbnail drawInRect:dest fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
                [NSGraphicsContext restoreGraphicsState];
                if (mediaThumbnailIsVideo) {
                    NSRect badge = NSMakeRect(NSMidX(dest) - 18, NSMidY(dest) - 18, 36, 36);
                    [[NSColor colorWithCalibratedRed:0.08 green:0.10 blue:0.14 alpha:0.74] setFill];
                    [[NSBezierPath bezierPathWithOvalInRect:badge] fill];
                    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.28] setStroke];
                    [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(badge, 0.5, 0.5)] stroke];
                    drawPlayGlyph(NSInsetRect(badge, 3, 3), [NSColor whiteColor]);
                }
            }
        } else if (selection && [textSnippet length] > 0) {
            NSRect page = NSInsetRect(card, 12, 10);
            LMFill(page, 0xffffff, 6);
            [[LMColor(Border) colorWithAlphaComponent:1] setStroke];
            [[NSBezierPath bezierPathWithRoundedRect:page xRadius:6 yRadius:6] stroke];
            NSDictionary *snipAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(10.5, NO), NSFontAttributeName, LMColor(Ink), NSForegroundColorAttributeName, nil];
            [NSGraphicsContext saveGraphicsState];
            NSRectClip(NSInsetRect(page, 10, 8));
            [textSnippet drawInRect:NSInsetRect(page, 10, 8) withAttributes:snipAttrs];
            [NSGraphicsContext restoreGraphicsState];
        } else if (inspected) {
            nodeIcon(inspected, NSMidX(card) - 30, NSMidY(card) - 30, 60);
        } else {
            glyph(Document, NSMidX(card) - 8, NSMidY(card) - 8, 0x8b9ab0);
        }
    }
    CGFloat y = cardHeight >= 64 ? NSMaxY(card) + 14 : top + 34;
    if (!inspected) {
        LMLabel(@"Select an item to preview", x + inset, y, Preview - 2 * inset, 13, NO, Muted);
        return;
    }

    BOOL atDrive = [[inspected path] isEqual:driveRoot([inspected path])];
    NSString *label = displayNodeName(inspected);
    BOOL showAccount = atDrive && [label hasPrefix:@"Google Drive · "];
    LMLabel(showAccount ? @"Google Drive" : label, x + inset, y, Preview - 2 * inset, 16, YES, Ink);
    LMLabel(showAccount ? [label substringFromIndex:[@"Google Drive · " length]] : kind(inspected),
            x + inset, y + 24, Preview - 2 * inset, 12, NO, Muted);
    LMLine(x + inset, y + 48, width - inset, y + 48, Border, 1);
    LMLabel(@"Information", x + inset, y + 59, Preview - 2 * inset, 12, YES, Ink);

    CGFloat rowY = y + 84;
    LMLabel(@"Modified", x + inset, rowY, 78, 12, NO, Muted);
    LMLabel(formatDate(inspected, YES), x + 100, rowY, Preview - 114, 12, NO, Ink);
    rowY += 23;

    LMLabel(@"Size", x + inset, rowY, 78, 12, NO, Muted);
    NSString *sizeStr = [inspected isDirectory] && driveRoot([inspected path])
        ? (selection ? @"On Drive" : [NSString stringWithFormat:@"%lu visible", (unsigned long)[items count]])
        : [inspected isDirectory]
        ? [NSString stringWithFormat:@"%lu items", (unsigned long)[[self sortedSubnodesOfPath:[inspected path]] count]]
        : ([[inspected sizeDescription] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] ?: @"—");
    LMLabel(sizeStr, x + 100, rowY, Preview - 114, 12, NO, Ink);
    rowY += 23;

    LMLabel(@"Where", x + inset, rowY, 78, 12, NO, Muted);
    NSString *wherePath = [[inspected path] isEqual:driveRoot([inspected path])]
        ? @"Google Drive" : [[inspected path] isEqual:documentsRoot()]
        ? [documentsRoot() lastPathComponent]
        : relativeDisplayPath([[inspected path] stringByDeletingLastPathComponent]);
    LMLabel(wherePath, x + 100, rowY, Preview - 114, 12, NO, Ink);
    rowY += 23;

    if (selection && mediaDuration > 0.0) {
        LMLabel(@"Duration", x + inset, rowY, 78, 12, NO, Muted);
        LMLabel(formatMediaDuration(mediaDuration), x + 100, rowY, Preview - 114, 12, NO, Ink);
        rowY += 23;
    }
    if (selection && mediaWidth > 0 && mediaHeight > 0 && rowY + 18 < NSMinY(qlRect)) {
        LMLabel(@"Dimensions", x + inset, rowY, 78, 12, NO, Muted);
        LMLabel([NSString stringWithFormat:@"%d × %d px", mediaWidth, mediaHeight], x + 100, rowY, Preview - 114, 12, NO, Ink);
        rowY += 23;
    } else if (selection && [mediaArtist length] > 0 && rowY + 18 < NSMinY(qlRect)) {
        LMLabel(@"Artist", x + inset, rowY, 78, 12, NO, Muted);
        LMLabel(mediaArtist, x + 100, rowY, Preview - 114, 12, NO, Ink);
        rowY += 23;
    } else if (selection && thumbnail && !mediaThumbnailIsVideo && isImageExtension(extension(selection))) {
        NSSize sz = [thumbnail size];
        LMLabel(@"Dimensions", x + inset, rowY, 78, 12, NO, Muted);
        LMLabel([NSString stringWithFormat:@"%.0f × %.0f px", sz.width, sz.height], x + 100, rowY, Preview - 114, 12, NO, Ink);
        rowY += 23;
    } else if (selection && textLineCount > 0) {
        LMLabel(@"Lines", x + inset, rowY, 78, 12, NO, Muted);
        LMLabel([NSString stringWithFormat:@"%lu %@", (unsigned long)textLineCount, textLineCount == 1 ? @"line" : @"lines"],
                x + 100, rowY, Preview - 114, 12, NO, Ink);
        rowY += 23;
    }

    if (rowY + 18 < NSMinY(qlRect)) {
        LMLabel(@"Access", x + inset, rowY, 78, 12, NO, Muted);
        LMLabel(formatPermissions(inspected), x + 100, rowY, Preview - 114, 12, NO, Ink);
    }

    // Action buttons (only if space permits above footer)
    if (NSMaxY(qlRect) <= height - Footer - 8) {
        LMFill(qlRect, 0xeaf0f7, 7);
        NSString *qlTitle = @"Quick Look (Space)";
        CGFloat qlW = [qlTitle sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(12, YES) forKey:NSFontAttributeName]].width + 4;
        LMLabel(qlTitle, NSMidX(qlRect) - qlW / 2, NSMinY(qlRect) + 6.5, qlW, 12, YES, Blue);
    }

    NSString *pinTarget = [self pinnableFolderPath];
    NSRect secRect = [self inspectorSecondaryActionRect:width height:height];
    if (pinTarget && NSMaxY(secRect) <= height - Footer - 6) {
        BOOL pinned = [pinnedFavorites containsObject:pinTarget];
        LMFill(secRect, pinned ? 0xf2f4f8 : 0xdceafd, 7);
        NSString *pinTitle = pinned ? @"Unpin from Favorites" : @"Pin to Favorites";
        CGFloat pw = [pinTitle sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(12, YES) forKey:NSFontAttributeName]].width + 4;
        LMLabel(pinTitle, NSMidX(secRect) - pw / 2, NSMinY(secRect) + 6.5, pw, 12, YES, pinned ? Muted : 0x175da4);
    }
}

- (void)drawFooter:(CGFloat)width height:(CGFloat)height
{
    CGFloat y = height - Footer;
    LMFill(NSMakeRect(Rail, y, width - Rail, Footer), 0xf8fafd, 0);
    LMLine(Rail, y, width, y, Border, 1);

    NSRect rootIconRect = NSMakeRect(Rail + 13, y + 4, 24, Footer - 8);
    if (dropTargetKind == DropTargetFolder && [dropTargetPath isEqual:(driveRoot([self currentPath]) ?: navigationRoot())] &&
        NSIntersectsRect(rootIconRect, dropTargetRect)) {
        [self drawDropOutline:rootIconRect radius:5];
    }
    glyph(Folder, Rail + 17, y + 8, Blue);

    NSArray *segs = [self breadcrumbSegmentsForWidth:width height:height];
    for (NSDictionary *seg in segs) {
        NSRect rect = [[seg objectForKey:@"rect"] rectValue];
        NSString *part = [seg objectForKey:@"name"];
        NSString *path = [seg objectForKey:@"path"];
        BOOL isEllipsis = [[seg objectForKey:@"ellipsis"] boolValue];
        BOOL isLast = [[seg objectForKey:@"isLast"] boolValue];
        CGFloat textX = [[seg objectForKey:@"textX"] doubleValue];
        CGFloat textW = [[seg objectForKey:@"textW"] doubleValue];

        if (!isEllipsis && dropTargetKind == DropTargetFolder && [dropTargetPath isEqual:path] &&
            NSIntersectsRect(rect, dropTargetRect)) {
            [self drawDropOutline:rect radius:5];
        }
        LMLabel(part, textX, y + 7, textW, 11, !isEllipsis, isLast ? Ink : Muted);
        if (!isLast) {
            glyph(Chevron, textX + textW + 7, y + 8, Muted);
        }
    }

    NSString *rightText = nil;
    int rightColor = Muted;
    if ([statusMessage length]) {
        rightText = statusMessage;
        rightColor = Blue;
    } else {
        rightText = [NSString stringWithFormat:@"%lu %@", (unsigned long)[items count], [items count] == 1 ? @"item" : @"items"];
        NSUInteger selCount = [selectedPaths count] ? [selectedPaths count] : (selection ? 1 : 0);
        if (!selCount && driveRoot([self currentPath])) {
            rightText = [rightText stringByAppendingString:@"  ·  Cloud storage"];
        }
        if (selCount > 0) {
            rightText = [rightText stringByAppendingFormat:@"  ·  %lu selected", (unsigned long)selCount];
        }
    }
    CGFloat rightW = [rightText sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11, [statusMessage length] > 0) forKey:NSFontAttributeName]].width + 6;
    LMLabel(rightText, width - 15 - rightW, y + 7, rightW, 11, [statusMessage length] > 0, rightColor);
}

- (void)drawRect:(NSRect)dirty
{
    NSRect bounds = [self bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    LMFill(bounds, 0xffffff, 0);
    [self drawSidebar:h];
    [self drawToolbar:w];
    [self drawTabBar:w];
    [self drawItems:h];
    [self drawInspector:w height:h];
    [self drawFooter:w height:h];
    if (renamingPath && !NSIsEmptyRect(renamingRect)) {
        LMFill(renamingRect, 0xffffff, 5);
        NSColor *rStroke = renameError ? LMRawColor(LMPaletteCurrent().critical) : LMColor(Blue);
        [rStroke setStroke];
        NSBezierPath *rPath = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(renamingRect, 0.5, 0.5) xRadius:5 yRadius:5];
        [rPath setLineWidth:1.5];
        [rPath stroke];
    }
    if ([contextMenuItems count] > 0) {
        [self drawContextMenu];
    }
}

- (void)drawContextMenu
{
    if (![contextMenuItems count] || NSIsEmptyRect(contextMenuRect)) return;
    LMPalette pal = LMPaletteCurrent();

    // Soft layered elevation shadow
    for (int s = 3; s >= 1; s--) {
        CGFloat alpha = pal.dark ? (0.14 / s) : (0.06 / s);
        [[NSColor colorWithCalibratedWhite:0.0 alpha:alpha] setFill];
        NSRect sr = NSOffsetRect(NSInsetRect(contextMenuRect, -s * 1.5, -s * 1.5), 0, s * 1.5);
        [[NSBezierPath bezierPathWithRoundedRect:sr xRadius:10 + s yRadius:10 + s] fill];
    }

    LMFill(contextMenuRect, 0xffffff, 10);
    [LMColor(Border) setStroke];
    NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(contextMenuRect, 0.5, 0.5) xRadius:10 yRadius:10];
    [outline setLineWidth:1.0];
    [outline stroke];

    CGFloat y = NSMinY(contextMenuRect) + 6;
    CGFloat x = NSMinX(contextMenuRect);
    CGFloat w = NSWidth(contextMenuRect);

    for (NSUInteger i = 0; i < [contextMenuItems count]; i++) {
        NSDictionary *entry = [contextMenuItems objectAtIndex:i];
        if ([[entry objectForKey:@"separator"] boolValue]) {
            LMLine(x + 10, y + 4.5, x + w - 10, y + 4.5, Border, 1);
            y += 9;
            continue;
        }
        BOOL enabled = [[entry objectForKey:@"enabled"] boolValue];
        BOOL checked = [[entry objectForKey:@"checked"] boolValue];
        BOOL destructive = [[entry objectForKey:@"destructive"] boolValue];
        BOOL hovered = ((NSInteger)i == contextMenuHoverIndex) && enabled;

        NSRect rowR = NSMakeRect(x + 5, y, w - 10, 27);
        if (hovered) {
            LMFill(rowR, destructive ? 0xfee2e2 : 0xdceafd, 6);
        }

        if (checked) {
            NSBezierPath *chk = [NSBezierPath bezierPath];
            [chk moveToPoint:NSMakePoint(x + 13, y + 13.5)];
            [chk lineToPoint:NSMakePoint(x + 16, y + 16.5)];
            [chk lineToPoint:NSMakePoint(x + 21.5, y + 10.5)];
            stroke(chk, hovered ? 0x175da4 : Blue, 1.5);
        }

        NSString *title = [entry objectForKey:@"title"] ?: @"";
        NSString *shortcut = [entry objectForKey:@"shortcut"] ?: @"";
        CGFloat shortcutW = [shortcut length]
            ? ([shortcut sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(10.5, NO) forKey:NSFontAttributeName]].width + 6)
            : 0;
        CGFloat titleX = x + 26;
        CGFloat titleW = MAX(40, w - 38 - shortcutW);

        if (destructive && enabled) {
            NSDictionary *dAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(12.5, hovered), NSFontAttributeName,
                LMRawColor(pal.critical), NSForegroundColorAttributeName, nil];
            [LMFit(title, titleW, dAttrs) drawInRect:NSMakeRect(titleX, y + 5, titleW, 18) withAttributes:dAttrs];
        } else {
            int titleCol = !enabled ? 0x9aa5b6 : (hovered ? 0x175da4 : Ink);
            LMLabel(title, titleX, y + 5, titleW, 12.5, hovered, titleCol);
        }
        if ([shortcut length]) {
            LMLabel(shortcut, x + w - 12 - shortcutW, y + 6.5, shortcutW, 10.5, NO, enabled ? Muted : 0xaab5c4);
        }
        y += 27;
    }
}

- (void)dismissContextMenu
{
    if (!contextMenuItems) return;
    [contextMenuItems release];
    contextMenuItems = nil;
    contextMenuRect = NSZeroRect;
    contextMenuHoverIndex = -1;
    [[self window] setAcceptsMouseMovedEvents:savedAcceptsMouseMoved];
    [self setNeedsDisplay:YES];
}

- (NSInteger)contextMenuIndexAtPoint:(NSPoint)p
{
    if (![contextMenuItems count] || !NSPointInRect(p, contextMenuRect)) return -1;
    CGFloat y = NSMinY(contextMenuRect) + 6;
    for (NSUInteger i = 0; i < [contextMenuItems count]; i++) {
        NSDictionary *entry = [contextMenuItems objectAtIndex:i];
        CGFloat rowH = [[entry objectForKey:@"separator"] boolValue] ? 9.0 : 27.0;
        if (p.y >= y && p.y < y + rowH) {
            return [[entry objectForKey:@"separator"] boolValue] ? -1 : (NSInteger)i;
        }
        y += rowH;
    }
    return -1;
}

- (void)invokeContextMenuIndex:(NSInteger)idx
{
    if (idx < 0 || idx >= (NSInteger)[contextMenuItems count]) {
        [self dismissContextMenu];
        return;
    }
    NSDictionary *entry = [[[contextMenuItems objectAtIndex:(NSUInteger)idx] retain] autorelease];
    if (![[entry objectForKey:@"enabled"] boolValue]) return;
    NSString *actName = [entry objectForKey:@"action"];
    [self dismissContextMenu];
    if ([actName length]) {
        SEL sel = NSSelectorFromString(actName);
        if (sel && [self respondsToSelector:sel]) {
            [self performSelector:sel withObject:self];
        }
    }
}

- (void)presentContextMenu:(NSArray *)entries atPoint:(NSPoint)p
{
    [self dismissContextMenu];
    if (![entries count]) return;
    CGFloat w = 252.0;
    CGFloat h = 12.0;
    for (NSDictionary *entry in entries) {
        h += [[entry objectForKey:@"separator"] boolValue] ? 9.0 : 27.0;
    }
    NSRect bounds = [self bounds];
    CGFloat mx = p.x;
    CGFloat my = p.y;
    if (mx + w > NSWidth(bounds) - 8) mx = MAX(8, p.x - w);
    if (my + h > NSHeight(bounds) - 8) my = MAX(Toolbar + 4, NSHeight(bounds) - h - 8);

    contextMenuItems = [entries copy];
    contextMenuRect = NSMakeRect(floor(mx), floor(my), w, h);
    contextMenuHoverIndex = -1;
    savedAcceptsMouseMoved = [[self window] acceptsMouseMovedEvents];
    [[self window] setAcceptsMouseMovedEvents:YES];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesContextMenu: open %lu items", (unsigned long)[contextMenuItems count]);
    }
    [self setNeedsDisplay:YES];
}

- (void)mouseMoved:(NSEvent *)event
{
    if (![contextMenuItems count]) {
        [super mouseMoved:event];
        return;
    }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = [self contextMenuIndexAtPoint:p];
    if (idx != contextMenuHoverIndex) {
        contextMenuHoverIndex = idx;
        [self setNeedsDisplay:YES];
    }
}

// --- Header Hit Testing & Mouse Handling ---

- (BOOL)ownsHeaderPoint:(NSPoint)p
{
    if (p.y < 12 || p.y > 51) return NO;
    CGFloat w = NSWidth([self bounds]);
    if ((p.x >= Rail && p.x < Rail + 113) || p.x >= w - 371) return YES;
    if (pathEditing) {
        return NSPointInRect(p, [self pathBarRectForWidth:w]);
    }
    if (NSPointInRect(p, [self titleHitRectForWidth:w])) return YES;
    if (titleHovered && NSPointInRect(p, [self titleCopyButtonRectForWidth:w])) return YES;
    if ([[searchField stringValue] length] > 0 && NSPointInRect(p, [self searchScopeRect])) return YES;
    return NO;
}

- (void)armDragForPath:(NSString *)path atPoint:(NSPoint)p
{
    [path retain];
    [dragCandidatePath release];
    dragCandidatePath = path;
    dragStart = p;
    dragArmed = (path != nil);
}

- (void)handleColumnMouseDown:(NSEvent *)event atPoint:(NSPoint)p
{
    FilesTab *tab = [self activeTab];
    CGFloat top = [self contentTop];
    CGFloat colW = [self columnWidth];
    CGFloat scrollX = tab ? tab->columnScrollX : 0;
    NSArray *colPaths = [self columnPaths];

    NSInteger colIdx = (NSInteger)floor((p.x - Rail + scrollX) / colW);
    if (colIdx < 0 || colIdx >= (NSInteger)[colPaths count]) return;
    NSString *dirPath = [colPaths objectAtIndex:(NSUInteger)colIdx];
    if (p.y < top + 29) {
        [self navigate:dirPath record:YES];
        return;
    }

    NSArray *colNodes = [self nodesForColumnPath:dirPath atIndex:(NSUInteger)colIdx];
    CGFloat colOff = [self columnOffsetForPath:dirPath];
    CGFloat rowYStart = top + 32;
    NSInteger rowIdx = (NSInteger)floor((p.y - rowYStart + colOff) / 34.0);
    if (rowIdx < 0 || rowIdx >= (NSInteger)[colNodes count]) {
        if (![dirPath isEqual:[[self currentPath] stringByResolvingSymlinksInPath]]) {
            [self navigate:dirPath record:YES];
        } else {
            [self select:nil];
        }
        return;
    }

    FSNode *node = [[[colNodes objectAtIndex:(NSUInteger)rowIdx] retain] autorelease];
    NSString *nodePath = [[[node path] copy] autorelease];
    NSUInteger mods = [event modifierFlags];
    BOOL toggleMod = (mods & (NSCommandKeyMask | NSControlKeyMask)) != 0;
    BOOL extendMod = (mods & NSShiftKeyMask) != 0;
    BOOL inCurrentDir = [dirPath isEqual:[[self currentPath] stringByResolvingSymlinksInPath]];

    if (inCurrentDir && (toggleMod || extendMod)) {
        NSUInteger idx = [items indexOfObject:node];
        if (idx != NSNotFound) {
            [self selectNodeAtIndex:idx extend:extendMod toggle:toggleMod];
            return;
        }
    }

    if ([node isDirectory]) {
        if (toggleMod) {
            [self openNewTabAtPath:nodePath];
            return;
        }
        [self navigate:nodePath record:YES];
        [self armDragForPath:nodePath atPoint:p];
        return;
    }

    if (!inCurrentDir) {
        [self navigate:dirPath record:YES];
        for (FSNode *item in items) {
            if ([[item path] isEqual:nodePath]) { node = item; break; }
        }
    }
    [self select:node];
    if ([event clickCount] > 1) [self openSelected:self];
    else [self armDragForPath:nodePath atPoint:p];
}

- (void)mouseDown:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    CGFloat top = [self contentTop];
    FilesTab *tab = [self activeTab];
    dragArmed = NO;
    [dragCandidatePath release]; dragCandidatePath = nil;

    if ([contextMenuItems count] > 0) {
        NSInteger idx = [self contextMenuIndexAtPoint:p];
        if (idx >= 0) [self invokeContextMenuIndex:idx];
        else [self dismissContextMenu];
        return;
    }

    if (pathEditing && p.y < Toolbar && NSPointInRect(p, [self pathBarRectForWidth:w])) {
        if (NSPointInRect(p, [self pathBarCopyRectForWidth:w])) {
            NSString *val = [[pathField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            [self copyPathString:([val length] ? val : [self currentPath]) label:@"Copied path"];
            return;
        }
        [[self window] makeFirstResponder:pathField];
        return;
    }

    if (pathEditing) [self endPathEditAndFocusSelf:NO];
    if (renamingPath) [self endRenameAndFocusSelf:NO];
    [[self window] makeFirstResponder:self];

    // 1. Sidebar clicks
    if (p.x < Rail) {
        BOOL newTabMod = ([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask)) != 0;
        NSArray *names = favorites();
        for (NSUInteger i = 0; i < [names count]; i++) {
            CGFloat y = favoriteY(i);
            if (p.y >= y && p.y < y + 31) {
                NSString *target = favoritePath([names objectAtIndex:i]);
                if (newTabMod) [self openNewTabAtPath:target];
                else [self navigate:target record:YES];
                return;
            }
        }
        for (NSUInteger k = 0; k < [pinnedFavorites count]; k++) {
            CGFloat y = pinnedItemY(k);
            if (p.y >= y && p.y < y + 31) {
                NSString *target = [pinnedFavorites objectAtIndex:k];
                if (p.x >= Rail - 36) {
                    [self unpinFolderPath:target];
                } else if (newTabMod) {
                    [self openNewTabAtPath:target];
                } else {
                    [self navigate:target record:YES];
                }
                return;
            }
        }
        return;
    }

    // 2. Toolbar clicks
    if (p.y < Toolbar && p.y >= 12 && p.y <= 51) {
        if (p.x < Rail + 47) { [self step:-1]; return; }
        if (p.x < Rail + 79) { [self step:1]; return; }
        if (p.x < Rail + 113) { [self goUp:self]; return; }
        if (titleHovered && NSPointInRect(p, [self titleCopyButtonRectForWidth:w])) {
            [self copyPathString:[self currentPath] label:@"Copied folder path"];
            return;
        }
        if (NSPointInRect(p, [self titleHitRectForWidth:w])) {
            [self beginPathEdit:self];
            return;
        }
        if ([[searchField stringValue] length] > 0 && NSPointInRect(p, [self searchScopeRect])) {
            NSRect sr = [self searchScopeRect];
            if (tab) {
                tab->searchRecursive = (p.x >= NSMinX(sr) + NSWidth(sr) / 2.0);
                tab->scrollOffset = 0;
            }
            [self refresh];
            return;
        }
        if (p.x >= w - 371 && p.x < w - 342) { [self newTab:self]; return; }
        if (p.x >= w - 337 && p.x < w - 308) { [self toggleInspector:self]; return; }
        if (p.x >= w - 301 && p.x < w - 212) {
            FilesViewMode nextMode = ViewList;
            if (p.x < w - 271) nextMode = ViewColumns;
            else if (p.x >= w - 241) nextMode = ViewGrid;
            [self switchViewMode:nextMode];
            return;
        }
        if (p.x >= w - 40 && p.x <= w - 16 && [[searchField stringValue] length] > 0) {
            [self clearSearch:self];
            return;
        }
        if (p.x >= w - 198) {
            [[self window] makeFirstResponder:searchField];
            return;
        }
        return;
    }

    // 3. Tab bar clicks
    if ([self tabBarHeight] > 0 && p.y >= Toolbar && p.y < top) {
        if (NSPointInRect(p, [self tabPlusRectForWidth:w])) {
            [self openNewTabAtPath:[self currentPath]];
            return;
        }
        for (NSUInteger i = 0; i < [tabs count]; i++) {
            NSRect r = [self tabRectAtIndex:i width:w];
            if (NSPointInRect(p, r)) {
                if ([tabs count] > 1 && p.x >= NSMaxX(r) - 26) {
                    [self closeTabAtIndex:i];
                } else {
                    [self selectTabAtIndex:i];
                }
                return;
            }
        }
        return;
    }

    // 4. Footer breadcrumb clicks
    if (p.y >= h - Footer) {
        if (p.x >= Rail + 12 && p.x < Rail + 38) {
            [self navigate:documentsRoot() record:YES];
            return;
        }
        NSArray *segs = [self breadcrumbSegmentsForWidth:w height:h];
        for (NSDictionary *seg in segs) {
            if ([[seg objectForKey:@"ellipsis"] boolValue]) continue;
            NSRect r = [[seg objectForKey:@"rect"] rectValue];
            if (NSPointInRect(p, r)) {
                NSString *target = [seg objectForKey:@"path"];
                if ([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask)) [self openNewTabAtPath:target];
                else [self navigate:target record:YES];
                return;
            }
        }
        return;
    }

    // 5. Inspector clicks
    if ([self inspectorWidth] && p.x >= w - Preview) {
        if ([selectedPaths count] <= 1) {
            NSRect qlRect = [self inspectorQuickLookRect:w height:h];
            if (NSPointInRect(p, qlRect)) {
                [self toggleQuickLook:self];
                return;
            }
            NSString *pinTarget = [self pinnableFolderPath];
            if (pinTarget && NSPointInRect(p, [self inspectorSecondaryActionRect:w height:h])) {
                [self togglePinFavorite:self];
                return;
            }
            if ([event clickCount] > 1) [self openSelected:self];
        }
        return;
    }

    // 6. Main content area clicks
    FilesViewMode vm = tab ? tab->viewMode : ViewList;
    if (vm == ViewColumns) {
        [self handleColumnMouseDown:event atPoint:p];
        return;
    }

    // List header click -> sort
    if (vm == ViewList && p.y >= top && p.y < top + 34) {
        CGFloat bw = [self bodyWidth];
        CGFloat kindX = Rail + bw * .53, dateX = Rail + bw * .77;
        FilesSortKey clickedKey = SortByName;
        if (p.x >= dateX) clickedKey = SortByDate;
        else if (p.x >= kindX) clickedKey = SortByKind;
        [self applySortKey:clickedKey toggleIfSame:YES];
        return;
    }

    if (p.y >= top + (vm == ViewGrid ? 1 : 34) && p.y < h - Footer) {
        NSUInteger mods = [event modifierFlags];
        BOOL toggleMod = (mods & (NSCommandKeyMask | NSControlKeyMask)) != 0;
        BOOL extendMod = (mods & NSShiftKeyMask) != 0;
        for (NSUInteger i = 0; i < [items count]; i++) {
            if (NSPointInRect(p, [self itemRect:i])) {
                FSNode *node = [[[items objectAtIndex:i] retain] autorelease];
                NSString *nodePath = [[[node path] copy] autorelease];
                if (toggleMod || extendMod) {
                    [self selectNodeAtIndex:i extend:extendMod toggle:toggleMod];
                    return;
                }
                if ([event clickCount] > 1) {
                    [self select:node];
                    [self openSelected:self];
                    return;
                }
                // Keep multi-selection intact if beginning a drag on an already-selected item.
                if (![self isNodeSelected:node] || [selectedPaths count] <= 1) {
                    [self select:node];
                }
                [self armDragForPath:nodePath atPoint:p];
                return;
            }
        }
        [self select:nil];
    }
}

- (void)addContextItemTo:(NSMutableArray *)list title:(NSString *)title shortcut:(NSString *)shortcut
                  action:(SEL)action enabled:(BOOL)enabled checked:(BOOL)checked destructive:(BOOL)destructive
{
    [list addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        title ?: @"", @"title",
        shortcut ?: @"", @"shortcut",
        action ? NSStringFromSelector(action) : @"", @"action",
        [NSNumber numberWithBool:enabled], @"enabled",
        [NSNumber numberWithBool:checked], @"checked",
        [NSNumber numberWithBool:destructive], @"destructive",
        nil]];
}

- (void)addContextSeparatorTo:(NSMutableArray *)list
{
    [list addObject:[NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"separator"]];
}

- (void)rightMouseDown:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    CGFloat top = [self contentTop];
    FilesTab *tab = [self activeTab];
    FilesViewMode vm = tab ? tab->viewMode : ViewList;

    [self dismissContextMenu];
    if (pathEditing) [self endPathEditAndFocusSelf:NO];
    if (renamingPath) [self endRenameAndFocusSelf:NO];
    [[self window] makeFirstResponder:self];

    [contextTargetPath release];
    contextTargetPath = nil;

    NSMutableArray *entries = [NSMutableArray array];

    // Footer breadcrumb context menu
    if (p.y >= h - Footer && p.x >= Rail) {
        NSString *segPath = nil;
        for (NSDictionary *seg in [self breadcrumbSegmentsForWidth:w height:h]) {
            if ([[seg objectForKey:@"ellipsis"] boolValue]) continue;
            if (NSPointInRect(p, [[seg objectForKey:@"rect"] rectValue])) {
                segPath = [seg objectForKey:@"path"];
                break;
            }
        }
        NSString *target = segPath ?: [self currentPath];
        contextTargetPath = [target copy];
        if (segPath) [self addContextItemTo:entries title:@"Open in New Tab" shortcut:@"" action:@selector(openContextPathInNewTab:) enabled:YES checked:NO destructive:NO];
        [self addContextItemTo:entries title:@"Copy Path" shortcut:@"Ctrl+Shift+C" action:@selector(copyContextPath:) enabled:YES checked:NO destructive:NO];
        [self addContextItemTo:entries title:@"Edit Path…" shortcut:@"Ctrl+L" action:@selector(beginPathEdit:) enabled:YES checked:NO destructive:NO];
        [self presentContextMenu:entries atPoint:p];
        return;
    }

    // Toolbar title context menu
    if (p.y < Toolbar && p.x >= Rail + 113 && p.x < w - 371) {
        contextTargetPath = [[self currentPath] copy];
        [self addContextItemTo:entries title:@"Edit Path…" shortcut:@"Ctrl+L" action:@selector(beginPathEdit:) enabled:YES checked:NO destructive:NO];
        [self addContextItemTo:entries title:@"Copy Folder Path" shortcut:@"Ctrl+Shift+C" action:@selector(copyContextPath:) enabled:YES checked:NO destructive:NO];
        [self presentContextMenu:entries atPoint:p];
        return;
    }

    // Main content area hit test
    if (p.x < Rail || p.x >= w - [self inspectorWidth] || p.y < top || p.y >= h - Footer) return;

    FSNode *hitNode = nil;
    if (vm == ViewColumns) {
        CGFloat colW = [self columnWidth];
        CGFloat scrollX = tab ? tab->columnScrollX : 0;
        NSArray *colPaths = [self columnPaths];
        NSInteger colIdx = (NSInteger)floor((p.x - Rail + scrollX) / colW);
        if (colIdx >= 0 && colIdx < (NSInteger)[colPaths count]) {
            NSString *colDir = [colPaths objectAtIndex:(NSUInteger)colIdx];
            if (p.y >= top + 32) {
                NSArray *colNodes = [self nodesForColumnPath:colDir atIndex:(NSUInteger)colIdx];
                CGFloat colOff = [self columnOffsetForPath:colDir];
                NSInteger rowIdx = (NSInteger)floor((p.y - (top + 32) + colOff) / 34.0);
                if (rowIdx >= 0 && rowIdx < (NSInteger)[colNodes count]) {
                    hitNode = [colNodes objectAtIndex:(NSUInteger)rowIdx];
                    if (![colDir isEqual:[[self currentPath] stringByResolvingSymlinksInPath]]) {
                        [self navigate:colDir record:YES];
                        NSString *hp = [[hitNode path] stringByResolvingSymlinksInPath];
                        for (FSNode *n in items) {
                            if ([[[n path] stringByResolvingSymlinksInPath] isEqual:hp]) { hitNode = n; break; }
                        }
                    }
                }
            }
        }
    } else if (p.y >= top + (vm == ViewGrid ? 1 : 34)) {
        for (NSUInteger i = 0; i < [items count]; i++) {
            if (NSPointInRect(p, [self itemRect:i])) {
                hitNode = [items objectAtIndex:i];
                break;
            }
        }
    }

    BOOL canPaste = [self hasClipboardFiles];
    BOOL inTrash = isTrashDirectory([self currentPath]);

    if (hitNode) {
        if (![self isNodeSelected:hitNode]) {
            [self select:hitNode];
        }
        NSArray *sel = [self selectedNodes];
        NSUInteger selCount = [sel count];
        BOOL single = (selCount == 1);
        FSNode *lead = single ? [sel objectAtIndex:0] : nil;
        BOOL singleDir = lead && [lead isDirectory];
        BOOL anyModifiable = NO;
        for (FSNode *n in sel) {
            if (![n isLink] && !isProtectedItemPath([n path])) { anyModifiable = YES; break; }
        }
        BOOL canRename = single && !inTrash && lead && ![lead isLink] && !isProtectedItemPath([lead path]) &&
            [[NSFileManager defaultManager] isWritableFileAtPath:[[lead path] stringByDeletingLastPathComponent]];

        if (single) {
            [self addContextItemTo:entries title:@"Open" shortcut:@"Enter" action:@selector(openSelected:) enabled:YES checked:NO destructive:NO];
            if (singleDir) {
                contextTargetPath = [[lead path] copy];
                [self addContextItemTo:entries title:@"Open in New Tab" shortcut:@"" action:@selector(openContextPathInNewTab:) enabled:YES checked:NO destructive:NO];
            }
            [self addContextItemTo:entries title:@"Quick Look" shortcut:@"Space" action:@selector(toggleQuickLook:) enabled:YES checked:NO destructive:NO];
            [self addContextSeparatorTo:entries];
        }

        [self addContextItemTo:entries title:@"Cut" shortcut:@"Ctrl+X" action:@selector(cut:) enabled:anyModifiable checked:NO destructive:NO];
        [self addContextItemTo:entries title:@"Copy" shortcut:@"Ctrl+C" action:@selector(copy:) enabled:(selCount > 0) checked:NO destructive:NO];
        if (singleDir && canPaste) {
            if (!contextTargetPath) contextTargetPath = [[lead path] copy];
            [self addContextItemTo:entries title:@"Paste Into Folder" shortcut:@"" action:@selector(pasteIntoContextDir:) enabled:YES checked:NO destructive:NO];
        }
        if (!inTrash) {
            [self addContextItemTo:entries title:@"Duplicate" shortcut:@"Ctrl+Shift+D" action:@selector(duplicateSelected:) enabled:anyModifiable checked:NO destructive:NO];
        }
        [self addContextItemTo:entries title:(selCount > 1 ? @"Copy Paths" : @"Copy Path") shortcut:@"Ctrl+Shift+C" action:@selector(copyPath:) enabled:(selCount > 0) checked:NO destructive:NO];

        if (single) {
            [self addContextSeparatorTo:entries];
            [self addContextItemTo:entries title:@"Rename…" shortcut:@"F2" action:@selector(beginRenameSelected:) enabled:canRename checked:NO destructive:NO];
            NSString *pinP = [self pinnableFolderPath];
            if (pinP && singleDir && !inTrash) {
                BOOL pinned = [pinnedFavorites containsObject:pinP];
                [self addContextItemTo:entries title:(pinned ? @"Unpin from Favorites" : @"Pin to Favorites")
                              shortcut:@"Ctrl+D" action:@selector(togglePinFavorite:) enabled:YES checked:NO destructive:NO];
            }
        }

        [self addContextSeparatorTo:entries];
        if (inTrash) {
            [self addContextItemTo:entries title:@"Restore from Trash" shortcut:@"" action:@selector(restoreSelectedFromTrash:) enabled:anyModifiable checked:NO destructive:NO];
        } else {
            [self addContextItemTo:entries title:@"Move to Trash" shortcut:@"Del" action:@selector(trashSelected:) enabled:anyModifiable checked:NO destructive:NO];
        }
        [self addContextItemTo:entries title:@"Delete Permanently…" shortcut:@"Shift+Del" action:@selector(deleteSelectedPermanently:) enabled:anyModifiable checked:NO destructive:YES];
    } else {
        [self select:nil];
        BOOL writableDir = [[NSFileManager defaultManager] isWritableFileAtPath:[self currentPath]];
        if (!inTrash) {
            [self addContextItemTo:entries title:@"New Folder" shortcut:@"Ctrl+Shift+N" action:@selector(createNewFolder:) enabled:writableDir checked:NO destructive:NO];
            [self addContextItemTo:entries title:@"Paste" shortcut:@"Ctrl+V" action:@selector(paste:) enabled:(canPaste && writableDir) checked:NO destructive:NO];
        } else {
            [self addContextItemTo:entries title:@"Empty Trash…" shortcut:@"" action:@selector(emptyTrash:) enabled:([items count] > 0) checked:NO destructive:YES];
        }
        [self addContextSeparatorTo:entries];
        [self addContextItemTo:entries title:@"Select All" shortcut:@"Ctrl+A" action:@selector(selectAll:) enabled:([items count] > 0) checked:NO destructive:NO];
        contextTargetPath = [[self currentPath] copy];
        [self addContextItemTo:entries title:@"Copy Folder Path" shortcut:@"Ctrl+Shift+C" action:@selector(copyContextPath:) enabled:YES checked:NO destructive:NO];
        [self addContextItemTo:entries title:@"Edit Path…" shortcut:@"Ctrl+L" action:@selector(beginPathEdit:) enabled:YES checked:NO destructive:NO];
        [self addContextSeparatorTo:entries];
        [self addContextItemTo:entries title:@"Show Hidden Files" shortcut:@"Ctrl+H" action:@selector(toggleHiddenFiles:) enabled:YES checked:showHidden destructive:NO];
    }

    [self presentContextMenu:entries atPoint:p];
}

- (void)otherMouseDown:(NSEvent *)event
{
    // Middle-click: close tab or open folder/sidebar/breadcrumb in new tab
    if ([event buttonNumber] != 2) { [super otherMouseDown:event]; return; }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    CGFloat top = [self contentTop];

    if ([self tabBarHeight] > 0 && p.y >= Toolbar && p.y < top && p.x >= Rail) {
        for (NSUInteger i = 0; i < [tabs count]; i++) {
            if (NSPointInRect(p, [self tabRectAtIndex:i width:w])) {
                [self closeTabAtIndex:i];
                return;
            }
        }
    }
    if (p.x < Rail) {
        NSArray *names = favorites();
        for (NSUInteger i = 0; i < [names count]; i++) {
            CGFloat y = favoriteY(i);
            if (p.y >= y && p.y < y + 31) { [self openNewTabAtPath:favoritePath([names objectAtIndex:i])]; return; }
        }
        for (NSUInteger k = 0; k < [pinnedFavorites count]; k++) {
            CGFloat y = pinnedItemY(k);
            if (p.y >= y && p.y < y + 31) { [self openNewTabAtPath:[pinnedFavorites objectAtIndex:k]]; return; }
        }
    }
    if (p.y >= h - Footer && p.x >= Rail) {
        for (NSDictionary *seg in [self breadcrumbSegmentsForWidth:w height:h]) {
            if (![[seg objectForKey:@"ellipsis"] boolValue] && NSPointInRect(p, [[seg objectForKey:@"rect"] rectValue])) {
                [self openNewTabAtPath:[seg objectForKey:@"path"]];
                return;
            }
        }
    }
    FilesTab *tab = [self activeTab];
    if (tab && tab->viewMode != ViewColumns && p.x >= Rail && p.x < w - [self inspectorWidth] &&
        p.y >= top && p.y < h - Footer) {
        for (NSUInteger i = 0; i < [items count]; i++) {
            if (NSPointInRect(p, [self itemRect:i])) {
                FSNode *node = [items objectAtIndex:i];
                if ([node isDirectory]) [self openNewTabAtPath:[node path]];
                return;
            }
        }
    }
}

// --- Drag Source & Destination ---

- (NSDragOperation)draggingSourceOperationMaskForLocal:(BOOL)local
{
    return NSDragOperationCopy;
}

- (void)mouseDragged:(NSEvent *)event
{
    if (!dragArmed || !dragCandidatePath) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (hypot(p.x - dragStart.x, p.y - dragStart.y) < 5) return;
    dragArmed = NO;

    NSString *candReal = [dragCandidatePath stringByResolvingSymlinksInPath];
    NSMutableArray *dragList = [NSMutableArray array];
    if ([selectedPaths containsObject:candReal] && [selectedPaths count] > 1) {
        for (FSNode *n in [self selectedNodes]) {
            [dragList addObject:[[n path] stringByResolvingSymlinksInPath]];
        }
    } else {
        [dragList addObject:candReal];
    }
    [activeDragPaths release];
    activeDragPaths = [dragList copy];

    NSPasteboard *board = [NSPasteboard pasteboardWithName:NSDragPboard];
    [board declareTypes:[NSArray arrayWithObject:NSFilenamesPboardType] owner:nil];
    [board setPropertyList:dragList forType:NSFilenamesPboardType];
    [self dragImage:[NSImage imageNamed:NSImageNameMultipleDocuments] at:p offset:NSZeroSize
              event:event pasteboard:board source:self slideBack:YES];
}

- (void)draggedImage:(NSImage *)img endedAt:(NSPoint)point operation:(NSDragOperation)op
{
    [activeDragPaths release];
    activeDragPaths = nil;
    dropTargetKind = DropTargetNone;
    [dropTargetPath release]; dropTargetPath = nil;
    dropTargetRect = NSZeroRect;
    [self setNeedsDisplay:YES];
}

- (NSArray *)pathsFromDragInfo:(id<NSDraggingInfo>)info
{
    NSPasteboard *pb = [info draggingPasteboard];
    NSArray *paths = [pb propertyListForType:NSFilenamesPboardType];
    if ([paths isKindOfClass:[NSArray class]] && [paths count]) return paths;
    if ([activeDragPaths count]) return activeDragPaths;
    return nil;
}

- (BOOL)canDropPaths:(NSArray *)paths intoDirectory:(NSString *)destDir
{
    if (![paths count] || ![destDir length]) return NO;
    NSString *realDest = [destDir stringByResolvingSymlinksInPath];
    if (!isInsideRoot(realDest)) return NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:realDest isDirectory:&isDir] || !isDir || ![fm isWritableFileAtPath:realDest]) return NO;

    for (id obj in paths) {
        if (![obj isKindOfClass:[NSString class]]) continue;
        NSString *src = [(NSString *)obj stringByResolvingSymlinksInPath];
        if (![fm fileExistsAtPath:src]) continue;
        NSString *srcParent = [[src stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath];
        // Dropping into the exact same parent directory is a no-op (also avoids stealing cross-app drags!).
        if ([srcParent isEqual:realDest]) continue;
        // Never drop a folder onto itself or inside its own subtree.
        if (isDescendantOrSame(realDest, src)) continue;
        return YES;
    }
    return NO;
}

- (BOOL)canPinPaths:(NSArray *)paths
{
    NSFileManager *fm = [NSFileManager defaultManager];
    for (id obj in paths) {
        if (![obj isKindOfClass:[NSString class]]) continue;
        NSString *real = [(NSString *)obj stringByResolvingSymlinksInPath];
        BOOL isDir = NO;
        if (isStrictlyInsideRoot(real) && !isBuiltInFavoritePath(real) &&
            ![pinnedFavorites containsObject:real] &&
            [fm fileExistsAtPath:real isDirectory:&isDir] && isDir) {
            return YES;
        }
    }
    return NO;
}

- (void)resolveDropAtPoint:(NSPoint)p paths:(NSArray *)paths
{
    dropTargetKind = DropTargetNone;
    [dropTargetPath release]; dropTargetPath = nil;
    dropTargetRect = NSZeroRect;

    if (![paths count]) return;
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    CGFloat top = [self contentTop];

    // 1. Sidebar targets
    if (p.x < Rail) {
        NSArray *names = favorites();
        for (NSUInteger i = 0; i < [names count]; i++) {
            CGFloat y = favoriteY(i);
            if (p.y >= y && p.y < y + 31) {
                NSString *dest = [favoritePath([names objectAtIndex:i]) stringByResolvingSymlinksInPath];
                if ([self canDropPaths:paths intoDirectory:dest]) {
                    dropTargetKind = DropTargetFolder;
                    dropTargetPath = [dest copy];
                    dropTargetRect = NSMakeRect(11, y, Rail - 23, 31);
                }
                return;
            }
        }
        for (NSUInteger k = 0; k < [pinnedFavorites count]; k++) {
            CGFloat y = pinnedItemY(k);
            if (p.y >= y && p.y < y + 31) {
                NSString *dest = [pinnedFavorites objectAtIndex:k];
                if ([self canDropPaths:paths intoDirectory:dest]) {
                    dropTargetKind = DropTargetFolder;
                    dropTargetPath = [dest copy];
                    dropTargetRect = NSMakeRect(11, y, Rail - 23, 31);
                }
                return;
            }
        }
        if (p.y >= pinnedSectionY() - 8 && [self canPinPaths:paths]) {
            dropTargetKind = DropTargetPinFavorite;
            dropTargetRect = NSMakeRect(11, pinnedItemY([pinnedFavorites count]), Rail - 23, 32);
        }
        return;
    }

    // 2. Tab bar targets
    if ([self tabBarHeight] > 0 && p.y >= Toolbar && p.y < top) {
        for (NSUInteger i = 0; i < [tabs count]; i++) {
            NSRect r = [self tabRectAtIndex:i width:w];
            if (NSPointInRect(p, r)) {
                FilesTab *t = [tabs objectAtIndex:i];
                NSString *dest = [t->currentPath stringByResolvingSymlinksInPath];
                if ([self canDropPaths:paths intoDirectory:dest]) {
                    dropTargetKind = DropTargetFolder;
                    dropTargetPath = [dest copy];
                    dropTargetRect = r;
                }
                return;
            }
        }
        return;
    }

    // 3. Footer breadcrumb targets
    if (p.y >= h - Footer) {
        if (p.x >= Rail + 12 && p.x < Rail + 38) {
            NSString *dest = driveRoot([self currentPath]) ?: navigationRoot();
            if ([self canDropPaths:paths intoDirectory:dest]) {
                dropTargetKind = DropTargetFolder;
                dropTargetPath = [dest copy];
                dropTargetRect = NSMakeRect(Rail + 13, h - Footer + 4, 24, Footer - 8);
            }
            return;
        }
        for (NSDictionary *seg in [self breadcrumbSegmentsForWidth:w height:h]) {
            if ([[seg objectForKey:@"ellipsis"] boolValue]) continue;
            NSRect r = [[seg objectForKey:@"rect"] rectValue];
            if (NSPointInRect(p, r)) {
                NSString *dest = [[seg objectForKey:@"path"] stringByResolvingSymlinksInPath];
                if ([self canDropPaths:paths intoDirectory:dest]) {
                    dropTargetKind = DropTargetFolder;
                    dropTargetPath = [dest copy];
                    dropTargetRect = r;
                }
                return;
            }
        }
        return;
    }

    // 4. Content area targets
    if (p.y >= top && p.y < h - Footer && p.x < w - [self inspectorWidth]) {
        FilesTab *tab = [self activeTab];
        FilesViewMode vm = tab ? tab->viewMode : ViewList;
        if (vm == ViewColumns) {
            CGFloat colW = [self columnWidth];
            CGFloat scrollX = tab ? tab->columnScrollX : 0;
            NSArray *colPaths = [self columnPaths];
            NSInteger colIdx = (NSInteger)floor((p.x - Rail + scrollX) / colW);
            if (colIdx >= 0 && colIdx < (NSInteger)[colPaths count]) {
                NSString *colDir = [colPaths objectAtIndex:(NSUInteger)colIdx];
                CGFloat colX = Rail + colIdx * colW - scrollX;
                CGFloat colOff = [self columnOffsetForPath:colDir];
                NSArray *colNodes = [self nodesForColumnPath:colDir atIndex:(NSUInteger)colIdx];
                NSInteger rowIdx = (NSInteger)floor((p.y - (top + 32) + colOff) / 34.0);
                if (rowIdx >= 0 && rowIdx < (NSInteger)[colNodes count]) {
                    FSNode *node = [colNodes objectAtIndex:(NSUInteger)rowIdx];
                    if ([node isDirectory]) {
                        NSString *dest = [[node path] stringByResolvingSymlinksInPath];
                        if ([self canDropPaths:paths intoDirectory:dest]) {
                            dropTargetKind = DropTargetFolder;
                            dropTargetPath = [dest copy];
                            dropTargetRect = NSMakeRect(colX + 6, top + 32 + rowIdx * 34 - colOff, colW - 13, 31);
                            return;
                        }
                    }
                }
                if ([self canDropPaths:paths intoDirectory:colDir]) {
                    dropTargetKind = DropTargetFolder;
                    dropTargetPath = [colDir copy];
                    dropTargetRect = NSMakeRect(colX + 2, top + 30, colW - 4, h - top - Footer - 32);
                }
            }
            return;
        }

        // List / Grid view
        CGFloat itemTop = top + (vm == ViewGrid ? 1 : 34);
        if (p.y >= itemTop) {
            for (NSUInteger i = 0; i < [items count]; i++) {
                NSRect r = [self itemRect:i];
                if (NSPointInRect(p, r)) {
                    FSNode *node = [items objectAtIndex:i];
                    if ([node isDirectory]) {
                        NSString *dest = [[node path] stringByResolvingSymlinksInPath];
                        if ([self canDropPaths:paths intoDirectory:dest]) {
                            dropTargetKind = DropTargetFolder;
                            dropTargetPath = [dest copy];
                            dropTargetRect = r;
                            return;
                        }
                    }
                    break;
                }
            }
        }
        NSString *curDir = [[self currentPath] stringByResolvingSymlinksInPath];
        if ([self canDropPaths:paths intoDirectory:curDir]) {
            dropTargetKind = DropTargetFolder;
            dropTargetPath = [curDir copy];
            dropTargetRect = NSInsetRect(NSMakeRect(Rail, itemTop, [self bodyWidth], h - itemTop - Footer), 6, 6);
        }
    }
}

- (NSDragOperation)updateDropForInfo:(id<NSDraggingInfo>)sender
{
    NSPoint p = [self convertPoint:[sender draggingLocation] fromView:nil];
    NSArray *paths = [self pathsFromDragInfo:sender];
    [self resolveDropAtPoint:p paths:paths];
    [self setNeedsDisplay:YES];
    return (dropTargetKind != DropTargetNone) ? NSDragOperationCopy : NSDragOperationNone;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender
{
    return [self updateDropForInfo:sender];
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender
{
    return [self updateDropForInfo:sender];
}

- (void)draggingExited:(id<NSDraggingInfo>)sender
{
    dropTargetKind = DropTargetNone;
    [dropTargetPath release]; dropTargetPath = nil;
    dropTargetRect = NSZeroRect;
    [self setNeedsDisplay:YES];
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender
{
    NSPoint p = [self convertPoint:[sender draggingLocation] fromView:nil];
    NSArray *paths = [self pathsFromDragInfo:sender];
    [self resolveDropAtPoint:p paths:paths];

    FilesDropTargetKind kindTarget = dropTargetKind;
    NSString *destDir = [[dropTargetPath retain] autorelease];
    dropTargetKind = DropTargetNone;
    [dropTargetPath release]; dropTargetPath = nil;
    dropTargetRect = NSZeroRect;

    if (kindTarget == DropTargetNone || ![paths count]) {
        [self setNeedsDisplay:YES];
        return NO;
    }

    if (kindTarget == DropTargetPinFavorite) {
        BOOL pinnedAny = NO;
        for (id obj in paths) {
            if ([obj isKindOfClass:[NSString class]] && [self pinFolderPath:(NSString *)obj]) {
                pinnedAny = YES;
            }
        }
        [self setNeedsDisplay:YES];
        return pinnedAny;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSUInteger mods = [[NSApp currentEvent] modifierFlags];
    BOOL forceCopy = (mods & (NSAlternateKeyMask | NSControlKeyMask)) != 0;
    NSUInteger movedCount = 0, copiedCount = 0;
    NSString *lastName = nil;

    for (id obj in paths) {
        if (![obj isKindOfClass:[NSString class]]) continue;
        NSString *src = [(NSString *)obj stringByResolvingSymlinksInPath];
        if (![fm fileExistsAtPath:src]) continue;
        NSString *srcParent = [[src stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath];
        if ([srcParent isEqual:destDir] || isDescendantOrSame(destDir, src)) continue;

        NSString *targetPath = uniqueDestinationPath(destDir, displayPathName(src));
        BOOL isInternal = installedSession() ? [activeDragPaths containsObject:src] : isStrictlyInsideRoot(src);
        NSError *err = nil;
        BOOL ok = NO;
        if (isInternal && !forceCopy && !driveRoot(src) && !driveRoot(destDir)) {
            ok = [fm moveItemAtPath:src toPath:targetPath error:&err];
            if (ok) {
                movedCount++;
                lastName = [targetPath lastPathComponent];
                if (getenv("LUMEN_FILES_TEST")) {
                    NSLog(@"FilesDrop: move %@ -> %@", [src lastPathComponent], [destDir lastPathComponent]);
                }
            }
        } else {
            ok = [fm copyItemAtPath:src toPath:targetPath error:&err];
            if (ok) {
                copiedCount++;
                lastName = [targetPath lastPathComponent];
                if (getenv("LUMEN_FILES_TEST")) {
                    NSLog(@"FilesDrop: copy %@ -> %@", [src lastPathComponent], [destDir lastPathComponent]);
                }
            }
        }
    }

    if (movedCount + copiedCount > 0) {
        NSString *verb = (movedCount > 0 && copiedCount == 0) ? @"Moved" : @"Copied";
        NSString *what = (movedCount + copiedCount == 1 && lastName)
            ? lastName
            : [NSString stringWithFormat:@"%lu items", (unsigned long)(movedCount + copiedCount)];
        [self refresh];
        [self showStatus:[NSString stringWithFormat:@"%@ %@ to %@", verb, what, [destDir lastPathComponent]]];
        return YES;
    }

    [self setNeedsDisplay:YES];
    return NO;
}

// --- Scrolling ---

- (void)scrollWheel:(NSEvent *)event
{
    if ([contextMenuItems count] > 0) [self dismissContextMenu];
    FilesTab *tab = [self activeTab];
    if (!tab) return;
    CGFloat top = [self contentTop];

    if (tab->viewMode == ViewColumns) {
        NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
        NSArray *colPaths = [self columnPaths];
        CGFloat colW = [self columnWidth];
        CGFloat bw = [self bodyWidth];
        BOOL horiz = (([event modifierFlags] & NSShiftKeyMask) != 0) || (fabs([event deltaX]) > fabs([event deltaY]));
        if (horiz) {
            CGFloat delta = (fabs([event deltaX]) > 0.01) ? [event deltaX] : [event deltaY];
            CGFloat maxX = MAX(0, [colPaths count] * colW - bw);
            tab->columnScrollX = MAX(0, MIN(maxX, tab->columnScrollX - delta * 28));
        } else if (p.x >= Rail && p.x < Rail + bw) {
            NSInteger colIdx = (NSInteger)floor((p.x - Rail + tab->columnScrollX) / colW);
            if (colIdx >= 0 && colIdx < (NSInteger)[colPaths count]) {
                NSString *colDir = [colPaths objectAtIndex:(NSUInteger)colIdx];
                NSArray *colNodes = [self nodesForColumnPath:colDir atIndex:(NSUInteger)colIdx];
                CGFloat contentH = [colNodes count] * 34 + 36;
                CGFloat limit = MAX(0, contentH - (NSHeight([self bounds]) - top - Footer));
                CGFloat curOff = [self columnOffsetForPath:colDir];
                [self setColumnOffset:MAX(0, MIN(limit, curOff - [event deltaY] * 24)) forPath:colDir];
            }
        }
        [self setNeedsDisplay:YES];
        return;
    }

    BOOL gridView = (tab->viewMode == ViewGrid);
    NSUInteger cols = [self columns];
    CGFloat content = gridView ? (([items count] + cols - 1) / cols) * 124 + 19 : [items count] * 43 + 37;
    CGFloat limit = MAX(0, content - NSHeight([self bounds]) + top + Footer);
    tab->scrollOffset = MAX(0, MIN(limit, tab->scrollOffset - [event deltaY] * 24));
    [self setNeedsDisplay:YES];
}

// --- Commands & Menus ---

- (void)switchViewMode:(FilesViewMode)mode
{
    FilesTab *tab = [self activeTab];
    if (!tab) return;
    tab->viewMode = mode;
    tab->scrollOffset = 0;
    [self ensureColumnVisible];
    [self persistState];
    if (getenv("LUMEN_FILES_TEST")) {
        NSString *name = (mode == ViewColumns) ? @"columns" : (mode == ViewGrid ? @"grid" : @"list");
        NSLog(@"FilesView: %@", name);
    }
    [self setNeedsDisplay:YES];
}

- (void)setLayout:(id)sender
{
    NSInteger tag = [sender tag];
    if (tag == 2) [self switchViewMode:ViewColumns];
    else if (tag == 1) [self switchViewMode:ViewGrid];
    else [self switchViewMode:ViewList];
}

- (void)toggleInspector:(id)sender
{
    if (NSWidth([self bounds]) < 875) {
        [self showStatus:@"Widen the window to show the inspector"];
        return;
    }
    inspectorVisible = !inspectorVisible;
    [self ensureColumnVisible];
    [self persistState];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesInspector: %@", inspectorVisible ? @"shown" : @"hidden");
    }
    [self setNeedsDisplay:YES];
}

- (void)applySortKey:(FilesSortKey)key toggleIfSame:(BOOL)toggle
{
    FilesTab *tab = [self activeTab];
    if (!tab) return;
    if (tab->sortKey == key && toggle) {
        tab->sortAscending = !tab->sortAscending;
    } else {
        tab->sortKey = key;
        tab->sortAscending = YES;
    }
    [self refresh];
    [self persistState];
}

- (void)setSortMode:(id)sender
{
    NSInteger tag = [sender tag];
    FilesSortKey key = (tag == 1) ? SortByKind : (tag == 2 ? SortByDate : SortByName);
    [self applySortKey:key toggleIfSame:YES];
}

- (void)searchFolder:(id)sender
{
    FilesTab *tab = [self activeTab];
    if (tab) tab->searchRecursive = NO;
    [[self window] makeFirstResponder:searchField];
    [self setNeedsDisplay:YES];
}

- (void)searchSubfolders:(id)sender
{
    FilesTab *tab = [self activeTab];
    if (tab) tab->searchRecursive = YES;
    [[self window] makeFirstResponder:searchField];
    if ([[searchField stringValue] length] > 0) [self refresh];
    else [self setNeedsDisplay:YES];
}

- (void)goBack:(id)sender { [self step:-1]; }
- (void)goForward:(id)sender { [self step:1]; }
- (void)goUp:(id)sender
{
    NSString *cur = [[self currentPath] stringByResolvingSymlinksInPath];
    NSString *root = driveRoot(cur) ?: navigationRoot();
    if (![cur length] || [cur isEqual:root]) return;
    NSString *parent = [cur stringByDeletingLastPathComponent];
    if (![parent length] || [parent isEqual:cur] || !isInsideRoot(parent)) return;
    NSString *exited = [[cur copy] autorelease];
    [self navigate:parent record:YES];
    for (NSUInteger i = 0; i < [items count]; i++) {
        FSNode *n = [items objectAtIndex:i];
        if ([[[n path] stringByResolvingSymlinksInPath] isEqual:exited]) {
            [self select:n];
            [self scrollSelectionIntoView:i];
            [self ensureColumnVisible];
            break;
        }
    }
}
- (void)goHome:(id)sender { [self navigate:documentsRoot() record:YES]; }

// --- Editable Path Bar & Copy Path ---

- (void)beginPathEdit:(id)sender
{
    [self endRenameAndFocusSelf:NO];
    pathEditing = YES;
    pathEditError = NO;
    suppressNextPathCommit = NO;
    titleHovered = NO;
    CGFloat w = NSWidth([self bounds]);
    NSRect pr = [self pathBarRectForWidth:w];
    [pathField setFrame:NSMakeRect(NSMinX(pr) + 32, 22, MAX(60, NSWidth(pr) - 64), 21)];
    [pathField setTextColor:LMColor(Ink)];
    [pathField setStringValue:[self currentPath] ?: @""];
    [pathField setHidden:NO];
    [[self window] makeFirstResponder:pathField];
    NSText *ed = [pathField currentEditor];
    if (ed) [ed setSelectedRange:NSMakeRange(0, [[pathField stringValue] length])];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesPath: edit %@", [self currentPath]);
    }
    [self setNeedsDisplay:YES];
}

- (void)refocusPathField
{
    if (!pathEditing) return;
    suppressNextPathCommit = NO;
    [[self window] makeFirstResponder:pathField];
    NSText *ed = [pathField currentEditor];
    if (ed) [ed setSelectedRange:NSMakeRange([[pathField stringValue] length], 0)];
    [self setNeedsDisplay:YES];
}

- (void)endPathEditAndFocusSelf:(BOOL)focusSelf
{
    if (!pathEditing) return;
    pathEditing = NO;
    pathEditError = NO;
    [pathField setHidden:YES];
    if (focusSelf) [[self window] makeFirstResponder:self];
    [self updateTitleTrackingRect];
    [self setNeedsDisplay:YES];
}

- (void)commitPathEdit:(id)sender
{
    if (suppressNextPathCommit) {
        suppressNextPathCommit = NO;
        return;
    }
    if (!pathEditing || committingPathEdit) return;
    committingPathEdit = YES;
    NSString *raw = [pathField stringValue] ?: @"";
    NSString *target = normalizeUserPathInput(raw, [self currentPath]);
    if (![target length]) {
        committingPathEdit = NO;
        [self endPathEditAndFocusSelf:YES];
        return;
    }
    if (!isInsideRoot(target)) {
        pathEditError = YES;
        committingPathEdit = NO;
        [self showStatus:@"Path is outside workspace"];
        [self performSelector:@selector(refocusPathField) withObject:nil afterDelay:0.0];
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:target isDirectory:&isDir]) {
        pathEditError = YES;
        committingPathEdit = NO;
        [self showStatus:@"Folder not found"];
        if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesPath: invalid %@", raw);
        [self performSelector:@selector(refocusPathField) withObject:nil afterDelay:0.0];
        return;
    }

    committingPathEdit = NO;
    [self endPathEditAndFocusSelf:YES];

    if (isDir) {
        [self navigate:target record:YES];
        if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesPath: navigated %@", target);
    } else {
        NSString *parent = [target stringByDeletingLastPathComponent];
        if ([[target lastPathComponent] hasPrefix:@"."] && !showHidden) {
            showHidden = YES;
            [self persistState];
        }
        [self navigate:parent record:YES];
        NSString *realTarget = [target stringByResolvingSymlinksInPath];
        for (NSUInteger i = 0; i < [items count]; i++) {
            FSNode *n = [items objectAtIndex:i];
            if ([[[n path] stringByResolvingSymlinksInPath] isEqual:realTarget]) {
                [self select:n];
                [self scrollSelectionIntoView:i];
                break;
            }
        }
        if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesPath: revealed %@", target);
    }
}

- (void)completePathInput
{
    if (!pathEditing) return;
    NSString *raw = [pathField stringValue] ?: @"";
    BOOL tildePrefix = [raw hasPrefix:@"~/"];
    NSString *home = installedSession() ? NSHomeDirectory() : documentsRoot();
    NSString *expanded = raw;
    if (tildePrefix) {
        expanded = [home stringByAppendingPathComponent:[raw substringFromIndex:2]];
    } else if (![expanded isAbsolutePath]) {
        expanded = [[self currentPath] stringByAppendingPathComponent:expanded];
    }

    NSString *dir = nil;
    NSString *prefix = @"";
    if ([raw hasSuffix:@"/"]) {
        dir = expanded;
    } else {
        dir = [expanded stringByDeletingLastPathComponent];
        prefix = [expanded lastPathComponent];
    }
    if (![dir length]) dir = @"/";

    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *entries = [fm contentsOfDirectoryAtPath:dir error:NULL];
    if (![entries count]) return;

    BOOL matchHidden = showHidden || [prefix hasPrefix:@"."];
    NSMutableArray *dirMatches = [NSMutableArray array];
    NSMutableArray *fileMatches = [NSMutableArray array];
    for (NSString *name in entries) {
        if (!matchHidden && [name hasPrefix:@"."]) continue;
        if (![prefix length] || [[name lowercaseString] hasPrefix:[prefix lowercaseString]]) {
            NSString *full = [dir stringByAppendingPathComponent:name];
            if (!isInsideRoot(full)) continue;
            BOOL isDir = NO;
            if ([fm fileExistsAtPath:full isDirectory:&isDir] && isDir) [dirMatches addObject:name];
            else [fileMatches addObject:name];
        }
    }
    NSArray *matches = [dirMatches count] ? dirMatches : fileMatches;
    if (![matches count]) return;

    NSString *common = [matches objectAtIndex:0];
    for (NSUInteger i = 1; i < [matches count]; i++) {
        NSString *other = [matches objectAtIndex:i];
        NSUInteger maxLen = MIN([common length], [other length]);
        NSUInteger k = 0;
        while (k < maxLen && [common characterAtIndex:k] == [other characterAtIndex:k]) k++;
        common = [common substringToIndex:k];
    }
    if (![common length]) return;

    NSString *completed = [dir stringByAppendingPathComponent:common];
    BOOL isDir = NO;
    if ([matches count] == 1 && [fm fileExistsAtPath:completed isDirectory:&isDir] && isDir) {
        completed = [completed stringByAppendingString:@"/"];
    }
    if (tildePrefix && [completed hasPrefix:home]) {
        NSString *rest = [completed substringFromIndex:[home length]];
        completed = [@"~" stringByAppendingString:rest];
    }
    [pathField setStringValue:completed];
    NSText *ed = [pathField currentEditor];
    if (ed) {
        [ed setString:completed];
        [ed setSelectedRange:NSMakeRange([completed length], 0)];
    }
    if ([matches count] > 1) {
        [self showStatus:[NSString stringWithFormat:@"%lu matches", (unsigned long)[matches count]]];
    }
}

- (void)copyPathString:(NSString *)text label:(NSString *)label
{
    if (![text length]) return;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:text forType:NSStringPboardType];
    [clipboardPaths removeAllObjects];
    clipboardIsCut = NO;
    clipboardChangeCount = -1;
    [self showStatus:label ?: @"Copied path"];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesCopyPath: %@", text);
    }
}

- (void)copyPath:(id)sender
{
    NSArray *sel = [self selectedNodes];
    if ([sel count] > 1) {
        NSMutableArray *lines = [NSMutableArray arrayWithCapacity:[sel count]];
        for (FSNode *n in sel) [lines addObject:[n path]];
        [self copyPathString:[lines componentsJoinedByString:@"\n"]
                       label:[NSString stringWithFormat:@"Copied %lu paths", (unsigned long)[lines count]]];
    } else if ([sel count] == 1) {
        FSNode *n = [sel objectAtIndex:0];
        [self copyPathString:[n path] label:@"Copied path"];
    } else {
        [self copyPathString:[self currentPath] label:@"Copied folder path"];
    }
}

- (void)copyContextPath:(id)sender
{
    NSString *target = contextTargetPath ?: [self currentPath];
    [self copyPathString:target label:@"Copied path"];
}

- (void)openContextPathInNewTab:(id)sender
{
    if (contextTargetPath) [self openNewTabAtPath:contextTargetPath];
}

// --- Inline Rename & New Folder ---

- (NSRect)renameFieldRectForNode:(FSNode *)node
{
    FilesTab *tab = [self activeTab];
    FilesViewMode vm = tab ? tab->viewMode : ViewList;
    NSString *nodeReal = [[node path] stringByResolvingSymlinksInPath];
    CGFloat top = [self contentTop];
    CGFloat bw = [self bodyWidth];

    if (vm == ViewColumns) {
        CGFloat colW = [self columnWidth];
        CGFloat scrollX = tab ? tab->columnScrollX : 0;
        NSArray *colPaths = [self columnPaths];
        NSString *parentReal = [[nodeReal stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath];
        NSUInteger colIdx = [colPaths indexOfObject:parentReal];
        if (colIdx != NSNotFound) {
            NSArray *colNodes = [self nodesForColumnPath:parentReal atIndex:colIdx];
            for (NSUInteger i = 0; i < [colNodes count]; i++) {
                if ([[[[colNodes objectAtIndex:i] path] stringByResolvingSymlinksInPath] isEqual:nodeReal]) {
                    CGFloat colX = Rail + colIdx * colW - scrollX;
                    CGFloat colOff = [self columnOffsetForPath:parentReal];
                    CGFloat y = top + 32 + i * 34 - colOff;
                    return NSMakeRect(colX + 34, y + 3, MAX(80, colW - 50), 25);
                }
            }
        }
    }

    NSUInteger idx = NSNotFound;
    for (NSUInteger i = 0; i < [items count]; i++) {
        if ([[[[items objectAtIndex:i] path] stringByResolvingSymlinksInPath] isEqual:nodeReal]) {
            idx = i;
            break;
        }
    }
    if (idx == NSNotFound) return NSZeroRect;
    [self scrollSelectionIntoView:idx];
    NSRect r = [self itemRect:idx];
    if (vm == ViewGrid) {
        return NSMakeRect(NSMinX(r) + 4, NSMinY(r) + 73, MAX(80, NSWidth(r) - 8), 24);
    }
    CGFloat kindX = Rail + bw * .53;
    return NSMakeRect(Rail + 57, NSMinY(r) + 8, MAX(120, kindX - Rail - 69), 25);
}

- (void)beginRenameSelected:(id)sender
{
    if (isTrashDirectory([self currentPath])) return;
    NSArray *sel = [self selectedNodes];
    if ([sel count] != 1) return;
    FSNode *node = [sel objectAtIndex:0];
    if ([node isLink] || isProtectedItemPath([node path])) return;
    NSString *parent = [[node path] stringByDeletingLastPathComponent];
    if (![[NSFileManager defaultManager] isWritableFileAtPath:parent]) {
        [self showStatus:@"Folder is read-only"];
        return;
    }

    [self endPathEditAndFocusSelf:NO];
    NSRect box = [self renameFieldRectForNode:node];
    if (NSIsEmptyRect(box)) return;

    [renamingPath release];
    renamingPath = [[[node path] stringByResolvingSymlinksInPath] copy];
    renamingRect = box;
    renameError = NO;
    suppressNextRenameCommit = NO;

    FilesTab *tab = [self activeTab];
    CGFloat fontSize = (tab && tab->viewMode != ViewList) ? 12.0 : 13.0;
    [inlineEditField setFont:LMFont(fontSize, NO)];
    [inlineEditField setTextColor:LMColor(Ink)];
    [inlineEditField setFrame:NSMakeRect(NSMinX(box) + 5, NSMinY(box) + 3, MAX(40, NSWidth(box) - 10), NSHeight(box) - 5)];
    NSString *name = [node name];
    [inlineEditField setStringValue:name];
    [inlineEditField setHidden:NO];
    [[self window] makeFirstResponder:inlineEditField];

    NSText *ed = [inlineEditField currentEditor];
    if (ed) {
        NSUInteger selLen = [name length];
        if (![node isDirectory] && ![name hasPrefix:@"."]) {
            NSRange dot = [name rangeOfString:@"." options:NSBackwardsSearch];
            if (dot.location != NSNotFound && dot.location > 0) selLen = dot.location;
        }
        [ed setSelectedRange:NSMakeRange(0, selLen)];
    }
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesRename: begin %@", name);
    }
    [self setNeedsDisplay:YES];
}

- (void)refocusInlineEditField
{
    if (!renamingPath) return;
    suppressNextRenameCommit = NO;
    [[self window] makeFirstResponder:inlineEditField];
    [self setNeedsDisplay:YES];
}

- (void)endRenameAndFocusSelf:(BOOL)focusSelf
{
    if (!renamingPath) return;
    [renamingPath release];
    renamingPath = nil;
    renamingRect = NSZeroRect;
    renameError = NO;
    [inlineEditField setHidden:YES];
    if (focusSelf) [[self window] makeFirstResponder:self];
    [self setNeedsDisplay:YES];
}

- (void)commitRename:(id)sender
{
    if (suppressNextRenameCommit) {
        suppressNextRenameCommit = NO;
        return;
    }
    if (!renamingPath || committingRename) return;
    committingRename = YES;
    NSString *oldPath = [[renamingPath retain] autorelease];
    NSString *oldName = [oldPath lastPathComponent];
    NSString *newName = [[inlineEditField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];

    if (![newName length] || [newName isEqual:oldName]) {
        committingRename = NO;
        [self endRenameAndFocusSelf:YES];
        return;
    }
    if ([newName isEqual:@"."] || [newName isEqual:@".."] || [newName rangeOfString:@"/"].location != NSNotFound) {
        renameError = YES;
        committingRename = NO;
        [self showStatus:@"Invalid name"];
        [self performSelector:@selector(refocusInlineEditField) withObject:nil afterDelay:0.0];
        return;
    }

    NSString *parent = [oldPath stringByDeletingLastPathComponent];
    NSString *newPath = [parent stringByAppendingPathComponent:newName];
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:newPath]) {
        renameError = YES;
        committingRename = NO;
        [self showStatus:[NSString stringWithFormat:@"\"%@\" already exists", newName]];
        [self performSelector:@selector(refocusInlineEditField) withObject:nil afterDelay:0.0];
        return;
    }

    NSError *err = nil;
    BOOL ok = [fm moveItemAtPath:oldPath toPath:newPath error:&err];
    committingRename = NO;
    [self endRenameAndFocusSelf:YES];
    if (!ok) {
        [self showStatus:@"Could not rename item"];
        return;
    }

    if ([newName hasPrefix:@"."] && !showHidden) {
        showHidden = YES;
    }
    NSUInteger pinIdx = [pinnedFavorites indexOfObject:oldPath];
    if (pinIdx != NSNotFound) {
        [pinnedFavorites replaceObjectAtIndex:pinIdx withObject:[newPath stringByResolvingSymlinksInPath]];
        [self persistState];
    }
    [self refresh];
    NSString *newReal = [newPath stringByResolvingSymlinksInPath];
    for (NSUInteger i = 0; i < [items count]; i++) {
        FSNode *n = [items objectAtIndex:i];
        if ([[[n path] stringByResolvingSymlinksInPath] isEqual:newReal]) {
            [self select:n];
            [self scrollSelectionIntoView:i];
            break;
        }
    }
    [self showStatus:[NSString stringWithFormat:@"Renamed to %@", newName]];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesRename: %@ -> %@", oldName, newName);
    }
}

- (void)createNewFolder:(id)sender
{
    if (isTrashDirectory([self currentPath])) return;
    NSString *dir = [[self currentPath] stringByResolvingSymlinksInPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (!isInsideRoot(dir) || ![fm isWritableFileAtPath:dir]) {
        [self showStatus:@"Folder is read-only"];
        return;
    }
    [self endPathEditAndFocusSelf:NO];
    [self endRenameAndFocusSelf:NO];
    if ([[searchField stringValue] length] > 0) [self clearSearch:self];

    NSString *target = uniqueNewFolderPath(dir);
    NSError *err = nil;
    if (![fm createDirectoryAtPath:target withIntermediateDirectories:NO attributes:nil error:&err]) {
        [self showStatus:@"Could not create folder"];
        return;
    }
    [self refresh];
    NSString *realTarget = [target stringByResolvingSymlinksInPath];
    for (NSUInteger i = 0; i < [items count]; i++) {
        FSNode *n = [items objectAtIndex:i];
        if ([[[n path] stringByResolvingSymlinksInPath] isEqual:realTarget]) {
            [self select:n];
            [self scrollSelectionIntoView:i];
            break;
        }
    }
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesNewFolder: %@", [target lastPathComponent]);
    }
    [self showStatus:[NSString stringWithFormat:@"Created %@", [target lastPathComponent]]];
    [self beginRenameSelected:self];
}

// --- Clipboard, Duplicate, Trash, Delete & Hidden Files ---

- (NSArray *)clipboardSourcePaths:(BOOL *)outIsCut
{
    if (outIsCut) *outIsCut = NO;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    if ([clipboardPaths count] > 0 && clipboardChangeCount == [pb changeCount]) {
        if (outIsCut) *outIsCut = clipboardIsCut;
        return [[clipboardPaths copy] autorelease];
    }
    NSArray *pbPaths = [pb propertyListForType:NSFilenamesPboardType];
    if ([pbPaths isKindOfClass:[NSArray class]] && [pbPaths count] > 0) {
        return pbPaths;
    }
    return nil;
}

- (BOOL)hasClipboardFiles
{
    NSArray *paths = [self clipboardSourcePaths:NULL];
    if (![paths count]) return NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    for (id obj in paths) {
        if ([obj isKindOfClass:[NSString class]] && [fm fileExistsAtPath:(NSString *)obj]) return YES;
    }
    return NO;
}

- (void)stageClipboardWithCut:(BOOL)isCut
{
    NSArray *sel = [self selectedNodes];
    if (![sel count]) return;
    NSMutableArray *staged = [NSMutableArray array];
    for (FSNode *n in sel) {
        NSString *real = [[n path] stringByResolvingSymlinksInPath];
        if (isCut && ([n isLink] || isProtectedItemPath(real))) continue;
        [staged addObject:real];
    }
    if (![staged count]) {
        [self showStatus:isCut ? @"Cannot cut protected items" : @"Nothing to copy"];
        return;
    }

    [clipboardPaths setArray:staged];
    clipboardIsCut = isCut;

    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObjects:NSFilenamesPboardType, NSStringPboardType, nil] owner:nil];
    [pb setPropertyList:staged forType:NSFilenamesPboardType];
    [pb setString:[staged componentsJoinedByString:@"\n"] forType:NSStringPboardType];
    clipboardChangeCount = [pb changeCount];

    NSString *verb = isCut ? @"Cut" : @"Copied";
    NSString *what = ([staged count] == 1)
        ? [[staged objectAtIndex:0] lastPathComponent]
        : [NSString stringWithFormat:@"%lu items", (unsigned long)[staged count]];
    [self showStatus:[NSString stringWithFormat:@"%@ %@", verb, what]];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesClipboard: %@ %lu (%@)", isCut ? @"cut" : @"copy", (unsigned long)[staged count], what);
    }
    [self setNeedsDisplay:YES];
}

- (void)copy:(id)sender
{
    [self stageClipboardWithCut:NO];
}

- (void)cut:(id)sender
{
    [self stageClipboardWithCut:YES];
}

- (void)pasteIntoDirectory:(NSString *)destDir
{
    if (![destDir length] || isTrashDirectory(destDir)) return;
    NSString *realDest = [destDir stringByResolvingSymlinksInPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (!isInsideRoot(realDest) || ![fm fileExistsAtPath:realDest isDirectory:&isDir] || !isDir || ![fm isWritableFileAtPath:realDest]) {
        [self showStatus:@"Destination folder is not writable"];
        return;
    }

    BOOL isCut = NO;
    NSArray *sources = [self clipboardSourcePaths:&isCut];
    if (![sources count]) return;

    NSMutableArray *createdPaths = [NSMutableArray array];
    NSUInteger movedCount = 0, copiedCount = 0;

    for (id obj in sources) {
        if (![obj isKindOfClass:[NSString class]]) continue;
        NSString *src = [(NSString *)obj stringByResolvingSymlinksInPath];
        if (![fm fileExistsAtPath:src]) continue;
        if (isDescendantOrSame(realDest, src)) continue;

        NSString *srcParent = [[src stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath];
        if (isCut && [srcParent isEqual:realDest]) continue;

        NSString *target = uniqueDestinationPath(realDest, [src lastPathComponent]);
        NSError *err = nil;
        if (isCut && !driveRoot(src) && !driveRoot(realDest)) {
            BOOL ok = [fm moveItemAtPath:src toPath:target error:&err];
            if (!ok) {
                ok = [fm copyItemAtPath:src toPath:target error:&err];
                if (ok) [fm removeItemAtPath:src error:NULL];
            }
            if (ok) {
                movedCount++;
                [createdPaths addObject:[target stringByResolvingSymlinksInPath]];
                NSUInteger pinIdx = [pinnedFavorites indexOfObject:src];
                if (pinIdx != NSNotFound) {
                    [pinnedFavorites replaceObjectAtIndex:pinIdx withObject:[target stringByResolvingSymlinksInPath]];
                    [self persistState];
                }
            }
        } else {
            if ([fm copyItemAtPath:src toPath:target error:&err]) {
                copiedCount++;
                [createdPaths addObject:[target stringByResolvingSymlinksInPath]];
            }
        }
    }

    if (isCut && movedCount > 0) {
        [clipboardPaths removeAllObjects];
        clipboardIsCut = NO;
        clipboardChangeCount = -1;
    }

    NSUInteger total = movedCount + copiedCount;
    if (total == 0) {
        [self setNeedsDisplay:YES];
        return;
    }

    [self refresh];
    if ([realDest isEqual:[[self currentPath] stringByResolvingSymlinksInPath]]) {
        [selectedPaths removeAllObjects];
        FSNode *lead = nil;
        NSUInteger firstIdx = NSNotFound;
        for (NSUInteger i = 0; i < [items count]; i++) {
            FSNode *n = [items objectAtIndex:i];
            NSString *nr = [[n path] stringByResolvingSymlinksInPath];
            if ([createdPaths containsObject:nr]) {
                [selectedPaths addObject:nr];
                if (!lead) { lead = n; firstIdx = i; }
            }
        }
        if (lead) {
            [selectionAnchorPath release];
            selectionAnchorPath = [[[lead path] stringByResolvingSymlinksInPath] copy];
            [self setPrimarySelection:lead preserveSet:YES];
            [self scrollSelectionIntoView:firstIdx];
        }
    }

    NSString *verb = (movedCount > 0 && copiedCount == 0) ? @"Moved" : @"Pasted";
    NSString *what = (total == 1)
        ? [[createdPaths objectAtIndex:0] lastPathComponent]
        : [NSString stringWithFormat:@"%lu items", (unsigned long)total];
    [self showStatus:[NSString stringWithFormat:@"%@ %@", verb, what]];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesClipboard: paste %@ %lu -> %@", isCut ? @"move" : @"copy", (unsigned long)total, [realDest lastPathComponent]);
    }
}

- (void)paste:(id)sender
{
    [self pasteIntoDirectory:[self currentPath]];
}

- (void)pasteIntoContextDir:(id)sender
{
    if (contextTargetPath) [self pasteIntoDirectory:contextTargetPath];
}

- (void)duplicateSelected:(id)sender
{
    if (isTrashDirectory([self currentPath])) return;
    NSArray *sel = [self selectedNodes];
    if (![sel count]) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray *created = [NSMutableArray array];

    for (FSNode *n in sel) {
        NSString *src = [[n path] stringByResolvingSymlinksInPath];
        if ([n isLink] || isProtectedItemPath(src)) continue;
        NSString *parent = [src stringByDeletingLastPathComponent];
        if (![fm isWritableFileAtPath:parent]) continue;
        NSString *target = uniqueDestinationPath(parent, [src lastPathComponent]);
        if ([fm copyItemAtPath:src toPath:target error:NULL]) {
            [created addObject:[target stringByResolvingSymlinksInPath]];
        }
    }
    if (![created count]) return;

    [self refresh];
    [selectedPaths removeAllObjects];
    FSNode *lead = nil;
    NSUInteger firstIdx = NSNotFound;
    for (NSUInteger i = 0; i < [items count]; i++) {
        FSNode *n = [items objectAtIndex:i];
        NSString *nr = [[n path] stringByResolvingSymlinksInPath];
        if ([created containsObject:nr]) {
            [selectedPaths addObject:nr];
            if (!lead) { lead = n; firstIdx = i; }
        }
    }
    if (lead) {
        [self setPrimarySelection:lead preserveSet:YES];
        [self scrollSelectionIntoView:firstIdx];
    }
    NSString *what = ([created count] == 1)
        ? [[created objectAtIndex:0] lastPathComponent]
        : [NSString stringWithFormat:@"%lu items", (unsigned long)[created count]];
    [self showStatus:[NSString stringWithFormat:@"Duplicated %@", what]];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesDuplicate: %lu (%@)", (unsigned long)[created count], what);
    }
}

- (void)trashSelected:(id)sender
{
    NSArray *sel = [self selectedNodes];
    if (![sel count]) return;
    if (isTrashDirectory([self currentPath])) {
        [self deleteSelectedPermanently:sender];
        return;
    }
    NSMutableArray *targets = [NSMutableArray array];
    for (FSNode *n in sel) {
        if ([n isLink]) continue;
        NSString *p = [[n path] stringByResolvingSymlinksInPath];
        if (isProtectedItemPath(p)) continue;
        [targets addObject:p];
    }
    if (![targets count]) return;

    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm isExecutableFileAtPath:@"/usr/bin/gio"]) {
        [self showStatus:@"Trash service unavailable"];
        return;
    }

    NSMutableArray *args = [NSMutableArray arrayWithObjects:@"trash", @"--", nil];
    [args addObjectsFromArray:targets];
    NSTask *task = [NSTask launchedTaskWithLaunchPath:@"/usr/bin/gio" arguments:args];
    [task waitUntilExit];
    if ([task terminationStatus] != 0) {
        [self showStatus:@"Could not move to Trash"];
        return;
    }

    BOOL pinsChanged = NO;
    for (NSString *p in targets) {
        if ([pinnedFavorites containsObject:p]) {
            [pinnedFavorites removeObject:p];
            pinsChanged = YES;
        }
    }
    if (pinsChanged) [self persistState];

    [self select:nil];
    [self refresh];
    NSString *msg = ([targets count] == 1)
        ? @"Moved to Trash"
        : [NSString stringWithFormat:@"Moved %lu items to Trash", (unsigned long)[targets count]];
    [self showStatus:msg];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesTrash: %lu (%@)", (unsigned long)[targets count], [[targets objectAtIndex:0] lastPathComponent]);
    }
}

- (void)deleteSelectedPermanently:(id)sender
{
    NSArray *sel = [self selectedNodes];
    if (![sel count]) return;
    NSMutableArray *targets = [NSMutableArray array];
    for (FSNode *n in sel) {
        if ([n isLink]) continue;
        NSString *p = [[n path] stringByResolvingSymlinksInPath];
        if (isProtectedItemPath(p)) continue;
        [targets addObject:p];
    }
    if (![targets count]) return;

    NSString *title = ([targets count] == 1)
        ? [NSString stringWithFormat:@"Delete \"%@\" permanently?", [[targets objectAtIndex:0] lastPathComponent]]
        : [NSString stringWithFormat:@"Delete %lu items permanently?", (unsigned long)[targets count]];
    NSInteger choice = NSRunAlertPanel(title, @"This action cannot be undone.", @"Cancel", @"Delete", nil);
    if (choice != NSAlertAlternateReturn) return;

    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL inTrash = isTrashDirectory([self currentPath]);
    NSString *trashInfoDir = inTrash ? [[[self currentPath] stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"info"] : nil;
    NSUInteger deleted = 0;
    BOOL pinsChanged = NO;

    for (NSString *p in targets) {
        if ([fm removeItemAtPath:p error:NULL]) {
            deleted++;
            if (trashInfoDir) {
                NSString *info = [trashInfoDir stringByAppendingPathComponent:[[p lastPathComponent] stringByAppendingString:@".trashinfo"]];
                [fm removeItemAtPath:info error:NULL];
            }
            if ([pinnedFavorites containsObject:p]) {
                [pinnedFavorites removeObject:p];
                pinsChanged = YES;
            }
        }
    }
    if (pinsChanged) [self persistState];
    [self select:nil];
    [self refresh];
    if (deleted > 0) {
        [self showStatus:(deleted == 1 ? @"Deleted permanently" : [NSString stringWithFormat:@"Deleted %lu items", (unsigned long)deleted])];
        if (getenv("LUMEN_FILES_TEST")) {
            NSLog(@"FilesDelete: %lu", (unsigned long)deleted);
        }
    } else {
        [self showStatus:@"Could not delete item"];
    }
}

- (void)restoreSelectedFromTrash:(id)sender
{
    if (!isTrashDirectory([self currentPath])) return;
    NSArray *sel = [self selectedNodes];
    if (![sel count]) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *infoDir = [[[self currentPath] stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"info"];
    NSUInteger restored = 0;

    for (FSNode *n in sel) {
        NSString *src = [n path];
        NSString *infoPath = [infoDir stringByAppendingPathComponent:[[src lastPathComponent] stringByAppendingString:@".trashinfo"]];
        NSString *contents = [NSString stringWithContentsOfFile:infoPath encoding:NSUTF8StringEncoding error:NULL];
        NSString *origPath = nil;
        for (NSString *line in [contents componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
            if ([line hasPrefix:@"Path="]) {
                NSString *encoded = [line substringFromIndex:5];
                origPath = [encoded stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding] ?: encoded;
                break;
            }
        }
        if (![origPath length]) continue;
        if (![origPath isAbsolutePath]) {
            origPath = [[[[infoDir stringByDeletingLastPathComponent] stringByDeletingLastPathComponent] stringByDeletingLastPathComponent] stringByAppendingPathComponent:origPath];
        }
        NSString *destDir = [origPath stringByDeletingLastPathComponent];
        BOOL isDir = NO;
        if (!isInsideRoot(destDir) || ![fm fileExistsAtPath:destDir isDirectory:&isDir] || !isDir) continue;
        NSString *dest = uniqueDestinationPath(destDir, [origPath lastPathComponent]);
        if ([fm moveItemAtPath:src toPath:dest error:NULL]) {
            [fm removeItemAtPath:infoPath error:NULL];
            restored++;
        }
    }
    [self select:nil];
    [self refresh];
    [self showStatus:(restored ? [NSString stringWithFormat:@"Restored %lu %@", (unsigned long)restored, restored == 1 ? @"item" : @"items"] : @"Could not restore item")];
}

- (void)emptyTrash:(id)sender
{
    if (!isTrashDirectory([self currentPath]) || ![items count]) return;
    NSInteger choice = NSRunAlertPanel(@"Empty Trash?",
                                       @"All items in the Trash will be permanently deleted. This action cannot be undone.",
                                       @"Cancel", @"Empty Trash", nil);
    if (choice != NSAlertAlternateReturn) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *filesDir = [self currentPath];
    NSString *infoDir = [[filesDir stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"info"];
    for (NSString *entry in [fm contentsOfDirectoryAtPath:filesDir error:NULL]) {
        [fm removeItemAtPath:[filesDir stringByAppendingPathComponent:entry] error:NULL];
    }
    for (NSString *entry in [fm contentsOfDirectoryAtPath:infoDir error:NULL]) {
        [fm removeItemAtPath:[infoDir stringByAppendingPathComponent:entry] error:NULL];
    }
    [self select:nil];
    [self refresh];
    [self showStatus:@"Trash emptied"];
}

- (void)toggleHiddenFiles:(id)sender
{
    showHidden = !showHidden;
    [self persistState];
    [self refresh];
    [self showStatus:showHidden ? @"Showing hidden files" : @"Hiding hidden files"];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesHidden: %d", showHidden ? 1 : 0);
    }
}

- (void)toggleRestoreTabs:(id)sender
{
    if (![self shouldPersist]) return;
    restoreTabs = !restoreTabs;
    [self persistState];
    NSString *homeLabel = installedSession() ? @"Home" : [documentsRoot() lastPathComponent];
    [self showStatus:restoreTabs
        ? @"Will restore previous tabs on launch"
        : [NSString stringWithFormat:@"Will start in %@ on launch", homeLabel]];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesRestoreTabs: %@", restoreTabs ? @"on" : @"off");
    }
}

- (BOOL)validateMenuItem:(NSMenuItem *)item
{
    SEL action = [item action];
    FilesTab *tab = [self activeTab];
    NSArray *sel = [self selectedNodes];
    BOOL hasSel = [sel count] > 0;
    BOOL singleSel = [sel count] == 1;
    BOOL anyModifiable = NO;
    for (FSNode *n in sel) {
        if (![n isLink] && !isProtectedItemPath([n path])) { anyModifiable = YES; break; }
    }
    BOOL inTrash = isTrashDirectory([self currentPath]);
    BOOL writableDir = [[NSFileManager defaultManager] isWritableFileAtPath:[self currentPath]];

    if (sel_isEqual(action, @selector(goBack:))) return tab && tab->historyIndex > 0;
    if (sel_isEqual(action, @selector(goForward:))) return tab && tab->historyIndex + 1 < (NSInteger)[tab->history count];
    if (sel_isEqual(action, @selector(goUp:))) {
        return ![[[self currentPath] stringByResolvingSymlinksInPath] isEqual:(driveRoot([self currentPath]) ?: navigationRoot())];
    }
    if (sel_isEqual(action, @selector(openSelected:))) return singleSel;
    if (sel_isEqual(action, @selector(toggleQuickLook:))) return YES;
    if (sel_isEqual(action, @selector(createNewFolder:))) return !inTrash && writableDir;
    if (sel_isEqual(action, @selector(beginRenameSelected:))) {
        if (!singleSel || inTrash) return NO;
        FSNode *n = [sel objectAtIndex:0];
        return ![n isLink] && !isProtectedItemPath([n path]) &&
            [[NSFileManager defaultManager] isWritableFileAtPath:[[n path] stringByDeletingLastPathComponent]];
    }
    if (sel_isEqual(action, @selector(duplicateSelected:))) return !inTrash && anyModifiable;
    if (sel_isEqual(action, @selector(cut:))) return anyModifiable;
    if (sel_isEqual(action, @selector(copy:))) return hasSel;
    if (sel_isEqual(action, @selector(paste:))) return !inTrash && writableDir && [self hasClipboardFiles];
    if (sel_isEqual(action, @selector(copyPath:))) {
        [item setTitle:([sel count] > 1 ? @"Copy Paths" : (hasSel ? @"Copy Path" : @"Copy Folder Path"))];
        return YES;
    }
    if (sel_isEqual(action, @selector(selectAll:))) return [items count] > 0;
    if (sel_isEqual(action, @selector(trashSelected:))) return !inTrash && anyModifiable;
    if (sel_isEqual(action, @selector(deleteSelectedPermanently:))) return anyModifiable;
    if (sel_isEqual(action, @selector(closeTab:))) return YES;
    if (sel_isEqual(action, @selector(nextTab:)) || sel_isEqual(action, @selector(previousTab:))) return [tabs count] > 1;
    if (sel_isEqual(action, @selector(togglePinFavorite:))) {
        NSString *p = [self pinnableFolderPath];
        BOOL pinned = p && [pinnedFavorites containsObject:p];
        [item setTitle:pinned ? @"Unpin from Favorites" : @"Pin to Favorites"];
        return p != nil;
    }
    if (sel_isEqual(action, @selector(setLayout:))) {
        FilesViewMode vm = tab ? tab->viewMode : ViewList;
        [item setState:([item tag] == (NSInteger)vm) ? NSOnState : NSOffState];
    }
    if (sel_isEqual(action, @selector(toggleInspector:))) {
        [item setTitle:inspectorVisible ? @"Hide Inspector" : @"Show Inspector"];
    }
    if (sel_isEqual(action, @selector(toggleTabBar:))) {
        [item setTitle:([self tabBarHeight] > 0) ? @"Hide Tab Bar" : @"Show Tab Bar"];
        return [tabs count] <= 1;
    }
    if (sel_isEqual(action, @selector(toggleHiddenFiles:))) {
        [item setState:showHidden ? NSOnState : NSOffState];
    }
    if (sel_isEqual(action, @selector(toggleRestoreTabs:))) {
        [item setState:restoreTabs ? NSOnState : NSOffState];
        return [self shouldPersist];
    }
    if (sel_isEqual(action, @selector(setSortMode:))) {
        FilesSortKey sk = tab ? tab->sortKey : SortByName;
        [item setState:([item tag] == (NSInteger)sk) ? NSOnState : NSOffState];
    }
    return YES;
}

- (void)installCommands
{
    NSMenu *main = [[[NSMenu alloc] initWithTitle:@"GWorkspace"] autorelease];
    // Preserve top-level order (GWorkspace, File, View, Go) for global menu bar tests!
    for (NSString *name in [NSArray arrayWithObjects:@"GWorkspace", @"File", @"View", @"Go", nil]) {
        NSMenu *menu = [[[NSMenu alloc] initWithTitle:name] autorelease];
        [[main addItemWithTitle:name action:NULL keyEquivalent:@""] setSubmenu:menu];
        if ([name isEqual:@"GWorkspace"]) {
            [menu addItemWithTitle:@"Quit Files" action:@selector(terminate:) keyEquivalent:@"q"];
        } else if ([name isEqual:@"File"]) {
            [menu addItemWithTitle:@"New Folder" action:@selector(createNewFolder:) keyEquivalent:@"N"];
            [menu addItemWithTitle:@"Open Selection" action:@selector(openSelected:) keyEquivalent:@"o"];
            [menu addItemWithTitle:@"Quick Look" action:@selector(toggleQuickLook:) keyEquivalent:@"y"];
            [menu addItemWithTitle:@"New Tab" action:@selector(newTab:) keyEquivalent:@"t"];
            [menu addItemWithTitle:@"Close Tab" action:@selector(closeTab:) keyEquivalent:@"w"];
            [menu addItem:[NSMenuItem separatorItem]];
            [menu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
            [menu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
            [menu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
            [menu addItemWithTitle:@"Duplicate" action:@selector(duplicateSelected:) keyEquivalent:@"D"];
            [menu addItemWithTitle:@"Rename…" action:@selector(beginRenameSelected:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Copy Path" action:@selector(copyPath:) keyEquivalent:@"C"];
            [menu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
            [menu addItem:[NSMenuItem separatorItem]];
            [menu addItemWithTitle:@"Move to Trash" action:@selector(trashSelected:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Delete Permanently…" action:@selector(deleteSelectedPermanently:) keyEquivalent:@""];
            [menu addItem:[NSMenuItem separatorItem]];
            [menu addItemWithTitle:@"Pin to Favorites" action:@selector(togglePinFavorite:) keyEquivalent:@"d"];
            [menu addItemWithTitle:@"Search This Folder" action:@selector(searchFolder:) keyEquivalent:@"f"];
            [menu addItemWithTitle:@"Search Subfolders" action:@selector(searchSubfolders:) keyEquivalent:@"F"];
        } else if ([name isEqual:@"View"]) {
            // Keep As List (#1) and As Grid (#2) at exact top positions for desktop tests!
            [[menu addItemWithTitle:@"As List" action:@selector(setLayout:) keyEquivalent:@"1"] setTag:0];
            [[menu addItemWithTitle:@"As Grid" action:@selector(setLayout:) keyEquivalent:@"2"] setTag:1];
            [[menu addItemWithTitle:@"As Columns" action:@selector(setLayout:) keyEquivalent:@"3"] setTag:2];
            [menu addItemWithTitle:@"Hide Inspector" action:@selector(toggleInspector:) keyEquivalent:@"i"];
            [menu addItemWithTitle:@"Show Tab Bar" action:@selector(toggleTabBar:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Show Hidden Files" action:@selector(toggleHiddenFiles:) keyEquivalent:@"h"];
            [[menu addItemWithTitle:@"Sort by Name" action:@selector(setSortMode:) keyEquivalent:@""] setTag:0];
            [[menu addItemWithTitle:@"Sort by Kind" action:@selector(setSortMode:) keyEquivalent:@""] setTag:1];
            [[menu addItemWithTitle:@"Sort by Date" action:@selector(setSortMode:) keyEquivalent:@""] setTag:2];
            [menu addItem:[NSMenuItem separatorItem]];
            [menu addItemWithTitle:@"Restore Previous Tabs" action:@selector(toggleRestoreTabs:) keyEquivalent:@""];
        } else {
            [menu addItemWithTitle:@"Back" action:@selector(goBack:) keyEquivalent:@"["];
            [menu addItemWithTitle:@"Forward" action:@selector(goForward:) keyEquivalent:@"]"];
            [menu addItemWithTitle:@"Enclosing Folder" action:@selector(goUp:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Go to Location…" action:@selector(beginPathEdit:) keyEquivalent:@"l"];
            [menu addItemWithTitle:(installedSession() ? @"Home" : [documentsRoot() lastPathComponent]) action:@selector(goHome:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Next Tab" action:@selector(nextTab:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Previous Tab" action:@selector(previousTab:) keyEquivalent:@""];
        }
        if (![name isEqual:@"GWorkspace"]) {
            for (NSMenuItem *item in [menu itemArray]) {
                SEL act = [item action];
                if (sel_isEqual(act, @selector(cut:)) || sel_isEqual(act, @selector(copy:)) ||
                    sel_isEqual(act, @selector(paste:)) || sel_isEqual(act, @selector(selectAll:))) {
                    [item setTarget:nil]; // Route via First Responder (text field editor or FilesDemo)
                } else {
                    [item setTarget:self];
                }
            }
        }
    }
    [NSApp setMainMenu:main];
}

// --- Keyboard Handling ---

- (BOOL)performKeyEquivalent:(NSEvent *)event
{
    NSUInteger mods = [event modifierFlags];
    BOOL primary = (mods & (NSCommandKeyMask | NSControlKeyMask)) != 0;
    BOOL shifted = (mods & NSShiftKeyMask) != 0;
    NSString *chars = [event charactersIgnoringModifiers];

    id firstResp = [[self window] firstResponder];
    BOOL editingText = [firstResp isKindOfClass:[NSTextView class]];

    if ([chars isEqual:@"\033"]) {
        if ([pathField currentEditor]) { [self endPathEditAndFocusSelf:YES]; return YES; }
        if ([inlineEditField currentEditor]) { [self endRenameAndFocusSelf:YES]; return YES; }
        if ([searchField currentEditor]) { [self clearSearch:self]; return YES; }
    }
    if (primary && [chars length]) {
        NSString *lower = [chars lowercaseString];
        if (getenv("LUMEN_DESKTOP") && (mods & NSCommandKeyMask) && [lower isEqual:@"q"]) {
            [NSApp terminate:self];
            return YES;
        }
        if ([lower isEqual:@"l"]) { [self beginPathEdit:self]; return YES; }

        if (editingText) {
            NSTextView *ed = (NSTextView *)firstResp;
            if ([lower isEqual:@"c"] && shifted) { [self copyPath:self]; return YES; }
            if ([lower isEqual:@"c"]) { [ed copy:self]; return YES; }
            if ([lower isEqual:@"x"]) { [ed cut:self]; return YES; }
            if ([lower isEqual:@"v"]) { [ed paste:self]; return YES; }
            if ([lower isEqual:@"a"]) { [ed selectAll:self]; return YES; }
            return [super performKeyEquivalent:event];
        }

        if ([lower isEqual:@"c"]) {
            if (shifted) [self copyPath:self];
            else [self copy:self];
            return YES;
        }
        if ([lower isEqual:@"x"]) { [self cut:self]; return YES; }
        if ([lower isEqual:@"v"]) { [self paste:self]; return YES; }
        if ([lower isEqual:@"a"]) { [self selectAll:self]; return YES; }
        if ([lower isEqual:@"h"]) { [self toggleHiddenFiles:self]; return YES; }
        if ([lower isEqual:@"n"] && shifted) { [self createNewFolder:self]; return YES; }
        if ([lower isEqual:@"t"]) { [self newTab:self]; return YES; }
        if ([lower isEqual:@"w"]) { [self closeTab:self]; return YES; }
        if ([lower isEqual:@"i"]) { [self toggleInspector:self]; return YES; }
        if ([lower isEqual:@"d"]) {
            if (shifted) [self duplicateSelected:self];
            else [self togglePinFavorite:self];
            return YES;
        }
        if ([lower isEqual:@"f"]) {
            if (shifted) [self searchSubfolders:self];
            else [self searchFolder:self];
            return YES;
        }
        if ([lower isEqual:@"1"]) { [self switchViewMode:ViewList]; return YES; }
        if ([lower isEqual:@"2"]) { [self switchViewMode:ViewGrid]; return YES; }
        if ([lower isEqual:@"3"]) { [self switchViewMode:ViewColumns]; return YES; }
        if ([lower isEqual:@"["]) { [self step:-1]; return YES; }
        if ([lower isEqual:@"]"]) { [self step:1]; return YES; }
        if ([lower isEqual:@"y"]) { [self toggleQuickLook:self]; return YES; }
        if (!shifted && [chars characterAtIndex:0] == NSUpArrowFunctionKey) {
            [self goUp:self];
            return YES;
        }
        if ([chars characterAtIndex:0] == NSTabCharacter) {
            if (shifted) [self previousTab:self];
            else [self nextTab:self];
            return YES;
        }
    }
    return [super performKeyEquivalent:event];
}

- (void)scrollSelectionIntoView:(NSUInteger)index
{
    FilesTab *tab = [self activeTab];
    if (!tab) return;
    CGFloat top = [self contentTop];
    if (tab->viewMode == ViewColumns) {
        NSString *path = [[self currentPath] stringByResolvingSymlinksInPath];
        CGFloat offset = [self columnOffsetForPath:path];
        CGFloat row = index * 34;
        CGFloat visible = NSHeight([self bounds]) - top - Footer - 32;
        [self setColumnOffset:MAX(0, MIN(row, MAX(offset, row + 31 - visible))) forPath:path];
        return;
    }
    BOOL gridView = (tab->viewMode == ViewGrid);
    NSRect r = [self itemRect:index];
    tab->scrollOffset += MAX(0, NSMaxY(r) - NSHeight([self bounds]) + Footer);
    tab->scrollOffset -= MAX(0, top + (gridView ? 1 : 34) - NSMinY(r));
    tab->scrollOffset = MAX(0, tab->scrollOffset);
}

- (void)keyDown:(NSEvent *)event
{
    NSString *chars = [event charactersIgnoringModifiers];
    if (![chars length]) return;
    unichar c = [chars characterAtIndex:0];
    FilesTab *tab = [self activeTab];
    FilesViewMode vm = tab ? tab->viewMode : ViewList;

    NSUInteger mods = [event modifierFlags];
    BOOL shifted = (mods & NSShiftKeyMask) != 0;

    if ([contextMenuItems count] > 0) {
        if (c == 0x1b) { [self dismissContextMenu]; return; }
        if (c == NSCarriageReturnCharacter || c == NSEnterCharacter) {
            if (contextMenuHoverIndex >= 0) [self invokeContextMenuIndex:contextMenuHoverIndex];
            else [self dismissContextMenu];
            return;
        }
        if (c == NSUpArrowFunctionKey || c == NSDownArrowFunctionKey) {
            NSInteger count = (NSInteger)[contextMenuItems count];
            NSInteger dir = (c == NSDownArrowFunctionKey) ? 1 : -1;
            NSInteger cur = contextMenuHoverIndex;
            for (NSInteger step = 0; step < count; step++) {
                cur = (cur + dir + count) % count;
                NSDictionary *e = [contextMenuItems objectAtIndex:(NSUInteger)cur];
                if (![[e objectForKey:@"separator"] boolValue] && [[e objectForKey:@"enabled"] boolValue]) {
                    contextMenuHoverIndex = cur;
                    [self setNeedsDisplay:YES];
                    break;
                }
            }
            return;
        }
        [self dismissContextMenu];
        return;
    }

    if (c == 0x1b) {
        if (previewWindow && [previewWindow isVisible]) { [self quickLookClose]; return; }
        if (pathEditing) { [self endPathEditAndFocusSelf:YES]; return; }
        if (renamingPath) { [self endRenameAndFocusSelf:YES]; return; }
        if ([[searchField stringValue] length] > 0) { [self clearSearch:self]; return; }
        if (clipboardIsCut && [clipboardPaths count]) {
            [clipboardPaths removeAllObjects];
            clipboardIsCut = NO;
            [self setNeedsDisplay:YES];
            return;
        }
        return;
    }

    if (c == NSF2FunctionKey) {
        [self beginRenameSelected:self];
        return;
    }

    if (c == NSDeleteFunctionKey) {
        if (shifted) [self deleteSelectedPermanently:self];
        else [self trashSelected:self];
        return;
    }

    if (c == NSLeftArrowFunctionKey) {
        if (vm == ViewColumns) {
            [self goUp:self];
            return;
        }
        if (vm == ViewGrid && selection && [items count]) {
            NSUInteger i = [items indexOfObject:selection];
            if (i != NSNotFound && i > 0) {
                if (shifted) [self selectNodeAtIndex:i - 1 extend:YES toggle:NO];
                else [self select:[items objectAtIndex:i - 1]];
                [self scrollSelectionIntoView:i - 1];
                return;
            }
        }
        [self step:-1];
        return;
    }

    if (c == NSRightArrowFunctionKey) {
        if (vm == ViewColumns) {
            if (selection && [selection isDirectory]) {
                NSString *target = [[[selection path] copy] autorelease];
                [self navigate:target record:YES];
                if ([items count]) [self select:[items objectAtIndex:0]];
            } else if (!selection && [items count]) {
                [self select:[items objectAtIndex:0]];
            }
            return;
        }
        if (vm == ViewGrid && selection && [items count]) {
            NSUInteger i = [items indexOfObject:selection];
            if (i != NSNotFound && i + 1 < [items count]) {
                if (shifted) [self selectNodeAtIndex:i + 1 extend:YES toggle:NO];
                else [self select:[items objectAtIndex:i + 1]];
                [self scrollSelectionIntoView:i + 1];
                return;
            }
        }
        [self step:1];
        return;
    }

    if (c == NSDeleteCharacter || c == NSBackspaceCharacter) {
        [self goUp:self];
        return;
    }

    if (c == NSUpArrowFunctionKey && (mods & (NSCommandKeyMask | NSControlKeyMask)) && !shifted) {
        [self goUp:self];
        return;
    }

    if (c == NSUpArrowFunctionKey || c == NSDownArrowFunctionKey) {
        [self moveSelectionByRow:(c == NSUpArrowFunctionKey ? -1 : 1) extend:shifted];
        return;
    }

    if (c == ' ') {
        [self toggleQuickLook:self];
        return;
    }
    if (c == NSCarriageReturnCharacter || c == NSEnterCharacter) {
        [self openSelected:self];
        return;
    }
    if ((c == 'f' || c == 'F') && ([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask))) {
        if ([event modifierFlags] & NSShiftKeyMask) [self searchSubfolders:self];
        else [self searchFolder:self];
        return;
    }
    [super keyDown:event];
}

@end

static id noDesktop(id self, SEL command) { return nil; }
static void skip(id self, SEL command) {}
static void resizeViewer(id self, SEL command, NSNotification *note)
{
    NSView *content = [[note object] contentView];
    // The shared viewport keeps the stock viewer inside its document.
    if ([content isKindOfClass:[NSScrollView class]])
        content = [[[(NSScrollView *)content documentView] subviews] firstObject];
    for (NSView *child in [content subviews]) {
        if ([child isKindOfClass:[FilesDemo class]]) {
            [child setFrame:[content bounds]];
            [child setNeedsDisplay:YES];
        }
    }
}
static BOOL quitAfterLastWindow(id self, SEL command, NSApplication *app) { return YES; }

static void installMenu(id self, SEL command)
{
    // The desktop installs the full menu after creating the viewer.
    if (getenv("LUMEN_DESKTOP")) return;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"GWorkspace"] autorelease];
    [menu addItemWithTitle:@"Quit GWorkspace" action:@selector(terminate:) keyEquivalent:@"q"];
    [NSApp setMainMenu:menu];
}

static void showStudio(id manager, SEL command)
{
    FSNode *root = [NSClassFromString(@"FSNode") nodeWithPath:navigationRoot()];
    id viewer = [manager viewerForNode:root showType:3 showSelection:NO forceNew:NO withKey:nil];
    NSWindow *win = [viewer win];
    // GWorkspace maps the stock viewer before our layout is ready. Create the
    // native toplevel again with the final size and unified title.
    if (getenv("LUMEN_NATIVE")) [win orderOut:nil];
    NSView *content = [win contentView];
    // Keep the native node view in its scroll hierarchy so the viewer can
    // handle file notifications and sync its selection and folder state.
    for (NSView *subview in [content subviews]) [subview setHidden:YES];
    [win setMinSize:NSMakeSize(750, 440)];
    [win setResizeIncrements:NSMakeSize(1, 1)];
    [win setContentSize:NSMakeSize(1110, 645)];
    [win setTitle:getenv("LUMEN_DESKTOP") ? @"Files" : @"GWorkspace"];
    FilesDemo *view = [[[FilesDemo alloc] initWithFrame:[content bounds] viewer:viewer] autorelease];
    [view setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [content addSubview:view];
    if (LMHeaderClass()) [view installCommands];
    [LMHeaderClass() attachTo:view title:@"Files" menuX:166];
    [win setInitialFirstResponder:view];
    [win makeFirstResponder:view];
    [win center];
    [win makeKeyAndOrderFront:nil];
}

static void hook(Class c, SEL action, IMP impl)
{
    Method method = class_getInstanceMethod(c, action);
    if (method) method_setImplementation(method, impl);
    else NSLog(@"GWorkspace demo could not find %@", NSStringFromSelector(action));
}

@implementation FilesDemo (Plugin)
+ (void)load
{
    Class app = NSClassFromString(@"GWorkspace");
    if (!app) return;
    hook(app, @selector(createMenu), (IMP)installMenu);
    hook(app, @selector(initializeWorkspace), (IMP)skip);
    class_addMethod(app, @selector(applicationShouldTerminateAfterLastWindowClosed:), (IMP)quitAfterLastWindow,
                    @encode(BOOL)[0] == 'C' ? "C@:@" : "c@:@");
    hook(object_getClass(NSClassFromString(@"GWDesktopManager")), @selector(desktopManager), (IMP)noDesktop);
    hook(NSClassFromString(@"GWViewersManager"), @selector(showViewers), (IMP)showStudio);
    hook(NSClassFromString(@"GWViewer"), @selector(windowDidResize:), (IMP)resizeViewer);
}
@end
