// SPDX-License-Identifier: GPL-2.0-or-later
#import "LETable.h"
#import "../kit/LumenLayout.h"
#import <GNUstepGUI/GSHorizontalTypesetter.h>

NSString *const LETableAttribute = @"LETable";
NSString *const LECheckboxAttribute = @"LECheckbox";
static const CGFloat MinimumCell = 24, LongestWord = 160;

typedef struct LERow {
    NSRange glyphs;
    NSRect rect;                // the whole row, in container coordinates
    NSTextContainer *container; // not retained
    LETable *table;             // not retained: the text storage holds it
    BOOL header;
    CGFloat openCell;           // left edge of an empty cell that ends the text, or 0
} LERow;

@interface LETableLayout (Typesetting)
- (void)startAt:(NSUInteger)glyph;
- (const LERow *)rowAt:(NSUInteger)glyph;
- (void)addRow:(LERow)row;
- (NSData *)edgesOf:(LETable *)table at:(NSUInteger)character width:(CGFloat)width;
@end

@interface GSHorizontalTypesetter (LumenLines)
- (int)layoutLineNewParagraph:(BOOL)newParagraph;
@end

@implementation LETable
- (void)dealloc {
    [alignments release];
    [super dealloc];
}
@end

@implementation LECheckbox
@end

typedef struct {
    NSRange glyphs;
    CGFloat width;
    NSUInteger column, line;
} CellLine;

@interface LETableTypesetter : GSHorizontalTypesetter
- (int)layoutRow;
@end
@implementation LETableTypesetter
- (int)layoutGlyphsInLayoutManager:(GSLayoutManager *)manager
                   inTextContainer:(NSTextContainer *)container
              startingAtGlyphIndex:(unsigned int)glyph
          previousLineFragmentRect:(NSRect)previous
                    nextGlyphIndex:(unsigned int *)next
             numberOfLineFragments:(unsigned int)limit {
    [(LETableLayout *)manager startAt:glyph];
    return [super layoutGlyphsInLayoutManager:manager inTextContainer:container startingAtGlyphIndex:glyph
                     previousLineFragmentRect:previous nextGlyphIndex:next numberOfLineFragments:limit];
}
- (int)layoutLineNewParagraph:(BOOL)newParagraph {
    int result = newParagraph ? [self layoutRow] : -1;
    return result < 0 ? [super layoutLineNewParagraph:newParagraph] : result;
}
static void addLine(NSMutableData *lines, NSUInteger from, NSUInteger to, CGFloat width,
                    NSUInteger column, NSUInteger *line) {
    CellLine value = { NSMakeRange(from, to - from), width, column, (*line)++ };
    [lines appendBytes:&value length:sizeof value];
}
// Break one cell at spaces, or inside a word that is wider than its column.
- (void)wrap:(NSRange)cell width:(CGFloat)width column:(NSUInteger)column into:(NSMutableData *)lines {
    NSString *string = [curTextStorage string];
    NSUInteger start = cell.location, gap = start, line = 0;
    CGFloat x = 0, gapWidth = 0, afterGap = 0;
    for (NSUInteger g = cell.location; g < NSMaxRange(cell); g++) {
        unichar ch = [string characterAtIndex:[curLayoutManager characterIndexForGlyphAtIndex:g]];
        if (ch == '\t' || ch == '\n') break;
        CGFloat advance = [curLayoutManager advancementForGlyphAtIndex:g].width;
        if (ch == ' ') { // A space may hang past the edge.
            gapWidth = x;
            x += advance;
            gap = g + 1;
            afterGap = x;
            continue;
        }
        if (ch > 0x2ff0 && ch < 0x9fff && g > start) { // Each CJK character is a word.
            gap = g;
            gapWidth = afterGap = x;
        }
        while (x + advance > width + .5 && g > start) {
            BOOL word = gap > start;
            NSUInteger cut = word ? gap : g;
            addLine(lines, start, cut, word ? gapWidth : x, column, &line);
            x = word ? x - afterGap : 0;
            start = gap = cut;
        }
        x += advance;
    }
    if (NSMaxRange(cell) > start) addLine(lines, start, NSMaxRange(cell), x, column, &line);
}
// Returns what layoutLineNewParagraph: does, or -1 when this is not a row.
- (int)layoutRow {
    LETableLayout *manager = (LETableLayout *)curLayoutManager;
    if (curGlyph) {
        // The last cell can be shorter than its row.
        const LERow *above = [manager rowAt:curGlyph - 1];
        if (above && above->container == curTextContainer) curPoint.y = MAX(curPoint.y, NSMaxY(above->rect));
    }
    BOOL valid = NO;
    [manager glyphAtIndex:curGlyph isValidIndex:&valid];
    if (!valid) return -1;
    NSString *string = [curTextStorage string];
    NSUInteger first = [manager characterIndexForGlyphAtIndex:curGlyph], length = [string length];
    LETable *table = [curTextStorage attribute:LETableAttribute atIndex:first effectiveRange:NULL];
    if (!table) return -1;
    NSRange rest = NSMakeRange(first, length - first);
    NSRange newline = [string rangeOfString:@"\n" options:NSLiteralSearch range:rest];
    if (newline.length) rest.length = NSMaxRange(newline) - first;
    NSRange row = [manager glyphRangeForCharacterRange:rest actualCharacterRange:NULL];

    CGFloat inset = [curTextContainer lineFragmentPadding];
    NSSize container = [curTextContainer containerSize];
    NSData *data = [manager edgesOf:table at:first width:MAX(1, container.width - 2 * inset)];
    const CGFloat *edge = [data bytes];
    NSUInteger columns = [data length] / sizeof *edge;

    // One line height and baseline for the row keeps cells in different faces level.
    CGFloat height = 0, ascent = 0, descent = 0;
    for (NSUInteger g = row.location; g < NSMaxRange(row);) {
        NSRange run;
        NSFont *font = [manager effectiveFontForGlyphAtIndex:g range:&run];
        height = MAX(height, [font defaultLineHeightForFont]);
        ascent = MAX(ascent, [font ascender]);
        descent = MAX(descent, -[font descender]);
        g = MAX(g + 1, NSMaxRange(run));
    }
    height = MAX(height, ascent + descent);
    CGFloat spacing = [(NSParagraphStyle *)[curTextStorage attribute:NSParagraphStyleAttributeName
        atIndex:first effectiveRange:NULL] lineSpacing];

    NSMutableData *lines = [NSMutableData data];
    NSUInteger column = 0, start = row.location;
    for (NSUInteger g = start; g < NSMaxRange(row) && column < columns; g++) {
        BOOL tab = [string characterAtIndex:[manager characterIndexForGlyphAtIndex:g]] == '\t';
        if (!tab && g + 1 < NSMaxRange(row)) continue;
        CGFloat width = edge[column] - (column ? edge[column - 1] : 0) - 2 * table->padX;
        [self wrap:NSMakeRange(start, g + 1 - start) width:MAX(1, width) column:column into:lines];
        start = g + 1;
        column++;
    }
    const CellLine *line = [lines bytes];
    NSUInteger total = [lines length] / sizeof *line, deepest = 0;
    for (NSUInteger i = 0; i < total; i++) deepest = MAX(deepest, line[i].line + 1);
    NSRect rect = NSMakeRect(inset, ceil(curPoint.y), edge[columns - 1],
                             ceil(deepest * (height + spacing) - spacing) + 2 * table->padY);
    if (NSMaxY(rect) > container.height) {
        if (curPoint.y > 0) return 1; // The row starts the next page.
        return -1;                    // Taller than a page: let it flow as text.
    }

    BOOL openEnd = !newline.length && [string characterAtIndex:length - 1] == '\t' && column < columns;
    CGFloat openCell = openEnd ? inset + edge[column - 1] : 0;
    [manager setTextContainer:curTextContainer forGlyphRange:row];
    for (NSUInteger i = 0; i < total; i++) {
        NSUInteger c = line[i].column;
        CGFloat left = (c ? edge[c - 1] : 0) + table->padX, width = MAX(1, edge[c] - left - table->padX);
        NSRect fragment = NSMakeRect(inset + left, NSMinY(rect) + table->padY + line[i].line * (height + spacing),
                                     width, height + spacing);
        NSTextAlignment align = c < [table->alignments count]
            ? (NSTextAlignment)[[table->alignments objectAtIndex:c] intValue] : NSLeftTextAlignment;
        CGFloat shift = MAX(0, width - line[i].width);
        shift = align == NSRightTextAlignment ? shift : align == NSCenterTextAlignment ? floor(shift / 2) : 0;
        NSRect used = fragment;
        used.origin.x += shift;
        used.size.width = line[i].width;
        // The insertion point after the last character is drawn at the end of
        // the used rectangle. An empty last cell has no glyph of its own.
        if (openCell && i + 1 == total) used.size.width = openCell + table->padX - NSMinX(used);
        [manager setLineFragmentRect:fragment forGlyphRange:line[i].glyphs usedRect:used];
        [manager setLocation:NSMakePoint(shift, height - descent) forStartOfGlyphRange:line[i].glyphs];
        NSUInteger last = NSMaxRange(line[i].glyphs) - 1;
        unichar end = [string characterAtIndex:[manager characterIndexForGlyphAtIndex:last]];
        if (end == '\t' || end == '\n') [manager setNotShownAttribute:YES forGlyphAtIndex:last];
    }
    BOOL header = !first || [curTextStorage attribute:LETableAttribute atIndex:first - 1 effectiveRange:NULL] != table;
    [manager addRow:(LERow){ row, rect, curTextContainer, table, header, openCell }];
    curGlyph = NSMaxRange(row);
    curPoint = NSMakePoint(0, NSMaxY(rect));
    return newline.length ? 3 : 0;
}
@end

@implementation LETableLayout
- (id)init {
    if (!(self = [super init])) return nil;
    edges = [[NSMapTable strongToStrongObjectsMapTable] retain];
    pressed = NSNotFound;
    LETableTypesetter *setter = [LETableTypesetter new];
    [self setTypesetter:setter];
    [setter release];
    return self;
}
- (void)dealloc {
    free(rows);
    [edges release];
    [super dealloc];
}
- (void)startAt:(NSUInteger)glyph {
    while (count && NSMaxRange(rows[count - 1].glyphs) > glyph) count--;
    // A changed width or document lays everything out again.
    if (!glyph) [edges removeAllObjects];
}
- (void)addRow:(LERow)row {
    if (count == capacity) {
        capacity = MAX(16, capacity * 2);
        rows = realloc(rows, capacity * sizeof *rows);
    }
    rows[count++] = row;
}
- (const LERow *)rowAt:(NSUInteger)glyph {
    NSUInteger lo = 0, hi = count;
    while (lo < hi) {
        NSUInteger mid = (lo + hi) / 2;
        if (NSMaxRange(rows[mid].glyphs) <= glyph) lo = mid + 1;
        else hi = mid;
    }
    return lo < count && NSLocationInRange(glyph, rows[lo].glyphs) ? &rows[lo] : NULL;
}
- (NSData *)edgesOf:(LETable *)table at:(NSUInteger)character width:(CGFloat)width {
    NSData *known = [edges objectForKey:table];
    if (known) return known;
    NSTextStorage *store = [self textStorage];
    NSString *string = [store string];
    NSRange whole;
    [store attribute:LETableAttribute atIndex:character longestEffectiveRange:&whole
             inRange:NSMakeRange(0, [store length])];
    NSRange run = [self glyphRangeForCharacterRange:whole actualCharacterRange:NULL];
    NSMutableData *naturals = [NSMutableData data], *minimums = [NSMutableData data];
    NSUInteger column = 0, columns = 0;
    CGFloat cell = 0, word = 0, longest = 0;
    for (NSUInteger g = run.location; g <= NSMaxRange(run); g++) {
        unichar ch = g < NSMaxRange(run)
            ? [string characterAtIndex:[self characterIndexForGlyphAtIndex:g]] : '\n';
        if (ch != '\t' && ch != '\n') {
            CGFloat advance = [self advancementForGlyphAtIndex:g].width;
            cell += advance;
            word = ch == ' ' ? 0 : word + advance;
            longest = MAX(longest, word);
            continue;
        }
        if (column == columns) {
            columns++;
            [naturals setLength:columns * sizeof(CGFloat)];
            [minimums setLength:columns * sizeof(CGFloat)];
        }
        CGFloat *natural = (CGFloat *)[naturals mutableBytes] + column;
        CGFloat *minimum = (CGFloat *)[minimums mutableBytes] + column;
        CGFloat pad = 2 * table->padX;
        *natural = MAX(*natural, MAX(MinimumCell, ceil(cell) + 1) + pad);
        *minimum = MIN(*natural, MAX(*minimum, MAX(MinimumCell, MIN(LongestWord, ceil(longest) + 1)) + pad));
        cell = word = longest = 0;
        column = ch == '\t' ? column + 1 : 0;
    }
    NSMutableData *result = [NSMutableData dataWithLength:columns * sizeof(CGFloat)];
    CGFloat *edge = [result mutableBytes];
    LMTableColumnWidths([naturals bytes], [minimums bytes], columns, width, edge);
    for (NSUInteger c = 1; c < columns; c++) edge[c] += edge[c - 1];
    [edges setObject:result forKey:table];
    return result;
}
// GNUstep keeps the lines around an edit, and could resume in the middle of a row.
- (void)textStorage:(NSTextStorage *)store edited:(unsigned int)mask range:(NSRange)range
     changeInLength:(int)change invalidatedRange:(NSRange)invalid {
    if (count) {
        [self invalidateLayoutForCharacterRange:NSMakeRange(0, 0) isSoft:NO actualCharacterRange:NULL];
        count = 0;
    }
    [edges removeAllObjects];
    [super textStorage:store edited:mask range:range changeInLength:change invalidatedRange:invalid];
}

// Cells side by side break the rule that lines follow each other down the
// page. AppKit's searches by position rely on it, so treat a row as one band.
- (NSRect)bandAt:(NSUInteger)glyph range:(NSRange *)range {
    const LERow *row = [self rowAt:glyph];
    if (!row) return [self lineFragmentRectForGlyphAtIndex:glyph effectiveRange:range];
    *range = row->glyphs;
    return row->rect;
}
- (NSUInteger)firstBandIn:(NSRange)all after:(CGFloat)y byTop:(BOOL)top {
    NSUInteger lo = all.location, hi = NSMaxRange(all);
    while (lo < hi) {
        NSRange band;
        NSRect r = [self bandAt:(lo + hi) / 2 range:&band];
        if ((top ? NSMinY(r) : NSMaxY(r)) > y) hi = MAX(lo, band.location);
        else lo = NSMaxRange(band);
    }
    return lo;
}
- (NSRange)glyphRangeForBoundingRect:(NSRect)bounds inTextContainer:(NSTextContainer *)container {
    NSRange usual = [super glyphRangeForBoundingRect:bounds inTextContainer:container];
    if (!count) return usual;
    NSRange all = [self glyphRangeForTextContainer:container];
    NSUInteger first = [self firstBandIn:all after:NSMinY(bounds) byTop:NO];
    NSUInteger last = [self firstBandIn:all after:NSMaxY(bounds) byTop:YES];
    return last > first ? NSMakeRange(first, last - first) : NSMakeRange(0, 0);
}
- (unichar)characterOfGlyph:(NSUInteger)glyph {
    return [[[self textStorage] string] characterAtIndex:[self characterIndexForGlyphAtIndex:glyph]];
}
// The line of the cell under a point. Space around a cell's text belongs to it.
- (NSRange)lineIn:(const LERow *)row at:(NSPoint)point {
    NSRange found = NSMakeRange(NSNotFound, 0), line;
    CGFloat column = 0;
    for (NSUInteger g = row->glyphs.location; g < NSMaxRange(row->glyphs); g = NSMaxRange(line)) {
        NSRect r = [self lineFragmentRectForGlyphAtIndex:g effectiveRange:&line];
        CGFloat left = NSMinX(r) - row->table->padX;
        BOOL another = left <= point.x && left > column;
        if (!found.length || another || (left == column && NSMinY(r) <= point.y)) {
            found = line;
            column = left;
        }
    }
    return found;
}
- (NSUInteger)glyphIndexForPoint:(NSPoint)point inTextContainer:(NSTextContainer *)container
  fractionOfDistanceThroughGlyph:(CGFloat *)fraction {
    [self glyphRangeForTextContainer:container];
    const LERow *row = NULL;
    for (NSUInteger i = 0; i < count && !row; i++)
        if (rows[i].container == container && point.y >= NSMinY(rows[i].rect) && point.y < NSMaxY(rows[i].rect))
            row = &rows[i];
    if (!row) return [super glyphIndexForPoint:point inTextContainer:container fractionOfDistanceThroughGlyph:fraction];
    CGFloat part = 0;
    if (!fraction) fraction = &part;
    *fraction = 0;
    if (row->openCell && point.x >= row->openCell) {
        *fraction = 1;
        return NSMaxRange(row->glyphs) - 1;
    }
    NSRange line = [self lineIn:row at:point];
    CGFloat x = NSMinX([self lineFragmentRectForGlyphAtIndex:line.location effectiveRange:NULL]) +
        [self locationForGlyphAtIndex:line.location].x;
    for (NSUInteger g = line.location; g < NSMaxRange(line); g++) {
        if ([self notShownAttributeForGlyphAtIndex:g]) return g;
        CGFloat advance = [self advancementForGlyphAtIndex:g].width;
        if (point.x < x + advance) {
            *fraction = MAX(0, (point.x - x) / advance);
            return g;
        }
        x += advance;
    }
    // Past the end of a wrapped line. Stay on it, before the space it broke at.
    *fraction = [self characterOfGlyph:NSMaxRange(line) - 1] == ' ' ? 0 : 1;
    return NSMaxRange(line) - 1;
}
- (unsigned int)characterIndexMoving:(GSInsertionPointMovementDirection)direction
                  fromCharacterIndex:(unsigned int)from
              originalCharacterIndex:(unsigned int)original
                            distance:(float)distance {
    NSUInteger length = [[self textStorage] length];
    NSTextContainer *container = [[self textContainers] firstObject];
    if (container) [self glyphRangeForTextContainer:container];
    BOOL up = direction == GSInsertionPointMoveUp, down = direction == GSInsertionPointMoveDown;
    if (!count || !length || (!up && !down && !distance))
        return [super characterIndexMoving:direction fromCharacterIndex:from
                    originalCharacterIndex:original distance:distance];

    NSUInteger glyph = [self glyphRangeForCharacterRange:NSMakeRange(MIN(from, length - 1), 1)
                                    actualCharacterRange:NULL].location;
    const LERow *row = from < length || [self characterOfGlyph:glyph] != '\n' ? [self rowAt:glyph] : NULL;
    NSRange line = NSMakeRange(0, 0);
    NSRect rect = NSZeroRect;
    if (row) rect = [self lineFragmentRectForGlyphAtIndex:glyph effectiveRange:&line];

    if (!up && !down) { // Home and End stay in the cell.
        if (!row) return [super characterIndexMoving:direction fromCharacterIndex:from
                              originalCharacterIndex:original distance:distance];
        if (from == length && row->openCell) return from;
        if (direction == GSInsertionPointMoveLeft) return [self characterIndexForGlyphAtIndex:line.location];
        NSUInteger last = NSMaxRange(line) - 1, character = [self characterIndexForGlyphAtIndex:last];
        return [self notShownAttributeForGlyphAtIndex:last] || [self characterOfGlyph:last] == ' '
            ? character : MIN(length, character + 1);
    }

    NSRect caret = [self insertionPointRectForCharacterIndex:from inTextContainer:container];
    CGFloat y;
    if (distance) y = NSMidY(caret) + (up ? -distance : distance);
    else {
        NSRect edge = caret;
        if (row) {
            // Another line of the same cell, or the row above or below.
            NSUInteger beside = up ? line.location - 1 : NSMaxRange(line);
            BOOL more = (!up || line.location > row->glyphs.location) && NSLocationInRange(beside, row->glyphs) &&
                NSMinX([self lineFragmentRectForGlyphAtIndex:beside effectiveRange:NULL]) == NSMinX(rect);
            if (!more) edge = row->rect;
        }
        y = up ? NSMinY(edge) - 1 : NSMaxY(edge) + 1;
    }
    if (y < 0) return 0;
    if ([self extraLineFragmentTextContainer] == container && y >= NSMinY([self extraLineFragmentRect])) return length;
    if (y >= NSMaxY([self usedRectForTextContainer:container])) return length;
    NSPoint target = NSMakePoint(NSMinX([self insertionPointRectForCharacterIndex:original
                                                                 inTextContainer:container]), y);
    CGFloat fraction = 0;
    NSUInteger hit = [self glyphIndexForPoint:target inTextContainer:container
               fractionOfDistanceThroughGlyph:&fraction];
    if (hit == NSNotFound) return from;
    NSUInteger character = [self characterIndexForGlyphAtIndex:hit];
    [self lineFragmentRectForGlyphAtIndex:hit effectiveRange:&line];
    // The far side of a wrapped line's last character is the next line's start.
    if (fraction > .5 && [self characterOfGlyph:hit] != '\n' &&
        (hit + 1 < NSMaxRange(line) || character + 1 == length)) character++;
    return character;
}
// The font may lack ☐ and ☑, or a stand-in may draw them at any width. Give the
// box one width where glyphs are stored, so layout, drawing and clicks agree.
- (void)insertGlyphs:(const NSGlyph *)list withAdvancements:(const NSSize *)advancements length:(NSUInteger)length
    forStartingGlyphAtIndex:(NSUInteger)glyph characterIndex:(NSUInteger)index {
    NSTextStorage *store = [self textStorage];
    NSSize sizes[MAX(length, 1)];
    memcpy(sizes, advancements, length * sizeof *sizes);
    for (NSUInteger i = index; i < MIN(index + length, [store length]); i++)
        if ([store attribute:LECheckboxAttribute atIndex:i effectiveRange:NULL])
            sizes[i - index].width = [[store attribute:NSFontAttributeName atIndex:i effectiveRange:NULL] pointSize];
    [super insertGlyphs:list withAdvancements:sizes length:length forStartingGlyphAtIndex:glyph characterIndex:index];
}
- (NSRect)checkboxRectAt:(NSUInteger)character {
    NSTextStorage *store = [self textStorage];
    if (character >= [store length] ||
        ![store attribute:LECheckboxAttribute atIndex:character effectiveRange:NULL]) return NSZeroRect;
    NSUInteger glyph = [self glyphRangeForCharacterRange:NSMakeRange(character, 1) actualCharacterRange:NULL].location;
    NSPoint line = [self lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL].origin;
    NSPoint start = [self locationForGlyphAtIndex:glyph];
    CGFloat size = [[store attribute:NSFontAttributeName atIndex:character effectiveRange:NULL] pointSize];
    CGFloat side = round(size);
    // Centered on the capitals beside it.
    return NSMakeRect(round(line.x + start.x),
                      round(line.y + start.y - size * .36 - side / 2), side, side);
}
- (void)drawCheckbox:(LECheckbox *)box in:(NSRect)r pressed:(BOOL)down {
    const LMPalette *p = &box->palette;
    CGFloat radius = NSWidth(r) * LMRadiusCheckbox / LMSizeChoiceMark, rule = LMStrokeRule;
    unsigned fill = box->on ? p->accentFill : p->fieldBg;
    if (down) fill = LMMixHex(fill, box->on ? 0 : p->ink, LMOpacityPressed);
    [LMRawColor(box->on ? p->accentFill : p->fieldBorder) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
    [LMRawColor(fill) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, rule, rule) xRadius:radius - rule yRadius:radius - rule] fill];
    if (!box->on) return;
    NSBezierPath *check = LMCheckPath(r, YES);
    [check setLineWidth:NSWidth(r) * LMStrokeFocus / LMSizeChoiceMark];
    [LMRawColor(p->onAccent) setStroke];
    [check stroke];
}
// Text as usual, with a control in place of each ☐ and ☑.
- (void)drawGlyphsForGlyphRange:(NSRange)range atPoint:(NSPoint)origin {
    if (!range.length) return;
    NSTextStorage *store = [self textStorage];
    NSRange characters = [self characterRangeForGlyphRange:range actualGlyphRange:NULL], run;
    NSUInteger from = range.location;
    for (NSUInteger i = characters.location; i < NSMaxRange(characters); i = NSMaxRange(run)) {
        LECheckbox *box = [store attribute:LECheckboxAttribute atIndex:i longestEffectiveRange:&run inRange:characters];
        if (!box) continue;
        NSRange glyph = [self glyphRangeForCharacterRange:run actualCharacterRange:NULL];
        if (glyph.location > from)
            [super drawGlyphsForGlyphRange:NSMakeRange(from, glyph.location - from) atPoint:origin];
        from = NSMaxRange(glyph);
        [self drawCheckbox:box in:NSOffsetRect([self checkboxRectAt:i], origin.x, origin.y) pressed:i == pressed];
    }
    if (from < NSMaxRange(range))
        [super drawGlyphsForGlyphRange:NSMakeRange(from, NSMaxRange(range) - from) atPoint:origin];
}
- (void)drawBlocksInRect:(NSRect)rect container:(NSTextContainer *)container atPoint:(NSPoint)origin {
    [self glyphRangeForTextContainer:container];
    for (NSUInteger i = 0; i < count; i++) {
        const LERow *row = &rows[i];
        if (row->container != container || !NSIntersectsRect(row->rect, rect)) continue;
        NSRect r = NSOffsetRect(row->rect, origin.x, origin.y);
        if (row->header) {
            [LMRawColor(row->table->headerFill) setFill];
            NSRectFill(r);
        }
        [LMRawColor(row->table->border) setFill];
        BOOL top = row->header || !i || rows[i - 1].container != container;
        if (top) NSRectFill(NSMakeRect(NSMinX(r), NSMinY(r), NSWidth(r), 1));
        NSRectFill(NSMakeRect(NSMinX(r), NSMaxY(r) - 1, NSWidth(r), 1));
        NSRectFill(NSMakeRect(NSMinX(r), NSMinY(r), 1, NSHeight(r)));
        NSData *data = [edges objectForKey:row->table];
        const CGFloat *edge = [data bytes];
        for (NSUInteger c = 0; c < [data length] / sizeof *edge; c++)
            NSRectFill(NSMakeRect(NSMinX(r) + edge[c] - 1, NSMinY(r), 1, NSHeight(r)));
    }
}
@end
