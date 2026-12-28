// SPDX-License-Identifier: GPL-2.0-or-later
// Build together with the implementation for private geometry assertions.
#import "LumenHeader.m"
#include <assert.h>
#include <objc/runtime.h>

@interface Fixture : NSView {
@public
    int requests;
    BOOL mirror;
}
@end
@implementation Fixture
- (BOOL)isFlipped { return YES; }
- (BOOL)windowShouldClose:(id)sender { requests++; return NO; }
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return mirror ? NSUserInterfaceLayoutDirectionRightToLeft : NSUserInterfaceLayoutDirectionLeftToRight;
}
@end

// A title in someone's own words may end in a filename, and still shortens at its end.
@interface ConversationWindow : NSWindow @end
@implementation ConversationWindow
- (NSString *)lumenDocumentTitle { return @"Look in the project folder and fix main.py"; }
- (BOOL)lumenDocumentTitleIsProse { return YES; }
@end

static void check(BOOL rtl) {
    NSRect frame = NSMakeRect(0, 0, 320, 170);
    NSWindow *win = [[NSWindow alloc] initWithContentRect:frame
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    Fixture *view = [[[Fixture alloc] initWithFrame:frame] autorelease];
    view->mirror = rtl;
    [win setContentView:view];
    [win setDelegate:view];
    [win setTitle:@"Header probe"];
    NSString *name = @"Study for a long summer afternoon.rtf";
    [LumenHeader attachTo:view title:name];
    [win makeKeyAndOrderFront:nil];
    assert(![[win firstResponder] isKindOfClass:[LMHeaderButton class]]);
    LumenHeader *bar = [[view subviews] objectAtIndex:0];
    assert(NSHeight([bar frame]) == LMSizeHeader);
    NSButton *mini = (NSButton *)[bar hitTest:NSMakePoint(rtl ? 100 : 220, 24)];
    NSButton *zoom = (NSButton *)[bar hitTest:NSMakePoint(rtl ? 68 : 252, 24)];
    assert([bar hitTest:NSMakePoint(rtl ? 140 : 180, 24)] == bar);
    LMHeaderCaption *title = [[bar subviews] objectAtIndex:0];
    assert([title isKindOfClass:[LMHeaderCaption class]] && ![title isSelectable]);
    NSButton *close = (NSButton *)[bar hitTest:NSMakePoint(rtl ? 24 : 296, 24)];
    assert([[mini title] isEqual:@"Minimize"] && [mini isEnabled]);
    assert([[zoom title] isEqual:@"Maximize"] && ![zoom isEnabled]);
    assert([[close title] isEqual:@"Close"] && [close acceptsFirstMouse:nil]);
    assert([[title toolTip] isEqual:name]);
    assert([bar hitTest:NSMakePoint(rtl ? 46 : 274, 24)] == bar);
    NSButton *appMenu = (NSButton *)[bar hitTest:NSMakePoint(rtl ? 296 : 24, 24)];
    assert([appMenu isKindOfClass:[LMHeaderButton class]] && [appMenu isEnabled]);
    assert(NSEqualRects([appMenu frame], NSMakeRect(rtl ? 280 : 8, 8, 32, 32)));
    assert(NSEqualRects([close frame], NSMakeRect(rtl ? 8 : 280, 8, 32, 32)));
    assert([fitTitle(name, 120, titleStyle(LMColorInk())) hasSuffix:@".rtf"]);
    Class plain = object_getClass(win);
    object_setClass(win, [ConversationWindow class]);
    [win update];
    assert([[title stringValue] hasPrefix:@"Look in"] && [[title stringValue] hasSuffix:@"…"]);
    assert([[title toolTip] isEqual:[win lumenDocumentTitle]]);
    object_setClass(win, plain);
    [win setRepresentedFilename:@"/sample/Letter.rtf"];
    [win setDocumentEdited:YES];
    [win update];
    assert([[title stringValue] isEqual:@"Letter.rtf"]);
    assert([[title accessibilityLabel] isEqual:@"Letter.rtf (Modified)"]);
    NSView *tabs = [[[NSView alloc] initWithFrame:NSZeroRect] autorelease];
    [view addSubview:tabs];
    assert(LMLayoutHeaderStrip(view,tabs,YES,48,40,96) == 0);
    assert([title isHidden] && NSEqualRects([tabs frame],NSMakeRect(rtl ? 164 : 48,4,108,40)));
    assert([view hitTest:[[view superview] convertPoint:NSMakePoint(rtl ? 140 : 180,24) fromView:view]] == bar);
    assert(LMLayoutHeaderStrip(view,tabs,YES,48,40,128) == 40);
    assert(![title isHidden] && NSMinY([tabs frame]) == 48);
    assert([[title toolTip] isEqual:name]);
    assert(LMLayoutHeaderStrip(view,tabs,YES,48,56,96) == 56);
    assert(!LMLayoutHeaderStrip(view,tabs,NO,48,40,96) && [tabs isHidden]);
    assert([[title accessibilityLabel] isEqual:@"Letter.rtf (Modified)"]);
    [view setFrameSize:NSMakeSize(540, 240)];
    assert(LMLayoutHeaderStrip(view,tabs,YES,48,40,128) == 0);
    assert([title isHidden] && NSEqualRects([tabs frame],NSMakeRect(rtl ? 164 : 48,4,328,40)));
    assert(NSMinY([bar frame]) == 0 && NSWidth([bar frame]) == 540);
    assert(NSMinX([appMenu frame]) == (rtl ? 500 : 8));
    assert(NSMinX([close frame]) == (rtl ? 8 : 500));
    assert(NSMinX([zoom frame]) == (rtl ? 52 : 456));
    assert(NSMinX([mini frame]) == (rtl ? 84 : 424));
    assert([win makeFirstResponder:close]);
    [close performClick:nil];
    assert(view->requests == 1 && [win isVisible]);
    [win setDelegate:nil];
    [win close];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    check(NO);
    check(YES);
    [pool drain];
    return 0;
}
