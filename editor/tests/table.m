// SPDX-License-Identifier: GPL-2.0-or-later
// A formatted table keeps each cell in its own column, on screen and on paper,
// while the pointer, the arrow keys and typing still reach the right source.
#import "LEEditor.h"
#include <assert.h>

static NSString *const Waves =
    @"| Done | Wave | Scope |\n| --- | --- | --- |\n"
     "| [X] | **First** | 3A + 3B — Writing experience, physical pages, PDFs and annotation |\n"
     "| [ ] | **Second** | 3C + 3D — Handwriting intelligence and contextual agents |\n"
     "| [ ] | **Third** | 3E + 3F — Living project notebooks and professional creative tools\n\n\n";

static NSRect caret(LEText *v, NSUInteger i) {
    return [[v layoutManager] insertionPointRectForCharacterIndex:i inTextContainer:[v textContainer]];
}
static NSUInteger at(LEText *v, NSString *s) {
    NSRange r = [[v string] rangeOfString:s];
    assert(r.length);
    return r.location;
}
static NSUInteger hit(LEText *v, NSPoint p) {
    CGFloat part = 0;
    NSUInteger g = [[v layoutManager] glyphIndexForPoint:p inTextContainer:[v textContainer]
                          fractionOfDistanceThroughGlyph:&part];
    NSUInteger i = [[v layoutManager] characterIndexForGlyphAtIndex:g];
    return i + (part > .5 && [[v string] characterAtIndex:i] != '\n');
}
static NSRect lineOf(LEText *v, NSUInteger i) {
    NSLayoutManager *lm = [v layoutManager];
    return [lm lineFragmentRectForGlyphAtIndex:[lm glyphRangeForCharacterRange:NSMakeRange(i, 1)
        actualCharacterRange:NULL].location effectiveRange:NULL];
}
static void show(LEEditor *c, NSString *source, CGFloat width) {
    [c->tab->doc->buffer setString:source];
    c->tab->selection = NSMakeRange(0, 0);
    [c->window setContentSize:NSMakeSize(width, 560)];
    [c layout];
    [c showSelection];
    assert(c->markdown);
}
// Lines of different cells never overlap, stay in the container, and a click
// on any character finds that character again.
static void check(LEEditor *c) {
    LEText *v = c->text;
    NSLayoutManager *lm = [v layoutManager];
    NSUInteger glyphs = [lm numberOfGlyphs];
    NSMutableArray *lines = [NSMutableArray array];
    NSMutableArray *ranges = [NSMutableArray array];
    for (NSUInteger g = 0; g < glyphs;) {
        NSRange r;
        NSRect line = [lm lineFragmentRectForGlyphAtIndex:g effectiveRange:&r];
        NSRect used = [lm lineFragmentUsedRectForGlyphAtIndex:g effectiveRange:NULL];
        assert(NSMaxX(line) <= [[v textContainer] containerSize].width + .5);
        assert(NSMaxX(used) <= NSMaxX(line) + 1);
        for (NSValue *other in lines) assert(!NSIntersectsRect(NSInsetRect(line, .1, .1), [other rectValue]));
        [lines addObject:[NSValue valueWithRect:line]];
        [ranges addObject:[NSValue valueWithRange:r]];
        g = NSMaxRange(r);
    }
    for (NSUInteger i = 0; i < [[v string] length]; i++) {
        NSRange g = [lm glyphRangeForCharacterRange:NSMakeRange(i, 1) actualCharacterRange:NULL];
        NSRange whole = [lm characterRangeForGlyphRange:g actualGlyphRange:NULL];
        if (whole.length != 1) continue; // part of a ligature
        NSRect r = caret(v, i);
        assert(hit(v, NSMakePoint(NSMinX(r) + .2, NSMidY(r))) == i);
    }
    // Whatever a rectangle touches is drawn.
    for (CGFloat y = 0; y < NSHeight([lm usedRectForTextContainer:[v textContainer]]); y += 7) {
        NSRect area = NSMakeRect(0, y, 2000, 9);
        NSRange drawn = [lm glyphRangeForBoundingRect:area inTextContainer:[v textContainer]];
        for (NSUInteger i = 0; i < [lines count]; i++)
            if (NSIntersectsRect(area, [[lines objectAtIndex:i] rectValue])) {
                NSRange r = [[ranges objectAtIndex:i] rangeValue];
                assert(NSEqualRanges(NSIntersectionRange(drawn, r), r));
            }
    }
}
static NSUInteger move(LEText *v, SEL command) {
    [v doCommandBySelector:command];
    return [v selectedRange].location;
}

static void widths(void) {
    CGFloat natural[] = { 50, 300, 250 }, minimum[] = { 50, 120, 100 }, w[3];
    LMTableColumnWidths(natural, minimum, 3, 700, w);
    assert(w[0] == 50 && w[1] == 300 && w[2] == 250);
    LMTableColumnWidths(natural, minimum, 3, 400, w);
    assert(w[0] == 50 && w[1] >= 120 && w[2] >= 100 && w[0] + w[1] + w[2] <= 400 && w[1] + w[2] > 347);
    // Too narrow for the words: the short column keeps its own.
    LMTableColumnWidths(natural, minimum, 3, 210, w);
    assert(w[0] == 50 && w[1] == 80 && w[2] == 80);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    widths();
    [NSApplication sharedApplication];
    LEEditor *c = [LEEditor new];
    [c build];
    [c command:@"New Tab"];
    [c command:@"Markdown"];
    LEText *v = c->text;

    for (NSString *width in [@"320 480 700 960 1500" componentsSeparatedByString:@" "]) {
        show(c, Waves, [width integerValue]);
        check(c);
        // Columns line up from row to row, and Scope wraps inside its own.
        assert(NSMinX(lineOf(v, at(v, @"Wave"))) == NSMinX(lineOf(v, at(v, @"Third"))));
        assert(NSMinX(lineOf(v, at(v, @"Scope"))) == NSMinX(lineOf(v, at(v, @"annotation"))));
        assert(NSMinX(lineOf(v, at(v, @"Scope"))) == NSMinX(lineOf(v, at(v, @"creative"))));
        assert(NSMaxX(lineOf(v, at(v, @"Done"))) < NSMinX(lineOf(v, at(v, @"Wave"))));
        assert(NSMaxX(lineOf(v, at(v, @"Wave"))) < NSMinX(lineOf(v, at(v, @"annotation"))));
        assert(NSMinY(lineOf(v, at(v, @"[X]"))) == NSMinY(lineOf(v, at(v, @"First"))));
        for (NSString *zoom in List(@"200%", @"50%", @"100%")) {
            [c command:zoom];
            check(c);
        }
    }
    // Two prose columns share the width. Long words, empty cells, more cells
    // than the header has, and text right after the last row.
    NSString *hard = @"Before\n| Left | Middle | Right |\n|:---|:---:|---:|\n"
        "| The lake had risen almost a handspan since our last visit | We followed the shoreline east until the trail met the old boathouse | 12 |\n"
        "|  |  |  |\n| one | `code` *and* **bold** | 1234 | extra |\n"
        "| Pneumonoultramicroscopicsilicovolcanoconiosisandthensomemorelettersuntilitbreaks | 東京都港区芝公園四丁目二番八号東京タワー | 🙂 |\nAfter";
    for (NSString *width in [@"320 700 960" componentsSeparatedByString:@" "]) {
        show(c, hard, [width integerValue]);
        check(c);
        assert(NSMinY(lineOf(v, at(v, @"After"))) >= NSMaxY(lineOf(v, at(v, @"🙂"))));
    }
    NSRect middle = lineOf(v, at(v, @"Middle")), right = lineOf(v, at(v, @"1234"));
    assert(NSMinX(caret(v, at(v, @"Middle"))) > NSMinX(middle) + 4);
    assert(fabs(NSMaxX(right) - NSMinX(caret(v, at(v, @"1234") + 4))) < 1.5);

    // Arrows move by line inside a cell, then to the row above or below in the
    // same column. Home and End stay in the cell.
    show(c, Waves, 480);
    NSUInteger from = at(v, @"3A") + 1;
    [v setSelectedRange:NSMakeRange(from, 0)];
    NSUInteger next = move(v, @selector(moveDown:));
    assert(NSMinY(caret(v, next)) > NSMinY(caret(v, from)) && next < at(v, @"[ ]"));
    assert(NSMinX(lineOf(v, next)) == NSMinX(lineOf(v, from)));
    [v setSelectedRange:NSMakeRange(at(v, @"First") + 2, 0)];
    assert(NSLocationInRange(move(v, @selector(moveDown:)), NSMakeRange(at(v, @"Second"), 7)));
    assert(NSLocationInRange(move(v, @selector(moveDown:)), NSMakeRange(at(v, @"Third"), 6)));
    assert(NSLocationInRange(move(v, @selector(moveUp:)), NSMakeRange(at(v, @"Second"), 7)));
    assert(move(v, @selector(moveToBeginningOfLine:)) == at(v, @"Second"));
    assert(move(v, @selector(moveToEndOfLine:)) == at(v, @"Second") + 6);
    // Holding an arrow crosses the whole document both ways.
    [v setSelectedRange:NSMakeRange(at(v, @"Scope"), 0)];
    for (NSUInteger i = 0, last = [v selectedRange].location; last < [[v string] length]; i++) {
        NSUInteger now = move(v, @selector(moveDown:));
        assert(now > last && i < 60);
        last = now;
    }
    for (NSUInteger i = 0, last = [v selectedRange].location; last; i++) {
        NSUInteger now = move(v, @selector(moveUp:));
        assert(now < last && i < 60);
        last = now;
    }

    // Edits land in the source of the cell, and Undo takes them back.
    [v setSelectedRange:[[v string] rangeOfString:@"PDFs"]];
    [v insertText:@"scans"];
    assert([c->tab->doc->buffer rangeOfString:@"physical pages, scans and annotation |"].length);
    check(c);
    [c command:@"Undo"];
    assert([c->tab->doc->buffer isEqual:Waves]);

    // An empty last cell without a line ending still has its caret and target.
    show(c, @"| Item | Value |\n| --- | --- |\n| Tea |", 700);
    [v setSelectedRange:NSMakeRange([[v string] length], 0)];
    show(c, @"| Item | Value |\n| --- | --- |\n| Tea | |", 700);
    NSUInteger end = [[v string] length];
    if ([[v string] hasSuffix:@"\t"]) {
        assert(fabs(NSMinX(caret(v, end)) - NSMinX(lineOf(v, at(v, @"Value")))) < 1.5);
        assert(hit(v, NSMakePoint(NSMinX(caret(v, end)) + 5, NSMidY(caret(v, end)))) == end);
        [v setSelectedRange:NSMakeRange(end, 0)];
        [v insertText:@"9"];
        assert([c->tab->doc->buffer rangeOfString:@"| Tea |"].length && [[v string] hasSuffix:@"9"]);
        check(c);
    }

    // On paper a row moves whole to the next page, and keeps its columns.
    NSMutableString *book = [NSMutableString stringWithString:@"| No | Notes |\n| --- | --- |\n"];
    for (int i = 0; i < 120; i++)
        [book appendFormat:@"| %d | We followed the shoreline east until the trail met the old boathouse, and the lake had risen almost a handspan since our last visit |\n", i];
    LEMarkdown *md = [[[LEMarkdown alloc] initWithPage:book zoom:100 palette:c->palette] autorelease];
    NSTextStorage *store = [[[NSTextStorage alloc] initWithAttributedString:[md display]] autorelease];
    LETableLayout *lm = [[LETableLayout new] autorelease];
    [store addLayoutManager:lm];
    NSUInteger laid = 0, pages = 0;
    while (laid < [lm numberOfGlyphs] && pages < 40) {
        NSTextContainer *page = [[[NSTextContainer alloc] initWithContainerSize:NSMakeSize(500, 700)] autorelease];
        [page setLineFragmentPadding:0];
        [lm addTextContainer:page];
        NSRange r = [lm glyphRangeForTextContainer:page];
        assert(r.length && NSMaxY([lm usedRectForTextContainer:page]) <= 700);
        assert([[store string] characterAtIndex:[lm characterIndexForGlyphAtIndex:NSMaxRange(r) - 1]] == '\n');
        laid = NSMaxRange(r);
        pages++;
    }
    assert(laid == [lm numberOfGlyphs] && pages > 5);
    LMTextPrintSource *print = [LMTextPrintSource sourceWithTitle:@"Notes" attributedText:[md display] subtitle:@"Markdown"];
    LMPrintSettings *settings = [[[LMPrintSettings alloc] init] autorelease];
    NSUInteger flowed = [print printPageCountForSettings:settings];
    [print setLayoutManagerClass:[LETableLayout class]];
    assert([print printPageCountForSettings:settings] > 3 && flowed);
    [pool drain];
    return 0;
}
