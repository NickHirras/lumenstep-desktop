// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>

// Implement the pair on the narrowest view, its window or its controller.
// A nil destination at this level stops lookup. Querying must have no side
// effects. Points use window coordinates, with (-1,-1) for a keyboard command.
enum { LMNavigateBack = -1, LMNavigateForward = 1 };
@interface NSObject (LMNavigationDestination)
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point;
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point;
// Optional for views drawing their own pans, sliders or pen surfaces.
- (BOOL)lumenAllowsNavigationSwipeAt:(NSPoint)point;
// An editor may allow pointer navigation elsewhere when the visit leaves its
// document, draft and focus intact. Keyboard movement stays with the editor.
- (BOOL)lumenAllowsNavigationOutsideEditor;
// A card on a full-screen layer supplies its actual edges in window coordinates.
- (NSRect)lumenNavigationBounds;
// Stable identifier for a visit when a view is reused across tabs or pages.
- (id)lumenNavigationIdentity;
@end

// The owner supplies immutable visit snapshots and clears the forward stack
// on a new visit. History never dispatches a command or persists by itself.
static inline void LMNavigationPush(NSMutableArray *stack, id entry) {
    if (!entry || [[stack lastObject] isEqual:entry]) return;
    [stack addObject:entry];
    if ([stack count] > 64) [stack removeObjectAtIndex:0];
}
static inline id LMNavigationPop(NSMutableArray *stack) {
    id entry = [[stack lastObject] retain];
    if (entry) [stack removeLastObject];
    return [entry autorelease];
}

static inline NSInteger LMNavigationKey(NSEvent *event) {
    NSUInteger mask = NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask | NSShiftKeyMask;
    if ([event type] != NSKeyDown || ([event modifierFlags] & mask) != NSAlternateKeyMask) return 0;
    NSString *keys = [event charactersIgnoringModifiers];
    if ([keys length] != 1) return 0;
    unichar key = [keys characterAtIndex:0];
    return key == NSLeftArrowFunctionKey ? LMNavigateBack :
           key == NSRightArrowFunctionKey ? LMNavigateForward : 0;
}

// Implemented once by the Lumen theme. The native input backend calls these
// only when available. Begin and update cannot change the current visit.
@interface NSWindow (LMNavigationInput)
- (NSInteger)lumenNavigationEdgeAt:(NSPoint)point;
- (BOOL)lumenBeginNavigation:(NSInteger)direction at:(NSPoint)point;
// Preview only. The keyboard layer has no history action to commit.
- (BOOL)lumenBeginKeyboardDismissalFromRight:(BOOL)right;
- (void)lumenUpdateNavigation:(CGFloat)progress;
- (void)lumenEndNavigation:(BOOL)commit;
- (BOOL)lumenNavigationButton:(NSInteger)direction at:(NSPoint)point;
@end
