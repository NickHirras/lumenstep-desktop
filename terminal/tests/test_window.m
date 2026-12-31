// SPDX-License-Identifier: GPL-2.0-or-later
// AppKit UI tests for LTWindowController, LTBar expressive controls,
// LMDisclosure Find bar, split-pane spring focus, and LTManager under Xvfb.
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#import "../LTWindow.h"
#import "../LTFontSettings.h"
#import "../LTManager.h"
#import "../LTSessionStore.h"
#import "../LTWorkspace.h"
#import "../../kit/LumenForm.h"
#import "../../kit/LumenScroll.h"
#import "../../kit/LumenBar.h"
#import "../../kit/LumenTabStrip.h"
#import "../../kit/LumenLifetime.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static int gPassed = 0;
static int gFailed = 0;

#define LT_ASSERT(cond, msg, ...) do { \
    if (cond) { \
        gPassed++; \
    } else { \
        gFailed++; \
        fprintf(stderr, "FAIL [%s:%d]: " msg "\n", __FILE__, __LINE__, ##__VA_ARGS__); \
    } \
} while (0)

@interface NSButton (LTAccessible)
- (NSString *)accessibilityLabel;
- (BOOL)accessibilitySelected;
- (BOOL)accessibilityPerformPress;
@end

@interface NSObject (LTExpressiveTestProbes)
- (int)currentStatusKind;
- (NSView *)surface;
- (unsigned)resolvedIconHex;
- (CGFloat)currentIconScale;
- (LMTabScrollView *)tabScrollView;
- (LMTabOverflowButton *)allTabsButton;
- (NSMenu *)buildAllTabsMenu;
- (NSMenu *)buildMoreMenu;
- (LMBarMark *)selectionMark;
- (void)previewDropAtIndex:(NSInteger)slot;
- (void)setFilter:(NSString *)query;
- (NSArray *)visibleTabs;
- (BOOL)ltIsAnimating;
- (NSRect)ltPresentedRect;
- (NSRect)ltDestinationRect;
- (double)focusBiasValue;
- (BOOL)isDividerAnimating;
- (void)end:(id)sender;
@end

@interface LTQuitGuardDelegate : NSObject {
@public
    id controller;
    NSInteger didConfirmQuitCount;
    BOOL didConfirmQuitValue;
}
- (NSArray *)allTerminalViews;
- (void)terminalWindowDidConfirmQuit:(BOOL)shouldQuit;
@end

@implementation LTQuitGuardDelegate
- (NSArray *)allTerminalViews {
    return controller ? [controller allTerminalViews] : [NSArray array];
}
- (void)terminalWindowDidConfirmQuit:(BOOL)shouldQuit {
    didConfirmQuitCount++;
    didConfirmQuitValue = shouldQuit;
}
@end

@interface LTParkTestDelegate : NSObject {
@public
    NSMutableArray *windows;
    LTWorkspace *workspace;
}
@end

@implementation LTParkTestDelegate
- (id)init {
    if ((self = [super init])) {
        windows = [[NSMutableArray alloc] init];
        workspace = [[LTWorkspace alloc] initWithDelegate:self];
    }
    return self;
}
- (void)dealloc {
    [workspace release];
    [windows release];
    [super dealloc];
}
- (NSArray *)windowLayouts {
    NSMutableArray *layouts = [NSMutableArray array];
    for (LTWindowController *c in windows)
        if ([[c tabs] count]) [layouts addObject:[c workspaceLayout]];
    return layouts;
}
- (NSArray *)allTerminalViews {
    NSMutableArray *views = [NSMutableArray array];
    for (LTWindowController *c in windows) [views addObjectsFromArray:[c allTerminalViews]];
    return views;
}
- (void)detachAllSessions {
    for (LTTerminalView *v in [self allTerminalViews]) [v detachShell];
}
- (void)parkAllWindows {
    NSArray *layouts = [self windowLayouts];
    if ([layouts count]) [workspace park:layouts];
}
- (void)terminalWindowWillPark:(LTWindowController *)c {
    if ([windows count] == 1 && [windows firstObject] == c && [[c tabs] count])
        [workspace park:[NSArray arrayWithObject:[c workspaceLayout]]];
}
- (void)terminalWindowWillClose:(LTWindowController *)c {
    [[c retain] autorelease];
    [windows removeObject:c];
    [workspace checkpoint:[self windowLayouts]];
}
@end

static void pumpLoopMs(int ms) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:(ms / 1000.0)];
    while ([until timeIntervalSinceNow] > 0) {
        NSAutoreleasePool *p = [[NSAutoreleasePool alloc] init];
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.010]];
        [p release];
    }
}

static BOOL waitForSessionState(NSString *sid, BOOL attached) {
    if (![sid length]) return NO;
    for (int attempt = 0; attempt < 40; attempt++) {
        NSArray *rows = [LTSessionStore sessionsForHost:nil error:NULL];
        for (NSDictionary *row in rows) {
            if ([[row objectForKey:@"id"] isEqualToString:sid] &&
                [[row objectForKey:@"attached"] boolValue] == attached) {
                return YES;
            }
        }
        pumpLoopMs(30);
    }
    return NO;
}

static LMBarButton *buttonForTab(NSView *strip, LTTerminalTab *item) {
    NSView *container = [strip respondsToSelector:@selector(tabScrollView)]
        ? [[(id)strip tabScrollView] documentView]
        : strip;
    for (NSView *button in [container subviews])
        if ([[button className] isEqual:@"LTTabButton"] && [button valueForKey:@"item"] == item)
            return (LMBarButton *)button;
    return nil;
}

static LMBarButton *toolForCommand(NSView *strip, NSView *surface, NSString *cmd) {
    for (NSView *host in [NSArray arrayWithObjects:strip, surface, nil]) {
        if (!host) continue;
        for (NSView *sub in [host subviews]) {
            if ([sub isKindOfClass:[LMBarButton class]] &&
                [[(LMBarButton *)sub command] isEqualToString:cmd]) {
                return (LMBarButton *)sub;
            }
        }
    }
    return nil;
}

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    char runtimeDir[] = "/tmp/lt-window-runtime-XXXXXX";
    if (mkdtemp(runtimeDir)) {
        setenv("XDG_RUNTIME_DIR", runtimeDir, 1);
    }
    unsetenv("LUMEN_REDUCED_MOTION");
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LTKeepOnClose"];

    [NSApplication sharedApplication];

    LTWindowController *ctrl = [[LTWindowController alloc] initWithDelegate:nil];
    LTWindow *win = [ctrl window];
    [ctrl showWindow];
    [ctrl layoutViews];

    NSView *surface = [win contentView];
    if ([surface respondsToSelector:@selector(surface)]) {
        surface = [(id)surface surface];
    }
    NSView *tabStrip = nil;
    for (NSView *sub in [surface subviews]) {
        if ([[sub className] isEqualToString:@"LTTabStripView"]) {
            tabStrip = sub;
            break;
        }
    }
    if (!tabStrip) {
        for (NSView *sub in [surface subviews]) {
            for (NSView *child in [sub subviews]) {
                if ([[child className] isEqualToString:@"LTTabStripView"]) {
                    tabStrip = child;
                    break;
                }
            }
            if (tabStrip) break;
        }
    }
    LT_ASSERT(tabStrip != nil, "Expected LTTabStripView subview in terminal window");
    if (!tabStrip) {
        [ctrl release];
        [pool release];
        return 1;
    }

    LTTerminalTab *tab0 = [ctrl activeTab];
    [tab0 setElevated:NO];
    [tab0 setExited:NO];
    [ctrl layoutViews];
    LMBarButton *button = buttonForTab(tabStrip, tab0);
    LT_ASSERT([button accessibilitySelected] && [[button accessibilityLabel] containsString:@"running"],
        "Initial tab announces running state and selection");
    [tab0 setElevated:YES];
    [ctrl layoutViews];
    [button display];
    LT_ASSERT([[button accessibilityLabel] containsString:@"Elevated"], "Elevated state is named");

    // In a container the tab has its name after the number. Elevated keeps the mark, and both are said.
    NSString *plainTitle = [tab0 title];
    [tab0 setTitle:@"bash — ~/work"];
    [tab0 setContainerName:@"web"];
    [ctrl layoutViews];
    [button display];
    LT_ASSERT([[tab0 displayTitle] hasSuffix:@"  Elevated · web · bash — ~/work"], "Elevated comes before the container");
    LT_ASSERT([[button accessibilityLabel] containsString:@", elevated, in container web, tab 1 of 1"], "Both are said");
    LT_ASSERT([(id)button currentStatusKind] == 1, "Elevated keeps the mark");
    [tab0 setElevated:NO];
    [ctrl layoutViews];
    [button display];
    LT_ASSERT([[tab0 displayTitle] hasSuffix:@"  web · bash — ~/work"], "The container is named after the number");
    LT_ASSERT([[button accessibilityLabel] containsString:@", in container web, tab 1 of 1"], "The container is said");
    LT_ASSERT([(id)button currentStatusKind] == 3, "A container has a mark of its own");
    [tab0 setTitle:@"web"];
    LT_ASSERT([[tab0 displayTitle] hasSuffix:@"  web"] && ![[tab0 displayTitle] containsString:@"·"],
        "A tab called like its container says it once");
    [tab0 setContainerName:nil];
    [tab0 setTitle:plainTitle];
    [tab0 setElevated:YES];
    [tab0 setExited:YES];
    [ctrl layoutViews];
    [button display];
    LT_ASSERT([[button accessibilityLabel] containsString:@"Exited"], "Exit supersedes elevated state");
    [tab0 setExited:NO];
    [tab0 setElevated:NO];

    // Remote SSH context uses LTTabStatusRemote (4), deduplicates matching titles, updates windowTitle,
    // yields the mark to Elevated while naming both, and works with Search Tabs filtering.
    [tab0 setTitle:@"/home/nick/work"];
    [tab0 setRemoteName:@"z16"];
    [ctrl layoutViews];
    [button display];
    LT_ASSERT([(id)button currentStatusKind] == 4, "Remote host uses status kind 4 (globe)");
    LT_ASSERT([[tab0 displayTitle] hasSuffix:@"  z16 · /home/nick/work"], "Remote displayTitle prefixes host");
    LT_ASSERT([[tab0 windowTitle] isEqualToString:@"z16 · /home/nick/work"], "Remote windowTitle prefixes host");
    LT_ASSERT([[button accessibilityLabel] containsString:@", on z16, tab 1 of 1"], "Remote accessible label says on host");
    [tab0 setTitle:@"z16"];
    [ctrl layoutViews];
    LT_ASSERT([[tab0 displayTitle] hasSuffix:@"  z16"] && ![[tab0 displayTitle] containsString:@"·"],
              "Remote tab called like its host says it once");
    LT_ASSERT([[tab0 windowTitle] isEqualToString:@"z16"], "Deduplicated remote windowTitle");
    [tab0 setTitle:@"Finished · z16"];
    LT_ASSERT([[tab0 displayTitle] hasSuffix:@"  Finished · z16"] &&
              [[tab0 windowTitle] isEqualToString:@"Finished · z16"],
              "Finished remote tab does not repeat host");
    [tab0 setTitle:@"/etc"];
    [tab0 setRemoteName:@"root@z16"];
    [tab0 setElevated:YES];
    [ctrl layoutViews];
    [button display];
    LT_ASSERT([(id)button currentStatusKind] == 1, "Elevated supersedes remote globe mark");
    LT_ASSERT([[tab0 displayTitle] hasSuffix:@"  Elevated · root@z16 · /etc"],
              "Elevated comes before remote user@host");
    LT_ASSERT([[button accessibilityLabel] containsString:@", elevated, on root@z16, tab 1 of 1"],
              "Accessible label names both elevated and remote user@host");
    [(id)tabStrip setFilter:@"z16"];
    LT_ASSERT([[(id)tabStrip visibleTabs] count] == 1, "Search Tabs filter matches remote host");
    [(id)tabStrip setFilter:@"no-such-host"];
    LT_ASSERT([[(id)tabStrip visibleTabs] count] == 0, "Search Tabs filter hides non-matching remote host");
    [(id)tabStrip setFilter:nil];
    LT_ASSERT([[(id)tabStrip visibleTabs] count] == 1, "Clearing Search Tabs filter restores tab");
    [tab0 setElevated:NO];
    [tab0 setRemoteName:nil];
    [tab0 setTitle:plainTitle];
    [ctrl layoutViews];

    // Expressive LTTool icon tinting & 6% press compression + live theme switch
    LMBarButton *findTool = toolForCommand(tabStrip, surface, @"Find in Pane");
    LMBarButton *splitTool = toolForCommand(tabStrip, surface, @"Split Right");
    LMBarButton *addTool = toolForCommand(tabStrip, surface, @"New Tab");
    LMBarButton *zoomTool = toolForCommand(tabStrip, surface, @"Reset Zoom");
    LMBarButton *moreTool = toolForCommand(tabStrip, surface, @"More Actions");
    LT_ASSERT(findTool != nil && splitTool != nil && addTool != nil && zoomTool != nil && moreTool != nil,
              "Expected Find, Split Right, New Tab, Reset Zoom, and More Actions tools");
    LT_ASSERT([addTool isTonal], "New Tab button uses tonal resting chip");
    LMTabScrollView *initialScroll = [(id)tabStrip tabScrollView];
    CGFloat actionGap = NSMinX([addTool frame]) - NSMaxX([initialScroll frame]);
    LT_ASSERT(fabs(actionGap - LMSpace3) <= 1.0,
              "Non-overflowing tab strip separates tabs from New Tab by LMSpace3 (got %.1f)", (double)actionGap);
    BOOL foundLMClose = NO;
    for (NSView *sub in [[initialScroll documentView] subviews]) {
        if ([sub isKindOfClass:[LMTabCloseButton class]]) {
            foundLMClose = YES;
            break;
        }
    }
    LT_ASSERT(foundLMClose, "Tab close button uses shared LMTabCloseButton");
    LT_ASSERT(![splitTool isHidden] && ![findTool isHidden],
              "Split Right and Find are visible at 980px");
    [win setContentSize:NSMakeSize(440, 440)];
    [ctrl layoutViews];
    LT_ASSERT([splitTool isHidden] && ![findTool isHidden],
              "Split Right collapses below 520px while Find stays visible at 440px");
    [win setContentSize:NSMakeSize(360, 440)];
    [ctrl layoutViews];
    LT_ASSERT([splitTool isHidden] && [findTool isHidden],
              "Find collapses below 400px");
    [win setContentSize:NSMakeSize(980, 660)];
    [ctrl layoutViews];
    LT_ASSERT(![splitTool isHidden] && ![findTool isHidden],
              "Split Right and Find return at 980px");
    LT_ASSERT([zoomTool isHidden], "Reset Zoom pill is hidden at default 100%% zoom");
    [ctrl zoomIn:nil];
    LT_ASSERT(![zoomTool isHidden] && [[zoomTool title] containsString:@"%"],
              "Reset Zoom pill appears when zoomed");
    [zoomTool accessibilityPerformPress];
    LT_ASSERT([zoomTool isHidden] && fabs([ctrl fontSize] - LTBaseSize()) < 0.01,
              "Pressing Reset Zoom restores base font size and hides pill");
    LTTerminalView *zoomPane = [ctrl activeTerminalView];
    [zoomPane lumenSetZoom:1 at:NSZeroPoint phase:LMZoomBegin];
    [zoomPane lumenSetZoom:1.5 at:NSZeroPoint phase:LMZoomChange];
    LT_ASSERT(fabs([ctrl fontSize] - MIN(28.0, LTBaseSize() * 1.5)) < 0.01,
              "A pane gesture changes the window font size");
    [zoomPane lumenSetZoom:1.5 at:NSZeroPoint phase:LMZoomCancel];
    LT_ASSERT(fabs([ctrl fontSize] - LTBaseSize()) < 0.01,
              "Cancelling a pane gesture restores its starting size");
    [zoomPane lumenSetZoom:100 at:NSZeroPoint phase:LMZoomStep];
    LT_ASSERT(fabs([ctrl fontSize] - 28.0) < 0.01, "Gesture zoom respects the font limit");
    [ctrl zoomReset:nil];
    NSMenu *moreMenu = [(id)tabStrip buildMoreMenu];
    LT_ASSERT([moreMenu indexOfItemWithTitle:@"Split Right"] >= 0 &&
              [moreMenu indexOfItemWithTitle:@"Split Below"] >= 0 &&
              [moreMenu indexOfItemWithTitle:@"Search Tabs…"] >= 0,
              "More Actions menu exposes split and tab search commands");
    LMPalette lightPal = LMPaletteCurrent();
    LT_ASSERT([(id)findTool resolvedIconHex] == lightPal.ink,
              "Unselected LTTool uses palette.ink");
    [addTool setEnabled:NO];
    LT_ASSERT([(id)addTool resolvedIconHex] == lightPal.disabledText,
              "Disabled LTTool uses palette.disabledText");
    [addTool setEnabled:YES];

    // Activate tool press feedback and verify 6% compression around center
    [ctrl showFindBar:nil];
    LT_ASSERT([(id)findTool resolvedIconHex] == lightPal.accentText,
              "Selected (marked) LTTool uses palette.accentText");
    [ctrl hideFindBar:nil];
    pumpLoopMs(320);

    // Trigger accessible press on Find tool: verifies LMControlActivate 6% compression
    [findTool accessibilityPerformPress];
    CGFloat compressedScale = [(id)findTool currentIconScale];
    LT_ASSERT(compressedScale < 0.99 && compressedScale >= 1.0 - LMSpringCompression - 0.01,
              "Pressed LTTool compresses icon by ~6%% (got %.4f)", (double)compressedScale);
    pumpLoopMs(320);
    [findTool display];
    LT_ASSERT(fabs([(id)findTool currentIconScale] - 1.0) < 0.005,
              "Released LTTool settles icon scale back to 1.0");
    [ctrl hideFindBar:nil];
    pumpLoopMs(320);

    // Live Light <-> Dark theme notification updates LTTool resolved icon color
    NSString *appFile = [[NSString stringWithUTF8String:runtimeDir]
        stringByAppendingPathComponent:@"lumen-appearance"];
    [@"dark 4263eb 0\n" writeToFile:appFile atomically:YES encoding:NSASCIIStringEncoding error:NULL];
    [[NSNotificationCenter defaultCenter] postNotificationName:GSThemeDidActivateNotification object:nil];
    LMPalette darkPal = LMPaletteCurrent();
    LT_ASSERT(darkPal.dark && [(id)findTool resolvedIconHex] == darkPal.ink,
              "GSThemeDidActivateNotification updates LTTool to dark palette.ink");
    [@"light 4263eb 0\n" writeToFile:appFile atomically:YES encoding:NSASCIIStringEncoding error:NULL];
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAppearanceDidChangeNotification object:nil];
    LMAppearanceRefresh();
    LT_ASSERT(!LMPaletteCurrent().dark && [(id)findTool resolvedIconHex] == lightPal.ink,
              "LMAppearanceDidChangeNotification restores LTTool to light palette.ink");

    [ctrl newTab:nil];
    LTTerminalTab *tab1 = [ctrl activeTab];
    LT_ASSERT([[ctrl tabs] count] == 2 && ![button accessibilitySelected], "New tab selected");
    LT_ASSERT([button accessibilityPerformPress] && [ctrl activeTab] == tab0, "Accessible press selects original tab");
    [ctrl newTab:nil];
    LTTerminalTab *middle = [ctrl activeTab];
    LT_ASSERT([[ctrl tabs] objectAtIndex:1] == middle, "New tab follows active");

    // Verify LMBarMark asymmetric spring glide on tab switch AND dynamic drag drop slot changes
    pumpLoopMs(320);
    LMBarMark *mark = [(id)tabStrip selectionMark];
    [mark display];
    LT_ASSERT(mark != nil && ![(id)mark ltIsAnimating], "Tab mark starts settled at slot 1");
    NSRect slot1Rect = [(id)mark ltPresentedRect];

    [(id)tabStrip previewDropAtIndex:2];
    LT_ASSERT([(id)mark ltIsAnimating], "Drag drop slot change animates LMBarMark via LMMarkEdges");
    pumpLoopMs(35);
    NSRect midDragRect = [(id)mark ltPresentedRect];
    LT_ASSERT(NSMinX(midDragRect) > NSMinX(slot1Rect) &&
              NSMaxX(midDragRect) < NSMaxX([(id)mark ltDestinationRect]) + 8.0,
              "LMBarMark glides smoothly mid-drag toward target drop slot");
    // Reverse mid-flight during drag to slot 0 and verify velocity-preserving continuity
    [(id)tabStrip previewDropAtIndex:0];
    NSRect immediateReversed = [(id)mark ltPresentedRect];
    LT_ASSERT(fabs(NSMinX(immediateReversed) - NSMinX(midDragRect)) <= 4.0,
              "Mid-flight drag reversal retains instantaneous mark position");
    pumpLoopMs(340);
    [mark display];
    LT_ASSERT(![(id)mark ltIsAnimating], "LMBarMark settles cleanly at reversed drop slot");
    [(id)tabStrip previewDropAtIndex:-1];
    pumpLoopMs(340);

    // Reduce Motion: LMBarMark snaps in 0 ms on drop slot preview & tab switch
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    [(id)tabStrip previewDropAtIndex:2];
    NSRect destSlot2 = [(id)mark ltDestinationRect];
    NSRect snappedSlot2 = [(id)mark ltPresentedRect];
    LT_ASSERT(![(id)mark ltIsAnimating] &&
              fabs(NSMinX(snappedSlot2) - round(NSMinX(destSlot2))) <= 1.0 &&
              fabs(NSMaxX(snappedSlot2) - round(NSMaxX(destSlot2))) <= 1.0,
              "LMReducedMotion snaps LMBarMark in 0 ms during drag slot preview");
    [(id)tabStrip previewDropAtIndex:-1];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];

    [ctrl moveRight:nil];
    LT_ASSERT([ctrl activeIndex] == 2 && [ctrl activeTab] == middle, "Moving tab keeps identity");
    [ctrl closeActiveTab:nil];
    LT_ASSERT([ctrl isReviewing], "Plain live PTY requires a decision");
    [[LMReview activeIn:win] cancel:nil];
    LT_ASSERT([ctrl activeTab] == middle && ![ctrl isReviewing], "Cancel preserves pane");

    LTWindowController *moved = [[LTWindowController alloc] initWithDelegate:nil];
    LTTerminalView *live = [ctrl activeTerminalView];
    [ctrl selectTabAtIndex:0];
    [ctrl searchTabs:nil];
    [ctrl performFindWithText:[middle displayTitle] backwards:NO];
    LT_ASSERT([ctrl activeTab] == middle && [ctrl isFindVisible], "Search previews the tab to move");
    LT_ASSERT([ctrl transferActiveTabTo:moved] && [moved activeTerminalView] == live &&
              [ctrl activeTab] == tab1 && [[ctrl tabs] count] == 2 && ![ctrl isFindVisible],
              "Detach moves the highlighted live view and selects its next sibling");
    [moved stopAllSessions];
    [moved release];

    // Generalized transferTab:to: moves a non-active tab cleanly
    [ctrl newTab:nil];
    LTTerminalTab *extraTab = [ctrl activeTab];
    [ctrl selectTabAtIndex:0];
    LTWindowController *movedInactive = [[LTWindowController alloc] initWithDelegate:nil];
    LT_ASSERT([ctrl transferTab:extraTab to:movedInactive] &&
              [movedInactive activeTab] == extraTab &&
              [ctrl activeTab] == tab0 &&
              [[ctrl tabs] count] == 2,
              "transferTab:to: detaches an inactive tab while keeping the active tab selected");
    [movedInactive stopAllSessions];
    [movedInactive release];
    [ctrl selectTabAtIndex:1];

    [ctrl searchTabs:nil];
    [ctrl performFindWithText:@"1  " backwards:NO];
    LT_ASSERT([ctrl activeTab] == tab0, "Search by stable ordinal");
    [ctrl hideFindBar:nil];
    LT_ASSERT([ctrl activeTab] == tab1, "Cancel search restores original tab");
    pumpLoopMs(320);

    // Expressive LMDisclosure Find bar reveal/collapse, mid-flight reversal,
    // frame-0 keyboard focus, scrollback anchor preservation, and Reduce Motion 0ms
    LTTerminalView *scrollPane = [ctrl activeTerminalView];
    for (int line = 0; line < 60; line++) {
        NSString *cmd = [NSString stringWithFormat:@"echo LINE_%02d\r", line];
        for (NSUInteger ci = 0; ci < [cmd length]; ci++) {
            NSString *ch = [cmd substringWithRange:NSMakeRange(ci, 1)];
            NSEvent *ev = [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0
                timestamp:0 windowNumber:[win windowNumber] context:nil characters:ch
                charactersIgnoringModifiers:ch isARepeat:NO keyCode:0];
            [scrollPane keyDown:ev];
        }
    }
    pumpLoopMs(350);
    [scrollPane setScrollbackOffset:10];
    NSUInteger savedOffset = [scrollPane scrollbackOffset];
    LT_ASSERT(savedOffset > 0, "Prepared non-zero scrollback offset (%lu)", (unsigned long)savedOffset);

    [ctrl toggleFindBar:nil];
    LT_ASSERT([ctrl isFindVisible] && [[win firstResponder] isKindOfClass:[NSText class]],
              "Find bar grants keyboard focus to query field immediately on frame 0");
    pumpLoopMs(40);
    CGFloat midRevealH = [ctrl disclosedFindHeight];
    LT_ASSERT(midRevealH > 0.0 && midRevealH < 48.0,
              "LMDisclosure animates Find bar height smoothly mid-reveal (got %.1f)", (double)midRevealH);
    // Reverse mid-reveal and verify smooth return + immediate terminal focus
    [ctrl toggleFindBar:nil];
    LT_ASSERT(![ctrl isFindVisible] && [win firstResponder] == scrollPane,
              "Dismissing Find mid-reveal restores terminal focus immediately on frame 0");
    CGFloat afterReverseH = [ctrl disclosedFindHeight];
    LT_ASSERT(afterReverseH > 0.0 && afterReverseH < 48.0 && fabs(afterReverseH - midRevealH) <= 12.0,
              "Mid-reveal reversal preserves live spring height within one frame (mid=%.1f after=%.1f)",
              (double)midRevealH, (double)afterReverseH);
    pumpLoopMs(360);
    LT_ASSERT([ctrl disclosedFindHeight] == 0.0 && ![ctrl isFindTransitionRunning],
              "Find bar collapses completely to 0");
    LT_ASSERT([scrollPane scrollbackOffset] == savedOffset,
              "Terminal scrollback offset preserved across Find bar reveal/collapse (%lu vs %lu)",
              (unsigned long)[scrollPane scrollbackOffset], (unsigned long)savedOffset);

    // Reduce Motion 0ms Find bar disclosure settle
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    [ctrl showFindBar:nil];
    LT_ASSERT([ctrl disclosedFindHeight] >= 48.0 && ![ctrl isFindTransitionRunning],
              "LMReducedMotion settles Find bar reveal in 0 ms");
    [ctrl hideFindBar:nil];
    LT_ASSERT([ctrl disclosedFindHeight] == 0.0 && ![ctrl isFindTransitionRunning],
              "LMReducedMotion settles Find bar collapse in 0 ms");
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];

    [ctrl showFindBar:nil];
    [win setContentSize:NSMakeSize(LMLayoutCompactMin, 440)];
    [[NSUserDefaults standardUserDefaults] setDouble:2 forKey:@"LumenTextScale"];
    [ctrl layoutViews];
    for (NSView *sub in [tabStrip subviews]) {
        if ([sub isHidden] || ![sub isKindOfClass:[LMBarButton class]]) continue;
        LT_ASSERT(NSContainsRect([tabStrip bounds], [sub frame]) && NSWidth([sub frame]) >= LMSizeTarget,
            "Compact target fits: %s", [NSStringFromRect([sub frame]) UTF8String]);
    }
    LT_ASSERT(![buttonForTab(tabStrip, tab1) isHidden], "Selected tab remains visible in overflow");
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenTextScale"];
    [win setContentSize:NSMakeSize(980, 660)];
    [ctrl hideFindBar:nil];
    pumpLoopMs(340);

    // Multi-tab adaptive promotion, shrinking to LMSizeTabMin, horizontal scroll,
    // edge reveal (animated & Reduce Motion 0 ms), and All Tabs count badge.
    for (int extra = 0; extra < 10; extra++) {
        [ctrl newTab:nil];
        if ([[ctrl tabs] count] == 4) {
            [ctrl layoutViews];
            LT_ASSERT(![splitTool isHidden] && ![findTool isHidden],
                      "Split Right and Find stay stationary at 4 tabs (980px)");
        }
    }
    LT_ASSERT([[ctrl tabs] count] == 12, "Opened 12 tabs for overflow stress test");
    [ctrl layoutViews];
    pumpLoopMs(360);
    LT_ASSERT(![splitTool isHidden] && ![findTool isHidden],
              "Split Right and Find stay stationary at 12 tabs in Row 2 (980px)");
    LT_ASSERT([ctrl isTabStripSeparate], "12 tabs at 980px promote strip to dedicated Row 2");
    LMTabScrollView *scroll = [(id)tabStrip tabScrollView];
    LMTabOverflowButton *allBtn = [(id)tabStrip allTabsButton];
    LT_ASSERT([scroll isOverflowing], "12 tabs at 980px overflow into horizontal scroll track");
    LT_ASSERT([allBtn isOverflowing] && [allBtn tabCount] == 12 &&
              [[allBtn command] containsString:@"12"],
              "All Tabs button displays overflow count badge for 12 tabs");
    NSMenu *allMenu = [(id)tabStrip buildAllTabsMenu];
    LT_ASSERT([allMenu numberOfItems] >= 15, "All Tabs menu lists actions plus all 12 tabs");
    NSUInteger visibleTabBtns = 0;
    for (NSView *sub in [[scroll documentView] subviews]) {
        if ([[sub className] isEqualToString:@"LTTabButton"] && ![sub isHidden]) {
            visibleTabBtns++;
            LT_ASSERT(NSWidth([sub frame]) >= LMSizeTabMin,
                      "Shrunk tab respects LMSizeTabMin (got %.1f)", (double)NSWidth([sub frame]));
        }
    }
    LT_ASSERT(visibleTabBtns == 12, "All 12 tabs remain materialized inside scroll track (got %lu)",
              (unsigned long)visibleTabBtns);

    // Manual wheel scrolling moves horizontal scroll offset
    [scroll setScrollOffset:0.0 animated:NO];
    NSEvent *wheel = [NSEvent mouseEventWithType:NSScrollWheel location:NSMakePoint(200, 20)
        modifierFlags:0 timestamp:1 windowNumber:[win windowNumber] context:nil eventNumber:1
        clickCount:1 pressure:1 buttonNumber:0 deltaX:0 deltaY:-1 deltaZ:0];
    [scroll scrollWheel:wheel];
    LT_ASSERT([scroll scrollOffset] > 0.0, "Mouse wheel scrolls tab track horizontally");

    // Selecting tab 0 and tab 11 reveals target into viewport; Reduce Motion snaps in 0 ms
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    [ctrl selectTabAtIndex:0];
    pumpLoopMs(40);
    LMBarButton *firstBtn = buttonForTab(tabStrip, [[ctrl tabs] objectAtIndex:0]);
    LT_ASSERT(NSMinX([firstBtn frame]) >= [scroll scrollOffset] - 1.0,
              "Selecting tab 0 reveals it in viewport under Reduce Motion");
    [ctrl selectTabAtIndex:11];
    pumpLoopMs(40);
    LMBarButton *lastBtn = buttonForTab(tabStrip, [[ctrl tabs] objectAtIndex:11]);
    LT_ASSERT(NSMaxX([lastBtn frame]) <= [scroll scrollOffset] + NSWidth([[scroll contentView] bounds]) + 1.0,
              "Selecting tab 11 reveals it in viewport under Reduce Motion");
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];

    // Close back down to 2 tabs (tab0, tab1) for split-pane tests below
    while ([[ctrl tabs] count] > 2) {
        [ctrl selectTabAtIndex:(NSInteger)[[ctrl tabs] count] - 1];
        [[ctrl activeTerminalView] stopShell];
        [ctrl closeActiveTab:nil];
        if ([ctrl isReviewing]) [[LMReview activeIn:win] cancel:nil];
    }
    [ctrl selectTabAtIndex:1];
    pumpLoopMs(360);
    if (LMHeaderClass()) {
        LT_ASSERT(![ctrl isTabStripSeparate], "2 tabs at 980px demote back to integrated 48px header");
    }

    // Split just the active pane. Focus, Alt+Arrow spatial navigation, spring
    // focus indicators, keyboard cycling and the restored split tree must agree.
    [tab1 setExited:NO];
    LTTerminalView *first = [ctrl activeTerminalView];
    [ctrl splitRight:nil];
    LTTerminalView *right = [ctrl activeTerminalView];
    LT_ASSERT(first != right && [[tab1 allTerminalViews] count] == 2, "Split right focuses its new shell");
    LT_ASSERT(NSMinX([right frame]) > NSMaxX([first frame]), "Right pane starts after divider");
    [ctrl splitBelow:nil];
    LTTerminalView *below = [ctrl activeTerminalView];
    LT_ASSERT(NSMinY([below frame]) > NSMaxY([right frame]), "Lower pane begins below divider");
    LT_ASSERT([[ctrl allTerminalViews] count] == 4, "All views across two tabs");

    pumpLoopMs(320);
    // Test Alt+Arrow spatial navigation & spring focus transitions
    NSRect belowBoundsBefore = [below bounds];
    LT_ASSERT([ctrl focusPaneInDirection:NSUpArrowFunctionKey] && [ctrl activeTerminalView] == right,
              "Alt+Up moves focus from bottom-right to top-right pane");
    LT_ASSERT([right isFocusTransitionAnimating] || [below isFocusTransitionAnimating],
              "Switching split panes triggers active-pane focus spring");
    LT_ASSERT(NSEqualRects([below bounds], belowBoundsBefore),
              "Pane focus transition never shifts terminal pane/cell geometry");
    NSView *outerSplit = [[tab1 rootView] isKindOfClass:[NSSplitView class]] ? [tab1 rootView] : nil;
    LT_ASSERT([ctrl focusPaneInDirection:NSLeftArrowFunctionKey] && [ctrl activeTerminalView] == first,
              "Alt+Left moves focus from top-right to left pane");
    if (outerSplit) {
        LT_ASSERT([(id)outerSplit isDividerAnimating], "Outer split divider animates focus bias toward left pane");
        pumpLoopMs(320);
        LT_ASSERT([(id)outerSplit focusBiasValue] < -0.95, "Outer split divider settles focus bias to -1.0");
    }
    LT_ASSERT([ctrl focusPaneInDirection:NSRightArrowFunctionKey] && [ctrl activeTerminalView] == right,
              "Alt+Right moves focus from left to top-right pane");
    LT_ASSERT([ctrl focusPaneInDirection:NSDownArrowFunctionKey] && [ctrl activeTerminalView] == below,
              "Alt+Down moves focus from top-right to bottom-right pane");

    // Verify Reduce Motion 0ms pane focus settle
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    [ctrl focusPaneInDirection:NSLeftArrowFunctionKey];
    LT_ASSERT([ctrl activeTerminalView] == first &&
              ![first isFocusTransitionAnimating] &&
              fabs([first activePaneFocusAlpha] - 1.0) < 0.001 &&
              fabs([below activePaneFocusAlpha]) < 0.001,
              "LMReducedMotion settles active-pane focus indicator in 0 ms");
    if (outerSplit) {
        LT_ASSERT(![(id)outerSplit isDividerAnimating] && fabs([(id)outerSplit focusBiasValue] + 1.0) < 0.001,
                  "LMReducedMotion settles split-pane divider focus bias in 0 ms");
    }
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];

    // Move back to below so existing nextPane wrap check starts from below
    [win makeFirstResponder:below];
    [ctrl nextPane:nil];
    LT_ASSERT([ctrl activeTerminalView] == first, "Cycle wraps around nested split");
    [win makeFirstResponder:right];
    LT_ASSERT([ctrl activeTerminalView] == right, "Mouse focus changes the active shell");
    [ctrl selectPreviousTab:nil];
    [ctrl selectNextTab:nil];
    LT_ASSERT([win firstResponder] == right, "Switching tabs preserves pane focus");
    [win setContentSize:NSMakeSize(LMLayoutCompactMin, 440)];
    [ctrl layoutViews];
    LT_ASSERT([first isHidden] && ![right isHiddenOrHasHiddenAncestor], "Compact split presents focused branch");
    [ctrl nextPane:nil];
    [ctrl nextPane:nil];
    LT_ASSERT([ctrl activeTerminalView] == first && ![first isHiddenOrHasHiddenAncestor],
        "Keyboard reaches collapsed pane");
    [ctrl nextPane:nil];
    [win setContentSize:NSMakeSize(980, 660)];
    [ctrl layoutViews];
    LT_ASSERT(![first isHidden] && ![right isHiddenOrHasHiddenAncestor], "Expansion restores both branches");

    NSDictionary *layout = [ctrl workspaceLayout];
    LTWindowController *restored = [[LTWindowController alloc] initWithDelegate:nil];
    [restored restoreWorkspaceLayout:layout reconnect:NO];
    [restored showWindow];
    NSArray *panes = [[restored activeTab] allTerminalViews];
    LT_ASSERT([restored activeIndex] == 1 && [panes count] == 3, "Restored both tabs and nested panes");
    if ([panes count] == 3) {
        LTTerminalView *focused = [restored activeTerminalView];
        LT_ASSERT(focused == [panes objectAtIndex:1], "Restored active pane");
        LT_ASSERT([(NSSplitView *)[[panes objectAtIndex:0] superview] isVertical] &&
                  ![(NSSplitView *)[focused superview] isVertical],
                  "Restored both split directions");
        [focused stopShell];
        [restored closePane:nil];
        LT_ASSERT([[[restored activeTab] allTerminalViews] count] == 2 &&
                  [restored activeTerminalView] == [panes objectAtIndex:2],
                  "Closing a pane expands and focuses its sibling");
    }
    [restored stopAllSessions];
    [restored release];

    // Running Sessions (LTManager) expressive utility controls, wavy LMProgress
    // loading state (no premature empty copy), default keep-on-close checkbox,
    // and LMReview end-session sheet
    LTManager *mgr = [[LTManager alloc] initWithDelegate:nil];
    LT_ASSERT([[mgr window] isKindOfClass:[LMUtilityWindow class]],
              "Running Sessions uses LMUtilityWindow");
    LT_ASSERT([[NSUserDefaults standardUserDefaults] boolForKey:@"LTKeepOnClose"],
              "LTKeepOnClose defaults to YES");
    NSButton *keepCheck = [mgr valueForKey:@"keepButton"];
    LT_ASSERT(keepCheck != nil && [keepCheck state] == NSOnState,
              "Always keep sessions running checkbox starts checked by default");
    [mgr show:nil];
    LT_ASSERT([keepCheck state] == NSOnState,
              "Always keep sessions running checkbox stays checked on show");
    LT_ASSERT([mgr isLoading] && ![[mgr progressBar] isHidden] &&
              ![[mgr statusText] containsString:@"No running sessions"],
              "Async session load activates LMProgress without flashing 'No running sessions'");
    [mgr applyLoadedSessions:[NSArray array] error:nil];
    LT_ASSERT(![mgr isLoading] && [[mgr progressBar] isHidden] &&
              [[mgr statusText] containsString:@"No running sessions"],
              "Finished empty session load hides LMProgress and reports 'No running sessions'");
    NSDictionary *fakeDetached = [NSDictionary dictionaryWithObjectsAndKeys:
        @"sess-1", @"id", @"Build Server", @"name", @"make -j8", @"command",
        @"running", @"status", [NSNumber numberWithBool:NO], @"attached",
        [NSNumber numberWithDouble:[[NSDate date] timeIntervalSince1970] - 125.0], @"created",
        @"/tmp/work", @"cwd", nil];
    [mgr applyLoadedSessions:[NSArray arrayWithObject:fakeDetached] error:nil];
    NSRect wide = [[mgr window] frame];
    CGFloat widths[] = {LMLayoutCompactMin, 420, 560, 760};
    for (int i = 0; i < 4; i++) {
        [[mgr window] setContentSize:NSMakeSize(widths[i], 548)];
        [mgr layoutControls];
        NSView *root = [[mgr window] contentView];
        NSMutableArray *shown = [NSMutableArray array];
        for (NSView *view in [root subviews])
            if (![view isHidden] && !NSIsEmptyRect([view frame])) [shown addObject:view];
        BOOL apart = YES;
        for (NSView *one in shown) {
            if (!NSContainsRect([root bounds], [one frame])) apart = NO;
            for (NSView *other in shown)
                if (one != other && NSIntersectsRect([one frame], [other frame])) apart = NO;
        }
        LT_ASSERT(apart && [shown count] >= 12, "Running Sessions keeps its controls apart at %.0f units", widths[i]);
    }
    [[mgr window] setFrame:wide display:NO];
    [(id)mgr end:nil];
    LT_ASSERT([LMReview activeIn:[mgr window]] != nil,
              "Ending a detached session presents owner-local LMReview sheet");
    LT_ASSERT(![(id)mgr windowShouldClose:[mgr window]] && [LMReview activeIn:[mgr window]] == nil,
              "Closing Running Sessions while LMReview is active cancels sheet and keeps window open");
    [(id)mgr end:nil];
    LT_ASSERT([LMReview activeIn:[mgr window]] != nil,
              "Ending a detached session re-presents LMReview sheet cleanly");
    [[LMReview activeIn:[mgr window]] cancel:nil];
    LT_ASSERT([LMReview activeIn:[mgr window]] == nil,
              "Canceling LMReview dismisses sheet cleanly");
    [[mgr window] close];
    [mgr release];

    [ctrl stopAllSessions];
    [ctrl release];

    // Mid-review close guard: closing a window directly while a Quit LMReview
    // sheet is active must reply NO once to the delegate and must not re-order
    // the closing LMDocumentWindow back into LMLifetime.
    LTQuitGuardDelegate *guardDel = [[[LTQuitGuardDelegate alloc] init] autorelease];
    LTWindowController *guardCtrl = [[LTWindowController alloc] initWithDelegate:guardDel];
    guardDel->controller = guardCtrl;
    [guardCtrl showWindow];
    NSWindow *guardWin = [guardCtrl window];
    [guardCtrl presentQuitConfirmationWithRunningCount:1];
    LT_ASSERT([LMReview activeIn:guardWin] != nil,
              "Quit review sheet presented before direct window close");
    [guardWin close];
    LT_ASSERT(guardDel->didConfirmQuitCount == 1 && !guardDel->didConfirmQuitValue,
              "Closing window during Quit review replies NO once (count=%ld val=%d)",
              (long)guardDel->didConfirmQuitCount, guardDel->didConfirmQuitValue ? 1 : 0);
    NSSet *lifetimeWins = [[LMLifetime shared] valueForKey:@"windows"];
    LT_ASSERT(![lifetimeWins containsObject:guardWin],
              "Closing window during Quit review is not re-registered in LMLifetime");
    [guardCtrl stopAllSessions];
    [guardCtrl release];

    // Resumable persistent sessions: close tab, pane, and window quietly on
    // default settings (LTKeepOnClose=YES), and prompt when opted out (NO).
    [LTTerminalView enablePersistentSessions];

    LTWindowController *resCtrl = [[LTWindowController alloc] initWithDelegate:nil];
    LTWindow *resWin = [resCtrl window];
    [resCtrl showWindow];
    [resCtrl newTab:nil];
    [resCtrl splitRight:nil];

    LTTerminalView *paneToClose = [resCtrl activeTerminalView];
    NSString *paneSid = [[paneToClose sessionID] copy];
    LT_ASSERT([paneSid length] > 0 && waitForSessionState(paneSid, YES),
              "Resumable split pane attached in session server");
    [resCtrl closePane:nil];
    LT_ASSERT(![resCtrl isReviewing] && [LMReview activeIn:resWin] == nil &&
              [[[resCtrl activeTab] allTerminalViews] count] == 1,
              "Default LTKeepOnClose=YES closes resumable split pane quietly with no LMReview sheet");
    LT_ASSERT(waitForSessionState(paneSid, NO),
              "Quietly closed resumable pane stays alive and detached in session server");

    NSString *tabSid = [[[resCtrl activeTerminalView] sessionID] copy];
    LT_ASSERT([tabSid length] > 0 && waitForSessionState(tabSid, YES),
              "Resumable tab attached in session server");
    [resCtrl closeActiveTab:nil];
    LT_ASSERT(![resCtrl isReviewing] && [LMReview activeIn:resWin] == nil &&
              [[resCtrl tabs] count] == 1,
              "Default LTKeepOnClose=YES closes resumable tab quietly with no LMReview sheet");
    LT_ASSERT(waitForSessionState(tabSid, NO),
              "Quietly closed resumable tab stays alive and detached in session server");

    NSString *winSid = [[[resCtrl activeTerminalView] sessionID] copy];
    LT_ASSERT([winSid length] > 0 && waitForSessionState(winSid, YES),
              "Remaining resumable tab attached in session server");
    BOOL canCloseWin = [(id)resCtrl windowShouldClose:resWin];
    LT_ASSERT(canCloseWin && ![resCtrl isReviewing] && [LMReview activeIn:resWin] == nil,
              "Default LTKeepOnClose=YES closes window with resumable session quietly with no LMReview sheet");
    LT_ASSERT(waitForSessionState(winSid, NO),
              "Quietly closed window leaves resumable session alive and detached in session server");
    // Keep one anchor LMDocumentWindow registered in LMLifetime while testing
    // multi-window closes outside -[NSApp run] so exitIfIdle does not terminate
    // the test runner mid-suite.
    LMDocumentWindow *lifetimeAnchor = [[LMDocumentWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 120, 120)
                  styleMask:NSTitledWindowMask
                    backing:NSBackingStoreBuffered
                      defer:NO];
    [lifetimeAnchor setReleasedWhenClosed:NO];
    [lifetimeAnchor orderFront:nil];
    [resWin close];
    [resCtrl release];

    // Window-close & Quit workspace parking: closing the last window (or
    // quitting with multiple windows) parks open tabs, splits, zoom and tab
    // numbers so reopening Terminal reattaches them as-is; explicitly closing
    // individual tabs (including the last tab) retires them instead.
    {
        LTParkTestDelegate *parkDel = [[LTParkTestDelegate alloc] init];
        LTWindowController *w1 = [[LTWindowController alloc] initWithDelegate:parkDel];
        LTWindowController *w2 = [[LTWindowController alloc] initWithDelegate:parkDel];
        [parkDel->windows addObject:w1];
        [parkDel->windows addObject:w2];
        [w1 showWindow];
        [w2 showWindow];
        [w1 newTab:nil];
        [w1 splitRight:nil];
        [w1 moveLeft:nil]; // Reorder tab 2 ahead of tab 1 to verify tabNumber preservation
        [w1 zoomIn:nil];
        CGFloat zoomedFont = [w1 fontSize];

        NSArray *w1Views = [w1 allTerminalViews];
        LT_ASSERT([w1Views count] == 3, "w1 has 2 tabs with 3 total panes before close");
        NSString *s0 = [[[w1Views objectAtIndex:0] sessionID] copy];
        NSString *s1 = [[[w1Views objectAtIndex:1] sessionID] copy];
        NSString *s2 = [[[w1Views objectAtIndex:2] sessionID] copy];
        NSString *sDrop = [[[w2 activeTerminalView] sessionID] copy];
        LT_ASSERT(waitForSessionState(s0, YES) && waitForSessionState(s1, YES) &&
                  waitForSessionState(s2, YES) && waitForSessionState(sDrop, YES),
                  "All panes in both windows attached before window closes");
        [parkDel->workspace checkpoint:[parkDel windowLayouts]];

        // Close secondary window w2 while w1 stays open: w2 detaches to Running
        // Sessions, while w1 remains the active workspace.
        LT_ASSERT([(id)w2 windowShouldClose:[w2 window]], "Secondary window w2 closes quietly");
        [[w2 window] close];
        [w2 release];
        LT_ASSERT([parkDel->windows count] == 1 && waitForSessionState(sDrop, NO),
                  "Secondary window closed and detached while primary window stays live");

        // Now close the last open window w1: must park w1's tabs & splits and survive discard.
        LT_ASSERT([(id)w1 windowShouldClose:[w1 window]], "Last window w1 closes quietly and parks layout");
        [[w1 window] close];
        [w1 release];
        [parkDel->workspace discard]; // Simulates applicationWillTerminate:
        LT_ASSERT(waitForSessionState(s0, NO) && waitForSessionState(s1, NO) && waitForSessionState(s2, NO),
                  "Parked panes from closed last window stay alive and detached");
        [parkDel release];

        // Relaunch: new LTWorkspace discovers parked layout and reattaches w1's tabs & splits.
        LTParkTestDelegate *reopenDel = [[LTParkTestDelegate alloc] init];
        NSArray *liveSessions = [LTSessionStore sessionsForHost:nil error:NULL];
        NSArray *recovered = [reopenDel->workspace recoverableWindows:liveSessions];
        LT_ASSERT([recovered count] == 1,
                  "Relaunch recovers 1 parked window (excluding earlier closed w2), got %lu",
                  (unsigned long)[recovered count]);
        LTWindowController *reopened = [[LTWindowController alloc] initWithDelegate:reopenDel];
        [reopenDel->windows addObject:reopened];
        if ([recovered count]) {
            [reopened restoreWorkspaceLayout:[recovered firstObject] reconnect:YES];
        }
        [reopened showWindow];
        LT_ASSERT([[reopened tabs] count] == 2 && [[reopened allTerminalViews] count] == 3,
                  "Reopened window restores both open tabs and split panes");
        if ([[reopened tabs] count] == 2) {
            LTTerminalTab *rt0 = [[reopened tabs] objectAtIndex:0];
            LTTerminalTab *rt1 = [[reopened tabs] objectAtIndex:1];
            LT_ASSERT([rt0 tabNumber] == 2 && [rt1 tabNumber] == 1,
                      "Reopened window preserves reordered tab numbers (%lu, %lu)",
                      (unsigned long)[rt0 tabNumber], (unsigned long)[rt1 tabNumber]);
            LT_ASSERT([reopened activeIndex] == 0 && [[rt0 allTerminalViews] count] == 2,
                      "Reopened window restores active tab index and split structure");
        }
        LT_ASSERT(fabs([reopened fontSize] - zoomedFont) < 0.01,
                  "Reopened window restores font zoom (%.1f vs %.1f)",
                  (double)[reopened fontSize], (double)zoomedFont);
        LT_ASSERT(waitForSessionState(s0, YES) && waitForSessionState(s1, YES) &&
                  waitForSessionState(s2, YES) && waitForSessionState(sDrop, NO),
                  "Reopened window reattaches exact parked sessions and leaves retired window detached");

        // Explicitly closing all remaining tabs via Close Tab (Ctrl+Shift+W)
        // retires each tab instead of parking the window.
        [reopened closeActiveTab:nil];
        LT_ASSERT([[reopened tabs] count] == 1, "First Close Tab leaves 1 tab");
        [reopened closeActiveTab:nil];
        LT_ASSERT([[reopened tabs] count] == 0 && [reopenDel->windows count] == 0,
                  "Closing last tab via Close Tab retires tab and closes window");
        [reopenDel->workspace discard];
        [reopened release];
        [reopenDel release];

        LTWorkspace *freshCheck = [[[LTWorkspace alloc] initWithDelegate:nil] autorelease];
        NSArray *afterExplicitTabClose = [freshCheck recoverableWindows:
            [LTSessionStore sessionsForHost:nil error:NULL]];
        LT_ASSERT([afterExplicitTabClose count] == 0,
                  "Explicitly closing last tab via Close Tab leaves 0 parked windows (got %lu)",
                  (unsigned long)[afterExplicitTabClose count]);

        // Multi-window Quit parks all open windows together, and login layout
        // override cleans up any stale parked-*.plist files.
        LTParkTestDelegate *quitDel = [[LTParkTestDelegate alloc] init];
        LTWindowController *qa = [[LTWindowController alloc] initWithDelegate:quitDel];
        LTWindowController *qb = [[LTWindowController alloc] initWithDelegate:quitDel];
        [quitDel->windows addObject:qa];
        [quitDel->windows addObject:qb];
        [qa showWindow];
        [qb showWindow];
        NSString *qaSid = [[[qa activeTerminalView] sessionID] copy];
        NSString *qbSid = [[[qb activeTerminalView] sessionID] copy];
        LT_ASSERT(waitForSessionState(qaSid, YES) && waitForSessionState(qbSid, YES),
                  "Both multi-window Quit panes attached");
        [quitDel parkAllWindows];
        [quitDel detachAllSessions];
        [qa stopAllSessions];
        [qb stopAllSessions];
        [quitDel->workspace discard];
        LT_ASSERT(waitForSessionState(qaSid, NO) && waitForSessionState(qbSid, NO),
                  "Multi-window Quit detaches both windows");

        LTWorkspace *quitRestore = [[[LTWorkspace alloc] initWithDelegate:nil] autorelease];
        NSArray *quitLayouts = [quitRestore recoverableWindows:
            [LTSessionStore sessionsForHost:nil error:NULL]];
        LT_ASSERT([quitLayouts count] == 2,
                  "Multi-window Quit parks and recovers both windows (got %lu)",
                  (unsigned long)[quitLayouts count]);

        // Re-park and verify LUMEN_TERMINAL_LAYOUT=login-* sweeps stale parked files.
        [quitDel->workspace park:quitLayouts];
        NSString *termRuntime = [[NSString stringWithUTF8String:runtimeDir]
            stringByAppendingPathComponent:@"lumen-terminal"];
        NSString *loginPath = [termRuntime stringByAppendingPathComponent:@"login-override"];
        NSData *loginData = [NSPropertyListSerialization dataWithPropertyList:
            [NSArray arrayWithObject:[quitLayouts firstObject]]
            format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
        [loginData writeToFile:loginPath atomically:YES];
        setenv("LUMEN_TERMINAL_LAYOUT", "login-override", 1);
        LTWorkspace *loginCheck = [[[LTWorkspace alloc] initWithDelegate:nil] autorelease];
        NSArray *loginLayouts = [loginCheck recoverableWindows:
            [LTSessionStore sessionsForHost:nil error:NULL]];
        NSArray *afterLogin = [loginCheck recoverableWindows:
            [LTSessionStore sessionsForHost:nil error:NULL]];
        LT_ASSERT([loginLayouts count] == 1 && [afterLogin count] == 0,
                  "Login restore consumes login layout and sweeps stale parked-*.plist files");

        [[qa window] close];
        [[qb window] close];
        [qa release];
        [qb release];
        [quitDel release];
        [LTSessionStore endSession:s0 host:nil];
        [LTSessionStore endSession:s1 host:nil];
        [LTSessionStore endSession:s2 host:nil];
        [LTSessionStore endSession:sDrop host:nil];
        [LTSessionStore endSession:qaSid host:nil];
        [LTSessionStore endSession:qbSid host:nil];
        [s0 release];
        [s1 release];
        [s2 release];
        [sDrop release];
        [qaSid release];
        [qbSid release];
    }

    // Explicitly opting out (LTKeepOnClose=NO) restores close confirmation prompts.
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"LTKeepOnClose"];
    LTWindowController *promptCtrl = [[LTWindowController alloc] initWithDelegate:nil];
    LTWindow *promptWin = [promptCtrl window];
    [promptCtrl showWindow];
    pumpLoopMs(300);
    NSString *promptSid = [[[promptCtrl activeTerminalView] sessionID] copy];
    LT_ASSERT([promptSid length] > 0, "Opt-out prompt test tab has sessionID");

    [promptCtrl closeActiveTab:nil];
    LT_ASSERT([promptCtrl isReviewing] && [LMReview activeIn:promptWin] != nil,
              "Explicit LTKeepOnClose=NO presents LMReview confirmation sheet on tab close");
    LT_ASSERT(![(id)promptCtrl windowShouldClose:promptWin] &&
              [LMReview activeIn:promptWin] == nil && ![promptCtrl isReviewing],
              "windowShouldClose: cancels active LMReview sheet via cancelActiveIn: and keeps window open");

    LT_ASSERT(![(id)promptCtrl windowShouldClose:promptWin] &&
              [LMReview activeIn:promptWin] != nil && [promptCtrl isReviewing],
              "Explicit LTKeepOnClose=NO presents LMReview confirmation sheet on window close");
    [[LMReview activeIn:promptWin] cancel:nil];
    [promptCtrl stopAllSessions];
    [promptCtrl release];

    // Multiline paste review UX in LTWindow: off by default, toggleable via
    // Confirm Multiline Paste, omits spurious "pane 1" on unsplit tabs, and
    // spotlights the target split pane when split.
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LTKeepOnClose"];
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:LTConfirmMultilinePasteKey];
    LTWindowController *pasteCtrl = [[LTWindowController alloc] initWithDelegate:nil];
    LTWindow *pasteWin = [pasteCtrl window];
    [pasteCtrl showWindow];
    pumpLoopMs(300);
    NSPasteboard *pastePb = [NSPasteboard generalPasteboard];
    [pastePb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pastePb setString:@": one\n: two\n" forType:NSStringPboardType];
    [pasteCtrl pasteToActiveTerminal:nil];
    LT_ASSERT(![LMReview activeIn:pasteWin],
              "Default LTConfirmMultilinePaste=NO pastes multiline text without review sheet");

    [pasteCtrl toggleConfirmMultilinePaste:nil];
    LT_ASSERT([[NSUserDefaults standardUserDefaults] boolForKey:LTConfirmMultilinePasteKey],
              "toggleConfirmMultilinePaste: enables LTConfirmMultilinePaste");
    [pasteCtrl pasteToActiveTerminal:nil];
    LMReview *pSheet = [LMReview activeIn:pasteWin];
    LT_ASSERT(pSheet != nil && [[pSheet accessibilityLabel] isEqual:@"Paste 2 lines?"] &&
              [pSheet highlightView] == nil,
              "Single tab + single pane title omits tab/pane numbers ('%s') and needs no pane spotlight",
              [[pSheet accessibilityLabel] UTF8String]);
    [pSheet cancel:nil];

    [pasteCtrl newTab:nil];
    pumpLoopMs(250);
    [pasteCtrl pasteToActiveTerminal:nil];
    pSheet = [LMReview activeIn:pasteWin];
    LT_ASSERT(pSheet != nil && [[pSheet accessibilityLabel] isEqual:@"Paste 2 lines into tab 2?"] &&
              [pSheet highlightView] == nil,
              "Multi-tab unsplit paste title names only the tab ('%s'), never 'pane 1'",
              [[pSheet accessibilityLabel] UTF8String]);
    [pSheet cancel:nil];

    [pasteCtrl splitRight:nil];
    pumpLoopMs(250);
    LTTerminalView *targetPane = [pasteCtrl activeTerminalView];
    [pasteCtrl pasteToActiveTerminal:nil];
    pSheet = [LMReview activeIn:pasteWin];
    LT_ASSERT(pSheet != nil && [[pSheet accessibilityLabel] isEqual:@"Paste 2 lines into tab 2, pane 2?"] &&
              [pSheet highlightView] == targetPane && [targetPane activePaneFocusAlpha] > 0.9,
              "Split-pane paste review names tab+pane ('%s'), spotlights target pane, and keeps focus ring lit",
              [[pSheet accessibilityLabel] UTF8String]);
    [pasteWin display];
    [pSheet cancel:nil];
    [[NSUserDefaults standardUserDefaults] setBool:NO forKey:LTConfirmMultilinePasteKey];

    // Command window lifecycle: clean exit auto-closes tab & window; failed exit stays open
    LTWindowController *cmdCtrl = [[LTWindowController alloc] initWithDelegate:nil];
    [cmdCtrl openCommand:@"sh"
               arguments:[NSArray arrayWithObjects:@"-c", @"exit 0", nil]
               directory:@"/tmp"
                   title:@"btop++"
                    hold:NO];
    [cmdCtrl showWindow];
    int cmdWait = 0;
    while (cmdWait < 4000 && [[cmdCtrl tabs] count] > 0) {
        pumpLoopMs(30);
        cmdWait += 30;
    }
    LT_ASSERT([[cmdCtrl tabs] count] == 0 && ![[cmdCtrl window] isVisible],
              "Clean command exit (status 0) auto-closes tab and window");
    [cmdCtrl release];

    LTWindowController *errCtrl = [[LTWindowController alloc] initWithDelegate:nil];
    [errCtrl openCommand:@"sh"
               arguments:[NSArray arrayWithObjects:@"-c", @"echo boom; exit 3", nil]
               directory:@"/tmp"
                   title:nil
                    hold:NO];
    [errCtrl showWindow];
    cmdWait = 0;
    while (cmdWait < 4000 && ![[errCtrl activeTab] hasExited]) {
        pumpLoopMs(30);
        cmdWait += 30;
    }
    LT_ASSERT([[errCtrl tabs] count] == 1 && [[errCtrl activeTab] hasExited] && [[errCtrl window] isVisible],
              "Failed command exit (status != 0) keeps window open with Exited status");
    [errCtrl stopAllSessions];
    [[errCtrl window] close];
    [errCtrl release];

    for (LTTerminalView *pv in [pasteCtrl allTerminalViews]) {
        if ([pv sessionID]) [LTSessionStore endSession:[pv sessionID] host:nil];
    }
    [pasteCtrl stopAllSessions];
    [[pasteCtrl window] close];
    [pasteCtrl release];
    [lifetimeAnchor close];
    [lifetimeAnchor release];

    [LTSessionStore endSession:paneSid host:nil];
    [LTSessionStore endSession:tabSid host:nil];
    [LTSessionStore endSession:winSid host:nil];
    [LTSessionStore endSession:promptSid host:nil];
    [paneSid release];
    [tabSid release];
    [winSid release];
    [promptSid release];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LTKeepOnClose"];

    [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:runtimeDir] error:NULL];

    printf("LTWindow expressive HIG tests complete: %d passed, %d failed\n", gPassed, gFailed);
    [pool release];
    return (gFailed == 0) ? 0 : 1;
}
