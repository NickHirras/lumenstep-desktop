// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>

@class VMDisplay, VMGuestLink;

@protocol VMDisplayDelegate
- (void)display:(VMDisplay *)view status:(NSString *)message; // nil on first frame
- (void)displayFocusChanged:(VMDisplay *)view;
@end

// The guest gets input only while its screen is the first responder. The
// window handles local escape shortcuts before offering keys to the view.
@interface VMDisplay : NSView {
    id<VMDisplayDelegate> delegate;
    VMGuestLink *link;
    NSBitmapImageRep *bitmap;
    BOOL held[256], inputDisabled;
    unsigned char buttons;
    int pointerX, pointerY;
    CGFloat wheel;
}
- (void)setDelegate:(id)owner;
- (void)connectToSocket:(NSString *)path;
- (void)disconnect;
- (BOOL)isConnected;
- (void)setInputEnabled:(BOOL)enabled;
- (void)releaseInput;
- (BOOL)handleKeyEvent:(NSEvent *)event;
- (void)sendCtrlAltDelete;
- (void)sendEscape;
- (void)sendF11;
@end
