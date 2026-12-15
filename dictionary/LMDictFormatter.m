// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMDictFormatter.h"

static NSString *cleanCrossRefTarget(NSString *raw) {
    if (![raw length]) return @"";
    NSMutableString *s = [NSMutableString stringWithString:raw];
    // Strip WordNet sense markers like "(p)", "(a)", "(ip)" or GCIDE syllable quotes/asterisks
    NSRange paren = [s rangeOfString:@"("];
    if (paren.location != NSNotFound && paren.location > 0) {
        [s deleteCharactersInRange:NSMakeRange(paren.location, [s length] - paren.location)];
    }
    [s replaceOccurrencesOfString:@"\"" withString:@"" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"*" withString:@"" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"`" withString:@"" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"_" withString:@" " options:0 range:NSMakeRange(0, [s length])];
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

@implementation LMDictFormatter

- (id)initWithBaseFontSize:(CGFloat)size {
    self = [super init];
    if (!self) return nil;
    baseFontSize = size > 10.0 ? size : 14.0;
    buffer = [[NSMutableAttributedString alloc] init];
    return self;
}

- (void)dealloc {
    [buffer release];
    [super dealloc];
}

- (NSAttributedString *)attributedString {
    return buffer;
}

- (void)beginWriting {
    [buffer setAttributedString:[[[NSAttributedString alloc] initWithString:@""] autorelease]];
}

- (void)endWriting {}

- (void)clearResults {
    [self beginWriting];
}

- (NSDictionary *)attrsWithSize:(CGFloat)sz bold:(BOOL)bold hex:(int)hex spacingAfter:(CGFloat)after {
    NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [ps setParagraphSpacing:after];
    [ps setLineSpacing:3.0];
    return [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(sz, bold), NSFontAttributeName,
        LMColor(hex), NSForegroundColorAttributeName,
        ps, NSParagraphStyleAttributeName,
        nil];
}

- (void)appendText:(NSString *)text attrs:(NSDictionary *)attrs {
    if (![text length]) return;
    NSAttributedString *as = [[[NSAttributedString alloc] initWithString:text attributes:attrs] autorelease];
    [buffer appendAttributedString:as];
}

- (void)writeBigHeadline:(NSString *)aString {
    if (![aString length]) return;
    [self appendText:[aString stringByAppendingString:@"\n"]
               attrs:[self attrsWithSize:baseFontSize + 9.0 bold:YES hex:0x1e293b spacingAfter:6.0]];
}

- (void)writeHeadline:(NSString *)aString {
    if (![aString length]) return;
    [self appendText:[aString stringByAppendingString:@"\n"]
               attrs:[self attrsWithSize:baseFontSize - 1.5 bold:YES hex:0x4263eb spacingAfter:6.0]];
}

- (void)writeString:(NSString *)aString link:(id)aClickable {
    if (![aString length]) return;
    NSMutableDictionary *attrs = [NSMutableDictionary dictionaryWithDictionary:
        [self attrsWithSize:baseFontSize bold:NO hex:0x3451c7 spacingAfter:2.0]];
    if (aClickable) {
        [attrs setObject:aClickable forKey:NSLinkAttributeName];
        [attrs setObject:[NSNumber numberWithInt:NSUnderlineStyleSingle] forKey:NSUnderlineStyleAttributeName];
    }
    [self appendText:aString attrs:attrs];
}

// Parse a text span converting `{crossref}` into clickable `lumen-dict://` links.
- (void)appendRichText:(NSString *)text baseAttrs:(NSDictionary *)baseAttrs {
    NSUInteger len = [text length];
    NSUInteger pos = 0;
    while (pos < len) {
        NSRange openR = [text rangeOfString:@"{" options:0 range:NSMakeRange(pos, len - pos)];
        if (openR.location == NSNotFound) {
            [self appendText:[text substringFromIndex:pos] attrs:baseAttrs];
            break;
        }
        if (openR.location > pos) {
            [self appendText:[text substringWithRange:NSMakeRange(pos, openR.location - pos)] attrs:baseAttrs];
        }
        NSRange closeR = [text rangeOfString:@"}" options:0 range:NSMakeRange(openR.location + 1, len - (openR.location + 1))];
        if (closeR.location == NSNotFound) {
            [self appendText:[text substringFromIndex:openR.location] attrs:baseAttrs];
            break;
        }
        NSString *inner = [text substringWithRange:NSMakeRange(openR.location + 1, closeR.location - openR.location - 1)];
        NSString *target = cleanCrossRefTarget(inner);
        if ([target length] > 0 && [target length] <= 64 && [target rangeOfString:@"\n"].location == NSNotFound) {
            NSMutableDictionary *linkAttrs = [NSMutableDictionary dictionaryWithDictionary:baseAttrs];
            [linkAttrs setObject:LMColor(0x3451c7) forKey:NSForegroundColorAttributeName];
            [linkAttrs setObject:[NSNumber numberWithInt:NSUnderlineStyleSingle] forKey:NSUnderlineStyleAttributeName];
            [linkAttrs setObject:[NSString stringWithFormat:@"lumen-dict://%@", target] forKey:NSLinkAttributeName];
            [self appendText:target attrs:linkAttrs];
        } else {
            [self appendText:inner attrs:baseAttrs];
        }
        pos = closeR.location + 1;
    }
}

- (void)writeLine:(NSString *)aString {
    if (!aString) return;
    NSDictionary *bodyAttrs = [self attrsWithSize:baseFontSize bold:NO hex:0x273449 spacingAfter:4.0];
    [self appendRichText:[aString stringByAppendingString:@"\n"] baseAttrs:bodyAttrs];
}

+ (NSString *)normalizeBodyWhitespace:(NSString *)raw {
    if (![raw length]) return @"";
    NSMutableString *s = [NSMutableString stringWithString:raw];
    [s replaceOccurrencesOfString:@"\r\n" withString:@"\n" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"\r" withString:@"\n" options:0 range:NSMakeRange(0, [s length])];
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

+ (NSAttributedString *)formatDefinitions:(NSArray *)definitions
                                  forWord:(NSString *)word
                             baseFontSize:(CGFloat)fontSize
                        usingFallbackOnly:(BOOL)fallbackOnly {
    LMDictFormatter *fmt = [[[LMDictFormatter alloc] initWithBaseFontSize:fontSize] autorelease];
    [fmt beginWriting];

    if ([definitions count] == 0) {
        [fmt appendText:[NSString stringWithFormat:@"No definition found for \"%@\".\n\n", word ?: @""]
                  attrs:[fmt attrsWithSize:fontSize + 1.0 bold:YES hex:0x475569 spacingAfter:8.0]];
        [fmt appendText:@"Try another spelling, pick a matching headword from the Search sidebar, "
                         "or click a cross-referenced term.\n"
                  attrs:[fmt attrsWithSize:fontSize - 0.5 bold:NO hex:0x64748b spacingAfter:6.0]];
        [fmt endWriting];
        return [fmt attributedString];
    }

    NSDictionary *bodyAttrs = [fmt attrsWithSize:fontSize bold:NO hex:0x202b43 spacingAfter:5.0];
    NSDictionary *mutedAttrs = [fmt attrsWithSize:fontSize - 1.5 bold:NO hex:0x64748b spacingAfter:4.0];
    NSDictionary *posAttrs = [fmt attrsWithSize:fontSize - 1.5 bold:YES hex:0x4263eb spacingAfter:3.0];
    NSDictionary *quoteAttrs = [fmt attrsWithSize:fontSize - 1.0 bold:NO hex:0x52627e spacingAfter:4.0];

    for (NSUInteger i = 0; i < [definitions count]; i++) {
        LMDictDefinition *def = [definitions objectAtIndex:i];
        if (i > 0) {
            [fmt appendText:@"\n" attrs:mutedAttrs];
        }

        // Source section header
        NSString *hdr = [NSString stringWithFormat:@"%@  ·  %@", [[def shortBadge] uppercaseString], [def dictName]];
        [fmt writeHeadline:hdr];

        NSString *body = [self normalizeBodyWhitespace:[def rawBody]];
        NSArray *lines = [body componentsSeparatedByString:@"\n"];

        for (NSUInteger li = 0; li < [lines count]; li++) {
            NSString *line = [lines objectAtIndex:li];
            NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if (![trimmed length]) {
                [fmt appendText:@"\n" attrs:mutedAttrs];
                continue;
            }
            // Skip duplicate bare headword on first line of WordNet entries
            if (li == 0 && [trimmed caseInsensitiveCompare:[def headword]] == NSOrderedSame) {
                continue;
            }
            // Skip noisy "[1913 Webster]" tag lines on their own
            if ([trimmed isEqualToString:@"[1913 Webster]"]) {
                continue;
            }

            // Detect WordNet part-of-speech prefix: "n 1:", "v 1:", "adj 1:", "adv 1:"
            NSString *posTag = nil;
            NSString *rest = nil;
            if ([trimmed hasPrefix:@"n "] || [trimmed hasPrefix:@"n\t"]) {
                posTag = @"NOUN"; rest = [trimmed substringFromIndex:2];
            } else if ([trimmed hasPrefix:@"v "] || [trimmed hasPrefix:@"v\t"]) {
                posTag = @"VERB"; rest = [trimmed substringFromIndex:2];
            } else if ([trimmed hasPrefix:@"adj "] || [trimmed hasPrefix:@"adj\t"]) {
                posTag = @"ADJ"; rest = [trimmed substringFromIndex:4];
            } else if ([trimmed hasPrefix:@"adv "] || [trimmed hasPrefix:@"adv\t"]) {
                posTag = @"ADV"; rest = [trimmed substringFromIndex:4];
            }

            if (posTag && [rest length] > 0 && isdigit((unsigned char)[rest characterAtIndex:0])) {
                [fmt appendText:[NSString stringWithFormat:@"%@  ", posTag] attrs:posAttrs];
                [fmt appendRichText:[rest stringByAppendingString:@"\n"] baseAttrs:bodyAttrs];
                continue;
            }

            // Literary quotations in GCIDE are deeply indented (8+ spaces)
            if ([line hasPrefix:@"        "] || [trimmed hasPrefix:@"--"]) {
                [fmt appendRichText:[NSString stringWithFormat:@"    %@\n", trimmed] baseAttrs:quoteAttrs];
                continue;
            }

            // Synonym lines
            if ([trimmed hasPrefix:@"Syn:"]) {
                [fmt appendText:@"Synonyms: " attrs:posAttrs];
                [fmt appendRichText:[[trimmed substringFromIndex:4] stringByAppendingString:@"\n"] baseAttrs:bodyAttrs];
                continue;
            }

            [fmt appendRichText:[trimmed stringByAppendingString:@"\n"] baseAttrs:bodyAttrs];
        }
    }

    if (fallbackOnly) {
        [fmt appendText:@"\nTip: Install Debian packages dict-wn and dict-gcide for 350,000+ offline English definitions.\n"
                  attrs:mutedAttrs];
    }

    [fmt endWriting];
    return [fmt attributedString];
}

+ (NSAttributedString *)formatWelcomeWithFeatured:(NSArray *)words
                                        dictCount:(NSUInteger)dictCount
                                       entryCount:(NSUInteger)entryCount
                                     baseFontSize:(CGFloat)fontSize
                                usingFallbackOnly:(BOOL)fallbackOnly {
    LMDictFormatter *fmt = [[[LMDictFormatter alloc] initWithBaseFontSize:fontSize] autorelease];
    [fmt beginWriting];

    [fmt writeBigHeadline:@"Lumen Dictionary"];
    NSString *summary = [NSString stringWithFormat:
        @"Offline dictionary reader with %lu local %@ and %lu indexed headwords.\n\n",
        (unsigned long)dictCount,
        dictCount == 1 ? @"dictionary" : @"dictionaries",
        (unsigned long)entryCount];
    [fmt appendText:summary attrs:[fmt attrsWithSize:fontSize bold:NO hex:0x475569 spacingAfter:8.0]];

    [fmt writeHeadline:@"TRY LOOKING UP"];
    for (NSUInteger i = 0; i < [words count]; i++) {
        NSString *w = [words objectAtIndex:i];
        [fmt writeString:w link:[NSString stringWithFormat:@"lumen-dict://%@", w]];
        if (i + 1 < [words count]) {
            [fmt appendText:@"   ·   " attrs:[fmt attrsWithSize:fontSize bold:NO hex:0x94a3b8 spacingAfter:4.0]];
        }
    }
    [fmt appendText:@"\n\n" attrs:[fmt attrsWithSize:fontSize bold:NO hex:0x475569 spacingAfter:6.0]];

    [fmt appendText:@"Type in the search field to browse live prefix matches, press Return to open a definition, "
                     "click any highlighted cross-reference to jump directly, and star words to save them to Favorites.\n"
              attrs:[fmt attrsWithSize:fontSize - 0.5 bold:NO hex:0x64748b spacingAfter:6.0]];

    if (fallbackOnly) {
        [fmt appendText:@"\nRunning with bundled sample glossary. Install Debian dict-wn and dict-gcide for the complete offline corpus.\n"
                  attrs:[fmt attrsWithSize:fontSize - 1.0 bold:YES hex:0xb45309 spacingAfter:4.0]];
    }

    [fmt endWriting];
    return [fmt attributedString];
}

+ (NSString *)plainTextForDefinitions:(NSArray *)definitions word:(NSString *)word {
    NSMutableString *out = [NSMutableString string];
    if ([word length]) [out appendFormat:@"%@\n\n", word];
    for (LMDictDefinition *def in definitions) {
        [out appendFormat:@"[%@]\n%@\n\n", [def dictName], [self normalizeBodyWhitespace:[def rawBody]]];
    }
    return out;
}

@end
