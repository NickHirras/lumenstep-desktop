// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Safe non-executing HTML-to-NSAttributedString renderer
// Reuses upstream GNUstep Grr's HTML-Entities.plist entity table and evolves
// Grr's non-executing tolerant HTML parser into a hardened editorial renderer.
#import "LRHTMLRenderer.h"
#import "../kit/LumenKit.h"
#include <stdlib.h>

static inline BOOL lrSpace(unichar c) { return c == ' ' || (c >= 9 && c <= 13); }

static NSDictionary *gEntityMap = nil;
static NSString *gOverrideEntityPath = nil;

static NSDictionary *lrLoadEntityMap(void) {
    if (gEntityMap) return gEntityMap;
    NSMutableArray *candidates = [NSMutableArray array];
    if ([gOverrideEntityPath length]) [candidates addObject:gOverrideEntityPath];
    NSString *bundled = [[NSBundle mainBundle] pathForResource:@"HTML-Entities" ofType:@"plist"];
    if ([bundled length]) [candidates addObject:bundled];
    [candidates addObject:@"reader/Resources/HTML-Entities.plist"];
    [candidates addObject:@"/work/reader/Resources/HTML-Entities.plist"];

    for (NSString *path in candidates) {
        if ([[NSFileManager defaultManager] fileExistsAtPath:path]) {
            NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
            if ([d isKindOfClass:[NSDictionary class]] && [d count] > 0) {
                gEntityMap = [d retain];
                return gEntityMap;
            }
        }
    }
    // Minimal built-in fallback if plist is absent
    gEntityMap = [[NSDictionary dictionaryWithObjectsAndKeys:
        @"38", @"amp",
        @"60", @"lt",
        @"62", @"gt",
        @"34", @"quot",
        @"39", @"apos",
        @"160", @"nbsp",
        @"8211", @"ndash",
        @"8212", @"mdash",
        @"8216", @"lsquo",
        @"8217", @"rsquo",
        @"8220", @"ldquo",
        @"8221", @"rdquo",
        @"8230", @"hellip",
        nil] retain];
    return gEntityMap;
}

static BOOL lrIsSuppressedContainerTag(NSString *tag) {
    static NSSet *blocked = nil;
    if (!blocked) {
        blocked = [[NSSet alloc] initWithObjects:
            @"script", @"style", @"iframe", @"object", @"applet",
            @"svg", @"math", @"form", @"button", @"select",
            @"textarea", @"noscript", @"template", @"head", @"title",
            @"canvas", @"audio", @"video", nil];
    }
    return [blocked containsObject:tag];
}

static NSFont *lrReaderFont(CGFloat size, BOOL bold, BOOL italic, BOOL mono, BOOL useSerif) {
    if (mono) return LMCodeFont(size, bold);
    if (useSerif) {
        NSString *name = @"DejaVuSerif";
        if (bold && italic) name = @"DejaVuSerif-BoldItalic";
        else if (bold) name = @"DejaVuSerif-Bold";
        else if (italic) name = @"DejaVuSerif-Italic";
        NSFont *serif = [NSFont fontWithName:name size:size];
        // Ubuntu's core DejaVu package lacks the slanted faces.
        if (!serif && italic)
            serif = [NSFont fontWithName:bold ? @"LiberationSerif-BoldItalic" : @"LiberationSerif-Italic" size:size];
        if (serif) return serif;
    }
    return italic ? LMItalicFont(size, bold) : LMFont(size, bold);
}

static NSString *lrParseAttributeValue(NSString *attrText, NSString *targetName) {
    NSUInteger len = [attrText length];
    NSUInteger i = 0;
    NSString *lowerTarget = [targetName lowercaseString];

    while (i < len) {
        while (i < len && lrSpace([attrText characterAtIndex:i])) i++;
        if (i >= len) break;
        NSUInteger nameStart = i;
        while (i < len) {
            unichar c = [attrText characterAtIndex:i];
            if (lrSpace(c) || c == '=' || c == '/' || c == '>') break;
            i++;
        }
        if (i == nameStart) { i++; continue; }
        NSString *name = [[[attrText substringWithRange:NSMakeRange(nameStart, i - nameStart)] lowercaseString]
                          stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        while (i < len && lrSpace([attrText characterAtIndex:i])) i++;
        NSString *val = @"";
        if (i < len && [attrText characterAtIndex:i] == '=') {
            i++;
            while (i < len && lrSpace([attrText characterAtIndex:i])) i++;
            if (i < len) {
                unichar q = [attrText characterAtIndex:i];
                if (q == '"' || q == '\'') {
                    i++;
                    NSUInteger valStart = i;
                    while (i < len && [attrText characterAtIndex:i] != q) i++;
                    val = [attrText substringWithRange:NSMakeRange(valStart, i - valStart)];
                    if (i < len && [attrText characterAtIndex:i] == q) i++;
                } else {
                    NSUInteger valStart = i;
                    while (i < len && !lrSpace([attrText characterAtIndex:i]) && [attrText characterAtIndex:i] != '>') i++;
                    val = [attrText substringWithRange:NSMakeRange(valStart, i - valStart)];
                }
            }
        }
        if ([name isEqualToString:lowerTarget]) {
            return [LRHTMLRenderer decodeEntities:val];
        }
    }
    return nil;
}

// Walks the markup of an article. Feeds are written by people and by programs
// that make mistakes: a "<" may be a less-than sign, a quote or a comment may
// never end, and a hidden element may never close. None of them may take the
// rest of the article away.
typedef struct {
    NSString *html;      // unretained
    NSUInteger at, length;
    NSString *hidden;    // the element whose contents are left out, unretained
    int hiddenDepth;
    NSMutableSet *open;  // hidden elements that never close
    BOOL quotesFail, noTagEnd, noCommentEnd; // known for the rest, so nothing is searched twice
} LRMarkup;

typedef struct {
    NSString *name, *attributes;
    BOOL closing;
} LRTag;

static LRMarkup lrMarkup(NSString *html) {
    return (LRMarkup){ .html = html, .length = [html length], .open = [NSMutableSet set] };
}

static BOOL lrKnownTag(NSString *name) {
    static NSSet *known;
    if (!known) known = [[NSSet alloc] initWithArray:[@"a abbr article b blockquote br code dd div dl dt em embed figcaption "
        "figure font footer h1 h2 h3 h4 h5 h6 header hr i iframe img input kbd li object ol p picture pre s script section "
        "small source span strong style sub sup svg table tbody td th thead time tr u ul video" componentsSeparatedByString:@" "]];
    return [known containsObject:name];
}

// At a "<". YES with `tag` when one starts here and is to be looked at, and NO
// when `at` moved past something that is not shown. `text` is set when the
// character is only a less-than sign.
static BOOL lrNextTag(LRMarkup *m, LRTag *tag, BOOL *text) {
    NSString *html = m->html;
    NSUInteger len = m->length, i = m->at;
    *text = NO;
    unichar next = i + 1 < len ? [html characterAtIndex:i + 1] : 0;
    if (next == '!' || next == '?') {
        BOOL comment = i + 3 < len && [html characterAtIndex:i + 2] == '-' && [html characterAtIndex:i + 3] == '-';
        if (comment && !m->noCommentEnd) {
            NSRange end = [html rangeOfString:@"-->" options:NSLiteralSearch range:NSMakeRange(i + 2, len - i - 2)];
            if (end.location != NSNotFound) { m->at = NSMaxRange(end); return NO; }
            m->noCommentEnd = YES;
        }
        NSRange end = m->noTagEnd ? NSMakeRange(NSNotFound, 0)
            : [html rangeOfString:@">" options:NSLiteralSearch range:NSMakeRange(i, len - i)];
        if (end.location == NSNotFound) { m->noTagEnd = YES; m->at = MIN(len, i + (comment ? 4 : 2)); }
        else m->at = NSMaxRange(end);
        return NO;
    }
    tag->closing = next == '/';
    NSUInteger from = i + (tag->closing ? 2 : 1), stop = from;
    unichar first = from < len ? [html characterAtIndex:from] : 0;
    if (!((first >= 'a' && first <= 'z') || (first >= 'A' && first <= 'Z'))) { *text = YES; return NO; }
    while (stop < len) {
        unichar c = [html characterAtIndex:stop];
        if (lrSpace(c) || c == '>' || c == '/') break;
        stop++;
    }
    tag->name = [[html substringWithRange:NSMakeRange(from, stop - from)] lowercaseString];
    NSUInteger end = NSNotFound;
    if (!m->noTagEnd && !m->quotesFail) {
        unichar quote = 0;
        for (NSUInteger j = stop; j < len; j++) {
            unichar c = [html characterAtIndex:j];
            if (quote) { if (c == quote) quote = 0; }
            else if (c == '"' || c == '\'') quote = c;
            else if (c == '>') { end = j; break; }
        }
        if (end == NSNotFound) m->quotesFail = YES;
    }
    if (end == NSNotFound && !m->noTagEnd) {
        end = [html rangeOfString:@">" options:NSLiteralSearch range:NSMakeRange(stop, len - stop)].location;
        if (end == NSNotFound) m->noTagEnd = YES;
    }
    if (end == NSNotFound) {
        // Cut off in the middle of a tag, or "x <y" in a sentence.
        if (lrKnownTag(tag->name)) m->at = len;
        else *text = YES;
        return NO;
    }
    tag->attributes = [html substringWithRange:NSMakeRange(stop, end - stop)];
    BOOL selfClosing = end > i && [html characterAtIndex:end - 1] == '/';
    m->at = end + 1;
    if (m->hidden) {
        if ([tag->name isEqualToString:m->hidden]) {
            if (tag->closing) { if (!--m->hiddenDepth) m->hidden = nil; }
            else if (!selfClosing) m->hiddenDepth++;
        }
        return NO;
    }
    if (!tag->closing && lrIsSuppressedContainerTag(tag->name)) {
        if (selfClosing || [m->open containsObject:tag->name]) return NO;
        NSRange close = [html rangeOfString:[@"</" stringByAppendingString:tag->name]
            options:NSLiteralSearch | NSCaseInsensitiveSearch range:NSMakeRange(m->at, len - m->at)];
        BOOL code = [tag->name isEqualToString:@"script"] || [tag->name isEqualToString:@"style"];
        if (close.location == NSNotFound) {
            // Nothing after an unfinished script is meant to be read.
            if (code) m->at = len;
            else [m->open addObject:tag->name];
            return NO;
        }
        // Quotes and signs in a script are not markup.
        if (code) m->at = close.location;
        m->hidden = tag->name;
        m->hiddenDepth = 1;
        return NO;
    }
    return YES;
}

// The text up to the next "<", or nil when it is left out.
static NSString *lrNextText(LRMarkup *m, BOOL sign) {
    NSUInteger start = m->at, from = start + (sign ? 1 : 0);
    NSRange next = [m->html rangeOfString:@"<" options:NSLiteralSearch range:NSMakeRange(from, m->length - from)];
    m->at = next.location == NSNotFound ? m->length : next.location;
    return m->hidden ? nil : [LRHTMLRenderer decodeEntities:[m->html substringWithRange:NSMakeRange(start, m->at - start)]];
}

@implementation LRHTMLRenderer

+ (void)setEntityPlistPath:(NSString *)path {
    [gOverrideEntityPath release];
    gOverrideEntityPath = [path copy];
    [gEntityMap release];
    gEntityMap = nil;
}

+ (NSString *)attribute:(NSString *)name in:(NSString *)tag { return lrParseAttributeValue(tag, name); }

+ (BOOL)isSafeLinkURL:(NSString *)href {
    if (![href length] || [href length] > 2048) return NO;
    NSString *trimmed = [href stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    // Strip control characters before checking scheme to prevent "java\tscript:" tricks
    for (NSUInteger i = 0; i < [trimmed length]; i++) {
        unichar c = [trimmed characterAtIndex:i];
        if (c < 0x20 || c == 0x7f) return NO;
    }
    NSString *lower = [trimmed lowercaseString];
    if ([lower hasPrefix:@"http://"] || [lower hasPrefix:@"https://"]) {
        return [LRStore isSafeWebURL:trimmed];
    }
    if ([lower hasPrefix:@"mailto:"] && [trimmed length] > 8) {
        return [trimmed rangeOfString:@"@"].location != NSNotFound;
    }
    return NO;
}

+ (NSString *)decodeEntities:(NSString *)input {
    if (![input length]) return @"";
    if ([input rangeOfString:@"&"].location == NSNotFound) return input;

    NSDictionary *entities = lrLoadEntityMap();
    NSMutableString *out = [NSMutableString stringWithCapacity:[input length]];
    NSUInteger len = [input length];
    NSUInteger i = 0;

    while (i < len) {
        unichar c = [input characterAtIndex:i];
        if (c != '&') {
            NSRange next = [input rangeOfString:@"&" options:NSLiteralSearch range:NSMakeRange(i, len - i)];
            NSUInteger end = next.location == NSNotFound ? len : next.location;
            [out appendString:[input substringWithRange:NSMakeRange(i, end - i)]];
            i = end;
            continue;
        }
        NSUInteger semi = i + 1;
        while (semi < len && semi < i + 12) {
            unichar sc = [input characterAtIndex:semi];
            if (sc == ';') break;
            if (sc == '&' || sc == '<' || lrSpace(sc)) {
                semi = len;
                break;
            }
            semi++;
        }
        if (semi < len && [input characterAtIndex:semi] == ';') {
            NSString *token = [input substringWithRange:NSMakeRange(i + 1, semi - (i + 1))];
            BOOL decoded = NO;
            if ([token hasPrefix:@"#"]) {
                unsigned long cp = 0;
                if ([token length] > 2 && ([token characterAtIndex:1] == 'x' || [token characterAtIndex:1] == 'X')) {
                    const char *s = [[token substringFromIndex:2] UTF8String];
                    char *endp = NULL;
                    cp = strtoul(s, &endp, 16);
                    decoded = (endp && *endp == '\0');
                } else if ([token length] > 1) {
                    const char *s = [[token substringFromIndex:1] UTF8String];
                    char *endp = NULL;
                    cp = strtoul(s, &endp, 10);
                    decoded = (endp && *endp == '\0');
                }
                if (decoded && cp > 0 && cp <= 0x10FFFF && !(cp >= 0xD800 && cp <= 0xDFFF)) {
                    if (cp <= 0xFFFF) {
                        unichar u = (unichar)cp;
                        [out appendString:[NSString stringWithCharacters:&u length:1]];
                    } else {
                        unsigned long v = cp - 0x10000;
                        unichar pair[2];
                        pair[0] = (unichar)(0xD800 + (v >> 10));
                        pair[1] = (unichar)(0xDC00 + (v & 0x3FF));
                        [out appendString:[NSString stringWithCharacters:pair length:2]];
                    }
                    i = semi + 1;
                    continue;
                }
            } else if ([token isEqualToString:@"apos"]) {
                [out appendString:@"'"];
                i = semi + 1;
                continue;
            } else {
                id val = [entities objectForKey:token];
                if (val) {
                    int cp = [val intValue];
                    if (cp > 0 && cp <= 0xFFFF) {
                        unichar u = (unichar)cp;
                        [out appendString:[NSString stringWithCharacters:&u length:1]];
                        i = semi + 1;
                        continue;
                    }
                }
            }
        }
        [out appendString:@"&"];
        i++;
    }
    return out;
}

+ (LRReaderTheme)resolvedTheme:(LRReaderTheme)theme {
    if (theme != LRThemeAuto) return theme;
    return LMIsDark() ? LRThemeDark : LRThemeLight;
}

+ (LRReaderPalette)paletteForTheme:(LRReaderTheme)theme {
    if (theme == LRThemeAuto) {
        LMPalette p = LMPaletteCurrent();
        return (LRReaderPalette){p.canvas,p.windowBg,p.border,p.ink,p.mutedStrong,p.mutedStrong,p.accentText,p.surfaceAltBg};
    }
    if (theme == LRThemeSepia)
        return (LRReaderPalette){ 0xfbf6ea, 0xefe7d6, 0xe2d6be, 0x32281e, 0x6f5e4b, 0x5c4b3a, 0x9c4a1a, 0xede3d2 };

    LMPalette p = LMPaletteCurrent();
    if (theme == LRThemeDark) {
        LRReaderPalette dark = { 0x191f2c, 0x12161f, 0x283142, 0xe5ebf5, 0x9aa7be, 0xb9c5da, 0x7ab0ff, 0x2a3446 };
        if (p.dark) dark.link = LMAccentForSurfaceText(p.accent, dark.paper, YES);
        return dark;
    }
    LRReaderPalette light = { 0xffffff, 0xf6f8fc, 0xdfe5f0, 0x1e2636, 0x546075, 0x455269, 0x2266e3, 0xeef2f9 };
    if (!p.dark) {
        // Keep the user's accent and window tint when the desktop is light too.
        NSRect pane = NSMakeRect(0, 0, 100, 100);
        light.paper = LMMapFillHexForPalette(light.paper, pane, &p);
        light.outer = LMMapFillHexForPalette(light.outer, pane, &p);
        light.hair = LMMapLineHexForPalette(light.hair, &p);
        light.link = LMMapForegroundHexForPalette(light.link, &p);
        light.codeBg = LMMapFillHexForPalette(light.codeBg, pane, &p);
    }
    return light;
}

+ (NSAttributedString *)attributedStringFromHTML:(NSString *)html
                                        fontSize:(CGFloat)fontSize
                                        useSerif:(BOOL)useSerif
                                           theme:(LRReaderTheme)theme {
    if (![html length]) {
        return [[[NSAttributedString alloc] initWithString:@""] autorelease];
    }

    LRReaderPalette pal = [self paletteForTheme:theme];

    NSMutableAttributedString *result = [[[NSMutableAttributedString alloc] init] autorelease];
    int boldDepth = 0;
    int italicDepth = 0;
    int underlineDepth = 0;
    int strikeDepth = 0;
    int codeDepth = 0;
    int preDepth = 0;
    int quoteDepth = 0;
    int headingLevel = 0;
    NSString *activeLink = nil;
    NSMutableArray *listStack = [NSMutableArray array]; // strings: @"ul" or @"ol:N"
    BOOL atLineStart = YES;
    BOOL lastWasSpace = NO;

    LRMarkup markup = lrMarkup(html);
    while (markup.at < markup.length) {
        BOOL sign = NO;
        LRTag tag;
        if ([html characterAtIndex:markup.at] == '<') {
            if (!lrNextTag(&markup, &tag, &sign)) {
                if (!sign) continue;
            }
        } else tag.name = nil;
        if (!sign && tag.name) {
            NSString *tagName = tag.name, *attrsStr = tag.attributes;
            BOOL isClosing = tag.closing;

            // Helper to append paragraph separator cleanly
            #define APPEND_NL(doubleBreak) do { \
                if ([result length] > 0) { \
                    NSString *cur = [result string]; \
                    if (![cur hasSuffix:@"\n"]) { \
                        [result appendAttributedString:[[[NSAttributedString alloc] initWithString:@"\n"] autorelease]]; \
                    } \
                    if ((doubleBreak) && ![[result string] hasSuffix:@"\n\n"]) { \
                        [result appendAttributedString:[[[NSAttributedString alloc] initWithString:@"\n"] autorelease]]; \
                    } \
                } \
                atLineStart = YES; \
                lastWasSpace = NO; \
            } while (0)

            if ([tagName isEqualToString:@"br"]) {
                // Two of them make a paragraph.
                BOOL again = [[result string] hasSuffix:@"\n"];
                APPEND_NL(again);
            } else if ([tagName isEqualToString:@"tr"] || [tagName isEqualToString:@"dt"] ||
                       [tagName isEqualToString:@"dd"] || [tagName isEqualToString:@"figcaption"]) {
                APPEND_NL(NO);
            } else if ([tagName isEqualToString:@"table"] || [tagName isEqualToString:@"figure"] ||
                       [tagName isEqualToString:@"dl"]) {
                APPEND_NL(YES);
            } else if ([tagName isEqualToString:@"td"] || [tagName isEqualToString:@"th"]) {
                if (!isClosing && !atLineStart) {
                    [result appendAttributedString:[[[NSAttributedString alloc] initWithString:@"   "] autorelease]];
                    lastWasSpace = YES;
                }
            } else if ([tagName isEqualToString:@"hr"]) {
                APPEND_NL(YES);
                NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
                [ps setParagraphSpacing:10.0];
                NSDictionary *d = [NSDictionary dictionaryWithObjectsAndKeys:
                    lrReaderFont(fontSize - 2, NO, NO, NO, NO), NSFontAttributeName,
                    LMRawColor(pal.muted), NSForegroundColorAttributeName,
                    ps, NSParagraphStyleAttributeName, nil];
                [result appendAttributedString:[[[NSAttributedString alloc] initWithString:@"────────────────────────\n\n" attributes:d] autorelease]];
                atLineStart = YES;
                lastWasSpace = NO;
            } else if ([tagName isEqualToString:@"p"] || [tagName isEqualToString:@"div"] || [tagName isEqualToString:@"section"] || [tagName isEqualToString:@"article"]) {
                if (isClosing) {
                    APPEND_NL(YES);
                } else if (!atLineStart) {
                    APPEND_NL(YES);
                }
            } else if ([tagName isEqualToString:@"h1"] || [tagName isEqualToString:@"h2"] || [tagName isEqualToString:@"h3"] || [tagName isEqualToString:@"h4"] ||
                       [tagName isEqualToString:@"h5"] || [tagName isEqualToString:@"h6"]) {
                int lvl = [tagName characterAtIndex:1] - '0';
                if (!isClosing) {
                    APPEND_NL(YES);
                    headingLevel = lvl;
                } else {
                    headingLevel = 0;
                    APPEND_NL(YES);
                }
            } else if ([tagName isEqualToString:@"strong"] || [tagName isEqualToString:@"b"]) {
                if (!isClosing) boldDepth++;
                else if (boldDepth > 0) boldDepth--;
            } else if ([tagName isEqualToString:@"em"] || [tagName isEqualToString:@"i"]) {
                if (!isClosing) italicDepth++;
                else if (italicDepth > 0) italicDepth--;
            } else if ([tagName isEqualToString:@"u"]) {
                if (!isClosing) underlineDepth++;
                else if (underlineDepth > 0) underlineDepth--;
            } else if ([tagName isEqualToString:@"s"] || [tagName isEqualToString:@"del"]) {
                if (!isClosing) strikeDepth++;
                else if (strikeDepth > 0) strikeDepth--;
            } else if ([tagName isEqualToString:@"code"] || [tagName isEqualToString:@"tt"] || [tagName isEqualToString:@"kbd"]) {
                if (!isClosing) codeDepth++;
                else if (codeDepth > 0) codeDepth--;
            } else if ([tagName isEqualToString:@"pre"]) {
                if (!isClosing) {
                    APPEND_NL(YES);
                    preDepth++;
                } else {
                    if (preDepth > 0) preDepth--;
                    APPEND_NL(YES);
                }
            } else if ([tagName isEqualToString:@"blockquote"]) {
                if (!isClosing) {
                    APPEND_NL(YES);
                    quoteDepth++;
                } else {
                    if (quoteDepth > 0) quoteDepth--;
                    APPEND_NL(YES);
                }
            } else if ([tagName isEqualToString:@"ul"]) {
                if (!isClosing) {
                    APPEND_NL(YES);
                    [listStack addObject:@"ul"];
                } else {
                    if ([listStack count] > 0) [listStack removeLastObject];
                    APPEND_NL(YES);
                }
            } else if ([tagName isEqualToString:@"ol"]) {
                if (!isClosing) {
                    APPEND_NL(YES);
                    [listStack addObject:[NSMutableDictionary dictionaryWithObject:[NSNumber numberWithInt:0] forKey:@"n"]];
                } else {
                    if ([listStack count] > 0) [listStack removeLastObject];
                    APPEND_NL(YES);
                }
            } else if ([tagName isEqualToString:@"li"]) {
                if (!isClosing) {
                    APPEND_NL(NO);
                    NSString *bullet = @"  •  ";
                    id top = [listStack lastObject];
                    if ([top isKindOfClass:[NSMutableDictionary class]]) {
                        int nextN = [[top objectForKey:@"n"] intValue] + 1;
                        [top setObject:[NSNumber numberWithInt:nextN] forKey:@"n"];
                        bullet = [NSString stringWithFormat:@"  %d.  ", nextN];
                    }
                    NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
                    [ps setLineSpacing:5.0];
                    [ps setHeadIndent:26.0];
                    [ps setParagraphSpacing:4.0];
                    NSDictionary *ba = [NSDictionary dictionaryWithObjectsAndKeys:
                        lrReaderFont(fontSize, YES, NO, NO, useSerif), NSFontAttributeName,
                        LMRawColor(pal.link), NSForegroundColorAttributeName,
                        ps, NSParagraphStyleAttributeName, nil];
                    [result appendAttributedString:[[[NSAttributedString alloc] initWithString:bullet attributes:ba] autorelease]];
                    atLineStart = NO;
                    lastWasSpace = YES;
                } else {
                    APPEND_NL(NO);
                }
            } else if ([tagName isEqualToString:@"a"]) {
                if (!isClosing) {
                    NSString *href = lrParseAttributeValue(attrsStr, @"href");
                    if ([LRHTMLRenderer isSafeLinkURL:href]) {
                        activeLink = href;
                    } else {
                        activeLink = nil;
                    }
                } else {
                    activeLink = nil;
                }
            } else if ([tagName isEqualToString:@"img"] && !isClosing) {
                NSString *alt = [lrParseAttributeValue(attrsStr, @"alt")
                                 stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if ([alt length] > 0) {
                    APPEND_NL(NO);
                    NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
                    [ps setParagraphSpacing:8.0];
                    NSDictionary *ia = [NSDictionary dictionaryWithObjectsAndKeys:
                        lrReaderFont(MAX(11.0, fontSize - 2.0), NO, YES, NO, NO), NSFontAttributeName,
                        LMRawColor(pal.muted), NSForegroundColorAttributeName,
                        ps, NSParagraphStyleAttributeName, nil];
                    NSString *caption = [NSString stringWithFormat:@"[Image: %@]\n", alt];
                    [result appendAttributedString:[[[NSAttributedString alloc] initWithString:caption attributes:ia] autorelease]];
                    atLineStart = YES;
                    lastWasSpace = NO;
                }
            }
            #undef APPEND_NL
            continue;
        }

        NSString *decoded = lrNextText(&markup, sign);
        if (![decoded length]) continue;

        NSMutableString *clean = [NSMutableString stringWithCapacity:[decoded length]];
        if (preDepth > 0) {
            [clean appendString:decoded];
        } else {
            NSUInteger dlen = [decoded length], kept = 0;
            NSMutableData *letters = [NSMutableData dataWithLength:dlen * sizeof(unichar)];
            unichar *kr = [letters mutableBytes];
            for (NSUInteger k = 0; k < dlen; k++) {
                unichar dc = [decoded characterAtIndex:k];
                if (dc == '\r' || dc == '\n' || dc == '\t' || dc == ' ') {
                    if (!atLineStart && !lastWasSpace) {
                        kr[kept++] = ' ';
                        lastWasSpace = YES;
                    }
                } else {
                    kr[kept++] = dc;
                    atLineStart = NO;
                    lastWasSpace = NO;
                }
            }
            [clean appendString:[NSString stringWithCharacters:kr length:kept]];
        }
        if (![clean length]) continue;

        CGFloat sz = fontSize;
        BOOL isBold = (boldDepth > 0);
        BOOL isItalic = (italicDepth > 0);
        BOOL isMono = (codeDepth > 0 || preDepth > 0);
        unsigned int textColor = pal.ink;

        if (headingLevel == 1) { sz = fontSize + 6.0; isBold = YES; }
        else if (headingLevel == 2) { sz = fontSize + 4.0; isBold = YES; }
        else if (headingLevel == 3) { sz = fontSize + 2.0; isBold = YES; }
        else if (headingLevel >= 4) { sz = fontSize + 1.0; isBold = YES; }
        else if (isMono) { sz = MAX(11.0, fontSize - 1.5); }

        if (quoteDepth > 0 && !activeLink) {
            textColor = pal.quote;
            isItalic = YES;
        }
        if (activeLink) {
            textColor = pal.link;
        }

        NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
        [ps setLineBreakMode:NSLineBreakByWordWrapping];
        if (preDepth > 0) {
            [ps setLineSpacing:3.0];
            [ps setFirstLineHeadIndent:14.0];
            [ps setHeadIndent:14.0];
            [ps setParagraphSpacing:6.0];
        } else if (quoteDepth > 0) {
            [ps setLineSpacing:6.0];
            [ps setFirstLineHeadIndent:18.0];
            [ps setHeadIndent:18.0];
            [ps setParagraphSpacing:10.0];
        } else if ([listStack count] > 0) {
            [ps setLineSpacing:5.0];
            [ps setHeadIndent:26.0];
            [ps setParagraphSpacing:4.0];
        } else if (headingLevel > 0) {
            [ps setLineSpacing:4.0];
            [ps setParagraphSpacing:8.0];
            [ps setParagraphSpacingBefore:6.0];
        } else {
            [ps setLineSpacing:6.0];
            [ps setParagraphSpacing:10.0];
        }

        NSMutableDictionary *attrs = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            lrReaderFont(sz, isBold, isItalic, isMono, useSerif), NSFontAttributeName,
            LMRawColor(textColor), NSForegroundColorAttributeName,
            ps, NSParagraphStyleAttributeName, nil];

        if (isMono) {
            [attrs setObject:LMRawColor(pal.codeBg) forKey:NSBackgroundColorAttributeName];
        }
        if (underlineDepth > 0 || activeLink) {
            [attrs setObject:[NSNumber numberWithInt:NSUnderlineStyleSingle] forKey:NSUnderlineStyleAttributeName];
        }
        if (strikeDepth > 0) {
            [attrs setObject:[NSNumber numberWithInt:NSUnderlineStyleSingle] forKey:NSStrikethroughStyleAttributeName];
        }
        if (activeLink) {
            NSURL *u = [NSURL URLWithString:activeLink];
            if (u) [attrs setObject:u forKey:NSLinkAttributeName];
        }

        if (quoteDepth > 0 && atLineStart && ![clean hasPrefix:@"│ "]) {
            // Subtle quote bar prefix on blockquote lines
            NSDictionary *barAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                lrReaderFont(sz, YES, NO, NO, NO), NSFontAttributeName,
                LMRawColor(pal.link), NSForegroundColorAttributeName,
                ps, NSParagraphStyleAttributeName, nil];
            [result appendAttributedString:[[[NSAttributedString alloc] initWithString:@"▎ " attributes:barAttrs] autorelease]];
        }

        [result appendAttributedString:[[[NSAttributedString alloc] initWithString:clean attributes:attrs] autorelease]];
        if (preDepth > 0) {
            atLineStart = [clean hasSuffix:@"\n"];
        }
    }

    // Trim trailing whitespace/newlines cleanly
    while ([result length] > 0) {
        NSString *s = [result string];
        unichar last = [s characterAtIndex:[s length] - 1];
        if (last == '\n' || last == ' ' || last == '\t') {
            [result deleteCharactersInRange:NSMakeRange([result length] - 1, 1)];
        } else {
            break;
        }
    }
    return result;
}

+ (NSString *)plainTextFromHTML:(NSString *)html {
    if (![html length]) return @"";
    static NSSet *breaks;
    if (!breaks) breaks = [[NSSet alloc] initWithArray:[@"p br div li tr td th dt dd hr ul ol table section article "
        "blockquote pre figure figcaption h1 h2 h3 h4 h5 h6" componentsSeparatedByString:@" "]];
    NSMutableString *out = [NSMutableString stringWithCapacity:[html length]];
    BOOL lastSpace = YES;
    LRMarkup markup = lrMarkup(html);
    while (markup.at < markup.length) {
        BOOL sign = NO;
        if ([html characterAtIndex:markup.at] == '<') {
            LRTag tag;
            if (lrNextTag(&markup, &tag, &sign) && !lastSpace && [breaks containsObject:tag.name]) {
                [out appendString:@" "];
                lastSpace = YES;
            }
            if (!sign) continue;
        }
        NSString *seg = lrNextText(&markup, sign);
        NSUInteger length = [seg length], kept = 0;
        if (!length) continue;
        NSMutableData *letters = [NSMutableData dataWithLength:length * sizeof(unichar)];
        unichar *text = [letters mutableBytes];
        [seg getCharacters:text range:NSMakeRange(0, length)];
        for (NSUInteger k = 0; k < length; k++) {
            unichar c = text[k];
            BOOL space = c == ' ' || c == '\n' || c == '\r' || c == '\t';
            if (space && lastSpace) continue;
            text[kept++] = space ? ' ' : c;
            lastSpace = space;
        }
        [out appendString:[NSString stringWithCharacters:text length:kept]];
    }
    return [out stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

@end
