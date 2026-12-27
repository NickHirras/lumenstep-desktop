// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenSetup.h"

// Taking a photo with this computer's camera. See "Take a photo" in
// docs/hig/workflows.md. Import LumenCamera.inc once per app and link libv4l2.
//
// The camera is opened by the app itself, never by a helper, so the privacy
// indicator names the app and the camera cannot outlive it. Nothing here
// looks for a camera. Ask the service that already knows, without opening
// anything, and offer the action only when it names one: desktop/media.py
// behind System Settings, and the `state` answer of welcome/helper.
//
// LUMEN_CAMERA_SOURCE stands in for the camera in tests: a picture, or a
// folder of pictures shown in turn. Anything else that is not a camera gives
// no picture at all, which is how a camera in use by another app looks.
// LUMEN_CAMERA_UNUSED, in milliseconds, makes a camera that is left on turn
// off sooner than LMTimeCameraUnused, so that a test need not wait for it.
// It cannot make the camera stay on for longer.

// A camera, giving the picture people expect of themselves: the middle
// square, mirrored. It reads in a thread of its own, so a slow or silent
// camera never holds the window up.
@interface LMCamera : NSObject {
    NSString *device;
    struct LMCameraFeed *feed;
    unsigned long seen;
}
- (id)initWithDevice:(NSString *)path;
- (void)open;
// Returns once the camera is closed. Safe to call twice, and done on dealloc.
- (void)close;
- (BOOL)isOpen;
// The newest picture if one has arrived since the last call, otherwise nil.
- (NSBitmapImageRep *)nextPicture;
// Atomically captures any unseen square picture and the latest full mirrored frame.
- (NSBitmapImageRep *)capturePicture:(NSBitmapImageRep **)outFull;
@end

// On-device head-and-shoulders portrait framing for an RGB bitmap.
// Returns YES when a real face with interior features is detected, writing
// normalized crop center (0..1) and square zoom (1.0..2.5); returns NO
// (writing 0.5, 0.5, 1.0) on flat shapes, gradients or non-portrait scenes.
BOOL LMDetectPortraitFocus(NSBitmapImageRep *rep, CGFloat *outCenterX, CGFloat *outCenterY, CGFloat *outZoom);

typedef enum {
    LMCameraOff,       // Nothing to show, and the camera is closed.
    LMCameraStarting,  // Open, with no picture yet.
    LMCameraLive,
    LMCameraSilent,    // Open, and no picture is arriving.
    LMCameraStill,     // A photo. The camera is closed.
    LMCameraPaused     // Closed because nobody could see its picture, or nobody used its window.
} LMCameraState;

// Posted by a camera view that has just closed its camera because nobody
// could see the picture, or because it was left on.
extern NSString * const LMCameraDidPauseNotification;

// The live picture, then the photo, in the shape the sign-in screen gives an
// account's picture. While there is nothing to show it says why, in the
// app's words. It closes the camera when a photo is taken, when it leaves
// its window, when that window closes and when the app quits.
//
// A camera is never open while nobody can see its picture. The view also
// closes it when its window is minimized, when the app is hidden, when the
// compositor shows the window on no screen (minimized from the header or the
// dock, on a workspace that is not on show, or with its screens turned off)
// and when the session locks, which is where idle, sleep and a lock asked of
// the system all arrive. It is then LMCameraPaused, shows the paused sentence
// and posts LMCameraDidPauseNotification. It never opens the camera again by
// itself: the app turns an action of its own, such as its primary button,
// into the one that calls -startWithDevice:. LMPhotoSheet does this for a
// sheet.
// Losing focus closes nothing: a window behind another is still in view.
//
// A camera is not left on either. After LMTimeCameraUnused with no key and no
// pointer in its window the view closes it the same way, into the same
// state. A key, a button, a pointer that moves and an action asked for by
// assistive technology each start the count again, and so does turning the
// camera on. A photo is not a camera, so nothing counts while one is shown.
// LumenStep's theme tells the view when its window was last used. Under
// another theme the count runs from when the camera was turned on.
@interface LMCameraView : NSView {
    LMCamera *camera;
    NSTimer *clock;
    NSImage *picture;
    NSBitmapImageRep *sourceRep;
    NSString *viewName, *starting, *live, *silent, *still, *paused;
    LMCameraState state;
    NSTimeInterval since, drawn, cost, used, unused;
    CGFloat cropCenterX, cropCenterY, cropZoom;
    CGFloat autoCenterX, autoCenterY, autoZoom;
    NSPoint dragStartPoint;
    CGFloat dragStartCX, dragStartCY;
    int pressedControl;
    BOOL waiting, interactiveCrop, hasAutoCrop, fileSource, cropDirty, draggingCrop;
}
// What a screen reader calls the view, and one sentence for each state. The
// starting and silent sentences are also drawn where the picture would be.
- (void)setName:(NSString *)name starting:(NSString *)first live:(NSString *)second
         silent:(NSString *)third still:(NSString *)fourth;
// The sentence for a camera that closed because nobody could see its picture
// or because it was left on: one sentence, true of both. It should say that
// the camera is off, since the action beside it turns it on.
- (void)setPausedSentence:(NSString *)sentence;
// Opens the camera, unless nobody could see its picture now: then the view
// is LMCameraPaused at once.
- (void)startWithDevice:(NSString *)path;
- (void)stop;
- (LMCameraState)state;
// The picture on show becomes the photo and the camera closes. nil, and the
// camera stays open, while no picture is arriving.
- (NSImage *)takePhoto;
// Show a photo taken earlier.
- (void)showPhoto:(NSImage *)photo;
// Show an image in still mode for framing and cropping, optionally mirrored
// and smart-centered on any detected portrait.
- (void)showEditableImage:(NSImage *)image mirrored:(BOOL)mirrored autoCrop:(BOOL)autoCrop;
- (NSImage *)photo;
- (NSImage *)croppedPhoto;
- (void)setInteractiveCrop:(BOOL)enabled;
- (BOOL)interactiveCrop;
- (BOOL)hasSmartCrop;
- (CGFloat)cropZoom;
- (NSPoint)cropCenter;
- (void)setCropCenter:(NSPoint)center zoom:(CGFloat)zoom;
- (void)zoomBy:(CGFloat)delta;
- (void)panByX:(CGFloat)dx Y:(CGFloat)dy;
- (void)applySmartCrop;
- (void)resetCrop;
@end

// A photo as a PNG in a folder only this account can read, for the service
// that sets the picture. One photo is kept: saving replaces the last. Returns
// the file's path, or nil when it could not be written.
NSString *LMCameraSavePhoto(NSImage *photo);
// Remove that folder, once nothing is reading from it.
void LMCameraForgetPhotos(void);

// A setup flow's page body: the camera view with a line under it for
// something that just happened. Use one for the live picture and another for
// the photo, so the two pages keep the picture in the same place. In one
// column it asks the page for the picture at full size, and the symbol gives
// way to it.
@interface LMSetupPhoto : LMSetupPane {
    LMCameraView *camera;
    NSTextField *caption;
}
- (LMCameraView *)cameraView;
- (void)setCaption:(NSString *)text attention:(BOOL)attention;
- (CGFloat)lumenSetupNeededHeightForWidth:(CGFloat)width;
@end
