// SPDX-License-Identifier: LGPL-2.1-or-later
#import "LumenUtility.h"
#import "LumenLifetime.inc"

@implementation LMUtilityWindow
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
