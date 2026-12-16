// SPDX-License-Identifier: GPL-2.0-or-later
#import "FontViews.h"
#import <GNUstepGUI/GSTheme.h>
#include <math.h>
#include <stdlib.h>

static const CGFloat kSidebarW = 192.0;
static const CGFloat kFamilyListW = 266.0;
static const CGFloat kHeaderDesktopH = 59.0;
static const CGFloat kHeaderStandaloneH = 52.0;
static const CGFloat kBannerH = 36.0;
static const CGFloat kFamilyRowH = 56.0;

static const int kInk = 0x1e2636;
static const int kMuted = 0x5c687e;
static const int kSubtle = 0x7b879c;
static const int kBlue = 0x2266e3;
static const int kBlueDark = 0x1850ba;
static const int kBlueSoft = 0xe3edff;
static const int kBlueBorder = 0xa7c2fa;
static const int kSidebarBg = 0xf2f5fb;
static const int kCanvasBg = 0xf6f8fc;
static const int kHeaderBg = 0xf4f6fb;
static const int kWhite = 0xffffff;
static const int kHair = 0xdbe2ee;
static const int kHairSoft = 0xe9eef6;
static const int kGold = 0xd98a12;
static const int kGoldSoft = 0xfef5df;
static const int kGreen = 0x1a8255;
static const int kGreenSoft = 0xe3f6ed;
static const int kRed = 0xc93549;
static const int kRedSoft = 0xfdebed;

static NSString *const kDefaultPangram = @"The quick brown fox jumps over the lazy dog. 0123456789";

static CGFloat lfHeaderHeight(void) {
    return LMHeaderClass() ? kHeaderDesktopH : kHeaderStandaloneH;
}

static void drawRoundedStroke(NSRect r, CGFloat radius, int hex, CGFloat width) {
    if (NSIsEmptyRect(r)) return;
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5)
                                                      xRadius:radius
                                                      yRadius:radius];
    [p setLineWidth:width];
    [LMColor(hex) setStroke];
    [p stroke];
}

static void drawStar(CGFloat cx, CGFloat cy, CGFloat outerR, BOOL filled, int hex) {
    NSBezierPath *p = [NSBezierPath bezierPath];
    CGFloat innerR = outerR * 0.45;
    for (int i = 0; i < 10; i++) {
        double angle = -M_PI / 2.0 + i * (M_PI / 5.0);
        CGFloat r = (i % 2 == 0) ? outerR : innerR;
        NSPoint pt = NSMakePoint(cx + (CGFloat)cos(angle) * r, cy + (CGFloat)sin(angle) * r);
        if (i == 0) [p moveToPoint:pt];
        else [p lineToPoint:pt];
    }
    [p closePath];
    [p setLineWidth:1.3];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    if (filled) {
        [LMColor(hex) setFill];
        [p fill];
    }
    [LMColor(hex) setStroke];
    [p stroke];
}

typedef enum {
    LFGlyphAll = 0,
    LFGlyphStar,
    LFGlyphUser,
    LFGlyphSans,
    LFGlyphSerif,
    LFGlyphMono,
    LFGlyphDisplay,
    LFGlyphPlus,
    LFGlyphRefresh,
    LFGlyphTrash
} LFGlyph;

static void drawLFGlyph(LFGlyph g, CGFloat x, CGFloat y, int hex) {
    if (g == LFGlyphStar) {
        drawStar(x + 8.0, y + 8.0, 6.2, NO, hex);
        return;
    }
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:1.45];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
#define M(a,b) [p moveToPoint:NSMakePoint(x+(a), y+(b))]
#define L(a,b) [p lineToPoint:NSMakePoint(x+(a), y+(b))]
#define O(a,b,c,d) [p appendBezierPathWithOvalInRect:NSMakeRect(x+(a), y+(b), (c), (d))]
#define R(a,b,c,d,r) [p appendBezierPathWithRoundedRect:NSMakeRect(x+(a), y+(b), (c), (d)) xRadius:(r) yRadius:(r)]
    switch (g) {
        case LFGlyphAll:
            R(2, 2, 5, 5, 1.1); R(9, 2, 5, 5, 1.1);
            R(2, 9, 5, 5, 1.1); R(9, 9, 5, 5, 1.1);
            break;
        case LFGlyphUser:
            O(5.2, 2.2, 5.6, 5.6);
            M(2.6, 13.8); L(4.0, 10.6); L(12.0, 10.6); L(13.4, 13.8);
            break;
        case LFGlyphSans:
            M(3.2, 13.0); L(8.0, 2.6); L(12.8, 13.0);
            M(5.0, 9.6); L(11.0, 9.6);
            break;
        case LFGlyphSerif:
            M(3.8, 12.8); L(8.0, 2.8); L(12.2, 12.8);
            M(5.2, 9.5); L(10.8, 9.5);
            M(2.2, 12.8); L(5.4, 12.8);
            M(10.6, 12.8); L(13.8, 12.8);
            break;
        case LFGlyphMono:
            M(5.5, 4.2); L(2.2, 8.0); L(5.5, 11.8);
            M(10.5, 4.2); L(13.8, 8.0); L(10.5, 11.8);
            M(9.2, 3.2); L(6.8, 12.8);
            break;
        case LFGlyphDisplay:
            M(8.0, 2.0); L(13.8, 8.0); L(8.0, 14.0); L(2.2, 8.0); [p closePath];
            break;
        case LFGlyphPlus:
            M(8.0, 3.2); L(8.0, 12.8);
            M(3.2, 8.0); L(12.8, 8.0);
            break;
        case LFGlyphRefresh:
            [p appendBezierPathWithArcWithCenter:NSMakePoint(x + 8.0, y + 8.0)
                                          radius:4.8
                                      startAngle:35
                                        endAngle:315
                                       clockwise:NO];
            M(11.4, 3.3); L(12.8, 6.2); L(9.6, 6.0);
            break;
        case LFGlyphTrash:
            M(3.0, 4.5); L(13.0, 4.5);
            M(6.0, 2.5); L(10.0, 2.5);
            M(4.4, 4.5); L(5.0, 13.5); L(11.0, 13.5); L(11.6, 4.5);
            M(6.8, 7.0); L(6.8, 11.2);
            M(9.2, 7.0); L(9.2, 11.2);
            break;
        default:
            break;
    }
#undef M
#undef L
#undef O
#undef R
    [LMColor(hex) setStroke];
    [p stroke];
}

static CGFloat measureWrappedHeight(NSString *text, CGFloat width, NSDictionary *attrs) {
    if (![text length] || width < 20.0) return 24.0;
    NSRect r = [text boundingRectWithSize:NSMakeSize(width, 4000.0)
                                  options:NSStringDrawingUsesLineFragmentOrigin
                               attributes:attrs];
    return ceil(NSHeight(r)) + 4.0;
}

static void drawBadgePill(NSString *text, CGFloat x, CGFloat y, int bgHex, int fgHex, CGFloat fontSize) {
    NSColor *fgColor = (LMIsDark() && bgHex == kBlueSoft) ? LMRawColor(0xffffff) : LMColor(fgHex);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(fontSize, YES), NSFontAttributeName,
        fgColor, NSForegroundColorAttributeName, nil];
    NSSize ts = [text sizeWithAttributes:attrs];
    NSRect r = NSMakeRect(x, y, ceil(ts.width) + 14.0, ceil(ts.height) + 6.0);
    LMFill(r, bgHex, NSHeight(r) / 2.0);
    [text drawAtPoint:NSMakePoint(x + 7.0, y + 2.5) withAttributes:attrs];
}

// ============================================================================
// LFSearchFieldCell & LFFieldEditor (Crisp themed placeholder & Dark Mode caret)
// ============================================================================

@interface LFSearchFieldCell : NSSearchFieldCell {
    NSString *lfPlaceholder;
}
- (void)setLFPlaceholder:(NSString *)text;
@end

@implementation LFSearchFieldCell
- (void)dealloc {
    [lfPlaceholder release];
    [super dealloc];
}
- (void)setLFPlaceholder:(NSString *)text {
    [lfPlaceholder release];
    lfPlaceholder = [text copy];
    [super setPlaceholderString:nil];
}
- (NSString *)placeholderString {
    return lfPlaceholder ?: [super placeholderString];
}
- (void)drawInteriorWithFrame:(NSRect)cellFrame inView:(NSView *)controlView {
    [super drawInteriorWithFrame:cellFrame inView:controlView];
    if ([lfPlaceholder length] && [[self stringValue] length] == 0) {
        BOOL editing = [controlView isKindOfClass:[NSControl class]] &&
                       ([(NSControl *)controlView currentEditor] != nil);
        if (!editing) {
            NSRect tr = [self titleRectForBounds:cellFrame];
            if (NSWidth(tr) < 12.0) tr = NSInsetRect(cellFrame, 26.0, 2.0);
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                [self font] ?: LMFont(12.5, NO), NSFontAttributeName,
                LMColorMuted(), NSForegroundColorAttributeName, nil];
            NSString *fit = LMFit(lfPlaceholder, MAX(1.0, NSWidth(tr) - 4.0), attrs);
            NSSize sz = [fit sizeWithAttributes:attrs];
            CGFloat ty = NSMinY(tr) + floor((NSHeight(tr) - sz.height) * 0.5);
            [fit drawAtPoint:NSMakePoint(NSMinX(tr) + 2.0, ty) withAttributes:attrs];
        }
    }
}
@end

@interface LFFieldEditor : NSTextView {
    NSString *placeholderText;
}
- (void)setPlaceholderText:(NSString *)text;
- (void)applyThemeColors;
@end

@implementation LFFieldEditor
- (void)dealloc {
    [placeholderText release];
    [super dealloc];
}
- (void)setPlaceholderText:(NSString *)text {
    [placeholderText release];
    placeholderText = [text copy];
    [self setNeedsDisplay:YES];
}
- (void)applyThemeColors {
    NSColor *ink = LMColorInk();
    NSColor *bg = LMColorSurfaceBg();
    [self setDrawsBackground:YES];
    [self setBackgroundColor:bg];
    [self setTextColor:ink];
    [self setInsertionPointColor:ink];
    NSMutableDictionary *typing = [NSMutableDictionary dictionaryWithDictionary:[self typingAttributes] ?: [NSDictionary dictionary]];
    [typing setObject:ink forKey:NSForegroundColorAttributeName];
    [self setTypingAttributes:typing];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    if ([placeholderText length] && [[self string] length] == 0) {
        NSRect b = [self bounds];
        NSSize inset = [self textContainerInset];
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            [self font] ?: LMFont(12.5, NO), NSFontAttributeName,
            LMColorMuted(), NSForegroundColorAttributeName, nil];
        NSString *fit = LMFit(placeholderText, MAX(1.0, NSWidth(b) - inset.width * 2.0 - 6.0), attrs);
        NSSize sz = [fit sizeWithAttributes:attrs];
        CGFloat ty = floor((NSHeight(b) - sz.height) * 0.5);
        [fit drawAtPoint:NSMakePoint(inset.width + 3.0, MAX(inset.height, ty)) withAttributes:attrs];
    }
}
@end

// ============================================================================
// LFFontsWindow (handles keyboard navigation cleanly)
// ============================================================================

@interface LFFontsWindow : NSWindow {
    LFFontsController *controller;
}
- (void)setLFController:(LFFontsController *)ctrl;
@end

@implementation LFFontsWindow
- (void)setLFController:(LFFontsController *)ctrl { controller = ctrl; }
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if ([super performKeyEquivalent:event]) return YES;
    NSUInteger mods = [event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask);
    if ((mods & NSCommandKeyMask) || (mods & NSControlKeyMask)) {
        NSString *lower = [[event charactersIgnoringModifiers] lowercaseString];
        if ([lower isEqualToString:@"f"]) { [controller focusSearch:self]; return YES; }
        if ([lower isEqualToString:@"i"]) { [controller openInstallPanel:self]; return YES; }
        if ([lower isEqualToString:@"r"]) { [controller refreshCatalog:self]; return YES; }
        if ([lower isEqualToString:@"1"]) { [controller selectPreviewMode:LFViewSpecimen]; return YES; }
        if ([lower isEqualToString:@"2"]) { [controller selectPreviewMode:LFViewWaterfall]; return YES; }
        if ([lower isEqualToString:@"3"]) { [controller selectPreviewMode:LFViewRepertoire]; return YES; }
        if ([lower isEqualToString:@"4"]) { [controller selectPreviewMode:LFViewMetadata]; return YES; }
        if ([lower isEqualToString:@"+"] || [lower isEqualToString:@"="]) {
            [controller adjustPreviewSizeBy:4.0]; return YES;
        }
        if ([lower isEqualToString:@"-"]) { [controller adjustPreviewSizeBy:-4.0]; return YES; }
        if ([lower isEqualToString:@"0"]) { [controller resetPreviewSize:self]; return YES; }
    }
    return NO;
}
- (void)keyDown:(NSEvent *)event {
    NSUInteger mods = [event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask);
    NSString *chars = [event charactersIgnoringModifiers];
    BOOL editingText = [[self firstResponder] isKindOfClass:[NSTextView class]];
    if (!editingText && [chars length] == 1 && mods == 0) {
        unichar c = [chars characterAtIndex:0];
        if (c == NSUpArrowFunctionKey) {
            [controller selectRelativeFamily:-1];
            return;
        }
        if (c == NSDownArrowFunctionKey) {
            [controller selectRelativeFamily:1];
            return;
        }
    }
    if ((mods & NSCommandKeyMask) || (mods & NSControlKeyMask)) {
        NSString *lower = [chars lowercaseString];
        if ([lower isEqualToString:@"f"]) { [controller focusSearch:self]; return; }
        if ([lower isEqualToString:@"i"]) { [controller openInstallPanel:self]; return; }
        if ([lower isEqualToString:@"r"]) { [controller refreshCatalog:self]; return; }
        if ([lower isEqualToString:@"1"]) { [controller selectPreviewMode:LFViewSpecimen]; return; }
        if ([lower isEqualToString:@"2"]) { [controller selectPreviewMode:LFViewWaterfall]; return; }
        if ([lower isEqualToString:@"3"]) { [controller selectPreviewMode:LFViewRepertoire]; return; }
        if ([lower isEqualToString:@"4"]) { [controller selectPreviewMode:LFViewMetadata]; return; }
        if ([lower isEqualToString:@"+"] || [lower isEqualToString:@"="]) {
            [controller adjustPreviewSizeBy:4.0]; return;
        }
        if ([lower isEqualToString:@"-"]) { [controller adjustPreviewSizeBy:-4.0]; return; }
        if ([lower isEqualToString:@"0"]) { [controller resetPreviewSize:self]; return; }
    }
    [super keyDown:event];
}
@end

// ============================================================================
// LFFontsSurfaceView (Header, Sidebar, Banner & Drag-and-Drop)
// ============================================================================

@interface LFFontsSurfaceView : NSView {
    LFFontsController *controller;
    NSRect segRect;
    NSRect installBtnRect;
    NSRect refreshBtnRect;
    NSRect dismissBannerRect;
    BOOL dragHighlight;
}
- (id)initWithFrame:(NSRect)frame controller:(LFFontsController *)ctrl;
- (NSRect)segmentedControlRect;
- (NSRect)installButtonRect;
- (NSRect)refreshButtonRect;
@end

@implementation LFFontsSurfaceView

- (id)initWithFrame:(NSRect)frame controller:(LFFontsController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    [self registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [controller layoutMainWindow];
}

- (NSRect)segmentedControlRect { return segRect; }
- (NSRect)installButtonRect { return installBtnRect; }
- (NSRect)refreshButtonRect { return refreshBtnRect; }

- (void)computeHeaderGeometry {
    CGFloat w = NSWidth([self bounds]);
    CGFloat hh = lfHeaderHeight();
    CGFloat btnY = floor((hh - 30.0) / 2.0);
    refreshBtnRect = NSMakeRect(w - 44.0, btnY, 30.0, 30.0);
    installBtnRect = NSMakeRect(w - 146.0, btnY, 94.0, 30.0);
    CGFloat segW = 304.0;
    segRect = NSMakeRect(NSMinX(installBtnRect) - segW - 10.0, btnY, segW, 30.0);
}

- (BOOL)ownsHeaderPoint:(NSPoint)p {
    [self computeHeaderGeometry];
    if (NSPointInRect(p, segRect) || NSPointInRect(p, installBtnRect) || NSPointInRect(p, refreshBtnRect)) {
        return YES;
    }
    return NO;
}

- (NSRect)sidebarItemRectAtIndex:(NSInteger)idx {
    CGFloat hh = lfHeaderHeight();
    CGFloat y = (idx < 3) ? (hh + 34.0 + idx * 34.0) : (hh + 168.0 + (idx - 3) * 34.0);
    return NSMakeRect(10.0, y, kSidebarW - 20.0, 30.0);
}

- (void)drawRect:(NSRect)dirty {
    [self computeHeaderGeometry];
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    CGFloat hh = lfHeaderHeight();

    // Base backgrounds
    LMFill(b, kCanvasBg, 0);
    LMFill(NSMakeRect(0, 0, w, hh), kHeaderBg, 0);
    LMFill(NSMakeRect(0, hh, kSidebarW, h - hh), kSidebarBg, 0);
    LMFill(NSMakeRect(kSidebarW, hh, kFamilyListW, h - hh), kWhite, 0);

    // Dividers
    LMLine(0, hh - 0.5, w, hh - 0.5, kHair, 1.0);
    LMLine(kSidebarW - 0.5, hh, kSidebarW - 0.5, h, kHair, 1.0);
    LMLine(kSidebarW + kFamilyListW - 0.5, hh, kSidebarW + kFamilyListW - 0.5, h, kHair, 1.0);

    // Standalone app title (in desktop mode LumenHeader draws traffic lights + title)
    if (!LMHeaderClass()) {
        NSRect badge = NSMakeRect(14.0, floor((hh - 28.0) / 2.0), 28.0, 28.0);
        LMFill(badge, kBlue, 8.0);
        LMLabel(@"Aa", 19.5, NSMinY(badge) + 5.0, 22.0, 12.5, YES, kWhite);
        LMLabel(@"Fonts", 50.0, floor((hh - 18.0) / 2.0), 110.0, 14.5, YES, kInk);
    }

    // Header segmented preview mode switcher
    LMFill(segRect, 0xe8edf6, 8.0);
    drawRoundedStroke(segRect, 8.0, kHair, 1.0);
    static NSString *const segTitles[4] = {@"Specimen", @"Waterfall", @"Glyphs", @"Info"};
    CGFloat segItemW = NSWidth(segRect) / 4.0;
    LFPreviewMode activeMode = [controller previewMode];
    for (int i = 0; i < 4; i++) {
        NSRect itemR = NSMakeRect(NSMinX(segRect) + i * segItemW + 2.0,
                                  NSMinY(segRect) + 2.0,
                                  segItemW - 4.0,
                                  NSHeight(segRect) - 4.0);
        BOOL selected = ((int)activeMode == i);
        if (selected) {
            LMFill(itemR, kWhite, 6.0);
            drawRoundedStroke(itemR, 6.0, 0xd0d9ea, 1.0);
        }
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(12.0, selected), NSFontAttributeName,
            LMColor(selected ? kBlue : kMuted), NSForegroundColorAttributeName, nil];
        NSSize ts = [segTitles[i] sizeWithAttributes:attrs];
        [segTitles[i] drawAtPoint:NSMakePoint(NSMidX(itemR) - ts.width / 2.0,
                                              NSMidY(itemR) - ts.height / 2.0 - 0.5)
                   withAttributes:attrs];
    }

    // Header Install button
    LMFill(installBtnRect, kBlue, 8.0);
    drawLFGlyph(LFGlyphPlus, NSMinX(installBtnRect) + 9.0, NSMinY(installBtnRect) + 7.0, kWhite);
    LMLabel(@"Install…", NSMinX(installBtnRect) + 30.0, NSMinY(installBtnRect) + 6.5, 62.0, 12.5, YES, kWhite);

    // Header Refresh button
    LMFill(refreshBtnRect, kWhite, 8.0);
    drawRoundedStroke(refreshBtnRect, 8.0, kHair, 1.0);
    drawLFGlyph(LFGlyphRefresh, NSMinX(refreshBtnRect) + 7.0, NSMinY(refreshBtnRect) + 7.0, kMuted);

    // Sidebar section headings
    LMLabel(@"COLLECTIONS", 18.0, hh + 14.0, 150.0, 10.5, YES, kSubtle);
    LMLabel(@"CLASSIFICATION", 18.0, hh + 148.0, 150.0, 10.5, YES, kSubtle);

    static NSString *const colNames[7] = {
        @"All Fonts", @"Favorites", @"User Installed",
        @"Sans-Serif", @"Serif", @"Monospace", @"Display"
    };
    static const LFGlyph colGlyphs[7] = {
        LFGlyphAll, LFGlyphStar, LFGlyphUser,
        LFGlyphSans, LFGlyphSerif, LFGlyphMono, LFGlyphDisplay
    };

    LFFontCatalog *cat = [controller catalog];
    LFCollection activeCol = [controller activeCollection];
    BOOL dark = LMIsDark();
    for (int i = 0; i < 7; i++) {
        NSRect r = [self sidebarItemRectAtIndex:i];
        BOOL sel = ((int)activeCol == i);
        if (sel) {
            LMFill(r, kBlueSoft, 8.0);
        }
        drawLFGlyph(colGlyphs[i], NSMinX(r) + 9.0, NSMinY(r) + 7.0, sel ? (dark ? kWhite : kBlue) : kMuted);
        LMLabel(colNames[i], NSMinX(r) + 32.0, NSMinY(r) + 6.5, 102.0, 12.5, sel, sel ? (dark ? kWhite : kBlueDark) : kInk);

        NSUInteger cnt = [cat countForCollection:(LFCollection)i];
        NSString *cntStr = [NSString stringWithFormat:@"%lu", (unsigned long)cnt];
        NSColor *cntColor = sel ? (dark ? LMRawColor(0xdce7ff) : LMColor(kBlue)) : LMColor(kSubtle);
        NSDictionary *cAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(11.0, sel), NSFontAttributeName,
            cntColor, NSForegroundColorAttributeName, nil];
        NSSize cs = [cntStr sizeWithAttributes:cAttrs];
        [cntStr drawAtPoint:NSMakePoint(NSMaxX(r) - cs.width - 10.0, NSMinY(r) + 7.5) withAttributes:cAttrs];
    }

    // Sidebar bottom summary card
    NSRect summaryR = NSMakeRect(12.0, h - 78.0, kSidebarW - 24.0, 64.0);
    if (NSMinY(summaryR) > hh + 315.0) {
        LMFill(summaryR, kWhite, 10.0);
        drawRoundedStroke(summaryR, 10.0, kHair, 1.0);
        NSString *line1 = [NSString stringWithFormat:@"%lu families · %lu faces",
            (unsigned long)[[cat allFamilies] count],
            (unsigned long)[cat totalFaceCount]];
        LMLabel(line1, NSMinX(summaryR) + 12.0, NSMinY(summaryR) + 12.0, NSWidth(summaryR) - 24.0, 11.5, YES, kInk);
        LMLabel(@"Drop .ttf / .otf to install",
                NSMinX(summaryR) + 12.0, NSMinY(summaryR) + 34.0, NSWidth(summaryR) - 24.0, 11.0, NO, kMuted);
    }

    // Family column top bar
    NSRect famHeader = NSMakeRect(kSidebarW, hh, kFamilyListW - 1.0, 34.0);
    LMFill(famHeader, 0xf9fbfe, 0);
    LMLine(kSidebarW, hh + 33.5, kSidebarW + kFamilyListW - 1.0, hh + 33.5, kHairSoft, 1.0);
    NSUInteger shown = [[controller filteredFamilies] count];
    NSString *famHdrTxt = [NSString stringWithFormat:@"%lu %@",
        (unsigned long)shown, (shown == 1) ? @"family" : @"families"];
    LMLabel(famHdrTxt, kSidebarW + 14.0, hh + 9.0, kFamilyListW - 28.0, 11.5, YES, kMuted);

    // Optional status banner above stage
    NSString *banner = [controller bannerText];
    dismissBannerRect = NSZeroRect;
    if ([banner length]) {
        CGFloat sx = kSidebarW + kFamilyListW;
        NSRect br = NSMakeRect(sx, hh, w - sx, kBannerH);
        BOOL isErr = [controller bannerIsError];
        LMFill(br, isErr ? kRedSoft : kGreenSoft, 0);
        LMLine(sx, NSMaxY(br) - 0.5, w, NSMaxY(br) - 0.5, isErr ? 0xf2bfc6 : 0xb8e6cf, 1.0);
        LMLabel(banner, sx + 16.0, hh + 9.5, w - sx - 104.0, 12.0, YES, isErr ? kRed : kGreen);
        dismissBannerRect = NSMakeRect(w - 78.0, hh + 5.0, 64.0, 26.0);
        LMFill(dismissBannerRect, kWhite, 7.0);
        drawRoundedStroke(dismissBannerRect, 7.0, isErr ? 0xe5aeb5 : 0xa5dbbf, 1.0);
        LMLabel(@"Dismiss", NSMinX(dismissBannerRect) + 10.0, NSMinY(dismissBannerRect) + 5.0, 48.0, 11.5, YES, isErr ? kRed : kGreen);
    }

    // Drag-and-drop highlight overlay
    if (dragHighlight) {
        NSRect dropR = NSInsetRect(NSMakeRect(kSidebarW, hh, w - kSidebarW, h - hh), 10.0, 10.0);
        drawRoundedStroke(dropR, 12.0, kBlue, 2.5);
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    [self computeHeaderGeometry];

    if (NSPointInRect(p, segRect)) {
        CGFloat idx = floor((p.x - NSMinX(segRect)) / (NSWidth(segRect) / 4.0));
        if (idx >= 0 && idx < 4) {
            [controller selectPreviewMode:(LFPreviewMode)(int)idx];
        }
        return;
    }
    if (NSPointInRect(p, installBtnRect)) {
        [controller openInstallPanel:self];
        return;
    }
    if (NSPointInRect(p, refreshBtnRect)) {
        [controller refreshCatalog:self];
        return;
    }
    if (!NSIsEmptyRect(dismissBannerRect) && NSPointInRect(p, dismissBannerRect)) {
        [controller dismissBanner:self];
        return;
    }
    for (int i = 0; i < 7; i++) {
        if (NSPointInRect(p, [self sidebarItemRectAtIndex:i])) {
            [controller selectCollection:(LFCollection)i];
            return;
        }
    }
    [super mouseDown:event];
}

// Drag & Drop support for safe user-only font installation
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    NSArray *files = [[sender draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    for (NSString *path in files) {
        NSString *ext = [[path pathExtension] lowercaseString];
        if ([ext isEqualToString:@"ttf"] || [ext isEqualToString:@"otf"] || [ext isEqualToString:@"ttc"]) {
            dragHighlight = YES;
            [self setNeedsDisplay:YES];
            return NSDragOperationCopy;
        }
    }
    return NSDragOperationNone;
}

- (void)draggingExited:(id<NSDraggingInfo>)sender {
    dragHighlight = NO;
    [self setNeedsDisplay:YES];
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    dragHighlight = NO;
    [self setNeedsDisplay:YES];
    NSArray *files = [[sender draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    for (NSString *path in files) {
        NSString *ext = [[path pathExtension] lowercaseString];
        if ([ext isEqualToString:@"ttf"] || [ext isEqualToString:@"otf"] || [ext isEqualToString:@"ttc"]) {
            [controller installFontFromPath:path];
            return YES;
        }
    }
    return NO;
}

@end

// ============================================================================
// LFFamilyListView (Middle scrollable family list rendered in actual typefaces)
// ============================================================================

@interface LFFamilyListView : NSView {
    LFFontsController *controller;
}
- (id)initWithFrame:(NSRect)frame controller:(LFFontsController *)ctrl;
- (void)syncHeightForWidth:(CGFloat)width;
@end

@implementation LFFamilyListView

- (id)initWithFrame:(NSRect)frame controller:(LFFontsController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)syncHeightForWidth:(CGFloat)width {
    NSUInteger count = [[controller filteredFamilies] count];
    CGFloat minH = [self superview] ? NSHeight([[self superview] bounds]) : 200.0;
    CGFloat h = MAX(minH, (CGFloat)count * kFamilyRowH + 8.0);
    NSRect cur = [self frame];
    if (fabs(NSWidth(cur) - width) > 0.5 || fabs(NSHeight(cur) - h) > 0.5) {
        [self setFrame:NSMakeRect(0, 0, width, h)];
    }
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    LMFill(b, kWhite, 0);

    NSArray *fams = [controller filteredFamilies];
    if ([fams count] == 0) {
        LMLabel(@"No matching fonts", 18.0, 28.0, NSWidth(b) - 36.0, 13.5, YES, kInk);
        LMLabel(@"Try clearing your search or choosing another collection.",
                18.0, 50.0, NSWidth(b) - 36.0, 12.0, NO, kMuted);
        return;
    }

    LFTypefaceFamily *selFam = [controller selectedFamily];
    LFFontCatalog *cat = [controller catalog];
    BOOL dark = LMIsDark();

    NSInteger firstRow = MAX(0, (NSInteger)floor(NSMinY(dirty) / kFamilyRowH) - 1);
    NSInteger lastRow = MIN((NSInteger)[fams count] - 1, (NSInteger)ceil(NSMaxY(dirty) / kFamilyRowH) + 1);

    for (NSInteger i = firstRow; i <= lastRow; i++) {
        LFTypefaceFamily *fam = [fams objectAtIndex:(NSUInteger)i];
        BOOL selected = (fam == selFam);
        NSRect rowR = NSMakeRect(6.0, i * kFamilyRowH + 4.0, NSWidth(b) - 12.0, kFamilyRowH - 4.0);
        if (selected) {
            LMFill(rowR, kBlueSoft, 9.0);
            drawRoundedStroke(rowR, 9.0, kBlueBorder, 1.0);
        }

        // Render family title in its actual font face (use Inter for symbol/dingbat fonts so names stay legible)
        LFTypefaceFace *defFace = [fam defaultFace];
        NSString *lowerName = [[fam name] lowercaseString];
        BOOL isSymbolFont = ([lowerName rangeOfString:@"symbol"].location != NSNotFound ||
                             [lowerName rangeOfString:@"dingbat"].location != NSNotFound ||
                             [lowerName rangeOfString:@"d050"].location != NSNotFound ||
                             [lowerName rangeOfString:@"emoji"].location != NSNotFound);
        NSFont *previewFont = isSymbolFont ? LMFont(14.0, YES) : [defFace appKitFontOfSize:14.5];
        NSColor *titleColor = selected ? (dark ? LMRawColor(0xffffff) : LMColor(kBlueDark)) : LMColorInk();
        NSDictionary *nameAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            previewFont ?: LMFont(14.0, YES), NSFontAttributeName,
            titleColor, NSForegroundColorAttributeName, nil];
        NSString *fitted = LMFit([fam name], NSWidth(rowR) - 48.0, nameAttrs);
        [fitted drawInRect:NSMakeRect(NSMinX(rowR) + 12.0, NSMinY(rowR) + 7.0, NSWidth(rowR) - 48.0, 22.0)
            withAttributes:nameAttrs];

        NSUInteger styleCnt = [[fam faces] count];
        NSString *sub = [NSString stringWithFormat:@"%lu %@ · %@",
            (unsigned long)styleCnt,
            (styleCnt == 1) ? @"style" : @"styles",
            [fam classificationLabel]];
        if ([fam hasUserInstalledFace]) {
            sub = [sub stringByAppendingString:@" · User"];
        }
        NSColor *subColor = selected ? (dark ? LMRawColor(0xdce7ff) : LMColor(kBlue)) : LMColorMuted();
        NSDictionary *subAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(11.0, NO), NSFontAttributeName,
            subColor, NSForegroundColorAttributeName, nil];
        [LMFit(sub, NSWidth(rowR) - 48.0, subAttrs)
            drawInRect:NSMakeRect(NSMinX(rowR) + 12.0, NSMinY(rowR) + 31.0, NSWidth(rowR) - 48.0, 17.0)
        withAttributes:subAttrs];

        // Favorite star hit target on right side
        BOOL isFav = [cat isFavoriteFamily:[fam name]];
        drawStar(NSMaxX(rowR) - 20.0, NSMidY(rowR), 6.5, isFav,
                 isFav ? kGold : (selected ? (dark ? kWhite : kBlueBorder) : (dark ? kMuted : 0xc0cadc)));

        if (!selected && i < (NSInteger)[fams count] - 1) {
            LMLine(16.0, (i + 1) * kFamilyRowH + 1.5, NSWidth(b) - 16.0, (i + 1) * kFamilyRowH + 1.5, kHairSoft, 1.0);
        }
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = (NSInteger)floor(p.y / kFamilyRowH);
    NSArray *fams = [controller filteredFamilies];
    if (idx < 0 || idx >= (NSInteger)[fams count]) return;

    LFTypefaceFamily *fam = [fams objectAtIndex:(NSUInteger)idx];
    if (p.x >= NSWidth([self bounds]) - 42.0) {
        [controller toggleFavoriteForFamily:fam];
        return;
    }
    [controller selectFamily:fam];
}

@end

// ============================================================================
// LFStageView (Right scrollable stage: Family Header + Mode Views)
// ============================================================================

@interface LFStageView : NSView {
    LFFontsController *controller;
    NSMutableArray *stylePillRects;
    NSMutableArray *stylePillFaces;
    NSMutableArray *presetRects;
    NSMutableArray *presetTexts;
    NSMutableArray *glyphRects;
    NSMutableArray *glyphCodes;
    NSRect favButtonRect;
    NSRect removeButtonRect;
    NSRect copyNameRect;
    CGFloat computedHeight;
}
- (id)initWithFrame:(NSRect)frame controller:(LFFontsController *)ctrl;
- (void)rebuildForWidth:(CGFloat)width;
@end

@implementation LFStageView

- (id)initWithFrame:(NSRect)frame controller:(LFFontsController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    stylePillRects = [[NSMutableArray alloc] init];
    stylePillFaces = [[NSMutableArray alloc] init];
    presetRects = [[NSMutableArray alloc] init];
    presetTexts = [[NSMutableArray alloc] init];
    glyphRects = [[NSMutableArray alloc] init];
    glyphCodes = [[NSMutableArray alloc] init];
    return self;
}

- (void)dealloc {
    [stylePillRects release];
    [stylePillFaces release];
    [presetRects release];
    [presetTexts release];
    [glyphRects release];
    [glyphCodes release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }

- (CGFloat)layoutHeaderCardForWidth:(CGFloat)w populateRects:(BOOL)populate {
    LFTypefaceFamily *fam = [controller selectedFamily];
    if (populate) {
        [stylePillRects removeAllObjects];
        [stylePillFaces removeAllObjects];
    }
    if (!fam) return 120.0;

    CGFloat pad = 20.0;
    CGFloat cardW = w - pad * 2.0;
    CGFloat x = pad + 18.0;
    CGFloat y = pad + 64.0;
    CGFloat maxX = pad + cardW - 18.0;

    for (LFTypefaceFace *face in [fam faces]) {
        NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(12.0, YES) forKey:NSFontAttributeName];
        CGFloat pw = ceil([[face style] sizeWithAttributes:attrs].width) + 22.0;
        if (x + pw > maxX && x > pad + 18.0) {
            x = pad + 18.0;
            y += 34.0;
        }
        if (populate) {
            [stylePillRects addObject:[NSValue valueWithRect:NSMakeRect(x, y, pw, 27.0)]];
            [stylePillFaces addObject:face];
        }
        x += pw + 8.0;
    }
    return (y - pad) + 42.0;
}

- (void)rebuildForWidth:(CGFloat)width {
    if (width < 460.0) width = 460.0;
    CGFloat pad = 20.0;
    CGFloat headerCardH = [self layoutHeaderCardForWidth:width populateRects:YES];
    LFPreviewMode mode = [controller previewMode];

    CGFloat totalH = pad + headerCardH + 16.0;
    if (mode == LFViewSpecimen) {
        totalH += 560.0;
    } else if (mode == LFViewWaterfall) {
        totalH += 640.0;
    } else if (mode == LFViewRepertoire) {
        totalH += 660.0;
    } else {
        totalH += 620.0;
    }

    CGFloat minH = [self superview] ? NSHeight([[self superview] bounds]) : 400.0;
    computedHeight = MAX(minH, totalH);
    NSRect cur = [self frame];
    if (fabs(NSWidth(cur) - width) > 0.5 || fabs(NSHeight(cur) - computedHeight) > 0.5) {
        [self setFrame:NSMakeRect(0, 0, width, computedHeight)];
    }
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    LMFill(b, kCanvasBg, 0);

    LFTypefaceFamily *fam = [controller selectedFamily];
    LFTypefaceFace *face = [controller selectedFace];
    if (!fam || !face) {
        LMLabel(@"Select a font family to preview", 28.0, 32.0, w - 56.0, 16.0, YES, kInk);
        LMLabel(@"Choose any family on the left or drop a .ttf / .otf file to install into your user font folder.",
                28.0, 60.0, w - 56.0, 13.0, NO, kMuted);
        return;
    }

    CGFloat pad = 20.0;
    CGFloat cardW = w - pad * 2.0;
    CGFloat headerCardH = [self layoutHeaderCardForWidth:w populateRects:YES];

    // 1. Selected Family Header Card
    NSRect hdrR = NSMakeRect(pad, pad, cardW, headerCardH);
    LMFill(hdrR, kWhite, 12.0);
    drawRoundedStroke(hdrR, 12.0, kHair, 1.0);

    LMLabel([fam name], pad + 18.0, pad + 15.0, cardW - 260.0, 20.0, YES, kInk);
    NSString *subline = [NSString stringWithFormat:@"%@ · %@ · %@ · %@",
        [face style], [face fontFormat], [face weightLabel], [face formattedFileSize]];
    LMLabel(subline, pad + 18.0, pad + 42.0, cardW - 260.0, 12.0, NO, kMuted);

    // Header Card Action Buttons (Favorite, Copy Name, Optional Remove User Font)
    BOOL isFav = [[controller catalog] isFavoriteFamily:[fam name]];
    BOOL canRm = [[controller catalog] canRemoveFace:face];

    CGFloat rightEdge = pad + cardW - 18.0;
    favButtonRect = NSMakeRect(rightEdge - 102.0, pad + 16.0, 102.0, 30.0);
    LMFill(favButtonRect, isFav ? kGoldSoft : kHeaderBg, 8.0);
    drawRoundedStroke(favButtonRect, 8.0, isFav ? 0xf0c975 : kHair, 1.0);
    drawStar(NSMinX(favButtonRect) + 17.0, NSMidY(favButtonRect), 5.6, isFav, isFav ? kGold : kMuted);
    LMLabel(isFav ? @"Favorited" : @"Favorite",
            NSMinX(favButtonRect) + 30.0, NSMinY(favButtonRect) + 7.0, 68.0, 12.0, YES, isFav ? kGold : kInk);

    copyNameRect = NSMakeRect(NSMinX(favButtonRect) - 96.0, pad + 16.0, 88.0, 30.0);
    LMFill(copyNameRect, kWhite, 8.0);
    drawRoundedStroke(copyNameRect, 8.0, kHair, 1.0);
    LMLabel(@"Copy Name", NSMinX(copyNameRect) + 11.0, NSMinY(copyNameRect) + 7.0, 72.0, 11.5, YES, kInk);

    removeButtonRect = NSZeroRect;
    if (canRm) {
        removeButtonRect = NSMakeRect(NSMinX(copyNameRect) - 108.0, pad + 16.0, 100.0, 30.0);
        LMFill(removeButtonRect, kRedSoft, 8.0);
        drawRoundedStroke(removeButtonRect, 8.0, 0xf2bfc6, 1.0);
        drawLFGlyph(LFGlyphTrash, NSMinX(removeButtonRect) + 8.0, NSMinY(removeButtonRect) + 7.0, kRed);
        LMLabel(@"Remove", NSMinX(removeButtonRect) + 28.0, NSMinY(removeButtonRect) + 7.0, 66.0, 11.5, YES, kRed);
    }

    // Style Selector Pills
    for (NSUInteger i = 0; i < [stylePillRects count]; i++) {
        NSRect pr = [[stylePillRects objectAtIndex:i] rectValue];
        LFTypefaceFace *pf = [stylePillFaces objectAtIndex:i];
        BOOL sel = (pf == face);
        LMFill(pr, sel ? kBlue : kHeaderBg, 13.5);
        if (!sel) drawRoundedStroke(pr, 13.5, kHair, 1.0);
        LMLabel([pf style], NSMinX(pr) + 11.0, NSMinY(pr) + 6.0, NSWidth(pr) - 20.0, 12.0, YES,
                sel ? kWhite : kInk);
    }

    // 2. Mode Content Area
    CGFloat contentY = pad + headerCardH + 16.0;
    LFPreviewMode mode = [controller previewMode];

    [presetRects removeAllObjects];
    [presetTexts removeAllObjects];
    [glyphRects removeAllObjects];
    [glyphCodes removeAllObjects];

    if (mode == LFViewSpecimen || mode == LFViewWaterfall) {
        // Reserve top bar inside the stage for custom text input + size slider (subview controls sit here)
        NSRect ctrlR = NSMakeRect(pad, contentY, cardW, 74.0);
        LMFill(ctrlR, kWhite, 12.0);
        drawRoundedStroke(ctrlR, 12.0, kHair, 1.0);

        NSString *sizeLbl = [NSString stringWithFormat:@"%d pt", (int)round([controller previewSize])];
        LMLabel(sizeLbl, pad + cardW - 58.0, contentY + 15.0, 48.0, 12.5, YES, kBlue);

        // Preset sample chips along bottom row of controls card
        static NSString *const pNames[4] = {@"Pangram", @"Alphabet", @"Editorial", @"Code"};
        static NSString *const pSamples[4] = {
            @"The quick brown fox jumps over the lazy dog. 0123456789",
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZ  abcdefghijklmnopqrstuvwxyz  0123456789",
            @"Typography is what language looks like — clear forms, balanced rhythm, quiet legibility.",
            @"const char *msg = \"LumenStep 0.32 -> Wayland [OK] != 0\";"
        };
        CGFloat px = pad + 14.0;
        CGFloat py = contentY + 46.0;
        LMLabel(@"Presets:", px, py + 3.0, 56.0, 11.0, YES, kMuted);
        px += 58.0;
        for (int i = 0; i < 4; i++) {
            NSDictionary *pa = [NSDictionary dictionaryWithObject:LMFont(11.0, YES) forKey:NSFontAttributeName];
            CGFloat pw = ceil([pNames[i] sizeWithAttributes:pa].width) + 18.0;
            NSRect pr = NSMakeRect(px, py, pw, 21.0);
            BOOL match = [[controller sampleText] isEqualToString:pSamples[i]];
            LMFill(pr, match ? kBlueSoft : kHeaderBg, 10.5);
            drawRoundedStroke(pr, 10.5, match ? kBlueBorder : kHair, 1.0);
            LMLabel(pNames[i], px + 9.0, py + 3.0, pw - 16.0, 11.0, YES,
                    match ? (LMIsDark() ? kWhite : kBlue) : kMuted);
            [presetRects addObject:[NSValue valueWithRect:pr]];
            [presetTexts addObject:pSamples[i]];
            px += pw + 8.0;
        }

        CGFloat bodyY = contentY + 88.0;
        NSString *sample = [[controller sampleText] length] ? [controller sampleText] : kDefaultPangram;

        if (mode == LFViewSpecimen) {
            CGFloat sz = [controller previewSize];
            NSFont *heroFont = [face appKitFontOfSize:sz];
            NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
            [ps setLineBreakMode:NSLineBreakByWordWrapping];
            [ps setLineSpacing:4.0];
            NSDictionary *heroAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                heroFont, NSFontAttributeName,
                LMColor(kInk), NSForegroundColorAttributeName,
                ps, NSParagraphStyleAttributeName, nil];

            CGFloat textW = cardW - 44.0;
            CGFloat heroTextH = MAX(72.0, MIN(240.0, measureWrappedHeight(sample, textW, heroAttrs)));
            NSRect heroCard = NSMakeRect(pad, bodyY, cardW, heroTextH + 54.0);
            LMFill(heroCard, kWhite, 12.0);
            drawRoundedStroke(heroCard, 12.0, kHair, 1.0);

            NSString *caption = [NSString stringWithFormat:@"%@ · %@ · %d pt",
                [face family], [face style], (int)round(sz)];
            LMLabel(caption, pad + 22.0, bodyY + 14.0, textW, 11.0, YES, kSubtle);
            [sample drawInRect:NSMakeRect(pad + 22.0, bodyY + 36.0, textW, heroTextH)
                withAttributes:heroAttrs];

            // Character & Numeral Strip Card
            CGFloat stripY = NSMaxY(heroCard) + 14.0;
            NSRect stripCard = NSMakeRect(pad, stripY, cardW, 146.0);
            LMFill(stripCard, kWhite, 12.0);
            drawRoundedStroke(stripCard, 12.0, kHair, 1.0);
            LMLabel(@"CHARACTER SET SPECIMEN", pad + 22.0, stripY + 14.0, textW, 10.5, YES, kSubtle);

            NSFont *specFont = [face appKitFontOfSize:19.0];
            NSDictionary *specAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                specFont, NSFontAttributeName,
                LMColor(kInk), NSForegroundColorAttributeName, nil];
            [@"A B C D E F G H I J K L M N O P Q R S T U V W X Y Z"
                drawInRect:NSMakeRect(pad + 22.0, stripY + 38.0, textW, 28.0) withAttributes:specAttrs];
            [@"a b c d e f g h i j k l m n o p q r s t u v w x y z"
                drawInRect:NSMakeRect(pad + 22.0, stripY + 72.0, textW, 28.0) withAttributes:specAttrs];
            [@"0 1 2 3 4 5 6 7 8 9   ! @ # $ % ^ & * ( ) — – … « »"
                drawInRect:NSMakeRect(pad + 22.0, stripY + 106.0, textW, 28.0) withAttributes:specAttrs];

            // Scale Pairing Card (Headline / Subhead / Body)
            CGFloat pairY = NSMaxY(stripCard) + 14.0;
            NSRect pairCard = NSMakeRect(pad, pairY, cardW, 144.0);
            LMFill(pairCard, kWhite, 12.0);
            drawRoundedStroke(pairCard, 12.0, kHair, 1.0);
            LMLabel(@"OPTICAL SCALE CHECK", pad + 22.0, pairY + 14.0, textW, 10.5, YES, kSubtle);

            static const CGFloat pairSizes[3] = {24.0, 16.0, 12.0};
            static NSString *const pairLabels[3] = {@"24 pt", @"16 pt", @"12 pt"};
            CGFloat pyRow = pairY + 38.0;
            for (int i = 0; i < 3; i++) {
                LMLabel(pairLabels[i], pad + 22.0, pyRow + 4.0, 44.0, 11.0, YES, kSubtle);
                NSFont *pf = [face appKitFontOfSize:pairSizes[i]];
                NSDictionary *pfa = [NSDictionary dictionaryWithObjectsAndKeys:
                    pf, NSFontAttributeName, LMColor(kInk), NSForegroundColorAttributeName, nil];
                NSString *fit = LMFit(sample, textW - 56.0, pfa);
                [fit drawInRect:NSMakeRect(pad + 72.0, pyRow, textW - 56.0, pairSizes[i] + 10.0) withAttributes:pfa];
                pyRow += pairSizes[i] + 14.0;
            }
        } else {
            // Waterfall mode
            static const CGFloat sizes[8] = {11.0, 13.0, 16.0, 20.0, 26.0, 34.0, 44.0, 56.0};
            NSRect wfCard = NSMakeRect(pad, bodyY, cardW, 470.0);
            LMFill(wfCard, kWhite, 12.0);
            drawRoundedStroke(wfCard, 12.0, kHair, 1.0);

            CGFloat wy = bodyY + 18.0;
            CGFloat availW = cardW - 92.0;
            for (int i = 0; i < 8; i++) {
                NSString *tag = [NSString stringWithFormat:@"%d pt", (int)sizes[i]];
                LMLabel(tag, pad + 18.0, wy + MAX(2.0, (sizes[i] - 12.0) * 0.25), 46.0, 11.0, YES, kSubtle);
                NSFont *wfFont = [face appKitFontOfSize:sizes[i]];
                NSDictionary *wfa = [NSDictionary dictionaryWithObjectsAndKeys:
                    wfFont, NSFontAttributeName, LMColor(kInk), NSForegroundColorAttributeName, nil];
                NSString *fit = LMFit(sample, availW, wfa);
                [fit drawInRect:NSMakeRect(pad + 72.0, wy, availW, sizes[i] + 14.0) withAttributes:wfa];
                wy += sizes[i] + 18.0;
                if (i < 7) {
                    LMLine(pad + 18.0, wy - 6.0, pad + cardW - 18.0, wy - 6.0, kHairSoft, 1.0);
                }
            }
        }
    } else if (mode == LFViewRepertoire) {
        // Glyph Repertoire + Enlarged Inspector
        unichar selGlyph = [controller inspectedGlyph];
        if (selGlyph == 0) selGlyph = 'A';

        NSRect inspR = NSMakeRect(pad, contentY, cardW, 112.0);
        LMFill(inspR, kWhite, 12.0);
        drawRoundedStroke(inspR, 12.0, kHair, 1.0);

        NSRect previewBox = NSMakeRect(pad + 18.0, contentY + 14.0, 84.0, 84.0);
        LMFill(previewBox, kHeaderBg, 10.0);
        drawRoundedStroke(previewBox, 10.0, kHair, 1.0);
        NSString *gStr = [NSString stringWithCharacters:&selGlyph length:1];
        NSFont *bigFont = [face appKitFontOfSize:50.0];
        NSDictionary *bigAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            bigFont, NSFontAttributeName, LMColor(kInk), NSForegroundColorAttributeName, nil];
        NSSize gs = [gStr sizeWithAttributes:bigAttrs];
        [gStr drawAtPoint:NSMakePoint(NSMidX(previewBox) - gs.width / 2.0,
                                      NSMidY(previewBox) - gs.height / 2.0 - 2.0)
           withAttributes:bigAttrs];

        LMLabel([NSString stringWithFormat:@"Unicode U+%04X", (unsigned)selGlyph],
                pad + 120.0, contentY + 24.0, 260.0, 16.0, YES, kInk);
        LMLabel([NSString stringWithFormat:@"Decimal %u · Rendered with %@ %@",
            (unsigned)selGlyph, [face family], [face style]],
                pad + 120.0, contentY + 50.0, cardW - 140.0, 12.5, NO, kMuted);
        LMLabel(@"Click any glyph cell below to inspect its outline and codepoint.",
                pad + 120.0, contentY + 74.0, cardW - 140.0, 11.5, NO, kSubtle);

        // Printable Basic Latin + Latin-1 Supplement symbols
        NSMutableArray *chars = [NSMutableArray array];
        for (unichar c = 0x0021; c <= 0x007E; c++) {
            [chars addObject:[NSNumber numberWithUnsignedShort:c]];
        }
        static const unichar extras[] = {
            0x00A1, 0x00A2, 0x00A3, 0x00A5, 0x00A7, 0x00A9, 0x00AB, 0x00AE,
            0x00B0, 0x00B1, 0x00B5, 0x00B6, 0x00B7, 0x00BB, 0x00BF, 0x00C6,
            0x00C9, 0x00D7, 0x00DF, 0x00E9, 0x00F7, 0x2013, 0x2014, 0x201C,
            0x201D, 0x2022, 0x2026, 0x20AC, 0x2190, 0x2192, 0x221E, 0x2260
        };
        for (size_t i = 0; i < sizeof(extras) / sizeof(extras[0]); i++) {
            [chars addObject:[NSNumber numberWithUnsignedShort:extras[i]]];
        }

        CGFloat gridY = contentY + 126.0;
        CGFloat cellSz = 42.0;
        CGFloat gap = 6.0;
        NSInteger cols = MAX(6, (NSInteger)floor((cardW - 36.0 + gap) / (cellSz + gap)));
        NSInteger rows = (NSInteger)ceil((double)[chars count] / (double)cols);
        CGFloat gridH = rows * (cellSz + gap) + 32.0;

        NSRect gridCard = NSMakeRect(pad, gridY, cardW, gridH);
        LMFill(gridCard, kWhite, 12.0);
        drawRoundedStroke(gridCard, 12.0, kHair, 1.0);

        NSFont *cellFont = [face appKitFontOfSize:20.0];
        for (NSUInteger i = 0; i < [chars count]; i++) {
            unichar ch = [[chars objectAtIndex:i] unsignedShortValue];
            NSInteger col = (NSInteger)(i % (NSUInteger)cols);
            NSInteger row = (NSInteger)(i / (NSUInteger)cols);
            NSRect cr = NSMakeRect(pad + 18.0 + col * (cellSz + gap),
                                   gridY + 16.0 + row * (cellSz + gap),
                                   cellSz, cellSz);
            BOOL sel = (ch == selGlyph);
            LMFill(cr, sel ? kBlueSoft : kHeaderBg, 8.0);
            drawRoundedStroke(cr, 8.0, sel ? kBlue : kHairSoft, sel ? 1.4 : 1.0);

            NSString *cs = [NSString stringWithCharacters:&ch length:1];
            NSDictionary *ca = [NSDictionary dictionaryWithObjectsAndKeys:
                cellFont, NSFontAttributeName,
                sel ? (LMIsDark() ? LMRawColor(0xffffff) : LMColor(kBlueDark)) : LMColorInk(), NSForegroundColorAttributeName, nil];
            NSSize ts = [cs sizeWithAttributes:ca];
            [cs drawAtPoint:NSMakePoint(NSMidX(cr) - ts.width / 2.0,
                                        NSMidY(cr) - ts.height / 2.0 - 1.0)
             withAttributes:ca];

            [glyphRects addObject:[NSValue valueWithRect:cr]];
            [glyphCodes addObject:[NSNumber numberWithUnsignedShort:ch]];
        }
    } else {
        // Info & Metadata Mode
        [face ensureMetadataLoaded];

        NSRect idCard = NSMakeRect(pad, contentY, cardW, 248.0);
        LMFill(idCard, kWhite, 12.0);
        drawRoundedStroke(idCard, 12.0, kHair, 1.0);
        LMLabel(@"FONT METADATA", pad + 18.0, contentY + 14.0, 200.0, 10.5, YES, kSubtle);

        NSString *scopeText = [face isUserInstalled] ? @"User Installed (~/.local/share/fonts)" : @"System (Read-Only)";
        NSString *glyphText = ([face glyphCount] > 0)
            ? [NSString stringWithFormat:@"%ld codepoints", (long)[face glyphCount]]
            : @"—";

        NSArray *keys = [NSArray arrayWithObjects:
            @"Family", @"Style", @"Full Name", @"PostScript Name",
            @"Format", @"Weight / Slant", @"Spacing", @"Foundry",
            @"Version", @"Glyph Coverage", @"Scope", @"File Size", nil];
        NSArray *vals = [NSArray arrayWithObjects:
            [face family] ?: @"—",
            [face style] ?: @"—",
            [face fullName] ?: @"—",
            [[face postscriptName] length] ? [face postscriptName] : @"—",
            [face fontFormat],
            [NSString stringWithFormat:@"%@ (%ld) · %@", [face weightLabel], (long)[face weight], [face slantLabel]],
            [face spacingLabel],
            [face foundry],
            [face versionString],
            glyphText,
            scopeText,
            [face formattedFileSize], nil];

        CGFloat colW = (cardW - 52.0) / 2.0;
        for (NSUInteger i = 0; i < [keys count]; i++) {
            NSUInteger col = i % 2;
            NSUInteger row = i / 2;
            CGFloat rx = pad + 18.0 + col * (colW + 16.0);
            CGFloat ry = contentY + 40.0 + row * 33.0;
            LMLabel([keys objectAtIndex:i], rx, ry, 114.0, 11.5, YES, kMuted);
            LMLabel([vals objectAtIndex:i], rx + 116.0, ry, colW - 118.0, 12.0, NO, kInk);
            if (row < 5) {
                LMLine(rx, ry + 24.0, rx + colW, ry + 24.0, kHairSoft, 1.0);
            }
        }

        // File Path + Languages Card
        CGFloat locY = NSMaxY(idCard) + 14.0;
        NSRect locCard = NSMakeRect(pad, locY, cardW, 148.0);
        LMFill(locCard, kWhite, 12.0);
        drawRoundedStroke(locCard, 12.0, kHair, 1.0);
        LMLabel(@"FILE LOCATION & LANGUAGES", pad + 18.0, locY + 14.0, 260.0, 10.5, YES, kSubtle);

        NSRect pathBox = NSMakeRect(pad + 18.0, locY + 38.0, cardW - 36.0, 30.0);
        LMFill(pathBox, kHeaderBg, 7.0);
        drawRoundedStroke(pathBox, 7.0, kHair, 1.0);
        LMLabel([[face filePath] length] ? [face filePath] : @"Resolved via NSFontManager",
                NSMinX(pathBox) + 10.0, NSMinY(pathBox) + 7.0, NSWidth(pathBox) - 20.0, 11.5, NO, kInk);

        NSArray *langs = [face languages];
        NSString *langSummary = [langs count] > 0
            ? [NSString stringWithFormat:@"%lu supported locales:", (unsigned long)[langs count]]
            : @"Language metadata unavailable";
        LMLabel(langSummary, pad + 18.0, locY + 80.0, 260.0, 11.5, YES, kMuted);

        CGFloat lx = pad + 18.0;
        CGFloat ly = locY + 104.0;
        NSUInteger maxChips = MIN((NSUInteger)14, [langs count]);
        for (NSUInteger i = 0; i < maxChips; i++) {
            NSString *lc = [langs objectAtIndex:i];
            if (lx + 46.0 > pad + cardW - 24.0) break;
            drawBadgePill(lc, lx, ly, kBlueSoft, kBlueDark, 10.5);
            NSDictionary *la = [NSDictionary dictionaryWithObject:LMFont(10.5, YES) forKey:NSFontAttributeName];
            lx += ceil([lc sizeWithAttributes:la].width) + 20.0;
        }
        if ([langs count] > maxChips) {
            LMLabel([NSString stringWithFormat:@"+%lu more", (unsigned long)([langs count] - maxChips)],
                    lx + 4.0, ly + 3.0, 80.0, 11.0, NO, kMuted);
        }

        // Licensing & Designer Card (from SFNT name table)
        CGFloat licY = NSMaxY(locCard) + 14.0;
        NSRect licCard = NSMakeRect(pad, licY, cardW, 176.0);
        LMFill(licCard, kWhite, 12.0);
        drawRoundedStroke(licCard, 12.0, kHair, 1.0);
        LMLabel(@"ATTRIBUTION & LICENSE NOTICE", pad + 18.0, licY + 14.0, 260.0, 10.5, YES, kSubtle);

        NSString *designerStr = [[face designer] length] ? [face designer] :
            ([[face manufacturer] length] ? [face manufacturer] : @"Not embedded in SFNT name table");
        LMLabel(@"Designer / Foundry:", pad + 18.0, licY + 40.0, 130.0, 11.5, YES, kMuted);
        LMLabel(designerStr, pad + 150.0, licY + 40.0, cardW - 170.0, 12.0, NO, kInk);

        NSString *notice = [[face copyrightNotice] length] ? [face copyrightNotice] :
            ([[face licenseInfo] length] ? [face licenseInfo] : @"No embedded copyright or license string in this font file.");
        NSMutableParagraphStyle *nps = [[[NSMutableParagraphStyle alloc] init] autorelease];
        [nps setLineBreakMode:NSLineBreakByWordWrapping];
        [nps setLineSpacing:2.5];
        NSDictionary *na = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(11.5, NO), NSFontAttributeName,
            LMColor(kMuted), NSForegroundColorAttributeName,
            nps, NSParagraphStyleAttributeName, nil];
        [notice drawInRect:NSMakeRect(pad + 18.0, licY + 68.0, cardW - 36.0, 94.0) withAttributes:na];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];

    if (NSPointInRect(p, favButtonRect)) {
        [controller toggleFavoriteForFamily:[controller selectedFamily]];
        return;
    }
    if (NSPointInRect(p, copyNameRect)) {
        [controller copySelectedFontName:self];
        return;
    }
    if (!NSIsEmptyRect(removeButtonRect) && NSPointInRect(p, removeButtonRect)) {
        [controller removeSelectedUserFont:self];
        return;
    }
    for (NSUInteger i = 0; i < [stylePillRects count]; i++) {
        if (NSPointInRect(p, [[stylePillRects objectAtIndex:i] rectValue])) {
            [controller selectFace:[stylePillFaces objectAtIndex:i]];
            return;
        }
    }
    for (NSUInteger i = 0; i < [presetRects count]; i++) {
        if (NSPointInRect(p, [[presetRects objectAtIndex:i] rectValue])) {
            [controller setSamplePreset:[presetTexts objectAtIndex:i]];
            return;
        }
    }
    for (NSUInteger i = 0; i < [glyphRects count]; i++) {
        if (NSPointInRect(p, [[glyphRects objectAtIndex:i] rectValue])) {
            [controller setInspectedGlyph:[[glyphCodes objectAtIndex:i] unsignedShortValue]];
            return;
        }
    }
    [super mouseDown:event];
}

@end

// ============================================================================
// LFFontsController
// ============================================================================

@interface LFFontsController (Private)
- (void)applyFilterAndPreserveSelection;
- (void)applyAppearanceColors;
@end

@implementation LFFontsController

- (id)init {
    self = [super init];
    if (!self) return nil;
    activeCollection = LFCollectionAll;
    previewMode = LFViewSpecimen;
    searchQuery = [@"" copy];
    sampleText = [kDefaultPangram copy];
    previewSize = 32.0;
    inspectedGlyph = 'A';
    filteredFamilies = [[NSArray alloc] init];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [fieldEditor release];
    [catalog release];
    [window release];
    [searchQuery release];
    [sampleText release];
    [filteredFamilies release];
    [selectedFamily release];
    [selectedFace release];
    [bannerText release];
    [startupFamily release];
    [startupView release];
    [startupInstallPath release];
    [super dealloc];
}

- (void)parseLaunchArguments {
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    for (NSUInteger i = 1; i + 1 < [args count]; i++) {
        NSString *arg = [args objectAtIndex:i];
        NSString *val = [args objectAtIndex:i + 1];
        if ([arg isEqualToString:@"-SelectFamily"]) {
            [startupFamily release];
            startupFamily = [val copy];
            i++;
        } else if ([arg isEqualToString:@"-View"]) {
            [startupView release];
            startupView = [[val lowercaseString] copy];
            i++;
        } else if ([arg isEqualToString:@"-InstallFont"]) {
            [startupInstallPath release];
            startupInstallPath = [val copy];
            i++;
        } else if ([arg isEqualToString:@"-SampleText"]) {
            [sampleText release];
            sampleText = [val copy];
            i++;
        }
    }
}

- (void)loadLumenTheme {
    GSTheme *current = [GSTheme theme];
    if (current && [NSStringFromClass([current class]) isEqualToString:@"LumenTheme"]) {
        return;
    }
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
            [GSTheme setTheme:t];
            break;
        }
    }
}

- (NSMenuItem *)addMenuItem:(NSMenu *)menu
                      title:(NSString *)title
                     action:(SEL)action
                     target:(id)target
                        key:(NSString *)key {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:key ?: @""];
    if (target) [item setTarget:target];
    return item;
}

- (void)installMainMenu {
    NSMenu *mainMenu = [[[NSMenu alloc] initWithTitle:@"Fonts"] autorelease];

    NSMenu *appMenu = [[[NSMenu alloc] initWithTitle:@"Fonts"] autorelease];
    [[mainMenu addItemWithTitle:@"Fonts" action:NULL keyEquivalent:@""] setSubmenu:appMenu];
    [self addMenuItem:appMenu title:@"Install Font…" action:@selector(openInstallPanel:) target:self key:@"i"];
    [self addMenuItem:appMenu title:@"Refresh Catalog" action:@selector(refreshCatalog:) target:self key:@"r"];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:appMenu title:@"Quit Fonts" action:@selector(terminate:) target:NSApp key:@"q"];

    NSMenu *editMenu = [[[NSMenu alloc] initWithTitle:@"Edit"] autorelease];
    [[mainMenu addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""] setSubmenu:editMenu];
    [self addMenuItem:editMenu title:@"Find Font…" action:@selector(focusSearch:) target:self key:@"f"];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:editMenu title:@"Copy Font Name" action:@selector(copySelectedFontName:) target:self key:@""];
    [self addMenuItem:editMenu title:@"Copy Specimen Text" action:@selector(copySpecimenText:) target:self key:@""];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];

    NSMenu *viewMenu = [[[NSMenu alloc] initWithTitle:@"View"] autorelease];
    [[mainMenu addItemWithTitle:@"View" action:NULL keyEquivalent:@""] setSubmenu:viewMenu];
    NSMenuItem *m1 = [self addMenuItem:viewMenu title:@"Specimen" action:@selector(menuSelectMode:) target:self key:@"1"];
    [m1 setTag:LFViewSpecimen];
    NSMenuItem *m2 = [self addMenuItem:viewMenu title:@"Waterfall" action:@selector(menuSelectMode:) target:self key:@"2"];
    [m2 setTag:LFViewWaterfall];
    NSMenuItem *m3 = [self addMenuItem:viewMenu title:@"Glyph Repertoire" action:@selector(menuSelectMode:) target:self key:@"3"];
    [m3 setTag:LFViewRepertoire];
    NSMenuItem *m4 = [self addMenuItem:viewMenu title:@"Info & Metadata" action:@selector(menuSelectMode:) target:self key:@"4"];
    [m4 setTag:LFViewMetadata];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    [self addMenuItem:viewMenu title:@"Increase Preview Size" action:@selector(menuZoomIn:) target:self key:@"+"];
    [self addMenuItem:viewMenu title:@"Decrease Preview Size" action:@selector(menuZoomOut:) target:self key:@"-"];
    [self addMenuItem:viewMenu title:@"Reset Preview Size" action:@selector(resetPreviewSize:) target:self key:@"0"];

    NSMenu *colMenu = [[[NSMenu alloc] initWithTitle:@"Collections"] autorelease];
    [[mainMenu addItemWithTitle:@"Collections" action:NULL keyEquivalent:@""] setSubmenu:colMenu];
    static NSString *const colTitles[7] = {
        @"All Fonts", @"Favorites", @"User Installed",
        @"Sans-Serif", @"Serif", @"Monospace", @"Display"
    };
    for (int i = 0; i < 7; i++) {
        NSMenuItem *ci = [self addMenuItem:colMenu title:colTitles[i] action:@selector(menuSelectCollection:) target:self key:@""];
        [ci setTag:i];
    }

    [NSApp setMainMenu:mainMenu];
}

- (void)startApplication {
    [self parseLaunchArguments];
    [self loadLumenTheme];
    if (getenv("LUMEN_DESKTOP") || getenv("LUMEN_FONTS_MENU")) {
        [self installMainMenu];
    }

    catalog = [[LFFontCatalog alloc] init];

    NSRect frame = NSMakeRect(0, 0, 1140, 720);
    LFFontsWindow *w = [[LFFontsWindow alloc] initWithContentRect:frame
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
          backing:NSBackingStoreBuffered
            defer:NO];
    [w setLFController:self];
    [w setDelegate:(id)self];
    [w setReleasedWhenClosed:NO];
    [w setMinSize:NSMakeSize(920, 580)];
    [w setTitle:@"Fonts"];
    window = w;

    fieldEditor = [[LFFieldEditor alloc] initWithFrame:NSZeroRect];
    [fieldEditor setFieldEditor:YES];

    surface = [[[LFFontsSurfaceView alloc] initWithFrame:frame controller:self] autorelease];
    [window setContentView:surface];

    // Header Search Field
    searchField = [[[NSSearchField alloc] initWithFrame:NSMakeRect(220, 14, 240, 30)] autorelease];
    LFSearchFieldCell *sfCell = [[[LFSearchFieldCell alloc] initTextCell:@""] autorelease];
    [sfCell setEditable:YES];
    [sfCell setSelectable:YES];
    [sfCell setScrollable:YES];
    [sfCell setBezeled:YES];
    [sfCell setBezelStyle:NSTextFieldRoundedBezel];
    [sfCell setLFPlaceholder:@"Search fonts…"];
    [searchField setCell:sfCell];
    [searchField setFont:LMFont(12.5, NO)];
    [searchField setTarget:self];
    [searchField setAction:@selector(searchSubmitted:)];
    [surface addSubview:searchField];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(controlTextChanged:)
                                                 name:NSControlTextDidChangeNotification
                                               object:searchField];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(controlTextBeganEditing:)
                                                 name:NSControlTextDidBeginEditingNotification
                                               object:searchField];

    // Middle Family ScrollView
    familyScroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(kSidebarW, 93, kFamilyListW - 1, 620)] autorelease];
    [familyScroll setBorderType:NSNoBorder];
    [familyScroll setHasVerticalScroller:YES];
    [familyScroll setHasHorizontalScroller:NO];
    [familyScroll setAutohidesScrollers:NO];
    [familyScroll setDrawsBackground:YES];
    [familyScroll setBackgroundColor:LMColorSurfaceBg()];
    [[familyScroll contentView] setDrawsBackground:YES];
    [[familyScroll contentView] setBackgroundColor:LMColorSurfaceBg()];
    familyListView = [[[LFFamilyListView alloc] initWithFrame:NSMakeRect(0, 0, kFamilyListW - 17, 620) controller:self] autorelease];
    [familyScroll setDocumentView:familyListView];
    [surface addSubview:familyScroll];

    // Right Stage ScrollView
    stageScroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(kSidebarW + kFamilyListW, 59, 680, 660)] autorelease];
    [stageScroll setBorderType:NSNoBorder];
    [stageScroll setHasVerticalScroller:YES];
    [stageScroll setHasHorizontalScroller:NO];
    [stageScroll setAutohidesScrollers:NO];
    [stageScroll setDrawsBackground:YES];
    [stageScroll setBackgroundColor:LMColorWindowBg()];
    [[stageScroll contentView] setDrawsBackground:YES];
    [[stageScroll contentView] setBackgroundColor:LMColorWindowBg()];
    stageView = [[[LFStageView alloc] initWithFrame:NSMakeRect(0, 0, 664, 660) controller:self] autorelease];
    [stageScroll setDocumentView:stageView];
    [surface addSubview:stageScroll];

    // Stage interactive preview controls (embedded in stageView)
    sampleField = [[[NSTextField alloc] initWithFrame:NSMakeRect(34, 150, 360, 28)] autorelease];
    [sampleField setBezeled:YES];
    [sampleField setDrawsBackground:YES];
    [sampleField setFont:LMFont(12.5, NO)];
    [sampleField setStringValue:sampleText];
    [[sampleField cell] setPlaceholderString:@"Type custom preview text…"];
    [stageView addSubview:sampleField];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(controlTextChanged:)
                                                 name:NSControlTextDidChangeNotification
                                               object:sampleField];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(controlTextBeganEditing:)
                                                 name:NSControlTextDidBeginEditingNotification
                                               object:sampleField];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(appearanceChanged:)
                                                 name:LMAppearanceDidChangeNotification
                                               object:nil];

    sizeSlider = [[[NSSlider alloc] initWithFrame:NSMakeRect(410, 154, 140, 22)] autorelease];
    [sizeSlider setMinValue:12.0];
    [sizeSlider setMaxValue:68.0];
    [sizeSlider setDoubleValue:previewSize];
    [sizeSlider setContinuous:YES];
    [sizeSlider setTarget:self];
    [sizeSlider setAction:@selector(sizeSliderChanged:)];
    [stageView addSubview:sizeSlider];

    // Attach unified desktop header below our subviews
    if (LMHeaderClass()) {
        [LMHeaderClass() attachTo:surface title:@"Fonts" menuX:164];
    }

    if ([startupView isEqualToString:@"waterfall"]) previewMode = LFViewWaterfall;
    else if ([startupView isEqualToString:@"repertoire"] || [startupView isEqualToString:@"glyphs"]) previewMode = LFViewRepertoire;
    else if ([startupView isEqualToString:@"info"] || [startupView isEqualToString:@"metadata"]) previewMode = LFViewMetadata;

    [self applyFilterAndPreserveSelection];

    if ([startupFamily length]) {
        [self selectFamilyNamed:startupFamily];
    } else {
        // Prefer Inter or DejaVu Sans as a crisp initial selection if present
        [self selectFamilyNamed:@"Inter"];
        if (!selectedFamily) [self selectFamilyNamed:@"DejaVu Sans"];
    }

    [self applyAppearanceColors];
    [self layoutMainWindow];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];

    NSLog(@"LumenFonts: ready families=%lu faces=%lu selected=%@",
          (unsigned long)[[catalog allFamilies] count],
          (unsigned long)[catalog totalFaceCount],
          [selectedFamily name] ?: @"none");

    if ([startupInstallPath length]) {
        [self installFontFromPath:startupInstallPath];
    }
}

- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    NSString *ext = [[filename pathExtension] lowercaseString];
    if ([ext isEqualToString:@"ttf"] || [ext isEqualToString:@"otf"] || [ext isEqualToString:@"ttc"]) {
        [self installFontFromPath:filename];
        return YES;
    }
    return NO;
}

- (void)layoutMainWindow {
    if (!surface || !searchField || !familyScroll || !stageScroll || !familyListView || !stageView) return;
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    CGFloat hh = lfHeaderHeight();

    CGFloat leftMin = LMHeaderClass() ? 196.0 : 126.0;
    CGFloat rightEdge = w - 146.0 - 304.0 - 20.0;
    CGFloat searchW = MAX(150.0, MIN(270.0, rightEdge - leftMin));
    CGFloat searchX = MAX(leftMin, rightEdge - searchW);
    [searchField setFrame:NSMakeRect(searchX, floor((hh - 30.0) / 2.0), searchW, 30.0)];

    [familyScroll setFrame:NSMakeRect(kSidebarW, hh + 34.0, kFamilyListW - 1.0, MAX(120.0, h - hh - 34.0))];
    [familyListView syncHeightForWidth:MAX(180.0, NSWidth([familyScroll bounds]) - 16.0)];

    CGFloat stageTop = hh + ([bannerText length] ? kBannerH : 0.0);
    [stageScroll setFrame:NSMakeRect(kSidebarW + kFamilyListW, stageTop,
                                     MAX(320.0, w - kSidebarW - kFamilyListW),
                                     MAX(120.0, h - stageTop))];

    CGFloat stageW = MAX(440.0, NSWidth([stageScroll bounds]) - 16.0);
    [stageView rebuildForWidth:stageW];

    // Position embedded sample text field & size slider inside the stage controls card
    BOOL showControls = (previewMode == LFViewSpecimen || previewMode == LFViewWaterfall) && (selectedFamily != nil);
    [sampleField setHidden:!showControls];
    [sizeSlider setHidden:!showControls];
    if (showControls) {
        CGFloat pad = 20.0;
        CGFloat cardW = stageW - pad * 2.0;
        CGFloat hdrH = [stageView layoutHeaderCardForWidth:stageW populateRects:NO];
        CGFloat ctrlY = pad + hdrH + 16.0;
        CGFloat sliderW = 132.0;
        CGFloat sliderX = pad + cardW - 64.0 - sliderW;
        [sampleField setFrame:NSMakeRect(pad + 14.0, ctrlY + 10.0, MAX(160.0, sliderX - (pad + 28.0)), 28.0)];
        [sizeSlider setFrame:NSMakeRect(sliderX, ctrlY + 13.0, sliderW, 22.0)];
    }

    [surface setNeedsDisplay:YES];
}

// ============================================================================
// Accessors & State Mutations
// ============================================================================

- (LFFontCatalog *)catalog { return catalog; }
- (NSArray *)filteredFamilies { return filteredFamilies; }
- (LFCollection)activeCollection { return activeCollection; }
- (LFPreviewMode)previewMode { return previewMode; }
- (LFTypefaceFamily *)selectedFamily { return selectedFamily; }
- (LFTypefaceFace *)selectedFace { return selectedFace; }
- (NSString *)sampleText { return sampleText; }
- (CGFloat)previewSize { return previewSize; }
- (unichar)inspectedGlyph { return inspectedGlyph; }
- (NSString *)bannerText { return bannerText; }
- (BOOL)bannerIsError { return bannerIsError; }

- (void)setBanner:(NSString *)text isError:(BOOL)isError {
    [bannerText release];
    bannerText = [text copy];
    bannerIsError = isError;
    [self layoutMainWindow];
}

- (void)applyFilterAndPreserveSelection {
    NSString *prevName = [[selectedFamily name] copy];
    NSString *prevStyle = [[selectedFace style] copy];

    NSArray *next = [catalog familiesInCollection:activeCollection matchingQuery:searchQuery];
    [filteredFamilies release];
    filteredFamilies = [next retain];

    LFTypefaceFamily *matchedFam = nil;
    for (LFTypefaceFamily *fam in filteredFamilies) {
        if (prevName && [[fam name] isEqualToString:prevName]) {
            matchedFam = fam;
            break;
        }
    }
    if (!matchedFam && [filteredFamilies count] > 0) {
        matchedFam = [filteredFamilies objectAtIndex:0];
    }

    [selectedFamily release];
    selectedFamily = [matchedFam retain];

    LFTypefaceFace *matchedFace = nil;
    if (selectedFamily) {
        for (LFTypefaceFace *f in [selectedFamily faces]) {
            if (prevStyle && [[f style] isEqualToString:prevStyle]) {
                matchedFace = f;
                break;
            }
        }
        if (!matchedFace) matchedFace = [selectedFamily defaultFace];
    }
    [selectedFace release];
    selectedFace = [matchedFace retain];

    [prevName release];
    [prevStyle release];

    [self layoutMainWindow];
}

- (void)selectCollection:(LFCollection)collection {
    activeCollection = collection;
    [self applyFilterAndPreserveSelection];
    NSLog(@"LumenFonts: collection=%d matches=%lu", (int)collection, (unsigned long)[filteredFamilies count]);
}

- (void)selectPreviewMode:(LFPreviewMode)mode {
    previewMode = mode;
    [self layoutMainWindow];
    NSLog(@"LumenFonts: mode=%d family=%@", (int)mode, [selectedFamily name] ?: @"none");
}

- (void)selectFamily:(LFTypefaceFamily *)family {
    if (!family) return;
    [selectedFamily release];
    selectedFamily = [family retain];
    [selectedFace release];
    selectedFace = [[family defaultFace] retain];
    [self layoutMainWindow];
    [familyListView setNeedsDisplay:YES];
    NSLog(@"LumenFonts: selected family=%@ style=%@", [selectedFamily name], [selectedFace style]);
}

- (void)selectFamilyNamed:(NSString *)familyName {
    if (![familyName length]) return;
    for (LFTypefaceFamily *fam in filteredFamilies) {
        if ([[fam name] caseInsensitiveCompare:familyName] == NSOrderedSame) {
            [self selectFamily:fam];
            return;
        }
    }
}

- (void)selectFace:(LFTypefaceFace *)face {
    if (!face) return;
    [selectedFace release];
    selectedFace = [face retain];
    [self layoutMainWindow];
    NSLog(@"LumenFonts: selected style=%@ (%@)", [face style], [face postscriptName]);
}

- (void)toggleFavoriteForFamily:(LFTypefaceFamily *)family {
    if (!family) return;
    BOOL nowFav = [catalog toggleFavoriteFamily:[family name]];
    NSLog(@"LumenFonts: favorite family=%@ state=%@", [family name], nowFav ? @"YES" : @"NO");
    if (activeCollection == LFCollectionFavorites && !nowFav) {
        [self applyFilterAndPreserveSelection];
    } else {
        [surface setNeedsDisplay:YES];
        [familyListView setNeedsDisplay:YES];
        [stageView setNeedsDisplay:YES];
    }
}

- (void)setSamplePreset:(NSString *)text {
    if (!text) return;
    [sampleText release];
    sampleText = [text copy];
    [sampleField setStringValue:sampleText];
    [stageView setNeedsDisplay:YES];
    NSLog(@"LumenFonts: sample preset updated len=%lu", (unsigned long)[sampleText length]);
}

- (void)setInspectedGlyph:(unichar)ch {
    inspectedGlyph = ch;
    [stageView setNeedsDisplay:YES];
}

- (void)adjustPreviewSizeBy:(CGFloat)delta {
    previewSize = MAX(12.0, MIN(68.0, previewSize + delta));
    [sizeSlider setDoubleValue:previewSize];
    [stageView setNeedsDisplay:YES];
}

- (void)resetPreviewSize:(id)sender {
    previewSize = 32.0;
    [sizeSlider setDoubleValue:previewSize];
    [stageView setNeedsDisplay:YES];
}

- (void)selectRelativeFamily:(NSInteger)delta {
    if ([filteredFamilies count] == 0) return;
    NSUInteger idx = selectedFamily ? [filteredFamilies indexOfObject:selectedFamily] : 0;
    if (idx == NSNotFound) idx = 0;
    NSInteger next = (NSInteger)idx + delta;
    if (next < 0) next = 0;
    if (next >= (NSInteger)[filteredFamilies count]) next = (NSInteger)[filteredFamilies count] - 1;
    [self selectFamily:[filteredFamilies objectAtIndex:(NSUInteger)next]];
    [familyListView scrollRectToVisible:NSMakeRect(0, next * kFamilyRowH, 10, kFamilyRowH)];
}

// ============================================================================
// Actions & Notifications
// ============================================================================

- (void)applyAppearanceColors {
    NSColor *ink = LMColorInk();
    NSColor *surfaceBg = LMColorSurfaceBg();
    NSColor *windowBg = LMColorWindowBg();

    if (searchField) {
        [searchField setDrawsBackground:YES];
        [searchField setBackgroundColor:surfaceBg];
        [searchField setTextColor:ink];
        [searchField setNeedsDisplay:YES];
    }
    if (sampleField) {
        [sampleField setDrawsBackground:YES];
        [sampleField setBackgroundColor:surfaceBg];
        [sampleField setTextColor:ink];
        [sampleField setNeedsDisplay:YES];
    }
    if (fieldEditor) {
        [(LFFieldEditor *)fieldEditor applyThemeColors];
    }
    NSText *ed = [sampleField currentEditor] ?: [searchField currentEditor];
    if ([ed isKindOfClass:[NSTextView class]]) {
        NSTextView *tv = (NSTextView *)ed;
        [tv setDrawsBackground:YES];
        [tv setBackgroundColor:surfaceBg];
        [tv setTextColor:ink];
        [tv setInsertionPointColor:ink];
        [tv setNeedsDisplay:YES];
    }
    if (familyScroll) {
        [familyScroll setBackgroundColor:surfaceBg];
        [[familyScroll contentView] setBackgroundColor:surfaceBg];
    }
    if (stageScroll) {
        [stageScroll setBackgroundColor:windowBg];
        [[stageScroll contentView] setBackgroundColor:windowBg];
    }
    [surface setNeedsDisplay:YES];
    [familyListView setNeedsDisplay:YES];
    [stageView setNeedsDisplay:YES];
    [window setViewsNeedDisplay:YES];
}

- (void)appearanceChanged:(NSNotification *)note {
    [self applyAppearanceColors];
}

- (id)windowWillReturnFieldEditor:(NSWindow *)sender toObject:(id)anObject {
    if (anObject == searchField || anObject == sampleField) {
        LFFieldEditor *ed = (LFFieldEditor *)fieldEditor;
        [ed setFont:LMFont(12.5, NO)];
        [ed setPlaceholderText:(anObject == searchField) ? @"Search fonts…" : @"Type custom preview text…"];
        [ed applyThemeColors];
        return ed;
    }
    return nil;
}

- (void)controlTextBeganEditing:(NSNotification *)note {
    id obj = [note object];
    NSText *ed = [obj respondsToSelector:@selector(currentEditor)] ? [obj currentEditor] : nil;
    if ([ed isKindOfClass:[NSTextView class]]) {
        NSTextView *tv = (NSTextView *)ed;
        [tv setDrawsBackground:YES];
        [tv setBackgroundColor:LMColorSurfaceBg()];
        [tv setTextColor:LMColorInk()];
        [tv setInsertionPointColor:LMColorInk()];
        [tv setNeedsDisplay:YES];
    }
}

- (void)controlTextChanged:(NSNotification *)note {
    id obj = [note object];
    if (obj == searchField) {
        [searchQuery release];
        searchQuery = [[searchField stringValue] copy];
        [self applyFilterAndPreserveSelection];
        NSLog(@"LumenFonts: search='%@' matches=%lu", searchQuery, (unsigned long)[filteredFamilies count]);
    } else if (obj == sampleField) {
        [sampleText release];
        sampleText = [[sampleField stringValue] copy];
        [stageView setNeedsDisplay:YES];
    }
}

- (void)searchSubmitted:(id)sender {
    [searchQuery release];
    searchQuery = [[searchField stringValue] copy];
    [self applyFilterAndPreserveSelection];
}

- (void)sizeSliderChanged:(id)sender {
    previewSize = [sizeSlider doubleValue];
    [stageView setNeedsDisplay:YES];
}

- (void)menuSelectMode:(NSMenuItem *)sender {
    [self selectPreviewMode:(LFPreviewMode)[sender tag]];
}

- (void)menuSelectCollection:(NSMenuItem *)sender {
    [self selectCollection:(LFCollection)[sender tag]];
}

- (void)menuZoomIn:(id)sender { [self adjustPreviewSizeBy:4.0]; }
- (void)menuZoomOut:(id)sender { [self adjustPreviewSizeBy:-4.0]; }

- (void)focusSearch:(id)sender {
    [window makeFirstResponder:searchField];
}

- (void)copySelectedFontName:(id)sender {
    if (!selectedFace) return;
    NSString *name = [selectedFace fullName] ?: [selectedFamily name];
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:name forType:NSStringPboardType];
    [self setBanner:[NSString stringWithFormat:@"Copied \"%@\" to clipboard.", name] isError:NO];
}

- (void)copySpecimenText:(id)sender {
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [pb setString:sampleText ?: kDefaultPangram forType:NSStringPboardType];
    [self setBanner:@"Copied specimen preview text to clipboard." isError:NO];
}

- (void)openInstallPanel:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Install User Font (.ttf, .otf, .ttc)"];
    [panel setPrompt:@"Install"];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    NSInteger res = [panel runModalForTypes:[NSArray arrayWithObjects:@"ttf", @"otf", @"ttc", nil]];
    if (res == NSOKButton && [[panel filename] length]) {
        [self installFontFromPath:[panel filename]];
    }
}

- (void)installFontFromPath:(NSString *)path {
    NSString *famName = nil;
    NSString *destPath = nil;
    NSString *err = nil;
    if ([catalog installFontFileAtPath:path installedFamily:&famName installedPath:&destPath error:&err]) {
        activeCollection = LFCollectionAll;
        [searchQuery release];
        searchQuery = [@"" copy];
        [searchField setStringValue:@""];
        [self applyFilterAndPreserveSelection];
        if ([famName length]) {
            [self selectFamilyNamed:famName];
            if (selectedFamily && [destPath length]) {
                for (LFTypefaceFace *f in [selectedFamily faces]) {
                    if ([[f filePath] isEqualToString:destPath]) {
                        [self selectFace:f];
                        break;
                    }
                }
            }
        }
        NSString *msg = [NSString stringWithFormat:@"Installed \"%@\" for current user (%@).",
            famName ?: [destPath lastPathComponent], [destPath lastPathComponent]];
        [self setBanner:msg isError:NO];
        NSLog(@"LumenFonts: installed family=%@ dest=%@", famName, destPath);
    } else {
        [self setBanner:err ?: @"Failed to install font." isError:YES];
        NSLog(@"LumenFonts: install rejected path=%@ reason=%@", path, err);
    }
}

- (void)removeSelectedUserFont:(id)sender {
    if (!selectedFace) return;
    NSString *removedName = [[[selectedFace fullName] copy] autorelease];
    NSString *err = nil;
    if ([catalog removeUserFontFace:selectedFace error:&err]) {
        [self applyFilterAndPreserveSelection];
        [self setBanner:[NSString stringWithFormat:@"Removed user font \"%@\".", removedName] isError:NO];
        NSLog(@"LumenFonts: removed user font=%@", removedName);
    } else {
        [self setBanner:err ?: @"Could not remove font." isError:YES];
        NSLog(@"LumenFonts: remove rejected reason=%@", err);
    }
}

- (void)refreshCatalog:(id)sender {
    [catalog reloadCatalog];
    [self applyFilterAndPreserveSelection];
    [self setBanner:[NSString stringWithFormat:@"Refreshed catalog (%lu families, %lu faces).",
        (unsigned long)[[catalog allFamilies] count],
        (unsigned long)[catalog totalFaceCount]] isError:NO];
}

- (void)dismissBanner:(id)sender {
    [self setBanner:nil isError:NO];
}

@end
