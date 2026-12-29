// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenKit.h"
#import "FilesMarkdown.inc"
#include <assert.h>

static id attribute(NSAttributedString *text, NSString *needle, NSString *name)
{
    NSRange found = [[text string] rangeOfString:needle];
    assert(found.location != NSNotFound);
    return [text attribute:name atIndex:found.location effectiveRange:NULL];
}

static CGFloat pointSize(NSAttributedString *text, NSString *needle)
{
    return [(NSFont *)attribute(text, needle, NSFontAttributeName) pointSize];
}

// A picture of a known size, one that cannot be shown, and one that is somewhere else.
@interface Pictures : NSObject <LumenMarkdownPictures>
@end
@implementation Pictures
- (BOOL)fillPicture:(LumenMarkdownPictureCell *)cell
{
    if ([cell->link->address hasPrefix:@"https:"]) return NO;
    if ([cell->link->address hasSuffix:@"gone.png"]) {
        cell->state = LumenPictureProblem;
        cell->problem = [@"gone.png is not there." copy];
    } else {
        cell->state = LumenPictureShown;
        cell->natural = NSMakeSize(1280, 800);
    }
    return YES;
}
@end

@interface Page : NSView
{
@public
    LumenMarkdownFlow *shown;
}
@end
@implementation Page
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty
{
    [[NSColor whiteColor] setFill];
    NSRectFill(dirty);
    [shown drawAtPoint:NSMakePoint(10, 20) links:YES];
}
@end

static LumenMarkdownFlow *flow(NSString *source, CGFloat scale, CGFloat width)
{
    NSAttributedString *text = renderMarkdownAs(source, scale, [[Pictures new] autorelease]);
    LumenMarkdownFlow *made = [[[LumenMarkdownFlow alloc] initWithText:text width:width] autorelease];
    assert([made size].width <= width + 1);
    return made;
}

static NSString *copied(NSString *source)
{
    LumenMarkdownFlow *made = flow(source, 1, 640);
    return LumenMarkdownPlainText(made->storage, NSMakeRange(0, [made->storage length]));
}

static void links(void)
{
    LumenMarkdownFlow *made = flow(@"Read [the guide](https://a.example/g) and `src/a.py`, then [this](b.py:4) and <jo@a.example>.\n\n"
        @"![Two\npanes](shots/a.png)\n\n![Away](https://a.example/b.png)\n\n![](gone.png)\n\n"
        @"| Where | What |\n| --- | --- |\n| [c.py](c.py#L3) | ![Small](d.png) |\n\n[![](e.png)](https://a.example/e)", 1, 640);
    NSArray *spots = LumenMarkdownSpots(made->manager, NSZeroPoint);
    NSArray *addresses = [NSArray arrayWithObjects:@"https://a.example/g", @"b.py:4", @"mailto:jo@a.example", @"shots/a.png",
        @"https://a.example/b.png", @"gone.png", @"c.py#L3", @"d.png", @"e.png", nil];
    NSArray *words = [NSArray arrayWithObjects:@"the guide", @"this", @"jo@a.example", @"Two panes", @"Away", @"", @"c.py", @"Small", @"", nil];
    assert([spots count] == [addresses count]);
    CGFloat y = 0;
    for (NSUInteger i = 0; i < [spots count]; i++) {
        LumenMarkdownSpot *spot = [spots objectAtIndex:i];
        assert([spot->link->address isEqual:[addresses objectAtIndex:i]] && [spot->link->text ?: @"" isEqual:[words objectAtIndex:i]]);
        assert((spot->picture != nil) == (i == 3 || i == 5 || i == 8));
        NSRect r = [[spot->rects objectAtIndex:0] rectValue];
        assert(NSWidth(r) > 8 && NSHeight(r) > 8 && NSMinY(r) >= y - 4 && NSMinX(r) >= 0 && NSMaxX(r) <= 640);
        y = NSMinY(r);
    }
    // Never larger than its place, never larger than it is, and its caption below.
    LumenMarkdownPictureCell *picture = ((LumenMarkdownSpot *)[spots objectAtIndex:3])->picture;
    assert(NSEqualSizes(picture->box, NSMakeSize(512, 320)) && picture->whole.height > 330);
    assert([picture layoutForWidth:200].width == 200 && picture->box.height == 125);
    picture->natural = NSMakeSize(16, 9);
    picture->laidOut = 0;
    [picture layoutForWidth:200];
    assert(NSEqualSizes(picture->box, NSMakeSize(16, 9)));

    // A click lands on what is drawn: the picture is exactly where the layout says it is.
    picture->natural = NSMakeSize(300, 200);
    picture->laidOut = 0;
    NSImage *red = [[[NSImage alloc] initWithSize:NSMakeSize(300, 200)] autorelease];
    [red lockFocus];
    [[NSColor redColor] setFill];
    NSRectFill(NSMakeRect(0, 0, 300, 200));
    [red unlockFocus];
    picture->image = [red retain];
    [made->manager textStorage:made->storage edited:NSTextStorageEditedAttributes range:NSMakeRange(0, [made->storage length])
                changeInLength:0 invalidatedRange:NSMakeRange(0, [made->storage length])];
    NSRect place = [[((LumenMarkdownSpot *)[LumenMarkdownSpots(made->manager, NSMakePoint(10, 20)) objectAtIndex:3])->rects
        objectAtIndex:0] rectValue];
    assert(NSEqualSizes(place.size, NSMakeSize(300, 200)));
    NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 660, 900) styleMask:NSBorderlessWindowMask
        backing:NSBackingStoreBuffered defer:NO] autorelease];
    Page *page = [[[Page alloc] initWithFrame:NSMakeRect(0, 0, 660, 900)] autorelease];
    page->shown = made;
    [window setContentView:page];
    [window orderFront:nil];
    [page display];
    [page lockFocus];
    NSBitmapImageRep *seen = [[[NSBitmapImageRep alloc] initWithFocusedViewRect:[page bounds]] autorelease];
    [page unlockFocus];
    for (int side = 0; side < 4; side++) {
        CGFloat x = side == 0 ? NSMinX(place) : side == 1 ? NSMaxX(place) : NSMidX(place);
        CGFloat y = side == 2 ? NSMinY(place) : side == 3 ? NSMaxY(place) : NSMidY(place);
        CGFloat dx = side == 0 ? 3 : side == 1 ? -3 : 0, dy = side == 2 ? 3 : side == 3 ? -3 : 0;
        NSColor *in = [[seen colorAtX:x + dx y:y + dy] colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
        NSColor *out = [[seen colorAtX:x - dx y:y - dy] colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
        assert([in redComponent] > 0.9 && [in greenComponent] < 0.1 && ![in isEqual:out]);
        assert([out greenComponent] > 0.5);
    }

    // A link on two lines has a rect for each. Chips keep apart from the words beside them.
    made = flow(@"Some words first and [a link that is long enough for two lines](x.py) after.", 1, 220);
    spots = LumenMarkdownSpots(made->manager, NSZeroPoint);
    assert([((LumenMarkdownSpot *)[spots objectAtIndex:0])->rects count] >= 2);
    NSAttributedString *text = renderMarkdown(@"a `b` c `d``e`");
    assert(attribute(text, @"b", LumenMDChip) && attribute(text, @"b", NSKernAttributeName) && !attribute(text, @"a", LumenMDChip));
    assert(![attribute(text, @"b", LumenMDChip) isEqual:attribute(text, @"d", LumenMDChip)]);

    // A long path goes on after a slash and is copied without the marks for it.
    NSString *path = @"/srv/reports/2026/continuous-integration/sidebar-width-and-overlay/output.log";
    text = renderMarkdown([NSString stringWithFormat:@"In `%@`.", path]);
    assert([[text string] rangeOfString:path].location == NSNotFound);
    assert([LumenMarkdownPlainText(text, NSMakeRange(0, [text length])) isEqual:([NSString stringWithFormat:@"In %@.", path])]);

    assert([copied(@"See [the guide](https://a.example/g) now") isEqual:@"See the guide (https://a.example/g) now"]);
    assert([copied(@"See https://a.example/g now") isEqual:@"See https://a.example/g now"]);
    assert([copied(@"Ask <jo@a.example>") isEqual:@"Ask jo@a.example"]);
    assert([copied(@"In [a.py](src/a.py:42)") isEqual:@"In a.py (src/a.py:42)"]);
    assert([copied(@"![Two panes](a.png)") isEqual:@"Two panes (a.png)"]);
    assert([copied(@"|a|b|\n|-|-|\n|[x](y.py)|z|") isEqual:@"a\tb\nx (y.py)\tz"]);
    made = flow(@"See [the guide](https://a.example/g) now", 1, 640);
    assert([LumenMarkdownPlainText(made->storage, NSMakeRange(0, 7)) isEqual:@"See the"]);

    // Where the words of its columns do not fit side by side, a table shows a record for each
    // row. Its links are where they are drawn, and it is copied as the table it is.
    NSString *wide = @"|Check|File|Before|After|\n|-|-|-:|-:|\n|Opening|[test_opening.py](a.py)|412 ms|96 ms|\n|Closing|[test_closing.py](b.py)|38 ms|37 ms|";
    for (NSNumber *width in [NSArray arrayWithObjects:[NSNumber numberWithInt:600], [NSNumber numberWithInt:240], nil]) {
        made = flow(wide, 1, [width doubleValue]);
        LumenMarkdownTableCell *table = (id)[[made->storage attribute:NSAttachmentAttributeName atIndex:0 effectiveRange:NULL] attachmentCell];
        assert(table->records == ([width intValue] == 240) && [table->widths count] == (table->records ? 2u : 4u));
        spots = LumenMarkdownSpots(made->manager, NSZeroPoint);
        assert([spots count] == 2);
        NSRect first = [[((LumenMarkdownSpot *)[spots objectAtIndex:0])->rects objectAtIndex:0] rectValue];
        NSRect second = [[((LumenMarkdownSpot *)[spots objectAtIndex:1])->rects objectAtIndex:0] rectValue];
        assert(NSMinX(first) == NSMinX(second) && NSMinX(first) > [[table->widths objectAtIndex:0] doubleValue]);
        assert([((LumenMarkdownSpot *)[spots objectAtIndex:1])->rects count] == 1 && NSMaxX(second) <= [width doubleValue]);
        assert(NSMinY(second) - NSMinY(first) > (table->records ? 60 : 20));
        CGFloat bottom = ((const CGFloat *)[table->tops bytes])[[table->rows count]];
        LumenMarkdownFlow *last = [[table flowsOfRow:2] lastObject];
        CGFloat end = [table cornerOfRow:2 column:3].y + [last size].height;
        assert(end <= bottom && end > bottom - 12);
        assert([LumenMarkdownPlainText(made->storage, NSMakeRange(0, 1)) hasSuffix:@"Closing\ttest_closing.py (b.py)\t38 ms\t37 ms"]);
    }

    // A long table keeps the words of a few rows laid out, and the rest are where they were.
    NSMutableString *many = [NSMutableString stringWithString:@"|Case|File|\n|-|-|\n"];
    for (int i = 1; i <= 1000; i++) [many appendFormat:i % 100 ? @"|%d|plain|\n" : @"|%d|[f](f%d.py)|\n", i, i];
    made = flow(many, 1, 600);
    LumenMarkdownTableCell *table = (id)[[made->storage attribute:NSAttachmentAttributeName atIndex:0 effectiveRange:NULL] attachmentCell];
    [made size];
    assert([table->rows count] == 1001 && [table->flows count] < 300);
    const CGFloat *top = [table->tops bytes];
    spots = LumenMarkdownSpots(made->manager, NSZeroPoint);
    assert([spots count] == 10 && [table->flows count] < 300);
    for (NSUInteger i = 0; i < 10; i++) {
        LumenMarkdownSpot *spot = [spots objectAtIndex:i];
        NSUInteger row = 100 * (i + 1);
        NSRect r = [[spot->rects objectAtIndex:0] rectValue];
        NSString *leads = [NSString stringWithFormat:@"f%lu.py", (unsigned long)row];
        assert([spot->link->address isEqual:leads]);
        assert(NSMinY(r) > top[row] && NSMaxY(r) < top[row + 1] && [table rowAt:NSMidY(r)] == row);
    }
    assert([table rowAt:-5] == 0 && [table rowAt:0] == 0 && [table rowAt:top[1]] == 1 && [table rowAt:1e7] == 1001);
    // Rows of plain words are not laid out for their height. It is the same as if they were.
    for (NSNumber *width in [NSArray arrayWithObjects:[NSNumber numberWithInt:600], [NSNumber numberWithInt:300], [NSNumber numberWithInt:120], nil]) {
        made = flow(@"|Name|What it does|Time|\n|-|:-:|-:|\n|a|Some words that need more than one line where it is narrow|1 ms|\n|b||22 ms|\n"
                    @"|c|`code` and words|3 ms|\n|d|**all of it**|4 ms|\n|e|日本語 words|5 ms|\n|f|*x*|6 ms|\n", 1, [width doubleValue]);
        table = (id)[[made->storage attribute:NSAttachmentAttributeName atIndex:0 effectiveRange:NULL] attachmentCell];
        [made size];
        top = [table->tops bytes];
        for (NSUInteger i = 0; i < [table->rows count] && !table->records; i++) {
            CGFloat tallest = 14;
            for (LumenMarkdownFlow *each in [table flowsOfRow:i]) tallest = MAX(tallest, [each size].height);
            assert(top[i + 1] - top[i] == tallest + 2 * MDCellY);
        }
    }

    // Boxes and hollow bullets are drawn, and stay characters in the text.
    text = renderMarkdown(@"- [x] a\n- [ ] b\n- c\n  - d");
    assert([attribute(text, @"☐", LumenMDMark) intValue] == 0 && attribute(text, @"☐", LumenMDMark));
    assert([attribute(text, @"☑", LumenMDMark) intValue] == 1 && [attribute(text, @"◦", LumenMDMark) intValue] == 2);
    assert(!attribute(text, @"•", LumenMDMark));

    // Larger text is larger everywhere.
    NSString *all = @"# A\n\nb `c`\n\n- d\n\n1. e\n\n```\nf\n```\n\n|g|\n|-|\n|h|";
    NSAttributedString *once = renderMarkdownAs(all, 1, nil), *twice = renderMarkdownAs(all, 2, nil);
    for (NSString *each in [NSArray arrayWithObjects:@"A", @"b", @"c", @"d", @"•", @"e", @"1.", @"f", nil])
        assert(pointSize(twice, each) == 2 * pointSize(once, each));
    assert(flow(all, 2, 300) && flow(all, 1, 60));
}

int main(int argc, char **argv)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    assert(argc > 1);
    NSString *source = [NSString stringWithContentsOfFile:[NSString stringWithUTF8String:argv[1]]
                                                 encoding:NSUTF8StringEncoding error:NULL];
    NSAttributedString *text = renderMarkdown(source);
    NSString *plain = [text string];
    for (NSString *markup in [NSArray arrayWithObjects:@"**", @"## ", @"# Dusk", @"~~", @"```", @"](", @"&copy;",
                              @"<p", @"<br", @"hidden", @"[x]", @"---", @"| ", nil])
        assert([plain rangeOfString:markup].location == NSNotFound);
    for (NSString *shown in [NSArray arrayWithObjects:@"title: Dusk palette", @"© — done", @"•\tReview",
                             @"◦\tCompare", @"2.\tSecond pass", @"☑\tArchive", @"☐\tSend",
                             @"Afterglow over the water", @"Centered words", nil])
        assert([plain rangeOfString:shown].location != NSNotFound);

    assert(pointSize(text, @"Dusk palette\n\nField") > pointSize(text, @"Checklist"));
    assert(pointSize(text, @"Checklist") > pointSize(text, @"Field notes"));
    NSFont *body = attribute(text, @"Field notes", NSFontAttributeName);
    for (NSString *styled in [NSArray arrayWithObjects:@"color", @"atmosphere", @"both", @"inline code", nil])
        assert(![[(NSFont *)attribute(text, styled, NSFontAttributeName) fontName] isEqual:[body fontName]]);
    assert(attribute(text, @"struck", NSStrikethroughStyleAttributeName));
    assert(!attribute(text, @"link", NSLinkAttributeName));
    assert(![attribute(text, @"link", NSForegroundColorAttributeName)
             isEqual:attribute(text, @"Field", NSForegroundColorAttributeName)]);
    assert([attribute(text, @"./lumen build", LumenMDCode) isEqual:attribute(text, @"./lumen files", LumenMDCode)]);
    assert(!attribute(text, @"Field", LumenMDCode));
    assert([attribute(text, @"Start with", LumenMDQuote) count] == 1);
    assert([attribute(text, @"Then test", LumenMDQuote) count] == 2);

    unichar object = NSAttachmentCharacter;
    NSTextAttachment *attachment = attribute(text, [NSString stringWithCharacters:&object length:1],
                                             NSAttachmentAttributeName);
    LumenMarkdownTableCell *table = (LumenMarkdownTableCell *)[attachment attachmentCell];
    assert([table->rows count] == 3 && [[table->rows objectAtIndex:2] count] == 3);
    NSSize wide = [table layoutForWidth:900], narrow = [table layoutForWidth:320];
    assert(wide.width <= 900 && narrow.width <= 320 && narrow.height > wide.height);

    // Adjacent code blocks keep separate panels.
    text = renderMarkdown(@"```\none\n```\n```\ntwo\n```\n");
    assert(![attribute(text, @"one", LumenMDCode) isEqual:attribute(text, @"two", LumenMDCode)]);
    assert([[renderMarkdown(@"\uFEFF# Title") string] isEqual:@"Title"]);
    assert([[renderMarkdown(@"&#x1F600; &bogus; &#0;") string] isEqual:@"\U0001F600 &bogus; \uFFFD"]);
    text = renderMarkdown(@"- one  \n  two<br>three");
    assert([[text string] isEqual:@"•\tone\ntwo\nthree"]);
    NSParagraphStyle *first = attribute(text, @"one", NSParagraphStyleAttributeName);
    NSParagraphStyle *rest = attribute(text, @"three", NSParagraphStyleAttributeName);
    assert([first firstLineHeadIndent] < [first headIndent]);
    assert([rest firstLineHeadIndent] == [first headIndent]);
    for (NSString *odd in [NSArray arrayWithObjects:@"", @"\n\n", @"---", @"---\n---\n", @"-", @"- -\n-", @"```", @">",
                           @"|a|\n|-|", @"||\n|-|", @"<!--", @"[![](a)](b)", @"#", @"- ```\n  x\n  ```", nil])
        assert(renderMarkdown(odd));
    NSMutableString *deep = [NSMutableString string];
    for (int i = 0; i < 2000; i++) [deep appendString:@"> "];
    assert(renderMarkdown([deep stringByAppendingString:@"deep"]));
    links();
    printf("Verified Markdown rendering\n");
    [pool drain];
    return 0;
}
