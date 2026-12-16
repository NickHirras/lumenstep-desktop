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
    printf("Verified Markdown rendering\n");
    [pool drain];
    return 0;
}
