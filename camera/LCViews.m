// SPDX-License-Identifier: GPL-2.0-or-later
#import "LCViews.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenTransition.inc"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenScroll.inc"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenImageCollection.inc"
#import "../kit/LumenIcons.h"
#import "../kit/LumenLayout.h"
#import "../kit/LumenSidebar.inc"
#import "../kit/LumenClipboard.h"
#import "../kit/LumenFormats.h"
#import <GNUstepGUI/GSTheme.h>
#include <sys/stat.h>
#include <unistd.h>

static inline BOOL LCRTL(NSView *v) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenRightToLeft"] || LMViewIsRTL(v);
}

// A photo keeps when it was taken as 2026-12-12 14:05 or 2026-12-12, which names
// its folder and goes to other programs. This is the same for a person to read:
// 12 Dec 2026, 14:05. Anything else, such as "On USB Camera", is shown as it is.
static NSString *LCShownDate(NSString *stamp) {
    int year, month, day, hour = -1, minute = 0, used = 0;
    int found = stamp ? sscanf([stamp UTF8String], "%4d-%2d-%2d%n %2d:%2d%n", &year, &month, &day, &used, &hour, &minute, &used) : 0;
    if (found < 3 || (NSUInteger)used != [stamp length] || found == 4) return stamp;
    // The camera's clock had no zone, so none is applied to it.
    NSCalendarDate *taken = [NSCalendarDate dateWithYear:year month:month day:day hour:MAX(hour, 0) minute:minute second:0
        timeZone:[NSTimeZone timeZoneForSecondsFromGMT:0]];
    if (!taken) return stamp;
    return found == 5 ? LMFormatDateTime(taken, nil, LMDateYear) : LMFormatDate(taken, nil, LMDateYear);
}

@interface LCWindow : LMDocumentWindow
@end
@implementation LCWindow
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    return [(LCCameraController *)[self delegate] handleKey:event] || [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent *)event {
    if ([event type]==NSKeyDown && [(LCCameraController *)[self delegate] handleKey:event]) return;
    [super sendEvent:event];
}
@end

@interface LCPanel : NSView {
@public
    BOOL isInspectorPane;
    BOOL isActivityPanel;
    BOOL showSubbarRule;
    NSRect navRect;
    NSRect detailRect;
    NSRect inspectorRect;
}
@end
@implementation LCPanel
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    if (isInspectorPane) {
        [LMRawColor(p.controlBg) set];
        NSRectFill(NSIntersectionRect(dirty, b));
        return;
    }
    if ([self enclosingScrollView]) {
        [LMRawColor(p.sidebarBg) set];
        NSRectFill(NSIntersectionRect(dirty, b));
        return;
    }
    if (isActivityPanel) {
        [LMRawColor(p.windowBg) set];
        NSRectFill(NSIntersectionRect(dirty, b));
        [LMRawColor(p.headerBg) set];
        NSRectFill(NSMakeRect(0, 0, NSWidth(b), LMSizeHeader));
        [LMRawColor(p.border) set];
        NSRectFill(NSMakeRect(0, LMSizeHeader - LMStrokeRule, NSWidth(b), LMStrokeRule));
        NSRectFill(NSMakeRect(0, NSHeight(b) - LMSizeHeader, NSWidth(b), LMStrokeRule));
        return;
    }
    [LMRawColor(p.canvas) set];
    NSRectFill(NSIntersectionRect(dirty, b));
    if (!NSIsEmptyRect(navRect)) {
        [LMRawColor(p.sidebarBg) set];
        NSRectFill(navRect);
    }
    if (!NSIsEmptyRect(inspectorRect)) {
        [LMRawColor(p.controlBg) set];
        NSRectFill(inspectorRect);
    }
    [LMRawColor(p.headerBg) set];
    NSRectFill(NSMakeRect(0, 0, NSWidth(b), LMSizeHeader));
    [LMRawColor(p.windowBg) set];
    NSRectFill(NSMakeRect(0, NSHeight(b) - LMSizeHeader, NSWidth(b), LMSizeHeader));

    BOOL rtl = LCRTL(self);
    [LMRawColor(p.border) set];
    NSRectFill(NSMakeRect(0, LMSizeHeader - LMStrokeRule, NSWidth(b), LMStrokeRule));
    NSRectFill(NSMakeRect(0, NSHeight(b) - LMSizeHeader, NSWidth(b), LMStrokeRule));
    if (!NSIsEmptyRect(navRect) && NSWidth(navRect) < NSWidth(b)) {
        CGFloat ruleX = rtl ? NSMinX(navRect) : NSMaxX(navRect) - LMStrokeRule;
        NSRectFill(NSMakeRect(ruleX, NSMinY(navRect), LMStrokeRule, NSHeight(navRect)));
    }
    if (!NSIsEmptyRect(detailRect) && showSubbarRule) {
        NSRectFill(NSMakeRect(NSMinX(detailRect), NSMinY(detailRect) + LMSizeHeader - LMStrokeRule,
                              NSWidth(detailRect), LMStrokeRule));
    }
    if (!NSIsEmptyRect(inspectorRect) && NSWidth(inspectorRect) > 1 && NSWidth(inspectorRect) < NSWidth(b)) {
        CGFloat ruleX = rtl ? NSMaxX(inspectorRect) - LMStrokeRule : NSMinX(inspectorRect);
        NSRectFill(NSMakeRect(ruleX, NSMinY(inspectorRect), LMStrokeRule, NSHeight(inspectorRect)));
    }
}
@end

@interface LCModeSegments : LMSegments
@end
@implementation LCModeSegments
- (void)drawSymbolAtIndex:(NSInteger)index inRect:(NSRect)rect color:(NSColor *)color {
    BOOL rtl = LCRTL(self);
    LMIcon icon = index == 0 ? LMIconGrid : (index == 1 ? LMIconImage : LMIconVideo);
    LMDrawIcon(icon, rect, color, rtl);
}
@end

static void imageIn(NSImage *image, NSRect r, CGFloat radius, BOOL border, unsigned borderHex) {
    NSSize size = [image size];
    if (size.width<=0 || size.height<=0 || NSWidth(r)<=0 || NSHeight(r)<=0) return;
    CGFloat z = MIN(NSWidth(r)/size.width,NSHeight(r)/size.height);
    NSRect fit = NSMakeRect(round(NSMidX(r)-size.width*z/2),round(NSMidY(r)-size.height*z/2),
                            round(size.width*z),round(size.height*z));
    [NSGraphicsContext saveGraphicsState];
    NSBezierPath *clip = radius > 0
        ? [NSBezierPath bezierPathWithRoundedRect:fit xRadius:radius yRadius:radius]
        : [NSBezierPath bezierPathWithRect:fit];
    [clip addClip];
    [image drawInRect:fit fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
    [NSGraphicsContext restoreGraphicsState];
    if (border && NSWidth(fit) > 2 && NSHeight(fit) > 2) {
        NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(fit, 0.5, 0.5)
                                                                xRadius:radius yRadius:radius];
        [LMRawColor(borderHex) setStroke];
        [outline setLineWidth:LMStrokeRule];
        [outline stroke];
    }
}

typedef struct {
    LMSpring spring;
    BOOL initialized;
} LCBadgeSpring;

@interface LCImages : LMImageCollection {
@public LCCameraController *owner;
    NSMutableData *badgeSprings;
    NSArray *springKeys;
    LMControlMotion tileMotion;
    NSUInteger pressedIndex, activePressIndex, hoveredIndex;
    NSTrackingRectTag tracking;
    NSTimeInterval badgeRequested;
}
- (void)resetTileStates;
@end
@implementation LCImages
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        pressedIndex = activePressIndex = hoveredIndex = NSNotFound;
        badgeSprings = [[NSMutableData alloc] init];
    }
    return self;
}
- (void)dealloc {
    if (tracking) [self removeTrackingRect:tracking];
    [badgeSprings release];
    [springKeys release];
    [super dealloc];
}
- (void)resetTileStates {
    pressedIndex = activePressIndex = hoveredIndex = NSNotFound;
    tileMotion = (LMControlMotion){0};
}
- (void)refreshTracking {
    if (tracking) { [self removeTrackingRect:tracking]; tracking = 0; }
    if ([self window] && !NSIsEmptyRect([self visibleRect]))
        tracking = [self addTrackingRect:[self visibleRect] owner:self userData:NULL assumeInside:NO];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    [self refreshTracking];
}
- (void)mouseEntered:(NSEvent *)e {
    NSPoint pt = [self convertPoint:[e locationInWindow] fromView:nil];
    hoveredIndex = LMCollectionIndexAtPoint(layout, pt);
    [self setNeedsDisplay:YES];
}
- (void)mouseMoved:(NSEvent *)e {
    NSPoint pt = [self convertPoint:[e locationInWindow] fromView:nil];
    NSUInteger next = LMCollectionIndexAtPoint(layout, pt);
    if (next != hoveredIndex) {
        hoveredIndex = next;
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseExited:(NSEvent *)e {
    if (hoveredIndex != NSNotFound) {
        hoveredIndex = NSNotFound;
        [self setNeedsDisplay:YES];
    }
}
- (void)syncBadgeBuffer {
    NSArray *keys = [selection keys];
    if (springKeys && [springKeys isEqualToArray:keys] &&
        [badgeSprings length] == [keys count] * sizeof(LCBadgeSpring)) {
        return;
    }
    [springKeys release];
    springKeys = [keys copy];
    [badgeSprings setLength:[keys count] * sizeof(LCBadgeSpring)];
    memset([badgeSprings mutableBytes], 0, [badgeSprings length]);
}
- (NSString *)accessibilityLabel { return strip ? @"Filmstrip" : @"Photos by filename"; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [[owner visibleItems] count]) return nil;
    LCPhotoItem *it = [[owner visibleItems] objectAtIndex:i];
    return [NSString stringWithFormat:@"%@, %@, %@, %@, %lu of %lu",[it filename],
        LCShownDate([it captureDateDisplay]) ?: @"Undated",[it cameraDisplayName] ?: [it format],
        [it isImported] ? @"Imported" : @"New",(unsigned long)i+1,(unsigned long)layout.count];
}
- (void)drawRect:(NSRect)dirty {
    [self syncBadgeBuffer];
    BOOL holding = (pressedIndex != NSNotFound);
    if (holding) activePressIndex = pressedIndex;
    LMControlUpdate(&tileMotion, self, YES, hoveredIndex != NSNotFound, holding, NO);
    if (!holding && tileMotion.press.value <= 0.002) activePressIndex = NSNotFound;
    [super drawRect:dirty];
}
- (void)drawImageAtIndex:(NSUInteger)i inRect:(NSRect)r selected:(BOOL)selected {
    if (i >= [[owner visibleItems] count]) return;
    LCPhotoItem *it = [[owner visibleItems] objectAtIndex:i];
    LMPalette p = LMPaletteCurrent();
    BOOL reduced = LMReducedMotion();
    CGFloat press = (i == activePressIndex && !reduced) ? MAX(0.0, tileMotion.press.value) : 0.0;
    if (i == hoveredIndex && !selected && pressedIndex == NSNotFound && tileMotion.wash.value > 0.001) {
        NSRect hoverBox = NSInsetRect(r, -LMSpace1, -LMSpace1);
        [[LMRawColor(p.ink) colorWithAlphaComponent:MIN(LMOpacityHover, tileMotion.wash.value)] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:hoverBox xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    }
    NSRect picture = r;
    if (!strip) picture.size.height -= LMSizeTouchTarget;
    if (press > 0.001) {
        CGFloat dx = NSWidth(picture) * 0.02 * press;
        CGFloat dy = NSHeight(picture) * 0.02 * press;
        picture = NSInsetRect(picture, dx, dy);
    }
    CGFloat radius = LMInterpolateRadius(LMRadiusControl, LMRadiusControlPressed, press);
    NSImage *image = [it thumbnailImage];
    if (image) imageIn(image, picture, radius, YES, p.border);
    else LMLabel(@"No preview",NSMinX(r),NSMidY(picture),NSWidth(r),LMTypeLabelSize,NO,p.mutedStrong);

    CGFloat badgeScale = selected ? 1.0 : 0.0;
    if (i * sizeof(LCBadgeSpring) + sizeof(LCBadgeSpring) <= [badgeSprings length]) {
        LCBadgeSpring *bs = ((LCBadgeSpring *)[badgeSprings mutableBytes]) + i;
        NSTimeInterval now = LMMotionNow();
        LMSpringTargetSpec(&bs->spring, selected ? 1.0 : 0.0, now, LMSpringSpatialFast, !bs->initialized || reduced);
        bs->initialized = YES;
        if (LMSpringAdvance(&bs->spring, now)) LMRequestFrame(self, &badgeRequested);
        badgeScale = MAX(0.0, bs->spring.value);
    }
    badgeScale *= (1.0 - (reduced ? 0.0 : LMSpringCompression * press));
    if (badgeScale > 0.02) {
        CGFloat side = LMSizeIcon * badgeScale;
        NSPoint center = NSMakePoint(NSMinX(r) + LMSpace1 + LMSizeIcon / 2.0,
                                     NSMinY(r) + LMSpace1 + LMSizeIcon / 2.0);
        NSRect check = NSMakeRect(center.x - side / 2.0, center.y - side / 2.0, side, side);
        [LMRawColor(p.accentFill) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:check] fill];
        CGFloat iconInset = MAX(1.5, 2.0 * badgeScale);
        if (NSWidth(check) > iconInset * 2)
            LMDrawIcon(LMIconCheck, NSInsetRect(check, iconInset, iconInset), LMRawColor(p.onAccent), NO);
    }
    if (strip) return;
    CGFloat y = NSMaxY(r) - LMSizeTouchTarget + LMSpace2;
    LMLabel([it filename],NSMinX(r),y,NSWidth(r),LMTypeLabelSize,YES,p.ink);
    NSString *meta = [NSString stringWithFormat:@"%@  ·  %@",[it isImported] ? @"Imported" : LCShownDate([it captureDateDay]) ?: @"Undated",[it formattedFileSize]];
    LMLabel(meta,NSMinX(r),y+LMTypeLabelHeight,NSWidth(r),LMTypeCaptionSize,NO,[it isImported] ? p.success : p.mutedStrong);
}
- (void)mouseDown:(NSEvent *)event {
    NSUInteger hit = LMCollectionIndexAtPoint(layout, [self convertPoint:[event locationInWindow] fromView:nil]);
    pressedIndex = hit;
    if (hit != NSNotFound) {
        activePressIndex = hit;
        if ([event clickCount] == 1) LMControlActivate(&tileMotion, self);
    }
    [super mouseDown:event];
    if ([event clickCount] >= 2) pressedIndex = NSNotFound;
}
- (void)mouseUp:(NSEvent *)event {
    if (pressedIndex != NSNotFound) {
        pressedIndex = NSNotFound;
        [self setNeedsDisplay:YES];
    }
    [super mouseUp:event];
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
    if (key == ' ' && ![event isARepeat] && [selection focusIndex] < layout.count) {
        activePressIndex = [selection focusIndex];
        pressedIndex = activePressIndex;
        LMControlActivate(&tileMotion, self);
    }
    [super keyDown:event];
}
- (void)keyUp:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
    if (key == ' ' && pressedIndex != NSNotFound) {
        pressedIndex = NSNotFound;
        [self setNeedsDisplay:YES];
    }
    [super keyUp:event];
}
- (void)selectionChanged { [owner layoutViews]; [super selectionChanged]; }
- (BOOL)openImageAtIndex:(NSUInteger)i {
    [self resetTileStates];
    [owner setViewMode:strip ? LCModeGrid : LCModeLoupe];
    return YES;
}
- (NSRect)lumenContextMenuAnchor { return LMCollectionRect(layout,[selection focusIndex]); }
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)e {
    NSUInteger i = [e type]==NSRightMouseDown ?
        LMCollectionIndexAtPoint(layout,[self convertPoint:[e locationInWindow] fromView:nil]) : [selection focusIndex];
    if (i>=layout.count) return nil;
    [selection contextIndex:i]; [self selectionChanged];
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Photo"] autorelease];
    [[menu addItemWithTitle:strip ? @"Grid" : @"Photo" action:@selector(switchView:) keyEquivalent:@""] setTarget:owner];
    [[menu addItemWithTitle:@"Import Selected" action:@selector(importSelected:) keyEquivalent:@""] setTarget:owner];
    return menu;
}
- (NSMenu *)menuForEvent:(NSEvent *)e { return [self lumenContextMenuForEvent:e]; }
@end

@interface LCLocations : LMRowList {
@public LCCameraController *owner;
    NSArray *rows;
    NSUInteger additions;
}
@end
@implementation LCLocations
- (void)dealloc { [rows release]; [super dealloc]; }
- (NSString *)accessibilityLabel { return @"Sources"; }
- (NSString *)findTitleForRow:(NSUInteger)i {
    return i<[rows count] ? [(LCPhotoSource *)[rows objectAtIndex:i] name] : @"Webcam";
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i>=[rows count]) return @"Webcam";
    LCPhotoSource *s = [rows objectAtIndex:i];
    return [NSString stringWithFormat:@"%@, %lu photos, %@",[s name],(unsigned long)([[s items] count]+([s kind]==LCSourceKindImported ? additions : 0)),[s rootPath] ?: [s subtitle]];
}
- (NSRect)rectForRow:(NSUInteger)i {
    return NSMakeRect(LMSpace2,i*LMSizeTouchTarget+LMSpace1,NSWidth([self bounds])-LMSpace4,LMSizeRow);
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i>[rows count] || ![owner canChangeSource]) return NO;
    if (i==[rows count]) [owner selectWebcamView:self];
    else if (i==[rows count]-1) [owner selectImportedLibrary:self];
    else [owner selectSource:[rows objectAtIndex:i]];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i]) return NO;
    [owner enterSource:self];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSUInteger i=0;i<=[rows count];i++)
        if (NSPointInRect(pt,[self rectForRow:i])) { [self activateRow:i]; break; }
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LCRTL(self);
    for (NSUInteger i=0;i<=[rows count];i++) {
        NSRect r = [self rectForRow:i];
        [self drawSelectionForRow:i inRect:r];
        LCPhotoSource *s = i<[rows count] ? [rows objectAtIndex:i] : nil;
        BOOL sel = [[rowSelection indexes] containsIndex:i];
        NSColor *ink = LMRawColor(sel ? p.accentText : p.ink);
        NSRect iconBox = LMLogicalRect(r, NSMakeRect(NSMinX(r)+LMSpace2, NSMinY(r)+LMSpace2, LMSizeIcon, LMSizeIcon), rtl);
        LMDrawIcon(!s ? LMIconVideo : [s kind]==LCSourceKindImported ? LMIconImage : LMIconFolder,
                   iconBox, ink, rtl);
        NSRect titleBox = LMLogicalRect(r, NSMakeRect(NSMinX(r)+LMSizeRow, NSMinY(r)+9, NSWidth(r)-LMSizeMessageRow, 20), rtl);
        LMLabel([s name] ?: @"Webcam", NSMinX(titleBox), NSMinY(titleBox), NSWidth(titleBox), LMTypeLabelSize, YES, sel ? p.accentText : p.ink);
        if (s) {
            NSString *cnt = [NSString stringWithFormat:@"%lu",(unsigned long)([[s items] count]+([s kind]==LCSourceKindImported ? additions : 0))];
            NSRect cntBox = LMLogicalRect(r, NSMakeRect(NSMaxX(r)-LMSizeTarget, NSMinY(r)+10, LMSizeTarget - LMSpace1, 18), rtl);
            LMLabel(cnt, NSMinX(cntBox), NSMinY(cntBox), NSWidth(cntBox), LMTypeCaptionSize, NO, p.mutedStrong);
        }
    }
}
@end

@interface LCLoupe : NSView {
    LCPhotoItem *item;
    NSImage *image;
    CGFloat scale, floorScale, entranceScale;
    BOOL manual, pinching, pinchManual;
    CGFloat pinchScale, pinchFloor;
    NSPoint offset, drag, pinchOffset, pinchTarget;
}
- (void)displayItem:(LCPhotoItem *)photo;
- (void)setEntranceProgress:(CGFloat)progress;
- (void)zoom:(CGFloat)steps at:(NSPoint)point;
- (CGFloat)scale;
@end
@implementation LCLoupe
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) entranceScale = 1.0;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [item release]; [image release]; [super dealloc]; }
- (NSString *)accessibilityLabel { return [item filename]; }
- (CGFloat)scale { return scale; }
- (void)setEntranceProgress:(CGFloat)progress {
    CGFloat next = LMReducedMotion() ? 1.0 : (0.94 + 0.06 * progress);
    if (fabs(next - entranceScale) > 0.0005) {
        entranceScale = next;
        [self setNeedsDisplay:YES];
    }
}
- (void)clamp {
    NSSize size = [image size];
    CGFloat x = size.width*scale-NSWidth([self bounds]), y = size.height*scale-NSHeight([self bounds]);
    offset.x = x<0 ? x/2 : MIN(x,MAX(0,offset.x));
    offset.y = y<0 ? y/2 : MIN(y,MAX(0,offset.y));
    [self setNeedsDisplay:YES];
}
- (void)displayItem:(LCPhotoItem *)photo {
    if (item!=photo) {
        [item release]; item = [photo retain];
        [image release]; image = [[item fullPreviewImage] retain];
        manual = pinching = NO;
    }
    if (!manual) {
        scale = LMCanvasFit([self bounds].size,[image size],NO);
        floorScale = MIN(LMZoomMin,scale);
    }
    [self clamp];
}
- (CGFloat)lumenZoomScale { return image ? scale : 0; }
- (void)lumenSetZoom:(CGFloat)value at:(NSPoint)point phase:(NSInteger)phase {
    if (phase == LMZoomBegin) {
        pinching = YES;
        pinchManual = manual;
        pinchScale = scale;
        pinchFloor = floorScale;
        pinchTarget = pinchOffset = offset;
        return;
    }
    if (phase == LMZoomEnd) {
        pinching = NO;
        return;
    }
    if (phase != LMZoomStep && !pinching) return;
    if (phase == LMZoomCancel) {
        scale = pinchScale;
        floorScale = pinchFloor;
        offset = pinchOffset;
        manual = pinchManual;
        pinching = NO;
    } else {
        if (!image || !isfinite(value) || value <= 0) return;
        if (phase == LMZoomChange && value == pinchScale && scale == pinchScale) return;
        manual = YES;
        CGFloat next = MAX(floorScale,MIN(LMZoomMax,value));
        NSPoint oldOffset = phase == LMZoomChange ? pinchOffset : offset;
        CGFloat oldScale = phase == LMZoomChange ? pinchScale : scale;
        pinchTarget = offset = LMZoomOrigin(oldOffset,point,NSZeroPoint,NSZeroPoint,next/oldScale);
        scale = next;
        if (scale >= LMZoomMin) floorScale = LMZoomMin;
    }
    [self clamp];
    [(LCCameraController *)[[self window] delegate] layoutViews];
}
- (void)lumenPanZoomBy:(NSPoint)translation {
    if (!pinching || !image) return;
    offset = NSMakePoint(pinchTarget.x-translation.x,pinchTarget.y-translation.y);
    [self clamp];
}
- (void)zoom:(CGFloat)steps at:(NSPoint)point {
    if (!scale) return;
    if (!steps) {
        manual = NO;
        [(LCCameraController *)[[self window] delegate] layoutViews];
        return;
    }
    [self lumenSetZoom:isnan(steps) ? 1 : LMZoomBySteps(scale,steps) at:point phase:LMZoomStep];
}
- (BOOL)lumenCanScrollMomentumAtPoint:(NSPoint)windowPoint {
    (void)windowPoint;
    if (!image) return NO;
    NSSize size = [image size], b = [self bounds].size;
    return size.width * scale > b.width + 0.5 || size.height * scale > b.height + 0.5;
}
- (void)scrollWheel:(NSEvent *)e {
    CGFloat ts = MAX(1.0, MIN(2.0, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
    NSPoint d = [e respondsToSelector:@selector(lumenScrollSource)]
        ? LMScrollEventDelta(e, ts, [self bounds].size)
        : NSMakePoint([e deltaX], [e deltaY]);
    if (([e modifierFlags] & NSShiftKeyMask) && fabs(d.x) < 0.01) { d.x = d.y; d.y = 0; }
    offset.x -= d.x; offset.y -= d.y; [self clamp];
    if ([e respondsToSelector:@selector(lumenScrollSource)] &&
        ![e lumenIsMomentum] && [e lumenScrollSource] == 2 &&
        [self lumenCanScrollMomentumAtPoint:[e locationInWindow]] &&
        [[self window] respondsToSelector:@selector(lumenTrackScrollView:at:)])
        [[self window] lumenTrackScrollView:self at:[e locationInWindow]];
}
- (void)mouseDown:(NSEvent *)e { drag = [e locationInWindow]; }
- (void)mouseDragged:(NSEvent *)e {
    NSPoint p = [e locationInWindow];
    offset.x += drag.x-p.x; offset.y += p.y-drag.y; drag=p; [self clamp];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    if (!image) { LMLabel(@"This photo can’t be shown · Reconnect the camera or card, then choose Rescan",8,8,NSWidth([self bounds])-16,14,YES,p.critical); return; }
    NSSize size = [image size];
    NSRect target = NSMakeRect(-offset.x,-offset.y,size.width*scale,size.height*scale);
    if (fabs(entranceScale - 1.0) > 0.001) {
        NSPoint c = NSMakePoint(NSMidX([self bounds]), NSMidY([self bounds]));
        target = NSMakeRect(c.x + (NSMinX(target) - c.x) * entranceScale,
                            c.y + (NSMinY(target) - c.y) * entranceScale,
                            NSWidth(target) * entranceScale,
                            NSHeight(target) * entranceScale);
    }
    imageIn(image, target, LMRadiusSelection, YES, p.border);
}
@end

static NSScrollView *pane(NSView *parent, NSView *document) {
    LMScrollView *scroll = [[[LMScrollView alloc] initWithFrame:NSMakeRect(0,0,200,200)] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setDrawsBackground:NO];
    [scroll setDocumentView:document];
    [parent addSubview:scroll];
    return scroll;
}

static NSTextField *label(NSView *parent) {
    NSTextField *field = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [field setEditable:NO]; [field setSelectable:NO]; [field setBezeled:NO]; [field setBordered:NO]; [field setDrawsBackground:NO];
    [[field cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    [parent addSubview:field];
    return field;
}

static void place(NSView *v, NSRect r) {
    [v setHidden:NSIsEmptyRect(r)];
    if (!NSIsEmptyRect(r) && !NSEqualRects([v frame], r)) [v setFrame:r];
}

@interface LCPhotoTextView : NSTextView
@end
@implementation LCPhotoTextView
- (NSString *)accessibilityLabel { return @"Extracted text"; }
@end

static const CGFloat LCInspectorTextTop = 652;

@interface LCCameraController ()
- (void)leaveWebcam;
- (LCPhotoSource *)folderSourceForPath:(NSString *)path;
- (void)openStartupPhoto:(NSString *)request;
- (void)protectSources;
- (BOOL)canReadText;
- (BOOL)showPhotoAtPath:(NSString *)path name:(NSString *)name query:(NSString *)query;
- (CGFloat)photoTextBottomAtWidth:(CGFloat)w;
- (void)layoutPhotoTextAtWidth:(CGFloat)w palette:(LMPalette)p;
- (LMBarButton *)readButton:(SEL)action in:(NSView *)parent rect:(NSRect)rect title:(NSString *)title;
- (void)toggleInspector:(id)sender;
@end

@implementation LCCameraController

- (id)init {
    self = [super init];
    if (!self) return nil;
    folderSources = [[NSMutableArray alloc] init];
    gphotoSources = [[NSMutableArray alloc] init];
    photoTexts = [NSMutableDictionary new];
    textTasks = [NSMutableArray new];
    inspectorVisible = YES;
    inspectorProgress = 1.0;
    loupeProgress = 0.0;

    NSString *dataDir = nil;
    const char *envData = getenv("LUMEN_CAMERA_DATA_DIR");
    if (envData && envData[0]) dataDir = [NSString stringWithUTF8String:envData];
    else dataDir = [NSHomeDirectory() stringByAppendingPathComponent:@".local/share/lumen-camera"];

    NSString *destDir = nil;
    const char *envDest = getenv("LUMEN_CAMERA_DEST");
    if (envDest && envDest[0]) destDir = [NSString stringWithUTF8String:envDest];
    else destDir = [NSHomeDirectory() stringByAppendingPathComponent:@"Pictures/Imports"];

    importEngine = [[LCImportEngine alloc] initWithDestination:destDir dataDirectory:dataDir];
    importedSource = [[LCPhotoSource alloc] initFolderSourceNamed:@"Imported Photos"
                                                             path:destDir
                                                             kind:LCSourceKindImported];
    webcam = [[LCWebcamController alloc] init];
    return self;
}

- (void)dealloc {
    [self shutdown];
    [inspectorTransition stop];
    [inspectorTransition setLayoutDelegate:nil];
    [inspectorTransition release];
    [forwardPhotoId release];
    [loupeTransition stop];
    [loupeTransition setLayoutDelegate:nil];
    [loupeTransition release];
    [scanWorker cancel];
    [scanWorker release];
    [scanningLabel release];
    [folderSources release];
    [gphotoSources release];
    [importedSource release];
    [activeSource release];
    [importEngine release];
    [webcam release];
    [cameraProblem release];
    [lastWebcamFrame release];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [buttons release]; [visits release]; [stops release]; [visibleButtons release]; [labels release];
    [visible release]; [batch release]; [batchDestination release]; [result release];
    [photoTexts release]; [textTasks release]; [pendingPhotoPath release];
    [activityWindow release];
    [window release];
    [super dealloc];
}

- (void)shutdown { [webcam deactivate]; [self cancelTextJob]; }

- (void)transition:(LMTransition *)change layoutAtProgress:(CGFloat)p {
    if (change == inspectorTransition) {
        inspectorProgress = p;
    } else if (change == loupeTransition) {
        loupeProgress = p;
        [loupe setEntranceProgress:(viewMode == LCModeLoupe) ? p : 1.0];
    }
    [self layoutViews];
}

- (BOOL)isAnimatingLayout {
    return [inspectorTransition isRunning] || [loupeTransition isRunning];
}
- (CGFloat)inspectorTransitionProgress { return inspectorProgress; }
- (CGFloat)loupeTransitionProgress { return loupeProgress; }
- (LMSegments *)modeSegments { return modeSegments; }
- (LMPillMark *)filterPillMark { return filterPillMark; }
- (LMProgress *)activityProgressIndicator { return activityProgress; }
- (LMTransferStatus *)activityStatusView { return activityStatus; }
- (BOOL)isScanningSource { return scanning; }
- (NSString *)emptyStateText { return [countLabel isHidden] ? nil : [countLabel stringValue]; }

- (void)startApplication {
    buttons = [NSMutableDictionary new];
    labels = [NSMutableDictionary new];
    visits = [NSMutableDictionary new];
    stops = [NSMutableArray new];
    visibleButtons = [NSMutableSet new];
    window = [[LCWindow alloc] initWithContentRect:NSMakeRect(0,0,1240,760)
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSResizableWindowMask|NSMiniaturizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Camera"];
    [window setReleasedWhenClosed:NO];
    [window setAcceptsMouseMovedEvents:YES];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,LMLayoutDetailMin)];
    surface = [[[LCPanel alloc] initWithFrame:[[window contentView] bounds]] autorelease];
    [window setContentView:surface];
    sidebar = [[[LCPanel alloc] initWithFrame:NSZeroRect] autorelease];
    locations = [[[LCLocations alloc] initWithFrame:NSZeroRect] autorelease];
    locations->owner = self;
    [sidebar addSubview:locations];
    sourceScroll = pane(surface,sidebar);
    photos = [[[LCImages alloc] initWithFrame:NSZeroRect] autorelease];
    photos->owner = self;
    photoScroll = pane(surface,photos);

    inspectorReveal = [[[LMRevealView alloc] initWithFrame:NSZeroRect] autorelease];
    [inspectorReveal setAcceptingInput:YES];
    [surface addSubview:inspectorReveal];
    LCPanel *inspPanel = [[[LCPanel alloc] initWithFrame:NSZeroRect] autorelease];
    inspPanel->isInspectorPane = YES;
    inspector = inspPanel;
    infoScroll = pane(inspectorReveal, inspector);
    photoText = [[[LCPhotoTextView alloc] initWithFrame:NSMakeRect(0,0,200,20)] autorelease];
    [photoText setEditable:NO]; [photoText setRichText:NO]; [photoText setDrawsBackground:NO];
    [photoText setFont:LMFont(14,NO)]; [photoText setTextContainerInset:NSZeroSize];
    [[photoText textContainer] setLineFragmentPadding:0];
    [photoText setHidden:YES];
    [inspector addSubview:photoText];

    loupe = [[[LCLoupe alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:loupe];
    still = [[[NSImageView alloc] initWithFrame:NSZeroRect] autorelease];
    [still setImageScaling:NSImageScaleProportionallyUpOrDown];
    [surface addSubview:still];

    filterPillMark = [[[LMPillMark alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:filterPillMark];

    modeSegments = [[[LCModeSegments alloc] initWithFrame:NSMakeRect(0, 0, 258, LMSizeControl)
        labels:[NSArray arrayWithObjects:@"Grid", @"Photo", @"Webcam", nil]
        target:self action:@selector(modeSegmentChanged:)] autorelease];
    [modeSegments setSymbolSize:15 aboveTitle:NO];
    [[modeSegments buttonAtIndex:0] setToolTip:@"All photos (Ctrl+1)"];
    [[modeSegments buttonAtIndex:1] setToolTip:@"One photo, large (Ctrl+2)"];
    [[modeSegments buttonAtIndex:2] setToolTip:@"Webcam (Ctrl+4)"];
    [surface addSubview:modeSegments];

    heading = label(surface); countLabel = label(surface);
    status = [[[LMTransferStatus alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:status];
    webcamLabel = label(surface);
    progress = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
    [progress setWavy:YES];
    [surface addSubview:progress];
    [progress setActive:NO];

    inspectorTransition = [[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
    [inspectorTransition setLayoutDelegate:self];
    [inspectorTransition setExpanded:inspectorVisible animated:NO];

    loupeTransition = [[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
    [loupeTransition setLayoutDelegate:self];
    [loupeTransition setExpanded:NO animated:NO];

    [LMHeaderClass() attachTo:surface title:@"Camera"];
    [window setDelegate:self];
    [(LMWindow *)window restoreUtilityGeometry:nil];
    [self loadInitialSources];

    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(appearance:)
        name:LMAppearanceDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(appearance:)
        name:@"GSThemeDidActivateNotification" object:nil];
    [center addObserver:self selector:@selector(appearance:)
        name:NSSystemColorsDidChangeNotification object:nil];

    [[LMLifetime shared] handleTerminationOnMainThread];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [self enterSource:nil];
    [NSApp activateIgnoringOtherApps:YES];
    NSLog(@"LumenCamera: ready sources=%lu photos=%lu webcamActive=%d",
        (unsigned long)([folderSources count]+[gphotoSources count]),(unsigned long)[visible count],[webcam isActive]);
    [self openStartupPhoto:[[NSUserDefaults standardUserDefaults] stringForKey:@"SelectPhoto"]];
}

- (void)windowWillStartLiveResize:(NSNotification *)n {
    if ([n object] == window) resizingWindow = YES;
}
- (void)windowDidEndLiveResize:(NSNotification *)n {
    if ([n object] == window) { resizingWindow = NO; [self layoutViews]; }
}
- (void)windowDidResize:(NSNotification *)n {
    if ([n object]==window) {
        if ([inspectorTransition isRunning]) [inspectorTransition setExpanded:inspectorVisible animated:NO];
        if ([loupeTransition isRunning]) [loupeTransition setExpanded:(viewMode == LCModeLoupe) animated:NO];
        [self layoutViews];
        [photos revealFocus];
    }
}

- (void)appearance:(NSNotification *)n {
    LMAppearanceRefresh();
    LMPalette p = LMPaletteCurrent();
    [sourceScroll setBackgroundColor:LMRawColor(p.sidebarBg)];
    [[sourceScroll contentView] setBackgroundColor:LMRawColor(p.sidebarBg)];
    [photoScroll setBackgroundColor:LMRawColor(p.canvas)];
    [[photoScroll contentView] setBackgroundColor:LMRawColor(p.canvas)];
    [infoScroll setBackgroundColor:LMRawColor(p.controlBg)];
    [[infoScroll contentView] setBackgroundColor:LMRawColor(p.controlBg)];
    [modeSegments setSelectedIndex:[modeSegments selectedIndex]];
    [self layoutViews];
    [self updateReport];
    for (NSView *v in [NSArray arrayWithObjects:surface, sidebar, locations, photos, loupe,
                       inspectorReveal, inspector, modeSegments, filterPillMark, status, progress, nil]) {
        [v setNeedsDisplay:YES];
    }
    for (NSView *v in [surface subviews]) [v setNeedsDisplay:YES];
    if (activityWindow) {
        [[activityWindow contentView] setNeedsDisplay:YES];
        for (NSView *v in [[activityWindow contentView] subviews]) [v setNeedsDisplay:YES];
    }
}

- (NSArray *)visibleItems { return visible; }
- (LCViewMode)viewMode { return viewMode; }
- (BOOL)canDockInspector {
    NSRect b = [surface bounds];
    return NSWidth(b)>=NSHeight(b) &&
        NSWidth(b)>=LMLayoutNavigationMin+LMLayoutDetailMin+LMLayoutInspector;
}
- (BOOL)isInspectorVisible {
    return viewMode != LCModeWebcam && [self focusedItem] &&
        ([self canDockInspector] ? inspectorVisible && !locationsPage : infoPage);
}
- (LCPhotoItem *)focusedItem {
    NSUInteger i = [selection focusIndex];
    return i<[visible count] ? [visible objectAtIndex:i] : nil;
}

- (void)publish {
    NSMutableArray *items = [NSMutableArray array];
    for (LCPhotoItem *it in [activeSource items]) {
        if (filterMode==LCFilterNewOnly && [it isImported]) continue;
        if (filterMode==LCFilterImportedOnly && ![it isImported]) continue;
        [items addObject:it];
    }
    [visible release]; visible = [items copy];
    NSString *key = [NSString stringWithFormat:@"%ld/%d/%@",(long)[activeSource kind],filterMode,[activeSource sourceId]];
    selection = [visits objectForKey:key];
    if (!selection) {
        selection = [[[LMSelection alloc] init] autorelease];
        [visits setObject:selection forKey:key];
    }
    [selection publish:[items valueForKey:@"itemId"]];
    if ([selection focusIndex]==NSNotFound && [items count]) [selection focusIndex:0];
    [photos useSelection:selection];
    locations->additions = newCopies;
    [locations->rows release];
    locations->rows = [[[folderSources arrayByAddingObjectsFromArray:gphotoSources] arrayByAddingObject:importedSource] retain];
    NSMutableArray *ids = [NSMutableArray arrayWithArray:[locations->rows valueForKey:@"sourceId"]];
    [ids addObject:@"webcam"];
    [locations publishRows:ids selected:viewMode==LCModeWebcam ? @"webcam" : [activeSource sourceId]];
    [photos selectionChanged];
}

- (void)setBanner:(NSString *)msg isError:(BOOL)err {
    [status setMessage:msg error:err];
}

- (void)text:(NSString *)s key:(NSString *)key in:(NSView *)parent rect:(NSRect)rect
        size:(CGFloat)size bold:(BOOL)bold color:(unsigned)ink {
    NSTextField *field = [labels objectForKey:key];
    if (!field) { field=label(parent); [labels setObject:field forKey:key]; }
    place(field,rect);
    [field setStringValue:s ?: @"—"]; [field setToolTip:s];
    [field setTextColor:LMRawColor(ink)]; [field setFont:LMFont(size,bold)];
}

- (LMBarButton *)button:(NSString *)name label:(NSString *)visibleLabel action:(SEL)action
                     in:(NSView *)parent rect:(NSRect)rect icon:(NSInteger)icon
               outlined:(BOOL)outlined marked:(BOOL)marked enabled:(BOOL)enabled {
    NSString *key = NSStringFromSelector(action);
    LMBarButton *b = [buttons objectForKey:key];
    if (!b) {
        b = [[[LMBarButton alloc] initWithFrame:rect] autorelease];
        [b setTarget:self]; [b setAction:action]; [parent addSubview:b];
        [buttons setObject:b forKey:key];
    }
    if ([b superview] != parent) {
        [b retain];
        [b removeFromSuperview];
        [parent addSubview:b];
        [b release];
    }
    [b setPrimary:NO];
    [b setDestructive:NO];
    [b setDrawsSelectedBackground:YES];
    [b setIcon:icon];
    [b setOutlined:outlined];
    [b configure:name label:visibleLabel ?: name selected:marked palette:LMPaletteCurrent()];
    [visibleButtons addObject:b];
    [b setEnabled:enabled]; place(b,rect);
    if (enabled && !NSIsEmptyRect(rect)) [stops addObject:b];
    return b;
}

- (void)layoutSources:(NSRect)rect {
    place(sourceScroll,rect);
    if (NSIsEmptyRect(rect)) return;
    LMPalette p = LMPaletteCurrent();
    BOOL idle = !worker && !scanning;
    CGFloat height = ([locations->rows count]+1)*LMSizeTouchTarget;
    CGFloat h = MAX(NSHeight(rect),height+340);
    [sourceScroll setHasVerticalScroller:h>NSHeight(rect)];
    CGFloat w = [sourceScroll contentSize].width;
    [sidebar setFrameSize:NSMakeSize(w,h)];
    [self text:@"Sources" key:@"sources" in:sidebar rect:NSMakeRect(16,14,w-32,24) size:LMTypeHeadingSize bold:YES color:p.ink];
    [locations setFrame:NSMakeRect(0,44,w,height)];
    [stops addObject:locations];
    [self button:@"Open Folder…" label:@"Open Folder…" action:@selector(openFolderPanel:)
              in:sidebar rect:NSMakeRect(8,height+52,w-16,32) icon:LMIconFolder outlined:YES marked:NO enabled:idle];
    [self button:@"Rescan" label:@"Rescan" action:@selector(rescanSources:)
              in:sidebar rect:NSMakeRect(8,height+92,w-16,32) icon:-1 outlined:YES marked:NO enabled:idle];
    [self text:@"Import to" key:@"to" in:sidebar rect:NSMakeRect(16,h-192,w-32,20) size:14 bold:YES color:p.ink];
    NSString *dest = [importEngine destinationDirectory];
    LMBarButton *destBtn = [self button:[dest lastPathComponent] label:[dest lastPathComponent]
        action:@selector(chooseDestinationPanel:) in:sidebar
        rect:NSMakeRect(8,h-168,w-16,32) icon:LMIconFolder outlined:YES marked:NO enabled:idle];
    [destBtn setToolTip:[NSString stringWithFormat:@"Choose destination · %@",dest]];
    BOOL byDate = [importEngine organizeByDate];
    [self button:@"Date folders" label:@"Date folders" action:@selector(toggleOrganizeByDate:)
              in:sidebar rect:NSMakeRect(8,h-128,w-16,32)
            icon:byDate ? LMIconCheck : -1 outlined:!byDate marked:byDate enabled:idle];
    BOOL skipDup = [importEngine skipDuplicates];
    [self button:@"Skip duplicates" label:@"Skip duplicates" action:@selector(toggleSkipDuplicates:)
              in:sidebar rect:NSMakeRect(8,h-88,w-16,32)
            icon:skipDup ? LMIconCheck : -1 outlined:!skipDup marked:skipDup enabled:idle];
    [self text:@"Your originals are kept." key:@"safe" in:sidebar rect:NSMakeRect(12,h-36,w-24,20) size:12 bold:NO color:p.mutedStrong];
}

- (void)layoutInspector:(NSRect)openRect visibleRect:(NSRect)visRect rtl:(BOOL)rtl {
    BOOL visiblePane = !NSIsEmptyRect(visRect) && NSWidth(visRect) > 0;
    [inspectorReveal setHidden:!visiblePane];
    [inspectorReveal setAcceptingInput:!NSIsEmptyRect(openRect) && [self isInspectorVisible]];
    if (!visiblePane) {
        place(infoScroll, NSZeroRect);
        return;
    }
    if (!NSEqualRects([inspectorReveal frame], visRect)) [inspectorReveal setFrame:visRect];
    CGFloat openW = MAX(1, NSWidth(openRect));
    [inspectorReveal setBoundsOrigin:NSMakePoint(rtl ? (openW - NSWidth(visRect)) : 0, 0)];
    NSRect localScroll = NSMakeRect(rtl ? 0 : LMStrokeRule, 0, MAX(1, openW - LMStrokeRule), NSHeight(visRect));
    place(infoScroll, localScroll);

    LMPalette p = LMPaletteCurrent();
    LCPhotoItem *it = [self focusedItem];
    // Text can bring in the scroller, which narrows the column it wraps in.
    [infoScroll setHasVerticalScroller:LCInspectorTextTop>NSHeight(visRect)];
    CGFloat w = [infoScroll contentSize].width, h = [self photoTextBottomAtWidth:w];
    if (h>NSHeight(visRect) && ![infoScroll hasVerticalScroller]) {
        [infoScroll setHasVerticalScroller:YES];
        w = [infoScroll contentSize].width;
        h = [self photoTextBottomAtWidth:w];
    }
    [inspector setFrameSize:NSMakeSize(w,MAX(h,NSHeight(visRect)))];
    [self text:[it filename] key:@"photo" in:inspector rect:NSMakeRect(16,14,w-32,26) size:18 bold:YES color:p.ink];
    [self text:[it caption] ?: [it relativeFolder] key:@"caption" in:inspector rect:NSMakeRect(16,44,w-32,40) size:14 bold:NO color:p.mutedStrong];
    NSTextFieldCell *caption = [[labels objectForKey:@"caption"] cell];
    [caption setWraps:YES];
    [caption setLineBreakMode:NSLineBreakByWordWrapping];
    [self text:[it cameraDisplayName] key:@"camera" in:inspector rect:NSMakeRect(16,90,w-32,28) size:18 bold:YES color:p.ink];
    [self text:[it lensModel] key:@"lens" in:inspector rect:NSMakeRect(16,118,w-32,24) size:14 bold:NO color:p.mutedStrong];
    NSArray *settings = [NSArray arrayWithObjects:[it aperture] ?: @"—",[it exposureTime] ?: @"—",[it isoSpeed] ?: @"—",nil];
    for (NSUInteger i=0;i<3;i++) {
        NSRect cell = LMGridCell(NSMakeRect(16,168,w-32,54),3,1,i,8);
        NSString *name = [[@"Aperture|Shutter|ISO" componentsSeparatedByString:@"|"] objectAtIndex:i];
        [self text:name key:name in:inspector rect:NSMakeRect(NSMinX(cell),NSMinY(cell),NSWidth(cell),18)
            size:LMTypeCaptionSize bold:NO color:p.mutedStrong];
        [self text:[settings objectAtIndex:i] key:[name stringByAppendingString:@"Value"] in:inspector
            rect:NSMakeRect(NSMinX(cell),NSMinY(cell)+20,NSWidth(cell),24) size:14 bold:YES color:p.ink];
    }
    NSArray *names = [@"Focal length|Captured|Dimensions|Format|Size|Folder" componentsSeparatedByString:@"|"];
    NSArray *values = [NSArray arrayWithObjects:[it focalLength] ?: @"—",LCShownDate([it captureDateDisplay]) ?: @"—",[it pixelWidth] ?
        [NSString stringWithFormat:@"%ld × %ld",(long)[it pixelWidth],(long)[it pixelHeight]] : @"—",
        [it format] ?: @"—",[it formattedFileSize],[it relativeFolder] ?: @"—",nil];
    for (NSUInteger i=0;i<[names count];i++) {
        NSString *name = [names objectAtIndex:i];
        CGFloat y = 248+i*LMSizeRow;
        [self text:name key:name in:inspector rect:NSMakeRect(16,y,94,22) size:14 bold:NO color:p.mutedStrong];
        [self text:[values objectAtIndex:i] key:[name stringByAppendingString:@"Value"] in:inspector
            rect:NSMakeRect(112,y,w-120,22) size:14 bold:YES color:p.ink];
    }
    BOOL alreadyImported = [it isImported] && ([importEngine skipDuplicates] || activeSource==importedSource);
    BOOL canImportOne = !worker && !scanning && activeSource!=importedSource && (![it isImported] || ![importEngine skipDuplicates]);
    [self button:alreadyImported ? @"Imported" : @"Import This Photo"
           label:alreadyImported ? @"Imported" : @"Import This Photo"
          action:@selector(importFocusedPhoto:)
              in:inspector rect:NSMakeRect(16,524,w-32,32)
            icon:alreadyImported ? LMIconCheck : LMIconDown
        outlined:YES marked:alreadyImported enabled:canImportOne];
    [self readButton:@selector(extractText:) in:inspector rect:NSMakeRect(16,564,w-32,LMSizeControl)
        title:@"Extract Text & Codes"];
    [self button:@"Ask Assistant…" label:@"Ask Assistant…" action:@selector(askAssistant:) in:inspector
        rect:NSMakeRect(16,604,w-32,LMSizeControl) icon:-1 outlined:YES marked:NO enabled:[self canReadText]];
    [self layoutPhotoTextAtWidth:w palette:p];
}

- (void)sidebarShowPage:(LMPane)pane { locationsPage = pane == LMNavigation; }

- (void)layoutViews {
    if (!selection || layingOut) return;
    layingOut = YES;
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LCRTL(surface);
    id previous = [window firstResponder];
    [stops removeAllObjects];
    NSMutableSet *unused = [NSMutableSet setWithArray:[buttons allValues]];
    [visibleButtons removeAllObjects];
    [surface setNeedsDisplay:YES]; [sidebar setNeedsDisplay:YES]; [inspector setNeedsDisplay:YES];

    CGFloat width = NSWidth([surface bounds]), height = NSHeight([surface bounds]);
    BOOL video = viewMode==LCModeWebcam, zoom = viewMode==LCModeLoupe;
    BOOL dock = [self canDockInspector];
    if (dock) infoPage=NO;
    BOOL hasFocusItem = [self focusedItem] != nil;
    BOOL wantInfo = !video && hasFocusItem && (dock ? inspectorVisible : infoPage);

    NSRect area = NSMakeRect(0,LMSizeHeader,width,height-LMSizeHeader-LMSizeHeader);
    NSRect navRect = NSZeroRect, detailRect = NSZeroRect;
    NSRect openInspRect = NSZeroRect;
    NSRect visInspRect = NSZeroRect;

    if (wantInfo && !dock) {
        LMSidebarSuspend(surface);
        openInspRect = visInspRect = area;
    } else {
        // Reserve only the visible part of Info. Sources can still take the
        // whole page, and the photo keeps its minimum throughout the reveal.
        double exposure = [inspectorTransition isRunning] ? inspectorProgress : (inspectorVisible ? 1.0 : 0.0);
        CGFloat visW = dock && !video && hasFocusItem ? round(LMLayoutInspector * MIN(1, MAX(0, exposure))) : 0;
        LMColumnOptions options = {.hasNavigation=YES, .rtl=rtl, .detailMin=LMLayoutDetailMin+visW,
            .page=locationsPage ? LMNavigation : LMDetail};
        LMLayout panes = LMSidebarColumns(surface,self,@selector(layoutViews),area,options);
        navRect = panes.navigation;
        detailRect = panes.detail;
        locationsPage = NSIsEmptyRect(detailRect);
        if (!locationsPage && visW > 0) {
            openInspRect = NSMakeRect(rtl ? 0 : width-LMLayoutInspector, NSMinY(area), LMLayoutInspector, NSHeight(area));
            NSDivideRect(detailRect, &visInspRect, &detailRect, visW, rtl ? NSMinXEdge : NSMaxXEdge);
        }
        if (video && locationsPage && ([webcam isActive] || lastWebcamFrame)) [self leaveWebcam];
    }
    BOOL compact = NSIsEmptyRect(navRect) || NSIsEmptyRect(detailRect);

    LCPanel *surfPanel = (LCPanel *)surface;
    surfPanel->navRect = navRect;
    surfPanel->detailRect = detailRect;
    surfPanel->inspectorRect = visInspRect;
    surfPanel->showSubbarRule = (NSWidth(detailRect) > 0 && !video);

    // 48-unit LumenHeader reservation: LMHeaderLeadingInset() (48) + title lead on left,
    // and LMHeaderControlsInset() + LMSizeDragMin (164) on right.
    BOOL hasHeader = (LMHeaderClass() != Nil);
    CGFloat hLead = hasHeader ? (LMHeaderLeadingInset() + 84) : LMSpace3;
    CGFloat paneEnd = LMSidebarHeaderButtons(surface,@"Camera",@"Sources",nil);
    hLead = MAX(hLead,paneEnd);
    CGFloat hTrail = hasHeader ? (LMHeaderControlsInset() + LMSizeDragMin) : LMSpace3;
    CGFloat hAvail = width - hLead - hTrail;
    BOOL show = NSWidth(detailRect) > 0;
    BOOL headerModes = show && (hAvail >= 384);

    NSInteger targetSeg = video ? 2 : (zoom ? 1 : 0);
    if ([modeSegments selectedIndex] != targetSeg) [modeSegments setSelectedIndex:targetSeg];
    [modeSegments setHidden:!headerModes];
    if (headerModes) {
        CGFloat infoW = 78, segW = 294, gap = LMSpace2;
        NSRect infoRect = LMLogicalRect([surface bounds], NSMakeRect(width - hTrail - infoW, 8, infoW, LMSizeControl), rtl);
        NSRect segRect = LMLogicalRect([surface bounds], NSMakeRect(width - hTrail - infoW - gap - segW, 8, segW, LMSizeControl), rtl);
        [modeSegments setFrame:segRect];
        [self button:@"Info" label:@"Info" action:@selector(info:) in:surface
                rect:infoRect icon:LMIconSidebarTrailing outlined:!wantInfo marked:wantInfo enabled:hasFocusItem && !video];
    }

    [self layoutSources:navRect];
    NSRect body = detailRect;
    CGFloat x=NSMinX(body), w=NSWidth(body), y=NSMinY(body), h=NSHeight(body);
    BOOL narrow = w<500;
    [heading setHidden:YES]; [countLabel setHidden:YES]; [webcamLabel setHidden:YES]; [still setHidden:YES];
    [loupe setHidden:!show || !zoom];
    [photoScroll setHidden:!show || video || ![visible count]];
    [filterPillMark setHidden:YES];

    if (!show) {
        if (infoPage) [self button:@"Done" label:@"Done" action:@selector(toggleInspector:)
                                in:surface rect:NSMakeRect(8,height-40,88,32) icon:LMIconCheck outlined:YES marked:NO enabled:YES];
        else [self button:@"Back" label:@"Back" action:@selector(back:)
                       in:surface rect:NSMakeRect(8,height-40,88,32) icon:LMIconBack outlined:YES marked:NO enabled:YES];
    } else {
        if (compact) [self button:@"Sources" label:@"Sources" action:@selector(showSources:)
                               in:surface rect:NSMakeRect(x+4,y+8,92,32) icon:LMIconBack outlined:YES marked:NO enabled:YES];
        CGFloat lead = compact ? 100 : 16;
        if (video) {
            if (!narrow) {
                place(heading,NSMakeRect(x+lead,y+12,w-lead-24,26));
                [heading setStringValue:@"Webcam"];
                [heading setFont:LMFont(LMTypeHeadingSize,YES)]; [heading setTextColor:LMRawColor(p.ink)];
            }
            BOOL on = [webcam isActive];
            place(webcamLabel,NSMakeRect(x+8,y+h/2-54,w-16,32));
            [webcamLabel setAlignment:NSCenterTextAlignment]; [webcamLabel setTextColor:LMRawColor(p.ink)];
            [webcamLabel setFont:LMFont(LMTypeHeadingSize,YES)];
            [webcamLabel setStringValue:on ? [webcam deviceName] ?: @"Webcam on" : @"Webcam off"];
            if (lastWebcamFrame) {
                place(still,NSMakeRect(x+16,y+48,w-32,h-168));
                [still setImage:lastWebcamFrame]; [webcamLabel setHidden:YES];
            }
            CGFloat sy = lastWebcamFrame ? y+h-92 : y+h/2;
            LMBarButton *camBtn = [self button:on ? @"Take Photo" : @"Enable Webcam"
                                         label:on ? @"Take Photo" : @"Enable Webcam"
                                        action:@selector(webcamAction:) in:surface
                                          rect:NSMakeRect(x+w/2-(on ? 148 : 92),sy,184,36)
                                          icon:on ? LMIconImage : LMIconVideo
                                      outlined:NO marked:NO enabled:!worker && !scanning];
            [camBtn setPrimary:YES];
            if (on) [self button:@"Stop" label:@"Stop" action:@selector(deactivateWebcam:) in:surface
                            rect:NSMakeRect(x+w/2+44,sy,104,36) icon:LMIconClose outlined:YES marked:NO enabled:YES];
            [self text:on ? @"Leaving this view stops the webcam." : @"The webcam stays off until you enable it."
                key:@"privacy" in:surface rect:NSMakeRect(x+w/2-142,sy+48,284,24) size:14 bold:NO color:p.mutedStrong];
        } else {
            CGFloat right = x+w-8;
            if (!headerModes) {
                [self button:@"Info" label:@"Info" action:@selector(info:) in:surface
                        rect:NSMakeRect(right-60,y+8,60,32) icon:-1 outlined:!wantInfo marked:wantInfo enabled:hasFocusItem];
                [self button:zoom ? @"Grid" : @"Photo" label:zoom ? @"Grid" : @"Photo" action:@selector(switchView:) in:surface
                        rect:NSMakeRect(right-132,y+8,66,32) icon:-1 outlined:YES marked:NO enabled:hasFocusItem];
                right -= 138;
            }
            if (!zoom) {
                BOOL inlineFilters = (right - (x + lead)) >= 420;
                if (inlineFilters) {
                    CGFloat selW = 92;
                    NSRect selRect = NSMakeRect(right - selW, y + 8, selW, 32);
                    [self button:@"Filter and selection" label:@"Select" action:@selector(filters:)
                              in:surface rect:selRect icon:LMIconChevronDown outlined:YES marked:NO enabled:YES];
                    CGFloat pillW = 222;
                    CGFloat pillX = NSMinX(selRect) - LMSpace2 - pillW;
                    NSRect pillStrip = NSMakeRect(pillX, y + 6, pillW, 36);
                    [filterPillMark setHidden:NO];
                    [filterPillMark setFrame:pillStrip];
                    CGFloat wAll = 62, wNew = 68, wImp = pillW - wAll - wNew;
                    NSRect fRects[3] = {
                        NSMakeRect(pillX, y + 8, wAll, 32),
                        NSMakeRect(pillX + wAll, y + 8, wNew, 32),
                        NSMakeRect(pillX + wAll + wNew, y + 8, wImp, 32)
                    };
                    SEL fActions[3] = { @selector(filterAllPhotos:), @selector(filterNewPhotos:), @selector(filterImportedPhotos:) };
                    NSString *fTitles[3] = { @"All", @"New", @"Imported" };
                    for (int fi = 0; fi < 3; fi++) {
                        LMBarButton *fb = [self button:fTitles[fi] label:fTitles[fi] action:fActions[fi]
                                                    in:surface rect:fRects[fi] icon:-1 outlined:NO
                                                marked:(NSInteger)filterMode == fi enabled:YES];
                        [fb setDrawsSelectedBackground:NO];
                    }
                    NSRect chosen = fRects[filterMode];
                    NSRect localTarget = NSMakeRect(NSMinX(chosen) - pillX, 0, NSWidth(chosen), NSHeight(pillStrip));
                    BOOL snapPill = fabs(NSWidth(pillStrip) - lastFilterWidth) > 0.5 || resizingWindow || LMReducedMotion();
                    lastFilterWidth = NSWidth(pillStrip);
                    [filterPillMark selectRect:localTarget palette:p animated:!snapPill];
                    if (!narrow && pillX - (x + lead) >= 88) {
                        place(heading, NSMakeRect(x + lead, y + 12, pillX - LMSpace3 - (x + lead), 26));
                        [heading setStringValue:[activeSource name] ?: @"Photos"];
                        [heading setFont:LMFont(LMTypeHeadingSize,YES)]; [heading setTextColor:LMRawColor(p.ink)];
                    }
                } else {
                    NSString *filter = filterMode==LCFilterAll ? @"All" : filterMode==LCFilterNewOnly ? @"New" : @"Imported";
                    CGFloat fw = MIN(104, MAX(68, right - (x + lead)));
                    [self button:[NSString stringWithFormat:@"Show %@ photos", filter] label:filter
                          action:@selector(filters:) in:surface
                            rect:NSMakeRect(MAX(x+lead, right-fw), y+8, fw, 32)
                            icon:LMIconChevronDown outlined:!filterMode marked:filterMode!=LCFilterAll enabled:YES];
                    if (!narrow && (right - fw - LMSpace2 - (x + lead)) >= 88) {
                        place(heading, NSMakeRect(x+lead, y+12, right - fw - LMSpace2 - (x+lead), 26));
                        [heading setStringValue:[activeSource name] ?: @"Photos"];
                        [heading setFont:LMFont(LMTypeHeadingSize,YES)]; [heading setTextColor:LMRawColor(p.ink)];
                    }
                }
            } else {
                CGFloat extra = (!headerModes && w<lead+360) ? LMSizeHeader : 0;
                CGFloat cy = y+8+extra;
                [self button:@"Zoom Out" label:@"−" action:@selector(zoomOut:) in:surface
                        rect:NSMakeRect(x+lead,cy,32,32) icon:-1 outlined:YES marked:NO enabled:YES];
                [self button:@"Zoom In" label:@"+" action:@selector(zoomIn:) in:surface
                        rect:NSMakeRect(x+lead+116,cy,32,32) icon:-1 outlined:YES marked:NO enabled:YES];
                [self button:@"Fit" label:@"Fit" action:@selector(fit:) in:surface
                        rect:NSMakeRect(x+lead+156,cy,56,32) icon:-1 outlined:YES marked:NO enabled:YES];
                if (right-80-(x+lead+220) >= 128)
                    [self readButton:@selector(extractTextFromLoupe:) in:surface
                        rect:NSMakeRect(x+lead+220,cy,128,LMSizeControl) title:@"Extract Text"];
                if (right - (x + lead + 220) >= 76) {
                    NSUInteger fIdx = [selection focusIndex];
                    [self button:@"Previous Photo" label:@"" action:@selector(previousPhoto:) in:surface
                            rect:NSMakeRect(right - 72, cy, 32, 32) icon:LMIconBack outlined:YES marked:NO
                         enabled:fIdx > 0 && fIdx != NSNotFound];
                    [self button:@"Next Photo" label:@"" action:@selector(nextPhoto:) in:surface
                            rect:NSMakeRect(right - 32, cy, 32, 32) icon:LMIconForward outlined:YES marked:NO
                         enabled:fIdx + 1 < [visible count]];
                }
                y+=extra; h-=extra;
                place(loupe,NSMakeRect(x+12,y+48,w-24,h-160));
                [loupe displayItem:[self focusedItem]];
                NSString *percent = LMZoomLabel([loupe scale]);
                [[self button:@"Actual size" label:percent action:@selector(actual:) in:surface
                         rect:NSMakeRect(x+lead+40,cy,68,32) icon:-1 outlined:YES marked:NO enabled:YES] setToolTip:@"Actual size"];
            }
            if (![visible count]) {
                place(countLabel,NSMakeRect(x+16,y+h/2-32,w-32,28));
                [countLabel setAlignment:NSCenterTextAlignment];
                [countLabel setFont:LMFont(LMTypeBodySize, NO)];
                [countLabel setTextColor:LMRawColor(p.mutedStrong)];
                if (scanning) {
                    NSString *scanTarget = scanningLabel ?: [activeSource name] ?: @"source";
                    [countLabel setStringValue:[NSString stringWithFormat:@"Scanning %@…", scanTarget]];
                } else {
                    [countLabel setStringValue:filterMode ? @"No matching photos" : @"No photos here"];
                    [self button:filterMode ? @"Show All" : @"Open Folder…"
                           label:filterMode ? @"Show All" : @"Open Folder…"
                          action:@selector(emptyAction:) in:surface
                            rect:NSMakeRect(x+w/2-92,y+h/2,184,32)
                            icon:filterMode ? -1 : LMIconFolder outlined:YES marked:NO enabled:!worker && !scanning];
                }
            } else {
                place(photoScroll,zoom ? NSMakeRect(x,y+h-104,w,104) : NSMakeRect(x,y+48,w,h-48));
                [photoScroll setHasVerticalScroller:NO];
                [photos layoutInViewport:[photoScroll contentSize] filmstrip:zoom minWidth:zoom ? 108 : 200 captionHeight:44];
                if (!zoom && NSHeight([photos frame])>NSHeight([photoScroll bounds])) {
                    [photoScroll setHasVerticalScroller:YES];
                    [photos layoutInViewport:[photoScroll contentSize] filmstrip:NO minWidth:200 captionHeight:44];
                }
                [stops addObject:photos];
            }
        }
    }
    if (headerModes) [stops addObject:[modeSegments selectedButton]];
    [[labels objectForKey:@"privacy"] setHidden:!video || !show];
    if (!zoom) [loupe displayItem:nil];
    [self layoutInspector:openInspRect visibleRect:visInspRect rtl:rtl];

    NSUInteger count = [[selection indexes] count];
    CGFloat end = width-8;
    BOOL busy = (worker != nil || scanning);
    if (show && !video && activeSource!=importedSource && !busy) {
        NSString *title = count ? [NSString stringWithFormat:@"Import %lu",(unsigned long)count] : @"Import";
        LMBarButton *impBtn = [self button:title label:title action:@selector(importSelected:)
                                        in:surface rect:NSMakeRect(end-128,height-40,128,32)
                                      icon:LMIconDown outlined:count==0 marked:NO enabled:count>0];
        if (count > 0) [impBtn setPrimary:YES];
        end-=136;
    }
    if ((busy || result) && (show || width>=500)) {
        BOOL canStopJob = worker ? ![worker isCancelled] : (scanning ? ![scanWorker isCancelled] : YES);
        [self button:busy ? @"Cancel" : @"Activity" label:busy ? @"Cancel" : @"Activity"
              action:@selector(jobAction:) in:surface
                rect:NSMakeRect(end-100,height-40,100,32)
                icon:busy ? LMIconClose : -1 outlined:YES marked:NO enabled:canStopJob];
        end-=108;
    }
    CGFloat start = show ? 16 : 104;
    if (show && !video && !busy && end>500) {
        unsigned long long bytes = 0;
        for (LCPhotoItem *it in [visible objectsAtIndexes:[selection indexes]]) bytes += [it fileSize];
        NSString *scope = [NSString stringWithFormat:@"%lu photos   ·   %lu selected   ·   %@ MB",
            (unsigned long)[visible count],(unsigned long)count,LMFormatNumber(bytes/1048576.,1)];
        [self text:scope key:@"scope" in:surface rect:NSMakeRect(16,height-34,286,24) size:14 bold:YES color:p.ink];
        start=312;
    } else [[labels objectForKey:@"scope"] setHidden:YES];
    place(status,NSMakeRect(start,height-(busy ? 44 : 34),MAX(0,end-start),22));
    [status setNeedsDisplay:YES];
    if (busy) [progress setFrame:NSMakeRect(start,height-21,MAX(0,end-start),LMSizeProgressHeight)];
    [unused minusSet:visibleButtons];
    for (NSView *v in unused) [v setHidden:YES];
    if ([stops containsObject:previous] && previous!=[window firstResponder]) [window makeFirstResponder:previous];
    if ([previous isKindOfClass:[NSView class]] && [previous isHiddenOrHasHiddenAncestor] && [stops count]) {
        id target = locationsPage ? (id)locations : photos;
        [window makeFirstResponder:[stops containsObject:target] ? target : [stops lastObject]];
    }
    layingOut = NO;
}

- (void)loadInitialSources {
    NSUserDefaults *defs = [NSUserDefaults standardUserDefaults];
    NSString *path = [defs stringForKey:@"SourcePath"] ?: [[[NSProcessInfo processInfo] environment] objectForKey:@"LUMEN_CAMERA_SOURCE"];
    if ([path length]) [self addFolderSourcePath:path select:YES];
    [self rescanGPhotoOnly];
    [importedSource reloadItems]; newCopies=0;
    if (!activeSource) [self selectSource:[gphotoSources firstObject] ?: importedSource];
    if (cameraProblem) [self setBanner:cameraProblem isError:YES];
    NSString *mode = [defs stringForKey:@"StartMode"];
    if ([mode isEqual:@"webcam"]) viewMode=LCModeWebcam;
    if ([mode isEqual:@"loupe"] && [visible count]) viewMode=LCModeLoupe;
    [loupeTransition setExpanded:(viewMode == LCModeLoupe) animated:NO];
    [self publish];
}
- (void)leaveWebcam {
    [webcam deactivate];
    [lastWebcamFrame release]; lastWebcamFrame=nil;
    [still setImage:nil];
}
- (BOOL)canChangeSource { return worker==nil && !scanning; }
- (void)selectSource:(LCPhotoSource *)source {
    if (worker || scanning || !source) return;
    [forwardPhotoId release]; forwardPhotoId=nil;
    [self leaveWebcam];
    if (source!=activeSource) filterMode=LCFilterAll;
    [source retain]; [activeSource release]; activeSource=source;
    viewMode=LCModeGrid;
    [loupeTransition setExpanded:NO animated:NO];
    [loupe setEntranceProgress:1.0];
    if (source==importedSource) for (LCPhotoItem *it in [source items]) [it setImported:YES];
    BOOL missing = [source kind]==LCSourceKindFolder && ![[NSFileManager defaultManager] fileExistsAtPath:[source rootPath]];
    [self setBanner:missing ? @"The camera or card is gone. Reconnect it, then choose Rescan." : @"" isError:missing];
    [self publish];
}
- (void)selectImportedLibrary:(id)sender {
    if (worker || scanning) return;
    [importedSource reloadItems]; newCopies=0; [self selectSource:importedSource];
}
- (void)selectWebcamView:(id)sender {
    if (worker || scanning) return;
    [forwardPhotoId release]; forwardPhotoId=nil;
    viewMode=LCModeWebcam; infoPage=NO;
    [loupeTransition setExpanded:NO animated:NO];
    [self setBanner:@"" isError:NO]; [self publish];
    if (sender!=locations) [self enterSource:nil];
}
- (void)modeSegmentChanged:(LMSegments *)sender {
    NSInteger idx = [sender selectedIndex];
    if (idx == 0) {
        [self setViewMode:LCModeGrid];
    } else if (idx == 1) {
        if ([self focusedItem]) {
            [self setViewMode:LCModeLoupe];
        } else {
            [modeSegments setSelectedIndex:(viewMode == LCModeWebcam ? 2 : 0)];
            [self setBanner:@"Select a photo to see it large" isError:NO];
        }
    } else if (idx == 2) {
        [self selectWebcamView:sender];
    }
}
- (void)enterSource:(id)sender {
    locationsPage=infoPage=NO;
    [self layoutViews];
    NSView *target = viewMode==LCModeWebcam ? [buttons objectForKey:@"webcamAction:"] :
        [visible count] ? (NSView *)photos : (scanning ? nil : [buttons objectForKey:@"emptyAction:"]);
    if (target) [window makeFirstResponder:target];
    [photos revealFocus];
}
- (void)showSources:(id)sender {
    locationsPage=YES; infoPage=NO;
    [self layoutViews]; [window makeFirstResponder:locations];
}
- (void)back:(id)sender { [self enterSource:nil]; }
- (void)rescanSources:(id)sender {
    if (worker || scanning) return;
    [importEngine refreshImportedIndex];
    for (LCPhotoSource *s in folderSources) {
        [s reloadItems]; [importEngine annotateItemsWithImportStatus:[s items]];
    }
    [self rescanGPhotoOnly];
    [importedSource reloadItems]; newCopies=0;
    if ([activeSource kind]==LCSourceKindGPhoto) {
        for (LCPhotoSource *s in gphotoSources)
            if ([[s sourceId] isEqual:[activeSource sourceId]]) { [self selectSource:s]; return; }
        [self selectSource:importedSource];
        [self setBanner:@"The camera is gone. Reconnect it, then choose Rescan." isError:YES];
    } else [self selectSource:activeSource];
    if (cameraProblem) [self setBanner:cameraProblem isError:YES];
}
- (void)rescanGPhotoOnly {
    [gphotoSources removeAllObjects];
    NSString *st = nil;
    NSArray *cams = [LCDigitalCamera autodetectCamerasStatus:&st];
    [cameraProblem release];
    cameraProblem = [[LCDigitalCamera problem] copy];
    for (LCDigitalCamera *cam in cams) {
        LCPhotoSource *s = [[[LCPhotoSource alloc] initGPhotoSourceWithCamera:cam] autorelease];
        [s reloadItems];
        [importEngine annotateItemsWithImportStatus:[s items]];
        [gphotoSources addObject:s];
    }
}

// Nothing may be written to an opened card or folder. A folder that holds the
// import destination, such as ~/Pictures, cannot be one of those. The engine
// still refuses to import a folder's own photos back into it.
- (void)protectSources {
    NSString *destination = [[importEngine destinationDirectory] stringByResolvingSymlinksInPath];
    NSMutableArray *roots = [NSMutableArray array];
    for (NSString *root in [folderSources valueForKey:@"rootPath"])
        if (![destination hasPrefix:[[root stringByResolvingSymlinksInPath] stringByAppendingString:@"/"]]) [roots addObject:root];
    [importEngine setReadOnlyRoots:roots];
}
// Returns the listed folder or adds it. The caller loads its photos.
- (LCPhotoSource *)folderSourceForPath:(NSString *)path {
    NSString *std = [path stringByStandardizingPath];
    for (LCPhotoSource *existing in folderSources)
        if ([[existing rootPath] isEqualToString:std]) return existing;
    NSString *label = [[std lastPathComponent] isEqualToString:@"lumen-camera-card"]
        ? @"EOS_DIGITAL (SD)" : [std lastPathComponent];
    LCPhotoSource *src = [[[LCPhotoSource alloc] initFolderSourceNamed:label
                                                                  path:std
                                                                  kind:LCSourceKindFolder] autorelease];
    [folderSources addObject:src];
    [self protectSources];
    return src;
}
- (void)addFolderSourcePath:(NSString *)path select:(BOOL)selectNow {
    LCPhotoSource *src = [self folderSourceForPath:path];
    [src reloadItems];
    [importEngine annotateItemsWithImportStatus:[src items]];
    if (selectNow || !activeSource) {
        [self selectSource:src];
    }
}

- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    if (worker || scanning) return NO;
    filterMode = LCFilterAll;
    BOOL isDir = NO;
    if ([[NSFileManager defaultManager] fileExistsAtPath:filename isDirectory:&isDir]) {
        NSString *dir = isDir ? filename : [filename stringByDeletingLastPathComponent];
        [self addFolderSourcePath:dir select:YES];
        if (!isDir) {
            for (LCPhotoItem *it in [activeSource items]) {
                if ([[it sourcePath] isEqualToString:[filename stringByStandardizingPath]]) {
                    [selection focusIndex:[visible indexOfObject:it]];
                    [self setViewMode:LCModeLoupe];
                    break;
                }
            }
        }
        return YES;
    }
    return NO;
}

- (void)openFolderPanel:(id)sender {
    if (worker || scanning) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:NO];
    [panel setCanChooseDirectories:YES];
    [panel setTitle:@"Open a Memory Card or Folder of Photos"];
    if ([panel runModal] == NSOKButton) {
        [self beginAsyncScanForSource:[self folderSourceForPath:[panel filename]]];
    }
}

- (void)chooseDestinationPanel:(id)sender {
    if (worker || scanning) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:NO];
    [panel setCanChooseDirectories:YES];
    [panel setTitle:@"Choose Where to Import Photos"];
    if ([panel runModal] == NSOKButton) {
        NSString *dest = [panel filename];
        if (![importEngine canWriteTo:dest]) { [self setBanner:@"Choose a folder that is not on the camera or card." isError:YES]; return; }
        BOOL library = activeSource==importedSource;
        [importEngine setDestinationDirectory:dest];
        [self protectSources];
        [importedSource release];
        importedSource = [[LCPhotoSource alloc] initFolderSourceNamed:@"Imported Photos"
                                                                 path:dest
                                                                 kind:LCSourceKindImported];
        [importedSource reloadItems]; newCopies=0;
        for (LCPhotoSource *s in folderSources) [importEngine annotateItemsWithImportStatus:[s items]];
        for (LCPhotoSource *s in gphotoSources) [importEngine annotateItemsWithImportStatus:[s items]];
        if (library) [self selectSource:importedSource];
        [self updateReport];
        [self setBanner:[NSString stringWithFormat:@"Photos are now imported to %@", [dest lastPathComponent]]
                isError:NO];
        [self publish];
    }
}

- (id)lumenNavigationIdentity {
    return [[self focusedItem] itemId];
}
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    LCPhotoItem *photo = [self focusedItem];
    if ([NSApp keyWindow] != window || locationsPage || infoPage || !photo) return nil;
    if (direction < 0 && viewMode == LCModeLoupe) return @"Gallery";
    if (direction > 0 && viewMode == LCModeGrid && [forwardPhotoId isEqual:[photo itemId]])
        return @"Photo";
    return nil;
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    [self setViewMode:direction < 0 ? LCModeGrid : LCModeLoupe];
}
- (BOOL)lumenAllowsNavigationSwipeAt:(NSPoint)point {
    return [loupe isHidden] ||
        !NSPointInRect([loupe convertPoint:point fromView:nil], [loupe bounds]) ||
        ![loupe lumenCanScrollMomentumAtPoint:point];
}

- (void)setViewMode:(LCViewMode)mode {
    if (mode==LCModeLoupe && ![self focusedItem]) return;
    if (viewMode==LCModeWebcam) { [self leaveWebcam]; [self setBanner:@"" isError:NO]; }
    [forwardPhotoId release];
    forwardPhotoId = mode == LCModeGrid && viewMode == LCModeLoupe
        ? [[[self focusedItem] itemId] copy] : nil;
    BOOL modeChanged = (viewMode != mode);
    viewMode=mode;
    [photos resetTileStates];
    [self publish];
    [self enterSource:nil];
    BOOL animate = modeChanged && [window isVisible] && !LMReducedMotion();
    [loupeTransition setExpanded:(mode == LCModeLoupe) animated:animate];
    if (!animate) [loupe setEntranceProgress:1.0];
}
- (void)switchView:(id)sender { [self setViewMode:viewMode==LCModeGrid ? LCModeLoupe : LCModeGrid]; }
- (void)toggleInspector:(id)sender {
    if (![self focusedItem] || viewMode==LCModeWebcam) return;
    if ([self canDockInspector]) {
        inspectorVisible = !inspectorVisible;
        if (!inspectorVisible) {
            id resp = [window firstResponder];
            if ([resp isKindOfClass:[NSView class]] && [(NSView *)resp isDescendantOf:inspectorReveal]) {
                [window makeFirstResponder:[visible count] ? (NSView *)photos : nil];
            }
        }
        BOOL animate = [window isVisible] && !LMReducedMotion();
        [inspectorTransition setExpanded:inspectorVisible animated:animate];
        [self layoutViews];
        [photos revealFocus];
        if (!inspectorVisible) [self enterSource:nil];
    } else {
        infoPage = !infoPage;
        [self layoutViews];
        [photos revealFocus];
        if (infoPage) {
            NSView *done = [buttons objectForKey:@"toggleInspector:"];
            [window makeFirstResponder:done];
            [inspector scrollPoint:NSZeroPoint];
        } else {
            [self enterSource:nil];
        }
    }
}
- (void)info:(id)sender { [self toggleInspector:sender]; }
- (void)emptyAction:(id)sender {
    if (!filterMode) [self openFolderPanel:sender];
    else { filterMode=LCFilterAll; [self publish]; [self enterSource:nil]; }
}
- (void)applyFilterMode:(LCFilterMode)next {
    if (filterMode == next) return;
    filterMode = next;
    [self publish];
    [self enterSource:nil];
}
- (void)filterAllPhotos:(id)sender { [self applyFilterMode:LCFilterAll]; }
- (void)filterNewPhotos:(id)sender { [self applyFilterMode:LCFilterNewOnly]; }
- (void)filterImportedPhotos:(id)sender { [self applyFilterMode:LCFilterImportedOnly]; }
- (void)filter:(id)sender { [self applyFilterMode:(LCFilterMode)[sender tag]]; }
- (void)filters:(id)sender {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Show"] autorelease];
    NSInteger i=0;
    for (NSString *s in [@"All Photos|New|Imported" componentsSeparatedByString:@"|"]) {
        NSMenuItem *entry = [menu addItemWithTitle:s action:@selector(filter:) keyEquivalent:@""];
        [entry setTarget:self]; [entry setTag:i]; [entry setState:i++==filterMode];
    }
    [menu addItem:[NSMenuItem separatorItem]];
    [[menu addItemWithTitle:@"Select All" action:@selector(selectAllVisible:) keyEquivalent:@""] setTarget:self];
    [[menu addItemWithTitle:@"Select New" action:@selector(selectNewOnly:) keyEquivalent:@""] setTarget:self];
    [[menu addItemWithTitle:@"Clear Selection" action:@selector(clearSelection:) keyEquivalent:@""] setTarget:self];
    [sender showMenu:menu];
}
- (void)selectAllVisible:(id)sender {
    [photos lumenAccessibilitySetSelection:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0,[visible count])]];
}
- (void)selectNewOnly:(id)sender {
    NSMutableIndexSet *set = [NSMutableIndexSet indexSet];
    for (NSUInteger i=0;i<[visible count];i++) if (![[visible objectAtIndex:i] isImported]) [set addIndex:i];
    [photos lumenAccessibilitySetSelection:set];
}
- (void)clearSelection:(id)sender { [photos lumenAccessibilitySetSelection:[NSIndexSet indexSet]]; }
- (void)previousPhoto:(id)sender {
    if (viewMode!=LCModeWebcam && [selection focusIndex] > 0 && [selection focusIndex] != NSNotFound)
        [photos lumenAccessibilityFocusAtIndex:[selection focusIndex]-1];
}
- (void)nextPhoto:(id)sender {
    if (viewMode!=LCModeWebcam && [selection focusIndex] + 1 < [visible count])
        [photos lumenAccessibilityFocusAtIndex:[selection focusIndex]+1];
}
- (void)zoomBy:(CGFloat)steps {
    if (viewMode==LCModeLoupe) [loupe zoom:steps at:NSMakePoint(NSMidX([loupe bounds]),NSMidY([loupe bounds]))];
}
- (void)zoomIn:(id)sender { [self zoomBy:1]; }
- (void)zoomOut:(id)sender { [self zoomBy:-1]; }
- (void)fit:(id)sender { [self zoomBy:0]; }
- (void)actual:(id)sender { [self zoomBy:NAN]; }
- (void)toggleOrganizeByDate:(id)sender {
    if (!worker && !scanning) [importEngine setOrganizeByDate:![importEngine organizeByDate]];
    [self layoutViews]; [self updateReport];
}
- (void)toggleSkipDuplicates:(id)sender {
    if (!worker && !scanning) [importEngine setSkipDuplicates:![importEngine skipDuplicates]];
    [self layoutViews]; [self updateReport];
}
- (void)webcamAction:(id)sender {
    if (viewMode!=LCModeWebcam || worker || scanning) return;
    if ([webcam isActive]) { [self captureWebcamStill:sender]; return; }
    NSString *err=nil;
    BOOL ok = [webcam activateWithUserConsentError:&err];
    [self setBanner:ok ? [webcam statusMessage] : err isError:!ok];
    [self layoutViews];
}
- (void)deactivateWebcam:(id)sender {
    [self leaveWebcam]; [self setBanner:@"Webcam off" isError:NO]; [self layoutViews];
}
- (void)captureWebcamStill:(id)sender {
    NSString *destDir = [importEngine destinationDirectory];
    if (![importEngine canWriteTo:destDir]) { [self setBanner:@"Choose a folder that is not on the camera or card." isError:YES]; return; }
    [[NSFileManager defaultManager] createDirectoryAtPath:destDir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    NSString *fname = [NSString stringWithFormat:@"WEBCAM_%@.jpg", [[NSUUID UUID] UUIDString]];
    NSString *outPath = [destDir stringByAppendingPathComponent:fname];
    NSString *err = nil;
    NSImage *img = [webcam captureFrameImageAndSaveJPEGTo:outPath error:&err];
    if (img) {
        [img retain];
        [lastWebcamFrame release];
        lastWebcamFrame = img;
        [importedSource reloadItems]; newCopies=0;
        [self publish];
        [self setBanner:[NSString stringWithFormat:@"Saved capture %@", fname] isError:NO];
    } else {
        [self setBanner:err ?: @"The photo wasn’t saved. Press Take Photo to try again." isError:YES];
    }
    [self layoutViews];
}

#import "LCImport.inc"
#import "LCText.inc"
#import "LCBridge.inc"

- (BOOL)handleKey:(NSEvent *)event {
    if ([event type]!=NSKeyDown || [window attachedSheet]) return NO;
    NSString *key = [[event charactersIgnoringModifiers] lowercaseString];
    if (![key length]) return NO;
    unichar c = [key characterAtIndex:0];
    BOOL ctrl = ([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask))!=0;
    BOOL shift = ([event modifierFlags] & NSShiftKeyMask) || c==NSBackTabCharacter;
    if (c==27) {
        if (locationsPage || infoPage) [self enterSource:nil];
        else if (viewMode!=LCModeGrid) [self setViewMode:LCModeGrid];
        else if (worker) [activity stop:self];
        else if (scanning) [self cancelScan:self];
        else [self clearSelection:nil];
        return YES;
    }
    if (c==NSF6FunctionKey || c=='\t' || c==NSBackTabCharacter) {
        NSMutableArray *order = [NSMutableArray array];
        if (c==NSF6FunctionKey) {
            if ([stops containsObject:locations]) [order addObject:locations];
            for (NSString *k in [@"filterAllPhotos:|filters:|zoomOut:|webcamAction:" componentsSeparatedByString:@"|"]) {
                id b = [buttons objectForKey:k];
                if (b && [stops containsObject:b]) { [order addObject:b]; break; }
            }
            if ([stops containsObject:photos]) [order addObject:photos];
            if (![modeSegments isHidden] && [stops containsObject:[modeSegments selectedButton]])
                [order addObject:[modeSegments selectedButton]];
            for (NSString *k in [@"importFocusedPhoto:|toggleInspector:|info:" componentsSeparatedByString:@"|"]) {
                id b = [buttons objectForKey:k];
                if (b && [stops containsObject:b]) { [order addObject:b]; break; }
            }
        }
        if (![order count]) order=stops;
        NSInteger n=[order count], i=[order indexOfObject:[window firstResponder]];
        if (n) {
            NSView *v = [order objectAtIndex:i==NSNotFound ? 0 : (i+n+(shift ? -1 : 1))%n];
            [window makeFirstResponder:v]; [v scrollRectToVisible:[v bounds]];
            if (v==photos) [photos revealFocus];
        }
        return YES;
    }
    if (!ctrl) return NO;
    switch (c) {
        case 'w': [window performClose:self]; break;
        case 'q': [NSApp terminate:self]; break;
        case 'o': [self openFolderPanel:self]; break;
        case 'd': [self chooseDestinationPanel:self]; break;
        case 'r': [self rescanSources:self]; break;
        case 'l': [self selectImportedLibrary:self]; [self enterSource:nil]; break;
        case 'a':
            if (shift) { if (![event isARepeat]) [self askAssistant:self]; }
            else if ([window firstResponder]==photoText) [photoText selectAll:self];
            else [self selectAllVisible:self];
            break;
        case 'c':
            if ([window firstResponder]!=photoText) return NO;
            LMCopyPlainText([[photoText string] substringWithRange:[photoText selectedRange]],photoText,NSZeroRect);
            break;
        case 't':
            if (!shift) return NO;
            if (![event isARepeat]) [self extractText:self];
            break;
        case 'i': if (![event isARepeat]) [self importSelected:self]; break;
        case '1': [self setViewMode:LCModeGrid]; break;
        case '2': [self setViewMode:LCModeLoupe]; break;
        case '3': [self toggleInspector:self]; break;
        case '4': [self selectWebcamView:self]; break;
        case '5': [self showActivity:self]; break;
        case '[': [self previousPhoto:self]; break;
        case ']': [self nextPhoto:self]; break;
        case '=': case '+': [self zoomIn:self]; break;
        case '-': [self zoomOut:self]; break;
        case '0': [self actual:self]; break;
        case '9': [self fit:self]; break;
        default: return NO;
    }
    return YES;
}
@end
