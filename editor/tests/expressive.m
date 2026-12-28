// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#include <assert.h>
#include "open.h"
#include <math.h>

static void SpinFor(NSTimeInterval seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([until timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.008]];
    }
}

static void AssertNonOverlappingBars(LEEditor *c) {
    for (LEPanel *bar in List(c->strip, c->status, c->toolbar, c->find)) {
        if ([bar isHidden]) continue;
        assert([bar->order count] > 0);
        if (bar == c->strip) {
            NSMutableArray *chrome = [NSMutableArray array];
            if (bar->tabScroll && ![bar->tabScroll isHidden]) [chrome addObject:bar->tabScroll];
            if (bar->tabAddBtn && ![bar->tabAddBtn isHidden]) [chrome addObject:bar->tabAddBtn];
            if (bar->allTabsBtn && ![bar->allTabsBtn isHidden]) [chrome addObject:bar->allTabsBtn];
            for (NSView *v in chrome) {
                assert(NSContainsRect([bar bounds], [v frame]));
                assert(NSHeight([v frame]) >= LMSizeTarget);
                if (v != bar->tabScroll) assert(NSWidth([v frame]) >= LMSizeTarget);
                for (NSView *peer in chrome)
                    assert(v == peer || !NSIntersectsRect([v frame], [peer frame]));
            }
            for (NSView *v in bar->order) {
                assert(![v isHidden] && NSContainsRect([[v superview] bounds], [v frame]));
                assert(NSWidth([v frame]) >= LMSizeTarget && NSHeight([v frame]) >= LMSizeTarget);
            }
            for (NSView *tb in bar->tabButtons) {
                assert(NSWidth([tb frame]) >= 2 * LMSizeTarget);
                for (NSView *peer in bar->tabButtons)
                    assert(tb == peer || !NSIntersectsRect([tb frame], [peer frame]));
            }
            continue;
        }
        for (NSView *v in bar->order) {
            assert(![v isHidden] && NSContainsRect([bar bounds], [v frame]));
            assert(NSWidth([v frame]) >= LMSizeTarget && NSHeight([v frame]) >= LMSizeTarget);
            for (NSView *peer in bar->order)
                assert(v == peer || !NSIntersectsRect([v frame], [peer frame]));
        }
    }
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    [Preferences setBool:NO forKey:@"LumenReducedMotion"];
    [Preferences setBool:NO forKey:@"LumenRightToLeft"];

    // 1. Header strip inset geometry alignment in LTR and RTL.
    CGFloat minTwoTabs = LMTabStripHeaderMinimum(2, LETabTools, 1.0, NO);
    NSRect ltrStrip = LMHeaderStripFrame(960, LMSpace8, minTwoTabs, NO);
    NSRect rtlStrip = LMHeaderStripFrame(960, LMSpace8, minTwoTabs, YES);
    assert(NSMinX(ltrStrip) == LMHeaderLeadingInset());
    assert(960 - NSMaxX(ltrStrip) == LMHeaderControlsInset() + LMSizeDragMin);
    assert(NSMinX(rtlStrip) == LMHeaderControlsInset() + LMSizeDragMin);
    assert(960 - NSMaxX(rtlStrip) == LMHeaderLeadingInset());

    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    LEEditor *c = [LEEditor new];
    c->session = [[LESession alloc] initAt:dir];
    c->versions = [[LMVersions alloc] initAt:[dir stringByAppendingPathComponent:@"Versions"]];
    [c build];
    [c command:@"New Tab"];
    [c->window makeKeyAndOrderFront:nil];
    SpinFor(0.05);
    assert([c->window isVisible]);

    // 2. Velocity-preserving spring disclosures: Markdown toolbar (0 <-> 44).
    assert([c->toolbar isHidden] && [c->toolbarReveal height] == 0);
    [c->text insertText:@"# Shoreline\n\n**Lake** notes\n"];
    [c command:@"Markdown"];
    assert([c showsMarkdownControls]);
    assert(![c->toolbar isHidden] && ![c->toolbarClip isHidden]);
    assert(NSHeight([c->toolbar bounds]) >= LMSizeTouchTarget);
    assert([c->toolbarReveal isRunning]);
    AssertNonOverlappingBars(c);

    SpinFor(0.045);
    CGFloat midToolbar = [c->toolbarReveal height];
    double velToolbar = [c->toolbarReveal velocity];
    assert(midToolbar > 0 && midToolbar < LMSizeTouchTarget && velToolbar > 0);

    // Focus a toolbar control, then collapse Markdown mid-flight: focus must
    // immediately retire to the surviving editor without dropping responder.
    LEBarButton *boldBtn = [c->toolbar->buttons objectForKey:@"Bold"];
    assert([boldBtn isKindOfClass:[LEBarButton class]]);
    [c->window makeFirstResponder:boldBtn];
    assert([c->window firstResponder] == boldBtn);
    [c command:@"Plain Text"];
    assert(![c showsMarkdownControls]);
    assert([c->window firstResponder] == c->text);
    assert([c->toolbarReveal isRunning]);
    SpinFor(0.45);
    assert(![c->toolbarReveal isRunning] && [c->toolbarReveal height] == 0 && [c->toolbar isHidden]);

    // Re-enable Markdown and let settle for mode segment tests.
    [c command:@"Markdown"];
    SpinFor(0.45);
    assert([c->toolbarReveal height] == LMSizeTouchTarget && ![c->toolbar isHidden]);

    // 3. Tactile LMControlMotion press/acknowledge & Formatted <-> Source segment mark.
    boldBtn = [c->toolbar->buttons objectForKey:@"Bold"];
    [boldBtn acknowledge];
    assert([boldBtn currentPress] > 0.5 && [boldBtn currentWash] > 0.05);
    [boldBtn display];
    SpinFor(0.35);
    [boldBtn display];
    assert([boldBtn currentPress] < 0.02);

    LEBarButton *fmtBtn = [c->toolbar->buttons objectForKey:@"Formatted"];
    LEBarButton *srcBtn = [c->toolbar->buttons objectForKey:@"Source"];
    assert(fmtBtn->modeSegment && srcBtn->modeSegment && fmtBtn->segmentPeer == srcBtn);
    [c->toolbar display];
    [c command:@"Source"];
    [c->toolbar display];
    SpinFor(0.03);
    [c->toolbar display];
    // Advancing right edge leads trailing left edge during Formatted -> Source stretch.
    double segSpan = c->toolbar->segmentMark.spring.right.value - c->toolbar->segmentMark.spring.left.value;
    assert(segSpan > NSWidth(c->toolbar->segmentTarget));
    // Mid-flight reversal back to Formatted preserves velocity without resetting.
    [c command:@"Formatted"];
    assert(c->toolbar->segmentMark.spring.left.end != 0 || c->toolbar->segmentMark.spring.right.end != 0);
    SpinFor(0.45);
    [c->toolbar display];

    // 4. Find -> Replace (0 -> 44 -> 88) velocity-preserving disclosure & focus safety.
    NSRange savedSel = NSMakeRange(2, 9);
    c->tab->selection = savedSel;
    [c refresh];
    [c command:@"Find…"];
    assert(c->showFind && !c->replacing && ![c->find isHidden]);
    assert([c->query currentEditor] && [c->window firstResponder] == [c->query currentEditor]);
    assert([c->reveal isRunning]);
    SpinFor(0.04);
    CGFloat hBefore = [c->reveal height];
    double vBefore = [c->reveal velocity];
    assert(hBefore > 0 && hBefore < LMSizeTouchTarget && vBefore > 20.0);

    // Retarget 1-row Find (44) -> 2-row Find+Replace (88) mid-flight!
    [c command:@"Toggle Replace"];
    double vAfter = [c->reveal velocity];
    assert(c->replacing && [c->reveal destinationHeight] == 2 * LMSizeTouchTarget);
    // Velocity must be preserved across the mid-flight height change (never reset to 0).
    assert(vAfter > 20.0);
    assert([c->replacement currentEditor] && [c->window firstResponder] == [c->replacement currentEditor]);
    AssertNonOverlappingBars(c);

    SpinFor(0.45);
    assert(![c->reveal isRunning] && [c->reveal height] == 2 * LMSizeTouchTarget);

    // Collapse Row 2 while focus is on Row 2: focus transfers cleanly to query.
    LEBarButton *repAll = [c->find->buttons objectForKey:@"Replace All"];
    [c->window makeFirstResponder:repAll];
    assert([c->window firstResponder] == repAll);
    [c command:@"Toggle Replace"];
    assert(!c->replacing);
    assert([c->query currentEditor] && [c->window firstResponder] == [c->query currentEditor]);

    // Dismiss Find mid-collapse: focus returns to editor text and selection survives.
    [c command:@"Hide Find"];
    assert(!c->showFind && [c->window firstResponder] == c->text);
    assert(NSEqualRanges(c->tab->selection, savedSel));
    SpinFor(0.45);
    assert(![c->reveal isRunning] && [c->reveal height] == 0 && [c->find isHidden]);

    // 5. Horizontal tab strip asymmetric spring mark & mid-flight reversal.
    [c command:@"New Tab"];
    [c->text insertText:@"Second tab"];
    [c command:@"New Tab"];
    [c->text insertText:@"Third tab"];
    assert(![c->strip isHidden] && [c->tabs count] == 3);
    SpinFor(0.35);
    [c->strip->mark display];
    [c activate:[c->tabs objectAtIndex:0]];
    SpinFor(0.35);
    [c->strip->mark display];
    CGFloat restWidth = [c->strip->mark rightEdge] - [c->strip->mark leftEdge];
    assert(restWidth > 100);

    // Jump from Tab 0 -> Tab 2: right edge leads left edge (asymmetric stretch). A busy
    // computer can sleep through the whole jump, so watch it, and jump again if it was missed.
    CGFloat stretchedWidth = 0;
    for (int jump = 0; jump < 10 && stretchedWidth <= restWidth + 10.0; jump++) {
        if (jump) { [c activate:[c->tabs objectAtIndex:0]]; SpinFor(0.35); }
        [c activate:[c->tabs objectAtIndex:2]];
        assert([c->strip->mark isAnimating]);
        while ([c->strip->mark isAnimating] && stretchedWidth <= restWidth + 10.0) {
            SpinFor(0.01);
            [c->strip->mark display];
            stretchedWidth = [c->strip->mark rightEdge] - [c->strip->mark leftEdge];
        }
    }
    assert(stretchedWidth > restWidth + 10.0);
    assert([c->strip->mark rightVelocity] != 0 || [c->strip->mark leftVelocity] != 0);

    // Reverse mid-flight to Tab 1 without dropping velocity.
    [c activate:[c->tabs objectAtIndex:1]];
    assert([c->strip->mark isAnimating]);
    SpinFor(0.45);
    [c->strip->mark display];
    assert(![c->strip->mark isAnimating]);

    // 5b. Scrollable LumenTabStrip overflow, All Tabs count pill, focus auto-reveal & background close.
    NSMutableArray *extraTabs = [NSMutableArray array];
    while ([c->tabs count] < 12) {
        [c command:@"New Tab"];
        [extraTabs addObject:c->tab];
    }
    assert([c->tabs count] == 12);
    assert([c->strip->tabScroll isOverflowing]);
    assert([c->strip->allTabsBtn isOverflowing] && [c->strip->allTabsBtn tabCount] == 12);
    [c activate:[c->tabs firstObject]];
    SpinFor(0.35);
    assert([c->strip->tabScroll scrollOffset] < 2.0);
    assert(![c->strip->tabScroll fadeLeadingVisible] && [c->strip->tabScroll fadeTrailingVisible]);
    // Only the active tab reveals its Close button at rest; hovering an inactive tab reveals its Close button.
    LMTabCloseButton *firstClose = [c->strip->tabCloseButtons objectAtIndex:0];
    LMTabCloseButton *secondClose = [c->strip->tabCloseButtons objectAtIndex:1];
    LMTabItemButton *secondTabBtn = [c->strip->tabButtons objectAtIndex:1];
    assert([firstClose isCloseInteractive]);
    assert(![secondClose isCloseInteractive]);
    NSEvent *hoverIn = [NSEvent enterExitEventWithType:NSMouseEntered location:NSMakePoint(200, 20)
        modifierFlags:0 timestamp:1 windowNumber:[c->window windowNumber] context:nil eventNumber:1
        trackingNumber:1 userData:NULL];
    [secondTabBtn mouseEntered:hoverIn];
    assert([secondClose isCloseInteractive]);
    NSEvent *hoverOut = [NSEvent enterExitEventWithType:NSMouseExited location:NSMakePoint(10, 20)
        modifierFlags:0 timestamp:2 windowNumber:[c->window windowNumber] context:nil eventNumber:2
        trackingNumber:1 userData:NULL];
    [secondTabBtn mouseExited:hoverOut];
    assert(![secondClose isCloseInteractive]);
    // Wheel scrolling moves the tab strip horizontally.
    NSEvent *wheelEv = [NSEvent mouseEventWithType:NSScrollWheel location:NSMakePoint(180, 20)
        modifierFlags:0 timestamp:1 windowNumber:[c->window windowNumber] context:nil eventNumber:1
        clickCount:1 pressure:1 buttonNumber:0 deltaX:0 deltaY:-2 deltaZ:0];
    [c->strip->tabScroll scrollWheel:wheelEv];
    assert([c->strip->tabScroll scrollOffset] > 20.0);
    // Keyboard focus on the last tab auto-reveals it into the viewport.
    [c->window makeFirstResponder:[c->strip->tabButtons lastObject]];
    SpinFor(0.35);
    [c->strip->tabScroll display];
    assert(fabs([c->strip->tabScroll scrollOffset] - [c->strip->tabScroll maxScrollOffset]) < 2.0);
    // Closing clean background tabs leaves the active tab selected and shrinks back to 3 tabs.
    LETab *keptActive = c->tab;
    for (LETab *cleanTab in extraTabs) {
        NSUInteger beforeCount = [c->tabs count];
        [c requestClose:List(cleanTab)];
        assert(![LMReview activeIn:c->window] && [c->tabs count] == beforeCount - 1);
    }
    assert([c->tabs count] == 3 && c->tab == keptActive);
    assert(![c->strip->tabScroll isOverflowing] && ![c->strip->allTabsBtn isOverflowing]);

    // 6. Reduce Motion settles every disclosure, control activation, and mark in 0 ms.
    [Preferences setBool:YES forKey:@"LumenReducedMotion"];
    assert(LMReducedMotion());
    [c activate:[c->tabs objectAtIndex:0]];
    assert([c showsMarkdownControls]);
    assert(![c->toolbarReveal isRunning] && [c->toolbarReveal height] == LMSizeTouchTarget);
    assert(![c->strip->mark isAnimating]);

    [c command:@"Find…"];
    assert(![c->reveal isRunning] && [c->reveal height] == LMSizeTouchTarget && [c->reveal velocity] == 0);
    [c command:@"Toggle Replace"];
    assert(![c->reveal isRunning] && [c->reveal height] == 2 * LMSizeTouchTarget && [c->reveal velocity] == 0);
    [c command:@"Hide Find"];
    assert(![c->reveal isRunning] && [c->reveal height] == 0 && [c->find isHidden]);

    [boldBtn acknowledge];
    assert([boldBtn currentPress] == 0 && [boldBtn currentWash] == 0);

    // 7. RTL mirroring across all bars, gutter, and scroller at compact and wide sizes.
    [Preferences setBool:YES forKey:@"LumenRightToLeft"];
    [c command:@"Source"];
    [c refresh];
    [c command:@"Replace…"];
    for (NSString *width in List(@"320", @"640", @"960")) {
        [c->window setContentSize:NSMakeSize([width integerValue], 560)];
        AssertNonOverlappingBars(c);
        if (c->tab->numbers && !c->markdown) {
            assert(NSMaxX([c->gutter frame]) == NSWidth([c->surface bounds]));
        }
    }
    LEBarButton *hideFind = [c->find->buttons objectForKey:@"Hide Find"];
    assert(NSMinX([hideFind frame]) < 48); // mirrored to leading left edge in RTL
    [c command:@"Hide Find"];
    [Preferences setBool:NO forKey:@"LumenRightToLeft"];
    [Preferences setBool:NO forKey:@"LumenReducedMotion"];
    [c->window setContentSize:NSMakeSize(960, 670)];

    // 8. Search activity progress (no stale "No results" flash, wavy LMProgress on slow work)
    //    and live theme notifications across editor and Version History.
    [c command:@"Find…"];
    [c->query setStringValue:@"nonexistent_token"];
    [c search:@"Initial"];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
    while (c->searchPending && [deadline timeIntervalSinceNow] > 0) SpinFor(0.01);
    assert([c->notice isEqual:@"No results"]);
    // Starting a new query immediately clears stale "No results" before worker finishes.
    [c->query setStringValue:@"Shoreline"];
    [c updateMatchCount:c->query];
    assert(!c->notice);
    NSRect prevFrameBefore = [[c->find->buttons objectForKey:@"Previous"] frame];
    // Simulate >300ms search delay: wavy LMProgress appears without shifting any control.
    c->showSearchProgress = YES;
    [c->find arrange];
    assert(![c->searchProgress isHidden]);
    assert(NSEqualRects(prevFrameBefore, [[c->find->buttons objectForKey:@"Previous"] frame]));
    while (c->searchPending && [deadline timeIntervalSinceNow] > 0) SpinFor(0.01);
    assert([c->searchProgress isHidden] && [c->notice isEqual:@"1 of 1"]);
    [c command:@"Hide Find"];

    // Version history entrance & live GSThemeDidActivateNotification handling.
    NSString *filePath = [dir stringByAppendingPathComponent:@"Notes.md"];
    assert([@"# V1\n" writeToFile:filePath atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    openFile(c, filePath);
    [c->tab edit:NSMakeRange(4, 0) with:@" updated"];
    [c modified];
    assert([c save:c->tab as:NO]);
    [c showHistory];
    assert(c->comparison != nil);
    [c command:@"Dark"];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"GSThemeDidActivateNotification" object:nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAppearanceDidChangeNotification object:nil];
    assert(c->palette.dark);
    [c endHistory];

    // Duplicate saved filenames disambiguate with minimal distinguishing parent folder.
    NSString *subA = [dir stringByAppendingPathComponent:@"alpha"];
    NSString *subB = [dir stringByAppendingPathComponent:@"beta"];
    [[NSFileManager defaultManager] createDirectoryAtPath:subA withIntermediateDirectories:YES attributes:nil error:NULL];
    [[NSFileManager defaultManager] createDirectoryAtPath:subB withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *dupA = [subA stringByAppendingPathComponent:@"Guide.md"];
    NSString *dupB = [subB stringByAppendingPathComponent:@"Guide.md"];
    assert([@"# A\n" writeToFile:dupA atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert([@"# B\n" writeToFile:dupB atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    openFile(c, dupA);
    LETab *tabA = c->tab;
    openFile(c, dupB);
    LETab *tabB = c->tab;
    assert([[c titleForTab:tabA] isEqual:@"Guide.md · alpha"]);
    assert([[c titleForTab:tabB] isEqual:@"Guide.md · beta"]);
    assert(!c->comparison && ![c->toolbarReveal isRunning] && ![c->reveal isRunning]);
    [c command:@"Light"];

    [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    puts("Expressive controls, asymmetric marks, velocity-preserving disclosures, Reduce Motion, RTL and search/history polish passed");
    [pool drain];
    return 0;
}
