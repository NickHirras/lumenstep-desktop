// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenPhotoSheet.h"
#import "LumenForm.inc"
#import "LumenCamera.inc"

@interface LMPhotoSheet ()
- (void)lmSync;
- (void)lmRetake:(id)sender;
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
    NSView *page = [sheet->body documentView];
    sheet->camera = [[[LMCameraView alloc] initWithFrame:NSZeroRect] autorelease];
    [page addSubview:sheet->camera];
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
- (void)dealloc {
    [camera stop];
    [device release]; [takeVerb release]; [useVerb release]; [problem release]; [path release];
    [super dealloc];
}
- (LMCameraView *)cameraView { return camera; }
- (NSString *)photoPath { return confirmed ? path : nil; }
- (void)start {
    if (dismissed) return;
    [camera startWithDevice:device];
    [self lmSync];
}
// The verb, and whether the way back to the live picture is on offer.
- (void)lmSync {
    BOOL photo = [camera state] == LMCameraStill;
    NSWindow *owner = [self window];
    BOOL held = [owner firstResponder] == retakeButton;
    [confirmButton setTitle:photo ? useVerb : takeVerb];
    alternativeButton = photo ? retakeButton : nil;
    // A short window keeps its actions in the scrolling body. This one follows the others there.
    if ([retakeButton superview] != [cancelButton superview]) [[cancelButton superview] addSubview:retakeButton];
    [retakeButton setHidden:!photo];
    if (!photo && held) [owner makeFirstResponder:confirmButton];
    [self setTextScale:textScale touch:touch rightToLeft:rtl];
}
- (void)lmSay:(NSString *)text {
    if ([[caption stringValue] isEqual:text ?: @""]) return;
    [caption setStringValue:text ?: @""];
    LMAnnounce(caption, text);
}
- (void)lmRetake:(id)sender {
    if (dismissed) return;
    [self lmSay:nil];
    [self start];
    [[self window] makeFirstResponder:confirmButton];
}
// Take the photo, then use it. While no picture is arriving the verb does nothing.
- (void)confirm:(id)sender {
    if (dismissed) return;
    if ([camera state] != LMCameraStill) {
        if ([camera takePhoto]) [self lmSync];
        return;
    }
    [path autorelease];
    path = [LMCameraSavePhoto([camera photo]) copy];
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
        else if (focus == retakeButton) [self lmRetake:self];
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
    return NO;
}
@end
