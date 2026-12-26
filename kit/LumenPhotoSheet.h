// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenForm.h"
#import "LumenCamera.h"

// Taking a photo inside a window that is a form, not a flow: one sheet, first
// with the live picture and then with the photo. See "Take a photo" in
// docs/hig/workflows.md. Import LumenPhotoSheet.inc once per app and link
// libv4l2.
//
// The verb takes the photo, then uses it, and it holds focus and Return.
// Once there is a photo, a plain button at the leading edge goes back to the
// live picture. Escape and Cancel leave everything as it was. The camera is
// open only while the live picture is on show: it closes when the photo is
// taken and however the sheet ends. Give the sheet the window's key-down
// events first, as for any LMReview.
//
// The camera also closes when nobody can see the picture, as LumenCamera.h
// describes. The sheet stays, the picture's place says the camera is off and
// the verb becomes the one that turns it on, so the camera opens again only
// because the person asked.

// The smallest picture the sheet shows before its body scrolls instead.
enum { LMPhotoSheetSideMin = 160 };

@interface LMPhotoSheet : LMReview {
    LMCameraView *camera;
    NSButton *retakeButton;
    NSTextField *caption;
    NSString *device, *takeVerb, *useVerb, *turnOnVerb, *problem, *path, *liveExplanation;
    CGFloat side;
}
// The verb is `take` while the picture is live and `use` once there is a
// photo. `retake` names the way back to the live picture. `unsaved` is the
// sentence for a photo that could not be written. Call setName:… on
// -cameraView, then -start.
+ (instancetype)presentPhotoIn:(NSWindow *)owner header:(CGFloat)inset device:(NSString *)camera
    title:(NSString *)title explanation:(NSString *)message take:(NSString *)take use:(NSString *)use
    retake:(NSString *)retake unsaved:(NSString *)unsaved target:(id)receiver action:(SEL)selector;
// Present an already chosen image directly in crop-and-adjust mode, smart-
// centered on any detected portrait, writing the cropped PNG to -photoPath.
+ (instancetype)presentCropIn:(NSWindow *)owner header:(CGFloat)inset image:(NSImage *)image
    title:(NSString *)title explanation:(NSString *)message use:(NSString *)use
    target:(id)receiver action:(SEL)selector;
- (LMCameraView *)cameraView;
// The sentence shown in the picture's place once the camera has closed
// because nobody could see it, and the verb that opens it again. Call before
// -start.
- (void)setPausedSentence:(NSString *)sentence turnOn:(NSString *)verb;
- (void)start;
// The photo as a PNG, once -confirmed. See LMCameraSavePhoto.
- (NSString *)photoPath;
@end
