// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenBar.h"

// One keyboard stop. Use selectedButton when building a custom focus loop.
@interface LMSegments : NSView {
    id receiver;
    SEL command;
    NSInteger selected;
    LMSegmentMark mark;
    CGFloat symbol;
    BOOL stacked;
    BOOL unequalWidths;
    CGFloat padding;
}
- (id)initWithFrame:(NSRect)frame labels:(NSArray *)labels target:(id)target action:(SEL)action;
- (NSInteger)selectedIndex;
- (void)setSelectedIndex:(NSInteger)index;
- (NSButton *)buttonAtIndex:(NSInteger)index;
- (NSButton *)selectedButton;
// Leave out a choice that does not apply. The others keep their index. Never hide the selected one.
- (void)setSegment:(NSInteger)index hidden:(BOOL)flag;
- (NSInteger)visibleCount;
- (void)setEnabled:(BOOL)flag;
- (BOOL)isEnabled;
- (void)setEqualWidths:(BOOL)flag;
- (BOOL)equalWidths;
// The least room on each side of a label, LMSpace3 unless many labels have to share a line. Never below LMSpace2.
- (void)setSegmentPadding:(CGFloat)pad;
- (CGFloat)minimumSingleLineWidth;
- (void)setSegmentFont:(NSFont *)font;
- (void)setSymbolSize:(CGFloat)size aboveTitle:(BOOL)above;
- (void)drawSymbolAtIndex:(NSInteger)index inRect:(NSRect)rect color:(NSColor *)color;
@end
