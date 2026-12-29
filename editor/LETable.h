// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "../kit/LumenKit.h"
#import "../kit/LumenPrint.h"

// GNUstep's typesetter ignores NSTextTable. A table stays ordinary text, with
// a tab between cells and a line for each row, so editing, Find and the source
// mapping work as they do elsewhere. Only its layout differs: each cell wraps
// inside its own column. Every character of a table carries one shared LETable.
extern NSString *const LETableAttribute;

@interface LETable : NSObject {
  @public
    NSArray *alignments; // NSNumber of NSTextAlignment, by column
    unsigned int border, headerFill;
    CGFloat padX, padY;
}
@end

// A checkbox is one character, ☐ or ☑, drawn as a control. It copies and is
// read aloud as that character.
extern NSString *const LECheckboxAttribute;

@interface LECheckbox : NSObject {
  @public
    BOOL on;
    LMPalette palette;
}
@end

struct LERow;
@interface LETableLayout : NSLayoutManager <LMTextPrintBlocks> {
    struct LERow *rows; // laid out so far, in text order
    NSUInteger count, capacity;
    NSMapTable *edges;  // LETable to NSData of CGFloat: right edge of each column
  @public
    NSUInteger pressed; // character of the checkbox under the pointer's button, or NSNotFound
}
// The box in container coordinates, or an empty rectangle for other characters.
- (NSRect)checkboxRectAt:(NSUInteger)character;
// Header fill, grid and outline, behind the text and any selection.
- (void)drawBlocksInRect:(NSRect)rect container:(NSTextContainer *)container atPoint:(NSPoint)origin;
@end
