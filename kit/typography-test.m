// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenBar.inc>
#import <LumenStep/LumenSegments.inc>
#import <LumenStep/LumenTabStrip.inc>
#import <LumenStep/LumenTabSidebar.inc>
#import <LumenStep/LumenTransport.inc>
#import <LumenStep/LumenProgress.inc>
#include <assert.h>
#include <math.h>
#include <stdio.h>

@interface TYPHost : NSObject <LMTabSidebarDelegate>
@end
@implementation TYPHost
- (void)newTab:(id)sender { (void)sender; }
- (void)selectTabID:(NSInteger)key { (void)key; }
- (void)closeTabID:(NSInteger)key { (void)key; }
- (void)tabSidebarLayoutChanged:(LMTabSidebar *)sidebar { (void)sidebar; }
@end

static void assertTabularEq(NSString *a, NSString *b, NSDictionary *attrs, const char *label) {
    CGFloat wa = LMMeasureTabularString(a, attrs).width;
    CGFloat wb = LMMeasureTabularString(b, attrs).width;
    if (wa != wb) {
        fprintf(stderr, "Tabular width mismatch for %s: '%s'=%.4f vs '%s'=%.4f\n",
                label, [a UTF8String], wa, [b UTF8String], wb);
        assert(wa == wb);
    }
}

static void testOpticalAndWeightResolution(void) {
    assert(LMTypeOpticalDisplayMin == 20);
    assert(LMSizeOpticalDisplayMin == 20);
    assert(LMTypeMediumWeight == 500);
    assert(LMTypeRegularWeight == 400);
    assert(LMTypeSemiBoldWeight == 600);
    assert(LMTypeBoldWeight == 700);

    BOOL hasFlexRegular = ([NSFont fontWithName:@"GoogleSansFlex-Regular" size:14.0] != nil);
    BOOL hasGoogleSansFlexDisplay = ([NSFont fontWithName:@"GoogleSansFlexDisplay-Regular" size:24.0] != nil);

    NSFont *f14_400 = LMFontWeight(14.0, LMTypeRegularWeight);
    NSFont *f14_500 = LMFontWeight(14.0, LMTypeMediumWeight);
    NSFont *f14_600 = LMFontWeight(14.0, LMTypeSemiBoldWeight);
    NSFont *f14_700 = LMFontWeight(14.0, LMTypeBoldWeight);
    NSFont *f19_600 = LMFontWeight(19.0, LMTypeSemiBoldWeight);
    NSFont *f20_400 = LMFontWeight(20.0, LMTypeRegularWeight);
    NSFont *f20_500 = LMFontWeight(20.0, LMTypeMediumWeight);
    NSFont *f20_600 = LMFontWeight(20.0, LMTypeSemiBoldWeight);
    NSFont *f24_600 = LMFontWeight(24.0, LMTypeSemiBoldWeight);
    NSFont *f52_600 = LMFontWeight(52.0, LMTypeSemiBoldWeight);
    NSFont *f52_700 = LMFontWeight(52.0, LMTypeBoldWeight);

    assert(f14_400 && f14_500 && f14_600 && f14_700);
    assert(f19_600 && f20_400 && f20_500 && f20_600 && f24_600 && f52_600 && f52_700);

    // LMFont delegates cleanly to LMFontWeight(size, bold ? 600 : 400)
    assert([[LMFont(14.0, NO) fontName] isEqual:[f14_400 fontName]]);
    assert([[LMFont(14.0, YES) fontName] isEqual:[f14_600 fontName]]);
    assert([[LMFont(24.0, YES) fontName] isEqual:[f24_600 fontName]]);

    if (getenv("LUMEN_REQUIRE_FONTS")) {
        assert(hasFlexRegular && hasGoogleSansFlexDisplay);
        assert([[LMCodeFont(14, NO) fontName] isEqual:@"GeistMono-Regular"]);
        assert([[LMCodeFont(14, YES) fontName] isEqual:@"GeistMono-Bold"]);
        assert([[LMItalicFont(14, YES) fontName] isEqual:@"GoogleSansFlex-SemiBoldItalic"]);
    }
    if (hasFlexRegular) {
        assert([[f14_400 familyName] isEqual:@"Google Sans Flex"]);
        assert([[f19_600 familyName] isEqual:@"Google Sans Flex"]);
        assert(![[f14_400 fontName] isEqual:[f14_500 fontName]]);
        assert(![[f14_500 fontName] isEqual:[f14_600 fontName]]);
        assert(![[f14_600 fontName] isEqual:[f14_700 fontName]]);
        assert([[f14_400 fontName] isEqual:@"GoogleSansFlex-Regular"]);
        assert([[f14_500 fontName] isEqual:@"GoogleSansFlex-Medium"]);
        assert([[f14_600 fontName] isEqual:@"GoogleSansFlex-SemiBold"]);
        assert([[f14_700 fontName] isEqual:@"GoogleSansFlex-Bold"]);
    }
    if (hasGoogleSansFlexDisplay) {
        assert([[f20_400 familyName] isEqual:@"Google Sans Flex Display"]);
        assert([[f24_600 familyName] isEqual:@"Google Sans Flex Display"]);
        assert([[f52_600 familyName] isEqual:@"Google Sans Flex Display"]);
        assert(![[f19_600 familyName] isEqual:[f20_600 familyName]]);
        assert(![[f20_400 fontName] isEqual:[f20_500 fontName]]);
        assert(![[f20_500 fontName] isEqual:[f20_600 fontName]]);
        assert(![[f52_600 fontName] isEqual:[f52_700 fontName]]);
        assert([[f20_400 fontName] isEqual:@"GoogleSansFlexDisplay-Regular"]);
        assert([[f20_500 fontName] isEqual:@"GoogleSansFlexDisplay-Medium"]);
        assert([[f20_600 fontName] isEqual:@"GoogleSansFlexDisplay-SemiBold"]);
        assert([[f52_700 fontName] isEqual:@"GoogleSansFlexDisplay-Bold"]);
    }

    // LMStableTextWidth is always >= every weight <= maxWeight
    NSString *sample = @"Underline";
    CGFloat stable = LMStableTextWidth(sample, 14.0, LMTypeSemiBoldWeight);
    for (int w = 400; w <= 600; w += 100) {
        NSDictionary *a = [NSDictionary dictionaryWithObject:LMFontWeight(14.0, w)
                                                      forKey:NSFontAttributeName];
        assert(stable >= ceil([sample sizeWithAttributes:a].width));
    }
}

static void testZeroJitterControls(NSWindow *win) {
    LMPalette pal = LMPaletteCurrent();
    NSView *root = [win contentView];

    // 1. LMBarButton weight transitions & zero-jitter sizing
    LMBarButton *btn = [[LMBarButton alloc] initWithFrame:NSMakeRect(10, 10, 120, LMSizeControl)];
    [btn setIcon:LMIconSliders];
    [btn configure:@"Underline" label:@"Underline" selected:NO palette:pal];
    [btn sizeToFit];
    [root addSubview:btn];
    CGFloat restW = NSWidth([btn frame]);
    assert([btn effectiveFontWeight] == LMTypeRegularWeight);

    NSEvent *enter = [NSEvent enterExitEventWithType:NSMouseEntered location:NSMakePoint(20, 20)
        modifierFlags:0 timestamp:0 windowNumber:[win windowNumber] context:nil eventNumber:1
        trackingNumber:1 userData:NULL];
    NSEvent *exit = [NSEvent enterExitEventWithType:NSMouseExited location:NSMakePoint(200, 200)
        modifierFlags:0 timestamp:0 windowNumber:[win windowNumber] context:nil eventNumber:2
        trackingNumber:1 userData:NULL];
    [btn mouseEntered:enter];
    assert([btn effectiveFontWeight] == LMTypeMediumWeight);
    assert([btn fittingSize].width == restW);
    [btn display];

    [btn configure:@"Underline" label:@"Underline" selected:YES palette:pal];
    assert([btn effectiveFontWeight] == LMTypeSemiBoldWeight);
    assert(NSWidth([btn frame]) == restW);
    assert([btn fittingSize].width == restW);
    [btn display];

    [btn mouseExited:exit];
    [btn configure:@"Underline" label:@"Underline" selected:NO palette:pal];
    assert([btn effectiveFontWeight] == LMTypeRegularWeight);
    assert(NSWidth([btn frame]) == restW);

    // 2. LMButtonGroup (both equalWidths=YES and equalWidths=NO)
    NSArray *labels = [NSArray arrayWithObjects:@"Bold", @"Italic", @"Underline", @"Code", nil];
    for (int eq = 0; eq <= 1; eq++) {
        LMButtonGroup *group = [[LMButtonGroup alloc] initWithFrame:NSMakeRect(10, 56, 360, LMSizeControl)
            labels:labels target:nil action:NULL];
        [group setToggleable:YES];
        [group setEqualWidths:(eq == 1)];
        [root addSubview:group];
        CGFloat fitBefore = [group fittingSize].width;
        CGFloat widthsBefore[4];
        for (NSUInteger i = 0; i < 4; i++) widthsBefore[i] = NSWidth([[group buttonAtIndex:i] frame]);

        [group setSelected:YES atIndex:0];
        [group setSelected:YES atIndex:2];
        assert([group fittingSize].width == fitBefore);
        for (NSUInteger i = 0; i < 4; i++) {
            assert(NSWidth([[group buttonAtIndex:i] frame]) == widthsBefore[i]);
            [[group buttonAtIndex:i] display];
        }
        assert([[group buttonAtIndex:0] effectiveFontWeight] == LMTypeSemiBoldWeight);
        assert([[group buttonAtIndex:1] effectiveFontWeight] == LMTypeRegularWeight);

        [group setSelected:NO atIndex:0];
        [group setSelected:YES atIndex:1];
        [group setSelected:NO atIndex:2];
        [group setSelected:YES atIndex:3];
        assert([group fittingSize].width == fitBefore);
        for (NSUInteger i = 0; i < 4; i++) {
            assert(NSWidth([[group buttonAtIndex:i] frame]) == widthsBefore[i]);
        }
        [group removeFromSuperview];
        [group release];
    }

    // 3. LMSplitButton fitting width stays identical across primary/outlined/tonal & open
    LMSplitButton *split = [[LMSplitButton alloc] initWithFrame:NSMakeRect(10, 100, 140, LMSizeControl)
        title:@"Export" target:nil action:NULL];
    [root addSubview:split];
    CGFloat splitFit = [split fittingSize].width;
    CGFloat primW = NSWidth([[split primaryButton] frame]);
    CGFloat menuW = NSWidth([[split menuButton] frame]);
    [split setPrimary:YES];
    assert([split fittingSize].width == splitFit);
    assert(NSWidth([[split primaryButton] frame]) == primW);
    assert(NSWidth([[split menuButton] frame]) == menuW);
    [split setTonal:YES];
    assert([split fittingSize].width == splitFit);
    [split setOutlined:YES];
    assert([split fittingSize].width == splitFit);
    [split removeFromSuperview];
    [split release];

    // 4. LMSegments frame widths and fittingSize stay identical on selection toggle
    LMSegments *segs = [[LMSegments alloc] initWithFrame:NSMakeRect(10, 142, 300, LMSizeControl)
        labels:[NSArray arrayWithObjects:@"Day", @"Week", @"Month", nil] target:nil action:NULL];
    [root addSubview:segs];
    CGFloat segFit = [segs fittingSize].width;
    CGFloat segW[3];
    for (int i = 0; i < 3; i++) segW[i] = NSWidth([[segs buttonAtIndex:i] frame]);
    for (int sel = 0; sel < 3; sel++) {
        [segs setSelectedIndex:sel];
        assert([segs fittingSize].width == segFit);
        for (int i = 0; i < 3; i++) {
            assert(NSWidth([[segs buttonAtIndex:i] frame]) == segW[i]);
            [[segs buttonAtIndex:i] display];
        }
    }
    [segs removeFromSuperview];
    [segs release];

    // 5. LMTabItemButton frame width stays identical across selection & hover
    LMTabItemButton *tab = [[LMTabItemButton alloc] initWithFrame:NSMakeRect(10, 184, 180, LMSizeControl)];
    [tab configure:@"Architecture.md" label:@"Architecture.md" selected:NO palette:pal];
    [root addSubview:tab];
    CGFloat tabW = NSWidth([tab frame]);
    [tab display];
    [tab mouseEntered:enter];
    assert(NSWidth([tab frame]) == tabW);
    [tab display];
    [tab configure:@"Architecture.md" label:@"Architecture.md" selected:YES palette:pal];
    assert(NSWidth([tab frame]) == tabW);
    [tab display];
    [tab removeFromSuperview];
    [tab release];

    // 6. LMTabSidebar search result title draws cleanly across weights
    TYPHost *host = [[TYPHost alloc] init];
    LMTabSidebar *sidebar = [[LMTabSidebar alloc] initWithOwner:host];
    [root addSubview:sidebar];
    [sidebar setIDs:[NSArray arrayWithObjects:[NSNumber numberWithInt:1], [NSNumber numberWithInt:2], nil]
             titles:[NSArray arrayWithObjects:@"Notes", @"Report", nil]
           selected:1];
    [sidebar layoutIn:NSMakeRect(0, 0, 440, 320) minimumPage:160];
    [sidebar display];
    [sidebar removeFromSuperview];
    [sidebar release];
    [host release];

    [btn removeFromSuperview];
    [btn release];
}

static void testTabularNumerals(NSWindow *win) {
    CGFloat sizes[] = { 12.0, 14.0, 24.0, 52.0 };
    for (size_t i = 0; i < sizeof(sizes) / sizeof(sizes[0]); i++) {
        NSFont *font = LMFontWeight(sizes[i], (sizes[i] >= 20.0) ? LMTypeSemiBoldWeight : LMTypeRegularWeight);
        NSDictionary *attrs = [NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName];
        assert(LMTabularDigitAdvance(font) > 0.0);
        assertTabularEq(@"11:11", @"88:88", attrs, "clock mm:ss");
        assertTabularEq(@"11:11.1", @"88:88.8", attrs, "clock mm:ss.d");
        assertTabularEq(@"1%", @"9%", attrs, "single-digit percent");
        assertTabularEq(@"11%", @"88%", attrs, "two-digit percent");
        assertTabularEq(@"Import · 11 of 100", @"Import · 88 of 100", attrs, "transfer status");
        assert(LMMeasurePlaybackClock(671, font).width == LMMeasurePlaybackClock(3538, font).width);
    }

    // LMFitTabular respects width bounds
    NSDictionary *a14 = [NSDictionary dictionaryWithObject:LMFontWeight(14.0, LMTypeRegularWeight)
                                                    forKey:NSFontAttributeName];
    NSString *longStr = @"Copying 888 of 999 files to backup";
    NSString *fitted = LMFitTabular(longStr, 120.0, a14);
    assert(LMMeasureTabularString(fitted, a14).width <= 120.01);

    // LMTabOverflowButton width is identical for "11" and "88"
    LMTabOverflowButton *overflow = [[LMTabOverflowButton alloc] initWithFrame:NSMakeRect(0, 0, 48, LMSizeTarget)];
    [overflow configureTabCount:11 overflowing:YES active:NO palette:LMPaletteCurrent() textScale:1.0];
    CGFloat w11 = [overflow preferredWidthForScale:1.0];
    [overflow configureTabCount:88 overflowing:YES active:NO palette:LMPaletteCurrent() textScale:1.0];
    CGFloat w88 = [overflow preferredWidthForScale:1.0];
    assert(w11 == w88);
    [overflow release];

    // Exercise actual drawing of tabular readouts, level slider, and transfer status
    NSImage *canvas = [[NSImage alloc] initWithSize:NSMakeSize(300, 80)];
    [canvas lockFocus];
    LMDrawTabularString(@"11:11.1", NSMakePoint(4, 4), a14);
    LMDrawTabularString(@"88:88.8", NSMakePoint(4, 28), a14);
    LMDrawPlaybackClock(671, NSMakePoint(120, 4), a14);
    [canvas unlockFocus];
    [canvas release];

    LMLevelSlider *level = [[LMLevelSlider alloc] initWithFrame:NSMakeRect(10, 224, 220, 36)];
    [[win contentView] addSubview:level];
    [level displayLevel:11 muted:NO identity:@"out-1"];
    [level display];
    [level displayLevel:88 muted:NO identity:@"out-1"];
    [level display];
    [level removeFromSuperview];
    [level release];

    LMTransferStatus *status = [[LMTransferStatus alloc] initWithFrame:NSMakeRect(10, 264, 240, 24)];
    [[win contentView] addSubview:status];
    [status setOperation:@"Import" completed:11 total:100];
    [status display];
    [status setOperation:@"Import" completed:88 total:100];
    [status display];
    [status removeFromSuperview];
    [status release];
}

static void testThemeOverrides(NSWindow *win) {
    NSView *root = [win contentView];
    BOOL hasGoogleSansFlexDisplay = ([NSFont fontWithName:@"GoogleSansFlexDisplay-Regular" size:24.0] != nil);

    // Theme upgrades >= 20pt system/Google Sans Flex NSTextField fonts to Google Sans Flex Display,
    // while leaving custom monospace fonts untouched.
    NSTextField *heading = [[NSTextField alloc] initWithFrame:NSMakeRect(10, 296, 260, 32)];
    [heading setFont:[NSFont boldSystemFontOfSize:24.0]];
    [heading setStringValue:@"Optical title"];
    [root addSubview:heading];
    if (hasGoogleSansFlexDisplay) {
        assert([[[heading font] familyName] isEqual:@"Google Sans Flex Display"]);
    }

    NSTextField *mono = [[NSTextField alloc] initWithFrame:NSMakeRect(10, 330, 260, 32)];
    NSFont *monoFont = [NSFont userFixedPitchFontOfSize:24.0];
    [mono setFont:monoFont];
    [root addSubview:mono];
    assert([[[mono font] familyName] isEqual:[monoFont familyName]]);

    // Exercise themed NSButton and NSSegmentedControl drawing & zero-jitter cellSize
    NSButton *b = [[NSButton alloc] initWithFrame:NSMakeRect(10, 366, 120, LMSizeControl)];
    [b setTitle:@"Underline"];
    [b setButtonType:NSPushOnPushOffButton];
    [b setFont:LMFontWeight(LMTypeActionSize, LMTypeRegularWeight)];
    [root addSubview:b];
    NSSize offSize = [[b cell] cellSize];
    [b setState:NSOnState];
    NSSize onSize = [[b cell] cellSize];
    assert(offSize.width == onSize.width);
    [b display];

    NSSegmentedControl *sc = [[NSSegmentedControl alloc] initWithFrame:NSMakeRect(140, 366, 220, LMSizeControl)];
    [sc setSegmentCount:3];
    [sc setLabel:@"Day" forSegment:0];
    [sc setLabel:@"Week" forSegment:1];
    [sc setLabel:@"Month" forSegment:2];
    [sc setFont:LMFontWeight(LMTypeActionSize, LMTypeRegularWeight)];
    [sc setSelectedSegment:1];
    [root addSubview:sc];
    [sc display];

    [sc removeFromSuperview]; [sc release];
    [b removeFromSuperview]; [b release];
    [mono removeFromSuperview]; [mono release];
    [heading removeFromSuperview]; [heading release];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 440, 440)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [win setReleasedWhenClosed:NO];
    [win orderFront:nil];

    testOpticalAndWeightResolution();
    testZeroJitterControls(win);
    testTabularNumerals(win);
    testThemeOverrides(win);

    [win close];
    [win release];
    [pool drain];
    puts("LumenKit optical typography, zero-jitter sizing and tabular numeral tests passed");
    return 0;
}
