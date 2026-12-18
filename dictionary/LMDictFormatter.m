// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMDictFormatter.h"

static NSString *decodeGCIDEToken(NSString *tok) {
    static NSDictionary *map = nil;
    if (!map) {
        map = [[NSDictionary alloc] initWithObjectsAndKeys:
            // Macrons
            @"ā", @"=a", @"ē", @"=e", @"ī", @"=i", @"ō", @"=o", @"ū", @"=u", @"ȳ", @"=y",
            @"Ā", @"=A", @"Ē", @"=E", @"Ī", @"=I", @"Ō", @"=O", @"Ū", @"=U", @"Ȳ", @"=Y",
            @"ǣ", @"=ae", @"ōō", @"=oo",
            @"ā", @"amac", @"ē", @"emac", @"ī", @"imac", @"ō", @"omac", @"ū", @"umac", @"ȳ", @"ymac",
            @"Ā", @"Amac", @"Ē", @"Emac", @"Ī", @"Imac", @"Ō", @"Omac", @"Ū", @"Umac", @"Ȳ", @"Ymac",
            // Diaeresis / umlaut
            @"ä", @"\"a", @"ë", @"\"e", @"ï", @"\"i", @"ö", @"\"o", @"ü", @"\"u", @"ÿ", @"\"y",
            @"Ä", @"\"A", @"Ë", @"\"E", @"Ï", @"\"I", @"Ö", @"\"O", @"Ü", @"\"U",
            @"ä", @"aum", @"ë", @"eum", @"ï", @"ium", @"ö", @"oum", @"ü", @"uum", @"ÿ", @"yum",
            @"Ä", @"Aum", @"Ë", @"Eum", @"Ï", @"Ium", @"Ö", @"Oum", @"Ü", @"Uum",
            // Acute
            @"á", @"'a", @"é", @"'e", @"í", @"'i", @"ó", @"'o", @"ú", @"'u", @"ý", @"'y",
            @"ć", @"'c", @"ń", @"'n", @"ś", @"'s", @"ź", @"'z",
            @"Á", @"'A", @"É", @"'E", @"Í", @"'I", @"Ó", @"'O", @"Ú", @"'U", @"Ý", @"'Y",
            @"á", @"aacute", @"é", @"eacute", @"í", @"iacute", @"ó", @"oacute", @"ú", @"uacute", @"ý", @"yacute",
            @"Á", @"Aacute", @"É", @"Eacute", @"Í", @"Iacute", @"Ó", @"Oacute", @"Ú", @"Uacute",
            // Grave
            @"à", @"`a", @"è", @"`e", @"ì", @"`i", @"ò", @"`o", @"ù", @"`u",
            @"À", @"`A", @"È", @"`E", @"Ì", @"`I", @"Ò", @"`O", @"Ù", @"`U",
            @"à", @"agrave", @"è", @"egrave", @"ì", @"igrave", @"ò", @"ograve", @"ù", @"ugrave",
            // Circumflex
            @"â", @"^a", @"ê", @"^e", @"î", @"^i", @"ô", @"^o", @"û", @"^u",
            @"Â", @"^A", @"Ê", @"^E", @"Î", @"^I", @"Ô", @"^O", @"Û", @"^U",
            @"â", @"acirc", @"ê", @"ecirc", @"î", @"icirc", @"ô", @"ocirc", @"û", @"ucirc",
            // Breve
            @"ă", @")a", @"ĕ", @")e", @"ĭ", @")i", @"ŏ", @")o", @"ŭ", @")u",
            @"ă", @"abreve", @"ĕ", @"ebreve", @"ĭ", @"ibreve", @"ŏ", @"obreve", @"ŭ", @"ubreve",
            // Tilde
            @"ã", @"~a", @"ẽ", @"~e", @"ñ", @"~n", @"õ", @"~o", @"ũ", @"~u",
            @"Ã", @"~A", @"Ñ", @"~N", @"Õ", @"~O",
            @"ã", @"atilde", @"ñ", @"ntilde", @"õ", @"otilde",
            // Dot, cedilla, ring, caron, slash
            @"ȧ", @".a", @"ė", @".e", @"ȯ", @".o", @"u", @".u", @"ċ", @".c", @"ż", @".z",
            @"ç", @",c", @"Ç", @",C", @"ç", @"ccedil", @"Ç", @"Ccedil",
            @"å", @"oa", @"Å", @"oA", @"å", @"aring", @"Å", @"Aring",
            @"č", @"vc", @"š", @"vs", @"ž", @"vz", @"ø", @"slasho", @"Ø", @"slashO", @"ø", @"oslash", @"Ø", @"Oslash",
            // Ligatures, IPA & symbols
            @"æ", @"ae", @"Æ", @"AE", @"œ", @"oe", @"Œ", @"OE",
            @"þ", @"th", @"Þ", @"TH", @"ð", @"dh", @"Ð", @"DH",
            @"ŋ", @"ng", @"ʒ", @"zh", @"ʃ", @"sh", @"ə", @"er", @"ə", @"schwa",
            @"oo", @"oo", @"OO", @"OO", @"l", @"sl", @"n", @"sn", @"r", @"sr",
            @"°", @"deg", @"§", @"sect", @"¶", @"para", @"†", @"dagger",
            @"—", @"mdash", @"–", @"ndash", @"×", @"times", @"÷", @"divide",
            @"±", @"pm", @"≈", @"approx", @"≠", @"ne", @"≤", @"le", @"≥", @"ge",
            @"∞", @"inf", @"½", @"half", @"¼", @"frac14", @"¾", @"frac34",
            @"“", @"ldquo", @"”", @"rdquo", @"‘", @"lsquo", @"’", @"rsquo",
            @"·", @"middot", @"&", @"amp", @"<", @"lt", @">", @"gt",
            nil];
    }
    NSString *mapped = [map objectForKey:tok];
    if (mapped) return mapped;
    // Generic fallback for rare 2-char GCIDE diacritic escapes like "[.i]" or "[:o]"
    if ([tok length] == 2) {
        unichar c0 = [tok characterAtIndex:0];
        unichar c1 = [tok characterAtIndex:1];
        if ((c0 == '=' || c0 == '"' || c0 == '\'' || c0 == '`' || c0 == '^' ||
             c0 == '~' || c0 == '.' || c0 == ',' || c0 == ')' || c0 == ':') &&
            ((c1 >= 'a' && c1 <= 'z') || (c1 >= 'A' && c1 <= 'Z'))) {
            return [NSString stringWithCharacters:&c1 length:1];
        }
    }
    return nil;
}

static NSString *decodeGCIDEBrackets(NSString *input) {
    if (![input length] || [input rangeOfString:@"["].location == NSNotFound) return input;
    NSMutableString *out = [NSMutableString stringWithCapacity:[input length]];
    NSUInteger len = [input length];
    NSUInteger i = 0;
    while (i < len) {
        unichar ch = [input characterAtIndex:i];
        if (ch == '[') {
            NSUInteger end = i + 1;
            BOOL validTok = YES;
            while (end < len && end - i <= 12) {
                unichar ec = [input characterAtIndex:end];
                if (ec == ']') break;
                if (ec == '[' || ec == ' ' || ec == '\n' || ec == '\t') {
                    validTok = NO;
                    break;
                }
                end++;
            }
            if (validTok && end < len && [input characterAtIndex:end] == ']' && end > i + 1) {
                NSString *tok = [input substringWithRange:NSMakeRange(i + 1, end - i - 1)];
                NSString *rep = decodeGCIDEToken(tok);
                if (rep) {
                    [out appendString:rep];
                    i = end + 1;
                    continue;
                }
            }
        }
        [out appendFormat:@"%C", ch];
        i++;
    }
    return out;
}

static NSString *cleanPhoneticInner(NSString *raw) {
    if (![raw length]) return @"";
    NSMutableString *s = [NSMutableString stringWithCapacity:[raw length]];
    NSUInteger len = [raw length];
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = [raw characterAtIndex:i];
        if (c == '*') {
            [s appendString:@"·"];
        } else if (c == '"' || c == '`') {
            // In GCIDE Webster notation, " and ` also act as syllable breaks when between letters.
            BOOL hasPrev = (i > 0 && [raw characterAtIndex:i - 1] != ' ' &&
                            [raw characterAtIndex:i - 1] != '*' && [raw characterAtIndex:i - 1] != '-');
            BOOL hasNext = (i + 1 < len && [raw characterAtIndex:i + 1] != ' ' &&
                            [raw characterAtIndex:i + 1] != '*' && [raw characterAtIndex:i + 1] != '-' &&
                            [raw characterAtIndex:i + 1] != ',' && [raw characterAtIndex:i + 1] != ')');
            if (hasPrev && hasNext && ![s hasSuffix:@"·"]) {
                [s appendString:@"·"];
            }
        } else {
            [s appendFormat:@"%C", c];
        }
    }
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *replacePattern(NSString *s, NSString *pattern, NSString *replacement) {
    static NSMutableDictionary *cache = nil;
    if (!cache) cache = [[NSMutableDictionary alloc] init];
    NSRegularExpression *re = [cache objectForKey:pattern];
    if (!re) {
        re = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:NULL];
        if (!re) return s;
        [cache setObject:re forKey:pattern];
    }
    return [re stringByReplacingMatchesInString:s options:0
                                          range:NSMakeRange(0, [s length]) withTemplate:replacement];
}

static BOOL matchesPattern(NSString *s, NSString *pattern) {
    return [s rangeOfString:pattern options:NSRegularExpressionSearch].location != NSNotFound;
}

// The DICT edition of GCIDE prints "?" for every Greek word it could not encode, so the
// word itself is gone. Keep what survives: the language and the English gloss. A word with
// neither becomes an ellipsis, or disappears along with the "fr." that introduced it.
// Transliterated words such as "Gr. laby`rinthos" are real data and stay as they are.
#define GAP @"\\x{E000}"
static NSString *cleanEtymology(NSString *raw) {
    NSString *marker = @"(?<![\\w?])-?\\?+(?![\\w?])";
    if (!matchesPattern(raw, marker) ||
        !matchesPattern(raw, @"\\b(?:[A-Z]\\w{0,4}|fr|cf)\\.")) return raw;
    NSString *s = replacePattern(raw, @"\\s+", @" ");
    s = replacePattern(s, marker, [NSString stringWithFormat:@"%C", (unichar)0xE000]);
    s = replacePattern(s, @" ?\\(" GAP @"(?: or " GAP @")*\\)", @"");
    // Inflected forms: "?, ?, a tooth" is one word.
    s = replacePattern(s, @"(" GAP @")(?:(?: ?[,=] ?| or | and )" GAP @")+", @"$1");
    // Quote the gloss that follows a lost word.
    s = replacePattern(s,
        GAP @",? (?!(?:fr|from|akin|cf|perh|perhaps|prob|probably|orig|equiv|prop|adj|also|lit|whence|"
        @"which|as|and|or|of|dim|gen|pl|sing|fem|masc|neut|so called|in|under|see)\\b(?! ?[+;)\\]]))"
        @"([a-z][^;:+=()\\[\\]{}\"\\x{E000}]*?)"
        @"(?= ?(?:$|[;:+=()\\[\\]{}\"\\x{E000}]|--|, ?(?:" GAP @"|(?:fr|from|and|akin|cf|perh|perhaps|prob|"
        @"probably|orig|equiv|whence|see|but|or from)\\b|[A-Z])|\\. ?(?:$|\\]|[A-Z]))"
        @"| (?:(?:fr|cf)\\.|akin |and akin |(?:Gr|L|LL|NL|F|OF|G|OHG|AS|Skr|Goth|Icel|E|OE|It|Sp|Zend|Lith|Russ|OSlav|W|Ir|Per|Ar)\\. |from " GAP @"))",
        @"\u201c$1\u201d");
    s = replacePattern(s, @"\\bGr\\. ?(?=\u201c)", @"Greek ");
    s = replacePattern(s, @"\\bGr\\. ?" GAP, @"Greek");
    s = replacePattern(s, @",? ?\\b(?:fr\\.|from) ?" GAP @"(?! ?\\+)", @"");
    s = replacePattern(s, @"[,;] ?" GAP @"(?= ?[,;:.)\\]])", @"");
    s = replacePattern(s, @"(?<=\\.) " GAP @"\\.?(?= [A-Z\\d]|\\])", @"");
    s = replacePattern(s, @" ?\\( ?\\)", @"");
    s = replacePattern(s, @"\\bGreek; ?(?=\u201c)", @"Greek ");
    // A gloss that runs into another lost word, as in "the opposite of ?".
    s = replacePattern(s, @"\u201d " GAP, @" \u2026\u201d");
    s = replacePattern(s, GAP, @"\u2026");
    return replacePattern(s, @"(?<=[.,;:])(?=[\u201c\u2026])", @" ");
}
#undef GAP

// Etymologies are the square-bracket spans left once diacritics and source tags are gone.
static NSString *cleanEtymologies(NSString *input) {
    if ([input rangeOfString:@"?"].location == NSNotFound) return input;
    NSMutableString *out = [NSMutableString stringWithCapacity:[input length]];
    NSUInteger len = [input length], copied = 0, start = 0;
    int depth = 0;
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = [input characterAtIndex:i];
        if (c == '[') {
            if (depth++ == 0) start = i;
        } else if (c == ']' && depth > 0 && --depth == 0) {
            [out appendString:[input substringWithRange:NSMakeRange(copied, start - copied)]];
            [out appendString:cleanEtymology([input substringWithRange:NSMakeRange(start, i + 1 - start)])];
            copied = i + 1;
        }
    }
    [out appendString:[input substringFromIndex:copied]];
    return replacePattern(out, @"\\bGr\\.\\s+\\?+(?![\\w?])", @"Greek");
}

static NSString *cleanGCIDEMarkup(NSString *raw) {
    if (![raw length]) return @"";
    // 1. Convert bracketed diacritics & symbols first (works inside etymologies, \...\, and {...}).
    NSString *decoded = decodeGCIDEBrackets(raw);

    // Drop pronunciation guides whose respelling was lost, such as "(?; 277)".
    decoded = replacePattern(decoded, @"(?<=[\\\\}])\\s*\\(\\s*\\?(?!\\w)[^(){}]*\\)", @"");

    // 2. Clean \...\ headword syllabification / pronunciation spans and immediate phonetic (...) guides.
    if ([decoded rangeOfString:@"\\"].location != NSNotFound) {
        NSMutableString *out = [NSMutableString stringWithCapacity:[decoded length]];
        NSUInteger len = [decoded length];
        NSUInteger i = 0;
        while (i < len) {
            unichar ch = [decoded characterAtIndex:i];
            if (ch == '\\') {
                NSRange closeR = [decoded rangeOfString:@"\\" options:0 range:NSMakeRange(i + 1, len - (i + 1))];
                if (closeR.location != NSNotFound && closeR.location - i <= 84) {
                    NSString *span = [decoded substringWithRange:NSMakeRange(i + 1, closeR.location - (i + 1))];
                    if ([span rangeOfString:@"\n"].location == NSNotFound) {
                        NSString *cleaned = cleanPhoneticInner(span);
                        // Check if this span simply repeats the immediately preceding word identically
                        NSString *prevTrim = [out stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                        NSRange lastSp = [prevTrim rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]
                                                                   options:NSBackwardsSearch];
                        NSString *prevWord = (lastSp.location == NSNotFound) ? prevTrim : [prevTrim substringFromIndex:NSMaxRange(lastSp)];
                        BOOL redundant = ([cleaned length] > 0 && [prevWord caseInsensitiveCompare:cleaned] == NSOrderedSame);
                        if (redundant) {
                            // Trim extra trailing space before redundant span if followed by space
                            if ([out hasSuffix:@" "] && closeR.location + 1 < len &&
                                [decoded characterAtIndex:closeR.location + 1] == ' ') {
                                [out deleteCharactersInRange:NSMakeRange([out length] - 1, 1)];
                            }
                        } else if ([cleaned length] > 0) {
                            [out appendFormat:@"(%@)", cleaned];
                        }
                        i = closeR.location + 1;
                        // If immediately followed by phonetic "(...)", clean * / " inside it too
                        if (i < len && [decoded characterAtIndex:i] == '(') {
                            NSRange pClose = [decoded rangeOfString:@")" options:0 range:NSMakeRange(i + 1, len - (i + 1))];
                            if (pClose.location != NSNotFound && pClose.location - i <= 64) {
                                NSString *pInner = [decoded substringWithRange:NSMakeRange(i + 1, pClose.location - (i + 1))];
                                if ([pInner rangeOfString:@"\n"].location == NSNotFound) {
                                    NSString *pClean = cleanPhoneticInner(pInner);
                                    if ([out hasSuffix:@")"]) [out appendString:@" "];
                                    [out appendFormat:@"(%@)", pClean];
                                    i = pClose.location + 1;
                                }
                            }
                        }
                        continue;
                    }
                }
            }
            [out appendFormat:@"%C", ch];
            i++;
        }
        decoded = out;
    }

    // 3. Remove noisy inline GCIDE source tags, then repair the etymologies.
    // Some entries end with the next entry's headword after the last tag.
    decoded = replacePattern(decoded, @"(\\[1913\\s+Webster\\])[ \\t]+[^\\n.;:{}\\[\\]]{1,40}\\s*\\z", @"$1");
    decoded = replacePattern(decoded,
        @"\\[(?:1913\\s+Webster|Webster\\s+1913(?:\\s+Suppl\\.)?|WordNet\\s+1\\.[56]|PJC|GG)"
        @"(?:\\s*\\+\\s*[A-Za-z0-9.\\s]+)?\\]", @"");
    return cleanEtymologies(decoded);
}

static NSString *cleanCrossRefTarget(NSString *raw) {
    if (![raw length]) return @"";
    NSMutableString *s = [NSMutableString stringWithString:decodeGCIDEBrackets(raw)];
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
    baseFontSize = MAX(1,size);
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

- (NSDictionary *)attrsWithSize:(CGFloat)sz bold:(BOOL)bold color:(NSColor *)color spacingAfter:(CGFloat)after {
    NSMutableParagraphStyle *ps = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [ps setParagraphSpacing:after];
    [ps setLineSpacing:round(sz*0.2)];
    return [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(sz, bold), NSFontAttributeName,
        color, NSForegroundColorAttributeName,
        ps, NSParagraphStyleAttributeName,
        nil];
}

- (NSDictionary *)attrsWithSize:(CGFloat)sz bold:(BOOL)bold hex:(int)hex spacingAfter:(CGFloat)after {
    return [self attrsWithSize:sz bold:bold color:LMColor(hex) spacingAfter:after];
}

- (void)appendText:(NSString *)text attrs:(NSDictionary *)attrs {
    if (![text length]) return;
    NSAttributedString *as = [[[NSAttributedString alloc] initWithString:text attributes:attrs] autorelease];
    [buffer appendAttributedString:as];
}

- (void)writeBigHeadline:(NSString *)aString {
    if (![aString length]) return;
    [self appendText:[aString stringByAppendingString:@"\n"]
               attrs:[self attrsWithSize:baseFontSize + 9.0 bold:YES color:LMColorInk() spacingAfter:6.0]];
}

- (void)writeHeadline:(NSString *)aString {
    if (![aString length]) return;
    [self appendText:[aString stringByAppendingString:@"\n"]
               attrs:[self attrsWithSize:baseFontSize - 1.5 bold:YES color:LMColorAccentText() spacingAfter:6.0]];
}

- (void)writeString:(NSString *)aString link:(id)aClickable {
    if (![aString length]) return;
    NSMutableDictionary *attrs = [NSMutableDictionary dictionaryWithDictionary:
        [self attrsWithSize:baseFontSize bold:NO color:LMColorAccentText() spacingAfter:2.0]];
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
            [linkAttrs setObject:LMColorAccentText() forKey:NSForegroundColorAttributeName];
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
    NSDictionary *bodyAttrs = [self attrsWithSize:baseFontSize bold:NO color:LMColorInk() spacingAfter:4.0];
    [self appendRichText:[aString stringByAppendingString:@"\n"] baseAttrs:bodyAttrs];
}

+ (NSString *)normalizeBodyWhitespace:(NSString *)raw {
    if (![raw length]) return @"";
    NSMutableString *s = [NSMutableString stringWithString:raw];
    [s replaceOccurrencesOfString:@"\r\n" withString:@"\n" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"\r" withString:@"\n" options:0 range:NSMakeRange(0, [s length])];
    NSString *cleaned = cleanGCIDEMarkup(s);
    // Removed tags leave blank lines behind.
    cleaned = replacePattern(cleaned, @"[ \\t]+(?=\\n|$)", @"");
    cleaned = replacePattern(cleaned, @"\\n{3,}", @"\n\n");
    return [cleaned stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSUInteger indentOf(NSString *line) {
    NSUInteger i = 0;
    while (i < [line length] && [line characterAtIndex:i] == ' ') i++;
    return i;
}

// Net count of unclosed brackets, to tell whether a headword line is still open.
static int openBrackets(NSString *s) {
    int depth = 0;
    for (NSUInteger i = 0; i < [s length]; i++) {
        unichar c = [s characterAtIndex:i];
        if (c == '[' || c == '(' || c == '{') depth++;
        else if ((c == ']' || c == ')' || c == '}') && depth > 0) depth--;
    }
    return depth;
}

static NSString *joinWrapped(NSString *a, NSString *b) {
    BOOL hyphen = matchesPattern(a, @"[a-z]-$") && matchesPattern(b, @"^(?!(?:and|or|to)\\b)[a-z]");
    return [NSString stringWithFormat:hyphen ? @"%@%@" : @"%@ %@", a, b];
}

// The source text is hard-wrapped at about 70 columns. Rebuild its paragraphs so they wrap to
// the window. Returns @[text, isQuotation] pairs; verse keeps its own line breaks in the text.
+ (NSArray *)paragraphsFromBody:(NSString *)body {
    NSMutableArray *result = [NSMutableArray array];
    for (NSString *block in [body componentsSeparatedByString:@"\n\n"]) {
        NSMutableArray *paras = [NSMutableArray array];
        NSArray *lines = [block componentsSeparatedByString:@"\n"];
        NSUInteger base = indentOf([lines objectAtIndex:0]);
        BOOL quote = base >= 8;
        BOOL verse = quote;
        for (NSString *line in lines) {
            // Attributions sit far to the right of the quotation.
            if (indentOf(line) < base + 8 && !matchesPattern(line, @"^\\s*[\"'\u201c(\\[]*[A-Z]")) verse = NO;
        }
        BOOL header = base == 0 && [result count] == 0;
        for (NSString *line in lines) {
            NSString *text = replacePattern([line stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceCharacterSet]], @"\\s{2,}", @" ");
            if (![text length]) continue;
            NSString *last = [paras lastObject];
            BOOL fresh = !last;
            if (last && quote) {
                fresh = verse && indentOf(line) < base + 8;
            } else if (last) {
                // Senses are indented less than their wrapped text, which may start with "21. ".
                fresh = indentOf(line) <= 6 && matchesPattern(text,
                    @"^(?:\\d{1,3}[.:]|\\([a-z]\\)|(?:n|v|adj|adv) \\d+:|Syn:|Note:|Usage:) ");
                if (!fresh && header && [paras count] == 1)
                    fresh = openBrackets(last) == 0 && !matchesPattern(last, @"(?:[,;]|\\bpl\\.|\\bor|\\band)$") &&
                            ![text hasPrefix:@"["];
            }
            if (fresh && last && quote)
                [paras replaceObjectAtIndex:0 withObject:[NSString stringWithFormat:@"%@\n%@", last, text]];
            else if (fresh) [paras addObject:text];
            else [paras replaceObjectAtIndex:[paras count] - 1 withObject:joinWrapped(last, text)];
        }
        for (NSString *text in paras)
            [result addObject:[NSArray arrayWithObjects:text, [NSNumber numberWithBool:quote], nil]];
    }
    return result;
}

+ (NSAttributedString *)formatDefinitions:(NSArray *)definitions
                                  forWord:(NSString *)word
                             baseFontSize:(CGFloat)fontSize
                        usingFallbackOnly:(BOOL)fallbackOnly {
    LMDictFormatter *fmt = [[[LMDictFormatter alloc] initWithBaseFontSize:fontSize] autorelease];
    [fmt beginWriting];

    if ([definitions count] == 0) {
        [fmt appendText:[NSString stringWithFormat:@"No definition found for \"%@\".\n\n", word ?: @""]
                  attrs:[fmt attrsWithSize:fontSize + 1.0 bold:YES color:LMColorInk() spacingAfter:8.0]];
        [fmt appendText:@"Try another spelling or choose All Dictionaries.\n"
                  attrs:[fmt attrsWithSize:fontSize - 0.5 bold:NO color:LMColorMuted() spacingAfter:6.0]];
        [fmt endWriting];
        return [fmt attributedString];
    }

    CGFloat titleSize = fontSize * LMTypeTitleSize / LMTypeBodySize;
    NSMutableDictionary *title = [[[fmt attrsWithSize:titleSize bold:YES color:LMColorInk() spacingAfter:0] mutableCopy] autorelease];
    NSFont *face = [NSFont fontWithName:@"DejaVuSerif-Bold" size:titleSize];
    if (face) [title setObject:face forKey:NSFontAttributeName];
    [fmt appendText:[word stringByAppendingString:@"\n"] attrs:title];
    LMPalette pal = LMPaletteCurrent();
    NSDictionary *bodyAttrs = [fmt attrsWithSize:fontSize bold:NO color:LMColorInk() spacingAfter:6.0];
    NSDictionary *mutedAttrs = [fmt attrsWithSize:fontSize - 1.5 bold:NO color:LMColorMuted() spacingAfter:4.0];
    NSDictionary *posAttrs = [fmt attrsWithSize:fontSize - 1.5 bold:YES color:LMColorAccentText() spacingAfter:3.0];
    NSDictionary *quoteAttrs = [fmt attrsWithSize:fontSize - 1.0 bold:NO color:LMRawColor(pal.mutedStrong) spacingAfter:6.0];
    NSDictionary *gapAttrs = [NSDictionary dictionaryWithObject:LMFont(MAX(1,fontSize/3), NO) forKey:NSFontAttributeName];
    NSMutableParagraphStyle *quoteStyle = [[[quoteAttrs objectForKey:NSParagraphStyleAttributeName] mutableCopy] autorelease];
    [quoteStyle setFirstLineHeadIndent:18.0];
    [quoteStyle setHeadIndent:18.0];
    quoteAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        [quoteAttrs objectForKey:NSFontAttributeName], NSFontAttributeName,
        [quoteAttrs objectForKey:NSForegroundColorAttributeName], NSForegroundColorAttributeName,
        quoteStyle, NSParagraphStyleAttributeName, nil];

    for (NSUInteger i = 0; i < [definitions count]; i++) {
        LMDictDefinition *def = [definitions objectAtIndex:i];
        if (i > 0) {
            [fmt appendText:@"\n" attrs:mutedAttrs];
        }

        // Keep multiple senses together under a single source heading.
        if (!i || ![[[definitions objectAtIndex:i-1] dictId] isEqual:[def dictId]]) {
            if (!i) [fmt appendText:@"\n" attrs:gapAttrs];
            [fmt writeHeadline:[def dictName]];
            [fmt appendText:@"\n" attrs:gapAttrs];
        }

        NSString *body = [self normalizeBodyWhitespace:[def rawBody]];
        NSArray *paragraphs = [self paragraphsFromBody:body];
        NSUInteger written = 0;

        for (NSUInteger li = 0; li < [paragraphs count]; li++) {
            NSString *trimmed = [[paragraphs objectAtIndex:li] objectAtIndex:0];
            BOOL quotation = [[[paragraphs objectAtIndex:li] objectAtIndex:1] boolValue];
            // Skip duplicate bare headword on first line of WordNet entries
            if (li == 0 && [trimmed caseInsensitiveCompare:[def headword]] == NSOrderedSame) {
                continue;
            }
            // GNUstep ignores paragraphSpacing, so a short empty line makes the gap.
            if (written++) [fmt appendText:@"\n" attrs:gapAttrs];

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

            if (quotation) {
                [fmt appendRichText:[trimmed stringByAppendingString:@"\n"] baseAttrs:quoteAttrs];
                continue;
            }

            // Synonym lines
            if ([trimmed hasPrefix:@"Syn:"]) {
                [fmt appendText:@"Synonyms: " attrs:posAttrs];
                [fmt appendRichText:[[[trimmed substringFromIndex:4] stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]] stringByAppendingString:@"\n"] baseAttrs:bodyAttrs];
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
    [fmt appendText:summary attrs:[fmt attrsWithSize:fontSize bold:NO color:LMColorMuted() spacingAfter:8.0]];

    [fmt writeHeadline:@"TRY LOOKING UP"];
    for (NSUInteger i = 0; i < [words count]; i++) {
        NSString *w = [words objectAtIndex:i];
        [fmt writeString:w link:[NSString stringWithFormat:@"lumen-dict://%@", w]];
        if (i + 1 < [words count]) {
            [fmt appendText:@"   ·   " attrs:[fmt attrsWithSize:fontSize bold:NO color:LMColorMuted() spacingAfter:4.0]];
        }
    }
    [fmt appendText:@"\n\n" attrs:[fmt attrsWithSize:fontSize bold:NO color:LMColorMuted() spacingAfter:6.0]];

    [fmt appendText:@"Type in the search field to browse live prefix matches, press Return to open a definition, "
                     "click any highlighted cross-reference to jump directly, and star words to save them to Favorites.\n"
              attrs:[fmt attrsWithSize:fontSize - 0.5 bold:NO color:LMColorMuted() spacingAfter:6.0]];

    if (fallbackOnly) {
        NSColor *warnCol = LMIsDark() ? LMRawColor(0xfbbf24) : LMColor(0xb45309);
        [fmt appendText:@"\nRunning with bundled sample glossary. Install Debian dict-wn and dict-gcide for the complete offline corpus.\n"
                  attrs:[fmt attrsWithSize:fontSize - 1.0 bold:YES color:warnCol spacingAfter:4.0]];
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
