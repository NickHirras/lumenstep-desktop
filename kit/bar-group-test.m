// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenBar.inc>
#import <LumenStep/LumenAccessibleCollection.h>
#include <assert.h>
#include <math.h>
#include <stdio.h>

@interface LMRTLHostView : NSView
@end
@interface LMBarButton (LMBGTestExpanded)
- (BOOL)accessibilityExpanded;
@end
@implementation LMRTLHostView
- (BOOL)isFlipped { return YES; }
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return NSUserInterfaceLayoutDirectionRightToLeft;
}
@end

@interface LMBGTarget : NSObject <LMSplitButtonMenuProvider> {
@public
    int primaryCalls;
    int menuProviderCalls;
    int groupCalls;
    int itemCalls;
    NSInteger lastGroupIndex;
    id lastSender;
}
@end

@implementation LMBGTarget
- (void)primaryAction:(id)sender {
    primaryCalls++;
    lastSender = sender;
}
- (void)groupAction:(id)sender {
    groupCalls++;
    lastGroupIndex = [sender activatedIndex];
    lastSender = sender;
}
- (void)itemAction:(id)sender {
    itemCalls++;
    lastSender = sender;
}
- (NSMenu *)menuForSplitButton:(LMSplitButton *)splitButton {
    menuProviderCalls++;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Split Options"] autorelease];
    NSMenuItem *first = [menu addItemWithTitle:@"Build" action:@selector(primaryAction:) keyEquivalent:@""];
    [first setTarget:self];
    NSMenuItem *second = [menu addItemWithTitle:@"Clean" action:@selector(itemAction:) keyEquivalent:@""];
    [second setTarget:self];
    return menu;
}
@end

static void assertRadii(LMBarButton *btn, CGFloat tl, CGFloat tr, CGFloat br, CGFloat bl, CGFloat eps) {
    CGFloat a = 0, b = 0, c = 0, d = 0;
    [btn lmCornerRadiiTopLeft:&a topRight:&b bottomRight:&c bottomLeft:&d];
    assert(fabs(a - tl) <= eps);
    assert(fabs(b - tr) <= eps);
    assert(fabs(c - br) <= eps);
    assert(fabs(d - bl) <= eps);
}

static NSEvent *keyEvent(NSWindow *win, NSString *chars, NSUInteger flags, BOOL repeat) {
    return [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:flags
        timestamp:0 windowNumber:[win windowNumber] context:nil
        characters:chars charactersIgnoringModifiers:chars isARepeat:repeat keyCode:0];
}

static NSEvent *keyUpEvent(NSWindow *win, NSString *chars) {
    return [NSEvent keyEventWithType:NSKeyUp location:NSZeroPoint modifierFlags:0
        timestamp:0 windowNumber:[win windowNumber] context:nil
        characters:chars charactersIgnoringModifiers:chars isARepeat:NO keyCode:0];
}

static void pumpDefault(NSTimeInterval seconds) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([deadline timeIntervalSinceNow] > 0) {
        [NSApp nextEventMatchingMask:NSAnyEventMask untilDate:deadline
                              inMode:NSDefaultRunLoopMode dequeue:YES];
    }
}

// The open menu as the AT-SPI bridge reads it, or nil.
static NSView<LMAccessibleCollection> *openMenu(NSView *view) {
    if ([view respondsToSelector:@selector(lumenAccessibilityMenuItemAtIndex:)]) return (id)view;
    for (NSView *child in [view subviews]) {
        id found = openMenu(child);
        if (found) return found;
    }
    return nil;
}

static void testMenuAccessibility(NSWindow *win, NSView *host, LMBGTarget *target) {
    LMSplitButton *split = [[[LMSplitButton alloc] initWithFrame:NSMakeRect(16, 16, 128, LMSizeControl)
        title:@"Run" target:target action:@selector(primaryAction:)] autorelease];
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"More actions"] autorelease];
    [menu setAutoenablesItems:NO];
    [[menu addItemWithTitle:@"Pause" action:@selector(itemAction:) keyEquivalent:@""] setTarget:target];
    [menu addItem:[NSMenuItem separatorItem]];
    [[menu addItemWithTitle:@"Unavailable" action:@selector(itemAction:) keyEquivalent:@""] setEnabled:NO];
    NSMenuItem *last = [menu addItemWithTitle:@"Remove…" action:@selector(itemAction:) keyEquivalent:@""];
    [last setTarget:target];
    [split setAttachedMenu:menu];
    [host addSubview:split];

    NSView *content = [win contentView];
    assert(!openMenu(content));
    assert([split openMenu:nil]);
    NSView<LMAccessibleCollection> *pane = openMenu(content);
    assert([[pane accessibilityLabel] isEqual:@"More actions"]);
    // Separators are absent, and unavailable items stay in place.
    assert([[pane lumenAccessibilityItemIDs] count] == 3);
    assert([[NSSet setWithArray:[pane lumenAccessibilityItemIDs]] count] == 3);
    NSArray *names = [NSArray arrayWithObjects:@"Pause", @"Unavailable", @"Remove…", nil];
    CGFloat bottom = 0;
    for (NSUInteger i = 0; i < 3; i++) {
        assert([[pane lumenAccessibilityLabelAtIndex:i] isEqual:[names objectAtIndex:i]]);
        assert([[pane lumenAccessibilityMenuItemAtIndex:i] isEnabled] == (i != 1));
        NSRect frame = [pane lumenAccessibilityFrameAtIndex:i];
        assert(NSHeight(frame) == LMSizeTarget && NSMinY(frame) >= bottom);
        bottom = NSMaxY(frame);
    }
    // The highlight is the focused item. It skips unavailable items.
    assert([pane lumenAccessibilityFocusIndex] == 0);
    [NSApp sendEvent:keyEvent(win, [NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey], 0, NO)];
    assert([pane lumenAccessibilityFocusIndex] == 2);
    assert([[pane lumenAccessibilitySelection] isEqual:[NSIndexSet indexSetWithIndex:2]]);
    assert([pane lumenAccessibilityFocusAtIndex:0] && [pane lumenAccessibilityFocusIndex] == 0);
    target->itemCalls = 0;
    assert(![pane lumenAccessibilityFocusAtIndex:1] && ![pane lumenAccessibilityActivateAtIndex:1]);
    assert(target->itemCalls == 0 && [split isMenuOpen]);
    assert([pane lumenAccessibilityActivateAtIndex:2]);
    assert(target->itemCalls == 1 && target->lastSender == last);
    assert(![split isMenuOpen] && !openMenu(content));
    [split removeFromSuperview];
}

static void testSplitButton(NSWindow *win, NSView *ltrHost, NSView *rtlHost, LMBGTarget *target) {
    // --- LTR geometry, radii, styles, keyboard, menu & AT-SPI ---
    LMSplitButton *split = [[LMSplitButton alloc] initWithFrame:NSMakeRect(16, 16, 128, LMSizeControl)
        title:@"Run" target:target action:@selector(primaryAction:)];
    [split setIcon:LMIconPlay];
    [split setPrimary:YES];
    [split setPrimaryLabel:@"Run project (Ctrl+R)"];
    [split setMenuLabel:@"Build and run options"];
    [ltrHost addSubview:split];

    assert(fabs(NSWidth([[split menuButton] frame]) - LMSizeTarget) < 0.01);
    assert(fabs(NSMinX([[split menuButton] frame]) - NSMaxX([[split primaryButton] frame]) - LMSizeGroupGap) < 0.01);
    assert(NSMinX([[split primaryButton] frame]) < NSMinX([[split menuButton] frame]));
    assert([split isPrimary] && ![split isOutlined] && ![split isTonal]);
    assertRadii([split primaryButton], 14, 4, 4, 14, 0.01);
    assertRadii([split menuButton], 4, 14, 14, 4, 0.01);

    // Touch target widens menu trigger to 44.
    [split setTouchTarget:YES];
    assert(fabs(NSWidth([[split menuButton] frame]) - LMSizeTouchTarget) < 0.01);
    assert(fabs(NSMinX([[split menuButton] frame]) - NSMaxX([[split primaryButton] frame]) - LMSizeGroupGap) < 0.01);
    [split setTouchTarget:NO];
    assert(fabs(NSWidth([[split menuButton] frame]) - LMSizeTarget) < 0.01);

    // Tonal, outlined, destructive switches.
    [split setTonal:YES];
    assert([split isTonal] && ![split isPrimary] && ![split isOutlined]);
    [split setOutlined:YES];
    assert([split isOutlined] && ![split isTonal] && ![split isPrimary]);
    [split setDestructive:YES];
    assert([split isDestructive]);
    [split setDestructive:NO];
    [split setPrimary:YES];

    // AT-SPI contract: container is group (no performPress); only menuButton exposes expanded.
    assert([[split accessibilityRole] isEqual:NSAccessibilityGroupRole]);
    assert([[split accessibilityLabel] isEqual:@"Run project (Ctrl+R)"]);
    assert(![split respondsToSelector:@selector(accessibilityPerformPress)]);
    assert([[split accessibilityChildren] count] == 2);
    assert(![[split primaryButton] respondsToSelector:@selector(accessibilityExpanded)]);
    assert([[split menuButton] respondsToSelector:@selector(accessibilityExpanded)]);
    assert(![[split menuButton] accessibilityExpanded]);
    assert([[[split menuButton] accessibilityLabel] isEqual:@"Build and run options"]);

    // Primary activation via Space (down+up), Return (non-repeat), repeat ignored, and AT-SPI press.
    target->primaryCalls = 0;
    [win makeFirstResponder:[split primaryButton]];
    [[split primaryButton] keyDown:keyEvent(win, @"\r", 0, NO)];
    assert(target->primaryCalls == 1);
    [[split primaryButton] keyDown:keyEvent(win, @"\r", 0, YES)];
    assert(target->primaryCalls == 1);
    [[split primaryButton] keyDown:keyEvent(win, @" ", 0, NO)];
    [[split primaryButton] keyUp:keyUpEvent(win, @" ")];
    assert(target->primaryCalls == 2);
    assert([[split primaryButton] accessibilityPerformPress]);
    assert(target->primaryCalls == 3);

    // Arrow focus traversal LTR: Right moves primary -> menu, Left moves menu -> primary.
    NSString *rightKey = [NSString stringWithFormat:@"%C", (unichar)NSRightArrowFunctionKey];
    NSString *leftKey = [NSString stringWithFormat:@"%C", (unichar)NSLeftArrowFunctionKey];
    NSString *downKey = [NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey];
    NSString *f4Key = [NSString stringWithFormat:@"%C", (unichar)NSF4FunctionKey];
    NSString *escKey = [NSString stringWithFormat:@"%C", (unichar)27];
    [win makeFirstResponder:[split primaryButton]];
    [[split primaryButton] keyDown:keyEvent(win, rightKey, 0, NO)];
    assert([win firstResponder] == [split menuButton]);
    [[split menuButton] keyDown:keyEvent(win, leftKey, 0, NO)];
    assert([win firstResponder] == [split primaryButton]);

    // Attached menu + Down-arrow configuration + F4 + Alt+Down + Escape dismissal + chevron spring.
    NSMenu *attached = [[[NSMenu alloc] initWithTitle:@"Actions"] autorelease];
    NSMenuItem *item = [attached addItemWithTitle:@"Run" action:@selector(primaryAction:) keyEquivalent:@""];
    [item setTarget:target];
    [split setAttachedMenu:attached];
    [split display];

    // Plain Down does NOT open menu by default.
    [win makeFirstResponder:[split primaryButton]];
    [[split primaryButton] keyDown:keyEvent(win, downKey, 0, NO)];
    assert(![split isMenuOpen]);

    // Alt+Down opens attached menu, latches expanded state, rotates chevron & opens corners toward 12.
    [[split primaryButton] keyDown:keyEvent(win, downKey, NSAlternateKeyMask, NO)];
    assert([split isMenuOpen] && [[split menuButton] accessibilityExpanded]);
    [[split menuButton] display];
    double midSym = [[split menuButton] symbolProgress];
    assert(midSym >= 0.0 && midSym < 1.0);
    pumpDefault(0.22);
    [[split menuButton] display];
    assert([[split menuButton] symbolProgress] > 0.85);
    assertRadii([split menuButton], 12, 12, 12, 12, 0.75);

    // Dismiss via Escape.
    [NSApp sendEvent:keyEvent(win, escKey, 0, NO)];
    assert(![split isMenuOpen] && ![[split menuButton] accessibilityExpanded]);

    // Menu provider overrides attached menu; verify F4, optional Down, and menuButton AT-SPI press.
    [split setMenuProvider:target];
    target->menuProviderCalls = 0;
    [split setOpensMenuOnDownArrow:YES];
    [win makeFirstResponder:[split primaryButton]];
    [[split primaryButton] keyDown:keyEvent(win, downKey, 0, NO)];
    assert(target->menuProviderCalls == 1 && [split isMenuOpen]);
    [NSApp sendEvent:keyEvent(win, escKey, 0, NO)];
    assert(![split isMenuOpen]);

    [win makeFirstResponder:[split primaryButton]];
    [[split primaryButton] keyDown:keyEvent(win, f4Key, 0, NO)];
    assert(target->menuProviderCalls == 2 && [split isMenuOpen]);
    [NSApp sendEvent:keyEvent(win, escKey, 0, NO)];
    assert(![split isMenuOpen]);

    assert([[split menuButton] accessibilityPerformPress]);
    assert(target->menuProviderCalls == 3 && [split isMenuOpen]);
    [NSApp sendEvent:keyEvent(win, escKey, 0, NO)];
    assert(![split isMenuOpen]);

    // Reduce Motion: instant 0 ms settle on open and close.
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    assert([split openMenu:nil]);
    [[split menuButton] display];
    assert(fabs([[split menuButton] symbolProgress] - 1.0) < 1e-6);
    assertRadii([split menuButton], 12, 12, 12, 12, 0.01);
    [NSApp sendEvent:keyEvent(win, escKey, 0, NO)];
    [[split menuButton] display];
    assert(fabs([[split menuButton] symbolProgress]) < 1e-6);
    assertRadii([split menuButton], 4, 14, 14, 4, 0.01);
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];

    // Disabled states.
    [split setPrimaryEnabled:NO];
    assert(![split isPrimaryEnabled] && [split isMenuEnabled] && [split isEnabled]);
    target->primaryCalls = 0;
    assert(![[split primaryButton] accessibilityPerformPress]);
    assert(target->primaryCalls == 0);
    [split setEnabled:NO];
    assert(![split isEnabled] && ![split openMenu:nil]);
    [split setEnabled:YES];

    // Live appearance notification safety.
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAppearanceDidChangeNotification object:nil];
    [split display];

    // --- RTL mirroring & corner swap ---
    LMSplitButton *rtlSplit = [[LMSplitButton alloc] initWithFrame:NSMakeRect(16, 16, 128, LMSizeControl)
        title:@"Export" target:target action:@selector(primaryAction:)];
    [rtlHost addSubview:rtlSplit];
    assert(NSMinX([[rtlSplit menuButton] frame]) < NSMinX([[rtlSplit primaryButton] frame]));
    assert(fabs(NSMinX([[rtlSplit primaryButton] frame]) - NSMaxX([[rtlSplit menuButton] frame]) - LMSizeGroupGap) < 0.01);
    assertRadii([rtlSplit primaryButton], 4, 14, 14, 4, 0.01);
    assertRadii([rtlSplit menuButton], 14, 4, 4, 14, 0.01);
    [win makeFirstResponder:[rtlSplit primaryButton]];
    [[rtlSplit primaryButton] keyDown:keyEvent(win, leftKey, 0, NO)];
    assert([win firstResponder] == [rtlSplit menuButton]);
    [[rtlSplit menuButton] keyDown:keyEvent(win, rightKey, 0, NO)];
    assert([win firstResponder] == [rtlSplit primaryButton]);

    [split removeFromSuperview];
    [split release];
    [rtlSplit removeFromSuperview];
    [rtlSplit release];
}

static void testButtonGroup(NSWindow *win, NSView *ltrHost, NSView *rtlHost, LMBGTarget *target) {
    NSArray *labels = [NSArray arrayWithObjects:@"Bold", @"Italic", @"Underline", @"Code", nil];
    LMButtonGroup *group = [[LMButtonGroup alloc] initWithFrame:NSMakeRect(16, 64, 332, LMSizeControl)
        labels:labels target:target action:@selector(groupAction:)];
    [group setGroupLabel:@"Formatting options"];
    [group setToggleable:YES];
    [ltrHost addSubview:group];

    // Exact 2-unit gaps and resting LTR corner radii.
    assert([group itemCount] == 4);
    for (NSUInteger i = 0; i < 3; i++) {
        NSRect a = [[group buttonAtIndex:i] frame];
        NSRect b = [[group buttonAtIndex:i + 1] frame];
        assert(fabs(NSMinX(b) - NSMaxX(a) - LMSizeGroupGap) < 0.01);
    }
    assertRadii([group buttonAtIndex:0], 14, 4, 4, 14, 0.01);
    assertRadii([group buttonAtIndex:1], 4, 4, 4, 4, 0.01);
    assertRadii([group buttonAtIndex:2], 4, 4, 4, 4, 0.01);
    assertRadii([group buttonAtIndex:3], 4, 14, 14, 4, 0.01);

    // Optional rectangular endcaps (8 outer / 4 inner) remain available.
    [group setPillEndcaps:NO];
    assert(![group pillEndcaps]);
    assertRadii([group buttonAtIndex:0], 8, 4, 4, 8, 0.01);
    assertRadii([group buttonAtIndex:3], 4, 8, 8, 4, 0.01);
    [group setPillEndcaps:YES];
    assert([group pillEndcaps]);

    // AT-SPI contract.
    assert([[group accessibilityRole] isEqual:NSAccessibilityGroupRole]);
    assert([[group accessibilityLabel] isEqual:@"Formatting options"]);
    assert(![group respondsToSelector:@selector(accessibilityPerformPress)]);
    assert([[group accessibilityChildren] count] == 4);
    assert([[[group buttonAtIndex:0] accessibilityRole] isEqual:NSAccessibilityButtonRole]);
    assert([[[group buttonAtIndex:0] accessibilityLabel] isEqual:@"Bold"]);

    // Independent multi-toggle: 0 and 2 latched ON simultaneously.
    target->groupCalls = 0;
    assert([[group buttonAtIndex:0] accessibilityPerformPress]);
    assert([[group buttonAtIndex:2] accessibilityPerformPress]);
    assert(target->groupCalls == 2 && target->lastGroupIndex == 2);
    assert([group isSelectedAtIndex:0] && [group isSelectedAtIndex:2]);
    assert(![group isSelectedAtIndex:1] && ![group isSelectedAtIndex:3]);
    assert([[group buttonAtIndex:0] state] == NSOnState);
    assert([[group buttonAtIndex:0] accessibilitySelected]);
    assert([[group selectedIndexes] count] == 2);
    assert([[group selectedIndexes] containsIndex:0] && [[group selectedIndexes] containsIndex:2]);

    // Toggling 0 off leaves 2 latched.
    assert([[group buttonAtIndex:0] accessibilityPerformPress]);
    assert(![group isSelectedAtIndex:0] && [group isSelectedAtIndex:2]);

    // Re-latch 0 and verify spring morph + Reduce Motion 0 ms settle to 12.
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    [group setSelected:YES atIndex:0];
    [group setSelected:NO atIndex:1];
    [group setSelected:YES atIndex:2];
    [group setSelected:NO atIndex:3];
    for (NSUInteger i = 0; i < 4; i++) [[group buttonAtIndex:i] display];
    assertRadii([group buttonAtIndex:0], 12, 12, 12, 12, 0.01);
    assertRadii([group buttonAtIndex:1], 4, 4, 4, 4, 0.01);
    assertRadii([group buttonAtIndex:2], 12, 12, 12, 12, 0.01);
    assertRadii([group buttonAtIndex:3], 4, 14, 14, 4, 0.01);
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];

    // Press feedback (motion enabled): acknowledgePress pushes pressProgress > 0 and tightens outer pill toward 8.
    LMBarButton *btn3 = [group buttonAtIndex:3];
    [btn3 display];
    [btn3 acknowledgePress];
    assert([btn3 pressProgress] > 0.0);
    [btn3 display];
    assertRadii(btn3, 3.0, 8.0, 8.0, 3.0, 1.5);

    // Disabled item skipped during keyboard traversal; Home/End reach bounds.
    NSString *rightKey = [NSString stringWithFormat:@"%C", (unichar)NSRightArrowFunctionKey];
    NSString *leftKey = [NSString stringWithFormat:@"%C", (unichar)NSLeftArrowFunctionKey];
    NSString *homeKey = [NSString stringWithFormat:@"%C", (unichar)NSHomeFunctionKey];
    NSString *endKey = [NSString stringWithFormat:@"%C", (unichar)NSEndFunctionKey];
    [group setEnabled:NO atIndex:1];
    assert(![[group buttonAtIndex:1] accessibilityPerformPress]);
    [win makeFirstResponder:[group buttonAtIndex:0]];
    [[group buttonAtIndex:0] keyDown:keyEvent(win, rightKey, 0, NO)];
    assert([win firstResponder] == [group buttonAtIndex:2]);
    [[group buttonAtIndex:2] keyDown:keyEvent(win, leftKey, 0, NO)];
    assert([win firstResponder] == [group buttonAtIndex:0]);
    [[group buttonAtIndex:0] keyDown:keyEvent(win, endKey, 0, NO)];
    assert([win firstResponder] == [group buttonAtIndex:3]);
    [[group buttonAtIndex:3] keyDown:keyEvent(win, homeKey, 0, NO)];
    assert([win firstResponder] == [group buttonAtIndex:0]);
    [group setEnabled:YES atIndex:1];

    // Hidden item reflow keeps 2-unit gap and updates outer/inner corner radii.
    [[group buttonAtIndex:1] setHidden:YES];
    [group layoutItems];
    assert([[group accessibilityChildren] count] == 3);
    assert(fabs(NSMinX([[group buttonAtIndex:2] frame]) - NSMaxX([[group buttonAtIndex:0] frame]) - LMSizeGroupGap) < 0.01);
    assert(fabs(NSMinX([[group buttonAtIndex:3] frame]) - NSMaxX([[group buttonAtIndex:2] frame]) - LMSizeGroupGap) < 0.01);
    [[group buttonAtIndex:1] setHidden:NO];
    [group layoutItems];
    assert([[group accessibilityChildren] count] == 4);

    // Non-toggle action mode & per-item action routing.
    LMButtonGroup *actions = [[LMButtonGroup alloc] initWithFrame:NSMakeRect(16, 108, 220, LMSizeControl)
        labels:nil target:target action:@selector(groupAction:)];
    [actions setTonal:YES];
    assert([actions isTonal] && ![actions isOutlined] && ![actions isPrimary]);
    [actions setToggleable:NO];
    LMBarButton *a0 = [actions addItemWithTitle:@"Undo" icon:LMIconUndo command:@"Undo" target:target action:@selector(itemAction:)];
    LMBarButton *a1 = [actions addItemWithTitle:@"Redo" icon:LMIconRedo command:@"Redo" target:nil action:NULL];
    [ltrHost addSubview:actions];
    target->itemCalls = 0;
    target->groupCalls = 0;
    assert([a0 accessibilityPerformPress]);
    assert(target->itemCalls == 1 && ![actions isSelectedAtIndex:0]);
    assert([a1 accessibilityPerformPress]);
    assert(target->groupCalls == 1 && target->lastGroupIndex == 1 && ![actions isSelectedAtIndex:1]);

    // RTL mirroring & corner radii.
    LMButtonGroup *rtlGroup = [[LMButtonGroup alloc] initWithFrame:NSMakeRect(16, 64, 332, LMSizeControl)
        labels:labels target:target action:@selector(groupAction:)];
    [rtlHost addSubview:rtlGroup];
    assert(NSMinX([[rtlGroup buttonAtIndex:0] frame]) > NSMinX([[rtlGroup buttonAtIndex:3] frame]));
    assert(fabs(NSMinX([[rtlGroup buttonAtIndex:0] frame]) - NSMaxX([[rtlGroup buttonAtIndex:1] frame]) - LMSizeGroupGap) < 0.01);
    assertRadii([rtlGroup buttonAtIndex:0], 4, 14, 14, 4, 0.01);
    assertRadii([rtlGroup buttonAtIndex:3], 14, 4, 4, 14, 0.01);

    // Live appearance notification safety.
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAppearanceDidChangeNotification object:nil];
    [group display];
    [actions display];

    [group removeFromSuperview];
    [group release];
    [actions removeFromSuperview];
    [actions release];
    [rtlGroup removeFromSuperview];
    [rtlGroup release];
}

static NSBitmapImageRep *drawnBar(LMBarButton *button) {
    [[button window] display];
    NSBitmapImageRep *rep = [button bitmapImageRepForCachingDisplayInRect:[button bounds]];
    [button cacheDisplayInRect:[button bounds] toBitmapImageRep:rep];
    return rep;
}
// A status colors the icon and nothing else. Only a destructive button is red all over.
static void testStatus(NSView *host) {
    LMBarButton *button = [[[LMBarButton alloc] initWithFrame:NSMakeRect(10, 10, 140, 36)] autorelease];
    [host addSubview:button];
    [button setOutlined:YES];
    [button setIcon:LMIconClock];
    [button configure:@"Usage" label:@"Used Up" selected:NO palette:LMPaletteCurrent()];
    NSBitmapImageRep *plain = drawnBar(button);
    [button setStatus:LMBarStatusCritical];
    assert([button status] == LMBarStatusCritical && ![button isDestructive]);
    NSBitmapImageRep *critical = drawnBar(button);
    [button setStatus:LMBarStatusCaution];
    NSBitmapImageRep *caution = drawnBar(button);
    [button setStatus:LMBarStatusNone];
    [button setDestructive:YES];
    NSBitmapImageRep *red = drawnBar(button);
    NSInteger step = [plain bitsPerPixel] / 8, first = 140, last = -1, all = 0, between = 0;
    for (NSInteger y = 0; y < 36; y++) for (NSInteger x = 0; x < 140; x++) {
        NSInteger at = y * [plain bytesPerRow] + x * step;
        if (memcmp([plain bitmapData] + at, [critical bitmapData] + at, 3)) { first = MIN(first, x); last = MAX(last, x); }
        if (memcmp([caution bitmapData] + at, [critical bitmapData] + at, 3)) between++;
        if (memcmp([plain bitmapData] + at, [red bitmapData] + at, 3)) all++;
    }
    assert(last >= first && last - first <= LMSizeIcon && between > 10);
    assert(all > 140 * 36 / 2);
    [button removeFromSuperview];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    LMBGTarget *target = [LMBGTarget new];
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 420, 340)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    NSView *ltrHost = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 420, 160)];
    LMRTLHostView *rtlHost = [[LMRTLHostView alloc] initWithFrame:NSMakeRect(0, 160, 420, 160)];
    [[win contentView] addSubview:ltrHost];
    [[win contentView] addSubview:rtlHost];
    [win orderFront:nil];

    testSplitButton(win, ltrHost, rtlHost, target);
    testMenuAccessibility(win, ltrHost, target);
    testButtonGroup(win, ltrHost, rtlHost, target);
    testStatus(ltrHost);

    [ltrHost release];
    [rtlHost release];
    [target release];
    [win close];
    [pool drain];
    printf("LMSplitButton and LMButtonGroup tests passed\n");
    return 0;
}
