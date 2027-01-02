// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenPrivate.h"
#import "LPViews.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenChoice.h"
#import "../kit/LumenFormats.h"
#import "../kit/LumenTabStrip.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenTransition.inc"
#import "../kit/LumenClipboard.h"
#import "../kit/LumenCheckpoint.inc"
#import "../kit/LumenVersions.inc"
#include <objc/runtime.h>
#include <sys/file.h>
#import "../kit/LumenUtility.inc"
#import "../kit/LumenViewport.h"
#import "../kit/LumenNavigation.h"
#import "../kit/LumenForm.inc"
#import "../kit/LumenProgress.inc"
#define LUMEN_PRINT_EXTERNAL_PROGRESS 1
#import "../kit/LumenPrint.inc"
#import "../kit/LumenLoad.inc"
#import "../kit/LumenPaneDivider.inc"
#import "../kit/LumenRecents.h"
#import "../kit/LumenTask.h"
#import <GNUstepGUI/GSTheme.h>
#include <math.h>
#include <stdlib.h>

static inline BOOL LPRTL(NSView *v) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenRightToLeft"] ||
        (v && [v userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft);
}

// Chrome follows the live palette. Paper and annotation pigments stay literal.
#define kHeaderBg LMPaletteCurrent().headerBg
#define kSubbarBg LMPaletteCurrent().windowBg
#define kSidebarBg LMPaletteCurrent().sidebarBg
#define kCanvasBg LMPaletteCurrent().segmentedBg
#define kInspectorBg LMPaletteCurrent().controlBg
#define kWhite 0xffffff
#define kHair LMPaletteCurrent().border
#define kInk LMPaletteCurrent().ink
#define kMuted LMPaletteCurrent().mutedStrong
#define kAccent LMPaletteCurrent().accentText
#define kAccentSoft LMPaletteCurrent().accentSoft
#define kDanger LMPaletteCurrent().critical

enum {
    kHeaderH = LMSizeHeader * 2, kMarkupBarH = LMSizeHeader, kCropBarH = LMSizeHeader,
    kFooterH = LMSizePanel + LMSpace1, kSidebarW = LMLayoutNavigationInitial,
    kInspectorW = LMLayoutInspector
};

static void paint(NSRect r, unsigned hex, CGFloat radius) {
    [LMRawColor(hex) setFill];
    if (radius) [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
    else NSRectFill(r);
}

static const int kMarkupSwatches[] = {
    0xef4444, // Red
    0xf59e0b, // Amber
    0x16a34a, // Green
    0x2563eb, // Blue
    0x7c3aed, // Purple
    0x1e293b  // Slate Ink
};
static const NSUInteger kMarkupSwatchCount = sizeof(kMarkupSwatches) / sizeof(kMarkupSwatches[0]);

static void drawRoundedStroke(NSRect r, CGFloat radius, int hex, CGFloat lineW) {
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius];
    [p setLineWidth:lineW];
    [LMRawColor(hex) setStroke];
    [p stroke];
}

static CGFloat clipHeight(NSView *documentView) {
    NSScrollView *scroll = [documentView enclosingScrollView];
    return scroll ? NSHeight([[scroll contentView] bounds]) : 0;
}

// Three-quarter circle ending in a solid arrowhead, in a 16 pt flipped box.
// Uses the current stroke and fill color.
static void drawRotateArrow(CGFloat x, CGFloat y, BOOL right, CGFloat lw) {
    const CGFloat radius = 5.4, side = right ? 1.0 : -1.0;
    NSPoint c = NSMakePoint(x + 8.0, y + 8.5);
    NSBezierPath *arc = [NSBezierPath bezierPath];
    [arc setLineWidth:lw];
    [arc setLineCapStyle:NSRoundLineCapStyle];
    [arc appendBezierPathWithArcWithCenter:c radius:radius
                                startAngle:right ? 30.0 : 150.0
                                  endAngle:right ? 310.0 : 230.0
                                 clockwise:!right];
    [arc stroke];

    CGFloat a = 310.0 * M_PI / 180.0;
    CGFloat ex = cos(a) * radius, ey = sin(a) * radius;
    CGFloat tx = -sin(a), ty = cos(a);
    NSBezierPath *head = [NSBezierPath bezierPath];
    [head moveToPoint:NSMakePoint(c.x + side * (ex + tx * 3.8), c.y + ey + ty * 3.8)];
    [head lineToPoint:NSMakePoint(c.x + side * (ex - tx * 0.8 + ty * 3.2), c.y + ey - ty * 0.8 - tx * 3.2)];
    [head lineToPoint:NSMakePoint(c.x + side * (ex - tx * 0.8 - ty * 3.2), c.y + ey - ty * 0.8 + tx * 3.2)];
    [head closePath];
    [head fill];
}

static void drawLPGlyph(LPGlyph g, CGFloat x, CGFloat y, int hex, CGFloat lw, BOOL rtl) {
    if (g == LPGlyphNone) return;
    [LMRawColor(hex) setStroke];
    [LMRawColor(hex) setFill];
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:lw];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];

    switch (g) {
        case LPGlyphSidebar:
            LMDrawIcon(LMIconSidebarLeading, NSMakeRect(x, y, 16, 16), LMRawColor(hex), rtl);
            break;
        case LPGlyphZoomOut: {
            [p moveToPoint:NSMakePoint(x + 3, y + 8)];
            [p lineToPoint:NSMakePoint(x + 13, y + 8)];
            [p stroke];
            break;
        }
        case LPGlyphZoomIn: {
            [p moveToPoint:NSMakePoint(x + 3, y + 8)];
            [p lineToPoint:NSMakePoint(x + 13, y + 8)];
            [p moveToPoint:NSMakePoint(x + 8, y + 3)];
            [p lineToPoint:NSMakePoint(x + 8, y + 13)];
            [p stroke];
            break;
        }
        case LPGlyphFit: {
            [p moveToPoint:NSMakePoint(x + 2, y + 6)];
            [p lineToPoint:NSMakePoint(x + 2, y + 2)];
            [p lineToPoint:NSMakePoint(x + 6, y + 2)];
            [p moveToPoint:NSMakePoint(x + 10, y + 2)];
            [p lineToPoint:NSMakePoint(x + 14, y + 2)];
            [p lineToPoint:NSMakePoint(x + 14, y + 6)];
            [p moveToPoint:NSMakePoint(x + 14, y + 10)];
            [p lineToPoint:NSMakePoint(x + 14, y + 14)];
            [p lineToPoint:NSMakePoint(x + 10, y + 14)];
            [p moveToPoint:NSMakePoint(x + 6, y + 14)];
            [p lineToPoint:NSMakePoint(x + 2, y + 14)];
            [p lineToPoint:NSMakePoint(x + 2, y + 10)];
            [p stroke];
            break;
        }
        case LPGlyphRotateLeft:
            drawRotateArrow(x, y, NO, lw);
            break;
        case LPGlyphRotateRight:
            drawRotateArrow(x, y, YES, lw);
            break;
        case LPGlyphCrop: {
            [p moveToPoint:NSMakePoint(x + 4, y + 1.5)];
            [p lineToPoint:NSMakePoint(x + 4, y + 12)];
            [p lineToPoint:NSMakePoint(x + 14.5, y + 12)];
            [p moveToPoint:NSMakePoint(x + 1.5, y + 4)];
            [p lineToPoint:NSMakePoint(x + 12, y + 4)];
            [p lineToPoint:NSMakePoint(x + 12, y + 14.5)];
            [p stroke];
            break;
        }
        case LPGlyphMarkup: {
            [p moveToPoint:NSMakePoint(x + 3, y + 13)];
            [p lineToPoint:NSMakePoint(x + 11.5, y + 4.5)];
            [p lineToPoint:NSMakePoint(x + 13.5, y + 6.5)];
            [p lineToPoint:NSMakePoint(x + 5, y + 15)];
            [p closePath];
            [p stroke];
            break;
        }
        case LPGlyphInspector: {
            [p appendBezierPathWithOvalInRect:NSMakeRect(x + 1.5, y + 1.5, 13, 13)];
            [p moveToPoint:NSMakePoint(x + 8, y + 7.2)];
            [p lineToPoint:NSMakePoint(x + 8, y + 11.8)];
            [p stroke];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x + 7.1, y + 4.2, 1.8, 1.8)] fill];
            break;
        }
        case LPGlyphExport: {
            [p moveToPoint:NSMakePoint(x + 8, y + 10.5)];
            [p lineToPoint:NSMakePoint(x + 8, y + 2.5)];
            [p moveToPoint:NSMakePoint(x + 4.8, y + 5.7)];
            [p lineToPoint:NSMakePoint(x + 8, y + 2.5)];
            [p lineToPoint:NSMakePoint(x + 11.2, y + 5.7)];
            [p moveToPoint:NSMakePoint(x + 2.5, y + 9.5)];
            [p lineToPoint:NSMakePoint(x + 2.5, y + 13.5)];
            [p lineToPoint:NSMakePoint(x + 13.5, y + 13.5)];
            [p lineToPoint:NSMakePoint(x + 13.5, y + 9.5)];
            [p stroke];
            break;
        }
        case LPGlyphOpen: {
            [p moveToPoint:NSMakePoint(x + 2, y + 4)];
            [p lineToPoint:NSMakePoint(x + 6.2, y + 4)];
            [p lineToPoint:NSMakePoint(x + 7.8, y + 6)];
            [p lineToPoint:NSMakePoint(x + 14, y + 6)];
            [p lineToPoint:NSMakePoint(x + 14, y + 13)];
            [p lineToPoint:NSMakePoint(x + 2, y + 13)];
            [p closePath];
            [p stroke];
            break;
        }
        case LPGlyphPrev: {
            [p moveToPoint:NSMakePoint(x + 10, y + 3.5)];
            [p lineToPoint:NSMakePoint(x + 5.5, y + 8)];
            [p lineToPoint:NSMakePoint(x + 10, y + 12.5)];
            [p stroke];
            break;
        }
        case LPGlyphNext: {
            [p moveToPoint:NSMakePoint(x + 6, y + 3.5)];
            [p lineToPoint:NSMakePoint(x + 10.5, y + 8)];
            [p lineToPoint:NSMakePoint(x + 6, y + 12.5)];
            [p stroke];
            break;
        }
        case LPGlyphUndo: {
            [p moveToPoint:NSMakePoint(x + 5.5, y + 3.5)];
            [p lineToPoint:NSMakePoint(x + 2.5, y + 6.5)];
            [p lineToPoint:NSMakePoint(x + 5.5, y + 9.5)];
            [p moveToPoint:NSMakePoint(x + 3, y + 6.5)];
            [p lineToPoint:NSMakePoint(x + 10.5, y + 6.5)];
            [p appendBezierPathWithArcWithCenter:NSMakePoint(x + 10.5, y + 9.5) radius:3.0 startAngle:270 endAngle:90 clockwise:NO];
            [p stroke];
            break;
        }
        case LPGlyphTrash: {
            [p moveToPoint:NSMakePoint(x + 3, y + 4.5)];
            [p lineToPoint:NSMakePoint(x + 13, y + 4.5)];
            [p moveToPoint:NSMakePoint(x + 6, y + 4.5)];
            [p lineToPoint:NSMakePoint(x + 6, y + 2.5)];
            [p lineToPoint:NSMakePoint(x + 10, y + 2.5)];
            [p lineToPoint:NSMakePoint(x + 10, y + 4.5)];
            [p appendBezierPathWithRoundedRect:NSMakeRect(x + 4.2, y + 4.5, 7.6, 9.0) xRadius:1 yRadius:1];
            [p stroke];
            break;
        }
        case LPGlyphSelect: {
            [p moveToPoint:NSMakePoint(x + 4, y + 2.5)];
            [p lineToPoint:NSMakePoint(x + 4, y + 13)];
            [p lineToPoint:NSMakePoint(x + 7.2, y + 10.2)];
            [p lineToPoint:NSMakePoint(x + 12, y + 10.2)];
            [p closePath];
            [p stroke];
            break;
        }
        case LPGlyphHighlight: {
            [p appendBezierPathWithRoundedRect:NSMakeRect(x + 2, y + 5, 12, 6) xRadius:2 yRadius:2];
            [p stroke];
            break;
        }
        case LPGlyphRect: {
            [p appendBezierPathWithRoundedRect:NSMakeRect(x + 2.5, y + 3.5, 11, 9) xRadius:1.5 yRadius:1.5];
            [p stroke];
            break;
        }
        case LPGlyphEllipse: {
            [p appendBezierPathWithOvalInRect:NSMakeRect(x + 2, y + 3.5, 12, 9)];
            [p stroke];
            break;
        }
        case LPGlyphArrow: {
            [p moveToPoint:NSMakePoint(x + 3, y + 13)];
            [p lineToPoint:NSMakePoint(x + 13, y + 3)];
            [p moveToPoint:NSMakePoint(x + 7.5, y + 3)];
            [p lineToPoint:NSMakePoint(x + 13, y + 3)];
            [p lineToPoint:NSMakePoint(x + 13, y + 8.5)];
            [p stroke];
            break;
        }
        case LPGlyphText: {
            [p moveToPoint:NSMakePoint(x + 3, y + 3.5)];
            [p lineToPoint:NSMakePoint(x + 13, y + 3.5)];
            [p moveToPoint:NSMakePoint(x + 8, y + 3.5)];
            [p lineToPoint:NSMakePoint(x + 8, y + 13.5)];
            [p stroke];
            break;
        }
        case LPGlyphNote: {
            [p appendBezierPathWithRoundedRect:NSMakeRect(x + 2.5, y + 2.5, 11, 11) xRadius:2 yRadius:2];
            [p moveToPoint:NSMakePoint(x + 5, y + 6)];
            [p lineToPoint:NSMakePoint(x + 11, y + 6)];
            [p moveToPoint:NSMakePoint(x + 5, y + 9.5)];
            [p lineToPoint:NSMakePoint(x + 9.5, y + 9.5)];
            [p stroke];
            break;
        }
        case LPGlyphPen: {
            [p moveToPoint:NSMakePoint(x + 2.5, y + 11.5)];
            [p curveToPoint:NSMakePoint(x + 13.5, y + 5.5)
              controlPoint1:NSMakePoint(x + 5.5, y + 3.5)
              controlPoint2:NSMakePoint(x + 10.5, y + 13.5)];
            [p stroke];
            break;
        }
        case LPGlyphFlipH: {
            [p moveToPoint:NSMakePoint(x + 8, y + 2)];
            [p lineToPoint:NSMakePoint(x + 8, y + 14)];
            [p moveToPoint:NSMakePoint(x + 2.5, y + 8)];
            [p lineToPoint:NSMakePoint(x + 6, y + 4.5)];
            [p lineToPoint:NSMakePoint(x + 6, y + 11.5)];
            [p closePath];
            [p moveToPoint:NSMakePoint(x + 13.5, y + 8)];
            [p lineToPoint:NSMakePoint(x + 10, y + 4.5)];
            [p lineToPoint:NSMakePoint(x + 10, y + 11.5)];
            [p closePath];
            [p stroke];
            break;
        }
        case LPGlyphFlipV: {
            [p moveToPoint:NSMakePoint(x + 2, y + 8)];
            [p lineToPoint:NSMakePoint(x + 14, y + 8)];
            [p moveToPoint:NSMakePoint(x + 8, y + 2.5)];
            [p lineToPoint:NSMakePoint(x + 4.5, y + 6)];
            [p lineToPoint:NSMakePoint(x + 11.5, y + 6)];
            [p closePath];
            [p moveToPoint:NSMakePoint(x + 8, y + 13.5)];
            [p lineToPoint:NSMakePoint(x + 4.5, y + 10)];
            [p lineToPoint:NSMakePoint(x + 11.5, y + 10)];
            [p closePath];
            [p stroke];
            break;
        }
        default:
            break;
    }
}

// --- LPPillButton ---

@implementation LPPillButton

- (id)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        [self setBordered:NO];
        [self setButtonType:NSMomentaryChangeButton];
        kind = LPBtnSecondary;
        glyph = LPGlyphNone;
        drawsSelectedBackground = YES;
        swatchHex = -1;
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (NSString *)accessibilityLabel { return [self toolTip] ?: [self title]; }
- (BOOL)accessibilitySelected { return activeState; }
- (void)setButtonKind:(LPButtonKind)k { kind = k; [self setNeedsDisplay:YES]; }
- (void)setGlyph:(LPGlyph)g { glyph = g; [self setNeedsDisplay:YES]; }
- (void)setActiveState:(BOOL)active { activeState = active; [self setNeedsDisplay:YES]; }
- (void)setDrawsSelectedBackground:(BOOL)flag { drawsSelectedBackground = flag; [self setNeedsDisplay:YES]; }
- (void)setSwatchHex:(int)hex { swatchHex = hex; [self setNeedsDisplay:YES]; }
- (void)setPeerGroup:(NSArray *)peers { peerGroup = peers; }
- (void)acknowledge {
    if ([self isEnabled] && ![self isHiddenOrHasHiddenAncestor]) {
        LMControlActivate(&motion, self);
    }
}
- (double)pressProgress { return motion.press.value; }
- (double)washProgress { return motion.wash.value; }

- (void)keyDown:(NSEvent *)event {
    if (peerGroup && [peerGroup count] > 1) {
        NSString *s = [event charactersIgnoringModifiers];
        unichar ch = [s length] ? [s characterAtIndex:0] : 0;
        NSInteger delta = (ch == NSLeftArrowFunctionKey || ch == NSUpArrowFunctionKey) ? -1
                        : ((ch == NSRightArrowFunctionKey || ch == NSDownArrowFunctionKey) ? 1 : 0);
        if (delta != 0) {
            if ((ch == NSLeftArrowFunctionKey || ch == NSRightArrowFunctionKey) && LPRTL(self)) {
                delta = -delta;
            }
            NSUInteger idx = [peerGroup indexOfObjectIdenticalTo:self];
            if (idx != NSNotFound) {
                NSUInteger count = [peerGroup count];
                for (NSUInteger step = 1; step < count; step++) {
                    NSUInteger nextIdx = (idx + count + (NSUInteger)((NSInteger)step * delta + (NSInteger)count * 2)) % count;
                    LPPillButton *candidate = [peerGroup objectAtIndex:nextIdx];
                    if ([candidate isEnabled] && ![candidate isHiddenOrHasHiddenAncestor]) {
                        [[self window] makeFirstResponder:candidate];
                        [candidate accessibilityPerformPress];
                        return;
                    }
                }
            }
        }
    }
    [super keyDown:event];
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    BOOL enabled = [self isEnabled];
    LMPalette p = LMPaletteCurrent();
    BOOL pressed = held || [[self cell] isHighlighted];
    LMControlUpdate(&motion, self, enabled, hover, pressed, activeState);

    CGFloat press = MAX(0.0, motion.press.value);
    CGFloat pressClamped = MIN(1.0, press);
    CGFloat selProgress = MAX(0.0, MIN(1.0, motion.thumb.value));
    NSRect pill = NSInsetRect(b, LMStrokeFocus, LMStrokeFocus);
    if (NSIsEmptyRect(pill)) pill = b;

    CGFloat pillR = MIN((CGFloat)LMRadiusButton, MIN(NSWidth(pill), NSHeight(pill)) * 0.5);
    CGFloat restRadius = (drawsSelectedBackground && swatchHex < 0)
        ? LMInterpolateRadius(pillR, MIN(pillR, (CGFloat)LMRadiusControlSelected), selProgress)
        : pillR;
    CGFloat pressTarget = MIN(pillR, (CGFloat)LMRadiusButtonPressed);
    CGFloat pressRadius = (drawsSelectedBackground && swatchHex < 0)
        ? LMInterpolateRadius(pressTarget, LMRadiusControl, selProgress)
        : pressTarget;
    CGFloat radius = LMInterpolateRadius(restRadius, pressRadius, pressClamped);

    int fg = !enabled ? p.disabledText
           : activeState ? LMAccentForSurfaceText(p.accentText, p.accentSoft, p.dark)
           : p.ink;

    if (kind == LPBtnPrimary) {
        paint(pill, !enabled ? p.disabledButtonBg : p.accentFill, radius);
        if (!enabled) drawRoundedStroke(pill, radius, p.disabledButtonBorder, LMStrokeRule);
        else {
            fg = p.onAccent;
            if (motion.wash.value > 0.0) {
                [[[NSColor blackColor] colorWithAlphaComponent:motion.wash.value] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:radius yRadius:radius] fill];
            }
        }
    } else {
        if (enabled && kind == LPBtnDanger && !activeState) fg = p.critical;
        if (drawsSelectedBackground && swatchHex < 0 && selProgress > 0.001) {
            [[LMRawColor(p.accentSoft) colorWithAlphaComponent:selProgress] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:radius yRadius:radius] fill];
        }
        if (motion.wash.value > 0.0) {
            unsigned washHex = (enabled && kind == LPBtnDanger && !activeState) ? p.critical : p.ink;
            [[LMRawColor(washHex) colorWithAlphaComponent:motion.wash.value] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:radius yRadius:radius] fill];
        }
    }

    if ([[self window] firstResponder] == self && [[self window] isKeyWindow]) {
        if (kind == LPBtnPrimary) {
            drawRoundedStroke(NSInsetRect(b, 1, 1), radius + 1.0, p.ink, LMStrokeFocus);
        } else {
            drawRoundedStroke(pill, radius, p.accentFocus, LMStrokeFocus);
        }
    }

    CGFloat compressScale = MAX(0.85, MIN(1.04, 1.0 - LMSpringCompression * motion.press.value));

    if (swatchHex >= 0) {
        NSPoint c = NSMakePoint(NSMidX(b), NSMidY(b));
        if (selProgress > 0.01) {
            CGFloat ringSize = (18.0 + 4.0 * selProgress) * compressScale;
            CGFloat ringR = LMInterpolateRadius(ringSize * 0.5, 7.0 * compressScale, pressClamped);
            NSBezierPath *ringPath = [NSBezierPath bezierPathWithRoundedRect:
                NSMakeRect(c.x - ringSize * 0.5, c.y - ringSize * 0.5, ringSize, ringSize)
                xRadius:ringR yRadius:ringR];
            [ringPath setLineWidth:2.0];
            [[LMRawColor(p.ink) colorWithAlphaComponent:selProgress] setStroke];
            [ringPath stroke];
        }
        CGFloat dotSize = 16.0 * compressScale;
        CGFloat dotRadius = LMInterpolateRadius(dotSize * 0.5, 5.0 * compressScale, pressClamped);
        NSRect dotRect = NSMakeRect(c.x - dotSize * 0.5, c.y - dotSize * 0.5, dotSize, dotSize);
        paint(dotRect, swatchHex, dotRadius);
        if (LMContrastRatio(swatchHex, p.windowBg) < 3.0) {
            drawRoundedStroke(dotRect, dotRadius, p.outline, 1.0);
        }
        return;
    }

    NSString *title = [self title] ?: @"";
    BOOL hasTitle = [title length] > 0 && (glyph == LPGlyphNone || NSWidth(b) > LMSizeTarget);
    BOOL hasGlyph = (glyph != LPGlyphNone);

    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(12.0, (kind == LPBtnPrimary || activeState)), NSFontAttributeName,
        LMRawColor(fg), NSForegroundColorAttributeName, nil];
    NSSize ts = hasTitle ? [title sizeWithAttributes:attrs] : NSZeroSize;

    CGFloat contentW = (hasGlyph ? 16.0 : 0.0) + ((hasGlyph && hasTitle) ? 5.0 : 0.0) + ts.width;
    CGFloat startX = floor((NSWidth(b) - contentW) * 0.5);

    if (hasGlyph) {
        CGFloat gx = startX;
        CGFloat gy = floor((NSHeight(b) - 16.0) * 0.5);
        if (fabs(compressScale - 1.0) > 0.001) {
            [NSGraphicsContext saveGraphicsState];
            NSAffineTransform *xf = [NSAffineTransform transform];
            [xf translateXBy:gx + 8.0 yBy:gy + 8.0];
            [xf scaleBy:compressScale];
            [xf translateXBy:-(gx + 8.0) yBy:-(gy + 8.0)];
            [xf concat];
            drawLPGlyph(glyph, gx, gy, fg, 1.5, LPRTL(self));
            [NSGraphicsContext restoreGraphicsState];
        } else {
            drawLPGlyph(glyph, gx, gy, fg, 1.5, LPRTL(self));
        }
        startX += 21.0;
    }
    if (hasTitle) {
        CGFloat ty = floor((NSHeight(b) - ts.height) * 0.5) - 0.5;
        [LMFit(title, MAX(8.0, NSWidth(b) - startX - 6.0), attrs)
            drawInRect:NSMakeRect(startX, ty, NSWidth(b) - startX - 4.0, ts.height + 4.0)
        withAttributes:attrs];
    }
}

@end

// --- LPToolSelectionMark ---

@implementation LPToolSelectionMark

- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (NSRect)destinationRect { return destination; }
- (BOOL)isAnimating { return spring.left.end != 0 || spring.right.end != 0; }

- (NSRect)displayedRect {
    if (!initialized || NSIsEmptyRect(destination)) return NSZeroRect;
    if (spring.left.end || spring.right.end) LMMarkAdvance(&spring, LMMotionNow());
    CGFloat left = round(spring.left.value);
    CGFloat right = round(spring.right.value);
    if (right < left) { CGFloat tmp = left; left = right; right = tmp; }
    return NSMakeRect(left, NSMinY(destination), MAX(0.0, right - left), NSHeight(destination));
}

- (void)selectRect:(NSRect)rect animated:(BOOL)animated {
    if (NSIsEmptyRect(rect)) return;
    BOOL snap = !animated || !initialized || NSIsEmptyRect(destination) || LMReducedMotion();
    destination = rect;
    initialized = YES;
    LMMarkEdges(&spring, NSMinX(rect), NSMaxX(rect), LMMotionNow(), snap);
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    if (!initialized || NSIsEmptyRect(destination)) return;
    if (LMMarkAdvance(&spring, LMMotionNow())) LMRequestFrame(self, &requested);
    NSRect r = [self displayedRect];
    NSRect pill = NSInsetRect(r, LMStrokeFocus, LMStrokeFocus);
    if (NSIsEmptyRect(pill)) return;
    LMPalette p = LMPaletteCurrent();
    CGFloat targetW = MAX(1.0, NSWidth(destination));
    CGFloat stretch = MAX(0.0, (NSWidth(r) - targetW) / targetW);
    CGFloat radius = LMInterpolateRadius(LMRadiusControlSelected, LMRadiusKey, MIN(1.0, stretch * 1.8));
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:radius yRadius:radius];
    [LMRawColor(p.accentSoft) setFill];
    [path fill];
    [[LMRawColor(p.accentBorder) colorWithAlphaComponent:0.36] setStroke];
    [path setLineWidth:LMStrokeRule];
    [path stroke];

    CGFloat barW = MIN(MAX(LMSpace4, round(NSWidth(pill) * 0.56)), MAX(0.0, NSWidth(pill) - LMSpace3));
    if (barW >= 4.0) {
        NSRect line = NSMakeRect(round(NSMidX(pill) - barW * 0.5),
                                 NSMaxY(pill) - LMStrokeFocus,
                                 barW, LMStrokeFocus);
        [LMRawColor(p.accentText) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:line xRadius:1.0 yRadius:1.0] fill];
    }
}

@end

// --- LPSubbarRevealView ---

@implementation LPSubbarRevealView

- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl crop:(BOOL)crop {
    self = [super initWithFrame:frame];
    if (self) {
        controller = ctrl;
        isCropBar = crop;
        fullHeight = LMSizeHeader;
    }
    return self;
}

- (void)setTargetOpen:(BOOL)open fullHeight:(CGFloat)targetH animated:(BOOL)animated now:(NSTimeInterval)now {
    fullHeight = MAX(1.0, targetH);
    double dest = open ? (double)fullHeight : 0.0;
    BOOL instant = !initialized || !animated || LMReducedMotion();
    initialized = YES;
    [self setAcceptingInput:open];
    LMSpringTargetSpatial(&heightSpring, dest, now, LMSpringSpatialDefault, 0.25, instant);
}

- (BOOL)advanceAt:(NSTimeInterval)now {
    return LMSpringAdvance(&heightSpring, now);
}

- (void)snapToTarget {
    NSTimeInterval now = LMMotionNow();
    LMSpringTargetSpatial(&heightSpring, heightSpring.destination, now, LMSpringSpatialDefault, 0.25, YES);
}

- (CGFloat)currentHeight {
    return MAX(0.0, round(heightSpring.value));
}

- (CGFloat)targetHeight {
    return MAX(0.0, round(heightSpring.destination));
}

- (double)currentVelocity {
    return heightSpring.velocity;
}

- (BOOL)isAnimating {
    return heightSpring.end != 0;
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    if (NSIsEmptyRect(b)) return;
    CGFloat w = NSWidth(b);
    paint(b, isCropBar ? kAccentSoft : kSubbarBg, 0);
    if (isCropBar && w > 460 && controller) {
        LPDocumentCanvasView *cv = [controller canvasView];
        LPDocument *cdoc = [controller document];
        NSString *cropMsg = [cv hasPendingCrop]
            ? [NSString stringWithFormat:@"Keep %@. Press Return to crop.", [cdoc sizeText:[cv pendingCropDisplayRect].size]]
            : @"Drag over the part to keep.";
        NSRect msgBox = LMLogicalRect(NSMakeRect(0, 0, w, fullHeight), NSMakeRect(16, 16, w - 340, 20), LPRTL(self));
        LMLabel(cropMsg, msgBox.origin.x, msgBox.origin.y, msgBox.size.width, 12, YES, kAccent);
    }
    paint(NSMakeRect(0, NSMaxY(b) - 1, w, 1), kHair, 0);
}

@end

static LPPillButton *makePillBtn(NSView *parent, NSString *title, NSRect frame,
                                 LPButtonKind kind, LPGlyph glyph, id target, SEL action) {
    LPPillButton *b = [[[LPPillButton alloc] initWithFrame:frame] autorelease];
    [b setTitle:title];
    if ([title length]) [b setToolTip:title];
    [b setButtonKind:kind];
    [b setGlyph:glyph];
    [b setTarget:target];
    [b setAction:action];
    [parent addSubview:b];
    return b;
}

// --- LPSurfaceView ---

// “Budget.pdf” could not be opened, and what to do about it apart. A long name
// gives way in the middle. What happened to it does not.
NSString *LPTroubleHeading(NSString *trouble, CGFloat width, NSDictionary *look, NSString **advice) {
    NSUInteger name = NSMaxRange([trouble rangeOfString:@"”"]);
    if ([trouble rangeOfString:@"”"].location == NSNotFound) name = 0;
    NSRange stop = [trouble rangeOfString:@". " options:0 range:NSMakeRange(name, [trouble length] - name)];
    NSString *heading = stop.location == NSNotFound ? trouble : [trouble substringToIndex:stop.location];
    *advice = stop.location == NSNotFound ? nil : [trouble substringFromIndex:NSMaxRange(stop)];
    NSString *said = [heading substringFromIndex:name];
    for (NSUInteger half = name / 2; half > 4 && [heading sizeWithAttributes:look].width > width; half--) {
        NSUInteger head = NSMaxRange([trouble rangeOfComposedCharacterSequenceAtIndex:half - 1]);
        NSUInteger tail = [trouble rangeOfComposedCharacterSequenceAtIndex:name - half].location;
        if (head < tail) heading = [NSString stringWithFormat:@"%@…%@%@", [trouble substringToIndex:head],
            [trouble substringWithRange:NSMakeRange(tail, name - tail)], said];
    }
    return heading;
}

@implementation LPSurfaceView
- (void)resizePane:(LMPane)pane by:(CGFloat)delta finished:(BOOL)finished {
    [controller resizePane:pane by:delta finished:finished];
}

- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl {
    self = [super initWithFrame:frame];
    if (self) {
        controller = ctrl;
        [self registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    if (NSEqualSizes(oldSize, [self bounds].size)) return;
    [controller handleWindowResize];
}

- (NSDragOperation)draggingEntered:(id <NSDraggingInfo>)sender {
    NSPasteboard *pb = [sender draggingPasteboard];
    NSArray *files = [pb propertyListForType:NSFilenamesPboardType];
    if ([files isKindOfClass:[NSArray class]] && [files count] > 0) {
        NSString *first = [files objectAtIndex:0];
        if ([LPDocument isSupportedPath:first]) {
            dragHover = YES;
            [self setNeedsDisplay:YES];
            return NSDragOperationCopy;
        }
    }
    return NSDragOperationNone;
}

- (void)draggingExited:(id <NSDraggingInfo>)sender {
    dragHover = NO;
    [self setNeedsDisplay:YES];
}

- (BOOL)performDragOperation:(id <NSDraggingInfo>)sender {
    dragHover = NO;
    [self setNeedsDisplay:YES];
    NSPasteboard *pb = [sender draggingPasteboard];
    NSArray *files = [pb propertyListForType:NSFilenamesPboardType];
    if ([files isKindOfClass:[NSArray class]] && [files count] > 0) {
        BOOL opened = NO;
        for (NSString *file in files) if ([controller openChosen:file recordRecent:YES]) opened = YES;
        return opened;
    }
    return NO;
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    BOOL rtl = LPRTL(self);

    // Header background & toolbar row
    paint(NSMakeRect(0, 0, w, kHeaderH), kHeaderBg, 0);
    paint(NSMakeRect(0, LMSizeHeader, w, LMSizeHeader - 1), kInspectorBg, 0);
    paint(NSMakeRect(0, kHeaderH - 1, w, 1), kHair, 0);

    if (!LMHeaderClass()) {
        NSString *cap = [controller document] ? [[controller document] fileName] : @"Lumen Preview";
        NSRect capRect = LMLogicalRect(b, NSMakeRect(16, 14, MAX(32, w - 32), 20), rtl);
        LMLabel(cap, capRect.origin.x, capRect.origin.y, capRect.size.width, LMTypeActionSize, YES, kInk);
    }

    CGFloat addH = [controller additionalBarHeight];
    CGFloat findH = [controller revealedFindBarHeight];
    CGFloat tabH = MAX(0, addH - findH);
    if (tabH > 0) {
        paint(NSMakeRect(0, kHeaderH, w, tabH), kSubbarBg, 0);
        paint(NSMakeRect(0, kHeaderH + tabH - 1, w, 1), kHair, 0);
    }

    CGFloat y = kHeaderH + addH + [controller revealedMarkupBarHeight] + [controller revealedCropBarHeight];
    CGFloat bodyH = MAX(0, h - y - kFooterH);
    BOOL hasDoc = ([controller document] != nil);

    if (hasDoc) {
        if ([controller sidebarWidth]>0) {
            NSRect sideBg = LMLogicalRect(b, NSMakeRect(0, y, [controller sidebarWidth], bodyH), rtl);
            NSRect sideRule = LMLogicalRect(b, NSMakeRect([controller sidebarWidth] - 1, y, 1, bodyH), rtl);
            NSRect headRule = LMLogicalRect(b, NSMakeRect(0, y + 47, [controller sidebarWidth] - 1, 1), rtl);
            paint(sideBg, kSidebarBg, 0);
            paint(sideRule, kHair, 0);
            paint(headRule, kHair, 0);
        }
        if ([controller inspectorVisible] && w >= LMLayoutInspectorOverlayMin) {
            NSRect inspBg = LMLogicalRect(b, NSMakeRect(w - kInspectorW, y, kInspectorW, bodyH), rtl);
            NSRect inspRule = LMLogicalRect(b, NSMakeRect(w - kInspectorW, y, 1, bodyH), rtl);
            paint(inspBg, kInspectorBg, 0);
            paint(inspRule, kHair, 0);
        }
    } else if ([controller isLoadingDocument]) {
        // Calm surface while document decode is in flight — never flash empty card
        paint(NSMakeRect(0, y, w, bodyH), kCanvasBg, 0);
    } else {
        // Welcome empty canvas. A file that could not be opened says so here,
        // where it was expected, and not at the foot of the window.
        NSString *trouble = !dragHover && [controller bannerIsError] ? [controller bannerText] : nil;
        paint(NSMakeRect(0, y, w, bodyH), kCanvasBg, 0);
        CGFloat cardW = MIN(460,w-24), cardH = 260;
        NSRect card = NSMakeRect(floor((w - cardW) * 0.5), y + floor((bodyH - cardH) * 0.5) - 10, cardW, cardH);
        paint(card, kInspectorBg, 14);
        drawRoundedStroke(card, 14, dragHover ? kAccent : kHair, dragHover ? 2.5 : 1.0);

        NSRect badge = NSMakeRect(NSMidX(card) - 28, NSMinY(card) + 28, 56, 56);
        paint(badge, kAccentSoft, 14);
        if (trouble) LMDrawIcon(LMIconWarning, NSMakeRect(NSMidX(card) - 12, NSMinY(card) + 44, 24, 24), LMRawColor(kDanger), rtl);
        else drawLPGlyph(LPGlyphOpen, NSMidX(card) - 8, NSMinY(card) + 48, kAccent, 1.8, rtl);

        NSDictionary *tAttr = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(18, YES), NSFontAttributeName, LMRawColor(kInk), NSForegroundColorAttributeName, nil];
        NSString *heading = dragHover ? @"Drop Document to Open" : @"Lumen Preview", *advice = nil;
        if (trouble) heading = LMFit(LPTroubleHeading(trouble, cardW - 48, tAttr, &advice), cardW - 48, tAttr);
        NSSize hs = [heading sizeWithAttributes:tAttr];
        [heading drawAtPoint:NSMakePoint(NSMidX(card) - hs.width * 0.5, NSMinY(card) + 98) withAttributes:tAttr];

        NSDictionary *sAttr = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(12.5, NO), NSFontAttributeName, LMRawColor(kMuted), NSForegroundColorAttributeName, nil];
        NSMutableParagraphStyle *middle = [[NSMutableParagraphStyle new] autorelease];
        [middle setAlignment:NSCenterTextAlignment];
        [middle setMinimumLineHeight:22];
        NSMutableDictionary *lines = [NSMutableDictionary dictionaryWithDictionary:sAttr];
        [lines setObject:middle forKey:NSParagraphStyleAttributeName];
        [(trouble ? advice : @"Open an image or PDF to get started.\nOr drop a file here.")
            drawInRect:NSMakeRect(NSMinX(card) + 24, NSMinY(card) + 126, cardW - 48, 66) withAttributes:lines];
    }

    // Footer status bar
    CGFloat fy = h - kFooterH;
    paint(NSMakeRect(0, fy, w, kFooterH), kSubbarBg, 0);
    paint(NSMakeRect(0, fy, w, 1), kHair, 0);
    BOOL progressShown = ![[controller progressIndicator] isHidden];
    CGFloat textOffsetY = progressShown ? 6 : 11;

    if ([[controller bannerText] length] && !hasDoc && [controller bannerIsError]) return;
    if ([[controller bannerText] length]) {
        NSRect msgBox = LMLogicalRect(b, NSMakeRect(14, fy + textOffsetY, MAX(32, w - 116), 18), rtl);
        LMLabel([controller bannerText], msgBox.origin.x, msgBox.origin.y, msgBox.size.width,
                12.5, YES, [controller bannerIsError] ? kDanger : kInk);
        return;
    }
    LPDocument *doc = [controller document];
    if (doc) {
        NSUInteger cur = [controller currentPage];
        NSSize dsize = [doc displaySizeForPage:cur];
        LPPageState *st = [doc stateForPage:cur];
        NSString *leftInfo = [NSString stringWithFormat:@"%@  ·  %@%@%@%@",
            [doc fileName], [doc sizeText:dsize],
            (st && st->rotationDegrees) ? [NSString stringWithFormat:@"  ·  %ld°", (long)st->rotationDegrees] : @"",
            (st && st->hasCrop) ? @"  ·  Cropped" : @"",
            [doc isDirty] ? @"  ·  Modified" : @""];
        if (w >= 560 && !progressShown) {
            NSRect leftBox = LMLogicalRect(b, NSMakeRect(14, fy + 12, w * 0.5 - 116, 18), rtl);
            LMLabel(leftInfo, leftBox.origin.x, leftBox.origin.y, leftBox.size.width, 12, NO, kMuted);
        }

        NSString *pageInfo = [NSString stringWithFormat:@"Page %lu of %lu",
            (unsigned long)(cur + 1), (unsigned long)[doc pageCount]];
        NSDictionary *pAttr = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(11.5, YES), NSFontAttributeName, LMRawColor(kInk), NSForegroundColorAttributeName, nil];
        NSSize ps = [pageInfo sizeWithAttributes:pAttr];
        if ([doc pageCount] > 1 && !progressShown) {
            [pageInfo drawAtPoint:NSMakePoint(floor((w - ps.width) * 0.5), fy + 12) withAttributes:pAttr];
        }

        NSArray *matches = [controller searchMatches];
        NSString *rightInfo;
        if ([controller isSearchingPDF]) {
            rightInfo = ([matches count] > 0)
                ? [NSString stringWithFormat:@"Searching… (%lu found)  ·  %d%%",
                    (unsigned long)[matches count], (int)llround([controller zoomScale] * 100.0)]
                : [NSString stringWithFormat:@"Searching PDF…  ·  %d%%",
                    (int)llround([controller zoomScale] * 100.0)];
        } else if ([matches count] > 0) {
            rightInfo = [NSString stringWithFormat:@"Match %ld of %lu  ·  %d%%",
                (long)([controller currentMatchIndex] + 1),
                (unsigned long)[matches count],
                (int)llround([controller zoomScale] * 100.0)];
        } else {
            rightInfo = [NSString stringWithFormat:@"%@  ·  %d%%",
                [controller continuousScroll] ? @"Continuous" : @"Single Page",
                (int)llround([controller zoomScale] * 100.0)];
        }
        NSDictionary *rAttr = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(11.5, NO), NSFontAttributeName, LMRawColor(kMuted), NSForegroundColorAttributeName, nil];
        NSSize rs = [rightInfo sizeWithAttributes:rAttr];
        if ((w >= 560 || [doc pageCount] == 1) && !progressShown) {
            NSRect rightBox = LMLogicalRect(b, NSMakeRect(w - rs.width - 14, fy + 12, rs.width + 2, 18), rtl);
            [rightInfo drawAtPoint:NSMakePoint(rightBox.origin.x, fy + 12) withAttributes:rAttr];
        } else if (progressShown) {
            LMLabel([controller isSearchingPDF] ? rightInfo : leftInfo, 14, fy + 4, MAX(32, w - 128), 11.5, YES, kInk);
        }
    } else if ([controller isLoadingDocument]) {
        LMLabel(@"Opening document…", 14, fy + textOffsetY, w - 28, 11.5, YES, kInk);
    } else {
        LMLabel(@"Ready — Drop a PDF or image file anywhere in this window", 14, fy + 12, w - 28, 11.5, NO, kMuted);
    }

    if (dragHover && hasDoc) {
        drawRoundedStroke(NSInsetRect(b, 4, 4), 10, kAccent, 3.0);
    }
}

@end

// --- LPThumbnailListView ---

static const CGFloat kThumbCellH = 178.0;
static const CGFloat kOutlineRowH = LMSizeRow;

@implementation LPThumbnailListView

- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl {
    self = [super initWithFrame:frame];
    if (self) {
        controller = ctrl;
        hoverRow = -1;
        pressedRow = -1;
    }
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)resetCursorRects {
    [super resetCursorRects];
    if (listTracking) [self removeTrackingRect:listTracking];
    listTracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
    hoverRow = -1;
}

- (NSInteger)rowIndexAtPoint:(NSPoint)p {
    if (p.y < 8.0) return -1;
    CGFloat stride = showOutline ? kOutlineRowH : kThumbCellH;
    NSUInteger idx = (NSUInteger)((p.y - 8.0) / stride);
    return (idx < [rowIDs count]) ? (NSInteger)idx : -1;
}

- (void)mouseEntered:(NSEvent *)event {
    [self mouseMoved:event];
}

- (void)mouseExited:(NSEvent *)event {
    if (hoverRow != -1) {
        hoverRow = -1;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseMoved:(NSEvent *)event {
    if (![[self window] isKeyWindow] || LMWindowHasActiveSheet([self window]) ||
        !LMViewAcceptsPointerAtWindowPoint(self, [event locationInWindow])) {
        if (hoverRow != -1) { hoverRow = -1; [self setNeedsDisplay:YES]; }
        return;
    }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger r = [self rowIndexAtPoint:p];
    if (r != hoverRow) {
        hoverRow = r;
        [self setNeedsDisplay:YES];
    }
}

- (void)setShowOutline:(BOOL)outline {
    if (showOutline != outline) {
        markInitialized = NO;
        hoverRow = -1;
        pressedRow = -1;
    }
    showOutline = outline;
    [rowIDs release];
    rowIDs = nil;
    [self rebuildLayout];
    [self setNeedsDisplay:YES];
}

- (BOOL)showOutline { return showOutline; }

- (void)rebuildLayout {
    LPDocument *doc = [controller document];
    if (!rowIDs && doc) {
        NSUInteger count = showOutline ? [[doc outlineItems] count] : [doc pageCount];
        NSString *prefix = [[NSUUID UUID] UUIDString];
        NSMutableArray *ids = [NSMutableArray array];
        for (NSUInteger i=0;i<count;i++)
            [ids addObject:[NSString stringWithFormat:@"%@-%lu",prefix,(unsigned long)i]];
        rowIDs = [ids copy];
        focusRow = 0;
        markInitialized = NO;
    }
    CGFloat w = [[[self enclosingScrollView] contentView] bounds].size.width;
    CGFloat h = 200;
    if (doc) {
        if (showOutline) {
            NSUInteger cnt = [[doc outlineItems] count];
            h = MAX(200, 16 + cnt * kOutlineRowH);
        } else {
            h = MAX(200, 16 + [doc pageCount] * kThumbCellH);
        }
    }
    [self setFrame:NSMakeRect(0, 0, w, MAX(h, clipHeight(self)))];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LPRTL(self);
    paint(dirty, kSidebarBg, 0);
    LPDocument *doc = [controller document];
    if (!doc) return;

    CGFloat w = NSWidth([self bounds]);
    NSUInteger activePage = [controller currentPage];
    LMControlUpdate(&rowMotion, self, YES, hoverRow >= 0, pressedRow >= 0, NO);
    NSInteger washRow = (pressedRow >= 0) ? pressedRow : hoverRow;

    if (showOutline) {
        NSArray *items = [doc outlineItems];
        if ([items count] == 0) {
            LMLabel(@"No outline in document.", 16, 22, w - 32, 12, NO, kMuted);
            return;
        }
        NSInteger activeOutlineIdx = -1;
        for (NSUInteger i = 0; i < [items count]; i++) {
            LPOutlineItem *item = [items objectAtIndex:i];
            if (item->pageIndex == activePage) { activeOutlineIdx = (NSInteger)i; break; }
        }
        if (activeOutlineIdx >= 0) {
            CGFloat destY = 8 + activeOutlineIdx * kOutlineRowH + 8;
            NSTimeInterval now = LMMotionNow();
            BOOL snap = !markInitialized || LMReducedMotion();
            markInitialized = YES;
            LMSpringTargetSpatial(&markY, destY, now, LMSpringSpatialDefault, 0.25, snap);
            LMSpringTargetSpatial(&markH, 18.0, now, LMSpringSpatialDefault, 0.25, snap);
            if (LMSpringAdvance(&markY, now) | LMSpringAdvance(&markH, now)) {
                LMRequestFrame(self, &markRequested);
            }
        }
        for (NSUInteger i = 0; i < [items count]; i++) {
            LPOutlineItem *item = [items objectAtIndex:i];
            CGFloat ry = 8 + i * kOutlineRowH;
            NSRect rowRect = NSMakeRect(8, ry, w - 16, kOutlineRowH - 2);
            if (!NSIntersectsRect(rowRect, dirty)) continue;
            BOOL active = ((NSInteger)i == activeOutlineIdx);
            if (active) paint(rowRect, kAccentSoft, LMRadiusSelection);
            if ((NSInteger)i == washRow && rowMotion.wash.value > 0.0) {
                [[LMRawColor(p.ink) colorWithAlphaComponent:rowMotion.wash.value] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:rowRect xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
            }
            CGFloat indent = MIN(48.0, item->depth * 12.0);
            NSRect titleBox = LMLogicalRect([self bounds], NSMakeRect(18 + indent, ry + 7, MAX(24, w - 60 - indent), 20), rtl);
            NSRect numBox = LMLogicalRect([self bounds], NSMakeRect(w - 34, ry + 8, 22, 18), rtl);
            LMLabel(item->title, titleBox.origin.x, titleBox.origin.y, titleBox.size.width, 12, active, active ? kAccent : kInk);
            NSString *pnum = [NSString stringWithFormat:@"%lu", (unsigned long)(item->pageIndex + 1)];
            LMLabel(pnum, numBox.origin.x, numBox.origin.y, numBox.size.width, 11, NO, kMuted);
        }
        if (activeOutlineIdx >= 0 && markInitialized) {
            NSRect leadBar = LMLogicalRect([self bounds],
                NSMakeRect(8, round(markY.value), 3.0, MAX(8.0, round(markH.value))), rtl);
            paint(leadBar, kAccent, 1.5);
        }
        if ([[self window] firstResponder] == self && focusRow < [rowIDs count]) {
            drawRoundedStroke(NSInsetRect([self rowFrame:focusRow], 1, 1), LMRadiusControl, p.accentFocus, LMStrokeFocus);
        }
        return;
    }

    NSUInteger count = [doc pageCount];
    if (activePage < count) {
        CGFloat destY = 10 + activePage * kThumbCellH + 20;
        CGFloat destH = kThumbCellH - 50;
        NSTimeInterval now = LMMotionNow();
        BOOL snap = !markInitialized || LMReducedMotion();
        markInitialized = YES;
        LMSpringTargetSpatial(&markY, destY, now, LMSpringSpatialDefault, 0.25, snap);
        LMSpringTargetSpatial(&markH, destH, now, LMSpringSpatialDefault, 0.25, snap);
        if (LMSpringAdvance(&markY, now) | LMSpringAdvance(&markH, now)) {
            LMRequestFrame(self, &markRequested);
        }
    }
    unsigned paperShadow = p.dark ? 0x0b0e14 : 0xcbd5e1;
    for (NSUInteger i = 0; i < count; i++) {
        CGFloat cy = 10 + i * kThumbCellH;
        NSRect cellRect = NSMakeRect(10, cy, w - 20, kThumbCellH - 10);
        if (!NSIntersectsRect(cellRect, dirty)) continue;

        BOOL active = (i == activePage);
        if (active) {
            paint(cellRect, kAccentSoft, 9);
            drawRoundedStroke(cellRect, 9, kAccent, 1.5);
        }
        if ((NSInteger)i == washRow && rowMotion.wash.value > 0.0) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:rowMotion.wash.value] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:cellRect xRadius:9 yRadius:9] fill];
        }

        NSImage *thumb = [doc thumbnailForPage:i maxDimension:134.0];
        if (thumb) {
            NSSize ts = [thumb size];
            CGFloat maxW = NSWidth(cellRect) - 24;
            CGFloat maxH = 132.0;
            CGFloat s = MIN(1.0, MIN(maxW / MAX(1.0, ts.width), maxH / MAX(1.0, ts.height)));
            CGFloat dw = floor(ts.width * s);
            CGFloat dh = floor(ts.height * s);
            NSRect imgRect = NSMakeRect(
                floor(NSMinX(cellRect) + (NSWidth(cellRect) - dw) * 0.5),
                floor(NSMinY(cellRect) + 8 + (maxH - dh) * 0.5),
                dw, dh);
            paint(NSMakeRect(imgRect.origin.x + 1, imgRect.origin.y + 2, dw, dh), paperShadow, 2);
            paint(imgRect, kWhite, 0);
            [thumb drawInRect:imgRect fromRect:NSZeroRect operation:NSCompositeSourceOver
                     fraction:1.0 respectFlipped:YES hints:nil];
            drawRoundedStroke(imgRect, 1, p.border, 1.0);
        }

        NSString *badge = [NSString stringWithFormat:@"%lu", (unsigned long)(i + 1)];
        NSDictionary *bAttr = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(11, active), NSFontAttributeName,
            LMRawColor(active ? kAccent : kMuted), NSForegroundColorAttributeName, nil];
        NSSize bs = [badge sizeWithAttributes:bAttr];
        [badge drawAtPoint:NSMakePoint(floor(NSMidX(cellRect) - bs.width * 0.5), NSMaxY(cellRect) - 21)
            withAttributes:bAttr];
    }
    if (activePage < count && markInitialized) {
        NSRect leadBar = LMLogicalRect([self bounds],
            NSMakeRect(10, round(markY.value), 3.0, MAX(12.0, round(markH.value))), rtl);
        paint(leadBar, kAccent, 1.5);
    }
    if ([[self window] firstResponder] == self && focusRow < [rowIDs count]) {
        drawRoundedStroke(NSInsetRect([self rowFrame:focusRow], 1, 1), LMRadiusControl, p.accentFocus, LMStrokeFocus);
    }
}

- (void)dealloc { [rowIDs release]; [super dealloc]; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (NSString *)accessibilityLabel { return showOutline ? @"Document outline" : @"Page thumbnails"; }
- (NSArray *)lumenAccessibilityItemIDs { return rowIDs; }
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (NSUInteger)pageAtRow:(NSUInteger)i {
    if (i >= [rowIDs count]) return NSNotFound;
    if (!showOutline) return i;
    LPOutlineItem *item = [[[controller document] outlineItems] objectAtIndex:i];
    return item->pageIndex;
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [rowIDs count]) return nil;
    LPOutlineItem *item = showOutline ? [[[controller document] outlineItems] objectAtIndex:i] : nil;
    return [NSString stringWithFormat:@"%@Page %lu", item ? [item->title stringByAppendingString:@", "] : @"",
        (unsigned long)[self pageAtRow:i]+1];
}
- (NSRect)rowFrame:(NSUInteger)i {
    CGFloat height = showOutline ? kOutlineRowH : kThumbCellH;
    return NSMakeRect(4,8+height*i,NSWidth([self bounds])-8,height);
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i {
    return i<[rowIDs count] ? NSIntersectionRect([self visibleRect],[self rowFrame:i]) : NSZeroRect;
}
- (NSIndexSet *)lumenAccessibilitySelection {
    for (NSUInteger i=0;i<[rowIDs count];i++)
        if ([self pageAtRow:i]==[controller currentPage]) return [NSIndexSet indexSetWithIndex:i];
    return [NSIndexSet indexSet];
}
- (NSUInteger)lumenAccessibilityFocusIndex { return focusRow < [rowIDs count] ? focusRow : NSNotFound; }
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (i >= [rowIDs count]) return NO;
    focusRow = i;
    [[self window] makeFirstResponder:self];
    [self scrollRectToVisible:[self rowFrame:i]];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
    return YES;
}
- (BOOL)previewRow:(NSUInteger)i {
    if (![self lumenAccessibilityFocusAtIndex:i]) return NO;
    if (showOutline) [controller jumpToPage:[self pageAtRow:i]];
    else [controller scrollToPage:[self pageAtRow:i]];
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (![self previewRow:i]) return NO;
    [controller sidebarPageChosen];
    return YES;
}
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    return [indexes count]==1 && [self lumenAccessibilityActivateAtIndex:[indexes firstIndex]];
}
- (void)revealPage {
    NSUInteger row = [[self lumenAccessibilitySelection] firstIndex];
    if (row != NSNotFound) {
        if ([self pageAtRow:focusRow] != [controller currentPage]) focusRow = row;
        [self scrollRectToVisible:[self rowFrame:focusRow]];
    }
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = [self rowIndexAtPoint:p];
    if (idx >= 0) {
        pressedRow = idx;
        hoverRow = idx;
        [self setNeedsDisplay:YES];
        [self lumenAccessibilityActivateAtIndex:(NSUInteger)idx];
    }
}
- (void)mouseUp:(NSEvent *)event {
    if (pressedRow != -1) {
        pressedRow = -1;
        [self setNeedsDisplay:YES];
    }
}
- (void)keyDown:(NSEvent *)event {
    unichar c = [[event charactersIgnoringModifiers] characterAtIndex:0];
    if (c == NSUpArrowFunctionKey && focusRow) [self previewRow:focusRow-1];
    else if (c == NSDownArrowFunctionKey) [self previewRow:focusRow+1];
    else if (c == NSHomeFunctionKey) [self previewRow:0];
    else if (c == NSEndFunctionKey) [self previewRow:[rowIDs count]-1];
    else if (c == '\r') { [self lumenAccessibilityActivateAtIndex:focusRow]; [[self window] makeFirstResponder:[controller canvasView]]; }
    else [super keyDown:event];
}
@end

// --- LPDocumentCanvasView ---

static const CGFloat kCanvasPad = LMLayoutCompactInset;
static const CGFloat kPageGap   = LMLayoutPageInset;

@interface LPWindowController (ContentZoom)
- (void)contentZoom:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase;
- (void)panContentZoomBy:(NSPoint)translation;
@end

@implementation LPDocumentCanvasView

- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl {
    self = [super initWithFrame:frame];
    if (self) {
        controller = ctrl;
        pageRects = [[NSMutableArray alloc] init];
    }
    return self;
}

- (void)dealloc {
    [selectedPageText release];
    [pageRects release];
    [dragInk release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (NSString *)accessibilityLabel {
    LPDocument *doc = [controller document];
    return doc ? [NSString stringWithFormat:@"%@, page %lu of %lu, %.0f percent",
        [doc fileName], (unsigned long)[controller currentPage]+1, (unsigned long)[doc pageCount],
        [controller zoomScale]*100] : @"Document";
}

- (void)rebuildLayoutForViewportWidth:(CGFloat)viewportW {
    [pageRects removeAllObjects];
    LPDocument *doc = [controller document];
    if (selectedPageText && [doc pageTextForPage:textPage request:NO] != selectedPageText)
        [self lumenTouchTextSelect:NSMakeRange(NSNotFound, 0)];
    if (!doc || [doc pageCount] == 0) {
        [self setFrame:NSMakeRect(0, 0, MAX(200, viewportW), MAX(200, clipHeight(self)))];
        [self setNeedsDisplay:YES];
        return;
    }

    CGFloat scale = [controller zoomScale];
    BOOL continuous = [controller continuousScroll];
    NSUInteger cur = [controller currentPage];

    CGFloat maxPageW = 0;
    NSUInteger startP = continuous ? 0 : cur;
    NSUInteger endP = continuous ? [doc pageCount] : MIN([doc pageCount], cur + 1);

    for (NSUInteger i = startP; i < endP; i++) {
        NSSize ds = [doc displaySizeForPage:i];
        CGFloat pw = ds.width * scale;
        if (pw > maxPageW) maxPageW = pw;
    }

    CGFloat canvasW = MAX(viewportW, floor(maxPageW) + kCanvasPad * 2.0);
    CGFloat y = kCanvasPad;
    if (endP-startP == 1)
        y = MAX(y, floor((clipHeight(self)-[doc displaySizeForPage:cur].height*scale)/2));

    for (NSUInteger i = 0; i < [doc pageCount]; i++) {
        if (!continuous && i != cur) {
            [pageRects addObject:[NSValue valueWithRect:NSZeroRect]];
            continue;
        }
        NSSize ds = [doc displaySizeForPage:i];
        CGFloat pw = floor(ds.width * scale);
        CGFloat ph = floor(ds.height * scale);
        CGFloat px = floor((canvasW - pw) * 0.5);
        NSRect pr = NSMakeRect(px, y, pw, ph);
        [pageRects addObject:[NSValue valueWithRect:pr]];
        y += ph + kPageGap;
    }

    CGFloat canvasH = MAX(clipHeight(self), y + kCanvasPad - kPageGap);
    [self setFrame:NSMakeRect(0, 0, canvasW, canvasH)];
    [self setNeedsDisplay:YES];
}

- (NSRect)rectForPage:(NSUInteger)pageIndex {
    if (pageIndex >= [pageRects count]) return NSZeroRect;
    return [[pageRects objectAtIndex:pageIndex] rectValue];
}

- (NSUInteger)pageIndexAtVisibleCenterY:(CGFloat)centerY {
    if (![controller continuousScroll]) return [controller currentPage];
    NSUInteger best = 0;
    CGFloat bestDist = 1e9;
    for (NSUInteger i = 0; i < [pageRects count]; i++) {
        NSRect r = [[pageRects objectAtIndex:i] rectValue];
        if (NSIsEmptyRect(r)) continue;
        if (centerY >= NSMinY(r) && centerY <= NSMaxY(r)) return i;
        CGFloat mid = NSMidY(r);
        CGFloat d = fabs(centerY - mid);
        if (d < bestDist) { bestDist = d; best = i; }
    }
    return best;
}

- (BOOL)hasPendingCrop { return hasPendingCrop; }
- (NSRect)pendingCropDisplayRect { return pendingCropDisplayRect; }
- (NSUInteger)pendingCropPage { return pendingCropPage; }
- (NSUInteger)selectedAnnotationUID { return selectedAnnotUID; }
- (NSUInteger)selectedAnnotationPage { return selectedAnnotPage; }

- (void)clearPendingCrop {
    hasPendingCrop = NO;
    pendingCropDisplayRect = NSZeroRect;
    [self setNeedsDisplay:YES];
}

- (void)clearSelectedAnnotation {
    [self cancelInk];
    selectedAnnotUID = 0;
    [self setNeedsDisplay:YES];
}

- (BOOL)applyPendingCrop {
    LPDocument *doc = [controller document];
    if (!doc || !hasPendingCrop) return NO;
    [doc applyCropDisplayRect:pendingCropDisplayRect onPage:pendingCropPage];
    hasPendingCrop = NO;
    pendingCropDisplayRect = NSZeroRect;
    return YES;
}

- (NSInteger)pageIndexContainingCanvasPoint:(NSPoint)p {
    for (NSUInteger i = 0; i < [pageRects count]; i++) {
        NSRect r = [[pageRects objectAtIndex:i] rectValue];
        if (!NSIsEmptyRect(r) && NSPointInRect(p, r)) return (NSInteger)i;
    }
    return -1;
}

- (void)drawCropOverlayInPageRect:(NSRect)pr cropDisplayRect:(NSRect)cropDisp scale:(CGFloat)scale {
    NSRect cr = NSMakeRect(pr.origin.x + cropDisp.origin.x * scale,
                           pr.origin.y + cropDisp.origin.y * scale,
                           cropDisp.size.width * scale,
                           cropDisp.size.height * scale);
    cr = NSIntersectionRect(cr, pr);
    if (NSIsEmptyRect(cr)) return;

    // Darken exterior regions cleanly
    [[NSColor colorWithCalibratedRed:0.06 green:0.09 blue:0.16 alpha:0.46] setFill];
    NSRectFillUsingOperation(NSMakeRect(NSMinX(pr), NSMinY(pr), NSWidth(pr), NSMinY(cr) - NSMinY(pr)), NSCompositeSourceOver);
    NSRectFillUsingOperation(NSMakeRect(NSMinX(pr), NSMaxY(cr), NSWidth(pr), NSMaxY(pr) - NSMaxY(cr)), NSCompositeSourceOver);
    NSRectFillUsingOperation(NSMakeRect(NSMinX(pr), NSMinY(cr), NSMinX(cr) - NSMinX(pr), NSHeight(cr)), NSCompositeSourceOver);
    NSRectFillUsingOperation(NSMakeRect(NSMaxX(cr), NSMinY(cr), NSMaxX(pr) - NSMaxX(cr), NSHeight(cr)), NSCompositeSourceOver);

    // Rule-of-thirds guides
    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.55] setStroke];
    NSBezierPath *grid = [NSBezierPath bezierPath];
    [grid setLineWidth:1.0];
    for (int i = 1; i <= 2; i++) {
        CGFloat gx = NSMinX(cr) + NSWidth(cr) * i / 3.0;
        CGFloat gy = NSMinY(cr) + NSHeight(cr) * i / 3.0;
        [grid moveToPoint:NSMakePoint(gx, NSMinY(cr))];
        [grid lineToPoint:NSMakePoint(gx, NSMaxY(cr))];
        [grid moveToPoint:NSMakePoint(NSMinX(cr), gy)];
        [grid lineToPoint:NSMakePoint(NSMaxX(cr), gy)];
    }
    [grid stroke];

    // Crisp selection border + corner handles
    drawRoundedStroke(cr, 0, kWhite, 2.4);
    drawRoundedStroke(cr, 0, kAccent, 1.4);
    CGFloat hs = 7.0;
    NSPoint corners[4] = {
        NSMakePoint(NSMinX(cr), NSMinY(cr)),
        NSMakePoint(NSMaxX(cr), NSMinY(cr)),
        NSMakePoint(NSMinX(cr), NSMaxY(cr)),
        NSMakePoint(NSMaxX(cr), NSMaxY(cr))
    };
    for (int i = 0; i < 4; i++) {
        paint(NSMakeRect(corners[i].x - hs * 0.5, corners[i].y - hs * 0.5, hs, hs), kWhite, 2);
        drawRoundedStroke(NSMakeRect(corners[i].x - hs * 0.5, corners[i].y - hs * 0.5, hs, hs), 2, kAccent, 1.4);
    }
}

- (void)setNeedsDisplayForPage:(NSUInteger)page {
    if (page < [pageRects count]) [self setNeedsDisplayInRect:NSInsetRect([[pageRects objectAtIndex:page] rectValue], -2, -2)];
}

#import "LPSelection.inc"

// A page that is not there says why, once it has taken long enough to wonder.
- (void)explainBlankPage:(NSUInteger)page in:(NSRect)rect {
    LPDocument *doc = [controller document];
    NSString *said = nil;
    if ([doc pageCannotBeDrawn:page])
        said = [doc kind] == LPDocumentKindPDF ? @"This page is damaged and can’t be shown." : @"There is not enough memory to show this picture.";
    else {
        NSTimeInterval waited = [doc waitForPage:page], quiet = LMTimeActivityDelay / 1000.0;
        if (!waited) return;
        if (waited < quiet) {
            [self performSelector:@selector(redrawBlankPage:) withObject:[NSNumber numberWithUnsignedInteger:page]
                       afterDelay:quiet - waited + .02];
            return;
        }
        said = @"Drawing this page…";
    }
    NSDictionary *look = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(13, NO), NSFontAttributeName,
        LMRawColor(0x64748b), NSForegroundColorAttributeName, nil];   // The paper is white in dark appearance too.
    NSRect seen = NSIntersectionRect(rect, [self visibleRect]);
    NSSize size = [said sizeWithAttributes:look];
    if (size.width + 16 > NSWidth(seen)) return;
    [said drawAtPoint:NSMakePoint(floor(NSMidX(seen) - size.width / 2), floor(NSMidY(seen) - size.height / 2)) withAttributes:look];
}
- (void)redrawBlankPage:(NSNumber *)page { [self setNeedsDisplayForPage:[page unsignedIntegerValue]]; }

- (void)drawRect:(NSRect)dirty {
    paint(dirty, kCanvasBg, 0);
    LPDocument *doc = [controller document];
    if (!doc) return;

    CGFloat scale = [controller zoomScale];
    NSArray *matches = [controller searchMatches];
    NSInteger curMatch = [controller currentMatchIndex];

    for (NSUInteger i = 0; i < [pageRects count]; i++) {
        NSRect pr = [[pageRects objectAtIndex:i] rectValue];
        if (NSIsEmptyRect(pr)) continue;
        if (!NSIntersectsRect(NSInsetRect(pr, -18, -18), dirty)) continue;

        // Soft paper elevation shadow
        [[NSColor colorWithCalibratedRed:0.08 green:0.12 blue:0.22 alpha:0.11] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(pr.origin.x + 2, pr.origin.y + 4, pr.size.width, pr.size.height)
                                         xRadius:3 yRadius:3] fill];
        // White paper backing (or subtle checkerboard for transparent images)
        paint(pr, kWhite, 0);

        NSImage *img = [doc renderedPage:i scale:scale];
        if (img) {
            [img drawInRect:pr fromRect:NSZeroRect operation:NSCompositeSourceOver
                   fraction:1.0 respectFlipped:YES hints:nil];
        } else [self explainBlankPage:i in:pr];
        drawRoundedStroke(pr, 0, kHair, 1.0);
        if (img && [self lumenTouchTextEnabled] && NSIntersectsRect(pr, [self visibleRect]))
            [doc pageTextForPage:i request:YES];
        if (i == textPage && [self lumenTouchTextRange].length) [self drawTextSelectionIn:dirty];

        // Search match overlays
        for (NSUInteger mi = 0; mi < [matches count]; mi++) {
            LPSearchMatch *m = [matches objectAtIndex:mi];
            if (m->pageIndex != i) continue;
            NSRect dr = [doc displayRectFromSourceRect:m->rect onPage:i];
            NSRect mr = NSMakeRect(pr.origin.x + dr.origin.x * scale,
                                   pr.origin.y + dr.origin.y * scale,
                                   dr.size.width * scale,
                                   dr.size.height * scale);
            BOOL isCur = ((NSInteger)mi == curMatch);
            if (m->wholePage) {
                // Recognized text has no position, so outline the page instead of tinting it.
                drawRoundedStroke(NSInsetRect(mr, 2, 2), 2, isCur ? kAccent : kMuted, isCur ? 3 : 1.5);
            } else if (isCur) {
                [[NSColor colorWithCalibratedRed:0.15 green:0.39 blue:0.92 alpha:0.30] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:mr xRadius:2 yRadius:2] fill];
                drawRoundedStroke(mr, 2, kAccent, 1.8);
            } else {
                [[NSColor colorWithCalibratedRed:0.98 green:0.78 blue:0.12 alpha:0.38] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:mr xRadius:2 yRadius:2] fill];
            }
        }

        // A pending eraser previews its one target without changing selection.
        NSUInteger highlight = eraseUID ? eraseUID : selectedAnnotUID;
        if (highlight && (eraseUID ? dragPage : selectedAnnotPage) == i) {
            for (LPAnnotation *a in [doc annotationsForPage:i]) {
                if (a->uid == highlight) {
                    NSRect dr = [doc displayRectFromSourceRect:[a boundingRect] onPage:i];
                    NSRect ar = NSMakeRect(pr.origin.x + dr.origin.x * scale,
                                           pr.origin.y + dr.origin.y * scale,
                                           dr.size.width * scale,
                                           dr.size.height * scale);
                    drawRoundedStroke(NSInsetRect(ar, -3, -3), 4, kAccent, 1.8);
                    break;
                }
            }
        }

        // Pending crop overlay
        if (hasPendingCrop && pendingCropPage == i) {
            [self drawCropOverlayInPageRect:pr cropDisplayRect:pendingCropDisplayRect scale:scale];
        }

        if (dragInk && !erasing && dragPage == i) {
            // Transform the source outline once. Cropping, rotation and flips
            // then agree with the Cairo export even at a very small zoom.
            NSPoint o = [doc displayPointFromSourcePoint:NSZeroPoint onPage:i];
            NSPoint x = [doc displayPointFromSourcePoint:NSMakePoint(1, 0) onPage:i];
            NSPoint y = [doc displayPointFromSourcePoint:NSMakePoint(0, 1) onPage:i];
            NSAffineTransform *transform = [NSAffineTransform transform];
            [transform setTransformStruct:(NSAffineTransformStruct){
                (x.x-o.x)*scale, (x.y-o.y)*scale, (y.x-o.x)*scale, (y.y-o.y)*scale,
                pr.origin.x+o.x*scale, pr.origin.y+o.y*scale}];
            [[LMRawColor(dragInk->colorHex) colorWithAlphaComponent:0.95] setFill];
            [[transform transformBezierPath:[dragInk inkOutline]] fill];
        }

        // Live drag preview
        if (dragging && dragPage == i) {
            LPAnnotationTool tool = [controller activeTool];
            NSRect dragDisp = NSMakeRect(MIN(dragStartDisplay.x, dragCurrentDisplay.x),
                                         MIN(dragStartDisplay.y, dragCurrentDisplay.y),
                                         fabs(dragCurrentDisplay.x - dragStartDisplay.x),
                                         fabs(dragCurrentDisplay.y - dragStartDisplay.y));
            if (tool == LPToolCrop) {
                [self drawCropOverlayInPageRect:pr cropDisplayRect:dragDisp scale:scale];
            } else {
                NSRect cr = NSMakeRect(pr.origin.x + dragDisp.origin.x * scale,
                                       pr.origin.y + dragDisp.origin.y * scale,
                                       dragDisp.size.width * scale,
                                       dragDisp.size.height * scale);
                int hex = [controller activeColorHex];
                NSColor *col = LMRawColor(hex);
                CGFloat sw = MAX(1.5, [controller activeStrokeWidth] * scale);
                if (tool == LPToolHighlight) {
                    [[col colorWithAlphaComponent:0.36] setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:cr xRadius:3 yRadius:3] fill];
                } else if (tool == LPToolRectangle) {
                    [[col colorWithAlphaComponent:0.12] setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:cr xRadius:3 yRadius:3] fill];
                    drawRoundedStroke(cr, 3, hex, sw);
                } else if (tool == LPToolEllipse) {
                    NSBezierPath *ov = [NSBezierPath bezierPathWithOvalInRect:cr];
                    [[col colorWithAlphaComponent:0.12] setFill];
                    [ov fill];
                    [ov setLineWidth:sw];
                    [col setStroke];
                    [ov stroke];
                } else if (tool == LPToolArrow) {
                    NSPoint p1 = NSMakePoint(pr.origin.x + dragStartDisplay.x * scale,
                                             pr.origin.y + dragStartDisplay.y * scale);
                    NSPoint p2 = NSMakePoint(pr.origin.x + dragCurrentDisplay.x * scale,
                                             pr.origin.y + dragCurrentDisplay.y * scale);
                    LMLine(p1.x, p1.y, p2.x, p2.y, hex, sw);
                }
            }
        }
    }
}

- (BOOL)lumenAcceptsPen {
    return [controller activeTool] == LPToolFreehand && [controller document]
        && ![[controller document] isLocked];
}

- (void)cancelInk {
    if (!dragInk) return;
    [dragInk release];
    dragInk = nil;
    erasing = NO;
    eraseUID = 0;
    [self setNeedsDisplay:YES];
}

- (void)sampleInk:(NSPoint)windowPoint pressure:(CGFloat)pressure {
    LPDocument *doc = [controller document];
    if (!dragInk) return;
    if (![self lumenAcceptsPen] || [doc revision] != inkRevision) {
        [self cancelInk];
        return;
    }
    NSPoint cp = [self convertPoint:windowPoint fromView:nil];
    NSRect pr = [self rectForPage:dragPage];
    NSSize size = [doc displaySizeForPage:dragPage];
    CGFloat scale = [controller zoomScale];
    NSPoint display = NSMakePoint(MAX(0, MIN(size.width, (cp.x-NSMinX(pr))/scale)),
                                  MAX(0, MIN(size.height, (cp.y-NSMinY(pr))/scale)));
    NSPoint pt = [doc sourcePointFromDisplayPoint:display onPage:dragPage];
    if (erasing) {
        if (eraseUID) return;
        for (LPAnnotation *a in [[doc annotationsForPage:dragPage] reverseObjectEnumerator])
            if ([a inkTouches:pt]) { eraseUID = a->uid; break; }
    } else {
        [dragInk addInkPoint:pt pressure:pressure];
    }
    [self setNeedsDisplay:YES];
}

- (void)startInk:(NSPoint)windowPoint pressure:(CGFloat)pressure erase:(BOOL)erase {
    [self cancelInk];
    if (![self lumenAcceptsPen]) return;
    [[self window] makeFirstResponder:self];
    NSInteger page = [self pageIndexContainingCanvasPoint:[self convertPoint:windowPoint fromView:nil]];
    if (page < 0) return;
    dragPage = page;
    inkRevision = [[controller document] revision];
    erasing = erase;
    dragInk = [[LPAnnotation annotationWithTool:LPToolFreehand page:page] retain];
    dragInk->colorHex = [controller activeColorHex];
    dragInk->strokeWidth = [controller activeStrokeWidth];
    [self sampleInk:windowPoint pressure:pressure];
}

- (void)finishInk {
    if (!dragInk) return;
    LPDocument *doc = [controller document];
    BOOL changed = NO;
    if ([self lumenAcceptsPen] && [doc revision] == inkRevision) {
        if (erasing) {
            changed = eraseUID && [doc removeAnnotationWithUID:eraseUID onPage:dragPage];
            if (changed && selectedAnnotUID == eraseUID) selectedAnnotUID = 0;
        } else {
            LPAnnotation *added = [doc addAnnotation:dragInk];
            if (added) {
                selectedAnnotUID = added->uid;
                selectedAnnotPage = dragPage;
                changed = YES;
            }
        }
    }
    [self cancelInk];
    if (changed) [controller refreshDocumentViews];
}

- (void)lumenPenButton:(NSInteger)button pressed:(BOOL)pressed point:(NSPoint)point {
    if (button == 2) eraseHeld = pressed;
}

- (void)lumenPen:(NSString *)phase point:(NSPoint)point pressure:(CGFloat)p
            tilt:(NSPoint)tilt eraser:(BOOL)eraser time:(NSTimeInterval)time {
    if ([phase isEqual:@"leave"] || [phase isEqual:@"cancel"]) {
        [self cancelInk];
        penNear = eraseHeld = NO;
        return;
    }
    if (!penNear) [self cancelInk];
    penNear = YES;
    if ([phase isEqual:@"down"]) [self startInk:point pressure:p erase:eraser || eraseHeld];
    else if ([phase isEqual:@"move"]) [self sampleInk:point pressure:p];
    else if ([phase isEqual:@"up"]) [self finishInk];
}

- (BOOL)navigationInteractionActive { return panning || dragging || dragInk || hasPendingCrop; }
- (BOOL)lumenAllowsNavigationSwipeAt:(NSPoint)point {
    return !penNear && ![self navigationInteractionActive]
        && [controller activeTool] == LPToolSelect
        && NSWidth([self bounds]) <= NSWidth([self visibleRect]);
}
- (void)mouseDown:(NSEvent *)event {
    if ([controller activeTool] == LPToolFreehand) {
        if (!penNear) [self startInk:[event locationInWindow] pressure:1 erase:NO];
        return;
    }
    [[self window] makeFirstResponder:self];
    LPDocument *doc = [controller document];
    if (!doc) return;

    NSPoint cp = [self convertPoint:[event locationInWindow] fromView:nil];
    [self lumenTouchTextSelect:NSMakeRange(NSNotFound, 0)];
    NSInteger pIdx = [self pageIndexContainingCanvasPoint:cp];
    if (pIdx < 0) {
        selectedAnnotUID = 0;
        [self setNeedsDisplay:YES];
        return;
    }

    NSUInteger page = (NSUInteger)pIdx;
    NSRect pr = [self rectForPage:page];
    CGFloat scale = [controller zoomScale];
    NSPoint dispPt = NSMakePoint((cp.x - pr.origin.x) / scale, (cp.y - pr.origin.y) / scale);
    LPAnnotationTool tool = [controller activeTool];

    if (tool == LPToolSelect) {
        panning = YES;
        panMoved = NO;
        panStart = [event locationInWindow];
        panOrigin = [self visibleRect].origin;
        [self selectAnnotationAt:dispPt onPage:page];
        return;
    }

    if (tool == LPToolText || tool == LPToolNote) {
        NSString *promptTitle = (tool == LPToolText) ? @"Add Text Annotation" : @"Add Sticky Note";
        NSString *defText = (tool == LPToolText) ? @"Reviewed" : @"Check this section";
        NSString *txt = [controller promptForAnnotationTextTitle:promptTitle defaultText:defText];
        if (![txt length]) return;

        LPAnnotation *a = [LPAnnotation annotationWithTool:tool page:page];
        a->colorHex = [controller activeColorHex];
        a->strokeWidth = [controller activeStrokeWidth];
        [a->text release];
        a->text = [txt copy];
        NSPoint srcPt = [doc sourcePointFromDisplayPoint:dispPt onPage:page];
        CGFloat boxW = (tool == LPToolText) ? MAX(110.0, [txt length] * 8.2 + 18.0) : MAX(148.0, [txt length] * 7.2 + 20.0);
        CGFloat boxH = (tool == LPToolText) ? 28.0 : 46.0;
        a->rect = NSMakeRect(srcPt.x, srcPt.y, boxW, boxH);
        LPAnnotation *added = [doc addAnnotation:a];
        if (added) {
            selectedAnnotUID = added->uid;
            selectedAnnotPage = page;
        }
        [controller refreshDocumentViews];
        return;
    }

    dragging = YES;
    dragPage = page;
    dragStartDisplay = dispPt;
    dragCurrentDisplay = dispPt;
    if (tool == LPToolCrop) {
        hasPendingCrop = NO;
    }
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event {
    if (dragInk) {
        if (!penNear) [self sampleInk:[event locationInWindow] pressure:1];
        return;
    }
    if (panning) {
        NSPoint now = [event locationInWindow];
        if (hypot(now.x-panStart.x,now.y-panStart.y) >= LMDragThreshold) panMoved = YES;
        if (!panMoved) return;
        [self scrollPoint:NSMakePoint(panOrigin.x+panStart.x-now.x,panOrigin.y+now.y-panStart.y)];
        return;
    }
    if (!dragging) return;
    LPDocument *doc = [controller document];
    if (!doc) return;
    NSPoint cp = [self convertPoint:[event locationInWindow] fromView:nil];
    NSRect pr = [self rectForPage:dragPage];
    CGFloat scale = [controller zoomScale];
    NSSize dsize = [doc displaySizeForPage:dragPage];
    CGFloat dx = MAX(0.0, MIN(dsize.width, (cp.x - pr.origin.x) / scale));
    CGFloat dy = MAX(0.0, MIN(dsize.height, (cp.y - pr.origin.y) / scale));
    dragCurrentDisplay = NSMakePoint(dx, dy);

    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event {
    if (dragInk) {
        if (!penNear) [self finishInk];
        return;
    }
    if (panning) {
        panning = NO;
        NSPoint end = [event locationInWindow];
        if (!panMoved && !penNear && !selectedAnnotUID && [controller activeTool] == LPToolSelect
            && hypot(end.x-panStart.x,end.y-panStart.y) < LMDragThreshold && !([event modifierFlags] & NSAlternateKeyMask)) {
            [self activateLinkAtCanvasPoint:[self convertPoint:end fromView:nil]];
        }
        return;
    }
    if (!dragging) return;
    dragging = NO;
    LPDocument *doc = [controller document];
    if (!doc) return;

    LPAnnotationTool tool = [controller activeTool];
    NSRect dispRect = NSMakeRect(MIN(dragStartDisplay.x, dragCurrentDisplay.x),
                                 MIN(dragStartDisplay.y, dragCurrentDisplay.y),
                                 fabs(dragCurrentDisplay.x - dragStartDisplay.x),
                                 fabs(dragCurrentDisplay.y - dragStartDisplay.y));

    if (tool == LPToolCrop) {
        if (dispRect.size.width >= 16.0 && dispRect.size.height >= 16.0) {
            hasPendingCrop = YES;
            pendingCropPage = dragPage;
            pendingCropDisplayRect = dispRect;
            [controller updateToolbarStates];
            [[self superview] setNeedsDisplay:YES];
        }
        [self setNeedsDisplay:YES];
        return;
    }

    if (tool == LPToolArrow) {
        CGFloat dist = hypot(dragCurrentDisplay.x - dragStartDisplay.x,
                             dragCurrentDisplay.y - dragStartDisplay.y);
        if (dist >= 8.0) {
            LPAnnotation *a = [LPAnnotation annotationWithTool:LPToolArrow page:dragPage];
            a->colorHex = [controller activeColorHex];
            a->strokeWidth = [controller activeStrokeWidth];
            a->startPoint = [doc sourcePointFromDisplayPoint:dragStartDisplay onPage:dragPage];
            a->endPoint = [doc sourcePointFromDisplayPoint:dragCurrentDisplay onPage:dragPage];
            LPAnnotation *added = [doc addAnnotation:a];
            if (added) { selectedAnnotUID = added->uid; selectedAnnotPage = dragPage; }
            [controller refreshDocumentViews];
        }
        return;
    }

    if (dispRect.size.width >= 6.0 && dispRect.size.height >= 6.0) {
        LPAnnotation *a = [LPAnnotation annotationWithTool:tool page:dragPage];
        a->colorHex = [controller activeColorHex];
        a->strokeWidth = [controller activeStrokeWidth];
        a->rect = [doc sourceRectFromDisplayRect:dispRect onPage:dragPage];
        LPAnnotation *added = [doc addAnnotation:a];
        if (added) { selectedAnnotUID = added->uid; selectedAnnotPage = dragPage; }
        [controller refreshDocumentViews];
    }
    [self setNeedsDisplay:YES];
}

- (CGFloat)lumenZoomScale {
    return [pageRects count] && !dragging && !panning && !penNear ? [controller zoomScale] : 0;
}

- (void)lumenSetZoom:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase {
    NSPoint origin = [[[self enclosingScrollView] contentView] bounds].origin;
    [controller contentZoom:scale at:NSMakePoint(point.x-origin.x,point.y-origin.y) phase:phase];
}

- (void)lumenPanZoomBy:(NSPoint)translation {
    [controller panContentZoomBy:translation];
}

- (void)keyDown:(NSEvent *)event {
    // An unavailable history command leaves the page and pending crop in place.
    if (LMNavigationKey(event)) return;
    NSString *chars = [event charactersIgnoringModifiers];
    if (![chars length]) { [super keyDown:event]; return; }
    unichar c = [chars characterAtIndex:0];
    NSUInteger mods = [event modifierFlags];
    BOOL cmdOrCtrl = ((mods & NSCommandKeyMask) != 0 || (mods & NSControlKeyMask) != 0);

    if (c == 27) { // Escape
        if ([controller activeTool] == LPToolCrop) {
            [controller cancelCropAction:nil];
        } else {
            [controller setActiveTool:LPToolSelect];
            [self clearSelectedAnnotation];
        }
        return;
    }
    if ((c == '\r' || c == '\n') && hasPendingCrop) {
        [controller applyCropAction:nil];
        return;
    }
    if ((c == NSDeleteCharacter || c == NSBackspaceCharacter || c == NSDeleteFunctionKey) && selectedAnnotUID > 0) {
        [controller deleteSelectedAnnotationAction:nil];
        return;
    }
    if (!cmdOrCtrl && (c==NSUpArrowFunctionKey || c==NSDownArrowFunctionKey ||
                       c==NSLeftArrowFunctionKey || c==NSRightArrowFunctionKey)) {
        CGFloat dx = (c==NSRightArrowFunctionKey)-(c==NSLeftArrowFunctionKey);
        CGFloat dy = (c==NSDownArrowFunctionKey)-(c==NSUpArrowFunctionKey);
        if ([controller cropBarVisible]) {
            NSSize size = [[controller document] displaySizeForPage:[controller currentPage]];
            if (MIN(size.width,size.height)<16) return;
            if (!hasPendingCrop) {
                pendingCropPage = [controller currentPage];
                pendingCropDisplayRect = NSMakeRect(0,0,size.width,size.height);
                hasPendingCrop = YES;
            }
            NSRect r = pendingCropDisplayRect;
            if (mods & NSShiftKeyMask) {
                r.size.width = MAX(16,MIN(size.width-r.origin.x,r.size.width+dx));
                r.size.height = MAX(16,MIN(size.height-r.origin.y,r.size.height+dy));
            } else {
                r.origin.x = MAX(0,MIN(size.width-r.size.width,r.origin.x+dx));
                r.origin.y = MAX(0,MIN(size.height-r.size.height,r.origin.y+dy));
            }
            pendingCropDisplayRect = r;
            [controller updateToolbarStates];
            [self setNeedsDisplay:YES];
            return;
        }
        NSRect vis = [self visibleRect];
        if (!dx || NSWidth([self bounds])>NSWidth(vis)) {
            [self scrollPoint:NSMakePoint(vis.origin.x+dx*LMScrollWheelStep,vis.origin.y+dy*LMScrollWheelStep)];
            return;
        }
    }
    if (c == NSHomeFunctionKey) { [controller firstPage:nil]; return; }
    if (c == NSEndFunctionKey) { [controller lastPage:nil]; return; }
    if (c == NSPageDownFunctionKey || c == NSRightArrowFunctionKey) {
        [controller nextPage:nil];
        return;
    }
    if (c == NSPageUpFunctionKey || c == NSLeftArrowFunctionKey) {
        [controller previousPage:nil];
        return;
    }
    [super keyDown:event];
}

@end

// --- LPTextNoticeView ---

@implementation LPTextNoticeView

- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl {
    self = [super initWithFrame:frame];
    if (self) {
        actionButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [actionButton setTarget:ctrl];
        [actionButton setOutlined:YES];
        dismissButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [dismissButton setTarget:ctrl];
        [dismissButton setAction:@selector(dismissTextNotice:)];
        [dismissButton setIcon:LMIconClose];
        loader = [[[LMLoadingIndicator alloc] initWithFrame:NSZeroRect] autorelease];
        [loader setActive:NO];
        [self addSubview:loader];
        [self addSubview:actionButton];
        [self addSubview:dismissButton];
        [self setHidden:YES];
    }
    return self;
}
- (void)dealloc {
    [status release];
    [super dealloc];
}

- (NSString *)message { return status ?: @"Scanned page without selectable text"; }
- (LMBarButton *)actionButton { return actionButton; }
- (LMBarButton *)dismissButton { return dismissButton; }
- (LMLoadingIndicator *)loader { return loader; }
- (NSString *)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSString *)accessibilityLabel { return [self message]; }

+ (BOOL)stacksAtWidth:(CGFloat)width { return width < 460; }
+ (CGFloat)heightForWidth:(CGFloat)width {
    return LMSizeControl * ([self stacksAtWidth:width] ? 2 : 1) + 2 * LMSpace2 + ([self stacksAtWidth:width] ? LMSpace1 : 0);
}

- (void)showStatus:(NSString *)text spins:(BOOL)flag width:(CGFloat)width {
    if (text && ![text isEqual:status] && !status)
        NSAccessibilityPostNotificationWithUserInfo(self, NSAccessibilityAnnouncementRequestedNotification,
            [NSDictionary dictionaryWithObject:text forKey:NSAccessibilityAnnouncementKey]);
    if (status != text) { [status release]; status = [text copy]; }
    spins = flag;
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LPRTL([self superview]), stacked = [LPTextNoticeView stacksAtWidth:width];
    NSRect box = NSMakeRect(0, 0, width, 1);
    NSString *title = status ? @"Cancel" : @"Recognize Page Text";
    [actionButton configure:status ? @"Cancel" : @"Recognize Page Text (Ctrl+Shift+T)" label:title selected:NO palette:p];
    [actionButton setAction:status ? @selector(cancelTextAction:) : @selector(recognizePageText:)];
    [dismissButton configure:@"Dismiss for this document" label:@"" selected:NO palette:p];
    [dismissButton setHidden:status != nil];
    CGFloat close = status ? 0 : LMSizeTarget + LMSpace1, action = status ? 88 : 172;
    CGFloat second = stacked ? LMSpace2 + LMSizeControl + LMSpace1 : LMSpace2;
    [dismissButton setFrame:LMLogicalRect(box, NSMakeRect(width - LMSpace2 - LMSizeTarget, LMSpace2, LMSizeTarget, LMSizeTarget), rtl)];
    [actionButton setFrame:LMLogicalRect(box, NSMakeRect(stacked ? LMSpace3 : width - LMSpace2 - close - action, second,
        stacked ? width - 2 * LMSpace3 : action, LMSizeControl), rtl)];
    [loader setFrame:LMLogicalRect(box, NSMakeRect(LMSpace3, LMSpace2 + (LMSizeControl - LMSizeLoading) / 2,
        LMSizeLoading, LMSizeLoading), rtl)];
    [loader setLabel:[self message]];
    [loader setWorkingDelayed:spins];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    CGFloat width = NSWidth([self frame]), height = [LPTextNoticeView heightForWidth:width];
    NSRect box = NSMakeRect(0, 0, width, height);
    paint(box, p.controlBg, LMRadiusOverlay);
    drawRoundedStroke(NSInsetRect(box, .5, .5), LMRadiusOverlay, p.outline, LMStrokeRule);
    BOOL stacked = [LPTextNoticeView stacksAtWidth:width];
    CGFloat lead = spins ? LMSpace3 + LMSizeLoading + LMSpace2 : LMSpace4;
    CGFloat trail = stacked ? (status ? LMSpace3 : LMSizeTarget + LMSpace3) : width - NSMinX([actionButton frame]) + LMSpace2;
    if (!stacked && LPRTL([self superview])) trail = NSMaxX([actionButton frame]) + LMSpace2;
    NSRect line = LMLogicalRect(box, NSMakeRect(lead, LMSpace2 + 7, MAX(0, width - lead - trail), 20), LPRTL([self superview]));
    LMLabel([self message], line.origin.x, line.origin.y, line.size.width, stacked ? 12 : 13, YES, p.ink);
}
- (void)mouseDown:(NSEvent *)event { (void)event; }
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }
- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)mouseMoved:(NSEvent *)event { (void)event; }

@end

// --- LPInspectorView ---

@interface LPAdjustmentSlider : NSSlider
@end
@implementation LPAdjustmentSlider
- (NSString *)accessibilityLabel { return [self toolTip]; }
- (void)mouseDown:(NSEvent *)event {
    [[self target] beginAdjustment];
    @try { [super mouseDown:event]; }
    @finally { [[self target] endAdjustment]; }
}
- (void)keyDown:(NSEvent *)event {
    unichar c = [[event charactersIgnoringModifiers] characterAtIndex:0];
    if (c==NSHomeFunctionKey) [self setDoubleValue:-1];
    else if (c==NSEndFunctionKey) [self setDoubleValue:1];
    else if (c==NSUpArrowFunctionKey || c==NSRightArrowFunctionKey) [self setDoubleValue:[self doubleValue]+.01];
    else if (c==NSDownArrowFunctionKey || c==NSLeftArrowFunctionKey) [self setDoubleValue:[self doubleValue]-.01];
    else { [super keyDown:event]; return; }
    [self sendAction:[self action] to:[self target]];
}
@end

@interface LPInspectorView (Text)
- (LMBarButton *)addTextButton:(SEL)action;
@end

@implementation LPInspectorView

- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl {
    self = [super initWithFrame:frame];
    if (self) {
        controller = ctrl;
        activeTab = 0;

        tabSegments = [[[LMSegments alloc] initWithFrame:NSMakeRect(12, 6, 255, 32)
            labels:[NSArray arrayWithObjects:@"Info", @"Markup", @"Text", nil]
            target:self action:@selector(tabSegmentChanged:)] autorelease];
        [[tabSegments buttonAtIndex:0] setToolTip:@"Document information"];
        [[tabSegments buttonAtIndex:1] setToolTip:@"Marks on this page"];
        [self addSubview:tabSegments];

        brightnessSlider = [[[LPAdjustmentSlider alloc] initWithFrame:NSMakeRect(16, 86, 228, 32)] autorelease];
        [brightnessSlider setMinValue:-1.0]; [brightnessSlider setMaxValue:1.0]; [brightnessSlider setFloatValue:0.0f];
        [brightnessSlider setContinuous:YES];
        [brightnessSlider setTarget:self]; [brightnessSlider setAction:@selector(adjustmentSliderChanged:)];
        [self addSubview:brightnessSlider];

        contrastSlider = [[[LPAdjustmentSlider alloc] initWithFrame:NSMakeRect(16, 138, 228, 32)] autorelease];
        [contrastSlider setMinValue:-1.0]; [contrastSlider setMaxValue:1.0]; [contrastSlider setFloatValue:0.0f];
        [contrastSlider setContinuous:YES];
        [contrastSlider setTarget:self]; [contrastSlider setAction:@selector(adjustmentSliderChanged:)];
        [self addSubview:contrastSlider];

        saturationSlider = [[[LPAdjustmentSlider alloc] initWithFrame:NSMakeRect(16, 190, 228, 32)] autorelease];
        [saturationSlider setMinValue:-1.0]; [saturationSlider setMaxValue:1.0]; [saturationSlider setFloatValue:0.0f];
        [saturationSlider setContinuous:YES];
        [saturationSlider setTarget:self]; [saturationSlider setAction:@selector(adjustmentSliderChanged:)];
        [self addSubview:saturationSlider];

        [brightnessSlider setToolTip:@"Brightness"];
        [contrastSlider setToolTip:@"Contrast"];
        [saturationSlider setToolTip:@"Saturation"];
        grayscaleBtn = makePillBtn(self, @"Grayscale", NSMakeRect(16, 226, 110, 32),
                                   LPBtnSecondary, LPGlyphNone, self, @selector(toggleGrayscale:));
        invertBtn = makePillBtn(self, @"Invert", NSMakeRect(134, 226, 110, 32),
                                LPBtnSecondary, LPGlyphNone, self, @selector(toggleInvert:));
        flipHBtn = makePillBtn(self, @"Flip H", NSMakeRect(16, 264, 110, 32),
                               LPBtnSecondary, LPGlyphFlipH, controller, @selector(flipHorizontal:));
        flipVBtn = makePillBtn(self, @"Flip V", NSMakeRect(134, 264, 110, 32),
                               LPBtnSecondary, LPGlyphFlipV, controller, @selector(flipVertical:));
        resetAdjBtn = makePillBtn(self, @"Reset Adjustments", NSMakeRect(16, 304, 228, 32),
                                  LPBtnDanger, LPGlyphNone, self, @selector(resetAdjustments:));

        recognizeBtn = [self addTextButton:@selector(recognizePageText:)];
        copyTextBtn = [self addTextButton:@selector(copyRecognizedText:)];
        editTextBtn = [self addTextButton:@selector(openRecognizedTextInEditor:)];
        askTextBtn = [self addTextButton:@selector(askAssistantAboutText:)];
        hideTextBtn = [self addTextButton:@selector(hideRecognizedText:)];
        recognizedText = [[[NSTextView alloc] initWithFrame:NSZeroRect] autorelease];
        [recognizedText setEditable:NO];
        [recognizedText setSelectable:YES];
        [recognizedText setRichText:NO];
        [recognizedText setDrawsBackground:NO];
        [recognizedText setVerticallyResizable:NO];
        [recognizedText setTextContainerInset:NSZeroSize];
        [[recognizedText textContainer] setWidthTracksTextView:NO];
        [[recognizedText textContainer] setLineFragmentPadding:0];
        [recognizedText setFont:LMFont(13.5, NO)];
        [recognizedText setToolTip:@"Recognized text"];
        [self addSubview:recognizedText];
    }
    return self;
}

- (LMBarButton *)addTextButton:(SEL)action {
    LMBarButton *button = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [button setTarget:controller];
    [button setAction:action];
    [button setOutlined:YES];
    [self addSubview:button];
    return button;
}
- (NSTextView *)recognizedTextView { return recognizedText; }

- (BOOL)isFlipped { return YES; }

- (void)setActiveTab:(NSInteger)tab {
    activeTab = tab;
    [tabSegments setSelectedIndex:activeTab];
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (NSInteger)activeTab { return activeTab; }
- (LMSegments *)tabSegments { return tabSegments; }

- (void)tabSegmentChanged:(LMSegments *)sender {
    [self setActiveTab:[sender selectedIndex]];
    [controller sizeInspector];
}

// --- Recognized text ---

enum { kTextPaneTop = 86, kTextPaneRow = LMSizeControl + LMSpace2 };

- (NSString *)shownText {
    return [[controller document] recognizedTextForPage:[controller currentPage]];
}

- (NSString *)textExplanation {
    LPDocument *doc = [controller document];
    NSUInteger page = [controller currentPage];
    if ([controller isRecognizingText]) return [controller recognitionStatus];
    if (![controller canRecognizeText]) return @"Unlock this PDF to recognize its text.";
    if ([self shownText]) return @"No text was found on this page.";
    if ([doc hasEmbeddedTextOnPage:page]) return @"This page already has selectable text. Press Ctrl+C on the page to copy it.";
    if ([doc isScannedPage:page]) return @"This page is scanned. Recognize its text to select, copy or search it.";
    return @"This page is blank.";
}

- (NSDictionary *)textExplanationAttributes {
    return [NSDictionary dictionaryWithObjectsAndKeys:LMFont(13, NO), NSFontAttributeName,
        LMRawColor(kMuted), NSForegroundColorAttributeName, nil];
}

// Wraps the text to this width and returns the height of the whole pane.
- (CGFloat)layoutTextPaneForWidth:(CGFloat)width {
    BOOL showing = activeTab == LPInspectorText;
    NSString *text = showing ? [self shownText] : nil;
    BOOL some = [text length] > 0, working = [controller isRecognizingText];
    for (NSView *view in [NSArray arrayWithObjects:copyTextBtn, editTextBtn, askTextBtn, hideTextBtn, recognizedText, nil])
        [view setHidden:!some];
    [recognizeBtn setHidden:!showing || some];
    if (!showing) return 0;
    CGFloat w = width - 32, half = floor((w - LMSpace2) / 2);
    BOOL rtl = LPRTL(self);
    LMPalette p = LMPaletteCurrent();
    NSRect bounds = NSMakeRect(0, 0, width, 1);
    if (!some) {
        CGFloat h = ceil(NSHeight([[self textExplanation] boundingRectWithSize:NSMakeSize(w, 1e5)
            options:NSStringDrawingUsesLineFragmentOrigin attributes:[self textExplanationAttributes]]));
        [recognizeBtn configure:working ? @"Cancel" : @"Recognize Page Text (Ctrl+Shift+T)"
                          label:working ? @"Cancel" : @"Recognize Page Text" selected:NO palette:p];
        [recognizeBtn setAction:working ? @selector(cancelTextAction:) : @selector(recognizePageText:)];
        [recognizeBtn setEnabled:[controller canRecognizeText]];
        [recognizeBtn setFrame:NSMakeRect(16, kTextPaneTop + h + LMSpace3, w, LMSizeControl)];
        return NSMaxY([recognizeBtn frame]) + LMSpace4;
    }
    [copyTextBtn configure:@"Copy Page Text" label:@"Copy Page Text" selected:NO palette:p];
    [editTextBtn configure:@"Open in Editor" label:@"Open in Editor" selected:NO palette:p];
    [askTextBtn configure:@"Start an unsent Assistant draft with this text" label:@"Ask Assistant…" selected:NO palette:p];
    [hideTextBtn configure:@"Hide Text" label:@"Hide Text" selected:NO palette:p];
    // Two columns only where the longest label fits.
    NSArray *buttons = [NSArray arrayWithObjects:copyTextBtn, editTextBtn, askTextBtn, hideTextBtn, nil];
    NSUInteger columns = half < 124 ? 1 : 2, i;
    for (i = 0; i < [buttons count]; i++)
        [[buttons objectAtIndex:i] setFrame:LMLogicalRect(bounds, NSMakeRect(16 + (i % columns) * (half + LMSpace2),
            kTextPaneTop + (i / columns) * kTextPaneRow, columns == 1 ? w : half, LMSizeControl), rtl)];
    CGFloat below = kTextPaneTop + (i / columns) * kTextPaneRow + LMSpace1;
    [askTextBtn setEnabled:!working];
    if (![[recognizedText string] isEqual:text]) [recognizedText setString:text];
    [recognizedText setTextColor:LMRawColor(kInk)];
    NSTextContainer *container = [recognizedText textContainer];
    [container setContainerSize:NSMakeSize(w, 1e7)];
    [[recognizedText layoutManager] glyphRangeForTextContainer:container];
    CGFloat h = ceil(NSHeight([[recognizedText layoutManager] usedRectForTextContainer:container])) + LMSpace1;
    [recognizedText setFrame:NSMakeRect(16, below, w, h)];
    return NSMaxY([recognizedText frame]) + LMSpace4;
}

- (CGFloat)contentHeightForWidth:(CGFloat)width {
    if (activeTab == LPInspectorText) return [self layoutTextPaneForWidth:width];
    return MAX(600, 100 + [[[controller document] annotationsForPage:[controller currentPage]] count] * 40);
}

- (void)syncControlsFromDocument {
    LPDocument *doc = [controller document];
    BOOL isImg = (doc && [doc kind] == LPDocumentKindImage);
    NSString *secondLabel = isImg ? @"Adjust" : @"Markup";
    NSButton *secondBtn = [tabSegments buttonAtIndex:1];
    [secondBtn setTitle:secondLabel];
    [secondBtn setToolTip:isImg ? @"Image adjustments" : @"Marks on this page"];
    BOOL hasPages = doc && !isImg && ![doc isLocked];
    if (doc && !hasPages && activeTab == LPInspectorText) activeTab = LPInspectorInfo;
    [[tabSegments buttonAtIndex:2] setEnabled:hasPages];
    [[tabSegments buttonAtIndex:2] setToolTip:hasPages ? @"Recognized text" : @"Recognized text is for unlocked PDFs"];
    [tabSegments setSelectedIndex:activeTab];
    if (isImg) {
        LPImageAdjustments adj = [doc imageAdjustments];
        [brightnessSlider setFloatValue:adj.brightness];
        [contrastSlider setFloatValue:adj.contrast];
        [saturationSlider setFloatValue:adj.saturation];
        [grayscaleBtn setActiveState:adj.grayscale];
        [invertBtn setActiveState:adj.invert];
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)layoutControls {
    LPDocument *doc = [controller document];
    BOOL isImg = (doc && [doc kind] == LPDocumentKindImage);
    BOOL showAdj = (activeTab == 1 && isImg);
    CGFloat segW = MAX(160.0, NSWidth([self bounds]) - 24.0);
    if (!NSEqualRects([tabSegments frame], NSMakeRect(12, 6, segW, 32))) {
        [tabSegments setFrame:NSMakeRect(12, 6, segW, 32)];
    }
    [tabSegments setSelectedIndex:activeTab];

    [brightnessSlider setHidden:!showAdj];
    [contrastSlider setHidden:!showAdj];
    [saturationSlider setHidden:!showAdj];
    [grayscaleBtn setHidden:!showAdj];
    [invertBtn setHidden:!showAdj];
    [flipHBtn setHidden:!showAdj];
    [flipVBtn setHidden:!showAdj];
    [resetAdjBtn setHidden:!showAdj];
    [self layoutTextPaneForWidth:NSWidth([self bounds])];
}

- (void)beginAdjustment { [controller beginAdjustment]; }
- (void)endAdjustment { [controller endAdjustment]; }
- (void)adjustmentSliderChanged:(id)sender {
    LPDocument *doc = [controller document];
    if (!doc || [doc kind] != LPDocumentKindImage) return;
    LPImageAdjustments adj = [doc imageAdjustments];
    adj.brightness = [brightnessSlider floatValue];
    adj.contrast = [contrastSlider floatValue];
    adj.saturation = [saturationSlider floatValue];
    [controller previewAdjustment:adj];
    [self setNeedsDisplay:YES];
}

- (void)toggleGrayscale:(id)sender {
    LPDocument *doc = [controller document];
    if (!doc || [doc kind] != LPDocumentKindImage) return;
    LPImageAdjustments adj = [doc imageAdjustments];
    adj.grayscale = !adj.grayscale;
    [doc setImageAdjustments:adj recordUndo:YES];
    [self syncControlsFromDocument];
    [controller refreshDocumentViews];
}

- (void)toggleInvert:(id)sender {
    LPDocument *doc = [controller document];
    if (!doc || [doc kind] != LPDocumentKindImage) return;
    LPImageAdjustments adj = [doc imageAdjustments];
    adj.invert = !adj.invert;
    [doc setImageAdjustments:adj recordUndo:YES];
    [self syncControlsFromDocument];
    [controller refreshDocumentViews];
}

- (void)resetAdjustments:(id)sender {
    LPDocument *doc = [controller document];
    if (!doc || [doc kind] != LPDocumentKindImage) return;
    [doc resetImageAdjustments];
    [self syncControlsFromDocument];
    [controller refreshDocumentViews];
}

- (CGFloat)drawKV:(NSString *)label value:(NSString *)val atY:(CGFloat)y {
    if (![val length]) val = @"—";
    LMLabel(label, 16, y, 86, 11.5, YES, kMuted);
    LMLabel(val, 104, y, NSWidth([self bounds]) - 118, 11.5, NO, kInk);
    return y + 21.0;
}

- (CGFloat)drawSectionHeader:(NSString *)title atY:(CGFloat)y {
    LMLabel([title uppercaseString], 16, y, NSWidth([self bounds]) - 32, 10.5, YES, kAccent);
    paint(NSMakeRect(16, y + 16, NSWidth([self bounds]) - 32, 1), kHair, 0);
    return y + 24.0;
}

- (void)drawRect:(NSRect)dirty {
    paint(dirty, kInspectorBg, 0);
    paint(NSMakeRect(0, 44, NSWidth([self bounds]), 1), kHair, 0);

    LPDocument *doc = [controller document];
    if (!doc) {
        LMLabel(@"No document loaded.", 16, 64, NSWidth([self bounds]) - 32, 12, NO, kMuted);
        return;
    }

    BOOL isImg = ([doc kind] == LPDocumentKindImage);

    if (activeTab == LPInspectorText) {
        [self drawSectionHeader:[NSString stringWithFormat:@"Recognized Text · Page %lu",
            (unsigned long)[controller currentPage] + 1] atY:56];
        if (![[self shownText] length])
            [[self textExplanation] drawInRect:NSMakeRect(16, kTextPaneTop, NSWidth([self bounds]) - 32,
                NSMinY([recognizeBtn frame]) - kTextPaneTop) withAttributes:[self textExplanationAttributes]];
        return;
    }

    if (activeTab == 1 && isImg) {
        LPImageAdjustments adj = [doc imageAdjustments];
        LMLabel(@"Color and tone", 16, 51, NSWidth([self bounds]) - 32, 10.5, YES, kAccent);
        LMLabel([NSString stringWithFormat:@"Brightness: %+d%%", (int)llround(adj.brightness * 100.0f)],
                16, 70, 228, 11.5, YES, kInk);
        LMLabel([NSString stringWithFormat:@"Contrast: %+d%%", (int)llround(adj.contrast * 100.0f)],
                16, 122, 228, 11.5, YES, kInk);
        LMLabel([NSString stringWithFormat:@"Saturation: %+d%%", (int)llround(adj.saturation * 100.0f)],
                16, 174, 228, 11.5, YES, kInk);
        return;
    }

    if (activeTab == 1 && !isImg) {
        CGFloat y = [self drawSectionHeader:@"Marks on This Page" atY:56];
        NSArray *annots = [doc annotationsForPage:[controller currentPage]];
        if ([annots count] == 0) {
            LMLabel(@"No marks on this page.", 16, y, NSWidth([self bounds]) - 32, 12, NO, kMuted);
            LMLabel(@"Click Markup to sign, highlight, draw or add a note.", 16, y + 22, NSWidth([self bounds]) - 32, 11, NO, kMuted);
            return;
        }
        for (NSUInteger i = 0; i < [annots count] && y < NSHeight([self bounds]) - 36; i++) {
            LPAnnotation *a = [annots objectAtIndex:i];
            NSRect row = NSMakeRect(12, y, NSWidth([self bounds]) - 24, 34);
            paint(row, kSubbarBg, 6);
            drawRoundedStroke(row, 6, kHair, 1.0);
            paint(NSMakeRect(20, y + 11, 10, 10), a->colorHex, 5);
            NSString *desc = [a->text length]
                ? [NSString stringWithFormat:@"%@: %@", [a toolDisplayName], a->text]
                : [a toolDisplayName];
            LMLabel(desc, 36, y + 9, NSWidth([self bounds]) - 76, 11.5, NO, kInk);
            if (!a->fromSourcePDF) {
                LMLabel(@"×", NSWidth([self bounds]) - 30, y + 8, 16, 13, YES, kDanger);
            } else {
                LMLabel(@"PDF", NSWidth([self bounds]) - 42, y + 10, 26, 9.5, YES, kMuted);
            }
            y += 40.0;
        }
        return;
    }

    // Tab 0: Document Inspector
    CGFloat y = [self drawSectionHeader:@"File Information" atY:56];
    y = [self drawKV:@"Name" value:[doc fileName] atY:y];
    y = [self drawKV:@"Format" value:[doc formatLabel] atY:y];
    y = [self drawKV:@"File Size" value:[LPDocument humanReadableFileSize:[doc fileSizeBytes]] atY:y];
    if ([doc fileModifiedDate]) {
        y = [self drawKV:@"Modified" value:LMFormatDateTime([doc fileModifiedDate], nil, LMDateYear) atY:y];
    }
    y = [self drawKV:@"Folder" value:[[doc filePath] stringByDeletingLastPathComponent] atY:y];

    y += 8.0;
    y = [self drawSectionHeader:isImg ? @"Picture" : @"Pages" atY:y];
    NSUInteger cur = [controller currentPage];
    NSSize dsize = [doc displaySizeForPage:cur];
    LPPageState *st = [doc stateForPage:cur];
    if (isImg) {
        NSString *cs = [doc imageColorSpace];
        if ([cs isEqualToString:NSCalibratedRGBColorSpace]) cs = @"RGB";
        else if ([cs isEqualToString:NSDeviceRGBColorSpace]) cs = @"Device RGB";
        else if ([cs isEqualToString:NSCalibratedWhiteColorSpace] || [cs isEqualToString:NSDeviceWhiteColorSpace]) cs = @"Grayscale";
        else if ([cs isEqualToString:NSDeviceCMYKColorSpace]) cs = @"CMYK";
        y = [self drawKV:@"Dimensions" value:[doc sizeText:dsize] atY:y];
        y = [self drawKV:@"Resolution" value:[NSString stringWithFormat:@"%.0f DPI", [doc imageDPI]] atY:y];
        y = [self drawKV:@"Color" value:[NSString stringWithFormat:@"%@ (%ld-bit)",
            cs, (long)[doc imageBitsPerSample]] atY:y];
        y = [self drawKV:@"Transparency" value:[doc imageHasAlpha] ? @"Yes" : @"No" atY:y];
    } else {
        y = [self drawKV:@"Pages" value:[NSString stringWithFormat:@"%lu, showing page %lu",
            (unsigned long)[doc pageCount], (unsigned long)(cur + 1)] atY:y];
        y = [self drawKV:@"Page Size" value:[doc sizeText:dsize] atY:y];
    }
    y = [self drawKV:@"Rotation" value:[NSString stringWithFormat:@"%ld°", (long)(st ? st->rotationDegrees : 0)] atY:y];
    y = [self drawKV:@"Cropped" value:(st && st->hasCrop) ? @"Yes" : @"No" atY:y];
    y = [self drawKV:@"Marks" value:[doc totalAnnotationCount] ? [NSString stringWithFormat:@"%lu", (unsigned long)[doc totalAnnotationCount]] : @"None" atY:y];

    if (!isImg) {
        y += 8.0;
        y = [self drawSectionHeader:@"PDF Details" atY:y];
        y = [self drawKV:@"Title" value:[doc metaTitle] atY:y];
        y = [self drawKV:@"Author" value:[doc metaAuthor] atY:y];
        y = [self drawKV:@"Subject" value:[doc metaSubject] atY:y];
        y = [self drawKV:@"Made In" value:[doc metaCreator] atY:y];
        y = [self drawKV:@"PDF Maker" value:[doc metaProducer] atY:y];
        y = [self drawKV:@"PDF Version" value:[doc metaPDFVersion] atY:y];
        y = [self drawKV:@"Created" value:[doc metaCreationDate] atY:y];
        y = [self drawKV:@"Protected" value:[doc isEncrypted] ? @"Yes" : @"No" atY:y];
    }
}

- (void)mouseDown:(NSEvent *)event {
    LPDocument *doc = [controller document];
    if (!doc || [doc kind] == LPDocumentKindImage || activeTab != 1) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (p.x < NSWidth([self bounds]) - 44) return;
    CGFloat y = 80.0;
    NSArray *annots = [doc annotationsForPage:[controller currentPage]];
    for (NSUInteger i = 0; i < [annots count]; i++) {
        LPAnnotation *a = [annots objectAtIndex:i];
        if (p.y >= y && p.y <= y + 34 && !a->fromSourcePDF) {
            [doc removeAnnotationWithUID:a->uid onPage:[controller currentPage]];
            [controller refreshDocumentViews];
            return;
        }
        y += 40.0;
    }
}

@end

// --- LPWindowController ---

@interface LPWindowController (Internal)
- (void)jumpToMatch:(LPSearchMatch *)match;
- (void)applyAppearance;
- (void)syncSubbarDisclosuresAnimated:(BOOL)animated;
- (void)stopDisclosureTimer;
- (void)cancelPDFSearch;
- (void)addMatches:(NSArray *)found onPage:(NSUInteger)page;
- (void)cancelCopy;
- (void)copyTimerTick:(NSTimer *)sender;
- (void)stopTextJobFor:(LPDocument *)doc;
- (void)refreshProgressIndicator;
- (void)installVersionSaveHooks;
- (void)setRegularViewsHiddenForHistory:(BOOL)hidden;
- (BOOL)openDocumentAtPath:(NSString *)path allowPasswordPrompt:(BOOL)allowPrompt recordRecent:(BOOL)recordRecent;
- (BOOL)openChosen:(NSString *)path password:(NSString *)password recordRecent:(BOOL)recordRecent
              page:(NSUInteger)page search:(NSString *)query guarded:(BOOL)guarded;
@end

@class LPTabItemButton;

@interface LPPreviewTab : NSObject {
@public
    LPDocument *doc;
    NSUInteger page;
    NSPoint origin;
    CGFloat zoom, floor;
    BOOL fit, widthOnly, continuous, outline, loaded, textNoticeDismissed;
    LMCheckpoint *writer;
    NSMutableArray *backJumps, *forwardJumps;
    int lock;
    LPTabItemButton *button;
    LMTabCloseButton *closeButton;
}
@end
@implementation LPPreviewTab
- (instancetype)init {
    if ((self=[super init])) {
        lock = -1;
        backJumps = [NSMutableArray new];
        forwardJumps = [NSMutableArray new];
        fit = continuous = YES;
        zoom = 1;
    }
    return self;
}
- (void)dealloc {
    [doc release];
    [writer release];
    [backJumps release];
    [forwardJumps release];
    if (lock>=0) close(lock);
    [super dealloc];
}
@end

@interface LPWindowController (LPTabPrivate)
- (NSArray *)previewTabs;
- (LPPreviewTab *)activePreviewTab;
- (NSString *)titleForTab:(LPPreviewTab *)item;
- (void)closePreviewTab:(LPPreviewTab *)target;
@end

@interface LPTabItemButton : LMTabItemButton {
@public
    LPPreviewTab *previewTab;
    LPWindowController *controller;
}
@end

@implementation LPTabItemButton
- (NSRect)lumenContextMenuAnchor { return [self bounds]; }
- (NSMenu *)menuForEvent:(NSEvent *)event {
    (void)event;
    if (!controller || !previewTab || [controller isBusyForTabs]) return nil;
    NSArray *list = [controller previewTabs];
    NSUInteger idx = [list indexOfObjectIdenticalTo:previewTab];
    if (idx == NSNotFound) return nil;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Tab"] autorelease];
    NSMenuItem *openItem = [menu addItemWithTitle:@"Open…" action:@selector(openDocumentPanel:) keyEquivalent:@""];
    [openItem setTarget:controller];
    NSMenuItem *vhItem = [menu addItemWithTitle:@"Version History…" action:@selector(contextVersionHistory:) keyEquivalent:@""];
    [vhItem setTarget:self];
    [vhItem setEnabled:![previewTab->doc isLocked] && ![previewTab->doc isEncrypted]];
    NSMenuItem *copyItem = [menu addItemWithTitle:@"Save a Copy…" action:@selector(contextSaveCopy:) keyEquivalent:@""];
    [copyItem setTarget:self];
    NSMenuItem *revealItem = [menu addItemWithTitle:@"Reveal in Files" action:@selector(contextRevealInFiles:) keyEquivalent:@""];
    [revealItem setTarget:self];
    [revealItem setEnabled:[[previewTab->doc filePath] isAbsolutePath]];
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *leftItem = [menu addItemWithTitle:@"Move Tab Left" action:@selector(contextMoveLeft:) keyEquivalent:@""];
    [leftItem setTarget:self];
    [leftItem setEnabled:(idx > 0)];
    NSMenuItem *rightItem = [menu addItemWithTitle:@"Move Tab Right" action:@selector(contextMoveRight:) keyEquivalent:@""];
    [rightItem setTarget:self];
    [rightItem setEnabled:(idx + 1 < [list count])];
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *closeItem = [menu addItemWithTitle:@"Close Tab" action:@selector(contextClose:) keyEquivalent:@""];
    [closeItem setTarget:self];
    return menu;
}
- (void)contextVersionHistory:(id)sender {
    (void)sender;
    if (!controller || !previewTab) return;
    [controller activateTab:previewTab];
    [controller showVersionHistory:nil];
}
- (void)contextSaveCopy:(id)sender {
    (void)sender;
    if (!controller || !previewTab) return;
    [controller activateTab:previewTab];
    [controller saveCopyAction:nil];
}
- (void)contextRevealInFiles:(id)sender {
    (void)sender;
    if (!controller || !previewTab) return;
    [controller activateTab:previewTab];
    [controller revealInFilesAction:nil];
}
- (void)contextMoveLeft:(id)sender {
    (void)sender;
    NSArray *list = [controller previewTabs];
    NSUInteger idx = [list indexOfObjectIdenticalTo:previewTab];
    if (idx != NSNotFound && idx > 0) [controller moveTab:previewTab toIndex:idx - 1];
}
- (void)contextMoveRight:(id)sender {
    (void)sender;
    NSArray *list = [controller previewTabs];
    NSUInteger idx = [list indexOfObjectIdenticalTo:previewTab];
    if (idx != NSNotFound && idx + 1 < [list count]) [controller moveTab:previewTab toIndex:idx + 1];
}
- (void)contextClose:(id)sender {
    (void)sender;
    [controller closePreviewTab:previewTab];
}
@end

@interface LPTabStripView : NSView <LMTabStripDragDelegate> {
@public
    LPWindowController *controller;
    LMTabScrollView *tabScroll;
    LMTabDocumentView *docView;
    LMBarButton *plusButton;
    LMTabOverflowButton *allTabsButton;
    CGFloat stride;
    CGFloat lastWidth;
    NSInteger hoveredIndex;
    NSInteger dropIndex;
    NSUInteger lastTabCount;
    LPPreviewTab *lastActiveTab;
}
- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl;
- (CGFloat)pinnedTrailingWidthForCount:(NSUInteger)count;
- (void)syncFadeSurfaceForSeparateRow:(BOOL)separate keyWindow:(BOOL)keyWin palette:(LMPalette)p;
- (BOOL)cancelTabDrag;
@end

@implementation LPTabStripView
- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl {
    if ((self = [super initWithFrame:frame])) {
        controller = ctrl;
        hoveredIndex = -1;
        dropIndex = -1;
        tabScroll = [[[LMTabScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        docView = (LMTabDocumentView *)[tabScroll documentView];
        [self addSubview:tabScroll];
        plusButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [plusButton setIcon:LMIconPlus];
        [plusButton setTonal:YES];
        [plusButton setTarget:ctrl];
        [plusButton setAction:@selector(openDocumentPanel:)];
        [self addSubview:plusButton];
        allTabsButton = [[[LMTabOverflowButton alloc] initWithFrame:NSZeroRect] autorelease];
        [allTabsButton setTarget:self];
        [allTabsButton setAction:@selector(openAllTabsMenu:)];
        [self addSubview:allTabsButton];
    }
    return self;
}
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point {
    return LMHeaderStripHit(self, [super hitTest:point]);
}
- (CGFloat)pinnedTrailingWidthForCount:(NSUInteger)count {
    CGFloat w = LMSpace3 + LMSizeTarget + LMSpace1;
    if (count > 1) {
        CGFloat allW = [allTabsButton preferredWidthForScale:1.0];
        w += MAX((CGFloat)LMSizeTarget, allW) + LMSpace1;
    }
    return w;
}
- (void)syncFadeSurfaceForSeparateRow:(BOOL)separate keyWindow:(BOOL)keyWin palette:(LMPalette)p {
    if (separate) {
        [tabScroll setFadeSurfaceColor:LMRawColor(p.windowBg)];
    } else {
        unsigned hdr = LMMixHex(p.headerBg, p.accent, keyWin ? LMOpacityHeaderTint : 0.0);
        [tabScroll setFadeSurfaceColor:LMRawColor(hdr)];
    }
}
- (BOOL)cancelTabDrag {
    BOOL canceled = NO;
    for (LPPreviewTab *t in [controller previewTabs]) {
        if (t->button && [t->button cancelActiveDrag]) canceled = YES;
    }
    return canceled;
}
- (void)selectFromMenu:(NSMenuItem *)sender {
    LPPreviewTab *t = [sender representedObject];
    if (t && [[controller previewTabs] containsObject:t]) [controller activateTab:t];
}
- (void)openAllTabsMenu:(id)sender {
    (void)sender;
    if ([controller isBusyForTabs]) return;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Tabs"] autorelease];
    NSMenuItem *openItem = [menu addItemWithTitle:@"Open…" action:@selector(openDocumentPanel:) keyEquivalent:@""];
    [openItem setTarget:controller];
    NSArray *list = [controller previewTabs];
    if ([list count] > 0) {
        [menu addItem:[NSMenuItem separatorItem]];
        LPPreviewTab *cur = [controller activePreviewTab];
        for (LPPreviewTab *t in list) {
            NSString *title = [controller titleForTab:t];
            if ([t->doc isDirty]) title = [@"• " stringByAppendingString:title];
            NSMenuItem *entry = [menu addItemWithTitle:title action:@selector(selectFromMenu:) keyEquivalent:@""];
            [entry setTarget:self];
            [entry setRepresentedObject:t];
            [entry setState:(t == cur) ? NSOnState : NSOffState];
        }
    }
    [allTabsButton showMenu:menu];
}
- (LMTabScrollView *)tabStripScrollViewForButton:(LMTabItemButton *)button {
    (void)button;
    return tabScroll;
}
- (CGFloat)tabStripStrideForButton:(LMTabItemButton *)button {
    (void)button;
    return stride;
}
- (NSUInteger)tabStripCountForButton:(LMTabItemButton *)button {
    (void)button;
    return [[controller previewTabs] count];
}
- (BOOL)tabStripCanInteractWithButton:(LMTabItemButton *)button {
    (void)button;
    return ![controller isBusyForTabs];
}
- (BOOL)tabStripCanReorderButton:(LMTabItemButton *)button {
    (void)button;
    return [[controller previewTabs] count] > 1;
}
- (BOOL)tabStripCanDetachButton:(LMTabItemButton *)button {
    (void)button;
    return NO;
}
- (void)tabStripPreviewDropIndex:(NSInteger)slot forButton:(LMTabItemButton *)button {
    (void)button;
    NSInteger count = (NSInteger)[[controller previewTabs] count];
    NSInteger next = (slot >= 0 && slot < count) ? slot : -1;
    if (dropIndex == next) return;
    dropIndex = next;
    [controller layoutTabs];
}
- (void)tabStripMoveButton:(LMTabItemButton *)button toIndex:(NSUInteger)index {
    LPTabItemButton *tb = (LPTabItemButton *)button;
    if (tb->previewTab) [controller moveTab:tb->previewTab toIndex:index];
}
- (void)tabStripButton:(LMTabItemButton *)button hovered:(BOOL)hovered {
    LPTabItemButton *tb = (LPTabItemButton *)button;
    NSArray *list = [controller previewTabs];
    NSUInteger idx = tb->previewTab ? [list indexOfObjectIdenticalTo:tb->previewTab] : NSNotFound;
    NSInteger next = (hovered && idx != NSNotFound)
        ? (NSInteger)idx
        : ((idx != NSNotFound && hoveredIndex == (NSInteger)idx) ? -1 : hoveredIndex);
    if (hoveredIndex == next) return;
    hoveredIndex = next;
    NSUInteger activeIdx = [list indexOfObjectIdenticalTo:[controller activePreviewTab]];
    [docView setDividerSlots:[list count]
                      stride:stride
                         gap:LMSpace1
                 activeIndex:(activeIdx == NSNotFound ? -1 : (NSInteger)activeIdx)
                hoveredIndex:hoveredIndex
                   dropIndex:dropIndex
                         rtl:LPRTL(self)
                     palette:LMPaletteCurrent()];
}
@end

NSTimeInterval LPPagePatience = 10;

@interface LPPrintSource : NSObject <LMPrintSource> {
@public
    LPDocument *snapshot;
    NSString *jobTitle;
    NSUInteger initialPage;
    BOOL hasAnnotations;
}
@end

@implementation LPPrintSource
- (void)dealloc {
    [snapshot release];
    [jobTitle release];
    [super dealloc];
}
- (NSString *)printJobTitle {
    return [jobTitle length] ? jobTitle : ([snapshot fileName] ?: @"Document");
}
- (NSUInteger)printPageCountForSettings:(LMPrintSettings *)settings {
    (void)settings;
    return MAX((NSUInteger)1, [snapshot pageCount]);
}
- (NSUInteger)initialCurrentPage {
    return MAX((NSUInteger)1, initialPage);
}
- (LMPrintScaleMode)defaultScaleMode {
    return LMPrintScaleFit;
}
- (NSString *)appOptionLabel {
    return hasAnnotations ? @"Options" : nil;
}
- (NSArray *)appOptionChoices {
    return hasAnnotations ? [NSArray arrayWithObject:@"Include my marks"] : nil;
}
- (NSInteger)defaultAppOptionIndex {
    return hasAnnotations ? 1 : 0;
}
static void lpResolvePrintScale(LMPrintSettings *settings, CGFloat *outFactor, BOOL *outFit) {
    LMPrintScaleMode mode = [settings scaleMode];
    *outFit = (mode == LMPrintScaleFit);
    *outFactor = (mode == LMPrintScaleCustom) ? ([settings scalePercent] / 100.0) : 1.0;
}
- (void)drawPrintPage:(NSUInteger)oneBasedPage inRect:(NSRect)paperRect settings:(LMPrintSettings *)settings {
    if (!snapshot || oneBasedPage < 1 || oneBasedPage > [snapshot pageCount]) return;
    NSRect printable = NSInsetRect(paperRect, 24.0, 24.0);
    CGFloat factor = 1.0;
    BOOL fit = YES;
    lpResolvePrintScale(settings, &factor, &fit);
    BOOL incl = !hasAnnotations || ([settings appOptionIndex] != 0);
    [snapshot drawPrintPage:(oneBasedPage - 1)
                     inRect:printable
                scaleFactor:factor
             fitToPrintable:fit
         includeAnnotations:incl
                 monochrome:[settings monochrome]];
}
- (NSData *)printPDFDataForPages:(NSArray *)oneBasedPages
                        settings:(LMPrintSettings *)settings
                           error:(NSString **)errorOut {
    NSSize paperSize = [settings orientedPaperSize];
    NSRect printable = [settings printableRectWithMargin:24.0];
    CGFloat factor = 1.0;
    BOOL fit = YES;
    lpResolvePrintScale(settings, &factor, &fit);
    BOOL incl = !hasAnnotations || ([settings appOptionIndex] != 0);
    return [snapshot printPDFDataForPages:oneBasedPages
                                paperSize:paperSize
                            printableRect:printable
                              scaleFactor:factor
                           fitToPrintable:fit
                       includeAnnotations:incl
                               monochrome:[settings monochrome]
                                    error:errorOut];
}
@end

@interface LPWindow : LMDocumentWindow
@end
@implementation LPWindow
- (NSString *)lumenDocumentTitle {
    LPWindowController *ctrl = (LPWindowController *)[self delegate];
    LPPreviewTab *tab = ctrl ? [ctrl activePreviewTab] : nil;
    if (tab) return [ctrl titleForTab:tab];
    return [[ctrl document] fileName];
}
- (NSMenu *)lumenDocumentMenu {
    LPWindowController *ctrl = (LPWindowController *)[self delegate];
    if (!ctrl || ![ctrl document] || ![[[ctrl document] filePath] isAbsolutePath] ||
        [ctrl isShowingVersionHistory] || [LMReview activeIn:self] || [LMPrintSheet activeIn:self]) return nil;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Document"] autorelease];
    NSMenuItem *vh = [menu addItemWithTitle:@"Version History…" action:@selector(showVersionHistory:) keyEquivalent:@""];
    NSMenuItem *copy = [menu addItemWithTitle:@"Save a Copy…" action:@selector(saveCopyAction:) keyEquivalent:@""];
    NSMenuItem *reveal = [menu addItemWithTitle:@"Reveal in Files" action:@selector(revealInFilesAction:) keyEquivalent:@""];
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *exp = [menu addItemWithTitle:@"Export…" action:@selector(exportDocumentPanel:) keyEquivalent:@""];
    NSMenuItem *printItem = [menu addItemWithTitle:@"Print…" action:@selector(printDocumentAction:) keyEquivalent:@""];
    NSMenuItem *info = [menu addItemWithTitle:@"File Information" action:@selector(toggleInspector:) keyEquivalent:@""];
    for (NSMenuItem *item in [NSArray arrayWithObjects:vh, copy, reveal, exp, printItem, info, nil]) {
        [item setTarget:ctrl];
        [item setEnabled:[ctrl validateMenuItem:item]];
    }
    return menu;
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) &&
        [(LPWindowController *)[self delegate] handleKey:event]) return YES;
    return [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent *)event {
    if ([event type]==NSKeyDown && [(LPWindowController *)[self delegate] handleKey:event]) return;
    [super sendEvent:event];
}
@end

@implementation LPWindowController
#import "LPWork.inc"
#import "LPTabs.inc"
#import "LPText.inc"

- (void)dealloc {
    [self stopTextJob];
    [textTasks release];
    [noticeReveal stop];
    [noticeReveal release];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [self stopDisclosureTimer];
    [self cancelPDFSearch];
    [self detachAllDrafts];
    [sessionCheckpoint release];
    [sessionAwaited release];
    [tabs release];
    [additionalFiles release];
    [pendingOpen release];
    [lumenTheme release];
    [window release];
    [document release];
    [toolButtons release];
    [swatchButtons release];
    [searchQuery release];
    [mutableSearchMatches release];
    [searchMatches release];
    [bannerText release];
    [startupDocumentPath release];
    [startupSearchQuery release];
    [awaitingPasswordPath release];
    [versionsStore release];
    [versionsStorePath release];
    [versionComparison release];
    [versionReturnFocus release];
    [super dealloc];
}

- (void)applicationWillTerminate:(NSNotification *)note { [self stopTextJob]; }

- (void)windowWillClose:(NSNotification *)note {
    windowClosed = YES;
    [self stopTextJob];
    [self stopDisclosureTimer];
    [self cancelPDFSearch];
    [self cancelCopy];
    [self detachAllDrafts];
}

static NSString *LPDecodeLocalPath(NSString *entry) {
    if (![entry isKindOfClass:[NSString class]] || ![entry length]) return nil;
    if ([entry rangeOfString:@"file://" options:NSCaseInsensitiveSearch | NSAnchoredSearch].location != NSNotFound) {
        NSURL *url = [NSURL URLWithString:entry];
        if ([url isFileURL]) {
            NSString *host = [url host];
            if ([host length] && [host caseInsensitiveCompare:@"localhost"] != NSOrderedSame) return nil;
            NSString *path = [url path];
            return [path isAbsolutePath] ? path : nil;
        }
        NSString *rest = [entry substringFromIndex:7];
        if ([rest rangeOfString:@"localhost/" options:NSCaseInsensitiveSearch | NSAnchoredSearch].location != NSNotFound) {
            rest = [rest substringFromIndex:9];
        } else if (![rest hasPrefix:@"/"]) {
            return nil;
        }
        NSString *decoded = [rest stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        return [decoded isAbsolutePath] ? decoded : nil;
    }
    if ([entry rangeOfString:@"://"].location != NSNotFound) return nil;
    if (![entry isAbsolutePath]) {
        NSString *caller = [[[NSProcessInfo processInfo] environment] objectForKey:@"LUMEN_CALLER_PWD"];
        NSString *base = [caller isAbsolutePath] ? caller : [[NSFileManager defaultManager] currentDirectoryPath];
        return [[base stringByAppendingPathComponent:entry] stringByStandardizingPath];
    }
    return entry;
}

- (id)init {
    self = [super init];
    if (self) {
        draftLock = -1;
        pendingOpen = [NSMutableArray new];
        tabs = [NSMutableArray new];
        additionalFiles = [NSMutableArray new];
        zoomScale = 1.0;
        fitting = YES;
        fitToWidth = YES;
        continuousScroll = YES;
        searchQuery = [@"" copy];
        mutableSearchMatches = [[NSMutableArray alloc] init];
        searchMatches = [[NSArray alloc] init];
        currentMatchIndex = -1;
    }
    return self;
}

- (NSString *)startupDocumentPath { return startupDocumentPath; }
- (NSString *)startupSearchQuery { return startupSearchQuery; }
- (NSUInteger)startupPage { return startupPage; }

- (void)parseLaunchArgumentsFromArray:(NSArray *)args {
    [startupDocumentPath release]; startupDocumentPath = nil;
    [startupSearchQuery release]; startupSearchQuery = nil;
    [additionalFiles removeAllObjects];
    startupOpenInspector = NO;
    startupOpenMarkup = NO;
    startupNoRecent = startupGuarded = NO;
    startupPage = 0;
    BOOL literal = NO;
    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *arg = [args objectAtIndex:i];
        if (!literal && [arg isEqualToString:@"--"]) {
            literal = YES;
            continue;
        }
        // Skip standard GNUstep flag-value pairs
        if (!literal && ([arg hasPrefix:@"-GS"] || [arg hasPrefix:@"-NS"] || [arg isEqualToString:@"-Display"])) {
            if (i + 1 < [args count]) i++;
            continue;
        }
        if (!literal && [arg isEqualToString:@"-Document"] && i + 1 < [args count]) {
            NSString *decoded = LPDecodeLocalPath([args objectAtIndex:++i]);
            if ([decoded length]) {
                [startupDocumentPath release];
                startupDocumentPath = [decoded copy];
            }
            continue;
        }
        if (!literal && [arg isEqualToString:@"-Inspector"] && i + 1 < [args count]) {
            startupOpenInspector = [[[args objectAtIndex:++i] uppercaseString] isEqualToString:@"YES"];
            continue;
        }
        if (!literal && [arg isEqualToString:@"-Markup"] && i + 1 < [args count]) {
            startupOpenMarkup = [[[args objectAtIndex:++i] uppercaseString] isEqualToString:@"YES"];
            continue;
        }
        if (!literal && [arg isEqualToString:@"-LumenNoRecent"] && i + 1 < [args count]) {
            startupNoRecent = [[[args objectAtIndex:++i] uppercaseString] isEqualToString:@"YES"];
            continue;
        }
        if (!literal && [arg isEqualToString:@"-LumenGuarded"] && i + 1 < [args count]) {
            startupGuarded = [[[args objectAtIndex:++i] uppercaseString] isEqualToString:@"YES"];
            continue;
        }
        if (!literal && ([arg isEqualToString:@"-Search"] || [arg isEqualToString:@"-Find"]) && i + 1 < [args count]) {
            [startupSearchQuery release];
            startupSearchQuery = [[args objectAtIndex:++i] copy];
            continue;
        }
        if (!literal && [arg isEqualToString:@"-Page"] && i + 1 < [args count]) {
            NSInteger parsedPage = [[args objectAtIndex:++i] integerValue];
            startupPage = parsedPage > 0 ? (NSUInteger)parsedPage : 0;
            continue;
        }
        if (literal || ![arg hasPrefix:@"-"]) {
            NSString *decoded = LPDecodeLocalPath(arg);
            if (![decoded length]) continue;
            if (![startupDocumentPath length]) startupDocumentPath = [decoded copy];
            else [additionalFiles addObject:decoded];
        }
    }
}

- (void)parseLaunchArguments {
    [self parseLaunchArgumentsFromArray:[[NSProcessInfo processInfo] arguments]];
}

static NSComparisonResult lpSortSheetsLast(id a, id b, void *ctx) {
    (void)ctx;
    BOOL aSheet = [a isKindOfClass:[LMReview class]] || [a isKindOfClass:[LMPrintSheet class]];
    BOOL bSheet = [b isKindOfClass:[LMReview class]] || [b isKindOfClass:[LMPrintSheet class]];
    if (aSheet != bSheet) return aSheet ? NSOrderedDescending : NSOrderedAscending;
    return NSOrderedSame;
}

static void lpEnsureSheetsOnTop(NSView *surface) {
    [surface sortSubviewsUsingFunction:lpSortSheetsLast context:NULL];
}

- (void)loadLumenTheme {
    if ([NSStringFromClass([[GSTheme theme] class]) isEqualToString:@"LumenTheme"]) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *bundleParent = [[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent];
    NSString *grandParent = [bundleParent stringByDeletingLastPathComponent];
    NSArray *candidates = [NSArray arrayWithObjects:
        [[NSUserDefaults standardUserDefaults] stringForKey:@"GSTheme"] ?: @"",
        @"/work/build/Lumen.theme",
        @"/theme/Lumen.theme",
        [bundleParent stringByAppendingPathComponent:@"Lumen.theme"],
        [grandParent stringByAppendingPathComponent:@"Lumen.theme"],
        nil];
    for (NSString *path in candidates) {
        if (![path length] || ![fm fileExistsAtPath:path]) continue;
        GSTheme *t = [GSTheme loadThemeNamed:path];
        if (t && [NSStringFromClass([t class]) isEqualToString:@"LumenTheme"]) {
            lumenTheme = [t retain];
            [[NSUserDefaults standardUserDefaults] registerDefaults:
                [NSDictionary dictionaryWithObject:path forKey:@"GSTheme"]];
            [GSTheme setTheme:lumenTheme];
            break;
        }
    }
}

- (NSMenuItem *)addMenuItem:(NSMenu *)menu title:(NSString *)title action:(SEL)act key:(NSString *)eq target:(id)tgt {
    NSMenuItem *it = [menu addItemWithTitle:title action:act keyEquivalent:eq];
    if (tgt) [it setTarget:tgt];
    return it;
}

- (void)installMainMenu {
    NSMenu *mainMenu = [[[NSMenu alloc] initWithTitle:@"Lumen Preview"] autorelease];

    // Preview menu
    NSMenu *appMenu = [[[NSMenu alloc] initWithTitle:@"Lumen Preview"] autorelease];
    [[mainMenu addItemWithTitle:@"Lumen Preview" action:NULL keyEquivalent:@""] setSubmenu:appMenu];
    [self addMenuItem:appMenu title:@"About Lumen Preview" action:@selector(showAboutPanel:) key:@"" target:self];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:appMenu title:@"Quit Preview" action:@selector(terminate:) key:@"q" target:NSApp];

    // File menu
    NSMenu *fileMenu = [[[NSMenu alloc] initWithTitle:@"File"] autorelease];
    [[mainMenu addItemWithTitle:@"File" action:NULL keyEquivalent:@""] setSubmenu:fileMenu];
    [self addMenuItem:fileMenu title:@"Open…" action:@selector(openDocumentPanel:) key:@"o" target:self];
    [fileMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:fileMenu title:@"Save a Copy…" action:@selector(saveCopyAction:) key:@"s" target:self];
    [self addMenuItem:fileMenu title:@"Save As PDF…" action:@selector(saveAsPDFAction:) key:@"S" target:self];
    [self addMenuItem:fileMenu title:@"Export…" action:@selector(exportDocumentPanel:) key:@"e" target:self];
    [self addMenuItem:fileMenu title:@"Export Current Page as PNG…" action:@selector(exportCurrentPagePNG:) key:@"" target:self];
    [fileMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *historyItem = [self addMenuItem:fileMenu title:@"Version History"
                                         action:@selector(showVersionHistory:) key:@"h" target:self];
    [historyItem setKeyEquivalentModifierMask:NSCommandKeyMask | NSAlternateKeyMask];
    [self addMenuItem:fileMenu title:@"Reveal in Files" action:@selector(revealInFilesAction:) key:@"" target:self];
    [fileMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:fileMenu title:@"Print…" action:@selector(printDocumentAction:) key:@"p" target:self];
    [fileMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:fileMenu title:@"Close Tab" action:@selector(closeTab:) key:@"w" target:self];
    [self addMenuItem:fileMenu title:@"Close Window" action:@selector(performClose:) key:@"W" target:window];

    // Edit menu
    NSMenu *editMenu = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [[mainMenu addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""] setSubmenu:editMenu];
    [self addMenuItem:editMenu title:@"Undo" action:@selector(undoAction:) key:@"z" target:self];
    [self addMenuItem:editMenu title:@"Redo" action:@selector(redoAction:) key:@"Z" target:self];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:editMenu title:@"Copy" action:@selector(copyAction:) key:@"c" target:self];
    [self addMenuItem:editMenu title:@"Delete Selected Annotation" action:@selector(deleteSelectedAnnotationAction:) key:@"" target:self];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:editMenu title:@"Find…" action:@selector(focusSearch:) key:@"f" target:self];
    [self addMenuItem:editMenu title:@"Find Next" action:@selector(findNextMatch:) key:@"g" target:self];
    [self addMenuItem:editMenu title:@"Find Previous" action:@selector(findPrevMatch:) key:@"G" target:self];

    // View menu
    NSMenu *viewMenu = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    [[mainMenu addItemWithTitle:@"View" action:NULL keyEquivalent:@""] setSubmenu:viewMenu];
    [self addMenuItem:viewMenu title:@"Toggle Sidebar" action:@selector(toggleSidebar:) key:@"1" target:self];
    [self addMenuItem:viewMenu title:@"Reset Sidebar" action:@selector(resetSidebar:) key:@"" target:self];
    [self addMenuItem:viewMenu title:@"File Information" action:@selector(toggleInspector:) key:@"i" target:self];
    [self addMenuItem:viewMenu title:@"Toggle Markup Bar" action:@selector(toggleMarkupBar:) key:@"A" target:self];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:viewMenu title:@"Continuous Scroll" action:@selector(setContinuousMode:) key:@"" target:self];
    [self addMenuItem:viewMenu title:@"Single Page" action:@selector(setSinglePageMode:) key:@"" target:self];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:viewMenu title:@"Zoom In" action:@selector(zoomIn:) key:@"=" target:self];
    [self addMenuItem:viewMenu title:@"Zoom Out" action:@selector(zoomOut:) key:@"-" target:self];
    [self addMenuItem:viewMenu title:@"Actual Size (100%)" action:@selector(zoomActualSize:) key:@"0" target:self];
    [self addMenuItem:viewMenu title:@"Zoom to Fit" action:@selector(zoomToFit:) key:@"9" target:self];
    [self addMenuItem:viewMenu title:@"Fit Width" action:@selector(zoomFitWidth:) key:@"" target:self];

    // Tools menu
    NSMenu *toolsMenu = [[[NSMenu alloc] initWithTitle:@"Tools"] autorelease];
    [[mainMenu addItemWithTitle:@"Tools" action:NULL keyEquivalent:@""] setSubmenu:toolsMenu];
    [self addMenuItem:toolsMenu title:@"Rotate Left" action:@selector(rotateLeft:) key:@"l" target:self];
    [self addMenuItem:toolsMenu title:@"Rotate Right" action:@selector(rotateRight:) key:@"r" target:self];
    [self addMenuItem:toolsMenu title:@"Flip Horizontal" action:@selector(flipHorizontal:) key:@"" target:self];
    [self addMenuItem:toolsMenu title:@"Flip Vertical" action:@selector(flipVertical:) key:@"" target:self];
    [toolsMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:toolsMenu title:@"Crop Page / Image" action:@selector(toggleCropMode:) key:@"k" target:self];
    [self addMenuItem:toolsMenu title:@"Reset Crop" action:@selector(resetCropAction:) key:@"" target:self];
    [toolsMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:toolsMenu title:@"Change Line Thickness" action:@selector(cycleStrokeWidth:) key:@"" target:self];
    NSInteger index = 0;
    for (NSString *color in [@"Red Orange Green Blue Purple Black" componentsSeparatedByString:@" "]) {
        NSMenuItem *item = [self addMenuItem:toolsMenu title:[@"Use " stringByAppendingString:color]
            action:@selector(selectMarkupSwatch:) key:@"" target:self];
        [item setTag:index++];
    }
    [self addMenuItem:toolsMenu title:@"Remove Marks on This Page" action:@selector(clearPageAnnotationsAction:) key:@"" target:self];
    [toolsMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:toolsMenu title:@"Recognize Page Text" action:@selector(recognizePageText:) key:@"T" target:self];
    [self addMenuItem:toolsMenu title:@"Recognize All Pages" action:@selector(recognizeAllPages:) key:@"" target:self];

    // Go menu
    NSMenu *goMenu = [[[NSMenu alloc] initWithTitle:@"Go"] autorelease];
    [[mainMenu addItemWithTitle:@"Go" action:NULL keyEquivalent:@""] setSubmenu:goMenu];
    [self addMenuItem:goMenu title:@"Previous Page" action:@selector(previousPage:) key:@"[" target:self];
    [self addMenuItem:goMenu title:@"Next Page" action:@selector(nextPage:) key:@"]" target:self];
    [self addMenuItem:goMenu title:@"First Page" action:@selector(firstPage:) key:@"" target:self];
    [self addMenuItem:goMenu title:@"Last Page" action:@selector(lastPage:) key:@"" target:self];

    // Window menu
    NSMenu *windowMenu = [[[NSMenu alloc] initWithTitle:@"Window"] autorelease];
    [[mainMenu addItemWithTitle:@"Window" action:NULL keyEquivalent:@""] setSubmenu:windowMenu];
    [self addMenuItem:windowMenu title:@"Minimize" action:@selector(performMiniaturize:) key:@"m" target:nil];
    [windowMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:windowMenu title:@"Next Tab" action:@selector(nextTabAction:) key:@"" target:self];
    [self addMenuItem:windowMenu title:@"Previous Tab" action:@selector(previousTabAction:) key:@"" target:self];
    [self addMenuItem:windowMenu title:@"Move Tab Left" action:@selector(moveTabLeft:) key:@"" target:self];
    [self addMenuItem:windowMenu title:@"Move Tab Right" action:@selector(moveTabRight:) key:@"" target:self];

    [NSApp setMainMenu:mainMenu];
}

- (void)showAboutPanel:(id)sender {
    NSAlert *a = [[[NSAlert alloc] init] autorelease];
    [a setMessageText:@"Lumen Preview"];
    [a setInformativeText:@"Native GNUstep / LumenKit PDF & Image viewer, annotator, cropper, and PRICE-inspired image adjuster.\nPowered by Poppler GLib and Cairo. Licensed GPL-2.0-or-later."];
    [a addButtonWithTitle:@"OK"];
    [a runModal];
}

- (void)startApplication {
    [self installVersionSaveHooks];
    if (!pendingOpen) pendingOpen = [NSMutableArray new];
    if (!tabs) tabs = [NSMutableArray new];
    if (!additionalFiles) additionalFiles = [NSMutableArray new];
    sessionCheckpoint = [[LMCheckpoint alloc] initWithPath:
        [[self stateDirectory] stringByAppendingPathComponent:@"session.plist"] byteLimit:1024*1024];
    [self parseLaunchArguments];
    [self loadLumenTheme];


    zoomScale = 1.0;
    fitToWidth = YES;
    continuousScroll = YES;
    sidebarState.navigationWidth = [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenSidebarWidth"];
    sidebarState.navigationHidden = [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenSidebarHidden"];
    inspectorVisible = startupOpenInspector;
    markupBarVisible = startupOpenMarkup;
    activeTool = LPToolSelect;
    activeColorHex = 0xef4444;
    activeStrokeWidth = 2.4;
    if (!searchQuery) searchQuery = [@"" copy];
    if (!mutableSearchMatches) mutableSearchMatches = [[NSMutableArray alloc] init];
    if (!searchMatches) searchMatches = [[NSArray alloc] init];
    currentMatchIndex = -1;
    toolButtons = [[NSMutableArray alloc] init];
    swatchButtons = [[NSMutableArray alloc] init];

    NSRect frame = NSMakeRect(0, 0, 1280, 820);
    window = [[LPWindow alloc] initWithContentRect:frame
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
          backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setAcceptsMouseMovedEvents:YES];
    [window setDelegate:self];
    [self installMainMenu];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin, 380)];
    [window setTitle:@"Lumen Preview"];

    surface = [[[LPSurfaceView alloc] initWithFrame:frame controller:self] autorelease];
    [window setContentView:surface];
    tabStrip = [[[LPTabStripView alloc] initWithFrame:NSMakeRect(0, 0, 320, 40) controller:self] autorelease];
    [surface addSubview:tabStrip];

    // --- Sub-bar spring disclosure containers ---
    findBarView = [[[LPSubbarRevealView alloc] initWithFrame:NSZeroRect controller:self crop:NO] autorelease];
    [findBarView setHidden:YES];
    [surface addSubview:findBarView];

    markupBarView = [[[LPSubbarRevealView alloc] initWithFrame:NSZeroRect controller:self crop:NO] autorelease];
    [markupBarView setHidden:YES];
    [surface addSubview:markupBarView];

    cropBarView = [[[LPSubbarRevealView alloc] initWithFrame:NSZeroRect controller:self crop:YES] autorelease];
    [cropBarView setHidden:YES];
    [surface addSubview:cropBarView];

    // --- Header toolbar controls (positioned cleanly in layoutMainWindow) ---
    sidebarBtn   = makePillBtn(surface, @"", NSMakeRect(0, 14, 32, 30), LPBtnSecondary, LPGlyphSidebar, self, @selector(toggleSidebar:));
    zoomGroup = [[[LMButtonGroup alloc] initWithFrame:NSMakeRect(0, 14, 124, LMSizeTarget)] autorelease];
    [zoomGroup setOutlined:YES];
    [zoomGroup setEqualWidths:NO];
    [zoomGroup setGroupLabel:@"Zoom controls"];
    [zoomGroup setFont:LMFont(12.5, NO)];
    zoomOutBtn   = [zoomGroup addItemWithTitle:@"" icon:LMIconMinus command:@"Zoom out (Ctrl+-)" target:self action:@selector(zoomOut:)];
    zoomLabelBtn = [zoomGroup addItemWithTitle:@"100%" icon:-1 command:@"Actual size (Ctrl+0)" target:self action:@selector(zoomActualSize:)];
    zoomInBtn    = [zoomGroup addItemWithTitle:@"" icon:LMIconPlus command:@"Zoom in (Ctrl+=)" target:self action:@selector(zoomIn:)];
    [surface addSubview:zoomGroup];
    fitBtn       = makePillBtn(surface, @"Fit", NSMakeRect(0, 14, 48, 30), LPBtnSecondary, LPGlyphFit, self, @selector(zoomToFit:));
    rotLeftBtn   = makePillBtn(surface, @"", NSMakeRect(0, 14, 30, 30), LPBtnSecondary, LPGlyphRotateLeft, self, @selector(rotateLeft:));
    rotRightBtn  = makePillBtn(surface, @"", NSMakeRect(0, 14, 30, 30), LPBtnSecondary, LPGlyphRotateRight, self, @selector(rotateRight:));
    cropBtn      = makePillBtn(surface, @"Crop", NSMakeRect(0, 14, 64, 30), LPBtnSecondary, LPGlyphCrop, self, @selector(toggleCropMode:));
    markupBtn    = makePillBtn(surface, @"Markup", NSMakeRect(0, 14, 78, 30), LPBtnSecondary, LPGlyphMarkup, self, @selector(toggleMarkupBar:));

    searchField = [[[NSSearchField alloc] initWithFrame:NSMakeRect(0, 15, 180, 28)] autorelease];
    [searchField setFont:LMFont(12.5, NO)];
    [searchField setTextColor:LMRawColor(kInk)];
    [[searchField cell] setPlaceholderString:@"Search PDF…"];
    [searchField setTarget:self];
    [searchField setAction:@selector(searchSubmitted:)];
    [surface addSubview:searchField];

    searchPrevBtn = makePillBtn(surface, @"", NSMakeRect(0, 14, 26, 30), LPBtnSecondary, LPGlyphPrev, self, @selector(findPrevMatch:));
    searchNextBtn = makePillBtn(surface, @"", NSMakeRect(0, 14, 26, 30), LPBtnSecondary, LPGlyphNext, self, @selector(findNextMatch:));
    inspectorBtn  = makePillBtn(surface, @"", NSMakeRect(0, 14, 32, 30), LPBtnSecondary, LPGlyphInspector, self, @selector(toggleInspector:));
    copyImageBtn = makePillBtn(surface, @"Copy Image", NSZeroRect, LPBtnSecondary, LPGlyphNone, self, @selector(copyPageTextAction:));
    [copyImageBtn setToolTip:@"Copy image with edits (Ctrl+C)"];
    exportBtn = [[[LMSplitButton alloc] initWithFrame:NSMakeRect(0, 14, 118, LMSizeTarget)
        title:@"Export" target:self action:@selector(exportDocumentPanel:)] autorelease];
    [exportBtn setIcon:LMIconUp];
    [exportBtn setPrimary:YES];
    [exportBtn setFont:LMFont(12.5, YES)];
    [exportBtn setPrimaryLabel:@"Export document (Ctrl+E)"];
    [exportBtn setMenuLabel:@"More export and save actions"];
    [exportBtn setMenuProvider:self];
    [surface addSubview:exportBtn];
    openBtn       = makePillBtn(surface, @"Open", NSMakeRect(0, 14, 68, 30), LPBtnSecondary, LPGlyphOpen, self, @selector(openDocumentPanel:));

    // --- Markup sub-bar controls ---
    struct { LPAnnotationTool tool; LPGlyph glyph; NSString *label; CGFloat width; } tdefs[] = {
        { LPToolSelect,    LPGlyphSelect,    @"Select",    72 },
        { LPToolHighlight, LPGlyphHighlight, @"Highlight", 96 },
        { LPToolRectangle, LPGlyphRect,      @"Box",      64 },
        { LPToolEllipse,   LPGlyphEllipse,   @"Oval",      64 },
        { LPToolArrow,     LPGlyphArrow,     @"Arrow",     74 },
        { LPToolText,      LPGlyphText,      @"Text",      62 },
        { LPToolNote,      LPGlyphNote,      @"Note",      64 },
        { LPToolFreehand,  LPGlyphPen,       @"Pen",       60 }
    };
    toolSelectionMark = [[[LPToolSelectionMark alloc] initWithFrame:NSZeroRect] autorelease];
    [markupBarView addSubview:toolSelectionMark];
    toolMark = [[[LMBarMark alloc] initWithFrame:NSZeroRect] autorelease];
    [markupBarView addSubview:toolMark];
    for (NSUInteger i = 0; i < sizeof(tdefs)/sizeof(tdefs[0]); i++) {
        LPPillButton *tb = makePillBtn(markupBarView, tdefs[i].label, NSMakeRect(0, 0, tdefs[i].width, 28),
                                       LPBtnSecondary, tdefs[i].glyph, self, @selector(selectMarkupTool:));
        [tb setDrawsSelectedBackground:NO];
        [tb setTag:(NSInteger)tdefs[i].tool];
        if (tdefs[i].tool == LPToolFreehand) [tb setToolTip:@"Draw or sign by hand"];
        [toolButtons addObject:tb];
    }
    for (LPPillButton *tb in toolButtons) [tb setPeerGroup:toolButtons];
    for (NSUInteger i = 0; i < kMarkupSwatchCount; i++) {
        LPPillButton *sb = makePillBtn(markupBarView, @"", NSMakeRect(0, 0, 24, 24),
                                       LPBtnGhost, LPGlyphNone, self, @selector(selectMarkupSwatch:));
        [sb setToolTip:[[@"Red Orange Green Blue Purple Black" componentsSeparatedByString:@" "] objectAtIndex:i]];
        [sb setTag:(NSInteger)i];
        [sb setSwatchHex:kMarkupSwatches[i]];
        [swatchButtons addObject:sb];
    }
    for (LPPillButton *sb in swatchButtons) [sb setPeerGroup:swatchButtons];
    strokeBtn      = makePillBtn(markupBarView, @"Medium", NSMakeRect(0, 0, 48, 28), LPBtnSecondary, LPGlyphNone, self, @selector(cycleStrokeWidth:));
    undoBtn        = makePillBtn(markupBarView, @"Undo", NSMakeRect(0, 0, 66, 28), LPBtnSecondary, LPGlyphUndo, self, @selector(undoAction:));
    clearMarkupBtn = makePillBtn(markupBarView, @"Clear", NSMakeRect(0, 0, 66, 28), LPBtnDanger, LPGlyphTrash, self, @selector(clearPageAnnotationsAction:));

    // --- Crop sub-bar controls ---
    applyCropBtn  = makePillBtn(cropBarView, @"Apply Crop", NSMakeRect(0, 0, 96, 26), LPBtnPrimary, LPGlyphNone, self, @selector(applyCropAction:));
    resetCropBtn  = makePillBtn(cropBarView, @"Reset Crop", NSMakeRect(0, 0, 90, 26), LPBtnSecondary, LPGlyphNone, self, @selector(resetCropAction:));
    cancelCropBtn = makePillBtn(cropBarView, @"Cancel", NSMakeRect(0, 0, 68, 26), LPBtnSecondary, LPGlyphNone, self, @selector(cancelCropAction:));

    // --- Status banner dismiss ---
    bannerDismissBtn = makePillBtn(surface, @"Dismiss", NSMakeRect(0, 0, 70, 24), LPBtnSecondary, LPGlyphNone, self, @selector(dismissBanner:));

    // --- Welcome open button ---
    welcomeOpenBtn = makePillBtn(surface, @"Open Document…", NSMakeRect(0, 0, 154, 34), LPBtnPrimary, LPGlyphOpen, self, @selector(openDocumentPanel:));

    // --- Footer page navigation buttons ---
    prevPageBtn = makePillBtn(surface, @"", NSMakeRect(0, 0, 24, 22), LPBtnGhost, LPGlyphPrev, self, @selector(previousPage:));
    nextPageBtn = makePillBtn(surface, @"", NSMakeRect(0, 0, 24, 22), LPBtnGhost, LPGlyphNext, self, @selector(nextPage:));

    // --- Sidebar pane with spring-driven LMSegments mode switcher ---
    sideModeSegments = [[[LMSegments alloc] initWithFrame:NSMakeRect(8, 8, kSidebarW - 17, 32)
        labels:[NSArray arrayWithObjects:@"Pages", @"Outline", nil]
        target:self action:@selector(sidebarModeChanged:)] autorelease];
    [[sideModeSegments buttonAtIndex:0] setToolTip:@"Page thumbnails"];
    [[sideModeSegments buttonAtIndex:1] setToolTip:@"Document outline"];

    sidebarScroll = [[[LMScrollView alloc] initWithFrame:NSMakeRect(0, 0, kSidebarW - 1, 500)] autorelease];
    [sidebarScroll setBorderType:NSNoBorder];
    [sidebarScroll setHasVerticalScroller:YES];
    [sidebarScroll setHasHorizontalScroller:NO];
    [sidebarScroll setAutohidesScrollers:NO];
    [sidebarScroll setDrawsBackground:YES];
    thumbnailView = [[[LPThumbnailListView alloc] initWithFrame:NSMakeRect(0, 0, kSidebarW - 14, 500) controller:self] autorelease];
    [sidebarScroll setDocumentView:thumbnailView];


    // --- Center document canvas ---
    canvasScroll = [[[LMScrollView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)] autorelease];
    [canvasScroll setBorderType:NSNoBorder];
    [canvasScroll setHasVerticalScroller:YES];
    [canvasScroll setHasHorizontalScroller:YES];
    [canvasScroll setAutohidesScrollers:NO];
    [canvasScroll setDrawsBackground:YES];
    canvasView = [[[LPDocumentCanvasView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600) controller:self] autorelease];
    [canvasScroll setDocumentView:canvasView];
    [surface addSubview:canvasScroll];
    [surface addSubview:sidebarScroll];
    [surface addSubview:sideModeSegments];
    textNotice = [[[LPTextNoticeView alloc] initWithFrame:NSZeroRect controller:self] autorelease];
    [surface addSubview:textNotice];

    [[canvasScroll contentView] setPostsBoundsChangedNotifications:YES];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(canvasScrolled:)
                                                 name:NSViewBoundsDidChangeNotification
                                               object:[canvasScroll contentView]];

    [self applyAppearance];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(checkpointFinished:) name:LMCheckpointDidFinish object:nil];
    [center addObserver:self selector:@selector(applicationWillTerminate:) name:NSApplicationWillTerminateNotification object:nil];
    [center addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(pageDrawn:) name:LPDocumentDidDrawNotification object:nil];
    [center addObserver:self selector:@selector(appearanceChanged:) name:@"GSThemeDidActivateNotification" object:nil];
    [center addObserver:self selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];

    // --- Right Document Inspector ---
    inspectorView = [[[LPInspectorView alloc] initWithFrame:NSMakeRect(0, 0, kInspectorW, 600) controller:self] autorelease];
    inspectorScroll = [[[LMScrollView alloc] initWithFrame:[inspectorView frame]] autorelease];
    [inspectorScroll setBorderType:NSNoBorder];
    [inspectorScroll setHasVerticalScroller:YES];
    [inspectorScroll setDocumentView:inspectorView];
    [surface addSubview:inspectorScroll];
    backBtn = makePillBtn(surface,@"Back",NSZeroRect,LPBtnSecondary,LPGlyphPrev,self,@selector(toggleInspector:));
    moreBtn = makePillBtn(surface, @"More", NSZeroRect, LPBtnSecondary, LPGlyphNone, self, @selector(showMore:));
    progress = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
    [progress setWavy:YES];
    [progress setActive:NO];
    [surface addSubview:progress];
    openLoader = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, LMSizeLoadingContainer, LMSizeLoadingContainer)] autorelease];
    [openLoader setContained:YES];
    [openLoader setLabel:@"Opening document"];
    [openLoader setActive:NO];
    [surface addSubview:openLoader];
    [openBtn setToolTip:@"Open document (Ctrl+O)"];
    sidebarDivider = [[[LMPaneDivider alloc] initWithOwner:surface pane:LMNavigation] autorelease];
    [zoomInBtn setToolTip:@"Zoom in (Ctrl+=)"];
    [zoomOutBtn setToolTip:@"Zoom out (Ctrl+-)"];
    [zoomLabelBtn setToolTip:@"Actual size (Ctrl+0)"];
    [fitBtn setToolTip:@"Zoom to fit (Ctrl+9)"];
    [rotLeftBtn setToolTip:@"Rotate left (Ctrl+L)"];
    [rotRightBtn setToolTip:@"Rotate right (Ctrl+R)"];
    [cropBtn setToolTip:@"Crop page or image (Ctrl+K)"];
    [markupBtn setToolTip:@"Markup toolbar (Ctrl+Shift+A)"];
    [inspectorBtn setToolTip:@"File Information (Ctrl+I)"];
    [moreBtn setToolTip:@"More commands"];
    [searchPrevBtn setToolTip:@"Previous match (Ctrl+Shift+G)"];
    [searchNextBtn setToolTip:@"Next match (Ctrl+G)"];
    [prevPageBtn setToolTip:@"Previous page"];
    [nextPageBtn setToolTip:@"Next page"];
    [searchField setToolTip:@"Find in PDF (Ctrl+F)"];
    [strokeBtn setToolTip:@"Line thickness"];
    [undoBtn setToolTip:@"Undo (Ctrl+Z)"];
    [clearMarkupBtn setToolTip:@"Remove the marks on this page"];

    // Attach unified LumenHeader below toolbar controls when inside Lumen Desktop
    if (LMHeaderClass()) {
        [LMHeaderClass() attachTo:surface title:@"Preview"];
    }

    [self syncSubbarDisclosuresAnimated:NO];
    [self layoutMainWindow];
    [self updateToolbarStates];
    [window setInitialFirstResponder:openBtn];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];

    if ([startupDocumentPath length] || [additionalFiles count]) {
        if ([startupDocumentPath length])
            [self openChosen:startupDocumentPath password:nil recordRecent:!startupNoRecent
                        page:startupPage search:startupSearchQuery guarded:startupGuarded];
        for (NSString *path in additionalFiles)
            [self openChosen:path recordRecent:!startupNoRecent guarded:startupGuarded];
        startupReturns = startupPage > 0 && [additionalFiles count] > 0 && [[LMLoad loadsIn:window] count] > 0;
        if (startupPage > 0 && [additionalFiles count] > 0 && !startupReturns && [tabs count] > 0) {
            [self activateTab:[tabs objectAtIndex:0]];
            if ([startupSearchQuery length] && document && [document kind] == LPDocumentKindPDF && ![document isLocked]) {
                [self applySearchQuery:startupSearchQuery preferringPage:(NSInteger)currentPage];
            }
        }
    } else {
        [self restoreSession];
    }
    fprintf(stderr, "Preview ready: %s\n", document ? [[document fileName] UTF8String] : "(empty)");
    fflush(stderr);
}

- (void)applyAppearance {
    LMPalette p = LMPaletteCurrent();
    [sidebarScroll setBackgroundColor:LMRawColor(p.sidebarBg)];
    [[sidebarScroll contentView] setBackgroundColor:LMRawColor(p.sidebarBg)];
    [canvasScroll setBackgroundColor:LMRawColor(p.segmentedBg)];
    [[canvasScroll contentView] setBackgroundColor:LMRawColor(p.segmentedBg)];
    [inspectorScroll setBackgroundColor:LMRawColor(p.controlBg)];
    [[inspectorScroll contentView] setBackgroundColor:LMRawColor(p.controlBg)];
    [searchField setTextColor:LMRawColor(p.ink)];
    [searchField setBackgroundColor:LMRawColor(p.controlBg)];
    [sideModeSegments setSelectedIndex:[sideModeSegments selectedIndex]];
    [inspectorView syncControlsFromDocument];
    if (versionComparison) [versionComparison refreshAppearance];
}

- (void)appearanceChanged:(NSNotification *)note {
    LMAppearanceRefresh();
    [self applyAppearance];
    [self layoutTabs];
    [self layoutTextNotice];
    [self updateToolbarStates];
    [[window contentView] setNeedsDisplay:YES];
    for (NSView *view in [NSArray arrayWithObjects:sidebarScroll, [sidebarScroll contentView], thumbnailView,
                          canvasScroll, [canvasScroll contentView], canvasView,
                          inspectorScroll, [inspectorScroll contentView], inspectorView,
                          findBarView, markupBarView, cropBarView, sideModeSegments, toolSelectionMark, nil])
        [view setNeedsDisplay:YES];
    for (NSView *view in [surface subviews]) [view setNeedsDisplay:YES];
    for (NSView *view in [markupBarView subviews]) [view setNeedsDisplay:YES];
    for (NSView *view in [cropBarView subviews]) [view setNeedsDisplay:YES];
    for (NSView *view in [findBarView subviews]) [view setNeedsDisplay:YES];
}

- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    (void)app;
    return [self openChosen:filename recordRecent:!restoringSession];
}

- (void)activateWindow {
    if (!window) return;
    if ([window isMiniaturized]) [window deminiaturize:nil];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (BOOL)openURLs:(NSArray *)urls recordRecent:(BOOL)recordRecent guarded:(BOOL)guarded {
    if (!window || [LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return NO;
    if (![urls count]) {
        [self activateWindow];
        return YES;
    }
    BOOL opened = NO;
    for (NSString *entry in urls) {
        NSString *path = LPDecodeLocalPath(entry);
        if ([path length] && [self openChosen:path recordRecent:recordRecent guarded:guarded]) opened = YES;
    }
    if (!opened) return NO;
    [self activateWindow];
    return YES;
}

// --- Accessors ---

- (LPDocument *)document { return document; }
- (NSUInteger)currentPage { return currentPage; }
- (CGFloat)zoomScale { return zoomScale; }
- (BOOL)continuousScroll { return continuousScroll; }
- (BOOL)sidebarVisible { return sidebarVisible; }
- (CGFloat)sidebarWidth { return sidebarWidth; }
- (BOOL)inspectorVisible { return inspectorVisible; }
- (BOOL)markupBarVisible { return markupBarVisible && document != nil; }
- (BOOL)cropBarVisible { return (activeTool == LPToolCrop) && document != nil; }
- (LPAnnotationTool)activeTool { return activeTool; }
- (int)activeColorHex { return activeColorHex; }
- (CGFloat)activeStrokeWidth { return activeStrokeWidth; }
- (NSArray *)searchMatches { return searchMatches; }
- (NSInteger)currentMatchIndex { return currentMatchIndex; }
- (NSString *)bannerText { return bannerText; }
- (BOOL)bannerIsError { return bannerIsError; }
- (BOOL)isLoadingDocument { return loadingDocument; }
- (BOOL)isSearchingPDF { return searchingPDF; }
- (LPDocumentCanvasView *)canvasView { return canvasView; }
- (LMSegments *)sidebarModeSegments { return sideModeSegments; }
- (LMProgress *)progressIndicator { return progress; }
- (CGFloat)revealedFindBarHeight { return findBarView ? [findBarView currentHeight] : 0; }
- (CGFloat)revealedMarkupBarHeight { return markupBarView ? [markupBarView currentHeight] : 0; }
- (CGFloat)revealedCropBarHeight { return cropBarView ? [cropBarView currentHeight] : 0; }
- (double)markupDisclosureVelocity { return markupBarView ? [markupBarView currentVelocity] : 0; }
- (NSRect)currentToolSelectionRect { return toolSelectionMark ? [toolSelectionMark displayedRect] : NSZeroRect; }
- (void)setSearchPagesPerSlice:(NSUInteger)pages { searchPagesPerSlice = pages; }

// --- Progress & Background Slice Coordination ---

- (void)refreshProgressIndicator {
    if (operation) {
        [openLoader setWorkingDelayed:NO];
        if (exportProgressVisible) {
            [progress setCompleted:exportCompletedPages total:exportTotalPages label:[self exportProgressLabel]];
            [progress setWorking:![operation isCancelled]];
            [progress setActive:YES];
        }
        return;
    }
    if (textTask && textAllPages && (LMMotionNow() - textStartedAt) * 1000.0 >= LMTimeActivityDelay) {
        [openLoader setWorkingDelayed:NO];
        [progress setCompleted:textCompleted total:[textDocument pageCount] label:@"Recognizing text"];
        [progress setWorking:YES];
        [progress setActive:YES];
        [prevPageBtn setHidden:YES];
        [nextPageBtn setHidden:YES];
        [surface setNeedsDisplay:YES];
        return;
    }
    if (searchingPDF && document && [document pageCount] > 0) {
        [openLoader setWorkingDelayed:NO];
        BOOL showBar = (searchPagesPerSlice > 0) ||
            ((LMMotionNow() - searchStartedAt) * 1000.0 >= LMTimeActivityDelay);
        if (showBar) {
            [progress setCompleted:searchScannedPage total:[document pageCount] label:@"Searching PDF"];
            [progress setWorking:YES];
            [progress setActive:YES];
            [surface setNeedsDisplay:YES];
            return;
        }
    }
    if (loadingDocument) {
        [progress setWorking:NO];
        [progress setActive:NO];
        [openLoader setLabel:@"Opening document"];
        [openLoader setWorkingDelayed:YES];
        [surface setNeedsDisplay:YES];
        return;
    }
    [openLoader setWorkingDelayed:NO];
    [progress setWorking:NO];
    [progress setActive:NO];
    [surface setNeedsDisplay:YES];
}

// --- Pages drawn away from the main thread ---

- (void)pageDrawn:(NSNotification *)note {
    if ([note object] != document) return;
    if ([[[note userInfo] objectForKey:@"looked"] boolValue]) {
        [self inspectVisiblePage];
        return;
    }
    [canvasView setNeedsDisplayForPage:[[[note userInfo] objectForKey:@"page"] unsignedIntegerValue]];
    [thumbnailView setNeedsDisplay:YES];
}

// --- Sub-Bar Spring Disclosures ---

- (void)stopDisclosureTimer {
    [disclosureTimer invalidate];
    disclosureTimer = nil;
}

- (BOOL)wantsInlineFindForWidth:(CGFloat)w {
    if (!document || [document kind] != LPDocumentKindPDF || !finding) return NO;
    return w < 1030.0;
}

- (void)syncSubbarDisclosuresAnimated:(BOOL)animated {
    CGFloat w = NSWidth([surface bounds]);
    NSTimeInterval now = LMMotionNow();
    BOOL wantFind = [self wantsInlineFindForWidth:w];
    BOOL wantMarkup = [self markupBarVisible];
    BOOL wantCrop = [self cropBarVisible];
    BOOL runAnimated = animated && [window isVisible] && !resizingWindow && !LMReducedMotion();

    [findBarView setTargetOpen:wantFind fullHeight:LMSizeHeader animated:runAnimated now:now];
    [markupBarView setTargetOpen:wantMarkup fullHeight:kMarkupBarH animated:runAnimated now:now];
    [cropBarView setTargetOpen:wantCrop fullHeight:kCropBarH animated:runAnimated now:now];

    BOOL active = [findBarView isAnimating] || [markupBarView isAnimating] || [cropBarView isAnimating];
    if (!active) {
        [self stopDisclosureTimer];
    } else if (!disclosureTimer) {
        disclosureTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60.0
                                                           target:self
                                                         selector:@selector(disclosureTick:)
                                                         userInfo:nil
                                                          repeats:YES];
        [[NSRunLoop currentRunLoop] addTimer:disclosureTimer forMode:NSEventTrackingRunLoopMode];
        [[NSRunLoop currentRunLoop] addTimer:disclosureTimer forMode:NSModalPanelRunLoopMode];
    }
}

- (void)disclosureTick:(NSTimer *)sender {
    if (LMReducedMotion()) {
        [findBarView snapToTarget];
        [markupBarView snapToTarget];
        [cropBarView snapToTarget];
        [self stopDisclosureTimer];
        [self layoutMainWindow];
        return;
    }
    NSTimeInterval now = LMMotionNow();
    BOOL moving = [findBarView advanceAt:now];
    moving |= [markupBarView advanceAt:now];
    moving |= [cropBarView advanceAt:now];
    if (!moving) [self stopDisclosureTimer];
    [self layoutMainWindow];
}

- (void)handleWindowResize {
    if (!tabStrip || !canvasScroll) return;
    resizingWindow = YES;
    [self syncSubbarDisclosuresAnimated:NO];
    [self layoutMainWindow];
    resizingWindow = NO;
}

// --- Document Opening ---

- (BOOL)attachDocumentTab:(LPDocument *)doc {
    if (!doc) return NO;
    LPPreviewTab *tab = [[[LPPreviewTab alloc] init] autorelease];
    tab->doc = [doc retain];
    if (window) [doc setDrawsLater:YES];
    if ([doc kind] == LPDocumentKindImage && [doc pageCount] == 1) {
        NSSize imgSize = [doc displaySizeForPage:0];
        if (imgSize.width > 0 && imgSize.height >= imgSize.width * 2.2) {
            if (imgSize.width < 640.0) {
                tab->fit = NO;
                tab->zoom = 1.0;
            } else {
                tab->fit = YES;
                tab->widthOnly = YES;
            }
        }
    }
    if (tabStrip) {
        tab->button = [[[LPTabItemButton alloc] initWithFrame:NSZeroRect] autorelease];
        tab->button->previewTab = tab;
        tab->button->controller = self;
        [tab->button setDragDelegate:tabStrip];
        tab->closeButton = [[[LMTabCloseButton alloc] initWithFrame:NSZeroRect] autorelease];
        [tab->button setCloseControl:tab->closeButton];
        [tab->button setTarget:self];
        [tab->button setAction:@selector(chooseTab:)];
        [tab->closeButton setTarget:self];
        [tab->closeButton setAction:@selector(closeTab:)];
        [tabStrip->docView addSubview:tab->button];
        [tabStrip->docView addSubview:tab->closeButton];
    }
    [tabs addObject:tab];
    [self activateTab:tab];
    return YES;
}

- (BOOL)openDocumentAtPath:(NSString *)path {
    return [self openDocumentAtPath:path allowPasswordPrompt:YES recordRecent:!restoringSession];
}

- (BOOL)openDocumentAtPath:(NSString *)path allowPasswordPrompt:(BOOL)allowPrompt {
    return [self openDocumentAtPath:path allowPasswordPrompt:allowPrompt recordRecent:NO];
}

- (BOOL)openDocumentAtPath:(NSString *)path allowPasswordPrompt:(BOOL)allowPrompt recordRecent:(BOOL)recordRecent {
    if (![path length]) return NO;
    if (window && ([LMReview activeIn:window] || [LMPrintSheet activeIn:window])) return NO;
    if (operation) {
        NSDictionary *request = [NSDictionary dictionaryWithObjectsAndKeys:path, @"path",
            [NSNumber numberWithBool:allowPrompt], @"prompt", [NSNumber numberWithBool:recordRecent], @"recent", nil];
        NSUInteger index = [[pendingOpen valueForKey:@"path"] indexOfObject:path];
        if (index == NSNotFound) [pendingOpen addObject:request];
        else if (recordRecent) [pendingOpen replaceObjectAtIndex:index withObject:request];
        return YES;
    }
    NSString *identity = [path stringByResolvingSymlinksInPath];
    for (LPPreviewTab *tab in tabs)
        if ([[[tab->doc filePath] stringByResolvingSymlinksInPath] isEqual:identity]) {
            [self activateTab:tab];
            BOOL opened = ![tab->doc isLocked];
            if (opened && recordRecent) LMRecentRecord(path, @"Preview");
            return opened;
        }
    BOOL hadNoDoc = (document == nil);
    if (hadNoDoc && window) {
        loadingDocument = YES;
        [welcomeOpenBtn setHidden:YES];
        [surface setNeedsDisplay:YES];
    }
    NSError *err = nil;
    LPDocument *doc = [[[LPDocument alloc] initWithFilePath:path password:nil error:&err] autorelease];
    if (!doc && err && [err code] == 201) {
        if (allowPrompt && window) {
            // Password-protected PDF: mark awaiting password while modal prompt is active
            awaitingPassword = YES;
            [awaitingPasswordPath release];
            awaitingPasswordPath = [identity copy];
            NSString *pw = [self promptForAnnotationTextTitle:@"Password-Protected PDF" defaultText:@""];
            awaitingPassword = NO;
            [awaitingPasswordPath release];
            awaitingPasswordPath = nil;
            if ([pw length]) {
                err = nil;
                doc = [[[LPDocument alloc] initWithFilePath:path password:pw error:&err] autorelease];
            }
        } else {
            loadingDocument = NO;
            if (window) [self refreshProgressIndicator];
            LPDocument *lockedDoc = [LPDocument lockedPDFDocumentWithFilePath:path];
            [self attachDocumentTab:lockedDoc];
            return NO;
        }
    }
    loadingDocument = NO;
    if (window) [self refreshProgressIndicator];
    if (!doc) {
        if (hadNoDoc && window) [self layoutMainWindow];
        if (window) {
            [self setStatusBanner:[NSString stringWithFormat:@"“%@” could not be opened. %@",
                [path lastPathComponent], err ? [err localizedDescription] : @"Preview doesn’t know this kind of file."]
                          isError:YES];
        }
        return NO;
    }

    [self attachDocumentTab:doc];
    if (recordRecent) LMRecentRecord(path, @"Preview");

    fprintf(stderr, "Opened document: %s (%lu pages, %s)\n",
            [[document fileName] UTF8String],
            (unsigned long)[document pageCount],
            [[document formatLabel] UTF8String]);
    fflush(stderr);
    return YES;
}

// Everything that touches the file, on a reader thread: it may be on a drive
// that answers late or never, and the window must not wait for it.
// context: "password" when the person has given one, and "guarded" for a file that is
// not to come from where sign-ins and keys are kept, whatever has taken its place since.
static id LPReadDocument(NSString *path, id context, LMDiskAsk *ask) {
    NSString *real = nil;
    int held = LMHoldPlace([path stringByStandardizingPath], &real);
    if (held < 0) {
        [ask fail:errno reason:nil];   // The kit says what a disk's refusal means.
        return nil;
    }
    BOOL guarded = [[context objectForKey:@"guarded"] boolValue];
    if (guarded && (LMPlaceIsPrivate(path) || LMPlaceIsPrivate(real))) {
        close(held);
        [ask fail:EACCES reason:LMPrivateRefusal(path, real)];
        return nil;
    }
    NSError *err = nil;
    LPDocument *doc = [[[LPDocument alloc] initWithFilePath:guarded ? real : path readAs:guarded ? LMHeldPath(held) : nil
        password:[context objectForKey:@"password"] error:&err] autorelease];
    close(held);
    if (!doc) {
        [ask fail:err ? (int)[err code] : EIO reason:err ? [err localizedDescription] : @"Preview doesn’t know this kind of file."];
        return nil;
    }
    return doc;
}

// A document a person chose: from the Open panel, Files, Recent or a drop.
// Returns at once. The tab appears when the file has been read, and the kit's
// notice says so meanwhile and offers Stop.
- (BOOL)openChosen:(NSString *)path recordRecent:(BOOL)recordRecent {
    return [self openChosen:path recordRecent:recordRecent guarded:NO];
}

- (BOOL)openChosen:(NSString *)path recordRecent:(BOOL)recordRecent guarded:(BOOL)guarded {
    return [self openChosen:path password:nil recordRecent:recordRecent page:0 search:nil guarded:guarded];
}

- (BOOL)openChosen:(NSString *)path password:(NSString *)password recordRecent:(BOOL)recordRecent
              page:(NSUInteger)page search:(NSString *)query guarded:(BOOL)guarded {
    if (![path length]) return NO;
    if (window && ([LMReview activeIn:window] || [LMPrintSheet activeIn:window])) return NO;
    if (operation) {
        NSDictionary *request = [NSDictionary dictionaryWithObjectsAndKeys:path, @"path",
            [NSNumber numberWithBool:YES], @"prompt", [NSNumber numberWithBool:recordRecent], @"recent",
            [NSNumber numberWithBool:guarded], @"guarded", nil];
        NSUInteger index = [[pendingOpen valueForKey:@"path"] indexOfObject:path];
        if (index == NSNotFound) [pendingOpen addObject:request];
        else if (recordRecent) [pendingOpen replaceObjectAtIndex:index withObject:request];
        return YES;
    }
    // By the name it was asked for, which needs no disk. A link to an open
    // document is recognized when it has been read.
    if (!password) for (LPPreviewTab *tab in tabs)
        if ([[tab->doc filePath] isEqual:path] || [[tab->doc identityPath] isEqual:path]) {
            [self activateTab:tab];
            BOOL opened = ![tab->doc isLocked];
            if (opened && recordRecent) LMRecentRecord(path, @"Preview");
            return opened;
        }
    for (LMLoad *load in [LMLoad loadsIn:window]) if ([[load path] isEqual:path]) return YES;
    if (!document && window) {
        loadingDocument = YES;
        [welcomeOpenBtn setHidden:YES];
        [self refreshProgressIndicator];
    }
    NSMutableDictionary *asked = [NSMutableDictionary dictionary];
    [asked setValue:password forKey:@"password"];
    [asked setValue:[NSNumber numberWithBool:recordRecent] forKey:@"recent"];
    [asked setValue:[NSNumber numberWithUnsignedInteger:page] forKey:@"page"];
    [asked setValue:query forKey:@"search"];
    [asked setValue:[NSNumber numberWithBool:guarded] forKey:@"guarded"];
    [LMLoad open:path work:LPReadDocument context:asked in:window target:self action:@selector(documentRead:)];
    return YES;
}

- (void)documentRead:(LMLoad *)load {
    // An export or a question holds the window. The document waits its turn.
    if (![load isStopped] && (operation || (window && ([LMReview activeIn:window] || [LMPrintSheet activeIn:window])))) {
        [self performSelector:_cmd withObject:load afterDelay:0.3];
        return;
    }
    BOOL last = ![[LMLoad loadsIn:window] count];
    if (last && loadingDocument) {
        loadingDocument = NO;
        if (window) [self refreshProgressIndicator];
    }
    NSString *path = [load path];
    NSDictionary *asked = [load context];
    BOOL recordRecent = [[asked objectForKey:@"recent"] boolValue];
    LPDocument *doc = [load result];
    // A document of last time has come, or its place says it is gone. One that was
    // stopped, or whose drive is away, stays in the session for next time.
    if (doc || [load failureCode] == ENOENT) [sessionAwaited removeObject:path];
    if ([load isStopped] || !doc) {
        if (!document && window) [self layoutMainWindow];
        if ([load isStopped]) return;
        if ([load failureCode] == 201 && [load failureReason] && ![asked objectForKey:@"password"]) {
            // A PDF with a password. Ask for it, then read the file again with it.
            if (window) {
                awaitingPassword = YES;
                [awaitingPasswordPath release];
                awaitingPasswordPath = [path copy];
                NSString *pw = [self promptForAnnotationTextTitle:@"Password-Protected PDF" defaultText:@""];
                awaitingPassword = NO;
                [awaitingPasswordPath release];
                awaitingPasswordPath = nil;
                if ([pw length]) {
                    [self openChosen:path password:pw recordRecent:recordRecent
                                page:[[asked objectForKey:@"page"] unsignedIntegerValue] search:[asked objectForKey:@"search"]
                             guarded:[[asked objectForKey:@"guarded"] boolValue]];
                    return;
                }
            } else {
                [self attachDocumentTab:[LPDocument lockedPDFDocumentWithFilePath:path]];
                return;
            }
        }
        if (window) {
            // What the disk refused is in the kit's words. What Preview found in the file is its own.
            NSString *why = [load failureReason]
                ? [NSString stringWithFormat:@"“%@” could not be opened. %@", [path lastPathComponent], [load failureReason]]
                : [load failureMessage];
            [self setStatusBanner:why isError:YES];
        }
        return;
    }
    LPPreviewTab *shown = nil;
    for (LPPreviewTab *tab in tabs) if ([[tab->doc identityPath] isEqual:[doc identityPath]]) shown = tab;
    if (shown) [self activateTab:shown];
    else [self attachDocumentTab:doc];
    if (recordRecent) LMRecentRecord(path, @"Preview");
    fprintf(stderr, "Opened document: %s (%lu pages, %s)\n",
            [[document fileName] UTF8String],
            (unsigned long)[document pageCount],
            [[document formatLabel] UTF8String]);
    fflush(stderr);
    NSUInteger page = [[asked objectForKey:@"page"] unsignedIntegerValue];
    NSString *query = [asked objectForKey:@"search"];
    NSInteger prefPage = -1;
    if (page > 0 && document == doc && [document pageCount] > 0) {
        prefPage = (NSInteger)(MIN(page, [document pageCount]) - 1);
        [self scrollToPage:(NSUInteger)prefPage];
        if (activeTab) activeTab->page = currentPage;
    }
    if ([query length] && document == doc && [document kind] == LPDocumentKindPDF && ![document isLocked])
        [self applySearchQuery:query preferringPage:prefPage];
    if (last && startupReturns) {
        // Opened with several documents and a page to show: the first one is in front.
        startupReturns = NO;
        if ([tabs count]) [self activateTab:[tabs objectAtIndex:0]];
        if ([startupSearchQuery length] && document && [document kind] == LPDocumentKindPDF && ![document isLocked])
            [self applySearchQuery:startupSearchQuery preferringPage:(NSInteger)currentPage];
    }
}

- (void)computeFitZoomForSpace:(NSSize)space widthOnly:(BOOL)widthOnly {
    if (!document) { zoomScale = 1.0; return; }
    space.width -= kCanvasPad * 2;
    space.height -= kCanvasPad * 2;
    CGFloat fit = LMCanvasFit(space, [document displaySizeForPage:currentPage], widthOnly);
    if (fit > 0) {
        fitting = YES;
        fitToWidth = widthOnly;
        zoomScale = fit;
        zoomFloor = MIN(LMZoomMin, fit);
    }
}

- (void)computeFitZoomForCurrentViewport:(BOOL)widthOnly {
    [self computeFitZoomForSpace:[canvasScroll contentSize] widthOnly:widthOnly];
}

- (NSMenu *)menuForSplitButton:(LMSplitButton *)split {
    if (split != exportBtn) return nil;
    BOOL canExport = (document != nil && !operation);
    BOOL isPDF = (document && [document kind] == LPDocumentKindPDF);
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Export Options"] autorelease];
    NSMenuItem *exp = [menu addItemWithTitle:@"Export…" action:@selector(exportDocumentPanel:) keyEquivalent:@"e"];
    [exp setTarget:self]; [exp setEnabled:canExport];
    NSMenuItem *saveCopy = [menu addItemWithTitle:@"Save a Copy…" action:@selector(saveCopyAction:) keyEquivalent:@"s"];
    [saveCopy setTarget:self]; [saveCopy setEnabled:canExport];
    NSMenuItem *savePDF = [menu addItemWithTitle:@"Save as PDF…" action:@selector(saveAsPDFAction:) keyEquivalent:@"S"];
    [savePDF setTarget:self]; [savePDF setEnabled:canExport];
    NSMenuItem *savePNG = [menu addItemWithTitle:@"Export Current Page as PNG…" action:@selector(exportCurrentPagePNG:) keyEquivalent:@""];
    [savePNG setTarget:self]; [savePNG setEnabled:canExport];
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *printItem = [menu addItemWithTitle:@"Print…" action:@selector(printDocumentAction:) keyEquivalent:@"p"];
    [printItem setTarget:self]; [printItem setEnabled:canExport];
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *copyItem = [menu addItemWithTitle:(isPDF ? @"Copy Page Text" : @"Copy Image with Edits")
                                           action:@selector(copyPageTextAction:) keyEquivalent:@"c"];
    [copyItem setTarget:self]; [copyItem setEnabled:canExport];
    return menu;
}

- (void)showMore:(id)sender {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"More"] autorelease];
    for (NSMenuItem *section in [[NSApp mainMenu] itemArray]) {
        if (![section submenu] || section == [[NSApp mainMenu] itemAtIndex:0]) continue;
        [menu addItem:[[section copy] autorelease]];
    }
    [sender showMenu:menu];
}

// --- Layout ---

static void LPReparentPreservingFocus(NSWindow *win, NSView *child, NSView *newParent) {
    if (!child || !newParent || [child superview] == newParent) return;
    id responder = [win firstResponder];
    BOOL hadFieldFocus = (responder == child) ||
        ([child isKindOfClass:[NSControl class]] && [(NSControl *)child currentEditor] == responder);
    NSRange sel = NSMakeRange(NSNotFound, 0);
    if (hadFieldFocus && [responder isKindOfClass:[NSText class]]) {
        sel = [(NSText *)responder selectedRange];
    }
    [child retain];
    [child removeFromSuperview];
    [newParent addSubview:child];
    [child release];
    if (hadFieldFocus) {
        [win makeFirstResponder:child];
        if (sel.location != NSNotFound && [(NSControl *)child currentEditor]) {
            [[(NSControl *)child currentEditor] setSelectedRange:sel];
        }
    }
}

- (void)layoutMainWindow {
    if (versionComparison) {
        CGFloat top = LMHeaderClass() ? LMSizeHeader : 0;
        NSRect b = [surface bounds];
        LMLayoutHeaderStrip(surface, tabStrip, NO, 0, 0, 0);
        [versionComparison setFrame:NSMakeRect(0, top, NSWidth(b), MAX(1.0, NSHeight(b) - top))];
        [self setRegularViewsHiddenForHistory:YES];
        return;
    }
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    BOOL rtl = LPRTL(surface);
    BOOL hasDoc = (document != nil);
    BOOL isPDF = (document && [document kind] == LPDocumentKindPDF);

    if (layingOut) return;
    layingOut = YES;
    NSRect previous = [[canvasScroll contentView] bounds];
    NSRect page = [canvasView rectForPage:currentPage];
    CGFloat oldScale = zoomScale;
    CGFloat x = LMSpace2, y = LMSizeHeader + LMSpace2;
    BOOL wide = w >= 1010, medium = w >= 690;
    BOOL wideSearch = isPDF && w >= 1030;
    BOOL inlineFind = [self wantsInlineFindForWidth:w];
    // Preserve the reading area when Properties is open. Opening Pages in
    // portrait is temporary, and on phones the navigator gets its own page.
    NSRect work = b;
    if (inspectorVisible) work.size.width = MAX(0, w-kInspectorW);
    LMColumnOptions options = {.hasNavigation=isPDF, .rtl=rtl, .page=LMDetail};
    BOOL compact = LMSinglePage(b, options, YES);
    if (!isPDF || !compact || inspectorVisible) sidebarTemporary = NO;
    LMPanePreferences prefs = sidebarState;
    if (compact) prefs.navigationHidden = !sidebarTemporary;
    if (sidebarTemporary) options.page = LMNavigation;
    LMLayout columns = LMAnimatedColumns(surface, self, @selector(layoutMainWindow), work, options, prefs, NO);
    sidebarMaximum = MIN(LMLayoutNavigationMax, NSWidth(work)-LMLayoutDetailMin);
    CGFloat fullSidebar = NSWidth(columns.navigation);
    sidebarWidth = NSWidth(NSIntersectionRect(columns.navigation, work));
    sidebarVisible = isPDF && !prefs.navigationHidden && fullSidebar > 0;
    BOOL sidebarPage = sidebarVisible && fullSidebar == w;

    [zoomLabelBtn setHidden:!medium];
    [exportBtn setTitle:wide ? @"Export" : @""];
    // Compact widths keep common commands and expose every group under More.
    NSArray *buttons = [NSArray arrayWithObjects:openBtn,sidebarBtn,zoomGroup,
        fitBtn,rotLeftBtn,rotRightBtn,cropBtn,markupBtn,copyImageBtn,inspectorBtn,exportBtn,moreBtn,nil];
    CGFloat widths[] = {wide?82:(isPDF && w<340?0:32),isPDF?32:0,medium?124:66,medium?64:(w>=400?32:0),
        medium?32:0,medium?32:0,medium?76:0,medium?92:0,!isPDF && w>=810?108:0,32,wide?118:66,medium?0:54};
    CGFloat leadingToolbarEnd = x;
    for (NSUInteger i=0;i<[buttons count];i++) {
        NSView *button = [buttons objectAtIndex:i];
        BOOL show = widths[i] && (hasDoc || button==openBtn);
        [button setHidden:!show];
        if (!show) continue;
        if (button==inspectorBtn) {
            leadingToolbarEnd = x;
            x = w - (wide ? 166 : medium ? 114 : 176);
        }
        [button setFrame:LMLogicalRect(b, NSMakeRect(x, y, widths[i], LMSizeTarget), rtl)];
        if (button == zoomGroup) [zoomGroup layoutItems];
        else if (button == exportBtn) [exportBtn layoutSegments];
        x += widths[i] + LMSpace2;
    }

    [self layoutTabs];
    y = kHeaderH + tabRowHeight;

    if (!disclosureTimer) {
        [self syncSubbarDisclosuresAnimated:NO];
    }

    // Search controls (header toolbar at >=1030, spring-disclosed findBarView below)
    CGFloat findClipH = [findBarView currentHeight];
    BOOL showFindSubbar = inlineFind || findClipH > 0;
    [findBarView setHidden:!showFindSubbar];
    if (wideSearch) {
        LPReparentPreservingFocus(window, searchField, surface);
        if ([searchPrevBtn superview] != surface) [surface addSubview:searchPrevBtn];
        if ([searchNextBtn superview] != surface) [surface addSubview:searchNextBtn];
        lpEnsureSheetsOnTop(surface);
        [searchField setHidden:NO];
        [searchPrevBtn setHidden:NO];
        [searchNextBtn setHidden:NO];
        CGFloat right = w - 174;
        CGFloat top = LMSizeHeader + 8;
        CGFloat sw = MIN(248, MAX(124, right - 80 - leadingToolbarEnd));
        [searchField setFrame:LMLogicalRect(b, NSMakeRect(right - 80 - sw, top, sw, 32), rtl)];
        [searchPrevBtn setFrame:LMLogicalRect(b, NSMakeRect(right - 72, top, 32, 32), rtl)];
        [searchNextBtn setFrame:LMLogicalRect(b, NSMakeRect(right - 32, top, 32, 32), rtl)];
    } else if (showFindSubbar) {
        LPReparentPreservingFocus(window, searchField, findBarView);
        [findBarView addSubview:searchPrevBtn];
        [findBarView addSubview:searchNextBtn];
        [searchField setHidden:NO];
        [searchPrevBtn setHidden:NO];
        [searchNextBtn setHidden:NO];
        [findBarView setFrame:NSMakeRect(0, y, w, findClipH)];
        [findBarView setBoundsOrigin:NSMakePoint(0, MAX(0.0, LMSizeHeader - findClipH))];
        NSRect fbLocal = NSMakeRect(0, 0, w, LMSizeHeader);
        CGFloat sw = MAX(100, w - 96);
        [searchField setFrame:LMLogicalRect(fbLocal, NSMakeRect(8, 8, sw, 32), rtl)];
        [searchPrevBtn setFrame:LMLogicalRect(fbLocal, NSMakeRect(w - 80, 8, 32, 32), rtl)];
        [searchNextBtn setFrame:LMLogicalRect(fbLocal, NSMakeRect(w - 40, 8, 32, 32), rtl)];
        y += findClipH;
    } else {
        [searchField setHidden:YES];
        [searchPrevBtn setHidden:YES];
        [searchNextBtn setHidden:YES];
    }

    // Markup sub-bar (spring-disclosed markupBarView)
    BOOL showMarkup = [self markupBarVisible];
    CGFloat markupClipH = [markupBarView currentHeight];
    BOOL renderMarkup = showMarkup || markupClipH > 0;
    [markupBarView setHidden:!renderMarkup];
    if (renderMarkup) {
        [markupBarView setFrame:NSMakeRect(0, y, w, markupClipH)];
        [markupBarView setBoundsOrigin:NSMakePoint(0, MAX(0.0, kMarkupBarH - markupClipH))];
        NSRect mbLocal = NSMakeRect(0, 0, w, kMarkupBarH);
        [toolSelectionMark setFrame:mbLocal];
        [toolMark setFrame:mbLocal];
        x = LMSpace2;
        for (LPPillButton *tb in toolButtons) {
            [tb setHidden:NO];
            CGFloat bw = w >= 1160 ? ceil([[tb title] sizeWithAttributes:
                [NSDictionary dictionaryWithObject:LMFont(12,YES) forKey:NSFontAttributeName]].width)+44 : 32;
            [tb setFrame:LMLogicalRect(mbLocal, NSMakeRect(x, 8, bw, 32), rtl)];
            x += bw + (w < 340 ? 4 : 8);
        }
        for (LPPillButton *sb in swatchButtons) {
            [sb setHidden:w < 570];
            if (w >= 570) [sb setFrame:LMLogicalRect(mbLocal, NSMakeRect(x, 8, 32, 32), rtl)];
            x += 40;
        }
        BOOL showExtras = (w >= 840);
        [strokeBtn setHidden:!showExtras];
        [undoBtn setHidden:!showExtras];
        [clearMarkupBtn setHidden:!showExtras];
        if (showExtras) {
            [clearMarkupBtn setFrame:LMLogicalRect(mbLocal, NSMakeRect(w - 88, 8, 80, 32), rtl)];
            [undoBtn setFrame:LMLogicalRect(mbLocal, NSMakeRect(w - 176, 8, 80, 32), rtl)];
            [strokeBtn setFrame:LMLogicalRect(mbLocal, NSMakeRect(w - 256, 8, 72, 32), rtl)];
        }
        y += markupClipH;
    }

    // Crop sub-bar (spring-disclosed cropBarView)
    BOOL showCrop = [self cropBarVisible];
    CGFloat cropClipH = [cropBarView currentHeight];
    BOOL renderCrop = showCrop || cropClipH > 0;
    [cropBarView setHidden:!renderCrop];
    if (renderCrop) {
        [cropBarView setFrame:NSMakeRect(0, y, w, cropClipH)];
        [cropBarView setBoundsOrigin:NSMakePoint(0, MAX(0.0, kCropBarH - cropClipH))];
        NSRect cbLocal = NSMakeRect(0, 0, w, kCropBarH);
        [applyCropBtn setHidden:NO];
        [resetCropBtn setHidden:NO];
        [cancelCropBtn setHidden:NO];
        [cancelCropBtn setFrame:LMLogicalRect(cbLocal, NSMakeRect(w - 80, 8, 72, 32), rtl)];
        [resetCropBtn setFrame:LMLogicalRect(cbLocal, NSMakeRect(w - 184, 8, 96, 32), rtl)];
        [applyCropBtn setFrame:LMLogicalRect(cbLocal, NSMakeRect(w - 304, 8, 112, 32), rtl)];
        y += cropClipH;
    }

    [bannerDismissBtn setHidden:![bannerText length] || (bannerIsError && !hasDoc)];
    [bannerDismissBtn setFrame:LMLogicalRect(b, NSMakeRect(w - 96, h - kFooterH + 4, 88, 32), rtl)];
    [progress setFrame:LMLogicalRect(b, NSMakeRect(12, h - LMSizeProgressHeight - 2, MAX(48, w - 124), LMSizeProgressHeight), rtl)];

    CGFloat bodyH = MAX(100, h - y - kFooterH);
    [openLoader setFrame:NSMakeRect(round((w - LMSizeLoadingContainer) * 0.5),
                                    round(y + (bodyH - LMSizeLoadingContainer) * 0.5),
                                    LMSizeLoadingContainer, LMSizeLoadingContainer)];
    CGFloat destY = kHeaderH + tabRowHeight + [findBarView targetHeight] + [markupBarView targetHeight] + [cropBarView targetHeight];
    CGFloat destBodyH = MAX(100, h - destY - kFooterH);

    // Welcome card button when no document
    [welcomeOpenBtn setHidden:hasDoc || loadingDocument];
    if (!hasDoc && !loadingDocument) {
        CGFloat cardH = 260;
        CGFloat cardY = y + floor((bodyH - cardH) * 0.5) - 10;
        [welcomeOpenBtn setFrame:NSMakeRect(floor((w - 154) * 0.5), cardY + 188, 154, 34)];
    }

    // Sidebar
    BOOL showSide = hasDoc && sidebarWidth > 0;
    NSRect area = NSMakeRect(0, y, w, bodyH);
    if (isPDF && !compact && sidebarMaximum >= LMLayoutNavigationMin && sidebarState.navigationHidden)
        [sidebarDivider placeFoldedInBounds:area rtl:rtl];
    else
        [sidebarDivider placeAt:rtl ? w-sidebarWidth : sidebarWidth inBounds:area rtl:rtl visible:showSide && !sidebarPage];
    NSResponder *focus = [window firstResponder];
    if (!showSide && (focus == thumbnailView || ([focus isKindOfClass:[NSView class]] &&
            [(NSView *)focus isDescendantOf:sideModeSegments]))) [window makeFirstResponder:canvasView];
    [sideModeSegments setHidden:!showSide];
    [sidebarScroll setHidden:!showSide];
    if (showSide) {
        CGFloat lead = sidebarWidth - fullSidebar;
        [sideModeSegments setFrame:LMLogicalRect(b, NSMakeRect(lead + 8, y + 8, fullSidebar - 17, 32), rtl)];
        [sidebarScroll setFrame:LMLogicalRect(b, NSMakeRect(lead, y + 48, fullSidebar - 1, MAX(40, bodyH - 48)), rtl)];
        [thumbnailView rebuildLayout];
    }

    // Inspector
    BOOL showInsp = hasDoc && inspectorVisible;
    BOOL properties = showInsp && w<LMLayoutInspectorOverlayMin;
    [backBtn setHidden:!properties];
    [inspectorScroll setHidden:!showInsp];
    if (showInsp) {
        if (properties) [backBtn setFrame:LMLogicalRect(b, NSMakeRect(8, y + 4, 88, 32), rtl)];
        NSRect inspRect = properties ? NSMakeRect(0, y + 40, w, bodyH - 40)
                                     : LMLogicalRect(b, NSMakeRect(w - kInspectorW + 1, y, kInspectorW - 1, bodyH), rtl);
        [inspectorScroll setFrame:inspRect];
        [self sizeInspector];
    }

    // Document Canvas with clean viewport anchoring across sub-bar disclosures
    if (properties && [window firstResponder] == canvasView)
        [window makeFirstResponder:[[inspectorView tabSegments] selectedButton]];
    [canvasScroll setHidden:!hasDoc || properties || sidebarPage];
    if (hasDoc) {
        CGFloat cx = showSide && !sidebarPage ? sidebarWidth : 0;
        CGFloat cw = w - cx - (showInsp && w-cx >= kInspectorW+LMLayoutDetailMin ? kInspectorW : 0);
        [canvasScroll setFrame:LMLogicalRect(b, NSMakeRect(cx, y, MAX(200, cw), bodyH), rtl)];
        if (fitting) {
            NSSize curContent = [canvasScroll contentSize];
            NSSize targetSpace = NSMakeSize(curContent.width, MAX(40, curContent.height + (destBodyH - bodyH)));
            [self computeFitZoomForSpace:targetSpace widthOnly:fitToWidth];
        }
        [canvasView rebuildLayoutForViewportWidth:[canvasScroll contentSize].width];
        if (NSIsEmptyRect(page)) {
            if (fitting) [self scrollToPage:currentPage];
        } else if (fitting && !fitToWidth) {
            if (fabs(zoomScale - oldScale) > 1e-6) [self scrollToPage:currentPage];
        } else {
            NSRect now = [canvasView rectForPage:currentPage];
            CGFloat ratio = (oldScale > 0) ? (zoomScale / oldScale) : 1.0;
            CGFloat targetX = MAX(0.0, (previous.origin.x - page.origin.x) * ratio + now.origin.x);
            CGFloat targetY = MAX(0.0, (previous.origin.y - page.origin.y) * ratio + now.origin.y);
            [canvasView scrollPoint:NSMakePoint(targetX, targetY)];
        }
    }

    // Footer prev/next page buttons flanking center page label
    BOOL showPageNav = ![bannerText length] && [progress isHidden] && hasDoc && [document pageCount] > 1;
    [prevPageBtn setHidden:!showPageNav];
    [nextPageBtn setHidden:!showPageNav];
    if (hasDoc) {
        CGFloat fy = h - kFooterH + 4;
        [prevPageBtn setFrame:LMLogicalRect(b, NSMakeRect(floor(w * 0.5) - 94, fy, 32, 32), rtl)];
        [nextPageBtn setFrame:LMLogicalRect(b, NSMakeRect(floor(w * 0.5) + 62, fy, 32, 32), rtl)];
    }

    layingOut = NO;
    [self layoutTextNotice];
    [self updateToolbarStates];
    [surface setNeedsDisplay:YES];
}

- (void)updateToolbarStates {
    [self visiblePageChanged];
    BOOL hasDoc = (document != nil);
    BOOL isPDF = (document && [document kind] == LPDocumentKindPDF);
    [surface setNeedsDisplay:YES];
    [cropBarView setNeedsDisplay:YES];
    [window setDocumentEdited:[document isDirty]];
    [fitBtn setActiveState:fitting && !fitToWidth];
    [toolMark setHidden:YES];
    [toolSelectionMark setHidden:![self markupBarVisible] && [markupBarView currentHeight] == 0];
    [sidebarBtn setEnabled:isPDF];
    [sidebarBtn setActiveState:sidebarVisible && hasDoc];
    [sidebarBtn setToolTip:sidebarVisible ? @"Hide Pages and Outline (Ctrl+1)" : @"Show Pages and Outline (Ctrl+1)"];
    [zoomGroup setEnabled:hasDoc];
    [zoomLabelBtn setTitle:LMZoomLabel(zoomScale)];
    [fitBtn setEnabled:hasDoc];
    [rotLeftBtn setEnabled:hasDoc];
    [rotRightBtn setEnabled:hasDoc];
    [cropBtn setEnabled:hasDoc];
    [cropBtn setActiveState:(activeTool == LPToolCrop) && hasDoc];
    [markupBtn setEnabled:hasDoc];
    [markupBtn setActiveState:markupBarVisible && hasDoc];
    [inspectorBtn setEnabled:hasDoc];
    [inspectorBtn setActiveState:inspectorVisible && hasDoc];
    [copyImageBtn setEnabled:hasDoc && !operation];
    [exportBtn setEnabled:hasDoc && !operation];
    [self queueDraft];

    NSInteger wantSideMode = [thumbnailView showOutline] ? 1 : 0;
    if ([sideModeSegments selectedIndex] != wantSideMode) {
        [sideModeSegments setSelectedIndex:wantSideMode];
    }
    [[sideModeSegments buttonAtIndex:1] setEnabled:isPDF];

    BOOL animateToolMark = !layingOut && !resizingWindow && [window isVisible] && [self markupBarVisible];
    for (LPPillButton *tb in toolButtons) {
        BOOL selected = (LPAnnotationTool)[tb tag] == activeTool;
        [tb setActiveState:selected];
        if (selected && !NSIsEmptyRect([tb frame])) {
            [toolSelectionMark selectRect:[tb frame] animated:animateToolMark];
        }
    }
    for (NSUInteger i = 0; i < [swatchButtons count]; i++) {
        LPPillButton *sb = [swatchButtons objectAtIndex:i];
        [sb setActiveState:(kMarkupSwatches[i] == activeColorHex)];
    }

    NSString *swLabel = (activeStrokeWidth < 2.0) ? @"Thin" : ((activeStrokeWidth > 3.5) ? @"Bold" : @"Medium");
    [strokeBtn setTitle:swLabel];
    [undoBtn setEnabled:(hasDoc && [document canUndo])];
    [applyCropBtn setEnabled:[canvasView hasPendingCrop]];
    LPPageState *st = hasDoc ? [document stateForPage:currentPage] : nil;
    [resetCropBtn setEnabled:(st && st->hasCrop)];

    [prevPageBtn setEnabled:(hasDoc && currentPage > 0)];
    [nextPageBtn setEnabled:(hasDoc && currentPage + 1 < [document pageCount])];
    [searchPrevBtn setEnabled:([searchMatches count] > 0)];
    [searchNextBtn setEnabled:([searchMatches count] > 0)];
}

- (void)refreshDocumentViews {
    if (fitting) [self computeFitZoomForCurrentViewport:fitToWidth];
    [canvasView rebuildLayoutForViewportWidth:[canvasScroll contentSize].width];
    [canvasView setNeedsDisplay:YES];
    [thumbnailView rebuildLayout];
    [thumbnailView setNeedsDisplay:YES];
    [inspectorView syncControlsFromDocument];
    [self updateToolbarStates];
    [surface setNeedsDisplay:YES];
}

- (void)setStatusBanner:(NSString *)text isError:(BOOL)isError {
    if (operation && ![text hasPrefix:@"Exporting"] && ![text hasPrefix:@"Canceling"]) return;
    [text retain];
    [bannerText release];
    bannerText = text;
    bannerIsError = isError;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(dismissBanner:) object:nil];
    if ([text length] && !isError && !operation)
        [self performSelector:@selector(dismissBanner:) withObject:nil afterDelay:LMTimeToast/1000.];
    BOOL nav = ![text length] && [document pageCount]>1;
    [prevPageBtn setHidden:!nav];
    [nextPageBtn setHidden:!nav];
    [bannerDismissBtn setHidden:![text length] || (isError && !document)];
    [bannerDismissBtn setToolTip:operation ? @"Cancel export" : @"Dismiss"];
    [bannerDismissBtn setTitle:operation ? @"Cancel" : @"Dismiss"];
    if (text) NSAccessibilityPostNotificationWithUserInfo(surface,NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:text forKey:NSAccessibilityAnnouncementKey]);
    [surface setNeedsDisplay:YES];
}

- (void)dismissBanner:(id)sender {
    if (operation) { [activity stop:self]; return; }
    if (copyWaiting && bannerText == copyWaiting) { [self cancelCopy]; return; }
    [self setStatusBanner:nil isError:NO];
}

// --- Scroll & Page Navigation ---

- (void)scrollToPage:(NSUInteger)pageIndex {
    if (!document || pageIndex >= [document pageCount]) return;
    if (pageIndex!=currentPage) {
        [canvasView clearPendingCrop];
        [canvasView clearSelectedAnnotation];
    }
    currentPage = pageIndex;
    if (!window) return;
    if (!layingOut && (!continuousScroll || fitting)) {
        [self refreshDocumentViews];
    }
    NSRect pr = [canvasView rectForPage:pageIndex];
    if (!NSIsEmptyRect(pr)) {
        NSSize size = [canvasScroll contentSize];
        NSPoint target = NSMakePoint(MAX(0, NSMidX(pr)-size.width/2),
            MAX(0, pr.origin.y - MAX(kCanvasPad, (size.height-pr.size.height)/2)));
        [[canvasScroll contentView] scrollToPoint:target];
        [canvasScroll reflectScrolledClipView:[canvasScroll contentView]];
    }
    [thumbnailView revealPage];
    [inspectorView setNeedsDisplay:YES];
    [self updateToolbarStates];
    [surface setNeedsDisplay:YES];
}

// Store the offset in document units so a zoom or resize between jumps
// keeps the same part of the page in view.
- (NSDictionary *)jumpLocation {
    if (!activeTab || currentPage >= [document pageCount]) return nil;
    NSRect page = [canvasView rectForPage:currentPage];
    NSPoint origin = [[canvasScroll contentView] bounds].origin;
    NSPoint offset = NSMakePoint((origin.x-page.origin.x)/zoomScale,(origin.y-page.origin.y)/zoomScale);
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithUnsignedInteger:currentPage],@"page",
        [NSValue valueWithPoint:offset],@"offset",nil];
}
- (void)rememberJumpFrom:(NSDictionary *)origin {
    if (!origin || [origin isEqual:[self jumpLocation]]) return;
    LMNavigationPush(activeTab->backJumps, origin);
    [activeTab->forwardJumps removeAllObjects];
}
- (void)jumpToPage:(NSUInteger)pageIndex {
    if (!document || pageIndex >= [document pageCount] || [canvasView navigationInteractionActive]) return;
    NSDictionary *origin = [self jumpLocation];
    [self scrollToPage:pageIndex];
    [self rememberJumpFrom:origin];
}
- (id)lumenNavigationIdentity { return activeTab; }
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    if (!activeTab || operation || LMWindowHasActiveSheet(window) || [canvasView navigationInteractionActive]) return nil;
    if (![backBtn isHidden] || sidebarTemporary) return direction < 0 ? @"Back" : nil;
    NSMutableArray *stack = direction < 0 ? activeTab->backJumps : activeTab->forwardJumps;
    NSDictionary *target = [stack lastObject];
    NSUInteger page = [[target objectForKey:@"page"] unsignedIntegerValue];
    if (!target || page >= [document pageCount]) return nil;
    return [NSString stringWithFormat:@"Page %lu", (unsigned long)(page+1)];
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    if (![backBtn isHidden] || sidebarTemporary) {
        if (direction < 0) {
            if (sidebarTemporary) [self toggleSidebar:nil];
            else [self toggleInspector:nil];
        }
        return;
    }
    NSMutableArray *stack = direction < 0 ? activeTab->backJumps : activeTab->forwardJumps;
    NSDictionary *location = [self jumpLocation];
    NSDictionary *target = LMNavigationPop(stack);
    LMNavigationPush(direction < 0 ? activeTab->forwardJumps : activeTab->backJumps, location);
    NSUInteger page = [[target objectForKey:@"page"] unsignedIntegerValue];
    [self scrollToPage:page];
    NSRect rect = [canvasView rectForPage:page];
    NSPoint offset = [[target objectForKey:@"offset"] pointValue];
    NSClipView *clip = [canvasScroll contentView];
    layingOut = YES;
    [clip scrollToPoint:NSMakePoint(rect.origin.x+offset.x*zoomScale,rect.origin.y+offset.y*zoomScale)];
    [canvasScroll reflectScrolledClipView:clip];
    layingOut = NO;
}

- (void)canvasScrolled:(NSNotification *)note {
    if (!layingOut) [self selectPageFromCanvasScroll];
}

- (void)selectPageFromCanvasScroll {
    if (!document || !continuousScroll) return;
    NSRect vis = [[canvasScroll contentView] documentVisibleRect];
    NSUInteger p = [canvasView pageIndexAtVisibleCenterY:NSMidY(vis)];
    if (p != currentPage && p < [document pageCount]) {
        currentPage = p;
        [thumbnailView revealPage];
        [inspectorView setNeedsDisplay:YES];
        [self updateToolbarStates];
        [surface setNeedsDisplay:YES];
    }
}

- (void)previousPage:(id)sender {
    if (document && currentPage > 0) [self scrollToPage:currentPage - 1];
}

- (void)nextPage:(id)sender {
    if (document && currentPage + 1 < [document pageCount]) [self scrollToPage:currentPage + 1];
}

- (void)firstPage:(id)sender {
    if (document) [self scrollToPage:0];
}

- (void)lastPage:(id)sender {
    if (document && [document pageCount] > 0) [self scrollToPage:[document pageCount] - 1];
}

// --- Sidebar & View Toggles ---

- (void)showSidebarThumbs:(id)sender {
    [sideModeSegments setSelectedIndex:0];
    [thumbnailView setShowOutline:NO];
    [thumbnailView revealPage];
    [window makeFirstResponder:thumbnailView];
    [self updateToolbarStates];
}

- (void)showSidebarOutline:(id)sender {
    [sideModeSegments setSelectedIndex:1];
    [thumbnailView setShowOutline:YES];
    [thumbnailView revealPage];
    [window makeFirstResponder:thumbnailView];
    [self updateToolbarStates];
}

- (void)sidebarModeChanged:(LMSegments *)sender {
    if ([sender selectedIndex] == 1) [self showSidebarOutline:sender];
    else [self showSidebarThumbs:sender];
}

- (void)rememberSidebar {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setDouble:sidebarState.navigationWidth forKey:@"LumenSidebarWidth"];
    [defaults setBool:sidebarState.navigationHidden forKey:@"LumenSidebarHidden"];
}
- (void)resizePane:(LMPane)pane by:(CGFloat)delta finished:(BOOL)finished {
    if (!sidebarDragging) {
        sidebarDragging = YES;
        sidebarStart = sidebarState;
        sidebarStartWidth = sidebarWidth;
    }
    sidebarState = LMTrackPane(surface, self, @selector(layoutMainWindow), sidebarStart, pane, sidebarStartWidth,
        delta, LMLayoutNavigationMin, sidebarMaximum, finished);
    if (LMSinglePage([surface bounds], (LMColumnOptions){.hasNavigation=YES}, YES)) {
        sidebarTemporary = !delta || !sidebarState.navigationHidden;
        sidebarState.navigationHidden = sidebarStart.navigationHidden;
    }
    if (finished) { sidebarDragging = NO; if (delta) [self rememberSidebar]; }
    [self layoutMainWindow];
}
- (void)resetSidebar:(id)sender {
    sidebarState = (LMPanePreferences){0};
    sidebarTemporary = NO;
    [self rememberSidebar];
    [self layoutMainWindow];
}
- (void)sidebarPageChosen {
    if (sidebarTemporary) [self toggleSidebar:nil];
}
- (void)toggleSidebar:(id)sender {
    if (!document || [document kind] != LPDocumentKindPDF) return;
    NSRect b = [surface bounds];
    if (LMSinglePage(b, (LMColumnOptions){.hasNavigation=YES}, YES)) {
        sidebarTemporary = !sidebarVisible;
        if (sidebarTemporary) inspectorVisible = NO;
    } else {
        if (!sidebarVisible && sidebarMaximum < LMLayoutNavigationMin) inspectorVisible = NO;
        sidebarState.navigationHidden = sidebarVisible;
        [self rememberSidebar];
    }
    [self layoutMainWindow];
    [window makeFirstResponder:sidebarVisible ? (id)thumbnailView : (id)canvasView];
}

- (void)toggleInspector:(id)sender {
    inspectorVisible = !inspectorVisible;
    [window makeFirstResponder:canvasView];
    [inspectorView syncControlsFromDocument];
    [self layoutMainWindow];
    [self updateToolbarStates];
}

- (void)toggleMarkupBar:(id)sender {
    [canvasView cancelInk];
    if (!document) return;
    markupBarVisible = !markupBarVisible;
    if (markupBarVisible && activeTool == LPToolCrop) {
        activeTool = LPToolHighlight;
        [canvasView clearPendingCrop];
    }
    if (!markupBarVisible && activeTool != LPToolCrop) {
        activeTool = LPToolSelect;
        id focus = [window firstResponder];
        if ([focus isKindOfClass:[NSView class]] && [(NSView *)focus isDescendantOf:markupBarView]) {
            [window makeFirstResponder:canvasView];
        }
    }
    [self syncSubbarDisclosuresAnimated:YES];
    [self layoutMainWindow];
    [self updateToolbarStates];
}

- (void)setActiveTool:(LPAnnotationTool)tool {
    [canvasView cancelInk];
    activeTool = tool;
    [canvasView lumenTouchTextSelect:NSMakeRange(NSNotFound, 0)];
    if (tool != LPToolCrop) [canvasView clearPendingCrop];
    [window makeFirstResponder:canvasView];
    [self updateToolbarStates];
}

- (void)selectMarkupTool:(LPPillButton *)sender {
    LPAnnotationTool t = (LPAnnotationTool)[sender tag];
    if (t == LPToolHighlight) activeColorHex = 0xf59e0b;
    [self setActiveTool:t];
}

- (void)selectMarkupSwatch:(LPPillButton *)sender {
    NSUInteger idx = (NSUInteger)[sender tag];
    if (idx < kMarkupSwatchCount) {
        activeColorHex = kMarkupSwatches[idx];
        [self updateToolbarStates];
    }
}

- (void)cycleStrokeWidth:(id)sender {
    if (activeStrokeWidth < 2.0) activeStrokeWidth = 2.4;
    else if (activeStrokeWidth < 3.5) activeStrokeWidth = 4.2;
    else activeStrokeWidth = 1.4;
    [self updateToolbarStates];
}

- (void)setContinuousMode:(id)sender {
    continuousScroll = YES;
    [self refreshDocumentViews];
    [self scrollToPage:currentPage];
}

- (void)setSinglePageMode:(id)sender {
    continuousScroll = NO;
    [self refreshDocumentViews];
}

// --- Zoom ---

- (void)zoomTo:(CGFloat)scale at:(NSPoint)point from:(NSPoint)origin
        scale:(CGFloat)oldScale page:(NSUInteger)index oldPageOrigin:(NSPoint)oldPage {
    if (!document || scale<=0 || !isfinite(scale)) return;
    fitting = NO;
    zoomScale = scale;
    if (scale >= LMZoomMin) zoomFloor = LMZoomMin;
    layingOut = YES;
    [canvasView rebuildLayoutForViewportWidth:[canvasScroll contentSize].width];
    NSPoint target = LMZoomOrigin(origin,point,oldPage,[canvasView rectForPage:index].origin,scale/oldScale);
    pinchTarget = target;
    [canvasView scrollPoint:target];
    layingOut = NO;
    [self selectPageFromCanvasScroll];
    [self updateToolbarStates];
}
- (void)zoomTo:(CGFloat)scale at:(NSPoint)point {
    NSPoint origin = [[canvasScroll contentView] bounds].origin;
    NSUInteger index = [canvasView pageIndexAtVisibleCenterY:origin.y+point.y];
    [self zoomTo:scale at:point from:origin scale:zoomScale page:index oldPageOrigin:[canvasView rectForPage:index].origin];
}
- (void)contentZoom:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase {
    if (!document) return;
    if (phase == LMZoomStep) {
        [self zoomTo:MAX(zoomFloor,MIN(LMZoomMax,scale)) at:point];
        return;
    }
    if (phase == LMZoomBegin) {
        pinchDocument = document;
        pinchScale = zoomScale;
        pinchFloor = zoomFloor;
        pinchFitting = fitting;
        pinchFitWidth = fitToWidth;
        pinchTarget = pinchScroll = [[canvasScroll contentView] bounds].origin;
        pinchPage = [canvasView pageIndexAtVisibleCenterY:pinchScroll.y+point.y];
        pinchPageOrigin = [canvasView rectForPage:pinchPage].origin;
    } else if (pinchDocument == document) {
        if (phase == LMZoomChange && (scale != pinchScale || zoomScale != pinchScale)) {
            [self zoomTo:MAX(zoomFloor,MIN(LMZoomMax,scale)) at:point from:pinchScroll
                   scale:pinchScale page:pinchPage oldPageOrigin:pinchPageOrigin];
        } else if (phase == LMZoomCancel) {
            [self zoomTo:pinchScale at:point from:pinchScroll scale:pinchScale
                   page:pinchPage oldPageOrigin:pinchPageOrigin];
            zoomFloor = pinchFloor;
            fitting = pinchFitting;
            fitToWidth = pinchFitWidth;
            [self updateToolbarStates];
        }
    }
    if (phase == LMZoomEnd || phase == LMZoomCancel) pinchDocument = nil;
}
- (void)panContentZoomBy:(NSPoint)translation {
    if (!document || pinchDocument != document) return;
    [canvasView scrollPoint:NSMakePoint(pinchTarget.x-translation.x,pinchTarget.y-translation.y)];
}
- (void)zoomSteps:(CGFloat)steps at:(NSPoint)point {
    if (steps) [self contentZoom:LMZoomBySteps(zoomScale,steps) at:point phase:LMZoomStep];
}
- (NSPoint)center {
    NSSize size = [canvasScroll contentSize];
    return NSMakePoint(size.width/2,size.height/2);
}
- (void)zoomIn:(id)sender { [self zoomSteps:1 at:[self center]]; }
- (void)zoomOut:(id)sender { [self zoomSteps:-1 at:[self center]]; }
- (void)zoomActualSize:(id)sender { [self zoomTo:1 at:[self center]]; }
- (void)zoomToFit:(id)sender { [self computeFitZoomForCurrentViewport:NO]; [self refreshDocumentViews]; [self scrollToPage:currentPage]; }
- (void)zoomFitWidth:(id)sender { [self computeFitZoomForCurrentViewport:YES]; [self refreshDocumentViews]; [self scrollToPage:currentPage]; }

// --- Rotate, Flip & Crop ---

- (void)rotateLeft:(id)sender {
    if (!document) return;
    [document rotatePage:currentPage byDegrees:-90];
    [canvasView clearPendingCrop];
    [self refreshDocumentViews];
    [self scrollToPage:currentPage];
}

- (void)rotateRight:(id)sender {
    if (!document) return;
    [document rotatePage:currentPage byDegrees:90];
    [canvasView clearPendingCrop];
    [self refreshDocumentViews];
    [self scrollToPage:currentPage];
}

- (void)flipHorizontal:(id)sender {
    if (!document) return;
    [document flipPageHorizontal:currentPage];
    [self refreshDocumentViews];
}

- (void)flipVertical:(id)sender {
    if (!document) return;
    [document flipPageVertical:currentPage];
    [self refreshDocumentViews];
}

- (void)toggleCropMode:(id)sender {
    [canvasView cancelInk];
    if (!document) return;
    if (activeTool == LPToolCrop) {
        [self cancelCropAction:nil];
    } else {
        markupBarVisible = NO;
        activeTool = LPToolCrop;
        [canvasView clearPendingCrop];
        [window makeFirstResponder:canvasView];
        [self syncSubbarDisclosuresAnimated:YES];
        [self layoutMainWindow];
        [self updateToolbarStates];
    }
}

- (void)applyCropAction:(id)sender {
    if ([canvasView applyPendingCrop]) {
        activeTool = LPToolSelect;
        [window makeFirstResponder:canvasView];
        [self syncSubbarDisclosuresAnimated:YES];
        [self layoutMainWindow];
        [self refreshDocumentViews];
        [self scrollToPage:currentPage];
        [self setStatusBanner:@"Cropped. Ctrl+Z to undo." isError:NO];
    }
}

- (void)resetCropAction:(id)sender {
    if (!document) return;
    [document resetCropOnPage:currentPage];
    [canvasView clearPendingCrop];
    [self refreshDocumentViews];
    [self setStatusBanner:@"Crop reset." isError:NO];
}

- (void)cancelCropAction:(id)sender {
    activeTool = LPToolSelect;
    [canvasView clearPendingCrop];
    [window makeFirstResponder:canvasView];
    [self syncSubbarDisclosuresAnimated:YES];
    [self layoutMainWindow];
    [self updateToolbarStates];
}

// --- Undo & Annotations ---

- (void)history:(BOOL)forward {
    NSUInteger page = [document historyPage:forward];
    if (!document || page == NSNotFound) return;
    if (forward) [document redo]; else [document undo];
    [canvasView clearPendingCrop];
    [canvasView clearSelectedAnnotation];
    [self refreshDocumentViews];
    if (currentPage != page || fitting) [self scrollToPage:page];
}
- (void)undoAction:(id)sender { [self history:NO]; }
- (void)redoAction:(id)sender { [self history:YES]; }

- (void)copyAction:(id)sender {
    NSResponder *focus = [window firstResponder];
    if ([focus isKindOfClass:[NSTextView class]] && [(NSTextView *)focus selectedRange].length) {
        [(NSTextView *)focus copy:sender];
    } else if (focus == canvasView && [canvasView lumenTouchTextRange].length) {
        [canvasView copy:sender];
    } else {
        [self copyPageTextAction:sender];
    }
}

- (void)copyPageTextAction:(id)sender {
    if ([document kind] == LPDocumentKindImage && !operation && ![LMReview activeIn:window] && ![LMPrintSheet activeIn:window]) {
        [self startOutput:nil format:LPExportFormatPNG save:NO clipboard:YES];
        return;
    }
    if (!document || [document kind] != LPDocumentKindPDF) return;
    if (![document hasEmbeddedTextOnPage:currentPage] && [[document recognizedTextForPage:currentPage] length]) {
        [self copyRecognizedText:nil];
        return;
    }
    [self cancelCopy];
    copyPage = currentPage;
    copyStartedAt = LMMotionNow();
    copyBoard = [[NSPasteboard generalPasteboard] changeCount];
    copyReading = [[document readPages:NSMakeRange(copyPage, 1) find:nil] retain];
    [copyReading waitFor:.05];
    copyTimer = [NSTimer scheduledTimerWithTimeInterval:.05 target:self selector:@selector(copyTimerTick:) userInfo:nil repeats:YES];
    [self copyTimerTick:nil];
}

- (void)cancelCopy {
    [copyReading stop];
    [copyReading release];
    copyReading = nil;
    [copyTimer invalidate];
    copyTimer = nil;
    BOOL shown = copyWaiting && bannerText == copyWaiting;
    [copyWaiting release];
    copyWaiting = nil;
    if (shown) [self setStatusBanner:nil isError:NO];
}

- (void)copyTimerTick:(NSTimer *)sender {
    NSTimeInterval waited = LMMotionNow() - copyStartedAt;
    if (!copyReading || (waited > LPPagePatience && ![copyReading waitFor:0])) {
        [self cancelCopy];
        [self setStatusBanner:[NSString stringWithFormat:@"The text of page %lu could not be read. This PDF may be damaged.",
            (unsigned long)(copyPage + 1)] isError:YES];
        return;
    }
    if (![copyReading waitFor:0]) {
        if (waited * 1000 < LMTimeActivityDelay || copyWaiting || operation) return;
        copyWaiting = [[NSString alloc] initWithFormat:@"Reading page %lu\u2026", (unsigned long)(copyPage + 1)];
        [self setStatusBanner:copyWaiting isError:NO];
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(dismissBanner:) object:nil];
        [bannerDismissBtn setTitle:@"Cancel"];
        [bannerDismissBtn setToolTip:@"Stop copying the text of this page"];
        return;
    }
    NSString *txt = [[[[copyReading take:0] lastObject] retain] autorelease];
    BOOL late = [[NSPasteboard generalPasteboard] changeCount] != copyBoard;
    [self cancelCopy];
    if (late) return;   // Something else has been copied since
    if (![txt length]) {
        [self setStatusBanner:[document isScannedPage:copyPage] ?
            @"This page is scanned. Press Ctrl+Shift+T to recognize its text." :
            @"This page has no text to copy." isError:NO];
        return;
    }
    if (!LMCopyPlainText(txt,canvasView,[canvasView visibleRect])) {
        [self setStatusBanner:@"Could not copy page text. Try again." isError:YES];
        return;
    }
    [self setStatusBanner:[NSString stringWithFormat:@"Copied the text of page %lu", (unsigned long)(copyPage + 1)] isError:NO];
}

- (void)clearPageAnnotationsAction:(id)sender {
    if (!document) return;
    [document clearUserAnnotationsOnPage:currentPage];
    [canvasView clearSelectedAnnotation];
    [self refreshDocumentViews];
}

- (void)deleteSelectedAnnotationAction:(id)sender {
    if (!document) return;
    NSUInteger uid = [canvasView selectedAnnotationUID];
    if (uid == 0) return;
    if ([document removeAnnotationWithUID:uid onPage:[canvasView selectedAnnotationPage]]) {
        [canvasView clearSelectedAnnotation];
        [self refreshDocumentViews];
    }
}

- (void)modalAccept:(id)sender {
    [NSApp stopModalWithCode:NSOKButton];
}

- (void)modalCancel:(id)sender {
    [NSApp stopModalWithCode:NSCancelButton];
}

- (NSString *)promptForAnnotationTextTitle:(NSString *)title defaultText:(NSString *)defText {
    NSPanel *panel = [[[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 360, 134)
        styleMask:NSTitledWindowMask | NSClosableWindowMask
          backing:NSBackingStoreBuffered defer:NO] autorelease];
    [panel setTitle:title ?: @"Annotation"];

    NSView *cv = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 360, 134)] autorelease];
    [panel setContentView:cv];

    NSTextField *lbl = [[[NSTextField alloc] initWithFrame:NSMakeRect(18, 96, 324, 20)] autorelease];
    BOOL secret = [title isEqual:@"Password-Protected PDF"];
    [lbl setStringValue:secret ? @"Enter the PDF password" : @"Enter annotation text"];
    [lbl setFont:LMFont(12.5, YES)];
    [lbl setTextColor:LMRawColor(kInk)];
    [lbl setBezeled:NO]; [lbl setDrawsBackground:NO]; [lbl setEditable:NO]; [lbl setSelectable:NO];
    [cv addSubview:lbl];

    NSTextField *input = [[[(secret ? [NSSecureTextField class] : [NSTextField class]) alloc] initWithFrame:NSMakeRect(18, 60, 324, 28)] autorelease];
    [input setFont:LMFont(13, NO)];
    [input setStringValue:defText ?: @""];
    [input setTarget:self];
    [input setAction:@selector(modalAccept:)];
    [cv addSubview:input];

    NSButton *cancelB = [[[NSButton alloc] initWithFrame:NSMakeRect(172, 16, 80, 30)] autorelease];
    [cancelB setTitle:@"Cancel"];
    [cancelB setKeyEquivalent:@"\033"];
    [cancelB setTarget:self];
    [cancelB setAction:@selector(modalCancel:)];
    [cv addSubview:cancelB];

    NSButton *okB = [[[NSButton alloc] initWithFrame:NSMakeRect(262, 16, 80, 30)] autorelease];
    [okB setTitle:secret ? @"Open" : @"Add"];
    [okB setKeyEquivalent:@"\r"];
    [okB setTarget:self];
    [okB setAction:@selector(modalAccept:)];
    [cv addSubview:okB];

    [panel center];
    [panel makeFirstResponder:input];
    NSInteger res = [NSApp runModalForWindow:panel];
    [panel orderOut:nil];
    if (res == NSOKButton) {
        return [input stringValue];
    }
    return nil;
}

// --- Search ---

- (void)endSearchReading {
    [searchReading stop];
    [searchReading release];
    searchReading = nil;
}

- (void)cancelPDFSearch {
    searchGeneration++;
    searchingPDF = NO;
    [self endSearchReading];
    searchScannedPage = 0;
    [searchTimer invalidate];
    searchTimer = nil;
    [self refreshProgressIndicator];
}

- (void)focusSearch:(id)sender {
    if ([document kind]!=LPDocumentKindPDF) return;
    if (!finding) {
        searchOrigin = [canvasView visibleRect].origin;
        searchPage = currentPage;
        finding = YES;
        [self syncSubbarDisclosuresAnimated:YES];
        [self layoutMainWindow];
    }
    [window makeFirstResponder:searchField];
    [searchField selectText:nil];
}

// Pages are added in order, whether they were searched or recognized later.
- (void)addMatches:(NSArray *)found onPage:(NSUInteger)page {
    NSUInteger at = 0;
    for (LPSearchMatch *match in mutableSearchMatches) {
        if (match->pageIndex == page) return;
        if (match->pageIndex < page) at++;
    }
    if (![found count]) return;
    [mutableSearchMatches replaceObjectsInRange:NSMakeRange(at, 0) withObjectsFromArray:found];
    [searchMatches release];
    searchMatches = [[NSArray alloc] initWithArray:mutableSearchMatches];
    if (currentMatchIndex >= (NSInteger)at) currentMatchIndex += [found count];
}

- (void)showSearchState {
    [self refreshProgressIndicator];
    [canvasView setNeedsDisplay:YES];
    [self updateToolbarStates];
    [surface setNeedsDisplay:YES];
}

- (void)startSearchPreferringPage:(NSInteger)page {
    searchingPDF = YES;
    searchScannedPage = searchUnread = 0;
    searchPreferredPage = page;
    searchStartedAt = LMMotionNow();
    searchReading = [[document readPages:NSMakeRange(0, [document pageCount]) find:searchQuery] retain];
    searchTimer = [NSTimer scheduledTimerWithTimeInterval:.03 target:self selector:@selector(searchTimerTick:)
                                                 userInfo:nil repeats:YES];
    [searchReading waitFor:.05];    // Most PDFs need no more
    [self searchTimerTick:nil];
}

// Takes the pages searched since the last look. A page that never ends is
// given up, and its thread with it, and the search goes on behind it.
- (void)searchTimerTick:(NSTimer *)sender {
    if (!searchingPDF || !document || [document kind] != LPDocumentKindPDF) {
        [self cancelPDFSearch];
        return;
    }
    NSUInteger total = [document pageCount], before = searchScannedPage;
    for (NSArray *found in [searchReading take:searchPagesPerSlice]) {
        [self addMatches:found onPage:searchScannedPage];
        if ([found count] && (NSInteger)searchScannedPage == searchPreferredPage) {
            currentMatchIndex = -1;
            for (LPSearchMatch *match in searchMatches) {
                currentMatchIndex++;
                if (match->pageIndex == searchScannedPage) break;
            }
            [self revealMatch:[searchMatches objectAtIndex:(NSUInteger)currentMatchIndex]];
        }
        searchScannedPage++;
    }
    if (currentMatchIndex < 0 && [searchMatches count]) {
        currentMatchIndex = 0;
        if (searchPreferredPage < 0) [self jumpToMatch:[searchMatches objectAtIndex:0]];
    }
    BOOL givenUp = NO;
    if (searchReading && [searchReading timeOnPage] > LPPagePatience && [searchReading pagesTaken] == searchScannedPage) {
        [self endSearchReading];
        searchUnread++;
        searchScannedPage++;
        searchStuckAt = LMMotionNow();
    }
    if (!searchReading && searchScannedPage < total) {
        searchReading = [[document readPages:NSMakeRange(searchScannedPage, total - searchScannedPage) find:searchQuery] retain];
        givenUp = !searchReading && LMMotionNow() - MAX(searchStartedAt, searchStuckAt) > LPPagePatience;
    }
    if (searchScannedPage < total && !givenUp) {
        if (!sender || searchScannedPage != before) [self showSearchState];
        else [self refreshProgressIndicator];
        return;
    }
    searchingPDF = NO;
    [searchTimer invalidate];
    searchTimer = nil;
    [self endSearchReading];
    if (givenUp || searchUnread) [self setStatusBanner:[searchMatches count]
        ? @"Some pages could not be searched. This PDF may be damaged."
        : @"No matches in the pages that could be read. This PDF may be damaged." isError:YES];
    else if (![searchMatches count]) [self setStatusBanner:@"No matches in this PDF" isError:NO];
    [self showSearchState];
}

- (void)searchSubmitted:(id)sender {
    if (!document || [document kind] != LPDocumentKindPDF) return;
    if (!finding) {
        searchOrigin = [canvasView visibleRect].origin;
        searchPage = currentPage;
        finding = YES;
        [self syncSubbarDisclosuresAnimated:YES];
        [self layoutMainWindow];
    }
    NSString *q = [[searchField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([q length] && [q isEqual:searchQuery] && !searchingPDF && [searchMatches count]) {
        if ([[NSApp currentEvent] modifierFlags] & NSShiftKeyMask) [self findPrevMatch:nil];
        else [self findNextMatch:nil];
        return;
    }
    [self cancelPDFSearch];
    if (bannerText && !bannerIsError && !operation) [self dismissBanner:nil];
    [searchQuery release];
    searchQuery = [q copy];
    [mutableSearchMatches removeAllObjects];
    [searchMatches release];
    searchMatches = [NSArray new];
    currentMatchIndex = -1;

    if (![q length]) {
        [canvasView setNeedsDisplay:YES];
        [self updateToolbarStates];
        [surface setNeedsDisplay:YES];
        return;
    }

    [self startSearchPreferringPage:-1];
}
- (void)revealMatch:(LPSearchMatch *)m {
    [self scrollToPage:m->pageIndex];
    NSRect r = [document displayRectFromSourceRect:m->rect onPage:m->pageIndex];
    NSRect page = [canvasView rectForPage:m->pageIndex];
    [canvasView scrollRectToVisible:NSInsetRect(NSMakeRect(page.origin.x+r.origin.x*zoomScale,
        page.origin.y+r.origin.y*zoomScale,r.size.width*zoomScale,r.size.height*zoomScale),-16,-16)];
    NSString *status = [NSString stringWithFormat:@"Match %ld of %lu",(long)currentMatchIndex+1,
        (unsigned long)[searchMatches count]];
    NSAccessibilityPostNotificationWithUserInfo(surface,NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:status forKey:NSAccessibilityAnnouncementKey]);
}

- (void)jumpToMatch:(LPSearchMatch *)match {
    if ([canvasView navigationInteractionActive]) return;
    NSDictionary *origin = [self jumpLocation];
    [self revealMatch:match];
    [self rememberJumpFrom:origin];
}

- (void)findNextMatch:(id)sender {
    if ([searchMatches count] == 0) return;
    searchPreferredPage = -1;
    currentMatchIndex = (currentMatchIndex + 1) % (NSInteger)[searchMatches count];
    LPSearchMatch *m = [searchMatches objectAtIndex:(NSUInteger)currentMatchIndex];
    [self jumpToMatch:m];
    [canvasView setNeedsDisplay:YES];
    [surface setNeedsDisplay:YES];
}

- (void)findPrevMatch:(id)sender {
    if ([searchMatches count] == 0) return;
    searchPreferredPage = -1;
    currentMatchIndex = (currentMatchIndex - 1 + (NSInteger)[searchMatches count]) % (NSInteger)[searchMatches count];
    LPSearchMatch *m = [searchMatches objectAtIndex:(NSUInteger)currentMatchIndex];
    [self jumpToMatch:m];
    [canvasView setNeedsDisplay:YES];
    [surface setNeedsDisplay:YES];
}

// --- Open / Save As / Export ---

- (void)openDocumentPanel:(id)sender {
    if (LMWindowHasActiveSheet(window) || operation) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:YES];
    [panel setAllowedFileTypes:[LPDocument supportedFileExtensions]];
    if ([panel runModal] == NSOKButton) {
        NSArray *urls = [panel filenames];
        for (NSString *file in urls) [self openChosen:file recordRecent:YES];
    }
}

- (void)runSavePanelWithDefaultFormat:(LPExportFormat)defaultFmt title:(NSString *)panelTitle save:(BOOL)save {
    if (!document || operation || [LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return;
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setTitle:panelTitle];
    if ([document isEncrypted]) {
        NSInteger answer = NSRunAlertPanel(@"Create an unprotected copy?",
            @"Anyone with access to the exported file can open it without a password.",
            @"Cancel", @"Continue", nil);
        if (answer!=NSAlertAlternateReturn) return;
    }
    NSString *base = [[document fileName] stringByDeletingPathExtension];
    NSString *ext = @"pdf";
    if (defaultFmt == LPExportFormatPNG) ext = @"png";
    else if (defaultFmt == LPExportFormatJPEG) ext = @"jpg";
    else if (defaultFmt == LPExportFormatTIFF) ext = @"tiff";

    // Format selector accessory
    NSView *acc = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 320, 34)] autorelease];
    NSTextField *lbl = [[[NSTextField alloc] initWithFrame:NSMakeRect(8, 8, 66, 20)] autorelease];
    [lbl setStringValue:@"Format:"];
    [lbl setBezeled:NO]; [lbl setDrawsBackground:NO]; [lbl setEditable:NO]; [lbl setSelectable:NO];
    [acc addSubview:lbl];

    LMChoice *fmtPopup = [[[LMChoice alloc] initWithFrame:NSMakeRect(76, 4, 224, 26) pullsDown:NO] autorelease];
    [fmtPopup addItemsWithTitles:[NSArray arrayWithObjects:
        @"PDF Document (.pdf)", @"PNG Image (.png)", @"JPEG Image (.jpg)", @"TIFF Image (.tiff)", nil]];
    [fmtPopup selectItemAtIndex:(NSInteger)defaultFmt];
    [acc addSubview:fmtPopup];
    [panel setAccessoryView:save ? nil : acc];
    [panel setRequiredFileType:save ? ext : nil];

    NSString *suggested = [NSString stringWithFormat:@"%@-edited.%@", base, ext];
    if ([panel runModalForDirectory:[[document filePath] stringByDeletingLastPathComponent]
                               file:suggested] == NSOKButton) {
        NSString *dest = [panel filename];
        LPExportFormat chosen = (LPExportFormat)[fmtPopup indexOfSelectedItem];
        LPExportFormat finalFmt = [LPDocument exportFormatForPath:dest fallback:chosen];
        // Append extension if user omitted it
        if (![[dest pathExtension] length]) {
            NSString *ex = (finalFmt == LPExportFormatPDF) ? @"pdf"
                         : (finalFmt == LPExportFormatPNG) ? @"png"
                         : (finalFmt == LPExportFormatJPEG) ? @"jpg" : @"tiff";
            dest = [dest stringByAppendingPathExtension:ex];
            if ([[NSFileManager defaultManager] fileExistsAtPath:dest]) {
                [self setStatusBanner:@"That file exists. Enter the full name to review replacement." isError:YES];
                return;
            }
        }
        if (chosen != finalFmt || [LPDocument exportFormatForPath:dest fallback:-1] != finalFmt) {
            [self setStatusBanner:@"Choose a filename extension matching the selected format." isError:YES];
            return;
        }
        [self startExport:dest format:finalFmt save:save];
    }
}

- (void)saveCopyAction:(id)sender {
    if ([document kind] == LPDocumentKindImage)
        [self runSavePanelWithDefaultFormat:LPExportFormatPNG title:@"Save PNG Copy" save:YES];
    else [self saveAsPDFAction:sender];
}

- (void)saveAsPDFAction:(id)sender {
    [self runSavePanelWithDefaultFormat:LPExportFormatPDF title:@"Save As PDF" save:YES];
}

- (void)exportDocumentPanel:(id)sender {
    LPExportFormat defFmt = (document && [document kind] == LPDocumentKindImage)
        ? LPExportFormatPNG : LPExportFormatPDF;
    [self runSavePanelWithDefaultFormat:defFmt title:@"Export Document" save:NO];
}

- (void)exportCurrentPagePNG:(id)sender {
    [self runSavePanelWithDefaultFormat:LPExportFormatPNG title:@"Export Page as PNG" save:NO];
}

- (void)printDocumentAction:(id)sender {
    (void)sender;
    if (!document || operation || [LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return;
    LPPrintSource *src = [[[LPPrintSource alloc] init] autorelease];
    src->snapshot = [[document exportSnapshot] retain];
    src->jobTitle = [(activeTab ? [self titleForTab:activeTab] : [document fileName]) copy];
    src->initialPage = currentPage + 1;
    src->hasAnnotations = ([document totalAnnotationCount] > 0);
    CGFloat hdr = LMHeaderClass() ? (LMSizeHeader + tabRowHeight) : 0;
    LMPrintSheet *ps = [LMPrintSheet presentIn:window header:hdr source:src delegate:self];
    if (ps) {
        CGFloat scale = MAX(1.0, MIN(2.0, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
        [ps setTextScale:scale touch:NO rightToLeft:LPRTL(surface)];
    }
}

- (void)printSheetDidFinish:(LMPrintSheet *)sheet outcome:(LMPrintOutcome)outcome jobID:(NSInteger)jobID
                destination:(NSString *)destination pdfPath:(NSString *)savedPath {
    if (outcome == LMPrintOutcomeSavedPDF) LMRecentRecord(savedPath, @"Preview");
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if ([LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return NO;
    SEL act = [item action];
    if (versionComparison) {
        return sel_isEqual(act, @selector(showVersionHistory:)) ||
               sel_isEqual(act, @selector(closeTab:)) ||
               sel_isEqual(act, @selector(performClose:)) ||
               sel_isEqual(act, @selector(terminate:));
    }
    if (sel_isEqual(act, @selector(showVersionHistory:)))
        return document != nil && ![document isLocked] && ![document isEncrypted] && !operation;
    if (sel_isEqual(act, @selector(revealInFilesAction:)))
        return document != nil && [[document filePath] isAbsolutePath] && !operation;
    if (sel_isEqual(act, @selector(toggleSidebar:)) || sel_isEqual(act, @selector(resetSidebar:)))
        return document && [document kind] == LPDocumentKindPDF;
    if (sel_isEqual(act, @selector(openDocumentPanel:))) return !operation;
    if (sel_isEqual(act, @selector(printDocumentAction:)) ||
        sel_isEqual(act, @selector(saveCopyAction:)) ||
        sel_isEqual(act, @selector(saveAsPDFAction:)) ||
        sel_isEqual(act, @selector(exportDocumentPanel:)) ||
        sel_isEqual(act, @selector(exportCurrentPagePNG:))) {
        return document != nil && !operation;
    }
    if (sel_isEqual(act, @selector(recognizePageText:)) || sel_isEqual(act, @selector(recognizeAllPages:)))
        return [self canRecognizeText] && !textTask;
    return YES;
}

- (BOOL)handleKey:(NSEvent *)event {
    NSString *key = [[event charactersIgnoringModifiers] lowercaseString];
    if (![key length]) return NO;
    NSUInteger flags = [event modifierFlags];
    unichar c = [key characterAtIndex:0];
    BOOL shift = (flags & NSShiftKeyMask)!=0 || c==NSBackTabCharacter;
    BOOL control = (flags & (NSControlKeyMask|NSCommandKeyMask))!=0;
    LMPrintSheet *printSheet = [LMPrintSheet activeIn:window];
    if (printSheet) {
        if (control && c=='w') [printSheet cancel:self];
        else if (control && c=='q') [NSApp terminate:nil];
        else if (![printSheet performKeyEquivalent:event] && !control) return NO;
        return YES;
    }
    LMReview *sheet = [LMReview activeIn:window];
    if (sheet) {
        if (control && c=='w') [sheet cancel:self];
        else if (![sheet performKeyEquivalent:event] && !control) return NO;
        return YES;
    }
    if (versionComparison) {
        if ([versionComparison handleKey:event]) return YES;
        if (control) {
            if (c=='h' && (flags & NSAlternateKeyMask)) [self endVersionHistory:nil];
            else if (c=='w' && !shift) [self endVersionHistory:nil];
            else if (c=='w' && shift) [window performClose:nil];
            else if (c=='q') [NSApp terminate:nil];
            return YES;
        }
        return YES;
    }
    id focus = [window firstResponder];
    BOOL reading = focus == [inspectorView recognizedTextView] && focus;
    BOOL editing = [focus isKindOfClass:[NSTextView class]] && !reading;
    if (editing && (c=='\r' || c=='\n')) { [self searchSubmitted:searchField]; return YES; }
    if (c==27) {
        if ([tabStrip cancelTabDrag]) return YES;
        if (operation) [activity stop:self];
        else if ([self cropBarVisible]) [self cancelCropAction:nil];
        else if (finding || editing || searchingPDF || [searchQuery length]) {
            [self cancelPDFSearch];
            [window makeFirstResponder:canvasView];
            [searchField setStringValue:@""];
            [searchQuery release]; searchQuery = [@"" copy];
            [mutableSearchMatches removeAllObjects];
            [searchMatches release]; searchMatches = [NSArray new];
            currentMatchIndex = -1;
            if (finding) {
                finding = NO;
                [self syncSubbarDisclosuresAnimated:YES];
                [self layoutMainWindow];
                [self scrollToPage:searchPage];
                [canvasView scrollPoint:searchOrigin];
            }
            [self dismissBanner:nil];
            [canvasView setNeedsDisplay:YES];
            [self updateToolbarStates];
        } else if (textTask) [self cancelTextAction:nil];
        else if (bannerText) [self dismissBanner:nil];
        else if (inspectorVisible) [self toggleInspector:nil];
        else if (sidebarTemporary) [self toggleSidebar:nil];
        else return NO;
        return YES;
    }
    if (c==NSF6FunctionKey || ((c=='\t' || c==NSBackTabCharacter) && !control)) {
        NSMutableArray *views = [NSMutableArray array];
        NSMutableArray *regionHeads = [NSMutableArray array];
        #define LP_ADD_STOP(v) do { \
            NSView *_v = (NSView *)(v); \
            if (_v && ![_v isHiddenOrHasHiddenAncestor] && [_v acceptsFirstResponder]) { \
                if (![views containsObject:_v]) [views addObject:_v]; \
            } \
        } while (0)

        if ([tabs count] > 1 && ![tabStrip isHidden]) {
            if (activeTab && activeTab->button) {
                LP_ADD_STOP(activeTab->button);
                [regionHeads addObject:activeTab->button];
            }
            for (LPPreviewTab *t in tabs) {
                LP_ADD_STOP(t->button);
                LP_ADD_STOP(t->closeButton);
            }
            LP_ADD_STOP(tabStrip->plusButton);
            LP_ADD_STOP(tabStrip->allTabsButton);
        }
        NSArray *barBtns = [NSArray arrayWithObjects:openBtn, sidebarBtn, zoomOutBtn, zoomLabelBtn,
            zoomInBtn, fitBtn, rotLeftBtn, rotRightBtn, cropBtn, markupBtn, copyImageBtn,
            ([searchField superview] == surface ? (id)searchField : (id)[NSNull null]),
            ([searchPrevBtn superview] == surface ? (id)searchPrevBtn : (id)[NSNull null]),
            ([searchNextBtn superview] == surface ? (id)searchNextBtn : (id)[NSNull null]),
            inspectorBtn, [exportBtn primaryButton], [exportBtn menuButton], moreBtn, nil];
        NSView *toolbarHead = nil;
        for (id item in barBtns) {
            if (item == [NSNull null]) continue;
            NSUInteger before = [views count];
            LP_ADD_STOP(item);
            if (!toolbarHead && [views count] > before) toolbarHead = item;
        }
        if (toolbarHead) [regionHeads addObject:toolbarHead];

        if ([self wantsInlineFindForWidth:NSWidth([surface bounds])]) {
            LP_ADD_STOP(searchField);
            LP_ADD_STOP(searchPrevBtn);
            LP_ADD_STOP(searchNextBtn);
            if (![searchField isHiddenOrHasHiddenAncestor]) [regionHeads addObject:searchField];
        }
        if ([self markupBarVisible]) {
            LPPillButton *activeToolBtn = nil;
            for (LPPillButton *tb in toolButtons) {
                if ((LPAnnotationTool)[tb tag] == activeTool) activeToolBtn = tb;
                LP_ADD_STOP(tb);
            }
            for (LPPillButton *sb in swatchButtons) LP_ADD_STOP(sb);
            LP_ADD_STOP(strokeBtn);
            LP_ADD_STOP(undoBtn);
            LP_ADD_STOP(clearMarkupBtn);
            if (activeToolBtn && ![activeToolBtn isHiddenOrHasHiddenAncestor]) [regionHeads addObject:activeToolBtn];
        }
        if ([self cropBarVisible]) {
            LP_ADD_STOP(applyCropBtn);
            LP_ADD_STOP(resetCropBtn);
            LP_ADD_STOP(cancelCropBtn);
            if ([applyCropBtn isEnabled]) [regionHeads addObject:applyCropBtn];
            else [regionHeads addObject:cancelCropBtn];
        }
        if (document && sidebarVisible && ![sidebarScroll isHidden]) {
            LP_ADD_STOP([sideModeSegments selectedButton]);
            LP_ADD_STOP(thumbnailView);
            [regionHeads addObject:thumbnailView];
        }
        if (document && ![canvasScroll isHidden]) {
            LP_ADD_STOP(canvasView);
            [regionHeads addObject:canvasView];
            if (noticeShown) {
                LP_ADD_STOP([textNotice actionButton]);
                LP_ADD_STOP([textNotice dismissButton]);
                [regionHeads addObject:[textNotice actionButton]];
            }
        } else if (!document && !loadingDocument) {
            LP_ADD_STOP(welcomeOpenBtn);
            [regionHeads addObject:welcomeOpenBtn];
        }
        if (document && inspectorVisible && ![inspectorScroll isHidden]) {
            LP_ADD_STOP(backBtn);
            NSButton *inspTab = [[inspectorView tabSegments] selectedButton];
            LP_ADD_STOP(inspTab);
            if (inspTab) [regionHeads addObject:inspTab];
            for (NSView *item in [inspectorView subviews]) {
                if (item == [inspectorView tabSegments]) continue;
                LP_ADD_STOP(item);
            }
        }
        LP_ADD_STOP(prevPageBtn);
        LP_ADD_STOP(nextPageBtn);
        LP_ADD_STOP(bannerDismissBtn);
        #undef LP_ADD_STOP

        NSArray *cycle = (c == NSF6FunctionKey && [regionHeads count]) ? regionHeads : views;
        if (![cycle count]) return NO;
        id current = editing ? (id)searchField : focus;
        NSUInteger i = [cycle indexOfObjectIdenticalTo:current];
        if (i == NSNotFound && c == NSF6FunctionKey && [focus isKindOfClass:[NSView class]]) {
            NSView *fv = (NSView *)focus;
            if ([fv isDescendantOf:inspectorView] && [[inspectorView tabSegments] selectedButton])
                i = [cycle indexOfObjectIdenticalTo:[[inspectorView tabSegments] selectedButton]];
            else if ([fv isDescendantOf:markupBarView]) {
                for (NSView *rh in cycle) if ([rh isDescendantOf:markupBarView]) { i = [cycle indexOfObjectIdenticalTo:rh]; break; }
            } else if (toolbarHead) i = [cycle indexOfObjectIdenticalTo:toolbarHead];
        }
        for (NSUInteger n = 0; n < [cycle count]; n++) {
            i = (i == NSNotFound) ? 0 : (i + [cycle count] + (shift ? -1 : 1)) % [cycle count];
            NSView *next = [cycle objectAtIndex:i];
            if ([window makeFirstResponder:next]) {
                if ([next isDescendantOf:inspectorView]) [next scrollRectToVisible:[next bounds]];
                return YES;
            }
        }
        return YES;
    }
    if (!control) return NO;
    if (c=='h' && !shift && (flags & NSAlternateKeyMask)) {
        [self showVersionHistory:nil];
        return YES;
    }
    if (c=='\t' || c==NSBackTabCharacter) { [self cycleTab:shift]; return YES; }
    if (focus == canvasView && c == 'a' && !shift && [canvasView lumenTouchTextEnabled]) {
        [canvasView selectAll:nil];
        return YES;
    }
    if (editing || reading) {
        if (c=='c' && (editing || [focus selectedRange].length)) { [focus copy:nil]; return YES; }
        if (c=='a' && !shift) { [focus selectAll:nil]; return YES; }
        if (c=='z' && editing) {
            if (shift) [[focus undoManager] redo]; else [[focus undoManager] undo];
            return YES;
        }
    }
    switch (c) {
        case 'w': if (shift) [window performClose:nil]; else [self closeTab:nil]; break;
        case 'q': [NSApp terminate:nil]; break;
        case 'o': [openBtn acknowledge]; [self openDocumentPanel:nil]; break;
        case 's': if (shift) [self saveAsPDFAction:nil]; else [self saveCopyAction:nil]; break;
        case 'e': [exportBtn acknowledgePress]; [self exportDocumentPanel:nil]; break;
        case 'p': if (shift) return NO; [self printDocumentAction:nil]; break;
        case 'i': [inspectorBtn acknowledge]; [self toggleInspector:nil]; break;
        case '1': [sidebarBtn acknowledge]; [self toggleSidebar:nil]; break;
        case 'f': [self focusSearch:nil]; break;
        case 'g':
            if (shift) { [searchPrevBtn acknowledge]; [self findPrevMatch:nil]; }
            else { [searchNextBtn acknowledge]; [self findNextMatch:nil]; }
            break;
        case 'a': if (!shift) return NO; [markupBtn acknowledge]; [self toggleMarkupBar:nil]; break;
        case 'z': if (!shift) [undoBtn acknowledge]; [self history:shift]; break;
        case 't': if (!shift) return NO; if ([self canRecognizeText] && !textTask) [self recognizePageText:nil]; break;
        case 'c': [copyImageBtn acknowledge]; [self copyAction:nil]; break;
        case 'k': [cropBtn acknowledge]; [self toggleCropMode:nil]; [window makeFirstResponder:canvasView]; break;
        case 'l': [rotLeftBtn acknowledge]; [self rotateLeft:nil]; break;
        case 'r': [rotRightBtn acknowledge]; [self rotateRight:nil]; break;
        case '=': case '+': [zoomInBtn acknowledgePress]; [self zoomIn:nil]; break;
        case '-': [zoomOutBtn acknowledgePress]; [self zoomOut:nil]; break;
        case '0': [zoomLabelBtn acknowledgePress]; [self zoomActualSize:nil]; break;
        case '9': [fitBtn acknowledge]; [self zoomToFit:nil]; break;
        default: return NO;
    }
    return YES;
}

// --- Desktop MCP (`org.lumenstep.MCP`) Live App Bridge ---

static NSString *lpBoundedUTF8String(NSString *raw, NSUInteger maxBytes, BOOL *outTruncated) {
    if (![raw length]) {
        if (outTruncated) *outTruncated = NO;
        return @"";
    }
    NSData *utf8 = [raw dataUsingEncoding:NSUTF8StringEncoding];
    if ([utf8 length] <= maxBytes) {
        if (outTruncated) *outTruncated = NO;
        return raw;
    }
    if (outTruncated) *outTruncated = YES;
    const unsigned char *bytes = (const unsigned char *)[utf8 bytes];
    NSUInteger end = maxBytes;
    while (end > 0 && (bytes[end] & 0xC0) == 0x80) {
        end--;
    }
    NSString *sliced = [[[NSString alloc] initWithBytes:bytes length:end encoding:NSUTF8StringEncoding] autorelease];
    return sliced ?: @"";
}

static NSString *lpCollapsedSnippetAroundMatch(NSString *pageText, NSRange matchRange) {
    if (![pageText length]) return @"";
    NSUInteger len = [pageText length];
    NSUInteger lead = 72;
    NSUInteger trail = 108;
    NSUInteger start = (matchRange.location != NSNotFound && matchRange.location > lead)
        ? (matchRange.location - lead) : 0;
    NSUInteger end = (matchRange.location != NSNotFound)
        ? MIN(len, NSMaxRange(matchRange) + trail) : MIN(len, 180);
    if (start > 0) {
        NSRange seq = [pageText rangeOfComposedCharacterSequenceAtIndex:start];
        start = seq.location;
    }
    if (end < len && end > 0) {
        NSRange seq = [pageText rangeOfComposedCharacterSequenceAtIndex:(end - 1)];
        end = NSMaxRange(seq);
    }
    NSString *slice = [pageText substringWithRange:NSMakeRange(start, end - start)];
    NSArray *parts = [slice componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *nonEmpty = [NSMutableArray array];
    for (NSString *part in parts) {
        if ([part length]) [nonEmpty addObject:part];
    }
    NSString *joined = [nonEmpty componentsJoinedByString:@" "];
    if (start > 0) joined = [@"…" stringByAppendingString:joined];
    if (end < len) joined = [joined stringByAppendingString:@"…"];
    return joined;
}

static NSString *lpKindString(LPDocument *doc) {
    if (!doc) return @"";
    switch ([doc kind]) {
        case LPDocumentKindPDF: return @"pdf";
        case LPDocumentKindImage: return @"image";
        default: return @"";
    }
}

static NSString *lpZoomModeString(BOOL fit, BOOL widthOnly) {
    if (!fit) return @"manual";
    return widthOnly ? @"fit_width" : @"fit_page";
}

- (void)applySearchQuery:(NSString *)query preferringPage:(NSInteger)preferredPageIndex {
    if (!document || [document kind] != LPDocumentKindPDF || [document isLocked]) return;
    NSString *q = [[query ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] retain];
    [self cancelPDFSearch];
    if (window) {
        if (!finding && [q length]) {
            searchOrigin = [canvasView visibleRect].origin;
            searchPage = currentPage;
            finding = YES;
            [self syncSubbarDisclosuresAnimated:NO];
            [self layoutMainWindow];
        }
        [searchField setStringValue:q];
    }
    [searchQuery release];
    searchQuery = q;
    [mutableSearchMatches removeAllObjects];
    [searchMatches release];
    searchMatches = [NSArray new];
    currentMatchIndex = -1;
    if ([q length] && window) {
        [self startSearchPreferringPage:preferredPageIndex];
        return;
    }
    if ([q length]) [mutableSearchMatches addObjectsFromArray:[document searchText:q]];
    [searchMatches release];
    searchMatches = [[NSArray alloc] initWithArray:mutableSearchMatches];
    if ([searchMatches count]) {
        currentMatchIndex = 0;
        if (preferredPageIndex < 0) currentPage = ((LPSearchMatch *)[searchMatches objectAtIndex:0])->pageIndex;
        for (NSUInteger idx = 0; idx < [searchMatches count]; idx++)
            if ((NSInteger)((LPSearchMatch *)[searchMatches objectAtIndex:idx])->pageIndex == preferredPageIndex) {
                currentMatchIndex = (NSInteger)idx;
                break;
            }
    }
    if (window) [self showSearchState];
}

- (NSDictionary *)lumenConsoleSelection {
    if (operation || awaitingPassword || !document || [document isLocked] || [document isEncrypted] ||
        [document kind] != LPDocumentKindPDF || currentPage >= [document pageCount]) return nil;
    NSString *text = [document readableTextForPage:currentPage];
    if (![text length] || [text length] > 12000) return nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:text, @"text", [document filePath], @"path",
        [NSNumber numberWithUnsignedInteger:currentPage+1], @"page", nil];
}

- (NSDictionary *)lumenMCPContext {
    NSMutableArray *tabRows = [NSMutableArray arrayWithCapacity:[tabs count] + 1];
    for (NSUInteger idx = 0; idx < [tabs count]; idx++) {
        LPPreviewTab *t = [tabs objectAtIndex:idx];
        LPDocument *tdoc = t->doc;
        BOOL isActive = (t == activeTab);
        BOOL tabLocked = [tdoc isLocked];
        NSUInteger tPages = tabLocked ? 0 : [tdoc pageCount];
        NSUInteger tCurPage = (tPages > 0) ? ((isActive ? currentPage : t->page) + 1) : 0;
        NSString *tZoom = isActive
            ? lpZoomModeString(fitting, fitToWidth)
            : lpZoomModeString(t->fit, t->widthOnly);
        CGFloat tScale = isActive ? zoomScale : t->zoom;
        [tabRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithUnsignedInteger:(idx + 1)], @"index",
            ([tdoc filePath] ?: @""), @"path",
            ([tdoc fileName] ?: @""), @"filename",
            ([self titleForTab:t] ?: @"Untitled"), @"title",
            lpKindString(tdoc), @"kind",
            [NSNumber numberWithUnsignedInteger:tPages], @"page_count",
            [NSNumber numberWithUnsignedInteger:tCurPage], @"current_page",
            tZoom, @"zoom_mode",
            [NSNumber numberWithInteger:(NSInteger)llround(tScale * 100.0)], @"zoom_percent",
            [NSNumber numberWithBool:(!tabLocked && [tdoc isDirty])], @"dirty",
            [NSNumber numberWithUnsignedInteger:(tabLocked ? 0 : [tdoc totalAnnotationCount])], @"annotation_count",
            [NSNumber numberWithBool:tabLocked], @"locked",
            [NSNumber numberWithBool:isActive], @"active",
            nil]];
    }
    if (awaitingPassword && [awaitingPasswordPath length]) {
        [tabRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithUnsignedInteger:([tabRows count] + 1)], @"index",
            awaitingPasswordPath, @"path",
            ([awaitingPasswordPath lastPathComponent] ?: @""), @"filename",
            ([awaitingPasswordPath lastPathComponent] ?: @"Locked PDF"), @"title",
            @"pdf", @"kind",
            [NSNumber numberWithUnsignedInteger:0], @"page_count",
            [NSNumber numberWithUnsignedInteger:0], @"current_page",
            @"fit_width", @"zoom_mode",
            [NSNumber numberWithInteger:100], @"zoom_percent",
            [NSNumber numberWithBool:NO], @"dirty",
            [NSNumber numberWithUnsignedInteger:0], @"annotation_count",
            [NSNumber numberWithBool:YES], @"locked",
            [NSNumber numberWithBool:YES], @"active",
            nil]];
    }

    BOOL activeLocked = awaitingPassword || (document != nil && [document isLocked]);
    NSString *actPath = awaitingPassword ? (awaitingPasswordPath ?: @"") : ([document filePath] ?: @"");
    NSString *actName = awaitingPassword
        ? ([awaitingPasswordPath lastPathComponent] ?: @"")
        : ([document fileName] ?: @"");
    NSString *actKind = awaitingPassword ? @"pdf" : lpKindString(document);
    NSUInteger actPageCount = (!activeLocked && document) ? [document pageCount] : 0;
    NSUInteger actCurPage = (actPageCount > 0) ? (currentPage + 1) : 0;

    NSMutableDictionary *ctx = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"running",
        [NSNumber numberWithBool:(window != nil && [window isVisible])], @"window_visible",
        tabRows, @"tabs",
        [NSNumber numberWithUnsignedInteger:[tabRows count]], @"tab_count",
        actPath, @"path",
        actName, @"filename",
        actKind, @"kind",
        [NSNumber numberWithUnsignedInteger:actPageCount], @"page_count",
        [NSNumber numberWithUnsignedInteger:actCurPage], @"current_page",
        lpZoomModeString(fitting, fitToWidth), @"zoom_mode",
        [NSNumber numberWithInteger:(NSInteger)llround(zoomScale * 100.0)], @"zoom_percent",
        [NSNumber numberWithBool:(!activeLocked && document != nil && [document isDirty])], @"dirty",
        [NSNumber numberWithUnsignedInteger:((!activeLocked && document) ? [document totalAnnotationCount] : 0)], @"annotation_count",
        (searchQuery ?: @""), @"search_query",
        [NSNumber numberWithUnsignedInteger:(!activeLocked ? [searchMatches count] : 0)], @"search_match_count",
        [NSNumber numberWithBool:activeLocked], @"locked",
        nil];

    // Privacy invariant: NEVER expose page text if the PDF tab is password-locked / awaiting password.
    if (!activeLocked && document && [document kind] == LPDocumentKindPDF && actPageCount > 0) {
        NSString *rawPageText = [document readableTextForPage:currentPage] ?: @"";
        BOOL truncated = NO;
        NSString *excerpt = lpBoundedUTF8String(rawPageText, 4096, &truncated);
        [ctx setObject:excerpt forKey:@"page_text_excerpt"];
        [ctx setObject:[NSNumber numberWithBool:truncated] forKey:@"page_text_truncated"];
        [ctx setObject:[NSNumber numberWithBool:[document recognizedTextForPage:currentPage] != nil] forKey:@"current_page_has_ocr"];
    }
    // Always NO for images and locked PDFs, which are never read.
    [ctx setObject:[NSNumber numberWithBool:!activeLocked && [document isScannedPage:currentPage]] forKey:@"current_page_scanned"];
    return ctx;
}

// One turn of the run loop, while there is time. Assistant gives up after three seconds.
static BOOL lpWaitUntil(NSDate *limit) {
    if ([limit timeIntervalSinceNow] <= 0) return NO;
    [[LMLifetime shared] beginCommand];
    [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:
        [limit earlierDate:[NSDate dateWithTimeIntervalSinceNow:.02]]];
    [[LMLifetime shared] endCommand];
    return YES;
}

- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    NSDictionary *safeArgs = [args isKindOfClass:[NSDictionary class]] ? args : [NSDictionary dictionary];

    if ([op isEqualToString:@"open_page"]) {
        NSString *rawPath = [[safeArgs objectForKey:@"path"] isKindOfClass:[NSString class]]
            ? [[safeArgs objectForKey:@"path"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            : nil;
        if ([rawPath length]) {
            NSString *decoded = LPDecodeLocalPath(rawPath);
            if (![decoded length]) {
                return [NSDictionary dictionaryWithObjectsAndKeys:
                    [NSNumber numberWithBool:NO], @"ok",
                    @"Invalid document path.", @"error",
                    nil];
            }
            BOOL recordRecent = [[safeArgs objectForKey:@"user_open"] isEqual:[NSNumber numberWithBool:YES]];
            BOOL ok = [self openDocumentAtPath:decoded allowPasswordPrompt:NO recordRecent:recordRecent];
            if (!ok) {
                if (document && [document isLocked] && [[[document filePath] stringByResolvingSymlinksInPath]
                        isEqualToString:[decoded stringByResolvingSymlinksInPath]]) {
                    if (window) [self activateWindow];
                    return [NSDictionary dictionaryWithObjectsAndKeys:
                        [NSNumber numberWithBool:NO], @"ok",
                        [NSNumber numberWithBool:YES], @"locked",
                        ([document filePath] ?: decoded), @"path",
                        @"PDF is password-locked.", @"error",
                        nil];
                }
                return [NSDictionary dictionaryWithObjectsAndKeys:
                    [NSNumber numberWithBool:NO], @"ok",
                    [NSString stringWithFormat:@"Could not open document: %@", [decoded lastPathComponent]], @"error",
                    nil];
            }
        }

        if (!document) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"No document is open in Preview.", @"error",
                nil];
        }
        if (awaitingPassword || [document isLocked]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                [NSNumber numberWithBool:YES], @"locked",
                ([document filePath] ?: @""), @"path",
                @"PDF tab is password-locked.", @"error",
                nil];
        }

        NSInteger targetZeroPage = -1;
        id pageVal = [safeArgs objectForKey:@"page"];
        if ([pageVal respondsToSelector:@selector(integerValue)]) {
            NSInteger reqOneBased = [pageVal integerValue];
            if (reqOneBased > 0 && [document pageCount] > 0) {
                NSUInteger clamped = MIN((NSUInteger)reqOneBased, [document pageCount]);
                targetZeroPage = (NSInteger)(clamped - 1);
                [self scrollToPage:(NSUInteger)targetZeroPage];
                if (activeTab) activeTab->page = currentPage;
            }
        }

        NSString *findStr = [[safeArgs objectForKey:@"find"] isKindOfClass:[NSString class]]
            ? [[safeArgs objectForKey:@"find"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            : @"";
        if ([findStr length] && [document kind] == LPDocumentKindPDF) {
            [self applySearchQuery:findStr preferringPage:targetZeroPage];
            NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:1.5];
            while (searchingPDF && lpWaitUntil(limit)) { }
        }

        if (window) [self activateWindow];
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            ([document filePath] ?: @""), @"path",
            ([document fileName] ?: @""), @"filename",
            lpKindString(document), @"kind",
            [NSNumber numberWithUnsignedInteger:([document pageCount] > 0 ? (currentPage + 1) : 0)], @"page",
            [NSNumber numberWithUnsignedInteger:[document pageCount]], @"page_count",
            findStr, @"find",
            [NSNumber numberWithUnsignedInteger:[searchMatches count]], @"match_count",
            nil];
    }

    if ([op isEqualToString:@"search_pdf"]) {
        if (!document || [document kind] != LPDocumentKindPDF) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"No PDF document is currently active in Preview.", @"error",
                nil];
        }
        if (awaitingPassword || [document isLocked]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                [NSNumber numberWithBool:YES], @"locked",
                @"PDF tab is password-locked.", @"error",
                nil];
        }
        NSString *q = [[safeArgs objectForKey:@"query"] isKindOfClass:[NSString class]]
            ? [[safeArgs objectForKey:@"query"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            : @"";
        if (![q length]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"query is required for search_pdf.", @"error",
                nil];
        }
        NSInteger maxRes = [[safeArgs objectForKey:@"max_results"] respondsToSelector:@selector(integerValue)]
            ? [[safeArgs objectForKey:@"max_results"] integerValue] : 20;
        if (maxRes < 1) maxRes = 1;
        if (maxRes > 100) maxRes = 100;

        NSMutableArray *hits = [NSMutableArray array];
        NSUInteger totalHits = 0;
        NSUInteger nPages = [document pageCount];
        LPDocument *source = [[document retain] autorelease];
        LPReading *reading = [source readPages:NSMakeRange(0, nPages) find:nil];
        NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:2];
        while (reading && ![reading waitFor:0] && lpWaitUntil(limit)) { }
        [reading stop];
        BOOL complete = [reading waitFor:0];
        NSArray *texts = [reading take:0];
        for (NSUInteger p = 0; p < [texts count]; p++) {
            NSString *ptxt = [texts objectAtIndex:p];
            NSRange searchRange = NSMakeRange(0, [ptxt length]);
            while (searchRange.location < [ptxt length] && searchRange.length > 0) {
                NSRange found = [ptxt rangeOfString:q options:NSCaseInsensitiveSearch range:searchRange];
                if (found.location == NSNotFound) break;
                totalHits++;
                if ((NSInteger)[hits count] < maxRes) {
                    NSString *snippet = lpCollapsedSnippetAroundMatch(ptxt, found);
                    [hits addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                        [NSNumber numberWithUnsignedInteger:(p + 1)], @"page",
                        [NSString stringWithFormat:@"[Page %lu]", (unsigned long)(p + 1)], @"citation",
                        snippet, @"snippet",
                        nil]];
                }
                NSUInteger nextStart = NSMaxRange(found);
                if (nextStart >= [ptxt length]) break;
                searchRange = NSMakeRange(nextStart, [ptxt length] - nextStart);
            }
        }
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            ([source filePath] ?: @""), @"path",
            ([source fileName] ?: @""), @"filename",
            [NSNumber numberWithUnsignedInteger:nPages], @"page_count",
            [NSNumber numberWithUnsignedInteger:[texts count]], @"pages_searched",
            [NSNumber numberWithBool:complete], @"complete",
            q, @"query",
            [NSNumber numberWithUnsignedInteger:totalHits], @"total_matches",
            hits, @"matches",
            nil];
    }

    if ([op isEqualToString:@"ocr_page"] || [op isEqualToString:@"recognize_text"])
        return [self performTextRecognition:safeArgs];

    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:NO], @"ok",
        [NSString stringWithFormat:@"Unknown Preview MCP operation: %@", op ?: @""], @"error",
        nil];
}

@end

#import "LPVersions.inc"
