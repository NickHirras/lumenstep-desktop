// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenQuestion.h"

// Only the header draws over it. The question covers the rest.
@interface LMQuestionRoot : NSView
@end
@implementation LMQuestionRoot
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty {
    [LMRawColor(LMIsDark() ? LMPaletteDarkRaised : LMPaletteLightRaised) set];
    NSRectFill(dirty);
}
@end

@implementation LMQuestionWindow
static CGFloat LMQuestionHeader(void) { return LMHeaderClass() ? LMSizeHeader : 0; }

+ (instancetype)windowWithTitle:(NSString *)name {
    // As wide as a sheet. The question gives the height when it is asked.
    NSRect content = NSMakeRect(0, 0, LMSizeSheet, LMQuestionHeader() + LMSizeSheet / 2);
    // Without the resizable and miniaturizable masks the header disables
    // Maximize and Minimize in place and the compositor holds the size.
    LMQuestionWindow *window = [[[self alloc] initWithContentRect:content
        styleMask:NSTitledWindowMask | NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO] autorelease];
    [window setTitle:name];
    [window setReleasedWhenClosed:NO];
    [window setContentView:[[[LMQuestionRoot alloc] initWithFrame:content] autorelease]];
    if (LMQuestionHeader() > 0) [LMHeaderClass() attachTo:[window contentView] title:name];
    return window;
}

- (LMReview *)ask:(NSString *)title explanation:(NSString *)message confirm:(NSString *)verb
    target:(id)receiver action:(SEL)selector {
    return [LMReview presentAsContentOf:self header:LMQuestionHeader() title:title explanation:message
        confirm:verb target:receiver action:selector];
}

- (void)present {
    if (!presented) {
        // A centered odd-height question can land between pixels. Snap it
        // before mapping so the backend keeps the same top on the next ask.
        NSScreen *screen = [self screen] ?: [NSScreen mainScreen];
        if (screen) {
            NSRect area = [screen visibleFrame], frame = [self frame];
            [self setFrameOrigin:NSMakePoint(round(NSMidX(area) - NSWidth(frame) / 2),
                                             round(NSMidY(area) - NSHeight(frame) / 2))];
        }
    }
    presented = YES;
    [NSApp activateIgnoringOtherApps:YES];
    [self makeKeyAndOrderFront:nil];
}

// The question hears the window's keys first, wherever the keyboard is.
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown && [[LMReview activeIn:self] performKeyEquivalent:event]) return;
    [super sendEvent:event];
}
@end
