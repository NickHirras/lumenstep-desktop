// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenBar.h"
#import "LumenScroll.h"
#import "LumenIcons.h"
#import "LumenMotion.h"

typedef struct {
    CGFloat gap;
    CGFloat minTabWidth;
    CGFloat maxTabWidth;
    CGFloat tabWidth;
    CGFloat stride;
    CGFloat contentWidth;
    CGFloat viewportWidth;
    BOOL overflows;
} LMTabStripMetrics;

// Compute the minimum header slot width needed to keep a horizontal tab strip
// integrated inside the shared 48-unit header. Adding hysteresis when already
// separated prevents flicker while resizing across the promotion threshold.
static inline CGFloat LMTabStripHeaderMinimum(NSUInteger tabCount, CGFloat trailingWidth,
                                              CGFloat textScale, BOOL currentlySeparate) {
    CGFloat scale = MAX(1.0, MIN(2.0, textScale > 0 ? textScale : 1.0));
    CGFloat count = (CGFloat)MAX((NSUInteger)1, tabCount);
    return count * round(LMSizeTabHeaderMin * scale) + MAX(0.0, trailingWidth)
           + (currentlySeparate ? (CGFloat)LMSpace2 : 0.0);
}

// Compute uniform tab widths, shrinking from LMSizeTabMax down to LMSizeTabMin
// before overflowing into a horizontal scroll viewport. Ultra-compact tracks
// clamp each tab slot to 2 * LMSizeTarget so primary and close targets stay >= 32.
static inline LMTabStripMetrics LMTabStripMeasure(CGFloat availableWidth, NSUInteger tabCount,
                                                  CGFloat textScale) {
    LMTabStripMetrics m = {0};
    CGFloat scale = MAX(1.0, MIN(2.0, textScale > 0 ? textScale : 1.0));
    CGFloat avail = MAX(0.0, availableWidth);
    m.gap = (CGFloat)LMSpace1;
    m.minTabWidth = round(LMSizeTabMin * scale);
    m.maxTabWidth = round(LMSizeTabMax * scale);
    if (avail < m.minTabWidth) {
        m.minTabWidth = (CGFloat)(2 * LMSizeTarget);
    }
    if (m.maxTabWidth < m.minTabWidth) m.maxTabWidth = m.minTabWidth;
    if (tabCount == 0 || avail <= 0.0) return m;

    CGFloat totalGaps = m.gap * (CGFloat)(tabCount - 1);
    CGFloat ideal = floor((avail - totalGaps) / (CGFloat)tabCount);
    if (ideal >= m.minTabWidth) {
        m.tabWidth = MIN(m.maxTabWidth, ideal);
    } else {
        m.tabWidth = m.minTabWidth;
    }
    m.stride = m.tabWidth + m.gap;
    m.contentWidth = (CGFloat)tabCount * m.tabWidth + totalGaps;
    m.overflows = (m.contentWidth > avail + 0.5);
    m.viewportWidth = m.overflows ? avail : MIN(avail, m.contentWidth);
    return m;
}

static inline NSInteger LMTabSlotAtPoint(NSRect docBounds, NSPoint ptInDoc,
                                         CGFloat stride, NSUInteger count, BOOL rtl) {
    if (count == 0 || stride <= 0.0) return -1;
    CGFloat x = rtl ? (NSWidth(docBounds) - ptInDoc.x) : ptInDoc.x;
    NSInteger slot = (NSInteger)floor(x / stride);
    return (slot >= 0 && (NSUInteger)slot < count) ? slot : -1;
}

@class LMTabScrollView, LMTabItemButton;

@protocol LMTabStripDragDelegate <NSObject>
- (LMTabScrollView *)tabStripScrollViewForButton:(LMTabItemButton *)button;
- (CGFloat)tabStripStrideForButton:(LMTabItemButton *)button;
- (NSUInteger)tabStripCountForButton:(LMTabItemButton *)button;
- (void)tabStripPreviewDropIndex:(NSInteger)slot forButton:(LMTabItemButton *)button;
- (void)tabStripMoveButton:(LMTabItemButton *)button toIndex:(NSUInteger)index;
@optional
- (BOOL)tabStripCanInteractWithButton:(LMTabItemButton *)button;
- (BOOL)tabStripCanReorderButton:(LMTabItemButton *)button;
- (BOOL)tabStripCanDetachButton:(LMTabItemButton *)button;
- (void)tabStripDetachButton:(LMTabItemButton *)button;
- (void)tabStripButton:(LMTabItemButton *)button hovered:(BOOL)hovered;
@end

// Shared horizontal tab item button with middle truncation (LMFitTabLabel),
// unified LMPillMark compatibility, dirty dot or leading symbol, middle-click
// close forwarding, keyboard focus auto-reveal, and optional drag reorder/detach.
@interface LMTabItemButton : LMBarButton {
    id<LMTabStripDragDelegate> dragDelegate;
    LMBarButton *closeControl;
    CGFloat itemScale;
    BOOL reservesCloseSlot;
    BOOL pointerDown;
    BOOL dragging;
    BOOL detaching;
    BOOL trackingDrag;
    BOOL cancelRequested;
}
- (void)setDragDelegate:(id<LMTabStripDragDelegate>)delegate;
- (id<LMTabStripDragDelegate>)dragDelegate;
- (void)setCloseControl:(LMBarButton *)control;
- (LMBarButton *)closeControl;
- (void)setReservesCloseSlot:(BOOL)flag;
- (BOOL)reservesCloseSlot;
- (void)setTextScale:(CGFloat)scale;
- (CGFloat)textScale;
- (void)setPointerDown:(BOOL)down dragging:(BOOL)isDragging;
- (void)setDetaching:(BOOL)flag;
- (BOOL)isDetaching;
- (BOOL)isMotionActive;
- (BOOL)cancelActiveDrag;
- (CGFloat)leadingSlotWidthForScale:(CGFloat)scale;
- (void)drawLeadingInRect:(NSRect)slot
                  palette:(LMPalette)colors
                    scale:(CGFloat)scale
                    press:(CGFloat)press
                      rtl:(BOOL)rtl;
@end

// Flipped transparent document container for horizontal tabs. Draws subtle
// vertical separators between adjacent inactive, unhovered tab slots.
@interface LMTabDocumentView : NSView {
    NSUInteger dividerCount;
    CGFloat dividerStride;
    CGFloat dividerGap;
    NSInteger activeSlot;
    NSInteger hoveredSlot;
    NSInteger dropSlot;
    BOOL dividerRTL;
    LMPalette dividerPalette;
}
- (void)setDividerSlots:(NSUInteger)count
                 stride:(CGFloat)stride
                    gap:(CGFloat)gap
            activeIndex:(NSInteger)activeIndex
           hoveredIndex:(NSInteger)hoveredIndex
              dropIndex:(NSInteger)dropIndex
                    rtl:(BOOL)rtl
                palette:(LMPalette)colors;
@end

@class LMTabFadeOverlay;

// Horizontal clipped scrolling viewport for tab strips with non-interactive edge
// fades, wheel/touchpad horizontal routing, momentum coasting, spring reveal,
// and drag-reorder edge auto-scrolling.
@interface LMTabScrollView : LMScrollView {
    LMTabFadeOverlay *fadeOverlay;
    LMSpring scrollSpring;
    NSTimeInterval scrollRequested;
    BOOL scrollAnimating;
    BOOL inTile;
    BOOL rtl;
    BOOL userPositioned;
    NSColor *fadeSurfaceColor;
}
- (void)setFadeSurfaceColor:(NSColor *)color;
- (NSColor *)fadeSurfaceColor;
- (void)setRTL:(BOOL)flag;
- (BOOL)isRTL;
- (CGFloat)scrollOffset;
- (CGFloat)maxScrollOffset;
- (BOOL)isOverflowing;
- (BOOL)isScrollAnimating;
- (void)cancelScrollAnimation;
- (void)setScrollOffset:(CGFloat)x animated:(BOOL)animated;
- (void)revealRect:(NSRect)rect animated:(BOOL)animated;
- (void)clampScrollOffset;
- (CGFloat)autoscrollForDragPoint:(NSPoint)ptInScroll elapsed:(NSTimeInterval)dt;
- (void)refreshFadeOverlay;
- (BOOL)fadeLeadingVisible;
- (BOOL)fadeTrailingVisible;
@end

@interface NSView (LMTabSlotOwner)
- (BOOL)lumenIsTabSlotHovered;
- (void)lumenTabCloseStateDidChange;
- (void)lumenClearTabCloseReference:(id)sender;
@end

// Draw a tab title inside textRect, preserving structured suffixes (disambiguators,
// Terminal ordinal+path, or short file extensions when enough stem fits) and
// soft-fading plain titles or scratch prose at the trailing edge without wasting
// space on an ellipsis.
void LMDrawTabLabel(NSString *rawTitle, NSRect textRect, CGFloat restingWidth,
                    NSDictionary *attrs, NSColor *inkColor, BOOL rtl);

// Subordinate per-tab close control that stays visible on the active tab,
// reveals on hover or keyboard focus on inactive tabs (reclaiming trailing
// label width at rest), and preserves middle-click and AT-SPI close.
@interface LMTabCloseButton : LMBarButton {
    LMBarButton *ownerTab;
    LMSpring revealSpring;
    NSTimeInterval revealRequested;
    BOOL revealInitialized;
    BOOL tabActive;
    CGFloat closeScale;
}
- (void)setOwnerTab:(LMBarButton *)tabButton;
- (LMBarButton *)ownerTab;
- (void)setTabActive:(BOOL)active;
- (BOOL)isTabActive;
- (BOOL)isCloseHovered;
- (BOOL)isCloseInteractive;
- (CGFloat)closeRevealProgress;
- (void)syncCloseReveal;
- (void)setTextScale:(CGFloat)scale;
@end

// Compact All Tabs button that shows a chevron when all tabs fit and morphs into
// a count + chevron pill (e.g. "12 v") when the strip overflows.
@interface LMTabOverflowButton : LMBarButton {
    NSUInteger tabCount;
    BOOL overflowing;
    CGFloat textScale;
}
- (NSUInteger)tabCount;
- (BOOL)isOverflowing;
- (CGFloat)preferredWidthForScale:(CGFloat)scale;
- (void)configureTabCount:(NSUInteger)count
              overflowing:(BOOL)overflowing
                   active:(BOOL)active
                  palette:(LMPalette)colors
                textScale:(CGFloat)scale;
@end
