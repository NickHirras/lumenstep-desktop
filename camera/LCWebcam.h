// SPDX-License-Identifier: GPL-2.0-or-later
// Strictly opt-in V4L2 webcam capture controller.
// NEVER probes or opens /dev/video* unless explicitly activated by the user.
#pragma once
#import <AppKit/AppKit.h>

@interface LCWebcamController : NSObject {
    BOOL active;
    int deviceFd;
    NSString *devicePath;
    NSString *deviceName;
    NSString *statusMessage;
    NSInteger frameWidth;
    NSInteger frameHeight;
}

- (BOOL)isActive;
- (NSString *)devicePath;
- (NSString *)deviceName;
- (NSString *)statusMessage;

// Must only be called after explicit user opt-in action
- (BOOL)activateWithUserConsentError:(NSString **)errorOut;
- (void)deactivate;
- (NSImage *)captureFrameImageAndSaveJPEGTo:(NSString *)jpegPath error:(NSString **)errorOut;
@end
