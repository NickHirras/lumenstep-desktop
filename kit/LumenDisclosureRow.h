// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenBar.h"

// One line of a log or an outline that opens in place. From the leading edge: a chevron that turns, an
// optional symbol, the label, a few words that belong to it and, at the far edge, how it went.
//
//     [row setSymbol:LMIconDocument ink:nil];
//     [row setLabel:path suffix:nil trailing:lines];
//     [row setSpoken:@"Read desktop/NativeDock.inc" help:wholePath];
//     [row setExpanded:open];
//     [row setFrame:NSMakeRect(x, y, width, [row rowHeight])];
//
// Only the label is cut when the line is too short, and -isCut says so. Give the whole of it as help, and
// show it when the row is opened. Pointer, Space and Return send the action. The row never opens itself: the
// owner keeps what is open by a stable key, lays out what belongs under the row, and calls -setExpanded:.
// What is under a row starts at -labelInset. Follow docs/hig/controls.md, "Logs that open in place".
@interface LMDisclosureRow : LMBarButton {
    NSAttributedString *rowLabel, *rowSuffix, *rowTrailing, *cutLabel;
    NSString *spokenName;
    NSColor *symbolInk;
    NSInteger rowSymbol;
    CGFloat textScale, cutWidth, suffixWidth, trailingWidth;
    BOOL expanded, chevronHidden, cutsStart, isCut;
}
- (void)setLabel:(NSAttributedString *)label suffix:(NSAttributedString *)suffix trailing:(NSAttributedString *)trailing;
// The accessible name, or the label when there is none, and the tooltip. The expanded state is told apart.
- (void)setSpoken:(NSString *)name help:(NSString *)help;
- (void)setSymbol:(NSInteger)icon ink:(NSColor *)ink;   // -1 for none. A nil ink is the quiet one.
- (void)setExpanded:(BOOL)open;
- (BOOL)isExpanded;
- (void)setShowsChevron:(BOOL)flag;   // A line with nothing to open yet keeps the chevron's room.
- (void)setCutsStart:(BOOL)flag;      // For a path, whose end says the most.
- (void)setTextScale:(CGFloat)scale;
- (BOOL)isCut;
- (CGFloat)rowHeight;
- (CGFloat)labelInset;
@end
