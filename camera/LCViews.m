// SPDX-License-Identifier: GPL-2.0-or-later
#import "LCViews.h"
#include <math.h>
#include <stdlib.h>

static const CGFloat kSidebarW = 228.0;
static const CGFloat kHeaderH = 60.0;
static const CGFloat kInspectorW = 282.0;

static const int kInk = 0x1e2636;
static const int kMuted = 0x636e82;
static const int kBlue = 0x2266e3;
static const int kBlueDark = 0x1850ba;
static const int kBlueSoft = 0xe3edff;
static const int kSidebarBg = 0xf2f5fb;
static const int kCanvasBg = 0xf6f8fc;
static const int kWhite = 0xffffff;
static const int kHair = 0xe2e7f0;
static const int kGreen = 0x1a8255;
static const int kGreenSoft = 0xe3f6ed;
static const int kRed = 0xc93549;
static const int kRedSoft = 0xfdebed;

static void strokePath(NSBezierPath *p, int hex, CGFloat width) {
    [p setLineWidth:width];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [LMColor(hex) setStroke];
    [p stroke];
}

static void drawOutlineRect(NSRect r, int fillHex, int strokeHex, CGFloat radius) {
    if (fillHex >= 0) LMFill(r, fillHex, radius);
    if (strokeHex >= 0) {
        NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5)
                                                          xRadius:radius yRadius:radius];
        strokePath(p, strokeHex, 1.0);
    }
}

static void drawAspectFitImage(NSImage *img, NSRect target, CGFloat radius, BOOL fillCrop) {
    if (!img) {
        LMFill(target, 0xe8edf5, radius);
        return;
    }
    NSSize sz = [img size];
    if (sz.width <= 0 || sz.height <= 0) return;

    [NSGraphicsContext saveGraphicsState];
    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:target xRadius:radius yRadius:radius];
    [clip addClip];
    LMFill(target, 0x18202c, 0);

    CGFloat scale = fillCrop
        ? MAX(NSWidth(target) / sz.width, NSHeight(target) / sz.height)
        : MIN(NSWidth(target) / sz.width, NSHeight(target) / sz.height);
    CGFloat dw = sz.width * scale;
    CGFloat dh = sz.height * scale;
    NSRect drawR = NSMakeRect(NSMidX(target) - dw * 0.5, NSMidY(target) - dh * 0.5, dw, dh);
    [img drawInRect:drawR fromRect:NSZeroRect operation:NSCompositeSourceOver
           fraction:1.0 respectFlipped:YES hints:nil];
    [NSGraphicsContext restoreGraphicsState];
}

// ============================================================================
// Vector Glyphs
// ============================================================================

typedef enum {
    CGCamera = 0,
    CGSDCard,
    CGFolder,
    CGImport,
    CGGrid,
    CGLoupe,
    CGWebcam,
    CGShield,
    CGCheck,
    CGInfo,
    CGUSB,
    CGRefresh,
    CGBack,
    CGForward
} CameraGlyph;

static void drawGlyph(CameraGlyph g, NSRect r, int hex) {
    CGFloat cx = NSMidX(r), cy = NSMidY(r);
    NSBezierPath *p = [NSBezierPath bezierPath];
    switch (g) {
        case CGCamera: {
            NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 7, cy - 4, 14, 9.5)
                                                                 xRadius:2.2 yRadius:2.2];
            strokePath(body, hex, 1.5);
            LMLine(cx - 3, cy - 5.5, cx + 3, cy - 5.5, hex, 1.6);
            NSBezierPath *lens = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 2.8, cy - 2.0, 5.6, 5.6)];
            strokePath(lens, hex, 1.4);
            return;
        }
        case CGSDCard: {
            [p moveToPoint:NSMakePoint(cx - 5, cy - 6.5)];
            [p lineToPoint:NSMakePoint(cx + 2, cy - 6.5)];
            [p lineToPoint:NSMakePoint(cx + 5.5, cy - 3)];
            [p lineToPoint:NSMakePoint(cx + 5.5, cy + 6.5)];
            [p lineToPoint:NSMakePoint(cx - 5, cy + 6.5)];
            [p closePath];
            strokePath(p, hex, 1.4);
            LMLine(cx - 2.5, cy - 4, cx - 2.5, cy - 1.5, hex, 1.2);
            LMLine(cx + 0.2, cy - 4, cx + 0.2, cy - 1.5, hex, 1.2);
            return;
        }
        case CGFolder: {
            NSBezierPath *f = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 6.5, cy - 4, 13, 9)
                                                              xRadius:2 yRadius:2];
            strokePath(f, hex, 1.4);
            LMLine(cx - 6, cy - 5.5, cx - 1, cy - 5.5, hex, 1.6);
            return;
        }
        case CGImport: {
            LMLine(cx, cy - 5.5, cx, cy + 3, hex, 1.6);
            LMLine(cx - 3.5, cy - 0.5, cx, cy + 3, hex, 1.6);
            LMLine(cx + 3.5, cy - 0.5, cx, cy + 3, hex, 1.6);
            LMLine(cx - 5.5, cy + 5.5, cx + 5.5, cy + 5.5, hex, 1.6);
            return;
        }
        case CGGrid: {
            LMFill(NSMakeRect(cx - 5.5, cy - 5.5, 4.5, 4.5), hex, 1.0);
            LMFill(NSMakeRect(cx + 1.0, cy - 5.5, 4.5, 4.5), hex, 1.0);
            LMFill(NSMakeRect(cx - 5.5, cy + 1.0, 4.5, 4.5), hex, 1.0);
            LMFill(NSMakeRect(cx + 1.0, cy + 1.0, 4.5, 4.5), hex, 1.0);
            return;
        }
        case CGLoupe: {
            NSBezierPath *c = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 5.5, cy - 5.5, 9, 9)];
            strokePath(c, hex, 1.5);
            LMLine(cx + 2, cy + 2, cx + 6, cy + 6, hex, 1.8);
            return;
        }
        case CGWebcam: {
            NSBezierPath *o = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 5.5, cy - 6.5, 11, 11)];
            strokePath(o, hex, 1.5);
            LMFill(NSMakeRect(cx - 1.8, cy - 2.8, 3.6, 3.6), hex, 1.8);
            LMLine(cx - 4.5, cy + 6.5, cx + 4.5, cy + 6.5, hex, 1.6);
            return;
        }
        case CGShield: {
            [p moveToPoint:NSMakePoint(cx, cy - 6.5)];
            [p lineToPoint:NSMakePoint(cx + 5.5, cy - 4)];
            [p lineToPoint:NSMakePoint(cx + 5, cy + 1.5)];
            [p lineToPoint:NSMakePoint(cx, cy + 6.5)];
            [p lineToPoint:NSMakePoint(cx - 5, cy + 1.5)];
            [p lineToPoint:NSMakePoint(cx - 5.5, cy - 4)];
            [p closePath];
            strokePath(p, hex, 1.5);
            return;
        }
        case CGCheck: {
            [p moveToPoint:NSMakePoint(cx - 4.5, cy + 0.5)];
            [p lineToPoint:NSMakePoint(cx - 1.2, cy + 3.8)];
            [p lineToPoint:NSMakePoint(cx + 4.8, cy - 3.5)];
            strokePath(p, hex, 1.8);
            return;
        }
        case CGInfo: {
            NSBezierPath *c = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 6, cy - 6, 12, 12)];
            strokePath(c, hex, 1.5);
            LMLine(cx, cy - 1, cx, cy + 3.5, hex, 1.6);
            LMFill(NSMakeRect(cx - 1, cy - 4, 2, 2), hex, 1.0);
            return;
        }
        case CGUSB: {
            LMLine(cx, cy - 6, cx, cy + 5, hex, 1.5);
            LMLine(cx, cy - 1, cx - 4, cy - 4, hex, 1.4);
            LMLine(cx, cy + 1, cx + 4, cy - 2, hex, 1.4);
            LMFill(NSMakeRect(cx - 1.5, cy + 3.5, 3, 3), hex, 1.5);
            return;
        }
        case CGRefresh: {
            NSBezierPath *c = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 5.5, cy - 5.5, 11, 11)];
            strokePath(c, hex, 1.5);
            return;
        }
        case CGBack: {
            [p moveToPoint:NSMakePoint(cx + 2.5, cy - 4.5)];
            [p lineToPoint:NSMakePoint(cx - 2.5, cy)];
            [p lineToPoint:NSMakePoint(cx + 2.5, cy + 4.5)];
            strokePath(p, hex, 1.8);
            return;
        }
        case CGForward: {
            [p moveToPoint:NSMakePoint(cx - 2.5, cy - 4.5)];
            [p lineToPoint:NSMakePoint(cx + 2.5, cy)];
            [p lineToPoint:NSMakePoint(cx - 2.5, cy + 4.5)];
            strokePath(p, hex, 1.8);
            return;
        }
    }
}

// ============================================================================
// Pill Button
// ============================================================================

@interface LCPillButton : NSView {
    NSString *label;
    CameraGlyph glyph;
    BOOL hasGlyph;
    BOOL primary;
    BOOL toggled;
    BOOL pressed;
    BOOL enabled;
    id target;
    SEL action;
}
- (id)initWithFrame:(NSRect)f label:(NSString *)lbl glyph:(CameraGlyph)g hasGlyph:(BOOL)hg
            primary:(BOOL)prim target:(id)t action:(SEL)a;
- (void)setLabel:(NSString *)lbl;
- (void)setToggled:(BOOL)t;
- (void)setEnabled:(BOOL)e;
@end

@implementation LCPillButton
- (id)initWithFrame:(NSRect)f label:(NSString *)lbl glyph:(CameraGlyph)g hasGlyph:(BOOL)hg
            primary:(BOOL)prim target:(id)t action:(SEL)a {
    self = [super initWithFrame:f];
    if (!self) return nil;
    label = [lbl copy];
    glyph = g;
    hasGlyph = hg;
    primary = prim;
    enabled = YES;
    target = t;
    action = a;
    return self;
}
- (void)dealloc { [label release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)setLabel:(NSString *)lbl { [label release]; label = [lbl copy]; [self setNeedsDisplay:YES]; }
- (void)setToggled:(BOOL)t { toggled = t; [self setNeedsDisplay:YES]; }
- (void)setEnabled:(BOOL)e { enabled = e; [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    int bg = kWhite, border = kHair, fg = kInk;
    if (!enabled) {
        bg = 0xf1f4fa; border = kHair; fg = 0x9aa4b5;
    } else if (primary) {
        bg = pressed ? kBlueDark : kBlue; border = -1; fg = kWhite;
    } else if (toggled) {
        bg = kBlueSoft; border = 0xbfd4fc; fg = kBlue;
    } else if (pressed) {
        bg = 0xe9eef8; border = 0xc5d0e6;
    }
    drawOutlineRect(b, bg, border, 8.0);
    if (hasGlyph && ![label length]) {
        drawGlyph(glyph, NSInsetRect(b, 6, 6), fg);
    } else if (hasGlyph) {
        drawGlyph(glyph, NSMakeRect(10, (NSHeight(b) - 16) * 0.5, 16, 16), fg);
        LMLabel(label, 30, (NSHeight(b) - 17) * 0.5, NSWidth(b) - 38, 12.5, YES, fg);
    } else if ([label length]) {
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(12.5, YES), NSFontAttributeName, LMColor(fg), NSForegroundColorAttributeName, nil];
        NSSize sz = [label sizeWithAttributes:attrs];
        LMLabel(label, MAX(8, (NSWidth(b) - sz.width) * 0.5), (NSHeight(b) - 17) * 0.5,
                NSWidth(b) - 16, 12.5, YES, fg);
    }
}

- (void)mouseDown:(NSEvent *)e { if (enabled) { pressed = YES; [self setNeedsDisplay:YES]; } }
- (void)mouseUp:(NSEvent *)e {
    BOOL was = pressed;
    pressed = NO;
    [self setNeedsDisplay:YES];
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    if (enabled && was && NSPointInRect(p, [self bounds]) && target && action) {
        [target performSelector:action withObject:self];
    }
}
@end

// ============================================================================
// Surface View (Unified Header Hit-Test Aware)
// ============================================================================

@interface LCSurfaceView : NSView {
    LCCameraController *controller;
}
- (id)initWithFrame:(NSRect)f controller:(LCCameraController *)ctrl;
@end

@implementation LCSurfaceView
- (id)initWithFrame:(NSRect)f controller:(LCCameraController *)ctrl {
    self = [super initWithFrame:f];
    if (!self) return nil;
    controller = ctrl;
    return self;
}
- (BOOL)isFlipped { return YES; }

- (BOOL)ownsHeaderPoint:(NSPoint)point {
    for (NSView *sub in [self subviews]) {
        if ([sub isHidden]) continue;
        if ([NSStringFromClass([sub class]) isEqualToString:@"LumenHeader"]) continue;
        if (NSPointInRect(point, [sub frame]) && NSMinY([sub frame]) < kHeaderH) {
            return YES;
        }
    }
    return NO;
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    LMFill(b, kCanvasBg, 0);
    LMFill(NSMakeRect(0, 0, NSWidth(b), kHeaderH), kWhite, 0);
    LMFill(NSMakeRect(0, 0, kSidebarW, NSHeight(b)), kSidebarBg, 0);
    LMLine(kSidebarW, 0, kSidebarW, NSHeight(b), kHair, 1.0);
    LMLine(kSidebarW, kHeaderH, NSWidth(b), kHeaderH, kHair, 1.0);

    if (!LMHeaderClass()) {
        drawGlyph(CGCamera, NSMakeRect(16, 20, 18, 18), kBlue);
        LMLabel(@"Camera", 40, 20, 140, 14, YES, kInk);
    }

    NSString *banner = [controller statusBanner];
    if ([banner length]) {
        CGFloat bx = kSidebarW + 16;
        CGFloat bw = MIN(410.0, NSWidth(b) - kSidebarW - 472.0);
        if (bw > 130) {
            BOOL err = [controller statusIsError];
            drawOutlineRect(NSMakeRect(bx, 16, bw, 28),
                            err ? kRedSoft : kGreenSoft,
                            err ? 0xf6c3ca : 0xbce8d4, 14.0);
            LMLabel(banner, bx + 12, 22, bw - 24, 11.5, YES, err ? kRed : kGreen);
        }
    }
}
@end

// ============================================================================
// Sidebar View (Sources, USB Cameras, Opt-in Webcam, Imported Library, Settings)
// ============================================================================

@interface LCSidebarView : NSView {
    LCCameraController *controller;
}
- (id)initWithFrame:(NSRect)f controller:(LCCameraController *)ctrl;
@end

@implementation LCSidebarView
- (id)initWithFrame:(NSRect)f controller:(LCCameraController *)ctrl {
    self = [super initWithFrame:f];
    if (!self) return nil;
    controller = ctrl;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }

- (CGFloat)sourcesStartY { return 74.0; }

- (NSRect)organizeToggleRect {
    CGFloat h = NSHeight([self bounds]), w = NSWidth([self bounds]);
    return NSMakeRect(16, h - 98, w - 32, 22);
}
- (NSRect)dedupToggleRect {
    CGFloat h = NSHeight([self bounds]), w = NSWidth([self bounds]);
    return NSMakeRect(16, h - 72, w - 32, 22);
}

- (void)drawCheckbox:(NSRect)r checked:(BOOL)chk label:(NSString *)lbl {
    NSRect box = NSMakeRect(NSMinX(r) + 4, NSMinY(r) + 3, 15, 15);
    drawOutlineRect(box, chk ? kBlue : kWhite, chk ? kBlue : kHair, 4.0);
    if (chk) drawGlyph(CGCheck, box, kWhite);
    LMLabel(lbl, NSMinX(r) + 26, NSMinY(r) + 3, NSWidth(r) - 28, 11.5, NO, kInk);
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);

    CGFloat y = [self sourcesStartY];
    LMLabel(@"SOURCES", 18, y - 18, 160, 10.5, YES, kMuted);

    // Removable / DCIM folders
    NSArray *folders = [controller folderSources];
    for (NSUInteger i = 0; i < [folders count]; i++) {
        LCPhotoSource *src = [folders objectAtIndex:i];
        BOOL active = ([controller viewMode] != LCModeWebcam && [controller activeSource] == src);
        NSRect row = NSMakeRect(10, y, w - 20, 34);
        if (active) LMFill(row, kBlueSoft, 8.0);
        drawGlyph(CGSDCard, NSMakeRect(18, y + 9, 16, 16), active ? kBlue : kMuted);
        LMLabel([src name], 42, y + 8, w - 88, 12.5, active, active ? kBlue : kInk);
        LMLabel([NSString stringWithFormat:@"%lu", (unsigned long)[[src items] count]],
                w - 40, y + 9, 24, 11.5, YES, active ? kBlue : kMuted);
        y += 38.0;
    }

    // Connected USB/PTP Cameras (libgphoto2)
    NSArray *cams = [controller gphotoSources];
    if ([cams count] > 0) {
        for (LCPhotoSource *src in cams) {
            BOOL active = ([controller viewMode] != LCModeWebcam && [controller activeSource] == src);
            NSRect row = NSMakeRect(10, y, w - 20, 34);
            if (active) LMFill(row, kBlueSoft, 8.0);
            drawGlyph(CGUSB, NSMakeRect(18, y + 9, 16, 16), active ? kBlue : kMuted);
            LMLabel([src name], 42, y + 8, w - 88, 12.5, active, active ? kBlue : kInk);
            LMLabel([NSString stringWithFormat:@"%lu", (unsigned long)[[src items] count]],
                    w - 40, y + 9, 24, 11.5, YES, active ? kBlue : kMuted);
            y += 38.0;
        }
    } else {
        NSRect row = NSMakeRect(10, y, w - 20, 34);
        drawGlyph(CGUSB, NSMakeRect(18, y + 9, 16, 16), 0x9aa4b5);
        LMLabel(@"No USB Camera", 42, y + 4, w - 62, 12, NO, kMuted);
        LMLabel(@"Connect a camera via USB", 42, y + 19, w - 62, 10, NO, 0x8b95a8);
        (void)row;
        y += 40.0;
    }

    // Optional Webcam (Explicit Opt-In)
    y += 10.0;
    LMLabel(@"CAPTURE (OPT-IN)", 18, y, 160, 10.5, YES, kMuted);
    y += 20.0;
    BOOL webView = ([controller viewMode] == LCModeWebcam);
    BOOL webOn = [[controller webcam] isActive];
    NSRect webRow = NSMakeRect(10, y, w - 20, 34);
    if (webView) LMFill(webRow, kBlueSoft, 8.0);
    drawGlyph(CGWebcam, NSMakeRect(18, y + 9, 16, 16), webOn ? kGreen : (webView ? kBlue : kMuted));
    LMLabel(@"Webcam", 42, y + 8, w - 104, 12.5, webView, webView ? kBlue : kInk);
    NSRect badgeR = NSMakeRect(w - 58, y + 8, 38, 18);
    LMFill(badgeR, webOn ? kGreenSoft : 0xe9eef6, 9.0);
    LMLabel(webOn ? @"ON" : @"OFF", NSMinX(badgeR) + 8, NSMinY(badgeR) + 2, 26, 10, YES,
            webOn ? kGreen : kMuted);
    y += 48.0;

    // Library section (Imported Photos)
    LMLabel(@"LIBRARY", 18, y, 160, 10.5, YES, kMuted);
    y += 20.0;
    LCPhotoSource *imp = [controller importedSource];
    BOOL impActive = ([controller viewMode] != LCModeWebcam && [controller activeSource] == imp);
    NSRect impRow = NSMakeRect(10, y, w - 20, 34);
    if (impActive) LMFill(impRow, kBlueSoft, 8.0);
    drawGlyph(CGImport, NSMakeRect(18, y + 9, 16, 16), impActive ? kBlue : kGreen);
    LMLabel(@"Imported Photos", 42, y + 8, w - 88, 12.5, impActive, impActive ? kBlue : kInk);
    LMLabel([NSString stringWithFormat:@"%lu", (unsigned long)[[imp items] count]],
            w - 40, y + 9, 24, 11.5, YES, impActive ? kBlue : kMuted);

    // Bottom Safe Import Settings Card
    NSRect card = NSMakeRect(10, h - 156, w - 20, 144);
    drawOutlineRect(card, kWhite, kHair, 12.0);
    LMLabel(@"IMPORT DESTINATION", 20, NSMinY(card) + 12, w - 40, 9.5, YES, kMuted);
    NSString *dest = [[[controller importEngine] destinationDirectory] lastPathComponent] ?: @"Imports";
    LMLabel(dest, 20, NSMinY(card) + 26, w - 40, 12.5, YES, kInk);
    LMLine(20, NSMinY(card) + 48, w - 20, NSMinY(card) + 48, kHair, 1.0);

    [self drawCheckbox:[self organizeToggleRect]
               checked:[[controller importEngine] organizeByDate]
                 label:@"Organize by date"];
    [self drawCheckbox:[self dedupToggleRect]
               checked:[[controller importEngine] skipDuplicates]
                 label:@"Skip duplicates (SHA-256)"];

    // Non-destructive safety badge
    NSRect safeR = NSMakeRect(18, h - 42, w - 36, 22);
    LMFill(safeR, kGreenSoft, 6.0);
    drawGlyph(CGShield, NSMakeRect(24, NSMinY(safeR) + 3, 15, 15), kGreen);
    LMLabel(@"Read-only • Non-destructive", 42, NSMinY(safeR) + 4, w - 64, 10.5, YES, kGreen);
}

- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    CGFloat w = NSWidth([self bounds]);
    CGFloat y = [self sourcesStartY];

    NSArray *folders = [controller folderSources];
    for (NSUInteger i = 0; i < [folders count]; i++) {
        if (NSPointInRect(p, NSMakeRect(10, y, w - 20, 34))) {
            [controller selectSource:[folders objectAtIndex:i]];
            return;
        }
        y += 38.0;
    }

    NSArray *cams = [controller gphotoSources];
    if ([cams count] > 0) {
        for (LCPhotoSource *src in cams) {
            if (NSPointInRect(p, NSMakeRect(10, y, w - 20, 34))) {
                [controller selectSource:src];
                return;
            }
            y += 38.0;
        }
    } else {
        y += 40.0;
    }

    y += 30.0;
    if (NSPointInRect(p, NSMakeRect(10, y, w - 20, 34))) {
        [controller selectWebcamView:self];
        return;
    }
    y += 68.0;
    if (NSPointInRect(p, NSMakeRect(10, y, w - 20, 34))) {
        [controller selectImportedLibrary:self];
        return;
    }

    if (NSPointInRect(p, [self organizeToggleRect])) {
        [controller toggleOrganizeByDate:self];
        return;
    }
    if (NSPointInRect(p, [self dedupToggleRect])) {
        [controller toggleSkipDuplicates:self];
        return;
    }
}
@end

// ============================================================================
// Main Stage View (Grid View, Loupe Preview, or Opt-in Webcam View)
// ============================================================================

@interface LCStageView : NSView {
    LCCameraController *controller;
}
- (id)initWithFrame:(NSRect)f controller:(LCCameraController *)ctrl;
- (CGFloat)preferredHeightForWidth:(CGFloat)w;
@end

@implementation LCStageView
- (id)initWithFrame:(NSRect)f controller:(LCCameraController *)ctrl {
    self = [super initWithFrame:f];
    if (!self) return nil;
    controller = ctrl;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (CGFloat)preferredHeightForWidth:(CGFloat)w {
    if ([controller viewMode] == LCModeWebcam) return 560.0;
    if ([controller viewMode] == LCModeLoupe) return 620.0;
    NSArray *items = [controller visibleItems];
    NSInteger cols = MAX(2, (NSInteger)((w - 44.0) / 212.0));
    NSInteger rows = ([items count] + cols - 1) / cols;
    return MAX(540.0, 96.0 + rows * 214.0 + 32.0);
}

- (void)drawToolbarBarWidth:(CGFloat)w {
    LCPhotoSource *src = [controller activeSource];
    NSArray *items = [controller visibleItems];
    NSUInteger selCnt = [controller selectedCount];

    LMLabel(src ? [src name] : @"Photos", 24, 18, 260, 19, YES, kInk);
    NSString *sub = [NSString stringWithFormat:@"%@  •  %lu photos  •  %lu selected",
        src ? [src subtitle] : @"",
        (unsigned long)[items count],
        (unsigned long)selCnt];
    LMLabel(sub, 24, 43, 360, 12, NO, kMuted);

    // Filter pills on right-center
    CGFloat vx = w - 118;
    // Grid / Loupe segmented toggle
    drawOutlineRect(NSMakeRect(vx, 22, 94, 30), kWhite, kHair, 8.0);
    BOOL isGrid = ([controller viewMode] == LCModeGrid);
    LMFill(NSMakeRect(vx + (isGrid ? 2 : 48), 24, 44, 26), kBlueSoft, 6.0);
    drawGlyph(CGGrid, NSMakeRect(vx + 16, 29, 16, 16), isGrid ? kBlue : kMuted);
    drawGlyph(CGLoupe, NSMakeRect(vx + 62, 29, 16, 16), !isGrid ? kBlue : kMuted);

    // Filter segmented pills: All | New | Imported
    CGFloat fx = vx - 196;
    if (fx > 310) {
        drawOutlineRect(NSMakeRect(fx, 22, 184, 30), kWhite, kHair, 8.0);
        NSString *flbls[3] = { @"All", @"New", @"Imported" };
        CGFloat widths[3] = { 46, 52, 82 };
        CGFloat cur = fx + 2;
        for (int i = 0; i < 3; i++) {
            BOOL act = ((int)[controller filterMode] == i);
            if (act) LMFill(NSMakeRect(cur, 24, widths[i], 26), kBlueSoft, 6.0);
            LMLabel(flbls[i], cur + 10, 29, widths[i] - 12, 11.5, act, act ? kBlue : kMuted);
            cur += widths[i];
        }
    }

    // Selection quick actions row under subtitle
    CGFloat ax = w - 246;
    if (ax > 310 && [controller viewMode] == LCModeGrid) {
        LMLabel(@"Select All", ax, 60, 68, 11.5, YES, kBlue);
        LMLabel(@"Select New", ax + 76, 60, 74, 11.5, YES, kBlue);
        LMLabel(@"Clear", ax + 160, 60, 44, 11.5, YES, kMuted);
    }
}

- (void)drawGridModeWidth:(CGFloat)w {
    [self drawToolbarBarWidth:w];
    NSArray *items = [controller visibleItems];
    if (![items count]) {
        NSRect emptyR = NSMakeRect(24, 92, w - 48, 180);
        drawOutlineRect(emptyR, kWhite, kHair, 14.0);
        drawGlyph(CGCamera, NSMakeRect(w * 0.5 - 14, 134, 28, 28), kMuted);
        LMLabel(@"No photos match the current source or filter.",
                w * 0.5 - 150, 174, 320, 13, YES, kInk);
        LMLabel(@"Open a removable DCIM folder or switch filters to view images.",
                w * 0.5 - 185, 198, 380, 12, NO, kMuted);
        return;
    }

    NSInteger cols = MAX(2, (NSInteger)((w - 44.0) / 212.0));
    CGFloat gap = 16.0;
    CGFloat cardW = floor((w - 48.0 - (cols - 1) * gap) / cols);
    CGFloat cardH = 198.0;
    LCPhotoItem *focused = [controller focusedItem];

    for (NSUInteger i = 0; i < [items count]; i++) {
        LCPhotoItem *it = [items objectAtIndex:i];
        NSInteger col = i % cols, row = i / cols;
        CGFloat cx = 24.0 + col * (cardW + gap);
        CGFloat cy = 88.0 + row * (cardH + gap);
        NSRect cardR = NSMakeRect(cx, cy, cardW, cardH);

        BOOL isFocus = (it == focused);
        BOOL isSel = [it isSelected];
        drawOutlineRect(cardR, kWhite, isFocus ? kBlue : (isSel ? 0x94b6f8 : kHair), 12.0);
        if (isFocus) {
            NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(cardR, 1.0, 1.0)
                                                                 xRadius:11.5 yRadius:11.5];
            strokePath(ring, kBlue, 1.5);
        }

        // Thumbnail
        NSRect thumbR = NSMakeRect(cx + 8, cy + 8, cardW - 16, 126);
        drawAspectFitImage([it thumbnailImage], thumbR, 8.0, YES);

        // Top-left selection checkbox overlay
        NSRect chkR = NSMakeRect(cx + 15, cy + 15, 22, 22);
        if (isSel) {
            LMFill(chkR, kBlue, 11.0);
            drawGlyph(CGCheck, chkR, kWhite);
        } else {
            [[NSColor colorWithCalibratedWhite:1.0 alpha:0.86] setFill];
            [[NSBezierPath bezierPathWithOvalInRect:chkR] fill];
            strokePath([NSBezierPath bezierPathWithOvalInRect:NSInsetRect(chkR, 0.5, 0.5)], 0x9aa4b5, 1.0);
        }

        // Top-right Imported badge
        if ([it isImported]) {
            NSRect impB = NSMakeRect(NSMaxX(thumbR) - 70, cy + 15, 63, 20);
            LMFill(impB, kGreen, 10.0);
            LMLabel(@"Imported", NSMinX(impB) + 8, NSMinY(impB) + 3, 52, 10, YES, kWhite);
        }

        // Caption/Filename + camera/date
        LMLabel([it filename], cx + 10, cy + 142, cardW - 20, 12.5, YES, kInk);
        NSString *sub = [NSString stringWithFormat:@"%@ • %@",
            [it cameraModel] ?: [it format], [it captureDateDay] ?: @""];
        LMLabel(sub, cx + 10, cy + 160, cardW - 20, 11, NO, kMuted);
        NSString *specs = [NSString stringWithFormat:@"%ld×%ld • %@",
            (long)[it pixelWidth], (long)[it pixelHeight], [it formattedFileSize]];
        LMLabel(specs, cx + 10, cy + 176, cardW - 20, 10.5, NO, 0x8a95a8);
    }
}

- (void)drawLoupeModeWidth:(CGFloat)w height:(CGFloat)h {
    [self drawToolbarBarWidth:w];
    NSArray *items = [controller visibleItems];
    LCPhotoItem *it = [controller focusedItem];
    if (!it && [items count] > 0) it = [items objectAtIndex:0];

    CGFloat topY = 76.0;
    CGFloat filmH = 88.0;
    CGFloat previewH = MAX(320.0, h - topY - filmH - 36.0);
    NSRect frameR = NSMakeRect(24, topY, w - 48, previewH);
    drawOutlineRect(frameR, kWhite, kHair, 14.0);

    if (it) {
        NSRect imgR = NSMakeRect(40, topY + 16, w - 80, previewH - 64);
        drawAspectFitImage([it fullPreviewImage], imgR, 10.0, NO);

        // Prev / Next pill buttons
        NSRect prevR = NSMakeRect(40, NSMaxY(frameR) - 38, 76, 28);
        NSRect nextR = NSMakeRect(NSMaxX(frameR) - 92, NSMaxY(frameR) - 38, 76, 28);
        drawOutlineRect(prevR, kCanvasBg, kHair, 7.0);
        drawGlyph(CGBack, NSMakeRect(NSMinX(prevR) + 8, NSMinY(prevR) + 6, 16, 16), kInk);
        LMLabel(@"Prev", NSMinX(prevR) + 28, NSMinY(prevR) + 6, 40, 12, YES, kInk);

        drawOutlineRect(nextR, kCanvasBg, kHair, 7.0);
        LMLabel(@"Next", NSMinX(nextR) + 14, NSMinY(nextR) + 6, 40, 12, YES, kInk);
        drawGlyph(CGForward, NSMakeRect(NSMaxX(nextR) - 24, NSMinY(nextR) + 6, 16, 16), kInk);

        NSUInteger idx = [items indexOfObject:it];
        NSString *metaLine = [NSString stringWithFormat:@"%lu / %lu  •  %@  •  %@  %@  %@",
            (unsigned long)(idx != NSNotFound ? idx + 1 : 1),
            (unsigned long)[items count],
            [it caption] ?: [it filename],
            [it exposureTime] ?: @"",
            [it aperture] ?: @"",
            [it isoSpeed] ?: @""];
        LMLabel(metaLine, 128, NSMaxY(frameR) - 32, w - 256, 12, NO, kMuted);
    }

    // Bottom Filmstrip
    CGFloat fy = NSMaxY(frameR) + 14;
    NSRect stripR = NSMakeRect(24, fy, w - 48, filmH);
    drawOutlineRect(stripR, kWhite, kHair, 12.0);
    CGFloat tx = 36;
    for (NSUInteger i = 0; i < [items count]; i++) {
        if (tx + 96 > w - 32) break;
        LCPhotoItem *fi = [items objectAtIndex:i];
        NSRect fr = NSMakeRect(tx, fy + 10, 96, 68);
        drawAspectFitImage([fi thumbnailImage], fr, 7.0, YES);
        if (fi == it) {
            NSBezierPath *selB = [NSBezierPath bezierPathWithRoundedRect:fr xRadius:7.0 yRadius:7.0];
            strokePath(selB, kBlue, 2.5);
        }
        tx += 106;
    }
}

- (void)drawWebcamModeWidth:(CGFloat)w {
    LMLabel(@"Live Webcam Capture (Opt-In)", 24, 20, 420, 20, YES, kInk);
    LMLabel(@"Camera hardware is never probed or opened unless you explicitly activate it.",
            24, 48, w - 48, 12.5, NO, kMuted);

    NSRect card = NSMakeRect(24, 84, w - 48, 430);
    drawOutlineRect(card, kWhite, kHair, 14.0);

    LCWebcamController *wc = [controller webcam];
    BOOL active = [wc isActive];

    NSRect stage = NSMakeRect(48, 108, w - 96, 270);
    if (active && [controller lastWebcamFrame]) {
        drawAspectFitImage([controller lastWebcamFrame], stage, 10.0, NO);
    } else {
        drawOutlineRect(stage, kCanvasBg, kHair, 10.0);
        drawGlyph(CGWebcam, NSMakeRect(w * 0.5 - 18, 198, 36, 36), active ? kGreen : kMuted);
        NSString *title = active ? @"Webcam Active — Click Capture Still" : @"Webcam Is Off by Default";
        NSString *sub = [wc statusMessage] ?: @"";
        NSDictionary *tAttrs = [NSDictionary dictionaryWithObject:LMFont(14, YES) forKey:NSFontAttributeName];
        NSDictionary *sAttrs = [NSDictionary dictionaryWithObject:LMFont(12, NO) forKey:NSFontAttributeName];
        CGFloat tw = MIN(w - 140, [title sizeWithAttributes:tAttrs].width + 8);
        CGFloat sw = MIN(w - 140, [sub sizeWithAttributes:sAttrs].width + 8);
        LMLabel(title, (w - tw) * 0.5, 246, tw, 14, YES, kInk);
        LMLabel(sub, (w - sw) * 0.5, 272, sw, 12, NO, kMuted);
    }

    // Opt-in activation / Stop / Capture buttons
    CGFloat by = 402;
    if (!active) {
        NSRect enR = NSMakeRect(48, by, 176, 36);
        LMFill(enR, kBlue, 8.0);
        drawGlyph(CGWebcam, NSMakeRect(60, by + 10, 16, 16), kWhite);
        LMLabel(@"Enable Webcam", 82, by + 10, 132, 13, YES, kWhite);
        LMLabel(@"Requires explicit consent and local /dev/video* access.",
                240, by + 11, w - 280, 12, NO, kMuted);
    } else {
        NSRect capR = NSMakeRect(48, by, 152, 36);
        LMFill(capR, kBlue, 8.0);
        LMLabel(@"Capture Still", 78, by + 10, 110, 13, YES, kWhite);

        NSRect stopR = NSMakeRect(212, by, 144, 36);
        drawOutlineRect(stopR, kRedSoft, 0xf3bac2, 8.0);
        LMLabel(@"Stop Webcam", 240, by + 10, 104, 13, YES, kRed);
    }

    LMLabel(@"Privacy guarantee: Turning off Webcam immediately closes the V4L2 file descriptor.",
            48, 466, w - 96, 11.5, NO, kMuted);
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    LMFill(b, kCanvasBg, 0);

    if ([controller viewMode] == LCModeWebcam) {
        [self drawWebcamModeWidth:w];
    } else if ([controller viewMode] == LCModeLoupe) {
        [self drawLoupeModeWidth:w height:h];
    } else {
        [self drawGridModeWidth:w];
    }
}

- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    CGFloat w = NSWidth([self bounds]);
    CGFloat h = NSHeight([self bounds]);

    if ([controller viewMode] == LCModeWebcam) {
        BOOL active = [[controller webcam] isActive];
        CGFloat by = 402;
        if (!active && NSPointInRect(p, NSMakeRect(48, by, 176, 36))) {
            [controller activateWebcam:self];
            return;
        }
        if (active && NSPointInRect(p, NSMakeRect(48, by, 152, 36))) {
            [controller captureWebcamStill:self];
            return;
        }
        if (active && NSPointInRect(p, NSMakeRect(212, by, 144, 36))) {
            [controller deactivateWebcam:self];
            return;
        }
        return;
    }

    // Toolbar controls (shared by Grid & Loupe)
    CGFloat vx = w - 118;
    if (NSPointInRect(p, NSMakeRect(vx, 22, 47, 30))) { [controller setViewMode:LCModeGrid]; return; }
    if (NSPointInRect(p, NSMakeRect(vx + 47, 22, 47, 30))) { [controller setViewMode:LCModeLoupe]; return; }

    CGFloat fx = vx - 196;
    if (fx > 310 && p.y >= 22 && p.y <= 52) {
        if (p.x >= fx && p.x < fx + 48) { [controller setFilterMode:LCFilterAll]; return; }
        if (p.x >= fx + 48 && p.x < fx + 100) { [controller setFilterMode:LCFilterNewOnly]; return; }
        if (p.x >= fx + 100 && p.x <= fx + 184) { [controller setFilterMode:LCFilterImportedOnly]; return; }
    }

    if ([controller viewMode] == LCModeLoupe) {
        CGFloat topY = 76.0;
        CGFloat filmH = 88.0;
        CGFloat previewH = MAX(320.0, h - topY - filmH - 36.0);
        NSRect frameR = NSMakeRect(24, topY, w - 48, previewH);
        if (NSPointInRect(p, NSMakeRect(40, NSMaxY(frameR) - 38, 76, 28))) {
            [controller previousPhoto:self]; return;
        }
        if (NSPointInRect(p, NSMakeRect(NSMaxX(frameR) - 92, NSMaxY(frameR) - 38, 76, 28))) {
            [controller nextPhoto:self]; return;
        }
        // Filmstrip click
        CGFloat fy = NSMaxY(frameR) + 14;
        NSArray *items = [controller visibleItems];
        CGFloat tx = 36;
        for (NSUInteger i = 0; i < [items count]; i++) {
            if (tx + 96 > w - 32) break;
            if (NSPointInRect(p, NSMakeRect(tx, fy + 10, 96, 68))) {
                [controller focusItem:[items objectAtIndex:i]];
                return;
            }
            tx += 106;
        }
        return;
    }

    // Selection quick links in Grid mode
    CGFloat ax = w - 246;
    if (ax > 310 && p.y >= 56 && p.y <= 78) {
        if (p.x >= ax && p.x < ax + 72) { [controller selectAllVisible:self]; return; }
        if (p.x >= ax + 72 && p.x < ax + 154) { [controller selectNewOnly:self]; return; }
        if (p.x >= ax + 154 && p.x <= ax + 210) { [controller clearSelection:self]; return; }
    }

    // Photo card clicks in Grid mode
    NSArray *items = [controller visibleItems];
    NSInteger cols = MAX(2, (NSInteger)((w - 44.0) / 212.0));
    CGFloat gap = 16.0;
    CGFloat cardW = floor((w - 48.0 - (cols - 1) * gap) / cols);
    CGFloat cardH = 198.0;

    for (NSUInteger i = 0; i < [items count]; i++) {
        NSInteger col = i % cols, row = i / cols;
        CGFloat cx = 24.0 + col * (cardW + gap);
        CGFloat cy = 88.0 + row * (cardH + gap);
        NSRect cardR = NSMakeRect(cx, cy, cardW, cardH);
        if (NSPointInRect(p, cardR)) {
            LCPhotoItem *it = [items objectAtIndex:i];
            NSRect chkR = NSMakeRect(cx + 10, cy + 10, 32, 32);
            [controller focusItem:it];
            if (NSPointInRect(p, chkR)) {
                [controller toggleSelectionForItem:it];
            } else if ([e clickCount] >= 2) {
                [controller setViewMode:LCModeLoupe];
            }
            return;
        }
    }
}
@end

// ============================================================================
// Right Photo & EXIF Inspector Panel
// ============================================================================

@interface LCInspectorView : NSView {
    LCCameraController *controller;
}
- (id)initWithFrame:(NSRect)f controller:(LCCameraController *)ctrl;
@end

@implementation LCInspectorView
- (id)initWithFrame:(NSRect)f controller:(LCCameraController *)ctrl {
    self = [super initWithFrame:f];
    if (!self) return nil;
    controller = ctrl;
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }

// Compress the thumbnail first so the metadata and both actions stay visible.
- (CGFloat)thumbnailReduction {
    return MAX(0, 624-NSHeight([self bounds]));
}
- (NSRect)importOneRect { return NSMakeRect(18, 536-[self thumbnailReduction], NSWidth([self bounds]) - 36, 34); }
- (NSRect)previewFullRect { return NSMakeRect(18, 578-[self thumbnailReduction], NSWidth([self bounds]) - 36, 32); }

- (void)drawRowLabel:(NSString *)k value:(NSString *)v atY:(CGFloat)y width:(CGFloat)w {
    LMLabel(k, 18, y, 86, 11, YES, kMuted);
    LMLabel([v length] ? v : @"—", 106, y, w - 124, 11.5, NO, kInk);
    LMLine(18, y + 21, w - 18, y + 21, 0xf0f3f8, 1.0);
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    LMFill(b, kWhite, 0);
    LMLine(0, 0, 0, NSHeight(b), kHair, 1.0);

    LMLabel(@"Photo Inspector", 18, 16, w - 36, 14, YES, kInk);
    LCPhotoItem *it = [controller focusedItem];
    if (!it) {
        LMLabel(@"Select a photo to view EXIF camera metadata and preview details.",
                18, 48, w - 36, 12, NO, kMuted);
        return;
    }

    CGFloat trim = [self thumbnailReduction];
    drawAspectFitImage([it thumbnailImage], NSMakeRect(18, 44, w - 36, 148-trim), 10.0, YES);

    LMLabel([it filename], 18, 202-trim, w - 36, 13.5, YES, kInk);
    if ([[it caption] length]) {
        LMLabel([it caption], 18, 221-trim, w - 36, 11.5, NO, kMuted);
    }

    // Status pill + SHA-256 short digest
    BOOL imp = [it isImported];
    NSRect pill = NSMakeRect(18, 244-trim, imp ? 106 : 118, 22);
    LMFill(pill, imp ? kGreenSoft : kBlueSoft, 11.0);
    LMLabel(imp ? @"Imported ✓" : @"Ready to Import", NSMinX(pill) + 10, NSMinY(pill) + 4,
            NSWidth(pill) - 14, 10.5, YES, imp ? kGreen : kBlue);
    NSString *digest = [it shortHash];
    if ([digest length] > 8) digest = [digest substringToIndex:8];
    LMLabel([NSString stringWithFormat:@"SHA %@", digest], NSMaxX(pill) + 10, 249-trim, w - NSMaxX(pill) - 26, 10, NO, 0x8b95a8);

    LMLine(18, 276-trim, w - 18, 276-trim, kHair, 1.0);

    CGFloat y = 286-trim;
    [self drawRowLabel:@"Camera" value:[it cameraDisplayName] atY:y width:w]; y += 26;
    [self drawRowLabel:@"Lens" value:[it lensModel] atY:y width:w]; y += 26;
    [self drawRowLabel:@"Exposure" value:[it exposureTime] atY:y width:w]; y += 26;
    [self drawRowLabel:@"Aperture" value:[it aperture] atY:y width:w]; y += 26;
    [self drawRowLabel:@"ISO" value:[it isoSpeed] atY:y width:w]; y += 26;
    [self drawRowLabel:@"Focal" value:[it focalLength] atY:y width:w]; y += 26;
    [self drawRowLabel:@"Captured" value:[it captureDateDisplay] atY:y width:w]; y += 26;
    NSString *dims = ([it pixelWidth] > 0)
        ? [NSString stringWithFormat:@"%ld × %ld (%@)", (long)[it pixelWidth], (long)[it pixelHeight], [it format]]
        : [it format];
    [self drawRowLabel:@"Dimensions" value:dims atY:y width:w]; y += 26;
    [self drawRowLabel:@"Size" value:[it formattedFileSize] atY:y width:w];

    if ([it sourceKind] != LCSourceKindImported) {
        NSRect ir = [self importOneRect];
        LMFill(ir, kBlue, 8.0);
        drawGlyph(CGImport, NSMakeRect(NSMinX(ir) + 32, NSMinY(ir) + 9, 16, 16), kWhite);
        LMLabel(imp ? @"Re-verify / Copy Photo" : @"Import This Photo",
                NSMinX(ir) + 56, NSMinY(ir) + 9, NSWidth(ir) - 64, 12.5, YES, kWhite);
    }

    NSRect pr = [self previewFullRect];
    drawOutlineRect(pr, kCanvasBg, kHair, 8.0);
    drawGlyph(CGLoupe, NSMakeRect(NSMinX(pr) + 42, NSMinY(pr) + 8, 16, 16), kInk);
    LMLabel([controller viewMode] == LCModeLoupe ? @"Back to Grid" : @"Full Preview",
            NSMinX(pr) + 66, NSMinY(pr) + 8, NSWidth(pr) - 74, 12.5, YES, kInk);
}

- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    LCPhotoItem *it = [controller focusedItem];
    if (!it) return;
    if ([it sourceKind] != LCSourceKindImported && NSPointInRect(p, [self importOneRect])) {
        [controller importFocusedPhoto:self];
        return;
    }
    if (NSPointInRect(p, [self previewFullRect])) {
        [controller setViewMode:([controller viewMode] == LCModeLoupe ? LCModeGrid : LCModeLoupe)];
        return;
    }
}
@end

// ============================================================================
// LCCameraController
// ============================================================================

@implementation LCCameraController

- (id)init {
    self = [super init];
    if (!self) return nil;
    folderSources = [[NSMutableArray alloc] init];
    gphotoSources = [[NSMutableArray alloc] init];
    inspectorVisible = YES;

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
    gphotoStatus = [@"Not scanned" copy];
    return self;
}

- (void)dealloc {
    [self shutdown];
    [folderSources release];
    [gphotoSources release];
    [importedSource release];
    [activeSource release];
    [gphotoStatus release];
    [importEngine release];
    [webcam release];
    [lastWebcamFrame release];
    [focusedItem release];
    [statusBanner release];
    [window release];
    [super dealloc];
}

- (void)shutdown {
    [webcam deactivate];
}

- (void)startApplication {
    NSRect frame = NSMakeRect(100, 70, 1180, 740);
    window = [[NSWindow alloc]
        initWithContentRect:frame
                  styleMask:(NSTitledWindowMask | NSClosableWindowMask
                             | NSMiniaturizableWindowMask | NSResizableWindowMask)
                    backing:NSBackingStoreBuffered
                      defer:NO];
    [window setTitle:@"Camera"];
    [window setMinSize:NSMakeSize(920, 510)];
    [window setDelegate:self];
    [window setReleasedWhenClosed:NO];

    surface = [[[LCSurfaceView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(frame), NSHeight(frame))
                                         controller:self] autorelease];
    [window setContentView:surface];

    sidebarView = [[[LCSidebarView alloc] initWithFrame:NSMakeRect(0, 0, kSidebarW, NSHeight(frame))
                                             controller:self] autorelease];
    [surface addSubview:sidebarView];

    openFolderBtn = [[[LCPillButton alloc] initWithFrame:NSMakeRect(0, 14, 112, 32)
                                                   label:@"Open Folder"
                                                   glyph:CGFolder
                                                hasGlyph:YES
                                                 primary:NO
                                                  target:self
                                                  action:@selector(openFolderPanel:)] autorelease];
    [surface addSubview:openFolderBtn];

    destBtn = [[[LCPillButton alloc] initWithFrame:NSMakeRect(0, 14, 108, 32)
                                             label:@"Destination"
                                             glyph:CGSDCard
                                          hasGlyph:YES
                                           primary:NO
                                            target:self
                                            action:@selector(chooseDestinationPanel:)] autorelease];
    [surface addSubview:destBtn];

    importBtn = [[[LCPillButton alloc] initWithFrame:NSMakeRect(0, 14, 146, 32)
                                               label:@"Import Selected"
                                               glyph:CGImport
                                            hasGlyph:YES
                                             primary:YES
                                              target:self
                                              action:@selector(importSelected:)] autorelease];
    [surface addSubview:importBtn];

    inspToggleBtn = [[[LCPillButton alloc] initWithFrame:NSMakeRect(0, 14, 32, 32)
                                                   label:@""
                                                   glyph:CGInfo
                                                hasGlyph:YES
                                                 primary:NO
                                                  target:self
                                                  action:@selector(toggleInspector:)] autorelease];
    [(LCPillButton *)inspToggleBtn setToggled:inspectorVisible];
    [surface addSubview:inspToggleBtn];

    stageScroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(kSidebarW, kHeaderH, 670, 680)] autorelease];
    [stageScroll setBorderType:NSNoBorder];
    [stageScroll setHasVerticalScroller:YES];
    [stageScroll setHasHorizontalScroller:NO];
    [stageScroll setAutohidesScrollers:YES];
    [stageScroll setDrawsBackground:YES];
    [stageScroll setBackgroundColor:LMColor(kCanvasBg)];
    stageView = [[[LCStageView alloc] initWithFrame:NSMakeRect(0, 0, 650, 680) controller:self] autorelease];
    [stageScroll setDocumentView:stageView];
    [surface addSubview:stageScroll];

    inspectorView = [[[LCInspectorView alloc] initWithFrame:NSMakeRect(0, kHeaderH, kInspectorW, 680)
                                                 controller:self] autorelease];
    inspectorScroll = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [inspectorScroll setBorderType:NSNoBorder];
    [inspectorScroll setDocumentView:inspectorView];
    [surface addSubview:inspectorScroll];

    if (LMHeaderClass()) {
        [LMHeaderClass() attachTo:surface title:@"Camera" menuX:188];
    }

    [self loadInitialSources];
    [self layoutViews];

    [window center];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:stageView];
    [NSApp activateIgnoringOtherApps:YES];

    NSLog(@"LumenCamera: ready sources=%lu photos=%lu webcamActive=%d",
          (unsigned long)([folderSources count] + [gphotoSources count]),
          (unsigned long)[[activeSource items] count],
          [webcam isActive] ? 1 : 0);
}

- (void)loadInitialSources {
    NSUserDefaults *defs = [NSUserDefaults standardUserDefaults];
    NSString *srcPath = [defs stringForKey:@"SourcePath"];
    if (![srcPath length]) {
        const char *envSrc = getenv("LUMEN_CAMERA_SOURCE");
        if (envSrc && envSrc[0]) srcPath = [NSString stringWithUTF8String:envSrc];
    }
    if (![srcPath length] && [[NSFileManager defaultManager] fileExistsAtPath:@"/tmp/lumen-camera-card"]) {
        srcPath = @"/tmp/lumen-camera-card";
    }
    if ([srcPath length]) {
        [self addFolderSourcePath:srcPath select:YES];
    }

    [self rescanGPhotoOnly];
    [importedSource reloadItems];

    // Pre-select the first 3 new photos in demo/default view for clear UX
    if (activeSource && [[activeSource items] count] > 0) {
        NSArray *its = [activeSource items];
        for (NSUInteger i = 0; i < [its count] && i < 3; i++) {
            LCPhotoItem *it = [its objectAtIndex:i];
            if (![it isImported]) [it setSelected:YES];
        }
        [self focusItem:[its objectAtIndex:0]];
    }

    NSString *startMode = [defs stringForKey:@"StartMode"];
    if ([startMode isEqualToString:@"loupe"]) viewMode = LCModeLoupe;
    else if ([startMode isEqualToString:@"webcam"]) viewMode = LCModeWebcam;
    [self reloadUI];
}

- (void)rescanGPhotoOnly {
    [gphotoSources removeAllObjects];
    NSString *st = nil;
    NSArray *cams = [LCDigitalCamera autodetectCamerasStatus:&st];
    [gphotoStatus release];
    gphotoStatus = [st ?: @"No USB camera detected" copy];
    for (LCDigitalCamera *cam in cams) {
        LCPhotoSource *s = [[[LCPhotoSource alloc] initGPhotoSourceWithCamera:cam] autorelease];
        [s reloadItems];
        [importEngine annotateItemsWithImportStatus:[s items]];
        [gphotoSources addObject:s];
    }
}

- (void)addFolderSourcePath:(NSString *)path select:(BOOL)selectNow {
    NSString *std = [path stringByStandardizingPath];
    for (LCPhotoSource *existing in folderSources) {
        if ([[existing rootPath] isEqualToString:std]) {
            [existing reloadItems];
            [importEngine annotateItemsWithImportStatus:[existing items]];
            if (selectNow) [self selectSource:existing];
            return;
        }
    }
    NSString *label = [[std lastPathComponent] isEqualToString:@"lumen-camera-card"]
        ? @"EOS_DIGITAL (SD)" : [std lastPathComponent];
    LCPhotoSource *src = [[[LCPhotoSource alloc] initFolderSourceNamed:label
                                                                  path:std
                                                                  kind:LCSourceKindFolder] autorelease];
    [src reloadItems];
    [importEngine annotateItemsWithImportStatus:[src items]];
    [folderSources addObject:src];
    if (selectNow || !activeSource) {
        [self selectSource:src];
    }
}

- (void)layoutViews {
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);

    [inspToggleBtn setFrame:NSMakeRect(w - 46, 14, 32, 32)];
    [importBtn setFrame:NSMakeRect(w - 186, 14, 132, 32)];
    [destBtn setFrame:NSMakeRect(w - 314, 14, 120, 32)];
    [openFolderBtn setFrame:NSMakeRect(w - 446, 14, 124, 32)];

    [sidebarView setFrame:NSMakeRect(0, 0, kSidebarW, h)];
    CGFloat inspW = (inspectorVisible && viewMode != LCModeWebcam) ? kInspectorW : 0.0;
    [inspectorScroll setHidden:(inspW == 0.0)];

    CGFloat stageW = MAX(280.0, w - kSidebarW - inspW);
    [stageScroll setFrame:NSMakeRect(kSidebarW, kHeaderH, stageW, MAX(120.0, h - kHeaderH))];

    CGFloat contentW = NSWidth([[stageScroll contentView] bounds]);
    CGFloat docW = MAX(260.0, contentW > 10.0 ? contentW : (stageW - 18.0));
    CGFloat docH = [(LCStageView *)stageView preferredHeightForWidth:docW];
    [stageView setFrame:NSMakeRect(0, 0, docW, MAX(docH, NSHeight([[stageScroll contentView] bounds])))];
    CGFloat height = MAX(1, h - kHeaderH);
    [inspectorScroll setFrame:NSMakeRect(w - kInspectorW, kHeaderH, kInspectorW, height)];
    [inspectorScroll setHasVerticalScroller:height < 540];
    [inspectorView setFrame:NSMakeRect(0, 0, [inspectorScroll contentSize].width, MAX(540, height))];
}

- (void)windowDidResize:(NSNotification *)note {
    [self layoutViews];
    [self reloadUI];
}

- (void)setBanner:(NSString *)msg isError:(BOOL)err {
    [statusBanner release];
    statusBanner = [msg copy];
    statusIsError = err;
    [surface setNeedsDisplay:YES];
}

- (void)reloadUI {
    NSUInteger sel = [self selectedCount];
    BOOL canImport = (viewMode != LCModeWebcam && activeSource != importedSource && sel > 0);
    [(LCPillButton *)importBtn setEnabled:canImport];
    [(LCPillButton *)importBtn setLabel:sel > 0
        ? [NSString stringWithFormat:@"Import (%lu)", (unsigned long)sel]
        : @"Import Selected"];
    [(LCPillButton *)inspToggleBtn setToggled:inspectorVisible];

    [self layoutViews];
    [surface setNeedsDisplay:YES];
    [sidebarView setNeedsDisplay:YES];
    [stageView setNeedsDisplay:YES];
    [inspectorView setNeedsDisplay:YES];
}

// ============================================================================
// Actions
// ============================================================================

- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    BOOL isDir = NO;
    if ([[NSFileManager defaultManager] fileExistsAtPath:filename isDirectory:&isDir]) {
        NSString *dir = isDir ? filename : [filename stringByDeletingLastPathComponent];
        [self addFolderSourcePath:dir select:YES];
        if (!isDir) {
            for (LCPhotoItem *it in [activeSource items]) {
                if ([[it sourcePath] isEqualToString:[filename stringByStandardizingPath]]) {
                    [self focusItem:it];
                    [self setViewMode:LCModeLoupe];
                    break;
                }
            }
        }
        return YES;
    }
    return NO;
}

- (void)selectSource:(LCPhotoSource *)source {
    if (!source) return;
    [source retain];
    [activeSource release];
    activeSource = source;
    if (viewMode == LCModeWebcam) viewMode = LCModeGrid;
    [importEngine annotateItemsWithImportStatus:[activeSource items]];
    NSArray *vis = [self visibleItems];
    if ([vis count] > 0 && (!focusedItem || ![vis containsObject:focusedItem])) {
        [self focusItem:[vis objectAtIndex:0]];
    }
    [self reloadUI];
}

- (void)selectImportedLibrary:(id)sender {
    [importedSource reloadItems];
    for (LCPhotoItem *it in [importedSource items]) [it setImported:YES];
    [self selectSource:importedSource];
}

- (void)selectWebcamView:(id)sender {
    viewMode = LCModeWebcam;
    [self reloadUI];
}

- (void)openFolderPanel:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:NO];
    [panel setCanChooseDirectories:YES];
    [panel setTitle:@"Open Removable Card or Photo Folder"];
    if ([panel runModal] == NSOKButton) {
        [self addFolderSourcePath:[panel filename] select:YES];
        [self setBanner:[NSString stringWithFormat:@"Opened %@ (read-only source)",
            [[panel filename] lastPathComponent]] isError:NO];
        [self reloadUI];
    }
}

- (void)chooseDestinationPanel:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:NO];
    [panel setCanChooseDirectories:YES];
    [panel setTitle:@"Choose Import Destination Folder"];
    if ([panel runModal] == NSOKButton) {
        NSString *dest = [panel filename];
        [importEngine setDestinationDirectory:dest];
        [importedSource release];
        importedSource = [[LCPhotoSource alloc] initFolderSourceNamed:@"Imported Photos"
                                                                 path:dest
                                                                 kind:LCSourceKindImported];
        [importedSource reloadItems];
        for (LCPhotoSource *s in folderSources) [importEngine annotateItemsWithImportStatus:[s items]];
        [self setBanner:[NSString stringWithFormat:@"Import destination set to %@", [dest lastPathComponent]]
                isError:NO];
        [self reloadUI];
    }
}

- (void)rescanSources:(id)sender {
    [importEngine refreshImportedIndex];
    for (LCPhotoSource *s in folderSources) {
        [s reloadItems];
        [importEngine annotateItemsWithImportStatus:[s items]];
    }
    [self rescanGPhotoOnly];
    [importedSource reloadItems];
    [self setBanner:@"Sources rescanned" isError:NO];
    [self reloadUI];
}

- (void)setViewMode:(LCViewMode)mode {
    viewMode = mode;
    if (mode == LCModeLoupe && !focusedItem) {
        NSArray *vis = [self visibleItems];
        if ([vis count] > 0) [self focusItem:[vis objectAtIndex:0]];
    }
    [self reloadUI];
}

- (void)setFilterMode:(LCFilterMode)mode {
    filterMode = mode;
    NSArray *vis = [self visibleItems];
    if ([vis count] > 0 && (!focusedItem || ![vis containsObject:focusedItem])) {
        [self focusItem:[vis objectAtIndex:0]];
    }
    [self reloadUI];
}

- (void)toggleInspector:(id)sender {
    inspectorVisible = !inspectorVisible;
    [self reloadUI];
}

- (void)focusItem:(LCPhotoItem *)item {
    [item retain];
    [focusedItem release];
    focusedItem = item;
    [stageView setNeedsDisplay:YES];
    [inspectorView setNeedsDisplay:YES];
}

- (void)toggleSelectionForItem:(LCPhotoItem *)item {
    if (!item) return;
    [item setSelected:![item isSelected]];
    [self reloadUI];
}

- (void)selectAllVisible:(id)sender {
    for (LCPhotoItem *it in [self visibleItems]) [it setSelected:YES];
    [self reloadUI];
}

- (void)selectNewOnly:(id)sender {
    for (LCPhotoItem *it in [self visibleItems]) [it setSelected:![it isImported]];
    [self reloadUI];
}

- (void)clearSelection:(id)sender {
    for (LCPhotoItem *it in [activeSource items]) [it setSelected:NO];
    [self reloadUI];
}

- (void)previousPhoto:(id)sender {
    NSArray *vis = [self visibleItems];
    if (![vis count]) return;
    NSUInteger idx = focusedItem ? [vis indexOfObject:focusedItem] : 0;
    if (idx == NSNotFound || idx == 0) idx = [vis count] - 1;
    else idx--;
    [self focusItem:[vis objectAtIndex:idx]];
}

- (void)nextPhoto:(id)sender {
    NSArray *vis = [self visibleItems];
    if (![vis count]) return;
    NSUInteger idx = focusedItem ? [vis indexOfObject:focusedItem] : 0;
    if (idx == NSNotFound || idx + 1 >= [vis count]) idx = 0;
    else idx++;
    [self focusItem:[vis objectAtIndex:idx]];
}

- (void)performImportOnArray:(NSArray *)toImport {
    if (![toImport count]) {
        [self setBanner:@"Select one or more photos to import" isError:NO];
        return;
    }
    LCImportResult *res = [importEngine importItems:toImport];
    [importedSource reloadItems];
    for (LCPhotoItem *it in [importedSource items]) [it setImported:YES];
    for (LCPhotoSource *s in folderSources) [importEngine annotateItemsWithImportStatus:[s items]];
    [self setBanner:[res summaryMessage] isError:([res failedCount] > 0 && [res importedCount] == 0)];
    [self reloadUI];
}

- (void)importSelected:(id)sender {
    NSMutableArray *list = [NSMutableArray array];
    for (LCPhotoItem *it in [activeSource items]) {
        if ([it isSelected]) [list addObject:it];
    }
    [self performImportOnArray:list];
}

- (void)importAllNew:(id)sender {
    NSMutableArray *list = [NSMutableArray array];
    for (LCPhotoItem *it in [activeSource items]) {
        if (![it isImported]) [list addObject:it];
    }
    [self performImportOnArray:list];
}

- (void)importFocusedPhoto:(id)sender {
    if (focusedItem) {
        [self performImportOnArray:[NSArray arrayWithObject:focusedItem]];
    }
}

- (void)toggleOrganizeByDate:(id)sender {
    [importEngine setOrganizeByDate:![importEngine organizeByDate]];
    [sidebarView setNeedsDisplay:YES];
}

- (void)toggleSkipDuplicates:(id)sender {
    [importEngine setSkipDuplicates:![importEngine skipDuplicates]];
    [sidebarView setNeedsDisplay:YES];
}

// Explicit Opt-In Webcam Actions
- (void)activateWebcam:(id)sender {
    NSString *err = nil;
    if ([webcam activateWithUserConsentError:&err]) {
        [self setBanner:[webcam statusMessage] isError:NO];
    } else {
        [self setBanner:err ?: @"Webcam unavailable" isError:YES];
    }
    [self reloadUI];
}

- (void)deactivateWebcam:(id)sender {
    [webcam deactivate];
    [lastWebcamFrame release];
    lastWebcamFrame = nil;
    [self setBanner:@"Webcam deactivated" isError:NO];
    [self reloadUI];
}

- (void)captureWebcamStill:(id)sender {
    NSString *destDir = [importEngine destinationDirectory];
    [[NSFileManager defaultManager] createDirectoryAtPath:destDir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    NSString *fname = [NSString stringWithFormat:@"WEBCAM_%ld.jpg", (long)time(NULL)];
    NSString *outPath = [destDir stringByAppendingPathComponent:fname];
    NSString *err = nil;
    NSImage *img = [webcam captureFrameImageAndSaveJPEGTo:outPath error:&err];
    if (img) {
        [img retain];
        [lastWebcamFrame release];
        lastWebcamFrame = img;
        [importedSource reloadItems];
        [self setBanner:[NSString stringWithFormat:@"Saved capture %@", fname] isError:NO];
    } else {
        [self setBanner:err ?: @"Capture failed" isError:YES];
    }
    [self reloadUI];
}

// Accessors
- (NSArray *)folderSources { return folderSources; }
- (NSArray *)gphotoSources { return gphotoSources; }
- (LCPhotoSource *)importedSource { return importedSource; }
- (LCPhotoSource *)activeSource { return activeSource; }
- (NSString *)gphotoStatus { return gphotoStatus; }
- (LCImportEngine *)importEngine { return importEngine; }
- (LCWebcamController *)webcam { return webcam; }
- (NSImage *)lastWebcamFrame { return lastWebcamFrame; }
- (LCViewMode)viewMode { return viewMode; }
- (LCFilterMode)filterMode { return filterMode; }
- (BOOL)isInspectorVisible { return inspectorVisible; }
- (LCPhotoItem *)focusedItem { return focusedItem; }

- (NSArray *)visibleItems {
    NSArray *all = [activeSource items] ?: [NSArray array];
    if (filterMode == LCFilterAll) return all;
    NSMutableArray *out = [NSMutableArray array];
    for (LCPhotoItem *it in all) {
        if (filterMode == LCFilterNewOnly && ![it isImported]) [out addObject:it];
        else if (filterMode == LCFilterImportedOnly && [it isImported]) [out addObject:it];
    }
    return out;
}

- (NSUInteger)selectedCount {
    NSUInteger n = 0;
    for (LCPhotoItem *it in [activeSource items]) {
        if ([it isSelected]) n++;
    }
    return n;
}

- (unsigned long long)selectedBytes {
    unsigned long long b = 0;
    for (LCPhotoItem *it in [activeSource items]) {
        if ([it isSelected]) b += [it fileSize];
    }
    return b;
}

- (NSString *)statusBanner { return statusBanner; }
- (BOOL)statusIsError { return statusIsError; }

@end
