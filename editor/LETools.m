// SPDX-License-Identifier: GPL-2.0-or-later
#import "LETools.h"
#import "LumenKit.h"

NSArray *LELineCommands(void)
{
    return [NSArray arrayWithObjects:@"Duplicate Lines", @"Move Lines Up", @"Move Lines Down",
            @"Delete Lines", @"Sort Lines", @"Trim Trailing Whitespace", nil];
}

NSArray *LEMarkdownCommands(void)
{
    return [NSArray arrayWithObjects:@"Heading", @"Bold", @"Italic", @"Bulleted List",
            @"Numbered List", @"Nested List", @"Link", @"Table", nil];
}

static NSUInteger start(NSString *s, NSUInteger p)
{
    while (p && [s characterAtIndex:p - 1] != '\n') --p;
    return p;
}

static NSUInteger end(NSString *s, NSUInteger p)
{
    NSUInteger n = [s length];
    while (p < n && [s characterAtIndex:p] != '\n') ++p;
    return p;
}

static NSString *slice(NSString *s, NSUInteger a, NSUInteger b)
{
    return [s substringWithRange:NSMakeRange(a, b - a)];
}

NSString *LETransform(NSString *s, NSRange *range, NSString *cmd)
{
    if ([cmd isEqual:@"Bold"] || [cmd isEqual:@"Italic"]) {
        NSString *mark = [cmd isEqual:@"Bold"] ? @"**" : @"*";
        NSString *body = range->length ? [s substringWithRange:*range] : cmd;
        NSUInteger width = [mark length];
        NSUInteger stars = 0;
        while (stars < 3 && stars < range->location && NSMaxRange(*range)+stars < [s length] &&
               [s characterAtIndex:range->location-stars-1] == '*' &&
               [s characterAtIndex:NSMaxRange(*range)+stars] == '*') stars++;
        if (range->length && (stars & width)) {
            *range = NSMakeRange(range->location-width, range->length+2*width);
            return body;
        }
        return [NSString stringWithFormat:@"%@%@%@", mark, body, mark];
    }

    // A selection ending at the next line's start excludes that line.
    NSUInteger a = start(s, range->location);
    NSUInteger b = end(s, NSMaxRange(*range) - (range->length ? 1 : 0));
    NSString *body = slice(s, a, b);
    *range = NSMakeRange(a, b - a);
    if ([cmd isEqual:@"Duplicate Lines"]) return [NSString stringWithFormat:@"%@\n%@", body, body];
    if ([cmd isEqual:@"Delete Lines"]) {
        if (b < [s length]) ++range->length;
        else if (a) *range = NSMakeRange(a - 1, b - a + 1);
        return @"";
    }
    if ([cmd isEqual:@"Move Lines Up"]) {
        if (!a) return nil;
        NSUInteger prev = start(s, a - 1);
        *range = NSMakeRange(prev, b - prev);
        return [NSString stringWithFormat:@"%@\n%@", body, slice(s, prev, a - 1)];
    }
    if ([cmd isEqual:@"Move Lines Down"]) {
        if (b == [s length]) return nil;
        NSUInteger next = end(s, b + 1);
        *range = NSMakeRange(a, next - a);
        return [NSString stringWithFormat:@"%@\n%@", slice(s, b + 1, next), body];
    }
    NSArray *lines = [body componentsSeparatedByString:@"\n"];
    if ([cmd isEqual:@"Sort Lines"]) {
        return [[lines sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)] componentsJoinedByString:@"\n"];
    }
    BOOL table = [cmd isEqual:@"Table"];
    NSMutableString *out = [NSMutableString string];
    if (table) [out appendString:@"| Item | Value |\n| --- | --- |\n"];
    NSUInteger i = 0;
    for (NSString *line in lines) {
        if (i++) [out appendString:@"\n"];
        if ([cmd isEqual:@"Trim Trailing Whitespace"]) {
            NSUInteger p = [line length];
            while (p && [[NSCharacterSet whitespaceCharacterSet] characterIsMember:[line characterAtIndex:p - 1]]) --p;
            [out appendString:[line substringToIndex:p]];
        } else if ([cmd isEqual:@"Heading"]) {
            NSUInteger level = 0;
            while (level < [line length] && [line characterAtIndex:level] == '#') level++;
            if (level && level <= 6 && [line length] > level && [line characterAtIndex:level] == ' ')
                [out appendString:[line substringFromIndex:level+1]];
            else [out appendFormat:@"# %@", line];
        } else if ([cmd isEqual:@"Bulleted List"]) [out appendFormat:@"- %@", line];
        else if ([cmd isEqual:@"Nested List"]) [out appendFormat:@"    - %@", line];
        else if ([cmd isEqual:@"Numbered List"]) [out appendFormat:@"%lu. %@", (unsigned long)i, line];
        else if (table) [out appendFormat:@"| %@ |   |", [line stringByReplacingOccurrencesOfString:@"|" withString:@"\\|"]];
        else return nil;
    }
    return out;
}

typedef struct {
    NSString *name;
    NSString *extensions;
    NSString *keywords;
} Language;

static const Language languages[] = {
    { @"Plain Text", @"txt text log" },
    { @"Objective-C", @"m mm", @"id|self|super|YES|NO|nil|BOOL|instancetype|nonatomic|strong|weak|copy|retain|assign|readonly|readwrite" },
    { @"C", @"c h", @"" },
    { @"C++", @"cc cpp cxx hxx hpp hh", @"class|namespace|public|protected|private|template|typename|new|delete|operator|this|virtual|using|override|constexpr|noexcept|auto|try|catch|throw|nullptr|std" },
    { @"Rust", @"rs", @"as|async|await|break|const|continue|crate|dyn|else|enum|extern|fn|for|if|impl|in|let|loop|match|mod|move|mut|pub|ref|return|self|Self|static|struct|super|trait|type|unsafe|use|where|while|Some|None|Ok|Err" },
    { @"Python", @"py pyw pyi", @"and|as|assert|async|await|break|class|continue|def|del|elif|else|except|False|finally|for|from|global|if|import|in|is|lambda|None|nonlocal|not|or|pass|raise|return|True|try|while|with|yield|match|case|self" },
    { @"Shell", @"sh bash zsh ksh fish", @"if|then|elif|else|fi|for|in|while|until|do|done|case|esac|function|export|source|echo|printf|read|return|exit|set|local|unset|shift|test" },
    { @"JSON", @"json jsonl geojson" },
    { @"YAML", @"yaml yml" },
    { @"TOML", @"toml ini" },
    { @"Markdown", @"md markdown mdown mkd" },
    { @"XML", @"xml xhtml svg plist xsl" },
    { @"HTML", @"html htm" }
};

NSArray *LELanguages(void)
{
    NSMutableArray *names = [NSMutableArray array];
    for (NSUInteger i = 0; i < sizeof languages / sizeof *languages; ++i) [names addObject:languages[i].name];
    return names;
}

enum { TitleLength = 40, TitleScan = 4096 };

static NSString *Swap(NSString *s, NSString *pattern, NSString *value)
{
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:NULL];
    return [re stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, [s length]) withTemplate:value];
}

// The first line with a letter or number, without list or heading markers.
// Only the start of the document is read because tabs redraw on every edit.
static NSString *ScratchText(NSString *text, BOOL *cut)
{
    *cut = NO;
    NSUInteger scan = MIN([text length], TitleScan);
    // Regular expressions reject text ending in half a surrogate pair.
    if (scan && ([text characterAtIndex:scan - 1] & 0xfc00) == 0xd800) scan--;
    NSString *head = [text substringToIndex:scan];
    for (NSString *line in [head componentsSeparatedByString:@"\n"]) {
        // Drop the BOM and bidirectional controls, which could disguise a name.
        line = Swap(line, @"[\\uFEFF\\u200E\\u200F\\u202A-\\u202E\\u2066-\\u2069]+", @"");
        line = Swap(line, @"[\\s\\p{Cc}\\p{Z}]+", @" ");
        line = Swap(line, @"^(?: |#{1,6} |> ?|[-*+] (?:\\[[ xX]\\] )?|\\d{1,3}[.)] )+", @"");
        line = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        // A bare marker such as "4." is a list item still being typed.
        if ([line rangeOfCharacterFromSet:[NSCharacterSet alphanumericCharacterSet]].location == NSNotFound ||
            ![Swap(line, @"^\\d{1,3}[.)]$", @"") length])
            continue;
        if ([line length] <= TitleLength) return line;
        *cut = YES;
        NSUInteger end = [line rangeOfComposedCharacterSequenceAtIndex:TitleLength].location;
        if (end && (([line characterAtIndex:end] & 0xfc00) == 0xdc00)) end--;
        NSRange space = [line rangeOfString:@" " options:NSBackwardsSearch range:NSMakeRange(0, end + 1)];
        if (space.location != NSNotFound && space.location >= TitleLength / 2) end = space.location;
        return [line substringToIndex:end ?: TitleLength];
    }
    return nil;
}

NSString *LEScratchTitle(NSString *text)
{
    BOOL cut;
    NSString *title = ScratchText(text, &cut);
    return !title ? @"Untitled" : cut ? [title stringByAppendingString:@"…"] : title;
}

NSString *LEScratchFilename(NSString *text, NSString *language)
{
    BOOL cut;
    NSString *ext = [language isEqual:@"Markdown"] ? @"md" : @"txt";
    // Linux forbids only "/". The rest fail on Windows and many USB drives.
    NSString *name = Swap(ScratchText(text, &cut) ?: @"", @"[/\\\\:*?\"<>|]+", @"-");
    name = [name stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" .-"]];
    if (![name length]) name = @"Untitled";
    if ([[[name pathExtension] lowercaseString] isEqual:ext]) return name;
    return [name stringByAppendingFormat:@".%@", ext];
}

NSString *LEDetect(NSString *path, NSString *text)
{
    NSString *ext = [[path pathExtension] lowercaseString];
    if ([ext length]) {
        for (NSUInteger i = 0; i < sizeof languages / sizeof *languages; ++i) {
            if ([[languages[i].extensions componentsSeparatedByString:@" "] containsObject:ext]) return languages[i].name;
        }
    }
    if ([text hasPrefix:@"#!"]) {
        NSString *prefix = [text substringToIndex:MIN([text length], 256)];
        NSString *line = [[prefix componentsSeparatedByString:@"\n"] objectAtIndex:0];
        if ([line rangeOfString:@"python"].location != NSNotFound) return @"Python";
        if ([line rangeOfString:@"sh"].location != NSNotFound) return @"Shell";
    }
    return @"Plain Text";
}

// One capture per color, in order of precedence. A single pass keeps tokens
// inside comments and strings from receiving independent colors.
static NSString *syntaxPattern(NSString *language)
{
    if ([language isEqual:@"Markdown"]) {
        return @"(?m)(^#{1,6}[ \\t].*$|\\*\\*.+?\\*\\*|\\*[^*\\n]+\\*)"
                "|(`[^`\\n]*`|^\\s*(?:[-*+]|\\d+\\.)[ \\t])"
                "|(<!--.*?-->)|(\\[[^\\]\\n]+\\]\\([^)\\n]+\\)|\\|)";
    }
    if ([language isEqual:@"XML"] || [language isEqual:@"HTML"]) {
        return @"(</?[\\w:-]+|/?>)|(\"[^\"]*\"|'[^']*')|(<!--(?s:.*?)-->)|([\\w:-]+(?=\\s*=)|&[\\w#]+;)";
    }
    BOOL c = [language isEqual:@"C"] || [language isEqual:@"C++"] || [language isEqual:@"Objective-C"];
    NSString *keywords = @"true|false|null";
    if (c) keywords = [keywords stringByAppendingString:
        @"|auto|bool|break|case|char|const|continue|default|do|double|else|enum|extern|float|for|goto|if|int|long|register|restrict|return|short|signed|sizeof|static|struct|switch|typedef|union|unsigned|void|volatile|while|NULL"];
    for (NSUInteger i = 0; i < sizeof languages / sizeof *languages; ++i) {
        if ([language isEqual:languages[i].name] && [languages[i].keywords length])
            keywords = [keywords stringByAppendingFormat:@"|%@", languages[i].keywords];
    }
    NSString *comments = (c || [language isEqual:@"Rust"]) ? @"//[^\\n]*|/\\*(?s:.*?)(?:\\*/|\\z)" : @"#[^\\n]*";
    NSString *special = @"\\b(?:0x[\\da-fA-F]+|\\d+(?:\\.\\d+)?)\\b";
    if (c) special = [special stringByAppendingString:@"|#\\s*\\w+|@\\w+"];
    if ([language isEqual:@"Shell"]) special = [special stringByAppendingString:@"|\\$[\\w{}]+"];
    if ([language isEqual:@"JSON"]) comments = @"(?!)";
    if ([language isEqual:@"TOML"] || [language isEqual:@"YAML"])
        special = [special stringByAppendingString:@"|[\\w.-]+(?=[ \\t]*[:=])|\\[[^\\]\\n]+\\]"];
    return [NSString stringWithFormat:@"(\\b(?:%@)\\b)|(@?\"(?:\\\\.|[^\"\\\\\\n])*\"|'(?:\\\\.|[^'\\\\\\n])*')|(%@)|(%@)",
            keywords, comments, special];
}

// GNUstep stores temporary foreground colors but does not draw them. Apply
// foreground attributes to the viewport's text storage, leaving the backing
// LEBuffer and its undo history untouched. Skip unchanged runs on scroll.
static void paint(NSTextStorage *storage, NSRange range, NSColor *color)
{
    if (!range.length) return;
    NSRange run;
    NSColor *old = [storage attribute:NSForegroundColorAttributeName atIndex:range.location effectiveRange:&run];
    if (NSMaxRange(run) >= NSMaxRange(range) && [old isEqual:color]) return;
    [storage addAttribute:NSForegroundColorAttributeName value:color range:range];
}

void LEHighlight(NSLayoutManager *layout, NSRange visible, NSString *language, BOOL dark)
{
    NSString *s = [[layout textStorage] string];
    visible = NSIntersectionRange(visible, NSMakeRange(0, [s length]));
    if (!visible.length) return;
    NSTextStorage *storage = [layout textStorage];
    LMAppearance appearance = LMAppearanceCurrent();
    appearance.dark = dark;
    NSColor *ink = LMRawColor(LMPaletteForAppearance(appearance).ink);
    if (!language || [language isEqual:@"Plain Text"]) {
        paint(storage, visible, ink);
        return;
    }

    // Keep both the regex engine and layout manager bounded to a small window.
    // Include some preceding context for clipped comments and string literals.
    NSUInteger first = visible.location - MIN(visible.location, 2048);
    NSUInteger last = MIN([s length], NSMaxRange(visible) + 256);
    NSString *window = slice(s, first, last);
    static NSString *mode;
    static NSRegularExpression *regex;
    if (![mode isEqual:language]) {
        [mode release];
        mode = [language copy];
        [regex release];
        regex = [[NSRegularExpression alloc] initWithPattern:syntaxPattern(mode) options:0 error:NULL];
    }
    NSColor *colors[] = {
        LMRawColor(dark ? 0xc9a6ff : 0x743abb),
        LMRawColor(dark ? 0x91dbb9 : 0x077150),
        LMRawColor(dark ? 0x9baac1 : 0x677387),
        LMRawColor(dark ? 0xffbd90 : 0xad4819)
    };
    NSUInteger cursor = visible.location;
    [storage beginEditing];
    for (NSTextCheckingResult *hit in [regex matchesInString:window options:0 range:NSMakeRange(0, [window length])]) {
        NSRange span = [hit range];
        span.location += first;
        span = NSIntersectionRange(span, visible);
        if (!span.length) continue;
        for (NSUInteger i = 0; i < 4; ++i) {
            if ([hit rangeAtIndex:i + 1].length) {
                paint(storage, NSMakeRange(cursor, span.location - cursor), ink);
                paint(storage, span, colors[i]);
                cursor = NSMaxRange(span);
                break;
            }
        }
    }
    paint(storage, NSMakeRange(cursor, NSMaxRange(visible) - cursor), ink);
    [storage endEditing];
}

static NSRegularExpression *expression(NSString *query, NSUInteger flags, NSString **error)
{
    if (error) *error = nil;
    if (![query length]) return nil;
    if (!(flags & LERegex)) {
        query = [NSString stringWithFormat:@"\\Q%@\\E",
            [query stringByReplacingOccurrencesOfString:@"\\E" withString:@"\\E\\\\E\\Q"]];
    }
    if (flags & LEWord) query = [NSString stringWithFormat:@"(?<!\\w)(?:%@)(?!\\w)", query];
    NSError *problem = nil;
    NSUInteger options = NSRegularExpressionAnchorsMatchLines;
    if (!(flags & LECase)) options |= NSRegularExpressionCaseInsensitive;
    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:query options:options error:&problem];
    if (!regex && error) *error = [problem localizedDescription] ?: @"Invalid expression";
    return regex;
}

typedef struct {
    NSRange selection, found, wrap;
    BOOL previous, advance, failed;
} Search;

static void search(void *ctx, NSTextCheckingResult *hit, NSMatchingFlags flags, BOOL *stop)
{
    Search *state = ctx;
    if (flags & NSMatchingInternalError) state->failed = YES;
    if (!hit) return;
    NSRange r = [hit range];
    BOOL skip = state->advance && !r.length && NSEqualRanges(r, state->selection);
    if (state->previous) {
        if (!skip && NSMaxRange(r) <= state->selection.location) state->found = r;
        else if (state->found.location != NSNotFound) *stop = YES;
        state->wrap = r;
    } else {
        if (state->wrap.location == NSNotFound) state->wrap = r;
        if (!skip && r.location >= NSMaxRange(state->selection)) {
            state->found = r;
            *stop = YES;
        }
    }
}

// Avoid dispatching characterAtIndex: and locating a piece for every code
// unit. Search overlapping contiguous windows, keeping memory bounded even
// when a huge document contains no match. Regexes with lookaround or arbitrary
// match length need the complete subject and take the separate path below.
static NSRange literalSearch(NSRegularExpression *regex, NSUInteger length, NSString *text,
                             NSUInteger a, NSUInteger b, BOOL previous)
{
    NSRange miss = NSMakeRange(NSNotFound, 0);
    NSUInteger overlap = length * 3 + 2; // ICU case folding can expand a character.
    NSUInteger step = MAX(65536, overlap);
    while (a < b) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        NSUInteger lo = previous ? b - MIN(b - a, step + overlap) : a;
        NSUInteger hi = previous ? b : MIN(b, a + step + overlap);
        if (lo > a && ([text characterAtIndex:lo] & 0xfc00) == 0xdc00) --lo;
        if (hi < b && ([text characterAtIndex:hi] & 0xfc00) == 0xdc00) ++hi;
        NSString *window = slice(text, lo, hi);
        Search state = { NSMakeRange(previous ? hi - lo : 0, 0), miss, miss, previous };
        [regex enumerateMatchesInString:window options:0 range:NSMakeRange(0, hi - lo) callback:search context:&state];
        [pool drain];
        if (state.found.location != NSNotFound) {
            state.found.location += lo;
            return state.found;
        }
        if (lo == a && hi == b) break;
        if (previous) {
            b -= step;
            if (([text characterAtIndex:b] & 0xfc00) == 0xdc00) ++b;
        } else {
            a += step;
            if (([text characterAtIndex:a] & 0xfc00) == 0xdc00) --a;
        }
    }
    return miss;
}

typedef struct {
    NSRange selection, page, first;
    NSRange *initial;
    NSMutableData *ranges;
    NSUInteger index, count;
    BOOL failed;
} MatchCount;

static void countMatch(void *ctx, NSTextCheckingResult *hit, NSMatchingFlags flags, BOOL *stop)
{
    MatchCount *state = ctx;
    if (flags & NSMatchingInternalError) state->failed = YES;
    if (!hit) return;
    state->count++;
    NSRange r = [hit range];
    if (state->count == 1) state->first = r;
    if (state->initial) {
        if (!state->index && r.location >= state->selection.location) {
            *state->initial = r;
            state->index = state->count;
        }
    } else if (NSEqualRanges(r, state->selection)) state->index = state->count;
    if (NSIntersectionRange(r, state->page).length) [state->ranges appendBytes:&r length:sizeof r];
}

NSString *LEMatchLabel(NSString *text, NSRange selection, NSString *query, NSUInteger flags,
                       NSRange page, NSMutableData *ranges, NSRange *initial, NSString **error)
{
    NSRegularExpression *regex = expression(query, flags, error);
    if (!regex) return nil;
    MatchCount state = { .selection = selection, .page = page, .ranges = ranges, .initial = initial };
    if (initial) *initial = NSMakeRange(NSNotFound, 0);
    [regex enumerateMatchesInString:text options:NSMatchingReportCompletion
                            range:NSMakeRange(0, [text length]) callback:countMatch context:&state];
    if (state.failed) {
        if (error) *error = @"Could not complete search";
        return nil;
    }
    if (!state.count) return @"No results";
    if (initial && !state.index && (flags & LEWrap)) {
        *initial = state.first;
        state.index = 1;
    }
    if (!state.index) return [NSString stringWithFormat:@"%lu %@", (unsigned long)state.count,
                                 state.count == 1 ? @"match" : @"matches"];
    return [NSString stringWithFormat:@"%lu of %lu", (unsigned long)state.index, (unsigned long)state.count];
}

NSRange LEFind(NSString *text, NSRange selection, NSString *query, NSUInteger flags, NSString **error)
{
    NSRange miss = NSMakeRange(NSNotFound, 0);
    Search state = { selection, miss, miss, !!(flags & LEPrevious), !!(flags & LEAdvance) };
    NSRegularExpression *regex = expression(query, flags, error);
    if (!regex) return miss;
    if (!(flags & (LERegex | LEWord))) {
        NSUInteger limit = state.previous ? selection.location : [text length];
        NSUInteger offset = state.previous ? 0 : NSMaxRange(selection);
        NSRange r = literalSearch(regex, [query length], text, offset, limit, state.previous);
        if (r.location != NSNotFound || !(flags & LEWrap)) return r;
        return literalSearch(regex, [query length], text, 0, [text length], state.previous);
    }
    [regex enumerateMatchesInString:text options:NSMatchingReportCompletion
                            range:NSMakeRange(0, [text length]) callback:search context:&state];
    if (state.failed) {
        if (error) *error = @"Could not complete search";
        return miss;
    }
    return state.found.location == NSNotFound && (flags & LEWrap) ? state.wrap : state.found;
}

typedef struct {
    NSRegularExpression *regex;
    NSString *text, *replacement;
    NSMutableString *out;
    NSRange range;
    BOOL all, capture, matched, failed;
} Replace;

static void replace(void *ctx, NSTextCheckingResult *hit, NSMatchingFlags flags, BOOL *stop)
{
    Replace *state = ctx;
    if (flags & NSMatchingInternalError) state->failed = YES;
    if (!hit) return;
    NSRange r = [hit range];
    if (!state->all && !NSEqualRanges(state->range, r)) {
        if (r.location >= state->range.location) *stop = YES;
        return;
    }
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    if (!state->matched) state->range = r;
    else {
        [state->out appendString:slice(state->text, NSMaxRange(state->range), r.location)];
        state->range.length = NSMaxRange(r) - state->range.location;
    }
    state->matched = YES;
    NSString *value = state->replacement;
    if (state->capture && [value length]) value = [state->regex replacementStringForResult:hit inString:state->text offset:0 template:value];
    if (value) [state->out appendString:value];
    else state->failed = YES;
    *stop = !state->all || state->failed;
    [pool drain];
}

NSString *LEReplace(NSString *text, NSRange *range, NSString *query, NSString *replacement,
                    NSUInteger flags, BOOL all, NSString **error)
{
    NSRegularExpression *regex = expression(query, flags, error);
    if (!regex) return nil;
    if (!all && !(flags & (LERegex | LEWord))) {
        NSRange match = literalSearch(regex, [query length], text, range->location, NSMaxRange(*range), NO);
        return NSEqualRanges(match, *range) ? replacement : nil;
    }
    Replace state = { regex, text, replacement, [NSMutableString string], *range, all, !!(flags & LERegex) };
    [regex enumerateMatchesInString:text options:NSMatchingReportCompletion
                            range:NSMakeRange(0, [text length]) callback:replace context:&state];
    if (state.failed) {
        if (error) *error = @"Could not complete replacement";
        return nil;
    }
    if (!state.matched) return nil;
    *range = state.range;
    return state.out;
}

// Export the lightweight subset generated by the Format menu. Preserve the
// indentation and text of list items and separate table cells with tabs.
NSString *LEStripMarkdown(NSString *text)
{
    NSArray *patterns = [NSArray arrayWithObjects:
        @"\\[([^\\]\\n]+)\\]\\([^()\\n]+\\)",
        @"(?m)^([ \\t]*)(?:#{1,6}|[-*+]|\\d+\\.)[ \\t]+",
        @"\\*\\*([^*\\n]+)\\*\\*",
        @"(?<!\\w)\\*([^*\\n]+)\\*(?!\\w)",
        @"(?m)^\\|(?: *:?-{3,}:? *\\|)+ *(?:\\n|$)",
        nil];
    NSArray *templates = [NSArray arrayWithObjects:@"$1", @"$1", @"$1", @"$1", @"", nil];
    NSUInteger i = 0;
    for (NSString *pattern in patterns) {
        NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:NULL];
        text = [regex stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, [text length])
                                           withTemplate:[templates objectAtIndex:i++]];
    }
    if ([text rangeOfString:@"|"].location == NSNotFound) return text;
    NSMutableString *out = [NSMutableString string];
    BOOL first = YES;
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (!first) [out appendString:@"\n"];
        first = NO;
        if ([line length] < 2 || ![line hasPrefix:@"|"] || ![line hasSuffix:@"|"]) {
            [out appendString:line];
            continue;
        }
        NSUInteger a = 1;
        for (NSUInteger j = 1; j < [line length]; ++j) {
            if ([line characterAtIndex:j] != '|' || [line characterAtIndex:j-1] == '\\') continue;
            NSString *cell = [slice(line, a, j) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if (a > 1 && ([cell length] || j + 1 < [line length])) [out appendString:@"\t"];
            [out appendString:[cell stringByReplacingOccurrencesOfString:@"\\|" withString:@"|"]];
            a = j + 1;
        }
        if (a < [line length]) [out appendString:[line substringFromIndex:a]];
    }
    return out;
}
