// SPDX-License-Identifier: GPL-2.0-or-later
// LumenMail: native AppKit mail client for the account library
// (kit/AccountClient.h) and local mbox mailboxes (LMailMboxStore). Supports
// paged lists, search, HTML/plain reading, attachments, compose with draft
// recovery and single-click sending.
#import "../kit/LumenNavigation.h"
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#import "../kit/LumenKit.h"
#import "../kit/LumenFormats.h"
#import "../kit/LumenPeople.h"
#import "../kit/LumenChoice.h"
#import "../kit/LumenLayout.h"
#import "../kit/LumenSidebar.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenOpen.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenLifetime.inc"
#import "../kit/LumenProgress.inc"
#define LUMEN_PRINT_EXTERNAL_PROGRESS 1
#import "../kit/LumenPrint.inc"
#import "../kit/LumenLoad.inc"
#import "../kit/LumenSend.inc"
#import "../kit/LumenNotesCapture.h"
#import "../kit/LumenHelper.inc"
#import "LMSummary.inc"
#import "../kit/AccountClient.h"
#import "../kit/GoogleView.h"
#import "LMailCore.h"
#import "LMDocumentView.h"
#import "LMLayoutJob.h"
#include <poppler.h>
#include <cairo.h>
#include <cairo-pdf.h>
#include <math.h>
#include <execinfo.h>
#include <signal.h>
#include <errno.h>
#include <fcntl.h>

// ============================================================================
// Palette and metrics. Hex values are the light-theme design; LumenKit maps
// them to the active light, dark and tinted appearance when drawing.
// ============================================================================

static const CGFloat kHeaderDesktopH = LMSizeHeader, kHeaderStandaloneH = LMSizeHeader, kBannerH = LMSizeRow;
static const CGFloat kSidebarW = LMLayoutNavigationInitial, kMoreH = 54.0;
static const CGFloat kToolbarH = 50.0, kFooterH = 52.0;

static CGFloat MailScale(void) {
    return MAX(1, MIN(2, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
}
static BOOL MailRTL(NSView *view) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenRightToLeft"] || LMViewIsRTL(view);
}
#define kListHeaderH (ceil(102 + 64*(MailScale()-1)))
#define kRowH (ceil(LMSizeMessageRow * MailScale()))

static const int kInk = 0x1e2636, kMuted = 0x5c687e, kMutedLight = 0x8692a6;
static const int kBlue = 0x2266e3, kBlueDark = 0x1850ba, kBlueSoft = 0xe3edff, kBlueBorder = 0xa6c3fa;
static const int kHeaderBg = 0xf4f6fb, kSidebarBg = 0xf1f4fa, kListBg = 0xf9fafd, kWhite = 0xffffff;
static const int kHair = 0xdfe5f0, kHairStrong = 0xcad3e3, kChipBg = 0xf1f4fa;
static const int kGreen = 0x1a8255, kGreenSoft = 0xe3f6ed;
static const int kRed = 0xc93549, kRedSoft = 0xfdebed;

static BOOL LMTraceOn(void) { static int on = -1; if (on < 0) on = getenv("LUMEN_MAIL_TRACE") != NULL; return on; }
#define LMTrace(...) do { if (LMTraceOn()) { fprintf(stderr, "%s\n", [[NSString stringWithFormat:__VA_ARGS__] UTF8String]); fflush(stderr); } } while (0)

static NSColor *LMSurfaceColor(int hex) {
    LMPalette p = LMPaletteCurrent();
    return LMRawColor(LMMapFillHexForPalette(hex, NSMakeRect(0, 0, 100, 100), &p));
}

// Fits `text` into at most `maxLines` lines. The last line ends with an
// ellipsis when text remains, using LumenKit's measured truncation.
static NSArray *LMWrap(NSString *text, CGFloat width, NSDictionary *attrs, NSUInteger maxLines) {
    NSMutableArray *lines = [NSMutableArray array];
    NSArray *words = [LMailCollapse(text) componentsSeparatedByString:@" "];
    NSMutableString *line = [NSMutableString string];
    for (NSUInteger i = 0; i < [words count]; i++) {
        NSString *word = [words objectAtIndex:i];
        NSString *trial = [line length] ? [NSString stringWithFormat:@"%@ %@", line, word] : word;
        if ([trial sizeWithAttributes:attrs].width <= width || ![line length]) {
            [line setString:trial];
            continue;
        }
        if ([lines count] + 1 >= maxLines) {
            NSString *rest = [[words subarrayWithRange:NSMakeRange(i, [words count] - i)] componentsJoinedByString:@" "];
            [lines addObject:[NSString stringWithString:LMFit([NSString stringWithFormat:@"%@ %@", line, rest], width, attrs)]];
            return lines;
        }
        [lines addObject:[NSString stringWithString:LMFit(line, width, attrs)]];
        [line setString:word];
    }
    if ([line length]) [lines addObject:[NSString stringWithString:LMFit(line, width, attrs)]];
    return lines;
}

static void LMLabelRight(NSString *s, CGFloat right, CGFloat y, CGFloat maxW, CGFloat size, BOOL bold, int hex) {
    if (![s length]) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(size, bold) forKey:NSFontAttributeName];
    NSString *fit = LMFit(s, maxW, attrs);
    CGFloat w = [fit sizeWithAttributes:attrs].width;
    LMLabel(fit, right - w, y, w + 4, size, bold, hex);
}

static CGFloat LMTextWidth(NSString *s, CGFloat size, BOOL bold) {
    return [s sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(size, bold) forKey:NSFontAttributeName]].width;
}

// ============================================================================
// Glyphs
// ============================================================================

typedef enum {
    LMGNone = 0, LMGInbox, LMGSent, LMGDrafts, LMGArchive, LMGTrash, LMGFolder, LMGStar, LMGStarFilled,
    LMGCompose, LMGReply, LMGForward, LMGRefresh, LMGBack, LMGSidebar, LMGClip, LMGMail, LMGDownload,
    LMGGear, LMGWarning, LMGLock, LMGPrev, LMGNext, LMGCheck, LMGEdit, LMGExternal,
    LMGSummary
} LMGlyph;

static void LMDrawGlyphColor(LMGlyph g, CGFloat x, CGFloat y, NSColor *color, CGFloat width) {
    if (g == LMGNone) return;
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:width];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
#define M(a,b) [p moveToPoint:NSMakePoint(x+(a), y+(b))]
#define L(a,b) [p lineToPoint:NSMakePoint(x+(a), y+(b))]
#define O(a,b,c,d) [p appendBezierPathWithOvalInRect:NSMakeRect(x+(a), y+(b), (c), (d))]
#define R(a,b,c,d,r) [p appendBezierPathWithRoundedRect:NSMakeRect(x+(a), y+(b), (c), (d)) xRadius:(r) yRadius:(r)]
#define C(a,b,c,d,e,f) [p curveToPoint:NSMakePoint(x+(a), y+(b)) controlPoint1:NSMakePoint(x+(c), y+(d)) controlPoint2:NSMakePoint(x+(e), y+(f))]
    BOOL fill = NO;
    switch (g) {
        case LMGNone: break;
        case LMGInbox:
            M(2, 9); L(4.2, 3.5); L(11.8, 3.5); L(14, 9); L(14, 13); L(2, 13); [p closePath];
            M(2, 9); L(5.6, 9); L(6.6, 11); L(9.4, 11); L(10.4, 9); L(14, 9);
            break;
        case LMGSent:
            M(2, 7.6); L(14, 2.4); L(10.6, 13.6); L(7.6, 9.2); [p closePath];
            M(7.6, 9.2); L(14, 2.4);
            break;
        case LMGDrafts:
            M(4, 2.4); L(9.6, 2.4); L(12.4, 5.2); L(12.4, 13.6); L(4, 13.6); [p closePath];
            M(9.4, 2.6); L(9.4, 5.4); L(12.2, 5.4);
            M(6, 8.4); L(10.4, 8.4); M(6, 10.9); L(9, 10.9);
            break;
        case LMGArchive:
            R(2, 3, 12, 3.6, 1.2);
            M(3.2, 6.6); L(3.2, 12.6); L(12.8, 12.6); L(12.8, 6.6);
            M(6.4, 9); L(9.6, 9);
            break;
        case LMGTrash:
            M(2.8, 4.6); L(13.2, 4.6); M(6, 4.6); L(6, 2.8); L(10, 2.8); L(10, 4.6);
            M(4, 4.6); L(4.8, 13.4); L(11.2, 13.4); L(12, 4.6);
            M(6.8, 7); L(6.8, 11.2); M(9.2, 7); L(9.2, 11.2);
            break;
        case LMGFolder:
            M(2, 4.4); L(6.2, 4.4); L(7.6, 6); L(14, 6); L(14, 12.6); L(2, 12.6); [p closePath];
            break;
        case LMGStar: case LMGStarFilled:
            M(8, 1.8); L(9.9, 5.8); L(14.3, 6.4); L(11.1, 9.5); L(11.9, 13.9);
            L(8, 11.8); L(4.1, 13.9); L(4.9, 9.5); L(1.7, 6.4); L(6.1, 5.8); [p closePath];
            fill = (g == LMGStarFilled);
            break;
        case LMGCompose:
            M(8.6, 3.4); L(4.4, 3.4); C(2.6, 3.4, 2.6, 3.4, 2.6, 5.2); L(2.6, 11.6); C(2.6, 13.4, 2.6, 13.4, 4.4, 13.4);
            L(10.8, 13.4); C(12.6, 13.4, 12.6, 13.4, 12.6, 11.6); L(12.6, 7.4);
            M(6.2, 10.2); L(6.7, 7.8); L(12.2, 2.3); L(14.4, 4.5); L(8.9, 10); [p closePath];
            M(10.8, 3.7); L(13, 5.9);
            break;
        case LMGEdit:
            M(3, 13); L(3.6, 10.2); L(11, 2.8); L(13.2, 5); L(5.8, 12.4); [p closePath];
            M(9.6, 4.2); L(11.8, 6.4);
            break;
        case LMGReply:
            M(6.6, 3.8); L(2.6, 7.6); L(6.6, 11.4);
            M(2.8, 7.6); L(8.6, 7.6); C(12, 7.6, 13.4, 9.2, 13.4, 12.2);
            break;
        case LMGForward:
            M(9.4, 3.8); L(13.4, 7.6); L(9.4, 11.4);
            M(13.2, 7.6); L(7.4, 7.6); C(4, 7.6, 2.6, 9.2, 2.6, 12.2);
            break;
        case LMGRefresh:
            [p appendBezierPathWithArcWithCenter:NSMakePoint(x + 8, y + 8) radius:4.8 startAngle:35 endAngle:315 clockwise:NO];
            M(11.4, 3.4); L(12.8, 6.2); L(9.6, 6);
            break;
        case LMGBack: case LMGPrev:
            M(10, 3.6); L(5.6, 8); L(10, 12.4);
            break;
        case LMGNext:
            M(6, 3.6); L(10.4, 8); L(6, 12.4);
            break;
        case LMGSidebar:
            R(2, 3, 12, 10, 2.2); M(6.2, 3.2); L(6.2, 12.8);
            break;
        case LMGClip:
            M(6.8, 9); L(6.8, 4.8); C(6.8, 2.4, 10.8, 2.4, 10.8, 4.8); L(10.8, 11); C(10.8, 13.8, 5.6, 13.8, 5.6, 11); L(5.6, 6);
            break;
        case LMGMail:
            R(2, 3.6, 12, 8.8, 2); M(2.6, 4.8); L(8, 9); L(13.4, 4.8);
            break;
        case LMGDownload:
            M(8, 2.6); L(8, 10); M(5, 7.4); L(8, 10.4); L(11, 7.4); M(3, 13); L(13, 13);
            break;
        case LMGGear:
            O(5, 5, 6, 6);
            M(8, 1.8); L(8, 3.6); M(8, 12.4); L(8, 14.2); M(1.8, 8); L(3.6, 8); M(12.4, 8); L(14.2, 8);
            M(3.6, 3.6); L(4.8, 4.8); M(11.2, 11.2); L(12.4, 12.4); M(12.4, 3.6); L(11.2, 4.8); M(4.8, 11.2); L(3.6, 12.4);
            break;
        case LMGWarning:
            M(8, 2.6); L(14.2, 13); L(1.8, 13); [p closePath]; M(8, 6.6); L(8, 9.6); M(8, 11.2); L(8, 11.3);
            break;
        case LMGLock:
            R(3.6, 7.2, 8.8, 6.4, 1.6); M(5.6, 7.2); L(5.6, 5.4);
            [p appendBezierPathWithArcWithCenter:NSMakePoint(x + 8, y + 5.4) radius:2.4 startAngle:180 endAngle:360 clockwise:NO];
            L(10.4, 7.2);
            break;
        case LMGExternal:
            M(7,3); L(2,3); L(2,14); L(13,14); L(13,9);
            M(7,9); L(14,2); M(9,2); L(14,2); L(14,7);
            break;
        case LMGSummary:
            O(2.4, 3.4, 1.2, 1.2); O(2.4, 7.4, 1.2, 1.2); O(2.4, 11.4, 1.2, 1.2);
            M(6.4, 4); L(13.6, 4); M(6.4, 8); L(13.6, 8); M(6.4, 12); L(10.8, 12);
            break;
        case LMGCheck:
            M(3, 8.4); L(6.4, 11.8); L(13, 4.4);
            break;
    }
#undef M
#undef L
#undef O
#undef R
#undef C
    if (fill) { [color setFill]; [p fill]; }
    [color setStroke];
    [p stroke];
}

static void LMDrawGlyph(LMGlyph g, CGFloat x, CGFloat y, int hex, CGFloat width) {
    LMDrawGlyphColor(g, x, y, LMColor(hex), width);
}

// ============================================================================
// LMPill: toolbar and action button
// ============================================================================

typedef enum { LMPillSecondary = 0, LMPillPrimary, LMPillGhost, LMPillActive, LMPillAmber, LMPillDanger } LMPillStyle;

@interface LMPill : LMBarButton {
    LMPillStyle style;
    LMGlyph glyph;
    LMSpring starPop;
    NSTimeInterval starPopReq;
}
- (id)initWithTitle:(NSString *)t style:(LMPillStyle)s glyph:(LMGlyph)g target:(id)tgt action:(SEL)act;
- (void)setStyle:(LMPillStyle)s;
- (void)setGlyph:(LMGlyph)g;
- (void)triggerStarPop;
@end

@implementation LMPill
- (id)initWithTitle:(NSString *)t style:(LMPillStyle)s glyph:(LMGlyph)g target:(id)tgt action:(SEL)act {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    [self setTitle:t]; style = s; glyph = g;
    [self setTarget:tgt]; [self setAction:act];
    return self;
}
- (NSString *)accessibilityLabel { return [[self title] length] ? [self title] : [self toolTip]; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)setStyle:(LMPillStyle)s { if (s == style) return; style = s; [self setNeedsDisplay:YES]; }
- (void)setGlyph:(LMGlyph)g { if (g == glyph) return; glyph = g; [self setNeedsDisplay:YES]; }
- (void)triggerStarPop {
    if (LMReducedMotion()) {
        starPop = (LMSpring){0};
    } else {
        starPop.value = 1.0;
        starPop.velocity = 6.0;
        LMSpringTargetSpec(&starPop, 0.0, LMMotionNow(), LMSpringSpatialFast, NO);
    }
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    LMPalette colors = LMPaletteCurrent();
    palette = colors;
    BOOL enabled = [self isEnabled], pressed = held || [[self cell] isHighlighted];
    BOOL activeState = (style == LMPillActive || style == LMPillAmber);
    LMControlUpdate(&motion, self, enabled, hover, pressed, activeState);
    if (LMSpringAdvance(&starPop, LMMotionNow())) LMRequestFrame(self, &starPopReq);

    CGFloat press = MAX(0.0, motion.press.value);
    NSRect face = NSInsetRect(b, 1.0, 1.0);
    CGFloat pillR = MIN((CGFloat)LMRadiusButton, MIN(NSWidth(face), NSHeight(face)) * 0.5);
    CGFloat baseRadius = activeState ? MIN(pillR, (CGFloat)LMRadiusControlSelected) : pillR;
    CGFloat activeRadius = activeState ? LMRadiusControl : MIN(baseRadius, (CGFloat)LMRadiusButtonPressed);
    CGFloat radius = LMInterpolateRadius(baseRadius, activeRadius, press);
    NSBezierPath *facePath = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];

    unsigned surfaceHex = colors.controlBg;
    unsigned borderHex = 0;
    BOOL drawBorder = NO;
    unsigned fgHex = colors.ink;

    if (!enabled) {
        if (style != LMPillGhost) {
            surfaceHex = colors.disabledButtonBg;
            [LMRawColor(surfaceHex) setFill];
            [facePath fill];
            borderHex = colors.disabledButtonBorder;
            drawBorder = YES;
        }
        fgHex = colors.disabledText;
    } else {
        switch (style) {
            case LMPillPrimary:
                surfaceHex = colors.accentFill;
                [LMRawColor(surfaceHex) setFill];
                [facePath fill];
                if (motion.wash.value > 0.001) {
                    [[[NSColor blackColor] colorWithAlphaComponent:motion.wash.value] setFill];
                    [facePath fill];
                }
                fgHex = colors.onAccent;
                break;
            case LMPillActive:
                surfaceHex = colors.accentSoft;
                [LMRawColor(surfaceHex) setFill];
                [facePath fill];
                borderHex = colors.accentBorder;
                drawBorder = YES;
                fgHex = colors.accentText;
                break;
            case LMPillAmber:
                surfaceHex = LMMixHex(colors.controlBg, colors.star, colors.dark ? 0.20 : 0.14);
                [LMRawColor(surfaceHex) setFill];
                [facePath fill];
                borderHex = LMEnsureContrast(LMMixHex(colors.outline, colors.star, 0.55), colors.headerBg, colors.dark, 2.2);
                drawBorder = YES;
                fgHex = LMEnsureContrast(colors.star, surfaceHex, colors.dark, 4.5);
                break;
            case LMPillDanger:
                surfaceHex = colors.controlBg;
                [LMRawColor(surfaceHex) setFill];
                [facePath fill];
                borderHex = LMMixHex(colors.outline, colors.critical, 0.45);
                drawBorder = YES;
                fgHex = colors.critical;
                break;
            case LMPillGhost:
                surfaceHex = colors.headerBg;
                fgHex = colors.mutedStrong;
                break;
            default:
                surfaceHex = colors.buttonBg ? colors.buttonBg : colors.controlBg;
                [LMRawColor(surfaceHex) setFill];
                [facePath fill];
                borderHex = colors.buttonBorder ? colors.buttonBorder : colors.outline;
                drawBorder = YES;
                fgHex = colors.ink;
                break;
        }
        if (style != LMPillPrimary && motion.wash.value > 0.001) {
            unsigned washHex = (style == LMPillDanger) ? colors.critical : colors.ink;
            [[LMRawColor(washHex) colorWithAlphaComponent:motion.wash.value] setFill];
            [facePath fill];
        }
    }
    if (drawBorder) {
        [LMRawColor(borderHex) setStroke];
        [facePath setLineWidth:LMStrokeRule];
        [facePath stroke];
    }
    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        NSBezierPath *ring = (style == LMPillPrimary)
            ? [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 1, 1) xRadius:LMRadiusControl yRadius:LMRadiusControl]
            : facePath;
        unsigned ringHex = (style == LMPillPrimary) ? colors.ink : ((style == LMPillDanger) ? colors.critical : colors.accentFocus);
        [LMRawColor(ringHex) setStroke];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }

    NSColor *ink = LMRawColor(fgHex);
    NSString *title = [self title];
    BOOL hasTitle = [title length] > 0, hasGlyph = glyph != LMGNone;
    CGFloat size = 12.5;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(size, style == LMPillPrimary || activeState), NSFontAttributeName,
        ink, NSForegroundColorAttributeName, nil];
    title = LMFit(title, MAX(0, NSWidth(face) - (hasGlyph ? 26 : 8)), attrs);
    NSSize tsz = hasTitle ? [title sizeWithAttributes:attrs] : NSZeroSize;
    CGFloat contentW = (hasGlyph ? 16 : 0) + ((hasGlyph && hasTitle) ? 6 : 0) + tsz.width;
    CGFloat startX = round((NSWidth(b) - contentW) / 2.0);

    CGFloat compress = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * press);
    BOOL isStarGlyph = (glyph == LMGStar || glyph == LMGStarFilled);
    CGFloat popBoost = (isStarGlyph && !LMReducedMotion()) ? (0.22 * starPop.value) : 0.0;
    CGFloat gScale = MAX(0.76, MIN(1.30, compress + popBoost));

    if (hasGlyph) {
        NSRect slot = NSMakeRect(startX, round((NSHeight(b) - 16.0) / 2.0), 16.0, 16.0);
        if (isStarGlyph && enabled) {
            CGFloat side = 16.0 * gScale;
            NSRect starBox = NSMakeRect(NSMidX(slot) - side / 2.0, NSMidY(slot) - side / 2.0, side, side);
            LMDrawStar(starBox, glyph == LMGStarFilled, colors, surfaceHex);
        } else {
            [NSGraphicsContext saveGraphicsState];
            NSAffineTransform *xf = [NSAffineTransform transform];
            [xf translateXBy:NSMidX(slot) yBy:NSMidY(slot)];
            [xf scaleBy:gScale];
            [xf translateXBy:-8.0 yBy:-8.0];
            [xf concat];
            LMDrawGlyphColor(glyph, 0, 0, ink, 1.5);
            [NSGraphicsContext restoreGraphicsState];
        }
        startX += 22.0;
    }
    if (hasTitle) {
        [title drawAtPoint:NSMakePoint(startX, round((NSHeight(b) - tsz.height) / 2.0)) withAttributes:attrs];
    }
}
@end

@interface LMZoomResetPill : LMPill
@end
@implementation LMZoomResetPill
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"%@. Reset Reading Zoom", [self title]];
}
@end

// ============================================================================
// Controller interface (implemented below the views that use it)
// ============================================================================

typedef enum { LMPhaseLoading = 0, LMPhaseReady, LMPhaseNoAccounts, LMPhaseError, LMPhaseUnavailable } LMPhase;

@class LMLinkSheet, LMReadingPanel, LMComposer, LMSurface, LMSidebarView, LMListView, LMReaderHeader, LMBodyText, LMWindow, LMSearchTokenBar, LMSearchPopover;

static NSString *const LMOutboxSource = @"local:outbox";
static NSString *const LMDraftsSource = @"local:drafts";
static NSString *const LMReadingZoomKey = @"LumenMailReadingZoom";
static NSString *const LMReadingSample = @"The gallery confirmed our dates for the exhibition. See you on Friday.";

@interface LMMailController : NSObject <LMSplitButtonMenuProvider, LMSummaryCardDelegate, LMMailReadingZoom> {
    LMAccountClient *client;
    LMailMboxStore *localStore;
    BOOL demoLoggedInitial;
    LMailDraftStore *drafts;
    NSMutableArray *composers;

    NSWindow *window;
    LMSurface *surface;
    LMSidebarView *sidebarView;
    LMListView *listView;
    LMReaderHeader *readerHeader;
    NSScrollView *headerScroll;
    LMLoadingIndicator *pulse;
    LMProgress *listProgress;
    BOOL waitingForBody, headerStacked;
    LMBodyText *bodyText;
    LMDocumentView *documentView;
    CGFloat readingZoom;
    LMZoomResetPill *zoomButton;
    NSRect zoomButtonFrame;
    NSOperationQueue *layouts;
    NSCache *documentCache;
    LMLayoutJob *layoutJob;
    LMPill *readingBtn;
    LMReadingPanel *readingPanel;
    LMLinkSheet *linkSheet;
    NSTask *browserTask;
    BOOL previousHTML, previousPictures;
    NSScrollView *sidebarScroll, *listScroll, *bodyScroll;
    NSSearchField *searchField;
    LMSearchTokenBar *searchTokenBar;
    LMSearchPopover *searchPopover;
    NSMutableArray *searchTokens;
    NSString *searchReturnSourceId;
    NSMutableDictionary *knownSendersByAccount;
    LMPill *composeBtn, *refreshBtn, *mailboxesBtn, *backBtn, *readBtn, *starBtn,
           *prevBtn, *nextBtn, *localBtn, *accountsBtn, *emptyBtn, *bannerBtn, *bannerDismiss, *editDraftBtn, *discardDraftBtn,
           *summarizeBtn;
    LMSplitButton *replySplit;
    LMSummaryCard *summaryCard;
    NSString *summaryKey;  // The message the card belongs to.

    NSRect sidebarRect, listRect, readerRect;
    BOOL showSidebar, showList, showReader;
    int mode;
    NSArray *navigationListVisit, *navigationDetailVisit;
    LMPane page;

    LMPhase phase;
    NSString *phaseText;
    NSArray *sources;
    NSDictionary *source;
    NSMutableArray *rows;
    BOOL hasMore, loadingList, loadingMore, refreshing;
    long long total;
    NSString *listStatus, *listError, *query;
    NSUInteger moreOffset;

    NSString *selectedId;
    NSMutableDictionary *selectedRow;
    LMActivity *sendingToNotes;
    BOOL bodyLoading, manualRefresh;
    NSString *bodyError;
    NSMutableDictionary *attachmentStates, *attachmentFiles;
    NSString *savedAttachment;
    LMOpener *savedOpening;
    unsigned attachmentSerial;

    unsigned writeSerial;
    NSMutableDictionary *pendingWrites;
    NSString *bannerText;
    int bannerKind;
    SEL bannerAction;
    unsigned bannerToken;
    NSTimer *searchTimer;
    NSMutableDictionary *locations;
    NSDictionary *searchOrigin;
    NSArray *localDrafts;
    NSMutableArray *discarded;
    BOOL olderDiscards;
    LMValueMotion statusMotion;
    LMSpring bannerNudge;
    NSTimeInterval bannerNudgeReq;
    NSDictionary *pendingLocation;
    NSArray *notificationTarget;
    // A message to show once the account service has listed it.
    NSDictionary *wantedMessage;
    NSMutableArray *wantedSources;
    int wantedStep;
    NSUInteger localLimit;
    NSMutableArray *pendingMailtoURLs;
    BOOL initialSourcesDone;
}
- (void)startApplication;
- (NSWindow *)window;
- (void)zoomIn:(id)sender;
- (void)zoomOut:(id)sender;
- (void)resetReadingZoom:(id)sender;
// State for views
- (int)layoutMode;
- (BOOL)isHeaderStacked;
- (BOOL)canWriteCurrentSource;
- (CGFloat)bannerNudgeOffset;
- (LMPhase)phase;
- (NSString *)phaseText;
- (NSRect)sidebarRect;
- (NSRect)listRect;
- (NSRect)readerRect;
- (BOOL)showsSidebar;
- (BOOL)showsSidebarFooter;
- (BOOL)isLocalMode;
- (NSString *)localAccountName;
- (BOOL)showsList;
- (BOOL)showsReader;
- (NSString *)bannerText;
- (int)bannerKind;
- (BOOL)hasStatusAction;
- (CGFloat)statusOffset;
- (NSArray *)sidebarItems;
- (NSArray *)listRows;
- (NSString *)selectedSourceId;
- (NSString *)sourceKind;
- (NSString *)sourceTitle;
- (NSString *)sourceSubtitle;
- (BOOL)isDraftView;
- (BOOL)hasMoreRows;
- (BOOL)isLoadingMore;
- (BOOL)isLoadingList;
- (NSString *)listError;
- (NSString *)query;
- (NSString *)selectedRowId;
- (NSDictionary *)selectedRow;
- (BOOL)isBodyLoading;
- (NSString *)bodyError;
- (NSString *)emptyListTitle;
- (NSString *)emptyListDetail;
- (int)attachmentStateAtIndex:(NSUInteger)index;
- (NSString *)countText;
// Actions
- (void)selectSourceWithId:(NSString *)sid;
- (void)selectRowAtIndex:(NSUInteger)index;
- (void)openRowAtIndex:(NSUInteger)index;
- (void)toggleStarAtIndex:(NSUInteger)index;
- (void)loadMore;
- (void)openAttachmentAtIndex:(NSUInteger)index;
- (void)layoutAll;
- (void)composeMessage:(id)sender;
- (void)replyToMessage:(id)sender;
- (void)replyAllToMessage:(id)sender;
- (void)forwardMessage:(id)sender;
- (void)toggleRead:(id)sender;
- (void)toggleStar:(id)sender;
- (void)keepOnDesktop:(id)sender;
- (void)summarizeMessage:(id)sender;
- (void)endSummary;
- (NSString *)messageKey;
- (BOOL)canSummarize;
- (void)selectNextMessage:(id)sender;
- (void)selectPreviousMessage:(id)sender;
- (void)refreshMail:(id)sender;
- (void)focusSearch:(id)sender;
- (void)clearSearch:(id)sender;
- (CGFloat)listHeaderHeight;
- (void)showSearchPopover;
- (void)hideSearchPopover;
- (void)handleWindowMouseDown:(NSEvent *)event;
- (void)searchSetScopeAll:(NSNumber *)useAll;
- (void)searchClearScope;
- (void)searchInsertPrefix:(NSString *)prefix;
- (void)searchToggleFlag:(NSArray *)pair;
- (void)searchApplyDateToken:(NSDictionary *)tok;
- (void)searchApplySuggestion:(NSDictionary *)sug;
- (void)searchRemoveTokenAtIndex:(NSNumber *)index;
- (void)searchCycleTokenAtIndex:(NSNumber *)index;
- (void)recordKnownSenders:(NSArray *)list;
- (BOOL)canSwitchSearchScope;
- (void)runSearchForce:(BOOL)force;
- (void)showMailboxes:(id)sender;
- (void)showMessages:(id)sender;
- (void)navigateBack:(id)sender;
- (void)focusReader:(id)sender;
- (void)openLocalMail:(id)sender;
- (void)openAccountSettings:(id)sender;
- (BOOL)selectedDraftIsSending;
- (void)editDraft:(id)sender;
- (void)discardDraft:(id)sender;
- (void)dismissBanner:(id)sender;
- (void)pageBody:(id)sender;
- (BOOL)handleKey:(NSEvent *)event;
- (BOOL)handleWheel:(NSEvent *)event;
- (void)showHTML:(id)sender;
- (void)showText:(id)sender;
- (void)readingSettings:(id)sender;
- (void)changePictures:(NSButton *)sender;
- (void)launchLink:(NSString *)address;
- (void)startLayout;
- (void)clearLayout;
- (BOOL)handlePanelKey:(NSEvent *)event;
- (void)composerClosed:(LMComposer *)composer;
- (void)sendFromComposer:(LMComposer *)composer source:(NSString *)sid message:(NSDictionary *)message;
- (void)probeAccount:(NSString *)account source:(NSString *)sid token:(NSString *)token;
- (NSArray *)senderSources;
- (NSString *)defaultSenderSourceId;
- (void)draftsChanged;
- (void)showDraftList:(NSArray *)list;
- (BOOL)storeDraft:(NSDictionary *)draft;
- (BOOL)forgetDraft:(NSString *)identifier;
- (void)showBanner:(NSString *)text kind:(int)kind;
- (BOOL)discardLocal:(NSDictionary *)draft;
- (void)undoDiscard:(id)sender;
- (void)showMail:(id)sender;
- (void)checkSent:(NSString *)sid;
- (BOOL)prepareQuit;
- (void)showOutbox:(id)sender;
- (BOOL)openMailtoURLs:(NSArray *)urls;
- (void)flushPendingMailto;
- (NSDictionary *)openMessage:(NSString *)identifier folder:(NSString *)folder query:(NSString *)subject;
- (void)forgetWantedMessage;
- (NSDictionary *)findWantedMessage;
- (BOOL)openLocalMailWithArguments:(NSArray *)extra;
@end

#import "LMSearch.inc"

// ============================================================================
// LMSidebarView: accounts and mailboxes
// ============================================================================

@interface LMSidebarView : LMRowList {
    LMMailController *controller;
    NSMutableArray *items, *folders;
    CGFloat contentHeight;
    NSUInteger pressedFolder;
    LMSpring pressWash;
    NSTimeInterval pressReq;
}
- (id)initWithController:(LMMailController *)c;
- (void)reloadItems;
- (CGFloat)contentHeight;
@end

@implementation LMSidebarView
- (id)initWithController:(LMMailController *)c {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, kSidebarW, 200)])) return nil;
    controller = c;
    pressedFolder = NSNotFound;
    items = [NSMutableArray new]; folders = [NSMutableArray new];
    [self setTracksHoveredRow:YES];
    return self;
}
- (void)dealloc { [items release]; [folders release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (CGFloat)contentHeight { return contentHeight; }

- (void)reloadItems {
    [items removeAllObjects]; [folders removeAllObjects];
    CGFloat y = 12, w = NSWidth([self frame]);
    BOOL first = YES;
    for (NSDictionary *item in [controller sidebarItems]) {
        BOOL header = [[item objectForKey:@"header"] boolValue];
        if (header && !first) y += 10;
        CGFloat h = header ? 28 : ceil(LMSizeRow*MailScale());
        NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithDictionary:item];
        [entry setObject:[NSValue valueWithRect:NSMakeRect(0, y, w, h)] forKey:@"rect"];
        if (!header) {
            [entry setObject:[NSNumber numberWithUnsignedInteger:[folders count]] forKey:@"index"];
            [folders addObject:entry];
        }
        [items addObject:entry];
        y += h;
        first = NO;
    }
    [self publishRows:[folders valueForKey:@"source"] selected:[controller selectedSourceId]];
    contentHeight = y + 12;
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    CGFloat w = NSWidth([self bounds]);
    if (LMSpringAdvance(&pressWash, LMMotionNow())) LMRequestFrame(self, &pressReq);
    NSUInteger selIdx = [[rowSelection indexes] firstIndex];
    if (selIdx < [folders count]) {
        NSRect sr = [[[folders objectAtIndex:selIdx] objectForKey:@"rect"] rectValue];
        if (!NSIntersectsRect(sr, dirty)) [self drawSelectionForRow:selIdx inRect:NSInsetRect(sr, 6, 2)];
    }
    for (NSDictionary *item in items) {
        NSRect r = [[item objectForKey:@"rect"] rectValue];
        if (!NSIntersectsRect(r, dirty)) continue;
        if ([[item objectForKey:@"header"] boolValue]) {
            LMLabel([[item objectForKey:@"title"] uppercaseString], 20, NSMinY(r) + 9, w - 40, 10.5, YES, kMutedLight);
            continue;
        }
        NSUInteger idx = [[item objectForKey:@"index"] unsignedIntegerValue];
        BOOL selected = [[item objectForKey:@"selected"] boolValue];
        CGFloat mid = NSMidY(r);
        NSRect rowBox = NSInsetRect(r, 6, 2);
        [self drawSelectionForRow:idx inRect:rowBox];
        if (idx == pressedFolder && pressWash.value > 0.001) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:pressWash.value] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:rowBox xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
        }
        int fg = kInk;
        BOOL rtl = MailRTL(self);
        LMDrawGlyphColor((LMGlyph)[[item objectForKey:@"glyph"] intValue], rtl ? w - 32 : 16, mid - 8,
                         LMRawColor(selected ? p.accentText : p.mutedStrong), 1.5);
        NSUInteger badge = [[item objectForKey:@"badge"] unsignedIntegerValue];
        if (badge) LMLabelRight(badge > 99 ? @"99+" : [[item objectForKey:@"badge"] stringValue],
                                 rtl ? 48 : w - 16, mid - 8, 36, LMTypeCaptionSize, YES, kBlueDark);
        CGFloat size = (w < 200 ? 12 : LMTypeLabelSize) * MailScale();
        if (rtl) LMLabelRight([item objectForKey:@"title"], w - 40, mid - ceil(size * .65), w - 92, size, selected, fg);
        else LMLabel([item objectForKey:@"title"], 40, mid - ceil(size * .65), w - 80, size, selected, fg);
    }
}

- (NSString *)accessibilityLabel { return @"Folders"; }
- (NSRect)rectForRow:(NSUInteger)i { return [[[folders objectAtIndex:i] objectForKey:@"rect"] rectValue]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    NSDictionary *item = [folders objectAtIndex:i];
    NSNumber *count = [item objectForKey:@"badge"];
    return [NSString stringWithFormat:@"%@, %@%@",[item objectForKey:@"account"] ?: @"On this computer",
        [item objectForKey:@"title"], count ? [NSString stringWithFormat:@", %@",count] : @""];
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i >= [folders count]) return NO;
    [controller forgetWantedMessage];
    [controller selectSourceWithId:[[folders objectAtIndex:i] objectForKey:@"source"]];
    if ([controller layoutMode] == 0) [[self window] makeFirstResponder:self];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i]) return NO;
    [controller showMessages:nil];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSDictionary *item in items) {
        if ([[item objectForKey:@"header"] boolValue]) continue;
        if (NSPointInRect(p, [[item objectForKey:@"rect"] rectValue])) {
            pressedFolder = [[item objectForKey:@"index"] unsignedIntegerValue];
            LMSpringTargetSpec(&pressWash, LMOpacityPressed, LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
            [self setNeedsDisplay:YES];
            return;
        }
    }
}
- (void)mouseDragged:(NSEvent *)event {
    if (pressedFolder >= [folders count]) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    BOOL inside = NSPointInRect(p, [self rectForRow:pressedFolder]);
    LMSpringTargetSpec(&pressWash, inside ? LMOpacityPressed : 0.0, LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
    [self setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)event {
    if (pressedFolder >= [folders count]) return;
    NSUInteger idx = pressedFolder;
    pressedFolder = NSNotFound;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    LMSpringTargetSpec(&pressWash, 0.0, LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
    [self setNeedsDisplay:YES];
    if (NSPointInRect(p, [self rectForRow:idx])) {
        [controller forgetWantedMessage];
        [controller selectSourceWithId:[[folders objectAtIndex:idx] objectForKey:@"source"]];
    }
}
@end

// ============================================================================
// LMListView: paged message list
// ============================================================================

@interface LMListView : LMRowList {
    LMMailController *controller;
    NSUInteger pressedRow;
    LMSpring pressWash;
    NSTimeInterval pressReq;
    NSString *poppedRowId;
    LMSpring starPop;
    NSTimeInterval starPopReq;
}
- (id)initWithController:(LMMailController *)c;
- (CGFloat)contentHeight;
- (NSRect)rectForRow:(NSUInteger)index;
- (void)triggerStarPopForRowId:(NSString *)rid;
@end

@implementation LMListView
- (id)initWithController:(LMMailController *)c {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 360, 200)])) return nil;
    controller = c;
    pressedRow = NSNotFound;
    [self setTracksHoveredRow:YES];
    return self;
}
- (void)dealloc {
    [poppedRowId release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (BOOL)needsPanelToBecomeKey { return NO; }

- (void)triggerStarPopForRowId:(NSString *)rid {
    [poppedRowId release];
    poppedRowId = [rid copy];
    if (![rid length] || LMReducedMotion()) {
        starPop = (LMSpring){0};
    } else {
        starPop.value = 1.0;
        starPop.velocity = 6.0;
        LMSpringTargetSpec(&starPop, 0.0, LMMotionNow(), LMSpringSpatialFast, NO);
    }
    [self setNeedsDisplay:YES];
}

- (CGFloat)contentHeight {
    NSUInteger n = [[controller listRows] count];
    return n * kRowH + ((n && ([controller hasMoreRows] || [controller isLoadingMore])) ? kMoreH : (n ? 40 : 0));
}
- (NSRect)rectForRow:(NSUInteger)index { return NSMakeRect(0, index * kRowH, NSWidth([self bounds]), kRowH); }

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSArray *rows = [controller listRows];
    CGFloat w = NSWidth([self bounds]);
    CGFloat scale = MailScale();
    NSString *kind = [controller sourceKind];
    BOOL sentLike = [kind isEqualToString:@"sent"] || [kind isEqualToString:@"drafts"];
    BOOL canWrite = [controller canWriteCurrentSource];
    BOOL keyWin = [[self window] isKeyWindow];

    if (LMSpringAdvance(&pressWash, LMMotionNow())) LMRequestFrame(self, &pressReq);
    if (LMSpringAdvance(&starPop, LMMotionNow())) LMRequestFrame(self, &starPopReq);

    NSUInteger first = (NSUInteger)MAX(0, floor(NSMinY(dirty) / kRowH));
    NSUInteger last = MIN([rows count], (NSUInteger)ceil(NSMaxY(dirty) / kRowH) + 1);
    NSUInteger selectedIdx = [[rowSelection indexes] firstIndex];
    if (selectedIdx != NSNotFound && (selectedIdx < first || selectedIdx >= last) && selectedIdx < [rows count]) {
        CGFloat sy = selectedIdx * kRowH;
        [self drawSelectionForRow:selectedIdx inRect:NSMakeRect(5, sy + 2, w - 10, kRowH - 4)];
    }
    for (NSUInteger i = first; i < last; i++) {
        NSDictionary *row = [rows objectAtIndex:i];
        NSString *rid = LMailString([row objectForKey:@"id"]);
        CGFloat y = i * kRowH;
        BOOL unread = LMailBool([row objectForKey:@"unread"]), star = LMailBool([row objectForKey:@"star"]);
        BOOL draft = LMailBool([row objectForKey:@"draft"]);
        BOOL rowSelected = [[rowSelection indexes] containsIndex:i];
        NSRect card = NSMakeRect(5, y + 2, w - 10, kRowH - 4);
        [self drawSelectionForRow:i inRect:card];
        if (i == pressedRow && pressWash.value > 0.001) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:pressWash.value] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:card xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
        }
        unsigned rowSurface = rowSelected ? LMSelectionOnSurface(&p, p.windowBg, keyWin) : p.windowBg;
        BOOL rtl = MailRTL(self);
        if (unread) LMFill(NSMakeRect(rtl ? w - 19 : 11, y + 16 * scale, 8, 8), kBlue, 4);
        NSString *who = LMailDisplayName(LMailString([row objectForKey:@"subtitle"]));
        if (sentLike && [who length]) who = [@"To " stringByAppendingString:who];
        CGFloat x = 26, right = w - 14;
        NSString *date = LMailString([row objectForKey:@"date"]);
        CGFloat dateW = MIN(w * .34, LMTextWidth(date, LMTypeCaptionSize * scale, NO));
        if (rtl) LMLabel(date, 14, y + 9 * scale, dateW + 2, LMTypeCaptionSize * scale, NO, unread ? kBlue : kMuted);
        else LMLabelRight(date, right, y + 9 * scale, dateW + 2, LMTypeCaptionSize * scale, NO, unread ? kBlue : kMuted);
        if (rtl) LMLabelRight([who length] ? who : @"Unknown sender", w - x, y + 7 * scale, right - dateW - x - 8, LMTypeLabelSize * scale, unread, kInk);
        else LMLabel([who length] ? who : @"Unknown sender", x, y + 7 * scale, right - dateW - x - 8, LMTypeLabelSize * scale, unread, kInk);

        BOOL showStar = star || (canWrite && !LMailBool([row objectForKey:@"restricted"]) && lmHoverRow == i && keyWin);
        NSString *subject = LMailCollapse(LMailString([row objectForKey:@"title"]));
        if (rtl) LMLabelRight([subject length] ? subject : @"(No subject)", w - x, y + 27 * scale, right - x - (showStar ? 24 : 0), 13 * scale, NO, kInk);
        else LMLabel([subject length] ? subject : @"(No subject)", x, y + 27 * scale, right - x - (showStar ? 24 : 0), 13 * scale, NO, kInk);
        if (showStar) {
            CGFloat pop = (poppedRowId && [poppedRowId isEqualToString:rid] && !LMReducedMotion()) ? (0.24 * starPop.value) : 0.0;
            CGFloat side = 15.5 * scale * MAX(0.80, MIN(1.30, 1.0 + pop));
            NSRect slot = NSMakeRect(rtl ? 14 : right - 16 * scale, y + 27.5 * scale, 16 * scale, 16 * scale);
            NSRect starBox = NSMakeRect(NSMidX(slot) - side / 2.0, NSMidY(slot) - side / 2.0, side, side);
            LMDrawStar(starBox, star, p, rowSurface);
        }
        NSString *preview = LMailCollapse(LMailString([row objectForKey:@"preview"]));
        if (rtl) LMLabelRight(preview, w - x, y + 46 * scale, right - x, LMTypeCaptionSize * scale, NO, draft ? kBlueDark : kMuted);
        else LMLabel(preview, x, y + 46 * scale, right - x, LMTypeCaptionSize * scale, NO, draft ? kBlueDark : kMuted);
        if (!rowSelected) LMLine(x, y + kRowH - 0.5, w, y + kRowH - 0.5, kHair, 1.0);
    }
    NSUInteger n = [rows count];
    CGFloat footY = n * kRowH;
    if (n && NSMaxY(dirty) > footY) {
        if ([controller hasMoreRows] || [controller isLoadingMore]) {
            NSString *t = [controller isLoadingMore] ? @"Loading…" : @"Load more messages";
            CGFloat tw = LMTextWidth(t, 12.5, YES);
            if (![controller isLoadingMore]) LMFill(NSMakeRect((w - tw - 32) / 2.0, footY + 12, tw + 32, 30), kWhite, 15);
            LMLabel(t, (w - tw) / 2.0, footY + 19, tw + 6, 12.5, YES, [controller isLoadingMore] ? kMutedLight : kBlue);
        } else {
            NSString *t = [controller countText];
            LMLabel(t, (w - LMTextWidth(t, 11.5, NO)) / 2.0, footY + 12, w, 11.5, NO, kMutedLight);
        }
    }
}

- (NSString *)accessibilityLabel { return [controller sourceTitle]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    NSDictionary *r = [[controller listRows] objectAtIndex:i];
    return [NSString stringWithFormat:@"%@%@%@, %@, %@, %@",
        LMailBool([r objectForKey:@"unread"]) ? @"Unread, " : @"",
        LMailBool([r objectForKey:@"star"]) ? @"Starred, " : @"",
        [r objectForKey:@"subtitle"],[r objectForKey:@"title"],[r objectForKey:@"date"],
        LMailString([r objectForKey:@"preview"])];
}
- (BOOL)selectRow:(NSUInteger)i { [controller selectRowAtIndex:i]; return YES; }
- (BOOL)activateRow:(NSUInteger)i { [controller openRowAtIndex:i]; return YES; }
- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSArray *rows = [controller listRows];
    NSUInteger index = (NSUInteger)MAX(0, floor(p.y / kRowH));
    if (index >= [rows count]) {
        if ([rows count] && [controller hasMoreRows]) [controller loadMore];
        return;
    }
    NSDictionary *row = [rows objectAtIndex:index];
    CGFloat w = NSWidth([self bounds]), y = p.y - index * kRowH;
    BOOL canToggleStar = LMailBool([row objectForKey:@"star"]) ||
        ([controller canWriteCurrentSource] && !LMailBool([row objectForKey:@"restricted"]) && lmHoverRow == index);
    if (canToggleStar && (MailRTL(self) ? p.x < 40 : p.x > w - 40) && y > 24 * MailScale() && y < 52 * MailScale()) {
        [controller toggleStarAtIndex:index];
        return;
    }
    pressedRow = index;
    LMSpringTargetSpec(&pressWash, LMOpacityPressed, LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
    [self setNeedsDisplay:YES];
    [controller selectRowAtIndex:index];
    if ([controller layoutMode] == 2 || [event clickCount] >= 2) [controller openRowAtIndex:index];
}
- (void)mouseUp:(NSEvent *)event {
    if (pressedRow != NSNotFound) {
        pressedRow = NSNotFound;
        LMSpringTargetSpec(&pressWash, 0.0, LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
        [self setNeedsDisplay:YES];
    }
}
@end

// ============================================================================
// LMReaderHeader: subject, sender and attachments of the open message
// ============================================================================

@interface LMReaderHeader : NSView {
    LMMailController *controller;
    NSArray *subjectLines;
    NSMutableArray *chips;
    CGFloat pad, laidOutWidth;
    NSString *chipOwner;
    NSRect avatarRect;
    CGFloat nameY, noteY;
}
- (id)initWithController:(LMMailController *)c;
- (CGFloat)relayoutForWidth:(CGFloat)width;
@end

@implementation LMReaderHeader
- (id)initWithController:(LMMailController *)c {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    controller = c;
    chips = [[NSMutableArray alloc] init];
    return self;
}
- (void)dealloc { [chipOwner release]; [subjectLines release]; [chips release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }

- (CGFloat)relayoutForWidth:(CGFloat)width {
    NSDictionary *row = [controller selectedRow];
    laidOutWidth = width;
    NSString *owner = [NSString stringWithFormat:@"%@/%@/%@",[controller selectedSourceId],
        [controller selectedRowId],[row objectForKey:@"attachments"]];
    if (![chipOwner isEqual:owner]) {
        [self scrollPoint:NSZeroPoint];
        [chipOwner release]; chipOwner = [owner copy];
        for (NSView *button in [NSArray arrayWithArray:[self subviews]]) [button removeFromSuperview];
    }
    [chips removeAllObjects];
    [subjectLines release];
    subjectLines = nil;
    if (!row) return 0;
    pad = width >= 640 ? 28 : 18;
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(20*MailScale(), YES) forKey:NSFontAttributeName];
    NSString *subject = LMailCollapse(LMailString([row objectForKey:@"title"]));
    subjectLines = [LMWrap([subject length] ? subject : @"(No subject)", width - pad * 2, attrs, 2) retain];
    CGFloat scale = MailScale();
    CGFloat y = 20 + [subjectLines count] * 27*scale + 8;
    avatarRect = NSMakeRect(MailRTL(self) ? width-pad-42 : pad, y, 42, 42);
    nameY = y + 2;
    noteY = y + 22*scale;
    y += 42*scale + 16;
    NSArray *atts = [row objectForKey:@"attachments"];
    if ([atts isKindOfClass:[NSArray class]] && [atts count]) {
        CGFloat x = pad, rowTop = y;
        NSUInteger index = 0;
        NSDictionary *chipAttrs = [NSDictionary dictionaryWithObject:LMFont(12.5, NO) forKey:NSFontAttributeName];
        for (NSDictionary *att in atts) {
            NSString *name = LMailString([att objectForKey:@"name"]);
            NSString *size = LMailSize(LMailNumber([att objectForKey:@"size"]));
            CGFloat nameW = MIN(220, [name sizeWithAttributes:chipAttrs].width);
            CGFloat extra = 74 + LMTextWidth(size, 11.5, NO);
            nameW = MAX(1,MIN(nameW,width-2*pad-extra));
            CGFloat w = nameW + extra;
            if (x > pad && x + w > width - pad) { x = pad; rowTop += 38; }
            [chips addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [NSValue valueWithRect:NSMakeRect(x, rowTop, w, 30)], @"rect", name, @"name", size, @"size",
                [NSNumber numberWithDouble:nameW], @"nameW", [NSNumber numberWithUnsignedInteger:index], @"index", nil]];
            if (index == [[self subviews] count]) {
                LMBarButton *button = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
                [button setTitle:@""]; [button setTag:index];
                [button setToolTip:[NSString stringWithFormat:@"Save %@ to Downloads, %@",name,size]];
                [button setTarget:self]; [button setAction:@selector(saveChip:)];
                [self addSubview:button];
            }
            LMBarButton *button = [[self subviews] objectAtIndex:index];
            // Once it is saved, choosing it again opens that copy.
            [button setToolTip:[controller attachmentStateAtIndex:index] == 2
                ? [NSString stringWithFormat:@"Open %@",name]
                : [NSString stringWithFormat:@"Save %@ to Downloads, %@",name,size]];
            [button configure:[button toolTip] label:@"" selected:NO palette:LMPaletteCurrent()];
            [button setFrame:NSMakeRect(x,rowTop,w,30)];
            x += w + 8;
            index++;
        }
        y = rowTop + 30 + 14;
    }
    if (LMailBool([row objectForKey:@"restricted"])) y += 26;
    return y + 4;
}

- (void)drawRect:(NSRect)dirty {
    NSDictionary *row = [controller selectedRow];
    if (!row) return;
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    LMFill([self bounds], kWhite, 0);
    CGFloat y = 20;
    BOOL rtl = MailRTL(self);
    CGFloat scale = MailScale();
    for (NSString *line in subjectLines) {
        if (rtl) LMLabelRight(line,w-pad,y,w-2*pad,20*scale,YES,kInk);
        else LMLabel(line,pad,y,w-2*pad,20*scale,YES,kInk);
        y += 27*scale;
    }
    NSString *kind = [controller sourceKind];
    BOOL sentLike = [kind isEqualToString:@"sent"] || [controller isDraftView];
    NSString *sender = LMailString([row objectForKey:@"subtitle"]);
    NSString *name = LMailDisplayName(sender);
    LMDrawPersonAvatar([name length] ? name : LMailString([row objectForKey:@"address"]), nil, avatarRect);
    NSString *date = LMailString([row objectForKey:@"date"]);
    CGFloat dateW = LMTextWidth(date, 12, NO);
    if (rtl) LMLabel(date,pad,nameY+1,dateW+2,12,NO,kMutedLight);
    else LMLabelRight(date, w - pad, nameY + 1, 160, 12, NO, kMutedLight);
    NSString *address = LMailString([row objectForKey:@"address"]);
    NSString *identity = sentLike ? [@"To: " stringByAppendingString:([name length] ? name : @"No recipient")] : ([name length] ? name : address);
    CGFloat space = w-pad*2-54-dateW-12;
    if (rtl) LMLabelRight(identity,w-pad-54,nameY,space,14.5*scale,YES,kInk);
    else LMLabel(identity,pad+54,nameY,space,14.5*scale,YES,kInk);
    NSString *note = sentLike ? address : ([name isEqualToString:address] ? @"" : address);
    if ([note length]) LMLabel(note,rtl ? pad : pad+54,noteY,w-pad*2-54,12.5*scale,NO,kMuted);
    for (NSDictionary *chip in chips) {
        NSRect r = [[chip objectForKey:@"rect"] rectValue];
        int state = [controller attachmentStateAtIndex:[[chip objectForKey:@"index"] unsignedIntegerValue]];
        LMFill(r, state == 2 ? kGreen : kHairStrong, 8);
        LMFill(NSInsetRect(r, 1, 1), state == 2 ? kGreenSoft : kChipBg, 7);
        LMDrawGlyph(state == 2 ? LMGCheck : LMGClip, NSMinX(r) + 12, NSMinY(r) + 7, state == 2 ? kGreen : kMuted, 1.4);
        CGFloat nameW = [[chip objectForKey:@"nameW"] doubleValue];
        LMLabel([chip objectForKey:@"name"], NSMinX(r) + 36, NSMinY(r) + 7.5, nameW, 12.5, NO, kInk);
        NSString *sz = state == 1 ? @"Saving…" : [chip objectForKey:@"size"];
        LMLabel(sz, NSMinX(r) + 36 + nameW + 8, NSMinY(r) + 8.5, 80, 11.5, NO, kMutedLight);
        LMDrawGlyph(LMGDownload, NSMaxX(r) - 26, NSMinY(r) + 7, kMuted, 1.3);
    }
    if (LMailBool([row objectForKey:@"restricted"])) {
        LMDrawGlyph(LMGLock, pad - 2, h - 33, kMutedLight, 1.3);
        LMLabel(@"This message is read-only.", pad + 20, h - 31, w - pad * 2, 12, NO, kMutedLight);
    }
    LMLine(0, h - 0.5, w, h - 0.5, kHair, 1.0);
}

- (void)saveChip:(NSButton *)button { [controller openAttachmentAtIndex:[button tag]]; }
- (NSString *)accessibilityLabel {
    NSDictionary *r = [controller selectedRow];
    return [NSString stringWithFormat:@"%@, %@",[r objectForKey:@"title"],[r objectForKey:@"subtitle"]];
}
@end

// Forwards list shortcuts typed while the message text has focus.
@interface LMBodyText : NSTextView {
    id<LMMailReadingZoom> zoomController;
    NSAttributedString *readingText;
    CGFloat readingScale, pinchScale;
    LMTextAnchor pinchAnchor;
}
- (void)setZoomController:(id<LMMailReadingZoom>)owner;
- (void)setReadingText:(NSAttributedString *)text scale:(CGFloat)scale;
- (void)layoutForReadingWidth:(CGFloat)width;
- (NSPoint)keyboardZoomPoint;
@end
@implementation LMBodyText
- (void)dealloc {
    [readingText release];
    [super dealloc];
}
- (void)setZoomController:(id<LMMailReadingZoom>)owner { zoomController = owner; }

- (void)layoutForReadingWidth:(CGFloat)width {
    NSFont *font = LMFont(LMTypeBodySize * MailScale() * (readingScale ?: 1), NO);
    CGFloat measure = LMReadingWidth(width, font, LMReadingSample) + 56;
    CGFloat margin = MAX(0, floor((width - measure) / 2));
    [self setMinSize:NSMakeSize(1, 0)];
    [self setFrameSize:NSMakeSize(width, NSHeight([self frame]))];
    [self setTextContainerInset:NSMakeSize(24 + margin, 18)];
}

- (void)applyReadingTypography {
    NSTextStorage *storage = [self textStorage];
    NSUInteger length = [readingText length];
    [storage beginEditing];
    for (NSUInteger start = 0; start < length;) {
        NSRange run;
        NSFont *font = [readingText attribute:NSFontAttributeName atIndex:start effectiveRange:&run];
        if (font) [storage addAttribute:NSFontAttributeName
            value:readingScale == 1 ? font : LMFont([font pointSize] * readingScale, NO) range:run];
        start = NSMaxRange(run);
    }
    for (NSUInteger start = 0; start < length;) {
        NSRange run;
        NSParagraphStyle *original = [readingText attribute:NSParagraphStyleAttributeName atIndex:start effectiveRange:&run];
        if (original) {
            NSMutableParagraphStyle *style = [original mutableCopy];
            [style setLineSpacing:[original lineSpacing] * readingScale];
            [style setFirstLineHeadIndent:[original firstLineHeadIndent] * readingScale];
            [style setHeadIndent:[original headIndent] * readingScale];
            [storage addAttribute:NSParagraphStyleAttributeName value:style range:run];
            [style release];
        }
        start = NSMaxRange(run);
    }
    [storage endEditing];
}

- (void)setReadingText:(NSAttributedString *)text scale:(CGFloat)scale {
    [readingText release];
    readingText = [text copy];
    readingScale = LMZoomTextScale(scale);
    pinchScale = 0;
    [[self textStorage] setAttributedString:readingText];
    if (readingScale != 1) [self applyReadingTypography];
}

- (CGFloat)lumenZoomScale {
    return [readingText length] && [zoomController canZoomMailReader] ? readingScale : 0;
}

- (NSPoint)keyboardZoomPoint {
    NSRect visible = [self visibleRect];
    NSRange selected = [self selectedRange];
    if (selected.length && selected.location < [[self string] length]) {
        NSLayoutManager *layout = [self layoutManager];
        NSRange glyph = [layout glyphRangeForCharacterRange:NSMakeRange(selected.location, 1) actualCharacterRange:NULL];
        NSRect rect = [layout boundingRectForGlyphRange:glyph inTextContainer:[self textContainer]];
        NSPoint origin = [self textContainerOrigin];
        rect = NSIntersectionRect(visible, NSOffsetRect(rect, origin.x, origin.y));
        if (!NSIsEmptyRect(rect)) return NSMakePoint(NSMidX(rect), NSMidY(rect));
    }
    return NSMakePoint(NSMidX(visible), NSMidY(visible));
}

- (void)lumenSetZoom:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase {
    LMScrollView *scroll = (LMScrollView *)[self enclosingScrollView];
    if (!scroll || ![readingText length]) return;
    if (![self lumenZoomScale]) {
        if (phase == LMZoomBegin || phase == LMZoomStep) return;
        phase = LMZoomCancel;
    }
    if (phase == LMZoomBegin) {
        pinchScale = readingScale;
        pinchAnchor = LMTextAnchorAtPoint(self, point);
        [scroll resetScroll];
        return;
    }
    BOOL gesture = phase != LMZoomStep;
    if (gesture && !pinchScale) return;
    if (phase == LMZoomCancel) scale = pinchScale;
    if (phase != LMZoomChange) pinchScale = 0;
    scale = LMZoomTextScale(scale);
    if (scale != readingScale) {
        [scroll resetScroll];
        LMTextAnchor anchor = gesture ? pinchAnchor : LMTextAnchorAtPoint(self, point);
        readingScale = scale;
        [self applyReadingTypography];
        [self layoutForReadingWidth:MAX(1, [scroll contentSize].width)];
        LMTextRestore(self, &anchor);
    }
    [zoomController readingZoomChanged:readingScale persist:phase == LMZoomEnd || phase == LMZoomStep];
}

- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    NSUInteger mods = [event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask);
    unichar c = [chars length] == 1 ? [chars characterAtIndex:0] : 0;
    BOOL scrolling = c == ' ' || c == NSPageUpFunctionKey || c == NSPageDownFunctionKey || c == NSHomeFunctionKey || c == NSEndFunctionKey;
    if (!mods && c && !scrolling) { [[self window] keyDown:event]; return; }
    [super keyDown:event];
}
@end

// ============================================================================
// LMSurface: header strip, banner, panes and empty states
// ============================================================================

static CGFloat LMHeaderHeight(void) { return LMHeaderClass() ? kHeaderDesktopH : kHeaderStandaloneH; }

static void LMDrawBigGlyph(LMGlyph g, CGFloat cx, CGFloat cy, int hex) {
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *t = [NSAffineTransform transform];
    [t translateXBy:cx - 20 yBy:cy - 20];
    [t scaleBy:2.5];
    [t concat];
    LMDrawGlyphColor(g, 0, 0, LMColor(hex), 1.1);
    [NSGraphicsContext restoreGraphicsState];
}

// Draws a centered empty state and returns the y just below its text.
static CGFloat LMDrawEmpty(NSRect r, LMGlyph glyph, NSString *title, NSString *detail) {
    CGFloat cx = NSMidX(r), y = NSMinY(r) + MAX(30, NSHeight(r) * 0.30);
    LMFill(NSMakeRect(cx - 38, y, 76, 76), kChipBg, 38);
    LMDrawBigGlyph(glyph, cx, y + 38, kMutedLight);
    y += 98;
    CGFloat tw = LMTextWidth(title, 15, YES);
    LMLabel(title, cx - tw / 2.0, y, tw + 8, 15, YES, kInk);
    y += 26;
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(12.5, NO) forKey:NSFontAttributeName];
    for (NSString *line in LMWrap(detail, MIN(300, NSWidth(r) - 40), attrs, 3)) {
        CGFloat w = LMTextWidth(line, 12.5, NO);
        LMLabel(line, cx - w / 2.0, y, w + 8, 12.5, NO, kMuted);
        y += 19;
    }
    return y + 8;
}

static BOOL LMPreferHTML(void) {
    return ![[NSUserDefaults standardUserDefaults] boolForKey:@"LumenMailPlainText"];
}

static BOOL LMAutoPictures(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenMailRemotePictures"];
}

static BOOL LMDirectLinks(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenMailDirectLinks"];
}

static void LMSetDirectLinks(BOOL direct) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setBool:direct forKey:@"LumenMailDirectLinks"];
    [defaults synchronize];
    LMTrace(@"Mail links: %@", direct ? @"direct" : @"ask");
}

// A window-local sheet above the reader. It never shifts the message or
// replaces another notification, and holds only the link actually clicked.
@interface LMLinkSheet : NSView {
    LMMailController *controller;
    LMPill *cancel, *always, *open;
    NSString *link, *destination;
    NSRect card;
    NSInteger choice;
    BOOL failed;
}
- (id)initWithController:(LMMailController *)owner;
- (void)present:(NSString *)address failed:(BOOL)error;
- (void)dismiss;
- (void)update;
- (void)handleKey:(NSEvent *)event;
@end

@implementation LMLinkSheet
- (NSString *)accessibilityRole { return NSAccessibilitySheetRole; }
- (NSString *)accessibilityLabel { return [NSString stringWithFormat:@"Open in browser? %@",destination ?: @""]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (id)initWithController:(LMMailController *)owner {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    controller = owner;
    cancel = [[[LMPill alloc] initWithTitle:@"Cancel" style:LMPillSecondary glyph:LMGNone target:self action:@selector(chosen:)] autorelease];
    always = [[[LMPill alloc] initWithTitle:@"Always Open" style:LMPillSecondary glyph:LMGNone target:self action:@selector(chosen:)] autorelease];
    open = [[[LMPill alloc] initWithTitle:@"Open Once" style:LMPillPrimary glyph:LMGNone target:self action:@selector(chosen:)] autorelease];
    [self addSubview:cancel]; [self addSubview:always]; [self addSubview:open];
    [self setHidden:YES];
    return self;
}
- (void)dealloc {
    [link release]; [destination release]; [super dealloc];
}
- (void)present:(NSString *)address failed:(BOOL)error {
    if (link) return;
    failed = error;
    [always setHidden:failed];
    [open setTitle:failed ? @"Try Again" : @"Open Once"];
    link = [address copy];
    NSURL *url = [NSURL URLWithString:address];
    NSString *port = [url port] ? [NSString stringWithFormat:@":%@",[url port]] : @"";
    destination = [[NSString alloc] initWithFormat:@"%@://%@%@",[url scheme],[url host],port];
    choice = 2;
    [self update];
    [self setHidden:NO];
    LMWindowRefreshOccludedTracking([self window]);
    [[self window] makeFirstResponder:self];
    LMTrace(@"Mail link: %@", failed ? @"failed" : @"asking");
}
- (void)dismiss {
    if (!link) return;
    [self setHidden:YES];
    [controller focusReader:nil];
    [link release]; link = nil;
    [destination release]; destination = nil;
    LMTrace(@"Mail link: closed");
}
- (void)chosen:(id)sender {
    if (!link) return;
    NSString *address = [[link retain] autorelease];
    [self dismiss];
    if (sender == always) LMSetDirectLinks(YES);
    if (sender != cancel) [controller launchLink:address];
}
- (void)handleKey:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    if ([key length] != 1) return;
    unichar c = [key characterAtIndex:0];
    if (c == 27) [self chosen:cancel];
    else if (c == '\r' || c == ' ' || c == '\n') {
        if (![event isARepeat]) [self chosen:choice == 0 ? cancel : choice == 1 ? always : open];
    } else if (c == '\t' || c == NSBackTabCharacter || c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey) {
        BOOL back = ([event modifierFlags] & NSShiftKeyMask) || c == NSLeftArrowFunctionKey || c == NSBackTabCharacter;
        choice = failed ? 2 - choice : (choice + (back ? 2 : 1)) % 3;
        [self update];
    }
}
- (void)update {
    CGFloat w = MIN(448,NSWidth([self bounds])-24);
    CGFloat x = floor((NSWidth([self bounds])-w)/2), y = LMHeaderHeight()+6;
    card = NSMakeRect(x,y,w,210);
    [cancel setFrame:NSMakeRect(x+20,y+156,78,34)];
    [always setFrame:NSMakeRect(x+w-240,y+(w < 360 ? 110 : 156),110,34)];
    [open setFrame:NSMakeRect(x+w-122,y+156,102,34)];
    if (w < 360) {
        [always setFrame:NSMakeRect(x+88,y+156,106,34)];
        [cancel setFrame:NSMakeRect(x+6,y+156,78,34)];
        [open setFrame:NSMakeRect(x+198,y+156,w-204,34)];
    }
    [cancel setStyle:choice == 0 ? LMPillPrimary : LMPillSecondary];
    [always setStyle:choice == 1 ? LMPillPrimary : LMPillSecondary];
    [open setStyle:choice == 2 ? LMPillPrimary : LMPillSecondary];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    [[NSColor colorWithCalibratedWhite:0 alpha:LMIsDark() ? LMOpacityScrimDark : LMOpacityScrimLight] set];
    NSRectFillUsingOperation([self bounds],NSCompositeSourceOver);
    CGFloat x = NSMinX(card), y = NSMinY(card), w = NSWidth(card);
    LMFill(card,kHairStrong,LMRadiusOverlay);
    LMFill(NSInsetRect(card,1,1),kWhite,LMRadiusOverlay-1);
    LMLabel(failed ? @"Couldn’t open the link" : @"Open in your browser?",x+21,y+18,w-42,18,YES,kInk);
    LMFill(NSMakeRect(x+20,y+53,w-40,36),kHeaderBg,8);
    LMDrawGlyph(LMGExternal,x+31,y+63,kMuted,1.5);
    // Preserve the domain suffix for long tracking hosts.
    NSString *shown = destination;
    if (LMTextWidth(shown,13,YES) > w-90) {
        NSUInteger start = [shown length];
        while (start) {
            NSUInteger next = [shown rangeOfComposedCharacterSequenceAtIndex:start-1].location;
            if (LMTextWidth([shown substringFromIndex:next],13,YES) >= w-108) break;
            start = next;
        }
        shown = [@"…" stringByAppendingString:[shown substringFromIndex:start]];
    }
    LMLabel(shown,x+56,y+62,w-90,13,YES,kInk);
    LMLabel(failed ? @"Check your default browser and try again." : @"Always Open skips this question for all senders.",x+21,y+102,w-42,12.5,NO,kMuted);
    if (!failed) LMLabel(@"You can change this in Reading Settings.",x+21,y+121,w-42,12.5,NO,kMuted);
}
- (BOOL)lumenBlocksScrollMomentum { return YES; }
- (void)mouseDown:(NSEvent *)event {}
- (void)rightMouseDown:(NSEvent *)event {}
- (void)otherMouseDown:(NSEvent *)event {}
- (void)scrollWheel:(NSEvent *)event {}
- (void)mouseMoved:(NSEvent *)event { (void)event; }
@end

@interface LMReadingPanel : NSView {
    LMMailController *controller;
    LMSegments *formatSegments, *linkSegments;
    LMPill *done;
    NSButton *pictures;
    NSRect card;
}
- (id)initWithController:(LMMailController *)owner;
- (void)update;
@end

@implementation LMReadingPanel
- (NSString *)accessibilityRole { return NSAccessibilitySheetRole; }
- (NSString *)accessibilityLabel { return @"Reading Settings"; }
- (BOOL)isFlipped { return YES; }
- (id)initWithController:(LMMailController *)owner {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    controller = owner;
    formatSegments = [[[LMSegments alloc] initWithFrame:NSMakeRect(0, 0, 280, 34)
        labels:[NSArray arrayWithObjects:@"HTML", @"Plain Text", nil]
        target:self action:@selector(formatChanged:)] autorelease];
    [formatSegments setSegmentFont:LMFont(12.5, NO)];
    done = [[[LMPill alloc] initWithTitle:@"Done" style:LMPillPrimary glyph:LMGNone target:owner action:@selector(readingSettings:)] autorelease];
    pictures = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [pictures setButtonType:NSSwitchButton];
    [pictures setTitle:@"Always show remote pictures"];
    [pictures setFont:LMFont(13, YES)];
    [pictures setTarget:owner];
    [pictures setAction:@selector(changePictures:)];
    linkSegments = [[[LMSegments alloc] initWithFrame:NSMakeRect(0, 0, 280, 34)
        labels:[NSArray arrayWithObjects:@"Ask First", @"Open Directly", nil]
        target:self action:@selector(changeLinks:)] autorelease];
    [linkSegments setSegmentFont:LMFont(12.5, NO)];
    [self addSubview:linkSegments];
    [self addSubview:formatSegments];
    [self addSubview:pictures];
    [self addSubview:done];
    return self;
}
- (void)formatChanged:(LMSegments *)sender {
    if ([sender selectedIndex] == 0) [controller showHTML:sender];
    else [controller showText:sender];
}
- (void)update {
    CGFloat x = MAX(10, NSWidth([self bounds]) - 384), y = LMHeaderHeight() + 6;
    CGFloat width = MIN(NSWidth([self bounds]) - 20, 370);
    card = NSMakeRect(x, y, width, 354);
    [linkSegments setFrame:NSMakeRect(x + 19, y + 300, width - 38, 34)];
    [linkSegments setSelectedIndex:LMDirectLinks() ? 1 : 0];
    [done setFrame:NSMakeRect(x + width - 82, y + 14, 64, 30)];
    [formatSegments setFrame:NSMakeRect(x + 19, y + 64, width - 38, 34)];
    [formatSegments setSelectedIndex:LMPreferHTML() ? 0 : 1];
    [pictures setFrame:NSMakeRect(x + 20, y + 147, width - 40, 26)];
    [pictures setEnabled:LMPreferHTML()];
    [pictures setState:LMPreferHTML() && LMAutoPictures() ? NSOnState : NSOffState];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    CGFloat x = NSMinX(card), y = NSMinY(card);
    [[NSColor colorWithCalibratedWhite:0 alpha:LMIsDark() ? 0.24 : 0.13] set];
    NSRectFillUsingOperation([self bounds], NSCompositeSourceOver);
    LMFill(card, kHairStrong, LMRadiusOverlay);
    LMFill(NSInsetRect(card, 1, 1), kWhite, LMRadiusOverlay - 1);
    LMLabel(@"Reading Settings", x + 19, y + 17, 250, 17, YES, kInk);
    LMLabel(LMPreferHTML() ? @"Use the original layout when available." : @"Show text only, without pictures or formatting.",
            x + 20, y + 108, 330, 12.5, NO, kMuted);
    LMLine(x + 20, y + 137, NSMaxX(card) - 20, y + 137, kHair, 1);
    LMLabel(LMPreferHTML() ? @"Applies to all senders across your accounts." : @"Plain text never loads pictures.",
            x + 21, y + 179, NSWidth(card) - 40, NSWidth(card) < 330 ? 11 : 12.5, NO, kMuted);
    LMLabel(@"Loading remote pictures can reveal your IP", x + 21, y + 197, NSWidth(card) - 40, NSWidth(card) < 330 ? 11 : 12.5, NO, kMuted);
    LMLabel(@"address and when you open a message.", x + 21, y + 215, NSWidth(card) - 40, NSWidth(card) < 330 ? 11 : 12.5, NO, kMuted);
    LMLine(x + 20, y + 248, NSMaxX(card) - 20, y + 248, kHair, 1);
    LMLabel(@"Links you click in Mail", x + 20, y + 265, 332, 13, YES, kInk);
}
- (void)changeLinks:(LMSegments *)sender {
    LMSetDirectLinks([sender selectedIndex] == 1);
    [self update];
}
- (BOOL)lumenBlocksScrollMomentum { return YES; }
- (void)mouseDown:(NSEvent *)event {
    if (!NSPointInRect([self convertPoint:[event locationInWindow] fromView:nil], card))
        [controller readingSettings:nil];
}
- (void)rightMouseDown:(NSEvent *)event {
    if (!NSPointInRect([self convertPoint:[event locationInWindow] fromView:nil], card))
        [controller readingSettings:nil];
}
- (void)otherMouseDown:(NSEvent *)event {
    if (!NSPointInRect([self convertPoint:[event locationInWindow] fromView:nil], card))
        [controller readingSettings:nil];
}
- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)mouseMoved:(NSEvent *)event { (void)event; }
@end

@interface LMSurface : NSView {
    LMMailController *controller;
}
- (id)initWithController:(LMMailController *)c;
@end

@implementation LMSurface
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    // Keep shared header controls and the app's mirrored columns together.
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenRightToLeft"] ?
        NSUserInterfaceLayoutDirectionRightToLeft : [super userInterfaceLayoutDirection];
}
- (id)initWithController:(LMMailController *)c {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 1280, 820)])) return nil;
    controller = c;
    return self;
}
- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b), hdrH = LMHeaderHeight();
    BOOL rtl = MailRTL(self);
    CGFloat subBarH = [controller isHeaderStacked] ? 44.0 : 0.0;
    LMFill(NSMakeRect(0, 0, w, hdrH + subBarH), kHeaderBg, 0);
    LMLine(0, hdrH - 0.5, w, hdrH - 0.5, kHair, 1.0);
    if (subBarH > 0) LMLine(0, hdrH + subBarH - 0.5, w, hdrH + subBarH - 0.5, kHair, 1.0);
    if (!LMHeaderClass()) {
        NSRect chip = LMLogicalRect(b, NSMakeRect(11, floor((hdrH - 26) / 2.0), 26, 26), rtl);
        [[LMRawColor(p.accentText) colorWithAlphaComponent:p.dark ? 0.14 : 0.11] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:chip xRadius:8 yRadius:8] fill];
        LMDrawGlyphColor(LMGMail, NSMinX(chip) + 5, NSMinY(chip) + 5, LMRawColor(p.accentText), 1.6);
        CGFloat titleW = ceil(LMTextWidth(@"Mail", LMTypeActionSize, YES)) + 2.0;
        NSRect titleBox = LMLogicalRect(b, NSMakeRect(LMHeaderLeadingInset(), floor((hdrH - 20) / 2.0), titleW, 20), rtl);
        LMDrawLabel(@"Mail", titleBox, LMFont(LMTypeActionSize, YES), LMRawColor(p.ink));
    }
    CGFloat topY = NSMaxY(b) - kBannerH;
    LMFill(NSMakeRect(0,topY,w,kBannerH),kHeaderBg,0);
    LMLine(0,topY,w,topY,kHair,1);
    NSString *banner = [controller bannerText];
    if ([banner length]) {
        int kind = [controller bannerKind];
        CGFloat dx = [controller bannerNudgeOffset];
        LMFill(NSMakeRect(0, topY, w, kBannerH), kind == 1 ? kRedSoft : (kind == 2 ? kGreenSoft : kBlueSoft), 0);
        LMLine(0, topY + kBannerH - 0.5, w, topY + kBannerH - 0.5, kind == 1 ? 0xf5c2c9 : (kind == 2 ? 0xbae6d2 : kBlueBorder), 1.0);
        LMDrawGlyph(kind == 1 ? LMGWarning : (kind == 2 ? LMGCheck : LMGMail), 16 + dx, topY + 12, kind == 1 ? kRed : (kind == 2 ? kGreen : kBlueDark), 1.5);
        LMLabel(banner, 42 + dx, topY + 10 + [controller statusOffset], w - 42 - ([controller hasStatusAction] ? 184 : 98), 12.5, YES, kind == 1 ? kRed : (kind == 2 ? kGreen : kBlueDark));
    }
    else LMLabel([controller sourceSubtitle],16,topY+10,w-32,LMTypeCaptionSize,NO,kMuted);
    LMPhase phase = [controller phase];
    if ([controller showsSidebar]) {
        NSRect r = [controller sidebarRect];
        LMFill(r, kSidebarBg, 0);
        LMLine(NSMaxX(r) - 0.5, NSMinY(r), NSMaxX(r) - 0.5, NSMaxY(r), kHair, 1.0);
        if ([controller showsSidebarFooter]) {
            LMLine(NSMinX(r), NSMaxY(r) - kFooterH + 0.5, NSMaxX(r), NSMaxY(r) - kFooterH + 0.5, kHair, 1.0);
        }
    }
    if ([controller showsList]) {
        NSRect r = [controller listRect];
        LMFill(r, kListBg, 0);
        LMLine(NSMaxX(r) - 0.5, NSMinY(r), NSMaxX(r) - 0.5, NSMaxY(r), kHair, 1.0);
        BOOL ready = phase == LMPhaseReady;
        if (ready) {
            CGFloat x = NSMinX(r) + ([controller layoutMode] != 0 && [controller showsSidebar] == NO && NSMinX(r) >= 0 ? 108 : 18);
            NSString *title = [controller sourceTitle];
            CGFloat room = NSMaxX(r)-x-16, scale = MailScale();
            CGFloat hdrHList = [controller listHeaderHeight];
            if (MailRTL(self)) {
                LMLabelRight(title,NSMinX(r)+room+16,NSMinY(r)+14,room,17*scale,YES,kInk);
                LMLabelRight([controller countText],NSMinX(r)+room+16,NSMinY(r)+14+23*scale,room,11.5*scale,NO,kMutedLight);
            } else {
                LMLabel(title,x,NSMinY(r)+14,room,17*scale,YES,kInk);
                LMLabel([controller countText],x,NSMinY(r)+14+23*scale,room,11.5*scale,NO,kMutedLight);
            }
            LMLine(NSMinX(r), NSMinY(r) + hdrHList - 0.5, NSMaxX(r) - 1, NSMinY(r) + hdrHList - 0.5, kHair, 1.0);
        }
        if (![[controller listRows] count] || !ready) {
            CGFloat hdrHList = [controller listHeaderHeight];
            NSRect area = ready ? NSMakeRect(NSMinX(r), NSMinY(r) + hdrHList, NSWidth(r) - 1, NSHeight(r) - hdrHList) : r;
            LMGlyph g = LMGMail;
            if (phase == LMPhaseError || (ready && [[controller listError] length])) g = LMGWarning;
            else if (ready && [[controller query] length]) g = LMGInbox;
            LMDrawEmpty(area, g, [controller emptyListTitle], [controller emptyListDetail]);
        }
    }
    if ([controller showsReader]) {
        NSRect r = [controller readerRect];
        LMFill(r, kWhite, 0);
        LMLine(NSMinX(r), NSMinY(r) + kToolbarH - 0.5, NSMaxX(r), NSMinY(r) + kToolbarH - 0.5, kHair, 1.0);
        if (![controller selectedRow]) {
            NSRect area = NSMakeRect(NSMinX(r), NSMinY(r) + kToolbarH, NSWidth(r), NSHeight(r) - kToolbarH);
            LMDrawEmpty(area, [controller isDraftView] ? LMGDrafts : LMGMail,
                        phase == LMPhaseReady ? ([controller isDraftView] ? @"Select a draft" : @"Select a message") : @"No message",
                        phase == LMPhaseReady ? @"Choose something from the list to read it here." : @"");
        }
    }
}
@end

@interface LMWindow : NSWindow {
    LMMailController *mailController;
}
- (void)setMailController:(LMMailController *)c;
@end
@interface NSObject (LMMailPrintForward)
- (void)printSelectedMessage:(id)sender;
@end
@implementation LMWindow
- (void)undo:(id)sender { [mailController undoDiscard:sender]; }
- (void)printCurrentMail:(id)sender { [mailController printSelectedMessage:sender]; }
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown && [mailController handlePanelKey:event]) return;
    if ([event type] == NSLeftMouseDown || [event type] == NSRightMouseDown)
        [mailController handleWindowMouseDown:event];
    if ([event type] == NSScrollWheel) {
        BOOL modified = ([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask)) != 0;
        BOOL mouse = [event respondsToSelector:@selector(lumenIsMouseWheel)] &&
            [event lumenIsMouseWheel] && [event deltaY];
        if ((modified || mouse) && [mailController handleWheel:event]) return;
    }
    [super sendEvent:event];
}
- (void)setMailController:(LMMailController *)c { mailController = c; }
- (void)keyDown:(NSEvent *)event {
    if ([mailController handleKey:event]) return;
    [super keyDown:event];
}
@end

// ============================================================================
// LMComposer: one compose window with autosaved draft and single-click send
// ============================================================================

@class LMComposeSurface;

@interface LMComposer : NSObject {
    LMMailController *controller;
    NSString *identifier, *sourceId;
    NSWindow *window;
    LMComposeSurface *surface;
    NSTextField *toField, *ccField, *bccField, *subjectField;
    NSScrollView *bodyScroll;
    NSTextView *bodyView;
    LMChoice *fromChoice;
    NSArray *senders;
    LMPill *sendBtn, *discardBtn, *queueBtn, *attachBtn, *removeBtn;
    LMLoadingIndicator *sendProgress;
    LMChoice *fileChoice;
    NSMutableArray *files, *fetching;
    LMPill *copiesBtn;
    NSString *answers;
    NSString *authorization;
    NSArray *authorizedRevision;
    BOOL probing;
    NSDate *nextProbe;
    LMActivity *away;       // Keeps Mail running while a closed message waits.
    NSString *delivery, *reason, *originalSender;
    NSUInteger caret;
    BOOL missingSender;
    NSTimer *timer;
    NSString *status;
    LMSpring errorNudge;
    NSTimeInterval errorNudgeReq;
    BOOL statusError, dirty, sending, finished, wantsBodyFocus;
}
- (id)initWithController:(LMMailController *)c draft:(NSDictionary *)draft focusBody:(BOOL)focusBody;
- (NSString *)identifier;
- (NSWindow *)window;
- (BOOL)isSending;
- (BOOL)isWaiting;
- (NSString *)statusText;
- (BOOL)statusIsError;
- (CGFloat)errorNudgeOffset;
- (NSString *)fromText;
- (NSString *)answers;
- (BOOL)showsFromChoice;
- (NSArray *)headerLabels;
- (void)show;
- (void)reveal:(id)sender;
- (BOOL)isAway;
- (void)waitForServer;
- (BOOL)saveDraftNow;
- (void)sendAccepted:(NSString *)message note:(NSString *)note;
- (void)sendFailed:(NSString *)message unknown:(BOOL)unknown;
- (void)send:(id)sender;
- (void)attach:(id)sender;
- (void)queue:(id)sender;
- (void)importPaths:(NSArray *)paths;
- (NSArray *)files;
- (void)fetchedFile:(NSDictionary *)entry data:(NSData *)data;
- (void)sendersChanged;
- (void)probeReply:(NSDictionary *)reply token:(NSString *)token;
- (BOOL)canEdit;
- (BOOL)advanceField;
- (void)discard:(id)sender;
- (void)printDraft:(id)sender;
- (void)layoutAll;
@end

@interface LMComposer (Private)
- (void)setEditable:(BOOL)e;
- (void)setStatus:(NSString *)text error:(BOOL)error;
- (void)contentChanged:(NSNotification *)n;
- (LMInputField *)fieldWithPlaceholder:(NSString *)placeholder bold:(BOOL)bold;
- (void)updateTitle;
- (void)restyle;
- (void)armTimer;
- (NSArray *)headerFields;
- (NSTextField *)copyField:(NSString *)name value:(NSString *)value;
- (void)linkFields;
- (void)describeSender;
- (NSString *)problemWithMessage:(NSDictionary **)message;
- (void)updateFiles;
- (BOOL)filesReady;
- (void)stopWaiting;
- (void)probe;
- (void)probeLater;
- (void)comeBack;
- (void)returnIfStopped;
- (void)finish;
- (void)retire;
@end

@interface LMComposeSurface : NSView {
    LMComposer *composer;
}
- (id)initWithComposer:(LMComposer *)c;
- (CGFloat)footerHeight;
@end

@implementation LMComposeSurface
- (NSString *)accessibilityLabel { return [composer statusText]; }
- (id)initWithComposer:(LMComposer *)c {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 680, 600)])) return nil;
    composer = c;
    [self registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    return self;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return [composer canEdit] ? NSDragOperationCopy : NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray *paths = [[sender draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    if (![composer canEdit] || ![paths isKindOfClass:[NSArray class]] || ![paths count]) return NO;
    [composer importPaths:paths];
    return YES;
}
static CGFloat MailScale(void);
static void LMComposeColumn(CGFloat w, CGFloat *outX, CGFloat *outW) {
    CGFloat maxCol = ceil(820.0 * MailScale());
    CGFloat colW = MIN(w, maxCol);
    if (outX) *outX = floor((w - colW) / 2.0);
    if (outW) *outW = colW;
}

- (NSArray *)statusLines {
    BOOL error = [composer statusIsError];
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(12.5, error) forKey:NSFontAttributeName];
    // Give delivery errors the full width above the actions, including
    // instructions to check Sent when delivery is uncertain.
    CGFloat colW = 0;
    LMComposeColumn(NSWidth([self bounds]), NULL, &colW);
    CGFloat width = colW - 64;
    return LMWrap([composer statusText], width, attrs, error ? 5 : 3);
}
- (CGFloat)footerHeight {
    return NSWidth([self bounds]) < 580 ? 160 : 110;
}
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    CGFloat colX = 0, colW = 0;
    LMComposeColumn(w, &colX, &colW);
    LMFill([self bounds], kWhite, 0);
    NSArray *labels = [composer headerLabels];
    BOOL rtl = MailRTL(self);
    for (NSUInteger i = 0; i < [labels count]; i++) {
        CGFloat y = 6 + i * 44;
        LMLabel([labels objectAtIndex:i], rtl ? (colX + colW - 78) : (colX + 22), y + 14, 60, 12.5, NO, kMutedLight);
        LMLine(colX + 20, y + 43.5, colX + colW - 20, y + 43.5, kHair, 1.0);
    }
    if (![composer showsFromChoice]) LMLabel([composer fromText], rtl ? (colX + 22) : (colX + 88), 6 + 13, colW - 110, 14, NO, kMuted);
    CGFloat footer = [self footerHeight];
    LMFill(NSMakeRect(0, h - footer, w, footer), kHeaderBg, 0);
    LMLine(0, h - footer + .5, w, h - footer + .5, kHair, 1.0);
    NSArray *lines = [self statusLines];
    BOOL error = [composer statusIsError];
    CGFloat dx = error ? [composer errorNudgeOffset] : 0.0;
    if ([lines count]) {
        CGFloat y = h - footer + 10;
        LMDrawGlyph(error ? LMGWarning : LMGMail, colX + 20 + dx, y - 1, error ? kRed : kMuted, 1.4);
        for (NSString *line in lines) {
            LMLabel(line, colX + 44 + dx, y, colW - 64, 12.5, error, error ? kRed : kMuted);
            y += 17;
        }
    }
}
@end

@interface LMComposeWindow : NSWindow {
    LMComposer *composer;
}
- (void)setComposer:(LMComposer *)c;
@end
@implementation LMComposeWindow
- (void)setComposer:(LMComposer *)c { composer = c; }
- (void)printCurrentMail:(id)sender { [composer printDraft:sender]; }
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown) {
        LMPrintSheet *ps = [LMPrintSheet activeIn:self];
        if (ps) {
            NSString *k = [[event charactersIgnoringModifiers] lowercaseString];
            if (([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask)) && [k isEqual:@"w"]) {
                [ps cancel:nil];
                return;
            }
            if ([ps performKeyEquivalent:event]) return;
            if (!([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask))) {
                [super sendEvent:event];
            }
            return;
        }
        if (![LMReview activeIn:self] &&
            [[event charactersIgnoringModifiers] isEqual:@"\t"] &&
            !([event modifierFlags] & (NSShiftKeyMask|NSControlKeyMask|NSAlternateKeyMask|NSCommandKeyMask)) &&
            [composer advanceField]) return;
    }
    [super sendEvent:event];
}
- (void)attach:(id)sender { [composer attach:sender]; }
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    LMPrintSheet *ps = [LMPrintSheet activeIn:self];
    if (ps) {
        NSString *k = [[event charactersIgnoringModifiers] lowercaseString];
        if (([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask)) && [k isEqual:@"w"]) {
            [ps cancel:nil];
            return YES;
        }
        return [ps performKeyEquivalent:event];
    }
    if ([LMReview activeIn:self]) return [super performKeyEquivalent:event];
    NSString *chars = [event charactersIgnoringModifiers];
    if (([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask)) &&
        !([event modifierFlags] & NSShiftKeyMask) && [[chars lowercaseString] isEqual:@"p"]) {
        [composer printDraft:nil]; return YES;
    }
    if (([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask)) && [[chars lowercaseString] isEqual:@"u"]) {
        [composer attach:nil]; return YES;
    }
    if (([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask)) && [chars isEqual:@"w"]) {
        [self performClose:nil]; return YES;
    }
    if (([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask)) && [chars length] == 1 && [chars characterAtIndex:0] == '\r') {
        [composer send:nil];
        return YES;
    }
    return [super performKeyEquivalent:event];
}
@end

@implementation LMComposer

- (id)initWithController:(LMMailController *)c draft:(NSDictionary *)draft focusBody:(BOOL)focusBody {
    if (!(self = [super init])) return nil;
    controller = c;
    identifier = [[draft objectForKey:@"id"] length] ? [[draft objectForKey:@"id"] copy] : [[LMailDraftStore newIdentifier] retain];
    senders = [[controller senderSources] retain];
    NSString *wanted = LMailString([draft objectForKey:@"source"]);
    originalSender = [LMailString([draft objectForKey:@"from"]) copy];
    delivery = [LMailString([draft objectForKey:@"delivery"]) copy];
    reason = [LMailString([draft objectForKey:@"reason"]) copy];
    caret = MAX(0,LMailNumber([draft objectForKey:@"caret"]));
    sourceId = nil;
    for (NSDictionary *s in senders) if ([[s objectForKey:@"source"] isEqual:wanted]) sourceId = [wanted copy];
    missingSender = !sourceId && [wanted length];
    if (sourceId && [originalSender length] && ![[self fromText] isEqual:originalSender]) missingSender = YES;
    if (!sourceId) sourceId = missingSender ? [wanted copy] : [[controller defaultSenderSourceId] copy];
    status = [@"Drafts save automatically on this computer." copy];

    NSUInteger mask = NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask;
    LMComposeWindow *win = [[LMComposeWindow alloc] initWithContentRect:NSMakeRect(160, 140, 680, 600) styleMask:mask
                                                                backing:NSBackingStoreBuffered defer:NO];
    [win setComposer:self];
    [win setAcceptsMouseMovedEvents:YES];
    [win setReleasedWhenClosed:NO];
    [win setContentMinSize:NSMakeSize(LMLayoutCompactMin, 420)];
    [win setDelegate:(id)self];
    window = win;
    [self updateTitle];
    surface = [[[LMComposeSurface alloc] initWithComposer:self] autorelease];
    [surface setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [window setContentView:surface];

    if ([senders count] > 1 || (missingSender && [senders count])) {
        fromChoice = [[[LMChoice alloc] initWithFrame:NSMakeRect(86, 10, 320, 28) pullsDown:NO] autorelease];
        for (NSDictionary *s in senders) [fromChoice addItemWithTitle:[s objectForKey:@"account"]];
        if (missingSender) {
            [fromChoice addItemWithTitle:@"Choose a sending account"];
            [fromChoice selectItemAtIndex:[senders count]];
        }
        for (NSUInteger i = 0; !missingSender && i < [senders count]; i++)
            if ([[[senders objectAtIndex:i] objectForKey:@"source"] isEqual:sourceId]) [fromChoice selectItemAtIndex:(NSInteger)i];
        [fromChoice setFont:LMFont(13.5, NO)];
        [fromChoice setTarget:self];
        [fromChoice setAction:@selector(fromChanged:)];
        [surface addSubview:fromChoice];
    }
    LMInputField *recipient = [self fieldWithPlaceholder:@"Recipients, separated by commas" bold:NO];
    [recipient setInputPurpose:LMInputEmail hints:LMInputNoHints];
    toField = recipient;
    NSString *ccVal = LMailString([draft objectForKey:@"cc"]);
    NSString *bccVal = LMailString([draft objectForKey:@"bcc"]);
    if ([ccVal length]) ccField = [self copyField:@"Cc" value:ccVal];
    if ([bccVal length]) bccField = [self copyField:@"Bcc" value:bccVal];
    answers = [LMailString([draft objectForKey:@"inReplyTo"]) copy];
    copiesBtn = [[[LMPill alloc] initWithTitle:@"Cc/Bcc" style:LMPillGhost glyph:LMGNone target:self action:@selector(showCopies:)] autorelease];
    [copiesBtn setToolTip:@"Add Cc and Bcc"];
    [surface addSubview:copiesBtn];
    LMInputField *subject = [self fieldWithPlaceholder:@"Subject" bold:YES];
    [subject setInputPurpose:LMInputNormal hints:LMInputAutoCapitalization];
    subjectField = subject;
    [toField setStringValue:LMailString([draft objectForKey:@"to"])];
    [subjectField setStringValue:LMailString([draft objectForKey:@"subject"])];
    [self updateTitle];
    [toField setToolTip:@"To"];
    [subjectField setToolTip:@"Subject"];
    [self linkFields];

    bodyScroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [bodyScroll setBorderType:NSNoBorder];
    [bodyScroll setHasVerticalScroller:YES];
    [bodyScroll setHasHorizontalScroller:NO];
    [bodyScroll setAutohidesScrollers:YES];
    [bodyScroll setDrawsBackground:YES];
    bodyView = [[[LMProseView alloc] initWithFrame:NSMakeRect(0, 0, 600, 300)] autorelease];
    [bodyView setRichText:NO];
    [bodyView setAllowsUndo:YES];
    [bodyView setVerticallyResizable:YES];
    [bodyView setHorizontallyResizable:NO];
    [bodyView setAutoresizingMask:NSViewWidthSizable];
    [bodyView setTextContainerInset:NSMakeSize(16, 14)];
    [[bodyView textContainer] setWidthTracksTextView:YES];
    [bodyView setString:LMailString([draft objectForKey:@"body"])];
    [bodyScroll setDocumentView:bodyView];
    [surface addSubview:bodyScroll];
    [subjectField setNextKeyView:bodyView];
    [bodyView setToolTip:@"Message body"];

    files = [NSMutableArray new];
    fetching = [NSMutableArray new];
    if ([[draft objectForKey:@"files"] isKindOfClass:[NSArray class]])
        for (id item in [draft objectForKey:@"files"])
            if ([item isKindOfClass:[NSDictionary class]]) {
                [files addObject:item];
                // A saved draft never waits: whoever asked for the file is gone.
                if (LMailBool([item objectForKey:@"fetching"]) && ![[draft objectForKey:@"id"] length]) [fetching addObject:item];
            }
    attachBtn = [[[LMPill alloc] initWithTitle:@"Attach" style:LMPillSecondary glyph:LMGClip target:self action:@selector(attach:)] autorelease];
    [attachBtn setToolTip:@"Attach Files"];
    removeBtn = [[[LMPill alloc] initWithTitle:@"Remove" style:LMPillSecondary glyph:LMGNone target:self action:@selector(removeFile:)] autorelease];
    [removeBtn setToolTip:@"Remove Selected Attachment"];
    fileChoice = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [fileChoice setToolTip:@"Attachments"];
    for (NSView *v in [NSArray arrayWithObjects:attachBtn,fileChoice,removeBtn,nil]) [surface addSubview:v];
    discardBtn = [[[LMPill alloc] initWithTitle:@"Discard" style:LMPillDanger glyph:LMGTrash target:self action:@selector(discard:)] autorelease];
    sendBtn = [[[LMPill alloc] initWithTitle:@"Send" style:LMPillPrimary glyph:LMGSent target:self action:@selector(send:)] autorelease];
    queueBtn = [[[LMPill alloc] initWithTitle:@"Outbox" style:LMPillSecondary glyph:LMGNone target:self action:@selector(queue:)] autorelease];
    [queueBtn setToolTip:@"Save in Outbox for manual sending later"];
    sendProgress = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, LMSizeLoading, LMSizeLoading)] autorelease];
    [sendProgress setLabel:@"Sending message"];
    [sendProgress setActive:NO];
    [surface addSubview:sendProgress];
    [surface addSubview:queueBtn];
    [bodyView setNextKeyView:attachBtn];
    [attachBtn setNextKeyView:fileChoice];
    [fileChoice setNextKeyView:removeBtn];
    [removeBtn setNextKeyView:queueBtn];
    [queueBtn setNextKeyView:discardBtn];
    [discardBtn setNextKeyView:sendBtn];
    [sendBtn setNextKeyView:copiesBtn];
    [copiesBtn setNextKeyView:toField];
    [surface addSubview:discardBtn];
    [surface addSubview:sendBtn];
    [self describeSender];
    if ([delivery isEqual:@"unknown"]) {
        [self setEditable:NO];
        [discardBtn setEnabled:YES];
        [sendBtn setTitle:@"Check Sent"]; [sendBtn setEnabled:YES];
        [self setStatus:@"Delivery unknown. Check Sent before writing another message." error:YES];
    } else if ([delivery isEqual:@"paused"]) {
        [sendBtn setTitle:@"Resume Sending"];
        [queueBtn setTitle:@"Cancel"];
        [self setStatus:@"Paused in Outbox. Cancel returns this message to drafts." error:NO];
    } else if ([delivery isEqual:@"failed"]) {
        [sendBtn setTitle:@"Retry Failed"];
        [self setStatus:reason error:YES];
    }
    [self updateFiles];
    [self restyle];
    [self layoutAll];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(contentChanged:) name:NSControlTextDidChangeNotification object:toField];
    [nc addObserver:self selector:@selector(contentChanged:) name:NSControlTextDidChangeNotification object:subjectField];
    [nc addObserver:self selector:@selector(contentChanged:) name:NSTextDidChangeNotification object:bodyView];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:@"GSThemeDidActivateNotification" object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];
    dirty = [[draft objectForKey:@"id"] length] == 0;
    if (dirty) [self armTimer];
    wantsBodyFocus = focusBody;
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [timer invalidate]; [timer release];
    [files release]; [fetching release]; [answers release]; [authorizedRevision release]; [authorization release]; [nextProbe release];
    [delivery release]; [reason release]; [originalSender release];
    [identifier release]; [sourceId release]; [senders release]; [status release];
    [window setDelegate:nil];
    [window setContentView:nil];
    [window release];
    [super dealloc];
}

- (LMInputField *)fieldWithPlaceholder:(NSString *)placeholder bold:(BOOL)bold {
    LMInputField *f = [[[LMInputField alloc] initWithFrame:NSMakeRect(88, 0, 400, 24)] autorelease];
    [f setBordered:NO];
    [f setBezeled:NO];
    [f setDrawsBackground:NO];
    [f setFont:LMFont(14*MailScale(), bold)];
    [[f cell] setPlaceholderString:placeholder];
    [f setTarget:self];
    [f setAction:@selector(fieldReturn:)];
    [surface addSubview:f];
    return f;
}

- (NSTextField *)copyField:(NSString *)name value:(NSString *)value {
    LMInputField *f = [self fieldWithPlaceholder:name bold:NO];
    [f setInputPurpose:LMInputEmail hints:LMInputNoHints];
    [f setStringValue:value];
    [f setToolTip:name];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(contentChanged:)
                                                 name:NSControlTextDidChangeNotification object:f];
    return f;
}

- (void)linkFields {
    NSView *previous = toField;
    for (NSTextField *f in [self headerFields]) if (f != toField) { [previous setNextKeyView:f]; previous = f; }
}

- (void)showCopies:(id)sender {
    if (![self canEdit]) return;
    if (!ccField) ccField = [self copyField:@"Cc" value:@""];
    if (!bccField) bccField = [self copyField:@"Bcc" value:@""];
    [self linkFields];
    [subjectField setNextKeyView:bodyView];
    [self restyle];
    [self layoutAll];
    [window makeFirstResponder:[[ccField stringValue] length] ? bccField : ccField];
}

// Says why this message cannot be sent yet, and offers what helps.
- (void)describeSender {
    BOOL none = ![senders count];
    if (!none && !missingSender) return;
    if (none && [controller isLocalMode]) {
        [sendBtn setEnabled:NO];
        [self setStatus:@"Local mailboxes don’t send online mail. Drafts save automatically." error:NO];
    } else if (none) {
        [sendBtn setTitle:@"Accounts…"];
        [sendBtn setGlyph:LMGGear];
        [sendBtn setToolTip:@"Open Online Accounts"];
        [sendBtn setEnabled:YES];
        [self setStatus:@"Add a mail account to send this. Drafts save automatically." error:NO];
    } else {
        [sendBtn setEnabled:NO];
        [self setStatus:@"The account for this message isn’t connected. Choose another in From." error:YES];
    }
}

// An account was connected while this message waited for one.
- (void)sendersChanged {
    if ([senders count] || ![self canEdit] || ![[controller senderSources] count]) return;
    [senders release]; senders = [[controller senderSources] retain];
    [sourceId release]; sourceId = [[controller defaultSenderSourceId] copy];
    missingSender = NO;
    [sendBtn setTitle:@"Send"]; [sendBtn setGlyph:LMGSent]; [sendBtn setToolTip:nil];
    [self setStatus:@"Drafts save automatically on this computer." error:NO];
    [self updateFiles];
    [self layoutAll];
}

- (NSArray *)headerLabels {
    NSMutableArray *labels = [NSMutableArray arrayWithObjects:@"From", @"To", nil];
    if (ccField) [labels addObject:@"Cc"];
    if (bccField) [labels addObject:@"Bcc"];
    [labels addObject:@"Subject"];
    return labels;
}

- (NSArray *)headerFields {
    NSMutableArray *fields = [NSMutableArray arrayWithObject:toField];
    if (ccField) [fields addObject:ccField];
    if (bccField) [fields addObject:bccField];
    [fields addObject:subjectField];
    return fields;
}

- (BOOL)advanceField {
    NSArray *fields = [self headerFields];
    for (NSUInteger i = 0; i < [fields count]; i++) {
        if ([[fields objectAtIndex:i] currentEditor]) {
            id next = (i + 1 < [fields count]) ? [fields objectAtIndex:i + 1] : (id)bodyView;
            return [window makeFirstResponder:next];
        }
    }
    return NO;
}
- (void)fieldReturn:(id)sender {
    NSArray *fields = [self headerFields];
    NSUInteger idx = [fields indexOfObjectIdenticalTo:sender];
    id next = (idx != NSNotFound && idx + 1 < [fields count]) ? [fields objectAtIndex:idx + 1] : (id)bodyView;
    [window makeFirstResponder:next];
}

- (void)updateTitle {
    NSString *subject = toField ? [subjectField stringValue] : @"";
    [window setTitle:[subject length] ? [@"New message — " stringByAppendingString:subject] : @"New message"];
}

- (void)restyle {
    LMPalette p = LMPaletteCurrent();
    for (NSTextField *f in [self headerFields]) {
        [f setTextColor:LMRawColor(p.ink)];
        LMSyncTextFieldEditor(f);
    }
    NSColor *canvas = LMSurfaceColor(kWhite);
    [bodyView setBackgroundColor:canvas];
    [bodyView setTextColor:LMRawColor(p.ink)];
    [bodyView setInsertionPointColor:LMRawColor(p.ink)];
    [bodyView setFont:LMFont(14.5*MailScale(), NO)];
    LMConfigureTextViewLinks(bodyView, p);
    NSDictionary *typing = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(14.5*MailScale(), NO), NSFontAttributeName,
        LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
    [bodyView setTypingAttributes:typing];
    if ([[bodyView string] length])
        [[bodyView textStorage] addAttributes:typing range:NSMakeRange(0, [[bodyView string] length])];
    [bodyScroll setBackgroundColor:canvas];
    [[bodyScroll contentView] setBackgroundColor:canvas];
}

- (void)appearanceChanged:(NSNotification *)n {
    [window setBackgroundColor:LMRawColor(LMPaletteCurrent().windowBg)];
    [self restyle];
    for (NSView *sub in [surface subviews]) [sub setNeedsDisplay:YES];
    [surface setNeedsDisplay:YES];
}

- (CGFloat)errorNudgeOffset {
    if (LMSpringAdvance(&errorNudge, LMMotionNow())) LMRequestFrame(surface, &errorNudgeReq);
    return LMReducedMotion() ? 0.0 : round(errorNudge.value);
}

- (void)layoutAll {
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    CGFloat colX = 0, colW = 0;
    LMComposeColumn(w, &colX, &colW);
    [fromChoice setFrame:NSMakeRect(colX + 84, 10, MIN(380, colW - 110), 28)];
    CGFloat offset = 8*(MailScale()-1);
    NSUInteger row = 1;
    for (NSTextField *f in [self headerFields]) {
        [f setFrame:NSMakeRect(colX + 88, 6 + row * 44 + 10 - offset, colW - 110, 24 + 2 * offset)];
        row++;
    }
    // Both rows stay once they are shown, so the way to them can go.
    [copiesBtn setHidden:ccField && bccField];
    if (![copiesBtn isHidden]) {
        CGFloat pw = 72;
        [copiesBtn setFrame:NSMakeRect(colX + colW - 14 - pw, 6 + 44 + 7, pw, LMSizeControl)];
        [toField setFrameSize:NSMakeSize(colW - 110 - pw, NSHeight([toField frame]))];
    }
    BOOL narrow = colW < 580;
    CGFloat top = 6 + row * 44 + 1, aw = narrow ? 36 : 100;
    [attachBtn setTitle:narrow ? @"" : @"Attach"];
    [attachBtn setFrame:NSMakeRect(colX + 14, top + 4, aw, LMSizeControl)];
    CGFloat start = colX + 22 + aw, end = colX + colW - 14;
    [fileChoice setHidden:![files count]];
    [fileChoice setFrame:NSMakeRect(start, top + 4, MAX(50, end - start - 88), LMSizeControl)];
    [removeBtn setHidden:![files count] || [delivery isEqual:@"unknown"]];
    [removeBtn setFrame:NSMakeRect(end - 80, top + 4, 80, LMSizeControl)];
    top += 40;
    CGFloat footerH = [surface footerHeight];
    [bodyScroll setFrame:NSMakeRect(0, top, w, MAX(40, h - footerH - top))];
    CGFloat insetX = MAX(14.0, colX + 14.0);
    w = [bodyScroll contentSize].width;   // Beside its scroller, or the text could be pushed sideways.
    [bodyView setMinSize:NSMakeSize(w, 0)];
    [bodyView setFrameSize:NSMakeSize(w, NSHeight([bodyView frame]))];
    [bodyView setTextContainerInset:NSMakeSize(insetX, 14.0)];
    [[bodyView textContainer] setContainerSize:NSMakeSize(MAX(1.0, w - 2.0 * insetX), 1e7)];
    [bodyScroll setHasHorizontalScroller:NO];
    CGFloat sendWidth = MIN(150, colW - 180), discardWidth = colW < 460 ? 42 : 112;
    CGFloat left = colX + colW - 20 - sendWidth;
    [discardBtn setGlyph:LMGTrash];
    [discardBtn setTitle:colW < 460 ? @"" : @"Discard"];
    [discardBtn setToolTip:@"Discard Draft"];
    [sendBtn setFrame:NSMakeRect(left, h - 49, sendWidth, 34)];
    [discardBtn setFrame:NSMakeRect(left - 8 - discardWidth, h - 49, discardWidth, 34)];
    [queueBtn setFrame:NSMakeRect(left - 104 - discardWidth, h - 49, 88, 34)];
    [queueBtn setHidden:[delivery isEqual:@"unknown"] && !sending];
    CGFloat progRight = NSMinX([queueBtn isHidden] ? [discardBtn frame] : [queueBtn frame]) - 14.0;
    BOOL showProg = (sending || authorization != nil) && (progRight >= colX + 52.0);
    [sendProgress setFrame:NSMakeRect(colX + 20, h - 42, LMSizeLoading, LMSizeLoading)];
    if (!showProg && ![sendProgress isHidden]) [sendProgress setActive:NO];
    if (MailRTL(surface)) for (NSView *view in [surface subviews])
        if (view != bodyScroll && ![view isKindOfClass:[LMReview class]] &&
            ![view isKindOfClass:[LMPrintSheet class]] &&
            ![view isKindOfClass:NSClassFromString(@"LMChoiceMenu")])
            [view setFrame:LMLogicalRect(b, [view frame], YES)];
    [surface setNeedsDisplay:YES];
}

- (void)windowDidResize:(NSNotification *)n { [self layoutAll]; }
- (NSString *)identifier { return identifier; }
- (NSWindow *)window { return window; }
- (BOOL)isSending { return sending; }
- (BOOL)isWaiting { return authorization != nil; }
- (NSString *)statusText { return status; }
- (BOOL)statusIsError { return statusError; }
- (BOOL)showsFromChoice { return fromChoice != nil; }
- (NSString *)fromText {
    if (missingSender && [originalSender length]) return originalSender;
    for (NSDictionary *s in senders) if ([[s objectForKey:@"source"] isEqual:sourceId]) return [s objectForKey:@"account"];
    if ([originalSender length]) return originalSender;
    if ([controller isLocalMode]) return [controller localAccountName];
    return @"No sending account";
}

- (void)setStatus:(NSString *)text error:(BOOL)error {
    BOOL newlyErrored = error && (![text isEqual:status] || !statusError);
    if ([text isEqual:status] && error == statusError) return;
    [status release];
    status = [text copy];
    statusError = error;
    if (newlyErrored) LMSpringImpulse(&errorNudge, 120.0, LMMotionNow(), LMReducedMotion());
    [self layoutAll];
}

- (void)fromChanged:(id)sender {
    NSInteger i = [fromChoice indexOfSelectedItem];
    if (i < 0 || i >= (NSInteger)[senders count]) {
        missingSender = YES; [sendBtn setEnabled:NO]; return;
    }
    [sourceId release];
    sourceId = [[[senders objectAtIndex:(NSUInteger)i] objectForKey:@"source"] copy];
    missingSender = NO;
    [self contentChanged:nil];
    [self updateFiles];
}

- (NSArray *)files { return files; }
- (BOOL)canEdit { return !finished && !sending && ![delivery isEqual:@"unknown"]; }
- (void)updateFiles {
    [fileChoice removeAllItems];
    for (NSDictionary *file in files) {
        NSString *text = [file objectForKey:@"data"] ? LMailSize(LMailNumber([file objectForKey:@"size"])) :
            [fetching indexOfObjectIdenticalTo:file] != NSNotFound ? @"Getting…" : @"Unavailable";
        [fileChoice addItemWithTitle:[NSString stringWithFormat:@"%ld. %@ · %@",(long)[fileChoice numberOfItems]+1,
            LMailString([file objectForKey:@"name"]),text]];
    }
    if ([files count]) [fileChoice selectItemAtIndex:[files count]-1];
    if ([self canEdit]) {
        BOOL ready = [self filesReady];
        if ([senders count]) [sendBtn setEnabled:ready && !missingSender && [sourceId length]];
        [queueBtn setEnabled:ready || [delivery isEqual:@"paused"]];
    }
}
- (BOOL)filesReady {
    for (NSDictionary *file in files) if (![[file objectForKey:@"data"] isKindOfClass:[NSString class]]) {
        [fileChoice selectItemAtIndex:[files indexOfObjectIdenticalTo:file]];
        NSString *name = LMailString([file objectForKey:@"name"]);
        if ([fetching indexOfObjectIdenticalTo:file] != NSNotFound)
            [self setStatus:[NSString stringWithFormat:@"Getting “%@” from the original message…", name] error:NO];
        else if (LMailBool([file objectForKey:@"large"]))
            [self setStatus:[NSString stringWithFormat:@"“%@” doesn’t fit in one message (5 MB). Remove it to send the rest.", name] error:YES];
        else [self setStatus:[NSString stringWithFormat:@"“%@” couldn’t be attached. Remove it, or attach it again.", name] error:YES];
        return NO;
    }
    return YES;
}
// A file of the message being forwarded has arrived, or never will.
- (void)fetchedFile:(NSDictionary *)entry data:(NSData *)data {
    NSUInteger i = [files indexOfObjectIdenticalTo:entry];
    [[entry retain] autorelease];
    [fetching removeObjectIdenticalTo:entry];
    if (i == NSNotFound || finished) return;
    NSMutableDictionary *arrived = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [entry objectForKey:@"name"], @"name", [entry objectForKey:@"size"], @"size", nil];
    if (data) {
        [arrived setObject:[data base64EncodedStringWithOptions:0] forKey:@"data"];
        [arrived setObject:[NSNumber numberWithUnsignedInteger:[data length]] forKey:@"size"];
    }
    [files replaceObjectAtIndex:i withObject:arrived];
    dirty = YES;
    [self armTimer];
    [self updateFiles];
    if ([self filesReady]) [self setStatus:@"Drafts save automatically on this computer." error:NO];
    LMTrace(@"Mail compose: attachments=%lu",(unsigned long)[files count]);
}
// The chosen files are read on a reader thread, since any of them may be on
// a drive that answers late. context: "paths", "remaining" bytes of the
// 5 MiB a message may carry, and "room" for that many more files.
static id MailReadFiles(NSString *first, id context, LMDiskAsk *ask) {
    (void)first;
    NSUInteger remaining = [[context objectForKey:@"remaining"] unsignedIntegerValue];
    NSUInteger room = [[context objectForKey:@"room"] unsignedIntegerValue];
    NSMutableArray *read = [NSMutableArray array];
    BOOL overflow = NO;
    for (id path in [context objectForKey:@"paths"]) {
        if ([ask isCancelled]) return nil;
        if (![path isKindOfClass:[NSString class]]) continue;
        if ([read count] >= room) { overflow = YES; break; }
        NSDictionary *file = LMailImportFile(path,remaining);
        [read addObject:file];
        remaining -= MIN(remaining,LMailNumber([file objectForKey:@"size"]));
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:read, @"files", [NSNumber numberWithBool:overflow], @"overflow", nil];
}
- (void)importPaths:(NSArray *)paths {
    if (![self canEdit]) return;
    NSString *first = nil;
    for (id path in paths) if (!first && [path isKindOfClass:[NSString class]]) first = path;
    if (!first) return;
    if ([[LMLoad loadsIn:window] count]) {
        [self setStatus:@"Still adding the files chosen before." error:NO];
        return;
    }
    NSUInteger remaining = 5U << 20;
    for (NSDictionary *f in files) remaining -= MIN(remaining,LMailNumber([f objectForKey:@"size"]));
    NSDictionary *asked = [NSDictionary dictionaryWithObjectsAndKeys:paths, @"paths",
        [NSNumber numberWithUnsignedInteger:remaining], @"remaining",
        [NSNumber numberWithUnsignedInteger:20 - MIN((NSUInteger)20,[files count])], @"room", nil];
    [LMLoad open:first work:MailReadFiles context:asked in:window target:self action:@selector(filesRead:)];
}
- (void)filesRead:(LMLoad *)load {
    if ([load isStopped] || ![self canEdit]) return;
    NSDictionary *read = [load result];
    if (!read) { [self setStatus:[load failureMessage] error:YES]; return; }
    BOOL overflow = [[read objectForKey:@"overflow"] boolValue];
    [files addObjectsFromArray:[read objectForKey:@"files"]];
    [self contentChanged:nil];
    [self updateFiles]; [self layoutAll];
    if (overflow) [self setStatus:@"Only the first 20 files were added." error:YES];
    else if (![self filesReady]) [self setStatus:@"Remove unavailable files. Check access and the 5 MiB total limit." error:YES];
    LMTrace(@"Mail compose: attachments=%lu",(unsigned long)[files count]);
}
- (void)attach:(id)sender {
    if (!sender) [attachBtn acknowledgePress];
    if (![self canEdit]) return;
    if (authorization) [self contentChanged:nil];
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setAllowsMultipleSelection:YES]; [panel setCanChooseDirectories:NO]; [panel setCanChooseFiles:YES];
    [panel setTitle:@"Attach Files"]; [panel setPrompt:@"Attach"];
    if ([panel runModal] == NSOKButton) [self importPaths:[panel filenames]];
}
- (void)removeFile:(id)sender {
    NSInteger i = [fileChoice indexOfSelectedItem];
    if (![self canEdit] || i < 0 || i >= (NSInteger)[files count]) return;
    [files removeObjectAtIndex:i]; [self contentChanged:nil]; [self updateFiles]; [self layoutAll];
}

- (void)contentChanged:(NSNotification *)n {
    if (sending || [delivery isEqual:@"unknown"]) return;
    if (authorization) [self stopWaiting];
    if ([delivery length]) {
        [delivery release]; delivery = nil;
        [reason release]; reason = nil;
        [sendBtn setTitle:@"Send"]; [queueBtn setTitle:@"Outbox"];
        [self setStatus:@"Editing a local draft." error:NO];
        [self layoutAll];
    }
    dirty = YES;
    [self armTimer];
    [self updateTitle];
    if (statusError && !sending && [self filesReady]) [self setStatus:@"Drafts save automatically on this computer." error:NO];
}

// Runs only while there is something to save or a server to wait for. The whole
// draft is written each time, so one that carries files is written less often.
- (void)armTimer {
    if (timer || finished) return;
    NSTimeInterval wait = LMTimeCheckpoint/1000.0 * ([files count] ? 5 : 1);
    timer = [[NSTimer scheduledTimerWithTimeInterval:wait target:self selector:@selector(autosave:) userInfo:nil repeats:NO] retain];
}

- (void)autosave:(NSTimer *)t {
    [timer release]; timer = nil;
    if (dirty && !finished && !sending) [self saveDraftNow];
    if (authorization && !probing && [nextProbe timeIntervalSinceNow] <= 0) [self probe];
    if ((dirty && !sending) || authorization) [self armTimer];
}

- (NSDictionary *)draftDictionary {
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObjectsAndKeys:identifier, @"id", sourceId ?: @"", @"source", [self fromText], @"from",
        delivery ?: @"", @"delivery", reason ?: @"", @"reason", files, @"files",
        [NSNumber numberWithUnsignedInteger:[bodyView selectedRange].location], @"caret",
        [toField stringValue], @"to", [subjectField stringValue], @"subject", [bodyView string], @"body", nil];
    if (ccField && [[ccField stringValue] length]) [d setObject:[ccField stringValue] forKey:@"cc"];
    if (bccField && [[bccField stringValue] length]) [d setObject:[bccField stringValue] forKey:@"bcc"];
    if ([answers length]) [d setObject:answers forKey:@"inReplyTo"];
    return d;
}

- (BOOL)saveDraftNow {
    if (finished || sending) return YES;
    if (![controller storeDraft:[self draftDictionary]]) {
        dirty = YES;
        [self setStatus:@"Couldn’t save this draft. Free space and try again before closing." error:YES];
        return NO;
    }
    dirty = NO;
    if (!statusError && ![delivery length] && ![fetching count] && ([senders count] || [controller isLocalMode]))
        [self setStatus:@"Draft saved locally" error:NO];
    return YES;
}

- (void)windowDidResignKey:(NSNotification *)note {
    if (dirty && !finished && !sending) [self saveDraftNow];
}

// The saved state is always paused. Only this live composer owns the
// authorization and a late probe must match this exact revision.
- (NSArray *)submissionRevision {
    return [NSArray arrayWithObjects:sourceId, [self fromText], [[[toField stringValue] copy] autorelease],
        ccField ? [[[ccField stringValue] copy] autorelease] : @"",
        bccField ? [[[bccField stringValue] copy] autorelease] : @"",
        [[[subjectField stringValue] copy] autorelease], [[[bodyView string] copy] autorelease],
        [NSArray arrayWithArray:files], nil];
}
- (void)stopWaiting {
    [authorizedRevision release]; authorizedRevision = nil;
    [authorization release]; authorization = nil;
    probing = NO;
    [sendProgress setActive:NO];
    [queueBtn setToolTip:@"Save in Outbox for manual sending later"];
    [sendBtn setEnabled:!missingSender && [sourceId length]];
}
- (void)probe {
    probing = YES;
    [sendProgress setLabel:@"Checking mail server"];
    [sendProgress setActive:YES];
    [sendProgress setWorking:YES];
    [controller probeAccount:[self fromText] source:sourceId token:authorization];
}
- (void)probeReply:(NSDictionary *)reply token:(NSString *)token {
    if (![authorization isEqual:token]) return;
    probing = NO;
    if (![authorizedRevision isEqual:[self submissionRevision]]) {
        [self contentChanged:nil];
        return;
    }
    if (LMailBool([reply objectForKey:@"ready"])) {
        [self stopWaiting];
        [self send:nil];
    } else if (LMailBool([reply objectForKey:@"offline"])) {
        [sendProgress setActive:NO];
        [self probeLater];
    } else {
        [self stopWaiting];
        NSString *error = LMailString([reply objectForKey:@"error"]);
        [self sendFailed:[error length] ? error : @"Could not check the sending account. Nothing was sent." unknown:NO];
    }
    [self returnIfStopped];
}
- (void)probeLater {
    [nextProbe release]; nextProbe = [[NSDate dateWithTimeIntervalSinceNow:30] retain];
}
// Send could not reach the server and nothing left this computer. The same
// Send still stands for this exact message, so it goes when the server answers.
- (void)waitForServer {
    sending = NO;
    [sendProgress setActive:NO];
    [delivery release]; delivery = [@"paused" copy];
    [reason release]; reason = nil;
    [self setEditable:YES];
    if (![self saveDraftNow]) { [self sendFailed:status unknown:NO]; return; }
    authorization = [[LMailDraftStore newIdentifier] copy];
    authorizedRevision = [[self submissionRevision] retain];
    [self probeLater];
    [sendBtn setTitle:@"Send"]; [sendBtn setEnabled:NO];
    [queueBtn setTitle:@"Cancel"]; [queueBtn setToolTip:@"Don’t send. Keep it in Unsent Drafts"];
    [self setStatus:@"Can’t reach the mail server. This will be sent when you’re back online. Editing or Cancel stops it." error:NO];
    [self armTimer];
    [controller draftsChanged];
}
- (BOOL)isAway { return away != nil; }
- (void)comeBack {
    LMActivity *activity = away; away = nil;
    [[LMLifetime shared] openWindow:window];
    [activity finish]; [activity release];
}
- (void)reveal:(id)sender {
    [self comeBack];
    [window makeKeyAndOrderFront:nil];
}
// A closed message that is no longer on its way must not stay out of sight.
- (void)returnIfStopped {
    if (!away || finished || sending || authorization) return;
    [self comeBack];
    [window orderFront:nil];
}
- (void)cancelWaiting:(id)sender {
    if (sending) { [away stopFailed]; return; }
    [self queue:nil];
    [self returnIfStopped];
}
// Closing can synchronously retire the composer and its controls.
- (void)finish {
    finished = YES;
    if (away) [self retire];
    else [window close];
}
- (void)queue:(id)sender {
    if (sending || finished || [delivery isEqual:@"unknown"]) return;
    BOOL cancel = [delivery isEqual:@"paused"];
    if (!cancel && ![self filesReady]) return;
    if (cancel && authorization) [self stopWaiting];
    if (!cancel) {
        NSString *problem = [self problemWithMessage:NULL];
        if (problem || missingSender || ![sourceId length]) {
            [self setStatus:problem ?: @"Choose a sending account first." error:YES];
            return;
        }
    }
    [delivery release]; delivery = cancel ? nil : [@"paused" copy];
    if (![self saveDraftNow]) {
        [delivery release]; delivery = cancel ? [@"paused" copy] : nil;
        return;
    }
    [controller showBanner:cancel ? @"Moved to Unsent Drafts." : @"Paused in Outbox. Open it to resume sending." kind:0];
    [self finish];
}

- (void)show {
    [[LMLifetime shared] openWindow:window];
    [window makeKeyAndOrderFront:nil];
    if (![[toField stringValue] length]) [window makeFirstResponder:toField];
    else if (wantsBodyFocus) { [window makeFirstResponder:bodyView]; [bodyView setSelectedRange:NSMakeRange(MIN(caret,[[bodyView string] length]),0)]; [bodyView scrollRangeToVisible:[bodyView selectedRange]]; }
    else [window makeFirstResponder:subjectField];
}

- (void)setEditable:(BOOL)e {
    [toField setEditable:e];
    [ccField setEditable:e];
    [bccField setEditable:e];
    [subjectField setEditable:e];
    [bodyView setEditable:e];
    [fromChoice setEnabled:e];
    [discardBtn setEnabled:e]; [queueBtn setEnabled:e];
    [attachBtn setEnabled:e]; [removeBtn setEnabled:e];
}

- (NSString *)problemWithMessage:(NSDictionary **)message {
    return LMailPrepareSend([toField stringValue], [ccField stringValue], [bccField stringValue],
        [subjectField stringValue], [bodyView string], message);
}

- (NSString *)answers { return answers; }

- (void)send:(id)sender {
    if (!sender) [sendBtn acknowledgePress];
    if (![senders count] && ![controller isLocalMode] && [self canEdit]) { [controller openAccountSettings:nil]; return; }
    if (sending || finished || authorization || [LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return;
    if ([delivery isEqual:@"unknown"]) { [controller checkSent:sourceId]; return; }
    if (![self filesReady]) return;
    BOOL available = NO;
    for (NSDictionary *s in [controller senderSources])
        if ([[s objectForKey:@"source"] isEqual:sourceId] && [[s objectForKey:@"account"] isEqual:[self fromText]]) available = YES;
    if (!available || missingSender) { [self setStatus:@"Reconnect the original sending account." error:YES]; return; }
    NSDictionary *message = nil;
    NSString *problem = [self problemWithMessage:&message];
    if (problem) {
        LMTrace(@"Mail send: invalid");
        [self setStatus:problem error:YES];
        id wrong = bodyView;
        for (NSTextField *f in [NSArray arrayWithObjects:toField, ccField ?: bccField, bccField, nil]) {
            NSString *why = nil;
            NSArray *people = LMailRecipients([f stringValue], &why);
            if (!people || (f == toField && ![people count])) { wrong = f; break; }
        }
        [window makeFirstResponder:wrong];
        return;
    }
    // Persist uncertainty *before* handing the message to the service. A
    // crash on either side of dispatch must never result in an automatic retry.
    NSString *prior = delivery;
    delivery = [@"unknown" copy];
    if (![self saveDraftNow]) { [delivery release]; delivery = prior; return; }
    [prior release];
    sending = YES;
    [self setEditable:NO];
    [sendBtn setTitle:@"Sending…"];
    [sendBtn setEnabled:NO];
    [sendProgress setLabel:@"Sending message"];
    [sendProgress setActive:YES];
    [sendProgress setWorking:YES];
    [self setStatus:@"Waiting for server confirmation…" error:NO];
    [self layoutAll];
    [controller sendFromComposer:self source:sourceId message:message];
}

- (void)sendAccepted:(NSString *)message note:(NSString *)note {
    finished = YES;
    sending = NO;
    [sendProgress setActive:NO];
    if (![controller forgetDraft:identifier])
        [controller showBanner:@"Sent, but the local Outbox copy couldn’t be removed." kind:1];
    else if ([note length]) [controller showBanner:[NSString stringWithFormat:@"%@. %@", message, note] kind:1];
    else [controller showBanner:message kind:2];
    [self finish];
}

- (void)sendFailed:(NSString *)message unknown:(BOOL)unknown {
    sending = NO;
    [sendProgress setActive:NO];
    [delivery release]; delivery = [(unknown ? @"unknown" : @"failed") copy];
    [reason release]; reason = [message copy];
    [self setEditable:!unknown];
    [discardBtn setEnabled:YES];
    [queueBtn setTitle:@"Outbox"];
    [sendBtn setTitle:unknown ? @"Check Sent" : @"Retry Failed"];
    [sendBtn setEnabled:YES];
    [self setStatus:message error:YES];
    [self layoutAll];
    [self saveDraftNow];
    [self returnIfStopped];
}

- (void)discard:(id)sender {
    if (sending || [LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return;
    if (authorization) [self contentChanged:nil];
    BOOL empty = ![files count] && ![[[toField stringValue] stringByAppendingString:[subjectField stringValue]] length] &&
        !(ccField && [[ccField stringValue] length]) && !(bccField && [[bccField stringValue] length]) && ![[bodyView string] length];
    // Nothing to ask: Undo brings it back, today or within 30 days.
    if (!empty && ![controller discardLocal:[self draftDictionary]]) {
        [self setStatus:@"Couldn’t discard this draft. It is still in Unsent Drafts." error:YES];
        return;
    }
    if (empty && ![controller forgetDraft:identifier]) return;
    [self finish];
}

static NSAttributedString *LMMailBuildPrintableAttributedMessage(NSString *subject,
                                                                 NSArray *metaPairs,
                                                                 NSString *body) {
    NSMutableAttributedString *doc = [[[NSMutableAttributedString alloc] init] autorelease];
    NSColor *ink = [NSColor colorWithCalibratedRed:0.10 green:0.13 blue:0.19 alpha:1.0];
    NSColor *muted = [NSColor colorWithCalibratedRed:0.35 green:0.40 blue:0.49 alpha:1.0];

    NSMutableParagraphStyle *titlePara = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [titlePara setParagraphSpacing:8.0];
    NSString *subj = [subject length] ? subject : @"(No subject)";
    [doc appendAttributedString:[[[NSAttributedString alloc]
        initWithString:[subj stringByAppendingString:@"\n"]
            attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(16.0, YES), NSFontAttributeName,
                ink, NSForegroundColorAttributeName,
                titlePara, NSParagraphStyleAttributeName, nil]] autorelease]];

    NSMutableParagraphStyle *metaPara = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [metaPara setLineSpacing:2.0];
    for (NSArray *pair in metaPairs) {
        if ([pair count] < 2) continue;
        NSString *k = [pair objectAtIndex:0];
        NSString *v = [pair objectAtIndex:1];
        if (![v length]) continue;
        [doc appendAttributedString:[[[NSAttributedString alloc]
            initWithString:[NSString stringWithFormat:@"%@: ", k]
                attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(10.5, YES), NSFontAttributeName,
                    muted, NSForegroundColorAttributeName,
                    metaPara, NSParagraphStyleAttributeName, nil]] autorelease]];
        [doc appendAttributedString:[[[NSAttributedString alloc]
            initWithString:[v stringByAppendingString:@"\n"]
                attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(10.5, NO), NSFontAttributeName,
                    ink, NSForegroundColorAttributeName,
                    metaPara, NSParagraphStyleAttributeName, nil]] autorelease]];
    }

    [doc appendAttributedString:[[[NSAttributedString alloc]
        initWithString:@"\n"
            attributes:[NSDictionary dictionaryWithObject:LMFont(8.0, NO) forKey:NSFontAttributeName]] autorelease]];

    NSString *cleanBody = [(body ?: @"") stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    cleanBody = [cleanBody stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    if (![[cleanBody stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length]) {
        cleanBody = @"(No message text)";
    }
    NSMutableParagraphStyle *bodyPara = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [bodyPara setLineSpacing:3.0];
    NSMutableParagraphStyle *quotePara = [[bodyPara mutableCopy] autorelease];
    [quotePara setFirstLineHeadIndent:14.0];
    [quotePara setHeadIndent:14.0];
    NSDictionary *plainAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(11.0, NO), NSFontAttributeName,
        ink, NSForegroundColorAttributeName,
        bodyPara, NSParagraphStyleAttributeName, nil];
    NSDictionary *quoteAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(10.5, NO), NSFontAttributeName,
        muted, NSForegroundColorAttributeName,
        quotePara, NSParagraphStyleAttributeName, nil];

    NSArray *lines = [cleanBody componentsSeparatedByString:@"\n"];
    for (NSUInteger i = 0; i < [lines count]; i++) {
        NSString *line = [lines objectAtIndex:i];
        NSString *piece = (i + 1 < [lines count]) ? [line stringByAppendingString:@"\n"] : line;
        [doc appendAttributedString:[[[NSAttributedString alloc]
            initWithString:piece
                attributes:([line hasPrefix:@">"] ? quoteAttrs : plainAttrs)] autorelease]];
    }
    return doc;
}

- (void)printDraft:(id)sender {
    (void)sender;
    if (sending || finished || [LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return;
    NSString *subj = [[subjectField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *meta = [NSMutableArray array];
    if ([[self fromText] length]) [meta addObject:[NSArray arrayWithObjects:@"From", [self fromText], nil]];
    if ([[toField stringValue] length]) [meta addObject:[NSArray arrayWithObjects:@"To", [toField stringValue], nil]];
    if (ccField && [[ccField stringValue] length]) [meta addObject:[NSArray arrayWithObjects:@"Cc", [ccField stringValue], nil]];
    if (bccField && [[bccField stringValue] length]) [meta addObject:[NSArray arrayWithObjects:@"Bcc", [bccField stringValue], nil]];
    if ([files count]) {
        NSMutableArray *names = [NSMutableArray array];
        for (NSDictionary *f in files) {
            NSString *n = LMailString([f objectForKey:@"name"]);
            if ([n length]) [names addObject:n];
        }
        if ([names count]) [meta addObject:[NSArray arrayWithObjects:@"Attachments", [names componentsJoinedByString:@", "], nil]];
    }
    NSAttributedString *attr = LMMailBuildPrintableAttributedMessage(
        [subj length] ? subj : @"Draft Message", meta, [bodyView string]);
    LMTextPrintSource *src = [LMTextPrintSource sourceWithTitle:([subj length] ? subj : @"Draft Message")
                                                 attributedText:attr
                                                       subtitle:@"Draft"];
    LMPrintSheet *ps = [LMPrintSheet presentIn:window header:0 source:src delegate:nil];
    if (ps) [ps setTextScale:MailScale() touch:NO rightToLeft:MailRTL(surface)];
}

- (BOOL)lumenPrepareSessionExit {
    return !sending && ![LMReview activeIn:window] && ![LMPrintSheet activeIn:window] && (finished || !dirty || [self saveDraftNow]);
}
- (BOOL)windowShouldClose:(id)sender {
    if ([LMPrintSheet cancelActiveIn:window]) return NO;
    LMReview *active = [LMReview activeIn:window];
    if (active) { [active cancel:nil]; return NO; }
    if (sending) { [self setStatus:@"Waiting for delivery confirmation before closing." error:NO]; return NO; }
    return finished || [self saveDraftNow];
}

- (void)windowWillClose:(NSNotification *)n {
    if (!authorization || finished) { [self retire]; return; }
    // The person already chose Send, so closing the window leaves it waiting.
    if (away) return;
    away = [[LMActivity begin:@"Waiting to send mail" owner:self show:@selector(reveal:) stop:@selector(cancelWaiting:)] retain];
    LMTrace(@"Mail send: waiting away");
    [controller draftsChanged];
    [controller showBanner:@"In Outbox. It will be sent when you’re back online." kind:0];
}

- (void)retire {
    finished = YES;
    [self stopWaiting];
    [timer invalidate];
    [timer release];
    timer = nil;
    [[NSRunLoop currentRunLoop] cancelPerformSelectorsWithTarget:self];
    [self retain];
    [controller composerClosed:self];
    LMActivity *activity = away; away = nil;
    [activity finish]; [activity release];
    [self autorelease];
}
@end

// ============================================================================
// LMMailController
// ============================================================================

static NSString *LMErrorText(NSDictionary *reply) {
    id e = [reply objectForKey:@"error"];
    if ([e isKindOfClass:[NSString class]] && [e length]) return e;
    return nil;
}

static LMGlyph LMGlyphForKind(NSString *kind) {
    if ([kind isEqualToString:@"inbox"]) return LMGInbox;
    if ([kind isEqualToString:@"sent"]) return LMGSent;
    if ([kind isEqualToString:@"drafts"]) return LMGDrafts;
    if ([kind isEqualToString:@"archive"]) return LMGArchive;
    if ([kind isEqualToString:@"trash"]) return LMGTrash;
    return LMGFolder;
}

@interface LMMailController (Private)
- (NSArray *)navigationListKey;
- (NSArray *)navigationDetailKey;
- (void)requestSources;
- (NSDictionary *)sourceWithId:(NSString *)sid;
- (NSDictionary *)listLocation;
- (void)restoreLocation;
- (void)requestListLimit:(NSUInteger)limit;
- (void)reloadListView;
- (void)reloadDraftRows;
- (void)renderBody;
- (void)restyle;
- (NSMutableDictionary *)rowWithId:(NSString *)rid;
- (void)setBannerText:(NSString *)text kind:(int)kind actionTitle:(NSString *)title action:(SEL)action;
- (void)requestBodyFor:(NSString *)rid;
- (void)applyFlag:(NSString *)action toRowId:(NSString *)rid;
- (NSString *)inboxSourceForAccount:(NSString *)account;
- (LMComposer *)openComposerWithDraft:(NSDictionary *)draft focusBody:(BOOL)body how:(NSString *)how;
- (void)updateSelectionState;
- (void)handleBody:(NSDictionary *)reply;
- (void)applySourcesReply:(NSDictionary *)reply;
- (void)handleVersion:(NSDictionary *)reply;
- (void)handleWrite:(NSDictionary *)reply tag:(NSString *)tag;
- (void)finishAttachment:(NSDictionary *)reply context:(NSDictionary *)ctx;
- (void)searchFired:(NSTimer *)timer;
- (void)showDrafts:(id)sender;
@end

@interface LMMailHTMLPrintSource : NSObject <LMPrintSource> {
@public
    NSString *jobTitle;
    NSArray *metaPairs;
    NSData *htmlPDFData;
    LMTextPrintSource *plainFallback;
    struct _PopplerDocument *popplerDoc;
    struct _PopplerPage *popplerPage;
    NSSize htmlSize;
}
@end

@implementation LMMailHTMLPrintSource
- (void)dealloc {
    if (popplerPage) g_object_unref(popplerPage);
    if (popplerDoc) g_object_unref(popplerDoc);
    [jobTitle release];
    [metaPairs release];
    [htmlPDFData release];
    [plainFallback release];
    [super dealloc];
}
- (BOOL)ensureLoaded {
    if (popplerPage) return YES;
    if (![htmlPDFData length]) return NO;
    GBytes *bytes = g_bytes_new([htmlPDFData bytes], [htmlPDFData length]);
    popplerDoc = poppler_document_new_from_bytes(bytes, NULL, NULL);
    g_bytes_unref(bytes);
    if (popplerDoc && poppler_document_get_n_pages(popplerDoc) >= 1) {
        popplerPage = poppler_document_get_page(popplerDoc, 0);
        if (popplerPage) {
            double w = 0, h = 0;
            poppler_page_get_size(popplerPage, &w, &h);
            htmlSize = NSMakeSize(MAX(1.0, w), MAX(1.0, h));
        }
    }
    return popplerPage != NULL;
}
- (NSString *)printJobTitle { return [jobTitle length] ? jobTitle : @"Mail Message"; }
- (NSString *)appOptionLabel { return @"Format"; }
- (NSArray *)appOptionChoices { return [NSArray arrayWithObjects:@"Formatted HTML", @"Plain Text", nil]; }
- (NSInteger)defaultAppOptionIndex { return 0; }

- (CGFloat)envelopeHeightForWidth:(CGFloat)availW {
    (void)availW;
    CGFloat h = 24.0;
    for (NSArray *pair in metaPairs) {
        if ([pair count] >= 2 && [[pair objectAtIndex:1] length]) h += 15.0;
    }
    return h + 14.0;
}

- (NSUInteger)htmlPageCountForSettings:(LMPrintSettings *)settings
                             outScale:(CGFloat *)outScale
                           outPage1H:(CGFloat *)outPage1H
                           outPageNH:(CGFloat *)outPageNH {
    if (![self ensureLoaded]) return 1;
    NSSize paper = [settings orientedPaperSize];
    NSRect printable = NSMakeRect(36.0, 36.0, MAX(72.0, paper.width - 72.0), MAX(72.0, paper.height - 72.0));
    CGFloat userFactor = ([settings scaleMode] == LMPrintScaleCustom) ? ([settings scalePercent] / 100.0) : 1.0;
    CGFloat fitScale = (NSWidth(printable) / MAX(1.0, htmlSize.width)) * userFactor;
    if (!isfinite(fitScale) || fitScale <= 0.05) fitScale = 1.0;
    CGFloat runningH = 20.0;
    CGFloat envH = [self envelopeHeightForWidth:NSWidth(printable)];
    CGFloat p1H = MAX(72.0, NSHeight(printable) - runningH - envH);
    CGFloat pNH = MAX(72.0, NSHeight(printable) - runningH);
    CGFloat totalScaledH = htmlSize.height * fitScale;
    NSUInteger pages = 1;
    if (totalScaledH > p1H + 1.0) {
        pages += (NSUInteger)ceil((totalScaledH - p1H) / pNH);
    }
    if (outScale) *outScale = fitScale;
    if (outPage1H) *outPage1H = p1H;
    if (outPageNH) *outPageNH = pNH;
    return MAX((NSUInteger)1, pages);
}

- (NSUInteger)printPageCountForSettings:(LMPrintSettings *)settings {
    if ([settings appOptionIndex] == 1) return [plainFallback printPageCountForSettings:settings];
    return [self htmlPageCountForSettings:settings outScale:NULL outPage1H:NULL outPageNH:NULL];
}

- (void)drawEnvelopeAndRunningHeaderPage:(NSUInteger)oneBasedPage
                              totalPages:(NSUInteger)totalPages
                                  inRect:(NSRect)printable
                              monochrome:(BOOL)mono
                              outBodyTop:(CGFloat *)outBodyTop {
    NSColor *ink = mono ? [NSColor colorWithCalibratedWhite:0.12 alpha:1.0]
                        : [NSColor colorWithCalibratedRed:0.10 green:0.13 blue:0.19 alpha:1.0];
    NSColor *muted = mono ? [NSColor colorWithCalibratedWhite:0.38 alpha:1.0]
                          : [NSColor colorWithCalibratedRed:0.35 green:0.40 blue:0.49 alpha:1.0];
    NSColor *rule = [NSColor colorWithCalibratedWhite:0.84 alpha:1.0];

    CGFloat y = NSMinY(printable);
    NSDictionary *runAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(9.0, NO), NSFontAttributeName, muted, NSForegroundColorAttributeName, nil];
    NSString *pageStr = [NSString stringWithFormat:@"Page %lu of %lu",
                         (unsigned long)oneBasedPage, (unsigned long)totalPages];
    NSSize ps = [pageStr sizeWithAttributes:runAttrs];
    [pageStr drawAtPoint:NSMakePoint(NSMaxX(printable) - ps.width, y) withAttributes:runAttrs];
    NSString *headLeft = LMFit([self printJobTitle], MAX(40.0, NSWidth(printable) - ps.width - 12.0), runAttrs);
    [headLeft drawAtPoint:NSMakePoint(NSMinX(printable), y) withAttributes:runAttrs];
    y += 16.0;
    [rule setFill];
    NSRectFill(NSMakeRect(NSMinX(printable), y, NSWidth(printable), 0.5));
    y += 6.0;

    if (oneBasedPage == 1) {
        NSDictionary *subjAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(15.0, YES), NSFontAttributeName, ink, NSForegroundColorAttributeName, nil];
        NSString *subjFit = LMFit([self printJobTitle], NSWidth(printable), subjAttrs);
        [subjFit drawAtPoint:NSMakePoint(NSMinX(printable), y) withAttributes:subjAttrs];
        y += 22.0;

        NSDictionary *kAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(10.0, YES), NSFontAttributeName, muted, NSForegroundColorAttributeName, nil];
        NSDictionary *vAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(10.0, NO), NSFontAttributeName, ink, NSForegroundColorAttributeName, nil];
        for (NSArray *pair in metaPairs) {
            if ([pair count] < 2 || ![[pair objectAtIndex:1] length]) continue;
            NSString *kStr = [NSString stringWithFormat:@"%@: ", [pair objectAtIndex:0]];
            NSSize ks = [kStr sizeWithAttributes:kAttrs];
            [kStr drawAtPoint:NSMakePoint(NSMinX(printable), y) withAttributes:kAttrs];
            NSString *vFit = LMFit([pair objectAtIndex:1], MAX(40.0, NSWidth(printable) - ks.width), vAttrs);
            [vFit drawAtPoint:NSMakePoint(NSMinX(printable) + ks.width, y) withAttributes:vAttrs];
            y += 15.0;
        }
        y += 5.0;
        [rule setFill];
        NSRectFill(NSMakeRect(NSMinX(printable), y, NSWidth(printable), 0.75));
        y += 8.0;
    }
    if (outBodyTop) *outBodyTop = y;
}

- (void)drawPrintPage:(NSUInteger)oneBasedPage inRect:(NSRect)paperRect settings:(LMPrintSettings *)settings {
    if ([settings appOptionIndex] == 1 || ![self ensureLoaded]) {
        [plainFallback drawPrintPage:oneBasedPage inRect:paperRect settings:settings];
        return;
    }
    CGFloat fitScale = 1.0, p1H = 0, pNH = 0;
    NSUInteger totalPages = [self htmlPageCountForSettings:settings outScale:&fitScale outPage1H:&p1H outPageNH:&pNH];
    if (oneBasedPage < 1 || oneBasedPage > totalPages) return;

    NSRect printable = NSInsetRect(paperRect, 36.0, 36.0);
    CGFloat bodyTop = NSMinY(printable);
    BOOL mono = [settings monochrome];
    [self drawEnvelopeAndRunningHeaderPage:oneBasedPage
                                totalPages:totalPages
                                    inRect:printable
                                monochrome:mono
                                outBodyTop:&bodyTop];

    CGFloat sliceY = (oneBasedPage == 1) ? 0.0 : (p1H + (CGFloat)(oneBasedPage - 2) * pNH);
    CGFloat sliceH = MIN((oneBasedPage == 1) ? p1H : pNH, MAX(0.0, htmlSize.height * fitScale - sliceY));
    CGFloat sliceW = MIN(NSWidth(printable), htmlSize.width * fitScale);
    if (sliceH <= 1.0 || sliceW <= 1.0) return;

    CGFloat density = 2.5;
    int pxW = (int)MAX(1, llround(sliceW * density));
    int pxH = (int)MAX(1, llround(sliceH * density));
    cairo_surface_t *surf = cairo_image_surface_create(CAIRO_FORMAT_RGB24, pxW, pxH);
    if (cairo_surface_status(surf) != CAIRO_STATUS_SUCCESS) {
        cairo_surface_destroy(surf);
        return;
    }
    cairo_t *cr = cairo_create(surf);
    cairo_set_source_rgb(cr, 1.0, 1.0, 1.0);
    cairo_paint(cr);
    cairo_scale(cr, density, density);
    cairo_translate(cr, 0.0, -sliceY);
    cairo_scale(cr, fitScale, fitScale);
    poppler_page_render_for_printing((PopplerPage *)popplerPage, cr);
    BOOL ok = (cairo_status(cr) == CAIRO_STATUS_SUCCESS);
    cairo_destroy(cr);
    cairo_surface_flush(surf);

    if (ok && cairo_surface_status(surf) == CAIRO_STATUS_SUCCESS) {
        NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
            pixelsWide:pxW pixelsHigh:pxH bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO
            isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:3 * pxW bitsPerPixel:24] autorelease];
        unsigned char *dst = [rep bitmapData];
        const unsigned char *src = cairo_image_surface_get_data(surf);
        int stride = cairo_image_surface_get_stride(surf);
        if (dst && src) {
            for (int j = 0; j < pxH; j++) {
                const uint32_t *row = (const uint32_t *)(src + j * stride);
                for (int x = 0; x < pxW; x++) {
                    unsigned char r = (row[x] >> 16) & 0xff;
                    unsigned char g = (row[x] >> 8) & 0xff;
                    unsigned char b = row[x] & 0xff;
                    if (mono) {
                        unsigned char lum = (unsigned char)((2126u * r + 7152u * g + 722u * b + 5000u) / 10000u);
                        r = g = b = lum;
                    }
                    *dst++ = r;
                    *dst++ = g;
                    *dst++ = b;
                }
            }
            NSImage *img = [[[NSImage alloc] initWithSize:NSMakeSize(sliceW, sliceH)] autorelease];
            [rep setSize:NSMakeSize(sliceW, sliceH)];
            [img addRepresentation:rep];
            [img drawInRect:NSMakeRect(NSMinX(printable), bodyTop, sliceW, sliceH)
                   fromRect:NSZeroRect
                  operation:NSCompositeCopy
                   fraction:1.0
             respectFlipped:YES
                      hints:nil];
        }
    }
    cairo_surface_destroy(surf);
}
@end

@implementation LMMailController

- (id)init {
    if (!(self = [super init])) return nil;
    drafts = [[LMailDraftStore alloc] initWithDirectory:[LMailDraftStore defaultDirectory]];
    composers = [[NSMutableArray alloc] init];
    pendingMailtoURLs = [[NSMutableArray alloc] init];
    discarded = [NSMutableArray new];
    olderDiscards = [[drafts discardedIdentifiers] count] > 0;
    locations = [NSMutableDictionary new];
    localDrafts = [[drafts allDrafts] retain];
    rows = [[NSMutableArray alloc] init];
    attachmentStates = [[NSMutableDictionary alloc] init];
    attachmentFiles = [[NSMutableDictionary alloc] init];
    pendingWrites = [[NSMutableDictionary alloc] init];
    layouts = [NSOperationQueue new];
    [layouts setMaxConcurrentOperationCount:2];
    documentCache = [NSCache new];
    [documentCache setCountLimit:8];
    [documentCache setTotalCostLimit:16 * 1024 * 1024];
    query = [@"" retain];
    searchTokens = [[NSMutableArray alloc] init];
    knownSendersByAccount = [[NSMutableDictionary alloc] init];
    id savedZoom = [[NSUserDefaults standardUserDefaults] objectForKey:LMReadingZoomKey];
    readingZoom = [savedZoom isKindOfClass:[NSNumber class]] ? LMZoomTextScale([savedZoom doubleValue]) : 1;
    page = LMList;
    return self;
}

- (void)dealloc {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(flushPendingMailto) object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [client invalidate]; [client release];
    [localStore release];
    [summaryCard release]; [summaryKey release];
    [navigationListVisit release]; [navigationDetailVisit release];
    [pulse setWorkingDelayed:NO];
    [listProgress setWorkingDelayed:NO];
    [layouts cancelAllOperations]; [layouts release]; [layoutJob release];
    [browserTask release];
    [documentCache release]; [documentView release]; [bodyText release];
    [searchTimer invalidate];
    [searchTokens release]; [searchReturnSourceId release]; [knownSendersByAccount release];
    [discarded release]; [locations release]; [searchOrigin release]; [localDrafts release];
    [drafts release]; [composers release]; [pendingMailtoURLs release]; [window release];
    [sources release]; [source release]; [rows release];
    [listStatus release]; [listError release]; [query release]; [phaseText release];
    [selectedId release]; [selectedRow release]; [bodyError release];
    [notificationTarget release]; [wantedMessage release]; [wantedSources release];
    [attachmentStates release]; [attachmentFiles release]; [savedAttachment release]; [savedOpening stop]; [savedOpening release]; [pendingWrites release]; [bannerText release]; [pendingLocation release];
    [super dealloc];
}

// ---- Accessors -------------------------------------------------------------

- (NSWindow *)window { return window; }
- (int)layoutMode { return mode; }
- (BOOL)isHeaderStacked { return headerStacked; }
- (CGFloat)bannerNudgeOffset {
    if (LMSpringAdvance(&bannerNudge, LMMotionNow())) LMRequestFrame(surface, &bannerNudgeReq);
    return LMReducedMotion() ? 0.0 : round(bannerNudge.value);
}
- (LMPhase)phase { return phase; }
- (NSString *)phaseText { return phaseText; }
- (NSRect)sidebarRect { return sidebarRect; }
- (NSRect)listRect { return listRect; }
- (NSRect)readerRect { return readerRect; }
- (BOOL)showsSidebar { return showSidebar; }
- (BOOL)showsSidebarFooter { return localStore == nil; }
- (BOOL)isLocalMode { return localStore != nil; }
- (NSString *)localAccountName { return [localStore accountName] ?: @"Local"; }
- (BOOL)showsList { return showList; }
- (BOOL)showsReader { return showReader; }
- (NSString *)bannerText { return bannerText; }
- (CGFloat)statusOffset { return LMValueOffset(&statusMotion,surface); }
- (BOOL)hasStatusAction { return bannerAction != NULL; }
- (int)bannerKind { return bannerKind; }
- (NSArray *)listRows { return rows; }
- (NSString *)selectedSourceId { return [source objectForKey:@"source"]; }
- (NSString *)sourceKind { return LMailString([source objectForKey:@"kind"]); }
- (BOOL)isDraftView { return [[self selectedSourceId] isEqual:LMDraftsSource] || [[self selectedSourceId] isEqual:LMOutboxSource]; }
- (BOOL)hasMoreRows { return hasMore; }
- (BOOL)isLoadingMore { return loadingMore; }
- (BOOL)isLoadingList { return loadingList; }
- (NSString *)listError { return listError; }
- (NSString *)query { return query; }
- (NSString *)selectedRowId { return selectedId; }
- (NSDictionary *)selectedRow { return selectedRow; }
- (BOOL)isBodyLoading { return bodyLoading; }
- (NSString *)bodyError { return bodyError; }
- (BOOL)sourceReadonly { return LMailBool([source objectForKey:@"readonly"]) || [self isDraftView]; }
- (BOOL)canWriteCurrentSource { return (client != nil || localStore != nil) && ![self sourceReadonly]; }

- (NSString *)sourceTitle {
    return LMailString([source objectForKey:@"name"]);
}

- (NSString *)countText {
    if (total <= 0) return [rows count] ? [NSString stringWithFormat:@"%lu messages", (unsigned long)[rows count]] : @"";
    NSString *unit = [query length] ? (total == 1 ? @"match" : @"matches") : (total == 1 ? @"message" : @"messages");
    NSString *number = LMFormatInteger(total);
    return [NSString stringWithFormat:@"%@ %@", number, unit];
}

- (NSString *)sourceSubtitle {
    NSMutableArray *parts = [NSMutableArray array];
    NSString *account = LMailString([source objectForKey:@"account"]);
    if ([account length]) [parts addObject:account];
    if ([self isDraftView]) [parts addObject:[self countText]];
    else {
        if (!loadingList && [rows count] && total > 0) [parts addObject:[self countText]];
        NSString *status = [listStatus length] ? listStatus : LMailString([source objectForKey:@"status"]);
        // A page range repeats the total. Preserve server notices such as POP search limits.
        if ([status hasPrefix:@"Showing "] || [status integerValue] > 0) {
            NSRange note = [status rangeOfString:@"; "];
            status = note.location == NSNotFound ? nil : [status substringFromIndex:NSMaxRange(note)];
        }
        if (loadingList) status = refreshing ? @"Refreshing…" : @"Loading…";
        if ([status length]) [parts addObject:status];
    }
    return [parts componentsJoinedByString:@" · "];
}

- (NSString *)emptyListTitle {
    switch (phase) {
        case LMPhaseLoading: return @"Loading mail…";
        case LMPhaseNoAccounts: return @"No mail accounts";
        case LMPhaseError: return @"Mail isn’t available";
        case LMPhaseUnavailable: return @"Accounts aren’t available";
        default: break;
    }
    if (!source || loadingList) return [query length] ? @"Searching…" : @"Loading messages…";
    if ([listError length]) return @"Couldn’t load messages";
    if ([query length]) return @"No results";
    if ([[self selectedSourceId] isEqual:LMOutboxSource]) return @"Outbox is empty";
    if ([self isDraftView]) return @"No unsent drafts";
    return @"No messages";
}

- (NSString *)emptyListDetail {
    switch (phase) {
        case LMPhaseLoading: return @"";
        case LMPhaseNoAccounts: return @"Add an account in Settings to read and send mail here.";
        case LMPhaseError: return [phaseText length] ? phaseText : @"Online Accounts didn’t answer. Try again in a moment.";
        case LMPhaseUnavailable: return @"Online mail works in your personal LumenStep session. Local Mail is still available.";
        default: break;
    }
    if (!source || loadingList) return @"";
    if ([listError length]) return listError;
    if ([query length]) return [NSString stringWithFormat:@"Nothing in %@ matches “%@”.", [self sourceTitle], query];
    if ([[self selectedSourceId] isEqual:LMOutboxSource]) return @"Messages waiting to be sent and delivery problems appear here.";
    if ([self isDraftView]) return @"Messages you start writing and don’t send are kept here.";
    return [NSString stringWithFormat:@"%@ is empty.", [self sourceTitle]];
}

- (NSArray *)attachmentKey:(NSUInteger)index {
    return [NSArray arrayWithObjects:[self selectedSourceId], selectedId, [NSNumber numberWithUnsignedInteger:index], nil];
}

- (int)attachmentStateAtIndex:(NSUInteger)index {
    return [[attachmentStates objectForKey:[self attachmentKey:index]] intValue];
}

// ---- Sidebar ----------------------------------------------------------------

- (NSArray *)sidebarItems {
    NSMutableArray *items = [NSMutableArray array];
    NSMutableArray *accounts = [NSMutableArray array];
    for (NSDictionary *s in sources) {
        NSString *a = LMailString([s objectForKey:@"account"]);
        if (![accounts containsObject:a]) [accounts addObject:a];
    }
    NSString *current = [self selectedSourceId];
    for (NSString *account in accounts) {
        [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES], @"header",
            [account length] ? account : @"Mail", @"title", nil]];
        for (NSDictionary *s in sources) {
            if (![LMailString([s objectForKey:@"account"]) isEqual:account]) continue;
            NSString *sid = LMailString([s objectForKey:@"source"]);
            [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:sid, @"source", account, @"account",
                LMailString([s objectForKey:@"name"]), @"title",
                [NSNumber numberWithInt:LMGlyphForKind(LMailString([s objectForKey:@"kind"]))], @"glyph",
                [NSNumber numberWithBool:[sid isEqual:current]], @"selected", nil]];
        }
    }
    NSUInteger outbox = 0;
    for (NSDictionary *d in localDrafts) if ([LMailString([d objectForKey:@"delivery"]) length]) outbox++;
    NSUInteger pending = [localDrafts count]-outbox;
    {
        [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES], @"header", @"On this computer", @"title", nil]];
        [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:LMDraftsSource, @"source", @"Unsent Drafts", @"title",
            [NSNumber numberWithInt:LMGDrafts], @"glyph", [NSNumber numberWithBool:[LMDraftsSource isEqual:current]], @"selected",
            [NSNumber numberWithUnsignedInteger:pending], @"badge", nil]];
        [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:LMOutboxSource, @"source", @"Outbox", @"title",
            [NSNumber numberWithInt:LMGSent], @"glyph", [NSNumber numberWithBool:[LMOutboxSource isEqual:current]], @"selected",
            [NSNumber numberWithUnsignedInteger:outbox], @"badge", nil]];
    }
    return items;
}

// ---- Startup ----------------------------------------------------------------

- (LMPill *)pill:(NSString *)title style:(LMPillStyle)style glyph:(LMGlyph)glyph action:(SEL)action {
    LMPill *p = [[[LMPill alloc] initWithTitle:title style:style glyph:glyph target:self action:action] autorelease];
    [surface addSubview:p];
    return p;
}

- (NSScrollView *)scrollViewWithDocument:(NSView *)doc {
    LMScrollView *s = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [s setScrollTextScale:MailScale()];
    [s setBorderType:NSNoBorder];
    [s setHasVerticalScroller:YES];
    [s setHasHorizontalScroller:NO];
    [s setAutohidesScrollers:YES];
    [s setDrawsBackground:YES];
    [s setDocumentView:doc];
    [surface addSubview:s];
    return s;
}

static NSString *LMResolveLocalMailDirectory(BOOL *isLocalMode, NSString **accountName) {
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    BOOL explicitLocal = NO;
    NSString *explicitDir = nil;
    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *arg = [args objectAtIndex:i];
        if ([arg isEqualToString:@"--local-mail"]) {
            explicitLocal = YES;
        } else if ([arg isEqualToString:@"-LOCALMAILDIR"] && i + 1 < [args count]) {
            explicitLocal = YES;
            explicitDir = [args objectAtIndex:++i];
        }
    }
    NSString *defaultsDir = [[NSUserDefaults standardUserDefaults] stringForKey:@"LOCALMAILDIR"];
    if ([defaultsDir length]) {
        explicitLocal = YES;
        if (![explicitDir length]) explicitDir = defaultsDir;
    }
    const char *envLocal = getenv("LUMEN_MAIL_LOCAL_DIR");
    if (envLocal && envLocal[0]) {
        explicitLocal = YES;
        if (![explicitDir length]) explicitDir = [NSString stringWithUTF8String:envLocal];
    }
    const char *legacy = getenv("LUMEN_MAIL_LEGACY");
    if (legacy && legacy[0] && strcmp(legacy, "0") != 0) explicitLocal = YES;

    const char *persEnv = getenv("LUMEN_PERSONAL");
    BOOL personal = (persEnv != NULL && persEnv[0] != '\0');
    if (!explicitLocal && personal) {
        *isLocalMode = NO;
        if (accountName) *accountName = nil;
        return nil;
    }
    *isLocalMode = YES;
    if (accountName) *accountName = personal ? @"Local" : @"Studio";
    if ([explicitDir length]) return explicitDir;
    if (personal) return [LMailHome() stringByAppendingPathComponent:@"Mailboxes"];
    return @"/tmp/Mailboxes";
}

static NSString *LMResolveSeedDirectory(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    const char *envSeed = getenv("LUMEN_MAIL_SEED");
    if (envSeed && envSeed[0]) {
        NSString *p = [NSString stringWithUTF8String:envSeed];
        if ([fm fileExistsAtPath:p]) return p;
    }
    for (NSString *cand in [NSArray arrayWithObjects:@"/seed", @"/mail-seed", nil]) {
        if ([fm fileExistsAtPath:cand]) return cand;
    }
    return nil;
}

- (void)updateWindowTitle {
    if (localStore) {
        NSString *folder = [self sourceTitle];
        [window setTitle:[NSString stringWithFormat:@"Local - %@", [folder length] ? folder : @"Inbox"]];
    } else {
        [window setTitle:@"Mail"];
    }
}

- (void)loadLocalFolder {
    if (!localStore || !source || [self isDraftView]) return;
    NSDictionary *reply = [localStore listFolder:[self sourceTitle] query:query offset:0 limit:localLimit];
    NSArray *list = [reply objectForKey:@"rows"];
    [rows setArray:list ?: [NSArray array]];
    [self recordKnownSenders:rows];
    total = LMailNumber([reply objectForKey:@"total"]);
    hasMore = LMailBool([reply objectForKey:@"more"]);
    loadingList = NO;
    refreshing = NO;
    [listStatus release]; listStatus = nil;
    [listError release]; listError = nil;
    [self updateWindowTitle];
    if (!demoLoggedInitial) {
        demoLoggedInitial = YES;
        NSLog(@"Demo: %lu rows, %d selected", (unsigned long)[rows count], selectedId ? 1 : 0);
    } else {
        NSLog(@"Mail view: %@, %lu visible", [self sourceTitle], (unsigned long)[rows count]);
    }
    LMTrace(@"Mail view: %@ rows=%lu more=%d total=%lld", [self sourceTitle], (unsigned long)[rows count], hasMore, total);
}

- (void)startApplication {
    NSUInteger mask = NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask;
    LMWindow *win = [[LMWindow alloc] initWithContentRect:NSMakeRect(100, 100, 1280, 820) styleMask:mask
                                                  backing:NSBackingStoreBuffered defer:NO];
    [win setTitle:@"Mail"];
    [win setAcceptsMouseMovedEvents:YES];
    [win setReleasedWhenClosed:NO];
    [win setContentMinSize:NSMakeSize(LMLayoutCompactMin, 480)];
    [win setDelegate:(id)self];
    [win setMailController:self];
    window = win;
    surface = [[[LMSurface alloc] initWithController:self] autorelease];
    [surface setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [window setContentView:surface];

    sidebarView = [[[LMSidebarView alloc] initWithController:self] autorelease];
    [sidebarView setAutoresizingMask:NSViewWidthSizable];
    sidebarScroll = [self scrollViewWithDocument:sidebarView];
    listView = [[[LMListView alloc] initWithController:self] autorelease];
    [listView setAutoresizingMask:NSViewWidthSizable];
    listScroll = [self scrollViewWithDocument:listView];
    [[listScroll contentView] setPostsBoundsChangedNotifications:YES];
    readerHeader = [[[LMReaderHeader alloc] initWithController:self] autorelease];
    headerScroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [headerScroll setBorderType:NSNoBorder];
    [headerScroll setDrawsBackground:NO];
    [headerScroll setDocumentView:readerHeader];
    [surface addSubview:headerScroll];

    documentView = [[LMDocumentView alloc] initWithFrame:NSMakeRect(0, 0, 600, 400)];
    [documentView setController:self];
    bodyText = [[LMBodyText alloc] initWithFrame:NSMakeRect(0, 0, 600, 400)];
    [bodyText setZoomController:self];
    [bodyText setEditable:NO];
    [bodyText setSelectable:YES];
    [bodyText setRichText:NO];
    [bodyText setDelegate:(id)self];
    [bodyText setVerticallyResizable:YES];
    [bodyText setHorizontallyResizable:NO];
    [bodyText setAutoresizingMask:NSViewWidthSizable];
    [bodyText setTextContainerInset:NSMakeSize(24, 18)];
    [[bodyText textContainer] setWidthTracksTextView:YES];
    pulse = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, LMSizeLoadingContainer, LMSizeLoadingContainer)] autorelease];
    [pulse setContained:YES];
    [pulse setLabel:@"Loading message"];
    [pulse setActive:NO];
    [surface addSubview:pulse];
    listProgress = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
    [listProgress setWavy:YES];
    [listProgress setThickness:LMSizeProgressTrack];
    [listProgress setCompleted:0 total:0 label:@"Syncing mailbox"];
    [listProgress setActive:NO];
    [surface addSubview:listProgress];
    bodyScroll = [self scrollViewWithDocument:bodyText];
    [[bodyScroll contentView] setCopiesOnScroll:NO];
    summaryCard = [[LMSummaryCard alloc] initWithDelegate:self];
    [surface addSubview:summaryCard];

    searchField = [[[NSSearchField alloc] initWithFrame:NSMakeRect(0, 0, 300, 28)] autorelease];
    [searchField setFont:LMFont(12.5, NO)];
    [[searchField cell] setPlaceholderString:@"Search this mailbox"];
    NSButtonCell *cancel = [[searchField cell] cancelButtonCell];
    [cancel setTarget:self];
    [cancel setAction:@selector(clearSearch:)];
    [searchField setDelegate:(id)self];
    [surface addSubview:searchField];

    searchTokenBar = [[[LMSearchTokenBar alloc] initWithController:self] autorelease];
    [searchTokenBar setHidden:YES];
    [surface addSubview:searchTokenBar];

    composeBtn = [self pill:@"Compose" style:LMPillPrimary glyph:LMGCompose action:@selector(composeMessage:)];
    refreshBtn = [self pill:@"" style:LMPillSecondary glyph:LMGRefresh action:@selector(refreshMail:)];
    mailboxesBtn = [self pill:@"Folders" style:LMPillGhost glyph:LMGSidebar action:@selector(navigateBack:)];
    backBtn = [self pill:@"Messages" style:LMPillGhost glyph:LMGBack action:@selector(navigateBack:)];
    replySplit = [[[LMSplitButton alloc] initWithFrame:NSZeroRect title:@"Reply" target:self action:@selector(replyToMessage:)] autorelease];
    [replySplit setIcon:LMIconUndo];
    [replySplit setOutlined:YES];
    [replySplit setFont:LMFont(12.5, NO)];
    [replySplit setPrimaryLabel:@"Reply (Ctrl+R)"];
    [replySplit setMenuLabel:@"More reply and forward actions"];
    [replySplit setMenuProvider:self];
    [surface addSubview:replySplit];
    readBtn = [self pill:@"Mark Unread" style:LMPillSecondary glyph:LMGMail action:@selector(toggleRead:)];
    starBtn = [self pill:@"Star" style:LMPillSecondary glyph:LMGStar action:@selector(toggleStar:)];
    summarizeBtn = [self pill:@"Summarize" style:LMPillSecondary glyph:LMGSummary action:@selector(summarizeMessage:)];
    [summarizeBtn setToolTip:@"Summarize on This Device"];
    prevBtn = [self pill:@"" style:LMPillGhost glyph:LMGPrev action:@selector(selectPreviousMessage:)];
    nextBtn = [self pill:@"" style:LMPillGhost glyph:LMGNext action:@selector(selectNextMessage:)];
    editDraftBtn = [self pill:@"Edit Draft" style:LMPillPrimary glyph:LMGEdit action:@selector(editDraft:)];
    discardDraftBtn = [self pill:@"Discard" style:LMPillDanger glyph:LMGTrash action:@selector(discardDraft:)];
    localBtn = [self pill:@"Local Mail" style:LMPillSecondary glyph:LMGMail action:@selector(openLocalMail:)];
    accountsBtn = [self pill:@"Accounts" style:LMPillSecondary glyph:LMGGear action:@selector(openAccountSettings:)];
    emptyBtn = [self pill:@"" style:LMPillSecondary glyph:LMGNone action:@selector(emptyAction:)];
    bannerBtn = [self pill:@"" style:LMPillSecondary glyph:LMGNone action:@selector(bannerActionFired:)];
    bannerDismiss = [self pill:@"Dismiss" style:LMPillSecondary glyph:LMGNone action:@selector(dismissBanner:)];

    readingBtn = [self pill:@"Reading" style:LMPillSecondary glyph:LMGGear action:@selector(readingSettings:)];
    [readingBtn setToolTip:@"Reading Settings"];
    zoomButton = [[[LMZoomResetPill alloc] initWithTitle:@"" style:LMPillGhost glyph:LMGNone
        target:self action:@selector(resetReadingZoom:)] autorelease];
    [zoomButton setToolTip:@"Reset Reading Zoom (Ctrl+0)"];
    [zoomButton setHidden:YES];
    [surface addSubview:zoomButton];
    [composeBtn setToolTip:@"Compose"];
    [refreshBtn setToolTip:@"Get New Mail"];
    [prevBtn setToolTip:@"Previous Message"];
    [nextBtn setToolTip:@"Next Message"];
    [searchField setToolTip:@"Search this mailbox"];
    if (LMHeaderClass()) [LMHeaderClass() attachTo:surface title:@"Mail"];
    searchPopover = [[[LMSearchPopover alloc] initWithController:self] autorelease];
    [searchPopover setHidden:YES];
    [surface addSubview:searchPopover];
    readingPanel = [[[LMReadingPanel alloc] initWithController:self] autorelease];
    [readingPanel setHidden:YES];
    [surface addSubview:readingPanel];
    linkSheet = [[[LMLinkSheet alloc] initWithController:self] autorelease];
    [surface addSubview:linkSheet];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:@"GSThemeDidActivateNotification" object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(listScrolled:) name:NSViewBoundsDidChangeNotification object:[listScroll contentView]];
    [nc addObserver:self selector:@selector(searchChanged:) name:NSControlTextDidChangeNotification object:searchField];

    BOOL wantsLocal = NO;
    NSString *localAccount = nil;
    NSString *localDir = LMResolveLocalMailDirectory(&wantsLocal, &localAccount);
    if (wantsLocal && [localDir length]) {
        BOOL personal = getenv("LUMEN_PERSONAL") != NULL && getenv("LUMEN_PERSONAL")[0] != '\0';
        [LMailMboxStore prepareDirectory:localDir seedDirectory:(personal ? nil : LMResolveSeedDirectory())];
        localStore = [[LMailMboxStore alloc] initWithDirectory:localDir accountName:localAccount];
        localLimit = 1000;
        phase = LMPhaseReady;
        sources = [[localStore sources] retain];
        NSDictionary *inbox = [self sourceWithId:@"mbox:Inbox"] ?: [sources firstObject];
        if (inbox) {
            source = [inbox retain];
            [self loadLocalFolder];
        } else {
            [self updateWindowTitle];
        }
        initialSourcesDone = YES;
    } else if ([LMAccountClient available]) {
        client = [[LMAccountClient alloc] initWithService:@"mail" target:self];
        phase = LMPhaseLoading;
    } else {
        phase = LMPhaseUnavailable;
    }
    [self restyle];
    [self layoutAll];
    [window center];
    [window setInitialFirstResponder:listView];
    [[LMLifetime shared] openWindow:window];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:listView];
    [NSApp activateIgnoringOtherApps:YES];
    if (client) {
        [self requestSources];
        [NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(openNotification:) userInfo:nil repeats:YES];
    }
    NSUInteger pending = [localDrafts count];
    LMTrace(@"Reading defaults: %@ pictures=%d", LMPreferHTML() ? @"HTML" : @"text", LMAutoPictures());
    LMTrace(@"Mail started: available=%d drafts=%lu", (client != nil || localStore != nil), (unsigned long)pending);
}

- (void)appearanceChanged:(NSNotification *)n {
    NSPoint anchor = [[bodyScroll contentView] bounds].origin;
    [self restyle];
    [self layoutAll];
    [[bodyScroll contentView] scrollToPoint:anchor];
    [surface setNeedsDisplay:YES];
    for (NSView *v in [surface subviews]) [v setNeedsDisplay:YES];
    [[listScroll contentView] setNeedsDisplay:YES];
    [listView setNeedsDisplay:YES];
    [sidebarView setNeedsDisplay:YES];
}

- (void)restyle {
    LMPalette p = LMPaletteCurrent();
    [searchField setDrawsBackground:YES];
    [searchField setBackgroundColor:LMRawColor(p.controlBg)];
    [searchField setTextColor:LMRawColor(p.ink)];
    LMSyncTextFieldEditor(searchField);
    [searchTokenBar setNeedsDisplay:YES];
    [searchPopover restyle];
    for (NSArray *pair in [NSArray arrayWithObjects:
            [NSArray arrayWithObjects:sidebarScroll, [NSNumber numberWithInt:kSidebarBg], nil],
            [NSArray arrayWithObjects:listScroll, [NSNumber numberWithInt:kListBg], nil],
            [NSArray arrayWithObjects:bodyScroll, [NSNumber numberWithInt:kWhite], nil], nil]) {
        NSScrollView *s = [pair objectAtIndex:0];
        NSColor *c = LMSurfaceColor([[pair objectAtIndex:1] intValue]);
        [s setBackgroundColor:c];
        [[s contentView] setBackgroundColor:c];
    }
    [bodyText setBackgroundColor:LMSurfaceColor(kWhite)];
    LMConfigureTextViewLinks(bodyText, p);
    [self renderBody];
}

- (void)windowDidResize:(NSNotification *)n { [self layoutAll]; }

- (BOOL)windowShouldClose:(id)sender {
    if (sender == window && [LMPrintSheet cancelActiveIn:window]) return NO;
    return YES;
}

- (void)windowWillClose:(NSNotification *)n {
    if ([n object] != window) return;
    waitingForBody = NO;
    [pulse setWorkingDelayed:NO];
    [listProgress setWorkingDelayed:NO];
    [layoutJob cancel];
    [documentView discardRasters];
    [self endSummary];
    for (LMComposer *c in [NSArray arrayWithArray:composers]) [c saveDraftNow];
}

// ---- Layout -----------------------------------------------------------------

static void LMPlace(NSView *v, NSRect r, BOOL visible) {
    [v setHidden:!visible];
    if (visible && !NSEqualRects([v frame], r)) [v setFrame:r];
}

- (BOOL)canZoomMailReader {
    return selectedRow && showReader && ![self isDraftView] && !bodyLoading && !bodyError &&
        ![bodyScroll isHiddenOrHasHiddenAncestor] && [readingPanel isHidden] && [linkSheet isHidden] &&
        ![window attachedSheet] && !LMWindowHasActiveSheet(window);
}

- (void)updateReadingZoomButton {
    NSView *body = [bodyScroll documentView];
    CGFloat scale = [body lumenZoomScale];
    BOOL show = scale > 0 && scale != 1 && !NSIsEmptyRect(zoomButtonFrame);
    if (show) {
        NSString *label = LMZoomLabel(scale);
        if (![[zoomButton title] isEqual:label]) [zoomButton setTitle:label];
    } else if ([window firstResponder] == zoomButton) {
        [window makeFirstResponder:body];
    }
    LMPlace(zoomButton, zoomButtonFrame, show);
}

- (void)readingZoomChanged:(CGFloat)scale persist:(BOOL)persist {
    if (persist && readingZoom != scale) {
        readingZoom = scale;
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults setDouble:scale forKey:LMReadingZoomKey];
        [defaults synchronize];
        LMTrace(@"Mail reading zoom: %@", LMZoomLabel(scale));
    }
    [self updateReadingZoomButton];
}

- (void)stepReadingZoom:(NSInteger)steps {
    NSView *body = [bodyScroll documentView];
    CGFloat scale = [body lumenZoomScale];
    if (!scale || [NSApp keyWindow] != window) return;
    NSPoint point = body == documentView ? [documentView keyboardZoomPoint] : [bodyText keyboardZoomPoint];
    [body lumenSetZoom:steps ? LMZoomBySteps(scale, steps) : 1 at:point phase:LMZoomStep];
}

- (void)zoomIn:(id)sender { [self stepReadingZoom:1]; }
- (void)zoomOut:(id)sender { [self stepReadingZoom:-1]; }
- (void)resetReadingZoom:(id)sender { [self stepReadingZoom:0]; }

- (NSString *)emptyActionTitle {
    switch (phase) {
        case LMPhaseNoAccounts: return @"Open Settings";
        case LMPhaseError: return @"Try Again";
        case LMPhaseUnavailable: return @"Open Local Mail";
        case LMPhaseReady:
            if ([rows count] || loadingList) return nil;
            if ([listError length]) return @"Try Again";
            if ([query length] && [self canSwitchSearchScope] && !searchReturnSourceId) return @"Search All Mail";
            if ([query length]) return @"Clear Search";
            return nil;
        default: return nil;
    }
}

- (void)emptyAction:(id)sender {
    switch (phase) {
        case LMPhaseNoAccounts: [self openAccountSettings:nil]; break;
        case LMPhaseError: [self refreshMail:nil]; break;
        case LMPhaseUnavailable: [self openLocalMail:nil]; break;
        default:
            if ([listError length]) [self refreshMail:nil];
            else if ([query length] && [self canSwitchSearchScope] && !searchReturnSourceId) [self searchSetScopeAll:[NSNumber numberWithBool:YES]];
            else [self clearSearch:nil];
    }
}

- (void)sidebarShowPage:(LMPane)pane { page = pane; }

- (void)layoutAll {
    if (!surface) return;
    // Every change of message, mailbox or account ends in a new layout.
    if ([summaryCard isShown] && ![summaryKey isEqual:[self messageKey]]) { [self endSummary]; return; }
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b), hdrH = LMHeaderHeight();
    CGFloat scale = MailScale();
    BOOL rtl = MailRTL(surface);

    // Keep room for the two pane controls in a split view. Compact stacks
    // use Back and retain their full header space for message actions.
    CGFloat paneStart = LMHeaderLeadingInset() + 56.0;
    BOOL split = w >= h && w >= ceil(LMLayoutListMin*scale) + ceil(LMLayoutDetailMin*scale);
    CGFloat leadLimit = paneStart + (split ? 2*LMSizeTouchTarget + LMSizeGroupGap + LMSpace2 : 0);
    CGFloat trailReserve = LMHeaderControlsInset() + LMSizeDragMin; // 164
    CGFloat headerAvail = (w - trailReserve) - leadLimit;
    CGFloat minToolsW = (client != nil || localStore != nil) ? (3 * LMSizeControl + 2 * LMSpace2) : (2 * LMSizeControl + LMSpace2);
    headerStacked = (headerAvail < minToolsW);
    CGFloat topY = hdrH + (headerStacked ? 44.0 : 0.0);
    CGFloat bodyH = MAX(160, h - topY - kBannerH);

    if (page == LMDetail && !selectedRow) page = LMList;
    LMColumnOptions options = { .hasNavigation=YES, .hasList=YES, .rtl=rtl,
        .page=page,
        .navigationMin=ceil(LMLayoutNavigationMin*scale), .listMin=ceil(LMLayoutListMin*scale),
        .detailMin=ceil(LMLayoutDetailMin*scale) };
    id focus = [window firstResponder];
    if (focus == [searchField currentEditor]) focus = searchField;
    if (focus == [[searchPopover customDateField] currentEditor]) focus = [searchPopover customDateField];
    NSRect work = NSMakeRect(0,topY,w,bodyH);
    LMLayout columns = LMSidebarColumns(surface, self, @selector(layoutAll), work, options);
    // A saved fold can request the reader on first launch, before a message exists.
    if (page == LMDetail && !selectedRow) {
        options.page = page = LMList;
        columns = LMSidebarColumns(surface, self, @selector(layoutAll), work, options);
    }
    LMSidebarButtons(surface,paneStart,floor((hdrH-LMSizeTouchTarget)/2),LMSizeTouchTarget,
                     @"Folders",@"Message List");
    // A reader with no selection has no destination for a list fold.
    LMBarButton *listToggle = [LMSidebarButtonGroup(surface) buttonAtIndex:1];
    if ([listToggle isEnabled] != (selectedRow != nil)) [listToggle setEnabled:selectedRow != nil];
    sidebarRect = columns.navigation; listRect = columns.list; readerRect = columns.detail;
    showSidebar = !NSIsEmptyRect(sidebarRect);
    showList = !NSIsEmptyRect(listRect);
    showReader = !NSIsEmptyRect(readerRect);
    if (navigationListVisit && (page != LMNavigation || ![navigationListVisit isEqual:[self navigationListKey]])) {
        [navigationListVisit release]; navigationListVisit = nil;
    }
    if (navigationDetailVisit && (page == LMDetail || ![navigationDetailVisit isEqual:[self navigationDetailKey]])) {
        [navigationDetailVisit release]; navigationDetailVisit = nil;
    }
    int newMode = 3 - (showReader + showList + showSidebar);
    if (newMode != mode) LMTrace(@"Mail layout: %@", newMode == 0 ? @"wide" : (newMode == 1 ? @"medium" : @"compact"));
    mode = newMode;
    BOOL ready = phase == LMPhaseReady;

    CGFloat btnH = LMSizeControl; // 32
    CGFloat btnY = headerStacked ? (hdrH + floor((44.0 - btnH) / 2.0)) : floor((hdrH - btnH) / 2.0);
    CGFloat trailEdge = headerStacked ? (w - 12.0) : (w - trailReserve);
    CGFloat availForTools = headerStacked ? (w - 24.0) : headerAvail;
    CGFloat zoomWidth = ceil(LMTextWidth(@"400%", 12.5, NO)) + 2 * LMSpace3;
    BOOL showComposeLabel = availForTools >= 196.0 + zoomWidth;
    BOOL showReadingLabel = availForTools >= 260.0 + zoomWidth;
    CGFloat composeWidth = showComposeLabel ? 112.0 : 34.0;
    CGFloat refreshWidth = 32.0;
    CGFloat readingWidth = showReadingLabel ? 96.0 : 34.0;

    [composeBtn setTitle:showComposeLabel ? @"Compose" : @""];
    [composeBtn setEnabled:YES];
    CGFloat curRight = trailEdge;
    LMPlace(composeBtn, LMLogicalRect(b, NSMakeRect(curRight - composeWidth, btnY, composeWidth, btnH), rtl), YES);
    curRight -= composeWidth + LMSpace2;

    if (client != nil || localStore != nil) {
        LMPlace(refreshBtn, LMLogicalRect(b, NSMakeRect(curRight - refreshWidth, btnY, refreshWidth, btnH), rtl), YES);
        curRight -= refreshWidth + LMSpace2;
    } else {
        LMPlace(refreshBtn, NSZeroRect, NO);
    }

    [readingBtn setTitle:showReadingLabel ? @"Reading" : @""];
    LMPlace(readingBtn, LMLogicalRect(b, NSMakeRect(curRight - readingWidth, btnY, readingWidth, btnH), rtl), YES);
    CGFloat zoomX = curRight - readingWidth - LMSpace2 - zoomWidth;
    zoomButtonFrame = zoomX >= (headerStacked ? 12 : leadLimit)
        ? LMLogicalRect(b, NSMakeRect(zoomX, btnY, zoomWidth, btnH), rtl) : NSZeroRect;

    [linkSheet setFrame:b];
    if (![linkSheet isHidden]) [linkSheet update];
    [readingPanel setFrame:b];
    if (![readingPanel isHidden]) [readingPanel update];

    BOOL hasBanner = [bannerText length] > 0;
    LMPlace(bannerDismiss, NSMakeRect(w-90,h-kBannerH+4,76,28),hasBanner);
    LMPlace(bannerBtn, NSMakeRect(w-182,h-kBannerH+4,84,28),hasBanner && bannerAction != NULL);

    // Sidebar
    if (showSidebar) {
        CGFloat sw = NSWidth(sidebarRect);
        BOOL footer = [self showsSidebarFooter];
        LMPlace(sidebarScroll, NSMakeRect(NSMinX(sidebarRect), topY, sw - 1, bodyH - (footer ? kFooterH : 0)), YES);
        NSRect clip = [[sidebarScroll contentView] bounds];
        [sidebarView setFrame:NSMakeRect(0, 0, NSWidth(clip), MAX(NSHeight(clip), 200))];
        [sidebarView reloadItems];
        [sidebarView setFrame:NSMakeRect(0, 0, NSWidth(clip), MAX(NSHeight(clip), [sidebarView contentHeight]))];
        if (NSWidth(clip) != [sidebarScroll contentSize].width) {
            [sidebarView setFrameSize:NSMakeSize([sidebarScroll contentSize].width,NSHeight([sidebarView frame]))];
            [sidebarView reloadItems];
        }
        CGFloat fy = NSMaxY(sidebarRect) - kFooterH + 10, half = floor((sw - 30) / 2.0);
        [localBtn setGlyph:sw < 218 ? LMGNone : LMGMail];
        [accountsBtn setGlyph:sw < 218 ? LMGNone : LMGGear];
        LMPlace(localBtn, NSMakeRect(NSMinX(sidebarRect) + 10, fy, half, LMSizeControl), footer);
        LMPlace(accountsBtn, NSMakeRect(NSMinX(sidebarRect) + 20 + half, fy, half, LMSizeControl), client != nil);
    } else {
        LMPlace(sidebarScroll, NSZeroRect, NO);
        LMPlace(localBtn, NSZeroRect, NO);
        LMPlace(accountsBtn, NSZeroRect, NO);
    }

    // List
    BOOL listBusy = (phase == LMPhaseLoading) || loadingList || refreshing || loadingMore;
    NSString *emptyTitle = nil;
    if (showList) {
        CGFloat lw = NSWidth(listRect), lx = NSMinX(listRect);
        BOOL back = mode != 0 && page != LMNavigation;
        LMPlace(mailboxesBtn, LMLogicalRect(listRect,NSMakeRect(lx + 8, topY + 10, 94, LMSizeControl),rtl), back);
        [searchField setFont:LMFont(13*scale,NO)];
        [[searchField cell] setPlaceholderString:[searchTokens count] ? @"Add keywords or date…" : @"Search this mailbox"];
        CGFloat sfY = topY + 60 + 44*(scale-1);
        CGFloat sfH = 32 + 20*(scale-1);
        LMPlace(searchField, NSMakeRect(lx + 14, sfY, lw - 29, sfH), ready);
        BOOL showTokens = ready && ([searchTokens count] > 0 || searchReturnSourceId != nil);
        [searchTokenBar setTokens:searchTokens allMailScope:(searchReturnSourceId != nil)];
        CGFloat tokH = showTokens ? [searchTokenBar heightForWidth:lw] : 0;
        LMPlace(searchTokenBar, NSMakeRect(lx, sfY + sfH + 4, lw - 1, tokH), showTokens && tokH > 0);
        CGFloat hdrHList = [self listHeaderHeight];
        if (listBusy) {
            NSString *opLabel = [query length] ? @"Searching mailbox" : (refreshing ? @"Refreshing mailbox" : @"Loading messages");
            [listProgress setCompleted:0 total:0 label:opLabel];
            CGFloat py = ready ? (topY + hdrHList - LMSizeProgressHeight) : (topY + 8);
            [listProgress setFrame:NSMakeRect(lx + 14, py, MAX(40, lw - 29), LMSizeProgressHeight)];
            if (phase == LMPhaseLoading || (loadingList && ![rows count])) {
                [listProgress setActive:YES];
                [listProgress setWorking:YES];
            } else {
                [listProgress setWorkingDelayed:YES];
            }
        } else {
            [listProgress setWorkingDelayed:NO];
        }
        LMPlace(listScroll, NSMakeRect(lx, topY + hdrHList, lw - 1, bodyH - hdrHList), ready && ([rows count] > 0));
        [self reloadListView];
        emptyTitle = [self emptyActionTitle];
        if (emptyTitle) {
            NSRect area = ready ? NSMakeRect(lx, topY + hdrHList, lw - 1, bodyH - hdrHList) : listRect;
            CGFloat y = NSMinY(area) + MAX(30, NSHeight(area) * 0.30) + 98 + 26;
            NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(12.5, NO) forKey:NSFontAttributeName];
            y += [LMWrap([self emptyListDetail], MIN(300, NSWidth(area) - 40), attrs, 3) count] * 19 + 8;
            [emptyBtn setTitle:emptyTitle];
            LMPlace(emptyBtn, NSMakeRect(NSMidX(area) - 80, y + 6, 160, LMSizeControl), YES);
        } else {
            LMPlace(emptyBtn, NSZeroRect, NO);
        }
        if (ready && ![searchPopover isHidden] && [readingPanel isHidden] && [linkSheet isHidden]) {
            CGFloat popW = MIN(MAX(260.0, lw - 20.0), w - 20.0);
            CGFloat popH = [searchPopover heightForWidth:popW];
            CGFloat popX = MAX(10.0, MIN(lx + 10.0, w - popW - 10.0));
            CGFloat popY = topY + hdrHList - 4.0;
            [searchPopover setFrame:NSMakeRect(popX, popY, popW, popH)];
            [searchPopover layoutContent];
        } else if (!ready || ![readingPanel isHidden] || ![linkSheet isHidden]) {
            [searchPopover setHidden:YES];
        }
    } else {
        [listProgress setWorkingDelayed:NO];
        LMPlace(mailboxesBtn, NSZeroRect, NO);
        LMPlace(searchField, NSZeroRect, NO);
        LMPlace(searchTokenBar, NSZeroRect, NO);
        [searchPopover setHidden:YES];
        LMPlace(listScroll, NSZeroRect, NO);
        LMPlace(emptyBtn, NSZeroRect, NO);
    }

    // Reader
    BOOL showMessage = showReader && selectedRow != nil;
    BOOL draftView = [self isDraftView];
    NSArray *toolbar = [NSArray arrayWithObjects:backBtn, replySplit, summarizeBtn, readBtn, starBtn, prevBtn, nextBtn, editDraftBtn, discardDraftBtn, nil];
    BOOL waiting = showMessage && (bodyLoading || (layoutJob && ![selectedRow objectForKey:@"layoutReady"]));
    if (waiting != waitingForBody) {
        waitingForBody = waiting;
        [pulse setWorkingDelayed:waiting];
    }
    if (!showMessage) {
        for (NSView *v in toolbar) LMPlace(v, NSZeroRect, NO);
        LMPlace(headerScroll, NSZeroRect, NO);
        LMPlace(bodyScroll, NSZeroRect, NO);
        LMPlace(summaryCard, NSZeroRect, NO);
    } else {
        CGFloat rx = NSMinX(readerRect), rw = NSWidth(readerRect), ty = topY + (kToolbarH - LMSizeControl) / 2.0;
        BOOL titles = rw >= 600;
        CGFloat left = rx + 14, right = rx + rw - 14;
        BOOL showBack = mode == 2;
        [backBtn setTitle:[self sourceTitle]];
        LMPlace(backBtn, NSMakeRect(left, ty, 104, LMSizeControl), showBack);
        if (showBack) left += 112;
        for (NSView *v in toolbar) if (v != backBtn) LMPlace(v, NSZeroRect, NO);
        if (draftView) {
            BOOL editable = ![self selectedDraftIsSending];
            [editDraftBtn setTitle:[[self selectedSourceId] isEqual:LMOutboxSource] ? @"Review" : @"Edit Draft"];
            [editDraftBtn setEnabled:editable];
            [discardDraftBtn setEnabled:editable];
            CGFloat editWidth = MIN(140, right-left-48);
            LMPlace(editDraftBtn, NSMakeRect(left,ty,editWidth,LMSizeControl), YES);
            [discardDraftBtn setToolTip:@"Discard Draft"];
            [discardDraftBtn setTitle:right-left >= 248 ? @"Discard" : @""];
            LMPlace(discardDraftBtn,NSMakeRect(left+editWidth+8,ty,MIN(100,right-left-editWidth-8),LMSizeControl), YES);
        } else {
            CGFloat rw1 = titles ? 116 : 68;
            [replySplit setTitle:titles ? @"Reply" : @""];
            LMPlace(replySplit, NSMakeRect(left, ty, rw1, LMSizeControl), YES);
            [replySplit layoutSegments];
            left += rw1 + 8;
            // Beside the list, the list is the way to the next message.
            if (mode == 2 && right-left >= 160) {
                LMPlace(nextBtn, NSMakeRect(right-34,ty,34,LMSizeControl),YES);
                LMPlace(prevBtn, NSMakeRect(right-70,ty,34,LMSizeControl),YES);
                right -= 78;
            }
            BOOL starred = LMailBool([selectedRow objectForKey:@"star"]);
            BOOL unread = LMailBool([selectedRow objectForKey:@"unread"]);
            CGFloat sw = 34, rdw = 34;
            [starBtn setToolTip:starred ? @"Unstar" : @"Star"];
            [readBtn setToolTip:unread ? @"Mark Read" : @"Mark Unread"];
            [starBtn setGlyph:starred ? LMGStarFilled : LMGStar];
            [starBtn setStyle:starred ? LMPillAmber : LMPillSecondary];
            [readBtn setGlyph:unread ? LMGCheck : LMGMail];
            if (right - sw >= left) { LMPlace(starBtn, NSMakeRect(right - sw, ty, sw, LMSizeControl), YES); right -= sw + 8; }
            if (right - rdw >= left) { LMPlace(readBtn, NSMakeRect(right - rdw, ty, rdw, LMSizeControl), YES); right -= rdw + 8; }
            CGFloat smw = right - left >= 118 && titles ? 118 : 34;
            [summarizeBtn setTitle:smw > 34 ? @"Summarize" : @""];
            if (right - smw >= left) LMPlace(summarizeBtn, NSMakeRect(right - smw, ty, smw, LMSizeControl), YES);
            [summarizeBtn setEnabled:[self canSummarize]];
            BOOL canWrite = ![self sourceReadonly] && !LMailBool([selectedRow objectForKey:@"restricted"]);
            [starBtn setEnabled:canWrite];
            [readBtn setEnabled:canWrite];
            BOOL bodyReady = !bodyLoading && !bodyError;
            [replySplit setEnabled:bodyReady];
        }
        if (rtl) for (NSView *control in toolbar) if (![control isHidden])
            [control setFrame:LMLogicalRect(readerRect,[control frame],YES)];
        [backBtn setGlyph:rtl ? LMGNext : LMGBack];
        [prevBtn setGlyph:rtl ? LMGNext : LMGPrev];
        [nextBtn setGlyph:rtl ? LMGPrev : LMGNext];
        CGFloat bodyX = rx, bodyWidth = rw;
        CGFloat measure = LMReadingWidth(rw, LMFont(LMTypeBodySize*scale,NO), LMReadingSample) + 56;
        CGFloat margin = MAX(0, floor((rw-measure)/2));
        rx += margin; rw -= 2*margin;
        CGFloat hy = topY + kToolbarH;
        CGFloat full = [readerHeader relayoutForWidth:rw];
        BOOL summary = [summaryCard isShown];
        CGFloat hh = MIN(full, floor((bodyH-kToolbarH)*(summary ? .35 : .56)));
        [headerScroll setHasVerticalScroller:full > hh];
        LMPlace(headerScroll, NSMakeRect(rx,hy,rw,hh), YES);
        CGFloat headerWidth = [headerScroll contentSize].width;
        if (headerWidth != rw) full = [readerHeader relayoutForWidth:headerWidth];
        [readerHeader setFrameSize:NSMakeSize(headerWidth,full)];
        [readerHeader setNeedsDisplay:YES];
        CGFloat by = hy + hh, below = topY + bodyH - by;
        if (summary) {
            [summaryCard setPalette:LMPaletteCurrent() textScale:scale
                      controlHeight:MAX(LMSizeControl, ceil(LMTypeActionHeight * scale) + LMSpace3) rightToLeft:rtl];
            CGFloat inset = rw < LMLayoutDetailMin ? LMSpace3 : LMSpace6;  // The body text starts at 24.
            CGFloat cardH = [summaryCard layoutForWidth:rw - 2 * inset limit:floor(below * .62)];
            LMPlace(summaryCard, NSMakeRect(rx + inset, by + LMSpace3, rw - 2 * inset, cardH), YES);
            by += LMSpace3 + cardH;
            if ([bodyScroll documentView] == documentView) by += LMSpace3;  // Its page has no margin of its own.
        } else LMPlace(summaryCard, NSZeroRect, NO);
        if (waiting) [pulse setFrame:NSMakeRect(round(rx + (rw - LMSizeLoadingContainer) * 0.5),
                                                by + 24, LMSizeLoadingContainer, LMSizeLoadingContainer)];
        BOOL formatted = [bodyScroll documentView] == documentView;
        LMPlace(bodyScroll, NSMakeRect(formatted ? rx : bodyX, by, formatted ? rw : bodyWidth,
                                      MAX(40, topY + bodyH - by)), !waiting);
        if (formatted) {
            CGFloat width = MAX(1, [bodyScroll contentSize].width);
            [documentView fitWidth:width];
            // A scroller may have appeared or disappeared after fitting.
            if (width != [bodyScroll contentSize].width)
                [documentView fitWidth:MAX(1, [bodyScroll contentSize].width)];
        } else {
            [bodyText layoutForReadingWidth:MAX(1, [bodyScroll contentSize].width)];
        }
        NSView *body = [bodyScroll documentView];
        [summaryCard joinTabOrderFrom:listView to:body];
        if (summary) [body setNextKeyView:listView];
        [self updateSelectionState];
    }
    [self updateReadingZoomButton];
    if ([focus isKindOfClass:[NSView class]] && [focus isHiddenOrHasHiddenAncestor]) {
        NSView *target = showSidebar && page == LMNavigation ? (NSView *)sidebarView :
            showReader && page == LMDetail ? [bodyScroll documentView] : (NSView *)listView;
        if ([target isHiddenOrHasHiddenAncestor]) target = [backBtn isHidden] ? composeBtn : backBtn;
        [window makeFirstResponder:target];
    }
    [surface setNeedsDisplay:YES];
}

// ---- Summary ------------------------------------------------------------------

- (NSString *)messageKey {
    return selectedId ? [NSString stringWithFormat:@"%@\n%@", [self selectedSourceId], selectedId] : nil;
}

// Plain text of the open message, or nil when there is nothing that may be read.
- (NSString *)summaryText {
    if (phase != LMPhaseReady || !selectedRow || [self isDraftView] || bodyLoading || bodyError ||
        LMailBool([selectedRow objectForKey:@"restricted"])) return nil;
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *text = [LMailString([selectedRow objectForKey:@"detail"]) stringByTrimmingCharactersInSet:space];
    if (![text length]) text = [[documentView string] stringByTrimmingCharactersInSet:space];
    if ([text hasPrefix:@"-----BEGIN PGP MESSAGE-----"]) return nil;
    return [text length] ? text : nil;
}
- (BOOL)canSummarize { return [self summaryText] && [summaryCard isAvailable]; }

- (void)summarizeMessage:(id)sender {
    NSString *text = [self summaryText];
    if (!text || ![summaryCard isAvailable]) return;
    // The helper reads less than this. It is a bound on what crosses the pipe.
    BOOL clipped = [text length] > 80000 || LMailBool([selectedRow objectForKey:@"truncated"]);
    if ([text length] > 80000) text = [text substringToIndex:[text rangeOfComposedCharacterSequenceAtIndex:80000].location];
    [summaryKey release]; summaryKey = [[self messageKey] copy];
    if (mode == 2 && page != LMDetail) { page = LMDetail; [self layoutAll]; }
    [summaryCard summarize:[NSDictionary dictionaryWithObjectsAndKeys:@"mail", @"kind",
        LMailString([selectedRow objectForKey:@"title"]), @"title",
        LMailString([selectedRow objectForKey:@"subtitle"]), @"author",
        LMailString([selectedRow objectForKey:@"date"]), @"date",
        text, @"body", [NSNumber numberWithBool:clipped], @"truncated", nil]];
}
- (void)endSummary {
    [summaryKey release]; summaryKey = nil;
    [summaryCard clear];
}
- (void)summaryCardDidChange:(LMSummaryCard *)card {
    NSString *names[] = {@"cleared", @"working", @"ready", @"not installed", @"failed"};
    LMTrace(@"Mail summary: %@", names[[card state]]);
    [self layoutAll];
}
- (NSView *)summaryCardReturnView:(LMSummaryCard *)card { return [bodyScroll documentView]; }

- (void)updateSelectionState {
    NSUInteger i = NSNotFound, n = [rows count];
    for (NSUInteger k = 0; k < n; k++) if ([[[rows objectAtIndex:k] objectForKey:@"id"] isEqual:selectedId]) { i = k; break; }
    [prevBtn setEnabled:i != NSNotFound && i > 0];
    [nextBtn setEnabled:i != NSNotFound && i + 1 < n];
}

// ---- Banner -----------------------------------------------------------------

- (void)setBannerText:(NSString *)text kind:(int)kind actionTitle:(NSString *)title action:(SEL)action {
    if (text && kind != 1 && bannerKind == 1 && bannerText) return;
    [bannerText release];
    bannerText = [text copy];
    bannerKind = kind;
    if (text) {
        LMValueChanged(&statusMotion,surface);
        if (kind == 1) LMSpringImpulse(&bannerNudge, 120.0, LMMotionNow(), LMReducedMotion());
    }
    [bannerDismiss setToolTip:text];
    bannerAction = action;
    if (action) [bannerBtn setTitle:title];
    unsigned token = ++bannerToken;
    if (text && kind != 1) [self performSelector:@selector(expireBanner:) withObject:[NSNumber numberWithUnsignedInt:token] afterDelay:LMTimeToast/1000.0];
    [self layoutAll];
}

- (void)showBanner:(NSString *)text kind:(int)kind { [self setBannerText:text kind:kind actionTitle:nil action:NULL]; }

- (void)expireBanner:(NSNumber *)token {
    if ([token unsignedIntValue] == bannerToken) [self setBannerText:nil kind:0 actionTitle:nil action:NULL];
}

- (void)dismissBanner:(id)sender { [self setBannerText:nil kind:0 actionTitle:nil action:NULL]; }

- (void)bannerActionFired:(id)sender {
    SEL a = bannerAction;
    [self setBannerText:nil kind:0 actionTitle:nil action:NULL];
    if (a) [self performSelector:a withObject:nil];
}

// ---- Account service --------------------------------------------------------

- (void)requestSources { [client request:[NSDictionary dictionaryWithObject:@"sources" forKey:@"op"] tag:@"sources"]; }

- (void)openNotification:(NSTimer *)timer {
    if (phase == LMPhaseLoading || ![linkSheet isHidden] || ![readingPanel isHidden]) return;
    NSString *path = [[NSString stringWithUTF8String:getenv("LUMEN_RUN")] stringByAppendingPathComponent:@"mail.open"];
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
    if (!attrs || ![[attrs objectForKey:NSFileType] isEqual:NSFileTypeRegular]) return;
    NSData *data = [attrs fileSize] <= 8192 ? [NSData dataWithContentsOfFile:path] : nil;
    if (![[NSFileManager defaultManager] removeItemAtPath:path error:NULL] || !data ||
        [[attrs fileModificationDate] timeIntervalSinceNow] < -60) return;
    id target = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![target isKindOfClass:[NSArray class]] || [target count] != 2 ||
        ![LMailString([target firstObject]) length] || ![LMailString([target lastObject]) length]) return;
    NSString *sid = [target firstObject];
    [self showMail:nil];
    if (![[[self sourceWithId:sid] objectForKey:@"kind"] isEqual:@"inbox"]) {
        [self showBanner:@"This inbox is no longer connected." kind:1];
        return;
    }
    [self selectSourceWithId:sid];
    [searchTimer invalidate]; searchTimer = nil;
    [query release]; query = [@"" copy];
    [searchField setStringValue:@""];
    [searchOrigin release]; searchOrigin = nil;
    [notificationTarget release]; notificationTarget = [target copy];
    manualRefresh = YES;
    [self requestListLimit:200];
}

- (void)accountsChanged {
    if (!client) return;
    [documentCache removeAllObjects];
    refreshing = YES;
    [self requestSources];
}

- (void)refreshMail:(id)sender {
    if (sender != refreshBtn) [refreshBtn acknowledgePress];
    if (localStore) {
        [documentCache removeAllObjects];
        [localStore reload];
        [sources release];
        sources = [[localStore sources] retain];
        if (![self isDraftView]) [self loadLocalFolder];
        [self layoutAll];
        return;
    }
    if (!client) return;
    refreshing = YES;
    manualRefresh = YES;
    if (phase != LMPhaseReady) phase = LMPhaseLoading;
    [self requestSources];
    [self layoutAll];
}

- (NSDictionary *)sourceWithId:(NSString *)sid {
    for (NSDictionary *s in sources) if ([[s objectForKey:@"source"] isEqual:sid]) return s;
    return nil;
}

- (void)requestListLimit:(NSUInteger)limit {
    NSMutableDictionary *req = [NSMutableDictionary dictionaryWithObjectsAndKeys:@"list", @"op", [self selectedSourceId], @"source",
        [NSNumber numberWithInt:0], @"offset", [NSNumber numberWithUnsignedInteger:limit], @"limit", nil];
    if ([query length]) [req setObject:query forKey:@"q"];
    if (manualRefresh) [req setObject:[NSNumber numberWithBool:YES] forKey:@"refresh"];
    manualRefresh = NO;
    loadingList = YES;
    loadingMore = NO;
    [client request:req tag:@"list"];
}

- (void)handleSources:(NSDictionary *)reply {
    [self applySourcesReply:reply];
    if (!initialSourcesDone) [self flushPendingMailto];
}

- (void)applySourcesReply:(NSDictionary *)reply {
    BOOL wasRefresh = refreshing;
    refreshing = NO;
    NSString *err = LMErrorText(reply);
    NSArray *list = [reply objectForKey:@"sources"];
    if (err || ![list isKindOfClass:[NSArray class]]) {
        if ([self isDraftView]) { [self showBanner:err ?: @"Accounts unavailable." kind:1]; return; }
        if (phase != LMPhaseReady || !wasRefresh) { phase = LMPhaseError; [phaseText release]; phaseText = [(err ?: @"Couldn’t read your messages from Online Accounts. Try again in a moment.") copy]; }
        else [self setBannerText:err ?: @"Couldn’t refresh your accounts." kind:1 actionTitle:@"Retry" action:@selector(refreshMail:)];
        [self layoutAll];
        return;
    }
    NSMutableArray *clean = [NSMutableArray array];
    for (id s in list) {
        if (![s isKindOfClass:[NSDictionary class]] || ![[s objectForKey:@"source"] isKindOfClass:[NSString class]]) continue;
        [clean addObject:s];
    }
    [sources release];
    sources = [clean retain];
    NSMutableSet *accounts = [NSMutableSet set];
    for (NSDictionary *s in sources) [accounts addObject:LMailString([s objectForKey:@"account"])];
    LMTrace(@"Mail sources: %lu accounts, %lu sources", (unsigned long)[accounts count], (unsigned long)[sources count]);
    for (LMComposer *c in composers) [c sendersChanged];
    if ([self isDraftView]) { [self layoutAll]; return; }
    if (![sources count]) {
        phase = LMPhaseNoAccounts;
        [source release]; source = nil;
        [rows removeAllObjects];
        [selectedId release]; selectedId = nil; [selectedRow release]; selectedRow = nil;
        [self renderBody];
        hasMore = loadingMore = bodyLoading = loadingList = NO; total = 0;
        [self layoutAll];
        return;
    }
    phase = LMPhaseReady;
    NSString *current = [self selectedSourceId];
    NSDictionary *match = [self sourceWithId:current];
    if (match) {
        [source release];
        source = [match retain];
        // A periodic update cannot replace a deep mailbox with just its
        // first 200 rows. Keep the current position until the user returns
        // to the top, explicitly refreshes, or switches mailboxes.
        if (!manualRefresh && [rows count] > 200 && NSMinY([[listScroll contentView] bounds]) > 0) {
            [self layoutAll];
            return;
        }
        refreshing = YES;
        [self requestListLimit:MAX(50, MIN(200, [rows count]))];
        [self layoutAll];
        return;
    }
    NSString *remembered = [[NSUserDefaults standardUserDefaults] stringForKey:@"LumenMailLastSource"];
    NSDictionary *pick = [self sourceWithId:remembered];
    if (!pick) for (NSDictionary *s in sources) if ([LMailString([s objectForKey:@"kind"]) isEqual:@"inbox"]) { pick = s; break; }
    if (!pick) pick = [sources objectAtIndex:0];
    [source release]; source = nil;
    [self selectSourceWithId:[pick objectForKey:@"source"]];
}

- (void)handleList:(NSDictionary *)reply {
    NSArray *target = [notificationTarget autorelease]; notificationTarget = nil;
    BOOL keepScroll = refreshing;
    refreshing = NO;
    loadingList = NO;
    NSString *err = LMErrorText(reply);
    NSArray *list = [reply objectForKey:@"rows"];
    if (err || ![list isKindOfClass:[NSArray class]]) {
        [listError release];
        listError = [(err ?: @"Couldn’t load more messages. Try again in a moment.") copy];
        if (keepScroll && [rows count]) { [self setBannerText:listError kind:1 actionTitle:@"Retry" action:@selector(refreshMail:)]; [listError release]; listError = nil; }
        else [rows removeAllObjects];
        [self layoutAll];
        return;
    }
    NSString *wanted = [self selectedSourceId];
    NSMutableArray *fresh = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (id r in list) {
        if (![r isKindOfClass:[NSDictionary class]]) continue;
        if ([[r objectForKey:@"source"] length] && ![[r objectForKey:@"source"] isEqual:wanted]) return;
        NSString *rid = LMailString([r objectForKey:@"id"]);
        if (![rid length] || [seen containsObject:rid]) continue;
        [seen addObject:rid];
        [fresh addObject:[NSMutableDictionary dictionaryWithDictionary:r]];
    }
    [listError release]; listError = nil;
    if (bannerAction && sel_isEqual(bannerAction,@selector(refreshMail:))) [self dismissBanner:nil];
    if (keepScroll && [rows count] && !pendingLocation) pendingLocation = [[self listLocation] retain];
    [rows setArray:fresh];
    [self recordKnownSenders:rows];
    hasMore = LMailBool([reply objectForKey:@"more"]);
    total = LMailNumber([reply objectForKey:@"total"]);
    [listStatus release];
    listStatus = [LMailString([reply objectForKey:@"status"]) copy];
    if (!keepScroll) [[listScroll contentView] scrollToPoint:NSZeroPoint];
    LMTrace(@"Mail view: %@ rows=%lu more=%d total=%lld", [self sourceTitle], (unsigned long)[rows count], hasMore, total);
    // Keep the open message when it is still listed; its body is already loaded.
    if (selectedId) {
        NSMutableDictionary *listed = [self rowWithId:selectedId];
        if (listed) {
            NSString *oldVersion = [[LMailString([selectedRow objectForKey:@"version"]) copy] autorelease];
            for (NSString *k in [listed allKeys]) {
                if ([k isEqual:@"detail"] && ![[listed objectForKey:k] length]) continue;
                [selectedRow setObject:[listed objectForKey:k] forKey:k];
            }
            if (![oldVersion isEqual:LMailString([listed objectForKey:@"version"])]) [self requestBodyFor:selectedId];
        } else if (!keepScroll || [query length]) {
            [selectedId release]; selectedId = nil;
            [selectedRow release]; selectedRow = nil;
            [self renderBody];
        }
    }
    [self layoutAll];
    [self restoreLocation];
    if (target && [[target firstObject] isEqual:[self selectedSourceId]]) {
        NSUInteger i = [rows indexOfObjectIdenticalTo:[self rowWithId:[target lastObject]]];
        if (i != NSNotFound) [self openRowAtIndex:i];
        else [self showBanner:@"This message isn’t in the latest inbox page." kind:0];
    }
}

- (void)handleMore:(NSDictionary *)reply {
    if (!loadingMore) return;
    loadingMore = NO;
    NSString *err = LMErrorText(reply);
    NSArray *list = [reply objectForKey:@"rows"];
    if (err || ![list isKindOfClass:[NSArray class]]) {
        [self showBanner:err ?: @"Couldn’t load more messages." kind:1];
        [listView setNeedsDisplay:YES];
        return;
    }
    if ([rows count] != moreOffset) return;
    NSMutableSet *known = [NSMutableSet set];
    for (NSDictionary *r in rows) [known addObject:LMailString([r objectForKey:@"id"])];
    for (id r in list) {
        if (![r isKindOfClass:[NSDictionary class]] || [known containsObject:LMailString([r objectForKey:@"id"])]) continue;
        if ([[r objectForKey:@"source"] length] && ![[r objectForKey:@"source"] isEqual:[self selectedSourceId]]) continue;
        if (![LMailString([r objectForKey:@"id"]) length]) continue;
        [known addObject:[r objectForKey:@"id"]];
        [rows addObject:[NSMutableDictionary dictionaryWithDictionary:r]];
    }
    [self recordKnownSenders:rows];
    hasMore = LMailBool([reply objectForKey:@"more"]);
    if (LMailNumber([reply objectForKey:@"total"])) total = LMailNumber([reply objectForKey:@"total"]);
    LMTrace(@"Mail view: %@ rows=%lu more=%d total=%lld", [self sourceTitle], (unsigned long)[rows count], hasMore, total);
    [self reloadListView];
    [self updateSelectionState];
    [surface setNeedsDisplay:YES];
}

- (void)loadMore {
    if (!hasMore || loadingMore || loadingList || !client || [self isDraftView]) return;
    loadingMore = YES;
    moreOffset = [rows count];
    NSMutableDictionary *req = [NSMutableDictionary dictionaryWithObjectsAndKeys:@"list", @"op", [self selectedSourceId], @"source",
        [NSNumber numberWithUnsignedInteger:moreOffset], @"offset", [NSNumber numberWithInt:50], @"limit", nil];
    if ([query length]) [req setObject:query forKey:@"q"];
    [client request:req tag:@"more"];
    [listView setNeedsDisplay:YES];
}

- (BOOL)handleWheel:(NSEvent *)event {
    if (![linkSheet isHidden] || ![readingPanel isHidden] || LMWindowHasActiveSheet(window)) return YES;
    if (![searchPopover isHidden] && NSPointInRect([searchPopover convertPoint:[event locationInWindow] fromView:nil], [searchPopover bounds]))
        return YES;
    if (LMRouteZoomWheel(window, event)) return YES;
    if (![event respondsToSelector:@selector(lumenIsMouseWheel)] ||
        ![event lumenIsMouseWheel] || ![event deltaY]) return NO;
    for (NSScrollView *scroll in [NSArray arrayWithObjects:listScroll, bodyScroll, nil]) {
        if ([scroll isHiddenOrHasHiddenAncestor] ||
            !NSPointInRect([scroll convertPoint:[event locationInWindow] fromView:nil], [scroll bounds])) continue;
        NSClipView *clip = [scroll contentView];
        NSPoint p = [clip bounds].origin;
        CGFloat oldY = p.y;
        [scroll scrollWheel:event];
        p = [clip bounds].origin;
        LMTrace(@"Mail wheel %@: %.0f", scroll == listScroll ? @"list" : @"reader", p.y - oldY);
        return YES;
    }
    return NO;
}

- (void)listScrolled:(NSNotification *)n {
    if (!hasMore || loadingMore || loadingList) return;
    NSRect visible = [[listScroll contentView] bounds];
    if (NSMaxY(visible) > [listView contentHeight] - 20 * kRowH) [self loadMore];
}

- (void)accountReply:(NSDictionary *)reply tag:(NSString *)tag {
    if ([self isDraftView] && ([tag isEqual:@"list"] || [tag isEqual:@"get"])) return;
    if (![self selectedSourceId] && ([tag isEqual:@"list"] || [tag isEqual:@"more"])) return;
    if ([tag isEqual:@"get"] && !selectedId) return;
    if ([tag hasPrefix:@"smtp:"]) {
        for (LMComposer *c in [[composers copy] autorelease]) [c probeReply:reply token:[tag substringFromIndex:5]];
    }
    else if ([tag isEqual:@"sources"]) [self handleSources:reply];
    else if ([tag isEqual:@"list"]) [self handleList:reply];
    else if ([tag isEqual:@"more"]) [self handleMore:reply];
    else if ([tag isEqual:@"get"]) [self handleBody:reply];
    else if ([tag hasPrefix:@"ver:"]) [self handleVersion:reply];
    else if ([tag hasPrefix:@"w:"]) [self handleWrite:reply tag:tag];
    if ([tag isEqual:@"sources"] || [tag isEqual:@"list"]) [self findWantedMessage];
}

// ---- Rows and selection -----------------------------------------------------

- (NSMutableDictionary *)rowWithId:(NSString *)rid {
    for (NSMutableDictionary *r in rows) if ([[r objectForKey:@"id"] isEqual:rid]) return r;
    return nil;
}

- (void)reloadListView {
    NSRect clip = [[listScroll contentView] bounds];
    CGFloat height = MAX([listView contentHeight], NSHeight(clip));
    NSRect frame = NSMakeRect(0, 0, NSWidth(clip), height);
    if (!NSEqualRects([listView frame], frame)) [listView setFrame:frame];
    NSMutableArray *ids = [NSMutableArray array];
    NSString *chosen = nil;
    for (NSDictionary *row in rows) {
        NSString *rid = [row objectForKey:@"id"];
        NSString *key = [NSString stringWithFormat:@"%lu/%@/%@",(unsigned long)[[self selectedSourceId] length],[self selectedSourceId],rid];
        [ids addObject:key];
        if ([rid isEqual:selectedId]) chosen = key;
    }
    [listView publishRows:ids selected:chosen];
}

- (NSDictionary *)listLocation {
    NSPoint point = [[listScroll contentView] bounds].origin;
    NSUInteger top = MAX(0,floor(point.y/kRowH));
    return [NSDictionary dictionaryWithObjectsAndKeys:selectedId ?: @"", @"selected",
        top < [rows count] ? [[rows objectAtIndex:top] objectForKey:@"id"] : @"", @"anchor",
        [NSNumber numberWithDouble:point.y-top*kRowH], @"offset",
        [NSNumber numberWithUnsignedInteger:[rows count]], @"count", nil];
}

- (void)restoreLocation {
    if (!pendingLocation) return;
    NSDictionary *saved = [pendingLocation autorelease]; pendingLocation = nil;
    NSString *wanted = [saved objectForKey:@"selected"];
    NSUInteger index = [rows indexOfObjectIdenticalTo:[self rowWithId:wanted]];
    if (index != NSNotFound) [self selectRowAtIndex:index];
    NSUInteger top = [rows indexOfObjectIdenticalTo:[self rowWithId:[saved objectForKey:@"anchor"]]];
    if (top != NSNotFound) {
        NSClipView *clip = [listScroll contentView];
        NSPoint point = NSMakePoint(0,top*kRowH+[[saved objectForKey:@"offset"] doubleValue]);
        [clip scrollToPoint:[clip constrainScrollPoint:point]];
        [listScroll reflectScrolledClipView:clip];
    }
}

- (void)selectSourceWithId:(NSString *)sid {
    BOOL outbox = [sid isEqual:LMOutboxSource], local = outbox || [sid isEqual:LMDraftsSource];
    NSDictionary *match = local
        ? [NSDictionary dictionaryWithObjectsAndKeys:sid, @"source", outbox ? @"Outbox" : @"Unsent Drafts", @"name",
              @"On this computer", @"account", @"drafts", @"kind", nil]
        : [self sourceWithId:sid];
    if (!match) return;
    if ([sid isEqual:[self selectedSourceId]]) {
        if (localStore && [query length]) { [self clearSearch:nil]; return; }
        if (mode != 0) [self showMessages:nil];
        return;
    }
    if (source && !loadingList) [locations setObject:searchOrigin ?: [self listLocation] forKey:[self selectedSourceId]];
    [searchOrigin release]; searchOrigin = nil;
    [pendingLocation release]; pendingLocation = [[locations objectForKey:sid] retain];
    if (local) phase = LMPhaseReady;
    [searchTimer invalidate]; searchTimer = nil;
    [query release]; query = [@"" retain];
    [searchTokens removeAllObjects];
    [searchReturnSourceId release]; searchReturnSourceId = nil;
    [searchPopover setHidden:YES];
    [searchField setStringValue:@""];
    [notificationTarget release]; notificationTarget = nil;
    [source release]; source = [match retain];
    [rows removeAllObjects];
    [selectedId release]; selectedId = nil;
    [selectedRow release]; selectedRow = nil;
    [bodyError release]; bodyError = nil;
    bodyLoading = hasMore = loadingMore = NO;
    total = 0;
    [listStatus release]; listStatus = nil;
    [listError release]; listError = nil;
    for (id key in [attachmentStates allKeysForObject:[NSNumber numberWithInt:2]]) [attachmentStates removeObjectForKey:key];
    [attachmentFiles removeAllObjects];
    refreshing = NO;
    page = LMList;
    if (!local && !localStore) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults setObject:sid forKey:@"LumenMailLastSource"];
        [defaults synchronize];
    }
    if (local) { loadingList = NO; [self reloadDraftRows]; [self updateWindowTitle]; }
    else if (localStore) { [self loadLocalFolder]; }
    else [self requestListLimit:MAX(50,MIN(200,[[pendingLocation objectForKey:@"count"] integerValue]))];
    [[listScroll contentView] scrollToPoint:NSZeroPoint];
    [self renderBody];
    [self layoutAll];
    if (local || localStore) [self restoreLocation];
    [window makeFirstResponder:listView];
}

- (NSArray *)navigationListKey {
    return [NSArray arrayWithObjects:[self selectedSourceId] ?: @"", query ?: @"", nil];
}

- (NSArray *)navigationDetailKey {
    return selectedRow && [selectedId length] ? [[self navigationListKey] arrayByAddingObject:selectedId] : nil;
}

- (id)lumenNavigationIdentity {
    return [NSArray arrayWithObjects:[NSNumber numberWithInteger:page],
        [self navigationDetailKey] ?: [self navigationListKey], nil];
}

- (void)navigateBack:(id)sender {
    [self lumenNavigate:LMNavigateBack at:NSZeroPoint];
}

- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    if (![linkSheet isHidden] || ![readingPanel isHidden] || ![searchPopover isHidden] ||
        LMWindowHasActiveSheet(window)) return nil;
    if (direction == -1) {
        if (page == LMDetail && showReader && !showList && selectedRow) return @"Messages";
        if (page != LMNavigation && showList && !showSidebar) return @"Mailboxes";
    } else if (direction == 1) {
        if (page == LMNavigation && [navigationListVisit isEqual:[self navigationListKey]]) return @"Messages";
        if (page == LMList && [navigationDetailVisit isEqual:[self navigationDetailKey]]) return @"Message";
    }
    return nil;
}

- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    if (direction == -1 && page == LMDetail && !showList) {
        [navigationDetailVisit release];
        navigationDetailVisit = [[self navigationDetailKey] copy];
        [self showMessages:nil];
    } else if (direction == -1) {
        [navigationListVisit release];
        navigationListVisit = [[self navigationListKey] copy];
        [self showMailboxes:nil];
    } else if (page == LMNavigation) {
        [self showMessages:nil];
    } else {
        page = LMDetail;
        [self layoutAll];
        [self focusReader:nil];
    }
}

- (void)showOutbox:(id)sender { [self selectSourceWithId:LMOutboxSource]; }
- (void)showDrafts:(id)sender { [self selectSourceWithId:LMDraftsSource]; }
- (void)showMailboxes:(id)sender { page = LMNavigation; [self layoutAll]; [window makeFirstResponder:sidebarView]; }
- (void)focusReader:(id)sender { page = LMDetail; [window makeFirstResponder:[bodyScroll documentView]]; }
- (void)showMessages:(id)sender { page = LMList; [self layoutAll]; [window makeFirstResponder:listView]; }

- (void)reloadDraftRows {
    NSMutableArray *list = [NSMutableArray array];
    NSString *q = [query lowercaseString];
    for (NSDictionary *d in localDrafts) {
        NSString *state = LMailString([d objectForKey:@"delivery"]);
        if (([state length] > 0) != [[self selectedSourceId] isEqual:LMOutboxSource]) continue;
        NSString *label = [state isEqual:@"paused"] ? @"Paused · Resume Sending" :
            [state isEqual:@"failed"] ? @"Send failed · Review" : @"Delivery unknown · Check Sent";
        for (LMComposer *c in composers) if ([[c identifier] isEqual:[d objectForKey:@"id"]]) {
            if ([c isSending]) label = @"Sending…";
            if ([c isWaiting]) label = @"Will be sent when online · Review to cancel";
        }
        NSString *to = LMailString([d objectForKey:@"to"]), *subject = LMailString([d objectForKey:@"subject"]), *body = LMailString([d objectForKey:@"body"]);
        if ([q length]) {
            NSDictionary *probe = [NSDictionary dictionaryWithObjectsAndKeys:
                subject, @"title", to, @"to", body, @"detail", body, @"preview",
                [d objectForKey:@"updated"] ?: [NSNumber numberWithDouble:0], @"updated",
                [NSNumber numberWithBool:NO], @"unread", [NSNumber numberWithBool:NO], @"star", nil];
            if (!LMailRowMatchesQuery(probe, query)) continue;
        }
        NSDate *when = [NSDate dateWithTimeIntervalSince1970:[[d objectForKey:@"updated"] doubleValue]];
        NSString *shown = [when timeIntervalSinceNow] > -72000 ? LMFormatTime(when, nil, NO) : LMFormatDate(when, nil, 0);
        [list addObject:[NSMutableDictionary dictionaryWithObjectsAndKeys:
            LMailString([d objectForKey:@"id"]), @"id", [self selectedSourceId], @"source",
            [subject length] ? subject : @"(No subject)", @"title",
            [to length] ? to : @"No recipient", @"subtitle", shown, @"date",
            [state length] ? label : LMailCollapse(body), @"preview", body, @"detail", to, @"address",
            [NSNumber numberWithBool:YES], @"draft", [NSNumber numberWithBool:NO], @"unread", [NSNumber numberWithBool:NO], @"star", nil]];
    }
    NSArray *old = [rows valueForKey:@"id"];
    NSString *neighbor = selectedId ? LMCollectionNeighborKey(old,[old indexOfObject:selectedId],
        [NSSet setWithArray:[list valueForKey:@"id"]]) : nil;
    [rows setArray:list];
    total = (long long)[list count];
    hasMore = NO;
    LMTrace(@"Mail view: %@ rows=%lu", [self sourceTitle], (unsigned long)[list count]);
    if (selectedId && [self rowWithId:selectedId] && ![selectedRow isEqual:[self rowWithId:selectedId]]) {
        [selectedRow setDictionary:[self rowWithId:selectedId]];
        [self renderBody];
    }
    if (selectedId && ![self rowWithId:selectedId]) {
        [selectedId release]; selectedId = nil;
        [selectedRow release]; selectedRow = nil;
        [self renderBody];
        if (neighbor) [self selectRowAtIndex:[rows indexOfObjectIdenticalTo:[self rowWithId:neighbor]]];
    }
}

- (void)draftsChanged { [self showDraftList:[drafts allDrafts]]; }

- (void)showDraftList:(NSArray *)list {
    [list retain]; [localDrafts release]; localDrafts = list;
    if ([self isDraftView]) { [self reloadDraftRows]; }
    [self layoutAll];
}

- (BOOL)storeDraft:(NSDictionary *)draft {
    NSDictionary *entry = nil;
    if (![drafts saveDraft:draft entry:&entry]) return NO;
    LMTrace(@"Mail draft: saved");
    // Every draft on disk is not read again for each pause in typing.
    NSMutableArray *list = [NSMutableArray array];
    if (entry) [list addObject:entry];
    for (NSDictionary *d in localDrafts) if (![[d objectForKey:@"id"] isEqual:[draft objectForKey:@"id"]]) [list addObject:d];
    [self showDraftList:list];
    return YES;
}

- (BOOL)forgetDraft:(NSString *)identifier {
    if (![drafts removeDraftWithIdentifier:identifier]) return NO;
    LMTrace(@"Mail draft: removed");
    [self draftsChanged];
    return YES;
}

- (void)selectRowAtIndex:(NSUInteger)index {
    if (index == NSNotFound) {
        [selectedId release]; selectedId = nil;
        [selectedRow release]; selectedRow = nil;
        bodyLoading = NO;
        [self renderBody]; [self layoutAll];
        return;
    }
    if (index >= [rows count]) return;
    NSDictionary *row = [rows objectAtIndex:index];
    NSString *rid = LMailString([row objectForKey:@"id"]);
    if ([rid isEqual:selectedId] && selectedRow) return;
    [self clearLayout];
    [selectedId release]; selectedId = [rid copy];
    [selectedRow release]; selectedRow = [[NSMutableDictionary alloc] initWithDictionary:row];
    [bodyError release]; bodyError = nil;
    for (id key in [attachmentStates allKeysForObject:[NSNumber numberWithInt:2]]) [attachmentStates removeObjectForKey:key];
    [attachmentFiles removeAllObjects];
    if ([self isDraftView]) bodyLoading = NO;
    else { bodyLoading = YES; [self requestBodyFor:rid]; }
    if ([window firstResponder] == listView) page = LMList;
    LMTrace(@"Mail selected: %@", rid);
    [self renderBody];
    [self layoutAll];
    NSRect r = [listView rectForRow:index];
    [listView scrollRectToVisible:r];
    [listView setNeedsDisplay:YES];
}

- (void)openRowAtIndex:(NSUInteger)index {
    if (index >= [rows count]) return;
    [self selectRowAtIndex:index];
    if ([self isDraftView] && mode != 2) { [self editDraft:nil]; return; }
    page = LMDetail;
    [self layoutAll];
    [window makeFirstResponder:[bodyScroll documentView]];
    LMTrace(@"Mail detail: entered");
}

- (void)requestBodyFor:(NSString *)rid {
    if (localStore && ![self isDraftView]) {
        NSDictionary *reply = [localStore messageWithSource:[self selectedSourceId] id:rid
                                                      format:LMPreferHTML() ? @"html" : @"text"];
        [self handleBody:reply];
        return;
    }
    // Separate cache entries for the selected MIME alternative and layout protocol.
    [client request:[NSDictionary dictionaryWithObjectsAndKeys:@"get", @"op", [self selectedSourceId], @"source", rid, @"id",
        LMPreferHTML() ? @"html" : @"text", @"format", @"2", @"layout", nil] tag:@"get"];
}

- (void)handleBody:(NSDictionary *)reply {
    NSString *err = LMErrorText(reply);
    NSDictionary *row = [reply objectForKey:@"row"];
    if (err || ![row isKindOfClass:[NSDictionary class]]) {
        bodyLoading = NO;
        [bodyError release];
        bodyError = [(err ?: @"This message couldn’t be opened.") copy];
        [self renderBody];
        [self layoutAll];
        return;
    }
    if (![LMailString([row objectForKey:@"id"]) isEqual:selectedId] ||
        ![LMailString([row objectForKey:@"source"]) isEqual:[self selectedSourceId]]) return;
    bodyLoading = NO;
    [selectedRow removeObjectForKey:@"markup"];
    [selectedRow removeObjectForKey:@"inlineImages"];
    for (NSString *k in [row allKeys]) [selectedRow setObject:[row objectForKey:k] forKey:k];
    NSMutableDictionary *listed = [self rowWithId:selectedId];
    for (NSString *k in [NSArray arrayWithObjects:@"version", @"unread", @"star", @"date", nil])
        if ([row objectForKey:k]) [listed setObject:[row objectForKey:k] forKey:k];
    NSArray *atts = [row objectForKey:@"attachments"];
    LMTrace(@"Mail body: loaded attachments=%lu", (unsigned long)([atts isKindOfClass:[NSArray class]] ? [atts count] : 0));
    [self renderBody];
    [self layoutAll];
    [listView setNeedsDisplay:YES];

}

- (void)handleVersion:(NSDictionary *)reply {
    NSDictionary *row = [reply objectForKey:@"row"];
    if (![row isKindOfClass:[NSDictionary class]]) return;
    if (![LMailString([row objectForKey:@"source"]) isEqual:[self selectedSourceId]]) return;
    NSString *rid = LMailString([row objectForKey:@"id"]);
    NSMutableDictionary *listed = [self rowWithId:rid];
    for (NSString *k in [NSArray arrayWithObjects:@"version", @"unread", @"star", nil]) {
        if (![row objectForKey:k]) continue;
        [listed setObject:[row objectForKey:k] forKey:k];
        if ([rid isEqual:selectedId]) [selectedRow setObject:[row objectForKey:k] forKey:k];
    }
    [listView setNeedsDisplay:YES];
}

- (void)selectNextMessage:(id)sender {
    if (sender != nextBtn) [nextBtn acknowledgePress];
    NSUInteger n = [rows count];
    if (!n) return;
    NSUInteger i = 0;
    BOOL found = NO;
    for (NSUInteger k = 0; k < n; k++) if ([[[rows objectAtIndex:k] objectForKey:@"id"] isEqual:selectedId]) { i = k; found = YES; break; }
    if (found && i + 1 >= n) { [self loadMore]; return; }
    [self selectRowAtIndex:found ? i + 1 : 0];
}

- (void)selectPreviousMessage:(id)sender {
    if (sender != prevBtn) [prevBtn acknowledgePress];
    NSUInteger n = [rows count];
    for (NSUInteger k = 0; k < n; k++)
        if ([[[rows objectAtIndex:k] objectForKey:@"id"] isEqual:selectedId]) { if (k > 0) [self selectRowAtIndex:k - 1]; return; }
    if (n) [self selectRowAtIndex:0];
}

// ---- Reading pane -----------------------------------------------------------

- (void)readingSettings:(id)sender {
    BOOL visible = [readingPanel isHidden];
    if (visible && (![linkSheet isHidden] || LMWindowHasActiveSheet(window))) return;
    [readingPanel setHidden:!visible];
    if (visible) LMWindowRefreshOccludedTracking(window);
    [readingBtn setStyle:visible ? LMPillActive : LMPillSecondary];
    [window makeFirstResponder:showList ? (NSView *)listView : (NSView *)readingBtn];
    [self updateReadingZoomButton];
    LMTrace(@"Reading settings: %@", visible ? @"open" : @"closed");
    if (localStore) NSLog(@"Reading settings: %@", visible ? @"open" : @"closed");
    if (visible) {
        previousHTML = LMPreferHTML();
        previousPictures = LMAutoPictures();
        [readingPanel update];
        return;
    }
    // Apply the final choice once, after the popover has closed. Avoid
    // downloading alternatives or pictures while comparing settings.
    if (!selectedId || [self isDraftView]) return;
    if (previousHTML != LMPreferHTML()) {
        if (!bodyLoading && !LMailBool([selectedRow objectForKey:@"hasHTML"])) return;
        [self clearLayout];
        bodyLoading = YES;
        [bodyError release]; bodyError = nil;
        [self requestBodyFor:selectedId];
    } else if (previousPictures != LMAutoPictures() && LMPreferHTML() &&
               !bodyLoading && [selectedRow objectForKey:@"markup"]) {
        [self clearLayout];
    } else return;
    [self renderBody];
    [self layoutAll];
}

- (void)changeFormat:(BOOL)html {
    if (html == LMPreferHTML()) return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setBool:!html forKey:@"LumenMailPlainText"];
    [defaults synchronize];
    [readingPanel update];
    LMTrace(@"Reading preference: %@", html ? @"HTML" : @"text");
}

- (void)showHTML:(id)sender { [self changeFormat:YES]; }
- (void)showText:(id)sender { [self changeFormat:NO]; }

- (void)changePictures:(NSButton *)sender {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setBool:[sender state] == NSOnState forKey:@"LumenMailRemotePictures"];
    [defaults synchronize];
    [readingPanel update];
    LMTrace(@"Automatic pictures: %d", LMAutoPictures());
    [documentCache removeAllObjects];
}

- (void)forgetBrowserTask {
    if (!browserTask) return;
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSTaskDidTerminateNotification object:browserTask];
    [browserTask release]; browserTask = nil;
}

- (void)clearLayout {
    [self forgetBrowserTask];
    [linkSheet dismiss];
    [layoutJob cancel]; [layoutJob release]; layoutJob = nil;
    if ([bodyScroll documentView] == documentView) {
        if ([window firstResponder] == documentView) [window makeFirstResponder:listView];
        [bodyScroll setDocumentView:bodyText];
        [bodyScroll setHasHorizontalScroller:NO];
    }
    [documentView clearDocument];
    [selectedRow removeObjectForKey:@"layoutReady"];
    [selectedRow removeObjectForKey:@"layoutFailed"];
}

- (void)documentRenderFailed {
    // Keep the ordinary reader available if even the page preview cannot be made.
    [self clearLayout];
    [selectedRow setObject:@"yes" forKey:@"layoutFailed"];
    [self renderBody];
    [self layoutAll];
}

- (BOOL)displayLayout:(NSDictionary *)result {
    BOOL replacing = [bodyScroll documentView] == documentView;
    NSPoint pos = replacing ? [[bodyScroll contentView] bounds].origin : NSZeroPoint;
    if (!replacing) [documentView setReadingScale:readingZoom];
    BOOL ready = [[result objectForKey:@"pdf"] length] && [documentView loadPDF:[result objectForKey:@"pdf"]];
    if (!ready) {
        if ([selectedRow objectForKey:@"layoutReady"] || [[result objectForKey:@"partial"] boolValue]) return NO;
        [selectedRow setObject:@"yes" forKey:@"layoutFailed"];
        if ([bodyScroll documentView] != documentView) {
            [self renderBody];
            LMTrace(@"Mail layout: text fallback");
        }
        [self layoutAll];
        return NO;
    }
    [selectedRow setObject:@"yes" forKey:@"layoutReady"];
    NSInteger remote = [[result objectForKey:@"remote"] integerValue];
    NSInteger loaded = [[result objectForKey:@"loaded"] integerValue];
    BOOL entered = [window firstResponder] == bodyText;
    if ([bodyScroll documentView] != documentView) [bodyScroll setDocumentView:documentView];
    if (entered) [window makeFirstResponder:documentView];
    [self layoutAll];
    NSClipView *clip = [bodyScroll contentView];
    [clip scrollToPoint:[clip constrainScrollPoint:pos]];
    [bodyScroll reflectScrolledClipView:clip];
    LMTrace(@"Mail format: HTML remote=%ld loaded=%ld automatic=%d", (long)remote, (long)loaded, LMAutoPictures());
    return YES;
}

- (void)layoutProgress:(LMLayoutJob *)job {
    if (job == layoutJob) [self displayLayout:[job result]];
}

- (void)layoutFinished:(LMLayoutJob *)job {
    if (job != layoutJob) return;
    NSDictionary *result = [[[job result] retain] autorelease];
    [layoutJob autorelease]; layoutJob = nil;
    if ([self displayLayout:result] &&
        (!LMAutoPictures() || [[result objectForKey:@"loaded"] isEqual:[result objectForKey:@"remote"]]))
        [documentCache setObject:result forKey:[job key] cost:[[result objectForKey:@"pdf"] length]];
}

- (void)startLayout {
    BOOL allow = LMAutoPictures();
    NSArray *key = [NSArray arrayWithObjects:[self selectedSourceId], selectedId,
                     [NSNumber numberWithBool:allow], nil];
    NSDictionary *cached = [documentCache objectForKey:key];
    if (cached) {
        LMTrace(@"Mail layout: cached");
        [self displayLayout:cached];
        return;
    }
    layoutJob = [[LMLayoutJob alloc] initWithTarget:self key:key row:selectedRow pictures:allow];
    [layouts addOperation:layoutJob];
}

- (void)openDocumentLink:(NSString *)link {
    NSURL *url = [NSURL URLWithString:link];
    if (![[url host] length] || [url user] || [url password] ||
        !([[url scheme] isEqual:@"https"] || [[url scheme] isEqual:@"http"])) return;
    if (![linkSheet isHidden] || ![readingPanel isHidden] || LMWindowHasActiveSheet(window)) return;
    [self forgetBrowserTask];
    if (LMDirectLinks()) [self launchLink:link];
    else [linkSheet present:link failed:NO];
}

- (void)launchLink:(NSString *)address {
    NSTask *task = browserTask = [NSTask new];
    [task setLaunchPath:@"/usr/bin/xdg-open"];
    [task setArguments:[NSArray arrayWithObject:address]];
    [task setStandardError:[NSFileHandle fileHandleWithNullDevice]];
    [task setStandardOutput:[NSFileHandle fileHandleWithNullDevice]];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(browserFinished:)
        name:NSTaskDidTerminateNotification object:task];
    @try {
        [task launch];
        LMTrace(@"Mail link: sent to browser");
    } @catch (NSException *exception) {
        [self forgetBrowserTask];
        [linkSheet present:address failed:YES];
    }
}

- (void)browserFinished:(NSNotification *)note {
    NSTask *task = [note object];
    if (task != browserTask) return;
    if ([task terminationStatus] != 0 && [readingPanel isHidden] && [linkSheet isHidden] && !LMWindowHasActiveSheet(window))
        [linkSheet present:[[task arguments] firstObject] failed:YES];
    [self forgetBrowserTask];
}

- (BOOL)textView:(NSTextView *)tv clickedOnLink:(id)link atIndex:(NSUInteger)charIndex {
    NSString *urlStr = [link isKindOfClass:[NSURL class]] ? [(NSURL *)link absoluteString] :
        ([link isKindOfClass:[NSString class]] ? (NSString *)link : nil);
    if ([urlStr length]) [self openDocumentLink:urlStr];
    return YES;
}

- (void)renderBody {
    if (!selectedRow) [self clearLayout];
    if (LMPreferHTML() && !bodyError && !bodyLoading && ![selectedRow objectForKey:@"layoutFailed"] &&
        [LMailString([selectedRow objectForKey:@"markup"]) length]) {
        if ([selectedRow objectForKey:@"layoutReady"]) return;
        if (!layoutJob) [self startLayout];
        if ([selectedRow objectForKey:@"layoutReady"]) return;
    }
    if (bodyLoading || layoutJob) {
        if (layoutJob) LMTrace(@"Mail reader: waiting for HTML");
        return;
    }
    LMPalette p = LMPaletteCurrent();
    LMConfigureTextViewLinks(bodyText, p);
    NSMutableAttributedString *out = [[[NSMutableAttributedString alloc] init] autorelease];
    NSMutableParagraphStyle *para = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [para setLineSpacing:3.5];
    NSMutableParagraphStyle *quotePara = [[para mutableCopy] autorelease];
    [quotePara setFirstLineHeadIndent:14];
    [quotePara setHeadIndent:14];
    NSDictionary *plain = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeBodySize*MailScale(), NO), NSFontAttributeName,
        LMRawColor(p.ink), NSForegroundColorAttributeName, para, NSParagraphStyleAttributeName, nil];
    NSDictionary *quote = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(14*MailScale(), NO), NSFontAttributeName,
        LMRawColor(p.muted), NSForegroundColorAttributeName, quotePara, NSParagraphStyleAttributeName, nil];
    NSDictionary *dim = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(13.5, NO), NSFontAttributeName,
        LMRawColor(p.muted), NSForegroundColorAttributeName, para, NSParagraphStyleAttributeName, nil];
    if (!selectedRow) {
        [bodyText setReadingText:out scale:readingZoom];
        return;
    }
    if (bodyError) [out appendAttributedString:[[[NSAttributedString alloc] initWithString:bodyError attributes:dim] autorelease]];
    else {
        LMTrace(@"Mail reader: showing text");
        NSString *text = LMailString([selectedRow objectForKey:@"detail"]);
        BOOL clipped = LMailBool([selectedRow objectForKey:@"truncated"]);
        if ([text length] > 200000) { text = [text substringToIndex:200000]; clipped = YES; }
        if (![[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length]) {
            [out appendAttributedString:[[[NSAttributedString alloc] initWithString:@"This message has no text." attributes:dim] autorelease]];
        } else {
            text = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"] stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
            NSArray *lines = [text componentsSeparatedByString:@"\n"];
            for (NSUInteger i = 0; i < [lines count]; i++) {
                NSString *line = [lines objectAtIndex:i];
                NSString *piece = [line stringByAppendingString:i + 1 < [lines count] ? @"\n" : @""];
                [out appendAttributedString:[[[NSAttributedString alloc] initWithString:piece
                    attributes:[line hasPrefix:@">"] ? quote : plain] autorelease]];
            }
            // Apply contrast-checked p.accentText (>=4.5:1) link attributes to plain-text URLs.
            NSString *full = [out string];
            NSUInteger fullLen = [full length];
            NSColor *linkColor = LMRawColor(p.accentText);
            for (NSString *scheme in [NSArray arrayWithObjects:@"https://", @"http://", nil]) {
                NSRange sr = NSMakeRange(0, fullLen);
                while (sr.length > 0) {
                    NSRange hit = [full rangeOfString:scheme options:NSCaseInsensitiveSearch range:sr];
                    if (hit.location == NSNotFound) break;
                    NSUInteger end = NSMaxRange(hit);
                    while (end < fullLen) {
                        unichar ch = [full characterAtIndex:end];
                        if (ch <= 0x20 || ch == '<' || ch == '>' || ch == '"' || ch == '\'' || ch == ')') break;
                        end++;
                    }
                    while (end > NSMaxRange(hit)) {
                        unichar tail = [full characterAtIndex:end - 1];
                        if (tail == '.' || tail == ',' || tail == ';' || tail == ':') end--;
                        else break;
                    }
                    if (end > NSMaxRange(hit)) {
                        NSRange ur = NSMakeRange(hit.location, end - hit.location);
                        NSString *urlStr = [full substringWithRange:ur];
                        NSURL *u = [NSURL URLWithString:urlStr];
                        if (u && [[u host] length] && ![u user] && ![u password]) {
                            [out addAttribute:NSLinkAttributeName value:u range:ur];
                            [out addAttribute:NSForegroundColorAttributeName value:linkColor range:ur];
                            [out addAttribute:NSUnderlineStyleAttributeName value:[NSNumber numberWithInt:NSUnderlineStyleSingle] range:ur];
                        }
                    }
                    sr = NSMakeRange(end, fullLen - end);
                }
            }
            if (clipped) [out appendAttributedString:[[[NSAttributedString alloc] initWithString:@"\n\n… The rest of this long message isn’t shown." attributes:dim] autorelease]];
        }
    }
    [bodyText setReadingText:out scale:readingZoom];
    [bodyText scrollRangeToVisible:NSMakeRange(0, 0)];
    [[bodyScroll contentView] scrollToPoint:NSZeroPoint];
    [bodyScroll reflectScrolledClipView:[bodyScroll contentView]];
}

- (void)pageBody:(id)sender {
    if ([bodyScroll documentView] == documentView) [documentView pageDown:nil];
    else [bodyText pageDown:nil];
}

// ---- Flags ------------------------------------------------------------------

- (void)setFlag:(NSString *)key value:(BOOL)value forRowId:(NSString *)rid {
    NSNumber *n = [NSNumber numberWithBool:value];
    [[self rowWithId:rid] setObject:n forKey:key];
    if ([rid isEqual:selectedId]) [selectedRow setObject:n forKey:key];
}

- (NSString *)writeTag:(NSDictionary *)context {
    NSString *tag = [NSString stringWithFormat:@"w:%u", ++writeSerial];
    [pendingWrites setObject:context forKey:tag];
    return tag;
}

// Applies a read or star change immediately and asks the service to store it.
- (void)applyFlag:(NSString *)action toRowId:(NSString *)rid {
    NSMutableDictionary *row = [self rowWithId:rid];
    if (!row && [rid isEqual:selectedId]) row = selectedRow;
    if (!row || [self isDraftView] || (!client && !localStore)) return;
    if ([self sourceReadonly] || LMailBool([row objectForKey:@"restricted"])) {
        [self showBanner:@"This message can’t be changed because the mailbox is read-only." kind:1];
        return;
    }
    BOOL oldUnread = LMailBool([row objectForKey:@"unread"]), oldStar = LMailBool([row objectForKey:@"star"]);
    if ([action isEqual:@"read"]) [self setFlag:@"unread" value:NO forRowId:rid];
    else if ([action isEqual:@"unread"]) [self setFlag:@"unread" value:YES forRowId:rid];
    else if ([action isEqual:@"star"]) {
        [self setFlag:@"star" value:YES forRowId:rid];
        [listView triggerStarPopForRowId:rid];
        if ([rid isEqual:selectedId]) [starBtn triggerStarPop];
    } else if ([action isEqual:@"unstar"]) [self setFlag:@"star" value:NO forRowId:rid];
    if (localStore) {
        [localStore setFlag:action forSource:[self selectedSourceId] id:rid];
        if ([action isEqual:@"star"] || [action isEqual:@"unstar"]) {
            NSLog(@"Flagged: %d", [action isEqual:@"star"] ? 1 : 0);
        }
        [self layoutAll];
        [listView setNeedsDisplay:YES];
        return;
    }
    NSString *tag = [self writeTag:[NSDictionary dictionaryWithObjectsAndKeys:@"flag", @"kind", rid, @"id", action, @"action",
        [self selectedSourceId], @"source", [NSNumber numberWithBool:oldUnread], @"unread", [NSNumber numberWithBool:oldStar], @"star", nil]];
    [client request:[NSDictionary dictionaryWithObjectsAndKeys:@"write", @"op", [self selectedSourceId], @"source", action, @"action",
        rid, @"id", LMailString([row objectForKey:@"version"]), @"version", nil] tag:tag];
    [self layoutAll];
    [listView setNeedsDisplay:YES];
}

- (void)toggleStarAtIndex:(NSUInteger)index {
    if (index >= [rows count]) return;
    NSDictionary *row = [rows objectAtIndex:index];
    [self applyFlag:LMailBool([row objectForKey:@"star"]) ? @"unstar" : @"star" toRowId:LMailString([row objectForKey:@"id"])];
}

- (void)toggleStar:(id)sender {
    if (sender != starBtn) [starBtn acknowledgePress];
    if (!selectedRow) return;
    [self applyFlag:LMailBool([selectedRow objectForKey:@"star"]) ? @"unstar" : @"star" toRowId:selectedId];
}

- (void)keepOnDesktop:(id)sender {
    (void)sender;
    if ([self isDraftView]) return;
    NSString *mailbox = [[localStore directory] stringByAppendingPathComponent:[self sourceTitle]];
    NSDictionary *fields = LMailDesktopFields(selectedRow, mailbox);
    if (!fields) return;
    [LMSend widget:LMWidgetPinRequest(@"mail_thread", fields) target:self then:@selector(keptOnDesktop:)];
}

- (void)keptOnDesktop:(LMSend *)sent {
    int result = [sent widgetResult];
    [self showBanner:LMWidgetSendMessage(result) kind:result == LMWidgetSendFailed ? 1
        : result == LMWidgetSendDelivered ? 2 : 0];
}

- (void)toggleRead:(id)sender {
    if (sender != readBtn) [readBtn acknowledgePress];
    if (!selectedRow) return;
    [self applyFlag:LMailBool([selectedRow objectForKey:@"unread"]) ? @"read" : @"unread" toRowId:selectedId];
}

- (void)handleWrite:(NSDictionary *)reply tag:(NSString *)tag {
    NSDictionary *ctx = [[[pendingWrites objectForKey:tag] retain] autorelease];
    if (!ctx) return;
    [pendingWrites removeObjectForKey:tag];
    NSString *kind = [ctx objectForKey:@"kind"];
    NSString *err = LMErrorText(reply), *status = LMailString([reply objectForKey:@"status"]);
    BOOL failed = err != nil || LMailStatusFailed(status);
    if ([kind isEqual:@"send"]) {
        LMComposer *composer = [ctx objectForKey:@"composer"];
        BOOL accepted = !failed && !LMailBool([reply objectForKey:@"uncertain"]) && ([status hasPrefix:@"Message sent to "] || [status isEqual:@"Sent"] || [status isEqual:@"Message sent"]);
        if (!accepted) {
            BOOL refused = !LMailBool([reply objectForKey:@"uncertain"]) &&
                ([status isEqual:@"rejected"] || [err hasSuffix:@"Nothing was sent."]);
            if (LMailBool([reply objectForKey:@"unsent"])) {
                refused = YES;
                err = @"Couldn’t reach Online Accounts. Nothing was sent. Try again in a moment.";
            }
            if (refused && LMailBool([reply objectForKey:@"offline"])) {
                LMTrace(@"Mail send: waiting");
                [composer waitForServer];
                return;
            }
            NSString *msg = refused ? (err ?: @"The server rejected this message.") :
                @"Delivery unknown. Check Sent before writing another message.";
            LMTrace(@"Mail send: failed");
            [composer sendFailed:msg unknown:!refused];
            if ([self isDraftView]) [self layoutAll];
            if (![[composer window] isVisible]) [self showBanner:msg kind:1];
            return;
        }
        LMTrace(@"Mail send: accepted");
        [composer sendAccepted:status note:LMailString([reply objectForKey:@"note"])];
        return;
    }
    if ([kind isEqual:@"forward"]) {
        [[ctx objectForKey:@"composer"] fetchedFile:[ctx objectForKey:@"entry"]
                                               data:err ? nil : LMailDecodeBase64([reply objectForKey:@"data"])];
        return;
    }
    if ([kind isEqual:@"attachment"]) {
        [self finishAttachment:reply context:ctx];
        [[ctx objectForKey:@"activity"] finish];
        return;
    }
    NSString *rid = [ctx objectForKey:@"id"];
    if (failed) {
        LMTrace(@"Mail write: %@ failed", [ctx objectForKey:@"action"]);
        if ([[ctx objectForKey:@"source"] isEqual:[self selectedSourceId]]) {
            [self setFlag:@"unread" value:[[ctx objectForKey:@"unread"] boolValue] forRowId:rid];
            [self setFlag:@"star" value:[[ctx objectForKey:@"star"] boolValue] forRowId:rid];
        }
        BOOL conflict = [[status lowercaseString] rangeOfString:@"conflict"].location != NSNotFound;
        [self showBanner:err ?: (conflict ? @"That message changed somewhere else. Refreshing your mailbox." : [NSString stringWithFormat:@"The change wasn’t saved (%@).", status]) kind:1];
        if (conflict) [self refreshMail:nil];
        [self layoutAll];
        [listView setNeedsDisplay:YES];
        return;
    }
    LMTrace(@"Mail write: %@ ok", [ctx objectForKey:@"action"]);
    if ([[ctx objectForKey:@"source"] isEqual:[self selectedSourceId]])
        [client request:[NSDictionary dictionaryWithObjectsAndKeys:@"get", @"op", [self selectedSourceId], @"source", rid, @"id", nil]
                    tag:[@"ver:" stringByAppendingString:rid]];
}

// ---- Attachments ------------------------------------------------------------

- (void)saveAttachments:(id)sender {
    NSUInteger count = [[selectedRow objectForKey:@"attachments"] count];
    [attachmentFiles removeAllObjects];   // The command saves; choosing a saved attachment opens it.
    for (NSUInteger i=0; i<count; i++) [self openAttachmentAtIndex:i];
}

- (void)saveDecodedAttachment:(NSData *)data name:(NSString *)name key:(NSArray *)key error:(NSString *)err {
    NSString *saved = nil, *path = nil;
    if (data) {
        NSString *dir = [LMailHome() stringByAppendingPathComponent:@"Downloads"];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
        path = LMailSaveAttachment(dir, name, data);
        saved = [path lastPathComponent];
    }
    if (saved) {
        [attachmentStates setObject:[NSNumber numberWithInt:2] forKey:key];
        [attachmentFiles setObject:path forKey:key];
        [savedAttachment release]; savedAttachment = [path copy];
        LMTrace(@"Mail attachment: saved %@ bytes=%lu", saved, (unsigned long)[data length]);
        [self setBannerText:[NSString stringWithFormat:@"Saved “%@” to Downloads.", saved] kind:2
                actionTitle:@"Open" action:@selector(openSavedAttachment:)];
    } else {
        [attachmentStates removeObjectForKey:key];
        LMTrace(@"Mail attachment: failed");
        [self showBanner:err ?: @"The attachment couldn’t be saved." kind:1];
    }
    [readerHeader setNeedsDisplay:YES];
}

// The saved copy opens in its app. When no app here opens its kind, the
// shared sheet says so and leads to apps that do.
- (void)openSavedFile:(NSString *)path {
    // Asked without waiting: telling a file's kind reads its first bytes, and
    // Downloads is not on this computer's own disk for everyone.
    [savedOpening stop];
    [savedOpening release];
    savedOpening = [[LMOpener openPath:path owner:window header:0 target:self action:@selector(savedFileOpened:)] retain];
}

- (void)savedFileOpened:(LMOpener *)opener {
    if (opener != savedOpening) return;
    NSString *name = [[opener path] lastPathComponent];
    [[opener review] setTextScale:MailScale() touch:NO rightToLeft:MailRTL(surface)];
    LMTrace(@"Mail attachment: open %@ result=%d", name, (int)[opener result]);
    if ([opener result] == LMOpenUnavailable)
        [self showBanner:[NSString stringWithFormat:@"“%@” couldn’t be opened. It is in Downloads.", name] kind:1];
    [savedOpening autorelease];
    savedOpening = nil;
}

- (void)openSavedAttachment:(id)sender { if (savedAttachment) [self openSavedFile:savedAttachment]; }

- (void)openAttachmentAtIndex:(NSUInteger)index {
    NSArray *atts = [selectedRow objectForKey:@"attachments"];
    if (![atts isKindOfClass:[NSArray class]] || index >= [atts count] || (!client && !localStore)) return;
    NSDictionary *att = [atts objectAtIndex:index];
    NSArray *key = [self attachmentKey:index];
    if ([[attachmentStates objectForKey:key] intValue] == 1) return;
    // Chosen again once it is saved: open that copy instead of saving another.
    NSString *copy = [attachmentFiles objectForKey:key];
    if (copy && [[NSFileManager defaultManager] fileExistsAtPath:copy]) { [self openSavedFile:copy]; return; }
    if (LMailNumber([att objectForKey:@"size"]) > 100000000) {
        [self showBanner:@"That attachment is too large to open here." kind:1];
        return;
    }
    if (localStore) {
        NSString *attName = LMailString([att objectForKey:@"name"]);
        NSData *data = [localStore attachmentDataForSource:[self selectedSourceId]
                                                        id:selectedId
                                                      part:LMailString([att objectForKey:@"id"])
                                                      name:&attName];
        [self saveDecodedAttachment:data name:attName key:key error:nil];
        return;
    }
    [attachmentStates setObject:[NSNumber numberWithInt:1] forKey:key];
    LMActivity *activity = [LMActivity begin:@"Saving attachment" owner:self show:@selector(showMail:) stop:NULL];
    NSString *tag = [self writeTag:[NSDictionary dictionaryWithObjectsAndKeys:@"attachment", @"kind", key, @"key", activity, @"activity",
        LMailString([att objectForKey:@"name"]), @"name", nil]];
    [client request:[NSDictionary dictionaryWithObjectsAndKeys:@"attachment", @"op", [self selectedSourceId], @"source",
        selectedId, @"id", LMailString([att objectForKey:@"id"]), @"part", nil] tag:tag];
    [readerHeader setNeedsDisplay:YES];
}

- (void)finishAttachment:(NSDictionary *)reply context:(NSDictionary *)ctx {
    NSArray *key = [ctx objectForKey:@"key"];
    NSString *err = LMErrorText(reply);
    NSData *data = err ? nil : LMailDecodeBase64([reply objectForKey:@"data"]);
    [self saveDecodedAttachment:data name:[ctx objectForKey:@"name"] key:key error:err];
}

// ---- Compose ----------------------------------------------------------------

- (NSArray *)senderSources {
    if (localStore) return [NSArray array];
    NSMutableArray *list = [NSMutableArray array];
    for (NSDictionary *s in sources)
        if ([LMailString([s objectForKey:@"kind"]) isEqual:@"inbox"] && !LMailBool([s objectForKey:@"readonly"]))
            [list addObject:s];
    return list;
}

- (NSString *)inboxSourceForAccount:(NSString *)account {
    for (NSDictionary *s in [self senderSources])
        if ([LMailString([s objectForKey:@"account"]) isEqual:account]) return [s objectForKey:@"source"];
    return nil;
}

- (NSString *)defaultSenderSourceId {
    NSString *pick = [self inboxSourceForAccount:LMailString([source objectForKey:@"account"])];
    if (pick) return pick;
    NSArray *all = [self senderSources];
    return [all count] ? [[all objectAtIndex:0] objectForKey:@"source"] : nil;
}

- (LMComposer *)openComposerWithDraft:(NSDictionary *)draft focusBody:(BOOL)body how:(NSString *)how {
    LMComposer *composer = [[LMComposer alloc] initWithController:self draft:draft focusBody:body];
    [composers addObject:composer];
    [composer release];
    [composer show];
    LMTrace(@"Mail compose: open %@", how);
    return composer;
}

- (void)openParsedMailto:(NSDictionary *)parsed {
    NSString *from = [self defaultSenderSourceId];
    NSString *to = LMailString([parsed objectForKey:@"to"]);
    NSString *cc = LMailString([parsed objectForKey:@"cc"]);
    NSString *bcc = LMailString([parsed objectForKey:@"bcc"]);
    NSString *subject = LMailString([parsed objectForKey:@"subject"]);
    NSString *body = LMailString([parsed objectForKey:@"body"]);
    NSMutableDictionary *draft = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        from ?: @"", @"source", to, @"to", subject, @"subject", body, @"body", nil];
    if ([cc length]) [draft setObject:cc forKey:@"cc"];
    if ([bcc length]) [draft setObject:bcc forKey:@"bcc"];
    [self openComposerWithDraft:draft focusBody:([to length] > 0 && [subject length] > 0) how:@"mailto"];
}

- (void)flushPendingMailto {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(flushPendingMailto) object:nil];
    initialSourcesDone = YES;
    if (![pendingMailtoURLs count]) return;
    NSArray *queued = [NSArray arrayWithArray:pendingMailtoURLs];
    [pendingMailtoURLs removeAllObjects];
    for (NSDictionary *parsed in queued) [self openParsedMailto:parsed];
}

// A desktop card leaves dropped files in an unsent draft and opens it by id.
// The address names only a draft already in this person's private store.
- (BOOL)openStoredDraft:(NSString *)url {
    NSString *identifier = LMailDraftURL(url);
    if (!identifier) return NO;
    [self draftsChanged];
    for (LMComposer *c in composers)
        if ([[c identifier] isEqual:identifier]) { [c reveal:nil]; return YES; }
    for (NSDictionary *d in localDrafts) {
        if (![[d objectForKey:@"id"] isEqual:identifier]) continue;
        NSMutableDictionary *draft = [NSMutableDictionary dictionaryWithDictionary:d];
        if (![LMailString([d objectForKey:@"source"]) length])
            [draft setObject:[self defaultSenderSourceId] ?: @"" forKey:@"source"];
        [self openComposerWithDraft:draft focusBody:YES how:@"draft"];
        return YES;
    }
    [self showBanner:@"That draft is no longer available." kind:1];
    return YES;
}

- (BOOL)openMailtoURLs:(NSArray *)urls {
    if (![urls isKindOfClass:[NSArray class]] || ![urls count]) return NO;
    if ([self openStoredDraft:[urls objectAtIndex:0]]) return YES;
    NSMutableArray *parsedList = [NSMutableArray array];
    for (id item in urls) {
        if (![item isKindOfClass:[NSString class]]) continue;
        NSDictionary *parsed = LMParsedMailtoURL(item);
        if (parsed) [parsedList addObject:parsed];
    }
    if (![parsedList count]) return NO;
    if (client && !initialSourcesDone) {
        [pendingMailtoURLs addObjectsFromArray:parsedList];
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(flushPendingMailto) object:nil];
        [self performSelector:@selector(flushPendingMailto) withObject:nil afterDelay:2.0];
        return YES;
    }
    for (NSDictionary *parsed in parsedList) [self openParsedMailto:parsed];
    return YES;
}

- (void)composeMessage:(id)sender {
    if (sender != composeBtn) [composeBtn acknowledgePress];
    NSString *from = [self defaultSenderSourceId];
    [self openComposerWithDraft:[NSDictionary dictionaryWithObjectsAndKeys:from ?: @"", @"source", nil] focusBody:NO how:@"new"];
}

- (NSString *)replyAddress {
    NSString *problem = nil;
    NSArray *asked = LMailRecipients(LMailString([selectedRow objectForKey:@"replyTo"]), NULL);
    if ([asked count] && ![[self sourceKind] isEqual:@"sent"]) return [asked componentsJoinedByString:@", "];
    NSString *a = LMailRecipient(LMailString([selectedRow objectForKey:@"address"]), &problem);
    if (!a) a = LMailRecipient(LMailString([selectedRow objectForKey:@"subtitle"]), &problem);
    return a;
}

- (NSMenu *)menuForSplitButton:(LMSplitButton *)split {
    if (split != replySplit) return nil;
    BOOL bodyReady = selectedRow != nil && !bodyLoading && !bodyError && ![self isDraftView];
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Reply Options"] autorelease];
    NSMenuItem *r = [menu addItemWithTitle:@"Reply" action:@selector(replyToMessage:) keyEquivalent:@"r"];
    [r setTarget:self]; [r setEnabled:bodyReady];
    NSMenuItem *ra = [menu addItemWithTitle:@"Reply All" action:@selector(replyAllToMessage:) keyEquivalent:@"R"];
    [ra setTarget:self]; [ra setEnabled:bodyReady];
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *fwd = [menu addItemWithTitle:@"Forward" action:@selector(forwardMessage:) keyEquivalent:@"f"];
    [fwd setTarget:self]; [fwd setEnabled:bodyReady];
    return menu;
}

- (NSDictionary *)notesReference {
    if (sendingToNotes || phase != LMPhaseReady || !selectedRow || [self isDraftView] || [[self sourceKind] isEqual:@"drafts"] ||
        bodyLoading || bodyError || ![linkSheet isHidden] || ![readingPanel isHidden] ||
        [LMPrintSheet activeIn:window] || [LMReview activeIn:window] || !LMNotesAvailable()) return nil;
    return LMailNotesReference(selectedRow, localStore != nil);
}

- (void)sendToNotes:(id)sender {
    NSDictionary *request = [self notesReference];
    if (!request) return;
    sendingToNotes = [LMActivity begin:@"Sending a link to Notes" owner:self show:@selector(showMail:) stop:NULL];
    [sendingToNotes setAppIdentifier:@"org.lumenstep.mail"];
    [self showBanner:@"Sending a link to Notes…" kind:0];
    [LMSend notesCapture:request target:self then:@selector(sentToNotes:)];
}

- (void)sentToNotes:(LMSend *)sent {
    [sendingToNotes finish];
    sendingToNotes = nil;
    if ([sent ok]) [self showBanner:@"Link saved in the Notes Inbox." kind:0];
    else [self showBanner:@"Couldn’t confirm the link. Check the Notes Inbox." kind:1];
}

- (NSDictionary *)lumenConsoleSelection {
    if (phase != LMPhaseReady || bodyLoading || bodyError || [self isDraftView] || !selectedRow
        || [[selectedRow objectForKey:@"restricted"] boolValue]
        || ![linkSheet isHidden] || ![readingPanel isHidden] || [window firstResponder] == [searchField currentEditor]) return nil;
    NSString *body = LMailString([selectedRow objectForKey:@"detail"]);
    if (![body length] || [body length] > 12000) return nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:body, @"text", [self selectedSourceId], @"source",
        [selectedRow objectForKey:@"id"], @"message", nil];
}

- (NSDictionary *)lumenMCPContext {
    NSMutableDictionary *ctx = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        ([self selectedSourceId] ?: @""), @"folder_id",
        ([self sourceTitle] ?: @""), @"folder_name",
        ([self sourceKind] ?: @""), @"folder_kind",
        [NSNumber numberWithUnsignedInteger:[composers count]], @"open_composers_count",
        nil];
    if (selectedRow && ![[selectedRow objectForKey:@"restricted"] boolValue]) {
        NSString *detail = LMailString([selectedRow objectForKey:@"detail"]);
        if (![detail length]) detail = LMailString([selectedRow objectForKey:@"preview"]);
        if ([detail length] > 12000) detail = [detail substringToIndex:12000];
        [ctx setObject:[NSDictionary dictionaryWithObjectsAndKeys:
            LMailString([selectedRow objectForKey:@"id"]), @"id",
            LMailString([selectedRow objectForKey:@"title"]), @"subject",
            LMailString([selectedRow objectForKey:@"subtitle"]), @"from",
            LMailString([selectedRow objectForKey:@"address"]), @"address",
            LMailString([selectedRow objectForKey:@"date"]), @"date",
            [NSNumber numberWithBool:[[selectedRow objectForKey:@"unread"] boolValue]], @"unread",
            detail, @"body",
            nil] forKey:@"selected_message"];
    }
    return ctx;
}

// ---- Opening one exact message ------------------------------------------------

- (void)forgetWantedMessage {
    [wantedMessage release]; wantedMessage = nil;
    [wantedSources release]; wantedSources = nil;
}

- (NSDictionary *)openMessageFailed:(NSString *)reason {
    [self forgetWantedMessage];
    [self showBanner:reason kind:1];
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", reason, @"error", nil];
}

- (NSDictionary *)showRowWithId:(NSString *)rid {
    [[rid retain] autorelease];  // The id can belong to the request forgotten here.
    [self forgetWantedMessage];
    NSUInteger index = [rows indexOfObjectIdenticalTo:[self rowWithId:rid]];
    if (index == NSNotFound) return [self openMessageFailed:@"Message not found."];
    [self selectRowAtIndex:index];
    page = LMDetail;
    [self layoutAll];
    [listView scrollRectToVisible:[listView rectForRow:index]];
    [window makeFirstResponder:[self showsList] ? (NSView *)listView : [bodyScroll documentView]];
    if ([window isMiniaturized]) [window deminiaturize:nil];
    [self showMail:nil];
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES], @"ok", rid, @"id",
        LMailString([selectedRow objectForKey:@"title"]), @"subject", [self sourceTitle], @"folder", nil];
}

// Shows one message from a citation, Activities or the command line. Local
// folders answer now. Online folders are listed after this returns.
- (NSDictionary *)openMessage:(NSString *)identifier folder:(NSString *)folder query:(NSString *)subject {
    [self forgetWantedMessage];
    if (![identifier length] && ![subject length]) return [self openMessageFailed:@"Message not found."];
    if (![linkSheet isHidden] || ![readingPanel isHidden] || [LMPrintSheet activeIn:window])
        return [self openMessageFailed:@"Close the open panel in Mail first."];
    for (NSDictionary *draft in localDrafts) {
        if (![[draft objectForKey:@"id"] isEqual:identifier]) continue;
        [self selectSourceWithId:[LMailString([draft objectForKey:@"delivery"]) length] ? LMOutboxSource : LMDraftsSource];
        if ([query length]) [self clearSearch:nil];
        return [self showRowWithId:identifier];
    }
    if (localStore) {
        if ([identifier hasPrefix:@"online-id:"]) return [self openMessageFailed:@"Open this message in online Mail."];
        NSDictionary *row = [localStore rowMatchingID:identifier folder:folder subject:subject];
        if (!row) {
            // Mail may have arrived since the folders were read.
            [localStore reload];
            row = [localStore rowMatchingID:identifier folder:folder subject:subject];
            [sources release]; sources = [[localStore sources] retain];
            if (![self isDraftView]) [self loadLocalFolder];
            [self layoutAll];
        }
        if (!row) return [self openMessageFailed:@"Message not found."];
        NSString *rid = [row objectForKey:@"id"];
        [self selectSourceWithId:[row objectForKey:@"source"]];
        if ([query length]) [self clearSearch:nil];
        if (![self rowWithId:rid]) { localLimit = 0; [self loadLocalFolder]; [self layoutAll]; }
        return [self showRowWithId:rid];
    }
    if (!client) return [self openMessageFailed:@"Mail has no account to search."];
    if ([identifier hasPrefix:@"mbox:"] || [identifier hasPrefix:@"mbox-id:"]) {
        // Mailbox files on this computer open in their own Local Mail window.
        BOOL opened = [self openLocalMailWithArguments:[NSArray arrayWithObjects:@"-SelectMessage", identifier, nil]];
        if (!opened) return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok",
            @"Local Mail isn’t available in this session.", @"error", nil];
    } else {
        // The search index prefixes an online id with its account library.
        NSString *rid = identifier ?: @"";
        BOOL exact = [rid hasPrefix:@"online-id:"];
        NSArray *parts = [rid componentsSeparatedByString:@":"];
        if (exact) {
            NSString *value = [rid substringFromIndex:[@"online-id:" length]];
            NSRange separator = [value rangeOfString:@"|"];
            if (!separator.length || !separator.location || NSMaxRange(separator) == [value length])
                return [self openMessageFailed:@"Message not found."];
            folder = [value substringToIndex:separator.location];
            rid = [value substringFromIndex:NSMaxRange(separator)];
            subject = nil;
        } else if ([rid hasPrefix:@"hub:"] && [parts count] > 2)
            rid = [[parts subarrayWithRange:NSMakeRange(2, [parts count] - 2)] componentsJoinedByString:@":"];
        wantedMessage = [[NSDictionary alloc] initWithObjectsAndKeys:rid, @"id", folder ?: @"", @"folder", subject ?: @"", @"query",
            [NSNumber numberWithBool:exact], @"exact",
            [NSNumber numberWithBool:![identifier length] || [identifier isEqual:subject]], @"words", nil];
        [self showMail:nil];
        NSDictionary *done = [self findWantedMessage];
        if (done) return done;
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES], @"ok", [NSNumber numberWithBool:YES], @"pending",
        identifier ?: @"", @"id", subject ?: @"", @"subject", folder ?: @"", @"folder", nil];
}

- (NSString *)idOfWantedRow {
    NSString *rid = [wantedMessage objectForKey:@"id"], *subject = [wantedMessage objectForKey:@"query"];
    if ([self rowWithId:rid]) return rid;
    if (![[wantedMessage objectForKey:@"words"] boolValue]) return nil;
    NSDictionary *part = nil;
    for (NSDictionary *row in rows) {
        NSString *title = LMailString([row objectForKey:@"title"]);
        if ([title caseInsensitiveCompare:subject] == NSOrderedSame) return [row objectForKey:@"id"];
        if (!part && [title rangeOfString:subject options:NSCaseInsensitiveSearch].location != NSNotFound) part = row;
    }
    return [part objectForKey:@"id"];
}

// Continues after each account answer: the newest page of a folder first, then
// that folder searched for the subject, then the next folder. Returns nil while
// an answer is still due.
- (NSDictionary *)findWantedMessage {
    if (!wantedMessage || phase == LMPhaseLoading) return nil;
    if (phase != LMPhaseReady) return [self openMessageFailed:@"Mail can’t reach your accounts."];
    if (!wantedSources) {
        // The named folder, or the open one, then inboxes, then the rest.
        NSMutableArray *order = [NSMutableArray array];
        NSString *first = [wantedMessage objectForKey:@"folder"];
        BOOL exact = [[wantedMessage objectForKey:@"exact"] boolValue];
        if (!exact && ![self sourceWithId:first]) first = [self selectedSourceId];
        if ([self sourceWithId:first]) [order addObject:first];
        if (!exact) for (int inbox = 1; inbox >= 0; inbox--)
            for (NSDictionary *s in sources)
                if ([[s objectForKey:@"kind"] isEqual:@"inbox"] == inbox && ![order containsObject:[s objectForKey:@"source"]])
                    [order addObject:[s objectForKey:@"source"]];
        wantedSources = [order retain];
        wantedStep = 0;
    }
    NSString *subject = [wantedMessage objectForKey:@"query"];
    while ([wantedSources count]) {
        NSString *sid = [wantedSources objectAtIndex:0];
        if (![sid isEqual:[self selectedSourceId]]) {
            [self selectSourceWithId:sid];
            wantedStep = 1;
            [self requestListLimit:200];
            return nil;
        }
        if (loadingList) return nil;
        NSString *rid = [self idOfWantedRow];
        if (rid) return [self showRowWithId:rid];
        if ([[wantedMessage objectForKey:@"exact"] boolValue]) {
            // An older message can be outside the current page or search.
            // Ask only its own folder for the exact ID. handleBody: checks
            // both identifiers again before replacing the waiting reader.
            [self clearLayout];
            [selectedId release]; selectedId = [[wantedMessage objectForKey:@"id"] copy];
            [selectedRow release]; selectedRow = [[NSMutableDictionary alloc] initWithObjectsAndKeys:
                selectedId, @"id", sid, @"source", @"Opening message…", @"title", nil];
            [self forgetWantedMessage];
            [bodyError release]; bodyError = nil;
            bodyLoading = YES;
            page = LMDetail;
            [self requestBodyFor:selectedId];
            [self renderBody];
            [self layoutAll];
            return nil;
        }
        wantedStep++;
        if (wantedStep == 1) {
            // The page on screen may be short, old or a search result.
            if ([query length]) [self clearSearch:nil];
            [self requestListLimit:200];
            return nil;
        }
        if (wantedStep == 2 && hasMore && [subject length]) {
            [searchField setStringValue:subject];
            [self searchFired:nil];
            if (loadingList) return nil;
        }
        [wantedSources removeObjectAtIndex:0];
        wantedStep = 0;
    }
    if ([query length]) [self clearSearch:nil];
    if (![[wantedMessage objectForKey:@"words"] boolValue] && [subject length]) {
        // The id is gone everywhere. Look once more for its subject.
        NSMutableDictionary *again = [NSMutableDictionary dictionaryWithDictionary:wantedMessage];
        [again setObject:[NSNumber numberWithBool:YES] forKey:@"words"];
        [self forgetWantedMessage];
        wantedMessage = [again copy];
        return [self findWantedMessage];
    }
    return [self openMessageFailed:@"Message not found."];
}

- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    if ([op isEqualToString:@"open_message"]) {
        return [self openMessage:LMailString([args objectForKey:@"message_id"]) folder:LMailString([args objectForKey:@"folder"])
                           query:LMailString([args objectForKey:@"query"])];
    }
    if ([op isEqualToString:@"open_reply_draft"]) {
        if (!selectedRow || bodyLoading || bodyError || [self isDraftView]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"No open message is selected in Mail to reply to.", @"error", nil];
        }
        NSString *address = [self replyAddress];
        if (![address length]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Selected message has no reply address.", @"error", nil];
        }
        NSString *account = LMailString([source objectForKey:@"account"]);
        NSString *from = [self inboxSourceForAccount:account] ?: [self defaultSenderSourceId];
        NSString *quoted = LMailQuote(LMailString([selectedRow objectForKey:@"detail"]),
                                      LMailString([selectedRow objectForKey:@"subtitle"]),
                                      LMailString([selectedRow objectForKey:@"date"]));
        NSString *prefix = LMailString([args objectForKey:@"body"]);
        NSString *combined = [prefix length] ? [NSString stringWithFormat:@"%@\n\n%@", prefix, quoted] : quoted;
        NSMutableDictionary *draft = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            from ?: @"", @"source",
            address, @"to",
            LMailReplySubject(LMailString([selectedRow objectForKey:@"title"])), @"subject",
            combined, @"body",
            nil];
        [self openComposerWithDraft:draft focusBody:YES how:@"mcp-reply"];
        return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES], @"ok", address, @"to", nil];
    }
    if ([op isEqualToString:@"send_message"]) {
        if (![[args objectForKey:@"full_access_authorized"] boolValue]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Direct sending requires Full Access mode.", @"error", nil];
        }
        NSString *to = LMailString([args objectForKey:@"to"]);
        NSString *subject = LMailString([args objectForKey:@"subject"]);
        NSString *body = LMailString([args objectForKey:@"body"]);
        NSString *from = [self defaultSenderSourceId];
        if (![to length] || ![from length]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Missing recipient or configured sending account.", @"error", nil];
        }
        NSDictionary *draft = [NSDictionary dictionaryWithObjectsAndKeys:
            from, @"source", to, @"to", subject, @"subject", body, @"body", nil];
        LMComposer *composer = [[[LMComposer alloc] initWithController:self draft:draft focusBody:YES] autorelease];
        [composers addObject:composer];
        [composer show];
        [composer send:nil];
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:[composer isSending]], @"ok",
            ([composer statusText] ?: @""), @"status",
            nil];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Unknown Mail MCP operation.", @"error", nil];
}

- (void)replyToMessage:(id)sender {
    if (sender != [replySplit primaryButton]) [replySplit acknowledgePress];
    if (!selectedRow || bodyLoading || bodyError || [self isDraftView]) return;
    NSString *address = [self replyAddress];
    if (!address) { [self showBanner:@"This message has no address to reply to." kind:1]; return; }
    NSString *account = LMailString([source objectForKey:@"account"]);
    NSString *from = [self inboxSourceForAccount:account] ?: [self defaultSenderSourceId];
    NSString *body = LMailQuote(LMailString([selectedRow objectForKey:@"detail"]), LMailString([selectedRow objectForKey:@"subtitle"]),
                                LMailString([selectedRow objectForKey:@"date"]));
    [self openComposerWithDraft:[NSDictionary dictionaryWithObjectsAndKeys:from ?: @"", @"source", address, @"to",
        LMailReplySubject(LMailString([selectedRow objectForKey:@"title"])), @"subject", body, @"body",
        LMailString([selectedRow objectForKey:@"messageId"]), @"inReplyTo", nil] focusBody:YES how:@"reply"];
}

- (void)replyAllToMessage:(id)sender {
    if (sender != [replySplit primaryButton]) [replySplit acknowledgePress];
    if (!selectedRow || bodyLoading || bodyError || [self isDraftView]) return;
    NSString *address = [self replyAddress];
    if (!address) { [self showBanner:@"This message has no address to reply to." kind:1]; return; }
    NSString *account = LMailString([source objectForKey:@"account"]);
    NSString *from = [self inboxSourceForAccount:account] ?: [self defaultSenderSourceId];
    // Everybody else who got it, but none of this person's own addresses.
    NSMutableArray *ccList = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSString *a in LMailRecipients(address, NULL)) [seen addObject:[a lowercaseString]];
    if ([account length]) [seen addObject:[account lowercaseString]];
    for (NSDictionary *own in [self senderSources]) [seen addObject:[LMailString([own objectForKey:@"account"]) lowercaseString]];
    NSArray *direct = [selectedRow objectForKey:@"toAddresses"];
    if (![direct isKindOfClass:[NSArray class]]) direct = LMailRecipients(LMailString([selectedRow objectForKey:@"to"]), NULL);
    for (id a in [direct arrayByAddingObjectsFromArray:LMailRecipients(LMailString([selectedRow objectForKey:@"cc"]), NULL)]) {
        if (![a isKindOfClass:[NSString class]] || [seen containsObject:[a lowercaseString]]) continue;
        [seen addObject:[a lowercaseString]];
        [ccList addObject:a];
    }
    NSString *body = LMailQuote(LMailString([selectedRow objectForKey:@"detail"]), LMailString([selectedRow objectForKey:@"subtitle"]),
                                LMailString([selectedRow objectForKey:@"date"]));
    NSMutableDictionary *draft = [NSMutableDictionary dictionaryWithObjectsAndKeys:from ?: @"", @"source", address, @"to",
        LMailReplySubject(LMailString([selectedRow objectForKey:@"title"])), @"subject", body, @"body",
        LMailString([selectedRow objectForKey:@"messageId"]), @"inReplyTo", nil];
    if ([ccList count]) [draft setObject:[ccList componentsJoinedByString:@", "] forKey:@"cc"];
    [self openComposerWithDraft:draft focusBody:YES how:@"reply-all"];
}

- (void)forwardMessage:(id)sender {
    if (sender != [replySplit primaryButton]) [replySplit acknowledgePress];
    if (!selectedRow || bodyLoading || bodyError || [self isDraftView]) return;
    NSString *account = LMailString([source objectForKey:@"account"]);
    NSString *from = [self inboxSourceForAccount:account] ?: [self defaultSenderSourceId];
    NSString *body = LMailForwardBody(LMailString([selectedRow objectForKey:@"detail"]), LMailString([selectedRow objectForKey:@"subtitle"]),
        LMailString([selectedRow objectForKey:@"title"]), LMailString([selectedRow objectForKey:@"date"]));
    NSArray *atts = [selectedRow objectForKey:@"attachments"];
    NSMutableArray *files = [NSMutableArray array], *parts = [NSMutableArray array];
    long long room = 5 << 20;
    for (NSDictionary *att in [atts isKindOfClass:[NSArray class]] ? atts : nil) {
        if ([files count] == 20) break;
        long long size = MAX(0, LMailNumber([att objectForKey:@"size"]));
        BOOL fits = size <= room;
        if (fits) room -= size;
        [files addObject:[NSDictionary dictionaryWithObjectsAndKeys:LMailSafeFilename([att objectForKey:@"name"]), @"name",
            [NSNumber numberWithLongLong:size], @"size", [NSNumber numberWithBool:YES], fits ? @"fetching" : @"large", nil]];
        [parts addObject:LMailString([att objectForKey:@"id"])];
    }
    LMComposer *composer = [self openComposerWithDraft:[NSDictionary dictionaryWithObjectsAndKeys:from ?: @"", @"source",
        LMailForwardSubject(LMailString([selectedRow objectForKey:@"title"])), @"subject", body, @"body", files, @"files", nil] focusBody:NO how:@"forward"];
    if ([atts isKindOfClass:[NSArray class]] && [atts count] > [files count])
        [composer setStatus:@"Only the first 20 files were added." error:YES];
    for (NSUInteger i = 0; i < [files count]; i++) {
        NSDictionary *entry = [files objectAtIndex:i];
        if (![entry objectForKey:@"fetching"]) continue;
        NSString *part = [parts objectAtIndex:i];
        if (localStore) {
            [composer fetchedFile:entry data:[localStore attachmentDataForSource:[self selectedSourceId] id:selectedId part:part name:NULL]];
            continue;
        }
        NSString *tag = [self writeTag:[NSDictionary dictionaryWithObjectsAndKeys:@"forward", @"kind", composer, @"composer", entry, @"entry", nil]];
        [client request:[NSDictionary dictionaryWithObjectsAndKeys:@"attachment", @"op", [self selectedSourceId], @"source",
            selectedId, @"id", part, @"part", nil] tag:tag];
    }
}

// The compose window may have closed while SMTP is still in flight.
- (BOOL)selectedDraftIsSending {
    for (NSDictionary *ctx in [pendingWrites objectEnumerator]) {
        LMComposer *composer = [ctx objectForKey:@"composer"];
        if ([composer isSending] && [[composer identifier] isEqual:selectedId]) return YES;
    }
    return NO;
}

- (void)editDraft:(id)sender {
    if (sender != editDraftBtn) [editDraftBtn acknowledgePress];
    if (![self isDraftView] || !selectedId || [self selectedDraftIsSending]) return;
    for (LMComposer *c in composers) if ([[c identifier] isEqual:selectedId]) { [c reveal:nil]; return; }
    for (NSDictionary *d in localDrafts)
        if ([LMailString([d objectForKey:@"id"]) isEqual:selectedId]) { [self openComposerWithDraft:d focusBody:YES how:@"draft"]; return; }
}

- (BOOL)discardLocal:(NSDictionary *)draft {
    // The last words typed go with it. A full disk keeps those in memory only.
    [drafts saveDraft:draft];
    if (![drafts discardDraftWithIdentifier:[draft objectForKey:@"id"]]) {
        [self showBanner:@"Couldn’t discard the draft. It is still in Unsent Drafts." kind:1];
        return NO;
    }
    LMTrace(@"Mail draft: discarded");
    [discarded addObject:draft];
    [self draftsChanged];
    [self setBannerText:@"Draft discarded." kind:0 actionTitle:@"Undo" action:@selector(undoDiscard:)];
    if ([self isDraftView] && ![rows count]) [window makeFirstResponder:showSidebar ? (NSView *)sidebarView : (NSView *)mailboxesBtn];
    return YES;
}

- (void)undoDiscard:(id)sender {
    NSDictionary *draft = [discarded lastObject];
    NSString *identifier = draft ? [draft objectForKey:@"id"] : [[drafts discardedIdentifiers] firstObject];
    if (!identifier) { olderDiscards = NO; return; }
    BOOL restored = [drafts restoreDraftWithIdentifier:identifier];
    if (draft && [self storeDraft:draft]) restored = YES;
    if (!restored) { [self showBanner:@"Couldn’t restore the draft. Try Undo again." kind:1]; return; }
    if (draft) [discarded removeLastObject];
    olderDiscards = [[drafts discardedIdentifiers] count] > 0;
    [self draftsChanged];
    [self showBanner:@"Draft restored." kind:0];
}

- (void)discardDraft:(id)sender {
    if (![self isDraftView] || !selectedId || [self selectedDraftIsSending]) return;
    for (LMComposer *c in composers) if ([[c identifier] isEqual:selectedId]) {
        [c reveal:nil]; [c discard:nil]; return;
    }
    for (NSDictionary *d in [[localDrafts retain] autorelease])
        if ([[d objectForKey:@"id"] isEqual:selectedId]) { [self discardLocal:d]; return; }
}

- (void)showMail:(id)sender {
    [documentView setNeedsDisplay:YES];
    [[LMLifetime shared] openWindow:window];
    [window makeKeyAndOrderFront:nil];
}

- (void)checkSent:(NSString *)sid {
    [self showMail:nil];
    NSString *account = [[self sourceWithId:sid] objectForKey:@"account"];
    for (NSDictionary *s in sources) {
        if ([[s objectForKey:@"account"] isEqual:account] && [[s objectForKey:@"kind"] isEqual:@"sent"]) {
            [self selectSourceWithId:[s objectForKey:@"source"]];
            [self refreshMail:nil];
            return;
        }
    }
    [self showBanner:@"Sent is unavailable. Check the original account with your provider." kind:1];
}

- (void)printSelectedMessage:(id)sender {
    (void)sender;
    if (phase != LMPhaseReady || !selectedRow || bodyLoading || ![linkSheet isHidden] || [LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return;
    if (![readingPanel isHidden]) [self readingSettings:nil];

    NSString *subj = LMailCollapse(LMailString([selectedRow objectForKey:@"title"]));
    if (![subj length]) subj = @"(No subject)";
    BOOL sentLike = [[self sourceKind] isEqualToString:@"sent"] || [self isDraftView];
    NSString *senderText = LMailString([selectedRow objectForKey:@"subtitle"]);
    NSString *addrText = LMailString([selectedRow objectForKey:@"address"]);
    NSString *who = ([senderText length] && [addrText length] && ![senderText isEqualToString:addrText])
        ? [NSString stringWithFormat:@"%@ <%@>", senderText, addrText]
        : ([senderText length] ? senderText : addrText);

    NSMutableArray *meta = [NSMutableArray array];
    if ([who length]) {
        [meta addObject:[NSArray arrayWithObjects:(sentLike ? @"To" : @"From"), who, nil]];
    }
    NSString *toVal = LMailString([selectedRow objectForKey:@"to"]);
    if (!sentLike && [toVal length]) [meta addObject:[NSArray arrayWithObjects:@"To", toVal, nil]];
    NSString *ccVal = LMailString([selectedRow objectForKey:@"cc"]);
    if ([ccVal length]) [meta addObject:[NSArray arrayWithObjects:@"Cc", ccVal, nil]];
    NSString *dateVal = LMailString([selectedRow objectForKey:@"date"]);
    if ([dateVal length]) [meta addObject:[NSArray arrayWithObjects:@"Date", dateVal, nil]];
    NSArray *atts = [selectedRow objectForKey:@"attachments"];
    if ([atts isKindOfClass:[NSArray class]] && [atts count]) {
        NSMutableArray *names = [NSMutableArray array];
        for (NSDictionary *att in atts) {
            NSString *n = LMailString([att objectForKey:@"name"]);
            if ([n length]) [names addObject:n];
        }
        if ([names count]) [meta addObject:[NSArray arrayWithObjects:@"Attachments", [names componentsJoinedByString:@", "], nil]];
    }

    NSString *plainBody = LMailString([selectedRow objectForKey:@"detail"]);
    if (![plainBody length] && [bodyScroll documentView] == documentView) {
        plainBody = [documentView string] ?: @"";
    }
    NSAttributedString *attrMsg = LMMailBuildPrintableAttributedMessage(subj, meta, plainBody);
    LMTextPrintSource *textSrc = [LMTextPrintSource sourceWithTitle:subj
                                                     attributedText:attrMsg
                                                           subtitle:[self sourceTitle]];

    id<LMPrintSource> finalSource = textSrc;
    NSData *htmlPDF = ([bodyScroll documentView] == documentView) ? [documentView loadedPDFData] : nil;
    if ([htmlPDF length] > 0) {
        LMMailHTMLPrintSource *htmlSrc = [[[LMMailHTMLPrintSource alloc] init] autorelease];
        htmlSrc->jobTitle = [subj copy];
        htmlSrc->metaPairs = [meta copy];
        htmlSrc->htmlPDFData = [htmlPDF copy];
        htmlSrc->plainFallback = [textSrc retain];
        finalSource = htmlSrc;
    }

    LMPrintSheet *ps = [LMPrintSheet presentIn:window header:LMHeaderHeight() source:finalSource delegate:nil];
    if (ps) [ps setTextScale:MailScale() touch:NO rightToLeft:MailRTL(surface)];
}

- (BOOL)prepareQuit {
    // A sheet can refuse to quit, and the system may not ask twice.
    for (LMComposer *c in composers) [c saveDraftNow];
    if ([LMPrintSheet activeIn:window] || [LMReview activeIn:window] || ![linkSheet isHidden]) {
        [self showMail:nil];
        return NO;
    }
    // A message that waits for the server is saved, and stays in Outbox.
    NSUInteger jobs = [[[LMLifetime shared] activities] count];
    for (LMComposer *c in composers) if ([c isAway]) jobs--;
    if (jobs) {
        [self showMail:nil];
        [self showBanner:sendingToNotes ? @"Wait for Notes to finish before quitting." :
            @"Wait for attachments to finish saving before quitting." kind:0];
        return NO;
    }
    for (LMComposer *c in composers) {
        if (![c windowShouldClose:[c window]]) { [c reveal:nil]; return NO; }
    }
    return YES;
}

- (void)composerClosed:(LMComposer *)composer {
    [[composer retain] autorelease];
    [composers removeObject:composer];
    [self draftsChanged];
}

- (void)probeAccount:(NSString *)account source:(NSString *)sid token:(NSString *)token {
    [client request:[NSDictionary dictionaryWithObjectsAndKeys:@"smtpReady",@"op",account,@"account",sid,@"source",nil]
                tag:[@"smtp:" stringByAppendingString:token]];
}

- (void)sendFromComposer:(LMComposer *)composer source:(NSString *)sid message:(NSDictionary *)message {
    if (!client || ![sid length]) { [composer sendFailed:@"No account is available to send this message." unknown:NO]; return; }
    NSString *tag = [self writeTag:[NSDictionary dictionaryWithObjectsAndKeys:@"send", @"kind", composer, @"composer", nil]];
    NSMutableDictionary *request = [NSMutableDictionary dictionaryWithObjectsAndKeys:@"write", @"op", sid, @"source", @"send", @"action",
        [NSNumber numberWithBool:YES], @"composerSend", [composer fromText], @"account",
        [NSArray arrayWithObjects:[message objectForKey:@"to"], [message objectForKey:@"subject"], [message objectForKey:@"body"], nil], @"values", nil];
    for (NSString *key in [NSArray arrayWithObjects:@"cc", @"bcc", nil])
        if ([[message objectForKey:key] length]) [request setObject:[message objectForKey:key] forKey:key];
    if ([[composer answers] length]) [request setObject:[composer answers] forKey:@"inReplyTo"];
    if ([[composer files] count]) [request setObject:[composer files] forKey:@"files"];
    [client request:request tag:tag];
    if ([self isDraftView]) { [self reloadDraftRows]; [self layoutAll]; }
    LMTrace(@"Mail send: requested");
}

// ---- Search -----------------------------------------------------------------

- (CGFloat)listHeaderHeight {
    CGFloat base = kListHeaderH;
    if (phase != LMPhaseReady || (![searchTokens count] && !searchReturnSourceId)) return base;
    CGFloat lw = NSWidth(listRect);
    if (lw <= 0) return base;
    CGFloat tokH = [searchTokenBar heightForWidth:lw];
    return tokH > 0 ? (base + tokH + 6.0) : base;
}

- (NSDictionary *)allMailSourceForAccount:(NSString *)account {
    for (NSDictionary *s in sources) {
        if (![LMailString([s objectForKey:@"account"]) isEqual:account]) continue;
        NSString *name = [LMailString([s objectForKey:@"name"]) lowercaseString];
        if ([name isEqual:@"all mail"] || [name hasSuffix:@"/all mail"]) return s;
    }
    return nil;
}

- (BOOL)canSwitchSearchScope {
    if (localStore || [self isDraftView] || phase != LMPhaseReady) return NO;
    NSString *originId = searchReturnSourceId ?: [self selectedSourceId];
    NSDictionary *originSrc = [self sourceWithId:originId];
    if (!originSrc) return NO;
    NSDictionary *allSrc = [self allMailSourceForAccount:LMailString([originSrc objectForKey:@"account"])];
    return allSrc != nil && ![[allSrc objectForKey:@"source"] isEqual:[originSrc objectForKey:@"source"]];
}

- (void)recordKnownSenders:(NSArray *)list {
    NSString *account = LMailString([source objectForKey:@"account"]);
    if (![account length]) account = localStore ? @"local" : @"";
    if (![account length]) return;
    NSMutableArray *known = [knownSendersByAccount objectForKey:account];
    if (!known) {
        known = [NSMutableArray array];
        [knownSendersByAccount setObject:known forKey:account];
    }
    for (NSDictionary *r in list) {
        if ([known count] >= 200) break;
        NSString *addr = [[LMailString([r objectForKey:@"address"]) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
        NSString *name = LMailDisplayName(LMailString([r objectForKey:@"subtitle"]));
        if (![addr length] && ![name length]) continue;
        NSString *key = [addr length] ? addr : [name lowercaseString];
        BOOL exists = NO;
        for (NSDictionary *entry in known) {
            if ([[entry objectForKey:@"key"] isEqual:key]) { exists = YES; break; }
        }
        if (exists) continue;
        [known addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            key, @"key", [name length] ? name : addr, @"name", addr ?: @"", @"address", nil]];
    }
}

- (NSArray *)searchSuggestionsForText:(NSString *)raw {
    NSString *q = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![q length]) return [NSArray array];
    NSMutableArray *out = [NSMutableArray array];
    NSRange colon = [q rangeOfString:@":"];
    if (colon.location != NSNotFound && colon.location > 0) {
        NSString *op = [[q substringToIndex:colon.location] lowercaseString];
        NSString *val = [[q substringFromIndex:colon.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (([op isEqual:@"from"] || [op isEqual:@"to"] || [op isEqual:@"subject"]) && [val length]) {
            NSDictionary *tok = [NSDictionary dictionaryWithObjectsAndKeys:op, @"kind", val, @"value", nil];
            [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [op capitalizedString], @"badge", val, @"label", @"Add filter", @"sub",
                [NSNumber numberWithBool:NO], @"isDate", @"token", @"action", tok, @"token", nil]];
            return out;
        }
    }
    NSDictionary *dateTok = LMailParseDatePhrase(q, [NSDate date]);
    if (dateTok) {
        NSString *label = LMailString([dateTok objectForKey:@"value"]);
        BOOL single = LMailBool([dateTok objectForKey:@"singleDay"]);
        if (single) {
            NSMutableDictionary *onTok = [NSMutableDictionary dictionaryWithDictionary:dateTok];
            [onTok setObject:@"on" forKey:@"mode"];
            NSMutableDictionary *afterTok = [NSMutableDictionary dictionaryWithDictionary:dateTok];
            [afterTok setObject:@"after" forKey:@"mode"];
            NSMutableDictionary *beforeTok = [NSMutableDictionary dictionaryWithDictionary:dateTok];
            [beforeTok setObject:@"before" forKey:@"mode"];
            [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                @"On", @"badge", label, @"label", @"Sent on this day", @"sub",
                [NSNumber numberWithBool:YES], @"isDate", @"date", @"action", onTok, @"token", nil]];
            [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                @"After", @"badge", label, @"label", [NSString stringWithFormat:@"On or after %@", label], @"sub",
                [NSNumber numberWithBool:YES], @"isDate", @"date", @"action", afterTok, @"token", nil]];
            [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                @"Before", @"badge", label, @"label", [NSString stringWithFormat:@"Before %@", label], @"sub",
                [NSNumber numberWithBool:YES], @"isDate", @"date", @"action", beforeTok, @"token", nil]];
        } else {
            [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                @"Date", @"badge", label, @"label", LMailString([dateTok objectForKey:@"detail"]), @"sub",
                [NSNumber numberWithBool:YES], @"isDate", @"date", @"action", dateTok, @"token", nil]];
        }
        [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"Text", @"badge", [NSString stringWithFormat:@"mentions “%@”", q], @"label", @"Text search", @"sub",
            [NSNumber numberWithBool:NO], @"isDate", @"text", @"action", nil]];
        return out;
    }
    NSString *low = [q lowercaseString];
    NSString *account = LMailString([source objectForKey:@"account"]);
    if (![account length] && localStore) account = @"local";
    NSUInteger added = 0;
    for (NSDictionary *entry in [knownSendersByAccount objectForKey:account]) {
        NSString *name = [entry objectForKey:@"name"], *addr = [entry objectForKey:@"address"];
        if ([[name lowercaseString] rangeOfString:low].location != NSNotFound ||
            [[addr lowercaseString] rangeOfString:low].location != NSNotFound) {
            NSDictionary *tok = [NSDictionary dictionaryWithObjectsAndKeys:@"from", @"kind", name, @"value", nil];
            [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                @"From", @"badge", name, @"label", addr, @"sub",
                [NSNumber numberWithBool:NO], @"isDate", @"token", @"action", tok, @"token", nil]];
            if (++added >= 2) break;
        }
    }
    [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        @"From", @"badge", [NSString stringWithFormat:@"contains “%@”", q], @"label", @"Sender", @"sub",
        [NSNumber numberWithBool:NO], @"isDate", @"token", @"action",
        [NSDictionary dictionaryWithObjectsAndKeys:@"from", @"kind", q, @"value", nil], @"token", nil]];
    [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        @"Subject", @"badge", [NSString stringWithFormat:@"contains “%@”", q], @"label", @"Subject line", @"sub",
        [NSNumber numberWithBool:NO], @"isDate", @"token", @"action",
        [NSDictionary dictionaryWithObjectsAndKeys:@"subject", @"kind", q, @"value", nil], @"token", nil]];
    return out;
}

- (BOOL)hasSearchTokenKind:(NSString *)kind value:(NSString *)value {
    for (NSDictionary *t in searchTokens) {
        if (![[LMailString([t objectForKey:@"kind"]) lowercaseString] isEqual:kind]) continue;
        if (!value || [[LMailString([t objectForKey:@"value"]) lowercaseString] isEqual:[value lowercaseString]])
            return YES;
    }
    return NO;
}

- (void)addSearchToken:(NSDictionary *)tok {
    if (!tok) return;
    NSString *kind = [LMailString([tok objectForKey:@"kind"]) lowercaseString];
    if ([kind isEqual:@"date"]) {
        for (NSInteger i = (NSInteger)[searchTokens count] - 1; i >= 0; i--) {
            if ([[LMailString([[searchTokens objectAtIndex:(NSUInteger)i] objectForKey:@"kind"]) lowercaseString] isEqual:@"date"])
                [searchTokens removeObjectAtIndex:(NSUInteger)i];
        }
        [searchTokens addObject:tok];
        return;
    }
    NSString *val = LMailString([tok objectForKey:@"value"]);
    if (![self hasSearchTokenKind:kind value:val]) [searchTokens addObject:tok];
}

- (NSString *)liveSearchText {
    NSText *ed = [searchField currentEditor];
    return ed ? ([ed string] ?: @"") : ([searchField stringValue] ?: @"");
}

- (void)refreshSearchPopover {
    NSString *originId = searchReturnSourceId ?: [self selectedSourceId];
    NSDictionary *originSrc = [self sourceWithId:originId];
    NSString *originName = LMailString([originSrc objectForKey:@"name"]);
    NSArray *sugs = [self searchSuggestionsForText:[self liveSearchText]];
    [searchPopover configureScopeAvailable:[self canSwitchSearchScope]
                                originName:[originName length] ? originName : @"Inbox"
                                   allMail:(searchReturnSourceId != nil)
                           allowAttachment:![self isDraftView]
                                    unread:[self hasSearchTokenKind:@"is" value:@"unread"]
                                   starred:[self hasSearchTokenKind:@"is" value:@"starred"]
                                attachment:[self hasSearchTokenKind:@"has" value:@"attachment"]
                                dateActive:[self hasSearchTokenKind:@"date" value:nil]
                               suggestions:sugs];
}

- (void)showSearchPopover {
    if (phase != LMPhaseReady || !showList || ![readingPanel isHidden] || ![linkSheet isHidden] || LMWindowHasActiveSheet(window))
        return;
    [self refreshSearchPopover];
    [searchPopover setHidden:NO];
    [self layoutAll];
}

- (void)hideSearchPopover {
    if ([searchPopover isHidden]) return;
    [searchPopover setHighlightedIndex:-1];
    [searchPopover closeDateDrawer];
    [searchPopover setHidden:YES];
    [self layoutAll];
}

- (void)handleWindowMouseDown:(NSEvent *)event {
    if ([event type] == NSLeftMouseDown && [searchPopover isHidden] && phase == LMPhaseReady &&
        ![searchField isHidden] && [readingPanel isHidden] && [linkSheet isHidden] && !LMWindowHasActiveSheet(window)) {
        NSPoint sp = [surface convertPoint:[event locationInWindow] fromView:nil];
        if (NSPointInRect(sp, [searchField frame])) [self showSearchPopover];
        return;
    }
    if ([searchPopover isHidden]) return;
    NSPoint sp = [surface convertPoint:[event locationInWindow] fromView:nil];
    if (NSPointInRect(sp, [searchPopover frame]) || NSPointInRect(sp, [searchField frame]) ||
        (![searchTokenBar isHidden] && NSPointInRect(sp, [searchTokenBar frame])))
        return;
    [self hideSearchPopover];
}

- (void)searchSetScopeAll:(NSNumber *)useAll {
    BOOL wantAll = [useAll boolValue];
    if (wantAll) {
        if (searchReturnSourceId) return;
        NSDictionary *allSrc = [self allMailSourceForAccount:LMailString([source objectForKey:@"account"])];
        if (!allSrc || [[allSrc objectForKey:@"source"] isEqual:[self selectedSourceId]]) return;
        searchReturnSourceId = [[self selectedSourceId] copy];
        if (!searchOrigin) { [searchOrigin release]; searchOrigin = [[self listLocation] retain]; }
        [source release];
        source = [allSrc retain];
        LMTrace(@"Mail search scope: all");
    } else {
        if (!searchReturnSourceId) return;
        NSDictionary *orig = [self sourceWithId:searchReturnSourceId];
        [searchReturnSourceId release];
        searchReturnSourceId = nil;
        if (orig) { [source release]; source = [orig retain]; }
        LMTrace(@"Mail search scope: folder");
    }
    [self refreshSearchPopover];
    [self runSearchForce:YES];
}

- (void)searchClearScope { [self searchSetScopeAll:[NSNumber numberWithBool:NO]]; }

- (void)searchInsertPrefix:(NSString *)prefix {
    [searchField setStringValue:prefix ?: @""];
    [window makeFirstResponder:searchField];
    NSText *editor = [searchField currentEditor];
    [editor setString:prefix ?: @""];
    [editor setSelectedRange:NSMakeRange([prefix length], 0)];
    [self refreshSearchPopover];
    [self showSearchPopover];
}

- (void)searchToggleFlag:(NSArray *)pair {
    if ([pair count] < 2) return;
    NSString *kind = [pair objectAtIndex:0], *val = [pair objectAtIndex:1];
    BOOL removed = NO;
    for (NSInteger i = (NSInteger)[searchTokens count] - 1; i >= 0; i--) {
        NSDictionary *t = [searchTokens objectAtIndex:(NSUInteger)i];
        if ([[t objectForKey:@"kind"] isEqual:kind] && [[t objectForKey:@"value"] isEqual:val]) {
            [searchTokens removeObjectAtIndex:(NSUInteger)i];
            removed = YES;
        }
    }
    if (!removed) [searchTokens addObject:[NSDictionary dictionaryWithObjectsAndKeys:kind, @"kind", val, @"value", nil]];
    LMTrace(@"Mail search filter: %@ %@:%@", removed ? @"removed" : @"added", kind, val);
    [self refreshSearchPopover];
    [self runSearchForce:YES];
}

- (void)searchApplyDateToken:(NSDictionary *)tok {
    if (!tok) return;
    [self addSearchToken:tok];
    LMTrace(@"Mail search filter: added date:%@", [tok objectForKey:@"mode"]);
    [window makeFirstResponder:searchField];
    [self refreshSearchPopover];
    [self runSearchForce:YES];
}

- (void)searchApplySuggestion:(NSDictionary *)sug {
    NSString *action = LMailString([sug objectForKey:@"action"]);
    if ([action isEqual:@"text"]) {
        [self hideSearchPopover];
        [self runSearchForce:NO];
        return;
    }
    NSDictionary *tok = [sug objectForKey:@"token"];
    if (!tok) return;
    [self addSearchToken:tok];
    [[searchField currentEditor] setString:@""];
    [searchField setStringValue:@""];
    [searchPopover setHighlightedIndex:-1];
    LMTrace(@"Mail search filter: added %@", [tok objectForKey:@"kind"]);
    [window makeFirstResponder:searchField];
    [self refreshSearchPopover];
    [self runSearchForce:YES];
}

- (void)searchRemoveTokenAtIndex:(NSNumber *)index {
    NSUInteger i = [index unsignedIntegerValue];
    if (i >= [searchTokens count]) return;
    [searchTokens removeObjectAtIndex:i];
    LMTrace(@"Mail search filter: removed index %lu", (unsigned long)i);
    [self refreshSearchPopover];
    [self runSearchForce:YES];
}

- (void)searchCycleTokenAtIndex:(NSNumber *)index {
    NSUInteger i = [index unsignedIntegerValue];
    if (i >= [searchTokens count]) return;
    NSDictionary *next = LMSearchCycleToken([searchTokens objectAtIndex:i]);
    [searchTokens replaceObjectAtIndex:i withObject:next];
    LMTrace(@"Mail search filter: cycled to %@/%@", [next objectForKey:@"kind"], [next objectForKey:@"mode"] ?: @"");
    [self refreshSearchPopover];
    [self runSearchForce:YES];
}

- (void)searchChanged:(NSNotification *)n {
    LMSyncTextFieldEditor(searchField);
    [notificationTarget release]; notificationTarget = nil;
    [self forgetWantedMessage];
    NSString *raw = [self liveSearchText];
    NSString *rem = nil;
    NSDictionary *autoTok = LMailAutoTokenFromInput(raw, &rem);
    if (autoTok) {
        [self addSearchToken:autoTok];
        NSString *tail = rem ?: @"";
        [searchField setStringValue:tail];
        NSText *editor = [searchField currentEditor];
        [editor setString:tail];
        [editor setSelectedRange:NSMakeRange([tail length], 0)];
        LMTrace(@"Mail search filter: added %@", [autoTok objectForKey:@"kind"]);
        [self refreshSearchPopover];
        [self runSearchForce:YES];
        return;
    }
    [searchPopover setHighlightedIndex:-1];
    [self refreshSearchPopover];
    if ([searchPopover isHidden]) [self showSearchPopover];
    else [self layoutAll];
    [searchTimer invalidate];
    searchTimer = [NSTimer scheduledTimerWithTimeInterval:0.35 target:self selector:@selector(searchFired:) userInfo:nil repeats:NO];
}

- (void)runSearchForce:(BOOL)force {
    [searchTimer invalidate];
    searchTimer = nil;
    if (phase != LMPhaseReady) return;
    NSString *freeText = [[self liveSearchText] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *text = LMailSerializeSearchQuery(searchTokens, freeText);
    if (!force && [text isEqual:query]) return;
    if (![query length] && [text length] && !searchOrigin) {
        searchOrigin = [[self listLocation] retain];
    }
    [pendingLocation release]; pendingLocation = nil;
    if (![text length] && !searchReturnSourceId) {
        pendingLocation = searchOrigin; searchOrigin = nil;
    }
    [query release]; query = [text copy];
    [rows removeAllObjects]; total = 0; hasMore = NO;
    [self selectRowAtIndex:NSNotFound];
    if ([self isDraftView]) { [self reloadDraftRows]; [self layoutAll]; [self restoreLocation]; return; }
    if (localStore) {
        [self loadLocalFolder];
        LMTrace(@"Mail search: %@", [query length] ? @"set" : @"cleared");
        [self layoutAll];
        [self restoreLocation];
        return;
    }
    refreshing = NO;
    [self requestListLimit:MAX(50,MIN(200,[[pendingLocation objectForKey:@"count"] integerValue]))];
    LMTrace(@"Mail search: %@", [query length] ? @"set" : @"cleared");
    [self layoutAll];
}

- (void)searchFired:(NSTimer *)timer {
    [self runSearchForce:NO];
}

- (void)focusSearch:(id)sender {
    if ([searchField isHidden]) [self showMessages:nil];
    [window makeFirstResponder:searchField];
    [self showSearchPopover];
}

- (void)clearSearch:(id)sender {
    [[searchField currentEditor] setString:@""];
    [searchField setStringValue:@""];
    [searchTokens removeAllObjects];
    [searchPopover setHighlightedIndex:-1];
    [searchPopover closeDateDrawer];
    [searchPopover setHidden:YES];
    BOOL hadScope = (searchReturnSourceId != nil);
    if (hadScope) {
        NSDictionary *orig = [self sourceWithId:searchReturnSourceId];
        [searchReturnSourceId release]; searchReturnSourceId = nil;
        if (orig) { [source release]; source = [orig retain]; }
    }
    [self runSearchForce:hadScope];
    [window makeFirstResponder:listView];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)tv doCommandBySelector:(SEL)command {
    if (control == searchField && sel_isEqual(command, @selector(insertNewline:))) {
        if (![searchPopover isHidden] && [searchPopover highlightedIndex] >= 0) {
            NSDictionary *sug = [searchPopover highlightedSuggestion];
            if (sug) { [self searchApplySuggestion:sug]; return YES; }
        }
        [self hideSearchPopover];
        [self runSearchForce:NO];
        return YES;
    }
    if (control == searchField && (sel_isEqual(command, @selector(cancelOperation:)) || sel_isEqual(command, @selector(complete:)))) {
        [self clearSearch:nil];
        return YES;
    }
    if (control == searchField && sel_isEqual(command, @selector(deleteBackward:))) {
        if (![[self liveSearchText] length] && [searchTokens count] > 0) {
            [searchTokens removeLastObject];
            [self refreshSearchPopover];
            [self runSearchForce:YES];
            return YES;
        }
        return NO;
    }
    if (control == searchField && sel_isEqual(command, @selector(moveDown:))) {
        if (![searchPopover isHidden] && [searchPopover hasSuggestions]) {
            [searchPopover moveHighlightBy:1];
            return YES;
        }
        [self hideSearchPopover];
        [window makeFirstResponder:listView];
        return YES;
    }
    if (control == searchField && sel_isEqual(command, @selector(moveUp:))) {
        if (![searchPopover isHidden] && [searchPopover hasSuggestions]) {
            [searchPopover moveHighlightBy:-1];
            return YES;
        }
        return NO;
    }
    return NO;
}

// ---- Local Mail and Settings --------------------------------------------------

- (void)openLocalMail:(id)sender { [self openLocalMailWithArguments:[NSArray array]]; }

- (BOOL)openLocalMailWithArguments:(NSArray *)extra {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray *candidates = [NSMutableArray array];
    const char *env = getenv("LUMEN_MAIL_START");
    if (env && env[0] == '/') [candidates addObject:[NSString stringWithUTF8String:env]];
    NSString *exe = [[NSBundle mainBundle] executablePath] ?: [[[NSProcessInfo processInfo] arguments] objectAtIndex:0];
    NSString *exeDir = [exe stringByDeletingLastPathComponent];
    [candidates addObject:[exeDir stringByAppendingPathComponent:@"../../work/mail/start"]];
    [candidates addObject:[exeDir stringByAppendingPathComponent:@"../../../mail/start"]];
    [candidates addObject:@"/work/mail/start"];
    for (NSString *start in candidates) {
        if (![fm isExecutableFileAtPath:start] && ![fm isReadableFileAtPath:start]) continue;
        NSTask *task = [[[NSTask alloc] init] autorelease];
        NSMutableDictionary *environment = [NSMutableDictionary dictionaryWithDictionary:[[NSProcessInfo processInfo] environment]];
        [environment setObject:@"1" forKey:@"LUMEN_MAIL_LEGACY"];
        [environment removeObjectForKey:@"LUMEN_APP_ID"];
        [task setEnvironment:environment];
        [task setLaunchPath:@"/bin/bash"];
        [task setArguments:[[NSArray arrayWithObject:[start stringByStandardizingPath]] arrayByAddingObjectsFromArray:extra]];
        NS_DURING [task launch]; LMTrace(@"Mail local: launched"); NS_VALUERETURN(YES, BOOL); NS_HANDLER NS_ENDHANDLER
    }
    NSString *localDir = [LMailHome() stringByAppendingPathComponent:@"Mailboxes"];
    if ([LMailMboxStore prepareDirectory:localDir seedDirectory:nil] && [fm isExecutableFileAtPath:exe]) {
        NSTask *task = [[[NSTask alloc] init] autorelease];
        NSMutableDictionary *environment = [NSMutableDictionary dictionaryWithDictionary:[[NSProcessInfo processInfo] environment]];
        [environment setObject:@"1" forKey:@"LUMEN_MAIL_LEGACY"];
        [environment setObject:localDir forKey:@"LUMEN_MAIL_LOCAL_DIR"];
        [environment removeObjectForKey:@"LUMEN_APP_ID"];
        [task setEnvironment:environment];
        [task setLaunchPath:exe];
        NSMutableArray *launchArgs = [NSMutableArray arrayWithObject:@"--local-mail"];
        NSString *theme = [[NSUserDefaults standardUserDefaults] stringForKey:@"GSTheme"];
        if ([theme length]) { [launchArgs addObject:@"-GSTheme"]; [launchArgs addObject:theme]; }
        if (getenv("LUMEN_NATIVE")) { [launchArgs addObject:@"-GSBackend"]; [launchArgs addObject:@"libgnustep-wayland"]; }
        [task setArguments:[launchArgs arrayByAddingObjectsFromArray:extra]];
        NS_DURING [task launch]; LMTrace(@"Mail local: launched"); NS_VALUERETURN(YES, BOOL); NS_HANDLER NS_ENDHANDLER
    }
    LMTrace(@"Mail local: unavailable");
    [self showBanner:@"Local Mail isn’t available in this session." kind:1];
    return NO;
}

- (void)openAccountSettings:(id)sender {
    [LMAccountClient openSettings];
    LMTrace(@"Mail settings: opened");
}

// ---- Keyboard and menus -------------------------------------------------------

- (BOOL)handlePanelKey:(NSEvent *)event {
    LMReview *rv = [LMReview activeIn:window];
    if (rv) {
        NSString *k = [[event charactersIgnoringModifiers] lowercaseString];
        if (([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) && [k isEqual:@"w"]) {
            [rv cancel:nil];
            return YES;
        }
        return [rv performKeyEquivalent:event];
    }
    LMPrintSheet *ps = [LMPrintSheet activeIn:window];
    if (ps) {
        NSString *k = [[event charactersIgnoringModifiers] lowercaseString];
        if (([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) && [k isEqual:@"w"]) {
            [ps cancel:nil];
            return YES;
        }
        return [ps performKeyEquivalent:event];
    }
    if (![linkSheet isHidden]) { [linkSheet handleKey:event]; return YES; }
    if ([readingPanel isHidden]) {
        NSString *chars = [event charactersIgnoringModifiers];
        NSInteger zoom = LMZoomKey(event);
        if (zoom >= -1 && zoom <= 1 && [self canZoomMailReader]) {
            [self stepReadingZoom:zoom];
            return YES;
        }
        if (([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) &&
            !([event modifierFlags] & NSShiftKeyMask) && [[chars lowercaseString] isEqual:@"p"]) {
            [self printSelectedMessage:nil];
            return YES;
        }
        if ([chars isEqual:@"\033"] && [[searchPopover customDateField] currentEditor]) { [searchPopover closeDateDrawer]; [self focusSearch:nil]; return YES; }
        if ([chars isEqual:@"\033"] && ([searchField currentEditor] || ![searchPopover isHidden])) { [self clearSearch:nil]; return YES; }
        if ([chars isEqual:@"\033"] && page == LMNavigation) { [self showMessages:nil]; return YES; }
        if ([chars isEqual:@"\033"] && [summaryCard isShown] && ![summaryCard isHidden]) { [self endSummary]; return YES; }
        if ([chars isEqual:@"\033"] && [window firstResponder] == [bodyScroll documentView]) { [self showMessages:nil]; return YES; }
        if ([chars isEqual:@"w"] && ([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask))) {
            [window performClose:nil]; return YES;
        }
        if (([chars isEqual:@"z"] || [chars isEqual:@"\032"]) && ([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) &&
            (![searchField currentEditor] || ([self isDraftView] && ![rows count] && ![[searchField stringValue] length])) &&
            ([discarded count] || (olderDiscards && [self isDraftView]))) { [self undoDiscard:nil]; return YES; }
        if ([chars isEqual:@"f"] && ([event modifierFlags] & NSControlKeyMask)) { [self focusSearch:nil]; return YES; }
        if ([chars length] && [chars characterAtIndex:0] == NSF6FunctionKey) {
            if ([window firstResponder] == listView && selectedId) [self openRowAtIndex:[rows indexOfObject:[self rowWithId:selectedId]]];
            else if ([window firstResponder] == [bodyScroll documentView]) [self showMailboxes:nil];
            else [self showMessages:nil];
            return YES;
        }
        return NO;
    }
    NSString *key = [event charactersIgnoringModifiers];
    if ([key isEqual:@"\033"] || [key isEqual:@"\r"]) { [self readingSettings:nil]; return YES; }
    if ([key isEqual:@"1"]) [self showHTML:nil];
    if ([key isEqual:@"2"]) [self showText:nil];
    return YES;
}

- (BOOL)handleKey:(NSEvent *)event {
    if (LMWindowHasActiveSheet(window)) return NO;
    NSString *chars = [event charactersIgnoringModifiers];
    NSUInteger mods = [event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask);
    id first = [window firstResponder];
    BOOL typing = [first isKindOfClass:[NSTextView class]] && [(NSTextView *)first isEditable];
    if (typing || mods || [chars length] != 1) return NO;
    unichar c = [chars characterAtIndex:0];
    if (phase != LMPhaseReady && c != 'c') return NO;
    switch (c) {
        case 'j': case NSDownArrowFunctionKey: [self selectNextMessage:nil]; return YES;
        case 'k': case NSUpArrowFunctionKey: [self selectPreviousMessage:nil]; return YES;
        case 's': [self toggleStar:nil]; return YES;
        case 'u': [self toggleRead:nil]; return YES;
        case 'r': [self replyToMessage:nil]; return YES;
        case 'f': [self forwardMessage:nil]; return YES;
        case 'c': [self composeMessage:nil]; return YES;
        case '/': [self focusSearch:nil]; return YES;
        case ' ': [self pageBody:nil]; return YES;
        case '\r': case '\n': if ([self isDraftView]) { [self editDraft:nil]; return YES; } return NO;
        case 27:
            if ([query length]) { [self clearSearch:nil]; return YES; }
            if (page == LMNavigation) { [self showMessages:nil]; return YES; }
            if (page == LMDetail || first == [bodyScroll documentView]) { [self showMessages:nil]; return YES; }
            if (mode != 0 && page == LMList) { [self showMailboxes:nil]; return YES; }
            return NO;
        default: return NO;
    }
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (![linkSheet isHidden] || [LMPrintSheet activeIn:window] || [LMReview activeIn:window]) return NO;
    SEL a = [item action];
    BOOL ready = phase == LMPhaseReady;
    BOOL message = ready && selectedRow != nil && ![self isDraftView];
    if (sel_isEqual(a,@selector(zoomIn:)) || sel_isEqual(a,@selector(zoomOut:)) ||
        sel_isEqual(a,@selector(resetReadingZoom:))) {
        if ([NSApp keyWindow] != window || ![self canZoomMailReader]) return NO;
        CGFloat scale = [[bodyScroll documentView] lumenZoomScale];
        if (sel_isEqual(a,@selector(zoomIn:))) return scale > 0 && scale < LMZoomTextMax;
        if (sel_isEqual(a,@selector(zoomOut:))) return scale > LMZoomTextMin;
        return scale > 0 && scale != 1;
    }
    if (sel_isEqual(a,@selector(printCurrentMail:)) || sel_isEqual(a,@selector(printSelectedMessage:)))
        return ready && selectedRow != nil && !bodyLoading;
    if (sel_isEqual(a,@selector(saveAttachments:))) return message && [[selectedRow objectForKey:@"attachments"] count] > 0;
    if (sel_isEqual(a,@selector(undoDiscard:))) return [discarded count] > 0 || olderDiscards;
    if (sel_isEqual(a,@selector(composeMessage:))) return YES;
    if (sel_isEqual(a,@selector(replyToMessage:)) || sel_isEqual(a,@selector(replyAllToMessage:)) || sel_isEqual(a,@selector(forwardMessage:))) return message && !bodyLoading && !bodyError;
    if (sel_isEqual(a,@selector(toggleRead:)) || sel_isEqual(a,@selector(toggleStar:)))
        return message && ![self sourceReadonly] && !LMailBool([selectedRow objectForKey:@"restricted"]);
    if (sel_isEqual(a,@selector(keepOnDesktop:))) return message && !LMailBool([selectedRow objectForKey:@"restricted"]);
    if (sel_isEqual(a,@selector(sendToNotes:))) return [self notesReference] != nil;
    if (sel_isEqual(a,@selector(summarizeMessage:))) return [self canSummarize];
    if (sel_isEqual(a,@selector(selectNextMessage:))) return ready && ([nextBtn isEnabled] || hasMore);
    if (sel_isEqual(a,@selector(selectPreviousMessage:))) return ready && [prevBtn isEnabled];
    if (sel_isEqual(a,@selector(focusSearch:))) return ready;
    if (sel_isEqual(a,@selector(refreshMail:))) return client != nil || localStore != nil;
    return YES;
}
@end

// ============================================================================
// Application
// ============================================================================

@interface LMAppDelegate : NSObject {
    LMMailController *controller;
    GSTheme *lumenTheme;
}
@end

@implementation LMAppDelegate
- (void)dealloc {
    [controller release]; [lumenTheme release]; [super dealloc];
}

- (void)loadLumenTheme {
    // Activating the same GSTheme twice chains button-cell overrides to themselves.
    if ([NSStringFromClass([[GSTheme theme] class]) isEqual:@"LumenTheme"]) {
        lumenTheme = [[GSTheme theme] retain];
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *exeDir = [[[NSBundle mainBundle] executablePath] stringByDeletingLastPathComponent];
    NSArray *candidates = [NSArray arrayWithObjects:
        [[NSUserDefaults standardUserDefaults] stringForKey:@"GSTheme"] ?: @"", @"/work/build/Lumen.theme", @"/theme/Lumen.theme",
        [exeDir stringByAppendingPathComponent:@"../../work/build/Lumen.theme"], nil];
    for (NSString *path in candidates) {
        if (![path length] || ![fm fileExistsAtPath:path]) continue;
        GSTheme *t = [GSTheme loadThemeNamed:path];
        if (t && [NSStringFromClass([t class]) isEqual:@"LumenTheme"]) {
            lumenTheme = [t retain];
            [[NSUserDefaults standardUserDefaults] registerDefaults:[NSDictionary dictionaryWithObject:path forKey:@"GSTheme"]];
            [GSTheme setTheme:lumenTheme];
            break;
        }
    }
}

- (NSMenuItem *)item:(NSString *)title in:(NSMenu *)menu action:(SEL)action target:(id)target key:(NSString *)key mask:(NSUInteger)mask {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:key ?: @""];
    [item setTarget:target];
    if ([key length]) [item setKeyEquivalentModifierMask:mask];
    return item;
}

- (void)installMainMenu {
    NSMenu *main = [[[NSMenu alloc] initWithTitle:@"Mail"] autorelease];
    NSUInteger cmd = NSCommandKeyMask, cmdShift = NSCommandKeyMask | NSShiftKeyMask;
    // Match ApplicationName ("Mail") in Info-gnustep.plist so AppKit reuses the first submenu.
    NSMenu *app = [[[NSMenu alloc] initWithTitle:@"Mail"] autorelease];
    [[main addItemWithTitle:@"Mail" action:NULL keyEquivalent:@""] setSubmenu:app];
    [self item:@"Reading Settings…" in:app action:@selector(readingSettings:) target:controller key:@"," mask:cmd];
    [self item:@"Accounts…" in:app action:@selector(openAccountSettings:) target:controller key:@"" mask:0];
    [app addItem:[NSMenuItem separatorItem]];
    [self item:@"Quit Mail" in:app action:@selector(terminate:) target:NSApp key:@"q" mask:cmd];

    NSMenu *file = [[[NSMenu alloc] initWithTitle:@"File"] autorelease];
    [[main addItemWithTitle:@"File" action:NULL keyEquivalent:@""] setSubmenu:file];
    [self item:@"Folders" in:file action:@selector(showMailboxes:) target:controller key:@"" mask:0];
    [self item:@"Unsent Drafts" in:file action:@selector(showDrafts:) target:controller key:@"" mask:0];
    [self item:@"Outbox" in:file action:@selector(showOutbox:) target:controller key:@"" mask:0];
    [self item:@"New Message" in:file action:@selector(composeMessage:) target:controller key:@"n" mask:cmd];
    [self item:@"Attach Files…" in:file action:@selector(attach:) target:nil key:@"u" mask:cmd];
    [self item:@"Get New Mail" in:file action:@selector(refreshMail:) target:controller key:@"N" mask:cmdShift];
    [file addItem:[NSMenuItem separatorItem]];
    [self item:@"Keep on Desktop" in:file action:@selector(keepOnDesktop:) target:controller key:@"" mask:0];
    [self item:@"Print…" in:file action:@selector(printCurrentMail:) target:nil key:@"p" mask:cmd];
    [file addItem:[NSMenuItem separatorItem]];
    [self item:@"Open Local Mail" in:file action:@selector(openLocalMail:) target:controller key:@"" mask:0];

    NSMenu *edit = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [[main addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""] setSubmenu:edit];
    [self item:@"Undo" in:edit action:@selector(undo:) target:nil key:@"z" mask:cmd];
    [self item:@"Redo" in:edit action:@selector(redo:) target:nil key:@"Z" mask:cmdShift];
    [self item:@"Undo Discard Draft" in:edit action:@selector(undoDiscard:) target:controller key:@"" mask:0];
    [self item:@"Cut" in:edit action:@selector(cut:) target:nil key:@"x" mask:cmd];
    [self item:@"Copy" in:edit action:@selector(copy:) target:nil key:@"c" mask:cmd];
    [self item:@"Paste" in:edit action:@selector(paste:) target:nil key:@"v" mask:cmd];
    [self item:@"Select All" in:edit action:@selector(selectAll:) target:nil key:@"a" mask:cmd];
    [edit addItem:[NSMenuItem separatorItem]];
    [self item:@"Search Mailbox" in:edit action:@selector(focusSearch:) target:controller key:@"f" mask:cmd];
    [self item:@"Clear Search" in:edit action:@selector(clearSearch:) target:controller key:@"" mask:0];

    NSMenu *msg = [[[NSMenu alloc] initWithTitle:@"Message"] autorelease];
    [[main addItemWithTitle:@"Message" action:NULL keyEquivalent:@""] setSubmenu:msg];
    [self item:@"Save Attachments" in:msg action:@selector(saveAttachments:) target:controller key:@"" mask:0];
    [self item:@"Send to Notes" in:msg action:@selector(sendToNotes:) target:controller key:@"" mask:0];
    [self item:@"Print Message…" in:msg action:@selector(printSelectedMessage:) target:controller key:@"" mask:0];
    [msg addItem:[NSMenuItem separatorItem]];
    [self item:@"Reply" in:msg action:@selector(replyToMessage:) target:controller key:@"r" mask:cmd];
    [self item:@"Reply All" in:msg action:@selector(replyAllToMessage:) target:controller key:@"R" mask:cmdShift];
    [self item:@"Forward" in:msg action:@selector(forwardMessage:) target:controller key:@"F" mask:cmdShift];
    [msg addItem:[NSMenuItem separatorItem]];
    [self item:@"Mark Read or Unread" in:msg action:@selector(toggleRead:) target:controller key:@"U" mask:cmdShift];
    [self item:@"Star or Unstar" in:msg action:@selector(toggleStar:) target:controller key:@"L" mask:cmdShift];
    [msg addItem:[NSMenuItem separatorItem]];
    [self item:@"Summarize" in:msg action:@selector(summarizeMessage:) target:controller key:@"S" mask:cmdShift];
    [msg addItem:[NSMenuItem separatorItem]];
    [self item:@"Next Message" in:msg action:@selector(selectNextMessage:) target:controller key:@"]" mask:cmd];
    [self item:@"Previous Message" in:msg action:@selector(selectPreviousMessage:) target:controller key:@"[" mask:cmd];

    NSMenu *view = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    [[main addItemWithTitle:@"View" action:NULL keyEquivalent:@""] setSubmenu:view];
    [self item:@"Zoom In" in:view action:@selector(zoomIn:) target:controller key:@"=" mask:cmd];
    [self item:@"Zoom Out" in:view action:@selector(zoomOut:) target:controller key:@"-" mask:cmd];
    [self item:@"Reset Zoom" in:view action:@selector(resetReadingZoom:) target:controller key:@"0" mask:cmd];
    [view addItem:[NSMenuItem separatorItem]];

    NSMenu *win = [[[NSMenu alloc] initWithTitle:@"Window"] autorelease];
    [[main addItemWithTitle:@"Window" action:NULL keyEquivalent:@""] setSubmenu:win];
    [self item:@"Close Window" in:win action:@selector(performClose:) target:nil key:@"w" mask:cmd];
    [self item:@"Minimize" in:win action:@selector(performMiniaturize:) target:nil key:@"m" mask:cmd];
    if (LMHeaderClass()) [NSApp setWindowsMenu:win];
    [NSApp setMainMenu:main];
}

- (void)openInitialMailtoArguments {
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    NSMutableArray *urls = [NSMutableArray array];
    NSString *message = nil;
    BOOL endOpts = NO;
    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *arg = [args objectAtIndex:i];
        if (!endOpts) {
            if ([arg isEqualToString:@"--"]) { endOpts = YES; continue; }
            if ([arg isEqualToString:@"-SelectMessage"]) {
                if (i + 1 < [args count]) message = [args objectAtIndex:++i];
                continue;
            }
            if ([arg hasPrefix:@"-GS"] || [arg hasPrefix:@"-NS"] || [arg hasPrefix:@"-Lumen"] ||
                [arg isEqualToString:@"-LOCALMAILDIR"]) {
                if (i + 1 < [args count] && ![[args objectAtIndex:i + 1] hasPrefix:@"-"]) i++;
                continue;
            }
            if ([arg hasPrefix:@"-"]) continue;
        }
        if (LMParsedMailtoURL(arg) || LMailDraftURL(arg)) [urls addObject:arg];
    }
    if ([urls count]) [controller openMailtoURLs:urls];
    if ([message length]) [controller openMessage:message folder:nil query:message];
}

- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    if ([controller openMailtoURLs:urls]) return YES;
    [controller showMail:nil];
    return NO;
}

- (BOOL)lumenActivateWithOptions:(NSDictionary *)options {
    [controller showMail:nil];
    return YES;
}

- (NSDictionary *)lumenMCPContext {
    return [controller lumenMCPContext];
}

- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    return [controller lumenMCPPerform:op arguments:args];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [self loadLumenTheme];
    controller = [[LMMailController alloc] init];
    [self installMainMenu];
    [LMGoogleView install:@"mail" title:@"Gmail Inbox"];
    [controller startApplication];
    [self openInitialMailtoArguments];
    [[LMLifetime shared] handleTerminationOnMainThread];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(id)app { return NO; }

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    if (![controller prepareQuit]) return NSTerminateCancel;
    return NSTerminateNow;
}

- (void)applicationWillTerminate:(NSNotification *)note { [controller endSummary]; }
@end

// With LUMEN_MAIL_TRACE set, a crash prints a backtrace for the test logs.
static void LMCrash(int sig) {
    void *frames[40];
    int n = backtrace(frames, 40);
    backtrace_symbols_fd(frames, n, 2);
    signal(sig, SIG_DFL);
    raise(sig);
}

int main(int argc, const char *argv[]) {
    signal(SIGPIPE, SIG_IGN); // A cancelled layout job may close its input during a write.
    if (LMTraceOn()) { signal(SIGSEGV, LMCrash); signal(SIGABRT, LMCrash); }
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [[NSUserDefaults standardUserDefaults] registerDefaults:[NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [NSApplication sharedApplication];
    LMAppDelegate *delegate = [[LMAppDelegate alloc] init];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}
