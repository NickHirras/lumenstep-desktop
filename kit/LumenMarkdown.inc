// SPDX-License-Identifier: GPL-2.0-or-later
// Markdown for Quick Look and for Assistant's replies. MD4C parses CommonMark
// plus GitHub tables, task lists and strikethrough. The result is an attributed
// string. LumenMarkdownTextView shows it, or any view that lays it out itself:
//
//     NSAttributedString *text = renderMarkdownAs(source, textScale, pictures);
//     LumenMarkdownDrawUnder(manager, origin, characters);   // panels, chips, rules, quote bars
//     [manager drawGlyphsForGlyphRange:glyphs atPoint:origin];
//     LumenMarkdownDrawOver(manager, origin, characters, YES);  // struck words, underlined links
//     for (LumenMarkdownSpot *spot in LumenMarkdownSpots(manager, origin)) ...   // links and pictures
//     LumenMarkdownPlainText(text, range);   // for Copy
//
// Nothing is fetched, opened or executed, and HTML is reduced to its text. A
// link keeps the address it was written with. Read it with LMLink before
// following it. An image shows its alternative text unless the caller hands in
// someone who finds pictures.
#import "LumenIcons.h"
#import "LumenLayout.h"
#include <md4c.h>

// Values are unique per block or span so adjacent ones keep separate decorations.
static NSString *const LumenMDCode = @"LumenMDCode";    // NSArray: left edge, serial
static NSString *const LumenMDRule = @"LumenMDRule";    // NSNumber: left edge
static NSString *const LumenMDQuote = @"LumenMDQuote";  // NSArray: left edge of each bar
static NSString *const LumenMDChip = @"LumenMDChip";    // NSNumber: serial of a code span in a sentence
static NSString *const LumenMDMark = @"LumenMDMark";    // NSNumber: a drawn ☐ (0), ☑ (1) or ◦ (2)
static NSString *const LumenMDLink = @"LumenMDLink";    // LumenMarkdownLink
static const CGFloat MDCodePad = 10, MDChipPad = 4, MDChipGap = 5;
static const unichar MDBreak = 0x200b;   // a place where a long path may go on to the next line. Never copied.

static NSFont *markdownFont(CGFloat size, BOOL bold, BOOL italic)
{
    return italic ? LMItalicFont(size, bold) : LMFont(size, bold);
}

static NSFont *markdownCodeFont(CGFloat size)
{
    return LMCodeFont(size, NO);
}

static NSString *markdownWithoutBreaks(NSString *text)
{
    return [text stringByReplacingOccurrencesOfString:[NSString stringWithCharacters:&MDBreak length:1] withString:@""];
}

// --- Links and pictures ---

@interface LumenMarkdownLink : NSObject
{
@public
    NSString *address;   // as it was written, not to be trusted
    NSString *text;      // the words it is on
    id place;            // what its owner has read it as and looked for, so that this is what opens
}
@end

@implementation LumenMarkdownLink
- (void)dealloc { [address release]; [text release]; [place release]; [super dealloc]; }
@end

typedef enum { LumenPictureWaiting, LumenPictureShown, LumenPictureProblem } LumenPictureState;

// A picture in its place in the text, with its caption below. Its owner says
// how large it is as soon as that is known and hands over the image later, so
// the text below moves once. Tell the layout manager after changing `state`,
// `natural` or `problem`. An image only needs drawing.
@interface LumenMarkdownPictureCell : NSTextAttachmentCell
{
@public
    LumenMarkdownLink *link;   // the address, and the caption as its text
    LumenPictureState state;
    NSSize natural;            // in pixels, upright
    NSImage *image;            // nil while it is being read
    NSString *problem;         // why it cannot be shown, as a sentence
    CGFloat indent, scale;
    NSMutableArray *words;     // LumenMarkdownFlow: caption, reason
    NSSize box, whole;         // the picture or its mark, and all of the cell
    CGFloat laidOut;
}
- (NSString *)name;            // the caption, or the name of the file
- (NSSize)layoutForWidth:(CGFloat)width;
@end

@protocol LumenMarkdownPictures <NSObject>
// Fill in what is known about a picture. NO leaves it as a link with its caption.
- (BOOL)fillPicture:(LumenMarkdownPictureCell *)cell;
@end

// Text laid out in a box of its own.
@interface LumenMarkdownFlow : NSObject
{
@public
    NSTextStorage *storage;
    NSLayoutManager *manager;
    NSTextContainer *container;
}
- (id)initWithText:(NSAttributedString *)text width:(CGFloat)width;
- (NSSize)size;
- (void)drawAtPoint:(NSPoint)point links:(BOOL)links;
@end

// A link or a picture and where it is, one rect for each line it is on.
@interface LumenMarkdownSpot : NSObject
{
@public
    LumenMarkdownLink *link;
    LumenMarkdownPictureCell *picture;   // nil for a link
    NSArray *rects;                      // NSValue
    NSRange words;                       // of it, in what LumenMarkdownWords gives
}
- (LumenMarkdownSpot *)movedBy:(NSPoint)by;
@end

@implementation LumenMarkdownSpot
- (void)dealloc { [link release]; [picture release]; [rects release]; [super dealloc]; }
- (LumenMarkdownSpot *)movedBy:(NSPoint)by
{
    LumenMarkdownSpot *spot = [[LumenMarkdownSpot new] autorelease];
    spot->link = [link retain];
    spot->picture = [picture retain];
    spot->words = words;
    NSMutableArray *moved = [NSMutableArray array];
    for (NSValue *rect in rects) [moved addObject:[NSValue valueWithRect:NSOffsetRect([rect rectValue], by.x, by.y)]];
    spot->rects = [moved copy];
    return spot;
}
@end

static NSArray *LumenMarkdownSpots(NSLayoutManager *manager, NSPoint origin);
// All words of a text in one line, with those in its tables and the names of its pictures. Each link has one place in it.
static NSString *LumenMarkdownWords(NSAttributedString *text);

static void LumenMarkdownDrawUnder(NSLayoutManager *manager, NSPoint origin, NSRange characters);
static void LumenMarkdownDrawOver(NSLayoutManager *manager, NSPoint origin, NSRange characters, BOOL links);

@implementation LumenMarkdownFlow
- (id)initWithText:(NSAttributedString *)text width:(CGFloat)width
{
    if (!(self = [super init])) return nil;
    storage = [[NSTextStorage alloc] initWithAttributedString:text];
    manager = [NSLayoutManager new];
    container = [[NSTextContainer alloc] initWithContainerSize:NSMakeSize(MAX(8, width), 1e6)];
    [container setLineFragmentPadding:0];
    [manager addTextContainer:container];
    [storage addLayoutManager:manager];
    return self;
}
- (void)dealloc { [storage release]; [manager release]; [container release]; [super dealloc]; }
- (NSSize)size
{
    [manager glyphRangeForTextContainer:container];
    NSRect used = [manager usedRectForTextContainer:container];
    return NSMakeSize(ceil(NSMaxX(used)), ceil(NSMaxY(used)));
}
- (void)drawAtPoint:(NSPoint)point links:(BOOL)links
{
    NSRange all = NSMakeRange(0, [storage length]);
    if (!all.length) return;
    LumenMarkdownDrawUnder(manager, point, all);
    [manager drawGlyphsForGlyphRange:[manager glyphRangeForTextContainer:container] atPoint:point];
    LumenMarkdownDrawOver(manager, point, all, links);
}
@end

@implementation LumenMarkdownPictureCell

static const CGFloat MDPicturePad = 12;

- (void)dealloc { [link release]; [image release]; [problem release]; [words release]; [super dealloc]; }

- (NSString *)name
{
    return [link->text length] ? link->text : [[link->address lastPathComponent] length] ? [link->address lastPathComponent] : @"Picture";
}

- (NSSize)say:(NSString *)text size:(CGFloat)size color:(NSColor *)color width:(CGFloat)width
{
    LumenMarkdownFlow *flow = [[[LumenMarkdownFlow alloc] initWithText:[[[NSAttributedString alloc] initWithString:text
        attributes:[NSDictionary dictionaryWithObjectsAndKeys:LMFont(size * scale, NO), NSFontAttributeName,
            color, NSForegroundColorAttributeName, nil]] autorelease] width:width] autorelease];
    [words addObject:flow];
    return [flow size];
}

- (NSSize)layoutForWidth:(CGFloat)width
{
    width = floor(MAX(width, 60));
    if (words && laidOut == width) return whole;
    laidOut = width;
    [words release];
    words = [NSMutableArray new];
    if (state == LumenPictureProblem) {
        CGFloat inner = MIN(width, LMSizeSheet * scale) - 3 * MDPicturePad - LMSizeIcon;
        NSSize a = [self say:[self name] size:LMTypeLabelSize color:LMColorInk() width:inner];
        NSSize b = [self say:problem ?: @"" size:LMTypeCaptionSize color:LMRawColor(LMPaletteCurrent().mutedStrong) width:inner];
        box = NSMakeSize(ceil(MAX(a.width, b.width)) + 3 * MDPicturePad + LMSizeIcon, a.height + b.height + 2 * MDPicturePad);
        return whole = NSMakeSize(box.width, box.height + LMSpace1);
    }
    box = NSZeroSize;
    if (natural.width >= 1 && natural.height >= 1) {
        CGFloat fit = MIN(1, MIN(width / natural.width, LMSizeReplyPicture / natural.height));
        box = NSMakeSize(MAX(1, floor(natural.width * fit)), MAX(1, floor(natural.height * fit)));
    }
    whole = box;
    if ([link->text length]) {
        NSSize caption = [self say:link->text size:LMTypeCaptionSize color:LMRawColor(LMPaletteCurrent().mutedStrong)
                             width:MAX(box.width, MIN(width, LMSizePopover * scale))];
        whole = NSMakeSize(MAX(box.width, caption.width), box.height + (box.height ? LMSpace1 : 0) + caption.height);
    } else if (!box.height) whole = NSMakeSize(1, LMTypeLabelHeight);
    whole.height += LMSpace1;
    return whole;
}

- (NSSize)cellSize { return [self layoutForWidth:laidOut > 0 ? laidOut : LMSizeFileSheet]; }

- (NSRect)cellFrameForTextContainer:(NSTextContainer *)container
               proposedLineFragment:(NSRect)line
                      glyphPosition:(NSPoint)position
                     characterIndex:(NSUInteger)index
{
    (void)line; (void)position; (void)index;
    NSSize size = [self layoutForWidth:[container containerSize].width - 2 * [container lineFragmentPadding] - indent - 2];
    return NSMakeRect(0, 0, size.width, size.height);
}

- (void)drawWithFrame:(NSRect)frame inView:(NSView *)view
{
    [self layoutForWidth:laidOut];
    NSRect place = { frame.origin, box };
    NSBezierPath *edge = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(place, 0.5, 0.5) xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
    if (box.width > 1) {
        [LMColorHeaderBg() setFill];
        [edge fill];
    }
    if (state == LumenPictureProblem) {
        LMDrawIcon(LMIconImage, NSMakeRect(NSMinX(place) + MDPicturePad, NSMinY(place) + MDPicturePad, LMSizeIcon, LMSizeIcon),
                   LMRawColor(LMPaletteCurrent().mutedStrong), NO);
        NSPoint at = NSMakePoint(NSMinX(place) + 2 * MDPicturePad + LMSizeIcon, NSMinY(place) + MDPicturePad);
        for (LumenMarkdownFlow *flow in words) {
            [flow drawAtPoint:at links:NO];
            at.y += [flow size].height;
        }
    } else {
        if (image && box.width >= 1) {
            [NSGraphicsContext saveGraphicsState];
            [edge addClip];
            [image drawInRect:place fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
            [NSGraphicsContext restoreGraphicsState];
        }
        for (LumenMarkdownFlow *flow in words)
            [flow drawAtPoint:NSMakePoint(NSMinX(frame), NSMaxY(place) + (box.height ? LMSpace1 : 0)) links:NO];
    }
    if (box.width > 1) {
        [LMColorBorder() setStroke];
        [edge stroke];
    }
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

// --- Tables ---

// GNUstep's typesetter ignores NSTextTable, so a table is an attachment whose
// cell wraps its columns to the width offered by the text container. Where even
// the longest words of its columns do not fit side by side, each row becomes a
// record: its cells below each other, with the name of the column beside them.
@interface LumenMarkdownTableCell : NSTextAttachmentCell
{
@public
    NSMutableArray *rows;   // NSArray of NSAttributedString, header first
    CGFloat indent;
    NSMutableArray *widths;
    NSMutableData *tops;    // CGFloat: where each row starts, and the end of the last
    NSMutableDictionary *flows;   // number of a row to its NSArray of LumenMarkdownFlow, for those in use
    NSArray *spots;         // see LumenMarkdownSpots, from the table's corner
    NSString *spoken;       // see LumenMarkdownWords
    CGFloat layoutWidth, scale;
    BOOL links;             // can be followed, so they are underlined
    BOOL records;
}
- (NSSize)layoutForWidth:(CGFloat)width;
- (NSArray *)flowsOfRow:(NSUInteger)row;
- (NSArray *)spots;
- (NSString *)words;
- (NSPoint)cornerOfRow:(NSUInteger)row column:(NSUInteger)column;   // of the words in it, from the table's corner
- (CGFloat)recordLine:(LumenMarkdownFlow *)value column:(NSUInteger)column;
@end

@implementation LumenMarkdownTableCell

static const NSUInteger MDRowsKept = 200;
static const CGFloat MDCellX = 10, MDCellY = 6, MDRecordGap = 4;

- (id)init
{
    self = [super init];
    if (self) rows = [NSMutableArray new];
    scale = 1;
    return self;
}

- (void)dealloc
{
    [rows release];
    [widths release];
    [tops release];
    [flows release];
    [spots release];
    [spoken release];
    [super dealloc];
}

// The width of a text on one line, with the room around its chips, which its size leaves out.
static CGFloat markdownWidth(NSAttributedString *text)
{
    CGFloat width = [text size].width;
    NSRange run;
    for (NSUInteger i = 0; i < [text length]; i = NSMaxRange(run))
        width += [[text attribute:NSKernAttributeName atIndex:i effectiveRange:&run] ?: [NSNumber numberWithInt:0] doubleValue];
    return ceil(width);
}

// Latin words in one style, which are as tall as any other such words on one line.
static BOOL markdownIsOneRun(NSAttributedString *text)
{
    NSRange run;
    NSUInteger length = [text length];
    if ([text attribute:NSAttachmentAttributeName atIndex:0 effectiveRange:NULL]) return NO;
    [text attributesAtIndex:0 longestEffectiveRange:&run inRange:NSMakeRange(0, length)];
    if (run.length < length) return NO;
    NSString *string = [text string];
    for (NSUInteger i = 0; i < length; i++) {
        unichar c = [string characterAtIndex:i];
        if (c < ' ' || (c > 0x24f && c != MDBreak)) return NO;
    }
    return YES;
}

// `known` keeps the widths of words in one style, by their font. The rows of a table repeat most of them.
static CGFloat markdownLongestWord(NSAttributedString *text, NSMutableDictionary *known)
{
    CGFloat longest = 0;
    NSMutableDictionary *widths = nil;
    NSFont *font = [text length] && markdownIsOneRun(text) ? [text attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL] : nil;
    if (font) {
        NSString *name = [NSString stringWithFormat:@"%@ %g", [font fontName], [font pointSize]];
        if (!(widths = [known objectForKey:name])) [known setObject:widths = [NSMutableDictionary dictionary] forKey:name];
    }
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *s = [text string];
    NSUInteger start = 0, n = [s length];
    for (NSUInteger i = 0; i <= n; i++) {
        if (i < n && [s characterAtIndex:i] != MDBreak && ![space characterIsMember:[s characterAtIndex:i]]) continue;
        if (i > start) {
            NSString *word = widths ? [s substringWithRange:NSMakeRange(start, i - start)] : nil;
            NSNumber *width = word ? [widths objectForKey:word] : nil;
            if (!width) {
                width = [NSNumber numberWithDouble:markdownWidth([text attributedSubstringFromRange:NSMakeRange(start, i - start)])];
                if (word) [widths setObject:width forKey:word];
            }
            longest = MAX(longest, [width doubleValue]);
        }
        start = i + 1;
    }
    return longest;
}

- (NSSize)layoutForWidth:(CGFloat)width
{
    width = floor(MAX(width, 60));
    NSUInteger columns = [rows count] ? [[rows objectAtIndex:0] count] : 0;
    if (!columns) return NSMakeSize(1, 1);
    const NSUInteger count = columns;
    if (!widths || layoutWidth != width) {
        layoutWidth = width;
        CGFloat natural[columns], minimum[columns], shared[columns], least = 0, label = 0;
        NSMutableDictionary *words = [NSMutableDictionary dictionary];
        CGFloat *wide = [[NSMutableData dataWithLength:[rows count] * columns * sizeof(CGFloat)] mutableBytes];
        for (NSUInteger c = 0; c < columns; c++) {
            natural[c] = minimum[c] = 24;
            NSUInteger at = c;
            for (NSArray *row in rows) {
                CGFloat *here = wide + at;
                at += count;
                if (c >= [row count]) continue;
                NSAttributedString *text = [row objectAtIndex:c];
                CGFloat whole = *here = markdownWidth(text) + 2;
                natural[c] = MAX(natural[c], whole);
                if (whole <= minimum[c]) continue;
                // A few characters, such as a number and its unit, stay on one line.
                minimum[c] = MAX(minimum[c], whole <= 64 * scale ? whole : MIN(160 * scale, markdownLongestWord(text, words) + 2));
            }
            natural[c] += 2 * MDCellX;
            minimum[c] = MIN(natural[c], minimum[c] + 2 * MDCellX);
            least += minimum[c];
            label = MAX(label, markdownWidth([[rows objectAtIndex:0] objectAtIndex:c]) + 2 + 2 * MDCellX);
        }
        [widths release];
        widths = [NSMutableArray new];
        records = least > width && columns > 1 && [rows count] > 1;
        if (records) {
            columns = 2;
            shared[0] = MIN(label, floor(width * 0.4));
            shared[1] = width - shared[0];
        } else LMTableColumnWidths(natural, minimum, columns, width, shared);
        for (NSUInteger c = 0; c < columns; c++) [widths addObject:[NSNumber numberWithDouble:shared[c]]];
        [tops release];
        tops = [[NSMutableData alloc] initWithLength:([rows count] + 1) * sizeof(CGFloat)];
        [flows release];
        flows = [NSMutableDictionary new];
        [spots release]; spots = nil;
        CGFloat *top = [tops mutableBytes];
        // Most cells of a long table are a few plain words on one line, all as tall as each other.
        NSMutableDictionary *lines = [NSMutableDictionary dictionary];   // attributes to height
        for (NSUInteger r = 0; r < [rows count]; r++) {
            NSAutoreleasePool *pool = [NSAutoreleasePool new];
            CGFloat tallest = records ? 0 : 14;
            BOOL plain = !records;
            NSArray *row = [rows objectAtIndex:r];
            for (NSUInteger c = 0; c < MIN(count, [row count]) && plain; c++) {
                NSAttributedString *text = [row objectAtIndex:c];
                if (![text length]) continue;
                if (!(plain = wide[r * count + c] <= shared[c] - 2 * MDCellX && markdownIsOneRun(text))) break;
                NSDictionary *style = [text attributesAtIndex:0 effectiveRange:NULL];
                NSNumber *known = [lines objectForKey:style];
                if (!known) {
                    LumenMarkdownFlow *line = [[[LumenMarkdownFlow alloc] initWithText:text width:shared[c] - 2 * MDCellX] autorelease];
                    [lines setObject:known = [NSNumber numberWithDouble:[line size].height] forKey:style];
                }
                tallest = MAX(tallest, [known doubleValue]);
            }
            if (plain) {
                top[r + 1] = top[r] + tallest + 2 * MDCellY;
                [pool drain];
                continue;
            }
            tallest = records ? 0 : 14;
            NSArray *laid = [self flowsOfRow:r];
            for (NSUInteger c = 0; c < [laid count]; c++) {
                LumenMarkdownFlow *cell = [laid objectAtIndex:c];
                if (!records) tallest = MAX(tallest, [cell size].height);
                else if (r) tallest += [self recordLine:cell column:c] + (c ? MDRecordGap : 0);
            }
            top[r + 1] = top[r] + (records && !r ? 0 : tallest + 2 * MDCellY);
            [pool drain];
        }
    }
    NSSize size = NSZeroSize;
    for (NSNumber *w in widths) size.width += [w doubleValue];
    size.height = ((const CGFloat *)[tops bytes])[[rows count]];
    return size;
}

// The words of a row, laid out. A long table keeps those of a few screens and makes the others again.
- (NSArray *)flowsOfRow:(NSUInteger)r
{
    NSNumber *key = [NSNumber numberWithUnsignedInteger:r];
    NSArray *known = [flows objectForKey:key];
    if (known) return [[known retain] autorelease];
    NSArray *row = [rows objectAtIndex:r], *names = [rows objectAtIndex:0];
    NSMutableArray *laid = [NSMutableArray array];
    for (NSUInteger c = 0; c < MIN([names count], [row count]); c++) {
        CGFloat inner = MAX(8, [[widths objectAtIndex:records ? r > 0 : c] doubleValue] - 2 * MDCellX);
        NSAttributedString *text = [row objectAtIndex:c];
        if (records) {
            NSMutableAttributedString *plain = [[text mutableCopy] autorelease];
            [plain setAlignment:NSNaturalTextAlignment range:NSMakeRange(0, [plain length])];
            text = plain;
        }
        [laid addObject:[[[LumenMarkdownFlow alloc] initWithText:text width:inner] autorelease]];
    }
    if ([flows count] > MDRowsKept) {
        NSArray *head = [[[flows objectForKey:[NSNumber numberWithInt:0]] retain] autorelease];
        [flows removeAllObjects];
        if (head) [flows setObject:head forKey:[NSNumber numberWithInt:0]];
    }
    [flows setObject:laid forKey:key];
    return laid;
}

// The first row that ends below `y`, from the top of the table.
- (NSUInteger)rowAt:(CGFloat)y
{
    const CGFloat *top = [tops bytes];
    NSUInteger from = 0, to = [rows count];
    while (from < to) {
        NSUInteger middle = (from + to) / 2;
        if (top[middle + 1] <= y) from = middle + 1; else to = middle;
    }
    return from;
}

// Links and pictures in the cells, looked for once in a layout.
- (NSArray *)spots
{
    if (spots) return spots;
    NSMutableArray *found = [NSMutableArray array];
    NSMutableString *said = [NSMutableString string];
    for (NSUInteger r = 0; r < [rows count]; r++) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        NSArray *row = [rows objectAtIndex:r];
        for (NSUInteger c = 0; c < MIN([[rows objectAtIndex:0] count], [row count]); c++) {
            NSAttributedString *text = [row objectAtIndex:c];
            BOOL any = NO;
            NSRange run;
            for (NSUInteger i = 0; i < [text length] && !any; i = NSMaxRange(run)) {
                NSDictionary *attributes = [text attributesAtIndex:i effectiveRange:&run];
                any = [attributes objectForKey:LumenMDLink] || [attributes objectForKey:NSAttachmentAttributeName];
            }
            if (any) for (LumenMarkdownSpot *spot in LumenMarkdownSpots(((LumenMarkdownFlow *)[[self flowsOfRow:r] objectAtIndex:c])->manager,
                    [self cornerOfRow:r column:c])) {
                spot->words.location += [said length];
                [found addObject:spot];
            }
            [said appendString:any ? LumenMarkdownWords(text) : [text string]];
            [said appendString:@"\t"];
        }
        [pool drain];
    }
    [spoken release]; spoken = [said copy];
    return spots = [found copy];
}
- (NSString *)words { [self spots]; return spoken; }

// The height of a value in a record, or of its column's name when that is taller.
- (CGFloat)recordLine:(LumenMarkdownFlow *)value column:(NSUInteger)column
{
    LumenMarkdownFlow *heading = [[self flowsOfRow:0] objectAtIndex:column];
    return MAX([value size].height, [heading size].height);
}

- (NSPoint)cornerOfRow:(NSUInteger)row column:(NSUInteger)column
{
    NSPoint at = NSMakePoint(MDCellX, MDCellY + ((const CGFloat *)[tops bytes])[row]);
    if (!records) {
        for (NSUInteger c = 0; c < column; c++) at.x += [[widths objectAtIndex:c] doubleValue];
        return at;
    }
    // The names of the columns are read in the first record.
    if (row) at.x += [[widths objectAtIndex:0] doubleValue];
    NSArray *values = [self flowsOfRow:MAX(row, 1)];
    for (NSUInteger c = 0; c < MIN(column, [values count]); c++)
        at.y += [self recordLine:[values objectAtIndex:c] column:c] + MDRecordGap;
    return at;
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
    NSColor *border = LMColorBorder();
    if (![tops length]) return;
    const CGFloat *top = [tops bytes];
    // Of a long table, the rows that are on screen.
    NSUInteger first = 0, end = [rows count];
    if (!view) view = [NSView focusView];
    if ([view window] && [NSGraphicsContext currentContextDrawingToScreen]) {
        NSRect seen = NSIntersectionRect([view visibleRect], frame);
        if (NSIsEmptyRect(seen)) return;
        first = [self rowAt:NSMinY(seen) - NSMinY(frame)];
        end = MIN(end, [self rowAt:NSMaxY(seen) - NSMinY(frame)] + 1);
    }
    [LMColorHeaderBg() setFill];
    NSRectFill(records ? NSMakeRect(NSMinX(frame), NSMinY(frame), [[widths objectAtIndex:0] doubleValue], NSHeight(frame))
                       : NSMakeRect(NSMinX(frame), NSMinY(frame), NSWidth(frame), top[1]));
    for (NSUInteger r = first; r < end; r++) {
        NSArray *row = [self flowsOfRow:r];
        for (NSUInteger c = 0; c < [row count] && !(records && !r); c++) {
            NSPoint at = [self cornerOfRow:r column:c];
            at.x += NSMinX(frame);
            at.y += NSMinY(frame);
            [[row objectAtIndex:c] drawAtPoint:at links:links];
            if (records) [[[self flowsOfRow:0] objectAtIndex:c] drawAtPoint:NSMakePoint(NSMinX(frame) + MDCellX, at.y) links:links];
        }
        [border setFill];
        if (r + 1 < [rows count] && top[r + 1] > 0) NSRectFill(NSMakeRect(NSMinX(frame), NSMinY(frame) + top[r + 1] - 1, NSWidth(frame), 1));
    }
    [border setFill];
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

// --- Where things are, and the decorations around them ---

// The rects of some characters, one for each line, as tall as their font. A
// line's own trailing spaces are left out.
static NSArray *markdownLineRects(NSLayoutManager *manager, NSRange characters)
{
    NSTextStorage *storage = [manager textStorage];
    NSTextContainer *container = [[manager textContainers] objectAtIndex:0];
    NSString *string = [storage string];
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSMutableArray *rects = [NSMutableArray array];
    NSRange glyphs = [manager glyphRangeForCharacterRange:characters actualCharacterRange:NULL], line;
    for (NSUInteger g = glyphs.location; g < NSMaxRange(glyphs); g = NSMaxRange(line)) {
        NSRect fragment = [manager lineFragmentRectForGlyphAtIndex:g effectiveRange:&line];
        if (!line.length) break;
        NSRange piece = NSIntersectionRange(line, glyphs);
        NSUInteger next = NSMaxRange(piece);
        while (piece.length && [space characterIsMember:[string characterAtIndex:
                [manager characterIndexForGlyphAtIndex:NSMaxRange(piece) - 1]]]) piece.length--;
        if (!piece.length) continue;
        NSUInteger count = 0;
        NSRectArray found = [manager rectArrayForGlyphRange:piece withinSelectedGlyphRange:NSMakeRange(NSNotFound, 0)
                                            inTextContainer:container rectCount:&count];
        if (!count) continue;
        NSRect r = found[0];
        // The gap that follows a chip belongs to the next character.
        NSNumber *gap = NSMaxRange(piece) == next && next < NSMaxRange(line)
            ? [storage attribute:NSKernAttributeName atIndex:[manager characterIndexForGlyphAtIndex:next] effectiveRange:NULL] : nil;
        if (gap) r.size.width -= [gap doubleValue];
        NSFont *font = [storage attribute:NSFontAttributeName atIndex:[manager characterIndexForGlyphAtIndex:piece.location] effectiveRange:NULL];
        CGFloat base = NSMinY(fragment) + [manager locationForGlyphAtIndex:piece.location].y;
        r.origin.y = floor(base - [font ascender]);
        r.size.height = ceil(base - [font descender]) - NSMinY(r);
        [rects addObject:[NSValue valueWithRect:r]];
    }
    return rects;
}

// Where an attachment is drawn, from the corner of the text.
static NSRect markdownAttachmentRect(NSLayoutManager *manager, NSUInteger character, NSSize size)
{
    NSUInteger glyph = [manager glyphRangeForCharacterRange:NSMakeRange(character, 1) actualCharacterRange:NULL].location;
    NSRect fragment = [manager lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
    NSPoint at = [manager locationForGlyphAtIndex:glyph];
    return NSMakeRect(NSMinX(fragment) + at.x, NSMinY(fragment) + at.y - size.height, size.width, size.height);
}

static NSString *LumenMarkdownWords(NSAttributedString *text)
{
    NSMutableString *words = [NSMutableString string];
    NSRange all = NSMakeRange(0, [text length]), run;
    for (NSUInteger i = 0; i < all.length; i = NSMaxRange(run)) {
        id cell = [[text attribute:NSAttachmentAttributeName atIndex:i longestEffectiveRange:&run inRange:all] attachmentCell];
        if ([cell isKindOfClass:[LumenMarkdownTableCell class]]) [words appendString:[(LumenMarkdownTableCell *)cell words]];
        else if ([cell isKindOfClass:[LumenMarkdownPictureCell class]]) [words appendString:[(LumenMarkdownPictureCell *)cell name] ?: @""];
        else { [words appendString:[[text string] substringWithRange:run]]; continue; }
        [words appendString:@"\ufffc"];
    }
    return words;
}

// Every link and picture of a text, in the order they are read.
static NSArray *LumenMarkdownSpots(NSLayoutManager *manager, NSPoint origin)
{
    NSTextStorage *storage = [manager textStorage];
    NSMutableArray *spots = [NSMutableArray array];
    NSRange all = NSMakeRange(0, [storage length]), run;
    NSUInteger more = 0;   // what tables and names of pictures have added so far
    for (NSUInteger i = 0; i < all.length; i = NSMaxRange(run)) {
        id cell = [[storage attribute:NSAttachmentAttributeName atIndex:i longestEffectiveRange:&run inRange:all] attachmentCell];
        if ([cell isKindOfClass:[LumenMarkdownTableCell class]]) {
            LumenMarkdownTableCell *table = cell;
            NSRect place = markdownAttachmentRect(manager, i, [table cellSize]);
            for (LumenMarkdownSpot *inside in [table spots]) {
                LumenMarkdownSpot *spot = [inside movedBy:NSMakePoint(origin.x + NSMinX(place), origin.y + NSMinY(place))];
                spot->words.location += i + more;
                [spots addObject:spot];
            }
            more += [[table words] length] + 1 - run.length;
            continue;
        }
        if ([cell isKindOfClass:[LumenMarkdownPictureCell class]]) {
            LumenMarkdownPictureCell *picture = cell;
            NSRect place = markdownAttachmentRect(manager, i, [picture cellSize]);
            LumenMarkdownSpot *spot = [[LumenMarkdownSpot new] autorelease];
            spot->link = [picture->link retain];
            spot->picture = [picture retain];
            place.size = picture->box.height ? picture->box : picture->whole;
            spot->rects = [[NSArray alloc] initWithObjects:[NSValue valueWithRect:NSOffsetRect(place, origin.x, origin.y)], nil];
            spot->words = NSMakeRange(i + more, [[picture name] length] + 1);
            more += spot->words.length - run.length;
            [spots addObject:spot];
            continue;
        }
        NSRange here = run, part;
        for (NSUInteger j = i; j < NSMaxRange(here); j = NSMaxRange(part)) {
            LumenMarkdownLink *link = [storage attribute:LumenMDLink atIndex:j longestEffectiveRange:&part inRange:here];
            if (!link) continue;
            NSMutableArray *rects = [NSMutableArray array];
            for (NSValue *rect in markdownLineRects(manager, part))
                [rects addObject:[NSValue valueWithRect:NSOffsetRect([rect rectValue], origin.x, origin.y)]];
            if (![rects count]) continue;
            LumenMarkdownSpot *spot = [[LumenMarkdownSpot new] autorelease];
            spot->link = [link retain];
            spot->rects = [rects copy];
            spot->words = NSMakeRange(part.location + more, part.length);
            [spots addObject:spot];
        }
    }
    return spots;
}

static NSRect markdownBlockRect(NSLayoutManager *manager, NSRange characters)
{
    NSTextContainer *container = [[manager textContainers] objectAtIndex:0];
    NSRange glyphs = [manager glyphRangeForCharacterRange:characters actualCharacterRange:NULL];
    if (!glyphs.length) return NSZeroRect;
    NSRect first = [manager lineFragmentRectForGlyphAtIndex:glyphs.location effectiveRange:NULL];
    NSRect last = [manager lineFragmentRectForGlyphAtIndex:NSMaxRange(glyphs) - 1 effectiveRange:NULL];
    return NSMakeRect([container lineFragmentPadding], NSMinY(first),
                      [container containerSize].width - 2 * [container lineFragmentPadding], NSMaxY(last) - NSMinY(first));
}

// Code panels, the chips of inline code, rules and quote bars.
static void LumenMarkdownDrawUnder(NSLayoutManager *manager, NSPoint origin, NSRange characters)
{
    NSTextStorage *storage = [manager textStorage];
    NSRange all = NSMakeRange(0, [storage length]), run;
    characters = NSIntersectionRange(characters, all);
    for (NSUInteger i = characters.location; i < NSMaxRange(characters); i = NSMaxRange(run)) {
        NSArray *code = [storage attribute:LumenMDCode atIndex:i longestEffectiveRange:&run inRange:all];
        if (!code) continue;
        CGFloat left = [[code objectAtIndex:0] doubleValue];
        NSRect r = NSOffsetRect(markdownBlockRect(manager, run), origin.x + left, origin.y);
        r.size.width = MAX(20, NSWidth(r) - left);
        r = NSInsetRect(r, 0.5, 0.5 - MDCodePad + 2);
        NSBezierPath *panel = [NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
        [LMColorHeaderBg() setFill];
        [panel fill];
        [LMColorBorder() setStroke];
        [panel stroke];
    }
    for (NSUInteger i = characters.location; i < NSMaxRange(characters); i = NSMaxRange(run)) {
        if (![storage attribute:LumenMDChip atIndex:i longestEffectiveRange:&run inRange:all]) continue;
        for (NSValue *line in markdownLineRects(manager, run)) {
            NSRect r = NSInsetRect(NSOffsetRect([line rectValue], origin.x, origin.y), -MDChipPad + 0.5, -0.5);
            NSBezierPath *chip = [NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusGroupInner yRadius:LMRadiusGroupInner];
            [LMColorHeaderBg() setFill];
            [chip fill];
            [LMColorBorder() setStroke];
            [chip stroke];
        }
    }
    for (NSUInteger i = characters.location; i < NSMaxRange(characters); i = NSMaxRange(run)) {
        NSNumber *mark = [storage attribute:LumenMDMark atIndex:i longestEffectiveRange:&run inRange:all];
        if (!mark) continue;
        NSRect line = NSOffsetRect([[markdownLineRects(manager, run) lastObject] rectValue], origin.x, origin.y);
        CGFloat size = [[storage attribute:NSFontAttributeName atIndex:i effectiveRange:NULL] pointSize];
        [LMColorMuted() setStroke];
        if ([mark intValue] == 2) {
            CGFloat across = round(size * 0.3);
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(round(NSMinX(line)) + 1.5, round(NSMidY(line) - across / 2) + 0.5, across, across)] stroke];
            continue;
        }
        CGFloat side = round(size * 0.86);
        NSRect r = NSMakeRect(round(NSMinX(line)) + 0.5, round(NSMidY(line) - side / 2) + 0.5, side - 1, side - 1);
        NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusGroupInner yRadius:LMRadiusGroupInner];
        [box stroke];
        if ([mark intValue] == 1) LMDrawIcon(LMIconCheck, NSInsetRect(r, 1, 1), LMColorAccentText(), NO);
    }
    for (NSUInteger i = characters.location; i < NSMaxRange(characters); i = NSMaxRange(run)) {
        NSNumber *left = [storage attribute:LumenMDRule atIndex:i longestEffectiveRange:&run inRange:all];
        if (!left) continue;
        NSRect r = NSOffsetRect(markdownBlockRect(manager, run), origin.x, origin.y);
        [LMColorBorder() setFill];
        NSRectFill(NSMakeRect(NSMinX(r) + [left doubleValue], floor(NSMidY(r)), MAX(0, NSWidth(r) - [left doubleValue]), 1));
    }
    for (NSUInteger i = characters.location; i < NSMaxRange(characters); i = NSMaxRange(run)) {
        NSArray *bars = [storage attribute:LumenMDQuote atIndex:i longestEffectiveRange:&run inRange:all];
        if (!bars) continue;
        NSRect r = NSOffsetRect(markdownBlockRect(manager, run), origin.x, origin.y);
        [LMColorBorder() setFill];
        for (NSNumber *bar in bars)
            NSRectFill(NSMakeRect(NSMinX(r) + [bar doubleValue], NSMinY(r), 3, NSHeight(r)));
    }
}

// The lines through struck words and, where they can be followed, under links.
static void LumenMarkdownDrawOver(NSLayoutManager *manager, NSPoint origin, NSRange characters, BOOL links)
{
    NSTextStorage *storage = [manager textStorage];
    NSRange all = NSMakeRange(0, [storage length]), run;
    characters = NSIntersectionRange(characters, all);
    for (NSUInteger i = characters.location; i < NSMaxRange(characters); i = NSMaxRange(run)) {
        NSDictionary *attributes = [storage attributesAtIndex:i effectiveRange:&run];
        BOOL struck = [attributes objectForKey:NSStrikethroughStyleAttributeName] != nil;
        // A chip has an edge of its own. Its color says that it is a link.
        BOOL lined = links && [attributes objectForKey:LumenMDLink] && ![attributes objectForKey:LumenMDChip] &&
            ![attributes objectForKey:NSAttachmentAttributeName];
        if (!struck && !lined) continue;
        NSFont *font = [attributes objectForKey:NSFontAttributeName];
        for (NSValue *line in markdownLineRects(manager, run)) {
            NSRect r = NSOffsetRect([line rectValue], origin.x, origin.y);
            [[attributes objectForKey:NSForegroundColorAttributeName] setFill];
            if (struck) NSRectFill(NSMakeRect(NSMinX(r), floor(NSMidY(r)), NSWidth(r), 1));
            if (lined) NSRectFill(NSMakeRect(NSMinX(r), ceil(NSMinY(r) + [font ascender]) + 2, NSWidth(r), 1));
        }
    }
}

// A range as it is copied: a table with tabs between its columns, a picture as
// its caption, and a link with its address behind it when the words do not say it.
static NSString *LumenMarkdownPlainText(NSAttributedString *text, NSRange range)
{
    NSMutableString *out = [NSMutableString string];
    NSString *string = [text string];
    NSRange all = NSMakeRange(0, [string length]), run;
    range = NSIntersectionRange(range, all);
    for (NSUInteger i = range.location; i < NSMaxRange(range); i = NSMaxRange(run)) {
        id cell = [[text attribute:NSAttachmentAttributeName atIndex:i longestEffectiveRange:&run inRange:range] attachmentCell];
        if ([cell isKindOfClass:[LumenMarkdownTableCell class]]) {
            NSMutableArray *lines = [NSMutableArray array];
            for (NSArray *row in ((LumenMarkdownTableCell *)cell)->rows) {
                NSMutableArray *columns = [NSMutableArray array];
                for (NSAttributedString *words in row) [columns addObject:LumenMarkdownPlainText(words, NSMakeRange(0, [words length]))];
                [lines addObject:[columns componentsJoinedByString:@"\t"]];
            }
            [out appendString:[lines componentsJoinedByString:@"\n"]];
            continue;
        }
        if ([cell isKindOfClass:[LumenMarkdownPictureCell class]]) {
            LumenMarkdownPictureCell *picture = cell;
            [out appendFormat:@"%@ (%@)", [picture name], picture->link->address];
            continue;
        }
        NSRange whole;
        LumenMarkdownLink *link = [text attribute:LumenMDLink atIndex:i longestEffectiveRange:&whole inRange:all];
        run = NSIntersectionRange(whole, run);
        NSString *words = markdownWithoutBreaks([string substringWithRange:run]);
        [out appendString:words];
        if (!link || !NSEqualRanges(whole, run)) continue;
        NSString *address = link->address, *said = [words hasSuffix:@"/"] ? words : [words stringByAppendingString:@"/"];
        for (NSString *start in [NSArray arrayWithObjects:@"", @"mailto:", @"http://", @"https://", nil])
            if ([[start stringByAppendingString:said] isEqual:[address hasSuffix:@"/"] ? address : [address stringByAppendingString:@"/"]])
                address = nil;
        if (address) [out appendFormat:@" (%@)", address];
    }
    return out;
}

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
    CGFloat scale;
    id<LumenMarkdownPictures> pictures;
    LumenMarkdownLink *target;       // the link that is open, and its first character
    NSUInteger targetStart, chipStart;
    NSMutableString *caption;        // of the picture that is open
    NSString *pictureAddress;
    BOOL afterChip;
} MarkdownState;

// How far a list sets its text in. Numbers need the room of two digits.
static CGFloat markdownListStep(MarkdownState *s, NSNumber *list)
{
    return ([list integerValue] < 0 ? 22 : 28) * s->scale;
}

static CGFloat markdownIndent(MarkdownState *s)
{
    CGFloat indent = 16 * [s->quotes count];
    for (NSNumber *list in s->lists) indent += markdownListStep(s, list);
    return indent;
}

// Let a long path or address go on to the next line after a slash, and a long
// name after its punctuation, instead of anywhere in a word.
static NSString *markdownBreakable(NSString *text, NSUInteger longWord)
{
    static const NSUInteger longName = 12;
    NSMutableString *out = nil;
    NSUInteger n = [text length], start = 0;
    for (NSUInteger i = 0; i <= n; i++) {
        unichar c = i < n ? [text characterAtIndex:i] : ' ';
        if (c != ' ' && c != '\n' && c != '\t') continue;
        if (i - start > longWord) {
            if (!out) out = [NSMutableString stringWithString:[text substringToIndex:start]];
            NSUInteger since = 0;
            for (NSUInteger j = start; j < i; j++) {
                unichar each = [text characterAtIndex:j];
                [out appendFormat:@"%C", each];
                BOOL slash = each == '/' && j + 1 < i && [text characterAtIndex:j + 1] != '/';
                BOOL mark = ++since >= longName && i - j > 4 && strchr("-_.?&=:,", each < 128 ? each : 'a');
                if ((slash || mark) && j + 1 < i) { [out appendFormat:@"%C", MDBreak]; since = 0; }
            }
        } else if (out) [out appendString:[text substringWithRange:NSMakeRange(start, i - start)]];
        if (out && i < n) [out appendFormat:@"%C", c];
        start = i + 1;
    }
    return out ?: text;
}

static NSDictionary *markdownAttributes(MarkdownState *s)
{
    static const CGFloat headings[] = { 14, 24, 20, 17, 15, 14, 13 };
    CGFloat size = (s->table ? 13 : headings[s->heading]) * s->scale;
    BOOL bold = s->bold || s->heading || s->headerCell;
    NSColor *color = LMColorInk();
    if ([s->quotes count] || s->heading == 6 || s->image) color = LMColorMuted();
    if (s->strike) color = LMColorMuted();
    if (s->link && (!s->image || s->pictures)) color = LMColorAccentText();
    NSMutableDictionary *a = [NSMutableDictionary dictionary];
    if (s->code || s->inCode) {
        [a setObject:markdownCodeFont(s->inCode ? 12.5 * s->scale : size - s->scale) forKey:NSFontAttributeName];
        // A code block has a panel behind it, and code in a sentence a chip.
        if (!s->inCode) [a setObject:[NSNumber numberWithInteger:s->serial] forKey:LumenMDChip];
    } else {
        [a setObject:markdownFont(size, bold, s->italic || (s->image && !s->pictures)) forKey:NSFontAttributeName];
    }
    [a setObject:color forKey:NSForegroundColorAttributeName];
    if (s->strike)
        [a setObject:[NSNumber numberWithInt:NSUnderlineStyleSingle] forKey:NSStrikethroughStyleAttributeName];
    if (s->target) [a setObject:s->target forKey:LumenMDLink];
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
                LMFont(14 * s->scale, [s->marker isEqual:@"•"] || [s->marker isEqual:@"◦"]), NSFontAttributeName,
                LMRawColor(LMPaletteCurrent().mutedStrong), NSForegroundColorAttributeName, nil];
            markdownAppendRaw(s, [s->marker stringByAppendingString:@"\t"], plain);
            // Few fonts have these. They are drawn, and copied as the characters they are.
            NSUInteger mark = [@"☐☑◦" rangeOfString:s->marker].location;
            if (mark != NSNotFound)
                [s->out addAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
                    [NSNumber numberWithUnsignedInteger:mark], LumenMDMark,
                    [NSColor clearColor], NSForegroundColorAttributeName, nil] range:NSMakeRange([s->out length] - 2, 1)];
        }
    }
    NSUInteger at = [s->out length];
    if (s->chipStart == NSNotFound) s->chipStart = at;
    if (s->targetStart == NSNotFound) s->targetStart = at;
    markdownAppendRaw(s, s->inCode ? text : markdownBreakable(text, s->table ? 16 : 24), markdownAttributes(s));
    // Room for the sides of a chip, at its start here and before what follows it.
    if ((s->code && s->chipStart == at) || s->afterChip)
        [s->out addAttribute:NSKernAttributeName value:[NSNumber numberWithDouble:MDChipGap * (s->code && s->afterChip ? 2 : 1)]
                       range:NSMakeRange(at, 1)];
    s->afterChip = NO;
}

// Finish the open paragraph and apply its layout and decorations.
static void markdownClose(MarkdownState *s, CGFloat after)
{
    if (!s->open) return;
    s->open = s->afterChip = NO;
    markdownAppendRaw(s, @"\n", [s->out attributesAtIndex:[s->out length] - 1 effectiveRange:NULL]);
    // Shading on the line ending would reach the right margin.
    for (NSString *name in [NSArray arrayWithObjects:LumenMDChip, LumenMDLink, NSKernAttributeName,
                            NSStrikethroughStyleAttributeName, nil])
        [s->out removeAttribute:name range:NSMakeRange([s->out length] - 1, 1)];
    NSRange range = NSMakeRange(s->start, [s->out length] - s->start);
    CGFloat indent = markdownIndent(s);
    NSMutableParagraphStyle *style = [[[NSParagraphStyle defaultParagraphStyle] mutableCopy] autorelease];
    [style setHeadIndent:indent];
    [style setFirstLineHeadIndent:s->marker ? indent - markdownListStep(s, [s->lists lastObject]) + 4 : indent];
    [style setTabStops:[NSArray arrayWithObject:
        [[[NSTextTab alloc] initWithType:NSLeftTabStopType location:indent] autorelease]]];
    [style setDefaultTabInterval:28];
    [style setLineSpacing:s->heading ? 1 : 3 * s->scale];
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

static void markdownAttach(MarkdownState *s, NSTextAttachmentCell *cell)
{
    NSTextAttachment *attachment = [[[NSTextAttachment alloc] initWithFileWrapper:nil] autorelease];
    [attachment setAttachmentCell:cell];
    unichar object = NSAttachmentCharacter;
    markdownAppend(s, [NSString stringWithCharacters:&object length:1]);
    [s->out addAttribute:NSAttachmentAttributeName value:attachment range:NSMakeRange([s->out length] - 1, 1)];
}

static void markdownCloseTable(MarkdownState *s)
{
    LumenMarkdownTableCell *cell = s->table;
    s->table = nil;
    cell->indent = markdownIndent(s);
    cell->links = s->pictures != nil;
    markdownAttach(s, cell);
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
            s->table->scale = s->scale;
            break;
        case MD_BLOCK_TR:
            s->row = [NSMutableArray array];
            break;
        case MD_BLOCK_TH:
        case MD_BLOCK_TD:
            s->headerCell = type == MD_BLOCK_TH;
            s->align = ((MD_BLOCK_TD_DETAIL *)detail)->align;
            s->afterChip = NO;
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

// An address in the source, with its entities read.
static NSString *markdownAttribute(MD_ATTRIBUTE value)
{
    NSMutableString *out = [NSMutableString string];
    for (MD_SIZE i = 0; value.text && value.substr_offsets[i] < value.size; i++) {
        MD_OFFSET from = value.substr_offsets[i], to = value.substr_offsets[i + 1];
        NSString *part = [[[NSString alloc] initWithBytes:value.text + from length:to - from encoding:NSUTF8StringEncoding] autorelease];
        if (part) [out appendString:value.substr_types[i] == MD_TEXT_ENTITY ? markdownEntity(part) : part];
    }
    return out;
}

static LumenMarkdownLink *markdownLink(NSString *address, NSString *text)
{
    LumenMarkdownLink *link = [[LumenMarkdownLink new] autorelease];
    link->address = [address copy];
    link->text = [text copy];
    return link;
}

static void markdownClosePicture(MarkdownState *s)
{
    NSString *caption = [s->caption stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    LumenMarkdownLink *link = markdownLink(s->pictureAddress, caption), *around = s->target;
    s->caption = nil;
    if (!s->row) {
        LumenMarkdownPictureCell *cell = [[LumenMarkdownPictureCell new] autorelease];
        cell->link = [link retain];
        cell->scale = s->scale;
        cell->indent = markdownIndent(s);
        if ([s->pictures fillPicture:cell]) {
            s->target = nil;
            markdownAttach(s, cell);
            s->target = around;
            return;
        }
    }
    // Not from this computer, or in a table: its caption, as a link to it or to where it already led.
    if (![caption length]) caption = [[link->address lastPathComponent] length] ? [link->address lastPathComponent] : @"Picture";
    if (!around) s->target = link;
    s->link++;
    markdownAppend(s, caption);
    s->link--;
    s->target = around;
}

static int markdownEnterSpan(MD_SPANTYPE type, void *detail, void *user)
{
    MarkdownState *s = user;
    switch (type) {
        case MD_SPAN_EM: s->italic++; break;
        case MD_SPAN_STRONG: s->bold++; break;
        case MD_SPAN_DEL: s->strike++; break;
        case MD_SPAN_CODE:
            s->code++;
            s->serial++;
            s->chipStart = NSNotFound;
            break;
        case MD_SPAN_A:
            s->link++;
            s->target = markdownLink(markdownAttribute(((MD_SPAN_A_DETAIL *)detail)->href), nil);
            s->targetStart = NSNotFound;
            break;
        case MD_SPAN_IMG:
            if (!s->image++) {
                s->imageText = NO;
                if (s->pictures) {
                    s->caption = [NSMutableString string];
                    s->pictureAddress = markdownAttribute(((MD_SPAN_IMG_DETAIL *)detail)->src);
                }
            }
            break;
        default: break;
    }
    return 0;
}

static int markdownLeaveSpan(MD_SPANTYPE type, void *detail, void *user)
{
    (void)detail;
    MarkdownState *s = user;
    switch (type) {
        case MD_SPAN_EM: s->italic--; break;
        case MD_SPAN_STRONG: s->bold--; break;
        case MD_SPAN_DEL: s->strike--; break;
        case MD_SPAN_CODE:
            s->code--;
            s->afterChip = !s->caption && s->chipStart != NSNotFound;
            break;
        case MD_SPAN_A:
            if (s->targetStart < [s->out length])
                s->target->text = [markdownWithoutBreaks([[s->out string] substringFromIndex:s->targetStart]) copy];
            s->link--;
            s->target = nil;
            break;
        case MD_SPAN_IMG:
            if (s->image == 1) {
                if (s->caption) markdownClosePicture(s);
                else if (!s->imageText) markdownAppend(s, @"Image");
            }
            s->image--;
            break;
        default: break;
    }
    return 0;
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
    if (s->caption) {
        if (text) [s->caption appendString:text];
        return 0;
    }
    if (s->image && [text length]) s->imageText = YES;
    markdownAppend(s, text);
    return 0;
}

// Returns nil if the document cannot be parsed, so callers can show the source.
// `scale` is that of the person's text size. With `pictures` a picture is shown
// in its place, or as a link, and links in tables are drawn to be followed.
static NSAttributedString *renderMarkdownAs(NSString *source, CGFloat scale, id<LumenMarkdownPictures> pictures)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    MarkdownState s = { 0 };
    s.document = s.out = [NSMutableAttributedString new];
    s.lists = [NSMutableArray array];
    s.quotes = [NSMutableArray array];
    s.html = [NSMutableString string];
    s.scale = scale;
    s.pictures = pictures;
    s.targetStart = s.chipStart = NSNotFound;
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

static inline NSAttributedString *renderMarkdown(NSString *source)
{
    return renderMarkdownAs(source, 1, nil);
}

// --- Text view with block decorations ---

@interface LumenMarkdownTextView : NSTextView
@end

@implementation LumenMarkdownTextView

- (NSRange)charactersNear:(NSRect)dirty
{
    NSPoint origin = [self textContainerOrigin];
    // Decorations reach slightly past their text.
    NSRect area = NSOffsetRect(NSInsetRect(dirty, 0, -40), -origin.x, -origin.y);
    NSLayoutManager *manager = [self layoutManager];
    return [manager characterRangeForGlyphRange:[manager glyphRangeForBoundingRect:area inTextContainer:[self textContainer]]
                               actualGlyphRange:NULL];
}

- (void)drawViewBackgroundInRect:(NSRect)dirty
{
    [super drawViewBackgroundInRect:dirty];
    if ([[self textStorage] length])
        LumenMarkdownDrawUnder([self layoutManager], [self textContainerOrigin], [self charactersNear:dirty]);
}

- (void)drawRect:(NSRect)dirty
{
    [super drawRect:dirty];
    if ([[self textStorage] length])
        LumenMarkdownDrawOver([self layoutManager], [self textContainerOrigin], [self charactersNear:dirty], NO);
}

- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)pasteboard type:(NSString *)type
{
    if (![type isEqual:NSStringPboardType]) return [super writeSelectionToPasteboard:pasteboard type:type];
    return [pasteboard setString:LumenMarkdownPlainText([self textStorage], [self selectedRange]) forType:type];
}

@end
