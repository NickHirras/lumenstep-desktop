// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>

@class VMDisplay, VMGuestLink;

@protocol VMDisplayDelegate
- (void)display:(VMDisplay *)view status:(NSString *)message; // nil on first frame
- (void)displayFocusChanged:(VMDisplay *)view;
@end

// The guest gets input only while its screen is the first responder. While
// captured it inhibits host compositor shortcuts, and tapping Left Ctrl+Alt
// with no other key or click releases input.
@interface VMDisplay : NSView {
    id<VMDisplayDelegate> delegate;
    VMGuestLink *link;
    NSBitmapImageRep *bitmap;
    BOOL held[256], inputDisabled, releaseChordArmed, releaseChordTainted;
    BOOL automaticResize, soundEnabled, previewOnly;
    BOOL resizeSupported, resizePending, resizeUnavailable, soundSupported, soundActive;
    NSSize requestedSize;
    unsigned char buttons;
    int pointerX, pointerY;
    CGFloat wheel;
}
- (void)setDelegate:(id)owner;
- (void)connectToSocket:(NSString *)path;
- (void)disconnect;
- (BOOL)isConnected;
- (void)setInputEnabled:(BOOL)enabled;
// A preview suppresses input and playback and limits framebuffer requests.
- (void)setPreviewOnly:(BOOL)enabled;
- (void)setAutomaticResize:(BOOL)enabled;
- (void)setSoundEnabled:(BOOL)enabled;
// A copy of the last displayed guest pixels in their original dimensions.
- (NSBitmapImageRep *)snapshot;
- (void)releaseInput;
- (BOOL)handleKeyEvent:(NSEvent *)event;
- (void)sendCtrlAltDelete;
- (void)sendEscape;
- (void)sendF11;
@end
