// SPDX-License-Identifier: GPL-2.0-or-later
#import "LPViews.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenClipboard.h"
#import "../kit/LumenCheckpoint.inc"
#include <sys/file.h>
#import "../kit/LumenUtility.inc"
#import "../kit/LumenViewport.h"
#import "../kit/LumenForm.inc"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenLayout.h"
#import <GNUstepGUI/GSTheme.h>
#include <math.h>
#include <stdlib.h>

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

static void drawLPGlyph(LPGlyph g, CGFloat x, CGFloat y, int hex, CGFloat lw) {
    if (g == LPGlyphNone) return;
    [LMRawColor(hex) setStroke];
    [LMRawColor(hex) setFill];
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:lw];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];

    switch (g) {
        case LPGlyphSidebar: {
            [p appendBezierPathWithRoundedRect:NSMakeRect(x + 1, y + 2, 14, 12) xRadius:2 yRadius:2];
            [p moveToPoint:NSMakePoint(x + 5.5, y + 2)];
            [p lineToPoint:NSMakePoint(x + 5.5, y + 14)];
            [p stroke];
            break;
        }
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
- (void)setSwatchHex:(int)hex { swatchHex = hex; [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    BOOL enabled = [self isEnabled];
    LMPalette p = LMPaletteCurrent();
    BOOL pressed = held || [[self cell] isHighlighted];
    LMControlUpdate(&motion, self, enabled, hover, pressed, activeState);
    NSRect pill = NSInsetRect(b, 1, 1);
    int fg = !enabled ? p.disabledText : activeState ? LMAccentForSurfaceText(p.accentText,p.accentSoft,p.dark) : p.ink;
    if (kind == LPBtnPrimary) {
        paint(pill, !enabled ? p.disabledButtonBg : pressed ? p.accentPressed : p.accentFill, LMRadiusControl);
        if (enabled) fg = p.onAccent;
    } else if (activeState) {
        paint(pill, p.accentSoft, LMRadiusControl);
    } else if (enabled && kind == LPBtnDanger) fg = p.critical;
    if (motion.wash.value) {
        [[LMRawColor(p.ink) colorWithAlphaComponent:motion.wash.value] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    }
    if ([[self window] firstResponder] == self && [[self window] isKeyWindow])
        drawRoundedStroke(pill, LMRadiusControl, p.accentFocus, LMStrokeFocus);
    if (swatchHex >= 0) {
        NSPoint c = NSMakePoint(NSMidX(b),NSMidY(b));
        if (activeState) drawRoundedStroke(NSMakeRect(c.x-11,c.y-11,22,22),11,p.ink,2);
        paint(NSMakeRect(c.x-8,c.y-8,16,16),swatchHex,8);
        if (LMContrastRatio(swatchHex,kSubbarBg)<3)
            drawRoundedStroke(NSMakeRect(c.x-8,c.y-8,16,16),8,kMuted,1);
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
        drawLPGlyph(glyph, startX, floor((NSHeight(b) - 16.0) * 0.5), fg, 1.5);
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

@implementation LPSurfaceView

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
    [controller layoutMainWindow];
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
        for (NSString *file in files) if ([controller openDocumentAtPath:file]) opened = YES;
        return opened;
    }
    return NO;
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);

    // Header background
    paint(NSMakeRect(0, 0, w, kHeaderH), kHeaderBg, 0);
    paint(NSMakeRect(0, kHeaderH - 1, w, 1), kHair, 0);

    if (!LMHeaderClass()) LMLabel(@"Preview",16,14,w-32,15,YES,kInk);
    paint(NSMakeRect(0, LMSizeHeader, w, LMSizeHeader-1), kInspectorBg, 0);
    CGFloat y = kHeaderH + [controller additionalBarHeight];
    paint(NSMakeRect(0,kHeaderH,w,y-kHeaderH),kSubbarBg,0);

    // Markup sub-bar background
    if ([controller markupBarVisible]) {
        paint(NSMakeRect(0, y, w, kMarkupBarH), kSubbarBg, 0);
        paint(NSMakeRect(0, y + kMarkupBarH - 1, w, 1), kHair, 0);

        y += kMarkupBarH;
    }

    // Crop sub-bar background
    if ([controller cropBarVisible]) {
        paint(NSMakeRect(0, y, w, kCropBarH), kAccentSoft, 0);
        paint(NSMakeRect(0, y + kCropBarH - 1, w, 1), kHair, 0);
        LPDocumentCanvasView *cv = [controller canvasView];
        LPDocument *cdoc = [controller document];
        NSString *cunit = (cdoc && [cdoc kind] == LPDocumentKindImage) ? @"px" : @"pt";
        NSString *cropMsg = [cv hasPendingCrop]
            ? [NSString stringWithFormat:@"Crop selection: %.0f × %.0f %@  —  Press Return to apply",
                [cv pendingCropDisplayRect].size.width, [cv pendingCropDisplayRect].size.height, cunit]
            : @"Crop mode: Drag on the page to select the region to keep";
        if (w > 460) LMLabel(cropMsg, 16, y + 16, w - 340, 12, YES, kAccent);
        y += kCropBarH;
    }

    CGFloat bodyH = MAX(0, h - y - kFooterH);
    BOOL hasDoc = ([controller document] != nil);

    if (hasDoc) {
        if ([controller sidebarVisible]) {
            paint(NSMakeRect(0, y, kSidebarW, bodyH), kSidebarBg, 0);
            paint(NSMakeRect(kSidebarW - 1, y, 1, bodyH), kHair, 0);
            paint(NSMakeRect(0, y + 47, kSidebarW - 1, 1), kHair, 0);
        }
        if ([controller inspectorVisible]) {
            paint(NSMakeRect(w - kInspectorW, y, kInspectorW, bodyH), kInspectorBg, 0);
            paint(NSMakeRect(w - kInspectorW, y, 1, bodyH), kHair, 0);
        }
    } else {
        // Welcome empty canvas
        paint(NSMakeRect(0, y, w, bodyH), kCanvasBg, 0);
        CGFloat cardW = MIN(460,w-24), cardH = 260;
        NSRect card = NSMakeRect(floor((w - cardW) * 0.5), y + floor((bodyH - cardH) * 0.5) - 10, cardW, cardH);
        paint(card, kInspectorBg, 14);
        drawRoundedStroke(card, 14, dragHover ? kAccent : kHair, dragHover ? 2.5 : 1.0);

        NSRect badge = NSMakeRect(NSMidX(card) - 28, NSMinY(card) + 28, 56, 56);
        paint(badge, kAccentSoft, 14);
        drawLPGlyph(LPGlyphOpen, NSMidX(card) - 8, NSMinY(card) + 48, kAccent, 1.8);

        NSDictionary *tAttr = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(18, YES), NSFontAttributeName, LMRawColor(kInk), NSForegroundColorAttributeName, nil];
        NSString *heading = dragHover ? @"Drop Document to Open" : @"Lumen Preview";
        NSSize hs = [heading sizeWithAttributes:tAttr];
        [heading drawAtPoint:NSMakePoint(NSMidX(card) - hs.width * 0.5, NSMinY(card) + 98) withAttributes:tAttr];

        NSDictionary *sAttr = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(12.5, NO), NSFontAttributeName, LMRawColor(kMuted), NSForegroundColorAttributeName, nil];
        NSString *sub = @"Open an image or PDF to get started.";
        NSSize ss = [sub sizeWithAttributes:sAttr];
        [sub drawAtPoint:NSMakePoint(NSMidX(card) - ss.width * 0.5, NSMinY(card) + 128) withAttributes:sAttr];

        NSString *fmts = @"Or drop a file here.";
        NSSize fs = [fmts sizeWithAttributes:sAttr];
        [fmts drawAtPoint:NSMakePoint(NSMidX(card) - fs.width * 0.5, NSMinY(card) + 150) withAttributes:sAttr];
    }

    // Footer status bar
    CGFloat fy = h - kFooterH;
    paint(NSMakeRect(0, fy, w, kFooterH), kSubbarBg, 0);
    paint(NSMakeRect(0, fy, w, 1), kHair, 0);

    if ([[controller bannerText] length]) {
        LMLabel([controller bannerText], 14, fy+11, w-116, 13, YES, [controller bannerIsError] ? kDanger : kInk);
        return;
    }
    LPDocument *doc = [controller document];
    if (doc) {
        NSUInteger cur = [controller currentPage];
        NSSize dsize = [doc displaySizeForPage:cur];
        LPPageState *st = [doc stateForPage:cur];
        NSString *unit = ([doc kind] == LPDocumentKindPDF) ? @"pt" : @"px";
        NSString *leftInfo = [NSString stringWithFormat:@"%@  ·  %.0f × %.0f %@%@%@%@",
            [doc fileName],
            dsize.width, dsize.height, unit,
            (st && st->rotationDegrees) ? [NSString stringWithFormat:@"  ·  %ld°", (long)st->rotationDegrees] : @"",
            (st && st->hasCrop) ? @"  ·  Cropped" : @"",
            [doc isDirty] ? @"  ·  Modified" : @""];
        if (w >= 560) LMLabel(leftInfo,14,fy+12,w*.5-116,12,NO,kMuted);

        NSString *pageInfo = [NSString stringWithFormat:@"Page %lu of %lu",
            (unsigned long)(cur + 1), (unsigned long)[doc pageCount]];
        NSDictionary *pAttr = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(11.5, YES), NSFontAttributeName, LMRawColor(kInk), NSForegroundColorAttributeName, nil];
        NSSize ps = [pageInfo sizeWithAttributes:pAttr];
        if ([doc pageCount] > 1) [pageInfo drawAtPoint:NSMakePoint(floor((w - ps.width) * 0.5), fy + 12) withAttributes:pAttr];

        NSArray *matches = [controller searchMatches];
        NSString *rightInfo;
        if ([matches count] > 0) {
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
        if (w >= 560 || [doc pageCount] == 1) [rightInfo drawAtPoint:NSMakePoint(w - rs.width - 14, fy + 12) withAttributes:rAttr];
    } else {
        LMLabel(@"Ready — Drop a PDF or image file anywhere in this window", 14, fy + 8, w - 28, 11.5, NO, kMuted);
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
    }
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)setShowOutline:(BOOL)outline {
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
    paint(dirty, kSidebarBg, 0);
    LPDocument *doc = [controller document];
    if (!doc) return;

    CGFloat w = NSWidth([self bounds]);
    NSUInteger activePage = [controller currentPage];
    if ([[self window] firstResponder]==self && focusRow<[rowIDs count])
        drawRoundedStroke(NSInsetRect([self rowFrame:focusRow],1,1),LMRadiusControl,kAccent,LMStrokeFocus);

    if (showOutline) {
        NSArray *items = [doc outlineItems];
        if ([items count] == 0) {
            LMLabel(@"No outline in document.", 16, 22, w - 32, 12, NO, kMuted);
            return;
        }
        for (NSUInteger i = 0; i < [items count]; i++) {
            LPOutlineItem *item = [items objectAtIndex:i];
            CGFloat ry = 8 + i * kOutlineRowH;
            NSRect rowRect = NSMakeRect(8, ry, w - 16, kOutlineRowH - 2);
            if (!NSIntersectsRect(rowRect, dirty)) continue;
            BOOL active = (item->pageIndex == activePage);
            if (active) paint(rowRect, kAccentSoft, 6);
            CGFloat indent = MIN(48.0, item->depth * 12.0);
            LMLabel(item->title, 16 + indent, ry + 6, w - 58 - indent, 12, active, active ? kAccent : kInk);
            NSString *pnum = [NSString stringWithFormat:@"%lu", (unsigned long)(item->pageIndex + 1)];
            LMLabel(pnum, w - 34, ry + 6, 22, 11, NO, kMuted);
        }
        return;
    }

    NSUInteger count = [doc pageCount];
    for (NSUInteger i = 0; i < count; i++) {
        CGFloat cy = 10 + i * kThumbCellH;
        NSRect cellRect = NSMakeRect(10, cy, w - 20, kThumbCellH - 10);
        if (!NSIntersectsRect(cellRect, dirty)) continue;

        BOOL active = (i == activePage);
        if (active) {
            paint(cellRect, kAccentSoft, 9);
            drawRoundedStroke(cellRect, 9, kAccent, 2.0);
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
            // Subtle shadow & crisp paper border
            paint(NSMakeRect(imgRect.origin.x + 1, imgRect.origin.y + 2, dw, dh), 0xcbd5e1, 2);
            paint(imgRect, kWhite, 0);
            [thumb drawInRect:imgRect fromRect:NSZeroRect operation:NSCompositeSourceOver
                     fraction:1.0 respectFlipped:YES hints:nil];
            drawRoundedStroke(imgRect, 1, 0xcbd5e1, 1.0);
        }

        NSString *badge = [NSString stringWithFormat:@"%lu", (unsigned long)(i + 1)];
        NSDictionary *bAttr = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(11, active), NSFontAttributeName,
            LMRawColor(active ? kAccent : kMuted), NSForegroundColorAttributeName, nil];
        NSSize bs = [badge sizeWithAttributes:bAttr];
        [badge drawAtPoint:NSMakePoint(floor(NSMidX(cellRect) - bs.width * 0.5), NSMaxY(cellRect) - 21)
            withAttributes:bAttr];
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
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (![self lumenAccessibilityFocusAtIndex:i]) return NO;
    [controller scrollToPage:[self pageAtRow:i]];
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
    if (p.y >= 8) [self lumenAccessibilityActivateAtIndex:(p.y-8)/(showOutline?kOutlineRowH:kThumbCellH)];
}
- (void)keyDown:(NSEvent *)event {
    unichar c = [[event charactersIgnoringModifiers] characterAtIndex:0];
    if (c == NSUpArrowFunctionKey && focusRow) [self lumenAccessibilityActivateAtIndex:focusRow-1];
    else if (c == NSDownArrowFunctionKey) [self lumenAccessibilityActivateAtIndex:focusRow+1];
    else if (c == NSHomeFunctionKey) [self lumenAccessibilityActivateAtIndex:0];
    else if (c == NSEndFunctionKey) [self lumenAccessibilityActivateAtIndex:[rowIDs count]-1];
    else if (c == '\r') { [self lumenAccessibilityActivateAtIndex:focusRow]; [[self window] makeFirstResponder:[controller canvasView]]; }
    else [super keyDown:event];
}
@end

// --- LPDocumentCanvasView ---

static const CGFloat kCanvasPad = LMLayoutCompactInset;
static const CGFloat kPageGap   = LMLayoutPageInset;

@implementation LPDocumentCanvasView

- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl {
    self = [super initWithFrame:frame];
    if (self) {
        controller = ctrl;
        pageRects = [[NSMutableArray alloc] init];
        dragFreehandSrc = [[NSMutableArray alloc] init];
    }
    return self;
}

- (void)dealloc {
    [pageRects release];
    [dragFreehandSrc release];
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
        }
        drawRoundedStroke(pr, 0, 0xcbd5e1, 1.0);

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
            if (isCur) {
                [[NSColor colorWithCalibratedRed:0.15 green:0.39 blue:0.92 alpha:0.30] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:mr xRadius:2 yRadius:2] fill];
                drawRoundedStroke(mr, 2, kAccent, 1.8);
            } else {
                [[NSColor colorWithCalibratedRed:0.98 green:0.78 blue:0.12 alpha:0.38] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:mr xRadius:2 yRadius:2] fill];
            }
        }

        // Selected annotation bounding highlight
        if (selectedAnnotUID > 0 && selectedAnnotPage == i) {
            for (LPAnnotation *a in [doc annotationsForPage:i]) {
                if (a->uid == selectedAnnotUID) {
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
                } else if (tool == LPToolFreehand && [dragFreehandSrc count] >= 2) {
                    NSBezierPath *fp = [NSBezierPath bezierPath];
                    [fp setLineWidth:sw];
                    [fp setLineCapStyle:NSRoundLineCapStyle];
                    [fp setLineJoinStyle:NSRoundLineJoinStyle];
                    for (NSUInteger k = 0; k < [dragFreehandSrc count]; k++) {
                        NSPoint sp = [[dragFreehandSrc objectAtIndex:k] pointValue];
                        NSPoint dp = [doc displayPointFromSourcePoint:sp onPage:i];
                        NSPoint cp = NSMakePoint(pr.origin.x + dp.x * scale, pr.origin.y + dp.y * scale);
                        if (k == 0) [fp moveToPoint:cp];
                        else [fp lineToPoint:cp];
                    }
                    [col setStroke];
                    [fp stroke];
                }
            }
        }
    }
}

- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    LPDocument *doc = [controller document];
    if (!doc) return;

    NSPoint cp = [self convertPoint:[event locationInWindow] fromView:nil];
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
        panStart = [event locationInWindow];
        panOrigin = [self visibleRect].origin;
        NSPoint srcPt = [doc sourcePointFromDisplayPoint:dispPt onPage:page];
        selectedAnnotUID = 0;
        NSArray *annots = [doc annotationsForPage:page];
        for (NSInteger i = (NSInteger)[annots count] - 1; i >= 0; i--) {
            LPAnnotation *a = [annots objectAtIndex:(NSUInteger)i];
            if (a->fromSourcePDF) continue;
            if (NSPointInRect(srcPt, NSInsetRect([a boundingRect], -6, -6))) {
                selectedAnnotUID = a->uid;
                selectedAnnotPage = page;
                break;
            }
        }
        [self setNeedsDisplay:YES];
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
    [dragFreehandSrc removeAllObjects];
    if (tool == LPToolFreehand) {
        NSPoint srcPt = [doc sourcePointFromDisplayPoint:dispPt onPage:page];
        [dragFreehandSrc addObject:[NSValue valueWithPoint:srcPt]];
    }
    if (tool == LPToolCrop) {
        hasPendingCrop = NO;
    }
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event {
    if (panning) {
        NSPoint now = [event locationInWindow];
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

    if ([controller activeTool] == LPToolFreehand) {
        NSPoint srcPt = [doc sourcePointFromDisplayPoint:dragCurrentDisplay onPage:dragPage];
        [dragFreehandSrc addObject:[NSValue valueWithPoint:srcPt]];
    }
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event {
    panning = NO;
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

    if (tool == LPToolFreehand) {
        if ([dragFreehandSrc count] >= 2) {
            LPAnnotation *a = [LPAnnotation annotationWithTool:LPToolFreehand page:dragPage];
            a->colorHex = [controller activeColorHex];
            a->strokeWidth = [controller activeStrokeWidth];
            [a->points setArray:dragFreehandSrc];
            LPAnnotation *added = [doc addAnnotation:a];
            if (added) { selectedAnnotUID = added->uid; selectedAnnotPage = dragPage; }
            [controller refreshDocumentViews];
        }
        [dragFreehandSrc removeAllObjects];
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

- (void)scrollWheel:(NSEvent *)event {
    if (([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) != 0) {
        NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
        NSPoint o = [self visibleRect].origin;
        [controller zoomSteps:LMZoomSteps(event) at:NSMakePoint(p.x-o.x,p.y-o.y)];
        return;
    }
    [super scrollWheel:event];
}

- (void)keyDown:(NSEvent *)event {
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

@implementation LPInspectorView

- (id)initWithFrame:(NSRect)frame controller:(LPWindowController *)ctrl {
    self = [super initWithFrame:frame];
    if (self) {
        controller = ctrl;
        activeTab = 0;

        tabInfoBtn = makePillBtn(self, @"Info", NSMakeRect(12, 6, 114, 32),
                                 LPBtnSecondary, LPGlyphNone, self, @selector(selectInfoTab:));
        tabSecondBtn = makePillBtn(self, @"Markup", NSMakeRect(134, 6, 116, 32),
                                   LPBtnSecondary, LPGlyphNone, self, @selector(selectSecondTab:));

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
    }
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)setActiveTab:(NSInteger)tab {
    activeTab = tab;
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (NSInteger)activeTab { return activeTab; }

- (void)selectInfoTab:(id)sender { [self setActiveTab:0]; }
- (void)selectSecondTab:(id)sender { [self setActiveTab:1]; }

- (void)syncControlsFromDocument {
    LPDocument *doc = [controller document];
    BOOL isImg = (doc && [doc kind] == LPDocumentKindImage);
    [tabSecondBtn setTitle:isImg ? @"Adjust" : @"Markup"];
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

    [tabInfoBtn setActiveState:(activeTab == 0)];
    [tabSecondBtn setActiveState:(activeTab == 1)];

    [brightnessSlider setHidden:!showAdj];
    [contrastSlider setHidden:!showAdj];
    [saturationSlider setHidden:!showAdj];
    [grayscaleBtn setHidden:!showAdj];
    [invertBtn setHidden:!showAdj];
    [flipHBtn setHidden:!showAdj];
    [flipVBtn setHidden:!showAdj];
    [resetAdjBtn setHidden:!showAdj];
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
        CGFloat y = [self drawSectionHeader:@"Page Annotations" atY:56];
        NSArray *annots = [doc annotationsForPage:[controller currentPage]];
        if ([annots count] == 0) {
            LMLabel(@"No annotations on this page.", 16, y, NSWidth([self bounds]) - 32, 12, NO, kMuted);
            LMLabel(@"Enable Markup to add highlights, shapes, arrows, text or notes.", 16, y + 22, NSWidth([self bounds]) - 32, 11, NO, kMuted);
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
        NSDateFormatter *df = [[[NSDateFormatter alloc] init] autorelease];
        [df setDateFormat:@"yyyy-MM-dd HH:mm"];
        y = [self drawKV:@"Modified" value:[df stringFromDate:[doc fileModifiedDate]] atY:y];
    }
    y = [self drawKV:@"Folder" value:[[doc filePath] stringByDeletingLastPathComponent] atY:y];

    y += 8.0;
    y = [self drawSectionHeader:@"Geometry" atY:y];
    NSUInteger cur = [controller currentPage];
    NSSize dsize = [doc displaySizeForPage:cur];
    LPPageState *st = [doc stateForPage:cur];
    if (isImg) {
        NSString *cs = [doc imageColorSpace];
        if ([cs isEqualToString:NSCalibratedRGBColorSpace]) cs = @"RGB";
        else if ([cs isEqualToString:NSDeviceRGBColorSpace]) cs = @"Device RGB";
        else if ([cs isEqualToString:NSCalibratedWhiteColorSpace] || [cs isEqualToString:NSDeviceWhiteColorSpace]) cs = @"Grayscale";
        else if ([cs isEqualToString:NSDeviceCMYKColorSpace]) cs = @"CMYK";
        y = [self drawKV:@"Dimensions" value:[NSString stringWithFormat:@"%.0f × %.0f px", dsize.width, dsize.height] atY:y];
        y = [self drawKV:@"Resolution" value:[NSString stringWithFormat:@"%.0f DPI", [doc imageDPI]] atY:y];
        y = [self drawKV:@"Color" value:[NSString stringWithFormat:@"%@ (%ld-bit)",
            cs, (long)[doc imageBitsPerSample]] atY:y];
        y = [self drawKV:@"Alpha" value:[doc imageHasAlpha] ? @"Yes" : @"No" atY:y];
    } else {
        y = [self drawKV:@"Pages" value:[NSString stringWithFormat:@"%lu (viewing %lu)",
            (unsigned long)[doc pageCount], (unsigned long)(cur + 1)] atY:y];
        y = [self drawKV:@"Page Size" value:[NSString stringWithFormat:@"%.0f × %.0f pt (%.1f×%.1f in)",
            dsize.width, dsize.height, dsize.width / 72.0, dsize.height / 72.0] atY:y];
    }
    y = [self drawKV:@"Rotation" value:[NSString stringWithFormat:@"%ld°", (long)(st ? st->rotationDegrees : 0)] atY:y];
    y = [self drawKV:@"Crop" value:(st && st->hasCrop) ? @"Active" : @"None" atY:y];
    y = [self drawKV:@"Annotations" value:[NSString stringWithFormat:@"%lu total", (unsigned long)[doc totalAnnotationCount]] atY:y];

    if (!isImg) {
        y += 8.0;
        y = [self drawSectionHeader:@"PDF Metadata" atY:y];
        y = [self drawKV:@"Title" value:[doc metaTitle] atY:y];
        y = [self drawKV:@"Author" value:[doc metaAuthor] atY:y];
        y = [self drawKV:@"Subject" value:[doc metaSubject] atY:y];
        y = [self drawKV:@"Creator" value:[doc metaCreator] atY:y];
        y = [self drawKV:@"Producer" value:[doc metaProducer] atY:y];
        y = [self drawKV:@"Version" value:[doc metaPDFVersion] atY:y];
        y = [self drawKV:@"Created" value:[doc metaCreationDate] atY:y];
        y = [self drawKV:@"Encrypted" value:[doc isEncrypted] ? @"Yes" : @"No" atY:y];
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

@interface LPWindowController (Appearance)
- (void)applyAppearance;
@end

@interface LPPreviewTab : NSObject {
@public
    LPDocument *doc;
    NSUInteger page;
    NSPoint origin;
    CGFloat zoom, floor;
    BOOL fit, widthOnly, continuous, outline, loaded;
    LMCheckpoint *writer;
    int lock;
    LMBarButton *button, *closeButton;
}
@end
@implementation LPPreviewTab
- (instancetype)init {
    if ((self=[super init])) {
        lock = -1;
        fit = continuous = YES;
        zoom = 1;
    }
    return self;
}
- (void)dealloc {
    [doc release];
    [writer release];
    if (lock>=0) close(lock);
    [super dealloc];
}
@end

@interface LPTabScrollView : LMScrollView
@end
@implementation LPTabScrollView
- (NSView *)hitTest:(NSPoint)point {
    return LMHeaderStripHit(self,[super hitTest:point]);
}
@end

@interface LPWindow : LMDocumentWindow
@end
@implementation LPWindow
- (NSMenu *)lumenDocumentMenu {
    if (![[self representedFilename] isAbsolutePath] || [LMReview activeIn:self]) return nil;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Document"] autorelease];
    [[menu addItemWithTitle:@"Save a Copy…" action:@selector(saveCopyAction:) keyEquivalent:@""] setTarget:[self delegate]];
    [[menu addItemWithTitle:@"Export…" action:@selector(exportDocumentPanel:) keyEquivalent:@""] setTarget:[self delegate]];
    [[menu addItemWithTitle:@"File Information" action:@selector(toggleInspector:) keyEquivalent:@""] setTarget:[self delegate]];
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

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self detachDraft];
    [tabs release];
    [additionalFiles release];
    [pendingOpen release];
    [lumenTheme release];
    [window release];
    [document release];
    [toolButtons release];
    [swatchButtons release];
    [searchQuery release];
    [searchMatches release];
    [bannerText release];
    [startupDocumentPath release];
    [startupSearchQuery release];
    [super dealloc];
}

- (void)parseLaunchArguments {
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *arg = [args objectAtIndex:i];
        // Skip standard GNUstep flag-value pairs
        if ([arg hasPrefix:@"-GS"] || [arg hasPrefix:@"-NS"] || [arg isEqualToString:@"-Display"]) {
            if (i + 1 < [args count]) i++;
            continue;
        }
        if ([arg isEqualToString:@"-Document"] && i + 1 < [args count]) {
            [startupDocumentPath release];
            startupDocumentPath = [[args objectAtIndex:++i] copy];
            continue;
        }
        if ([arg isEqualToString:@"-Inspector"] && i + 1 < [args count]) {
            startupOpenInspector = [[[args objectAtIndex:++i] uppercaseString] isEqualToString:@"YES"];
            continue;
        }
        if ([arg isEqualToString:@"-Markup"] && i + 1 < [args count]) {
            startupOpenMarkup = [[[args objectAtIndex:++i] uppercaseString] isEqualToString:@"YES"];
            continue;
        }
        if ([arg isEqualToString:@"-Search"] && i + 1 < [args count]) {
            [startupSearchQuery release];
            startupSearchQuery = [[args objectAtIndex:++i] copy];
            continue;
        }
        if (![arg hasPrefix:@"-"]) {
            if (![startupDocumentPath length]) startupDocumentPath = [arg copy];
            else [additionalFiles addObject:arg];
        }
    }
}

- (void)loadLumenTheme {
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
    [self addMenuItem:fileMenu title:@"Close Tab" action:@selector(closeTab:) key:@"w" target:self];
    [self addMenuItem:fileMenu title:@"Close Window" action:@selector(performClose:) key:@"W" target:window];

    // Edit menu
    NSMenu *editMenu = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [[mainMenu addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""] setSubmenu:editMenu];
    [self addMenuItem:editMenu title:@"Undo" action:@selector(undoAction:) key:@"z" target:self];
    [self addMenuItem:editMenu title:@"Redo" action:@selector(redoAction:) key:@"Z" target:self];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:editMenu title:@"Copy" action:@selector(copyPageTextAction:) key:@"c" target:self];
    [self addMenuItem:editMenu title:@"Delete Selected Annotation" action:@selector(deleteSelectedAnnotationAction:) key:@"" target:self];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:editMenu title:@"Find…" action:@selector(focusSearch:) key:@"f" target:self];
    [self addMenuItem:editMenu title:@"Find Next" action:@selector(findNextMatch:) key:@"g" target:self];
    [self addMenuItem:editMenu title:@"Find Previous" action:@selector(findPrevMatch:) key:@"G" target:self];

    // View menu
    NSMenu *viewMenu = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    [[mainMenu addItemWithTitle:@"View" action:NULL keyEquivalent:@""] setSubmenu:viewMenu];
    [self addMenuItem:viewMenu title:@"Toggle Sidebar" action:@selector(toggleSidebar:) key:@"1" target:self];
    [self addMenuItem:viewMenu title:@"Toggle Inspector" action:@selector(toggleInspector:) key:@"i" target:self];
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
    [self addMenuItem:toolsMenu title:@"Change Stroke Width" action:@selector(cycleStrokeWidth:) key:@"" target:self];
    NSInteger index = 0;
    for (NSString *color in [@"Red Amber Green Blue Purple Slate" componentsSeparatedByString:@" "]) {
        NSMenuItem *item = [self addMenuItem:toolsMenu title:[@"Use " stringByAppendingString:color]
            action:@selector(selectMarkupSwatch:) key:@"" target:self];
        [item setTag:index++];
    }
    [self addMenuItem:toolsMenu title:@"Clear Page Annotations" action:@selector(clearPageAnnotationsAction:) key:@"" target:self];

    // Go menu
    NSMenu *goMenu = [[[NSMenu alloc] initWithTitle:@"Go"] autorelease];
    [[mainMenu addItemWithTitle:@"Go" action:NULL keyEquivalent:@""] setSubmenu:goMenu];
    [self addMenuItem:goMenu title:@"Previous Page" action:@selector(previousPage:) key:@"[" target:self];
    [self addMenuItem:goMenu title:@"Next Page" action:@selector(nextPage:) key:@"]" target:self];
    [self addMenuItem:goMenu title:@"First Page" action:@selector(firstPage:) key:@"" target:self];
    [self addMenuItem:goMenu title:@"Last Page" action:@selector(lastPage:) key:@"" target:self];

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
    draftLock = -1;
    pendingOpen = [NSMutableArray new];
    tabs = [NSMutableArray new];
    additionalFiles = [NSMutableArray new];
    [self parseLaunchArguments];
    [self loadLumenTheme];


    zoomScale = 1.0;
    fitToWidth = YES;
    continuousScroll = YES;
    sideRequested = YES;
    inspectorVisible = startupOpenInspector;
    markupBarVisible = startupOpenMarkup;
    activeTool = LPToolSelect;
    activeColorHex = 0xef4444;
    activeStrokeWidth = 2.4;
    searchQuery = [@"" copy];
    searchMatches = [[NSArray alloc] init];
    currentMatchIndex = -1;
    toolButtons = [[NSMutableArray alloc] init];
    swatchButtons = [[NSMutableArray alloc] init];

    NSRect frame = NSMakeRect(0, 0, 1280, 820);
    window = [[LPWindow alloc] initWithContentRect:frame
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
          backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setDelegate:self];
    [self installMainMenu];
    [window setMinSize:NSMakeSize(LMLayoutCompactMin, 380)];
    [window setTitle:@"Lumen Preview"];

    surface = [[[LPSurfaceView alloc] initWithFrame:frame controller:self] autorelease];
    [window setContentView:surface];
    tabStrip = [[[LPTabScrollView alloc] initWithFrame:NSMakeRect(0,0,320,40)] autorelease];
    [tabStrip setBorderType:NSNoBorder];
    [tabStrip setDrawsBackground:NO];
    [tabStrip setDocumentView:[[[LMPage alloc] initWithFrame:[tabStrip bounds]] autorelease]];
    [surface addSubview:tabStrip];

    // --- Header toolbar controls (positioned cleanly in layoutMainWindow) ---
    sidebarBtn   = makePillBtn(surface, @"", NSMakeRect(0, 14, 32, 30), LPBtnSecondary, LPGlyphSidebar, self, @selector(toggleSidebar:));
    zoomOutBtn   = makePillBtn(surface, @"", NSMakeRect(0, 14, 28, 30), LPBtnSecondary, LPGlyphZoomOut, self, @selector(zoomOut:));
    zoomLabelBtn = makePillBtn(surface, @"100%", NSMakeRect(0, 14, 52, 30), LPBtnSecondary, LPGlyphNone, self, @selector(zoomActualSize:));
    zoomInBtn    = makePillBtn(surface, @"", NSMakeRect(0, 14, 28, 30), LPBtnSecondary, LPGlyphZoomIn, self, @selector(zoomIn:));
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
    exportBtn     = makePillBtn(surface, @"Export", NSMakeRect(0, 14, 76, 30), LPBtnPrimary, LPGlyphExport, self, @selector(exportDocumentPanel:));
    openBtn       = makePillBtn(surface, @"Open", NSMakeRect(0, 14, 68, 30), LPBtnSecondary, LPGlyphOpen, self, @selector(openDocumentPanel:));

    // --- Markup sub-bar controls ---
    struct { LPAnnotationTool tool; LPGlyph glyph; NSString *label; CGFloat width; } tdefs[] = {
        { LPToolSelect,    LPGlyphSelect,    @"Select",    72 },
        { LPToolHighlight, LPGlyphHighlight, @"Highlight", 96 },
        { LPToolRectangle, LPGlyphRect,      @"Rect",      64 },
        { LPToolEllipse,   LPGlyphEllipse,   @"Oval",      64 },
        { LPToolArrow,     LPGlyphArrow,     @"Arrow",     74 },
        { LPToolText,      LPGlyphText,      @"Text",      62 },
        { LPToolNote,      LPGlyphNote,      @"Note",      64 },
        { LPToolFreehand,  LPGlyphPen,       @"Pen",       60 }
    };
    toolMark = [[[LMBarMark alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:toolMark];
    for (NSUInteger i = 0; i < sizeof(tdefs)/sizeof(tdefs[0]); i++) {
        LPPillButton *tb = makePillBtn(surface, tdefs[i].label, NSMakeRect(0, 0, tdefs[i].width, 28),
                                       LPBtnSecondary, tdefs[i].glyph, self, @selector(selectMarkupTool:));
        [tb setTag:(NSInteger)tdefs[i].tool];
        [toolButtons addObject:tb];
    }
    for (NSUInteger i = 0; i < kMarkupSwatchCount; i++) {
        LPPillButton *sb = makePillBtn(surface, @"", NSMakeRect(0, 0, 24, 24),
                                       LPBtnGhost, LPGlyphNone, self, @selector(selectMarkupSwatch:));
        [sb setToolTip:[[@"Red Amber Green Blue Purple Slate" componentsSeparatedByString:@" "] objectAtIndex:i]];
        [sb setTag:(NSInteger)i];
        [sb setSwatchHex:kMarkupSwatches[i]];
        [swatchButtons addObject:sb];
    }
    strokeBtn      = makePillBtn(surface, @"Med", NSMakeRect(0, 0, 48, 28), LPBtnSecondary, LPGlyphNone, self, @selector(cycleStrokeWidth:));
    undoBtn        = makePillBtn(surface, @"Undo", NSMakeRect(0, 0, 66, 28), LPBtnSecondary, LPGlyphUndo, self, @selector(undoAction:));
    clearMarkupBtn = makePillBtn(surface, @"Clear", NSMakeRect(0, 0, 66, 28), LPBtnDanger, LPGlyphTrash, self, @selector(clearPageAnnotationsAction:));

    // --- Crop sub-bar controls ---
    applyCropBtn  = makePillBtn(surface, @"Apply Crop", NSMakeRect(0, 0, 96, 26), LPBtnPrimary, LPGlyphNone, self, @selector(applyCropAction:));
    resetCropBtn  = makePillBtn(surface, @"Reset Crop", NSMakeRect(0, 0, 90, 26), LPBtnSecondary, LPGlyphNone, self, @selector(resetCropAction:));
    cancelCropBtn = makePillBtn(surface, @"Cancel", NSMakeRect(0, 0, 68, 26), LPBtnSecondary, LPGlyphNone, self, @selector(cancelCropAction:));

    // --- Status banner dismiss ---
    bannerDismissBtn = makePillBtn(surface, @"Dismiss", NSMakeRect(0, 0, 70, 24), LPBtnSecondary, LPGlyphNone, self, @selector(dismissBanner:));

    // --- Welcome open button ---
    welcomeOpenBtn = makePillBtn(surface, @"Open Document…", NSMakeRect(0, 0, 154, 34), LPBtnPrimary, LPGlyphOpen, self, @selector(openDocumentPanel:));

    // --- Footer page navigation buttons ---
    prevPageBtn = makePillBtn(surface, @"", NSMakeRect(0, 0, 24, 22), LPBtnGhost, LPGlyphPrev, self, @selector(previousPage:));
    nextPageBtn = makePillBtn(surface, @"", NSMakeRect(0, 0, 24, 22), LPBtnGhost, LPGlyphNext, self, @selector(nextPage:));

    // --- Sidebar pane ---
    sideThumbsBtn  = makePillBtn(surface, @"Pages", NSMakeRect(10, 6, 88, 26), LPBtnSecondary, LPGlyphNone, self, @selector(showSidebarThumbs:));
    sideOutlineBtn = makePillBtn(surface, @"Outline", NSMakeRect(104, 6, 90, 26), LPBtnSecondary, LPGlyphNone, self, @selector(showSidebarOutline:));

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
    [surface addSubview:sideThumbsBtn];
    [surface addSubview:sideOutlineBtn];

    [[canvasScroll contentView] setPostsBoundsChangedNotifications:YES];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(canvasScrolled:)
                                                 name:NSViewBoundsDidChangeNotification
                                               object:[canvasScroll contentView]];

    [self applyAppearance];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(checkpointFinished:) name:LMCheckpointDidFinish object:nil];
    [center addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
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
    [progress setActive:NO];
    [surface addSubview:progress];
    [sidebarBtn setToolTip:@"Pages and outline"];
    [zoomInBtn setToolTip:@"Zoom in"];
    [zoomOutBtn setToolTip:@"Zoom out"];
    [zoomLabelBtn setToolTip:@"Actual size"];
    [rotLeftBtn setToolTip:@"Rotate left"];
    [rotRightBtn setToolTip:@"Rotate right"];
    [inspectorBtn setToolTip:@"Inspector"];
    [searchPrevBtn setToolTip:@"Previous match"];
    [searchNextBtn setToolTip:@"Next match"];
    [prevPageBtn setToolTip:@"Previous page"];
    [nextPageBtn setToolTip:@"Next page"];
    [searchField setToolTip:@"Find in PDF"];
    [strokeBtn setToolTip:@"Change stroke width"];

    // Attach unified LumenHeader below toolbar controls when inside Lumen Desktop
    if (LMHeaderClass()) {
        [LMHeaderClass() attachTo:surface title:@"Preview"];
    }

    [self layoutMainWindow];
    [self updateToolbarStates];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];

    if ([startupDocumentPath length]) {
        [self openDocumentAtPath:startupDocumentPath];
        if ([startupSearchQuery length] && document && [document kind] == LPDocumentKindPDF) {
            [searchField setStringValue:startupSearchQuery];
            [self searchSubmitted:searchField];
        }
    }

    for (NSString *path in additionalFiles) [self openDocumentAtPath:path];
    fprintf(stderr, "Preview ready: %s\n", document ? [[document fileName] UTF8String] : "(empty)");
    fflush(stderr);
}

- (void)applyAppearance {
    [sidebarScroll setBackgroundColor:LMRawColor(kSidebarBg)];
    [[sidebarScroll contentView] setBackgroundColor:LMRawColor(kSidebarBg)];
    [canvasScroll setBackgroundColor:LMRawColor(kCanvasBg)];
    [[canvasScroll contentView] setBackgroundColor:LMRawColor(kCanvasBg)];
    [searchField setTextColor:LMRawColor(kInk)];
}

- (void)appearanceChanged:(NSNotification *)note {
    [self applyAppearance];
    [self updateToolbarStates];
    [[window contentView] setNeedsDisplay:YES];
    for (NSView *view in [NSArray arrayWithObjects:sidebarScroll, [sidebarScroll contentView], thumbnailView,
                          canvasScroll, [canvasScroll contentView], canvasView, inspectorView, nil])
        [view setNeedsDisplay:YES];
    for (NSView *view in [surface subviews]) [view setNeedsDisplay:YES];
}

- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    return [self openDocumentAtPath:filename];
}

// --- Accessors ---

- (LPDocument *)document { return document; }
- (NSUInteger)currentPage { return currentPage; }
- (CGFloat)zoomScale { return zoomScale; }
- (BOOL)continuousScroll { return continuousScroll; }
- (BOOL)sidebarVisible { return sidebarVisible; }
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
- (LPDocumentCanvasView *)canvasView { return canvasView; }

// --- Document Opening ---

- (BOOL)openDocumentAtPath:(NSString *)path {
    if (![path length]) return NO;
    if ([LMReview activeIn:window]) return NO;
    if (operation) {
        if (![pendingOpen containsObject:path]) [pendingOpen addObject:path];
        return YES;
    }
    NSString *identity = [path stringByResolvingSymlinksInPath];
    for (LPPreviewTab *tab in tabs)
        if ([[[tab->doc filePath] stringByResolvingSymlinksInPath] isEqual:identity]) {
            [self activateTab:tab];
            return YES;
        }
    NSError *err = nil;
    LPDocument *doc = [[[LPDocument alloc] initWithFilePath:path password:nil error:&err] autorelease];
    if (!doc && err && [err code] == 201) {
        // Password-protected PDF: prompt user
        NSString *pw = [self promptForAnnotationTextTitle:@"Password-Protected PDF" defaultText:@""];
        if ([pw length]) {
            err = nil;
            doc = [[[LPDocument alloc] initWithFilePath:path password:pw error:&err] autorelease];
        }
    }
    if (!doc) {
        [self setStatusBanner:[NSString stringWithFormat:@"Could not open %@: %@",
            [path lastPathComponent], err ? [err localizedDescription] : @"Unsupported format"]
                      isError:YES];
        return NO;
    }

    LPPreviewTab *tab = [[[LPPreviewTab alloc] init] autorelease];
    tab->doc = [doc retain];
    tab->button = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    tab->closeButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [tab->button setTarget:self];
    [tab->button setAction:@selector(chooseTab:)];
    [tab->closeButton setTarget:self];
    [tab->closeButton setAction:@selector(closeTab:)];
    [[tabStrip documentView] addSubview:tab->button];
    [[tabStrip documentView] addSubview:tab->closeButton];
    [tabs addObject:tab];
    [self activateTab:tab];

    fprintf(stderr, "Opened document: %s (%lu pages, %s)\n",
            [[document fileName] UTF8String],
            (unsigned long)[document pageCount],
            [[document formatLabel] UTF8String]);
    fflush(stderr);
    return YES;
}

- (void)computeFitZoomForCurrentViewport:(BOOL)widthOnly {
    if (!document) { zoomScale = 1.0; return; }
    NSSize space = [canvasScroll contentSize];
    space.width -= kCanvasPad*2;
    space.height -= kCanvasPad*2;
    CGFloat fit = LMCanvasFit(space,[document displaySizeForPage:currentPage],widthOnly);
    if (fit > 0) {
        fitting = YES;
        fitToWidth = widthOnly;
        zoomScale = fit;
        zoomFloor = MIN(.25, fit);
    }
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

- (void)layoutMainWindow {
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    BOOL hasDoc = (document != nil);
    BOOL isPDF = (document && [document kind] == LPDocumentKindPDF);

    if (layingOut) return;
    layingOut = YES;
    NSRect previous = [[canvasScroll contentView] bounds];
    NSRect page = [canvasView rectForPage:currentPage];
    CGFloat x = LMSpace2, y = LMSizeHeader + LMSpace2;
    BOOL wide = w >= 1010, medium = w >= 690;
    BOOL showSearch = isPDF && (wide || finding);
    BOOL inlineFind = showSearch && !wide;
    if (w >= kSidebarW+LMLayoutDetailMin) sidebarOverlay = NO;
    sidebarVisible = isPDF && sideRequested && (sidebarOverlay || w >= kSidebarW + LMLayoutDetailMin);
    if (inspectorVisible && w < kSidebarW+kInspectorW+LMLayoutDetailMin) sidebarVisible = NO;

    // Compact widths keep common commands and expose every group under More.
    NSArray *buttons = [NSArray arrayWithObjects:openBtn,sidebarBtn,zoomOutBtn,zoomLabelBtn,zoomInBtn,
        fitBtn,rotLeftBtn,rotRightBtn,cropBtn,markupBtn,copyImageBtn,inspectorBtn,exportBtn,moreBtn,nil];
    CGFloat widths[] = {wide?82:32,isPDF && medium?32:0,32,medium?56:0,32,medium?64:32,
        medium?32:0,medium?32:0,medium?76:0,medium?92:0,!isPDF && w>=810?108:0,32,wide?94:32,medium?0:54};
    for (NSUInteger i=0;i<[buttons count];i++) {
        NSButton *button = [buttons objectAtIndex:i];
        BOOL show = widths[i] && (hasDoc || button==openBtn);
        [button setHidden:!show];
        if (!show) continue;
        if (button==inspectorBtn) x=w-(wide?142:medium?80:142);
        [button setFrame:NSMakeRect(x,y,widths[i],LMSizeTarget)];
        x += widths[i]+LMSpace2;
    }
    [searchField setHidden:!showSearch];
    [searchPrevBtn setHidden:!showSearch];
    [searchNextBtn setHidden:!showSearch];
    [self layoutTabs];
    y = kHeaderH + tabRowHeight;
    if (showSearch) {
        CGFloat right = inlineFind ? w-8 : w-150;
        CGFloat top = inlineFind ? y+8 : LMSizeHeader+8;
        CGFloat sw = inlineFind ? w-96 : MIN(248,w-830);
        [searchField setFrame:NSMakeRect(right-80-sw,top,sw,32)];
        [searchPrevBtn setFrame:NSMakeRect(right-72,top,32,32)];
        [searchNextBtn setFrame:NSMakeRect(right-32,top,32,32)];
        if (inlineFind) y+=LMSizeHeader;
    }
    BOOL showMarkup = [self markupBarVisible];
    x = LMSpace2;
    for (LPPillButton *tb in toolButtons) {
        [tb setHidden:!showMarkup];
        if (!showMarkup) continue;
        CGFloat bw = w >= 1160 ? ceil([[tb title] sizeWithAttributes:
            [NSDictionary dictionaryWithObject:LMFont(12,YES) forKey:NSFontAttributeName]].width)+44 : 32;
        [tb setFrame:NSMakeRect(x,y+8,bw,32)];
        x+=bw+(w<340?4:8);
    }
    for (LPPillButton *sb in swatchButtons) {
        [sb setHidden:!showMarkup || w<570];
        if (showMarkup) [sb setFrame:NSMakeRect(x,y+8,32,32)];
        x+=40;
    }
    [strokeBtn setHidden:!showMarkup || w<810];
    [undoBtn setHidden:!showMarkup || w<810];
    [clearMarkupBtn setHidden:!showMarkup || w<810];
    if (showMarkup) {
        [clearMarkupBtn setFrame:NSMakeRect(w-88,y+8,80,32)];
        [undoBtn setFrame:NSMakeRect(w-176,y+8,80,32)];
        [strokeBtn setFrame:NSMakeRect(w-240,y+8,56,32)];
        y+=kMarkupBarH;
    }

    // Crop sub-bar
    BOOL showCrop = [self cropBarVisible];
    [applyCropBtn setHidden:!showCrop];
    [resetCropBtn setHidden:!showCrop];
    [cancelCropBtn setHidden:!showCrop];
    if (showCrop) {
        [cancelCropBtn setFrame:NSMakeRect(w - 80, y + 8, 72, 32)];
        [resetCropBtn setFrame:NSMakeRect(w - 184, y + 8, 96, 32)];
        [applyCropBtn setFrame:NSMakeRect(w - 304, y + 8, 112, 32)];
        y += kCropBarH;
    }

    [bannerDismissBtn setHidden:![bannerText length]];
    [bannerDismissBtn setFrame:NSMakeRect(w-96,h-kFooterH+4,88,32)];
    [progress setFrame:NSMakeRect(12,h-LMSizeProgressHeight,w-124,LMSizeProgressHeight)];

    CGFloat bodyH = MAX(100, h - y - kFooterH);

    // Welcome card button when no document
    [welcomeOpenBtn setHidden:hasDoc];
    if (!hasDoc) {
        CGFloat cardH = 260;
        CGFloat cardY = y + floor((bodyH - cardH) * 0.5) - 10;
        [welcomeOpenBtn setFrame:NSMakeRect(floor((w - 154) * 0.5), cardY + 188, 154, 34)];
    }

    // Sidebar
    BOOL showSide = hasDoc && sidebarVisible;
    [sideThumbsBtn setHidden:!showSide];
    [sideOutlineBtn setHidden:!showSide];
    [sidebarScroll setHidden:!showSide];
    if (showSide) {
        [sideThumbsBtn setFrame:NSMakeRect(8, y + 8, 100, 32)];
        [sideOutlineBtn setFrame:NSMakeRect(116, y + 8, 100, 32)];
        [sidebarScroll setFrame:NSMakeRect(0, y + 48, kSidebarW - 1, MAX(40, bodyH - 48))];
        [thumbnailView rebuildLayout];
    }

    // Inspector
    BOOL showInsp = hasDoc && inspectorVisible;
    BOOL properties = showInsp && w<LMLayoutInspectorOverlayMin;
    [backBtn setHidden:!properties];
    [inspectorScroll setHidden:!showInsp];
    if (showInsp) {
        if (properties) [backBtn setFrame:NSMakeRect(8,y+4,88,32)];
        [inspectorScroll setFrame:properties ? NSMakeRect(0,y+40,w,bodyH-40)
                                           : NSMakeRect(w-kInspectorW+1,y,kInspectorW-1,bodyH)];
        CGFloat listH = 100 + [[document annotationsForPage:currentPage] count]*40;
        [inspectorView setFrameSize:NSMakeSize([inspectorScroll contentSize].width,MAX(bodyH,MAX(600,listH)))];
        [inspectorView layoutControls];
    }

    // Document Canvas
    [canvasScroll setHidden:!hasDoc || properties];
    if (hasDoc) {
        CGFloat cx = showSide && !sidebarOverlay ? kSidebarW : 0;
        CGFloat cw = w - cx - (showInsp && w-cx >= kInspectorW+LMLayoutDetailMin ? kInspectorW : 0);
        [canvasScroll setFrame:NSMakeRect(cx, y, MAX(200, cw), bodyH)];
        if (fitting) [self computeFitZoomForCurrentViewport:fitToWidth];
        [canvasView rebuildLayoutForViewportWidth:[canvasScroll contentSize].width];
        if (fitting) [self scrollToPage:currentPage];
        else if (!NSIsEmptyRect(page)) {
            NSRect now = [canvasView rectForPage:currentPage];
            [canvasView scrollPoint:NSMakePoint(NSMidX(previous)-page.origin.x+now.origin.x-[canvasScroll contentSize].width/2,
                NSMidY(previous)-page.origin.y+now.origin.y-[canvasScroll contentSize].height/2)];
        }
    }

    // Footer prev/next page buttons flanking center page label
    BOOL showPageNav = ![bannerText length] && hasDoc && [document pageCount] > 1;
    [prevPageBtn setHidden:!showPageNav];
    [nextPageBtn setHidden:!showPageNav];
    if (hasDoc) {
        CGFloat fy = h - kFooterH + 4;
        [prevPageBtn setFrame:NSMakeRect(floor(w * 0.5) - 94, fy, 32, 32)];
        [nextPageBtn setFrame:NSMakeRect(floor(w * 0.5) + 62, fy, 32, 32)];
    }

    layingOut = NO;
    [self updateToolbarStates];
    [surface setNeedsDisplay:YES];
}

- (void)updateToolbarStates {
    BOOL hasDoc = (document != nil);
    BOOL isPDF = (document && [document kind] == LPDocumentKindPDF);
    [surface setNeedsDisplay:YES];
    [window setDocumentEdited:[document isDirty]];
    [fitBtn setActiveState:fitting && !fitToWidth];
    [toolMark setFrame:[surface bounds]];
    [toolMark setHidden:![self markupBarVisible]];
    [sidebarBtn setEnabled:isPDF];
    [sidebarBtn setActiveState:sidebarVisible && hasDoc];
    [zoomOutBtn setEnabled:hasDoc];
    [zoomLabelBtn setEnabled:hasDoc];
    [zoomLabelBtn setTitle:[NSString stringWithFormat:@"%d%%", (int)llround(zoomScale * 100.0)]];
    [zoomInBtn setEnabled:hasDoc];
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

    [sideThumbsBtn setActiveState:![thumbnailView showOutline]];
    [sideOutlineBtn setActiveState:[thumbnailView showOutline]];
    [sideOutlineBtn setEnabled:isPDF];

    for (LPPillButton *tb in toolButtons) {
        BOOL selected = (LPAnnotationTool)[tb tag] == activeTool;
        [tb setActiveState:selected];
        if (selected && ![tb isHidden]) {
            NSRect r = [tb frame];
            [toolMark selectRect:NSMakeRect(NSMinX(r)+4,NSMaxY(r)+2,NSWidth(r)-8,3)
                color:kAccent animated:!layingOut];
        }
    }
    for (NSUInteger i = 0; i < [swatchButtons count]; i++) {
        LPPillButton *sb = [swatchButtons objectAtIndex:i];
        [sb setActiveState:(kMarkupSwatches[i] == activeColorHex)];
    }

    NSString *swLabel = (activeStrokeWidth < 2.0) ? @"Thin" : ((activeStrokeWidth > 3.5) ? @"Bold" : @"Med");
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
    [bannerDismissBtn setHidden:![text length]];
    [bannerDismissBtn setToolTip:operation ? @"Cancel export" : @"Dismiss"];
    [bannerDismissBtn setTitle:operation ? @"Cancel" : @"Dismiss"];
    if (text) NSAccessibilityPostNotificationWithUserInfo(surface,NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:text forKey:NSAccessibilityAnnouncementKey]);
    [surface setNeedsDisplay:YES];
}

- (void)dismissBanner:(id)sender {
    if (operation) { [activity stop:self]; return; }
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
    [thumbnailView setShowOutline:NO];
    [thumbnailView revealPage];
    [window makeFirstResponder:thumbnailView];
    [self updateToolbarStates];
}

- (void)showSidebarOutline:(id)sender {
    [thumbnailView setShowOutline:YES];
    [thumbnailView revealPage];
    [window makeFirstResponder:thumbnailView];
    [self updateToolbarStates];
}

- (void)toggleSidebar:(id)sender {
    sideRequested = !sidebarVisible;
    sidebarOverlay = sideRequested && NSWidth([surface bounds])<kSidebarW+LMLayoutDetailMin;
    if (sideRequested && NSWidth([surface bounds])<kSidebarW+kInspectorW+LMLayoutDetailMin)
        inspectorVisible = NO;
    [self layoutMainWindow];
    [window makeFirstResponder:sidebarVisible ? (id)thumbnailView : (id)canvasView];
    [self updateToolbarStates];
}

- (void)toggleInspector:(id)sender {
    inspectorVisible = !inspectorVisible;
    [window makeFirstResponder:canvasView];
    [inspectorView syncControlsFromDocument];
    [self layoutMainWindow];
    [self updateToolbarStates];
}

- (void)toggleMarkupBar:(id)sender {
    markupBarVisible = !markupBarVisible;
    if (markupBarVisible && activeTool == LPToolCrop) {
        activeTool = LPToolHighlight;
        [canvasView clearPendingCrop];
    }
    if (!markupBarVisible && activeTool != LPToolCrop) {
        activeTool = LPToolSelect;
    }
    [self layoutMainWindow];
    [self updateToolbarStates];
}

- (void)setActiveTool:(LPAnnotationTool)tool {
    activeTool = tool;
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

- (void)zoomTo:(CGFloat)scale at:(NSPoint)point {
    if (!document || scale<=0 || !isfinite(scale)) return;
    NSPoint origin = [[canvasScroll contentView] bounds].origin;
    NSUInteger index = [canvasView pageIndexAtVisibleCenterY:origin.y+point.y];
    NSPoint old = [canvasView rectForPage:index].origin;
    CGFloat ratio = scale/zoomScale;
    fitting = NO;
    zoomScale = scale;
    if (scale >= .25) zoomFloor = .25;
    layingOut = YES;
    [canvasView rebuildLayoutForViewportWidth:[canvasScroll contentSize].width];
    NSPoint target = LMZoomOrigin(origin,point,old,[canvasView rectForPage:index].origin,ratio);
    [canvasView scrollPoint:target];
    layingOut = NO;
    [self selectPageFromCanvasScroll];
    [self updateToolbarStates];
}
- (void)zoomSteps:(CGFloat)steps at:(NSPoint)point {
    if (steps) [self zoomTo:MAX(zoomFloor,MIN(8.,LMZoomBySteps(zoomScale,steps))) at:point];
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
    if (!document) return;
    if (activeTool == LPToolCrop) {
        [self cancelCropAction:nil];
    } else {
        markupBarVisible = NO;
        activeTool = LPToolCrop;
        [canvasView clearPendingCrop];
        [window makeFirstResponder:canvasView];
        [self layoutMainWindow];
        [self updateToolbarStates];
    }
}

- (void)applyCropAction:(id)sender {
    if ([canvasView applyPendingCrop]) {
        activeTool = LPToolSelect;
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

- (void)copyPageTextAction:(id)sender {
    if ([document kind] == LPDocumentKindImage && !operation && ![LMReview activeIn:window]) {
        [self startOutput:nil format:LPExportFormatPNG save:NO clipboard:YES];
        return;
    }
    if (!document || [document kind] != LPDocumentKindPDF) return;
    NSString *txt = [document textForPage:currentPage];
    if (![txt length]) {
        [self setStatusBanner:@"Current page has no extractable text." isError:NO];
        return;
    }
    if (!LMCopyPlainText(txt,canvasView,[canvasView visibleRect])) {
        [self setStatusBanner:@"Could not copy page text. Try again." isError:YES];
        return;
    }
    [self setStatusBanner:[NSString stringWithFormat:@"Copied %lu characters from page %lu.",
        (unsigned long)[txt length], (unsigned long)(currentPage + 1)] isError:NO];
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

- (void)focusSearch:(id)sender {
    if ([document kind]!=LPDocumentKindPDF) return;
    if (!finding) {
        searchOrigin = [canvasView visibleRect].origin;
        searchPage = currentPage;
        finding = YES;
        if ([searchField isHidden]) [self layoutMainWindow];
    }
    [window makeFirstResponder:searchField];
    [searchField selectText:nil];
}

- (void)searchSubmitted:(id)sender {
    if (!document || [document kind] != LPDocumentKindPDF) return;
    if (!finding) {
        searchOrigin = [canvasView visibleRect].origin;
        searchPage = currentPage;
        finding = YES;
        if ([searchField isHidden]) [self layoutMainWindow];
    }
    NSString *q = [[searchField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([q length] && [q isEqual:searchQuery] && [searchMatches count]) {
        if ([[NSApp currentEvent] modifierFlags] & NSShiftKeyMask) [self findPrevMatch:nil];
        else [self findNextMatch:nil];
        return;
    }
    if (bannerText && !bannerIsError && !operation) [self dismissBanner:nil];
    [searchQuery release];
    searchQuery = [q copy];
    [searchMatches release];
    searchMatches = [[document searchText:searchQuery] retain];
    currentMatchIndex = ([searchMatches count] > 0) ? 0 : -1;

    if (currentMatchIndex >= 0) {
        LPSearchMatch *m = [searchMatches objectAtIndex:0];
        [self revealMatch:m];
    } else if ([q length]) [self setStatusBanner:@"No matches in this PDF" isError:NO];
    [canvasView setNeedsDisplay:YES];
    [self updateToolbarStates];
    [surface setNeedsDisplay:YES];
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

- (void)findNextMatch:(id)sender {
    if ([searchMatches count] == 0) return;
    currentMatchIndex = (currentMatchIndex + 1) % (NSInteger)[searchMatches count];
    LPSearchMatch *m = [searchMatches objectAtIndex:(NSUInteger)currentMatchIndex];
    [self revealMatch:m];
    [canvasView setNeedsDisplay:YES];
    [surface setNeedsDisplay:YES];
}

- (void)findPrevMatch:(id)sender {
    if ([searchMatches count] == 0) return;
    currentMatchIndex = (currentMatchIndex - 1 + (NSInteger)[searchMatches count]) % (NSInteger)[searchMatches count];
    LPSearchMatch *m = [searchMatches objectAtIndex:(NSUInteger)currentMatchIndex];
    [self revealMatch:m];
    [canvasView setNeedsDisplay:YES];
    [surface setNeedsDisplay:YES];
}

// --- Open / Save As / Export ---

- (void)openDocumentPanel:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:YES];
    [panel setAllowedFileTypes:[LPDocument supportedFileExtensions]];
    if ([panel runModal] == NSOKButton) {
        NSArray *urls = [panel filenames];
        for (NSString *file in urls) [self openDocumentAtPath:file];
    }
}

- (void)runSavePanelWithDefaultFormat:(LPExportFormat)defaultFmt title:(NSString *)panelTitle save:(BOOL)save {
    if (!document || operation || [LMReview activeIn:window]) return;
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

    NSPopUpButton *fmtPopup = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(76, 4, 224, 26) pullsDown:NO] autorelease];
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

- (BOOL)handleKey:(NSEvent *)event {
    NSString *key = [[event charactersIgnoringModifiers] lowercaseString];
    if (![key length]) return NO;
    NSUInteger flags = [event modifierFlags];
    unichar c = [key characterAtIndex:0];
    BOOL shift = (flags & NSShiftKeyMask)!=0 || c==NSBackTabCharacter;
    BOOL control = (flags & (NSControlKeyMask|NSCommandKeyMask))!=0;
    LMReview *sheet = [LMReview activeIn:window];
    if (sheet) {
        if (control && c=='w') [sheet cancel:self];
        else if (![sheet performKeyEquivalent:event] && !control) return NO;
        return YES;
    }
    id focus = [window firstResponder];
    BOOL editing = [focus isKindOfClass:[NSTextView class]];
    if (editing && (c=='\r' || c=='\n')) { [self searchSubmitted:searchField]; return YES; }
    if (c==27) {
        if (operation) [activity stop:self];
        else if ([self cropBarVisible]) [self cancelCropAction:nil];
        else if (finding || editing || [searchQuery length]) {
            [window makeFirstResponder:canvasView];
            [searchField setStringValue:@""];
            [searchQuery release]; searchQuery = [@"" copy];
            [searchMatches release]; searchMatches = [NSArray new];
            currentMatchIndex = -1;
            if (finding) {
                finding = NO;
                [self layoutMainWindow];
                [self scrollToPage:searchPage];
                [canvasView scrollPoint:searchOrigin];
            }
            [self dismissBanner:nil];
            [canvasView setNeedsDisplay:YES];
            [self updateToolbarStates];
        } else if (bannerText) [self dismissBanner:nil];
        else if (inspectorVisible) [self toggleInspector:nil];
        else if (sidebarOverlay) [self toggleSidebar:nil];
        else return NO;
        return YES;
    }
    if (c==NSF6FunctionKey || ((c=='\t' || c==NSBackTabCharacter) && !control)) {
        NSMutableArray *views = [NSMutableArray array];
        for (NSView *v in [surface subviews]) {
            if ([v isHidden]) continue;
            if (v==sidebarScroll) [views addObject:thumbnailView];
            else if (v==canvasScroll) [views addObject:canvasView];
            else if (v==inspectorScroll) {
                for (NSView *item in [inspectorView subviews])
                    if (![item isHidden] && [item acceptsFirstResponder]) [views addObject:item];
            } else if ([v acceptsFirstResponder]) [views addObject:v];
        }
        if (![views count]) return NO;
        NSUInteger i=[views indexOfObjectIdenticalTo:editing ? (id)searchField : focus];
        for (NSUInteger n=0;n<[views count];n++) {
            i = i==NSNotFound ? 0 : (i+[views count]+(shift?-1:1))%[views count];
            NSView *next = [views objectAtIndex:i];
            if (c==NSF6FunctionKey && next!=canvasView && next!=thumbnailView && next!=openBtn &&
                next!=searchField && next!=[[inspectorView subviews] firstObject]) continue;
            if ([window makeFirstResponder:next]) {
                if ([next superview]==inspectorView) [next scrollRectToVisible:[next bounds]];
                return YES;
            }
        }
        return YES;
    }
    if (!control) return NO;
    if (c=='\t' || c==NSBackTabCharacter) { [self cycleTab:shift]; return YES; }
    if (editing) {
        if (c=='c') { [focus copy:nil]; return YES; }
        if (c=='a' && !shift) { [focus selectAll:nil]; return YES; }
        if (c=='z') {
            if (shift) [[focus undoManager] redo]; else [[focus undoManager] undo];
            return YES;
        }
    }
    switch (c) {
        case 'w': if (shift) [window performClose:nil]; else [self closeTab:nil]; break;
        case 'q': [NSApp terminate:nil]; break;
        case 'o': [self openDocumentPanel:nil]; break;
        case 's': if (shift) [self saveAsPDFAction:nil]; else [self saveCopyAction:nil]; break;
        case 'e': [self exportDocumentPanel:nil]; break;
        case 'i': [self toggleInspector:nil]; break;
        case '1': [self toggleSidebar:nil]; break;
        case 'f': [self focusSearch:nil]; break;
        case 'g': if (shift) [self findPrevMatch:nil]; else [self findNextMatch:nil]; break;
        case 'a': if (!shift) return NO; [self toggleMarkupBar:nil]; break;
        case 'z': [self history:shift]; break;
        case 'c': [self copyPageTextAction:nil]; break;
        case 'k': [self toggleCropMode:nil]; [window makeFirstResponder:canvasView]; break;
        case 'l': [self rotateLeft:nil]; break;
        case 'r': [self rotateRight:nil]; break;
        case '=': case '+': [self zoomIn:nil]; break;
        case '-': [self zoomOut:nil]; break;
        case '0': [self zoomActualSize:nil]; break;
        case '9': [self zoomToFit:nil]; break;
        default: return NO;
    }
    return YES;
}

@end
