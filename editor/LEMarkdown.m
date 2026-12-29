// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEMarkdown.h"
#import "LETable.h"

static NSRegularExpression *pattern(NSString *value) {
    return [NSRegularExpression regularExpressionWithPattern:value options:0 error:NULL];
}
static NSRegularExpression *inlineSyntax(void) {
    static NSRegularExpression *re;
    if (!re) re = [pattern(@"\\\\([|*_`])|`([^`]+)`|\\[([^\\]]+)\\]\\([^()]+\\)"
                           "|\\*{3}([^*]+)\\*{3}|\\*\\*([^*]+)\\*\\*|(?<!\\w)__([^_]+)__(?!\\w)"
                           "|\\*([^*]+)\\*|(?<!\\w)_([^_]+)_(?!\\w)") retain];
    return re;
}
static NSRegularExpression *separator(void) {
    static NSRegularExpression *re;
    if (!re) re = [pattern(@"(?m)^[ \\t]*\\|?(?: *:?-{3,}:? *\\|)+ *:?-{3,}:? *\\|? *$") retain];
    return re;
}
// The colons in the line under a header align its columns.
static NSArray *alignments(NSString *line) {
    NSCharacterSet *blank = [NSCharacterSet whitespaceCharacterSet];
    line = [line stringByTrimmingCharactersInSet:blank];
    if ([line hasPrefix:@"|"]) line = [line substringFromIndex:1];
    if ([line hasSuffix:@"|"]) line = [line substringToIndex:[line length]-1];
    NSMutableArray *result = [NSMutableArray array];
    for (NSString *cell in [line componentsSeparatedByString:@"|"]) {
        cell = [cell stringByTrimmingCharactersInSet:blank];
        BOOL left = [cell hasPrefix:@":"], right = [cell hasSuffix:@":"];
        [result addObject:[NSNumber numberWithInt:right ? (left ? NSCenterTextAlignment : NSRightTextAlignment)
                                                        : NSLeftTextAlignment]];
    }
    return result;
}
BOOL LELooksLikeMarkdown(NSString *text) {
    NSRange sample = NSMakeRange(0, MIN([text length], 8192));
    if ([text hasPrefix:@"#!"]) return NO;
    if ([pattern(@"(?m)^#{1,6}[ \\t]+\\S|^`{3}[^\\n]*\\n[\\s\\S]*?^`{3}") firstMatchInString:text options:0 range:sample] ||
        [separator() firstMatchInString:text options:0 range:sample]) return YES;
    NSUInteger lists = [pattern(@"(?m)^[ \\t]*(?:[-+*]|[0-9]+\\.)[ \\t]+\\S") numberOfMatchesInString:text options:0 range:sample];
    if (lists >= 2) return YES;
    return [pattern(@"\\*\\*[^*\\n]+\\*\\*|\\[[^\\]\\n]+\\]\\(https?://[^)\\n]+\\)") firstMatchInString:text options:0 range:sample] != nil;
}

@implementation LEMarkdown
- (void)dealloc {
    [source release];
    [output release];
    [spans release];
    [checkboxes release];
    free(offsets);
    free(cellEnds);
    [super dealloc];
}
- (NSAttributedString *)display { return output; }
- (NSArray *)checkboxes { return checkboxes; }
- (NSUInteger)indexAt:(NSUInteger)position {
    NSUInteger lo = 0, hi = [output length];
    while (lo < hi) {
        NSUInteger mid = (lo + hi) / 2;
        if (offsets[mid] < position) lo = mid + 1;
        else hi = mid;
    }
    return lo;
}
- (NSRange)displayRange:(NSRange)range {
    NSUInteger start = [self indexAt:range.location];
    return NSMakeRange(start, [self indexAt:NSMaxRange(range)] - start);
}
- (NSRange)sourceRange:(NSRange)range {
    if (range.location > [output length] || range.length > [output length] - range.location) return NSMakeRange(NSNotFound, 0);
    NSUInteger start = offsets[range.location];
    // A caret at a cell's right edge belongs before the padding and pipe.
    if (!range.length && cellEnds && cellEnds[range.location]) start = cellEnds[range.location]-1;
    return NSMakeRange(start, range.length ? offsets[NSMaxRange(range)-1] + 1 - start : 0);
}
// Deleting the last letter of a link or emphasis also removes its delimiters.
// Replacing just its label preserves them. A selection crossing a delimiter
// includes the other delimiter when the whole label is covered.
- (NSRange)editRange:(NSRange)range replacement:(NSString **)value {
    BOOL deleting = ![*value length];
    NSRange edit = [self sourceRange:range];
    if (!edit.length) return edit;
    for (NSArray *pair in spans) {
        NSRange body = [[pair objectAtIndex:0] rangeValue];
        if (body.location > NSMaxRange(edit)) break;
        if (edit.location <= body.location && NSMaxRange(edit) >= NSMaxRange(body) &&
            (deleting || [pair count] > 2 || !NSEqualRanges(edit, body)))
            edit = NSUnionRange(edit, [[pair objectAtIndex:1] rangeValue]);
        else if (NSIntersectionRange(edit, body).length) {
            // If only part of the styled run survives on either side, keep
            // its closing or opening syntax with the surviving fragment.
            NSRange full = [[pair objectAtIndex:1] rangeValue];
            if (edit.location < body.location && NSMaxRange(edit) < NSMaxRange(body) &&
                NSMaxRange(full) > NSMaxRange(body)) {
                NSRange prefix = NSMakeRange(full.location, body.location-full.location);
                *value = [*value stringByAppendingString:[source substringWithRange:prefix]];
            } else if (edit.location > body.location && NSMaxRange(edit) > NSMaxRange(body)) {
                NSRange suffix = NSMakeRange(NSMaxRange(body), NSMaxRange(full)-NSMaxRange(body));
                *value = [[source substringWithRange:suffix] stringByAppendingString:*value];
            }
        }
    }
    return edit;
}
- (void)append:(NSRange)r substitute:(NSString *)replacement attributes:(NSDictionary *)attrs {
    if (!r.length) return;
    NSUInteger first = [output length];
    for (NSUInteger i = 0; i < r.length; i++) offsets[first+i] = r.location+i;
    NSString *s = replacement ?: [source substringWithRange:r];
    [output appendAttributedString:[[[NSAttributedString alloc] initWithString:s attributes:attrs] autorelease]];
}
// "[ ]" or "[x]" followed by a space or the end of its item or cell becomes one
// character. Deleting that character also removes the syntax from start on.
- (BOOL)checkboxAt:(NSUInteger)p before:(NSUInteger)stop from:(NSUInteger)start attributes:(NSDictionary *)attrs {
    if (p + 3 > stop || [source characterAtIndex:p] != '[' || [source characterAtIndex:p+2] != ']') return NO;
    unichar mark = [source characterAtIndex:p+1], after = p + 3 < stop ? [source characterAtIndex:p+3] : ' ';
    if ((mark != ' ' && mark != 'x' && mark != 'X') || (after != ' ' && after != '\t')) return NO;
    LECheckbox *box = [[LECheckbox new] autorelease];
    box->on = mark != ' ';
    box->palette = palette;
    NSMutableDictionary *style = [NSMutableDictionary dictionaryWithDictionary:attrs];
    [style setObject:box forKey:LECheckboxAttribute];
    NSValue *full = [NSValue valueWithRange:NSMakeRange(start, p+3-start)];
    [spans addObject:[NSArray arrayWithObjects:[NSValue valueWithRange:NSMakeRange(p, 1)], full, box, nil]];
    [checkboxes addObject:[NSValue valueWithRange:NSMakeRange(p, 3)]];
    [self append:NSMakeRange(p, 1) substitute:box->on ? @"☑" : @"☐" attributes:style];
    return YES;
}
- (void)inlineText:(NSRange)r attributes:(NSDictionary *)attrs {
    NSUInteger pos = r.location;
    for (NSTextCheckingResult *match in [inlineSyntax() matchesInString:source options:0 range:r]) {
        NSRange full = [match range];
        [self append:NSMakeRange(pos, full.location-pos) substitute:nil attributes:attrs];
        NSUInteger kind = 1;
        while ([match rangeAtIndex:kind].location == NSNotFound) kind++;
        NSRange body = [match rangeAtIndex:kind];
        NSMutableDictionary *style = [NSMutableDictionary dictionaryWithDictionary:attrs];
        NSFont *font = [attrs objectForKey:NSFontAttributeName];
        if (kind == 2) {
            [style setObject:LMCodeFont([font pointSize] * .94, NO) forKey:NSFontAttributeName];
            [style setObject:LMRawColor(palette.accentSoft) forKey:NSBackgroundColorAttributeName];
        } else if (kind == 3) {
            [style setObject:LMRawColor(palette.accentText) forKey:NSForegroundColorAttributeName];
            [style setObject:[NSNumber numberWithInt:NSUnderlineStyleSingle] forKey:NSUnderlineStyleAttributeName];
        } else if (kind >= 4) {
            NSFont *face = LMFont([font pointSize], YES);
            if (kind == 4 || kind >= 7)
                face = LMItalicFont([font pointSize], kind == 4);
            [style setObject:face ?: font forKey:NSFontAttributeName];
        }
        [spans addObject:[NSArray arrayWithObjects:[NSValue valueWithRange:body], [NSValue valueWithRange:full], nil]];
        [self append:body substitute:nil attributes:style];
        pos = NSMaxRange(full);
    }
    [self append:NSMakeRange(pos, NSMaxRange(r)-pos) substitute:nil attributes:attrs];
}
- (void)tableRow:(NSRange)r attributes:(NSDictionary *)attrs {
    if (!cellEnds) cellEnds = calloc([source length]+1, sizeof *cellEnds);
    NSUInteger start = r.location, end = NSMaxRange(r);
    if ([source characterAtIndex:start] == '|') start++;
    if ([source characterAtIndex:end-1] == '|' && end > start) end--;
    for (NSUInteger i = start; i <= end; i++) {
        if (i < end && ([source characterAtIndex:i] != '|' || (i && [source characterAtIndex:i-1] == '\\'))) continue;
        if (i > start && [source characterAtIndex:start] == ' ') start++;
        NSUInteger stop = i;
        if (stop > start && [source characterAtIndex:stop-1] == ' ') stop--;
        NSUInteger text = start;
        while (text < stop && [source characterAtIndex:text] == ' ') text++;
        [self append:NSMakeRange(start, text-start) substitute:nil attributes:attrs];
        if ([self checkboxAt:text before:stop from:text attributes:attrs]) text += 3;
        [self inlineText:NSMakeRange(text, stop-text) attributes:attrs];
        cellEnds[[output length]] = stop + 1;
        if (i < end) [self append:NSMakeRange(i, 1) substitute:@"\t" attributes:attrs];
        start = i+1;
    }
}
- (id)initWithPage:(NSString *)page zoom:(NSInteger)zoom palette:(LMPalette)colors {
    if (!(self = [super init])) return nil;
    source = [page copy];
    output = [NSMutableAttributedString new];
    spans = [NSMutableArray new];
    checkboxes = [NSMutableArray new];
    offsets = calloc([page length]+1, sizeof *offsets);
    palette = colors;
    CGFloat size = 16. * zoom / 100.;
    NSRegularExpression *prefix = pattern(@"^([ \\t]*)(#{1,6}|[-+*]|[0-9]+\\.)[ \\t]+");
    BOOL fenced = NO;
    LETable *table = nil;
    NSUInteger pos = 0;
    NSArray *lines = [page componentsSeparatedByString:@"\n"];
    for (NSUInteger i = 0; i < [lines count]; i++) {
        NSString *line = [lines objectAtIndex:i];
        NSUInteger len = [line length], end = pos + len;
        NSRange body = NSMakeRange(pos, len);
        BOOL fence = [line hasPrefix:@"```"];
        BOOL code = fenced || fence;
        if (fence) fenced = !fenced;
        BOOL row = !code && [line rangeOfString:@"|"].location != NSNotFound;
        if (table && row && [separator() firstMatchInString:line options:0 range:NSMakeRange(0,len)]) {
            pos = end + 1;
            continue;
        }
        NSString *next = i+1 < [lines count] ? [lines objectAtIndex:i+1] : @"";
        BOOL header = row && [separator() firstMatchInString:next options:0 range:NSMakeRange(0,[next length])];
        if (!row) table = nil;
        else if (header) {
            table = [[LETable new] autorelease];
            table->alignments = [alignments(next) retain];
            table->border = palette.border;
            table->headerFill = palette.headerBg;
            table->padX = round(size*.625);
            table->padY = round(size*.375);
        }
        NSTextCheckingResult *m = code || table ? nil : [prefix firstMatchInString:line options:0 range:NSMakeRange(0,len)];
        NSString *marker = m ? [line substringWithRange:[m rangeAtIndex:2]] : nil;
        NSUInteger level = [marker hasPrefix:@"#"] ? [marker length] : 0;
        CGFloat pt = level ? size * (level == 1 ? 1.8 : level == 2 ? 1.45 : 1.18) : size;
        NSFont *font = code ? LMCodeFont(size*.92, NO) : LMFont(pt, level || header);
        NSMutableParagraphStyle *para = [[[NSParagraphStyle defaultParagraphStyle] mutableCopy] autorelease];
        [para setLineSpacing:size*.22];
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:font, NSFontAttributeName,
            LMRawColor(palette.ink), NSForegroundColorAttributeName,
            para, NSParagraphStyleAttributeName, table, LETableAttribute, nil];
        if (level && [m range].length < len) {
            NSUInteger skip = [m range].length;
            body = NSMakeRange(pos+skip, len-skip);
            [spans addObject:[NSArray arrayWithObjects:[NSValue valueWithRange:body],
                [NSValue valueWithRange:NSMakeRange(pos,len)], nil]];
        } else if (!level && marker) {
            // A checkbox takes the place of a bullet and follows a number.
            BOOL bulleted = [marker length] == 1;
            NSUInteger bullet = pos + [m rangeAtIndex:2].location, item = pos + [m range].length;
            NSUInteger lead = bulleted ? bullet : item;
            [self append:NSMakeRange(pos,lead-pos) substitute:nil attributes:attrs];
            if ([self checkboxAt:item before:end from:lead attributes:attrs]) lead = item+3;
            else if (bulleted) [self append:NSMakeRange(lead++,1) substitute:@"•" attributes:attrs];
            body = NSMakeRange(lead,end-lead);
        }
        if (code) [self append:body substitute:nil attributes:attrs];
        else if (table) [self tableRow:body attributes:attrs];
        else [self inlineText:body attributes:attrs];
        if (end < [page length]) [self append:NSMakeRange(end,1) substitute:nil attributes:attrs];
        pos = end+1;
    }
    offsets[[output length]] = [source length];
    return self;
}
@end
