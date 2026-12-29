// SPDX-License-Identifier: GPL-2.0-or-later
#define _GNU_SOURCE
#import "ActivityViews.h"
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
#import <GNUstepGUI/GSTheme.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <signal.h>
#include <stdlib.h>
#include <time.h>
#include <math.h>

enum { Overview, Processes, Resources, Services, ModeCount };
static NSString *modes[] = {@"Overview",@"Processes",@"Resources",@"Services"};
static NSString *scopes[] = {@"All processes",@"My processes",@"Active"};
static NSString *serviceScopes[] = {@"All services",@"Running",@"User",@"Failed"};
enum { ServiceScopeAll = 0, ServiceScopeRunning, ServiceScopeUser, ServiceScopeFailed, ServiceScopeCount };
static NSString *columns[] = {@"CPU",@"Memory",@"PID",@"Process",@"User",@"Threads",@"CPU time",@"Disk I/O",@"Power"};
enum { ColumnCount = 9 };

@interface LAWindow : LMUtilityWindow @end
@class LAMonitor, LAProcessList, LAServiceList, LAServiceHeader, LARecorderScrubber;

@interface LABarButton : LMBarButton {
    BOOL tabGroupButton, opensMenu;
}
- (void)setTabGroupButton:(BOOL)flag;
- (void)setOpensMenu:(BOOL)flag;
@end

@interface LAMonitor : NSView <NSWindowDelegate,NSTextFieldDelegate,LMUtilityPaneOwner> {
    LAProcSampler *sample;
    LAProcessDetail *detail;
    NSString *forwardProcessKey;
    NSString *detailKey;
    NSOperationQueue *worker;
    NSTimer *timer;
    double interval, unseen, sinceServices;
    BOOL sampling, paused, closed, unavailable, manualPending, restartSeries;
    LAProcessReview *review;
    NSString *receipt;
    CGFloat scale, target, header, topRuleY, footerRuleY;
    LMUtilityPane *detailPane;
    BOOL touch, rtl, dock, page, animatingMark, resizingMonitor;
    int mode;
    LASortColumn sort;
    LAProcessScope scope;
    int serviceScope;
    LAProcessDisplayMode displayMode;
    BOOL ascending, useFahrenheit;
    NSMutableArray *recorder;
    NSUInteger recorderIndex;
    NSArray *services;
    BOOL servicesLoaded, loadingServices;
    LABarButton *tabs[ModeCount], *modeMenu, *pause, *refresh, *scopeMenu, *sortMenu, *inspect, *clear;
    LABarButton *titles[ColumnCount], *copyInfo, *quit, *force;
    LABarButton *stepBackBtn, *stepFwdBtn, *liveBtn;
    LARecorderScrubber *scrubber;
    LMPillMark *mark;
    NSView *popup; // Non-owning, cleared on removal.
    LMBarField *search;
    LMScrollView *listScroll, *resourcesScroll, *inspectorScroll, *serviceScroll;
    LAStats *overview, *resources;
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
    NSRect pane;
}
- (void)start;
- (void)appearance:(NSNotification *)note;
- (void)interval:(id)sender;
- (void)reviewed:(LMReview *)sheet;
- (void)requestSignal:(int)number;
- (void)layout;
- (void)replaceRows:(BOOL)reset;
- (void)selectionChanged;
- (void)requestDetail;
- (void)requestServices;
- (void)requestModel:(NSString *)instance;
- (void)unloadModel:(id)sender;
- (void)openDetail;
- (void)copyInfo:(id)sender;
- (void)copyReport:(id)sender;
- (void)exportSnapshot:(id)sender;
- (void)refresh:(id)sender;
- (void)clear:(id)sender;
- (void)toggleDetail:(id)sender;
- (BOOL)cancelPaneDrag;
- (void)toggleTree:(id)sender;
- (void)toggleGroup:(id)sender;
- (void)toggleSuspend:(id)sender;
- (void)setNice:(id)sender;
- (void)temperatureUnit:(id)sender;
- (void)selectParent:(id)sender;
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
    LAProcessDisplayMode displayMode;
    NSUInteger hoveredRow, activeRow;
    NSTimeInterval pointed;   // When the pointer last moved over a row.
    LMControlMotion rowMotion;
    NSTrackingRectTag hoverTracking;
}
- (id)initWithOwner:(LAMonitor *)monitor;
- (LAProcessEntry *)selected;
- (void)setDisplayMode:(LAProcessDisplayMode)mode;
- (BOOL)selectPID:(int)targetPID;
- (void)replace:(NSArray *)results filtered:(BOOL)narrowed reset:(BOOL)reset;
- (void)layout:(LABarButton **)buttons scale:(CGFloat)size target:(CGFloat)target
          sort:(LASortColumn)column ascending:(BOOL)asc rtl:(BOOL)rtl;
@end

// Seconds without a movement of the pointer until the list sorts itself again.
static const NSTimeInterval kPointerRest = 4;

@implementation LAProcessList
- (id)initWithOwner:(LAMonitor *)monitor {
    if ((self = [super initWithFrame:NSZeroRect])) {
        owner = monitor;
        hoveredRow = activeRow = NSNotFound;
    }
    return self;
}
- (void)dealloc {
    if (hoverTracking) { [self removeTrackingRect:hoverTracking]; hoverTracking = 0; }
    [rows release]; [saved release]; [savedAnchor release]; [sortLabel release];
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
- (NSString *)accessibilityLabel { return sortLabel; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [rows count]) return nil;
    LAProcessEntry *entry = [rows objectAtIndex:i];
    if ([entry isGroup]) {
        NSMutableString *label = [NSMutableString stringWithFormat:
            @"%@, %lu processes, CPU %@, memory %@, %ld threads, CPU time %@",
            [entry name],(unsigned long)[entry groupMemberCount],LAPercent([entry cpuPercent]),
            LABytes([entry rssBytes]),(long)[entry threads],[entry formattedCPUTime]];
        if ([entry hasIORate] && [entry ioTotalBytesPerSec] > 0)
            [label appendFormat:@", Disk I/O %@",LARate([entry ioTotalBytesPerSec])];
        if ([entry hasPower] && [entry powerScore] >= 0.05)
            [label appendFormat:@", Power %@",[entry formattedPower]];
        return label;
    }
    NSMutableString *label = [NSMutableString stringWithFormat:
        @"%@, PID %d, %@, %@, CPU %@, memory %@, %ld threads, CPU time %@",
        [entry name],[entry pid],[entry user],[entry stateLabel],LAPercent([entry cpuPercent]),
        LABytes([entry rssBytes]),(long)[entry threads],[entry formattedCPUTime]];
    if ([entry hasIORate] && [entry ioTotalBytesPerSec] > 0)
        [label appendFormat:@", Disk I/O %@",LARate([entry ioTotalBytesPerSec])];
    if ([entry hasPower] && [entry powerScore] >= 0.05)
        [label appendFormat:@", Power %@",[entry formattedPower]];
    if (displayMode == LAProcessListTree && [entry treeDepth] > 0)
        [label appendFormat:@", level %lu",(unsigned long)[entry treeDepth]];
    return label;
}
- (NSRect)rectForRow:(NSUInteger)i {
    return NSMakeRect(0,rowHeight*i,NSWidth([self bounds]),rowHeight);
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (hoverTracking) [self removeTrackingRect:hoverTracking];
    hoverTracking = [self addTrackingRect:[self visibleRect] owner:self userData:NULL assumeInside:NO];
}
- (void)updateHoveredRow:(NSEvent *)event {
    if (!rowHeight || [owner hasActiveOverlay] || LMWindowHasActiveSheet([self window]) ||
        !LMViewAcceptsPointerAtWindowPoint(self, [event locationInWindow])) {
        if (hoveredRow != NSNotFound) { hoveredRow = NSNotFound; [self setNeedsDisplay:YES]; }
        return;
    }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = floor(p.y / rowHeight);
    NSUInteger next = (idx >= 0 && (NSUInteger)idx < [rows count] &&
        NSPointInRect(p, [self rectForRow:(NSUInteger)idx])) ? (NSUInteger)idx : NSNotFound;
    if (next != NSNotFound) pointed = [NSDate timeIntervalSinceReferenceDate];
    if (next == hoveredRow) return;
    hoveredRow = next;
    if (hoveredRow != NSNotFound && hoveredRow != activeRow) {
        activeRow = hoveredRow;
        rowMotion = (LMControlMotion){0};
    }
    [self setNeedsDisplay:YES];
}
- (void)mouseEntered:(NSEvent *)event {
    [[self window] setAcceptsMouseMovedEvents:YES];
    [self updateHoveredRow:event];
}
- (void)mouseMoved:(NSEvent *)event { [self updateHoveredRow:event]; }
- (void)mouseExited:(NSEvent *)event {
    if (hoveredRow != NSNotFound) {
        hoveredRow = NSNotFound;
        [self setNeedsDisplay:YES];
    }
}
- (LAProcessEntry *)selected {
    NSUInteger index = [[rowSelection indexes] firstIndex];
    return index < [rows count] ? [rows objectAtIndex:index] : nil;
}
- (void)setDisplayMode:(LAProcessDisplayMode)mode {
    if (displayMode == mode) return;
    displayMode = mode;
    [self setNeedsDisplay:YES];
}
- (BOOL)selectPID:(int)targetPID {
    for (NSUInteger i = 0; i < [rows count]; i++) {
        if ([[rows objectAtIndex:i] pid] == targetPID) return [self selectRow:i];
    }
    return NO;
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
    if (!rowHeight || [owner hasActiveOverlay]) return;
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = floor(point.y/rowHeight);
    if (idx < 0 || (NSUInteger)idx >= [rows count]) return;
    NSUInteger i = (NSUInteger)idx;
    activeRow = i;
    LMControlActivate(&rowMotion, self);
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
    // A person is reaching for a row. The numbers go on, and the rows trade
    // places once the pointer has rested. A tree keeps its own order.
    if (!reset && narrowed == filtered && hoveredRow != NSNotFound && displayMode != LAProcessListTree &&
        [NSDate timeIntervalSinceReferenceDate]-pointed < kPointerRest) results = LAKeepingOrder(rows,results);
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
    if (hoveredRow >= [rows count]) hoveredRow = NSNotFound;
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
- (void)layout:(LABarButton **)buttons scale:(CGFloat)size target:(CGFloat)target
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
    int priority[] = {LASortByCPU,LASortByMemory,LASortByPower,LASortByPID,LASortByUser,LASortByThreads,LASortByCPUTime,LASortByIO};
    NSString *examples[] = {@"100.0%",@"999.9 MiB",@"4194304",@"Process",@"systemd",@"Threads ↓",@"CPU time ↓",@"999.9 MiB/s",@"~99.9 W"};
    if (column == LASortByIO || column == LASortByPower) {
        CGFloat preferred = ceil([LMFont(LMTypeLabelSize*scale,YES) widthOfString:examples[column]])+2*LMSpace3;
        if (free >= preferred+(LMLayoutNavigationMin-LMSpace10)*scale) {
            widths[column] = preferred;
            free -= preferred;
        }
    }
    for (int i=0;i<ColumnCount-1;i++) {
        int k = priority[i];
        if (widths[k] > 0) continue;
        if (k==LASortByIO && width < 1220*scale) continue;
        CGFloat preferred = ceil([LMFont(LMTypeLabelSize*scale,YES) widthOfString:examples[k]])+2*LMSpace3;
        if (k==LASortByMemory || k==LASortByUser || k==LASortByPID) preferred += LMSpace3;
        if (k==LASortByPID && twoLines) continue;
        if (free < preferred+(LMLayoutNavigationMin-LMSpace10)*scale) break;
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
    if (![owner hasActiveOverlay]) {
        LMControlUpdate(&rowMotion, self, YES, hoveredRow != NSNotFound && hoveredRow == activeRow, NO, NO);
    }
    if (![rows count] && filtered) {
        LAText(@"No matches · Clear filters",NSMakeRect(0,LMSpace4,NSWidth([self bounds]),rowHeight),
            LMTypeLabelSize*scale,YES,p.muted,NSCenterTextAlignment);
    }
    for (NSUInteger i=floor(MAX(0,NSMinY(dirty))/rowHeight);i<[rows count] && i*rowHeight<NSMaxY(dirty);i++) {
        LAProcessEntry *e = [rows objectAtIndex:i];
        NSRect row = [self rectForRow:i];
        NSRect selRect = NSInsetRect(row,LMSpace1,0);
        BOOL selected = [[rowSelection indexes] containsIndex:i];
        if (!selected && i == activeRow && rowMotion.wash.value > 0.001 && ![owner hasActiveOverlay]) {
            CGFloat rad = LMInterpolateRadius(LMRadiusSelection, LMRadiusControlPressed, MAX(0, rowMotion.press.value));
            [[LMRawColor(p.ink) colorWithAlphaComponent:rowMotion.wash.value] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:selRect xRadius:rad yRadius:rad] fill];
        }
        [self drawSelectionForRow:i inRect:selRect];
        NSString *ioText = [e hasIORate] ? LARate([e ioTotalBytesPerSec]) : @"—";
        NSString *powerText = [e formattedPower];
        NSString *pidText = [e isGroup] ? @"—" : [NSString stringWithFormat:@"%d",[e pid]];
        NSString *values[] = {LAPercent([e cpuPercent]),LABytes([e rssBytes]),
            pidText,[e name],[e user],
            [NSString stringWithFormat:@"%ld",(long)[e threads]],[e formattedCPUTime],ioText,powerText};
        BOOL isRTL = [owner isRightToLeft];
        for (int k=0;k<ColumnCount;k++) {
            if (!NSWidth(cells[k])) continue;
            NSRect field = NSOffsetRect(cells[k],0,NSMinY(row));
            if (k == LASortByName) {
                NSRect origField = field;
                NSUInteger depth = (displayMode == LAProcessListTree) ? MIN([e treeDepth], (NSUInteger)8) : 0;
                CGFloat step = LMSpace4;
                CGFloat indent = depth ? MIN(depth * step, MAX(0, NSWidth(origField) - LMSpace7 - LMSpace8)) : 0;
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
                unsigned ink = [e stateChar]=='R' ? p.success : [e stateChar]=='D' ? p.warning :
                    [e stateChar]=='Z' || [e stateChar]=='T' ? p.critical : p.outline;
                [LMRawColor(ink) set];
                NSRect dotRect = LMLogicalRect(origField,
                    NSMakeRect(NSMinX(origField)+indent+LMSpace4,NSMidY(row)-LMSpace1,LMSpace2,LMSpace2), isRTL);
                NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:dotRect];
                if ([e stateChar]=='S' || [e stateChar]=='I') [dot stroke]; else [dot fill];
                if (isRTL) {
                    field.origin.x += LMSpace2;
                    field.size.width = MAX(0, field.size.width - (indent + LMSpace7 + LMSpace2));
                } else {
                    field.origin.x += indent + LMSpace7;
                    field.size.width = MAX(0, field.size.width - (indent + LMSpace7 + LMSpace2));
                }
                if (twoLines) {
                    NSRect second = field;
                    second.origin.y = NSMidY(row);
                    second.size.height = LMTypeLabelHeight*scale;
                    if (!isRTL) second.size.width = MAX(0, NSWidth([self bounds])-second.origin.x-LMSpace2);
                    NSString *caption = [e isGroup]
                        ? [NSString stringWithFormat:@"%lu processes   ·   PID %d   ·   %@",(unsigned long)[e groupMemberCount],[e pid],[e user]]
                        : [NSString stringWithFormat:@"PID %d   ·   %@   ·   %@",[e pid],[e stateLabel],[e user]];
                    LAText(caption,second,LMTypeCaptionSize*scale,NO,p.muted,isRTL ? NSRightTextAlignment : NSLeftTextAlignment);
                } else if (NSWidth(field)>LMLayoutNavigationMin*scale) {
                    CGFloat state = LMSpace10*scale+LMSpace6;
                    LAText([e stateLabel],field,LMTypeCaptionSize*scale,NO,p.muted,isRTL ? NSLeftTextAlignment : NSRightTextAlignment);
                    if (isRTL) field.origin.x += state;
                    field.size.width -= state;
                }
            } else {
                if (k==LASortByCPU && [e cpuPercent]>0) {
                    double frac = MIN(1.0, MAX(0.0, [e cpuPercent] / 100.0));
                    CGFloat maxW = MAX(0, NSWidth(field) - 2*LMSpace2);
                    CGFloat barW = MIN(maxW, MAX(LMStrokeFocus, maxW * frac));
                    NSRect cpuBar = NSMakeRect(NSMinX(field)+LMSpace2, NSMaxY(field)-LMSpace1, barW, LMStrokeFocus);
                    [LMRawColor(p.accentText) setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:cpuBar xRadius:LMStrokeFocus*0.5 yRadius:LMStrokeFocus*0.5] fill];
                } else if (k==LASortByPower && [e hasPower] && [e powerScore] >= 1.0) {
                    double frac = MIN(1.0, MAX(0.0, [e powerScore] / 100.0));
                    CGFloat maxW = MAX(0, NSWidth(field) - 2*LMSpace2);
                    CGFloat barW = MIN(maxW, MAX(LMStrokeFocus, maxW * frac));
                    NSRect pwrBar = NSMakeRect(NSMinX(field)+LMSpace2, NSMaxY(field)-LMSpace1, barW, LMStrokeFocus);
                    [LMRawColor(p.accentText) setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:pwrBar xRadius:LMStrokeFocus*0.5 yRadius:LMStrokeFocus*0.5] fill];
                }
                field = NSInsetRect(field,LMSpace2,0);
            }
            if (twoLines) {
                field.size.height = LMTypeLabelHeight*scale;
                field.origin.y += LMSpace1;
            }
            if (k == LASortByName && [e isGroup] && [e groupMemberCount] > 1) {
                NSString *badge = [NSString stringWithFormat:@"%lu",(unsigned long)[e groupMemberCount]];
                CGFloat badgeW = ceil([LMFont(LMTypeCaptionSize*scale,YES) widthOfString:badge]) + LMSpace3;
                CGFloat badgeH = ceil(LMTypeCaptionHeight*scale) + 2;
                NSRect nameField = field;
                BOOL showBadge = NSWidth(field) > badgeW + LMSpace7;
                if (showBadge) {
                    nameField.size.width -= badgeW + LMSpace2;
                    if (isRTL) nameField.origin.x += badgeW + LMSpace2;
                }
                NSDictionary *nameAttrs = [NSDictionary dictionaryWithObject:LMFont(LMTypeLabelSize*scale,YES)
                    forKey:NSFontAttributeName];
                NSString *fitName = LMFit(values[k], NSWidth(nameField), nameAttrs);
                CGFloat drawnW = ceil([fitName sizeWithAttributes:nameAttrs].width);
                LAText(fitName,nameField,LMTypeLabelSize*scale,YES,p.ink,
                    isRTL ? NSRightTextAlignment : NSLeftTextAlignment);
                if (showBadge) {
                    CGFloat bx = isRTL ? NSMaxX(nameField) - drawnW - LMSpace2 - badgeW : NSMinX(nameField) + drawnW + LMSpace2;
                    NSRect pill = NSMakeRect(round(bx), round(NSMidY(nameField) - badgeH/2), badgeW, badgeH);
                    [LMRawColor(p.segmentedBg) setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
                    LAText(badge,pill,LMTypeCaptionSize*scale,YES,p.muted,NSCenterTextAlignment);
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
}
@end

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
- (void)updateCells:(const NSRect *)rects scale:(CGFloat)s twoLines:(BOOL)compact rtl:(BOOL)isRTL {
    for (int i=0;i<6;i++) cells[i] = rects[i];
    scale = s; twoLines = compact; rtl = isRTL;
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    LAFill(dirty, p.windowBg);
    NSRect b = [self bounds];
    LAFill(NSMakeRect(0, NSHeight(b)-LMStrokeRule, NSWidth(b), LMStrokeRule), p.border);
    static NSString *headers[] = {@"Service",@"Scope",@"State",@"CPU",@"Memory",@"Description"};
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
        LAText(headers[k], f, LMTypeCaptionSize*scale, YES, p.muted, align);
    }
}
@end

// Read-only systemd services list matching LAProcessList visual language.
@interface LAServiceList : LMRowList {
    LAMonitor *owner;
    NSArray *rows;
    NSString *emptyMessage;
    CGFloat rowHeight, scale;
    NSRect cells[6];
    BOOL twoLines;
    NSUInteger hoveredRow, activeRow;
    LMControlMotion rowMotion;
    NSTrackingRectTag hoverTracking;
}
- (id)initWithOwner:(LAMonitor *)monitor;
- (void)replace:(NSArray *)results emptyMessage:(NSString *)empty reset:(BOOL)reset;
- (void)layoutForScale:(CGFloat)size target:(CGFloat)target rtl:(BOOL)rtl header:(LAServiceHeader *)hdr;
@end

@implementation LAServiceList
- (id)initWithOwner:(LAMonitor *)monitor {
    if ((self = [super initWithFrame:NSZeroRect])) {
        owner = monitor;
        hoveredRow = activeRow = NSNotFound;
    }
    return self;
}
- (void)dealloc {
    if (hoverTracking) { [self removeTrackingRect:hoverTracking]; hoverTracking = 0; }
    [rows release]; [emptyMessage release];
    [super dealloc];
}
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"Systemd services, %lu shown",(unsigned long)[rows count]];
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [rows count]) return nil;
    LAServiceEntry *e = [rows objectAtIndex:i];
    NSMutableString *s = [NSMutableString stringWithFormat:@"%@, %@, %@",[e unit],[e scope],[e stateSummary]];
    if ([e processCount] > 0)
        [s appendFormat:@", CPU %@, memory %@",LAPercent([e cpuPercent]),LABytes([e rssBytes])];
    if ([[e descriptionText] length])
        [s appendFormat:@", %@",[e descriptionText]];
    return s;
}
- (NSRect)rectForRow:(NSUInteger)i {
    return NSMakeRect(0,rowHeight*i,NSWidth([self bounds]),rowHeight);
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (hoverTracking) [self removeTrackingRect:hoverTracking];
    hoverTracking = [self addTrackingRect:[self visibleRect] owner:self userData:NULL assumeInside:NO];
}
- (void)updateHoveredRow:(NSEvent *)event {
    if (!rowHeight || [owner hasActiveOverlay] || LMWindowHasActiveSheet([self window]) ||
        !LMViewAcceptsPointerAtWindowPoint(self, [event locationInWindow])) {
        if (hoveredRow != NSNotFound) { hoveredRow = NSNotFound; [self setNeedsDisplay:YES]; }
        return;
    }
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = floor(pt.y / rowHeight);
    NSUInteger next = (idx >= 0 && (NSUInteger)idx < [rows count] &&
        NSPointInRect(pt, [self rectForRow:(NSUInteger)idx])) ? (NSUInteger)idx : NSNotFound;
    if (next == hoveredRow) return;
    hoveredRow = next;
    if (hoveredRow != NSNotFound && hoveredRow != activeRow) {
        activeRow = hoveredRow;
        rowMotion = (LMControlMotion){0};
    }
    [self setNeedsDisplay:YES];
}
- (void)mouseEntered:(NSEvent *)event {
    [[self window] setAcceptsMouseMovedEvents:YES];
    [self updateHoveredRow:event];
}
- (void)mouseMoved:(NSEvent *)event { [self updateHoveredRow:event]; }
- (void)mouseExited:(NSEvent *)event {
    if (hoveredRow != NSNotFound) {
        hoveredRow = NSNotFound;
        [self setNeedsDisplay:YES];
    }
}
- (BOOL)selectRow:(NSUInteger)i {
    if ([LMReview activeIn:[self window]] || (i!=NSNotFound && i>=[rows count])) return NO;
    [rowSelection setIndexes:i==NSNotFound ? [NSIndexSet indexSet] : [NSIndexSet indexSetWithIndex:i]];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    if (i!=NSNotFound) [self scrollRectToVisible:[self rectForRow:i]];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    if (!rowHeight || [owner hasActiveOverlay]) return;
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = floor(point.y/rowHeight);
    if (idx < 0 || (NSUInteger)idx >= [rows count]) return;
    activeRow = (NSUInteger)idx;
    LMControlActivate(&rowMotion, self);
    [[self window] makeFirstResponder:self];
    [self selectRow:(NSUInteger)idx];
}
- (void)fitRows {
    NSSize page = [[[self enclosingScrollView] contentView] bounds].size;
    NSSize size = NSMakeSize(page.width,MAX(page.height,rowHeight*[rows count]));
    if (!NSEqualSizes(size,[self frame].size)) [self setFrameSize:size];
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
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (void)layoutForScale:(CGFloat)size target:(CGFloat)target rtl:(BOOL)rtl header:(LAServiceHeader *)hdr {
    scale = size;
    twoLines = NSWidth([[[self enclosingScrollView] contentView] bounds]) < LMLayoutListMax*scale;
    rowHeight = MAX(target,ceil((twoLines ? LMSizeRow+LMTypeCaptionHeight : LMSizeRow)*scale));
    [self fitRows];
    CGFloat width = NSWidth([self bounds]);
    CGFloat w[6] = {0};
    if (twoLines) {
        w[0] = width;
    } else {
        NSFont *bold = LMFont(LMTypeLabelSize*scale, YES);
        CGFloat scopeW = ceil([bold widthOfString:@"System"]) + 2*LMSpace3;
        CGFloat stateW = ceil([bold widthOfString:@"active · running"]) + 2*LMSpace3;
        CGFloat cpuW = ceil([bold widthOfString:@"100.0%"]) + 2*LMSpace3;
        CGFloat memW = ceil([bold widthOfString:@"999.9 MiB"]) + 2*LMSpace3;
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
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    LAFill(dirty, p.canvas);
    if (!rowHeight) return;
    if (![owner hasActiveOverlay]) {
        LMControlUpdate(&rowMotion, self, YES, hoveredRow != NSNotFound && hoveredRow == activeRow, NO, NO);
    }
    if (![rows count]) {
        LAText(emptyMessage ?: @"No services found",
            NSMakeRect(0, LMSpace4, NSWidth([self bounds]), rowHeight),
            LMTypeLabelSize*scale, YES, p.muted, NSCenterTextAlignment);
        return;
    }
    BOOL isRTL = [owner isRightToLeft];
    for (NSUInteger i=floor(MAX(0,NSMinY(dirty))/rowHeight); i<[rows count] && i*rowHeight<NSMaxY(dirty); i++) {
        LAServiceEntry *e = [rows objectAtIndex:i];
        NSRect row = [self rectForRow:i];
        NSRect selRect = NSInsetRect(row, LMSpace1, 0);
        BOOL selected = [[rowSelection indexes] containsIndex:i];
        if (!selected && i == activeRow && rowMotion.wash.value > 0.001 && ![owner hasActiveOverlay]) {
            CGFloat rad = LMInterpolateRadius(LMRadiusSelection, LMRadiusControlPressed, MAX(0, rowMotion.press.value));
            [[LMRawColor(p.ink) colorWithAlphaComponent:rowMotion.wash.value] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:selRect xRadius:rad yRadius:rad] fill];
        }
        [self drawSelectionForRow:i inRect:selRect];
        NSString *cpuText = [e processCount] > 0 ? LAPercent([e cpuPercent]) : @"—";
        NSString *memText = [e rssBytes] > 0 ? LABytes([e rssBytes]) : @"—";
        NSString *descText = [e descriptionText];
        NSString *vals[] = {[e unit],[e scope],[e stateSummary],cpuText,memText,descText ? descText : @""};
        for (int k=0;k<6;k++) {
            if (!NSWidth(cells[k])) continue;
            NSRect field = NSOffsetRect(cells[k], 0, NSMinY(row));
            if (k == 0) {
                NSRect origField = field;
                unsigned dotInk = [e isRunning] ? p.success : [e isFailed] ? p.critical : p.outline;
                [LMRawColor(dotInk) set];
                NSRect dotRect = LMLogicalRect(origField,
                    NSMakeRect(NSMinX(origField)+LMSpace4, NSMidY(row)-LMSpace1, LMSpace2, LMSpace2), isRTL);
                NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:dotRect];
                if ([e isRunning] || [e isFailed]) [dot fill]; else [dot stroke];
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
                    NSString *caption = [NSString stringWithFormat:@"%@   ·   %@%@%@",
                        [e scope], [e stateSummary],
                        [[e descriptionText] length] ? @"   ·   " : @"",
                        [[e descriptionText] length] ? [e descriptionText] : @""];
                    LAText(caption, second, LMTypeCaptionSize*scale, NO, p.muted,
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
            LAText(vals[k], field, LMTypeLabelSize*scale, k==0, textInk, align);
        }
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
- (NSString *)offsetText {
    if (!count) return @"";
    if (index + 1 >= count) return [NSString stringWithFormat:@"Latest · %lu/%lu", (unsigned long)count, (unsigned long)count];
    return [NSString stringWithFormat:@"-%.0fs · %lu/%lu", MAX(0.0, offsetSeconds), (unsigned long)(index + 1), (unsigned long)count];
}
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

@implementation LAMonitor
- (BOOL)isFlipped { return YES; }
- (BOOL)hasActiveOverlay { return popup != nil || review != nil; }
- (BOOL)isRightToLeft { return rtl; }
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return rtl ? NSUserInterfaceLayoutDirectionRightToLeft : NSUserInterfaceLayoutDirectionLeftToRight;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [forwardProcessKey release];
    [sample release]; [detail release]; [detailKey release];
    [recorder release]; [services release]; [model release];
    [worker release]; [review release]; [receipt release]; [message release];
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
    int count = isSort ? ColumnCount : isMode ? ModeCount : isServiceScope ? ServiceScopeCount : 3;
    for (int i=0;i<count;i++) {
        NSString *name = isSort ? columns[i] : isMode ? modes[i] : isServiceScope ? serviceScopes[i] : scopes[i];
        [self add:name to:menu action:selector key:isMode ? [NSString stringWithFormat:@"%d",i+1] : @"" tag:i];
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
        mode==Services ? @selector(serviceScope:) : @selector(scope:);
    [self choices:menu action:sel];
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
    [self add:@"Reset Details Pane" to:view action:@selector(resetDetail:) key:@"" tag:0];
    [self add:@"Process Tree" to:view action:@selector(toggleTree:) key:@"t" tag:0];
    [self add:@"Group by App" to:view action:@selector(toggleGroup:) key:@"g" tag:0];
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
    [self add:@"Copy Info" to:process action:@selector(copyInfo:) key:@"" tag:0];
    [process addItem:[NSMenuItem separatorItem]];
    [self add:@"Suspend Process" to:process action:@selector(toggleSuspend:) key:@"" tag:0];
    NSMenu *priority = LMSubmenu(process,@"Priority");
    [self add:@"High" to:priority action:@selector(setNice:) key:@"" tag:-5];
    [self add:@"Normal" to:priority action:@selector(setNice:) key:@"" tag:0];
    [self add:@"Low" to:priority action:@selector(setNice:) key:@"" tag:10];
    [self add:@"Lowest" to:priority action:@selector(setNice:) key:@"" tag:19];
    [process addItem:[NSMenuItem separatorItem]];
    [self add:@"Quit Process…" to:process action:@selector(signal:) key:@"k" tag:SIGTERM];
    [self add:@"Force Quit Process…" to:process action:@selector(signal:) key:@"K" tag:SIGKILL];
}
- (BOOL)validateMenuItem:(id)item {
    if (review) return NO;
    SEL action = [item action];
    BOOL procMode = mode != Resources && mode != Services;
    BOOL liveProcess = procMode && ![self isViewingHistory] && [list selected] && ![[list selected] signalRestriction];
    if (sel_isEqual(action, @selector(mode:))) [item setState:[item tag]==mode];
    if (sel_isEqual(action, @selector(scope:))) { [item setState:[item tag]==scope]; return mode!=Services; }
    if (sel_isEqual(action, @selector(serviceScope:))) [item setState:[item tag]==serviceScope];
    if (sel_isEqual(action, @selector(sort:))) { [item setState:[item tag]==sort]; return mode!=Services; }
    if (sel_isEqual(action, @selector(interval:))) [item setState:[item tag]==round(interval*1000)];
    if (sel_isEqual(action, @selector(temperatureUnit:))) [item setState:([item tag]==1)==useFahrenheit];
    if (sel_isEqual(action, @selector(toggleTree:))) { [item setState:displayMode==LAProcessListTree]; return mode!=Services; }
    if (sel_isEqual(action, @selector(toggleGroup:))) { [item setState:displayMode==LAProcessListGrouped]; return mode!=Services; }
    if (sel_isEqual(action, @selector(unloadModel:))) return ![unload isHidden] && [unload isEnabled];
    if (sel_isEqual(action, @selector(pause:))) [item setTitle:paused ? @"Resume Updates" : @"Pause Updates"];
    if (sel_isEqual(action, @selector(stepBack:))) return [recorder count] > 1 && (recorderIndex == NSNotFound || recorderIndex > 0);
    if (sel_isEqual(action, @selector(stepForward:))) return [self isViewingHistory];
    if (sel_isEqual(action, @selector(jumpToLive:))) return paused || [self isViewingHistory];
    if (sel_isEqual(action, @selector(copyReport:)) || sel_isEqual(action, @selector(exportSnapshot:))) return sample != nil;
    if (sel_isEqual(action, @selector(toggleSuspend:))) {
        [item setTitle:[[list selected] stateChar]=='T' ? @"Resume Process" : @"Suspend Process"];
        return liveProcess;
    }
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
    if ([defaults boolForKey:@"GroupByApp"]) displayMode = LAProcessListGrouped;
    else if ([defaults boolForKey:@"TreeView"]) displayMode = LAProcessListTree;
    else displayMode = LAProcessListFlat;
    NSString *tempPref = [defaults stringForKey:@"TemperatureUnit"];
    // Until someone chooses in the View menu, the unit of the place: Fahrenheit in the United States.
    useFahrenheit = [tempPref length] ? [tempPref isEqualToString:@"F"] || [@"fahrenheit" isEqualToString:[tempPref lowercaseString]]
        : LMUnitsUS();
    recorder = [NSMutableArray new];
    recorderIndex = NSNotFound;
    target = MAX(touch ? LMSizeTouchTarget : LMSizeTarget,ceil(LMTypeLabelHeight*scale)+LMSpace3);
    NSString *initial = [[defaults stringForKey:@"View"] lowercaseString];
    mode = [initial isEqual:@"processes"] ? Processes : [initial isEqual:@"resources"] ? Resources :
        [initial isEqual:@"services"] ? Services : Overview;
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
    pause = [self button:@"Pause" action:@selector(pause:) tag:0];
    [pause setOutlined:YES];
    refresh = [self button:@"Refresh" action:@selector(refresh:) tag:0];
    [refresh setOutlined:YES];
    overview = [[[LAStats alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:overview];
    search = [[[LMBarField alloc] initWithFrame:NSMakeRect(0,0,LMLayoutListMin,target)] autorelease];
    [search setToolTip:@"Find processes by name, user, command or PID (Ctrl+F)"];
    [[search cell] setPlaceholderString:@"Find processes"];
    [search setFont:LMFont(LMTypeLabelSize*scale,NO)];
    [search setDelegate:self]; [search setTarget:self]; [search setAction:@selector(submit:)];
    [[search cell] setScrollable:YES];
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
    list = [[[LAProcessList alloc] initWithOwner:self] autorelease];
    [list setDisplayMode:displayMode];
    listScroll = [self scroll:list];
    serviceHeader = [[[LAServiceHeader alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:serviceHeader];
    serviceList = [[[LAServiceList alloc] initWithOwner:self] autorelease];
    serviceScroll = [self scroll:serviceList];
    inspector = [[[LAInspector alloc] initWithFrame:NSZeroRect] autorelease];
    inspectorScroll = [self scroll:inspector];
    resources = [[[LAStats alloc] initWithFrame:NSZeroRect] autorelease];
    // Resources must accept keyboard focus before the first sample arrives.
    [resources update:nil scale:scale expanded:YES fahrenheit:useFahrenheit];
    resourcesScroll = [self scroll:resources];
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
    status = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [status setEditable:NO]; [status setBezeled:NO]; [status setBordered:NO];
    [[status cell] setWraps:NO];
    [status setDrawsBackground:NO]; [status setFont:LMFont(LMTypeCaptionSize*scale,NO)];
    [self addSubview:status];
    detailPane = [[[LMUtilityPane alloc] initWithOwner:self name:@"Process Details"
        defaultsKey:@"ProcessDetailsPane" open:NO] autorelease];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(appearance:) name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(appearance:) name:GSThemeDidActivateNotification object:nil];
    [window setAutorecalculatesKeyViewLoop:YES];
    [window setContentMinSize:NSMakeSize(ceil(LMLayoutCompactMin*scale),header+target*9+LMSpace10)];
    [self appearance:nil];
    [window recalculateKeyViewLoop];
    [window makeKeyAndOrderFront:nil];
    if (mode==Resources) [window makeFirstResponder:resources];
    else [self focusSearch];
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
        if ([view isKindOfClass:[LMBarButton class]]) {
            LMBarButton *button = (LMBarButton *)view;
            [button setFont:LMFont(LMTypeLabelSize*scale,NO)];
            [button configure:[button command] label:[button title] selected:[button accessibilitySelected] palette:p];
        }
        [view setNeedsDisplay:YES];
    }
    [listScroll setScrollTextScale:scale];
    [serviceScroll setScrollTextScale:scale];
    [inspectorScroll setScrollTextScale:scale];
    [resourcesScroll setScrollTextScale:scale];
    [listScroll setBackgroundColor:LMRawColor(p.canvas)];
    [serviceScroll setBackgroundColor:LMRawColor(p.canvas)];
    [inspectorScroll setBackgroundColor:LMRawColor(p.windowBg)];
    [resourcesScroll setBackgroundColor:LMRawColor(p.canvas)];
    [overview update:sample scale:scale expanded:NO fahrenheit:useFahrenheit];
    [resources update:sample scale:scale expanded:YES fahrenheit:useFahrenheit];
    [inspector update:[list selected] detail:[self isViewingHistory] ? nil : detail scale:scale];
    [list setNeedsDisplay:YES];
    [serviceList setNeedsDisplay:YES];
    [serviceHeader setNeedsDisplay:YES];
    [scrubber setNeedsDisplay:YES];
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
    else if (mode==Services) {
        if (!servicesLoaded) text = @"Loading services…";
        else if (![services count]) text = @"No services found";
        else {
            NSUInteger running = 0;
            for (LAServiceEntry *e in services) if ([e isRunning]) running++;
            text = [NSString stringWithFormat:@"%lu of %lu services   ·   %lu running",
                (unsigned long)[[serviceList lumenAccessibilityItemIDs] count],
                (unsigned long)[services count],(unsigned long)running];
        }
    }
    if (paused) text = [@"Paused   ·   " stringByAppendingString:text];
    if (unavailable) text = @"Processes can’t be read right now. Choose Refresh to try again.";
    else if (message) text = message;
    else if (![inspectorScroll isHidden] && mode!=Resources && mode!=Services && [[list selected] signalRestriction]) text = [[list selected] signalRestriction];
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
    resizingMonitor = YES;
    [self layout];
    resizingMonitor = NO;
    if ([focus isKindOfClass:[NSView class]] && [(NSView *)focus isHiddenOrHasHiddenAncestor] && !review)
        [[self window] makeFirstResponder:mode==Resources ? (NSView *)resources :
            mode==Services ? (NSView *)serviceList :
            [listScroll isHidden] ? (NSView *)inspector : (NSView *)list];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    LAFill(dirty,p.windowBg);
    if (mark && ![mark isHidden]) {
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
- (void)layout {
    LMPalette p = LMPaletteCurrent();
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]), gap = LMSpace2;
    CGFloat inset = LMSpace4, y = header+gap;
    CGFloat unit = ceil(LMSpace10*scale), tab = unit+LMSpace8*scale;
    BOOL compact = w < ModeCount*tab+3*unit+2*inset+(ModeCount+1)*gap;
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
    CGFloat action = unit+LMSpace4;
    [self place:pause x:w-inset-2*action-gap y:y width:action];
    [self place:refresh x:w-inset-action y:y width:action];
    y += target+gap;
    topRuleY = y;
    CGFloat bottom = h-MAX(target,LMTypeCaptionHeight*scale+LMSpace3);
    footerRuleY = bottom;
    BOOL showRec = paused && [recorder count] > 1 && w >= 560*scale;
    [stepBackBtn setHidden:!showRec];
    [scrubber setHidden:!showRec];
    [stepFwdBtn setHidden:!showRec];
    [liveBtn setHidden:!showRec];
    if (showRec) {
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
        CGFloat liveW = MAX(ceil(56*scale), unit);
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
        CGFloat statusW = MAX(100*scale, w - 2*inset - recW - gap);
        [status setFrame:LMLogicalRect([self bounds], NSMakeRect(inset, bottom+gap, statusW, h-bottom-gap), rtl)];
    } else {
        [status setFrame:NSMakeRect(inset,bottom+gap,w-2*inset,h-bottom-gap)];
    }
    BOOL stats = mode==Resources;
    BOOL isServices = mode==Services;
    BOOL procUI = !stats && !isServices;
    [resourcesScroll setHidden:!stats];
    [overview setHidden:mode!=Overview];
    BOOL visible = stats && !paused && model;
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
    [scopeMenu setHidden:stats]; [sortMenu setHidden:!procUI]; [inspect setHidden:!procUI];
    [search setToolTip:isServices ? @"Find services by name, scope, state or description (Ctrl+F)" :
        @"Find processes by name, user, command or PID (Ctrl+F)"];
    [[search cell] setPlaceholderString:isServices ? @"Find services" : @"Find processes"];
    y += gap;
    [self place:search x:inset y:y width:query];
    [self place:clear x:inset+query+gap y:y width:action];
    if (wrap) y += target+gap;
    CGFloat start = wrap ? inset : inset+query+action+2*gap;
    filter = MIN(filter,floor((w-inset-start-action-2*gap)/2));
    [self place:scopeMenu x:start y:y width:filter];
    [self place:sortMenu x:start+filter+gap y:y width:filter];
    [self place:inspect x:w-inset-action y:y width:action];
    if (isServices) {
        NSString *sLabel = filter < 2*unit && serviceScope==ServiceScopeAll ? @"All" : serviceScopes[serviceScope];
        [scopeMenu configure:serviceScopes[serviceScope]
            label:sLabel selected:serviceScope!=ServiceScopeAll palette:p];
    } else {
        NSString *filterLabel = filter < 2*unit ? (scope==LAFilterAll ? @"All" : scope==LAFilterMine ? @"Mine" : @"Active") : scopes[scope];
        [scopeMenu configure:scopes[scope] label:filterLabel selected:scope!=0 palette:p];
    }
    NSString *order = [NSString stringWithFormat:@"%@ %@",columns[sort],ascending ? @"↑" : @"↓"];
    NSString *sortTitle = [@"Sort by " stringByAppendingString:order];
    CGFloat chevronReserve = LMSpace3 * MAX(1, scale) + 2 * LMSpace3;
    BOOL shortSort = filter < 2*unit || sort==LASortByCPUTime || sort==LASortByIO ||
        ceil([LMFont(LMTypeLabelSize*scale, NO) widthOfString:sortTitle]) + chevronReserve > filter;
    [sortMenu configure:sortTitle label:shortSort ? order : sortTitle selected:NO palette:p];
    y += target+gap;
    NSRect area = NSMakeRect(0,y,w,MAX(1,bottom-y));
    [serviceHeader setHidden:!isServices];
    [serviceScroll setHidden:!isServices];
    if (isServices) {
        [serviceHeader setFrame:NSMakeRect(0, y, w, target)];
        NSRect sr = NSMakeRect(0, y+target, w, MAX(1, bottom-y-target));
        if (!NSEqualRects([serviceScroll frame], sr)) [serviceScroll setFrame:sr];
        [serviceList layoutForScale:scale target:target rtl:rtl header:serviceHeader];
    }
    CGFloat min = LMLayoutDetailMin*scale;
    BOOL canDock = [detailPane canDockWithMinimum:min scale:scale];
    if (dock && !canDock) {
        NSResponder *focus = [[self window] firstResponder];
        page = focus == inspector || focus == copyInfo || focus == quit || focus == force;
    }
    dock = canDock;
    BOOL detailVisible = procUI && (dock ? [detailPane isOpen] : page);
    BOOL listVisible = procUI && (dock || !page);
    LMUtilityLayout split = [detailPane layoutIn:area minimum:min expanded:min scale:scale rtl:rtl
        progress:detailVisible active:procUI && (detailVisible || [list selected])];
    pane = detailVisible ? (dock ? split.pane : area) : NSZeroRect;
    [inspect setIcon:(!dock && page && action >= 76*scale) ? LMIconBack : -1];
    [inspect configure:@"Toggle process details (Ctrl+I)" label:!dock && page ? @"Back" : @"Details"
        selected:detailVisible palette:p];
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
        [list layout:titles scale:scale target:target sort:sort ascending:ascending rtl:rtl];
    } else for (int i=0;i<ColumnCount;i++) [titles[i] setHidden:YES];
    [inspectorScroll setHidden:!detailVisible];
    LABarButton *actions[] = {copyInfo,quit,force};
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
    BOOL allowed = ![self isViewingHistory] && [list selected] && ![[list selected] signalRestriction];
    [quit setEnabled:allowed]; [force setEnabled:allowed];
    [clear setEnabled:isServices ? (serviceScope!=ServiceScopeAll || [[search stringValue] length]>0) : (scope || [[search stringValue] length])];
    [self status];
    [self setNeedsDisplay:YES];
}

- (BOOL)isViewingHistory {
    return recorderIndex != NSNotFound && [recorder count] > 1 && recorderIndex + 1 < [recorder count];
}
- (void)selectRecorderIndex:(NSUInteger)idx {
    if (review || ![recorder count]) return;
    NSUInteger last = [recorder count] - 1;
    if (idx > last) idx = last;
    paused = YES;
    manualPending = NO;
    recorderIndex = idx;
    LAProcSampler *snap = [recorder objectAtIndex:idx];
    [snap retain]; [sample release]; sample = snap;
    if ([self isViewingHistory]) {
        [detail release]; detail = nil;
    }
    [overview update:sample scale:scale expanded:NO fahrenheit:useFahrenheit];
    [resources update:sample scale:scale expanded:YES fahrenheit:useFahrenheit];
    [self replaceRows:NO];
    LAProcessEntry *entry = [list selected];
    [inspector update:entry detail:[self isViewingHistory] ? nil : detail scale:scale];
    if (![self isViewingHistory] && entry && ![entry isGroup] && !detail) [self requestDetail];
    [self layout];
    double latestTime = [[recorder lastObject] sampleWallTime];
    double snapTime = [sample sampleWallTime];
    double delta = (latestTime > snapTime) ? (latestTime - snapTime) : (double)(last - idx) * interval;
    NSString *pos = [self isViewingHistory]
        ? [NSString stringWithFormat:@"History %lu of %lu (-%.0fs)",(unsigned long)(idx+1),(unsigned long)[recorder count],delta]
        : [NSString stringWithFormat:@"Latest sample %lu of %lu",(unsigned long)(idx+1),(unsigned long)[recorder count]];
    LMAnnounce(self, pos);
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
    restartSeries = YES;
    recorderIndex = NSNotFound;
    [recorder removeAllObjects];
    [self layout];
    [self refresh:nil];
    LMAnnounce(self, @"Resumed live monitoring");
}
- (void)rebuildServices:(BOOL)reset {
    NSString *q = [[search stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *filtered = [NSMutableArray array];
    for (LAServiceEntry *e in services) {
        if (serviceScope == ServiceScopeRunning && ![e isRunning]) continue;
        if (serviceScope == ServiceScopeUser && ![[e scope] isEqualToString:@"User"]) continue;
        if (serviceScope == ServiceScopeFailed && ![e isFailed]) continue;
        if ([q length]) {
            BOOL hit = ([[e unit] rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) ||
                ([[e scope] rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) ||
                ([[e stateSummary] rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) ||
                ([[e descriptionText] rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound);
            if (!hit) continue;
        }
        [filtered addObject:e];
    }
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
- (void)replaceRows:(BOOL)reset {
    NSString *query = [search stringValue];
    NSArray *rows = [sample filteredProcessesWithScope:scope query:query sortBy:sort ascending:ascending displayMode:displayMode];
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
    [inspector update:entry detail:[self isViewingHistory] ? nil : detail scale:scale];
    [self layout];
    if (!detail && entry && ![entry isGroup] && ![self isViewingHistory]) [self requestDetail];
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
    if (message && !problem) { [message release]; message = nil; }
    mode = [sender tag];
    [model release]; model = nil;
    if (mode==Resources) [self requestModel:nil];
    if (sender != tabs[mode] && ![tabs[mode] isHidden]) [tabs[mode] acknowledgePress];
    animatingMark = YES;
    [self layout];
    if (mode==Services) {
        [self requestServices];
        [self focusSearch];
        return;
    }
    if (![inspectorScroll isHidden]) [self requestDetail];
    if (mode==Resources) [[self window] makeFirstResponder:resources];
    else if ([listScroll isHidden]) [[self window] makeFirstResponder:inspector];
    else [self focusSearch];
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
    if (dock) [detailPane setOpen:YES];
    else page = YES;
    [self layout];
    [[self window] makeFirstResponder:inspector];
    [self requestDetail];
}
- (BOOL)cancelPaneDrag { return [detailPane cancelDrag]; }
- (void)utilityPaneResized:(BOOL)finished {
    [self layout];
    if (!finished || review || mode==Resources || mode==Services) return;
    if (![inspectorScroll isHidden] && !detail) [self requestDetail];
    NSResponder *focus = [[self window] firstResponder];
    if (focus == [self window] || ([focus isKindOfClass:[NSView class]] && [(NSView *)focus isHiddenOrHasHiddenAncestor]))
        [[self window] makeFirstResponder:[listScroll isHidden] ? (NSView *)inspector : list];
}
- (void)resetDetail:(id)sender { [detailPane reset]; }
- (void)toggleUtilityPane:(id)sender { [self toggleDetail:sender]; }
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    if (dock || review || popup || mode==Resources || mode==Services || ![list selected]) return nil;
    if (direction<0 && page) return @"Processes";
    if (direction>0 && !page && [forwardProcessKey isEqual:[[list selected] identity]])
        return @"Process Details";
    return nil;
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if ([self lumenNavigationTitle:direction at:point]) [self toggleDetail:inspect];
}
- (BOOL)lumenAllowsNavigationSwipeAt:(NSPoint)point {
    return [scrubber isHidden] ||
        !NSPointInRect([scrubber convertPoint:point fromView:nil], [scrubber bounds]);
}
- (void)toggleDetail:(id)sender {
    if (review || mode==Resources || mode==Services) return;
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
- (void)toggleTree:(id)sender {
    if (review || mode==Services) return;
    displayMode = displayMode == LAProcessListTree ? LAProcessListFlat : LAProcessListTree;
    [list setDisplayMode:displayMode];
    [self rebuild:NO];
    LMAnnounce(self, displayMode == LAProcessListTree ? @"Process tree enabled" : @"Process tree disabled");
}
- (void)toggleGroup:(id)sender {
    if (review || mode==Services) return;
    displayMode = displayMode == LAProcessListGrouped ? LAProcessListFlat : LAProcessListGrouped;
    [list setDisplayMode:displayMode];
    [self rebuild:NO];
    LMAnnounce(self, displayMode == LAProcessListGrouped ? @"Grouped by application" : @"Ungrouped process list");
}
- (void)toggleSuspend:(id)sender {
    if (review || mode==Resources || mode==Services || [self isViewingHistory]) return;
    LAProcessEntry *entry = [list selected];
    if (!entry) return;
    BOOL resume = [entry stateChar] == 'T';
    NSString *error = nil;
    LAProcessReview *op = [[LAProcessReview alloc] initWithEntry:entry signal:resume ? SIGCONT : SIGSTOP error:&error];
    if (!op) { [self feedback:error error:YES]; return; }
    NSString *failure = [op sendOnce];
    [op release];
    if (failure) { [self feedback:failure error:YES]; return; }
    NSString *msg = resume
        ? [NSString stringWithFormat:@"%@ is running again.", [entry name]]
        : [NSString stringWithFormat:@"%@ is suspended and won’t respond. Choose Resume Process to let it continue.", [entry name]];
    [self feedback:msg error:NO];
    if (!paused) [self refresh:nil];
}
- (void)setNice:(id)sender {
    if (review || mode==Resources || mode==Services || [self isViewingHistory]) return;
    LAProcessEntry *entry = [list selected];
    if (!entry) return;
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
- (void)copyReport:(id)sender {
    if (review || !sample) return;
    NSString *report = [sample exportTextReportFahrenheit:useFahrenheit];
    if (![report length]) { [self feedback:@"There is nothing to copy yet." error:YES]; return; }
    if (LMCopyPlainText(report, self, [self visibleRect]))
        [self feedback:@"Copied system report to clipboard." error:NO];
    else
        [self feedback:@"Copy failed. Try Copy System Report again." error:YES];
}
- (void)exportSnapshot:(id)sender {
    if (review || !sample) return;
    NSString *json = [sample exportJSONReport];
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
    [overview update:sample scale:scale expanded:NO fahrenheit:useFahrenheit];
    [resources update:sample scale:scale expanded:YES fahrenheit:useFahrenheit];
    [self layout];
    LMAnnounce(self, useFahrenheit ? @"Temperatures in Fahrenheit" : @"Temperatures in Celsius");
}
- (void)selectParent:(id)sender {
    if (review || mode==Resources || mode==Services) return;
    LAProcessEntry *entry = [list selected];
    if (!entry || [entry isGroup]) return;
    int ppid = [entry ppid];
    if (ppid <= 0) {
        [self feedback:@"Parent process is not running." error:NO];
        return;
    }
    BOOL found = [list selectPID:ppid];
    if (!found && (scope != LAFilterAll || [[search stringValue] length])) {
        BOOL exists = NO;
        for (LAProcessEntry *candidate in [sample processes]) {
            if ([candidate pid] == ppid) { exists = YES; break; }
        }
        if (exists) {
            [search setStringValue:@""];
            scope = LAFilterAll;
            [self replaceRows:YES];
            found = [list selectPID:ppid];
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
    if (mode==Resources) [self mode:tabs[Processes]];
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
    if (mode==Resources) [self mode:tabs[Overview]];
    else if (mode==Services) {
        if (serviceScope!=ServiceScopeAll || [[search stringValue] length]) [self clear:nil];
        else [self mode:tabs[Overview]];
    }
    else if (![inspectorScroll isHidden]) [self toggleDetail:nil];
    else [self clear:nil];
}
- (void)copyInfo:(id)sender {
    LAProcessEntry *entry = [list selected];
    if (review || !entry || mode==Resources || mode==Services) return;
    if (sender != copyInfo && ![copyInfo isHidden]) [copyInfo acknowledgePress];
    NSMutableString *text = [entry isGroup]
        ? [NSMutableString stringWithFormat:@"%@ (%lu processes, Lead PID %d, User %@, CPU %@, RSS %@, Threads %ld)",
            [entry name],(unsigned long)[entry groupMemberCount],[entry pid],[entry user],
            LAPercent([entry cpuPercent]),LABytes([entry rssBytes]),(long)[entry threads]]
        : [NSMutableString stringWithFormat:@"%@ (PID %d, PPID %d, User %@, State %@, CPU %@, RSS %@, Threads %ld)",
            [entry name],[entry pid],[entry ppid],[entry user],[entry stateLabel],LAPercent([entry cpuPercent]),
            LABytes([entry rssBytes]),(long)[entry threads]];
    if ([entry hasIORate] && [entry ioTotalBytesPerSec] > 0)
        [text appendFormat:@" · Disk I/O %@",LARate([entry ioTotalBytesPerSec])];
    if ([entry hasPower] && [entry powerScore] >= 0.05)
        [text appendFormat:@" · Power %@",[entry formattedPowerDetail]];
    [text appendFormat:@" · %@",[entry commandLine]];
    NSView *source = [copyInfo isHidden] ? (NSView *)list : (NSView *)copyInfo;
    if (!LMCopyPlainText(text,source,[source visibleRect])) [self feedback:@"Copy failed. Try Copy Info again." error:YES];
}
- (void)signal:(id)sender {
    [self requestSignal:[sender tag]];
}
- (void)requestSignal:(int)number {
    if (review || mode==Resources || mode==Services || [self isViewingHistory]) return;
    LABarButton *btn = (number == SIGKILL) ? force : quit;
    if (btn && ![btn isHidden] && [btn isEnabled]) [btn acknowledgePress];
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
    NSString *started = LMFormatDateTime(start,nil,LMDateFigures|LMDateSeconds);
    NSString *body = [entry holdsSession] ?
        @"Your desktop runs in this process. It will close every app and sign you out, and unsaved work will be lost." :
        hard ? @"It stops at once, and unsaved work will be lost." :
        @"Unsaved work may be lost. If it doesn’t quit, use Force Quit.";
    receipt = [[NSString alloc] initWithFormat:hard ? @"%@ was forced to quit." : @"%@ was asked to quit.",
        [entry name]];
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
    [timer invalidate]; timer = nil;
}
- (void)interval:(id)sender {
    if (review) return;
    if (sender && [sender tag] != round(interval*1000)) {
        interval = [sender tag]/1000.;
        restartSeries = YES;
        recorderIndex = NSNotFound;
        [recorder removeAllObjects];
        if (!paused) [self refresh:nil];
    }
    [timer invalidate];
    timer = [NSTimer scheduledTimerWithTimeInterval:interval target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [self status];
}
- (void)pause:(id)sender {
    if (review) return;
    if (message && !problem) { [message release]; message = nil; }
    if (sender != pause && ![pause isHidden]) [pause acknowledgePress];
    paused = !paused;
    [model release]; model = nil;
    manualPending = NO;
    if (!paused) {
        restartSeries = YES;
        recorderIndex = NSNotFound;
        [recorder removeAllObjects];
    } else if ([recorder count]) {
        recorderIndex = [recorder count] - 1;
    }
    [self layout];
    if (!paused) [self refresh:nil];
}
- (void)tick:(id)sender {
    if (paused) return;
    // Reading every process is work, and nobody sees it in a minimized window.
    // Read often enough for the charts to have the time in between.
    unseen = [[self window] isMiniaturized] ? unseen+interval : 0;
    if (unseen && unseen < 10) return;
    unseen = 0;
    [self refresh:nil];
    sinceServices += interval;
    if (mode==Services && sinceServices >= 5) {
        sinceServices = 0;
        [self requestServices];
    }
}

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
    LAProcessEntry *entry = [list selected];
    if ([inspectorScroll isHidden] || !sample || !entry || [entry isGroup] || [self isViewingHistory]) return;
    NSArray *request = [NSArray arrayWithObjects:sample,entry,nil];
    [worker addOperation:[[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(readDetail:)
        object:request] autorelease]];
}
- (void)publishDetail:(NSArray *)result {
    if (closed || review || popup || [self isViewingHistory] || ![detailKey isEqual:[result objectAtIndex:0]]) return;
    [detail release]; detail = [[result objectAtIndex:1] retain];
    [inspector update:[list selected] detail:detail scale:scale];
    [self fit:inspectorScroll frame:[inspectorScroll frame]];
}
- (void)readServices:(NSArray *)procs {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSArray *result = [LASystemTelemetry sampleServicesWithProcesses:procs];
    [self performSelectorOnMainThread:@selector(publishServices:) withObject:result ?: [NSArray array] waitUntilDone:NO];
    [pool drain];
}
- (void)requestServices {
    if (closed || loadingServices) return;
    loadingServices = YES;
    NSArray *procs = [sample processes] ?: [NSArray array];
    [worker addOperation:[[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(readServices:)
        object:procs] autorelease]];
}
- (void)publishServices:(NSArray *)result {
    loadingServices = NO;
    if (closed) return;
    servicesLoaded = YES;
    [result retain]; [services release]; services = result;
    [self rebuildServices:NO];
    [self status];
}
// The process sampler queue keeps local IPC away from the UI thread. There is
// no model history in the recorder or reports, and no connection on other tabs.
static NSDictionary *modelRequest(NSString *instance) {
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
        NSArray *argv = instance ? [NSArray arrayWithObjects:@"_model_unload",instance,nil] :
            [NSArray arrayWithObject:@"_model_status"];
        NSData *payload = [NSJSONSerialization dataWithJSONObject:
            [NSDictionary dictionaryWithObject:argv forKey:@"argv"] options:0 error:NULL];
        struct pollfd pollfd = { .fd = fd, .events = POLLIN };
        if (send(fd,[payload bytes],[payload length],MSG_NOSIGNAL) == (ssize_t)[payload length] &&
            poll(&pollfd,1,instance ? 4000 : 200)>0) {
            char buf[2048];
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
    NSDictionary *info = modelRequest(instance);
    [self performSelectorOnMainThread:instance ? @selector(didUnload:) : @selector(publishModel:)
        withObject:info waitUntilDone:NO];
    [pool drain];
}
- (void)requestModel:(NSString *)instance {
    if (closed || paused || unloading || !getenv("LUMEN_MONITOR_SOCKET")) return;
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
    if (closed || paused || mode!=Resources || unloading || review || popup) return;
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
        [[self window] makeFirstResponder:resources];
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
    if (mode==Resources) {
        if ([[self window] firstResponder]==unload) [[self window] makeFirstResponder:resources];
        [self feedback:success ? @"Model unloaded." : @"Could not confirm unloading. Check the current model." error:!success];
        [self requestModel:nil];
    }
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
        if (sender != refresh && ![refresh isHidden]) [refresh acknowledgePress];
        manualPending = YES;
        [self feedback:nil error:NO];
        if (mode==Services) [self requestServices];
    }
    if (mode==Resources) [self requestModel:nil];
    if (sampling) return;
    sampling = YES;
    // Start with a clean CPU baseline. Keep the old snapshot visible until
    // a new one arrives so selection and the viewport remain anchored.
    LAProcSampler *previous = restartSeries ? nil : ([recorder count] ? [recorder lastObject] : sample);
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
    if (restartSeries || [next sampleCount] == 1) [recorder removeAllObjects];
    restartSeries = NO;
    [recorder addObject:next];
    if ([recorder count] > LA_HISTORY_MAX) [recorder removeObjectAtIndex:0];
    recorderIndex = paused ? [recorder count] - 1 : NSNotFound;
    [sample release]; sample = [next retain];
    [resources update:sample scale:scale expanded:YES fahrenheit:useFahrenheit];
    [overview update:sample scale:scale expanded:NO fahrenheit:useFahrenheit];
    // Reconcile using the current query, never the one from dispatch time.
    // Avoid moving and refocusing controls on every sample.
    [self replaceRows:NO];
    LAProcessEntry *entry = [list selected];
    if ([next sampleCount]==1 || ![[entry identity] isEqual:detailKey] || paused) {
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
static NSDictionary *bridgeError(NSString *text) {
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO],@"ok",text,@"error",nil];
}
- (NSDictionary *)bridgeContext {
    // The search field filters units in Services, so it says nothing about processes there.
    NSArray *rows = [sample filteredProcessesWithScope:scope query:mode==Services ? @"" : [search stringValue]
        sortBy:LASortByCPU ascending:NO displayMode:LAProcessListFlat];
    NSMutableArray *top = [NSMutableArray array];
    for (LAProcessEntry *entry in rows) {
        if ([top count] == 10) break;
        NSMutableDictionary *item = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithInt:[entry pid]],@"pid",[entry name] ?: @"",@"name",
            [NSNumber numberWithDouble:round([entry cpuPercent]*10)/10],@"cpu_percent",
            [NSNumber numberWithUnsignedLongLong:[entry rssBytes]],@"rss_bytes",nil];
        if ([entry hasPower]) {
            [item setObject:[NSNumber numberWithDouble:round([entry powerScore]*10)/10] forKey:@"power_score"];
            if (isfinite([entry powerWatts])) {
                [item setObject:[NSNumber numberWithDouble:round([entry powerWatts]*100)/100] forKey:@"power_watts"];
            }
        }
        [top addObject:item];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES],@"ok",@"LumenActivity",@"app",
        [modes[mode] lowercaseString],@"active_tab",
        [NSNumber numberWithBool:paused],@"paused",
        [NSNumber numberWithBool:[self isViewingHistory]],@"viewing_history",
        [search stringValue] ?: @"",@"search_filter",
        [NSNumber numberWithUnsignedInteger:[sample totalProcesses]],@"process_count",
        [NSNumber numberWithDouble:round([sample cpuTotalPercent]*10)/10],@"cpu_percent",
        [NSNumber numberWithUnsignedLongLong:[sample memUsedBytes]],@"memory_used_bytes",
        top,@"top_processes",nil];
}
- (NSDictionary *)bridgePerform:(NSString *)op arguments:(NSDictionary *)args {
    BOOL filter = [op isEqual:@"set_filter"];
    if (!filter && ![op isEqual:@"set_tab"]) return bridgeError(@"Activity Monitor does not support this operation.");
    if ([self hasActiveOverlay]) return bridgeError(@"Activity Monitor is waiting for a decision.");
    id value = [args objectForKey:filter ? @"query" : @"tab"];
    if (![value isKindOfClass:[NSString class]] || [value length] > 255)
        return bridgeError(filter ? @"Give a query of at most 255 characters." : @"Give the name of a tab.");
    int next = filter ? (mode==Overview ? Overview : Processes) : 0;
    if (!filter) {
        while (next<ModeCount && [modes[next] caseInsensitiveCompare:value] != NSOrderedSame) next++;
        if (next==ModeCount) return bridgeError(@"Choose overview, processes, resources or services.");
    }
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
