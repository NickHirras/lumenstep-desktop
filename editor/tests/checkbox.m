// SPDX-License-Identifier: GPL-2.0-or-later
// "[ ]" and "[x]" at the start of a cell or list item are checkboxes. A click
// changes one character of the source and nothing else.
#import "LEEditor.h"
#include <assert.h>

static NSString *const Waves =
    @"# Plan\n\n| Done | Wave | Scope |\n| --- | :---: | --- |\n"
     "| [X] | **First** | Writing experience, physical pages, PDFs and annotation |\n"
     "| [ ] | **Second** | [ ] Handwriting intelligence |\n"
     "|  [ ]  | **Third** | Living project notebooks |\n\n"
     "- [ ] Pack the tent\n    - [X] Poles\n* [ ] Fill the *stove*\n1. [ ] Call the lodge\n- Plain item\n\nAfter\n";

static void show(LEEditor *c, NSString *source, CGFloat width) {
    [c->tab->doc->buffer setString:source];
    c->tab->selection = NSMakeRange(0, 0);
    [c->window setContentSize:NSMakeSize(width, 700)];
    [c layout];
    [c showSelection];
    assert(c->markdown);
}
static NSString *boxes(LEText *v) {
    NSMutableString *found = [NSMutableString string];
    for (NSUInteger i = 0; i < [[v string] length]; i++)
        if ([[v textStorage] attribute:LECheckboxAttribute atIndex:i effectiveRange:NULL])
            [found appendString:[[v string] substringWithRange:NSMakeRange(i, 1)]];
    return found;
}
static NSUInteger box(LEText *v, NSUInteger n) {
    for (NSUInteger i = 0; i < [[v string] length]; i++)
        if ([[v textStorage] attribute:LECheckboxAttribute atIndex:i effectiveRange:NULL] && !n--) return i;
    assert(0);
    return 0;
}
static NSEvent *mouse(LEText *v, NSEventType type, NSPoint p) {
    return [NSEvent mouseEventWithType:type location:[v convertPoint:p toView:nil] modifierFlags:0 timestamp:0
        windowNumber:[[v window] windowNumber] context:nil eventNumber:0 clickCount:1 pressure:1];
}
static NSPoint center(LEText *v, NSUInteger n) {
    NSRect r = [(LETableLayout *)[v layoutManager] checkboxRectAt:box(v, n)];
    assert(NSWidth(r) >= 6 && NSWidth(r) == NSHeight(r));
    // Text after the box starts clear of it.
    NSUInteger i = box(v, n);
    NSRect next = [[v layoutManager] insertionPointRectForCharacterIndex:i + 1 inTextContainer:[v textContainer]];
    assert(NSMinX(next) >= NSMaxX(r) - 1);
    NSPoint o = [v textContainerOrigin];
    return NSMakePoint(NSMidX(r) + o.x, NSMidY(r) + o.y);
}
static void press(LEText *v, NSPoint from, NSPoint to) {
    [NSApp postEvent:mouse(v, NSLeftMouseDragged, to) atStart:NO];
    [NSApp postEvent:mouse(v, NSLeftMouseUp, to) atStart:NO];
    [v mouseDown:mouse(v, NSLeftMouseDown, from)];
    assert(((LETableLayout *)[v layoutManager])->pressed == NSNotFound);
}
static NSString *with(NSString *source, NSString *from, NSString *to) {
    assert([[source componentsSeparatedByString:from] count] == 2);
    return [source stringByReplacingOccurrencesOfString:from withString:to];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    LEEditor *c = [LEEditor new];
    [c build];
    [c command:@"New Tab"];
    [c command:@"Markdown"];
    LEText *v = c->text;
    LEBuffer *b = c->tab->doc->buffer;

    NSArray *lines = [Waves componentsSeparatedByString:@"\n"];
    for (NSString *width in [@"360 960" componentsSeparatedByString:@" "])
        for (NSString *zoom in List(@"50%", @"100%", @"200%")) {
            show(c, Waves, [width integerValue]);
            [c command:zoom];
            assert([boxes(v) isEqual:@"☑☐☐☐☐☑☐☐"]);
            assert([[v string] rangeOfString:@"["].location == NSNotFound);
            // Each box changes its own mark, and a second click changes it back.
            for (NSUInteger n = 0; n < 8; n++) {
                c->tab->selection = NSMakeRange(3, 0);
                press(v, center(v, n), center(v, n));
                NSUInteger changed = 0, i = 0;
                assert([b length] == [Waves length]);
                for (; i < [Waves length]; i++)
                    if ([b characterAtIndex:i] != [Waves characterAtIndex:i]) {
                        changed++;
                        assert([Waves characterAtIndex:i-1] == '[' && [Waves characterAtIndex:i+1] == ']');
                        assert([b characterAtIndex:i] == ([Waves characterAtIndex:i] == ' ' ? 'X' : ' '));
                    }
                assert(changed == 1);
                assert(NSEqualRanges(c->tab->selection, NSMakeRange(3, 0)));
                assert([boxes(v) characterAtIndex:n] == ([@"☑☐☐☐☐☑☐☐" characterAtIndex:n] == 0x2610 ? 0x2611 : 0x2610));
                press(v, center(v, n), center(v, n));
                assert([b isEqual:Waves]);
            }
        }
    [c command:@"100%"];
    assert([lines count] > 10 && c->tab->doc->dirty);

    // Released elsewhere, nothing changes. Beside the box, the caret moves.
    show(c, Waves, 960);
    NSPoint p = center(v, 1);
    press(v, p, NSMakePoint(p.x + 200, p.y));
    assert([b isEqual:Waves]);
    press(v, NSMakePoint(p.x + 60, p.y), NSMakePoint(p.x + 60, p.y));
    assert([b isEqual:Waves] && c->tab->selection.location > 10);

    // Undo and Redo take one click at a time.
    press(v, center(v, 1), center(v, 1));
    NSString *second = with(Waves, @"| [ ] | **Second**", @"| [X] | **Second**");
    assert([b isEqual:second]);
    [c command:@"Undo"];
    assert([b isEqual:Waves]);
    [c command:@"Redo"];
    assert([b isEqual:second]);

    // From the keyboard: the caret's cell, its line, then a selection at once.
    show(c, Waves, 960);
    NSMenuItem *item = [[c options:@"Markdown"] itemWithTitle:@"Check or Uncheck"];
    assert(item && ![c validateMenuItem:item]);
    c->tab->selection = NSMakeRange([Waves rangeOfString:@"Handwriting"].location, 0);
    [c showSelection];
    assert([c validateMenuItem:item]);
    [c command:@"Check or Uncheck"];
    assert([b isEqual:with(Waves, @"[ ] Handwriting", @"[X] Handwriting")]);
    [c command:@"Check or Uncheck"];
    c->tab->selection = NSMakeRange([Waves rangeOfString:@"econd"].location, 0);
    [c showSelection];
    [c command:@"Check or Uncheck"];
    assert([b isEqual:second]);
    [c command:@"Check or Uncheck"];
    NSRange list = [Waves rangeOfString:@"- [ ] Pack the tent\n    - [X] Poles\n* [ ] Fill"];
    c->tab->selection = list;
    [c showSelection];
    [c command:@"Check or Uncheck"];
    assert([[b substringWithRange:list] isEqual:@"- [X] Pack the tent\n    - [X] Poles\n* [X] Fill"]);
    assert(NSEqualRanges(c->tab->selection, list));
    [c command:@"Undo"];
    assert([b isEqual:Waves]);

    // Typing beside a box and deleting it reach the right source.
    show(c, @"- [ ] Tea\n- [x] Milk\n", 960);
    [v setSelectedRange:NSMakeRange([[v string] rangeOfString:@"Tea"].location + 3, 0)];
    [v insertText:@"s"];
    assert([b isEqual:@"- [ ] Teas\n- [x] Milk\n"]);
    press(v, center(v, 0), center(v, 0));
    assert([b isEqual:@"- [x] Teas\n- [x] Milk\n"]); // lowercase, as beside it
    [v setSelectedRange:NSMakeRange(box(v, 1), 1)];
    [v insertText:@""];
    assert([b isEqual:@"- [x] Teas\n Milk\n"]);
    show(c, @"| A | B |\n| --- | --- |\n| [ ] | tea |\n", 960);
    [v setSelectedRange:NSMakeRange(box(v, 0), 1)];
    [v insertText:@"no"];
    assert([b isEqual:@"| A | B |\n| --- | --- |\n| no | tea |\n"]);

    // Links, code, escapes and prose keep their brackets.
    NSString *plain = @"[ ] prose\n- [x](https://example.com) link\n- [y] other\n- [x]close\n- `[x]` code\n- \\[x] escaped\n"
        "```\n- [ ] fenced\n```\n\n| A | B |\n| --- | --- |\n| [x](https://example.com) | see [ ] here |\n";
    show(c, plain, 960);
    assert(![boxes(v) length] && ![[c selectedCheckboxes] count]);

    // A box without anything after it, and one that ends the document.
    show(c, @"- [ ]\n| A |  B |\n| --- | --- |\n| tea | [x]", 960);
    assert([boxes(v) isEqual:@"☐☑"]);
    press(v, center(v, 1), center(v, 1));
    assert([b hasSuffix:@"| tea | [ ]"]);

    [c command:@"Source"];
    assert(!c->markdown && ![[c selectedCheckboxes] count] && [[v string] hasSuffix:@"[ ]"]);
    puts("Checkboxes in tables and lists passed");
    [pool drain];
    return 0;
}
