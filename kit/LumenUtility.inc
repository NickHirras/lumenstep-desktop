// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenUtility.h"
#import "LumenScroll.h"
#import "LumenMotion.h"
#import "LumenLifetime.inc"

#import <GNUstepGUI/GSDisplayServer.h>
@interface GSDisplayServer (LMUtilityGeometry)
- (void)toggleMaximizeToplevel:(int)number;
@end

@implementation LMWindow
- (BOOL)utilityMaximized {
    return [self screen] && NSWidth([self frame]) >= NSWidth([[self screen] frame]) - 2;
}
- (void)maximizeAfterMap {
    if (![self isVisible] || [self utilityMaximized]) return;
    GSDisplayServer *server = GSCurrentServer();
    if ([server respondsToSelector:@selector(toggleMaximizeToplevel:)])
        [server toggleMaximizeToplevel:(int)[self windowNumber]];
    else if (![self isZoomed]) [self zoom:nil];
}
- (void)restoreUtilityGeometry:(NSDictionary *)state {
    if (![state isKindOfClass:[NSDictionary class]]) state = nil;
    NSSize size = [[self contentView] frame].size;
    NSSize minimum = [self contentMinSize];
    NSScreen *screen = [self screen] ?: [NSScreen mainScreen];
    NSSize available = [self contentRectForFrameRect:[screen visibleFrame]].size;
    id width = [state objectForKey:@"width"], height = [state objectForKey:@"height"];
    if ([width isKindOfClass:[NSNumber class]] && [height isKindOfClass:[NSNumber class]] &&
        [width doubleValue] > 0 && [height doubleValue] > 0 &&
        isfinite([width doubleValue]) && isfinite([height doubleValue]))
        size = NSMakeSize([width doubleValue], [height doubleValue]);
    if (available.width > 0 && available.height > 0) {
        size.width = MIN(available.width, size.width);
        size.height = MIN(available.height, size.height);
    }
    restoredSize = NSMakeSize(MAX(minimum.width, size.width), MAX(minimum.height, size.height));
    [self setContentSize:restoredSize];
    if ([[state objectForKey:@"maximized"] isEqual:[NSNumber numberWithBool:YES]])
        [self performSelector:@selector(maximizeAfterMap) withObject:nil afterDelay:0];
}
- (void)setFrame:(NSRect)frame display:(BOOL)display {
    if (restoredSize.width && ![self utilityMaximized]) restoredSize = [[self contentView] frame].size;
    [super setFrame:frame display:display];
}
- (NSDictionary *)utilityGeometry {
    BOOL maximized = [self utilityMaximized];
    if (!maximized || !restoredSize.width) restoredSize = [[self contentView] frame].size;
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithDouble:restoredSize.width], @"width",
        [NSNumber numberWithDouble:restoredSize.height], @"height",
        [NSNumber numberWithBool:maximized], @"maximized", nil];
}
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
@end

@implementation LMDocumentWindow
- (void)orderWindow:(NSWindowOrderingMode)place relativeTo:(NSInteger)other {
    if (place != NSWindowOut) [[LMLifetime shared] openWindow:self];
    [super orderWindow:place relativeTo:other];
}
@end

@implementation LMUtilityWindow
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
