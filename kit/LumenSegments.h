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
}
- (id)initWithFrame:(NSRect)frame labels:(NSArray *)labels target:(id)target action:(SEL)action;
- (NSInteger)selectedIndex;
- (void)setSelectedIndex:(NSInteger)index;
- (NSButton *)buttonAtIndex:(NSInteger)index;
- (NSButton *)selectedButton;
- (void)setEnabled:(BOOL)flag;
- (BOOL)isEnabled;
- (void)setEqualWidths:(BOOL)flag;
- (BOOL)equalWidths;
- (CGFloat)minimumSingleLineWidth;
- (void)setSegmentFont:(NSFont *)font;
- (void)setSymbolSize:(CGFloat)size aboveTitle:(BOOL)above;
- (void)drawSymbolAtIndex:(NSInteger)index inRect:(NSRect)rect color:(NSColor *)color;
@end
