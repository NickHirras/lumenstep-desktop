// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>

@interface GSTheme (LumenClipboard)
- (void)lumenShowCopyCue:(NSView *)source anchor:(NSRect)anchor;
@end

// Model-owned text commands may cut only on YES. An empty anchor on an
// editor pulses its selection. Other sources provide a local invoker rect.
static inline BOOL LMCopyPlainText(NSString *text, NSView *source, NSRect anchor) {
    if (![text length]) return NO;
    BOOL ok = NO;
    @try {
        NSPasteboard *board = [NSPasteboard generalPasteboard];
        [board declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
        ok = [board setString:text forType:NSStringPboardType];
    } @catch (NSException *exception) { ok = NO; }
    if (source) {
        GSTheme *theme = [GSTheme theme];
        if (ok && [theme respondsToSelector:@selector(lumenShowCopyCue:anchor:)])
            [theme lumenShowCopyCue:source anchor:anchor];
        NSAccessibilityPostNotificationWithUserInfo(source,NSAccessibilityAnnouncementRequestedNotification,
            [NSDictionary dictionaryWithObject:ok ? @"Copied" : @"Could not copy text"
                                        forKey:NSAccessibilityAnnouncementKey]);
    }
    return ok;
}
