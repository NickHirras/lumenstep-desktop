// SPDX-License-Identifier: GPL-3.0-or-later
#import "../kit/LumenNavigation.h"
#import "LRWindow.h"
#import "LRHTMLRenderer.h"
#import "LROPMLCodec.h"
#import <GNUstepGUI/GSTheme.h>
#import "../kit/LumenUtility.inc"
#import "../kit/LumenFormats.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSidebar.inc"
#import "../kit/LumenTransition.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenProgress.inc"
#define LUMEN_PRINT_EXTERNAL_PROGRESS 1
#import "../kit/LumenPrint.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenIcons.h"
#import "../kit/LumenHelper.inc"
#import "../kit/LumenLoad.inc"
#import "../kit/LumenSend.inc"
#import "../kit/LumenScroll.h"
#import "../mail/LMSummary.inc"

@interface LRReaderController (LRZoom)
- (CGFloat)readerZoomScale;
- (void)setReaderZoomScale:(CGFloat)value keeping:(LMTextAnchor)saved persist:(BOOL)persist;
@end

@interface LRArticleText : NSTextView {
    CGFloat zoomStart;
    NSPoint zoomOrigin;
    LMTextAnchor pinchAnchor;
}
@end
@implementation LRArticleText
- (CGFloat)lumenZoomScale { return [(LRReaderController *)[self delegate] readerZoomScale]; }
- (void)lumenSetZoom:(CGFloat)value at:(NSPoint)point phase:(NSInteger)phase {
    if (phase == LMZoomBegin) {
        zoomStart = [self lumenZoomScale];
        zoomOrigin = [self visibleRect].origin;
        pinchAnchor = LMTextAnchorAtPoint(self, point);
        return;
    }
    BOOL persist = phase == LMZoomEnd || phase == LMZoomStep;
    if (phase == LMZoomCancel) value = zoomStart;
    LMTextAnchor saved = phase == LMZoomStep ? LMTextAnchorAtPoint(self, point) : pinchAnchor;
    [(LRReaderController *)[self delegate] setReaderZoomScale:value keeping:saved persist:persist];
    if (phase == LMZoomCancel) [self scrollPoint:zoomOrigin];
    if (persist) LMAnnounce(self, LMZoomLabel([self lumenZoomScale]));
}
@end

@interface LRReaderController (Private) <LMTransitionLayout>
- (NSArray *)navigationListKey;
- (NSArray *)navigationDetailKey;
- (void)layoutAll;
- (void)appearanceChanged:(NSNotification *)note;
- (BOOL)textView:(NSTextView *)text clickedOnLink:(id)link atIndex:(NSUInteger)index;
- (BOOL)saveLibrary;
- (void)saveLibrarySoon;
- (void)prepareText;
- (BOOL)prepareTextFor:(NSTimeInterval)seconds;
- (void)finishSearch;
- (void)openStartupItems;
- (BOOL)hasNothingYet;
- (BOOL)available:(SEL)action;
- (void)reload;
- (void)updateStatus;
- (void)drawSurface;
- (void)restyleReader;
- (BOOL)handleKey:(NSEvent *)event;
- (void)choose:(id)scope;
- (void)startFetchForFeed:(LRFeed *)feed;
- (void)cancelForm:(id)sender;
- (void)setBanner:(NSString *)text isError:(BOOL)error;
- (NSString *)emptyListMessage;
- (CGFloat)barHeight;
- (CGFloat)textScale;
- (CGFloat)controlTarget;
- (BOOL)isRightToLeft;
- (LRBarButton *)typeButton;
@end

@interface LRReaderWindow : LMUtilityWindow
@end
@implementation LRReaderWindow
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) &&
        [(LRReaderController *)[self delegate] handleKey:event]) return YES;
    return [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown && [(LRReaderController *)[self delegate] handleKey:event]) return;
    [super sendEvent:event];
}
@end

@interface LRSurface : NSView
@end
@implementation LRSurface
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenRightToLeft"] ?
        NSUserInterfaceLayoutDirectionRightToLeft : [super userInterfaceLayoutDirection];
}
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty { [(LRReaderController *)[[self window] delegate] drawSurface]; }
@end

static void labelAligned(NSString *s, NSRect box, CGFloat size, BOOL bold, unsigned color, NSTextAlignment align) {
    if (![s length] || NSIsEmptyRect(box)) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(size,bold), NSFontAttributeName,
        LMRawColor(color), NSForegroundColorAttributeName, nil];
    NSString *fit = LMFit(s, NSWidth(box), attrs);
    NSSize extent = [fit sizeWithAttributes:attrs];
    CGFloat x = NSMinX(box);
    if (align == NSRightTextAlignment) x = NSMaxX(box) - extent.width;
    else if (align == NSCenterTextAlignment) x = round(NSMidX(box) - extent.width / 2.0);
    [fit drawAtPoint:NSMakePoint(x, round(NSMidY(box) - extent.height / 2.0)) withAttributes:attrs];
}

static void label(NSString *s, NSRect box, CGFloat size, BOOL bold, unsigned color, BOOL rtl) {
    labelAligned(s, box, size, bold, color, rtl ? NSRightTextAlignment : NSLeftTextAlignment);
}

static void lrDrawStar(NSRect rect, BOOL filled, LMPalette palette, unsigned surfaceHex, unsigned strokeHex) {
    if (NSIsEmptyRect(rect)) return;
    CGFloat side = MIN(NSWidth(rect), NSHeight(rect));
    CGFloat u = side / (CGFloat)LMSizeIcon;
    CGFloat cx = NSMidX(rect), cy = NSMidY(rect) + 0.35 * u;
    CGFloat outerR = 7.4 * u, innerR = 3.2 * u;
    NSBezierPath *star = [NSBezierPath bezierPath];
    for (int k = 0; k < 10; k++) {
        double angle = -M_PI / 2.0 + k * (M_PI / 5.0);
        CGFloat r = (k % 2 == 0) ? outerR : innerR;
        NSPoint pt = NSMakePoint(cx + r * cos(angle), cy + r * sin(angle));
        if (k == 0) [star moveToPoint:pt];
        else [star lineToPoint:pt];
    }
    [star closePath];
    [star setLineJoinStyle:NSRoundLineJoinStyle];
    [star setLineCapStyle:NSRoundLineCapStyle];
    if (filled) {
        [LMRawColor(palette.star) setFill];
        [star fill];
        unsigned rim = LMEnsureContrast(palette.star, surfaceHex, palette.dark, 2.4);
        [LMRawColor(rim) setStroke];
        [star setLineWidth:MAX(1.0, 1.15 * u)];
        [star stroke];
    } else {
        [LMRawColor(strokeHex) setStroke];
        [star setLineWidth:LMStrokeIcon * u];
        [star stroke];
    }
}

@implementation LRBarButton
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return [[self superview] userInterfaceLayoutDirection];
}
- (void)setGlyph:(LRButtonGlyph)g {
    glyph = g;
    [self setNeedsDisplay:YES];
}
- (void)pulseStar {
    if (LMReducedMotion()) {
        starPop = (LMSpring){0};
        [self setNeedsDisplay:YES];
        return;
    }
    starPop.value = 1.0;
    starPop.velocity = 0;
    LMSpringTargetSpec(&starPop, 0.0, LMMotionNow(), LMSpringSpatialFast, NO);
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirtyRect {
    if (glyph == LRGlyphNone) {
        [super drawRect:dirtyRect];
        return;
    }
    NSRect box = [self bounds];
    NSTimeInterval now = LMMotionNow();
    LMControlUpdate(&motion, self, [self isEnabled], hover, held || [[self cell] isHighlighted], marked);
    if (LMSpringAdvance(&starPop, now)) LMRequestFrame(self, &popRequested);
    NSRect face = NSInsetRect(box, LMStrokeFocus, LMStrokeFocus);
    CGFloat press = MAX(0, motion.press.value);
    CGFloat pillR = MIN((CGFloat)LMRadiusButton, MIN(NSWidth(face), NSHeight(face)) * 0.5);
    CGFloat baseRadius = marked ? MIN(pillR, (CGFloat)LMRadiusControlSelected) : pillR;
    CGFloat activeRadius = marked ? LMRadiusControl : MIN(baseRadius, (CGFloat)LMRadiusButtonPressed);
    CGFloat radius = LMInterpolateRadius(baseRadius, activeRadius, press);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    if (primary && [self isEnabled]) {
        [LMRawColor(palette.accentFill) set]; [path fill];
        [[[NSColor blackColor] colorWithAlphaComponent:motion.wash.value] set]; [path fill];
    } else if (marked || motion.wash.value) {
        if (marked) { [LMRawColor(palette.accentSoft) set]; [path fill]; }
        [[LMRawColor(palette.ink) colorWithAlphaComponent:motion.wash.value] set]; [path fill];
    }
    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        [LMRawColor(primary ? palette.ink : palette.accentText) set];
        [path setLineWidth:LMStrokeFocus];
        [path stroke];
    }
    unsigned ink = ![self isEnabled] ? palette.disabledText : primary ? palette.onAccent :
        marked ? palette.accentText : palette.ink;
    CGFloat factor = 1.0 - LMSpringCompression * press;
    if (glyph == LRGlyphStar) factor += 0.16 * starPop.value;
    factor = MAX(0.75, MIN(1.24, factor));
    BOOL mirror = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;

    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *xf = [NSAffineTransform transform];
    [xf translateXBy:NSMidX(box) yBy:NSMidY(box)];
    [xf scaleBy:factor];
    [xf translateXBy:-NSMidX(box) yBy:-NSMidY(box)];
    [xf concat];

    CGFloat iconSide = MIN(LMSizeIcon * MAX(1.0, [[self font] pointSize] / LMTypeHeadingSize),
                           MIN(NSWidth(face), NSHeight(face)) - LMSpace1);
    NSRect iconRect = NSMakeRect(NSMidX(box) - iconSide / 2.0, NSMidY(box) - iconSide / 2.0, iconSide, iconSide);
    if (glyph == LRGlyphPrev) {
        LMDrawIcon(LMIconBack, iconRect, LMRawColor(ink), mirror);
    } else if (glyph == LRGlyphNext) {
        LMDrawIcon(LMIconForward, iconRect, LMRawColor(ink), mirror);
    } else if (glyph == LRGlyphStar) {
        unsigned surf = marked ? palette.accentSoft : palette.headerBg;
        lrDrawStar(iconRect, marked && [self isEnabled], palette, surf, ink);
    } else {
        NSFont *font = LMFont([[self font] pointSize], YES);
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:font, NSFontAttributeName,
            LMRawColor(ink), NSForegroundColorAttributeName, nil];
        NSString *s = [self title];
        NSSize size = [s sizeWithAttributes:attrs];
        [s drawAtPoint:NSMakePoint(round(NSMidX(box) - size.width / 2.0),
                                   round(NSMidY(box) - size.height / 2.0)) withAttributes:attrs];
    }
    [NSGraphicsContext restoreGraphicsState];
}
@end

// Clipping pane container keeping controls at full open width during Focus
// and Form spring transitions so text never squishes or re-truncates mid-flight.
@interface LRPaneView : LMRevealView {
@public
    LRReaderController *owner;
    NSInteger kind; // 0 = navigation, 1 = list, 2 = form
    CGFloat openWidth;
}
- (id)initWithOwner:(LRReaderController *)controller kind:(NSInteger)paneKind;
@end

@implementation LRPaneView
- (id)initWithOwner:(LRReaderController *)controller kind:(NSInteger)paneKind {
    if ((self = [super initWithFrame:NSZeroRect])) {
        owner = controller;
        kind = paneKind;
        [self setAcceptingInput:YES];
    }
    return self;
}
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenRightToLeft"] ?
        NSUserInterfaceLayoutDirectionRightToLeft : [super userInterfaceLayoutDirection];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    CGFloat fullW = openWidth > 0 ? openWidth : NSWidth(b);
    BOOL mirror = [owner isRightToLeft];
    if (kind == 0) {
        [LMRawColor(p.sidebarBg) set];
        NSRectFill(dirty);
        label(@"Library", LMLogicalRect(NSMakeRect(0, 0, fullW, [owner barHeight]),
              NSMakeRect(LMSpace4, 0, MAX(0, fullW - LMSpace7), [owner barHeight]), mirror),
              LMTypeHeadingSize * [owner textScale], YES, p.ink, mirror);
        [LMRawColor(p.border) set];
        NSRectFill(NSMakeRect(mirror ? 0 : fullW - 1, 0, 1, NSHeight(b)));
    } else if (kind == 1) {
        [LMRawColor(p.windowBg) set];
        NSRectFill(dirty);
        [LMRawColor(p.border) set];
        NSRectFill(NSMakeRect(mirror ? 0 : fullW - 1, 0, 1, NSHeight(b)));
    } else {
        [LMRawColor(p.dark ? LMPaletteDarkCanvas : LMPaletteLightCanvas) set];
        NSRectFill(dirty);
        [LMRawColor(p.border) set];
        NSRectFill(NSMakeRect(0, NSMaxY(b) - 1, NSWidth(b), 1));
    }
}
@end

// Segmented theme selector for Auto / Paper / Sepia / Night with a traveling
// spring selection mark (LMSegmentMarkRect) and 6% swatch press compression.
@interface LRThemeSegments : LMSegments
- (BOOL)isMarkAnimating;
@end

@implementation LRThemeSegments
- (BOOL)isMarkAnimating {
    return mark.spring.left.end != 0 || mark.spring.right.end != 0;
}
- (void)drawSymbolAtIndex:(NSInteger)index inRect:(NSRect)rect color:(NSColor *)color {
    if (NSIsEmptyRect(rect)) return;
    NSRect swatch = NSInsetRect(rect, 0.75, 0.75);
    NSBezierPath *circle = [NSBezierPath bezierPathWithOvalInRect:swatch];
    if (index == 0) {
        // Auto: split light paper / dark slate disc
        [NSGraphicsContext saveGraphicsState];
        [circle addClip];
        [LMRawColor(0xffffff) setFill];
        NSRectFill(NSMakeRect(NSMinX(swatch), NSMinY(swatch), NSWidth(swatch) / 2.0, NSHeight(swatch)));
        [LMRawColor(0x191f2c) setFill];
        NSRectFill(NSMakeRect(NSMidX(swatch), NSMinY(swatch), NSWidth(swatch) / 2.0 + 1, NSHeight(swatch)));
        [NSGraphicsContext restoreGraphicsState];
        [color setStroke];
        [circle setLineWidth:1.25];
        [circle stroke];
    } else if (index == 1) {
        // Paper Light
        [LMRawColor(0xffffff) setFill];
        [circle fill];
        [LMRawColor(0x8a99b2) setStroke];
        [circle setLineWidth:1.25];
        [circle stroke];
    } else if (index == 2) {
        // Warm Sepia
        [LMRawColor(0xfbf6ea) setFill];
        [circle fill];
        [LMRawColor(0x9c4a1a) setStroke];
        [circle setLineWidth:1.35];
        [circle stroke];
    } else {
        // Slate Night
        [LMRawColor(0x191f2c) setFill];
        [circle fill];
        [LMRawColor(0x7ab0ff) setStroke];
        [circle setLineWidth:1.35];
        [circle stroke];
    }
}
@end

@interface LRPopoverCard : LMRevealView {
@public
    LRReaderController *owner;
}
@end

@implementation LRPopoverCard
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return [owner isRightToLeft] ? NSUserInterfaceLayoutDirectionRightToLeft : [super userInterfaceLayoutDirection];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect box = NSInsetRect([self bounds], 0.5, 0.5);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
    [LMRawColor(p.controlBg) setFill];
    [path fill];
    [LMRawColor(p.borderStrong) setStroke];
    [path setLineWidth:LMStrokeRule];
    [path stroke];

    CGFloat s = [owner textScale];
    CGFloat pad = LMSpace3;
    CGFloat rowH = [owner controlTarget];
    NSString *sizeLabel = [NSString stringWithFormat:@"%d pt", (int)lround([owner readerFontSize])];
    NSRect readout = NSMakeRect(pad + rowH + LMSpace1, pad,
                                MAX(48 * s, 72 * s), rowH);
    readout = LMLogicalRect([self bounds], readout, [owner isRightToLeft]);
    labelAligned(sizeLabel, readout, LMTypeActionSize * s, YES, p.ink, NSCenterTextAlignment);
}
@end

// In-window Wayland Typography ("Aa") Popover anchored to the Aa button.
@interface LRTypePopover : NSView <LMTransitionLayout> {
    LRReaderController *owner;
    LRPopoverCard *card;
    LRBarButton *smallerButton, *largerButton, *resetButton;
    LMSegments *fontSegments;
    LRThemeSegments *themeSegments;
    LMTransition *motion;
    NSRect openCardFrame;
    CGFloat progress;
    BOOL flippedAbove, dismissing;
}
- (id)initWithOwner:(LRReaderController *)controller;
- (void)presentAnimated:(BOOL)animated;
- (void)dismissAnimated:(BOOL)animated restoreFocus:(BOOL)restore;
- (void)syncWithController;
- (void)layoutPopover;
- (void)applyCardTransform;
- (BOOL)isDismissing;
- (BOOL)isAnimating;
- (BOOL)isThemeMarkAnimating;
@end

@implementation LRTypePopover
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (NSString *)accessibilityRole { return NSAccessibilityPopoverRole; }
- (NSString *)accessibilityLabel { return @"Typography"; }
- (BOOL)isDismissing { return dismissing; }
- (BOOL)isAnimating { return [motion isRunning]; }
- (BOOL)isThemeMarkAnimating { return [themeSegments isMarkAnimating]; }

- (id)initWithOwner:(LRReaderController *)controller {
    NSView *root = [[controller window] contentView];
    if ((self = [super initWithFrame:[root bounds]])) {
        owner = controller;
        [self setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        card = [[[LRPopoverCard alloc] initWithFrame:NSZeroRect] autorelease];
        card->owner = controller;
        [card setAcceptingInput:YES];
        [self addSubview:card];

        smallerButton = [[[LRBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [smallerButton setGlyph:LRGlyphText];
        [smallerButton configure:@"Smaller Text" label:@"A−" selected:NO palette:LMPaletteCurrent()];
        [smallerButton setTarget:owner];
        [smallerButton setAction:@selector(decreaseFontSize:)];
        [card addSubview:smallerButton];

        largerButton = [[[LRBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [largerButton setGlyph:LRGlyphText];
        [largerButton configure:@"Larger Text" label:@"A+" selected:NO palette:LMPaletteCurrent()];
        [largerButton setTarget:owner];
        [largerButton setAction:@selector(increaseFontSize:)];
        [card addSubview:largerButton];

        resetButton = [[[LRBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [resetButton configure:@"Reset Text Size" label:@"Reset" selected:NO palette:LMPaletteCurrent()];
        [resetButton setTarget:owner];
        [resetButton setAction:@selector(resetFontSize:)];
        [card addSubview:resetButton];

        fontSegments = [[[LMSegments alloc] initWithFrame:NSMakeRect(0, 0, 200, 32)
            labels:[NSArray arrayWithObjects:@"Sans", @"Serif", nil]
            target:self action:@selector(fontChosen:)] autorelease];
        [card addSubview:fontSegments];

        themeSegments = [[[LRThemeSegments alloc] initWithFrame:NSMakeRect(0, 0, 260, 48)
            labels:[NSArray arrayWithObjects:@"Auto", @"Paper", @"Sepia", @"Night", nil]
            target:self action:@selector(themeChosen:)] autorelease];
        [themeSegments setSymbolSize:14 aboveTitle:YES];
        [card addSubview:themeSegments];

        motion = [[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
        [motion seek:0];
        [motion setLayoutDelegate:self];
        [self syncWithController];
    }
    return self;
}

- (void)dealloc {
    [motion setLayoutDelegate:nil];
    [motion stop];
    [motion release];
    [super dealloc];
}

- (void)fontChosen:(LMSegments *)sender {
    if (([sender selectedIndex] == 1) != [owner readerUseSerif])
        [owner toggleSerifFont:sender];
}

- (void)themeChosen:(LMSegments *)sender {
    NSInteger idx = [sender selectedIndex];
    if (idx == LRThemeAuto) [owner setThemeAuto:sender];
    else if (idx == LRThemeLight) [owner setThemeLight:sender];
    else if (idx == LRThemeSepia) [owner setThemeSepia:sender];
    else if (idx == LRThemeDark) [owner setThemeDark:sender];
}

- (void)syncWithController {
    LMPalette p = LMPaletteCurrent();
    CGFloat s = [owner textScale];
    CGFloat sz = [owner readerFontSize];
    [smallerButton setFont:LMFont(LMTypeActionSize * s, YES)];
    [largerButton setFont:LMFont(LMTypeHeadingSize * s, YES)];
    [resetButton setFont:LMFont(LMTypeActionSize * s, NO)];
    [smallerButton configure:@"Smaller Text" label:@"A−" selected:NO palette:p];
    [largerButton configure:@"Larger Text" label:@"A+" selected:NO palette:p];
    [resetButton configure:@"Reset Text Size" label:@"Reset" selected:NO palette:p];
    [smallerButton setEnabled:sz > LMTypeBodySize * LMZoomTextMin];
    [largerButton setEnabled:sz < LMTypeBodySize * LMZoomTextMax];
    [resetButton setEnabled:fabs(sz - LMTypeBodySize) > 0.1];
    for (NSInteger i = 0; i < 2; i++)
        [[fontSegments buttonAtIndex:i] setFont:LMFont(LMTypeActionSize * s, NO)];
    for (NSInteger i = 0; i < 4; i++)
        [[themeSegments buttonAtIndex:i] setFont:LMFont(LMTypeCaptionSize * s, NO)];
    [fontSegments setSelectedIndex:[owner readerUseSerif] ? 1 : 0];
    [themeSegments setSelectedIndex:[owner readerTheme]];
    [self layoutPopover];
    [smallerButton setNextKeyView:largerButton];
    [largerButton setNextKeyView:resetButton];
    [resetButton setNextKeyView:[fontSegments selectedButton]];
    [[fontSegments selectedButton] setNextKeyView:[themeSegments selectedButton]];
    [[themeSegments selectedButton] setNextKeyView:smallerButton];
    [card setNeedsDisplay:YES];
}

- (void)layoutPopover {
    NSView *root = [self superview];
    if (!root) return;
    if (!NSEqualRects([self frame], [root bounds])) [self setFrame:[root bounds]];
    NSRect bounds = [self bounds];
    LRBarButton *anchorView = [owner typeButton];
    NSRect anchor = anchorView ? [self convertRect:[anchorView bounds] fromView:anchorView]
                               : NSMakeRect(NSMidX(bounds) - 24, LMSizeHeader, 48, LMSizeTarget);
    CGFloat s = [owner textScale];
    CGFloat rowH = [owner controlTarget];
    CGFloat themeH = MAX(rowH + LMSpace4, ceil(48 * s));
    CGFloat pad = LMSpace3;
    CGFloat popW = MIN(ceil(LMSizePopover * s), MAX(212, NSWidth(bounds) - 2 * LMSpace2));
    CGFloat popH = 2 * pad + 2 * rowH + themeH + 2 * LMSpace2;
    BOOL mirror = [owner isRightToLeft];

    CGFloat x = mirror ? NSMaxX(anchor) - popW : NSMinX(anchor);
    x = MAX(LMSpace2, MIN(x, NSWidth(bounds) - popW - LMSpace2));
    CGFloat belowY = NSMaxY(anchor) + LMSpace1;
    CGFloat aboveY = NSMinY(anchor) - LMSpace1 - popH;
    flippedAbove = (belowY + popH > NSHeight(bounds) - LMSpace2) && (aboveY >= LMSizeHeader + LMSpace1);
    CGFloat y = flippedAbove ? aboveY : belowY;
    y = MAX(LMSizeHeader + LMSpace1, MIN(y, MAX(LMSizeHeader + LMSpace1, NSHeight(bounds) - popH - LMSpace2)));
    openCardFrame = NSMakeRect(round(x), round(y), round(popW), round(popH));

    CGFloat innerW = popW - 2 * pad;
    NSRect localFull = NSMakeRect(0, 0, popW, popH);
    CGFloat readoutW = MAX(48 * s, 72 * s);
    [smallerButton setFrame:LMLogicalRect(localFull, NSMakeRect(pad, pad, rowH, rowH), mirror)];
    [largerButton setFrame:LMLogicalRect(localFull, NSMakeRect(pad + rowH + LMSpace1 + readoutW + LMSpace1, pad, rowH, rowH), mirror)];
    CGFloat resetX = pad + 2 * rowH + readoutW + 3 * LMSpace1;
    CGFloat resetW = MAX(rowH, popW - pad - resetX);
    [resetButton setFrame:LMLogicalRect(localFull, NSMakeRect(resetX, pad, resetW, rowH), mirror)];
    [fontSegments setFrame:NSMakeRect(pad, pad + rowH + LMSpace2, innerW, rowH)];
    [themeSegments setSymbolSize:(innerW >= 224 ? 14 : 0) aboveTitle:YES];
    [themeSegments setFrame:NSMakeRect(pad, pad + 2 * rowH + 2 * LMSpace2, innerW, themeH)];

    [self applyCardTransform];
}

- (void)applyCardTransform {
    double t = MIN(1.0, MAX(0.0, progress));
    CGFloat fullH = NSHeight(openCardFrame);
    CGFloat clipH = !dismissing && t < 0.02 ? MAX(1.0, round(fullH * t)) : round(fullH * t);
    CGFloat y = flippedAbove ? NSMaxY(openCardFrame) - clipH : NSMinY(openCardFrame);
    NSRect r = NSMakeRect(NSMinX(openCardFrame), y, NSWidth(openCardFrame), clipH);
    [card setHidden:clipH <= 0];
    if (clipH > 0) {
        [card setFrame:r];
        CGFloat offset = flippedAbove ? (fullH - clipH) : round((1.0 - progress) * LMSpace2);
        [card setBoundsOrigin:NSMakePoint(0, flippedAbove ? offset : -round((1.0 - progress) * LMSpace2))];
    }
    [self setNeedsDisplay:YES];
}

- (void)transition:(LMTransition *)change layoutAtProgress:(CGFloat)p {
    progress = p;
    [self applyCardTransform];
    if (dismissing && ![motion isRunning] && p <= 0.001) {
        [[self retain] autorelease];
        [self removeFromSuperview];
        [owner layoutAll];
    }
}

- (NSView *)hitTest:(NSPoint)point {
    if (dismissing) return nil;
    return [super hitTest:point];
}
- (void)presentAnimated:(BOOL)animated {
    dismissing = NO;
    [card setAcceptingInput:YES];
    [self layoutPopover];
    LMWindowRefreshOccludedTracking([self window]);
    [motion setExpanded:YES animated:animated && !LMReducedMotion()];
    [[self window] makeFirstResponder:[themeSegments selectedButton]];
}

- (void)dismissAnimated:(BOOL)animated restoreFocus:(BOOL)restore {
    if (dismissing) return;
    dismissing = YES;
    [card setAcceptingInput:NO];
    if (restore && [owner typeButton] && ![[owner typeButton] isHidden])
        [[self window] makeFirstResponder:[owner typeButton]];
    if (!animated || LMReducedMotion() || ![[self window] isVisible]) {
        [motion seek:0];
        [[self retain] autorelease];
        [self removeFromSuperview];
        return;
    }
    [motion setExpanded:NO animated:YES];
}

- (void)drawRect:(NSRect)dirty {
    if ([card isHidden]) return;
    NSRect r = [card frame];
    if (NSHeight(r) < 4) return;
    BOOL dark = LMIsDark();
    // Crisp Temporary-plane elevation shadow (no scrim dim on non-blocking popovers).
    for (int i = 3; i >= 1; i--) {
        NSRect sh = NSOffsetRect(NSInsetRect(r, -i * 2.0, -i * 1.5), 0, i * 2.5);
        CGFloat alpha = (dark ? 0.14 : 0.055) * (4 - i) / 3.0 * MIN(1.0, MAX(0.0, progress));
        [[NSColor colorWithCalibratedWhite:0 alpha:alpha] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:sh xRadius:LMRadiusOverlay + i * 2 yRadius:LMRadiusOverlay + i * 2] fill];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(p, [card frame])) [owner dismissTypePopover:YES];
}
- (void)rightMouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(p, [card frame])) [owner dismissTypePopover:YES];
}
- (void)otherMouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(p, [card frame])) [owner dismissTypePopover:YES];
}
- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)mouseMoved:(NSEvent *)event { (void)event; }
@end

static NSString *lrRelativeTimeString(NSDate *date) {
    if (!date) return @"";
    NSTimeInterval diff = [[NSDate date] timeIntervalSinceDate:date];
    if (diff < 0) diff = 0;
    if (diff < 60) return @"Just now";
    if (diff < 3600) return [NSString stringWithFormat:@"%dm ago", (int)(diff / 60)];
    if (diff < 86400) return [NSString stringWithFormat:@"%dh ago", (int)(diff / 3600)];
    if (diff < 172800) return @"Yesterday";
    return LMFormatDate(date, nil, 0);
}

static NSString *lrFullDateString(NSDate *date) {
    if (!date) return @"";
    return [NSString stringWithFormat:@"%@ · %@", LMFormatDate(date, nil, LMDateYear), LMFormatTime(date, nil, NO)];
}

// ============================================================================
// Navigation contains smart collections, folders and subscriptions. The article
// list uses the same focus/selection contract, including offscreen AT-SPI rows.
@interface LRRows : LMRowList {
    LRReaderController *owner;
    NSArray *items;
    BOOL navigation, rtl, starInside;
    CGFloat scale, step, target;
    NSString *pressedStar, *activeStarKey, *hoveredStarKey, *poppedStarKey;
    LMControlMotion starMotion;
    LMSpring starPop;
    NSTimeInterval starPopRequested;
    NSTrackingRectTag hoverTracking;
}
- (id)initWithOwner:(LRReaderController *)controller navigation:(BOOL)nav;
- (void)publish:(NSArray *)values selected:(NSString *)key;
- (void)resize:(CGFloat)factor rtl:(BOOL)mirror target:(CGFloat)minimum;
- (void)revealSelection;
- (void)pulseStarForKey:(NSString *)key;
- (NSRect)star:(NSRect)row;
- (NSUInteger)indexAt:(NSPoint)point;
@end

@implementation LRRows
- (id)initWithOwner:(LRReaderController *)controller navigation:(BOOL)nav {
    if ((self = [super initWithFrame:NSMakeRect(0,0,100,100)])) {
        owner = controller;
        navigation = nav;
        step = LMSizeRow;
    }
    return self;
}
- (void)dealloc {
    if (hoverTracking) { [self removeTrackingRect:hoverTracking]; hoverTracking = 0; }
    [items release];
    [pressedStar release];
    [activeStarKey release];
    [hoveredStarKey release];
    [poppedStarKey release];
    [super dealloc];
}
- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow && hoverTracking) { [self removeTrackingRect:hoverTracking]; hoverTracking = 0; }
    if (!newWindow && hoveredStarKey) { [hoveredStarKey release]; hoveredStarKey = nil; }
    [super viewWillMoveToWindow:newWindow];
}
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return rtl ? NSUserInterfaceLayoutDirectionRightToLeft : NSUserInterfaceLayoutDirectionLeftToRight;
}
- (NSString *)accessibilityLabel { return navigation ? @"Subscriptions" : @"Articles"; }
- (void)resetCursorRects {
    [super resetCursorRects];
    if (hoverTracking) [self removeTrackingRect:hoverTracking];
    hoverTracking = [self addTrackingRect:[self visibleRect] owner:self userData:NULL assumeInside:NO];
}
- (void)updateHoveredStar:(NSEvent *)event {
    if (navigation) return;
    if (LMWindowHasActiveSheet([self window]) ||
        !LMViewAcceptsPointerAtWindowPoint(self, [event locationInWindow])) {
        if (hoveredStarKey) {
            [hoveredStarKey release];
            hoveredStarKey = nil;
            [self setNeedsDisplay:YES];
        }
        return;
    }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = [self indexAt:p];
    NSString *next = (i != NSNotFound && NSPointInRect(p, [self star:[self rectForRow:i]]))
        ? [[items objectAtIndex:i] rowKey] : nil;
    if ((next == hoveredStarKey) || (next && [next isEqual:hoveredStarKey])) return;
    [hoveredStarKey release];
    hoveredStarKey = [next copy];
    if (hoveredStarKey && ![hoveredStarKey isEqual:activeStarKey] && !pressedStar) {
        [activeStarKey release];
        activeStarKey = [hoveredStarKey copy];
        starMotion = (LMControlMotion){0};
    }
    [self setNeedsDisplay:YES];
}
- (void)mouseEntered:(NSEvent *)event {
    [[self window] setAcceptsMouseMovedEvents:YES];
    [self updateHoveredStar:event];
}
- (void)mouseMoved:(NSEvent *)event { [self updateHoveredStar:event]; }
- (void)mouseExited:(NSEvent *)event {
    if (hoveredStarKey) {
        [hoveredStarKey release];
        hoveredStarKey = nil;
        [self setNeedsDisplay:YES];
    }
}
- (void)pulseStarForKey:(NSString *)key {
    if (![key length]) return;
    [poppedStarKey release];
    poppedStarKey = [key copy];
    if (LMReducedMotion()) {
        starPop = (LMSpring){0};
    } else {
        starPop.value = 1.0;
        starPop.velocity = 0;
        LMSpringTargetSpec(&starPop, 0.0, LMMotionNow(), LMSpringSpatialFast, NO);
    }
    [self setNeedsDisplay:YES];
}
- (NSRect)rectForRow:(NSUInteger)i {
    return NSMakeRect(LMSpace2,LMSpace2+i*step,NSWidth([self bounds])-2*LMSpace2,step);
}
- (void)resize:(CGFloat)factor rtl:(BOOL)mirror target:(CGFloat)minimum {
    scale = factor; rtl = mirror; target = minimum;
    step = navigation ? MAX(target,ceil(LMTypeLabelHeight*scale)+LMSpace4) :
        MAX(LMSizeMessageRow,ceil((2*LMTypeCaptionHeight+LMTypeLabelHeight)*scale)+LMSpace5);
    NSSize size = [[self enclosingScrollView] contentSize];
    [self setFrameSize:NSMakeSize(size.width, MAX(size.height,[items count]*step+2*LMSpace2))];
}
- (void)publish:(NSArray *)values selected:(NSString *)key {
    CGFloat y = NSMinY([self visibleRect]);
    NSUInteger top = floor(MAX(0,y-LMSpace2)/step);
    NSArray *old = [rowSelection keys];
    NSString *first = top < [old count] ? [[[old objectAtIndex:top] retain] autorelease] : nil;
    NSMutableArray *keys = [NSMutableArray array];
    for (id item in values) {
        if ([item isKindOfClass:[LRFeed class]]) [keys addObject:[@"feed:" stringByAppendingString:[item feedId]]];
        else if ([item isKindOfClass:[NSString class]]) [keys addObject:[@"folder:" stringByAppendingString:item]];
        else if (navigation) [keys addObject:[item stringValue]];
        else [keys addObject:[item rowKey]];
    }
    [items release]; items = [values copy];
    [self publishRows:keys selected:key];
    [self resize:scale ?: 1 rtl:rtl target:target ?: LMSizeTarget];
    NSUInteger moved = first ? [keys indexOfObject:first] : NSNotFound;
    if (moved != NSNotFound && moved != top)
        [self scrollPoint:NSMakePoint(0,y+((NSInteger)moved-(NSInteger)top)*step)];
}
- (void)revealSelection {
    NSUInteger i = [[rowSelection indexes] firstIndex];
    if (i != NSNotFound) [self scrollRectToVisible:[self rectForRow:i]];
}
- (NSString *)nameFor:(id)item count:(NSUInteger *)count {
    LRStore *store = [owner store];
    if ([item isKindOfClass:[LRFeed class]]) {
        *count = [item unreadCount];
        return [item title];
    }
    if ([item isKindOfClass:[NSString class]]) {
        *count = 0;
        for (LRFeed *feed in [store feedsInFolder:item]) *count += [feed unreadCount];
        return item;
    }
    switch ([item intValue]) {
        case LRFilterUnread: *count = [store totalUnreadCount]; return @"Unread";
        case LRFilterFavorites: *count = [store totalFavoriteCount]; return @"Favorites";
        default: *count = [store totalArticleCount]; return @"All Articles";
    }
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [items count]) return nil;
    id item = [items objectAtIndex:i];
    if (navigation) {
        NSUInteger n;
        NSString *title = [self nameFor:item count:&n];
        if ([item isKindOfClass:[LRFeed class]])
            return [NSString stringWithFormat:@"%@, %@, %lu unread, %@",title,[item folderName],
                (unsigned long)n,[item lastError] ?: ([item isFetching] ? @"Refreshing" : @"")];
        return [NSString stringWithFormat:@"%@, %lu%@",title,(unsigned long)n,
            [item isKindOfClass:[NSString class]] ? @" unread in folder" : @""];
    }
    return [NSString stringWithFormat:@"%@, %@, %@%@, %@",[item title],
        [[[owner store] feedWithId:[item feedId]] title], [item isRead] ? @"Read" : @"Unread",
        [item isFavorite] ? @", Favorite" : @"", lrFullDateString([item publishedAt])];
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i >= [items count]) return NO;
    if (navigation) [owner choose:[items objectAtIndex:i]];
    else [owner selectArticleAtIndex:i];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i]) return NO;
    if (navigation) [owner showList:self]; else [owner showDetail:self];
    return YES;
}
- (NSRect)star:(NSRect)row {
    return LMLogicalRect(row, NSMakeRect(NSMaxX(row)-target,NSMinY(row),target,target),rtl);
}
- (NSUInteger)indexAt:(NSPoint)point {
    if (point.y < LMSpace2) return NSNotFound;
    NSUInteger i = floor((point.y-LMSpace2)/step);
    return i < [items count] && NSPointInRect(point,[self rectForRow:i]) ? i : NSNotFound;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = [self indexAt:p];
    [pressedStar release]; pressedStar = nil;
    starInside = NO;
    if (i == NSNotFound) return;
    [[self window] makeFirstResponder:self];
    if (!navigation && NSPointInRect(p,[self star:[self rectForRow:i]])) {
        pressedStar = [[[items objectAtIndex:i] rowKey] copy];
        if (![pressedStar isEqual:activeStarKey]) {
            [activeStarKey release];
            activeStarKey = [pressedStar copy];
            starMotion = (LMControlMotion){0};
        }
        starInside = YES;
        [self setNeedsDisplay:YES];
        return;
    }
    [rowSelection focusIndex:i];
    if (navigation || [event clickCount] == 2 || NSWidth([[[self window] contentView] bounds]) <= NSWidth([[self enclosingScrollView] frame])+LMStrokeRule)
        [self activateRow:i];
    else [self selectRow:i];
}
- (void)mouseDragged:(NSEvent *)event {
    if (!pressedStar) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = [self indexAt:p];
    BOOL inside = (i != NSNotFound && NSPointInRect(p, [self star:[self rectForRow:i]]) &&
                   [pressedStar isEqual:[[items objectAtIndex:i] rowKey]]);
    if (inside != starInside) {
        starInside = inside;
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseUp:(NSEvent *)event {
    if (!pressedStar) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = [self indexAt:p];
    NSString *key = [[pressedStar retain] autorelease];
    [pressedStar release]; pressedStar = nil;
    starInside = NO;
    [self setNeedsDisplay:YES];
    if (i != NSNotFound && NSPointInRect(p,[self star:[self rectForRow:i]]) &&
        [key isEqual:[[items objectAtIndex:i] rowKey]]) {
        LRArticle *article = [items objectAtIndex:i];
        BOOL willStar = ![article isFavorite];
        [owner toggleFavoriteForArticle:article];
        if (willStar) [self pulseStarForKey:key];
    }
}
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = [self indexAt:p];
    if (i == NSNotFound || i >= [items count]) return nil;
    [rowSelection focusIndex:i];
    [self selectRow:i];
    if (navigation) {
        id item = [items objectAtIndex:i];
        if (![item isKindOfClass:[LRFeed class]]) return nil;
        NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Feed"] autorelease];
        [[menu addItemWithTitle:@"Refresh Feed" action:@selector(refreshSelectedFeed:) keyEquivalent:@""] setTarget:owner];
        [[menu addItemWithTitle:@"Feed Settings…" action:@selector(showFeedSettingsPanel:) keyEquivalent:@""] setTarget:owner];
        [[menu addItemWithTitle:@"Keep on Desktop" action:@selector(keepOnDesktop:) keyEquivalent:@""] setTarget:owner];
        [menu addItem:[NSMenuItem separatorItem]];
        [[menu addItemWithTitle:@"Unsubscribe" action:@selector(unsubscribeSelectedFeed:) keyEquivalent:@""] setTarget:owner];
        return menu;
    }
    LRArticle *a = [items objectAtIndex:i];
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Article"] autorelease];
    [[menu addItemWithTitle:[a isRead] ? @"Mark Unread" : @"Mark Read"
                     action:@selector(toggleSelectedRead:) keyEquivalent:@""] setTarget:owner];
    [[menu addItemWithTitle:[a isFavorite] ? @"Remove Favorite" : @"Add to Favorites"
                     action:@selector(toggleSelectedFavorite:) keyEquivalent:@""] setTarget:owner];
    if ([LRStore isSafeWebURL:[a link]]) {
        [menu addItem:[NSMenuItem separatorItem]];
        [[menu addItemWithTitle:@"Copy Article Link" action:@selector(copySelectedLink:) keyEquivalent:@""] setTarget:owner];
        [[menu addItemWithTitle:@"Open Article Link" action:@selector(openSelectedLink:) keyEquivalent:@""] setTarget:owner];
    }
    return menu;
}
- (NSMenu *)menuForEvent:(NSEvent *)event { return [self lumenContextMenuForEvent:event]; }
- (NSRect)lumenContextMenuAnchor {
    NSUInteger i = [rowSelection focusIndex];
    return i < [items count] ? [self rectForRow:i] : [self visibleRect];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(navigation ? p.sidebarBg : p.windowBg) set];
    NSRectFill(dirty);
    if (LMSpringAdvance(&starPop, LMMotionNow())) LMRequestFrame(self, &starPopRequested);
    CGFloat caption = LMTypeCaptionSize*scale, body = LMTypeLabelSize*scale;
    if (![items count] && !navigation) {
        BOOL loading = [owner isScopeFetching];
        label([owner emptyListMessage],
            NSInsetRect([self rectForRow:0],LMSpace2,0),body,!loading,p.mutedStrong,rtl);
    }
    NSUInteger firstRow = floor(MAX(0,NSMinY(dirty)-LMSpace2)/step);
    NSUInteger selectedIdx = [[rowSelection indexes] firstIndex];
    if (selectedIdx != NSNotFound && selectedIdx < firstRow && selectedIdx < [items count]) {
        // Keep the traveling selection mark advancing smoothly even if the
        // destination row scrolled above a partial dirty rect.
        [self drawSelectionForRow:selectedIdx inRect:[self rectForRow:selectedIdx]];
    }
    for (NSUInteger i = firstRow; i < [items count]; i++) {
        NSRect row = [self rectForRow:i];
        if (NSMinY(row) > NSMaxY(dirty)) {
            if (selectedIdx != NSNotFound && selectedIdx >= i && selectedIdx < [items count])
                [self drawSelectionForRow:selectedIdx inRect:[self rectForRow:selectedIdx]];
            break;
        }
        [self drawSelectionForRow:i inRect:row];
        id item = [items objectAtIndex:i];
        CGFloat x = NSMinX(row)+LMSpace2, y = NSMinY(row), w = NSWidth(row)-LMSpace4;
        BOOL rowSelected = [[rowSelection indexes] containsIndex:i];
        unsigned rowSurface = rowSelected
            ? LMSelectionOnSurface(&p, navigation ? p.sidebarBg : p.windowBg, [[self window] isKeyWindow])
            : (navigation ? p.sidebarBg : p.windowBg);
        if (navigation) {
            BOOL feed = [item isKindOfClass:[LRFeed class]];
            BOOL group = [item isKindOfClass:[NSString class]];
            NSUInteger n;
            NSString *title = [self nameFor:item count:&n];
            CGFloat icon = LMSizeIcon, gap = icon+LMSpace2, countWidth = (n>99 ? LMSpace7 : LMSpace5)*scale;
            if (feed) { x += LMSpace3; w -= LMSpace3; }
            NSRect symbol = LMLogicalRect(row,NSMakeRect(x,NSMidY(row)-icon/2,icon,icon),rtl);
            if (feed) {
                [LMRawColor(LMAccentForWhiteText([item accentHex])) set];
                [[NSBezierPath bezierPathWithRoundedRect:symbol xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
                labelAligned([item monogram],symbol,10,YES,LMPaletteLightCanvas,NSCenterTextAlignment);
            } else if (!group && [item intValue] == LRFilterFavorites)
                lrDrawStar(symbol, YES, p, rowSurface, p.warning);
            else LMDrawIcon(group ? LMIconFolder : [item intValue] ? LMIconDocument : LMIconList,
                            symbol,LMRawColor(group ? p.mutedStrong : p.accentFocus),rtl);
            label(title,LMLogicalRect(row,NSMakeRect(x+gap,y,w-gap-countWidth,step),rtl),
                  group ? caption : body,group || rowSelected,group ? p.mutedStrong : p.ink,rtl);
            BOOL failed = feed && [[item lastError] length];
            NSString *amount = failed ? @"!" : feed && [item isFetching] ? @"…" : n > 99 ? @"99+" :
                n ? [NSString stringWithFormat:@"%lu",(unsigned long)n] : @"";
            label(amount,LMLogicalRect(row,NSMakeRect(x+w-countWidth,y,countWidth,step),rtl),
                  caption,YES,failed ? p.critical : p.accentFocus,!rtl);
        } else {
            LRArticle *a = item;
            NSString *rKey = [a rowKey];
            CGFloat line = ceil(LMTypeCaptionHeight*scale);
            y += LMSpace2;
            if (![a isRead]) {
                [LMRawColor(p.accentFill) set];
                [[NSBezierPath bezierPathWithOvalInRect:LMLogicalRect(row,NSMakeRect(x,y+line/2-3.5,7,7),rtl)] fill];
            }
            NSString *meta = [NSString stringWithFormat:@"%@  ·  %@",[[[owner store] feedWithId:[a feedId]] title],
                              lrRelativeTimeString([a publishedAt])];
            label(meta,LMLogicalRect(row,NSMakeRect(x+LMSpace3,y,w-target-LMSpace2,line),rtl),
                  caption,![a isRead],p.accentFocus,rtl);

            NSRect starHit = [self star:row];
            BOOL isActiveStar = activeStarKey && [activeStarKey isEqual:rKey];
            CGFloat starPress = 0, starWash = 0;
            if (isActiveStar) {
                BOOL hovered = hoveredStarKey && [hoveredStarKey isEqual:rKey];
                BOOL down = pressedStar && [pressedStar isEqual:rKey] && starInside;
                LMControlUpdate(&starMotion, self, YES, hovered, down, [a isFavorite]);
                starPress = MAX(0, starMotion.press.value);
                starWash = starMotion.wash.value;
            }
            if (starWash > 0.001) {
                NSRect pill = NSInsetRect(starHit, LMStrokeFocus, LMStrokeFocus);
                CGFloat rad = LMInterpolateRadius(LMRadiusControl, LMRadiusControlPressed, starPress);
                [[LMRawColor(p.ink) colorWithAlphaComponent:starWash] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:rad yRadius:rad] fill];
            }
            CGFloat starScale = 1.0 - LMSpringCompression * starPress;
            if (poppedStarKey && [poppedStarKey isEqual:rKey]) starScale += 0.16 * starPop.value;
            starScale = MAX(0.75, MIN(1.24, starScale));
            CGFloat starSide = LMSizeIcon * starScale;
            NSRect starGlyph = NSMakeRect(NSMidX(starHit) - starSide / 2.0,
                                          NSMidY(starHit) - starSide / 2.0, starSide, starSide);
            lrDrawStar(starGlyph, [a isFavorite], p, rowSurface, p.mutedStrong);

            y += line;
            label([a title],LMLogicalRect(row,NSMakeRect(x,y,w-target+LMSpace2,step-2*line-LMSpace4),rtl),
                  body,![a isRead],p.ink,rtl);
            // Bound text measurement while scrolling past full-length articles.
            NSString *excerpt = [a plainText];
            if ([excerpt length] > 512)
                excerpt = [excerpt substringToIndex:NSMaxRange([excerpt rangeOfComposedCharacterSequenceAtIndex:511])];
            label(excerpt,
                  NSMakeRect(x,NSMaxY(row)-line-LMSpace2,w,line),caption,NO,p.mutedStrong,rtl);
        }
    }
}
@end

#import "LRDiscoveryViews.inc"

@implementation LRReaderController
- (LRStore *)store { return store; }
- (NSWindow *)window { return window; }
- (NSArray *)visibleArticles { return visibleArticles; }
- (NSString *)searchQuery { return searchQuery; }
- (CGFloat)barHeight { return barHeight; }
- (CGFloat)textScale { return scale; }
- (CGFloat)controlTarget { return target; }
- (BOOL)isRightToLeft { return rtl; }
- (LRBarButton *)typeButton { return type; }
- (LRReaderTheme)readerTheme { return readerTheme; }
- (CGFloat)readerFontSize { return readerFontSize; }
- (BOOL)readerUseSerif { return readerUseSerif; }
- (BOOL)isAnimatingLayout {
    return [readingTransition isRunning] || [formTransition isRunning] ||
        (typePopover != nil && [typePopover superview] != nil && [typePopover isAnimating]);
}
- (double)readingTransitionProgress { return readingProgress; }
- (double)formTransitionProgress { return formProgress; }
- (BOOL)isTypePopoverOpen {
    return typePopover != nil && [typePopover superview] != nil && ![typePopover isDismissing];
}
- (BOOL)isTypeThemeMarkAnimating {
    return [self isTypePopoverOpen] && [typePopover isThemeMarkAnimating];
}
- (NSUInteger)index {
    if (list) {
        return selectedArticleId ? [[list lumenAccessibilityItemIDs] indexOfObject:selectedArticleId] : NSNotFound;
    }
    if (!selectedArticleId) return NSNotFound;
    for (NSUInteger i = 0; i < [visibleArticles count]; i++) {
        if ([[[visibleArticles objectAtIndex:i] rowKey] isEqualToString:selectedArticleId]) return i;
    }
    return NSNotFound;
}
- (id)initWithHeadlessStore:(LRStore *)customStore {
    self = [super init];
    if (self) {
        store = [customStore retain];
        visits = [NSMutableDictionary new];
        positions = [NSMutableDictionary new];
        history = [NSUndoManager new];
        [history setLevelsOfUndo:50];
        scale = 1.0;
        target = LMSizeTarget;
        barHeight = target + 2 * LMSpace2;
        readerFontSize = LMTypeBodySize;
        [self reload];
    }
    return self;
}
- (LRArticle *)selectedArticle {
    NSUInteger i = [self index];
    return i < [visibleArticles count] ? [visibleArticles objectAtIndex:i] : nil;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [self dismissTypePopover:NO];
    [discoveryService cancel];
    [discoveryService release];
    [summaryCard release]; [summaryKey release];
    [readingTransition setLayoutDelegate:nil];
    [readingTransition stop];
    [readingTransition release];
    [formTransition setLayoutDelegate:nil];
    [formTransition stop];
    [formTransition release];
    [departingOverlay release];
    [addFeedsView removeFromSuperview];
    [addFeedsView release];
    [navigationListVisit release]; [navigationDetailVisit release];
    [articleTextView setDelegate:nil];
    [window setDelegate:nil];
    [saveLock release];
    [window release]; [store release]; [fetcher release]; [history release];
    [selectedFeedId release]; [folder release]; [selectedArticleId release]; [searchQuery release];
    [editingFeedId release];
    [visibleArticles release]; [renderedKey release]; [renderedSource release];
    [positions release]; [visits release]; [bannerText release]; [pendingLink release]; [waitingLists release];
    [super dealloc];
}
- (LRBarButton *)buttonIn:(NSView *)host title:(NSString *)title action:(SEL)action {
    LRBarButton *b = [[[LRBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [b configure:title label:title selected:NO palette:LMPaletteCurrent()];
    [b setTarget:self]; [b setAction:action];
    [host addSubview:b];
    return b;
}
- (LRBarButton *)button:(NSString *)title action:(SEL)action {
    return [self buttonIn:surface title:title action:action];
}
- (LMScrollView *)scrollIn:(NSView *)host document:(NSView *)document {
    LMScrollView *scroll = [[[LMScrollView alloc] initWithFrame:NSMakeRect(0,0,300,400)] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setHasVerticalScroller:YES];
    [scroll setDocumentView:document];
    [host addSubview:scroll];
    return scroll;
}
- (void)startApplication {
    store = [[LRStore alloc] initWithStoragePath:[LRStore defaultStoragePath]];
    if (![store claimLibrary]) {
        NSRunAlertPanel(@"Reader could not open your feeds", @"Another Reader may still be open. Close it, then try again.", @"Close",nil,nil);
        [NSApp terminate:nil];
        return;
    }
    saveLock = [NSLock new];
    opening = [store takesLongToRead];
    if (opening) {
        [store beginReading];
        [NSThread detachNewThreadSelector:@selector(readLibrary:) toTarget:self withObject:[store storagePath]];
    } else {
        [store loadOrSeedDemo];
        [self performSelector:@selector(prepareText) withObject:nil afterDelay:1];
    }
    fetcher = [[LRFeedFetcher alloc] initWithDelegate:self];
    discoveryService = [[LRDiscoveryService alloc] initWithDelegate:self];
    visits = [NSMutableDictionary new]; positions = [NSMutableDictionary new];
    history = [NSUndoManager new];
    [history setLevelsOfUndo:50];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    readerFontSize = LMTypeBodySize * LMZoomTextScale(([ud floatForKey:@"ReaderSize"] ?: LMTypeBodySize) / LMTypeBodySize);
    readerTheme = [ud integerForKey:@"ReaderPalette"] % 4;
    NSString *theme = [[ud stringForKey:@"Theme"] lowercaseString];
    if ([theme isEqual:@"auto"]) readerTheme = LRThemeAuto;
    if ([theme isEqual:@"sepia"]) readerTheme = LRThemeSepia;
    if ([theme isEqual:@"dark"]) readerTheme = LRThemeDark;
    if ([theme isEqual:@"light"]) readerTheme = LRThemeLight;
    readerUseSerif = [ud boolForKey:@"Serif"];
    readingMode = [ud boolForKey:@"ReadingMode"];
    page = readingMode ? LMDetail : LMList;
    window = [[LRReaderWindow alloc] initWithContentRect:NSMakeRect(0,0,1280,820)
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Lumen Reader"];
    [window setReleasedWhenClosed:NO];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,360)];
    [window restoreUtilityGeometry:[ud dictionaryForKey:@"ReaderWindow"]];
    [window setDelegate:(id)self];
    surface = [[[LRSurface alloc] initWithFrame:[[window contentView] bounds]] autorelease];
    [surface setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [window setContentView:surface];
    if (LMHeaderClass()) [LMHeaderClass() attachTo:surface title:@"Reader"];
    navPane = [[[LRPaneView alloc] initWithOwner:self kind:0] autorelease];
    [surface addSubview:navPane];
    listPane = [[[LRPaneView alloc] initWithOwner:self kind:1] autorelease];
    [surface addSubview:listPane];

    sidebar = [[[LRRows alloc] initWithOwner:self navigation:YES] autorelease];
    list = [[[LRRows alloc] initWithOwner:self navigation:NO] autorelease];
    sidebarScroll = [self scrollIn:navPane document:sidebar];
    listScroll = [self scrollIn:listPane document:list];
    articleTextView = [[[LRArticleText alloc] initWithFrame:NSMakeRect(0,0,400,400)] autorelease];
    [articleTextView setEditable:NO]; [articleTextView setSelectable:YES];
    [articleTextView setDelegate:(id)self];
    [articleTextView setHorizontallyResizable:NO]; [articleTextView setVerticallyResizable:YES];
    [[articleTextView textContainer] setWidthTracksTextView:YES];
    articleScroll = [self scrollIn:surface document:articleTextView];
    summaryCard = [[LMSummaryCard alloc] initWithDelegate:self];
    [surface addSubview:summaryCard];

    subscribe = [self button:@"Add Feeds…" action:@selector(showDiscoverPanel:)];
    refresh = [self button:@"Refresh" action:@selector(refreshAllFeeds:)];
    mark = [self button:@"Mark Visible Read" action:@selector(markAllReadAction:)];
    focus = [self button:@"Focus" action:@selector(toggleReadingMode:)];
    more = [self button:@"More" action:@selector(showMore:)];
    toggleSidebar = [self button:@"Toggle Sidebar" action:@selector(toggleSidebar:)];
    [toggleSidebar setIcon:LMIconSidebarLeading];
    folders = [self button:@"Folders" action:@selector(navigateBack:)];
    back = [self button:@"Articles" action:@selector(navigateBack:)];
    importButton = [self buttonIn:navPane title:@"Import…" action:@selector(importOPMLAction:)];
    exportButton = [self buttonIn:navPane title:@"Export…" action:@selector(exportOPMLAction:)];
    filters[0] = [self buttonIn:listPane title:@"All" action:@selector(filterAllAction:)];
    filters[1] = [self buttonIn:listPane title:@"Unread" action:@selector(filterUnreadAction:)];
    filters[2] = [self buttonIn:listPane title:@"Favorites" action:@selector(filterFavoritesAction:)];
    filterMark = [[[LMBarMark alloc] initWithFrame:NSZeroRect] autorelease];
    [listPane addSubview:filterMark];
    searchField = [[[LMBarField alloc] initWithFrame:NSMakeRect(0,0,200,32)] autorelease];
    [searchField setSearchMode:YES];
    [searchField setTarget:self]; [searchField setAction:@selector(searchSubmitted:)];
    [listPane addSubview:searchField];
    prev = [self button:@"Previous Article" action:@selector(selectPreviousArticle:)];
    [prev setGlyph:LRGlyphPrev];
    next = [self button:@"Next Article" action:@selector(selectNextArticle:)];
    [next setGlyph:LRGlyphNext];
    read = [self button:@"Mark Read" action:@selector(toggleSelectedRead:)];
    favorite = [self button:@"Favorite" action:@selector(toggleSelectedFavorite:)];
    [favorite setGlyph:LRGlyphStar];
    type = [self button:@"Text" action:@selector(showType:)];
    [type setGlyph:LRGlyphText];
    copyLink = [self button:@"Copy Link" action:@selector(copySelectedLink:)];
    open = [self button:@"Open" action:@selector(openSelectedLink:)];
    summarize = [self button:@"Summarize" action:@selector(summarizeArticle:)];
    status = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [status setEditable:NO]; [status setSelectable:NO]; [status setDrawsBackground:NO];
    [status setBordered:NO]; [status setBezeled:NO]; [surface addSubview:status];
    [[status cell] setWraps:NO];
    [[status cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    statusAction = [self button:@"Retry" action:@selector(retry:)];
    progress = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
    [surface addSubview:progress];
    feedLoader = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0,0,18,18)] autorelease];
    [feedLoader setActive:NO];
    [surface addSubview:feedLoader];

    emptyOnboardingView = [[[LREmptyOnboardingView alloc] initWithOwner:self] autorelease];
    [emptyOnboardingView setHidden:YES];
    [surface addSubview:emptyOnboardingView];

    formHost = [[[LRPaneView alloc] initWithOwner:self kind:2] autorelease];
    [formHost setHidden:YES];
    [formHost setAcceptingInput:NO];
    [surface addSubview:formHost];

    readingProgress = readingMode ? 1.0 : 0.0;
    readingTransition = [[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
    [readingTransition seek:readingProgress];
    [readingTransition setLayoutDelegate:(id<LMTransitionLayout>)self];

    formProgress = 0.0;
    formTransition = [[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
    [formTransition seek:0.0];
    [formTransition setLayoutDelegate:(id<LMTransitionLayout>)self];

    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(searchChanged:) name:NSControlTextDidChangeNotification object:searchField];
    [center addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(appearanceChanged:) name:GSThemeDidActivateNotification object:nil];
    [center addObserver:self selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];
    [self appearanceChanged:nil];
    [self reload];
    NSString *initialSelect = [ud stringForKey:@"SelectArticle"];
    if ([initialSelect length]) {
        [self selectArticleMatching:initialSelect];
    }
    [window center]; [self reopen:nil];
    [[LMLifetime shared] handleTerminationOnMainThread];
    // Let AppKit finish mapping the window before a fast local feed can
    // publish its result or start an accessibility notification.
    [self performSelector:@selector(openStartupItems) withObject:nil afterDelay:0];
}
- (void)readLibrary:(NSString *)path {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    LRStore *reader = [[[LRStore alloc] initWithStoragePath:path] autorelease];
    [reader loadOrSeedDemo];
    [self performSelectorOnMainThread:@selector(readLibraryFrom:) withObject:reader waitUntilDone:NO];
    [pool drain];
}
- (void)readLibraryFrom:(LRStore *)reader {
    opening = NO;
    [store adoptLibrary:reader];
    [self reload];
    NSString *article = [[NSUserDefaults standardUserDefaults] stringForKey:@"SelectArticle"];
    if ([article length]) [self selectArticleMatching:article];
    [self performSelector:@selector(prepareText) withObject:nil afterDelay:1];
    [self openStartupItems];
    NSArray *lists = [waitingLists autorelease];
    waitingLists = nil;
    for (NSString *path in lists) [self openOPMLFile:path];
}
- (void)openStartupItems {
    if (opening || ![window isVisible]) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *path = [ud stringForKey:@"ImportOPML"], *url = [ud stringForKey:@"SubscribeURL"];
    NSString *selArt = [ud stringForKey:@"SelectArticle"];
    if ([store libraryUnreadable]) return;
    if ([path length]) [self openOPMLFile:path];
    if ([url length]) [self subscribeToURL:url title:nil folder:@"Subscriptions"];
    if ([selArt length] && ([path length] || [url length])) {
        [self selectArticleMatching:selArt];
    }
}
- (void)reopen:(id)sender {
    [window makeKeyAndOrderFront:nil];
    if (page == LMNavigation) [self showFolders:nil];
    else if (page == LMDetail && [self selectedArticle]) [self showDetail:nil];
    else [self showList:nil];
    [NSApp activateIgnoringOtherApps:YES];
}
- (void)appearanceChanged:(NSNotification *)note {
    if (!list) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    scale = MAX(1,MIN(2,[ud doubleForKey:@"LumenTextScale"]));
    rtl = [surface userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    touch = [ud boolForKey:@"LumenTouch"];
    target = MAX(touch ? LMSizeTouchTarget : LMSizeTarget,ceil(LMTypeActionHeight*scale)+LMSpace3);
    barHeight = target + 2*LMSpace2;
    [emptyOnboardingView setTextScale:scale touch:touch rtl:rtl];
    [addFeedsView setTextScale:scale touch:touch rtl:rtl];
    if (!addFeedsView) [form setTextScale:scale touch:touch];
    [searchField setFont:LMFont(LMTypeLabelSize*scale,NO)];
    [searchField setTextColor:LMColorInk()];
    [status setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [status setFont:LMFont(LMTypeCaptionSize*scale,NO)];
    [sidebarScroll setBackgroundColor:LMColorSidebarBg()];
    [listScroll setBackgroundColor:LMColorWindowBg()];
    for (LMScrollView *v in [NSArray arrayWithObjects:sidebarScroll,listScroll,articleScroll,nil]) {
        [v setScrollTextScale:scale]; [[v documentView] setNeedsDisplay:YES];
    }
    [navPane setNeedsDisplay:YES];
    [listPane setNeedsDisplay:YES];
    [formHost setNeedsDisplay:YES];
    if ([self isTypePopoverOpen]) [typePopover syncWithController];
    [self restyleReader];
}
- (void)windowDidResize:(NSNotification *)note {
    if (!list) return;
    if ([readingTransition isRunning]) {
        [readingTransition stop];
        readingProgress = readingMode ? 1.0 : 0.0;
    }
    if ([formTransition isRunning]) {
        [formTransition stop];
        formProgress = [self isOverlayOpen] ? 1.0 : 0.0;
    }
    if ([window firstResponder] == articleTextView || [summaryCard hasFocus]) page = LMDetail;
    if ([window firstResponder] == list || [searchField currentEditor]) page = LMList;
    if ([window firstResponder] == sidebar) page = LMNavigation;
    [self layoutAll];
}

#import "LRLayout.inc"
#import "LRReading.inc"
#import "LRUpdates.inc"
// A list someone chose may be on a drive that answers late: a reader thread
// fetches it, and the window carries on until then.
- (void)openOPMLFile:(NSString *)path {
    if (opening && [path length]) {
        if (!waitingLists) waitingLists = [NSMutableArray new];
        [waitingLists addObject:path];
    }
    if ([store libraryUnreadable] || ![path length]) return;
    [LMLoad open:path work:LMLoadBytes context:[NSNumber numberWithUnsignedLongLong:64ULL << 20] in:window
          target:self action:@selector(opmlFileRead:)];
}

- (void)opmlFileRead:(LMLoad *)load {
    if ([load isStopped]) return;
    if ([load result]) [self importOPMLData:[load result] named:[[load path] lastPathComponent]];
    else [self setBanner:[load failureMessage] isError:YES];
}

- (void)grrFileRead:(LMLoad *)load {
    if ([load isStopped]) return;
    if (![load result]) { [self setBanner:[load failureMessage] isError:YES]; return; }
    NSString *err = nil;
    NSUInteger count = [store importLegacyGrrPlistData:[load result] error:&err];
    if (count > 0) {
        [self saveLibrary];
        [self reload];
        [self setBanner:[NSString stringWithFormat:@"Imported %lu subscription%@ from Grr",
            (unsigned long)count, count == 1 ? @"" : @"s"] isError:NO];
    } else {
        [self setBanner:(err ?: @"There are no feeds in this file.") isError:YES];
    }
}

// Reads at once: for a file that is known to be at hand.
- (BOOL)importOPMLFromPath:(NSString *)path {
    return [self importOPMLData:[NSData dataWithContentsOfFile:path] named:[path lastPathComponent]];
}

- (BOOL)importOPMLData:(NSData *)data named:(NSString *)name {
    if ([store libraryUnreadable]) return NO;
    if (![data length]) {
        [self setBanner:[NSString stringWithFormat:@"“%@” could not be read.", name] isError:YES];
        return NO;
    }
    NSArray *subs = [LROPMLCodec parseOPMLData:data error:NULL];
    if (!subs) {
        [self setBanner:[NSString stringWithFormat:@"“%@” is not a list of feeds, or it is damaged. Nothing was changed.", name] isError:YES];
        return NO;
    }
    NSUInteger count = 0;
    for (LROPMLSubscription *s in subs) {
        if ([store feedWithURL:[s feedURL]]) continue;
        LRFeed *f = [store addFeedWithURL:[s feedURL] title:[s title] folder:[s folderName]];
        if (f) {
            if ([[s siteURL] length]) [f setSiteURL:[s siteURL]];
            count++;
        }
    }
    BOOL saved = [self saveLibrary];
    [self reload];
    if (!saved) return NO;
    [self setBanner:![subs count] ? [NSString stringWithFormat:@"There are no feeds in “%@”.", name] :
        !count ? @"You already have all of these subscriptions." :
        [NSString stringWithFormat:@"Imported %lu subscription%@ from “%@”",
            (unsigned long)count, count == 1 ? @"" : @"s", name] isError:NO];
    return YES;
}

- (BOOL)exportOPMLToPath:(NSString *)path {
    NSData *data = [LROPMLCodec exportOPMLDataForStore:store title:@"Lumen Reader Subscriptions"];
    struct stat info;
    BOOL exists = lstat([path fileSystemRepresentation],&info) == 0;
    if (![[[path pathExtension] lowercaseString] isEqual:@"opml"] ||
        (exists && (!S_ISREG(info.st_mode) || info.st_nlink != 1))) {
        [self setBanner:@"Give the list a name that ends in .opml, and choose an ordinary file." isError:YES];
        return NO;
    }
    NSArray *verified = [LROPMLCodec parseOPMLData:data error:NULL];
    if (!verified || [verified count] != [[store feeds] count] || ![data writeToFile:path atomically:YES]) {
        [self setBanner:@"The list could not be saved there. Choose another folder, or check that there is space left." isError:YES];
        return NO;
    }
    NSUInteger count = [[store feeds] count];
    [self setBanner:[NSString stringWithFormat:@"Exported %lu subscription%@ to “%@”",
        (unsigned long)count, count == 1 ? @"" : @"s", [path lastPathComponent]] isError:NO];
    return YES;
}

- (void)importOPMLAction:(id)sender {
    (void)sender;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Import Feed List"];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    [panel setAllowedFileTypes:[NSArray arrayWithObjects:@"opml", @"xml", nil]];
    if ([panel runModal] == NSOKButton) {
        [self openOPMLFile:[[panel URL] path]];
    }
}

- (void)exportOPMLAction:(id)sender {
    (void)sender;
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setTitle:@"Export Feed List"];
    [panel setAllowedFileTypes:[NSArray arrayWithObject:@"opml"]];
    [panel setNameFieldStringValue:@"Reader Subscriptions.opml"];
    if ([panel runModal] == NSOKButton) {
        NSString *p = [[panel URL] path];
        if ([p length]) [self exportOPMLToPath:p];
    }
}

- (void)importLegacyGrrAction:(id)sender {
    (void)sender;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Import Classic Grr Library"];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    if ([panel runModal] == NSOKButton) {
        NSString *p = [[panel URL] path];
        if ([p length])
            [LMLoad open:p work:LMLoadBytes context:[NSNumber numberWithUnsignedLongLong:64ULL << 20] in:window
                  target:self action:@selector(grrFileRead:)];
    }
}

- (void)showAboutPanel:(id)sender {
    (void)sender;
    NSRunInformationalAlertPanel(@"Lumen Reader",
        @"Modernized GNUstep Grr RSS & Atom Reader for LumenStep.\n\n"
        @"• Native AppKit + LumenKit on Wayland\n"
        @"• Non-executing HTML typography (reuses Grr HTML-Entities.plist)\n"
        @"• XXE-hardened RSS 2.0, RSS 1.0/RDF, Atom 1.0 & OPML 2.0\n"
        @"• Licensed under GPL-3.0-or-later",
        @"OK", nil, nil);
}

// ============================================================================
// Desktop MCP (`org.lumenstep.MCP`) Live App Bridge & CLI `-SelectArticle`
// ============================================================================

static NSString *lrISO8601DateString(NSDate *date) {
    if (!date) return @"";
    NSDateFormatter *df = [[[NSDateFormatter alloc] init] autorelease];
    [df setTimeZone:[NSTimeZone timeZoneWithAbbreviation:@"UTC"]];
    [df setDateFormat:@"yyyy-MM-dd'T'HH:mm:ss'Z'"];
    return [df stringFromDate:date] ?: @"";
}

static NSString *lrBoundedUTF8Text(NSString *raw, NSUInteger maxBytes, BOOL *outTruncated) {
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

static NSString *lrScopeNameForFilter(LRArticleFilter f) {
    switch (f) {
        case LRFilterUnread: return @"unread";
        case LRFilterFavorites: return @"favorites";
        case LRFilterAll:
        default: return @"all";
    }
}

- (LRArticle *)mcpResolveArticleById:(NSString *)rawId query:(NSString *)rawQuery {
    NSString *aid = [rawId isKindOfClass:[NSString class]]
        ? [rawId stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";
    NSString *q = [rawQuery isKindOfClass:[NSString class]]
        ? [rawQuery stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";

    if ([aid length]) {
        for (LRFeed *f in [store feeds]) {
            for (LRArticle *a in [f articles]) {
                if ([[a articleId] isEqualToString:aid] || [[a rowKey] isEqualToString:aid]) {
                    return a;
                }
            }
        }
    }

    NSString *needle = [q length] ? q : aid;
    if (![needle length]) return nil;
    NSString *low = [needle lowercaseString];

    // 1. Exact case-insensitive title match across visibleArticles then all feeds
    for (LRArticle *a in visibleArticles) {
        if ([[[a title] lowercaseString] isEqualToString:low]) return a;
    }
    LRArticle *prefixHit = nil;
    LRArticle *subHit = nil;
    for (LRFeed *f in [store feeds]) {
        for (LRArticle *a in [f articles]) {
            NSString *tLow = [[a title] lowercaseString] ?: @"";
            if ([tLow isEqualToString:low]) return a;
            if (!prefixHit && [tLow hasPrefix:low]) prefixHit = a;
            if (!subHit && [tLow rangeOfString:low].location != NSNotFound) subHit = a;
        }
    }
    if (prefixHit) return prefixHit;
    if (subHit) return subHit;

    // 2. Full-text search fallback (sorted newest-first by articlesForFeedId)
    NSArray *fullMatches = [store articlesForFeedId:nil filter:LRFilterAll searchQuery:needle];
    return [fullMatches count] ? [fullMatches objectAtIndex:0] : nil;
}

- (BOOL)selectArticleMatching:(NSString *)idOrQuery {
    NSString *clean = [idOrQuery isKindOfClass:[NSString class]]
        ? [idOrQuery stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";
    if (![clean length]) return NO;
    LRArticle *targetArt = [self mcpResolveArticleById:clean query:clean];
    if (!targetArt) return NO;

    NSUInteger visIdx = [visibleArticles indexOfObjectIdenticalTo:targetArt];
    if (visIdx == NSNotFound) {
        [selectedFeedId release]; selectedFeedId = nil;
        [folder release]; folder = nil;
        activeFilter = LRFilterAll;
        [searchQuery release]; searchQuery = nil;
        if (searchField) [searchField setStringValue:@""];
        [self reload];
        visIdx = [visibleArticles indexOfObjectIdenticalTo:targetArt];
    }
    if (visIdx == NSNotFound) return NO;
    [self selectArticleAtIndex:visIdx];
    if (window) {
        [self showDetail:nil];
        if ([window isMiniaturized]) [window deminiaturize:nil];
        [window makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
    }
    return YES;
}

- (NSDictionary *)mcpArticleDictionary:(LRArticle *)a maxTextBytes:(NSUInteger)maxBytes fullTextKey:(BOOL)fullKey {
    if (!a) return nil;
    LRFeed *f = [store feedWithId:[a feedId]];
    NSString *safeLink = [LRStore isSafeWebURL:[a link]] ? [a link] : @"";
    BOOL truncated = NO;
    NSString *bounded = lrBoundedUTF8Text([a plainText], maxBytes, &truncated);
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        ([a articleId] ?: @""), @"article_id",
        ([a feedId] ?: @""), @"feed_id",
        ([a title] ?: @""), @"title",
        ([f title] ?: @""), @"feed_title",
        ([f folderName] ?: @""), @"folder",
        ([a author] ?: @""), @"author",
        lrISO8601DateString([a publishedAt]), @"published",
        [NSNumber numberWithDouble:[[a publishedAt] timeIntervalSince1970]], @"published_timestamp",
        [NSNumber numberWithBool:[a isRead]], @"read",
        [NSNumber numberWithBool:[a isFavorite]], @"starred",
        [NSNumber numberWithInteger:[a readingMinutes]], @"reading_minutes",
        safeLink, @"link",
        [NSNumber numberWithBool:truncated], @"truncated",
        nil];
    if (fullKey) {
        [d setObject:bounded forKey:@"text"];
        [d setObject:lrBoundedUTF8Text(bounded, 400, NULL) forKey:@"excerpt"];
    } else {
        [d setObject:bounded forKey:@"excerpt"];
    }
    return d;
}

- (NSDictionary *)lumenMCPContext {
    LRFeed *selFeed = selectedFeedId ? [store feedWithId:selectedFeedId] : nil;
    // Privacy invariant: NEVER expose raw feedURL (which may carry secret query tokens).
    NSString *folderTitle = folder ?: ([selFeed folderName] ?: @"");
    NSString *feedTitle = [selFeed title] ?: @"";
    NSString *scopeLabel = selFeed ? feedTitle : (folder ? folder :
        (activeFilter == LRFilterUnread ? @"Unread" :
         (activeFilter == LRFilterFavorites ? @"Favorites" : @"All Articles")));

    NSMutableDictionary *ctx = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"running",
        [NSNumber numberWithBool:(window != nil && [window isVisible])], @"window_visible",
        [NSNumber numberWithBool:readingMode], @"reading_mode",
        lrScopeNameForFilter(activeFilter), @"scope",
        folderTitle, @"selected_folder",
        (selectedFeedId ?: @""), @"selected_feed_id",
        feedTitle, @"selected_feed_title",
        scopeLabel, @"scope_title",
        (searchQuery ?: @""), @"search_query",
        [NSNumber numberWithUnsignedInteger:[[store feeds] count]], @"feed_count",
        [NSNumber numberWithUnsignedInteger:[store totalArticleCount]], @"total_count",
        [NSNumber numberWithUnsignedInteger:[store totalUnreadCount]], @"unread_count",
        [NSNumber numberWithUnsignedInteger:[store totalFavoriteCount]], @"favorite_count",
        [NSNumber numberWithUnsignedInteger:[visibleArticles count]], @"visible_count",
        nil];

    LRArticle *selArt = [self selectedArticle];
    if (selArt) {
        [ctx setObject:[self mcpArticleDictionary:selArt maxTextBytes:4096 fullTextKey:NO]
                forKey:@"selected_article"];
    }
    return ctx;
}

- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    NSDictionary *safeArgs = [args isKindOfClass:[NSDictionary class]] ? args : [NSDictionary dictionary];

    if ([op isEqualToString:@"open_article"]) {
        NSString *aid = [[safeArgs objectForKey:@"article_id"] isKindOfClass:[NSString class]]
            ? [safeArgs objectForKey:@"article_id"] : @"";
        NSString *q = [[safeArgs objectForKey:@"query"] isKindOfClass:[NSString class]]
            ? [safeArgs objectForKey:@"query"] : @"";
        LRArticle *targetArt = [self mcpResolveArticleById:aid query:q];
        if (!targetArt) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"No matching article found in Reader.", @"error",
                nil];
        }
        NSUInteger visIdx = [visibleArticles indexOfObjectIdenticalTo:targetArt];
        if (visIdx == NSNotFound) {
            [selectedFeedId release]; selectedFeedId = nil;
            [folder release]; folder = nil;
            activeFilter = LRFilterAll;
            [searchQuery release]; searchQuery = nil;
            if (searchField) [searchField setStringValue:@""];
            [self reload];
            visIdx = [visibleArticles indexOfObjectIdenticalTo:targetArt];
        }
        if (visIdx != NSNotFound) {
            [self selectArticleAtIndex:visIdx];
        }
        if (window) {
            [self showDetail:nil];
            if ([window isMiniaturized]) [window deminiaturize:nil];
            [window makeKeyAndOrderFront:nil];
            [NSApp activateIgnoringOtherApps:YES];
        }
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            [self mcpArticleDictionary:targetArt maxTextBytes:4096 fullTextKey:NO], @"article",
            nil];
    }

    if ([op isEqualToString:@"set_scope"]) {
        NSString *sc = [[safeArgs objectForKey:@"scope"] isKindOfClass:[NSString class]]
            ? [[[safeArgs objectForKey:@"scope"] lowercaseString]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            : @"all";
        LRArticleFilter wantFilter = LRFilterAll;
        if (![sc length] || [sc isEqualToString:@"all"]) {
            wantFilter = LRFilterAll;
        } else if ([sc isEqualToString:@"unread"]) {
            wantFilter = LRFilterUnread;
        } else if ([sc isEqualToString:@"favorites"] || [sc isEqualToString:@"starred"]) {
            wantFilter = LRFilterFavorites;
        } else {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                [NSString stringWithFormat:@"Invalid Reader scope: %@", sc], @"error",
                nil];
        }

        if ([safeArgs objectForKey:@"search"] != nil && [safeArgs objectForKey:@"search"] != [NSNull null]) {
            NSString *sq = [[safeArgs objectForKey:@"search"] isKindOfClass:[NSString class]]
                ? [[safeArgs objectForKey:@"search"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                : @"";
            [searchQuery release];
            searchQuery = [sq length] ? [sq copy] : nil;
            if (searchField) [searchField setStringValue:(sq ?: @"")];
        }
        [self setFilter:wantFilter];
        [self reload];
        NSMutableDictionary *res = [NSMutableDictionary dictionaryWithDictionary:[self lumenMCPContext]];
        [res setObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
        return res;
    }

    if ([op isEqualToString:@"set_marker"]) {
        NSString *aid = [[safeArgs objectForKey:@"article_id"] isKindOfClass:[NSString class]]
            ? [[safeArgs objectForKey:@"article_id"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            : @"";
        LRArticle *targetArt = [aid length]
            ? [self mcpResolveArticleById:aid query:nil]
            : [self selectedArticle];
        if (!targetArt) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"No matching article found or selected in Reader.", @"error",
                nil];
        }
        id readObj = [safeArgs objectForKey:@"read"];
        id starObj = [safeArgs objectForKey:@"starred"] ?: [safeArgs objectForKey:@"favorite"];
        BOOL hasRead = (readObj != nil && readObj != [NSNull null] && [readObj respondsToSelector:@selector(boolValue)]);
        BOOL hasStar = (starObj != nil && starObj != [NSNull null] && [starObj respondsToSelector:@selector(boolValue)]);
        if (!hasRead && !hasStar) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"Provide read and/or starred boolean to set_marker.", @"error",
                nil];
        }

        NSString *rKey = [targetArt rowKey];
        BOOL wantChangeRead = hasRead && ([targetArt isRead] != [readObj boolValue]);
        BOOL wantChangeStar = hasStar && ([targetArt isFavorite] != [starObj boolValue]);
        if (wantChangeRead && wantChangeStar) [history beginUndoGrouping];
        if (wantChangeRead) {
            [self applyFlags:[NSDictionary dictionaryWithObject:[NSNumber numberWithBool:[readObj boolValue]] forKey:rKey]
                    favorite:NO];
        }
        if (wantChangeStar) {
            [self applyFlags:[NSDictionary dictionaryWithObject:[NSNumber numberWithBool:[starObj boolValue]] forKey:rKey]
                    favorite:YES];
        }
        if (wantChangeRead && wantChangeStar) [history endUndoGrouping];

        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            [self mcpArticleDictionary:targetArt maxTextBytes:4096 fullTextKey:NO], @"article",
            [NSNumber numberWithUnsignedInteger:[store totalUnreadCount]], @"unread_count",
            [NSNumber numberWithUnsignedInteger:[store totalFavoriteCount]], @"favorite_count",
            nil];
    }

    if ([op isEqualToString:@"list_articles"]) {
        NSString *sc = [[safeArgs objectForKey:@"scope"] isKindOfClass:[NSString class]]
            ? [[[safeArgs objectForKey:@"scope"] lowercaseString]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            : @"all";
        LRArticleFilter filt = LRFilterAll;
        if ([sc isEqualToString:@"unread"]) filt = LRFilterUnread;
        else if ([sc isEqualToString:@"favorites"] || [sc isEqualToString:@"starred"]) filt = LRFilterFavorites;

        NSString *feedFilter = [[safeArgs objectForKey:@"feed"] isKindOfClass:[NSString class]]
            ? [[[safeArgs objectForKey:@"feed"] lowercaseString]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            : @"";
        NSString *q = [[safeArgs objectForKey:@"query"] isKindOfClass:[NSString class]]
            ? [safeArgs objectForKey:@"query"] : @"";
        NSInteger maxRes = [[safeArgs objectForKey:@"max_results"] respondsToSelector:@selector(integerValue)]
            ? [[safeArgs objectForKey:@"max_results"] integerValue] : 25;
        if (maxRes < 1) maxRes = 1;
        if (maxRes > 100) maxRes = 100;

        NSArray *pool = [store articlesForFeedId:nil filter:filt searchQuery:q];
        NSMutableArray *items = [NSMutableArray array];
        NSUInteger totalMatched = 0;
        for (LRArticle *a in pool) {
            if ([feedFilter length]) {
                LRFeed *f = [store feedWithId:[a feedId]];
                NSString *ft = [[f title] lowercaseString] ?: @"";
                NSString *fn = [[f folderName] lowercaseString] ?: @"";
                NSString *fi = [[f feedId] lowercaseString] ?: @"";
                if ([ft rangeOfString:feedFilter].location == NSNotFound &&
                    [fn rangeOfString:feedFilter].location == NSNotFound &&
                    ![fi isEqualToString:feedFilter]) {
                    continue;
                }
            }
            totalMatched++;
            if ((NSInteger)[items count] < maxRes) {
                [items addObject:[self mcpArticleDictionary:a maxTextBytes:360 fullTextKey:NO]];
            }
        }
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            [NSNumber numberWithBool:YES], @"running",
            lrScopeNameForFilter(filt), @"scope",
            [NSNumber numberWithUnsignedInteger:totalMatched], @"total_matches",
            [NSNumber numberWithUnsignedInteger:[store totalUnreadCount]], @"unread_count",
            [NSNumber numberWithUnsignedInteger:[store totalFavoriteCount]], @"favorite_count",
            items, @"articles",
            nil];
    }

    if ([op isEqualToString:@"read_article"]) {
        NSString *aid = [[safeArgs objectForKey:@"article_id"] isKindOfClass:[NSString class]]
            ? [safeArgs objectForKey:@"article_id"] : @"";
        NSString *q = [[safeArgs objectForKey:@"query"] isKindOfClass:[NSString class]]
            ? [safeArgs objectForKey:@"query"] : @"";
        LRArticle *targetArt = [self mcpResolveArticleById:aid query:q];
        if (!targetArt && ![aid length] && ![q length]) {
            targetArt = [self selectedArticle];
        }
        if (!targetArt) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"Article not found in Reader.", @"error",
                nil];
        }
        NSMutableDictionary *res = [NSMutableDictionary dictionaryWithDictionary:
            [self mcpArticleDictionary:targetArt maxTextBytes:65536 fullTextKey:YES]];
        [res setObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
        return res;
    }

    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:NO], @"ok",
        [NSString stringWithFormat:@"Unknown Reader MCP operation: %@", op ?: @""], @"error",
        nil];
}

@end
