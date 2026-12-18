// SPDX-License-Identifier: GPL-2.0-or-later
// Presentation for the Debian GWorkspace viewer in the Lumen demo.
#define _GNU_SOURCE
#import "../kit/LumenKit.h"
#import <FSNode.h>
#import <objc/runtime.h>
#import "../kit/LumenSelection.inc"
#import "../kit/LumenAccessibleCollection.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenTableColumns.inc"
#import "../kit/LumenTransition.inc"
#import "../kit/LumenBeside.inc"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenForm.inc"
#import "FilesTypes.inc"
#import "FilesTransfer.inc"
#import "FilesActivity.inc"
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

@interface NSObject (FilesDragModifiers)
- (NSUInteger)lumenDraggingModifierFlags;
@end

@interface FilesDemo : NSView <NSTextFieldDelegate, LMAccessibleCollection, LMTransitionLayout>
{
    id viewer;
    NSMutableArray *tabs;
    NSUInteger activeTabIndex;
    NSMutableArray *favoritePaths;
    NSString *dragFavorite;
    BOOL reordering;
    NSUInteger insertion;
    CGFloat sidebarOffset;
    BOOL inspectorVisible, showTime;
    LMTableColumns *listColumns;
    LMBarButton *columnButton;
    NSString *resizingColumn;
    CGFloat resizeX, resizeWidth;
    LMTransition *inspectorMotion;
    LMSegmentMark viewMark;
    CGFloat inspectorProgress;
    BOOL showTabBar;
    BOOL showHidden;
    BOOL restoreTabs;

    NSArray *items;
    FSNode *selection;
    LMSelection *collection;
    NSInteger pendingStep;
    NSString *failedPath;
    BOOL secondary;
    NSTimer *driveTimer;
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

    NSArray *reviewedDeletion;
    NSString *renameStamp;
    NSString *contextTargetPath;

    LMBarButton *locationsButton, *modeButton;
    LMBarMark *tabMark;
    BOOL compactInspector;
    CGFloat previousWidth;
    BOOL pendingCollapse;
    BOOL dragArmed;
    NSPoint dragStart;
    NSString *dragCandidatePath;


    FilesDropTargetKind dropTargetKind;
    NSString *dropTargetPath;
    NSString *dropHint;
    NSString *favoriteDropHeading; // Short action label when the full hint does not fit.
    BOOL dropMove;
    NSRect dropTargetRect;

    NSString *statusMessage;
    NSTimer *statusTimer;
    NSUInteger remoteNavigation;
    NSOperationQueue *directoryReads;
}
- (id)initWithFrame:(NSRect)frame viewer:(id)controller;
- (void)refresh;
- (CGFloat)scrollLimit;
- (void)showStatus:(NSString *)message;
- (void)selectNodeAtIndex:(NSUInteger)idx extend:(BOOL)extend toggle:(BOOL)toggle;
- (void)syncSelection;
- (void)collectionChanged;
- (void)restoreVisit:(NSDictionary *)visit;
- (NSDictionary *)visit;
- (NSRect)itemRect:(NSUInteger)i;
- (LMCollectionLayout)collectionLayout;
- (void)openNewTabAtPath:(NSString *)path;
- (void)installCommands;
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
- (void)revealFile:(NSString *)target;
- (void)consumeReveal;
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

- (NSRect)pathBarRectForWidth:(CGFloat)width;
- (void)completePathInput;
- (void)copyPathString:(NSString *)text label:(NSString *)label;
- (BOOL)hasClipboardFiles;
- (void)revealFocus;
- (BOOL)isPathCut:(NSString *)path;
- (void)layoutControls;
- (CGFloat)contentTop;
- (CGFloat)bodyWidth;
- (void)chooseColumns:(id)sender;
- (void)loadList:(NSDictionary *)saved;
- (void)loadFavorites;
- (void)showActivity:(id)sender;
- (void)favoritesChanged:(NSNotification *)note;
- (void)drawDropOutline:(NSRect)rect radius:(CGFloat)radius;
- (NSArray *)locationNames;
- (NSString *)favoriteName:(NSString *)path;
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event;
- (void)openBesidePath:(NSString *)path;
- (NSRect)tabRectAtIndex:(NSUInteger)idx width:(CGFloat)width;
- (void)quickLookClose;
- (void)transfer:(NSArray *)paths to:(NSString *)folder move:(BOOL)move origin:(NSString *)origin;
@end

static void fileSelection(NSRect rect, BOOL selected, BOOL focused, LMPalette palette)
{
    LMCollectionDrawSelection(rect,selected,focused,palette);
    if (selected) {
        [LMRawColor(palette.accentFocus) setFill];
        NSRectFill(NSMakeRect(NSMinX(rect)+LMStrokeFocusGap,NSMidY(rect)-LMSpace2,LMStrokeFocus,LMSpace4));
    }
}

static void tileLabel(NSString *label, NSRect tile, CGFloat offset, CGFloat size, BOOL bold, int color)
{
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(size,bold) forKey:NSFontAttributeName];
    CGFloat width = MIN(NSWidth(tile)-16,ceil([label sizeWithAttributes:attrs].width));
    LMLabel(label,floor(NSMidX(tile)-width/2),NSMinY(tile)+offset,width,size,bold,color);
}

@implementation FilesDemo

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return [super becomeFirstResponder]; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return [super resignFirstResponder]; }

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

#import "FilesWindows.inc"

- (CGFloat)contentTop
{
    return [self toolbarHeight] + [self tabBarHeight];
}

- (CGFloat)inspectorWidth
{
    return round(inspectorProgress * Preview);
}

- (void)transition:(LMTransition *)change layoutAtProgress:(CGFloat)progress
{
    inspectorProgress = progress;
    [self layoutControls];
    [self setNeedsDisplay:YES];
    if (![change isRunning]) {
        [self ensureColumnVisible];
        [self revealFocus];
        [self collectionChanged];
    }
}

- (CGFloat)bodyWidth
{
    return NSWidth([self bounds]) - [self navigationWidth] - (NSWidth([self bounds]) >= 875 ? [self inspectorWidth] : 0);
}

- (NSUInteger)columns
{
    return MAX(2, (NSUInteger)(([self bodyWidth] - 24) / 120));
}

- (void)persistState
{
    if (secondary || ![self shouldPersist]) return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:favoritePaths forKey:@"LumenFilesFavorites"];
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
    if (secondary || ![self shouldPersist]) return;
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
            if (s >= SortByName && s <= SortByGroup) initialTab->sortKey = (FilesSortKey)s;
        } else if (fallbackDict) {
            NSNumber *sk = [fallbackDict objectForKey:@"sortKey"];
            if ([sk isKindOfClass:[NSNumber class]]) {
                int s = [sk intValue];
                if (s >= SortByName && s <= SortByGroup) initialTab->sortKey = (FilesSortKey)s;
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
                if (s >= SortByName && s <= SortByGroup) tab->sortKey = (FilesSortKey)s;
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
    LMAnnounce(self,message);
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
    secondary = controller == nil;
    inspectorVisible = YES;
    showTabBar = NO;
    showHidden = NO;
    restoreTabs = NO;
    favoritePaths = [NSMutableArray new];
    if (!secondary) [self loadFavorites];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(favoritesChanged:)
        name:@"FilesFavoritesChanged" object:nil];
    collection = [LMSelection new];
    [FilesActivity shared];
    tabs = [[NSMutableArray alloc] initWithObjects:
        [[[FilesTab alloc] initWithPath:documentsRoot()] autorelease], nil];
    activeTabIndex = 0;
    if (installedSession()) {
        updateDriveRoots();
        driveTimer = [NSTimer scheduledTimerWithTimeInterval:3 target:self selector:@selector(checkDrives:)
            userInfo:nil repeats:YES];
    }
    if (!secondary) [self loadPersistedState];
    [self loadList:[self shouldPersist] ? [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"LumenFilesListColumns"] : nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(columnsChanged:)
        name:@"FilesListChanged" object:nil];
    inspectorMotion = [[LMTransition alloc] initWithMotion:LMMotionValue];
    [inspectorMotion setLayoutDelegate:self];
    columnButton = [self barButton:@selector(chooseColumns:)];
    locationsButton = [self barButton:@selector(locations:)];
    modeButton = [self barButton:@selector(chooseMode:)];
    tabMark = [[[LMBarMark alloc] initWithFrame:[self bounds]] autorelease];
    [self addSubview:tabMark];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(seatFocus:) name:@"LumenKeyboardFocus" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(becameKey:) name:NSWindowDidBecomeKeyNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(ownerClosing:) name:NSWindowWillCloseNotification object:nil];

    searchField = [[LMBarField alloc] initWithFrame:NSMakeRect(NSWidth(frame) - 172, 22, 132, 21)];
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

    pathField = [[LMBarField alloc] initWithFrame:NSMakeRect([self navigationWidth] + 152, 22, 240, 21)];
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

    inlineEditField = [[LMBarField alloc] initWithFrame:NSMakeRect([self navigationWidth] + 60, 100, 180, 22)];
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
        name:@"FilesMutationFinished" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(filesChanged:)
        name:@"GWFileWatcherFileDidChangeNotification" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearanceChanged:)
        name:LMAppearanceDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearanceChanged:)
        name:@"GSThemeDidActivateNotification" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearanceChanged:)
        name:NSSystemColorsDidChangeNotification object:nil];

    [inspectorMotion setExpanded:NSWidth([self bounds]) >= 875 && inspectorVisible animated:NO];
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
    [inspectorMotion stop]; [inspectorMotion setLayoutDelegate:nil]; [inspectorMotion release];
    [listColumns release];
    [directoryReads release];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (titleTrackTag) [self removeTrackingRect:titleTrackTag];
    [statusTimer invalidate];
    [statusMessage release];
    [tabs release];
    [favoritePaths release]; [dragFavorite release];
    [selection release];
    [collection release];
    [failedPath release];
    [items release];
    [thumbnail release];
    [textSnippet release];
    [mediaArtist release];
    [dragCandidatePath release];
    [dropTargetPath release]; [dropHint release]; [favoriteDropHeading release];
    [renamingPath release];
    [reviewedDeletion release]; [renameStamp release];
    [contextTargetPath release];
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

    if (tab && tab->viewMode != ViewColumns) tab->scrollOffset = MIN(tab->scrollOffset,[self scrollLimit]);
    [collection publish:[items valueForKey:@"path"]];
    [self syncSelection];
    [self updateTitleTrackingRect];
    [self layoutControls];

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
    [self layoutControls];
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
    if (![tab->searchQuery length] && [[searchField stringValue] length]) {
        [tab->beforeSearch release]; tab->beforeSearch = [[self visit] retain];
    }
    if (![[searchField stringValue] length] && tab->beforeSearch) {
        [self restoreVisit:tab->beforeSearch];
        return;
    }
    tab->scrollOffset = 0;
    [collection setIndexes:[NSIndexSet indexSet]];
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
    if (w >= 875) compactInspector = NO;
    [inspectorMotion setExpanded:w >= 875 ? inspectorVisible : compactInspector animated:NO];
    [searchField setFrameOrigin:NSMakePoint(w - 172, 22)];
    if (pathEditing) {
        NSRect pr = [self pathBarRectForWidth:w];
        [pathField setFrame:NSMakeRect(NSMinX(pr) + 32, NSMinY(pr)+7, MAX(60, NSWidth(pr) - 64), 21)];
    }
    if (renamingPath) {
        [self endRenameAndFocusSelf:NO];
    }
    [self layoutControls];
    if ([tabs count]) {
        FilesTab *tab = [self activeTab];
        if (tab->viewMode != ViewColumns) tab->scrollOffset = MIN(tab->scrollOffset,[self scrollLimit]);
        [self favoritesChanged:nil];
        [self revealFocus];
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
    if (tab && tab->beforeSearch) [self restoreVisit:tab->beforeSearch];
    else [self refresh];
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
    return node && [[collection selectedKeys] containsObject:[node path]];
}

- (NSArray *)selectedNodes
{
    return [items objectsAtIndexes:[collection indexes]];
}

- (void)collectionChanged
{
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}

- (void)syncSelection
{
    NSUInteger i = [collection focusIndex];
    FSNode *node = i < [items count] ? [items objectAtIndex:i] : nil;
    if (![self isNodeSelected:node]) node = [[self selectedNodes] firstObject];
    [node retain]; [selection release]; selection = node;
    [thumbnail release]; thumbnail = nil;
    [textSnippet release]; textSnippet = nil;
    textLineCount = 0;
    mediaProbeGeneration++;
    mediaDuration = 0.0;
    mediaWidth = 0;
    mediaHeight = 0;
    mediaThumbnailIsVideo = NO;
    [mediaArtist release]; mediaArtist = nil;

    if (node && [[collection selectedKeys] count] <= 1) {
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
    [self collectionChanged];
}

- (void)select:(FSNode *)node
{
    NSUInteger index = node ? [[collection keys] indexOfObject:[node path]] : NSNotFound;
    [collection setIndexes:index == NSNotFound ? [NSIndexSet indexSet] : [NSIndexSet indexSetWithIndex:index]];
    [self syncSelection];
}

- (void)selectNodeAtIndex:(NSUInteger)idx extend:(BOOL)extend toggle:(BOOL)toggle
{
    if (![collection selectIndex:idx extend:extend toggle:toggle]) return;
    [self syncSelection];
    if (getenv("LUMEN_FILES_TEST") && [[collection selectedKeys] count] > 1) {
        NSLog(@"FilesSelect: count=%lu", (unsigned long)[[collection selectedKeys] count]);
    }
}

- (void)selectAll:(id)sender
{
    if (![items count]) return;
    [collection setIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0,[items count])]];
    [self syncSelection];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesSelect: all count=%lu", (unsigned long)[[collection selectedKeys] count]);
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
        [failedPath release]; failedPath = [path copy];
        [self showStatus:@"Could not open Drive. Check connection and retry in Go."];
        return;
    }
    [self showStatus:nil];
    [self enterDirectory:path record:[[job objectAtIndex:1] boolValue]];
}

- (void)navigate:(NSString *)path record:(BOOL)record
{
    if (record) pendingStep = 0;
    path = [[path retain] autorelease];
    if (failedPath) [self showStatus:nil];
    [failedPath release]; failedPath = nil;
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

- (NSDictionary *)visit
{
    FilesTab *t = [self activeTab];
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [[collection copy] autorelease], @"selection", t->searchQuery, @"query",
        [NSNumber numberWithInteger:t->viewMode], @"view",
        [NSNumber numberWithBool:t->searchRecursive], @"recursive",
        [NSNumber numberWithDouble:t->scrollOffset], @"scroll",
        [NSNumber numberWithInteger:t->sortKey], @"sort",
        [NSNumber numberWithBool:t->sortAscending], @"ascending",
        [[t->columnOffsets copy] autorelease], @"columns", t->beforeSearch, @"before", nil];
}

- (void)rememberVisit
{
    FilesTab *t = [self activeTab];
    [t->visits setObject:[self visit] forKey:[NSNumber numberWithInteger:t->historyIndex]];
}

- (void)restoreVisit:(NSDictionary *)visit
{
    FilesTab *t = [self activeTab];
    [visit retain];
    [collection release];
    collection = visit ? [[visit objectForKey:@"selection"] copy] : [LMSelection new];
    [t->beforeSearch release]; t->beforeSearch = [[visit objectForKey:@"before"] retain];
    t->scrollOffset = [[visit objectForKey:@"scroll"] doubleValue];
    t->searchRecursive = [[visit objectForKey:@"recursive"] boolValue];
    if (visit) {
        t->viewMode = [[visit objectForKey:@"view"] integerValue];
        t->sortKey = [[visit objectForKey:@"sort"] integerValue];
        t->sortAscending = [[visit objectForKey:@"ascending"] boolValue];
        [t->columnOffsets setDictionary:[visit objectForKey:@"columns"]];
    }
    suppressSearchNotify = YES;
    [searchField setStringValue:[visit objectForKey:@"query"] ?: @""];
    suppressSearchNotify = NO;
    [visit release];
    [self refresh];
    [self ensureColumnVisible];
}

- (void)enterDirectory:(NSString *)path record:(BOOL)record
{
    if (![path length]) return;
    [self endPathEditAndFocusSelf:NO];
    [self endRenameAndFocusSelf:NO];
    NSString *real = [[[path stringByResolvingSymlinksInPath] copy] autorelease];
    if (!isInsideRoot(real)) return;
    FSNode *node = [NSClassFromString(@"FSNode") nodeWithPath:real];
    if (![node isValid] || ![node isDirectory] || access([real fileSystemRepresentation], R_OK|X_OK)) {
        [failedPath release]; failedPath = [real copy];
        [self showStatus:[NSString stringWithFormat:@"Cannot open %@. Retry in Go.", [real lastPathComponent]]];
        return;
    }
    FilesTab *tab = [self activeTab];
    [self rememberVisit];
    if (tab) {
        if (record && ![real isEqual:tab->currentPath]) {
            NSUInteger removeAt = tab->historyIndex + 1;
            if (removeAt < [tab->history count]) {
                for (NSNumber *key in [tab->visits allKeys])
                    if ([key unsignedIntegerValue] >= removeAt) [tab->visits removeObjectForKey:key];
                [tab->history removeObjectsInRange:NSMakeRange(removeAt, [tab->history count] - removeAt)];
            }
            [tab->history addObject:real];
            tab->historyIndex = (NSInteger)[tab->history count] - 1;
        }
        [tab->currentPath release];
        tab->currentPath = [real copy];
        if (!record) tab->historyIndex += pendingStep;
    }
    [[viewer nodeView] showContentsOfNode:node];
    [self restoreVisit:record ? nil : [tab->visits objectForKey:[NSNumber numberWithInteger:tab->historyIndex]]];
    [self persistState];
}

- (void)step:(NSInteger)delta
{
    FilesTab *tab = [self activeTab];
    if (!tab) return;
    NSInteger next = tab->historyIndex + delta;
    if (next < 0 || next >= (NSInteger)[tab->history count]) return;
    pendingStep = delta;
    [self navigate:[tab->history objectAtIndex:(NSUInteger)next] record:NO];
}

// --- Tabs ---

- (void)selectTabAtIndex:(NSUInteger)index
{
    if (index >= [tabs count] || index == activeTabIndex) return;
    [self rememberVisit];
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
    [self restoreVisit:[tab->visits objectForKey:[NSNumber numberWithInteger:tab->historyIndex]]];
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
    [self rememberVisit];
    remoteNavigation++;
    [tabs insertObject:created atIndex:insertIdx];
    activeTabIndex = insertIdx;
    [[viewer nodeView] showContentsOfNode:[NSClassFromString(@"FSNode") nodeWithPath:real]];
    [self restoreVisit:nil];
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
    [self rememberVisit];
    remoteNavigation++;
    [tabs removeObjectAtIndex:index];
    if (activeTabIndex >= [tabs count]) activeTabIndex = [tabs count] - 1;
    else if (index < activeTabIndex) activeTabIndex--;
    FilesTab *tab = [self activeTab];
    [[viewer nodeView] showContentsOfNode:[NSClassFromString(@"FSNode") nodeWithPath:tab->currentPath]];
    [self restoreVisit:[tab->visits objectForKey:[NSNumber numberWithInteger:tab->historyIndex]]];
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

#import "FilesFavorites.inc"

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
    CGFloat total = [self navigationWidth] + 40;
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
        CGFloat used = [self navigationWidth] + 40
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

    CGFloat x = [self navigationWidth] + 40;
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
    CGFloat x = MIN([self navigationWidth] + 128 + titleW + 14, w - 538);
    return NSMakeRect(x, 18, 158, 27);
}

- (NSRect)titleHitRectForWidth:(CGFloat)width
{
    NSString *query = [searchField stringValue] ?: @"";
    CGFloat x = [self navigationWidth] + 16;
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
    if ([self compactBar]) return NSMakeRect([self navigationWidth]+8,63,width-[self navigationWidth]-16,LMSizeTarget);
    CGFloat left = [self navigationWidth] + 120;
    CGFloat right = width - 383;
    return NSMakeRect(left, 15, MAX(52, right - left), 33);
}

- (NSRect)pathBarCopyRectForWidth:(CGFloat)width
{
    NSRect pr = [self pathBarRectForWidth:width];
    return NSMakeRect(NSMaxX(pr) - 30, NSMinY(pr)+3, 26, 27);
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
    CGFloat avail = width - [self navigationWidth] - 34;
    CGFloat tabW = MIN(220, MAX(84, floor(avail / (CGFloat)count)));
    NSInteger start = MAX(0,(NSInteger)activeTabIndex+1-MAX(1,(NSInteger)floor(avail/tabW)));
    CGFloat x = [self navigationWidth] + ((NSInteger)idx - start) * tabW;
    if (x < [self navigationWidth] || x+tabW > width-34) return NSZeroRect;
    return NSMakeRect(x, [self toolbarHeight], tabW, TabBarHeight);
}

- (NSRect)tabPlusRectForWidth:(CGFloat)width
{
    return NSMakeRect(width - 34, [self toolbarHeight], 34, TabBarHeight);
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

- (void)drawToolbar:(CGFloat)width
{
    FilesTab *tab = [self activeTab];
    FilesViewMode vm = tab ? tab->viewMode : ViewList;
    NSString *query = [searchField stringValue] ?: @"";

    LMFill(NSMakeRect([self navigationWidth], 0, width - [self navigationWidth], [self toolbarHeight]), 0xf9fbfd, 0);
    LMFill(NSMakeRect([self navigationWidth], [self toolbarHeight] - 1, width - [self navigationWidth], 1), Border, 0);
    if ([self compactBar]) { [self drawCompactBar:width]; return; }

    CGFloat x = [self navigationWidth] + 16;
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
    NSRect track = NSMakeRect(width-301,15,89,33);
    LMFill(track,0xeaf0f7,8);
    CGFloat pillX = (vm == ViewColumns) ? (width - 299) : (vm == ViewGrid ? (width - 241) : (width - 269));
    LMFill(LMSegmentMarkRect(&viewMark,self,track,NSMakeRect(pillX,17,27,29)),0xffffff,6);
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

    LMFill(NSMakeRect([self navigationWidth], [self toolbarHeight], width - [self navigationWidth], tbh), 0xf1f4f9, 0);
    LMFill(NSMakeRect([self navigationWidth], [self toolbarHeight] + tbh - 1, width - [self navigationWidth], 1), Border, 0);

    for (NSUInteger i = 0; i < [tabs count]; i++) {
        FilesTab *tab = [tabs objectAtIndex:i];
        NSRect r = [self tabRectAtIndex:i width:width];
        if (NSIsEmptyRect(r)) continue;
        BOOL active = (i == activeTabIndex);
        if (active) {
            LMFill(NSMakeRect(NSMinX(r), NSMinY(r), NSWidth(r), NSHeight(r)), 0xffffff, 0);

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

#import "FilesCollection.inc"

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

#import "FilesList.inc"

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
    NSRectClip(NSMakeRect([self navigationWidth], top, bw, bodyH));

    for (NSUInteger c = 0; c < [colPaths count]; c++) {
        NSString *dirPath = [colPaths objectAtIndex:c];
        CGFloat colX = [self navigationWidth] + c * colW - scrollX;
        if (colX + colW < [self navigationWidth] || colX > [self navigationWidth] + bw) continue;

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
                fileSelection(rowR, YES, NO, LMPaletteCurrent());
            } else if (isAncestor) {
                LMFill(rowR, 0xeaf1fa, 6);
            }
            if ([[self window] firstResponder] == self && [[collection focusedKey] isEqual:nodeReal])
                LMCollectionDrawSelection(rowR,NO,YES,LMPaletteCurrent());
            if (dropTargetKind == DropTargetFolder && [dropTargetPath isEqual:nodeReal] && NSIntersectsRect(rowR, dropTargetRect)) {
                [self drawDropOutline:rowR radius:6];
            }

            nodeIcon(node, NSMinX(rowR) + 6, NSMinY(rowR) + 5.5, 20);
            if (!isRenaming) {
                CGFloat textMaxW = NSWidth(rowR) - ([node isDirectory] ? 52 : 36);
                int color = !isCurrentHighlight && (isCut || isHidden) ? Muted : Ink;
                LMLabel(displayNodeName(node),NSMinX(rowR)+32,NSMinY(rowR)+7,textMaxW,12,isCurrentHighlight || isAncestor,color);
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
    NSArray *order = nil;
    if (!gridView) {
        [self layoutList];
        order = [listColumns visibleKeys];
        BOOL sorted = tab->sortKey == SortByName;
        LMLabel(@"Name", [self navigationWidth]+24,contentTop+10,[listColumns pinnedWidth]-32,11,YES,sorted ? Ink : Muted);
        if (sorted) [self drawSortIndicatorAtX:[self navigationWidth]+62 y:contentTop+13 ascending:tab->sortAscending];
        [self drawListFields:nil at:contentTop keys:order];
        if ([listColumns limit] > 0) {
            CGFloat area = w-[listColumns pinnedWidth]-LMSizeTarget, total = area+[listColumns limit];
            CGFloat x = [self navigationWidth]+[listColumns pinnedWidth]+area*[listColumns offset]/total;
            LMFill(NSMakeRect(x,contentTop+30,area*area/total,2),Blue,1);
        }
        LMLine([self navigationWidth] + 14, contentTop + 32, [self navigationWidth] + w - 14, contentTop + 32, Border, 1);
    }

    CGFloat top = contentTop + (gridView ? 1 : 34);
    NSRect paneRect = NSMakeRect([self navigationWidth], top, w, height - top - Footer);

    if (![self needsToDrawRect:paneRect]) return;
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(paneRect);

    if (dropTargetKind == DropTargetFolder && NSEqualRects(dropTargetRect, NSInsetRect(paneRect, 6, 6))) {
        [self drawDropOutline:dropTargetRect radius:10];
    }

    if (![items count]) {
        BOOL searching = [searchField.stringValue length] > 0;
        CGFloat left = [self navigationWidth] + 26, y = top + 34;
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
        if (!active && !gridView && i % 2 == 1) LMFill(r, 0xf7f9fc, LMRadiusSelection);
        fileSelection(r,active,[[self window] firstResponder] == self &&
            [[collection focusedKey] isEqual:nodeReal], LMPaletteCurrent());
        if (dropTargetKind == DropTargetFolder && [node isDirectory] &&
            [dropTargetPath isEqual:nodeReal] &&
            NSIntersectsRect(r, dropTargetRect)) {
            [self drawDropOutline:r radius:7];
        }
        int labelColor = !active && (isCut || isHidden) ? Muted : Ink;
        if (gridView) {
            nodeIcon(node, NSMidX(r) - 28, NSMinY(r) + 11, 56);
            if (!isRenaming) tileLabel(displayNodeName(node),r,77,12,active,labelColor);
            tileLabel(isCut ? @"Pending move" : kind(node),r,94,10,NO,Muted);
        } else {
            nodeIcon(node, [self navigationWidth] + 23, NSMinY(r) + 7, 27);
            if (!isRenaming) {
                NSString *label = displayNodeName(node);
                if (showRelFolder) {
                    NSString *parent = [[[node path] stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath];
                    if (![parent isEqual:curReal] && [parent hasPrefix:[curReal stringByAppendingString:@"/"]]) {
                        NSString *rel = [parent substringFromIndex:[curReal length] + 1];
                        label = [NSString stringWithFormat:@"%@  —  %@", [node name], rel];
                    }
                }
                CGFloat room = [listColumns pinnedWidth]-69;
                if (isCut) LMLabel(@"Pending move", [self navigationWidth]+61, NSMinY(r)+22, room, 11, NO, Muted);
                LMLabel(label,[self navigationWidth]+61,NSMinY(r)+(isCut ? 2 : 11),room,13,active,labelColor);
            }
            [self drawListFields:node at:NSMinY(r) keys:order];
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
    LMLabel(modifiedDate(inspected,!showTime,showTime), x + 100, rowY, Preview - 114, 12, NO, Ink);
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
    if ((!selection || [selection isDirectory]) && pinTarget && NSMaxY(secRect) <= height - Footer - 6) {
        BOOL pinned = [favoritePaths containsObject:pinTarget];
        LMFill(secRect, pinned ? 0xf2f4f8 : 0xdceafd, 7);
        NSString *pinTitle = pinned ? @"Remove from Favorites" : @"Add to Favorites";
        CGFloat pw = [pinTitle sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(12, YES) forKey:NSFontAttributeName]].width + 4;
        LMLabel(pinTitle, NSMidX(secRect) - pw / 2, NSMinY(secRect) + 6.5, pw, 12, YES, pinned ? Muted : 0x175da4);
    }
}

- (void)drawFooter:(CGFloat)width height:(CGFloat)height
{
    CGFloat y = height - Footer;
    LMFill(NSMakeRect([self navigationWidth], y, width - [self navigationWidth], Footer), 0xf8fafd, 0);
    LMLine([self navigationWidth], y, width, y, Border, 1);

    NSRect rootIconRect = NSMakeRect([self navigationWidth] + 13, y + 4, 24, Footer - 8);
    if (dropTargetKind == DropTargetFolder && [dropTargetPath isEqual:(driveRoot([self currentPath]) ?: navigationRoot())] &&
        NSIntersectsRect(rootIconRect, dropTargetRect)) {
        [self drawDropOutline:rootIconRect radius:5];
    }
    glyph(Folder, [self navigationWidth] + 17, y + 8, Blue);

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
    NSString *hint = dropHint;
    if (reordering && insertion != NSNotFound)
        hint = [NSString stringWithFormat:@"Reorder %@ in Favorites", [self favoriteName:dragFavorite]];
    if (hint || [statusMessage length]) {
        rightText = hint ?: statusMessage;
        rightColor = Blue;
    } else if (failedPath) {
        rightText = @"Folder unavailable · Go → Retry Opening Folder";
        rightColor = Blue;
    } else {
        rightText = [NSString stringWithFormat:@"%lu %@", (unsigned long)[items count], [items count] == 1 ? @"item" : @"items"];
        NSUInteger selCount = [[collection selectedKeys] count] ? [[collection selectedKeys] count] : (selection ? 1 : 0);
        if (!selCount && driveRoot([self currentPath])) {
            rightText = [rightText stringByAppendingString:@"  ·  Cloud storage"];
        }
        if (selCount > 0) {
            rightText = [rightText stringByAppendingFormat:@"  ·  %lu selected", (unsigned long)selCount];
        }
    }
    CGFloat rightW = [rightText sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11, hint || [statusMessage length] > 0) forKey:NSFontAttributeName]].width + 6;
    rightW = MIN(rightW,width-[self navigationWidth]-54);
    LMFill(NSMakeRect(width-20-rightW,y+1,rightW+20,Footer-1),0xf8fafd,0);
    LMLabel(rightText,width-15-rightW,y+7,rightW,11,hint || [statusMessage length] > 0,hint ? Ink : rightColor);
}

- (void)drawRect:(NSRect)dirty
{
    NSRect bounds = [self bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    LMFill(bounds, 0xffffff, 0);
    // Avoid entering an empty pane clip on partial redraws (e.g. the
    // search caret). Older Cairo backends lose it on a nested gsave.
    CGFloat nav = [self navigationWidth], top = [self contentTop];
    if (nav && [self needsToDrawRect:NSMakeRect(0,0,nav,h)]) [self drawSidebar:h];
    [self drawToolbar:w];
    [self drawTabBar:w];
    if ([self needsToDrawRect:NSMakeRect(nav,top,[self bodyWidth],h-top-Footer)]) [self drawItems:h];
    [self drawInspector:w+Preview-[self inspectorWidth] height:h];
    [self drawFooter:w height:h];
    if (renamingPath && !NSIsEmptyRect(renamingRect)) {
        LMFill(renamingRect, 0xffffff, 5);
        NSColor *rStroke = renameError ? LMRawColor(LMPaletteCurrent().critical) : LMColor(Blue);
        [rStroke setStroke];
        NSBezierPath *rPath = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(renamingRect, 0.5, 0.5) xRadius:5 yRadius:5];
        [rPath setLineWidth:1.5];
        [rPath stroke];
    }
}

// --- Header Hit Testing & Mouse Handling ---

- (BOOL)ownsHeaderPoint:(NSPoint)p
{
    if (p.y < 12 || p.y > 51) return NO;
    CGFloat w = NSWidth([self bounds]);
    if ([self compactBar]) return p.x >= LMLayoutNavigationMin;
    if ((p.x >= [self navigationWidth] && p.x < [self navigationWidth] + 113) || p.x >= w - 371) return YES;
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

    NSInteger colIdx = (NSInteger)floor((p.x - [self navigationWidth] + scrollX) / colW);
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

- (void)mouseUp:(NSEvent *)event
{
    if (resizingColumn) {
        resizingColumn = nil;
        [self saveList];
        return;
    }
    if (dragFavorite) {
        NSString *path = [dragFavorite autorelease]; dragFavorite = nil;
        NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
        if (reordering && insertion != NSNotFound && insertion == [self favoriteSlotAt:p]) {
            NSUInteger old = [favoritePaths indexOfObject:path];
            [self moveFavorite:path to:insertion - (old < insertion)];
        } else if (!reordering && [[self sidebarPathAt:p] isEqual:path]) [self navigate:path record:YES];
        reordering = NO;
        [self setNeedsDisplay:YES];
        return;
    }
    if (dragArmed && pendingCollapse) {
        NSUInteger index = [[collection keys] indexOfObject:dragCandidatePath];
        if (index != NSNotFound) [self selectNodeAtIndex:index extend:NO toggle:NO];
    }
    dragArmed = pendingCollapse = NO;
}

- (void)mouseDown:(NSEvent *)event
{
    pendingCollapse = NO;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    CGFloat top = [self contentTop];
    FilesTab *tab = [self activeTab];
    dragArmed = NO;
    [dragCandidatePath release]; dragCandidatePath = nil;

    if (pathEditing && p.y < [self toolbarHeight] && NSPointInRect(p, [self pathBarRectForWidth:w])) {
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

    if ([self compactBar] && p.y < [self toolbarHeight] && p.x >= [self navigationWidth]) {
        if (p.y >= 59) {
            if (p.x >= w-34) [self clearSearch:self];
            else [[self window] makeFirstResponder:searchField];
        } else if (p.x >= 288) [self beginPathEdit:self];
        else if (p.x >= 256) [self goUp:self];
        else if (p.x >= 224) [self step:1];
        else if (p.x >= 192) [self step:-1];
        return;
    }
    if (p.x < [self navigationWidth]) {
        NSString *path = [self sidebarPathAt:p];
        if (!path) return;
        if ([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask)) [self openNewTabAtPath:path];
        else if ([self favoriteSlotAt:p] != NSNotFound) {
            [dragFavorite release]; dragFavorite = [path copy];
            dragStart = p;
            reordering = NO;
        } else [self navigate:path record:YES];
        return;
    }

    // 2. Toolbar clicks
    if (p.y < [self toolbarHeight] && p.y >= 12 && p.y <= 51) {
        if (p.x < [self navigationWidth] + 47) { [self step:-1]; return; }
        if (p.x < [self navigationWidth] + 79) { [self step:1]; return; }
        if (p.x < [self navigationWidth] + 113) { [self goUp:self]; return; }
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
    if ([self tabBarHeight] > 0 && p.y >= [self toolbarHeight] && p.y < top) {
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
        if (p.x >= [self navigationWidth] + 12 && p.x < [self navigationWidth] + 38) {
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
    if ([self inspectorWidth] && p.x >= w - [self inspectorWidth]) {
        if ([inspectorMotion isRunning]) {
            if (!(NSWidth([self bounds]) >= 875 ? inspectorVisible : compactInspector)) return;
            w += Preview-[self inspectorWidth];
        }
        if ([[collection selectedKeys] count] <= 1) {
            NSRect qlRect = [self inspectorQuickLookRect:w height:h];
            if (NSPointInRect(p, qlRect)) {
                [self toggleQuickLook:self];
                return;
            }
            NSString *pinTarget = [self pinnableFolderPath];
            if ((!selection || [selection isDirectory]) && pinTarget && NSPointInRect(p, [self inspectorSecondaryActionRect:w height:h])) {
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
        [self layoutList];
        for (NSString *key in [listColumns visibleKeys]) {
            CGFloat edge = [listColumns originForKey:key]+[listColumns columnWidth:key];
            if (edge >= [listColumns pinnedWidth] && fabs(p.x-[self navigationWidth]-edge) <= LMSizeDividerHit/2) {
                // Keep the preceding columns still while the divider tracks the pointer.
                if (![key isEqual:@"name"]) [listColumns setWidth:[listColumns pinnedWidth] forKey:@"name"];
                resizingColumn = key;
                resizeWidth = [listColumns columnWidth:key];
                resizeX = p.x;
                return;
            }
        }
        NSString *key = [self listKeyAt:p.x];
        if (key) [self applySortKey:[listKeys() indexOfObject:key] toggleIfSame:YES];
        return;
    }

    if (p.y >= top + (vm == ViewGrid ? 1 : 34) && p.y < h - Footer) {
        NSUInteger mods = [event modifierFlags];
        BOOL toggleMod = (mods & (NSCommandKeyMask | NSControlKeyMask)) != 0;
        BOOL extendMod = (mods & NSShiftKeyMask) != 0;
        NSUInteger i = LMCollectionIndexAtPoint([self collectionLayout],p);
        if (i != NSNotFound) {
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
                if (![self isNodeSelected:node] || [[collection selectedKeys] count] <= 1) {
                    [self select:node];
                }
                pendingCollapse = [[collection selectedKeys] count] > 1;
                [self armDragForPath:nodePath atPoint:p];
                return;
        }
        [self select:nil];
    }
}

- (void)runContextCommand:(NSMenuItem *)item
{
    NSDictionary *binding = [item representedObject];
    if (![[binding objectForKey:@"directory"] isEqual:[self currentPath]] ||
        ![[binding objectForKey:@"selection"] isEqual:[collection selectedKeys]]) {
        [self showStatus:@"The selection changed. Open the menu again."];
        return;
    }
    SEL action = NSSelectorFromString([binding objectForKey:@"action"]);
    [self performSelector:action withObject:self];
}

- (void)addContextItemTo:(NSMenu *)list title:(NSString *)title shortcut:(NSString *)shortcut
                  action:(SEL)action enabled:(BOOL)enabled checked:(BOOL)checked destructive:(BOOL)destructive
{
    NSString *key = [shortcut hasPrefix:@"Ctrl+"] ? [[shortcut componentsSeparatedByString:@"+"] lastObject] : @"";
    if ([shortcut rangeOfString:@"Shift"].location == NSNotFound) key = [key lowercaseString];
    NSMenuItem *item = (id)[list addItemWithTitle:title action:@selector(runContextCommand:) keyEquivalent:key];
    [item setTarget:self];
    [item setEnabled:enabled];
    [item setState:checked ? NSOnState : NSOffState];
    [item setRepresentedObject:[NSDictionary dictionaryWithObjectsAndKeys:[self currentPath],@"directory",
        [[[collection selectedKeys] copy] autorelease],@"selection",NSStringFromSelector(action),@"action",nil]];
}

- (void)addContextSeparatorTo:(NSMenu *)list { [list addItem:[NSMenuItem separatorItem]]; }

- (NSMenu *)menuForEvent:(NSEvent *)event { return [self lumenContextMenuForEvent:event]; }
- (NSRect)lumenContextMenuAnchor
{
    return [self lumenAccessibilityFrameAtIndex:[collection focusIndex]];
}

- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event
{
    BOOL keyboard = [event type] == NSKeyDown;
    if (keyboard) [self revealFocus];
    NSRect focusRect = [self lumenContextMenuAnchor];
    NSPoint p = keyboard ? NSMakePoint(NSMidX(focusRect),NSMidY(focusRect)) :
        [self convertPoint:[event locationInWindow] fromView:nil];
    if (keyboard && NSIsEmptyRect(focusRect)) p = NSMakePoint([self navigationWidth]+1,[self contentTop]+32);
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    CGFloat top = [self contentTop];
    FilesTab *tab = [self activeTab];
    FilesViewMode vm = tab ? tab->viewMode : ViewList;

    if (pathEditing) [self endPathEditAndFocusSelf:NO];
    if (renamingPath) [self endRenameAndFocusSelf:NO];
    [[self window] makeFirstResponder:self];

    [contextTargetPath release];
    contextTargetPath = nil;

    if (!keyboard && vm == ViewList && p.x >= [self navigationWidth] &&
        p.x < [self navigationWidth]+[self bodyWidth] && p.y >= top && p.y < top+34) {
        [self layoutList];
        return [self listMenuFor:[self listKeyAt:p.x] ?: @"name"];
    }
    NSMenu *entries = [[[NSMenu alloc] initWithTitle:@"Files"] autorelease];
    [entries setAutoenablesItems:NO];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesContextMenu: open");
    if (p.x < [self navigationWidth]) {
        NSString *path = [self sidebarPathAt:p];
        if (path) {
            contextTargetPath = [path copy];
            [self addContextItemTo:entries title:@"Open in New Tab" shortcut:@"" action:@selector(openContextPathInNewTab:) enabled:YES checked:NO destructive:NO];
            [self addContextItemTo:entries title:@"Open Beside" shortcut:@"" action:@selector(openContextBeside:) enabled:YES checked:NO destructive:NO];
            [self addContextItemTo:entries title:@"Copy Path" shortcut:@"" action:@selector(copyContextPath:) enabled:YES checked:NO destructive:NO];
            [self addContextSeparatorTo:entries];
            NSUInteger i = [favoritePaths indexOfObject:path];
            if (i != NSNotFound) {
                [self addContextItemTo:entries title:@"Move Favorite Up" shortcut:@"" action:@selector(raiseFavorite:) enabled:i>0 checked:NO destructive:NO];
                [self addContextItemTo:entries title:@"Move Favorite Down" shortcut:@"" action:@selector(lowerFavorite:) enabled:i+1<[favoritePaths count] checked:NO destructive:NO];
                [self addContextItemTo:entries title:@"Remove from Favorites" shortcut:@"" action:@selector(removeFavorite:) enabled:YES checked:NO destructive:NO];
                [self addContextSeparatorTo:entries];
            }
        }
        [self addContextItemTo:entries title:@"Restore Default Favorites" shortcut:@"" action:@selector(restoreFavorites:) enabled:YES checked:NO destructive:NO];
        return entries;
    }
    if (p.y >= [self toolbarHeight] && p.y < top) {
        for (NSUInteger i = 0; i < [tabs count]; i++) {
            if (!NSPointInRect(p,[self tabRectAtIndex:i width:w])) continue;
            contextTargetPath = [((FilesTab *)[tabs objectAtIndex:i])->currentPath copy];
            [self addContextItemTo:entries title:@"Open Beside" shortcut:@"" action:@selector(openContextBeside:) enabled:YES checked:NO destructive:NO];
            return entries;
        }
    }
    // Footer breadcrumb context menu
    if (p.y >= h - Footer && p.x >= [self navigationWidth]) {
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
        return entries;
    }

    // Toolbar title context menu
    if (p.y < [self toolbarHeight] && p.x >= [self navigationWidth] + 113 && p.x < w - 371) {
        contextTargetPath = [[self currentPath] copy];
        [self addContextItemTo:entries title:@"Edit Path…" shortcut:@"Ctrl+L" action:@selector(beginPathEdit:) enabled:YES checked:NO destructive:NO];
        [self addContextItemTo:entries title:@"Copy Folder Path" shortcut:@"Ctrl+Shift+C" action:@selector(copyContextPath:) enabled:YES checked:NO destructive:NO];
        return entries;
    }

    // Main content area hit test
    if (p.x < [self navigationWidth] || p.x >= w - [self inspectorWidth] || p.y < top || p.y >= h - Footer) return nil;

    FSNode *hitNode = nil;
    if (vm == ViewColumns) {
        CGFloat colW = [self columnWidth];
        CGFloat scrollX = tab ? tab->columnScrollX : 0;
        NSArray *colPaths = [self columnPaths];
        NSInteger colIdx = (NSInteger)floor((p.x - [self navigationWidth] + scrollX) / colW);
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
        NSUInteger i = LMCollectionIndexAtPoint([self collectionLayout],p);
        if (i != NSNotFound) hitNode = [items objectAtIndex:i];
    }

    BOOL canPaste = [self hasClipboardFiles];
    BOOL inTrash = isTrashDirectory([self currentPath]);

    if (hitNode) {
        NSUInteger index = [[collection keys] indexOfObject:[hitNode path]];
        if (index == NSNotFound) return nil;
        [collection contextIndex:index];
        [self syncSelection];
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
            [self addContextItemTo:entries title:@"Open Beside" shortcut:@"" action:@selector(openBeside:) enabled:YES checked:NO destructive:NO];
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
                BOOL pinned = [favoritePaths containsObject:pinP];
                [self addContextItemTo:entries title:(pinned ? @"Remove from Favorites" : @"Add to Favorites")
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

    return entries;
}

- (void)otherMouseDown:(NSEvent *)event
{
    // Middle-click: close tab or open folder/sidebar/breadcrumb in new tab
    if ([event buttonNumber] != 2) { [super otherMouseDown:event]; return; }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    CGFloat top = [self contentTop];

    if ([self tabBarHeight] > 0 && p.y >= [self toolbarHeight] && p.y < top && p.x >= [self navigationWidth]) {
        for (NSUInteger i = 0; i < [tabs count]; i++) {
            if (NSPointInRect(p, [self tabRectAtIndex:i width:w])) {
                [self closeTabAtIndex:i];
                return;
            }
        }
    }
    if (p.x < [self navigationWidth]) {
        NSString *path = [self sidebarPathAt:p];
        if (path) [self openNewTabAtPath:path];
        return;
    }
    if (p.y >= h - Footer && p.x >= [self navigationWidth]) {
        for (NSDictionary *seg in [self breadcrumbSegmentsForWidth:w height:h]) {
            if (![[seg objectForKey:@"ellipsis"] boolValue] && NSPointInRect(p, [[seg objectForKey:@"rect"] rectValue])) {
                [self openNewTabAtPath:[seg objectForKey:@"path"]];
                return;
            }
        }
    }
    FilesTab *tab = [self activeTab];
    if (tab && tab->viewMode != ViewColumns && p.x >= [self navigationWidth] && p.x < w - [self inspectorWidth] &&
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

- (NSDictionary *)revisionsForPaths:(NSArray *)paths
{
    NSMutableDictionary *stamps = [NSMutableDictionary dictionary];
    for (NSString *path in paths) {
        NSString *stamp = fileStamp(path,NO);
        if (stamp) [stamps setObject:stamp forKey:path];
    }
    return stamps;
}

- (void)mouseDragged:(NSEvent *)event
{
    if (resizingColumn) {
        CGFloat x = [self convertPoint:[event locationInWindow] fromView:nil].x;
        [listColumns setWidth:MAX(2*LMSizeTarget,resizeWidth+x-resizeX) forKey:resizingColumn];
        [self layoutList];
        [self setNeedsDisplay:YES];
        return;
    }
    if (dragFavorite) {
        NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
        if (hypot(p.x-dragStart.x,p.y-dragStart.y) < LMDragThreshold && !reordering) return;
        reordering = YES;
        insertion = [self favoriteSlotAt:p];
        [self setNeedsDisplay:YES];
        return;
    }
    if (!dragArmed || !dragCandidatePath) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (hypot(p.x - dragStart.x, p.y - dragStart.y) < LMDragThreshold) return;
    dragArmed = NO;

    NSString *candReal = [dragCandidatePath stringByResolvingSymlinksInPath];
    NSMutableArray *dragList = [NSMutableArray array];
    if ([[collection selectedKeys] containsObject:candReal] && [[collection selectedKeys] count] > 1) {
        for (FSNode *n in [self selectedNodes]) {
            [dragList addObject:[[n path] stringByResolvingSymlinksInPath]];
        }
    } else {
        [dragList addObject:candReal];
    }
    [activeDragPaths release];
    activeDragPaths = [dragList copy];
    [dragRevisions release]; dragRevisions = [[self revisionsForPaths:dragList] copy];

    NSPasteboard *board = [NSPasteboard pasteboardWithName:NSDragPboard];
    [board declareTypes:[NSArray arrayWithObject:NSFilenamesPboardType] owner:nil];
    [board setPropertyList:dragList forType:NSFilenamesPboardType];
    [self dragImage:[NSImage imageNamed:NSImageNameMultipleDocuments] at:p offset:NSZeroSize
              event:event pasteboard:board source:self slideBack:YES];
}

- (void)clearDrop
{
    dropTargetKind = DropTargetNone;
    [dropTargetPath release]; dropTargetPath = nil;
    [dropHint release]; dropHint = nil;
    [favoriteDropHeading release]; favoriteDropHeading = nil;
    dropTargetRect = NSZeroRect;
    dropMove = NO;
}

- (void)draggedImage:(NSImage *)img endedAt:(NSPoint)point operation:(NSDragOperation)op
{
    [activeDragPaths release]; activeDragPaths = nil;
    [dragRevisions release]; dragRevisions = nil;
    [self clearDrop];
    [self setNeedsDisplay:YES];
}

- (NSArray *)pathsFromDragInfo:(id<NSDraggingInfo>)info
{
    NSArray *paths = [[info draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    if (![paths isKindOfClass:[NSArray class]] || ![paths count]) return nil;
    NSMutableArray *result = [NSMutableArray array];
    for (NSString *path in paths) {
        NSString *source = droppedPath(path);
        if (!source) return nil;
        [result addObject:source];
    }
    return result;
}

- (BOOL)canDropPaths:(NSArray *)paths intoDirectory:(NSString *)destDir
{
    if (![paths count] || ![destDir length]) return NO;
    NSString *realDest = [destDir stringByResolvingSymlinksInPath];
    if (!isInsideRoot(realDest)) return NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:realDest isDirectory:&isDir] || !isDir || ![fm isWritableFileAtPath:realDest]) return NO;

    // A single invalid source invalidates the preview for this destination.
    if (isTrashDirectory(realDest)) return NO;
    for (NSString *src in paths) {
        if (!plainPath(src) || [[src stringByDeletingLastPathComponent] isEqual:realDest] ||
            isDescendantOrSame(realDest,src)) return NO;
    }
    return YES;
}

- (void)resolveDropAtPoint:(NSPoint)p paths:(NSArray *)paths
{
    [self clearDrop];
    if (![paths count] || !NSPointInRect(p,[self bounds])) return;
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    CGFloat top = [self contentTop];

    // Favorites owns the whole section, including row centers and gaps.
    // Only a separate Locations row can be a sidebar transfer destination.
    if (p.x < [self navigationWidth]) {
        insertion = [self favoriteSlotAt:p];
        if (insertion != NSNotFound) {
            NSArray *folders = [self favoriteFolders:paths];
            if ([folders count]) {
                dropTargetKind = DropTargetPinFavorite;
                NSUInteger existing = 0;
                for (NSString *folder in folders)
                    if ([favoritePaths containsObject:folder]) existing++;
                BOOL allPinned = existing == [folders count];
                NSString *format = !existing ? @"Add %@ to Favorites" :
                    allPinned ? @"Reorder %@ in Favorites" : @"Place %@ in Favorites";
                dropHint = [[NSString alloc] initWithFormat:format,[self favoriteSummary:folders]];
                NSString *shortHint = !existing ? @"Add to Favorites" :
                    allPinned ? @"Reorder Favorites" : @"Place in Favorites";
                favoriteDropHeading = [shortHint copy];
            } else {
                favoriteDropHeading = [@"Folders only" copy];
                dropHint = [@"Only folders can be added to Favorites" copy];
            }
            return;
        }
        NSString *dest = [self sidebarPathAt:p];
        if (dest && [self canDropPaths:paths intoDirectory:dest]) {
            dropTargetKind = DropTargetFolder;
            dropTargetPath = [dest copy];
        }
        return;
    }

    // 2. Tab bar targets
    if ([self tabBarHeight] > 0 && p.y >= [self toolbarHeight] && p.y < top) {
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
        if (p.x >= [self navigationWidth] + 12 && p.x < [self navigationWidth] + 38) {
            NSString *dest = driveRoot([self currentPath]) ?: navigationRoot();
            if ([self canDropPaths:paths intoDirectory:dest]) {
                dropTargetKind = DropTargetFolder;
                dropTargetPath = [dest copy];
                dropTargetRect = NSMakeRect([self navigationWidth] + 13, h - Footer + 4, 24, Footer - 8);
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
            NSInteger colIdx = (NSInteger)floor((p.x - [self navigationWidth] + scrollX) / colW);
            if (colIdx >= 0 && colIdx < (NSInteger)[colPaths count]) {
                NSString *colDir = [colPaths objectAtIndex:(NSUInteger)colIdx];
                CGFloat colX = [self navigationWidth] + colIdx * colW - scrollX;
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
                        }
                        return;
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
                        }
                        return;
                    }
                    break;
                }
            }
        }
        NSString *curDir = [[self currentPath] stringByResolvingSymlinksInPath];
        if ([self canDropPaths:paths intoDirectory:curDir]) {
            dropTargetKind = DropTargetFolder;
            dropTargetPath = [curDir copy];
            dropTargetRect = NSInsetRect(NSMakeRect([self navigationWidth], itemTop, [self bodyWidth], h - itemTop - Footer), 6, 6);
        }
    }
}

// Resolve once for the whole batch so the verb shown before release
// matches the operation queued for every item.
- (BOOL)shouldMoveDrop:(NSArray *)paths sender:(id<NSDraggingInfo>)sender
{
    // Native Wayland dispatches drag updates directly to the destination
    // window. NSApp.currentEvent may still be the original pointer press.
    NSUInteger mods = [(id)sender respondsToSelector:@selector(lumenDraggingModifierFlags)]
        ? [(id)sender lumenDraggingModifierFlags] : [[NSApp currentEvent] modifierFlags];
    if (![activeDragPaths isEqual:paths] || (mods & (NSAlternateKeyMask|NSControlKeyMask|NSCommandKeyMask))) return NO;
    if (mods & NSShiftKeyMask) return YES;
    struct stat src,dst;
    if (driveRoot(dropTargetPath) || stat([dropTargetPath fileSystemRepresentation],&dst)) return NO;
    for (NSString *source in paths)
        if (driveRoot(source) || stat([source fileSystemRepresentation],&src) || src.st_dev != dst.st_dev) return NO;
    return YES;
}

- (NSDragOperation)updateDropForInfo:(id<NSDraggingInfo>)sender
{
    NSPoint p = [self convertPoint:[sender draggingLocation] fromView:nil];
    NSArray *paths = [self pathsFromDragInfo:sender];
    [self resolveDropAtPoint:p paths:paths];
    if (dropTargetKind == DropTargetFolder) {
        dropMove = [self shouldMoveDrop:paths sender:sender];
        dropHint = [[NSString alloc] initWithFormat:dropMove ? @"Move to %@" : @"Copy to %@",
                    [self favoriteName:dropTargetPath]];
    }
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
    [self clearDrop];
    [self setNeedsDisplay:YES];
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender
{
    // Revalidate at release. A changed layout or destination must never
    // promote a shortcut preview into a file operation.
    FilesDropTargetKind preview = dropTargetKind;
    NSString *dest = [dropTargetPath autorelease]; dropTargetPath = nil;
    BOOL move = dropMove;
    NSUInteger slot = insertion;
    NSPoint p = [self convertPoint:[sender draggingLocation] fromView:nil];
    NSArray *paths = [self pathsFromDragInfo:sender];
    [self resolveDropAtPoint:p paths:paths];
    BOOL valid = preview == dropTargetKind && preview != DropTargetNone;
    if (valid && preview == DropTargetFolder)
        valid = [dest isEqual:dropTargetPath] && move == [self shouldMoveDrop:paths sender:sender];
    else if (valid) valid = slot == insertion;
    [self clearDrop];
    [self setNeedsDisplay:YES];
    if (!valid) return NO;
    if (preview == DropTargetPinFavorite) {
        NSArray *folders = [self favoriteFolders:paths];
        if (![folders count]) return NO;
        [self placeFavorites:folders atSlot:slot];
    } else [self transfer:paths to:dest move:move origin:@"Drop"];
    return YES;
}

- (void)scrollWheel:(NSEvent *)event
{
    NSPoint location = [self convertPoint:[event locationInWindow] fromView:nil];
    if (location.x < [self navigationWidth]) {
        sidebarOffset = MAX(0,sidebarOffset-[event deltaY]*24);
        [self favoritesChanged:nil];
        return;
    }
    FilesTab *tab = [self activeTab];
    if (!tab) return;
    CGFloat top = [self contentTop];

    if (tab->viewMode == ViewList && (([event modifierFlags] & NSShiftKeyMask) || fabs([event deltaX]) > fabs([event deltaY]))) {
        [self layoutList];
        if ([listColumns limit] > 0) {
            BOOL horizontal = fabs([event deltaX]) > 0;
            CGFloat delta = 24*(horizontal ? [event deltaX] : [event deltaY]);
            if ([event respondsToSelector:@selector(lumenSurfaceDeltaX)]) {
                delta = [event lumenIsMouseWheel] ? LMScrollWheelStep*(horizontal ? [event lumenDetentsX] : [event lumenDetentsY]) :
                    (horizontal ? [event lumenSurfaceDeltaX] : [event lumenSurfaceDeltaY]);
            }
            [listColumns scrollBy:-delta];
            [self setNeedsDisplay:YES];
            return;
        }
    }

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
        } else if (p.x >= [self navigationWidth] && p.x < [self navigationWidth] + bw) {
            NSInteger colIdx = (NSInteger)floor((p.x - [self navigationWidth] + tab->columnScrollX) / colW);
            if (colIdx >= 0 && colIdx < (NSInteger)[colPaths count]) {
                NSString *colDir = [colPaths objectAtIndex:(NSUInteger)colIdx];
                NSArray *colNodes = [self nodesForColumnPath:colDir atIndex:(NSUInteger)colIdx];
                CGFloat contentH = [colNodes count] * 34 + 36;
                CGFloat limit = MAX(0, contentH - (NSHeight([self bounds]) - top - Footer));
                CGFloat curOff = [self columnOffsetForPath:colDir];
                [self setColumnOffset:MAX(0, MIN(limit, curOff - [event deltaY] * 24)) forPath:colDir];
            }
        }
        [self collectionChanged];
        return;
    }

    tab->scrollOffset = MAX(0, MIN([self scrollLimit], tab->scrollOffset - [event deltaY] * 24));
    [self collectionChanged];
}

- (CGFloat)scrollLimit
{
    BOOL gridView = [self activeTab]->viewMode == ViewGrid;
    NSUInteger cols = [self columns];
    CGFloat content = gridView ? (([items count] + cols - 1) / cols) * 124 + 19 : [items count] * 43 + 37;
    return MAX(0, content - NSHeight([self bounds]) + [self contentTop] + Footer);
}

// --- Commands & Menus ---

- (void)switchViewMode:(FilesViewMode)mode
{
    FilesTab *tab = [self activeTab];
    if (!tab) return;
    tab->viewMode = mode;
    tab->scrollOffset = 0;
    [self layoutControls];
    [self revealFocus];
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
    BOOL wide = NSWidth([self bounds]) >= 875;
    if (wide) inspectorVisible = !inspectorVisible;
    else compactInspector = !compactInspector;
    [inspectorMotion setExpanded:wide ? inspectorVisible : compactInspector animated:YES];
    if (!wide) return;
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
    [self revealFocus];
    [self persistState];
    LMAnnounce(self,[self accessibilityLabel]);
}

- (void)setSortMode:(id)sender
{
    NSInteger tag = [sender tag];
    if (tag < 0 || tag > SortByGroup) return;
    FilesSortKey key = (FilesSortKey)tag;
    [self applySortKey:key toggleIfSame:YES];
    [listColumns reveal:[listKeys() objectAtIndex:key]];
    [[self window] makeFirstResponder:self];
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

- (void)retryNavigation:(id)sender { if (failedPath) [self navigate:failedPath record:pendingStep == 0]; }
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
    [pathField setFrame:NSMakeRect(NSMinX(pr) + 32, NSMinY(pr)+7, MAX(60, NSWidth(pr) - 64), 21)];
    [pathField setTextColor:LMColor(Ink)];
    [pathField setStringValue:[self currentPath] ?: @""];
    [self layoutControls];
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
    [self layoutControls];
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
        [self revealFile:target];
    }
}

- (void)revealFile:(NSString *)target
{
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
                    CGFloat colX = [self navigationWidth] + colIdx * colW - scrollX;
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
    [self layoutList];
    CGFloat kindX = [self navigationWidth] + [listColumns pinnedWidth];
    return NSMakeRect([self navigationWidth] + 57, NSMinY(r) + 8, MAX(48, kindX - [self navigationWidth] - 69), 25);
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
    [renameStamp release]; renameStamp = [fileStamp(renamingPath,NO) copy];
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
    if ([FilesActivity shared]->registration) { [self showStatus:@"Finish the current transfer before renaming."]; return; }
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

    BOOL ok = [renameStamp isEqual:fileStamp(oldPath,NO)] && plainPath(oldPath) && publishPath(oldPath,newPath);
    committingRename = NO;
    [self endRenameAndFocusSelf:YES];
    if (!ok) {
        [self showStatus:@"Could not rename item"];
        return;
    }

    [undoBatches addObject:[NSArray arrayWithObject:[FilesTransfer from:newPath to:oldPath operation:FilesMove]]];
    [redoBatches removeAllObjects];
    if ([newName hasPrefix:@"."] && !showHidden) {
        showHidden = YES;
    }
    NSUInteger pinIdx = [favoritePaths indexOfObject:oldPath];
    if (pinIdx != NSNotFound) {
        [favoritePaths replaceObjectAtIndex:pinIdx withObject:[newPath stringByResolvingSymlinksInPath]];
        [self saveFavorites];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesMutationFinished" object:self];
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
    if ([FilesActivity shared]->registration) { [self showActivity:self]; return; }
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
    if (mkdir([target fileSystemRepresentation],0777)) {
        [self showStatus:@"Could not create folder"];
        return;
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesMutationFinished" object:self];
    [undoBatches addObject:[NSArray arrayWithObject:[FilesTransfer from:target to:nil operation:FilesTrash]]];
    [redoBatches removeAllObjects];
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
    return [[[NSPasteboard generalPasteboard] types] containsObject:NSFilenamesPboardType];
}

- (void)pasteboardChangedOwner:(NSPasteboard *)board
{
    if (clipboardChangeCount != [board changeCount]) {
        [clipboardPaths removeAllObjects];
        clipboardIsCut = NO;
        [self setNeedsDisplay:YES];
    }
}

- (void)stageClipboardWithCut:(BOOL)isCut
{
    NSArray *sel = [self selectedNodes];
    if (![sel count]) return;
    NSMutableArray *staged = [NSMutableArray array];
    for (FSNode *n in sel) {
        NSString *real = [[n path] stringByResolvingSymlinksInPath];
        if (isCut && ([n isLink] || isProtectedItemPath(real) || driveRoot(real))) continue;
        [staged addObject:real];
    }
    if (isCut && [staged count] != [sel count]) {
        [self showStatus:@"Selection includes protected items. No items cut."];
        return;
    }
    if (![staged count]) {
        [self showStatus:isCut ? @"Cannot cut protected items" : @"Nothing to copy"];
        return;
    }

    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObjects:NSFilenamesPboardType, NSStringPboardType, nil] owner:self];
    if (![pb setPropertyList:staged forType:NSFilenamesPboardType]) {
        [self showStatus:@"Could not copy file names"];
        return;
    }
    [pb setString:[staged componentsJoinedByString:@"\n"] forType:NSStringPboardType];
    [clipboardPaths setArray:staged];
    [clipboardRevisions release]; clipboardRevisions = [[self revisionsForPaths:staged] copy];
    clipboardIsCut = isCut;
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

    [self transfer:sources to:realDest move:isCut origin:@"Paste"];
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
    [self transfer:[[self selectedNodes] valueForKey:@"path"] to:nil move:NO origin:@"Duplicate"];
}

#import "FilesJobs.inc"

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
    if (secondary || ![self shouldPersist]) return;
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
    if ([LMReview activeIn:[self window]]) return NO;
    if (sel_isEqual(action,@selector(undoFiles:)) || sel_isEqual(action,@selector(redoFiles:))) {
        BOOL redo = sel_isEqual(action,@selector(redoFiles:));
        NSArray *batch = [(redo ? redoBatches : undoBatches) lastObject];
        NSString *title = redo ? @"Redo" : @"Undo";
        if ([batch count]) {
            FilesOperation op = ((FilesTransfer *)[batch firstObject])->originalOperation;
            NSString *verb = op == FilesCopy ? @"Copy" : op == FilesMove ? @"Move"
                : op == FilesTrash ? @"Trash" : @"Restore";
            for (FilesTransfer *item in batch)
                if (item->originalOperation != op) { verb = @"Transfer"; break; }
            title = [title stringByAppendingFormat:@" %@ %lu %@",verb,
                (unsigned long)[batch count],[batch count] == 1 ? @"Item" : @"Items"];
        }
        [item setTitle:title];
        return [batch count] && ![FilesActivity shared]->registration && ![[[self window] firstResponder] isKindOfClass:[NSTextView class]];
    }
    if (sel_isEqual(action,@selector(retryFailed:))) return [[FilesActivity shared] canRetry];
    if (sel_isEqual(action,@selector(openBeside:))) return [[collection selectedKeys] count] == 1;
    if (sel_isEqual(action,@selector(restoreSelectedFromTrash:))) return isTrashDirectory([self currentPath]) && selection;
    if (sel_isEqual(action,@selector(emptyTrash:))) return isTrashDirectory([self currentPath]) && [items count];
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

    if (sel_isEqual(action, @selector(retryNavigation:))) return failedPath != nil;
    if (sel_isEqual(action,@selector(raiseCurrentFavorite:)) || sel_isEqual(action,@selector(lowerCurrentFavorite:))) {
        NSUInteger i = [favoritePaths indexOfObject:[self currentPath]];
        return i != NSNotFound && (sel_isEqual(action,@selector(raiseCurrentFavorite:)) ? i > 0 : i+1 < [favoritePaths count]);
    }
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
        BOOL pinned = p && [favoritePaths containsObject:p];
        [item setTitle:pinned ? @"Remove from Favorites" : @"Add to Favorites"];
        return p != nil;
    }
    if (sel_isEqual(action, @selector(setLayout:))) {
        FilesViewMode vm = tab ? tab->viewMode : ViewList;
        [item setState:([item tag] == (NSInteger)vm) ? NSOnState : NSOffState];
    }
    if (sel_isEqual(action, @selector(toggleInspector:))) {
        [item setTitle:(NSWidth([self bounds]) >= 875 ? inspectorVisible : compactInspector) ? @"Hide Inspector" : @"Show Inspector"];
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
    for (NSString *name in [NSArray arrayWithObjects:@"GWorkspace", @"File", @"Edit", @"View", @"Go", @"Window", nil]) {
        NSMenu *menu = [[[NSMenu alloc] initWithTitle:name] autorelease];
        [[main addItemWithTitle:name action:NULL keyEquivalent:@""] setSubmenu:menu];
        if ([name isEqual:@"GWorkspace"]) {
            [menu addItemWithTitle:@"Quit Files" action:@selector(terminate:) keyEquivalent:@"q"];
        } else if ([name isEqual:@"Window"]) {
            id command = [menu addItemWithTitle:@"Open Beside" action:@selector(openBeside:) keyEquivalent:@"n"];
            [command setKeyEquivalentModifierMask:NSCommandKeyMask|NSAlternateKeyMask];
            [menu addItemWithTitle:@"Activity" action:@selector(showActivity:) keyEquivalent:@"A"];
            [menu addItemWithTitle:@"Retry Failed" action:@selector(retryFailed:) keyEquivalent:@"R"];
        } else if ([name isEqual:@"Edit"]) {
            [menu addItemWithTitle:@"Undo" action:@selector(undoFiles:) keyEquivalent:@"z"];
            [menu addItemWithTitle:@"Redo" action:@selector(redoFiles:) keyEquivalent:@"Z"];
            [menu addItem:[NSMenuItem separatorItem]];
            [menu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
            [menu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
            [menu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
            [menu addItemWithTitle:@"Duplicate" action:@selector(duplicateSelected:) keyEquivalent:@"D"];
            [menu addItemWithTitle:@"Rename…" action:@selector(beginRenameSelected:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Copy Path" action:@selector(copyPath:) keyEquivalent:@"C"];
            [menu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
        } else if ([name isEqual:@"File"]) {
            [menu addItemWithTitle:@"New Folder" action:@selector(createNewFolder:) keyEquivalent:@"N"];
            [menu addItemWithTitle:@"Open Selection" action:@selector(openSelected:) keyEquivalent:@"o"];
            [menu addItemWithTitle:@"Quick Look" action:@selector(toggleQuickLook:) keyEquivalent:@"y"];
            [menu addItemWithTitle:@"New Tab" action:@selector(newTab:) keyEquivalent:@"t"];
            [menu addItemWithTitle:@"Close Tab" action:@selector(closeTab:) keyEquivalent:@"w"];
            [menu addItem:[NSMenuItem separatorItem]];
            [menu addItemWithTitle:@"Move to Trash" action:@selector(trashSelected:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Restore from Trash" action:@selector(restoreSelectedFromTrash:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Empty Trash…" action:@selector(emptyTrash:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Delete Permanently…" action:@selector(deleteSelectedPermanently:) keyEquivalent:@""];
            [menu addItem:[NSMenuItem separatorItem]];
            [menu addItemWithTitle:@"Add to Favorites" action:@selector(togglePinFavorite:) keyEquivalent:@"d"];
            [menu addItemWithTitle:@"Move Favorite Up" action:@selector(raiseCurrentFavorite:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Move Favorite Down" action:@selector(lowerCurrentFavorite:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Restore Default Favorites" action:@selector(restoreFavorites:) keyEquivalent:@""];
            [menu addItemWithTitle:@"Search This Folder" action:@selector(searchFolder:) keyEquivalent:@"f"];
            [menu addItemWithTitle:@"Search Subfolders" action:@selector(searchSubfolders:) keyEquivalent:@"F"];
        } else if ([name isEqual:@"View"]) {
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
            id columns = [menu addItemWithTitle:@"List Columns…" action:@selector(chooseColumns:) keyEquivalent:@"l"];
            [columns setKeyEquivalentModifierMask:NSCommandKeyMask|NSShiftKeyMask];
            [menu addItemWithTitle:@"Restore Previous Tabs" action:@selector(toggleRestoreTabs:) keyEquivalent:@""];
        } else {
            [menu addItemWithTitle:@"Retry Opening Folder" action:@selector(retryNavigation:) keyEquivalent:@""];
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

    LMReview *review = [LMReview activeIn:[self window]];
    if (review) return [review performKeyEquivalent:event];
    if ([chars isEqual:@"\033"]) {
        if ([pathField currentEditor]) { [self endPathEditAndFocusSelf:YES]; return YES; }
        if ([inlineEditField currentEditor]) { [self endRenameAndFocusSelf:YES]; return YES; }
        if ([searchField currentEditor]) { [self clearSearch:self]; return YES; }
    }
    if (!editingText && [chars length] && (mods & NSAlternateKeyMask) &&
        [self moveFocusForKey:[chars characterAtIndex:0] modifiers:mods]) return YES;
    if (primary && [chars length]) {
        NSString *lower = [chars lowercaseString];
        if (getenv("LUMEN_DESKTOP") && (mods & NSCommandKeyMask) && [lower isEqual:@"q"]) {
            [NSApp terminate:self];
            return YES;
        }
        if ([lower isEqual:@"l"]) { if (shifted) [self chooseColumns:self]; else [self beginPathEdit:self]; return YES; }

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
        if ([lower isEqual:@"z"]) { if (![event isARepeat]) [self applyHistory:shifted]; return YES; }
        if (shifted && [lower isEqual:@"a"]) { [self showActivity:self]; return YES; }
        if (shifted && [lower isEqual:@"r"]) { [self retryFailed:self]; return YES; }
        if ((mods & NSAlternateKeyMask) && [lower isEqual:@"n"]) { [self openBeside:self]; return YES; }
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
        if ([self moveFocusForKey:[chars characterAtIndex:0] modifiers:mods]) return YES;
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

    if ([self moveFocusForKey:c modifiers:mods]) return;
    if (c == NSMenuFunctionKey || (c == NSF10FunctionKey && shifted)) {
        NSMenu *menu = [self lumenContextMenuForEvent:event];
        if (menu) [NSMenu popUpContextMenu:menu withEvent:event forView:self];
        return;
    }
    if (c == 0x1b) {
        if (dragFavorite) {
            [dragFavorite release]; dragFavorite = nil; reordering = NO;
            [self setNeedsDisplay:YES]; return;
        }
        if (compactInspector) { [self toggleInspector:self]; return; }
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
        [self step:1];
        return;
    }

    if (c == NSDeleteCharacter || c == NSBackspaceCharacter) {
        [self goUp:self];
        return;
    }

    if (c == ' ') {
        [self toggleQuickLook:self];
        return;
    }
    if (c == NSCarriageReturnCharacter || c == NSEnterCharacter) {
        NSUInteger i = [collection focusIndex];
        if (selection && [[collection focusedKey] isEqual:[selection path]]) [self openSelected:self];
        else if (i < [items count]) [self lumenAccessibilityActivateAtIndex:i];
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
static BOOL quitAfterLastWindow(id self, SEL command, NSApplication *app) { return ![[LMLifetime shared] hasWorkOrWindows]; }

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
    [win setContentMinSize:NSMakeSize(LMLayoutCompactMin,440)];
    [[LMLifetime shared] openWindow:win];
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
