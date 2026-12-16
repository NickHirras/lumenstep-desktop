// SPDX-License-Identifier: GPL-2.0-or-later
// AppKit UI tests for LTWindowController tab & header status indicators
// (green active, red elevated, gray exited) under Xvfb.
#import <AppKit/AppKit.h>
#import "../LTWindow.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>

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

static void sampleViewPixel(NSView *view, NSInteger x, NSInteger y,
                            CGFloat *r, CGFloat *g, CGFloat *b) {
    [view display];
    [view lockFocus];
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithFocusedViewRect:[view bounds]];
    [view unlockFocus];
    *r = *g = *b = -1.0;
    if (rep && x >= 0 && y >= 0 && x < [rep pixelsWide] && y < [rep pixelsHigh]) {
        NSColor *c = [[rep colorAtX:x y:y] colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
        CGFloat a = 0;
        [c getRed:r green:g blue:b alpha:&a];
    }
    [rep release];
}

static BOOL isGreenish(CGFloat r, CGFloat g, CGFloat b) {
    return (g > r + 0.15 && g > b + 0.05);
}

static BOOL isReddish(CGFloat r, CGFloat g, CGFloat b) {
    return (r > g + 0.18 && r > b + 0.12);
}

static BOOL isGrayish(CGFloat r, CGFloat g, CGFloat b) {
    return (r > 0.45 && g > 0.45 && b > 0.45 &&
            fabs(r - g) < 0.12 && fabs(g - b) < 0.16 && fabs(r - b) < 0.20);
}

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [NSApplication sharedApplication];

    LTWindowController *ctrl = [[LTWindowController alloc] initWithDelegate:nil];
    LTWindow *win = [ctrl window];
    [ctrl showWindow];
    [ctrl layoutViews];

    NSView *surface = [win contentView];
    NSView *tabStrip = nil;
    for (NSView *sub in [surface subviews]) {
        if ([[sub className] isEqualToString:@"LTTabStripView"]) {
            tabStrip = sub;
            break;
        }
    }
    LT_ASSERT(tabStrip != nil, "Expected LTTabStripView subview in terminal window");
    if (!tabStrip) {
        [ctrl release];
        [pool release];
        return 1;
    }

    // Center of first tab's status dot: tab starts at x=8, dot at x=8+11..+18 (center 22),
    // tabStrip height=38, tab rect y=4..34 -> dot center y=19.
    NSInteger tab0DotX = 22;
    NSInteger tabDotY = 19;

    // Header capsule dot (standalone header height=48, width=980):
    // leftBound=182, rightBound=980-232=748, avail=566, pillW=340,
    // pillX = 182 + floor((566-340)/2) = 295, pillY = floor((48-28)/2) = 10,
    // dot at (pillX + 10, pillY + 10.5, 7, 7) -> center (308, 24).
    NSInteger headerDotX = 308;
    NSInteger headerDotY = 24;

    LTTerminalTab *tab0 = [ctrl activeTab];
    LT_ASSERT(tab0 != nil, "Expected initial active tab");

    CGFloat r, g, b;

    // 1. Active normal running tab -> green dot in tab strip and header capsule
    [tab0 setExited:NO];
    [tab0 setElevated:NO];
    sampleViewPixel(tabStrip, tab0DotX, tabDotY, &r, &g, &b);
    LT_ASSERT(isGreenish(r, g, b),
              "Expected active normal tab dot to be green, got (%.2f,%.2f,%.2f)", r, g, b);
    sampleViewPixel(surface, headerDotX, headerDotY, &r, &g, &b);
    LT_ASSERT(isGreenish(r, g, b),
              "Expected active normal header dot to be green, got (%.2f,%.2f,%.2f)", r, g, b);

    // 2. Active elevated tab -> red dot in tab strip and header capsule
    [tab0 setElevated:YES];
    sampleViewPixel(tabStrip, tab0DotX, tabDotY, &r, &g, &b);
    LT_ASSERT(isReddish(r, g, b),
              "Expected active elevated tab dot to be red, got (%.2f,%.2f,%.2f)", r, g, b);
    sampleViewPixel(surface, headerDotX, headerDotY, &r, &g, &b);
    LT_ASSERT(isReddish(r, g, b),
              "Expected active elevated header dot to be red, got (%.2f,%.2f,%.2f)", r, g, b);

    // 3. Inactive elevated tab + active normal tab -> tab 0 muted red, tab 1 & header green
    [ctrl newTab:nil];
    LT_ASSERT([[ctrl tabs] count] == 2, "Expected 2 tabs");
    LTTerminalTab *tab1 = [[ctrl tabs] objectAtIndex:1];
    [tab0 setExited:NO];
    [tab0 setElevated:YES];
    [tab1 setExited:NO];
    [tab1 setElevated:NO];
    [ctrl selectTabAtIndex:1];

    // With 2 tabs in 980px width, tabW is capped at 240.0 -> tab 1 starts at x = 8 + 240 = 248.
    NSInteger tab1DotX = 248 + 14;
    sampleViewPixel(tabStrip, tab0DotX, tabDotY, &r, &g, &b);
    LT_ASSERT(isReddish(r, g, b),
              "Expected inactive elevated tab 0 dot to be muted red, got (%.2f,%.2f,%.2f)", r, g, b);
    sampleViewPixel(tabStrip, tab1DotX, tabDotY, &r, &g, &b);
    LT_ASSERT(isGreenish(r, g, b),
              "Expected active normal tab 1 dot to be green, got (%.2f,%.2f,%.2f)", r, g, b);
    sampleViewPixel(surface, headerDotX, headerDotY, &r, &g, &b);
    LT_ASSERT(isGreenish(r, g, b),
              "Expected header dot to match active normal tab 1 (green), got (%.2f,%.2f,%.2f)", r, g, b);

    // 4. Exited tab takes precedence -> gray dot even if elevated flag was set
    [tab1 setExited:YES];
    [tab1 setElevated:YES];
    sampleViewPixel(tabStrip, tab1DotX, tabDotY, &r, &g, &b);
    LT_ASSERT(isGrayish(r, g, b),
              "Expected exited tab dot to be gray, got (%.2f,%.2f,%.2f)", r, g, b);
    sampleViewPixel(surface, headerDotX, headerDotY, &r, &g, &b);
    LT_ASSERT(isGrayish(r, g, b),
              "Expected exited header dot to be gray, got (%.2f,%.2f,%.2f)", r, g, b);

    // Split just the active pane. Focus, keyboard cycling and the restored
    // split tree must agree on which shell receives input.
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
    [ctrl nextPane:nil];
    LT_ASSERT([ctrl activeTerminalView] == first, "Cycle wraps around nested split");
    [win makeFirstResponder:right];
    LT_ASSERT([ctrl activeTerminalView] == right, "Mouse focus changes the active shell");
    [ctrl selectPreviousTab:nil];
    [ctrl selectNextTab:nil];
    LT_ASSERT([win firstResponder] == right, "Switching tabs preserves pane focus");
    NSDictionary *layout = [ctrl workspaceLayout];
    LTWindowController *restored = [[LTWindowController alloc] initWithDelegate:nil];
    [restored restoreWorkspaceLayout:layout reconnect:NO];
    [restored showWindow];
    NSArray *panes = [[restored activeTab] allTerminalViews];
    LT_ASSERT([restored activeIndex] == 1 && [panes count] == 3, "Restored both tabs and nested panes");
    if ([panes count] == 3) {
        LTTerminalView *focused = [restored activeTerminalView];
        LT_ASSERT(focused == [panes objectAtIndex:1], "Restored active pane");
        LT_ASSERT([(NSSplitView *)[[panes objectAtIndex:0] superview] isVertical] && ![(NSSplitView *)[focused superview] isVertical],
                  "Restored both split directions");
        [focused stopShell];
        [restored closePane:nil];
        LT_ASSERT([[[restored activeTab] allTerminalViews] count] == 2 &&
                  [restored activeTerminalView] == [panes objectAtIndex:2],
                  "Closing a pane expands and focuses its sibling");
    }
    [restored stopAllSessions];
    [restored release];
    [ctrl stopAllSessions];
    [ctrl release];

    printf("LTWindow indicator tests complete: %d passed, %d failed\n", gPassed, gFailed);
    [pool release];
    return (gFailed == 0) ? 0 : 1;
}
