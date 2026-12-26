// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenPhotoSheet.h"
#import "LumenForm.inc"
#import "LumenCamera.inc"

@interface LMPhotoSheet ()
- (void)lmSync;
- (void)lmRetake:(id)sender;
- (void)lmPaused:(NSNotification *)note;
@end

@implementation LMPhotoSheet
+ (instancetype)presentPhotoIn:(NSWindow *)owner header:(CGFloat)inset device:(NSString *)source
    title:(NSString *)title explanation:(NSString *)message take:(NSString *)take use:(NSString *)use
    retake:(NSString *)retake unsaved:(NSString *)unsaved target:(id)receiver action:(SEL)selector {
    NSParameterAssert([take length] && [use length] && [retake length]);
    LMPhotoSheet *sheet = [super presentIn:owner header:inset title:title explanation:message ?: @""
        confirm:take target:receiver action:selector];
    if (!sheet) return nil;
    // Taking a photo loses nothing: the verb is the accent primary and Return is its key.
    sheet->constructive = YES;
    [sheet->cancelButton setKeyEquivalent:@""];
    [owner setDefaultButtonCell:nil];
    sheet->device = [source copy];
    sheet->takeVerb = [take copy];
    sheet->useVerb = [use copy];
    sheet->problem = [unsaved copy];
    sheet->liveExplanation = [message copy];
    NSView *page = [sheet->body documentView];
    sheet->camera = [[[LMCameraView alloc] initWithFrame:NSZeroRect] autorelease];
    [sheet->camera setInteractiveCrop:YES];
    [page addSubview:sheet->camera];
    [[NSNotificationCenter defaultCenter] addObserver:sheet selector:@selector(lmPaused:)
        name:LMCameraDidPauseNotification object:sheet->camera];
    sheet->caption = LMFormLabel(page, @"");
    [sheet->caption setAlignment:NSCenterTextAlignment];
    // Offered only once there is a photo to take again.
    sheet->retakeButton = [sheet button:retake action:@selector(lmRetake:)];
    ((LMReviewButton *)sheet->retakeButton)->role = LMButtonRoleSecondary;
    [sheet->retakeButton setHidden:YES];
    [sheet setTextScale:sheet->textScale touch:sheet->touch rightToLeft:sheet->rtl];
    [owner makeFirstResponder:sheet->confirmButton];
    return sheet;
}
+ (instancetype)presentCropIn:(NSWindow *)owner header:(CGFloat)inset image:(NSImage *)image
    title:(NSString *)title explanation:(NSString *)message use:(NSString *)use
    target:(id)receiver action:(SEL)selector {
    NSParameterAssert([use length]);
    if (!image || !LMCameraBitmapFromImage(image, NO)) return nil;
    LMPhotoSheet *sheet = [super presentIn:owner header:inset title:title explanation:message ?: @""
        confirm:use target:receiver action:selector];
    if (!sheet) return nil;
    sheet->constructive = YES;
    [sheet->cancelButton setKeyEquivalent:@""];
    [owner setDefaultButtonCell:nil];
    sheet->takeVerb = [use copy];
    sheet->useVerb = [use copy];
    sheet->problem = [@"The picture could not be saved." copy];
    NSView *page = [sheet->body documentView];
    sheet->camera = [[[LMCameraView alloc] initWithFrame:NSZeroRect] autorelease];
    [sheet->camera setName:@"Picture" starting:nil live:nil silent:nil still:@"Chosen picture"];
    [sheet->camera setInteractiveCrop:YES];
    [sheet->camera showEditableImage:image mirrored:NO autoCrop:YES];
    [page addSubview:sheet->camera];
    sheet->caption = LMFormLabel(page, @"");
    [sheet->caption setAlignment:NSCenterTextAlignment];
    [sheet lmSync];
    [owner makeFirstResponder:sheet->confirmButton];
    return sheet;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self name:LMCameraDidPauseNotification object:nil];
    [camera stop];
    [device release]; [takeVerb release]; [useVerb release]; [turnOnVerb release]; [problem release]; [path release];
    [liveExplanation release];
    [super dealloc];
}
- (LMCameraView *)cameraView { return camera; }
- (NSString *)photoPath { return confirmed ? path : nil; }
- (void)setPausedSentence:(NSString *)sentence turnOn:(NSString *)verb {
    [camera setPausedSentence:sentence];
    [turnOnVerb autorelease]; turnOnVerb = [verb copy];
}
// The camera closed because nobody could see its picture. The verb now turns it on.
- (void)lmPaused:(NSNotification *)note {
    if (!dismissed) [self lmSync];
}
- (void)start {
    if (dismissed || !device) return;
    [camera startWithDevice:device];
    [self lmSync];
}
// The verb, and whether the way back to the live picture is on offer.
- (void)lmSync {
    BOOL photo = [camera state] == LMCameraStill;
    NSWindow *owner = [self window];
    BOOL held = retakeButton && [owner firstResponder] == retakeButton;
    BOOL off = [camera state] == LMCameraPaused && [turnOnVerb length];
    [confirmButton setTitle:photo ? useVerb : off ? turnOnVerb : takeVerb];
    if (retakeButton && explanation)
        [explanation setStringValue:photo ? @"Drag to reposition, or scroll to zoom." : (liveExplanation ?: @"")];
    alternativeButton = (photo && retakeButton) ? retakeButton : nil;
    // A short window keeps its actions in the scrolling body. This one follows the others there.
    if (retakeButton) {
        if ([retakeButton superview] != [cancelButton superview]) [[cancelButton superview] addSubview:retakeButton];
        [retakeButton setHidden:!photo];
    }
    if (!photo && held) [owner makeFirstResponder:confirmButton];
    [self setTextScale:textScale touch:touch rightToLeft:rtl];
}
- (void)lmSay:(NSString *)text {
    if ([[caption stringValue] isEqual:text ?: @""]) return;
    [caption setStringValue:text ?: @""];
    LMAnnounce(caption, text);
}
- (void)lmRetake:(id)sender {
    if (dismissed || !device) return;
    [self lmSay:nil];
    [self start];
    [[self window] makeFirstResponder:confirmButton];
}
// Take the photo, then use it. While no picture is arriving the verb does
// nothing, and once the camera has closed by itself the verb opens it.
- (void)confirm:(id)sender {
    if (dismissed) return;
    if ([camera state] == LMCameraPaused) {
        [self start];
        return;
    }
    if ([camera state] != LMCameraStill) {
        if ([camera takePhoto]) [self lmSync];
        return;
    }
    [path autorelease];
    path = [LMCameraSavePhoto([camera croppedPhoto]) copy];
    if (path) [super confirm:sender];
    else [self lmSay:problem];
}
- (void)finish:(BOOL)accepted closing:(BOOL)closing {
    [camera stop];
    [super finish:accepted closing:closing];
}

- (void)refreshColors:(NSNotification *)note {
    [super refreshColors:note];
    BOOL dark = LMIsDark();
    [caption setTextColor:LMRawColor(dark ? LMPaletteDarkDanger : LMPaletteLightDanger)];
}
- (void)setTextScale:(CGFloat)scale touch:(BOOL)coarse rightToLeft:(BOOL)rightToLeft {
    [caption setFont:LMFont(LMTypeLabelSize * (scale > 0 ? scale : 1), NO)];
    [retakeButton setFont:LMFont(LMTypeActionSize * (scale > 0 ? scale : 1), YES)];
    [super setTextScale:scale touch:coarse rightToLeft:rightToLeft];
}
// The title and explanation, the picture as large as the window allows, and
// a line kept for a photo that could not be saved.
- (CGFloat)measureBody:(CGFloat)width {
    CGFloat y = [super measureBody:width];
    if (!camera) return y;
    y += LMSpace4;
    CGFloat extent = MIN(side, width);
    [camera setFrame:NSMakeRect(floor((width - extent) / 2.0), y, extent, extent)];
    y += extent + LMSpace2;
    CGFloat line = ceil(LMTypeLabelHeight * textScale);
    [caption setFrame:NSMakeRect(0, y, width, line)];
    return y + line;
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    if (camera && body && !dismissed) {
        NSRect bounds = [self bounds];
        CGFloat inset = LMPageInset(NSWidth(bounds));
        CGFloat inner = MAX(1, MIN(LMSizeSheet, NSWidth(bounds) - 2 * LMSpace4) - 2 * inset);
        side = 0;
        CGFloat rest = [self measureBody:inner] + LMSpace6 + [self arrangeActionsAt:NSZeroPoint width:inner]
            + 2 * inset + LMSpace4;
        side = floor(MAX(LMPhotoSheetSideMin, MIN(MIN(LMSizeCameraPreview, inner), NSHeight(bounds) - rest)));
    }
    [super resizeSubviewsWithOldSize:old];
}

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (dismissed || [event type] != NSKeyDown) return NO;
    if ([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask)) return NO;
    NSString *key = [event charactersIgnoringModifiers];
    NSWindow *owner = [self window];
    id focus = [owner firstResponder];
    if ([key isEqual:@"\033"]) {
        if (![event isARepeat]) [self cancel:self];
        return YES;
    }
    if ([key isEqual:@"\r"] || [key isEqual:@"\n"] || [key isEqual:@"\003"]) {
        // A focused button answers for itself. Anywhere else Return is the verb.
        if ([event isARepeat]) return YES;
        if (focus == cancelButton) [self cancel:self];
        else if (retakeButton && focus == retakeButton) [self lmRetake:self];
        else [self confirm:self];
        return YES;
    }
    if ([key isEqual:@"\t"] || [key isEqual:@"\031"]) {
        // In reading order. alternativeButton is nil until there is a photo.
        NSArray *order = alternativeButton ? [NSArray arrayWithObjects:alternativeButton, cancelButton, confirmButton, nil]
            : [NSArray arrayWithObjects:cancelButton, confirmButton, nil];
        BOOL reverse = ([event modifierFlags] & NSShiftKeyMask) || [key isEqual:@"\031"];
        NSUInteger i = [order indexOfObjectIdenticalTo:focus];
        NSView *next = [order objectAtIndex:i == NSNotFound ? 0 : (i + (reverse ? [order count] - 1 : 1)) % [order count]];
        [owner makeFirstResponder:next];
        if ([next isDescendantOf:[body documentView]])
            [[body documentView] scrollRectToVisible:[next convertRect:[next bounds] toView:[body documentView]]];
        return YES;
    }
    if ([camera state] == LMCameraStill && [camera interactiveCrop] && [key length] == 1) {
        unichar ch = [key characterAtIndex:0];
        if (ch == '+' || ch == '=') { [camera zoomBy:0.2]; return YES; }
        if (ch == '-' || ch == '_') { [camera zoomBy:-0.2]; return YES; }
        if (ch == '0') { [camera resetCrop]; return YES; }
        if (ch == 'a' || ch == 'A') {
            if ([camera hasSmartCrop]) [camera applySmartCrop];
            else [camera resetCrop];
            return YES;
        }
        if (ch == NSLeftArrowFunctionKey) { [camera panByX:-0.06 Y:0]; return YES; }
        if (ch == NSRightArrowFunctionKey) { [camera panByX:0.06 Y:0]; return YES; }
        if (ch == NSUpArrowFunctionKey) { [camera panByX:0 Y:-0.06]; return YES; }
        if (ch == NSDownArrowFunctionKey) { [camera panByX:0 Y:0.06]; return YES; }
    }
    return NO;
}
@end
