// SPDX-License-Identifier: GPL-2.0-or-later
// Build together with the implementation for private geometry assertions.
#import "LumenHeader.m"
#include <assert.h>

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
- (BOOL)ownsHeaderPoint:(NSPoint)p { return p.x >= 190; }
@end

static void check(BOOL legacy, BOOL rtl) {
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
    if (legacy) [LumenHeader attachTo:view title:@"Files" menuX:166];
    else [LumenHeader attachTo:view title:name];
    [win makeKeyAndOrderFront:nil];
    assert(![[win firstResponder] isKindOfClass:[LMHeaderButton class]]);
    LumenHeader *bar = [[view subviews] objectAtIndex:0];
    assert(NSHeight([bar frame]) == (legacy ? 59 : LMSizeHeader));
    NSButton *mini = (NSButton *)[bar hitTest:NSMakePoint(rtl ? 296 : 24, 24)];
    NSButton *zoom = (NSButton *)[bar hitTest:NSMakePoint(rtl ? 264 : 56, 24)];
    assert([bar hitTest:NSMakePoint(rtl ? 230 : 90, 24)] == bar);
    LMHeaderCaption *title = [[bar subviews] objectAtIndex:0];
    assert([title isKindOfClass:[LMHeaderCaption class]] && ![title isSelectable]);
    NSButton *close = (NSButton *)[bar hitTest:NSMakePoint(legacy ? 162 : rtl ? 24 : 296, 24)];
    assert([[mini title] isEqual:@"Minimize"] && [mini isEnabled]);
    assert([[zoom title] isEqual:@"Maximize"] && ![zoom isEnabled]);
    assert([[close title] isEqual:@"Close"] && [close acceptsFirstMouse:nil]);
    assert([[title toolTip] isEqual:(legacy ? @"Files" : name)]);
    assert([bar hitTest:NSMakePoint(rtl ? 90 : 230, 24)] == (legacy ? nil : bar));
    if (!legacy) {
        assert(NSEqualRects([close frame], NSMakeRect(rtl ? 8 : 280, 8, 32, 32)));
        assert([fitTitle(name, 120, titleStyle(LMColorInk())) hasSuffix:@".rtf"]);
        [win setRepresentedFilename:@"/sample/Letter.rtf"];
        [win setDocumentEdited:YES];
        [win update];
        assert([[title stringValue] isEqual:@"Letter.rtf"]);
        assert([[title accessibilityLabel] isEqual:@"Letter.rtf (Modified)"]);
        NSView *tabs = [[[NSView alloc] initWithFrame:NSZeroRect] autorelease];
        [view addSubview:tabs];
        assert(LMLayoutHeaderStrip(view,tabs,YES,48,40,128) == 0);
        assert([title isHidden] && NSEqualRects([tabs frame],NSMakeRect(rtl ? 88 : 80,4,152,40)));
        assert([view hitTest:NSMakePoint(rtl ? 65 : 255,24)] == bar);
        assert(LMLayoutHeaderStrip(view,tabs,YES,48,40,160) == 40);
        assert(![title isHidden] && NSMinY([tabs frame]) == 48);
        assert([[title toolTip] isEqual:name]);
        assert(LMLayoutHeaderStrip(view,tabs,YES,48,56,128) == 56);
        assert(!LMLayoutHeaderStrip(view,tabs,NO,48,40,128) && [tabs isHidden]);
        assert([[title accessibilityLabel] isEqual:@"Letter.rtf (Modified)"]);
        [view setFrameSize:NSMakeSize(540, 240)];
        assert(NSMinY([bar frame]) == 0 && NSWidth([bar frame]) == 540);
        assert(NSMinX([close frame]) == (rtl ? 8 : 500));
    }
    assert([win makeFirstResponder:close]);
    [close performClick:nil];
    assert(view->requests == 1 && [win isVisible]);
    [win setDelegate:nil];
    [win close];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    check(NO, NO);
    check(NO, YES);
    check(YES, NO);
    [pool drain];
    return 0;
}
