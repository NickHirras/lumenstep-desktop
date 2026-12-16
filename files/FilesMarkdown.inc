// SPDX-License-Identifier: GPL-2.0-or-later
// Markdown rendering for Quick Look. MD4C parses CommonMark plus GitHub tables,
// task lists and strikethrough. The result is an attributed string for
// LumenMarkdownTextView, which draws the code panels, quote bars, rules and
// strikethrough that GNUstep's text system does not.
//
// Nothing is fetched or executed: images show their alternative text, links are
// styled but inert, and HTML is reduced to its text.
#include <md4c.h>

// Values are unique per block so adjacent blocks keep separate decorations.
static NSString *const LumenMDCode = @"LumenMDCode";    // NSArray: left edge, serial
static NSString *const LumenMDRule = @"LumenMDRule";    // NSNumber: left edge
static NSString *const LumenMDQuote = @"LumenMDQuote";  // NSArray: left edge of each bar
static const CGFloat MDCodePad = 10;

static NSFont *markdownFont(CGFloat size, BOOL bold, BOOL italic)
{
    NSFont *font = LMFont(size, bold);
    if (!italic) return font;
    NSFont *slanted = [[NSFontManager sharedFontManager] convertFont:font toHaveTrait:NSItalicFontMask];
    if (slanted && ![[slanted fontName] isEqual:[font fontName]]) return slanted;
    return [NSFont fontWithName:bold ? @"Inter-SemiBoldItalic" : @"Inter-Italic" size:size] ?: font;
}

static NSFont *markdownCodeFont(CGFloat size)
{
    return [NSFont userFixedPitchFontOfSize:size] ?: LMFont(size, NO);
}

// --- Tables ---

// GNUstep's typesetter ignores NSTextTable, so a table is an attachment whose
// cell wraps its columns to the width offered by the text container.
@interface LumenMarkdownTableCell : NSTextAttachmentCell
{
@public
    NSMutableArray *rows;   // NSArray of NSAttributedString, header first
    CGFloat indent;
    NSMutableArray *widths, *heights;
    CGFloat layoutWidth;
}
- (NSSize)layoutForWidth:(CGFloat)width;
@end

@implementation LumenMarkdownTableCell

static const CGFloat MDCellX = 10, MDCellY = 6;

- (id)init
{
    self = [super init];
    if (self) rows = [NSMutableArray new];
    return self;
}

- (void)dealloc
{
    [rows release];
    [widths release];
    [heights release];
    [super dealloc];
}

static CGFloat markdownLongestWord(NSAttributedString *text)
{
    CGFloat longest = 0;
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *s = [text string];
    NSUInteger start = 0, n = [s length];
    for (NSUInteger i = 0; i <= n; i++) {
        if (i < n && ![space characterIsMember:[s characterAtIndex:i]]) continue;
        if (i > start)
            longest = MAX(longest, [[text attributedSubstringFromRange:NSMakeRange(start, i - start)] size].width);
        start = i + 1;
    }
    return longest;
}

- (NSSize)layoutForWidth:(CGFloat)width
{
    width = floor(MAX(width, 60));
    NSUInteger columns = [rows count] ? [[rows objectAtIndex:0] count] : 0;
    if (!columns) return NSMakeSize(1, 1);
    if (!widths || layoutWidth != width) {
        layoutWidth = width;
        CGFloat natural[columns], minimum[columns], total = 0, least = 0;
        for (NSUInteger c = 0; c < columns; c++) {
            natural[c] = minimum[c] = 24;
            for (NSArray *row in rows) {
                if (c >= [row count]) continue;
                NSAttributedString *text = [row objectAtIndex:c];
                natural[c] = MAX(natural[c], ceil([text size].width) + 2);
                minimum[c] = MAX(minimum[c], MIN(160, ceil(markdownLongestWord(text)) + 2));
            }
            natural[c] += 2 * MDCellX;
            minimum[c] = MIN(natural[c], minimum[c] + 2 * MDCellX);
            total += natural[c];
            least += minimum[c];
        }
        [widths release];
        widths = [NSMutableArray new];
        for (NSUInteger c = 0; c < columns; c++) {
            CGFloat w = natural[c];
            // Give every column its longest word, then share what is left.
            if (least >= width) w = floor(minimum[c] * width / least);
            else if (total > width)
                w = floor(minimum[c] + (natural[c] - minimum[c]) * (width - least) / (total - least));
            [widths addObject:[NSNumber numberWithDouble:w]];
        }
        [heights release];
        heights = [NSMutableArray new];
        for (NSArray *row in rows) {
            CGFloat tallest = 14;
            for (NSUInteger c = 0; c < MIN(columns, [row count]); c++) {
                CGFloat inner = MAX(8, [[widths objectAtIndex:c] doubleValue] - 2 * MDCellX);
                NSAttributedString *text = [row objectAtIndex:c];
                NSRect r = [text boundingRectWithSize:NSMakeSize(inner, 1e5)
                                              options:NSStringDrawingUsesLineFragmentOrigin];
                tallest = MAX(tallest, ceil(NSHeight(r)));
            }
            [heights addObject:[NSNumber numberWithDouble:tallest + 2 * MDCellY]];
        }
    }
    NSSize size = NSZeroSize;
    for (NSNumber *w in widths) size.width += [w doubleValue];
    for (NSNumber *h in heights) size.height += [h doubleValue];
    return size;
}

- (NSSize)cellSize
{
    return [self layoutForWidth:layoutWidth > 0 ? layoutWidth : 480];
}

- (NSRect)cellFrameForTextContainer:(NSTextContainer *)container
               proposedLineFragment:(NSRect)line
                      glyphPosition:(NSPoint)position
                     characterIndex:(NSUInteger)index
{
    (void)line; (void)position; (void)index;
    CGFloat width = [container containerSize].width - 2 * [container lineFragmentPadding] - indent - 2;
    NSSize size = [self layoutForWidth:width];
    return NSMakeRect(0, 0, size.width, size.height);
}

- (void)drawWithFrame:(NSRect)frame inView:(NSView *)view
{
    (void)view;
    NSColor *border = LMColorBorder();
    CGFloat y = NSMinY(frame);
    for (NSUInteger r = 0; r < [rows count] && r < [heights count]; r++) {
        CGFloat h = [[heights objectAtIndex:r] doubleValue], x = NSMinX(frame);
        if (r == 0) {
            [LMColorHeaderBg() setFill];
            NSRectFill(NSMakeRect(x, y, NSWidth(frame), h));
        }
        NSArray *row = [rows objectAtIndex:r];
        for (NSUInteger c = 0; c < MIN([row count], [widths count]); c++) {
            CGFloat w = [[widths objectAtIndex:c] doubleValue];
            NSAttributedString *text = [row objectAtIndex:c];
            [text drawInRect:NSMakeRect(x + MDCellX, y + MDCellY, w - 2 * MDCellX, h - MDCellY)];
            x += w;
        }
        y += h;
        [border setFill];
        if (r + 1 < [rows count]) NSRectFill(NSMakeRect(NSMinX(frame), y - 1, NSWidth(frame), 1));
    }
    CGFloat x = NSMinX(frame);
    for (NSUInteger c = 0; c + 1 < [widths count]; c++) {
        x += [[widths objectAtIndex:c] doubleValue];
        NSRectFill(NSMakeRect(x - 1, NSMinY(frame), 1, NSHeight(frame)));
    }
    [border setStroke];
    [NSBezierPath strokeRect:NSInsetRect(frame, 0.5, 0.5)];
}

- (void)drawWithFrame:(NSRect)frame inView:(NSView *)view characterIndex:(NSUInteger)index
{
    (void)index;
    [self drawWithFrame:frame inView:view];
}

- (void)drawWithFrame:(NSRect)frame inView:(NSView *)view characterIndex:(NSUInteger)index
        layoutManager:(NSLayoutManager *)manager
{
    (void)index; (void)manager;
    [self drawWithFrame:frame inView:view];
}

- (BOOL)wantsToTrackMouse { return NO; }

@end

// --- Parser callbacks ---

typedef struct {
    NSMutableAttributedString *document, *out;  // out is a table cell while inside one
    NSMutableArray *lists;      // NSNumber: next ordinal, or -1 for bullets
    NSMutableArray *quotes;     // NSNumber: left edge of each open quote
    NSString *marker;           // waiting for the first text of a list item
    NSMutableString *html;
    LumenMarkdownTableCell *table;
    NSMutableArray *row;
    NSArray *lastQuotes;        // quotes still open since the previous block
    CGFloat gap;                // space owed below the previous block
    NSUInteger start;           // first character of the open paragraph
    BOOL open;
    int heading, bold, italic, strike, code, link, image;
    BOOL imageText, inCode, inHTML, headerCell;
    MD_ALIGN align;
    NSInteger serial;
} MarkdownState;

static CGFloat markdownIndent(MarkdownState *s)
{
    return 24 * [s->lists count] + 16 * [s->quotes count];
}

static NSDictionary *markdownAttributes(MarkdownState *s)
{
    static const CGFloat headings[] = { 14, 24, 20, 17, 15, 14, 13 };
    CGFloat size = s->table ? 13 : headings[s->heading];
    BOOL bold = s->bold || s->heading || s->headerCell;
    NSColor *color = LMColorInk();
    if ([s->quotes count] || s->heading == 6 || s->image) color = LMColorMuted();
    if (s->strike) color = LMColorMuted();
    if (s->link && !s->image) color = LMColorAccentText();
    NSMutableDictionary *a = [NSMutableDictionary dictionary];
    if (s->code || s->inCode) {
        [a setObject:markdownCodeFont(s->inCode ? 12.5 : size - 1) forKey:NSFontAttributeName];
        // A code block has a panel behind it. Inline code shades its own glyphs.
        if (!s->inCode) [a setObject:LMColorHeaderBg() forKey:NSBackgroundColorAttributeName];
    } else {
        [a setObject:markdownFont(size, bold, s->italic || s->image) forKey:NSFontAttributeName];
    }
    [a setObject:color forKey:NSForegroundColorAttributeName];
    if (s->strike)
        [a setObject:[NSNumber numberWithInt:NSUnderlineStyleSingle] forKey:NSStrikethroughStyleAttributeName];
    return a;
}

static void markdownAppendRaw(MarkdownState *s, NSString *text, NSDictionary *attributes)
{
    [s->out appendAttributedString:
        [[[NSAttributedString alloc] initWithString:text attributes:attributes] autorelease]];
}

// GNUstep ignores paragraph spacing, so blocks are separated by short empty lines.
static void markdownAppendGap(MarkdownState *s, CGFloat height)
{
    NSMutableParagraphStyle *style = [[[NSParagraphStyle defaultParagraphStyle] mutableCopy] autorelease];
    [style setMinimumLineHeight:height];
    [style setMaximumLineHeight:height];
    NSMutableDictionary *attributes = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        LMFont(2, NO), NSFontAttributeName, style, NSParagraphStyleAttributeName, nil];
    // Bars run through the space between blocks of one quote.
    NSUInteger shared = MIN([s->lastQuotes count], [s->quotes count]);
    if (shared) [attributes setObject:[s->quotes subarrayWithRange:NSMakeRange(0, shared)] forKey:LumenMDQuote];
    markdownAppendRaw(s, @"\n", attributes);
}

static void markdownAppend(MarkdownState *s, NSString *text)
{
    if (![text length]) return;
    if (!s->open && !s->row) {
        s->open = YES;
        CGFloat gap = s->gap;
        if (s->heading) gap = MAX(gap, s->heading < 3 ? 20 : 16);
        if (s->inCode) gap = MAX(gap, 6) + MDCodePad;
        if ([s->out length]) markdownAppendGap(s, gap);
        s->start = [s->out length];
        if (s->marker) {
            NSDictionary *plain = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(14, NO), NSFontAttributeName, LMColorMuted(), NSForegroundColorAttributeName, nil];
            markdownAppendRaw(s, [s->marker stringByAppendingString:@"\t"], plain);
        }
    }
    markdownAppendRaw(s, text, markdownAttributes(s));
}

// Finish the open paragraph and apply its layout and decorations.
static void markdownClose(MarkdownState *s, CGFloat after)
{
    if (!s->open) return;
    s->open = NO;
    markdownAppendRaw(s, @"\n", [s->out attributesAtIndex:[s->out length] - 1 effectiveRange:NULL]);
    // Shading on the line ending would reach the right margin.
    for (NSString *name in [NSArray arrayWithObjects:NSBackgroundColorAttributeName,
                            NSStrikethroughStyleAttributeName, nil])
        [s->out removeAttribute:name range:NSMakeRange([s->out length] - 1, 1)];
    NSRange range = NSMakeRange(s->start, [s->out length] - s->start);
    CGFloat indent = markdownIndent(s);
    NSMutableParagraphStyle *style = [[[NSParagraphStyle defaultParagraphStyle] mutableCopy] autorelease];
    [style setHeadIndent:indent];
    [style setFirstLineHeadIndent:s->marker ? indent - 20 : indent];
    [style setTabStops:[NSArray arrayWithObject:
        [[[NSTextTab alloc] initWithType:NSLeftTabStopType location:indent] autorelease]]];
    [style setDefaultTabInterval:28];
    [style setLineSpacing:s->heading ? 1 : 3];
    [s->out addAttribute:NSParagraphStyleAttributeName value:style range:range];
    // Text after a hard break lines up with the item's text, not its marker.
    NSUInteger second = NSMaxRange([[s->out string] lineRangeForRange:NSMakeRange(range.location, 0)]);
    if (s->marker && second < NSMaxRange(range)) {
        style = [[style mutableCopy] autorelease];
        [style setFirstLineHeadIndent:indent];
        [s->out addAttribute:NSParagraphStyleAttributeName value:style
                       range:NSMakeRange(second, NSMaxRange(range) - second)];
    }
    if ([s->quotes count])
        [s->out addAttribute:LumenMDQuote value:[[s->quotes copy] autorelease] range:range];
    s->lastQuotes = [[s->quotes copy] autorelease];
    s->gap = after;
    s->marker = nil;
}

static void markdownCloseText(MarkdownState *s)
{
    markdownClose(s, [s->lists count] ? 4 : 11);
}

static void markdownCloseCode(MarkdownState *s)
{
    // Keep an empty block visible, and drop the final line ending MD4C reports.
    if (!s->open) markdownAppend(s, @" ");
    if ([[s->out string] hasSuffix:@"\n"] && [s->out length] > s->start + 1)
        [s->out deleteCharactersInRange:NSMakeRange([s->out length] - 1, 1)];
    NSUInteger start = s->start;
    markdownClose(s, MDCodePad + 12);
    NSString *string = [s->out string];
    CGFloat indent = markdownIndent(s);
    NSUInteger end = [s->out length];
    for (NSUInteger i = start; i < end;) {
        NSRange line = [string lineRangeForRange:NSMakeRange(i, 0)];
        if (line.location < start) line = NSMakeRange(start, NSMaxRange(line) - start);
        NSMutableParagraphStyle *style = [[[s->out attribute:NSParagraphStyleAttributeName atIndex:i
                                                effectiveRange:NULL] mutableCopy] autorelease];
        if (i > start || [style firstLineHeadIndent] >= indent)
            [style setFirstLineHeadIndent:indent + MDCodePad];
        [style setHeadIndent:indent + MDCodePad];
        [style setTailIndent:-MDCodePad];
        [style setLineSpacing:1];
        [style setTabStops:[NSArray array]];
        [s->out addAttribute:NSParagraphStyleAttributeName value:style range:line];
        i = NSMaxRange(line);
    }
    NSArray *value = [NSArray arrayWithObjects:[NSNumber numberWithDouble:indent],
                      [NSNumber numberWithInteger:++s->serial], nil];
    [s->out addAttribute:LumenMDCode value:value range:NSMakeRange(start, end - start)];
}

// Show the words inside an HTML block without its markup.
static void markdownCloseHTML(MarkdownState *s)
{
    NSString *text = s->html;
    NSArray *patterns = [NSArray arrayWithObjects:
        @"(?is)<!--.*?(?:-->|\\z)", @"(?is)<(script|style)\\b.*?(?:</\\1\\s*>|\\z)",
        @"(?s)</?[A-Za-z][^>]*>", @"\\s+", nil];
    for (NSString *pattern in patterns) {
        NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:NULL];
        text = [regex stringByReplacingMatchesInString:text options:0
                                                 range:NSMakeRange(0, [text length]) withTemplate:@" "];
    }
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [s->html setString:@""];
    markdownAppend(s, text);
    markdownCloseText(s);
}

static void markdownCloseTable(MarkdownState *s)
{
    LumenMarkdownTableCell *cell = s->table;
    s->table = nil;
    cell->indent = markdownIndent(s);
    NSTextAttachment *attachment = [[[NSTextAttachment alloc] initWithFileWrapper:nil] autorelease];
    [attachment setAttachmentCell:cell];
    unichar object = NSAttachmentCharacter;
    markdownAppend(s, [NSString stringWithCharacters:&object length:1]);
    [s->out addAttribute:NSAttachmentAttributeName value:attachment range:NSMakeRange([s->out length] - 1, 1)];
    markdownClose(s, 14);
    // The line ending copied the attachment along with the other attributes.
    [s->out removeAttribute:NSAttachmentAttributeName range:NSMakeRange([s->out length] - 1, 1)];
}

static int markdownEnterBlock(MD_BLOCKTYPE type, void *detail, void *user)
{
    MarkdownState *s = user;
    // A tight list item has no paragraph of its own before a nested block.
    if (type != MD_BLOCK_TH && type != MD_BLOCK_TD) markdownCloseText(s);
    switch (type) {
        case MD_BLOCK_QUOTE:
            [s->quotes addObject:[NSNumber numberWithDouble:markdownIndent(s)]];
            break;
        case MD_BLOCK_UL:
            [s->lists addObject:[NSNumber numberWithInteger:-1]];
            break;
        case MD_BLOCK_OL:
            [s->lists addObject:[NSNumber numberWithInteger:((MD_BLOCK_OL_DETAIL *)detail)->start]];
            break;
        case MD_BLOCK_LI: {
            MD_BLOCK_LI_DETAIL *item = detail;
            NSInteger ordinal = [[s->lists lastObject] integerValue];
            if (ordinal >= 0) {
                s->marker = [NSString stringWithFormat:@"%ld.", (long)ordinal];
                [s->lists replaceObjectAtIndex:[s->lists count] - 1
                                    withObject:[NSNumber numberWithInteger:ordinal + 1]];
            } else {
                s->marker = [s->lists count] % 2 ? @"•" : @"◦";
            }
            if (item->is_task) s->marker = item->task_mark == ' ' ? @"☐" : @"☑";
            break;
        }
        case MD_BLOCK_HR: {
            NSNumber *left = [NSNumber numberWithDouble:markdownIndent(s)];
            markdownAppend(s, @" ");
            NSUInteger start = s->start;
            markdownClose(s, 12);
            [s->out addAttribute:LumenMDRule value:left range:NSMakeRange(start, [s->out length] - start)];
            break;
        }
        case MD_BLOCK_H: s->heading = ((MD_BLOCK_H_DETAIL *)detail)->level; break;
        case MD_BLOCK_CODE: s->inCode = YES; break;
        case MD_BLOCK_HTML: s->inHTML = YES; break;
        case MD_BLOCK_TABLE:
            s->table = [[LumenMarkdownTableCell new] autorelease];
            break;
        case MD_BLOCK_TR:
            s->row = [NSMutableArray array];
            break;
        case MD_BLOCK_TH:
        case MD_BLOCK_TD:
            s->headerCell = type == MD_BLOCK_TH;
            s->align = ((MD_BLOCK_TD_DETAIL *)detail)->align;
            s->out = [[NSMutableAttributedString new] autorelease];
            break;
        default: break;
    }
    return 0;
}

static int markdownLeaveBlock(MD_BLOCKTYPE type, void *detail, void *user)
{
    (void)detail;
    MarkdownState *s = user;
    switch (type) {
        case MD_BLOCK_QUOTE:
            markdownCloseText(s);
            [s->quotes removeLastObject];
            if ([s->lastQuotes count] > [s->quotes count]) s->lastQuotes = [[s->quotes copy] autorelease];
            s->gap = MAX(s->gap, 11);
            break;
        case MD_BLOCK_UL:
        case MD_BLOCK_OL:
            [s->lists removeLastObject];
            if (![s->lists count]) s->gap = MAX(s->gap, 11);
            break;
        case MD_BLOCK_LI:
            if (s->marker && !s->open) markdownAppend(s, @" ");
            markdownCloseText(s);
            break;
        case MD_BLOCK_H:
            markdownClose(s, s->heading < 3 ? 9 : 7);
            s->heading = 0;
            break;
        case MD_BLOCK_CODE:
            markdownCloseCode(s);
            s->inCode = NO;
            break;
        case MD_BLOCK_HTML:
            s->inHTML = NO;
            markdownCloseHTML(s);
            break;
        case MD_BLOCK_P: markdownCloseText(s); break;
        case MD_BLOCK_TABLE: markdownCloseTable(s); break;
        case MD_BLOCK_TR:
            [s->table->rows addObject:s->row];
            s->row = nil;
            break;
        case MD_BLOCK_TH:
        case MD_BLOCK_TD: {
            NSMutableParagraphStyle *style = [[[NSParagraphStyle defaultParagraphStyle] mutableCopy] autorelease];
            [style setAlignment:s->align == MD_ALIGN_CENTER ? NSCenterTextAlignment
                              : s->align == MD_ALIGN_RIGHT ? NSRightTextAlignment : NSLeftTextAlignment];
            [s->out addAttribute:NSParagraphStyleAttributeName value:style range:NSMakeRange(0, [s->out length])];
            [s->row addObject:s->out];
            s->out = s->document;
            s->headerCell = NO;
            break;
        }
        default: break;
    }
    return 0;
}

static int markdownSpan(MD_SPANTYPE type, MarkdownState *s, int delta)
{
    switch (type) {
        case MD_SPAN_EM: s->italic += delta; break;
        case MD_SPAN_STRONG: s->bold += delta; break;
        case MD_SPAN_DEL: s->strike += delta; break;
        case MD_SPAN_CODE: s->code += delta; break;
        case MD_SPAN_A: s->link += delta; break;
        case MD_SPAN_IMG:
            if (delta > 0 && !s->image) s->imageText = NO;
            if (delta < 0 && s->image == 1 && !s->imageText) markdownAppend(s, @"Image");
            s->image += delta;
            break;
        default: break;
    }
    return 0;
}

static int markdownEnterSpan(MD_SPANTYPE type, void *detail, void *user)
{
    (void)detail;
    return markdownSpan(type, user, 1);
}

static int markdownLeaveSpan(MD_SPANTYPE type, void *detail, void *user)
{
    (void)detail;
    return markdownSpan(type, user, -1);
}

// MD4C passes entities through. Unknown names stay as written.
static NSString *markdownEntity(NSString *entity)
{
    static const struct { NSString *name; unichar c; } names[] = {
        { @"amp", '&' }, { @"lt", '<' }, { @"gt", '>' }, { @"quot", '"' }, { @"apos", '\'' },
        { @"nbsp", 0xa0 }, { @"copy", 0xa9 }, { @"reg", 0xae }, { @"trade", 0x2122 }, { @"deg", 0xb0 },
        { @"middot", 0xb7 }, { @"bull", 0x2022 }, { @"hellip", 0x2026 }, { @"ndash", 0x2013 },
        { @"mdash", 0x2014 }, { @"lsquo", 0x2018 }, { @"rsquo", 0x2019 }, { @"ldquo", 0x201c },
        { @"rdquo", 0x201d }, { @"laquo", 0xab }, { @"raquo", 0xbb }, { @"times", 0xd7 },
        { @"larr", 0x2190 }, { @"uarr", 0x2191 }, { @"rarr", 0x2192 }, { @"darr", 0x2193 },
    };
    if ([entity length] < 3) return entity;
    NSString *name = [entity substringWithRange:NSMakeRange(1, [entity length] - 2)];
    if ([name hasPrefix:@"#"]) {
        BOOL hex = [[name lowercaseString] hasPrefix:@"#x"];
        unsigned long c = strtoul([[name substringFromIndex:hex ? 2 : 1] UTF8String], NULL, hex ? 16 : 10);
        if (!c || c > 0x10ffff || (c >= 0xd800 && c < 0xe000)) c = 0xfffd;
        if (c < 0x10000) {
            unichar one = c;
            return [NSString stringWithCharacters:&one length:1];
        }
        unichar pair[2] = { 0xd800 + ((c - 0x10000) >> 10), 0xdc00 + ((c - 0x10000) & 0x3ff) };
        return [NSString stringWithCharacters:pair length:2];
    }
    for (size_t i = 0; i < sizeof names / sizeof *names; i++)
        if ([name isEqual:names[i].name]) return [NSString stringWithCharacters:&names[i].c length:1];
    return entity;
}

static int markdownText(MD_TEXTTYPE type, const MD_CHAR *bytes, MD_SIZE size, void *user)
{
    MarkdownState *s = user;
    NSString *text = [[[NSString alloc] initWithBytes:bytes length:size encoding:NSUTF8StringEncoding] autorelease];
    switch (type) {
        case MD_TEXT_NULLCHAR: text = @"\uFFFD"; break;
        case MD_TEXT_BR: text = @"\n"; break;
        case MD_TEXT_SOFTBR: text = @" "; break;
        case MD_TEXT_ENTITY: text = markdownEntity(text); break;
        case MD_TEXT_HTML:
            if (s->inHTML) {
                if (text) [s->html appendString:text];
                return 0;
            }
            if (![[text lowercaseString] hasPrefix:@"<br"]) return 0;
            text = @"\n";
            break;
        default: break;
    }
    if (s->image && [text length]) s->imageText = YES;
    markdownAppend(s, text);
    return 0;
}

// Returns nil if the document cannot be parsed, so callers can show the source.
static NSAttributedString *renderMarkdown(NSString *source)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    MarkdownState s = { 0 };
    s.document = s.out = [NSMutableAttributedString new];
    s.lists = [NSMutableArray array];
    s.quotes = [NSMutableArray array];
    s.html = [NSMutableString string];
    if ([source hasPrefix:@"\uFEFF"]) source = [source substringFromIndex:1];

    // YAML front matter would otherwise read as a rule followed by a heading.
    NSRegularExpression *front = [NSRegularExpression
        regularExpressionWithPattern:@"\\A---[ \\t]*\\r?\\n((?s:.*?))\\r?\\n(?:---|\\.\\.\\.)[ \\t]*(?:\\r?\\n|\\z)"
                             options:0 error:NULL];
    NSTextCheckingResult *match = [front firstMatchInString:source options:0 range:NSMakeRange(0, [source length])];
    if (match) {
        s.inCode = YES;
        markdownAppend(&s, [[source substringWithRange:[match rangeAtIndex:1]]
                            stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]);
        markdownCloseCode(&s);
        s.inCode = NO;
        source = [source substringFromIndex:NSMaxRange([match range])];
    }

    MD_PARSER parser = {
        .abi_version = 0,
        .flags = MD_DIALECT_GITHUB,
        .enter_block = markdownEnterBlock, .leave_block = markdownLeaveBlock,
        .enter_span = markdownEnterSpan, .leave_span = markdownLeaveSpan,
        .text = markdownText,
    };
    NSData *utf8 = [source dataUsingEncoding:NSUTF8StringEncoding];
    int failed = md_parse([utf8 bytes], (MD_SIZE)[utf8 length], &parser, &s);
    // The last paragraph needs no line ending, which would add an empty line.
    if ([[s.document string] hasSuffix:@"\n"])
        [s.document deleteCharactersInRange:NSMakeRange([s.document length] - 1, 1)];
    [pool drain];
    if (failed) {
        [s.document release];
        return nil;
    }
    return [s.document autorelease];
}

// --- Text view with block decorations ---

@interface LumenMarkdownTextView : NSTextView
@end

@implementation LumenMarkdownTextView

- (NSRect)markdownRectForCharacters:(NSRange)range
{
    NSLayoutManager *manager = [self layoutManager];
    NSRange glyphs = [manager glyphRangeForCharacterRange:range actualCharacterRange:NULL];
    if (!glyphs.length) return NSZeroRect;
    NSRect first = [manager lineFragmentRectForGlyphAtIndex:glyphs.location effectiveRange:NULL];
    NSRect last = [manager lineFragmentRectForGlyphAtIndex:NSMaxRange(glyphs) - 1 effectiveRange:NULL];
    NSPoint origin = [self textContainerOrigin];
    return NSMakeRect(origin.x + [[self textContainer] lineFragmentPadding], origin.y + NSMinY(first),
                      [[self textContainer] containerSize].width - 2 * [[self textContainer] lineFragmentPadding],
                      NSMaxY(last) - NSMinY(first));
}

- (void)drawViewBackgroundInRect:(NSRect)dirty
{
    [super drawViewBackgroundInRect:dirty];
    NSTextStorage *storage = [self textStorage];
    if (![storage length]) return;
    NSPoint origin = [self textContainerOrigin];
    // Decorations reach slightly past their text.
    NSRect area = NSOffsetRect(NSInsetRect(dirty, 0, -40), -origin.x, -origin.y);
    NSLayoutManager *manager = [self layoutManager];
    NSRange visible = [manager characterRangeForGlyphRange:
        [manager glyphRangeForBoundingRect:area inTextContainer:[self textContainer]] actualGlyphRange:NULL];
    NSRange all = NSMakeRange(0, [storage length]), run;

    for (NSUInteger i = visible.location; i < NSMaxRange(visible); i = NSMaxRange(run)) {
        NSArray *code = [storage attribute:LumenMDCode atIndex:i longestEffectiveRange:&run inRange:all];
        if (!code) continue;
        CGFloat left = [[code objectAtIndex:0] doubleValue];
        NSRect r = [self markdownRectForCharacters:run];
        r.origin.x += left;
        r.size.width -= left;
        r = NSInsetRect(r, 0, -MDCodePad + 2);
        NSBezierPath *panel = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5) xRadius:6 yRadius:6];
        [LMColorHeaderBg() setFill];
        [panel fill];
        [LMColorBorder() setStroke];
        [panel stroke];
    }
    for (NSUInteger i = visible.location; i < NSMaxRange(visible); i = NSMaxRange(run)) {
        NSNumber *left = [storage attribute:LumenMDRule atIndex:i longestEffectiveRange:&run inRange:all];
        if (!left) continue;
        NSRect r = [self markdownRectForCharacters:run];
        [LMColorBorder() setFill];
        NSRectFill(NSMakeRect(NSMinX(r) + [left doubleValue], floor(NSMidY(r)), NSWidth(r) - [left doubleValue], 1));
    }
    for (NSUInteger i = visible.location; i < NSMaxRange(visible); i = NSMaxRange(run)) {
        NSArray *bars = [storage attribute:LumenMDQuote atIndex:i longestEffectiveRange:&run inRange:all];
        if (!bars) continue;
        NSRect r = [self markdownRectForCharacters:run];
        [LMColorBorder() setFill];
        for (NSNumber *bar in bars)
            NSRectFill(NSMakeRect(NSMinX(r) + [bar doubleValue], NSMinY(r), 3, NSHeight(r)));
    }
}

- (void)drawRect:(NSRect)dirty
{
    [super drawRect:dirty];
    NSTextStorage *storage = [self textStorage];
    if (![storage length]) return;
    NSPoint origin = [self textContainerOrigin];
    NSLayoutManager *manager = [self layoutManager];
    NSRange visible = [manager characterRangeForGlyphRange:
        [manager glyphRangeForBoundingRect:NSOffsetRect(dirty, -origin.x, -origin.y)
                           inTextContainer:[self textContainer]] actualGlyphRange:NULL], run;
    for (NSUInteger i = visible.location; i < NSMaxRange(visible); i = NSMaxRange(run)) {
        NSDictionary *attributes = [storage attributesAtIndex:i effectiveRange:&run];
        if (![attributes objectForKey:NSStrikethroughStyleAttributeName]) continue;
        NSRange glyphs = [manager glyphRangeForCharacterRange:run actualCharacterRange:NULL];
        NSUInteger count = 0;
        NSRect *rects = [manager rectArrayForGlyphRange:glyphs
                               withinSelectedGlyphRange:NSMakeRange(NSNotFound, 0)
                                        inTextContainer:[self textContainer] rectCount:&count];
        [[attributes objectForKey:NSForegroundColorAttributeName] setFill];
        for (NSUInteger r = 0; r < count; r++)
            NSRectFill(NSMakeRect(origin.x + NSMinX(rects[r]), floor(origin.y + NSMidY(rects[r])), NSWidth(rects[r]), 1));
    }
}

@end
