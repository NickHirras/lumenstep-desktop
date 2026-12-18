// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Safe non-executing HTML-to-NSAttributedString renderer
// Reuses upstream GNUstep Grr's HTML-Entities.plist entity table and evolves
// Grr's non-executing tolerant HTML parser into a hardened editorial renderer.
#import "LRHTMLRenderer.h"
#import "../kit/LumenKit.h"
#include <ctype.h>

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
            @"script", @"style", @"iframe", @"object", @"embed", @"applet",
            @"svg", @"math", @"form", @"input", @"button", @"select",
            @"textarea", @"noscript", @"template", @"head", @"title",
            @"canvas", @"audio", @"video", nil];
    }
    return [blocked containsObject:tag];
}

static NSFont *lrReaderFont(CGFloat size, BOOL bold, BOOL italic, BOOL mono, BOOL useSerif) {
    NSFont *f = nil;
    if (mono) {
        f = [NSFont fontWithName:(bold ? @"DejaVuSansMono-Bold" : @"DejaVuSansMono") size:size];
        if (!f) f = [NSFont userFixedPitchFontOfSize:size];
    } else if (useSerif) {
        NSString *name = @"DejaVuSerif";
        if (bold && italic) name = @"DejaVuSerif-BoldItalic";
        else if (bold) name = @"DejaVuSerif-Bold";
        else if (italic) name = @"DejaVuSerif-Italic";
        f = [NSFont fontWithName:name size:size];
    } else {
        NSString *name = @"Inter";
        if (bold && italic) name = @"Inter-SemiBoldItalic";
        else if (bold) name = @"Inter-SemiBold";
        else if (italic) name = @"Inter-Italic";
        f = [NSFont fontWithName:name size:size];
        if (!f && italic) {
            f = [NSFont fontWithName:(bold ? @"DejaVuSans-BoldOblique" : @"DejaVuSans-Oblique") size:size];
        }
    }
    if (!f) {
        f = LMFont(size, bold);
    }
    return f;
}

static NSString *lrParseAttributeValue(NSString *attrText, NSString *targetName) {
    NSUInteger len = [attrText length];
    NSUInteger i = 0;
    NSString *lowerTarget = [targetName lowercaseString];

    while (i < len) {
        while (i < len && isspace((unsigned char)[attrText characterAtIndex:i])) i++;
        if (i >= len) break;
        NSUInteger nameStart = i;
        while (i < len) {
            unichar c = [attrText characterAtIndex:i];
            if (isspace((unsigned char)c) || c == '=' || c == '/' || c == '>') break;
            i++;
        }
        if (i == nameStart) { i++; continue; }
        NSString *name = [[[attrText substringWithRange:NSMakeRange(nameStart, i - nameStart)] lowercaseString]
                          stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        while (i < len && isspace((unsigned char)[attrText characterAtIndex:i])) i++;
        NSString *val = @"";
        if (i < len && [attrText characterAtIndex:i] == '=') {
            i++;
            while (i < len && isspace((unsigned char)[attrText characterAtIndex:i])) i++;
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
                    while (i < len && !isspace((unsigned char)[attrText characterAtIndex:i]) && [attrText characterAtIndex:i] != '>') i++;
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

@implementation LRHTMLRenderer

+ (void)setEntityPlistPath:(NSString *)path {
    [gOverrideEntityPath release];
    gOverrideEntityPath = [path copy];
    [gEntityMap release];
    gEntityMap = nil;
}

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
            [out appendFormat:@"%C", c];
            i++;
            continue;
        }
        NSUInteger semi = i + 1;
        while (semi < len && semi < i + 12) {
            unichar sc = [input characterAtIndex:semi];
            if (sc == ';') break;
            if (sc == '&' || sc == '<' || isspace((unsigned char)sc)) {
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
    NSUInteger len = [html length];
    NSUInteger i = 0;

    int boldDepth = 0;
    int italicDepth = 0;
    int underlineDepth = 0;
    int strikeDepth = 0;
    int codeDepth = 0;
    int preDepth = 0;
    int quoteDepth = 0;
    int headingLevel = 0;
    int suppressedDepth = 0;
    NSString *suppressedTag = nil;
    NSString *activeLink = nil;
    NSMutableArray *listStack = [NSMutableArray array]; // strings: @"ul" or @"ol:N"
    BOOL atLineStart = YES;
    BOOL lastWasSpace = NO;

    while (i < len) {
        unichar c = [html characterAtIndex:i];
        if (c == '<') {
            // HTML comment <!-- ... -->
            if (i + 3 < len && [[html substringWithRange:NSMakeRange(i, 4)] isEqualToString:@"<!--"]) {
                NSRange endComment = [html rangeOfString:@"-->" options:0 range:NSMakeRange(i + 4, len - (i + 4))];
                if (endComment.location == NSNotFound) break;
                i = NSMaxRange(endComment);
                continue;
            }
            // Find tag closing '>' (respecting quoted attribute strings)
            NSUInteger j = i + 1;
            unichar quoteChar = 0;
            while (j < len) {
                unichar tc = [html characterAtIndex:j];
                if (quoteChar) {
                    if (tc == quoteChar) quoteChar = 0;
                } else {
                    if (tc == '"' || tc == '\'') quoteChar = tc;
                    else if (tc == '>') break;
                }
                j++;
            }
            if (j >= len) break;
            NSString *rawTag = [[html substringWithRange:NSMakeRange(i + 1, j - (i + 1))]
                                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            i = j + 1;
            if (![rawTag length]) continue;

            BOOL isClosing = [rawTag hasPrefix:@"/"];
            if (isClosing) {
                rawTag = [[rawTag substringFromIndex:1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            }
            BOOL selfClosing = [rawTag hasSuffix:@"/"];
            if (selfClosing) {
                rawTag = [[rawTag substringToIndex:[rawTag length] - 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            }

            // Split tag name and attribute substring
            NSUInteger nameEnd = 0;
            while (nameEnd < [rawTag length] && !isspace((unsigned char)[rawTag characterAtIndex:nameEnd])) {
                nameEnd++;
            }
            NSString *tagName = [[rawTag substringToIndex:nameEnd] lowercaseString];
            NSString *attrsStr = (nameEnd < [rawTag length]) ? [rawTag substringFromIndex:nameEnd] : @"";

            if (suppressedDepth > 0) {
                if (!isClosing && !selfClosing && [tagName isEqualToString:suppressedTag]) {
                    suppressedDepth++;
                } else if (isClosing && [tagName isEqualToString:suppressedTag]) {
                    suppressedDepth--;
                    if (suppressedDepth == 0) suppressedTag = nil;
                }
                continue;
            }

            if (!isClosing && lrIsSuppressedContainerTag(tagName)) {
                if (!selfClosing) {
                    suppressedDepth = 1;
                    suppressedTag = tagName;
                }
                continue;
            }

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
                APPEND_NL(NO);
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
            } else if ([tagName isEqualToString:@"h1"] || [tagName isEqualToString:@"h2"] || [tagName isEqualToString:@"h3"] || [tagName isEqualToString:@"h4"]) {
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

        // Collect text segment until next '<'
        NSUInteger start = i;
        while (i < len && [html characterAtIndex:i] != '<') i++;
        if (suppressedDepth > 0) continue;

        NSString *rawText = [html substringWithRange:NSMakeRange(start, i - start)];
        NSString *decoded = [LRHTMLRenderer decodeEntities:rawText];
        if (![decoded length]) continue;

        NSMutableString *clean = [NSMutableString stringWithCapacity:[decoded length]];
        if (preDepth > 0) {
            [clean appendString:decoded];
        } else {
            NSUInteger dlen = [decoded length];
            for (NSUInteger k = 0; k < dlen; k++) {
                unichar dc = [decoded characterAtIndex:k];
                if (dc == '\r' || dc == '\n' || dc == '\t' || dc == ' ') {
                    if (!atLineStart && !lastWasSpace) {
                        [clean appendString:@" "];
                        lastWasSpace = YES;
                    }
                } else {
                    [clean appendFormat:@"%C", dc];
                    atLineStart = NO;
                    lastWasSpace = NO;
                }
            }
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
    NSMutableString *out = [NSMutableString stringWithCapacity:[html length]];
    NSUInteger len = [html length];
    NSUInteger i = 0;
    int suppressedDepth = 0;
    NSString *suppressedTag = nil;
    BOOL lastSpace = YES;

    while (i < len) {
        unichar c = [html characterAtIndex:i];
        if (c == '<') {
            if (i + 3 < len && [[html substringWithRange:NSMakeRange(i, 4)] isEqualToString:@"<!--"]) {
                NSRange endC = [html rangeOfString:@"-->" options:0 range:NSMakeRange(i + 4, len - (i + 4))];
                if (endC.location == NSNotFound) break;
                i = NSMaxRange(endC);
                continue;
            }
            NSUInteger j = i + 1;
            unichar q = 0;
            while (j < len) {
                unichar tc = [html characterAtIndex:j];
                if (q) { if (tc == q) q = 0; }
                else { if (tc == '"' || tc == '\'') q = tc; else if (tc == '>') break; }
                j++;
            }
            if (j >= len) break;
            NSString *rawTag = [[html substringWithRange:NSMakeRange(i + 1, j - (i + 1))]
                                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            i = j + 1;
            BOOL isClosing = [rawTag hasPrefix:@"/"];
            if (isClosing) rawTag = [[rawTag substringFromIndex:1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            BOOL selfClosing = [rawTag hasSuffix:@"/"];
            if (selfClosing) rawTag = [[rawTag substringToIndex:[rawTag length] - 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            NSUInteger ne = 0;
            while (ne < [rawTag length] && !isspace((unsigned char)[rawTag characterAtIndex:ne])) ne++;
            NSString *tagName = [[rawTag substringToIndex:ne] lowercaseString];

            if (suppressedDepth > 0) {
                if (!isClosing && !selfClosing && [tagName isEqualToString:suppressedTag]) suppressedDepth++;
                else if (isClosing && [tagName isEqualToString:suppressedTag]) {
                    suppressedDepth--;
                    if (suppressedDepth == 0) suppressedTag = nil;
                }
                continue;
            }
            if (!isClosing && lrIsSuppressedContainerTag(tagName)) {
                if (!selfClosing) { suppressedDepth = 1; suppressedTag = tagName; }
                continue;
            }
            if (!lastSpace && ([tagName isEqualToString:@"p"] || [tagName isEqualToString:@"br"] ||
                               [tagName isEqualToString:@"div"] || [tagName isEqualToString:@"li"] ||
                               [tagName hasPrefix:@"h"])) {
                [out appendString:@" "];
                lastSpace = YES;
            }
            continue;
        }
        NSUInteger start = i;
        while (i < len && [html characterAtIndex:i] != '<') i++;
        if (suppressedDepth > 0) continue;
        NSString *seg = [LRHTMLRenderer decodeEntities:[html substringWithRange:NSMakeRange(start, i - start)]];
        NSUInteger slen = [seg length];
        for (NSUInteger k = 0; k < slen; k++) {
            unichar sc = [seg characterAtIndex:k];
            if (sc == ' ' || sc == '\n' || sc == '\r' || sc == '\t') {
                if (!lastSpace) { [out appendString:@" "]; lastSpace = YES; }
            } else {
                [out appendFormat:@"%C", sc];
                lastSpace = NO;
            }
        }
    }
    return [out stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

@end
