// SPDX-License-Identifier: LGPL-2.1-or-later
#import "LumenUtility.h"
#import "LumenScroll.h"
#import "LumenMotion.h"
#import "LumenLifetime.inc"

@implementation LMUtilityWindow
- (void)lumenTrackScroll:(NSScrollView *)pane at:(NSPoint)point {
    scrollPane = pane;
    scrollLocation = point;
}
- (void)lumenForgetScroll:(NSScrollView *)pane {
    if (scrollPane == pane) scrollPane = nil;
}
- (BOOL)lumenAcceptsScrollMomentum {
    if (!scrollPane || LMReducedMotion() || [self attachedSheet]) return NO;
    NSView *root = [self contentView];
    NSView *hit = [root hitTest:[[root superview] convertPoint:scrollLocation fromView:nil]];
    for (NSView *v = hit; v; v = [v superview]) {
        // Test the clip, not merely its enclosing scroll view. A review
        // overlay can be a sibling of the clip inside an LMForm window.
        if ([v isKindOfClass:[NSClipView class]]) return [v superview] == scrollPane;
        if ([v isKindOfClass:[NSScrollView class]] || [v isKindOfClass:[NSSlider class]] ||
            [v isKindOfClass:[NSStepper class]] || [v isKindOfClass:[NSPopUpButton class]] ||
            [v isKindOfClass:[NSComboBox class]]) return NO;
    }
    return NO;
}
- (void)resignKeyWindow {
    scrollPane = nil;
    [super resignKeyWindow];
}
- (void)sendEvent:(NSEvent *)event {
    switch ([event type]) {
        case NSScrollWheel:
            if ([event respondsToSelector:@selector(lumenIsMomentum)] && [event lumenIsMomentum]) {
                // Revalidate the original destination on every tick. Never
                // send a synthetic wheel command to a control or another pane.
                if ([self lumenAcceptsScrollMomentum]) [scrollPane scrollWheel:event];
                else scrollPane = nil;
                return;
            }
            scrollPane = nil;
            break;
        case NSLeftMouseDown: case NSRightMouseDown: case NSOtherMouseDown: case NSKeyDown:
            scrollPane = nil;
            break;
        default: break;
    }
    [super sendEvent:event];
}
- (void)orderWindow:(NSWindowOrderingMode)place relativeTo:(NSInteger)other {
    if (place != NSWindowOut) [[LMLifetime shared] openWindow:self];
    [super orderWindow:place relativeTo:other];
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSUInteger flags = [event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSShiftKeyMask | NSAlternateKeyMask);
    // Both shortcuts address this window in a utility without document tabs.
    // Wayland can deliver Control directly while a field editor is active.
    if ((flags == NSControlKeyMask || flags == (NSControlKeyMask | NSShiftKeyMask) ||
         flags == (NSCommandKeyMask | NSShiftKeyMask)) &&
        [[[event charactersIgnoringModifiers] lowercaseString] isEqual:@"w"]) {
        [self performClose:self];
        return YES;
    }
    return [super performKeyEquivalent:event];
}
@end
