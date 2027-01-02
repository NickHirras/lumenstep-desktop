// SPDX-License-Identifier: GPL-2.0-or-later
#define _GNU_SOURCE
#import "ActivityViews.h"
#import "AppControl.h"
#import "ProcessSource.h"
#import "Whereabouts.h"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenUtilityPane.inc"
#import "../kit/LumenMenu.h"
#import "../kit/LumenClipboard.h"
#import "../kit/LumenFormats.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenIcons.h"
#import "../kit/LumenForm.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenScene.inc"
#import "../kit/LumenDisclosureRow.inc"
#import <GNUstepGUI/GSTheme.h>
#include <gio/gio.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <sys/un.h>
#include <unistd.h>
#include <signal.h>
#include <stdlib.h>
#include <time.h>
#include <math.h>

enum { Processes, System, Services, ModeCount };
static NSString *modes[] = {@"Processes",@"System",@"Services"};
static NSString *scopes[] = {@"All processes",@"My processes",@"Active"};
static NSString *serviceScopes[] = {@"All services",@"Running",@"User",@"Failed"};
static NSString *columns[] = {@"CPU",@"Memory",@"PID",@"Process",@"User",@"Threads",@"CPU time",@"Disk I/O",@"Power"};
enum { ColumnCount = 9, AppsFirst = ColumnCount };
// What each view puts on the screen, and so what a reading takes while it is in front. The list tells what a
// process may be asked to do, which takes its owner, and speaks its Power and Disk I/O in rows too narrow to
// draw them. Services adds the processes up by service. System reads for the sections that are open.
static const LANeeds listNeeds = LANeedServices|LANeedActivity, serviceNeeds = LANeedServices;
static const LANeeds sectionNeeds[LASectionCount] = {
    [LASummary] = LANeedTemperatures|LANeedPower|LANeedDisk|LANeedNetwork,
    [LAProcessor] = LANeedProcesses|LANeedPressure,
    [LAMemory] = 0,
    [LAGraphics] = LANeedGraphics,
    [LATemperatures] = LANeedTemperatures|LANeedPower,
    [LADisk] = LANeedDisk,
    [LANetwork] = LANeedNetwork,
    [LAPower] = LANeedPower,
};
// What heads a column, where the name in the menus would not say what its figures are.
static NSString *heading(int column) {
    return column==LASortByCPU ? @"% of core" : column==LASortByPower ? @"Est. power" : columns[column];
}
static NSString * const kCoreHint = @"CPU of each process. 100% is one core in full use.";
// The names the views had before, in saved settings and in what Assistant asks for.
static int modeNamed(NSString *name) {
    name = [name lowercaseString];
    if ([name isEqual:@"overview"]) return Processes;
    if ([name isEqual:@"resources"]) return System;
    for (int i=0;i<ModeCount;i++) if ([[modes[i] lowercaseString] isEqual:name]) return i;
    return -1;
}
// Seconds between two readings that are taken to tell a rate.
static const NSTimeInterval kRateSpan = .5;
// A reading sooner than this after another counts too few ticks to say much about one process.
static const NSTimeInterval kShortestStep = .25;
// A list of services that is in front is never older than this.
static const NSTimeInterval kUnitsAge = 30;
static double secondsNow(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC,&now);
    return now.tv_sec+now.tv_nsec/1e9;
}

@interface LAWindow : LMUtilityWindow @end
@class LAMonitor, LAProcessList, LAServiceList, LAServiceHeader, LARecorderScrubber, LASystemPage, LASectionIndex, LAChosen;

@interface LABarButton : LMBarButton {
    BOOL tabGroupButton, opensMenu;
}
- (void)setTabGroupButton:(BOOL)flag;
- (void)setOpensMenu:(BOOL)flag;
@end

@interface LAMonitor : NSView <NSWindowDelegate,NSTextFieldDelegate,LMUtilityPaneOwner> {
    LAProcSampler *sample;
    LAProcSampler *listed;      // what the process list shows: `sample`, or what it was when last in front
    LAProcessDetail *detail;
    NSString *forwardProcessKey;
    NSString *detailKey;
    LADetailFacts *facts;      // What was looked up for the row `detailKey` names, with `detail` or, for an app, alone.
    NSTimeInterval factsAt;     // An app's are many files to look at, so not at every reading.
    NSOperationQueue *worker;
    NSTimer *timer;
    double interval, sinceServices;
    // The units the services view lists, when they were read, and whether they are to be read anew.
    NSArray *units;
    NSDate *unitsDate;
    double unitsAt, servicesWall;   // servicesWall: when the reading was taken whose processes were added up.
    BOOL unitsStale;
    BOOL sampling, paused, closed, unavailable, manualPending, restartSeries;
    BOOL offScreens, minimized, returned;
    BOOL hurried, reporting, servicesDue;
    double readAt;
    LAProcessReview *review;
    NSString *receipt;
    CGFloat scale, target, header, topRuleY, footerRuleY, actionRuleY;
    LMUtilityPane *detailPane;
    BOOL touch, rtl, dock, page, animatingMark, resizingMonitor;
    int mode;
    LASortColumn sort;
    LAProcessScope scope;
    int serviceScope;
    LAProcessDisplayMode displayMode;
    LAOutline *outline;
    LAHolds *holds;                     // What is paused or limited, and whether one is being changed.
    NSUInteger holdPass;
    BOOL holding;
    BOOL ascending, appsFirst, useFahrenheit;
    BOOL summaryFolded, summaryOpen;    // What the person chose, and whether there is room for it too.
    BOOL menuDue, sideShown;
    BOOL settled;                       // A row was chosen, or the first rates have put the rows in order.
    BOOL jumping, reordered;            // The index does not follow a jump. The rows are to be sorted anew.
    NSMutableArray *recorder;
    NSUInteger recorderIndex;
    NSArray *services;
    BOOL servicesLoaded, loadingServices;
    LABarButton *tabs[ModeCount], *modeMenu, *pause, *scopeMenu, *sortMenu, *inspect, *clear;
    LABarButton *titles[ColumnCount], *copyInfo, *quit, *force;
    LABarButton *stepBackBtn, *stepFwdBtn, *liveBtn;
    LARecorderScrubber *scrubber;
    LMPillMark *mark;
    NSView *popup; // Non-owning, cleared on removal.
    LMBarField *search;
    LMScrollView *listScroll, *systemScroll, *indexScroll, *inspectorScroll, *serviceScroll;
    LMDisclosureRow *summaryRow;
    LAStats *summary;
    LASystemPage *system;
    LASectionIndex *index;
    LAChosen *chosen;
    LAInspector *inspector;
    LAProcessList *list;
    LAServiceList *serviceList;
    LAServiceHeader *serviceHeader;
    NSTextField *status, *modelLabel;
    LABarButton *unload;
    NSDictionary *model;
    BOOL readingModel, unloading;
    NSString *message;
    BOOL problem;
    NSRect pane, ruled[4];      // What the monitor itself drew at the last layout.
    LAProcessEntry *restricted; // The process `restriction` is about.
    NSString *restriction;
    NSString *placed;           // The process `inTerminal` is about.
    BOOL inTerminal, going;     // `going` while Terminal is asked for a tab.
    NSTask *opened;             // The terminal opened last, and when: one that ends at once never came up.
    NSTimeInterval openedAt;
    unsigned statusInk;
}
- (void)start;
- (void)appearance:(NSNotification *)note;
- (void)interval:(id)sender;
- (void)reviewed:(LMReview *)sheet;
- (void)requestSignal:(int)number;
- (void)layout;
- (void)replaceRows:(BOOL)reset;
- (void)replaceRows:(BOOL)reset keeping:(NSString *)kept;
- (void)schedule;
- (void)rest;
- (void)newSeries;
- (BOOL)covers:(LAProcSampler *)snapshot;
- (void)readMissing;
- (void)showSample;
- (void)showSampleKeeping:(NSString *)kept;
- (BOOL)showsSelection;
- (void)settle;
- (void)selectionChanged;
- (void)requestDetail;
- (void)requestServices;
- (void)updateServices;
- (void)requestModel:(NSString *)instance;
- (void)unloadModel:(id)sender;
- (void)priorities:(NSMenu *)menu;
- (void)limits:(NSMenu *)menu;
- (void)places:(NSMenu *)menu;
- (LAHold)holdOf:(LAProcessEntry *)row;
- (void)setLimit:(id)sender;
- (BOOL)sortsAppsFirst;
- (BOOL)slowed;
- (void)updateSummary:(LAProcSampler *)shown;
- (void)updateSystem:(LAProcSampler *)shown;
- (void)updateChosen;
- (NSView *)mainView;
- (void)openDetail;
- (void)copyInfo:(id)sender;
- (void)copyReport:(id)sender;
- (void)exportSnapshot:(id)sender;
- (void)refresh:(id)sender;
- (void)clear:(id)sender;
- (void)toggleDetail:(id)sender;
- (BOOL)cancelPaneDrag;
- (void)arrange:(id)sender;
- (LAProcessEntry *)acted;
- (void)toggleGroup:(LAProcessEntry *)row;
- (LAOutline *)outline;
- (void)toggleSummary:(id)sender;
- (void)sectionToggled:(LASection)section;
- (void)showSection:(id)sender;
- (void)systemScrolled:(NSNotification *)note;
- (LASystemPage *)system;
- (BOOL)typeToSearch:(NSString *)text;
- (NSMenu *)processMenu;
- (LANeeds)needs;
- (void)toggleSuspend:(id)sender;
- (void)setNice:(id)sender;
- (void)temperatureUnit:(id)sender;
- (void)selectParent:(id)sender;
- (void)showInTerminal:(id)sender;
- (void)openInContainer:(id)sender;
- (void)stepBack:(id)sender;
- (void)stepForward:(id)sender;
- (void)jumpToLive:(id)sender;
- (void)selectRecorderIndex:(NSUInteger)idx;
- (BOOL)isViewingHistory;
- (void)serviceScope:(id)sender;
- (void)focusSearch;
- (void)mode:(id)sender;
- (void)stepModeBy:(int)delta;
- (BOOL)hasActiveOverlay;
- (BOOL)isRightToLeft;
- (NSDictionary *)bridgeContext;
- (NSDictionary *)bridgePerform:(NSString *)op arguments:(NSDictionary *)args;
@end

// The line at the foot of the window. It draws its text itself: with the toolkit's cell it stood empty from
// the moment another field in the window had drawn several lines.
@interface LAStatusLine : NSTextField @end
@implementation LAStatusLine
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    CGFloat size = [[self font] pointSize];
    BOOL critical = [[self textColor] isEqual:LMRawColor(p.critical)];
    LAText([self stringValue],NSMakeRect(0,0,NSWidth([self bounds]),ceil(size*LMTypeCaptionHeight/LMTypeCaptionSize)),
        size,NO,critical ? p.critical : p.muted,LMViewIsRTL(self) ? NSRightTextAlignment : NSLeftTextAlignment);
}
@end

@implementation LABarButton
- (void)setTabGroupButton:(BOOL)flag { tabGroupButton = flag; }
- (void)setOpensMenu:(BOOL)flag { opensMenu = flag; }
// Drawn, because the interface font has no such arrow.
- (void)drawRect:(NSRect)area {
    [super drawRect:area];
    if (!opensMenu) return;
    NSRect b = [self bounds];
    BOOL rtl = [(LAMonitor *)[self superview] isRightToLeft];
    CGFloat side = LMSpace3*MAX(1,[[self font] pointSize]/LMTypeLabelSize);
    NSRect arrow = NSMakeRect(NSMaxX(b)-side-LMSpace2,floor(NSMidY(b)-side/2),side,side);
    LMPalette p = LMPaletteCurrent();
    LMDrawIcon(LMIconChevronDown,LMLogicalRect(b,arrow,rtl),LMRawColor([self isEnabled] ? p.mutedStrong : p.border),rtl);
}
- (void)keyDown:(NSEvent *)event {
    if (tabGroupButton) {
        NSString *s = [event charactersIgnoringModifiers];
        unichar c = [s length] ? [s characterAtIndex:0] : 0;
        if (c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey) {
            LAMonitor *mon = (LAMonitor *)[self superview];
            int step = ((c == NSRightArrowFunctionKey) ^ [mon isRightToLeft]) ? 1 : -1;
            [mon stepModeBy:step];
            return;
        }
    }
    [super keyDown:event];
}
@end

// What the lists of processes and of services share: rows of one height, the
// pointer's wash, the selection and a scene that redraws only what changed.
@interface LAList : LMRowList <LMSceneView> {
    LAMonitor *owner;
    LMScene *scene;
    NSArray *rows;
    CGFloat rowHeight, scale;
    BOOL twoLines;
    NSUInteger hoveredRow, activeRow;
    NSTimeInterval pointed;   // When the pointer last moved over a row.
    LMControlMotion rowMotion;
    unsigned markStep;
    NSTrackingRectTag hoverTracking;
}
- (id)initWithOwner:(LAMonitor *)monitor;
- (void)fitRows;
- (void)setRowsForScale:(CGFloat)size target:(CGFloat)target;
- (void)redrawChanges;
// Override these two.
- (NSString *)emptyText;
- (void)composeRow:(NSUInteger)i inRect:(NSRect)row palette:(LMPalette)p rtl:(BOOL)rtl;
@end

@implementation LAList
LM_SCENE_VIEW(scene)
- (id)initWithOwner:(LAMonitor *)monitor {
    if ((self = [super initWithFrame:NSZeroRect])) {
        owner = monitor;
        scene = [[LMScene alloc] initWithView:self];
        hoveredRow = activeRow = NSNotFound;
    }
    return self;
}
- (void)dealloc {
    if (hoverTracking) { [self removeTrackingRect:hoverTracking]; hoverTracking = 0; }
    [scene forgetView]; [scene release]; [rows release];
    [super dealloc];
}
- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow && hoverTracking) {
        [self removeTrackingRect:hoverTracking];
        hoverTracking = 0;
        hoveredRow = NSNotFound;
    }
    [super viewWillMoveToWindow:newWindow];
}
- (void)redrawChanges { [scene update]; }
- (NSString *)emptyText { return nil; }
- (void)composeRow:(NSUInteger)i inRect:(NSRect)row palette:(LMPalette)p rtl:(BOOL)rtl {}
- (NSRect)rectForRow:(NSUInteger)i {
    return NSMakeRect(0,rowHeight*i,NSWidth([self bounds]),rowHeight);
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (hoverTracking) [self removeTrackingRect:hoverTracking];
    hoverTracking = [self addTrackingRect:[self visibleRect] owner:self userData:NULL assumeInside:NO];
}
- (void)hoverRow:(NSUInteger)next {
    if (next == hoveredRow) return;
    hoveredRow = next;
    if (hoveredRow != NSNotFound && hoveredRow != activeRow) {
        activeRow = hoveredRow;
        rowMotion = (LMControlMotion){0};
    }
    [scene update];
}
- (void)updateHoveredRow:(NSEvent *)event {
    NSUInteger next = NSNotFound;
    if (rowHeight && ![owner hasActiveOverlay] && !LMWindowHasActiveSheet([self window]) &&
        LMViewAcceptsPointerAtWindowPoint(self, [event locationInWindow])) {
        NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
        NSInteger idx = floor(p.y / rowHeight);
        if (idx >= 0 && (NSUInteger)idx < [rows count] && NSPointInRect(p, [self rectForRow:idx])) next = idx;
    }
    if (next != NSNotFound) pointed = [NSDate timeIntervalSinceReferenceDate];
    [self hoverRow:next];
}
- (void)mouseEntered:(NSEvent *)event {
    [[self window] setAcceptsMouseMovedEvents:YES];
    [self updateHoveredRow:event];
}
- (void)mouseMoved:(NSEvent *)event { [self updateHoveredRow:event]; }
- (void)mouseExited:(NSEvent *)event { [self hoverRow:NSNotFound]; }
- (BOOL)selectRow:(NSUInteger)i {
    if ([LMReview activeIn:[self window]] || (i!=NSNotFound && i>=[rows count])) return NO;
    [rowSelection setIndexes:i==NSNotFound ? [NSIndexSet indexSet] : [NSIndexSet indexSetWithIndex:i]];
    [scene update];
    LMAccessibilityCollectionDidChange(self);
    if (i!=NSNotFound) [self scrollRectToVisible:[self rectForRow:i]];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    if (!rowHeight || [owner hasActiveOverlay]) return;
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = floor(point.y/rowHeight);
    if (idx < 0 || (NSUInteger)idx >= [rows count]) return;
    activeRow = idx;
    LMControlActivate(&rowMotion, (id)scene);
    [[self window] makeFirstResponder:self];
    if ([event clickCount]==2) [self activateRow:idx];
    else [self selectRow:idx];
}
// Letters go to the search, wherever in the list the keyboard is.
- (void)keyDown:(NSEvent *)event {
    NSString *text = [event characters];
    unichar c = [text length] ? [text characterAtIndex:0] : 0;
    if (c > 32 && c != 127 && (c < 0xF700 || c > 0xF8FF) &&
        !([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask|NSAlternateKeyMask)) &&
        [owner typeToSearch:text]) return;
    [super keyDown:event];
}
- (void)fitRows {
    NSSize page = [[[self enclosingScrollView] contentView] bounds].size;
    NSSize size = NSMakeSize(page.width,MAX(page.height,rowHeight*[rows count]));
    if (!NSEqualSizes(size,[self frame].size)) [self setFrameSize:size];
}
- (void)setRowsForScale:(CGFloat)size target:(CGFloat)target {
    scale = size;
    twoLines = NSWidth([[[self enclosingScrollView] contentView] bounds]) < LMLayoutListMax*scale;
    rowHeight = MAX(target,ceil((twoLines ? LMSizeRow+LMTypeCaptionHeight : LMSizeRow)*scale));
    [self fitRows];
}
- (void)requestFrame:(NSTimeInterval *)requested { LMRequestFrame((id)scene, requested); }
// A chevron is announced under the number of its row after these.
enum { ChevronItems = 1<<24 };
- (void)drawSceneItem:(NSInteger)i inRect:(NSRect)rect {
    if (i >= ChevronItems) {
        i -= ChevronItems;
        BOOL shown = i & 1;
        LMDrawIcon(shown ? LMIconChevronDown : LMIconChevron,rect,LMRawColor(LMPaletteCurrent().mutedStrong),
            [owner isRightToLeft]);
        return;
    }
    [self drawSelectionForRow:i inRect:NSInsetRect([self rectForRow:i],LMSpace1,0)];
}
- (void)composeScene:(LMScene *)into inRect:(NSRect)visible {
    LMPalette p = LMPaletteCurrent();
    [into setBackground:p.canvas];
    if (!rowHeight) return;
    BOOL quiet = [owner hasActiveOverlay], rtl = [owner isRightToLeft];
    if (!quiet) LMControlUpdate(&rowMotion, scene, YES, hoveredRow != NSNotFound && hoveredRow == activeRow, NO, NO);
    if (![rows count]) {
        LAText([self emptyText],NSMakeRect(0,LMSpace4,NSWidth([self bounds]),rowHeight),
            LMTypeLabelSize*scale,YES,p.muted,NSCenterTextAlignment);
        return;
    }
    BOOL key = [[self window] isKeyWindow], focused = key && [[self window] firstResponder] == self;
    NSUInteger focus = [rowSelection focusIndex];
    NSIndexSet *chosen = [rowSelection indexes];
    for (NSUInteger i=floor(MAX(0,NSMinY(visible))/rowHeight); i<[rows count] && i*rowHeight<NSMaxY(visible); i++) {
        NSRect row = [self rectForRow:i], inner = NSInsetRect(row,LMSpace1,0);
        BOOL selected = [chosen containsIndex:i];
        if (!selected && i == activeRow && rowMotion.wash.value > 0.001 && !quiet)
            LARound(inner,LMInterpolateRadius(LMRadiusSelection,LMRadiusControlPressed,MAX(0,rowMotion.press.value)),
                p.ink,rowMotion.wash.value);
        if (selected || (focused && i == focus)) {
            // The mark travels here from the row it was on, and takes a step each time it is drawn.
            BOOL moving = selected && markReady && markY.end != 0;
            if (selected && markReady && key)
                inner = NSUnionRect(inner,NSMakeRect(NSMinX(inner),floor(markY.value),NSWidth(inner),rowHeight+LMStrokeRule));
            [into addCustom:i rect:inner state:selected | (focused && i == focus) << 1 | key << 2 |
                (uint64_t)(moving ? ++markStep : 0) << 8];
        }
        [self composeRow:i inRect:row palette:p rtl:rtl];
    }
}
@end

// Hold the model and viewport of the unfiltered collection separately from
// the live result set. An item can move while its inspector or search is open.
typedef struct { LAProcessEntry *entry; NSString *values[ColumnCount]; } LARowTexts;

@interface LAProcessList : LAList {
    NSArray *keys;            // The identity of each row.
    LARowTexts *texts, *spare; // Of the rows that were composed last.
    NSUInteger textCount, lastCount, textRoom;
    LMSelection *saved;
    NSString *savedAnchor;
    CGFloat savedOffset;
    NSRect cells[ColumnCount];
    NSString *sortLabel;
    BOOL filtered, toTop;
    LAProcessDisplayMode displayMode;
}
- (LAProcessEntry *)selected;
- (void)setDisplayMode:(LAProcessDisplayMode)mode;
- (NSArray *)rows;
- (NSArray *)heldRows:(BOOL)narrowed;
- (void)scrollToTop;                // With the next rows.
- (void)replace:(NSArray *)results filtered:(BOOL)narrowed reset:(BOOL)reset;
- (void)layout:(LABarButton **)buttons scale:(CGFloat)size target:(CGFloat)target
          sort:(LASortColumn)column ascending:(BOOL)asc appsFirst:(BOOL)first rtl:(BOOL)rtl;
@end

// Seconds without a movement of the pointer until the list sorts itself again.
static const NSTimeInterval kPointerRest = 4;

static BOOL sameProcess(LAProcessEntry *a, LAProcessEntry *b) {
    if (a == b) return YES;
    if ([a isGroup] || [b isGroup]) return [a isGroup] && [b isGroup] && [[a identity] isEqual:[b identity]];
    return [a pid] == [b pid] && [a startTimeTicks] == [b startTimeTicks];
}
// Two rows that stand for the same thing, alone and with its helpers.
static BOOL sameThing(LAProcessEntry *a, LAProcessEntry *b) {
    LAProcessEntry *one = [a mainProcess], *two = [b mainProcess];
    return one && two && sameProcess(one,two);
}
// Whether a cell says the same for two readings, without writing it out.
static BOOL sameValue(LAProcessEntry *a, LAProcessEntry *b, int column) {
    switch (column) {
        case LASortByCPU: return [a cpuPercent] == [b cpuPercent];
        case LASortByMemory: return [a rssBytes] == [b rssBytes];
        case LASortByPID: return [a pid] == [b pid] && [a isGroup] == [b isGroup];
        case LASortByThreads: return [a threads] == [b threads];
        case LASortByCPUTime: return [a cpuTimeSeconds] == [b cpuTimeSeconds];
        case LASortByIO: return [a hasIORate] == [b hasIORate] && (![a hasIORate] ||
            [a ioTotalBytesPerSec] == [b ioTotalBytesPerSec]);
        case LASortByPower: return [a hasPower] == [b hasPower] && [a powerScore] == [b powerScore] &&
            ([a powerWatts] == [b powerWatts] || (isnan([a powerWatts]) && isnan([b powerWatts])));
        default: return NO; // Not written out: the reading holds it.
    }
}
static void forget(LARowTexts *row) {
    [row->entry release];
    for (int k=0;k<ColumnCount;k++) [row->values[k] release];
    *row = (LARowTexts){0};
}

@implementation LAProcessList
- (void)dealloc {
    for (NSUInteger i=0;i<textCount;i++) forget(&texts[i]);
    free(texts); free(spare);
    [keys release]; [saved release]; [savedAnchor release]; [sortLabel release];
    [super dealloc];
}
- (NSString *)accessibilityLabel { return sortLabel; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [rows count]) return nil;
    LAProcessEntry *e = [rows objectAtIndex:i];
    NSString *label = LARowLabel(e,displayMode);
    if ([e isNotResponding]) label = [label stringByAppendingString:@", Not Responding"];
    LAHold hold = [owner holdOf:e];
    if (hold.paused) label = [label stringByAppendingString:@", Paused"];
    else if (hold.limit) label = [label stringByAppendingFormat:@", limited to %d%% of one core",hold.limit];
    if ([e rowKind] == LARowApp) label = [label stringByAppendingString:@", app"];
    if ([e mostly]) label = [label stringByAppendingFormat:@", %@",[[e mostly] lowercaseString]];
    if (displayMode == LAProcessListApps && [e isGroup])
        label = [label stringByAppendingString:[[owner outline] isOpen:e] ? @", expanded" : @", collapsed"];
    if (displayMode == LAProcessListApps && [e treeDepth]) label = [label stringByAppendingString:@", level 1"];
    return label;
}
- (NSArray *)rows { return rows; }
- (LAProcessEntry *)selected {
    NSUInteger index = [[rowSelection indexes] firstIndex];
    return index < [rows count] ? [rows objectAtIndex:index] : nil;
}
- (void)setDisplayMode:(LAProcessDisplayMode)mode {
    if (displayMode == mode) return;
    displayMode = mode;
    [scene update];
}
- (BOOL)selectRow:(NSUInteger)i {
    if (![super selectRow:i]) return NO;
    [owner settle];
    [owner selectionChanged];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i] || i==NSNotFound) return NO;
    [owner openDetail];
    return YES;
}
// The row an opened one belongs to.
- (NSUInteger)parentOfRow:(NSUInteger)i {
    while (i < [rows count] && i && [[rows objectAtIndex:i] treeDepth]) i--;
    return i;
}
- (void)keyDown:(NSEvent *)event {
    NSString *text = [event charactersIgnoringModifiers];
    unichar c = [text length] ? [text characterAtIndex:0] : 0;
    NSUInteger i = [rowSelection focusIndex];
    if (displayMode == LAProcessListApps && i < [rows count] && ![owner hasActiveOverlay] &&
        (c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey) &&
        !([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask|NSAlternateKeyMask))) {
        LAProcessEntry *row = [rows objectAtIndex:i];
        BOOL into = (c == NSRightArrowFunctionKey) ^ [owner isRightToLeft], shown = [[owner outline] isOpen:row];
        if (![row isGroup]) { if (!into && [row treeDepth]) [self selectRow:[self parentOfRow:i]]; }
        else if (into != shown) [owner toggleGroup:row];
        else if (into) [self selectRow:i+1];
        return;
    }
    [super keyDown:event];
}
- (NSRect)chevronForRow:(NSUInteger)i {
    return LMLogicalRect([self bounds],NSMakeRect(LMSpace3,rowHeight*i+(rowHeight-LMSpace3)/2,LMSpace3,LMSpace3),
        [owner isRightToLeft]);
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = rowHeight && point.y >= 0 ? floor(point.y/rowHeight) : NSNotFound;
    if (displayMode == LAProcessListApps && i < [rows count] && [[rows objectAtIndex:i] isGroup] &&
        ![owner hasActiveOverlay] && ![LMReview activeIn:[self window]]) {
        CGFloat x = [owner isRightToLeft] ? NSWidth([self bounds])-point.x : point.x;
        if (x < LMSpace7) {
            [[self window] makeFirstResponder:self];
            [owner toggleGroup:[rows objectAtIndex:i]];
            return;
        }
    }
    [super mouseDown:event];
}
// The commands for the row under the pointer, or for the one the keyboard is on.
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event {
    if ([owner hasActiveOverlay] || [LMReview activeIn:[self window]] || !rowHeight) return nil;
    NSUInteger i = [rowSelection focusIndex];
    if ([event type] != NSKeyDown) {
        NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
        i = point.y >= 0 ? floor(point.y/rowHeight) : NSNotFound;
    }
    if (i >= [rows count]) return nil;
    if (![[rowSelection indexes] containsIndex:i]) [self selectRow:i];
    return [owner processMenu];
}
- (NSMenu *)menuForEvent:(NSEvent *)event { return [self lumenContextMenuForEvent:event]; }
- (NSRect)lumenContextMenuAnchor {
    NSUInteger i = [rowSelection focusIndex];
    return i < [rows count] ? NSIntersectionRect([self visibleRect],[self rectForRow:i]) : [self visibleRect];
}
- (void)copy:(id)sender { [owner copyInfo:sender]; }
- (NSString *)emptyText { return filtered ? @"No matches · Clear filters" : nil; }
// The identities of new rows, taken from the last ones where the process is the
// same. The same array comes back when the rows are the same in the same order.
- (NSArray *)keysForRows:(NSArray *)next {
    NSUInteger count = [next count], had = [rows count];
    if (count != had && !count) return [NSArray array];
    LAProcessEntry **fresh = malloc((count+had+1)*sizeof(id)), **shown = fresh+count;
    NSString **names = malloc((count+had+1)*sizeof(id)), **known = names+count;
    [next getObjects:fresh];
    [rows getObjects:shown];
    [keys getObjects:known];
    NSMapTable *places = nil;
    BOOL same = keys && count == had;
    for (NSUInteger i=0;i<count;i++) {
        if (i < had && sameProcess(fresh[i],shown[i])) { names[i] = known[i]; continue; }
        same = NO;
        if (!places) {
            places = NSCreateMapTable(NSIntegerMapKeyCallBacks,NSIntegerMapValueCallBacks,had);
            for (NSUInteger j=0;j<had;j++)
                if (![shown[j] isGroup]) NSMapInsert(places,(void *)(intptr_t)[shown[j] pid],(void *)(j+1));
        }
        NSUInteger at = (NSUInteger)NSMapGet(places,(void *)(intptr_t)[fresh[i] pid]);
        names[i] = at && sameProcess(fresh[i],shown[at-1]) ? known[at-1] : [fresh[i] identity];
    }
    NSArray *result = same ? keys : [NSArray arrayWithObjects:names count:count];
    if (places) NSFreeMapTable(places);
    free(fresh); free(names);
    return result;
}
// While a person reaches for a row the numbers go on, and the rows trade places
// once the pointer has rested. A tree keeps its own order.
- (NSArray *)heldRows:(BOOL)narrowed {
    return narrowed == filtered && hoveredRow != NSNotFound && displayMode != LAProcessListTree &&
        [NSDate timeIntervalSinceReferenceDate]-pointed < kPointerRest ? rows : nil;
}
- (void)scrollToTop { toTop = YES; }
- (void)replace:(NSArray *)results filtered:(BOOL)narrowed reset:(BOOL)reset {
    NSRect visible = [[[self enclosingScrollView] contentView] bounds];
    CGFloat y = NSMinY(visible);
    NSUInteger focus = [rowSelection focusIndex];
    // The top stays the top, where the busiest are. Further down the row a person is on stays under their eyes.
    BOOL atTop = y < 1;
    BOOL follow = focus < [rows count] && NSIntersectsRect(visible,[self rectForRow:focus]);
    NSUInteger first = follow ? focus : (rowHeight ? floor(y/rowHeight) : 0);
    NSString *anchor = first<[keys count] ? [[[keys objectAtIndex:first] retain] autorelease] : nil;
    CGFloat offset = y-first*rowHeight;
    if (!reset && displayMode != LAProcessListApps && [self heldRows:narrowed]) results = LAKeepingOrder(rows,results);
    LAProcessEntry *had = [[[self selected] retain] autorelease];
    NSArray *next = [self keysForRows:results];
    // Whether a row was added, was removed or moved, or another is selected.
    BOOL moved = reset || next != keys || narrowed != filtered;
    if (narrowed && !filtered) {
        saved = [rowSelection copy];
        savedAnchor = [anchor copy];
        savedOffset = rowHeight ? offset/rowHeight : 0;
    } else if (!narrowed && filtered) {
        [rowSelection release]; rowSelection = saved; saved = nil;
        anchor = [savedAnchor autorelease]; savedAnchor = nil;
        offset = savedOffset*rowHeight;
        atTop = reset = NO;
    }
    filtered = narrowed;
    [results retain]; [rows release]; rows = results;
    if (hoveredRow >= [rows count]) hoveredRow = NSNotFound;
    if (next != keys) { [keys release]; keys = [next retain]; }
    if (!moved && !toTop) { [scene update]; return; }
    // The mark of the selection travels when a person moves it. It goes with a row that the list moved.
    markReady = NO;
    if (reset) {
        anchor = nil;
        y = 0;
        [rowSelection setIndexes:[NSIndexSet indexSet]];
    }
    [rowSelection publish:keys];
    // An app that got its first helper, or lost its last, is still the one that was chosen.
    if (had && !reset && ![[rowSelection indexes] count] && ![keys containsObject:[had identity]])
        for (NSUInteger i=0;i<[rows count];i++)
            if (sameThing(had,[rows objectAtIndex:i])) { [rowSelection setIndexes:[NSIndexSet indexSetWithIndex:i]]; break; }
    if ([keys count] && ![[rowSelection indexes] count] && (reset || ![rowSelection focusedKey]))
        [rowSelection setIndexes:[NSIndexSet indexSetWithIndex:0]];
    [self fitRows];
    NSUInteger index = anchor ? [keys indexOfObject:anchor] : NSNotFound;
    if (index == NSNotFound && follow && !reset) index = [rowSelection focusIndex];
    if (index != NSNotFound) y = index*rowHeight+offset;
    if (atTop || toTop) y = 0;
    toTop = NO;
    y = MAX(0,MIN(y,NSHeight([self frame])-NSHeight(visible)));
    if (y != NSMinY([[[self enclosingScrollView] contentView] bounds])) {
        // The rows trade places too. Moving the old picture takes one more of the whole list, kept for the next.
        NSClipView *clip = [[self enclosingScrollView] contentView];
        [clip setCopiesOnScroll:NO];
        [self scrollPoint:NSMakePoint(0,y)];
        [clip setCopiesOnScroll:YES];
    }
    [scene update];
    LMAccessibilityCollectionDidChange(self);
}
- (void)layout:(LABarButton **)buttons scale:(CGFloat)size target:(CGFloat)target
          sort:(LASortColumn)column ascending:(BOOL)asc appsFirst:(BOOL)first rtl:(BOOL)rtl {
    CGFloat old = rowHeight;
    CGFloat scroll = NSMinY([[[self enclosingScrollView] contentView] bounds]);
    [self setRowsForScale:size target:target];
    if (old && old!=rowHeight) [self scrollPoint:NSMakePoint(0,scroll*rowHeight/old)];
    [sortLabel release];
    sortLabel = first ? [@"Processes, apps first, by CPU" retain] : [[NSString alloc]
        initWithFormat:@"Processes by %@, %@",columns[column],asc ? @"ascending" : @"descending"];
    CGFloat width = NSWidth([self bounds]), free = width;
    // Reserve identity first. Reintroduce measurements in priority order.
    CGFloat widths[ColumnCount] = {0};
    int priority[] = {LASortByCPU,LASortByMemory,LASortByPower,LASortByPID,LASortByUser,LASortByThreads,LASortByCPUTime,LASortByIO};
    NSString *examples[] = {@"% of core ↓",@"999.9 MiB",@"4194304",@"Process",@"systemd",@"Threads ↓",@"CPU time ↓",@"999.9 MiB/s",@"Est. power ↓"};
    if (column == LASortByIO || column == LASortByPower) {
        CGFloat preferred = ceil(LMSceneTextWidth(examples[column],LMTypeLabelSize*scale,YES))+2*LMSpace3;
        if (free >= preferred+(LMLayoutNavigationMin-LMSpace10)*scale) {
            widths[column] = preferred;
            free -= preferred;
        }
    }
    for (int i=0;i<ColumnCount-1;i++) {
        int k = priority[i];
        if (widths[k] > 0) continue;
        if (k==LASortByIO && width < 1220*scale) continue;
        // The smallest window has room for CPU and memory, with less air around them.
        CGFloat preferred = ceil(LMSceneTextWidth(examples[k],LMTypeLabelSize*scale,YES))+2*(twoLines ? LMSpace2 : LMSpace3);
        if (!twoLines && (k==LASortByMemory || k==LASortByUser || k==LASortByPID)) preferred += LMSpace3;
        if (k==LASortByPID && twoLines) continue;
        if (free < preferred+(LMLayoutNavigationMin-LMSpace10-(twoLines ? LMSpace3 : 0))*scale) break;
        widths[k] = preferred;
        free -= preferred;
    }
    widths[LASortByName] = free;
    int order[] = {LASortByName,LASortByPID,LASortByUser,LASortByCPU,LASortByPower,LASortByMemory,LASortByThreads,LASortByCPUTime,LASortByIO};
    CGFloat x = 0;
    NSRect clip = [[self enclosingScrollView] frame];
    for (int i=0;i<ColumnCount;i++) {
        int k = order[i];
        cells[k] = LMLogicalRect([self bounds],NSMakeRect(x,0,widths[k],rowHeight),rtl);
        [buttons[k] setHidden:widths[k]==0 || [self isHiddenOrHasHiddenAncestor]];
        if (widths[k]) {
            BOOL sorted = k==column && !first;
            NSString *label = [heading(k) stringByAppendingString:!sorted ? @"" : asc ? @" ↑" : @" ↓"];
            [buttons[k] configure:sorted ? sortLabel : [NSString stringWithFormat:@"Sort by %@%@",columns[k],
                    k==LASortByCPU ? @", where 100% is one core" : k==LASortByPower ? @", estimated" : @""]
                label:label selected:sorted palette:LMPaletteCurrent()];
            CGFloat width = k==LASortByName ? MIN(widths[k],LMLayoutListMin*scale/2) : widths[k];
            [buttons[k] setFrame:NSMakeRect(NSMinX(clip)+NSMinX(cells[k]),NSMinY(clip)-target,width,target)];
        }
        x += widths[k];
    }
    [scene update];
}
- (void)composeScene:(LMScene *)into inRect:(NSRect)visible {
    LARowTexts *last = texts;
    NSUInteger count = textCount, room = rowHeight ? ceil(NSHeight(visible)/rowHeight)+2 : 0;
    if (room > textRoom) {
        texts = realloc(texts,room*sizeof(*texts)); spare = realloc(spare,room*sizeof(*spare));
        last = texts;
        textRoom = room;
    }
    texts = spare; spare = last; textCount = 0;
    lastCount = count;
    [super composeScene:into inRect:visible];
    for (NSUInteger i=0;i<lastCount;i++) forget(&spare[i]);
    lastCount = 0;
}
// What a row says. A figure that is as it was in the last picture is not written out again.
- (LARowTexts *)textsFor:(LAProcessEntry *)e {
    LARowTexts *now = &texts[textCount++], *last = NULL;
    for (NSUInteger i=0;i<lastCount && !last;i++) if ([spare[i].entry pid] == [e pid]) last = &spare[i];
    now->entry = [e retain];
    for (int k=0;k<ColumnCount;k++)
        now->values[k] = [last && sameValue(e,last->entry,k) ? last->values[k] : LARowValue(e,k) retain];
    return now;
}
- (void)composeRow:(NSUInteger)i inRect:(NSRect)row palette:(LMPalette)p rtl:(BOOL)isRTL {
    LAProcessEntry *e = [rows objectAtIndex:i];
    LMScene *into = [LMScene composing];
    NSString **values = [self textsFor:e]->values;
    for (int k=0;k<ColumnCount;k++) {
        if (!NSWidth(cells[k])) continue;
        NSRect field = NSOffsetRect(cells[k],0,NSMinY(row));
        if (k == LASortByName) {
            NSRect origField = field;
            NSUInteger depth = MIN([e treeDepth], (NSUInteger)8);
            CGFloat step = LMSpace4;
            // The outline keeps room for the chevrons before every row.
            CGFloat lead = displayMode == LAProcessListApps ? step : 0;
            CGFloat indent = MIN(lead + depth * step, MAX(0, NSWidth(origField) - LMSpace7 - LMSpace8));
            if (lead && [e isGroup])
                [into addCustom:ChevronItems+[[owner outline] isOpen:e] rect:[self chevronForRow:i]
                    state:p.mutedStrong | (uint64_t)isRTL << 32];
            if (depth && indent >= LMSpace2) {
                CGFloat midY = round(NSMidY(row));
                CGFloat gx = round(NSMinX(origField) + indent - step + LMSpace4 + LMSpace1);
                CGFloat armEnd = NSMinX(origField) + indent + LMSpace4 - 2;
                if (gx >= NSMinX(origField) + LMSpace1 && armEnd > gx) {
                    NSRect vLine = NSMakeRect(gx, NSMinY(row), LMStrokeRule,
                        [e treeLastChild] ? (midY - NSMinY(row) + LMStrokeRule) : NSHeight(row));
                    NSRect hLine = NSMakeRect(gx, midY, armEnd - gx, LMStrokeRule);
                    LAFill(LMLogicalRect(origField, vLine, isRTL), p.border);
                    LAFill(LMLogicalRect(origField, hLine, isRTL), p.border);
                }
            }
            BOOL silent = [e isNotResponding];
            unsigned ink = silent ? p.critical : [e stateChar]=='R' ? p.success : [e stateChar]=='D' ? p.warning :
                [e stateChar]=='Z' || [e stateChar]=='T' ? p.critical : p.outline;
            NSRect dotRect = LMLogicalRect(origField,
                NSMakeRect(NSMinX(origField)+indent+LMSpace4,NSMidY(row)-LMSpace1,LMSpace2,LMSpace2), isRTL);
            [into addOval:dotRect color:ink filled:silent || ([e stateChar]!='S' && [e stateChar]!='I')];
            if (isRTL) {
                field.origin.x += LMSpace2;
                field.size.width = MAX(0, field.size.width - (indent + LMSpace7 + LMSpace2));
            } else {
                field.origin.x += indent + LMSpace7;
                field.size.width = MAX(0, field.size.width - (indent + LMSpace7 + LMSpace2));
            }
            // That an app hangs is said wherever its name still has room beside it.
            // So is that it is paused or held to a share of a core.
            LAHold hold = [owner holdOf:e];
            NSString *held = silent ? @"Not Responding" : hold.paused ? @"Paused" :
                hold.limit ? [NSString stringWithFormat:@"Limit %d%%",hold.limit] : nil;
            CGFloat state = held ? ceil(LMSceneTextWidth(held,LMTypeCaptionSize*scale,YES))+LMSpace2 :
                LMSpace10*scale+LMSpace6;
            if (twoLines) {
                NSRect second = field;
                second.origin.y = NSMidY(row);
                second.size.height = LMTypeLabelHeight*scale;
                if (!isRTL) second.size.width = MAX(0, NSWidth([self bounds])-second.origin.x-LMSpace2);
                NSString *caption = LARowCaption(e);
                if (held) caption = [NSString stringWithFormat:@"%@   ·   %@",held,caption];
                LAText(caption,second,LMTypeCaptionSize*scale,NO,silent ? p.critical : p.muted,
                    isRTL ? NSRightTextAlignment : NSLeftTextAlignment);
            } else if (NSWidth(field)>(held ? state+LMSpace8*scale : LMLayoutNavigationMin*scale)) {
                static NSString *kinds[] = {nil,@"App",@"Background",@"System"};
                NSString *word = held ? held : [e isGroup] || [e rowKind] == LARowApp ? kinds[[e rowKind]] : nil;
                LAText(word ?: [e stateLabel],field,LMTypeCaptionSize*scale,held != nil,silent ? p.critical : p.muted,
                    isRTL ? NSLeftTextAlignment : NSRightTextAlignment);
                if (isRTL) field.origin.x += state;
                field.size.width -= state;
            }
        } else {
            double share = k==LASortByCPU ? [e cpuCorePercent] :
                k==LASortByPower && [e hasPower] && [e powerScore] >= 1.0 ? [e powerScore] : 0;
            if (share > 0) {
                CGFloat maxW = MAX(0, NSWidth(field) - 2*LMSpace2);
                CGFloat barW = MIN(maxW, MAX(LMStrokeFocus, maxW * MIN(1.0, share / 100.0)));
                // Under the figure, which in two lines is above the caption.
                CGFloat barY = twoLines ? NSMidY(field)-LMStrokeFocus : NSMaxY(field)-LMSpace1;
                LARound(NSMakeRect(NSMinX(field)+LMSpace2, barY, barW, LMStrokeFocus),
                    LMStrokeFocus*0.5,p.accentText,1);
            }
            field = NSInsetRect(field,LMSpace2,0);
        }
        if (twoLines) {
            field.size.height = LMTypeLabelHeight*scale;
            field.origin.y += LMSpace1;
        }
        if (k == LASortByName && [e isGroup] && [e groupMemberCount] > 1) {
            NSString *badge = [NSString stringWithFormat:@"%lu",(unsigned long)[e groupMemberCount]];
            CGFloat badgeW = ceil(LMSceneTextWidth(badge,LMTypeCaptionSize*scale,YES)) + LMSpace3;
            CGFloat badgeH = ceil(LMTypeCaptionHeight*scale) + 2;
            NSRect nameField = field;
            BOOL showBadge = NSWidth(field) > badgeW + LMSpace7;
            if (showBadge) {
                nameField.size.width -= badgeW + LMSpace2;
                if (isRTL) nameField.origin.x += badgeW + LMSpace2;
            }
            NSSize drawn;
            LMSceneFit(values[k],NSWidth(nameField),LMTypeLabelSize*scale,YES,&drawn);
            CGFloat drawnW = ceil(drawn.width);
            LAText(values[k],nameField,LMTypeLabelSize*scale,YES,p.ink,
                isRTL ? NSRightTextAlignment : NSLeftTextAlignment);
            if (showBadge) {
                CGFloat bx = isRTL ? NSMaxX(nameField) - drawnW - LMSpace2 - badgeW : NSMinX(nameField) + drawnW + LMSpace2;
                NSRect pill = NSMakeRect(round(bx), round(NSMidY(nameField) - badgeH/2), badgeW, badgeH);
                LARound(pill,LMRadiusSelection,p.segmentedBg,1);
                LAText(badge,pill,LMTypeCaptionSize*scale,YES,p.muted,NSCenterTextAlignment);
                // Who in the group it is, where the whole of it fits.
                CGFloat mostW = [e mostly] ? ceil(LMSceneTextWidth([e mostly],LMTypeCaptionSize*scale,NO))+LMSpace1 : 0;
                CGFloat mostX = isRTL ? NSMinX(pill)-LMSpace2-mostW : NSMaxX(pill)+LMSpace2;
                if (mostW && (isRTL ? mostX >= NSMinX(field) : mostX+mostW <= NSMaxX(field)))
                    LAText([e mostly],NSMakeRect(mostX,NSMinY(nameField),mostW,NSHeight(nameField)),
                        LMTypeCaptionSize*scale,NO,p.muted,isRTL ? NSRightTextAlignment : NSLeftTextAlignment);
            }
            continue;
        }
        unsigned textInk = ((k==LASortByCPU && [e cpuPercent]>0) ||
            (k==LASortByPower && [e hasPower] && [e powerScore] >= 1.0)) ? p.accentText :
            ((k==LASortByIO && ![e hasIORate]) ||
             (k==LASortByPower && (![e hasPower] || [e powerScore] < 0.05)) ||
             (k==LASortByPID && [e isGroup])) ? p.muted : p.ink;
        NSTextAlignment align = k==LASortByName ? (isRTL ? NSRightTextAlignment : NSLeftTextAlignment) : NSCenterTextAlignment;
        LAText(values[k],field,LMTypeLabelSize*scale,k==LASortByName,textInk,align);
    }
}
@end

static NSString * const LAServiceHeaders[] = {@"Service",@"Scope",@"State",@"% of core",@"Memory",@"Description"};

// Sticky column header for the Services tab.
@interface LAServiceHeader : NSView {
    NSRect cells[6];
    CGFloat scale;
    BOOL twoLines, rtl;
}
- (void)updateCells:(const NSRect *)rects scale:(CGFloat)s twoLines:(BOOL)compact rtl:(BOOL)isRTL;
@end

@implementation LAServiceHeader
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)updateCells:(const NSRect *)rects scale:(CGFloat)s twoLines:(BOOL)compact rtl:(BOOL)isRTL {
    if (!memcmp(cells,rects,sizeof(cells)) && scale == s && twoLines == compact && rtl == isRTL) return;
    for (int i=0;i<6;i++) cells[i] = rects[i];
    scale = s; twoLines = compact; rtl = isRTL;
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    LAFill(dirty, p.windowBg);
    NSRect b = [self bounds];
    LAFill(NSMakeRect(0, NSHeight(b)-LMStrokeRule, NSWidth(b), LMStrokeRule), p.border);
    if (twoLines) {
        NSRect lead = LMLogicalRect(b, NSMakeRect(LMSpace4, 0, NSWidth(b)-2*LMSpace4, NSHeight(b)), rtl);
        LAText(@"Service", lead, LMTypeCaptionSize*scale, YES, p.muted, rtl ? NSRightTextAlignment : NSLeftTextAlignment);
        return;
    }
    for (int k=0;k<6;k++) {
        if (!NSWidth(cells[k])) continue;
        NSRect f = NSMakeRect(NSMinX(cells[k]), 0, NSWidth(cells[k]), NSHeight(b));
        if (k==0) {
            if (rtl) f.size.width = MAX(0, f.size.width - LMSpace4);
            else { f.origin.x += LMSpace4; f.size.width = MAX(0, f.size.width - LMSpace4); }
        } else {
            f = NSInsetRect(f, LMSpace2, 0);
        }
        NSTextAlignment align = (k==0 || k==5) ? (rtl ? NSRightTextAlignment : NSLeftTextAlignment) : NSCenterTextAlignment;
        LAText(LAServiceHeaders[k], f, LMTypeCaptionSize*scale, YES, p.muted, align);
    }
}
@end

// Read-only systemd services list matching LAProcessList visual language.
@interface LAServiceList : LAList {
    NSString *emptyMessage;
    NSRect cells[6];
}
- (void)replace:(NSArray *)results emptyMessage:(NSString *)empty reset:(BOOL)reset;
- (void)layoutForScale:(CGFloat)size target:(CGFloat)target rtl:(BOOL)rtl header:(LAServiceHeader *)hdr;
@end

@implementation LAServiceList
- (void)dealloc { [emptyMessage release]; [super dealloc]; }
- (NSString *)emptyText { return emptyMessage ?: @"No services found"; }
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"Systemd services, %lu shown",(unsigned long)[rows count]];
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    return i < [rows count] ? LAServiceLabel([rows objectAtIndex:i]) : nil;
}
- (void)replace:(NSArray *)results emptyMessage:(NSString *)empty reset:(BOOL)reset {
    [results retain]; [rows release]; rows = results;
    [empty retain]; [emptyMessage release]; emptyMessage = empty;
    if (hoveredRow >= [rows count]) hoveredRow = NSNotFound;
    NSArray *keys = [rows valueForKey:@"identity"];
    if (reset) [rowSelection setIndexes:[NSIndexSet indexSet]];
    [rowSelection publish:keys];
    if ([keys count] && ![[rowSelection indexes] count])
        [rowSelection setIndexes:[NSIndexSet indexSetWithIndex:0]];
    [self fitRows];
    if (reset) [self scrollPoint:NSZeroPoint];
    [scene update];
}
- (void)layoutForScale:(CGFloat)size target:(CGFloat)target rtl:(BOOL)rtl header:(LAServiceHeader *)hdr {
    [self setRowsForScale:size target:target];
    CGFloat width = NSWidth([self bounds]);
    CGFloat w[6] = {0};
    if (twoLines) {
        w[0] = width;
    } else {
        CGFloat bold = LMTypeLabelSize*scale;
        CGFloat scopeW = ceil(LMSceneTextWidth(@"System", bold, YES)) + 2*LMSpace3;
        CGFloat stateW = ceil(LMSceneTextWidth(@"active · running", bold, YES)) + 2*LMSpace3;
        CGFloat cpuW = ceil(LMSceneTextWidth(LAServiceHeaders[3], LMTypeCaptionSize*scale, YES)) + 2*LMSpace3;
        CGFloat memW = ceil(LMSceneTextWidth(@"999.9 MiB", bold, YES)) + 2*LMSpace3;
        CGFloat free = width;
        if (free > scopeW + stateW + 180*scale) { w[1] = scopeW; free -= scopeW; w[2] = stateW; free -= stateW; }
        if (free > cpuW + 180*scale) { w[3] = cpuW; free -= cpuW; }
        if (free > memW + 180*scale) { w[4] = memW; free -= memW; }
        CGFloat unitW = MIN(320*scale, MAX(180*scale, floor(free * 0.45)));
        if (free - unitW >= 120*scale) {
            w[0] = unitW;
            w[5] = free - unitW;
        } else {
            w[0] = free;
        }
    }
    CGFloat x = 0;
    for (int k=0;k<6;k++) {
        cells[k] = LMLogicalRect([self bounds], NSMakeRect(x, 0, w[k], rowHeight), rtl);
        x += w[k];
    }
    [hdr updateCells:cells scale:scale twoLines:twoLines rtl:rtl];
    [scene update];
}
- (void)composeRow:(NSUInteger)i inRect:(NSRect)row palette:(LMPalette)p rtl:(BOOL)isRTL {
    LAServiceEntry *e = [rows objectAtIndex:i];
    NSArray *vals = LAServiceValues(e);
    for (int k=0;k<6;k++) {
        if (!NSWidth(cells[k])) continue;
        NSRect field = NSOffsetRect(cells[k], 0, NSMinY(row));
        if (k == 0) {
            NSRect origField = field;
            unsigned dotInk = [e isRunning] ? p.success : [e isFailed] ? p.critical : p.outline;
            NSRect dotRect = LMLogicalRect(origField,
                NSMakeRect(NSMinX(origField)+LMSpace4, NSMidY(row)-LMSpace1, LMSpace2, LMSpace2), isRTL);
            [[LMScene composing] addOval:dotRect color:dotInk filled:[e isRunning] || [e isFailed]];
            if (isRTL) {
                field.origin.x += LMSpace2;
                field.size.width = MAX(0, field.size.width - (LMSpace7 + LMSpace2));
            } else {
                field.origin.x += LMSpace7;
                field.size.width = MAX(0, field.size.width - (LMSpace7 + LMSpace2));
            }
            if (twoLines) {
                NSRect second = field;
                second.origin.y = NSMidY(row);
                second.size.height = LMTypeLabelHeight*scale;
                LAText(LAServiceCaption(e), second, LMTypeCaptionSize*scale, NO, p.muted,
                    isRTL ? NSRightTextAlignment : NSLeftTextAlignment);
                field.size.height = LMTypeLabelHeight*scale;
                field.origin.y += LMSpace1;
            }
        } else {
            field = NSInsetRect(field, LMSpace2, 0);
        }
        unsigned textInk = p.ink;
        if (k == 2) textInk = [e isFailed] ? p.critical : [e isRunning] ? p.success : p.muted;
        else if (k == 3) textInk = ([e processCount] > 0 && [e cpuPercent] > 0) ? p.accentText : p.muted;
        else if (k == 4) textInk = [e rssBytes] > 0 ? p.ink : p.muted;
        else if (k == 5 || k == 1) textInk = p.muted;
        NSTextAlignment align = (k==0 || k==5) ? (isRTL ? NSRightTextAlignment : NSLeftTextAlignment) : NSCenterTextAlignment;
        LAText([vals objectAtIndex:k], field, LMTypeLabelSize*scale, k==0, textInk, align);
    }
}
@end

// Compact Flight Recorder timeline scrubber placed in the footer while paused.
@interface LARecorderScrubber : NSView {
    LAMonitor *owner;
    NSUInteger count, index;
    double offsetSeconds;
    CGFloat scale;
    BOOL rtl;
}
- (id)initWithOwner:(LAMonitor *)monitor;
- (void)updateCount:(NSUInteger)total index:(NSUInteger)current offsetSeconds:(double)offset scale:(CGFloat)s rtl:(BOOL)isRTL;
@end

@implementation LARecorderScrubber
- (id)initWithOwner:(LAMonitor *)monitor {
    if ((self = [super initWithFrame:NSZeroRect])) owner = monitor;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (void)updateCount:(NSUInteger)total index:(NSUInteger)current offsetSeconds:(double)offset scale:(CGFloat)s rtl:(BOOL)isRTL {
    count = total; index = current; offsetSeconds = offset; scale = s; rtl = isRTL;
    [self setNeedsDisplay:YES];
}
- (NSString *)offsetText { return LARecorderText(count,index,offsetSeconds); }
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"Flight Recorder, %@", [self offsetText]];
}
- (NSRect)trackRectInBounds:(NSRect)b {
    CGFloat labelW = MIN(floor(NSWidth(b) * 0.5),
        ceil([LMFont(LMTypeCaptionSize*scale, NO) widthOfString:@"-999s · 60/60"]) + LMSpace2);
    CGFloat trackW = MAX(24, NSWidth(b) - labelW - LMSpace2);
    return LMLogicalRect(b, NSMakeRect(LMSpace1, 0, trackW, NSHeight(b)), rtl);
}
- (void)scrubToPoint:(NSPoint)pt {
    if (count < 2) return;
    NSRect track = [self trackRectInBounds:[self bounds]];
    CGFloat r = 5;
    CGFloat minX = NSMinX(track) + r, barW = MAX(1, NSWidth(track) - 2*r);
    double frac = (pt.x - minX) / barW;
    if (rtl) frac = 1.0 - frac;
    frac = MIN(1.0, MAX(0.0, frac));
    NSUInteger target = (NSUInteger)llround(frac * (double)(count - 1));
    if (target != index) [owner selectRecorderIndex:target];
}
- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    [self scrubToPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
}
- (void)mouseDragged:(NSEvent *)event {
    [self scrubToPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
}
- (void)keyDown:(NSEvent *)event {
    if (count < 2) { [super keyDown:event]; return; }
    NSString *s = [event charactersIgnoringModifiers];
    unichar c = [s length] ? [s characterAtIndex:0] : 0;
    if (c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey) {
        int step = ((c == NSRightArrowFunctionKey) ^ rtl) ? 1 : -1;
        NSInteger next = (NSInteger)index + step;
        if (next >= 0 && (NSUInteger)next < count) [owner selectRecorderIndex:(NSUInteger)next];
        return;
    }
    if (c == NSHomeFunctionKey) { [owner selectRecorderIndex:0]; return; }
    if (c == NSEndFunctionKey) { [owner selectRecorderIndex:count - 1]; return; }
    [super keyDown:event];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    NSRect track = [self trackRectInBounds:b];
    CGFloat r = 5, barH = LMSizeProgressTrack;
    CGFloat barMinX = NSMinX(track) + r, barW = MAX(1, NSWidth(track) - 2*r);
    CGFloat midY = round(NSMidY(b));
    NSRect fullBar = NSMakeRect(barMinX, midY - barH/2, barW, barH);
    [LMRawColor(p.border) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:fullBar xRadius:barH/2 yRadius:barH/2] fill];
    double frac = count > 1 ? (double)index / (double)(count - 1) : 1.0;
    CGFloat hx = rtl ? (barMinX + barW - frac * barW) : (barMinX + frac * barW);
    NSRect fillBar = rtl
        ? NSMakeRect(hx, midY - barH/2, barMinX + barW - hx, barH)
        : NSMakeRect(barMinX, midY - barH/2, hx - barMinX, barH);
    if (NSWidth(fillBar) > 0.5) {
        [LMRawColor(p.accentText) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:fillBar xRadius:barH/2 yRadius:barH/2] fill];
    }
    NSRect knob = NSMakeRect(round(hx - r), round(midY - r), 2*r, 2*r);
    if ([[self window] firstResponder] == self && [[self window] isKeyWindow]) {
        [LMRawColor(p.accentFocus) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(knob, -LMStrokeFocus, -LMStrokeFocus)] fill];
    }
    [LMRawColor(p.accentText) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:knob] fill];
    NSRect labelRect = rtl
        ? NSMakeRect(0, 0, MAX(0, NSMinX(track) - LMSpace1), NSHeight(b))
        : NSMakeRect(NSMaxX(track) + LMSpace1, 0, MAX(0, NSWidth(b) - NSMaxX(track) - LMSpace1), NSHeight(b));
    LAText([self offsetText], labelRect, LMTypeCaptionSize*scale, NO, p.muted,
        rtl ? NSLeftTextAlignment : NSRightTextAlignment);
}
@end

// What is selected, in two lines beside the commands for it.
@interface LAChosen : LAReadout {
    NSString *title, *about, *under;
}
- (void)showTitle:(NSString *)name about:(NSString *)what under:(NSString *)line scale:(CGFloat)textScale;
@end
@implementation LAChosen
- (BOOL)acceptsFirstResponder { return NO; }
- (void)dealloc { [title release]; [about release]; [under release]; [super dealloc]; }
- (unsigned)background { return LMPaletteCurrent().windowBg; }
- (NSString *)accessibilityLabel {
    return [title length] ? [NSString stringWithFormat:@"Selected: %@, %@. %@",title,about,under] : about;
}
- (void)showTitle:(NSString *)name about:(NSString *)what under:(NSString *)line scale:(CGFloat)textScale {
    BOOL same = scale == textScale && (title == name || [title isEqual:name]) && (about == what || [about isEqual:what]) &&
        (under == line || [under isEqual:line]);
    if (same) return;
    [title release]; title = [name copy];
    [about release]; about = [what copy];
    [under release]; under = [line copy];
    scale = textScale;
    laidWidth = -1;
    [scene update];
}
- (CGFloat)layoutWidth:(CGFloat)width draw:(BOOL)draw {
    LMPalette p = LMPaletteCurrent();
    BOOL right = LMViewIsRTL(self);
    CGFloat first = LMTypeLabelHeight*scale, second = LMTypeCaptionHeight*scale;
    if (!draw) return first+second;
    NSRect b = [self bounds], line = NSMakeRect(0,floor((NSHeight(b)-first-second)/2),width,first);
    NSTextAlignment side = right ? NSRightTextAlignment : NSLeftTextAlignment;
    CGFloat w = [title length] ? MIN(width,ceil(LMSceneTextWidth(title,LMTypeLabelSize*scale,YES))+LMSpace3) : 0;
    LAText(title,LMLogicalRect(b,NSMakeRect(0,NSMinY(line),w,first),right),LMTypeLabelSize*scale,YES,p.ink,side);
    LAText(about,LMLogicalRect(b,NSMakeRect(w,NSMinY(line),MAX(0,width-w),first),right),LMTypeCaptionSize*scale,NO,p.muted,side);
    LAText(under,NSMakeRect(0,NSMaxY(line),width,second),LMTypeCaptionSize*scale,NO,p.muted,side);
    return first+second;
}
@end

// The sections of System under each other. A folded one keeps its heading, and nothing is read for it.
@interface LASystemPage : NSView {
    LAMonitor *owner;
    LMDisclosureRow *heads[LASectionCount];
    LAStats *parts[LASectionCount];
    BOOL open[LASectionCount];
    CGFloat scale;
}
- (id)initWithOwner:(LAMonitor *)monitor;
- (void)update:(LAProcSampler *)sample scale:(CGFloat)size fahrenheit:(BOOL)fahrenheit slowed:(BOOL)slowed;
- (void)refreshAppearance;
- (LAProcSampler *)sample;
- (LANeeds)needs;
- (BOOL)isOpen:(LASection)section;
- (void)setOpen:(BOOL)flag section:(LASection)section;
- (CGFloat)heightForWidth:(CGFloat)width;
- (void)arrange;
- (CGFloat)topOf:(LASection)section;
- (LASection)sectionAt:(CGFloat)y;
- (NSView *)firstHeading;
- (void)scrollFor:(unichar)c;
@end
@implementation LASystemPage
- (id)initWithOwner:(LAMonitor *)monitor {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    owner = monitor;
    scale = 1;
    NSArray *folded = [[NSUserDefaults standardUserDefaults] stringArrayForKey:@"SystemFolded"];
    for (int i=LAProcessor;i<LASectionCount;i++) {
        open[i] = ![folded containsObject:LASectionNames[i]];
        heads[i] = [[[LMDisclosureRow alloc] initWithFrame:NSZeroRect] autorelease];
        [heads[i] setTag:i];
        [heads[i] setTarget:self]; [heads[i] setAction:@selector(toggle:)];
        [heads[i] setExpanded:open[i]];
        [heads[i] setSpoken:LASectionNames[i] help:nil];
        [self addSubview:heads[i]];
        parts[i] = [[[LAStats alloc] initWithSection:i] autorelease];
        [parts[i] setHidden:!open[i]];
        [self addSubview:parts[i]];
    }
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (LAProcSampler *)sample { return [parts[LAProcessor] sample]; }
- (void)refreshAppearance {
    NSDictionary *look = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeHeadingSize*scale,YES),NSFontAttributeName,
        LMRawColor(LMPaletteCurrent().ink),NSForegroundColorAttributeName,nil];
    for (int i=LAProcessor;i<LASectionCount;i++) {
        [heads[i] setTextScale:scale];
        [heads[i] setLabel:[[[NSAttributedString alloc] initWithString:LASectionNames[i] attributes:look] autorelease]
            suffix:nil trailing:nil];
        [heads[i] setNeedsDisplay:YES];
        [parts[i] setNeedsDisplay:YES];
    }
    [self setNeedsDisplay:YES];
}
- (void)update:(LAProcSampler *)sample scale:(CGFloat)size fahrenheit:(BOOL)fahrenheit slowed:(BOOL)slowed {
    if (size != scale) { scale = size; [self refreshAppearance]; }
    [parts[LATemperatures] setSlowed:slowed];
    for (int i=LAProcessor;i<LASectionCount;i++)
        if (open[i] || i == LAProcessor) [parts[i] update:sample scale:scale fahrenheit:fahrenheit];
}
- (LANeeds)needs {
    LANeeds all = 0;
    for (int i=LAProcessor;i<LASectionCount;i++) if (open[i]) all |= sectionNeeds[i];
    return all;
}
- (BOOL)isOpen:(LASection)section { return open[section]; }
- (void)setOpen:(BOOL)flag section:(LASection)section {
    if (open[section] == flag) return;
    open[section] = flag;
    [heads[section] setExpanded:flag];
    [parts[section] setHidden:!flag];
    NSMutableArray *folded = [NSMutableArray array];
    for (int i=LAProcessor;i<LASectionCount;i++) if (!open[i]) [folded addObject:LASectionNames[i]];
    [[NSUserDefaults standardUserDefaults] setObject:folded forKey:@"SystemFolded"];
    [owner sectionToggled:section];
}
- (void)toggle:(id)sender { [self setOpen:!open[[sender tag]] section:[sender tag]]; }
- (CGFloat)headHeight { return MAX([heads[LAProcessor] rowHeight],(CGFloat)LMSizeRow); }
- (CGFloat)heightForWidth:(CGFloat)width {
    CGFloat y = LMSpace2;
    for (int i=LAProcessor;i<LASectionCount;i++)
        y += [self headHeight]+LMSpace2+(open[i] ? [parts[i] heightForWidth:width] : 0);
    return y;
}
// Called at every reading. A part that kept its place is not touched.
- (void)arrange {
    CGFloat width = NSWidth([self bounds]), y = LMSpace2, inset = LMPageInset(width)-LMSpace2;
    BOOL moved = NO;
    for (int i=LAProcessor;i<LASectionCount;i++) {
        NSRect head = NSMakeRect(inset,y,MAX(0,width-2*inset),[self headHeight]);
        if (!NSEqualRects([heads[i] frame],head)) { [heads[i] setFrame:head]; moved = YES; }
        y = NSMaxY(head);
        CGFloat height = open[i] ? [parts[i] heightForWidth:width] : 0;
        NSRect part = NSMakeRect(0,y,width,height);
        if (open[i] && !NSEqualRects([parts[i] frame],part)) { [parts[i] setFrame:part]; moved = YES; }
        y += height+LMSpace2;
    }
    if (moved) [self setNeedsDisplay:YES];
}
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; [self arrange]; }
- (CGFloat)topOf:(LASection)section { return section == LAProcessor ? 0 : NSMinY([heads[section] frame])-LMSpace1; }
- (LASection)sectionAt:(CGFloat)y {
    LASection found = LAProcessor;
    for (int i=LAProcessor;i<LASectionCount;i++) if ([self topOf:i] <= y+1) found = i;
    return found;
}
- (NSView *)firstHeading { return heads[LAProcessor]; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    LAFill(dirty,p.canvas);
    CGFloat inset = LMPageInset(NSWidth([self bounds]));
    for (int i=LAProcessor+1;i<LASectionCount;i++)
        LAFill(NSMakeRect(inset,round(NSMinY([heads[i] frame]))-LMSpace1,MAX(0,NSWidth([self bounds])-2*inset),LMStrokeRule),p.border);
}
- (void)scrollFor:(unichar)c {
    NSRect visible = [self visibleRect];
    CGFloat page = LMScrollPageFraction*NSHeight(visible), y = NSMinY(visible);
    switch (c) {
        case NSPageDownFunctionKey: y += page; break;
        case NSPageUpFunctionKey: y -= page; break;
        case NSDownArrowFunctionKey: y += LMScrollWheelStep; break;
        case NSUpArrowFunctionKey: y -= LMScrollWheelStep; break;
        case NSHomeFunctionKey: y = 0; break;
        case NSEndFunctionKey: y = NSHeight([self bounds]); break;
    }
    [self scrollPoint:NSMakePoint(0,MAX(0,MIN(y,NSHeight([self bounds])-NSHeight(visible))))];
}
// The headings hand their keys on: Left and Right fold and open the one that has the keyboard.
- (void)keyDown:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    unichar c = [key length] ? [key characterAtIndex:0] : 0;
    id focus = [[self window] firstResponder];
    if ((c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey) && [focus isKindOfClass:[LMDisclosureRow class]]) {
        [self setOpen:(c == NSRightArrowFunctionKey) ^ [owner isRightToLeft] section:[focus tag]];
        return;
    }
    if (c == NSUpArrowFunctionKey || c == NSDownArrowFunctionKey || c == NSPageUpFunctionKey || c == NSPageDownFunctionKey ||
        c == NSHomeFunctionKey || c == NSEndFunctionKey) { [self scrollFor:c]; return; }
    [super keyDown:event];
}
@end

// The index of System: a section and the one figure that stands for it. Choosing one goes there and opens it.
@interface LASectionIndex : LAList {
    LAProcSampler *sample;
    BOOL fahrenheit;
}
- (void)update:(LAProcSampler *)reading scale:(CGFloat)size target:(CGFloat)height fahrenheit:(BOOL)unit;
- (void)follow:(LASection)section;
@end
@implementation LASectionIndex
- (id)initWithOwner:(LAMonitor *)monitor {
    if ((self = [super initWithOwner:monitor])) {
        rows = [[NSArray alloc] initWithObjects:LASectionNames+LAProcessor count:LASectionCount-LAProcessor];
        [rowSelection publish:rows];
        [rowSelection setIndexes:[NSIndexSet indexSetWithIndex:0]];
    }
    return self;
}
- (void)dealloc { [sample release]; [super dealloc]; }
- (NSString *)accessibilityLabel { return @"Sections of System"; }
- (NSString *)figureAt:(NSUInteger)i {
    LASection section = i+LAProcessor;
    BOOL open = [[owner system] isOpen:section];
    return open || section == LAProcessor || section == LAMemory ? LASectionHeadline(sample,section,fahrenheit) : nil;
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [rows count]) return nil;
    NSString *figure = [self figureAt:i];
    return [NSString stringWithFormat:@"%@, %@%@%@",[rows objectAtIndex:i],figure ?: @"",figure ? @", " : @"",
        [[owner system] isOpen:i+LAProcessor] ? @"expanded" : @"collapsed"];
}
- (void)update:(LAProcSampler *)reading scale:(CGFloat)size target:(CGFloat)height fahrenheit:(BOOL)unit {
    [reading retain]; [sample release]; sample = reading;
    fahrenheit = unit;
    scale = size;
    rowHeight = MAX(height,ceil(LMSizeRow*scale));
    [self fitRows];
    [scene update];
}
- (void)follow:(LASection)section {
    NSIndexSet *now = [NSIndexSet indexSetWithIndex:section-LAProcessor];
    if ([[rowSelection indexes] isEqual:now]) return;
    [rowSelection setIndexes:now];
    [scene update];
    LMAccessibilityCollectionDidChange(self);
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i == NSNotFound || ![super selectRow:i]) return NO;
    NSMenuItem *choice = [[[NSMenuItem alloc] initWithTitle:@"" action:NULL keyEquivalent:@""] autorelease];
    [choice setTag:i+LAProcessor];
    [owner showSection:choice];
    return YES;
}
- (void)keyDown:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    unichar c = [key length] ? [key characterAtIndex:0] : 0;
    NSUInteger i = [rowSelection focusIndex];
    if ((c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey) && i < [rows count]) {
        [[owner system] setOpen:(c == NSRightArrowFunctionKey) ^ [owner isRightToLeft] section:i+LAProcessor];
        return;
    }
    if (c == NSPageDownFunctionKey || c == NSPageUpFunctionKey) { [[owner system] scrollFor:c]; return; }
    [super keyDown:event];
}
- (void)composeRow:(NSUInteger)i inRect:(NSRect)row palette:(LMPalette)p rtl:(BOOL)rtl {
    NSRect line = NSInsetRect(row,LMSpace4,0);
    NSString *figure = [self figureAt:i];
    CGFloat w = figure ? ceil(LMSceneTextWidth(figure,LMTypeCaptionSize*scale,NO))+LMSpace2 : 0;
    NSRect name = line;
    name.size.width = MAX(0,NSWidth(line)-w);
    if (rtl) name.origin.x += w;
    BOOL open = [[owner system] isOpen:i+LAProcessor];
    LAText([rows objectAtIndex:i],name,LMTypeLabelSize*scale,NO,open ? p.ink : p.muted,
        rtl ? NSRightTextAlignment : NSLeftTextAlignment);
    LAText(figure,line,LMTypeCaptionSize*scale,NO,p.muted,rtl ? NSLeftTextAlignment : NSRightTextAlignment);
}
@end

// GNUstep's own, which the theme calls too.
@interface NSTextView (LACaret)
- (void)_stopInsertionTimer;
@end

@implementation LAMonitor
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)hasActiveOverlay { return popup != nil || review != nil; }
- (BOOL)isRightToLeft { return rtl; }
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return rtl ? NSUserInterfaceLayoutDirectionRightToLeft : NSUserInterfaceLayoutDirectionLeftToRight;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [forwardProcessKey release]; [outline release]; [holds release];
    [sample release]; [listed release]; [detail release]; [facts release]; [detailKey release];
    [recorder release]; [services release]; [units release]; [unitsDate release]; [model release];
    [worker release]; [review release]; [receipt release]; [message release];
    [restricted release]; [restriction release]; [placed release]; [opened release];
    [super dealloc];
}
- (LABarButton *)button:(NSString *)label action:(SEL)action tag:(NSInteger)tag {
    LABarButton *button = [[[LABarButton alloc] initWithFrame:NSZeroRect] autorelease];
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
    BOOL isSort = sel_isEqual(selector, @selector(sort:)), isMode = sel_isEqual(selector, @selector(mode:));
    BOOL isServiceScope = sel_isEqual(selector, @selector(serviceScope:));
    BOOL isSection = sel_isEqual(selector, @selector(showSection:));
    int count = isSort ? ColumnCount : isMode ? ModeCount : isServiceScope ? ServiceScopeCount :
        isSection ? LASectionCount : 3;
    if (isSort) [self add:@"Apps First" to:menu action:selector key:@"A" tag:AppsFirst];
    for (int i=isSection ? LAProcessor : 0;i<count;i++) {
        NSString *name = isSort ? columns[i] : isMode ? modes[i] : isServiceScope ? serviceScopes[i] :
            isSection ? LASectionNames[i] : scopes[i];
        NSString *key = isMode ? [NSString stringWithFormat:@"%d",i+1] : !isSort ? @"" :
            i == LASortByCPU ? @"U" : i == LASortByMemory ? @"R" : i == LASortByPower ? @"B" : @"";
        [self add:name to:menu action:selector key:key tag:i];
    }
}
- (void)menu:(LMBarButton *)sender {
    if (review) return;
    if (![mark isHidden] && [mark isAnimating]) {
        NSRect selectedTab = [tabs[mode] frame];
        [mark selectRect:NSMakeRect(NSMinX(selectedTab), 0, NSWidth(selectedTab), NSHeight([mark bounds]))
                 palette:LMPaletteCurrent() animated:NO];
    }
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:[sender command]] autorelease];
    SEL sel = sender==modeMenu ? @selector(mode:) : sender==sortMenu ? @selector(sort:) :
        mode==Services ? @selector(serviceScope:) : mode==System ? @selector(showSection:) : @selector(scope:);
    [self choices:menu action:sel];
    [menu update];
    menuDue = YES;
    [sender showMenu:menu];
    menuDue = NO;
}
// A live clip view can repaint over the theme's in-window menu. Leave the
// visible snapshot in place until that particular overlay closes.
- (void)didAddSubview:(NSView *)view {
    [super didAddSubview:view];
    if (menuDue) { popup = view; menuDue = NO; }
}
// For the row that is selected: in the list, and on Shift+F10.
- (NSMenu *)processMenu {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Process"] autorelease];
    LAProcessEntry *row = [list selected];
    if (displayMode == LAProcessListApps && [row isGroup])
        [self add:[outline isOpen:row] ? @"Hide Its Processes" : @"Show Its Processes" to:menu action:@selector(toggleChosen:) key:@"" tag:0];
    [self add:@"Details" to:menu action:@selector(toggleDetail:) key:@"" tag:0];
    [self add:@"Copy Info" to:menu action:@selector(copyInfo:) key:@"" tag:0];
    [self add:@"Select Parent Process" to:menu action:@selector(selectParent:) key:@"" tag:0];
    [self places:menu];
    [menu addItem:[NSMenuItem separatorItem]];
    [self add:@"Pause" to:menu action:@selector(toggleSuspend:) key:@"" tag:0];
    [self limits:LMSubmenu(menu,@"Limit CPU")];
    [self priorities:LMSubmenu(menu,@"Priority")];
    [menu addItem:[NSMenuItem separatorItem]];
    [self add:@"Quit…" to:menu action:@selector(signal:) key:@"" tag:SIGTERM];
    [self add:@"Force Quit…" to:menu action:@selector(signal:) key:@"" tag:SIGKILL];
    [menu update];
    menuDue = YES;
    // Nothing may come of it, as when it was asked for by an assistive program.
    [self performSelector:@selector(menuPassed) withObject:nil afterDelay:0];
    return menu;
}
- (void)menuPassed { menuDue = NO; }
- (void)priorities:(NSMenu *)priority {
    [self add:@"High" to:priority action:@selector(setNice:) key:@"" tag:-5];
    [self add:@"Normal" to:priority action:@selector(setNice:) key:@"" tag:0];
    [self add:@"Low" to:priority action:@selector(setNice:) key:@"" tag:10];
    [self add:@"Lowest" to:priority action:@selector(setNice:) key:@"" tag:19];
}
- (void)places:(NSMenu *)menu {
    [self add:@"Show in Terminal" to:menu action:@selector(showInTerminal:) key:@"" tag:0];
    [self add:@"Open Terminal in Container" to:menu action:@selector(openInContainer:) key:@"" tag:0];
}
// Of one core, as the CPU column counts.
- (void)limits:(NSMenu *)limit {
    [self add:@"No Limit" to:limit action:@selector(setLimit:) key:@"" tag:0];
    [limit addItem:[NSMenuItem separatorItem]];
    [self add:@"One Core (100%)" to:limit action:@selector(setLimit:) key:@"" tag:100];
    [self add:@"Half a Core (50%)" to:limit action:@selector(setLimit:) key:@"" tag:50];
    [self add:@"A Quarter of a Core (25%)" to:limit action:@selector(setLimit:) key:@"" tag:25];
    [self add:@"A Tenth of a Core (10%)" to:limit action:@selector(setLimit:) key:@"" tag:10];
}
- (LAHold)holdOf:(LAProcessEntry *)row { return [holds holdOf:row]; }
- (void)willRemoveSubview:(NSView *)view {
    if (view==popup) {
        popup = nil;
        // The view may have been chosen in it, and nothing is read while one is open.
        [self performSelector:@selector(readMissing) withObject:nil afterDelay:0];
    }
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
    [self add:@"Reset Details Pane" to:view action:@selector(resetDetail:) key:@"" tag:0];
    [self add:@"Show Summary" to:view action:@selector(toggleSummary:) key:@"" tag:0];
    [self choices:LMSubmenu(view,@"Section") action:@selector(showSection:)];
    [view addItem:[NSMenuItem separatorItem]];
    [self add:@"Group by App" to:view action:@selector(arrange:) key:@"g" tag:LAProcessListApps];
    [self add:@"Flat List" to:view action:@selector(arrange:) key:@"" tag:LAProcessListFlat];
    [self add:@"Process Tree" to:view action:@selector(arrange:) key:@"t" tag:LAProcessListTree];
    [self choices:LMSubmenu(view,@"Filter") action:@selector(scope:)];
    [self choices:LMSubmenu(view,@"Sort By") action:@selector(sort:)];
    NSMenu *tempUnit = LMSubmenu(view,@"Temperature Unit");
    [self add:@"Celsius (°C)" to:tempUnit action:@selector(temperatureUnit:) key:@"" tag:0];
    [self add:@"Fahrenheit (°F)" to:tempUnit action:@selector(temperatureUnit:) key:@"" tag:1];
    [view addItem:[NSMenuItem separatorItem]];
    [self add:@"Unload Model" to:view action:@selector(unloadModel:) key:@"M" tag:0];
    [self add:@"Refresh Now" to:view action:@selector(refresh:) key:@"r" tag:0];
    [self add:@"Pause Updates" to:view action:@selector(pause:) key:@"p" tag:0];
    NSMenu *recMenu = LMSubmenu(view,@"Flight Recorder");
    [self add:@"Step Back" to:recMenu action:@selector(stepBack:) key:@"[" tag:0];
    [self add:@"Step Forward" to:recMenu action:@selector(stepForward:) key:@"]" tag:0];
    [self add:@"Jump to Live" to:recMenu action:@selector(jumpToLive:) key:@"0" tag:0];
    NSMenu *frequency = LMSubmenu(view,@"Update Interval");
    int ms[] = {500,1000,2000,5000};
    for (int i=0;i<4;i++) [self add:[NSString stringWithFormat:@"%g s",ms[i]/1000.]
        to:frequency action:@selector(interval:) key:@"" tag:ms[i]];
    [view addItem:[NSMenuItem separatorItem]];
    [self add:@"Copy System Report" to:view action:@selector(copyReport:) key:@"C" tag:0];
    [self add:@"Export Snapshot…" to:view action:@selector(exportSnapshot:) key:@"e" tag:0];
    NSMenu *process = [[[NSMenu alloc] initWithTitle:@"Process"] autorelease];
    [[NSApp mainMenu] setSubmenu:process forItem:[[NSApp mainMenu] insertItemWithTitle:@"Process"
        action:NULL keyEquivalent:@"" atIndex:3]];
    [self add:@"Select Parent Process" to:process action:@selector(selectParent:) key:@"u" tag:0];
    [self places:process];
    [self add:@"Copy Info" to:process action:@selector(copyInfo:) key:@"" tag:0];
    [process addItem:[NSMenuItem separatorItem]];
    [self add:@"Pause" to:process action:@selector(toggleSuspend:) key:@"" tag:0];
    [self limits:LMSubmenu(process,@"Limit CPU")];
    [self priorities:LMSubmenu(process,@"Priority")];
    [process addItem:[NSMenuItem separatorItem]];
    [self add:@"Quit Process…" to:process action:@selector(signal:) key:@"k" tag:SIGTERM];
    [self add:@"Force Quit Process…" to:process action:@selector(signal:) key:@"K" tag:SIGKILL];
}
// Why the selected process can't be signaled, or nil. Telling asks the system
// about its parents, and every item of the menus wants to know.
- (NSString *)restriction {
    LAProcessEntry *entry = [list selected];
    if (entry != restricted) {
        [restricted release]; restricted = [entry retain];
        [restriction release];
        LAProcessEntry *one = [self acted];
        restriction = [(one || !entry ? [one signalRestriction] : [entry rowKind] == LARowKernel
            ? @"Kernel threads are part of the system and can’t be stopped."
            : @"These programs were started separately. Open the row and choose one.") copy];
    }
    return restriction;
}
// Whether the process has a tab to go to. The menus ask at every event, so it is read once for each process.
- (BOOL)hasTerminal {
    LAProcessEntry *one = [self acted];
    if (![[one identity] isEqual:placed]) {
        [placed release]; placed = [[one identity] copy];
        inTerminal = LATerminalShowing([one pid]) != nil;
    }
    return inTerminal;
}
// What Quit is about: an app's main process ends the rest of it.
- (LAProcessEntry *)acted { return [[list selected] mainProcess]; }
- (LAOutline *)outline { return outline; }
- (LASystemPage *)system { return system; }
- (BOOL)validateMenuItem:(id)item {
    if (review) return NO;
    SEL action = [item action];
    BOOL procMode = mode == Processes;
    BOOL liveProcess = procMode && ![self isViewingHistory] && [list selected] && ![self restriction];
    if (sel_isEqual(action, @selector(mode:))) [item setState:[item tag]==mode];
    if (sel_isEqual(action, @selector(scope:))) { [item setState:[item tag]==scope]; return procMode; }
    if (sel_isEqual(action, @selector(serviceScope:))) [item setState:[item tag]==serviceScope];
    if (sel_isEqual(action, @selector(sort:))) {
        BOOL first = appsFirst && displayMode == LAProcessListApps;
        [item setState:[item tag] == (first ? AppsFirst : (int)sort)];
        return procMode && ([item tag] != AppsFirst || displayMode == LAProcessListApps);
    }
    if (sel_isEqual(action, @selector(interval:))) [item setState:[item tag]==round(interval*1000)];
    if (sel_isEqual(action, @selector(temperatureUnit:))) [item setState:([item tag]==1)==useFahrenheit];
    if (sel_isEqual(action, @selector(arrange:))) { [item setState:[item tag]==displayMode]; return procMode; }
    if (sel_isEqual(action, @selector(toggleSummary:))) {
        [item setState:!summaryFolded];
        return procMode && ![summaryRow isHidden];
    }
    if (sel_isEqual(action, @selector(unloadModel:))) return ![unload isHidden] && [unload isEnabled];
    if (sel_isEqual(action, @selector(pause:))) [item setTitle:paused ? @"Resume Updates" : @"Pause Updates"];
    if (sel_isEqual(action, @selector(stepBack:))) return [recorder count] > 1 && (recorderIndex == NSNotFound || recorderIndex > 0);
    if (sel_isEqual(action, @selector(stepForward:))) return [self isViewingHistory];
    if (sel_isEqual(action, @selector(jumpToLive:))) return paused || [self isViewingHistory];
    if (sel_isEqual(action, @selector(copyReport:)) || sel_isEqual(action, @selector(exportSnapshot:))) return sample != nil;
    if (sel_isEqual(action, @selector(toggleSuspend:))) {
        LAProcessEntry *row = [list selected];
        BOOL app = [row isGroup] || [row rowKind] == LARowApp;
        BOOL stopped = [holds holdOf:row].paused || (![row isGroup] && [row stateChar]=='T');
        [item setTitle:stopped ? (app ? @"Resume App" : @"Resume Process") : app ? @"Pause App" : @"Pause Process"];
        return liveProcess && !holding;
    }
    if (sel_isEqual(action, @selector(setLimit:))) {
        [item setState:liveProcess && [holds holdOf:[list selected]].limit == [item tag]];
        return liveProcess && !holding;
    }
    if (sel_isEqual(action, @selector(showInTerminal:)))
        return liveProcess && !going && !LAMadeUpProcesses() && [self hasTerminal];
    if (sel_isEqual(action, @selector(openInContainer:)))
        return liveProcess && !going && !LAMadeUpProcesses() && LAContainerOfUnit([[self acted] cgroupUnit]) != nil;
    if (sel_isEqual(action, @selector(setNice:)) && [[list selected] isGroup]) { [item setState:NO]; return NO; }
    if (sel_isEqual(action, @selector(setNice:))) {
        LAProcessEntry *e = [list selected];
        if (e) {
            NSInteger nv = [e niceValue];
            int levels[] = {-5, 0, 10, 19};
            int closest = levels[0];
            long best = labs((long)nv - levels[0]);
            for (int i=1;i<4;i++) {
                long d = labs((long)nv - levels[i]);
                if (d < best) { best = d; closest = levels[i]; }
            }
            [item setState:[item tag] == closest];
            return liveProcess && [LAProcessReview mayChangeNice:(int)nv to:(int)[item tag]];
        }
        [item setState:NO];
        return NO;
    }
    if (sel_isEqual(action, @selector(selectParent:))) return procMode && [list selected] && ![[list selected] isGroup] && [[list selected] ppid] > 0;
    if (sel_isEqual(action, @selector(signal:))) return liveProcess;
    if (sel_isEqual(action, @selector(copyInfo:))) return procMode && [list selected]!=nil;
    if (sel_isEqual(action, @selector(toggleDetail:)) || sel_isEqual(action, @selector(resetDetail:)))
        return procMode && ([list selected] || ![inspectorScroll isHidden]);
    if (sel_isEqual(action, @selector(clear:))) return mode==Services ? (serviceScope!=ServiceScopeAll || [[search stringValue] length]>0) : (scope || [[search stringValue] length]);
    return YES;
}

- (void)start {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    scale = MAX(1,MIN(2,[defaults doubleForKey:@"LumenTextScale"]));
    touch = [defaults boolForKey:@"LumenTouch"];
    rtl = [defaults boolForKey:@"LumenRightToLeft"] ||
        [super userInterfaceLayoutDirection]==NSUserInterfaceLayoutDirectionRightToLeft;
    interval = [defaults doubleForKey:@"Interval"];
    if (!(interval>=.25 && interval<=10)) interval = 2;
    // "TreeView" is from before the list had apps.
    NSString *arranged = [[defaults stringForKey:@"ProcessList"] lowercaseString];
    displayMode = [arranged isEqual:@"flat"] ? LAProcessListFlat : [arranged isEqual:@"tree"] ||
        (![arranged length] && [defaults boolForKey:@"TreeView"]) ? LAProcessListTree : LAProcessListApps;
    outline = [LAOutline new];
    holds = [LAHolds new];
    appsFirst = YES;
    summaryFolded = [defaults boolForKey:@"SummaryFolded"];
    NSString *tempPref = [defaults stringForKey:@"TemperatureUnit"];
    // Until someone chooses in the View menu, the unit of the place: Fahrenheit in the United States.
    useFahrenheit = [tempPref length] ? [tempPref isEqualToString:@"F"] || [@"fahrenheit" isEqualToString:[tempPref lowercaseString]]
        : LMUnitsUS();
    recorder = [NSMutableArray new];
    recorderIndex = NSNotFound;
    target = MAX(touch ? LMSizeTouchTarget : LMSizeTarget,ceil(LMTypeLabelHeight*scale)+LMSpace3);
    mode = MAX(0,modeNamed([defaults stringForKey:@"View"]));
    worker = [NSOperationQueue new];
    [worker setMaxConcurrentOperationCount:1];
    [self installMenu];
    NSWindow *window = [self window];
    [window setDelegate:self];
    [window setAcceptsMouseMovedEvents:YES];
    header = LMHeaderClass() ? LMSizeHeader : 0;
    [LMHeaderClass() attachTo:self title:@"Activity Monitor"];
    mark = [[[LMPillMark alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:mark];
    for (int i=0;i<ModeCount;i++) {
        tabs[i] = [self button:modes[i] action:@selector(mode:) tag:i];
        [tabs[i] setDrawsSelectedBackground:NO];
        [tabs[i] setTabGroupButton:YES];
    }
    modeMenu = [self button:@"View" action:@selector(menu:) tag:0];
    [modeMenu setOutlined:YES];
    [modeMenu setOpensMenu:YES];
    pause = [self button:@"Pause" action:@selector(pause:) tag:0];
    [pause setOutlined:YES];
    summaryRow = [[[LMDisclosureRow alloc] initWithFrame:NSZeroRect] autorelease];
    [summaryRow setTarget:self]; [summaryRow setAction:@selector(toggleSummary:)];
    [summaryRow setSpoken:@"Summary" help:nil];
    [self addSubview:summaryRow];
    summary = [[[LAStats alloc] initWithSection:LASummary] autorelease];
    [self addSubview:summary];
    search = [[[LMBarField alloc] initWithFrame:NSMakeRect(0,0,LMLayoutListMin,target)] autorelease];
    [search setToolTip:@"Find processes by name, user, command or PID (Ctrl+F)"];
    [[search cell] setPlaceholderString:@"Find processes"];
    [search setFont:LMFont(LMTypeLabelSize*scale,NO)];
    [search setDelegate:self]; [search setTarget:self]; [search setAction:@selector(submit:)];
    [[search cell] setScrollable:YES];
    [search setSearchMode:YES]; [search setShowsClearButton:YES];
    [search setStringValue:[defaults stringForKey:@"Search"] ?: @""];
    [self addSubview:search];
    clear = [self button:@"Clear" action:@selector(clear:) tag:0];
    [clear setOutlined:YES];
    scopeMenu = [self button:@"Filter" action:@selector(menu:) tag:0];
    [scopeMenu setOpensMenu:YES];
    [scopeMenu setOutlined:YES];
    sortMenu = [self button:@"Sort" action:@selector(menu:) tag:0];
    [sortMenu setOpensMenu:YES];
    [sortMenu setOutlined:YES];
    inspect = [self button:@"Details" action:@selector(toggleDetail:) tag:0];
    [inspect setOutlined:YES];
    for (int i=0;i<ColumnCount;i++) titles[i] = [self button:columns[i] action:@selector(sort:) tag:i];
    [titles[LASortByCPU] setToolTip:kCoreHint];
    list = [[[LAProcessList alloc] initWithOwner:self] autorelease];
    [list setDisplayMode:displayMode];
    listScroll = [self scroll:list];
    serviceHeader = [[[LAServiceHeader alloc] initWithFrame:NSZeroRect] autorelease];
    [serviceHeader setToolTip:@"CPU of each service’s processes. 100% is one core in full use."];
    [self addSubview:serviceHeader];
    serviceList = [[[LAServiceList alloc] initWithOwner:self] autorelease];
    serviceScroll = [self scroll:serviceList];
    inspector = [[[LAInspector alloc] initWithFrame:NSZeroRect] autorelease];
    inspectorScroll = [self scroll:inspector];
    index = [[[LASectionIndex alloc] initWithOwner:self] autorelease];
    indexScroll = [self scroll:index];
    system = [[[LASystemPage alloc] initWithOwner:self] autorelease];
    systemScroll = [self scroll:system];
    [[systemScroll contentView] setPostsBoundsChangedNotifications:YES];
    chosen = [[[LAChosen alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:chosen];
    copyInfo = [self button:@"Copy Info" action:@selector(copyInfo:) tag:0];
    [copyInfo setOutlined:YES];
    quit = [self button:@"Quit…" action:@selector(signal:) tag:SIGTERM];
    [quit setOutlined:YES];
    force = [self button:@"Force Quit…" action:@selector(signal:) tag:SIGKILL];
    [force setOutlined:YES];
    stepBackBtn = [self button:@"<" action:@selector(stepBack:) tag:0];
    [stepBackBtn setOutlined:YES];
    scrubber = [[[LARecorderScrubber alloc] initWithOwner:self] autorelease];
    [self addSubview:scrubber];
    stepFwdBtn = [self button:@">" action:@selector(stepForward:) tag:0];
    [stepFwdBtn setOutlined:YES];
    liveBtn = [self button:@"Live" action:@selector(jumpToLive:) tag:0];
    [liveBtn setOutlined:YES];
    unload = [self button:@"Unload Model" action:@selector(unloadModel:) tag:0];
    [unload setOutlined:YES];
    modelLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [modelLabel setEditable:NO]; [modelLabel setBezeled:NO]; [modelLabel setBordered:NO];
    [modelLabel setDrawsBackground:NO];
    [[modelLabel cell] setWraps:YES];
    [self addSubview:modelLabel];
    status = [[[LAStatusLine alloc] initWithFrame:NSZeroRect] autorelease];
    [status setEditable:NO]; [status setBezeled:NO]; [status setBordered:NO];
    [[status cell] setWraps:NO];
    [status setDrawsBackground:NO]; [status setFont:LMFont(LMTypeCaptionSize*scale,NO)];
    [self addSubview:status];
    detailPane = [[[LMUtilityPane alloc] initWithOwner:self name:@"Process Details"
        defaultsKey:@"ProcessDetailsPane" open:NO] autorelease];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(appearance:) name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(appearance:) name:GSThemeDidActivateNotification object:nil];
    // The Wayland backend's notices. A backend that never posts them leaves the window in sight.
    [nc addObserver:self selector:@selector(windowLeftScreens:) name:@"LumenWindowDidLeaveScreens" object:window];
    [nc addObserver:self selector:@selector(windowEnteredScreens:) name:@"LumenWindowDidEnterScreens" object:window];
    [window setAutorecalculatesKeyViewLoop:YES];
    [nc addObserver:self selector:@selector(systemScrolled:) name:NSViewBoundsDidChangeNotification
        object:[systemScroll contentView]];
    [window setContentMinSize:NSMakeSize(ceil(LMLayoutCompactMin*scale),header+target*11+LMSpace10)];
    [self appearance:nil];
    [window recalculateKeyViewLoop];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:[self mainView]];
    if (mode==Services) [self requestServices];
    [self interval:nil];
    [self refresh:nil];
}
- (void)appearance:(NSNotification *)note {
    LMAppearanceRefresh();
    LMPalette p = LMPaletteCurrent();
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    scale = MAX(1,MIN(2,[defaults doubleForKey:@"LumenTextScale"]));
    touch = [defaults boolForKey:@"LumenTouch"];
    rtl = [defaults boolForKey:@"LumenRightToLeft"] ||
        [super userInterfaceLayoutDirection]==NSUserInterfaceLayoutDirectionRightToLeft;
    target = MAX(touch ? LMSizeTouchTarget : LMSizeTarget,ceil(LMTypeLabelHeight*scale)+LMSpace3);
    [search setFont:LMFont(LMTypeLabelSize*scale,NO)];
    [search setTextColor:LMRawColor(p.ink)];
    [search setBackgroundColor:LMRawColor(p.canvas)];
    LMSyncTextFieldEditor(search);
    [status setFont:LMFont(LMTypeCaptionSize*scale,NO)];
    [modelLabel setFont:LMFont(LMTypeLabelSize*scale,NO)];
    [modelLabel setTextColor:LMRawColor(p.ink)];
    for (NSView *view in [self subviews]) {
        if ([view isKindOfClass:[LABarButton class]]) {
            LMBarButton *button = (LMBarButton *)view;
            [button setFont:LMFont(LMTypeLabelSize*scale,NO)];
            [button configure:[button command] label:[button title] selected:[button accessibilitySelected] palette:p];
        }
        [view setNeedsDisplay:YES];
    }
    [listScroll setScrollTextScale:scale];
    [serviceScroll setScrollTextScale:scale];
    [inspectorScroll setScrollTextScale:scale];
    [systemScroll setScrollTextScale:scale];
    [indexScroll setScrollTextScale:scale];
    [listScroll setBackgroundColor:LMRawColor(p.canvas)];
    [serviceScroll setBackgroundColor:LMRawColor(p.canvas)];
    [inspectorScroll setBackgroundColor:LMRawColor(p.windowBg)];
    [systemScroll setBackgroundColor:LMRawColor(p.canvas)];
    [indexScroll setBackgroundColor:LMRawColor(p.canvas)];
    [summaryRow setTextScale:scale];
    [summaryRow setLabel:[[[NSAttributedString alloc] initWithString:@"Summary" attributes:
        [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeLabelSize*scale,YES),NSFontAttributeName,
            LMRawColor(p.ink),NSForegroundColorAttributeName,nil]] autorelease] suffix:nil trailing:nil];
    [self updateSummary:[summary sample]];
    [self updateSystem:[system sample]];
    [system refreshAppearance];
    [index setNeedsDisplay:YES];
    [inspector update:[list selected] detail:[self isViewingHistory] ? nil : detail
        facts:[self isViewingHistory] ? nil : facts scale:scale];
    [list setNeedsDisplay:YES];
    [serviceList setNeedsDisplay:YES];
    [serviceHeader setNeedsDisplay:YES];
    [scrubber setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
    [self layout];
}
// What the view in front would show, had the held reading taken it.
- (NSString *)missingText {
    LANeeds missing = sample ? [self needs] & ~[sample needs] : 0;
    return missing ? [@"Not read in this snapshot: " stringByAppendingString:LANamesOfNeeds(missing)] : nil;
}
- (LANeeds)needs {
    return mode==System ? [system needs] : mode==Services ? serviceNeeds : listNeeds | (summaryOpen ? sectionNeeds[LASummary] : 0);
}
// Rows are not processes where apps have one row.
- (NSUInteger)listedProcesses {
    return displayMode == LAProcessListApps ? [outline matched] : [[list lumenAccessibilityItemIDs] count];
}
// When what stands still was true: for services the older of their list and their figures.
- (NSDate *)heldDate {
    if (mode==Services && servicesLoaded)
        return [unitsDate earlierDate:[NSDate dateWithTimeIntervalSince1970:servicesWall]];
    return [NSDate dateWithTimeIntervalSince1970:[sample sampleWallTime]];
}
- (void)status {
    NSString *text = !sample ? @"Reading processes…" :
        LAProcessStatus(sample,[self listedProcesses],interval,NSWidth([status frame]) < LMLayoutListMax*scale);
    if (mode==System) text = LAHistoryStatus(sample,interval);
    else if (mode==Services) {
        text = LAServiceStatus(services,[[serviceList lumenAccessibilityItemIDs] count],servicesLoaded);
        NSUInteger failed = 0;
        for (LAServiceEntry *service in services) if ([service isFailed]) failed++;
        if (failed) text = [NSString stringWithFormat:@"%lu failed   ·   %@",(unsigned long)failed,text];
        // The list is older than the figures beside it. Standing still, one time is said for both.
        if (servicesLoaded && !paused && !returned)
            text = [text stringByAppendingFormat:@"   ·   %@",LAServiceRead(unitsDate)];
    }
    NSString *missing = paused ? [self missingText] : nil;
    if (missing) text = [NSString stringWithFormat:@"%@   ·   %@",missing,text];
    // Figures that stand still say when they were true.
    if (sample && (paused || returned)) text = [NSString stringWithFormat:@"Reading from %@   ·   %@",
        LMFormatTime([self heldDate],nil,YES),text];
    if (paused) text = [@"Paused   ·   " stringByAppendingString:text];
    if (unavailable) text = @"Processes can’t be read right now. Choose View > Refresh Now to try again.";
    else if (message) text = message;
    // Beside the commands there is no room for why they can't be used.
    else if (mode==Processes && [chosen isHidden] && ![self isViewingHistory] && [self restriction]) text = [self restriction];
    unsigned ink = unavailable || problem ? LMPaletteCurrent().critical : LMPaletteCurrent().muted;
    if (ink != statusInk) { statusInk = ink; [status setTextColor:LMRawColor(ink)]; }
    if (![[status toolTip] isEqual:text]) [status setToolTip:text];
    NSString *shown = LMSceneFit(text,NSWidth([status frame])-LMSpace2,LMTypeCaptionSize*scale,NO,NULL);
    if (![[status stringValue] isEqual:shown]) {
        [status setStringValue:shown];
        // With that other field about, the toolkit also holds this one for marked already and leaves it as it was.
        [self setNeedsDisplayInRect:[status frame]];
    }
    // Every reading ends here. The figures it changed are read aloud from this
    // one notice, also when no row moved. It costs nothing without a reader.
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAccessibilityCollectionChangedNotification object:self];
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
    resizingMonitor = YES;
    [self layout];
    resizingMonitor = NO;
    if ([focus isKindOfClass:[NSView class]] && [(NSView *)focus isHiddenOrHasHiddenAncestor] && !review)
        [[self window] makeFirstResponder:[self mainView]];
}
// What the keyboard is on in the view in front, unless it was put elsewhere.
- (NSView *)mainView {
    if (mode==System) return [indexScroll isHidden] ? [system firstHeading] : (NSView *)index;
    if (mode==Services) return serviceList;
    return [listScroll isHidden] ? (NSView *)inspector : (NSView *)list;
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    LAFill(dirty,p.windowBg);
    if (mark && ![mark isHidden] && [modeMenu isHidden]) {
        NSRect group = [tabs[0] frame];
        for (int i=1;i<ModeCount;i++) group = NSUnionRect(group, [tabs[i] frame]);
        if (!NSIsEmptyRect(group)) {
            NSRect track = NSInsetRect(group, -2, -1);
            [LMRawColor(p.segmentedBg) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:track xRadius:LMRadiusControlSelected yRadius:LMRadiusControlSelected] fill];
        }
    }
    if (topRuleY > 0)
        LAFill(NSMakeRect(0, topRuleY - LMStrokeRule, NSWidth([self bounds]), LMStrokeRule), p.border);
    if (footerRuleY > 0)
        LAFill(NSMakeRect(0, footerRuleY, NSWidth([self bounds]), LMStrokeRule), p.border);
    if (actionRuleY > 0)
        LAFill(NSMakeRect(0, actionRuleY, NSWidth([self bounds]), LMStrokeRule), p.border);
    if (![indexScroll isHidden]) {
        NSRect side = [indexScroll frame];
        LAFill(NSMakeRect(rtl ? NSMinX(side)-LMStrokeRule : NSMaxX(side),NSMinY(side),LMStrokeRule,NSHeight(side)),p.border);
    }
    if (dock && !NSIsEmptyRect(pane)) {
        CGFloat x = rtl ? NSMaxX(pane)-LMStrokeRule : NSMinX(pane);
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
- (void)layoutRecorder:(CGFloat)bottom {
    LMPalette p = LMPaletteCurrent();
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]), gap = LMSpace2, inset = LMSpace4;
    BOOL showRec = paused && [recorder count] > 1 && w >= 560*scale;
    [stepBackBtn setHidden:!showRec];
    [scrubber setHidden:!showRec];
    [stepFwdBtn setHidden:!showRec];
    [liveBtn setHidden:!showRec];
    if (!showRec) {
        [status setFrame:NSMakeRect(inset,bottom+gap,w-2*inset,h-bottom-gap)];
        return;
    }
    NSUInteger recCount = [recorder count];
    NSUInteger curIdx = (recorderIndex == NSNotFound || recorderIndex >= recCount) ? recCount - 1 : recorderIndex;
    double latestTime = [[recorder lastObject] sampleWallTime];
    double curTime = [[recorder objectAtIndex:curIdx] sampleWallTime];
    double offset = (latestTime > curTime) ? (latestTime - curTime) : (double)(recCount - 1 - curIdx) * interval;
    [scrubber updateCount:recCount index:curIdx offsetSeconds:offset scale:scale rtl:rtl];
    CGFloat footerH = h - bottom;
    CGFloat ctrlH = MAX(LMTypeBodyHeight*scale, MIN(target - LMSpace1, footerH - LMSpace1));
    CGFloat ctrlY = bottom + floor((footerH - ctrlH) / 2);
    CGFloat stepW = MAX(LMSizeTarget, ceil(LMSpace7*scale));
    CGFloat liveW = MAX(ceil(56*scale), ceil(LMSpace10*scale));
    CGFloat scrubW = MIN(230*scale, MAX(140*scale, floor(w * 0.22)));
    CGFloat recW = stepW + LMSpace1 + scrubW + LMSpace1 + stepW + gap + liveW;
    CGFloat rx = w - inset - recW;
    [stepBackBtn configure:@"Step back (Ctrl+[)" label:@"<" selected:NO palette:p];
    [stepFwdBtn configure:@"Step forward (Ctrl+])" label:@">" selected:NO palette:p];
    [liveBtn configure:@"Jump to live (Ctrl+0)" label:@"Live" selected:![self isViewingHistory] palette:p];
    [stepBackBtn setFrame:LMLogicalRect([self bounds], NSMakeRect(rx, ctrlY, stepW, ctrlH), rtl)];
    [scrubber setFrame:LMLogicalRect([self bounds], NSMakeRect(rx + stepW + LMSpace1, ctrlY, scrubW, ctrlH), rtl)];
    [stepFwdBtn setFrame:LMLogicalRect([self bounds], NSMakeRect(rx + stepW + LMSpace1 + scrubW + LMSpace1, ctrlY, stepW, ctrlH), rtl)];
    [liveBtn setFrame:LMLogicalRect([self bounds], NSMakeRect(rx + recW - liveW, ctrlY, liveW, ctrlH), rtl)];
    [stepBackBtn setEnabled:curIdx > 0];
    [stepFwdBtn setEnabled:curIdx + 1 < recCount];
    [liveBtn setEnabled:YES];
    [status setFrame:LMLogicalRect([self bounds],
        NSMakeRect(inset, bottom+gap, MAX(100*scale, w - 2*inset - recW - gap), h-bottom-gap), rtl)];
}
// The views, the search and what belongs to it: in one row, or in as many as the width takes. Returns the end.
- (CGFloat)layoutBar {
    LMPalette p = LMPaletteCurrent();
    CGFloat w = NSWidth([self bounds]), gap = LMSpace2, inset = LMSpace4, y = header+gap;
    CGFloat unit = ceil(LMSpace10*scale), tab = unit+LMSpace8*scale, action = unit+LMSpace4, filter = 2*unit+gap;
    CGFloat least = LMLayoutNavigationMin*scale;
    BOOL lists = mode != System, services_ = mode == Services;
    BOOL compact = w < ModeCount*(tab+gap)+action+2*inset;
    BOOL useful = services_ ? serviceScope!=ServiceScopeAll || [[search stringValue] length] :
        scope || [[search stringValue] length];
    [modeMenu setHidden:!compact];
    [modeMenu configure:[@"View · " stringByAppendingString:modes[mode]] label:modes[mode] selected:YES palette:p];
    [self place:modeMenu x:inset y:y width:tab+gap];
    [mark setHidden:compact];
    for (int i=0;i<ModeCount;i++) {
        [tabs[i] setHidden:compact];
        [tabs[i] configure:modes[i] label:modes[i] selected:i==mode palette:p];
        [self place:tabs[i] x:inset+i*(tab+gap) y:y width:tab];
    }
    [mark setFrame:NSMakeRect(0,y,w,target)];
    if (!compact) {
        BOOL animatePill = (animatingMark || [mark isAnimating]) && !resizingMonitor;
        NSRect activeTab = [tabs[mode] frame];
        [mark selectRect:NSMakeRect(NSMinX(activeTab),0,NSWidth(activeTab),target) palette:p animated:animatePill];
    }
    animatingMark = NO;
    [pause configure:paused ? @"Resume updates (Ctrl+P)" : @"Pause updates (Ctrl+P)"
        label:paused ? @"Resume" : @"Pause" selected:paused palette:p];
    [self place:pause x:w-inset-action y:y width:action];

    CGFloat start = inset+(compact ? tab+2*gap : ModeCount*(tab+gap)+gap), end = w-inset-action-gap;
    [search setHidden:!lists]; [sortMenu setHidden:mode != Processes];
    [clear setHidden:!lists || !useful];
    BOOL jump = mode == System && w < 800*scale;
    [scopeMenu setHidden:!lists && !jump];
    if (!lists) {
        [scopeMenu configure:@"Go to a section" label:@"Go To" selected:NO palette:p];
        [self place:scopeMenu x:start y:y width:MAX(1,MIN(filter,end-start))];
        return y+target+gap;
    }
    int menus = services_ ? 1 : 2;
    CGFloat others = menus*(filter+gap)+action+gap;
    if (end-start < least+others) {
        y += target+gap;
        start = inset; end = w-inset;
    }
    BOOL wrap = end-start < least+others;
    CGFloat query = wrap ? end-start-(useful ? action+gap : 0) : MIN(LMLayoutDetailMin*scale,end-start-others);
    [self place:search x:start y:y width:query];
    CGFloat x = start+query+gap;
    if (wrap) {
        [self place:clear x:x y:y width:action];
        y += target+gap;
        x = inset;
        filter = floor((w-2*inset-(menus-1)*gap)/menus);
    } else [self place:clear x:x+menus*(filter+gap) y:y width:action];
    [self place:scopeMenu x:x y:y width:filter];
    [self place:sortMenu x:x+filter+gap y:y width:filter];
    [search setToolTip:services_ ? @"Find services by name, scope, state or description (Ctrl+F)" :
        @"Find processes by name, user, command or PID (Ctrl+F)"];
    [[search cell] setPlaceholderString:services_ ? @"Find services" : @"Find processes"];
    if (services_)
        [scopeMenu configure:serviceScopes[serviceScope] label:serviceScopes[serviceScope]
            selected:serviceScope!=ServiceScopeAll palette:p];
    else [scopeMenu configure:scopes[scope] label:scopes[scope] selected:scope!=0 palette:p];
    BOOL first = [self sortsAppsFirst];
    NSString *order = first ? @"Apps first" : [NSString stringWithFormat:@"%@ %@",columns[sort],ascending ? @"↑" : @"↓"];
    NSString *sortTitle = first ? @"Sorted with apps first" : [@"Sort by " stringByAppendingString:order];
    CGFloat chevronReserve = LMSpace3 * MAX(1, scale) + 2 * LMSpace3;
    BOOL shortSort = first || sort==LASortByCPUTime || sort==LASortByIO ||
        ceil([LMFont(LMTypeLabelSize*scale, NO) widthOfString:sortTitle]) + chevronReserve > filter;
    [sortMenu configure:sortTitle label:shortSort ? order : sortTitle selected:NO palette:p];
    return y+target+gap;
}
- (BOOL)sortsAppsFirst { return appsFirst && displayMode == LAProcessListApps; }
// The summary takes room the list can spare: five rows open, three as one line, and none in a window
// smaller than that. Returns where the list begins.
- (CGFloat)layoutSummary:(CGFloat)y above:(CGFloat)bottom {
    CGFloat w = NSWidth([self bounds]), gap = LMSpace2, inset = LMSpace4;
    BOOL processes = mode == Processes && (dock || !page);
    CGFloat line = MAX([summaryRow rowHeight],target), room = bottom-y-target;
    BOOL shown = processes && room-line >= 3*target;
    CGFloat height = shown && w >= 2*LMLayoutListMin*scale ? [summary openHeightForWidth:w] : 0;
    BOOL fits = height > 0 && room-line-height >= 5*target;
    BOOL opens = fits && !summaryFolded, before = summaryOpen;
    summaryOpen = opens;
    [summary setOneLine:!opens];
    [summaryRow setHidden:!shown];
    [summary setHidden:!shown];
    if (!shown) return y;
    [summaryRow setExpanded:opens];
    [summaryRow setShowsChevron:fits];
    [summaryRow setEnabled:fits];
    CGFloat label = ceil([summaryRow labelInset]+LMSceneTextWidth(@"Summary",LMTypeLabelSize*scale,YES))+LMSpace3;
    NSRect head = NSMakeRect(inset-gap,y,opens ? w-2*(inset-gap) : label,line);
    [summaryRow setFrame:LMLogicalRect([self bounds],head,rtl)];
    [summary setFrame:opens ? NSMakeRect(0,y+line,w,height) :
        LMLogicalRect([self bounds],NSMakeRect(NSMaxX(head)+gap,y,MAX(1,w-inset-NSMaxX(head)-gap),line),rtl)];
    if (opens && !before) [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(readMissing) object:nil];
    if (opens && !before) [self performSelector:@selector(readMissing) withObject:nil afterDelay:0];
    return y+line+(opens ? height : 0);
}
// What is selected and what can be done with it, under the list. Returns the top of the bar.
- (CGFloat)layoutActions:(CGFloat)bottom {
    LMPalette p = LMPaletteCurrent();
    BOOL processes = mode == Processes;
    LABarButton *actions[] = {inspect,quit,force};
    for (int i=0;i<3;i++) [actions[i] setHidden:!processes];
    CGFloat w = NSWidth([self bounds]), gap = LMSpace2, inset = LMSpace4, unit = ceil(LMSpace10*scale);
    BOOL narrow = w < LMLayoutInspectorOverlayMin*scale;
    [chosen setHidden:!processes || narrow];
    actionRuleY = 0;
    if (!processes) return bottom;
    CGFloat text = ceil((LMTypeLabelHeight+LMTypeCaptionHeight)*scale)+2*LMStrokeRule;
    CGFloat top = bottom-MAX(target+2*gap,narrow ? 0 : text+gap), each = unit+ceil(LMSpace8*scale), x = w-inset-3*each-2*gap;
    if (narrow) { each = floor((w-2*inset-2*gap)/3); x = inset; }
    else [chosen setFrame:LMLogicalRect([self bounds],NSMakeRect(inset,top+LMStrokeRule,MAX(1,x-gap-inset),bottom-top-LMStrokeRule),rtl)];
    for (int i=0;i<3;i++) [self place:actions[i] x:x+i*(each+gap) y:top+floor((bottom-top-target)/2) width:each];
    BOOL detailVisible = dock ? [detailPane isOpen] : page;
    [inspect setIcon:!dock && page ? LMIconBack : -1];
    [inspect configure:@"Toggle process details (Ctrl+I)" label:!dock && page ? @"Back" : @"Details"
        selected:detailVisible palette:p];
    actionRuleY = top;
    return top;
}
- (void)enableActions {
    BOOL any = [list selected] != nil;
    BOOL allowed = ![self isViewingHistory] && any && ![self restriction];
    // At every reading. A button is drawn anew for being told what it is already.
    LABarButton *buttons[] = {inspect,copyInfo,quit,force};
    BOOL can[] = {any || ![inspectorScroll isHidden],any,allowed,allowed};
    for (int i=0;i<4;i++) if ([buttons[i] isEnabled] != can[i]) [buttons[i] setEnabled:can[i]];
}
// Two lines: what it is, and why a command can't be used or whom it reaches.
- (void)updateChosen {
    LAProcessEntry *row = [list selected], *one = [self acted];
    if (!row) { [chosen showTitle:nil about:@"Nothing is selected" under:nil scale:scale]; return; }
    NSString *about, *under;
    if ([row isGroup]) {
        about = [NSString stringWithFormat:@"%lu processes",(unsigned long)[row groupMemberCount]];
        if ([row mostly]) about = [about stringByAppendingFormat:@"   ·   %@",[row mostly]];
        under = one ? [NSString stringWithFormat:@"Quit reaches its main process, PID %d",[one pid]] : @"";
    } else {
        about = [NSString stringWithFormat:@"PID %d   ·   %@",[row pid],[row user]];
        if ([[row appGroup] caseInsensitiveCompare:[row name]] != NSOrderedSame)
            about = [about stringByAppendingFormat:@"   ·   Part of %@",[row appGroup]];
        under = [row commandLine];
    }
    if ([row isNotResponding]) about = [@"Not Responding   ·   " stringByAppendingString:about];
    LAHold hold = [holds holdOf:row];
    if (hold.paused) about = [@"Paused   ·   " stringByAppendingString:about];
    else if (hold.limit) about = [NSString stringWithFormat:@"Limited to %d%% of one core   ·   %@",hold.limit,about];
    if ([self isViewingHistory]) under = @"This is an earlier reading. Choose Live to act on it.";
    else if ([self restriction]) under = [self restriction];
    [chosen showTitle:[row name] about:about under:under scale:scale];
}
- (void)layout {
    LMPalette p = LMPaletteCurrent();
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]), gap = LMSpace2, inset = LMSpace4;
    CGFloat bottom = h-MAX(target,LMTypeCaptionHeight*scale+LMSpace3);
    BOOL isSystem = mode==System, isServices = mode==Services, isProcesses = mode==Processes;
    CGFloat min = LMLayoutDetailMin*scale;
    BOOL canDock = [detailPane canDockWithMinimum:min scale:scale];
    if (dock && !canDock) {
        NSResponder *focus = [[self window] firstResponder];
        page = focus == inspector || focus == copyInfo;
    }
    dock = canDock;
    CGFloat y = [self layoutBar];
    topRuleY = y;
    footerRuleY = bottom;
    [self layoutRecorder:bottom];
    bottom = [self layoutActions:bottom];

    [systemScroll setHidden:!isSystem];
    BOOL side = isSystem && w >= 800*scale;
    [indexScroll setHidden:!side];
    BOOL visible = isSystem && !paused && model;
    [modelLabel setHidden:!visible];
    [unload setHidden:!visible];
    if (visible) {
        CGFloat buttonW = ceil([@"Unload Model" sizeWithAttributes:
            [NSDictionary dictionaryWithObject:[unload font] forKey:NSFontAttributeName]].width) + LMSpace6;
        [unload configure:@"Unload Model (Ctrl+Shift+M)" label:unloading ? @"Unloading…" : @"Unload Model"
                selected:NO palette:p];
        [unload setEnabled:!unloading && ![[model objectForKey:@"busy"] boolValue]];
        BOOL stacked = w-2*inset-buttonW-gap < LMLayoutListMax*scale;
        CGFloat labelW = w-2*inset-(stacked ? 0 : buttonW+gap);
        CGFloat textH = LMTextHeight([modelLabel stringValue], [modelLabel font], labelW);
        textH = MAX(ceil(LMTypeLabelHeight*scale),textH);
        [modelLabel setFrame:LMLogicalRect([self bounds],NSMakeRect(inset,y+gap,labelW,textH),rtl)];
        [self place:unload x:stacked ? inset : w-inset-buttonW
            y:y+gap+(stacked ? textH+gap : floor((textH-target)/2)) width:buttonW];
        y += textH + 2*gap + (stacked ? target+gap : 0);
    }
    if (isSystem) {
        CGFloat lead = side ? LMLayoutListMin*scale : 0;
        if (side) {
            NSRect r = LMLogicalRect([self bounds],NSMakeRect(0,y,lead,bottom-y),rtl);
            if (!NSEqualRects([indexScroll frame],r)) [indexScroll setFrame:r];
            [index fitRows];
        }
        [self fit:systemScroll frame:LMLogicalRect([self bounds],
            NSMakeRect(side ? lead+LMStrokeRule : 0,y,w-(side ? lead+LMStrokeRule : 0),bottom-y),rtl)];
        [system arrange];
        // Beside a page that was scrolled without it.
        BOOL appears = side && !sideShown;
        sideShown = side;
        if (appears) [self systemScrolled:nil];
    }
    y = [self layoutSummary:y above:bottom];
    NSRect area = NSMakeRect(0,y,w,MAX(1,bottom-y));
    [serviceHeader setHidden:!isServices];
    [serviceScroll setHidden:!isServices];
    if (isServices) {
        [serviceHeader setFrame:NSMakeRect(0, y, w, target)];
        NSRect sr = NSMakeRect(0, y+target, w, MAX(1, bottom-y-target));
        if (!NSEqualRects([serviceScroll frame], sr)) [serviceScroll setFrame:sr];
        [serviceList layoutForScale:scale target:target rtl:rtl header:serviceHeader];
    }
    BOOL detailVisible = isProcesses && (dock ? [detailPane isOpen] : page);
    BOOL listVisible = isProcesses && (dock || !page);
    LMUtilityLayout split = [detailPane layoutIn:area minimum:min expanded:min scale:scale rtl:rtl
        progress:detailVisible active:isProcesses && (detailVisible || [list selected])];
    if (isProcesses && dock && NSWidth(split.work)<NSWidth(area)) detailVisible = YES;
    pane = detailVisible ? (dock ? split.pane : area) : NSZeroRect;
    [listScroll setHidden:!listVisible];
    if (listVisible) {
        NSRect r = split.work;
        // Keep the scroller usable alongside the folded edge grip.
        if (!detailVisible && ![detailPane isHidden]) {
            CGFloat reserve = NSWidth([detailPane frame]);
            r.size.width -= reserve;
            if (rtl) r.origin.x += reserve;
        }
        r.origin.y += target; r.size.height = MAX(1,r.size.height-target);
        if (!NSEqualRects([listScroll frame],r)) [listScroll setFrame:r];
        [list layout:titles scale:scale target:target sort:sort ascending:ascending appsFirst:[self sortsAppsFirst] rtl:rtl];
    } else for (int i=0;i<ColumnCount;i++) [titles[i] setHidden:YES];
    if (detailVisible && [inspectorScroll isHidden])
        [inspector update:[list selected] detail:[self isViewingHistory] ? nil : detail
        facts:[self isViewingHistory] ? nil : facts scale:scale];
    [inspectorScroll setHidden:!detailVisible];
    [copyInfo setHidden:!detailVisible];
    if (detailVisible) {
        NSRect body = NSInsetRect(pane,LMStrokeRule,0);
        body.size.height -= target+2*gap;
        [self fit:inspectorScroll frame:body];
        [copyInfo setFrame:NSMakeRect(NSMinX(pane)+gap,NSMaxY(pane)-target-gap,NSWidth(pane)-2*gap,target)];
    }
    [self enableActions];
    if (isProcesses) [self updateChosen];
    [self status];
    // The rules, the tabs' track and the pane's edge are the monitor's own. The
    // controls redraw themselves.
    NSRect rules[4] = {NSMakeRect(topRuleY,footerRuleY,w,h),dock ? pane : NSZeroRect,
        [modeMenu isHidden] ? NSUnionRect([tabs[0] frame],[tabs[ModeCount-1] frame]) : NSZeroRect,
        NSMakeRect(actionRuleY,0,side ? NSWidth([indexScroll frame]) : 0,y)};
    if (memcmp(rules,ruled,sizeof(rules))) {
        memcpy(ruled,rules,sizeof(rules));
        [self setNeedsDisplay:YES];
    }
}

// The figures that are not in the list. Neither draws while its view is out of sight.
- (void)updateSummary:(LAProcSampler *)shown {
    [summary setSlowed:[self slowed]];
    [summary update:shown scale:scale fahrenheit:useFahrenheit];
}
- (void)updateSystem:(LAProcSampler *)shown {
    [system update:shown scale:scale fahrenheit:useFahrenheit slowed:[self slowed]];
    [index update:shown scale:scale target:target fahrenheit:useFahrenheit];
}
// Whether heat held the processor back in the minute before the reading that is shown. The count itself runs
// from startup, so it alone says nothing about now.
- (BOOL)slowed {
    if (!([sample needs] & LANeedPower) || ![[[sample telemetry] power] hasThrottleInfo]) return NO;
    unsigned long long now = [[[sample telemetry] power] thermalThrottleCount];
    for (LAProcSampler *before in recorder) {
        if (before == sample) return NO;
        if ([sample sampleWallTime]-[before sampleWallTime] <= 60 && [before needs] & LANeedPower &&
            [[[before telemetry] power] hasThrottleInfo]) return now > [[[before telemetry] power] thermalThrottleCount];
    }
    return NO;
}
- (void)toggleSummary:(id)sender {
    if (review || mode != Processes || [summaryRow isHidden] || ![summaryRow isEnabled]) return;
    summaryFolded = !summaryFolded;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setBool:summaryFolded forKey:@"SummaryFolded"];
    [defaults synchronize];
    [self updateSummary:sample];
    [self layout];
}
- (void)sectionToggled:(LASection)section {
    [[NSUserDefaults standardUserDefaults] synchronize];
    [self updateSystem:sample];
    [self layout];
    [self readMissing];
}
- (void)showSection:(id)sender {
    if (review) return;
    LASection section = [sender tag];
    if (section < LAProcessor || section >= LASectionCount) return;
    if (mode != System) [self mode:tabs[System]];
    jumping = YES;
    [system setOpen:YES section:section];
    [index follow:section];
    [system scrollPoint:NSMakePoint(0,MAX(0,MIN([system topOf:section],
        NSHeight([system frame])-NSHeight([[systemScroll contentView] bounds]))))];
    jumping = NO;
}
- (void)systemScrolled:(NSNotification *)note {
    if (jumping || mode != System || [indexScroll isHidden]) return;
    NSRect seen = [[systemScroll contentView] bounds];
    CGFloat last = NSHeight([system frame])-NSHeight(seen);
    if (last > 1) [index follow:NSMinY(seen) >= last-1 ? LAPower : [system sectionAt:NSMinY(seen)]];
}

- (BOOL)isViewingHistory {
    return recorderIndex != NSNotFound && [recorder count] > 1 && recorderIndex + 1 < [recorder count];
}
- (void)selectRecorderIndex:(NSUInteger)idx {
    if (review || ![recorder count]) return;
    NSUInteger last = [recorder count] - 1;
    if (idx > last) idx = last;
    paused = YES;
    [self schedule];
    manualPending = NO;
    recorderIndex = idx;
    LAProcSampler *snap = [recorder objectAtIndex:idx];
    [snap retain]; [sample release]; sample = snap;
    if ([self isViewingHistory]) {
        [detail release]; detail = nil;
        [facts release]; facts = nil;
    }
    [self showSample];
    LAProcessEntry *entry = [list selected];
    if (![self isViewingHistory] && entry && ![entry isGroup] && !detail) [self requestDetail];
    [self layout];
    double latestTime = [[recorder lastObject] sampleWallTime];
    double snapTime = [sample sampleWallTime];
    double delta = (latestTime > snapTime) ? (latestTime - snapTime) : (double)(last - idx) * interval;
    NSString *pos = [self isViewingHistory]
        ? [NSString stringWithFormat:@"History %lu of %lu (-%.0fs)",(unsigned long)(idx+1),(unsigned long)[recorder count],delta]
        : [NSString stringWithFormat:@"Latest sample %lu of %lu",(unsigned long)(idx+1),(unsigned long)[recorder count]];
    NSString *missing = [self missingText];
    LMAnnounce(self, missing ? [NSString stringWithFormat:@"%@. %@",pos,missing] : pos);
    [self readMissing];
}
- (void)stepBack:(id)sender {
    if (review || [recorder count] < 2) return;
    NSUInteger cur = (recorderIndex == NSNotFound || recorderIndex >= [recorder count]) ? [recorder count] - 1 : recorderIndex;
    if (cur > 0) [self selectRecorderIndex:cur - 1];
}
- (void)stepForward:(id)sender {
    if (review || [recorder count] < 2) return;
    NSUInteger cur = (recorderIndex == NSNotFound || recorderIndex >= [recorder count]) ? [recorder count] - 1 : recorderIndex;
    if (cur + 1 < [recorder count]) [self selectRecorderIndex:cur + 1];
}
- (void)jumpToLive:(id)sender {
    if (review) return;
    if (!paused && ![self isViewingHistory]) return;
    paused = NO;
    manualPending = NO;
    [self newSeries];
    [self schedule];
    [self layout];
    [self refresh:nil];
    LMAnnounce(self, @"Resumed live monitoring");
}
- (void)rebuildServices:(BOOL)reset {
    NSString *q = [[search stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSArray *filtered = LAServicesShown(services,serviceScope,q);
    NSString *empty = !servicesLoaded ? @"Loading services…" :
        ![services count] ? @"No services found" :
        (serviceScope != ServiceScopeAll || [q length]) ? @"No matching services · Clear filters" : @"No services found";
    [serviceList replace:filtered emptyMessage:empty reset:reset];
}
- (void)serviceScope:(id)sender {
    if (review) return;
    serviceScope = (int)[sender tag];
    [self rebuildServices:YES];
    [self layout];
}
- (void)replaceRows:(BOOL)reset { [self replaceRows:reset keeping:nil]; }
// The first reading after a time away cannot tell who is active yet. `kept`
// is a selected process that stays listed until the next one can.
- (void)replaceRows:(BOOL)reset keeping:(NSString *)kept {
    NSString *query = [search stringValue];
    BOOL apps = displayMode == LAProcessListApps, narrowed = scope || [query length];
    NSArray *whole = !kept ? nil : !apps ? [listed processes] : [outline rowsOf:listed scope:LAFilterAll query:query
        sortBy:sort ascending:ascending appsFirst:appsFirst keeping:nil];
    NSArray *rows = apps ? [outline rowsOf:listed scope:scope query:query sortBy:sort ascending:ascending
            appsFirst:appsFirst keeping:reset || reordered ? nil : [list heldRows:narrowed]] :
        [listed filteredProcessesWithScope:scope query:query sortBy:sort ascending:ascending displayMode:displayMode];
    reordered = NO;
    if (kept && ![[rows valueForKey:@"identity"] containsObject:kept])
        for (LAProcessEntry *entry in whole)
            if ([[entry identity] isEqual:kept]) { rows = [rows arrayByAddingObject:entry]; break; }
    [list replace:rows filtered:narrowed reset:reset];
}
// Gives the view in front the reading in hand. The others keep what they last showed, which was whole, with
// their selection and their place, until a reading for them arrives.
- (void)showSample { [self showSampleKeeping:nil]; }
- (void)showSampleKeeping:(NSString *)kept {
    if (mode==System) [self updateSystem:sample];
    if (mode==Processes && ![summary isHidden]) {
        [self updateSummary:sample];
        // The first reading with sensors has a line more to say.
        if (summaryOpen && [summary openHeightForWidth:NSWidth([summary frame])] != NSHeight([summary frame])) [self layout];
    }
    if (mode!=Processes) {
        // A screen reader is told of new figures through the list, which keeps still here.
        LMAccessibilityCollectionDidChange(list);
        return;
    }
    if (listed==sample) return;
    [sample retain]; [listed release]; listed = sample;
    // The first reading has no rates, so the row at its top is only the first of many. Until someone chooses,
    // the selection is on what the list is sorted to show.
    [self replaceRows:!settled keeping:kept];
    if ([sample sampleCount] > 1) settled = YES;
    [self enableActions];
    [self updateChosen];
    if (paused || ![inspectorScroll isHidden]) [inspector update:[list selected] detail:[self isViewingHistory] ? nil : detail
        facts:[self isViewingHistory] ? nil : facts scale:scale];
}
- (void)settle { settled = YES; }
- (void)rebuild:(BOOL)reset {
    [self replaceRows:reset];
    [self selectionChanged];
}
// Whether the controls and the details are about the row that is selected.
- (BOOL)showsSelection {
    LAProcessEntry *entry = [list selected];
    return entry ? [[entry identity] isEqual:detailKey] : detailKey == nil;
}
- (void)selectionChanged {
    LAProcessEntry *entry = [list selected];
    if (![self showsSelection]) {
        [detailKey release]; detailKey = [[entry identity] copy];
        [detail release]; detail = nil;
        [facts release]; facts = nil;
        [inspector scrollPoint:NSZeroPoint];
    }
    [inspector update:entry detail:[self isViewingHistory] ? nil : detail
        facts:[self isViewingHistory] ? nil : facts scale:scale];
    [self layout];
    if (entry && ([entry isGroup] ? !facts : !detail) && ![self isViewingHistory]) [self requestDetail];
}
- (void)stepModeBy:(int)delta {
    if (review) return;
    int next = (mode + delta + ModeCount) % ModeCount;
    [self mode:tabs[next]];
    if (![tabs[mode] isHidden]) [[self window] makeFirstResponder:tabs[mode]];
}
- (void)focusSearch {
    if ([search isHiddenOrHasHiddenAncestor] || [search currentEditor]) return;
    [[self window] makeFirstResponder:search];
    [search selectText:nil];
}
- (void)mode:(id)sender {
    if (review || [sender tag]==mode) return;
    [forwardProcessKey release]; forwardProcessKey = nil;
    if (message && !problem) { [message release]; message = nil; }
    mode = [sender tag];
    [model release]; model = nil;
    if (mode==System) [self requestModel:nil];
    if (sender != tabs[mode] && ![tabs[mode] isHidden]) [tabs[mode] acknowledgePress];
    [self layoutBar];
    if ([self covers:sample] || [self isViewingHistory]) [self showSample];
    animatingMark = YES;
    if (![self showsSelection]) [self selectionChanged];
    else [self layout];
    [self readMissing];
    if (mode==Services) {
        [self requestServices];
    } else if (![inspectorScroll isHidden]) [self requestDetail];
    [[self window] makeFirstResponder:[self mainView]];
}
- (void)scope:(id)sender {
    if (review) return;
    scope = [sender tag];
    [self rebuild:YES];
}
- (void)sort:(id)sender {
    if (review) return;
    LASortColumn field = [sender tag];
    if ([sender tag]==AppsFirst) {
        if (displayMode != LAProcessListApps) return;
        appsFirst = YES; ascending = NO;
        sort = LASortByCPU;
    } else {
        ascending = sort==field && ![self sortsAppsFirst] ? !ascending :
            field==LASortByName || field==LASortByUser || field==LASortByPID;
        appsFirst = NO;
        sort = field;
    }
    // The answer is at the top. What was selected stays selected, wherever it goes.
    reordered = YES;
    [list scrollToTop];
    [self rebuild:NO];
    LMAnnounce(self,[list accessibilityLabel]);
}
- (void)openDetail {
    if (review || ![list selected]) return;
    [forwardProcessKey release]; forwardProcessKey = nil;
    if (dock) [detailPane setOpen:YES];
    else page = YES;
    [self layout];
    [[self window] makeFirstResponder:inspector];
    [self requestDetail];
}
- (BOOL)cancelPaneDrag { return [detailPane cancelDrag]; }
- (void)utilityPaneResized:(BOOL)finished {
    [self layout];
    if (!finished || review || mode!=Processes) return;
    if (![inspectorScroll isHidden] && !detail) [self requestDetail];
    NSResponder *focus = [[self window] firstResponder];
    if (focus == [self window] || ([focus isKindOfClass:[NSView class]] && [(NSView *)focus isHiddenOrHasHiddenAncestor]))
        [[self window] makeFirstResponder:[self mainView]];
}
- (void)resetDetail:(id)sender { [detailPane reset]; }
- (void)toggleUtilityPane:(id)sender { [self toggleDetail:sender]; }
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    if (dock || review || popup || mode!=Processes) return nil;
    if (direction<0 && page) return @"Processes";
    if (direction>0 && !page && forwardProcessKey &&
        [[list lumenAccessibilityItemIDs] containsObject:forwardProcessKey])
        return @"Process Details";
    return nil;
}
- (id)lumenNavigationIdentity {
    return [NSArray arrayWithObjects:[NSNumber numberWithInteger:mode],
        [NSNumber numberWithBool:page], (id)(page ? [[list selected] identity] : forwardProcessKey) ?: [NSNull null], nil];
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    if (direction>0) {
        NSUInteger row = [[list lumenAccessibilityItemIDs] indexOfObject:forwardProcessKey];
        if (![list selectRow:row]) return;
    }
    [self toggleDetail:inspect];
}
- (BOOL)lumenAllowsNavigationSwipeAt:(NSPoint)point {
    return [scrubber isHidden] ||
        !NSPointInRect([scrubber convertPoint:point fromView:nil], [scrubber bounds]);
}
- (void)toggleDetail:(id)sender {
    if (review || mode!=Processes) return;
    if (sender != inspect && ![inspect isHidden]) [inspect acknowledgePress];
    if ([inspectorScroll isHidden]) [self openDetail];
    else {
        [forwardProcessKey release];
        forwardProcessKey = dock ? nil : [[[list selected] identity] copy];
        if (dock) [detailPane setOpen:NO];
        page = NO;
        [self layout];
        [[self window] makeFirstResponder:list];
    }
}
// Ctrl+G and Ctrl+T turn their own order on and off again.
- (void)arrange:(id)sender {
    if (review || mode!=Processes) return;
    LAProcessDisplayMode next = [sender tag];
    if (next == displayMode) next = next == LAProcessListApps ? LAProcessListFlat : LAProcessListApps;
    displayMode = next;
    [list setDisplayMode:next];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:next == LAProcessListApps ? @"Apps" : next == LAProcessListTree ? @"Tree" : @"Flat" forKey:@"ProcessList"];
    [defaults synchronize];
    reordered = YES;
    LAProcessEntry *had = [[[self acted] retain] autorelease];
    [self rebuild:NO];
    // An app is its main process where processes have rows of their own, and that one is in the app's row.
    if (had && ![list selected]) {
        NSArray *rows = [list rows];
        for (NSUInteger i=0;i<[rows count];i++) {
            LAProcessEntry *row = [rows objectAtIndex:i];
            if ([row isGroup] ? [row hasMemberPID:[had pid]] : [[row identity] isEqual:[had identity]]) {
                [list selectRow:i];
                break;
            }
        }
    }
    LMAnnounce(self,next == LAProcessListApps ? @"Grouped by app" : next == LAProcessListTree ? @"Process tree" : @"Flat list");
}
- (void)toggleGroup:(LAProcessEntry *)row {
    if (review || displayMode != LAProcessListApps || ![row isGroup]) return;
    [outline setOpen:![outline isOpen:row] row:row];
    NSUInteger at = [[list rows] indexOfObjectIdenticalTo:row];
    if (at != NSNotFound) [list selectRow:at];
    [self rebuild:NO];
}
- (void)toggleChosen:(id)sender { [self toggleGroup:[list selected]]; }
// Pausing stops an app with everything it started, and a limit holds all of that to a share of one core.
// Both wait for the desktop and for systemd, so they run beside the readings and say how it went after.
- (void)hold:(NSString *)what limit:(int)percent {
    if (review || holding || mode!=Processes || [self isViewingHistory]) return;
    LAProcessEntry *row = [list selected], *lead = [self acted];
    if (!row || !lead) return;
    if ([self restriction]) { [self feedback:[self restriction] error:YES]; return; }
    BOOL stopped = ![row isGroup] && [row stateChar]=='T' && ![holds holdOf:row].paused;
    if ([what isEqual:@"pause"] && [holds holdOf:row].paused) what = @"resume";
    else if ([what isEqual:@"pause"] && stopped) what = @"continue";
    holding = YES;
    [worker addOperation:[[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(applyHold:)
        object:[NSDictionary dictionaryWithObjectsAndKeys:what,@"what",lead,@"lead",
            [row isGroup] ? [row groupMemberPIDs] : [NSArray array],@"members",
            [NSNumber numberWithInt:percent],@"limit",nil]] autorelease]];
}
- (void)toggleSuspend:(id)sender { [self hold:@"pause" limit:0]; }
- (void)setLimit:(id)sender { [self hold:@"limit" limit:(int)[sender tag]]; }
static NSDictionary *shellRequest(NSArray *argv, int patience);
// Tells the desktop which processes rest, so that it puts their windows away and wakes them when one is opened.
static void tellDesktop(NSString *command, NSString *unit, NSArray *pids) {
    NSMutableArray *argv = [NSMutableArray arrayWithObjects:command,unit ?: @"-",nil];
    for (NSNumber *pid in pids) if ([argv count] < 64) [argv addObject:[pid stringValue]];
    shellRequest(argv,700);
}
- (void)applyHold:(NSDictionary *)job {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *what = [job objectForKey:@"what"], *failure = nil, *said = nil;
    LAProcessEntry *lead = [job objectForKey:@"lead"];
    int percent = [[job objectForKey:@"limit"] intValue];
    BOOL pausing = [what isEqual:@"pause"], limit = [what isEqual:@"limit"];
    NSArray *one = [NSArray arrayWithObject:[NSNumber numberWithInt:[lead pid]]];
    LAAppControl *control = nil;
    if ([what isEqual:@"resume"] || (limit && !percent)) control = [LAAppControl heldUnitOf:lead];
    else if (pausing || limit) control = [LAAppControl controlOf:lead members:[job objectForKey:@"members"] make:YES error:&failure];
    if (control && limit) {
        failure = [control setLimit:percent];
        said = !percent ? [NSString stringWithFormat:@"%@ has no limit now.",[lead name]]
            : [NSString stringWithFormat:[control wider] ? @"%@ and what runs with it can use up to %d%% of one core."
                : @"%@ can use up to %d%% of one core.",[lead name],percent];
    } else if (control) {
        if (pausing) tellDesktop(@"_app_paused",[control unit],[control pids]);
        failure = [control setPaused:pausing];
        if (!pausing || failure) tellDesktop(@"_app_resumed",[control unit],nil);
        said = !pausing ? [NSString stringWithFormat:@"%@ is running again.",[lead name]]
            : [NSString stringWithFormat:[control wider]
                ? @"%@ is paused with what runs beside it, %lu processes. Choose Resume to let them continue."
                : [[control pids] count] > 1 ? @"%@ is paused with all %lu of its processes. Open it or choose Resume to continue."
                : @"%@ is paused. Open it or choose Resume to continue.",[lead name],(unsigned long)[[control pids] count]];
    } else if (!failure && limit) {
        failure = percent ? @"This can’t be limited here. It belongs to the system, or this session has no service manager."
            : @"Nothing limits this.";
    } else if (!failure) {
        // No unit can hold it, so the one process is stopped and continued by itself, as a terminal does.
        LAProcessReview *op = [[[LAProcessReview alloc] initWithEntry:lead signal:pausing ? SIGSTOP : SIGCONT error:&failure] autorelease];
        if (op && pausing) tellDesktop(@"_app_paused",nil,one);
        if (op) failure = [op sendOnce];
        if (!pausing || failure) tellDesktop(@"_app_resumed",nil,one);
        said = pausing ? [NSString stringWithFormat:@"%@ is paused. What it started keeps running. Choose Resume to continue.",[lead name]]
            : [NSString stringWithFormat:@"%@ is running again.",[lead name]];
    }
    [self performSelectorOnMainThread:@selector(heldNow:) withObject:[NSArray arrayWithObjects:
        failure ?: said,[NSNumber numberWithBool:failure != nil],lead,[control unit],nil] waitUntilDone:NO];
    [pool release];
}
- (void)heldNow:(NSArray *)result {
    holding = NO;
    if ([result count] > 3) [holds lead:[result objectAtIndex:2] isIn:[result objectAtIndex:3]];
    [holds read];
    [self feedback:[result objectAtIndex:0] error:[[result objectAtIndex:1] boolValue]];
    [self updateChosen];
    [list setNeedsDisplay:YES];
    if (!paused) [self refresh:nil];
}
- (void)setNice:(id)sender {
    if (review || mode!=Processes || [self isViewingHistory]) return;
    LAProcessEntry *entry = [list selected];
    if (!entry || [entry isGroup]) return;
    int niceVal = (int)[sender tag];
    NSString *error = [LAProcessReview setNice:niceVal forEntry:entry];
    if (error) { [self feedback:error error:YES]; return; }
    NSString *level = niceVal < 0 ? @"high" : niceVal == 0 ? @"normal" : niceVal < 19 ? @"low" : @"the lowest";
    // Say so when there is no way back but starting the app again.
    [self feedback:[NSString stringWithFormat:[LAProcessReview mayChangeNice:niceVal to:(int)[entry niceValue]]
        ? @"%@ now runs at %@ priority." : @"%@ now runs at %@ priority until it is opened again.",
        [entry name], level] error:NO];
    if (!paused) [self refresh:nil];
}
// A held snapshot is written out as it is, and says what it left out. A live one lacks what the view in front
// does not show, so two readings of everything are taken for it, the second to tell the rates. They stay out
// of the charts and the Flight Recorder.
- (void)report:(SEL)write {
    if (review || !sample || reporting) return;
    if (paused) { [self performSelector:write withObject:sample]; return; }
    reporting = YES;
    [self feedback:@"Reading everything for the report…" error:NO];
    [worker addOperation:[[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(readReport:)
        object:[NSArray arrayWithObjects:sample,NSStringFromSelector(write),nil]] autorelease]];
}
- (void)readReport:(NSArray *)request {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    LAProcSampler *whole = [LAProcSampler sampleOfEverythingAfter:[request objectAtIndex:0] span:kRateSpan afterGap:YES];
    [self performSelectorOnMainThread:@selector(publishReport:) withObject:
        [NSArray arrayWithObjects:whole,[request objectAtIndex:1],nil] waitUntilDone:NO];
    [pool drain];
}
- (void)publishReport:(NSArray *)result {
    reporting = NO;
    if (closed) return;
    LAProcSampler *whole = [result objectAtIndex:0];
    if (![whole available]) { [self feedback:@"Processes can’t be read right now. Try again." error:YES]; return; }
    [self performSelector:NSSelectorFromString([result objectAtIndex:1]) withObject:whole];
}
- (void)copyReport:(id)sender { [self report:@selector(copyReportOf:)]; }
- (void)exportSnapshot:(id)sender { [self report:@selector(exportReportOf:)]; }
- (void)copyReportOf:(LAProcSampler *)snapshot {
    NSString *report = [snapshot exportTextReportFahrenheit:useFahrenheit];
    if (![report length]) { [self feedback:@"There is nothing to copy yet." error:YES]; return; }
    if (LMCopyPlainText(report, self, [self visibleRect]))
        [self feedback:@"Copied system report to clipboard." error:NO];
    else
        [self feedback:@"Copy failed. Try Copy System Report again." error:YES];
}
- (void)exportReportOf:(LAProcSampler *)snapshot {
    NSString *json = [snapshot exportJSONReport];
    if (![json length]) { [self feedback:@"There is nothing to save yet." error:YES]; return; }
    NSFileManager *fm = [NSFileManager defaultManager];
    const char *envDir = getenv("LUMEN_ACTIVITY_EXPORT_DIR");
    NSString *dir = (envDir && *envDir) ? [NSString stringWithUTF8String:envDir] : nil;
    if (!dir) {
        NSString *docs = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
        BOOL isDir = NO;
        if (([fm fileExistsAtPath:docs isDirectory:&isDir] && isDir) ||
            [fm createDirectoryAtPath:docs withIntermediateDirectories:YES attributes:nil error:NULL])
            dir = docs;
        else
            dir = NSHomeDirectory();
    } else {
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    }
    time_t now = time(NULL);
    struct tm tmBuf;
    localtime_r(&now, &tmBuf);
    char stamp[32];
    strftime(stamp, sizeof(stamp), "%Y%m%d-%H%M%S", &tmBuf);
    NSString *path = [dir stringByAppendingPathComponent:
        [NSString stringWithFormat:@"activity-snapshot-%s.json", stamp]];
    NSError *err = nil;
    if ([json writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err])
        [self feedback:[NSString stringWithFormat:@"Saved snapshot to %@", [path lastPathComponent]] error:NO];
    else
        [self feedback:[err code] == NSFileWriteOutOfSpaceError
            ? @"There isn’t enough space to save the snapshot. Free some space, then try again."
            : [NSString stringWithFormat:@"The snapshot couldn’t be saved in %@.", [dir lastPathComponent]] error:YES];
}
- (void)temperatureUnit:(id)sender {
    if (review) return;
    BOOL next = [sender tag] == 1;
    if (next == useFahrenheit) return;
    useFahrenheit = next;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:useFahrenheit ? @"F" : @"C" forKey:@"TemperatureUnit"];
    [defaults synchronize];
    [self updateSummary:[summary sample]];
    [self updateSystem:[system sample]];
    [self layout];
    LMAnnounce(self, useFahrenheit ? @"Temperatures in Fahrenheit" : @"Temperatures in Celsius");
}
// Opens the row it is folded into.
- (BOOL)selectPID:(int)pid {
    for (int pass=0;pass<2;pass++) {
        NSArray *rows = [list rows];
        LAProcessEntry *folded = nil;
        for (NSUInteger i=0;i<[rows count];i++) {
            LAProcessEntry *row = [rows objectAtIndex:i];
            if ([row isGroup]) { if (!folded && [row hasMemberPID:pid]) folded = row; }
            else if ([row pid] == pid) return [list selectRow:i];
        }
        if (!folded || displayMode != LAProcessListApps || [outline isOpen:folded]) return NO;
        [outline setOpen:YES row:folded];
        [self replaceRows:NO];
    }
    return NO;
}
- (void)selectParent:(id)sender {
    if (review || mode!=Processes) return;
    LAProcessEntry *entry = [list selected];
    if (!entry || [entry isGroup]) return;
    int ppid = [entry ppid];
    if (ppid <= 0) {
        [self feedback:@"Parent process is not running." error:NO];
        return;
    }
    BOOL found = [self selectPID:ppid];
    if (!found && (scope != LAFilterAll || [[search stringValue] length])) {
        BOOL exists = NO;
        for (LAProcessEntry *candidate in [listed processes]) {
            if ([candidate pid] == ppid) { exists = YES; break; }
        }
        if (exists) {
            [search setStringValue:@""];
            scope = LAFilterAll;
            [self replaceRows:YES];
            found = [self selectPID:ppid];
        }
    }
    if (found) {
        [self feedback:nil error:NO];
        if (![listScroll isHidden]) [[self window] makeFirstResponder:list];
        LAProcessEntry *parent = [list selected];
        if (parent) LMAnnounce(self, [NSString stringWithFormat:@"Selected parent process %@ (PID %d)",
            [parent name], ppid]);
    } else {
        [self feedback:@"Parent process is not running." error:NO];
    }
}
static NSString *const kQuitAlready = @"This process has already quit. Select another.";
// What starts Terminal with `arguments`, or nil.
static NSArray *terminalCommand(NSArray *arguments) {
    NSFileManager *files = [NSFileManager defaultManager];
    const char *chosen = getenv("LUMEN_ACTIVITY_TERMINAL");
    NSArray *start = nil;
    if (chosen && *chosen) start = [NSArray arrayWithObject:[files stringWithFileSystemRepresentation:chosen length:strlen(chosen)]];
    else if ([files isExecutableFileAtPath:@"/usr/bin/lumen-terminal"]) start = [NSArray arrayWithObject:@"/usr/bin/lumen-terminal"];
    // The preview has no commands of its own, and its desktop starts Terminal like this.
    else if ([files fileExistsAtPath:@"/work/terminal/start"])
        start = [NSArray arrayWithObjects:@"/bin/bash",@"/work/terminal/start",@"-GSBackend",@"libgnustep-wayland",nil];
    return [start arrayByAddingObjectsFromArray:arguments];
}
// The same for a command in the terminal the person chose as their default.
static NSArray *commandInTerminal(NSArray *command, NSString *title) {
    const char *chosen = getenv("LUMEN_ACTIVITY_TERMINAL");
    if (!chosen || !*chosen)
        for (NSString *folder in [[[[NSProcessInfo processInfo] environment] objectForKey:@"PATH"] componentsSeparatedByString:@":"]) {
            NSString *path = [folder stringByAppendingPathComponent:@"xdg-terminal-exec"];
            if ([folder isAbsolutePath] && [[NSFileManager defaultManager] isExecutableFileAtPath:path])
                return [[NSArray arrayWithObjects:path,[@"--title=" stringByAppendingString:title],@"--",nil]
                    arrayByAddingObjectsFromArray:command];
        }
    return terminalCommand([[NSArray arrayWithObjects:@"-T",title,@"-e",nil] arrayByAddingObjectsFromArray:command]);
}
// On the main thread, whose run loop hears when it ends.
- (BOOL)openTerminal:(NSArray *)command {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    if (opened) [center removeObserver:self name:NSTaskDidTerminateNotification object:opened];
    [opened release]; opened = nil;
    if (![command count]) return NO;
    NSTask *task = [[NSTask new] autorelease];
    [task setLaunchPath:[command objectAtIndex:0]];
    [task setArguments:[command subarrayWithRange:NSMakeRange(1,[command count]-1)]];
    [center addObserver:self selector:@selector(terminalEnded:) name:NSTaskDidTerminateNotification object:task];
    opened = [task retain];
    openedAt = [[NSProcessInfo processInfo] systemUptime];
    @try { [task launch]; }
    @catch (NSException *exception) {
        NSLog(@"%@ did not start: %@",[command objectAtIndex:0],[exception reason]);
        [center removeObserver:self name:NSTaskDidTerminateNotification object:task];
        [opened release]; opened = nil;
        return NO;
    }
    return YES;
}
// A terminal that someone used ends as it likes. One that fails at once is worth a word.
- (void)terminalEnded:(NSNotification *)note {
    if ([note object] != opened) return;
    BOOL failed = [opened terminationStatus] != 0 && [[NSProcessInfo processInfo] systemUptime]-openedAt < 5;
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSTaskDidTerminateNotification object:opened];
    [opened autorelease]; opened = nil;
    if (failed && !closed) [self feedback:@"The terminal closed as soon as it was opened. Try again." error:YES];
}
// Both commands ask about the process anew beside the readings, since it may have moved on since the menu opened.
- (void)go:(SEL)where {
    if (review || going || mode!=Processes || [self isViewingHistory] || LAMadeUpProcesses()) return;
    LAProcessEntry *lead = [self acted];
    if (!lead) return;
    if ([self restriction]) { [self feedback:[self restriction] error:YES]; return; }
    going = YES;
    [worker addOperation:[[[NSInvocationOperation alloc] initWithTarget:self selector:where object:lead] autorelease]];
}
- (void)showInTerminal:(id)sender { [self go:@selector(findTab:)]; }
- (void)openInContainer:(id)sender { [self go:@selector(findContainer:)]; }
// Terminal's answer: nil when it brought the tab forward, or why not. `none` says that no Terminal is open.
static NSString *askTerminal(NSString *terminal, BOOL *none) {
    static NSString *const silent = @"Terminal didn’t answer. Try again.";
    GError *trouble = NULL;
    GVariant *answer = NULL;
    GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION,NULL,&trouble);
    if (bus) {
        NSData *arguments = [NSJSONSerialization dataWithJSONObject:[NSDictionary dictionaryWithObject:terminal forKey:@"tty"]
            options:0 error:NULL];
        NSString *json = [[[NSString alloc] initWithData:arguments encoding:NSUTF8StringEncoding] autorelease];
        answer = g_dbus_connection_call_sync(bus,"org.lumenstep.terminal","/org/lumenstep/terminal","org.lumenstep.MCP",
            "Perform",g_variant_new("(ss)","show_tty",[json UTF8String]),G_VARIANT_TYPE("(s)"),
            G_DBUS_CALL_FLAGS_NO_AUTO_START,3000,NULL,&trouble);
        g_object_unref(bus);
    }
    if (!answer) {
        *none = g_error_matches(trouble,G_DBUS_ERROR,G_DBUS_ERROR_SERVICE_UNKNOWN) ||
            g_error_matches(trouble,G_DBUS_ERROR,G_DBUS_ERROR_NAME_HAS_NO_OWNER);
        if (!*none) NSLog(@"Terminal: %s",trouble ? trouble->message : "no answer");
        g_clear_error(&trouble);
        return silent;
    }
    const char *text = NULL;
    g_variant_get(answer,"(&s)",&text);
    id reply = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:text length:strlen(text)] options:0 error:NULL];
    g_variant_unref(answer);
    if (![reply isKindOfClass:[NSDictionary class]]) return silent;
    id ok = [reply objectForKey:@"ok"], why = [reply objectForKey:@"error"];
    if ([ok isKindOfClass:[NSNumber class]] && [ok boolValue]) return nil;
    return [why isKindOfClass:[NSString class]] && [why length] ? why : silent;
}
- (void)findTab:(LAProcessEntry *)lead {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *terminal = [lead stillMatches] ? LATerminalShowing([lead pid]) : nil, *failure = nil;
    BOOL none = NO;
    if (!terminal) failure = [lead stillMatches]
        ? [NSString stringWithFormat:@"%@ is no longer in a terminal.",[lead name]] : kQuitAlready;
    else failure = askTerminal(terminal,&none);
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    if (none) {
        // It keeps the tabs of a Terminal that was closed, so the one that opens may know this one.
        [found setObject:terminalCommand([NSArray arrayWithObjects:@"--show-tty",terminal,nil]) ?: [NSArray array] forKey:@"command"];
        [found setObject:[NSString stringWithFormat:@"Terminal wasn’t open. Opening it to show %@.",[lead name]] forKey:@"said"];
    } else if (failure) [found setObject:failure forKey:@"failure"];
    [self performSelectorOnMainThread:@selector(arrive:) withObject:found waitUntilDone:NO];
    [pool release];
}
- (void)findContainer:(LAProcessEntry *)lead {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    BOOL there = [lead stillMatches];
    NSArray *command = there ? LAContainerShellCommand(LAContainerOf([lead pid])) : nil;
    if (!command) [found setObject:there ? [NSString stringWithFormat:@"%@ is no longer in a container.",[lead name]] : kQuitAlready
        forKey:@"failure"];
    // One that an administrator started can run this account's processes, but this account's Podman doesn't know it.
    else if (![LAAppControl heldUnitOf:lead]) [found setObject:
        @"An administrator started this container, so you can’t open a terminal in it from here." forKey:@"failure"];
    else [found setObject:commandInTerminal(command,[[lead name] length] ? [lead name] : @"Container") ?: [NSArray array]
        forKey:@"command"];
    [self performSelectorOnMainThread:@selector(arrive:) withObject:found waitUntilDone:NO];
    [pool release];
}
// What comes forward is the answer. Only a failure or a wait needs words, and those of an earlier command go.
- (void)arrive:(NSDictionary *)found {
    going = NO;
    if (closed) return;
    NSArray *command = [found objectForKey:@"command"];
    NSString *failure = [found objectForKey:@"failure"];
    if (command && ![self openTerminal:command])
        failure = @"Terminal couldn’t be opened. Check that it is installed, then try again.";
    [self feedback:failure ?: [found objectForKey:@"said"] error:failure != nil];
}
- (void)find:(id)sender {
    if (review) return;
    if (mode==System) [self mode:tabs[Processes]];
    page = NO;
    [self layout];
    [[self window] makeFirstResponder:search];
    [search selectText:nil];
}
// Typing in a list looks for what is typed.
- (BOOL)typeToSearch:(NSString *)text {
    if (review || popup || [search isHiddenOrHasHiddenAncestor]) return NO;
    [[self window] makeFirstResponder:search];
    [search selectText:nil];
    if (![search currentEditor]) return NO;
    [[search currentEditor] insertText:text];
    return YES;
}
- (void)clear:(id)sender {
    if (review) return;
    if (sender != clear && ![clear isHidden]) [clear acknowledgePress];
    if (mode==Services) {
        [[self window] makeFirstResponder:serviceList];
        [search setStringValue:@""];
        serviceScope = ServiceScopeAll;
        [self rebuildServices:NO];
        [self layout];
        [[self window] makeFirstResponder:serviceList];
        return;
    }
    if (mode==System) [self mode:tabs[Processes]];
    [[self window] makeFirstResponder:list];
    [search setStringValue:@""];
    scope = LAFilterAll;
    page = NO;
    [self rebuild:NO];
    [[self window] makeFirstResponder:list];
}
- (void)controlTextDidChange:(NSNotification *)note {
    if (review) return;
    if (mode==Services) {
        [self rebuildServices:YES];
        [self layout];
        return;
    }
    page = NO;
    [self rebuild:YES];
}
- (void)submit:(id)sender {
    if (review) return;
    if (mode==Services) {
        if (![[serviceList lumenAccessibilityItemIDs] count]) return;
        [[self window] makeFirstResponder:serviceList];
        [serviceList selectRow:0];
        return;
    }
    if (![[list lumenAccessibilityItemIDs] count]) return;
    page = NO;
    [self layout];
    [[self window] makeFirstResponder:list];
    [list selectRow:0];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)action {
    if (sel_isEqual(action, @selector(cancelOperation:))) { [self clear:nil]; return YES; }
    return NO;
}
- (void)cancelOperation:(id)sender {
    if (mode==System) [self mode:tabs[Processes]];
    else if (mode==Services) {
        if (serviceScope!=ServiceScopeAll || [[search stringValue] length]) [self clear:nil];
        else [self mode:tabs[Processes]];
    }
    else if (![inspectorScroll isHidden]) [self toggleDetail:nil];
    else [self clear:nil];
}
- (void)copyInfo:(id)sender {
    LAProcessEntry *entry = [list selected];
    if (review || !entry || mode!=Processes) return;
    if (sender != copyInfo && ![copyInfo isHidden]) [copyInfo acknowledgePress];
    NSString *text = LACopyText(entry);
    NSView *source = [copyInfo isHidden] ? (NSView *)list : (NSView *)copyInfo;
    if (!LMCopyPlainText(text,source,[source visibleRect])) [self feedback:@"Copy failed. Try Copy Info again." error:YES];
}
- (void)signal:(id)sender {
    [self requestSignal:[sender tag]];
}
- (void)requestSignal:(int)number {
    if (review || mode!=Processes || [self isViewingHistory]) return;
    LABarButton *btn = (number == SIGKILL) ? force : quit;
    if (btn && ![btn isHidden] && [btn isEnabled]) [btn acknowledgePress];
    LAProcessEntry *entry = [self acted];
    if (!entry && [list selected]) { [self feedback:[self restriction] error:YES]; return; }
    // The row is what was chosen. Its main process is what is asked.
    NSString *chosenName = [[list selected] name];
    NSString *error = nil;
    review = [[LAProcessReview alloc] initWithEntry:entry signal:number error:&error];
    if (!review) { [self feedback:error error:YES]; return; }
    BOOL hard = number==SIGKILL;
    NSString *verb = hard ? @"Force Quit" : @"Quit";
    NSString *title = [NSString stringWithFormat:@"%@ %@?",verb,chosenName];
    struct timespec boot;
    clock_gettime(CLOCK_BOOTTIME,&boot);
    NSDate *start = [NSDate dateWithTimeIntervalSinceNow:
        (double)[entry startTimeTicks]/sysconf(_SC_CLK_TCK)-boot.tv_sec-boot.tv_nsec/1e9];
    NSString *started = LMFormatDateTime(start,nil,LMDateFigures|LMDateSeconds);
    NSString *body = [entry holdsSession] ?
        @"Your desktop runs in this process. It will close every app and sign you out, and unsaved work will be lost." :
        hard ? @"It stops at once, and unsaved work will be lost." :
        @"Unsaved work may be lost. If it doesn’t quit, use Force Quit.";
    receipt = [[NSString alloc] initWithFormat:hard ? @"%@ was forced to quit." : @"%@ was asked to quit.",
        chosenName];
    LMReview *sheet = [LMReview presentIn:[self window] header:header title:title explanation:body
        confirm:verb target:self action:@selector(reviewed:)];
    // SIGKILL loses unsaved work for certain. SIGTERM leaves that to the process.
    [sheet setConstructive:!hard && ![entry holdsSession]];
    [sheet offerDetails:[NSString stringWithFormat:@"PID %d   ·   %@\nStarted %@\nSignal %@",
        [entry pid],[entry user],started,hard ? @"SIGKILL" : @"SIGTERM"]];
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
    [self schedule];
}
// The one answer to whether to read now. Nobody sees a window that is closed,
// minimized, covered whole, on another workspace or on a screen that is off.
// Then nothing is read, and no reading already under way is shown.
- (BOOL)inSight { return !closed && !offScreens && !minimized; }
// The timer runs only while there is something to read for.
- (void)schedule {
    [timer invalidate]; timer = nil;
    if ([self inSight] && !paused)
        timer = [NSTimer scheduledTimerWithTimeInterval:interval target:self selector:@selector(tick:)
            userInfo:nil repeats:YES];
    else [self rest];
}
// The sampler keeps files open between readings. With no next reading in
// view they are closed, after whatever reading is under way.
- (void)rest {
    [worker addOperation:[[[NSInvocationOperation alloc] initWithTarget:[LAProcSampler class]
        selector:@selector(stopReading) object:nil] autorelease]];
}
// What was read before cannot be joined to what is read next.
- (void)newSeries {
    restartSeries = YES;
    recorderIndex = NSNotFound;
    [recorder removeAllObjects];
}
- (BOOL)covers:(LAProcSampler *)snapshot { return !([self needs] & ~[snapshot needs]); }
// Another view shows more than the last reading took. It does not wait for the timer. A held older snapshot
// can't be read again and says what it lacks.
- (void)readMissing {
    if (closed || !sample || [self covers:sample] || [self isViewingHistory]) return;
    hurried = YES;
    if (paused) manualPending = YES;
    [self refresh:nil];
}
- (void)sightChangedFrom:(BOOL)before {
    if ([self inSight] == before) return;
    [self schedule];
    // With no other window to take it, the keyboard stays on a minimized one,
    // and AppKit goes on blinking the caret there.
    id focus = [[self window] firstResponder];
    if ([focus isKindOfClass:[NSTextView class]]) {
        if (before) [focus _stopInsertionTimer];
        else [focus updateInsertionPointStateAndRestartTimer:YES];
    }
    if (before || closed) return;
    if (paused) {
        // The held reading stays. A list of services that never arrived still has to.
        if (mode==Services && !servicesLoaded) [self requestServices];
        [self readMissing];
        return;
    }
    // As on Resume: a new series, and the old figures stay until the new ones arrive.
    [self newSeries];
    returned = YES;
    [self refresh:nil];
}
- (void)windowLeftScreens:(NSNotification *)note {
    BOOL before = [self inSight];
    offScreens = YES;
    [self sightChangedFrom:before];
}
- (void)windowEnteredScreens:(NSNotification *)note {
    BOOL before = [self inSight];
    offScreens = minimized = NO;
    [self sightChangedFrom:before];
}
// The app's own Minimize. The compositor restores the window without telling
// AppKit, so its return is the notice above, or the keyboard coming back.
- (void)windowDidMiniaturize:(NSNotification *)note {
    BOOL before = [self inSight];
    minimized = YES;
    [self sightChangedFrom:before];
}
- (void)windowDidDeminiaturize:(NSNotification *)note {
    BOOL before = [self inSight];
    minimized = NO;
    [self sightChangedFrom:before];
}
- (void)windowDidBecomeKey:(NSNotification *)note { [self windowDidDeminiaturize:note]; }
- (void)interval:(id)sender {
    if (review) return;
    if (sender && [sender tag] != round(interval*1000)) {
        interval = [sender tag]/1000.;
        [self newSeries];
        if (!paused) [self refresh:nil];
    }
    [self schedule];
    [self status];
}
- (void)pause:(id)sender {
    if (review) return;
    if (message && !problem) { [message release]; message = nil; }
    if (sender != pause && ![pause isHidden]) [pause acknowledgePress];
    paused = !paused;
    [model release]; model = nil;
    manualPending = NO;
    if (!paused) [self newSeries];
    else if ([recorder count]) recorderIndex = [recorder count] - 1;
    [self schedule];
    [self layout];
    if (!paused) {
        [self refresh:nil];
        if (mode==Services) [self requestServices];
    }
}
- (void)tick:(id)sender {
    [self refresh:nil];
    sinceServices += interval;
    if (mode != Services) return;
    // The list of units is at most kUnitsAge old. What their processes use is added up more often.
    if (units && secondsNow()-unitsAt+interval > kUnitsAge) unitsStale = YES;
    else if (sinceServices < 5) return;
    sinceServices = 0;
    [self updateServices];
}

// One sampler at a time. Workers never access views. Detail jobs carry the
// exact process and are discarded on a selection change, even when paused.
- (void)readDetail:(NSArray *)request {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    LAProcessEntry *entry = [request objectAtIndex:1];
    LAProcSampler *reading = [request objectAtIndex:0];
    LAProcessDetail *info = [entry isGroup] ? nil : [reading inspectDetailForPID:[entry pid]];
    LADetailFacts *found = LAMadeUpProcesses() ? nil : LAFactsOf(reading,entry);
    if ([entry isGroup] ? found != nil : info && [entry stillMatches])
        [self performSelectorOnMainThread:@selector(publishDetail:) withObject:
            [NSArray arrayWithObjects:[entry identity],info ?: (id)[NSNull null],found ?: (id)[NSNull null],nil]
            waitUntilDone:NO];
    [pool drain];
}
- (void)requestDetail {
    LAProcessEntry *entry = [list selected];
    if (![self inSight] || [inspectorScroll isHidden] || !sample || !entry || [self isViewingHistory]) return;
    NSTimeInterval now = [[NSProcessInfo processInfo] systemUptime];
    if ([entry isGroup] && facts && now-factsAt < 10) return;
    factsAt = now;
    NSArray *request = [NSArray arrayWithObjects:sample,entry,nil];
    [worker addOperation:[[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(readDetail:)
        object:request] autorelease]];
}
- (void)publishDetail:(NSArray *)result {
    if (![self inSight] || review || popup || [self isViewingHistory] || ![detailKey isEqual:[result objectAtIndex:0]]) return;
    id info = [result objectAtIndex:1], found = [result objectAtIndex:2];
    [detail release]; detail = info == [NSNull null] ? nil : [info retain];
    [facts release]; facts = found == [NSNull null] ? nil : [found retain];
    [inspector update:[list selected] detail:detail facts:facts scale:scale];
    [self fit:inspectorScroll frame:[inspectorScroll frame]];
}
- (void)readServices:(NSArray *)request {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    id held = [request objectAtIndex:1];
    BOOL anew = held == [NSNull null];
    NSArray *read = anew ? [LASystemTelemetry readServiceUnits] : held;
    NSArray *result = [LASystemTelemetry servicesFromUnits:read processes:[request objectAtIndex:0]];
    [self performSelectorOnMainThread:@selector(publishServices:)
        withObject:[NSArray arrayWithObjects:result,anew ? (id)read : [NSNull null],[request objectAtIndex:2],nil]
        waitUntilDone:NO];
    [pool drain];
}
// Reads the list of units anew: as the view opens, on Refresh and on the way back into sight.
- (void)requestServices {
    unitsStale = YES;
    [self updateServices];
}
- (void)updateServices {
    if (![self inSight] || loadingServices) return;
    // Without its service a process can't be added up. The reading under way has it.
    servicesDue = sample && ![self covers:sample] && ![self isViewingHistory];
    if (servicesDue) return;
    loadingServices = YES;
    NSArray *request = [NSArray arrayWithObjects:[sample processes] ?: [NSArray array],
        units && !unitsStale ? (id)units : [NSNull null],
        [NSNumber numberWithDouble:sample ? [sample sampleWallTime] : [[NSDate date] timeIntervalSince1970]],nil];
    unitsStale = NO;
    [worker addOperation:[[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(readServices:)
        object:request] autorelease]];
}
- (void)publishServices:(NSArray *)result {
    loadingServices = NO;
    BOOL anew = [result objectAtIndex:1] != [NSNull null];
    if (![self inSight]) {
        if (anew) unitsStale = YES;
        return;
    }
    if (anew) {
        [units release]; units = [[result objectAtIndex:1] retain];
        [unitsDate release]; unitsDate = [[NSDate date] retain];
        unitsAt = secondsNow();
    }
    servicesLoaded = YES;
    servicesWall = [[result objectAtIndex:2] doubleValue];
    [services release]; services = [[result objectAtIndex:0] retain];
    [self rebuildServices:NO];
    [self status];
    // Asked for anew while this one was on its way.
    if (unitsStale) [self updateServices];
}
// The process sampler queue keeps local IPC away from the UI thread. There is
// no model history in the recorder or reports, and no connection on other tabs.
static NSDictionary *shellRequest(NSArray *argv, int patience) {
    const char *path = getenv("LUMEN_MONITOR_SOCKET");
    struct sockaddr_un addr = { .sun_family = AF_UNIX };
    if (!path || path[0] != '/' || strlen(path) >= sizeof(addr.sun_path)) return nil;
    strcpy(addr.sun_path,path);
    int fd = socket(AF_UNIX,SOCK_SEQPACKET | SOCK_CLOEXEC | SOCK_NONBLOCK,0);
    if (fd < 0) return nil;
    struct ucred peer;
    socklen_t size = sizeof(peer);
    NSDictionary *result = nil;
    if (connect(fd,(struct sockaddr *)&addr,sizeof(addr)) == 0 &&
        getsockopt(fd,SOL_SOCKET,SO_PEERCRED,&peer,&size) == 0 && peer.uid == getuid()) {
        NSData *payload = [NSJSONSerialization dataWithJSONObject:
            [NSDictionary dictionaryWithObject:argv forKey:@"argv"] options:0 error:NULL];
        struct pollfd pollfd = { .fd = fd, .events = POLLIN };
        if (send(fd,[payload bytes],[payload length],MSG_NOSIGNAL) == (ssize_t)[payload length] &&
            poll(&pollfd,1,patience)>0) {
            static char buf[65536];     // One worker asks at a time.
            ssize_t n = recv(fd,buf,sizeof(buf),MSG_TRUNC);
            if (n>0 && n<=(ssize_t)sizeof(buf)) {
                id reply = [NSJSONSerialization JSONObjectWithData:
                    [NSData dataWithBytes:buf length:n] options:0 error:NULL];
                if ([reply isKindOfClass:[NSDictionary class]]) result = [reply objectForKey:@"result"];
            }
        }
    }
    close(fd);
    return [result isKindOfClass:[NSDictionary class]] ? result : nil;
}
- (void)readModel:(NSString *)instance {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSDictionary *info = instance ? shellRequest([NSArray arrayWithObjects:@"_model_unload",instance,nil],4000) :
        shellRequest([NSArray arrayWithObject:@"_model_status"],200);
    [self performSelectorOnMainThread:instance ? @selector(didUnload:) : @selector(publishModel:)
        withObject:info waitUntilDone:NO];
    [pool drain];
}
// Which processes have windows, and which of those left the desktop without an answer. Main thread.
- (void)publishWindows:(id)list_ {
    LAWindowOwners *owners = [LAWindowOwners ownersFromList:list_];
    // The desktop could not be asked. Who has a window hardly changes, but nobody is accused on old news.
    [outline setWindows:owners ?: [[outline windows] answering]];
}
- (void)requestModel:(NSString *)instance {
    if (![self inSight] || paused || unloading || !getenv("LUMEN_MONITOR_SOCKET")) return;
    if (instance) unloading = YES;
    else if (readingModel) return;
    else readingModel = YES;
    [worker addOperation:[[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(readModel:)
        object:instance] autorelease]];
}
// Missing measurements are distinct from a measured zero.
static NSString *modelNumber(NSDictionary *info, NSString *key, NSString *unit) {
    id value = [info objectForKey:key];
    if (![value isKindOfClass:[NSNumber class]] || !isfinite([value doubleValue]) || [value doubleValue] < 0)
        return @"Unavailable";
    return [NSString stringWithFormat:@"%.1f %@",[value doubleValue],unit];
}
- (void)publishModel:(NSDictionary *)info {
    readingModel = NO;
    if (![self inSight] || paused || mode!=System || unloading || review || popup) return;
    if (![[info objectForKey:@"name"] isKindOfClass:[NSString class]] ||
        ![[info objectForKey:@"device"] isKindOfClass:[NSString class]] ||
        ![[info objectForKey:@"instance"] isKindOfClass:[NSString class]] ||
        ![[info objectForKey:@"remaining"] isKindOfClass:[NSNumber class]] ||
        ![[info objectForKey:@"busy"] isKindOfClass:[NSNumber class]]) info = nil;
    if (!info && !model) return;
    [model release]; model = [info retain];
    if (model) {
        NSInteger seconds = MAX(0,[[model objectForKey:@"remaining"] integerValue]);
        NSString *state = [[model objectForKey:@"busy"] boolValue] ? @"In use" :
            [NSString stringWithFormat:@"Idle · Unloads in %ld:%02ld",(long)(seconds/60),(long)(seconds%60)];
        id requests = [model objectForKey:@"requests"], last = [model objectForKey:@"last_used"];
        NSString *count = @"Usage unavailable";
        if ([requests isKindOfClass:[NSNumber class]] && [requests doubleValue] >= 0 && isfinite([requests doubleValue]))
            count = [requests longLongValue]==1 ? @"1 completed request" :
                [NSString stringWithFormat:@"%lld completed requests",[requests longLongValue]];
        NSString *recent = [last isKindOfClass:[NSNumber class]] && [last doubleValue] >= 0 &&
            isfinite([last doubleValue]) ? [NSString stringWithFormat:@"%lld s ago",[last longLongValue]] : @"Unavailable";
        id fallback = [model objectForKey:@"fallback"];
        NSString *reason = [fallback isKindOfClass:[NSString class]] && [fallback length] ?
            [NSString stringWithFormat:@" · Fallback: %@",fallback] : @"";
        NSString *label = [NSString stringWithFormat:
            @"On-device AI · %@ · %@ · %@\nRAM %@ · VRAM %@ · Speed %@\n%@ · Last used %@%@",
            [model objectForKey:@"name"],[model objectForKey:@"device"],state,
            modelNumber(model,@"ram_mib",@"MiB"),modelNumber(model,@"vram_mib",@"MiB"),
            modelNumber(model,@"tokens_per_second",@"tokens/s"),count,recent,reason];
        [modelLabel setStringValue:label];
        [modelLabel setToolTip:label];
    }
    [self layout];
    if (([unload isHidden] || ![unload isEnabled]) && [[self window] firstResponder]==unload)
        [[self window] makeFirstResponder:[self mainView]];
}
- (void)unloadModel:(id)sender {
    if (review || !model || ![unload isEnabled] || [unload isHidden]) return;
    [self requestModel:[model objectForKey:@"instance"]];
    [self layout];
}
- (void)didUnload:(NSDictionary *)info {
    unloading = NO;
    if (closed) return;
    BOOL success = [[info objectForKey:@"unloaded"] isEqual:[NSNumber numberWithBool:YES]];
    [model release]; model = nil;
    [self layout];
    if (mode==System) {
        if ([[self window] firstResponder]==unload) [[self window] makeFirstResponder:[self mainView]];
        [self feedback:success ? @"Model unloaded." : @"Could not confirm unloading. Check the current model." error:!success];
        [self requestModel:nil];
    }
}
- (void)readSample:(NSArray *)request {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    LANeeds needs = [[request objectAtIndex:0] intValue];
    LAProcSampler *previous = [request count] > 1 ? [request objectAtIndex:1] : nil, *next;
    if (needs & LANeedActivity && getenv("LUMEN_MONITOR_SOCKET"))
        [self performSelectorOnMainThread:@selector(publishWindows:) withObject:
            [shellRequest([NSArray arrayWithObject:@"_window_apps"],200) objectForKey:@"windows"] waitUntilDone:NO];
    // A held reading has no next one to tell a rate, so it takes two where the one before lacks a part.
    if (previous && needs == LANeedEverything && LANeedsWithRates & ~[previous needs])
        next = [LAProcSampler sampleOfEverythingAfter:previous span:kRateSpan afterGap:NO];
    else next = [[[LAProcSampler alloc] initWithPrevious:previous needs:needs afterGap:NO] autorelease];
    [self performSelectorOnMainThread:@selector(publish:) withObject:next waitUntilDone:NO];
    [pool drain];
}
- (void)refresh:(id)sender {
    if (![self inSight] || review || popup) return;
    if (sender) {
        manualPending = YES;
        [self feedback:nil error:NO];
        if (mode==Services) [self requestServices];
    }
    if (mode==System) [self requestModel:nil];
    if (sampling) return;
    sampling = YES;
    if ([recorder count] && !paused && ![self covers:[recorder lastObject]]) {
        // A series that has only begun has no figure to keep, so it begins again. Later, a reading just taken
        // gives way to this one, which then measures the whole step since the one before.
        if ([recorder count] == 1) [self newSeries];
        else if (secondsNow()-readAt < kShortestStep) [recorder removeLastObject];
    }
    // Start with a clean CPU baseline. Keep the old snapshot visible until
    // a new one arrives so selection and the viewport remain anchored.
    LAProcSampler *previous = restartSeries ? nil : ([recorder count] ? [recorder lastObject] : sample);
    // A held reading that has to be taken again has everything, so the next view does not ask for one more.
    NSNumber *needs = [NSNumber numberWithInt:paused && hurried ? LANeedEverything : [self needs]];
    [worker addOperation:[[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(readSample:)
        object:[NSArray arrayWithObjects:needs,previous,nil]] autorelease]];
}
- (void)publish:(LAProcSampler *)next {
    sampling = NO;
    if (!timer) [self rest];
    if (![self inSight] || review || popup || (sample && paused && !manualPending)) return;
    // A worker from the previous interval may still have been in flight, or one for another view.
    if (restartSeries && [next sampleCount] != 1) { [self refresh:nil]; return; }
    if (![self covers:next]) { hurried = YES; [self refresh:nil]; return; }
    manualPending = NO;
    unavailable = ![next available];
    if (unavailable) { hurried = NO; restartSeries = YES; [self status]; return; }
    if (restartSeries || [next sampleCount] == 1) [recorder removeAllObjects];
    restartSeries = NO;
    BOOL back = returned;
    returned = NO;
    // A part that the reading before lacks has no rate yet, so the next reading comes soon. After any other
    // reading out of turn a whole interval goes by, or the next would measure too short a step. A series that
    // began again keeps its turn, unless that is too soon.
    LAProcSampler *before = [recorder lastObject];
    BOOL fresh = before && [next needs] & ~[before needs] & LANeedsWithRates;
    NSTimeInterval soon = MIN(interval,kRateSpan), due = [[timer fireDate] timeIntervalSinceNow];
    if (fresh || hurried)
        [timer setFireDate:[NSDate dateWithTimeIntervalSinceNow:fresh ? soon : before ? interval : MAX(due,soon)]];
    else if (!before && !back && !settled && mode==Processes)
        // Just opened: what is busy is the first thing to know.
        [timer setFireDate:[NSDate dateWithTimeIntervalSinceNow:soon]];
    hurried = NO;
    readAt = secondsNow();
    NSString *kept = (back || fresh) && scope==LAFilterActive ? [[[[list selected] identity] retain] autorelease] : nil;
    [recorder addObject:next];
    if ([recorder count] > LA_HISTORY_MAX) [recorder removeObjectAtIndex:0];
    recorderIndex = paused ? [recorder count] - 1 : NSNotFound;
    [sample release]; sample = [next retain];
    // What is held is looked at with every reading, and for what others hold with every eighth.
    if (mode==Processes && ([holds any] || holdPass++ % 8 == 0)) [holds read];
    // Reconcile using the current query, never the one from dispatch time.
    // Avoid moving and refocusing controls on every sample.
    [self showSampleKeeping:kept];
    BOOL lists = mode==Processes;
    if ([next sampleCount]==1 || paused || (lists && ![self showsSelection])) {
        if (lists) [self selectionChanged];
        else [self layout];
    } else {
        if (mode==System) { [self fit:systemScroll frame:[systemScroll frame]]; [system arrange]; }
        if (![inspectorScroll isHidden]) [self requestDetail];
        [self status];
    }
    // The detail and the services were left at rest too.
    if (back) [self requestDetail];
    if (mode==Services && (back || servicesDue)) { sinceServices = 0; [self requestServices]; }
}
static NSDictionary *bridgeError(NSString *text) {
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO],@"ok",text,@"error",nil];
}
- (NSDictionary *)bridgeContext {
    // Only what the view in front shows was read. Without the owners the filter can't tell mine from another's.
    LANeeds missing = (LANeedProcesses|LANeedActivity|LANeedCommands) & ~[sample needs];
    LAProcessScope asked = scope==LAFilterMine && missing & LANeedActivity ? LAFilterAll : scope;
    // The search field filters units in Services, so it says nothing about processes there.
    NSArray *rows = [sample filteredProcessesWithScope:asked query:mode==Services ? @"" : [search stringValue]
        sortBy:LASortByCPU ascending:NO displayMode:LAProcessListFlat];
    NSMutableArray *top = [NSMutableArray array];
    for (LAProcessEntry *entry in rows) {
        if ([top count] == 10) break;
        NSMutableDictionary *item = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithInt:[entry pid]],@"pid",[entry name] ?: @"",@"name",
            [NSNumber numberWithDouble:round([entry cpuPercent]*10)/10],@"cpu_percent",
            [NSNumber numberWithDouble:round([entry cpuCorePercent]*10)/10],@"cpu_core_percent",
            [NSNumber numberWithUnsignedLongLong:[entry rssBytes]],@"rss_bytes",nil];
        if ([entry hasPower]) {
            [item setObject:[NSNumber numberWithDouble:round([entry powerScore]*10)/10] forKey:@"power_score"];
            if (isfinite([entry powerWatts])) {
                // Too small to measure is said as that, not as a figure.
                BOOL below = [entry powerWatts] < LAPowerNoiseWatts;
                [item setObject:[NSNumber numberWithDouble:below ? LAPowerNoiseWatts : round([entry powerWatts]*100)/100]
                         forKey:below ? @"power_watts_below" : @"power_watts"];
            }
        }
        [top addObject:item];
    }
    NSMutableDictionary *context = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES],@"ok",@"LumenActivity",@"app",
        [modes[mode] lowercaseString],@"active_tab",
        [NSNumber numberWithBool:paused],@"paused",
        [NSNumber numberWithBool:[self isViewingHistory]],@"viewing_history",
        [search stringValue] ?: @"",@"search_filter",
        [NSNumber numberWithUnsignedInteger:[sample totalProcesses]],@"process_count",
        [NSNumber numberWithDouble:round([sample cpuTotalPercent]*10)/10],@"cpu_percent",
        [NSNumber numberWithUnsignedLongLong:[sample memUsedBytes]],@"memory_used_bytes",
        [scopes[asked] lowercaseString],@"process_scope",top,@"top_processes",
        @"cpu_percent is a share of all cores. In top_processes, cpu_core_percent counts one core in full use as "
            "100 and can go above 100. power_watts is an estimate.",@"units",nil];
    if (sample) {
        // A held reading, or one from before the window was out of sight, is not how things are now.
        double age = [[NSDate date] timeIntervalSince1970]-[sample sampleWallTime];
        [context setObject:LATimestamp([sample sampleWallTime]) forKey:@"reading_time"];
        [context setObject:[NSNumber numberWithDouble:round(MAX(0,age)*10)/10] forKey:@"reading_age_seconds"];
        [context setObject:[NSNumber numberWithBool:!paused && [self inSight] && !returned] forKey:@"live"];
    }
    if (sample && missing) [context setObject:LAKeysOfNeeds(missing) forKey:@"not_read"];
    return context;
}
- (NSDictionary *)bridgePerform:(NSString *)op arguments:(NSDictionary *)args {
    BOOL filter = [op isEqual:@"set_filter"];
    if (!filter && ![op isEqual:@"set_tab"]) return bridgeError(@"Activity Monitor does not support this operation.");
    if ([self hasActiveOverlay]) return bridgeError(@"Activity Monitor is waiting for a decision.");
    id value = [args objectForKey:filter ? @"query" : @"tab"];
    if (![value isKindOfClass:[NSString class]] || [value length] > 255)
        return bridgeError(filter ? @"Give a query of at most 255 characters." : @"Give the name of a tab.");
    int next = filter ? Processes : modeNamed(value);
    if (next < 0) return bridgeError(@"Choose processes, system or services.");
    NSWindow *window = [self window];
    if ([window isMiniaturized]) [window deminiaturize:nil];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self mode:tabs[next]];
    if (filter) {
        // End editing first, or the field editor keeps the old text.
        [window makeFirstResponder:list];
        [search setStringValue:value];
        [self controlTextDidChange:nil];
        [self focusSearch];
    }
    return [self bridgeContext];
}
@end

static LAMonitor *currentMonitor(void) {
    for (NSWindow *window in [NSApp windows])
        if ([window isKindOfClass:[LAWindow class]] && [[window contentView] isKindOfClass:[LAMonitor class]])
            return [window contentView];
    return nil;
}
NSDictionary *LAMonitorContext(void) {
    return [currentMonitor() bridgeContext] ?: bridgeError(@"Activity Monitor has no open window.");
}
NSDictionary *LAMonitorPerform(NSString *op, NSDictionary *args) {
    return [currentMonitor() bridgePerform:op arguments:args] ?: bridgeError(@"Activity Monitor has no open window.");
}

@implementation LAWindow
// GNUstep can consume Escape inside the field editor before it asks its
// delegate. Leave composition, popup tracking and modal keys with AppKit.
- (void)sendEvent:(NSEvent *)event {
    if ([event type]==NSKeyDown && [[event charactersIgnoringModifiers] isEqual:@"\033"] &&
        !LMWindowHasActiveSheet(self) && ![(LAMonitor *)[self contentView] hasActiveOverlay]) {
        if ([(LAMonitor *)[self contentView] cancelPaneDrag]) return;
        id focus = [self firstResponder];
        if ([focus isKindOfClass:[NSTextView class]] && [focus isFieldEditor] && ![focus hasMarkedText]) {
            [(LAMonitor *)[self contentView] clear:nil];
            return;
        }
        if ([focus isKindOfClass:[LAReadout class]] || [focus isKindOfClass:[LMRowList class]]) {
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
    if ((flags & (NSCommandKeyMask|NSControlKeyMask)) && (flags & NSShiftKeyMask) && [key isEqual:@"m"]) {
        if (![event isARepeat]) [(LAMonitor *)[self contentView] unloadModel:nil];
        return YES;
    }
    if ((flags & (NSCommandKeyMask|NSControlKeyMask)) && (flags & NSShiftKeyMask) && [key isEqual:@"c"]) {
        if (![event isARepeat]) [(LAMonitor *)[self contentView] copyReport:nil];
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
