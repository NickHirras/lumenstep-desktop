// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenFloating.inc>
#import <LumenStep/LumenForm.inc>
#include <assert.h>
#include <math.h>
#include <stdio.h>

@interface LMFloatLTRHost : NSView
@end
@implementation LMFloatLTRHost
- (BOOL)isFlipped { return YES; }
@end

@interface LMFloatRTLHost : NSView
@end
@implementation LMFloatRTLHost
- (BOOL)isFlipped { return YES; }
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return NSUserInterfaceLayoutDirectionRightToLeft;
}
@end

@interface LMFloatTarget : NSObject <LMFormDelegate> {
@public
    int fabCalls;
    int menuCalls;
    int barCalls;
    NSString *lastMenuTitle;
}
@end

@implementation LMFloatTarget
- (void)dealloc {
    [lastMenuTitle release];
    [super dealloc];
}
- (void)fabTriggered:(id)sender {
    (void)sender;
    fabCalls++;
}
- (void)menuItemA:(id)sender {
    (void)sender;
    menuCalls++;
    [lastMenuTitle release];
    lastMenuTitle = [@"Note" retain];
}
- (void)menuItemB:(id)sender {
    (void)sender;
    menuCalls++;
    [lastMenuTitle release];
    lastMenuTitle = [@"Folder" retain];
}
- (void)barTriggered:(id)sender {
    (void)sender;
    barCalls++;
}
- (void)submitForm:(LMForm *)form {
    (void)form;
}
@end

static NSEvent *keyDownEvent(NSWindow *win, unichar ch) {
    NSString *s = [NSString stringWithFormat:@"%C", ch];
    return [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:0 windowNumber:[win windowNumber] context:nil
        characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:0];
}

static NSView<LMAccessibleCollection> *findFloatingMenu(NSView *root) {
    if ([root conformsToProtocol:@protocol(LMAccessibleCollection)] &&
        [root respondsToSelector:@selector(lumenAccessibilityMenuOwner)]) {
        return (NSView<LMAccessibleCollection> *)root;
    }
    for (NSView *sub in [root subviews]) {
        NSView<LMAccessibleCollection> *found = findFloatingMenu(sub);
        if (found) return found;
    }
    return nil;
}

static void testFloatingAction(NSWindow *win, NSView *ltrHost, NSView *rtlHost, LMFloatTarget *target) {
    NSRect stage = NSMakeRect(0, 0, 380, 260);
    LMFloatingAction *fab = [[[LMFloatingAction alloc] initWithFrame:NSZeroRect
        title:@"Compose" icon:LMIconEdit target:target action:@selector(fabTriggered:)] autorelease];
    [fab setCommand:@"Compose message"];
    [ltrHost addSubview:fab];
    [fab anchorInBounds:stage inset:LMSizeFabInset rtl:NO];

    NSSize expanded = [fab expandedFittingSize];
    assert(expanded.height == LMSizeFab);
    assert(expanded.width > LMSizeFab + 40.0);
    assert(fabs(NSMaxX([fab frame]) - (NSMaxX(stage) - LMSizeFabInset)) < 0.01);
    assert(fabs(NSMaxY([fab frame]) - (NSMaxY(stage) - LMSizeFabInset)) < 0.01);
    assert([LMFloatingAction recommendedScrollBottomInset] >= LMSizeFab + 2 * LMSpace4);
    assert([[fab accessibilityRole] isEqual:NSAccessibilityButtonRole]);
    assert([[fab accessibilityLabel] isEqual:@"Compose message"]);

    // Direct press dispatches action when no FAB menu items are attached.
    target->fabCalls = 0;
    assert([fab accessibilityPerformPress]);
    assert(target->fabCalls == 1);

    // Scroll-collapse under Reduce Motion settles in 0 ms to a 48x48 squircle.
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    [fab setCollapsed:YES animated:YES];
    [fab anchorInBounds:stage inset:LMSizeFabInset rtl:NO];
    [fab display];
    assert([fab isCollapsed]);
    assert(fabs([fab collapseProgress] - 1.0) < 1e-6);
    assert(fabs(NSWidth([fab frame]) - LMSizeFab) < 0.01);
    assert(fabs(NSHeight([fab frame]) - LMSizeFab) < 0.01);

    // Expand back and verify RTL bottom-leading placement.
    [fab setCollapsed:NO animated:YES];
    [fab removeFromSuperview];
    [rtlHost addSubview:fab];
    [fab anchorInBounds:stage inset:LMSizeFabInset rtl:YES];
    assert(!([fab isCollapsed]));
    assert(fabs(NSMinX([fab frame]) - LMSizeFabInset) < 0.01);
    assert(fabs(NSWidth([fab frame]) - expanded.width) < 0.01);
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenReducedMotion"];

    // Tonal style & FAB menu lifecycle + AT-SPI collection contract.
    LMFloatingAction *menuFab = [[[LMFloatingAction alloc] initWithFrame:NSZeroRect
        title:@"" icon:LMIconPlus target:nil action:NULL] autorelease];
    [menuFab setTonal:YES];
    [menuFab setCommand:@"Create item"];
    [menuFab addMenuItemWithTitle:@"New note" icon:LMIconEdit target:target action:@selector(menuItemA:)];
    [menuFab addMenuItemWithTitle:@"New folder" icon:LMIconFolder target:target action:@selector(menuItemB:)];
    [ltrHost addSubview:menuFab];
    [menuFab anchorInBounds:stage inset:LMSizeFabInset rtl:NO];
    assert([menuFab isTonal]);
    assert([menuFab menuItemCount] == 2);
    assert(![menuFab isMenuOpen] && ![menuFab accessibilityExpanded]);

    // Press opens upward FAB menu overlay.
    assert([menuFab accessibilityPerformPress]);
    assert([menuFab isMenuOpen] && [menuFab accessibilityExpanded]);
    NSView<LMAccessibleCollection> *overlay = findFloatingMenu([win contentView]);
    assert(overlay != nil);
    assert([[overlay lumenAccessibilityItemIDs] count] == 2);
    assert([[overlay lumenAccessibilityLabelAtIndex:0] isEqual:@"New note"]);
    assert([[overlay lumenAccessibilityLabelAtIndex:1] isEqual:@"New folder"]);
    NSRect r0 = [overlay lumenAccessibilityFrameAtIndex:0];
    NSRect r1 = [overlay lumenAccessibilityFrameAtIndex:1];
    assert(NSMinY(r0) < NSMinY(r1));

    // Up arrow moves highlight from item 1 (nearest trigger) to item 0; Return activates item 0.
    assert([overlay lumenAccessibilityFocusIndex] == 1);
    [(NSView *)overlay keyDown:keyDownEvent(win, NSUpArrowFunctionKey)];
    assert([overlay lumenAccessibilityFocusIndex] == 0);
    target->menuCalls = 0;
    [(NSView *)overlay keyDown:keyDownEvent(win, '\r')];
    assert(target->menuCalls == 1 && [target->lastMenuTitle isEqual:@"Note"]);
    assert(![menuFab isMenuOpen] && !findFloatingMenu([win contentView]));

    // Reopen and dismiss via Escape.
    assert([menuFab openMenu]);
    overlay = findFloatingMenu([win contentView]);
    assert(overlay != nil);
    [(NSView *)overlay keyDown:keyDownEvent(win, 27)];
    assert(![menuFab isMenuOpen]);

    [fab removeFromSuperview];
    [menuFab removeFromSuperview];
}

static void testFloatingBarAndExpressiveForm(NSWindow *win, NSView *ltrHost, NSView *rtlHost, LMFloatTarget *target) {
    NSRect stage = NSMakeRect(0, 0, 400, 240);
    LMFloatingBar *bar = [[[LMFloatingBar alloc] initWithFrame:NSZeroRect] autorelease];
    [bar setBarLabel:@"Reader tools"];
    LMBarButton *b0 = [bar addItemWithTitle:@"Previous" icon:LMIconBack command:@"Previous" target:target action:@selector(barTriggered:)];
    LMBarButton *b1 = [bar addToggleWithTitle:@"Tag" icon:LMIconTag command:@"Tag" selected:NO target:target action:@selector(barTriggered:)];
    [bar addSeparator];
    LMBarButton *b2 = [bar addItemWithTitle:@"" icon:LMIconSend command:@"Share" target:target action:@selector(barTriggered:)];
    [ltrHost addSubview:bar];
    [bar placeInBounds:stage inset:LMSpace4];

    assert([[bar accessibilityRole] isEqual:NSAccessibilityToolbarRole]);
    assert([[bar accessibilityLabel] isEqual:@"Reader tools"]);
    assert([bar itemCount] == 4);
    assert([[bar accessibilityChildren] count] == 3);
    assert(NSHeight([bar frame]) == LMSizeFloatingBar);
    assert(NSMinX([b0 frame]) < NSMinX([b1 frame]) && NSMinX([b1 frame]) < NSMinX([b2 frame]));

    [bar setTouchTargets:YES];
    [bar placeInBounds:stage inset:LMSpace4];
    assert(NSHeight([b0 frame]) == LMSizeTouchTarget && NSWidth([b2 frame]) >= LMSizeTouchTarget);
    assert(NSMaxX([b2 frame]) <= NSWidth([bar bounds]));
    [bar setTouchTargets:NO];
    [bar placeInBounds:stage inset:LMSpace4];
    assert(NSHeight([b2 frame]) == LMSizeTarget);

    // Toggle item latches on press; keyboard arrows traverse toolbar items.
    target->barCalls = 0;
    assert(![b1 accessibilitySelected]);
    assert([b1 accessibilityPerformPress]);
    assert(target->barCalls == 1 && [b1 accessibilitySelected]);

    [win makeFirstResponder:b0];
    [b0 keyDown:keyDownEvent(win, NSRightArrowFunctionKey)];
    assert([win firstResponder] == b1);
    [b1 keyDown:keyDownEvent(win, NSRightArrowFunctionKey)];
    assert([win firstResponder] == b2);
    [b2 keyDown:keyDownEvent(win, NSHomeFunctionKey)];
    assert([win firstResponder] == b0);

    // Vertical & vibrant modes.
    [bar setVibrant:YES];
    [bar setVertical:YES];
    [bar placeInBounds:stage inset:LMSpace4];
    assert([bar isVibrant] && [bar isVertical]);
    assert(NSWidth([bar frame]) >= LMSizeFloatingBar);
    assert(NSMinY([b0 frame]) < NSMinY([b1 frame]) && NSMinY([b1 frame]) < NSMinY([b2 frame]));
    [bar display];

    // RTL horizontal layout reverses logical order.
    [bar setVertical:NO];
    [bar removeFromSuperview];
    [rtlHost addSubview:bar];
    [bar placeInBounds:stage inset:LMSpace4];
    assert(NSMinX([b0 frame]) > NSMinX([b1 frame]) && NSMinX([b1 frame]) > NSMinX([b2 frame]));
    [bar removeFromSuperview];

    // Search-pill LMBarField + paired & connected LMForm fields.
    LMBarField *search = [[[LMBarField alloc] initWithFrame:NSMakeRect(16, 16, 220, LMSizeControl)] autorelease];
    [search setSearchMode:YES];
    [search setShowsClearButton:YES];
    [search setStringValue:@"Expressive"];
    [ltrHost addSubview:search];
    assert([search isSearchMode] && [search leadingIcon] == LMIconSearch && [search showsClearButton]);
    [search display];
    [search removeFromSuperview];

    LMForm *form = [[[LMForm alloc] initWithFrame:NSMakeRect(0, 0, 560, 420)
        title:@"Account" action:@"Save" resultExample:@"Saved." delegate:target] autorelease];
    [form addField:@"first" label:@"First name" icon:LMIconPerson required:YES value:@"Ada" help:nil remedy:@"Required."];
    [form addField:@"last" label:@"Last name" icon:-1 required:YES value:@"Lovelace" help:nil remedy:@"Required."];
    [form pairField:@"first" withField:@"last"];
    [form addField:@"email" label:@"Email" icon:LMIconMail required:YES value:@"ada@example.org" help:nil remedy:@"Required."];
    [form addField:@"org" label:@"Organization" icon:LMIconBuilding required:NO value:@"Analytical Engine" help:nil remedy:@"Enter an organization."];
    [form setConnectedFields:[NSArray arrayWithObjects:@"email", @"org", nil]];
    [ltrHost addSubview:form];
    [form tile];

    LMLabeledField *fFirst = (LMLabeledField *)[form fieldForKey:@"first"];
    LMLabeledField *fLast = (LMLabeledField *)[form fieldForKey:@"last"];
    LMLabeledField *fEmail = (LMLabeledField *)[form fieldForKey:@"email"];
    LMLabeledField *fOrg = (LMLabeledField *)[form fieldForKey:@"org"];
    assert([fFirst leadingIcon] == LMIconPerson);
    // Wide (>= 420): paired fields share the same Y row!
    assert(fabs(NSMinY([fFirst frame]) - NSMinY([fLast frame])) < 0.5);
    assert(NSMinX([fFirst frame]) < NSMinX([fLast frame]));
    // Connected stacked fields expose asymmetric top/bottom flags.
    assert(![fEmail isConnectedTop] && [fEmail isConnectedBottom]);
    assert([fOrg isConnectedTop] && ![fOrg isConnectedBottom]);

    // Compact (< 420): paired fields stack vertically into a single column!
    [form setFrameSize:NSMakeSize(320, 520)];
    [form tile];
    assert(NSMinY([fLast frame]) > NSMaxY([fFirst frame]));
    [form display];
    [form removeFromSuperview];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    LMFloatTarget *target = [LMFloatTarget new];
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 580, 540)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    NSView *ltrHost = [[LMFloatLTRHost alloc] initWithFrame:NSMakeRect(0, 0, 580, 270)];
    LMFloatRTLHost *rtlHost = [[LMFloatRTLHost alloc] initWithFrame:NSMakeRect(0, 270, 580, 270)];
    [[win contentView] addSubview:ltrHost];
    [[win contentView] addSubview:rtlHost];
    [win makeKeyAndOrderFront:nil];

    testFloatingAction(win, ltrHost, rtlHost, target);
    testFloatingBarAndExpressiveForm(win, ltrHost, rtlHost, target);

    [ltrHost release];
    [rtlHost release];
    [win close];
    [target release];
    [pool drain];
    printf("floating-test passed\n");
    return 0;
}
