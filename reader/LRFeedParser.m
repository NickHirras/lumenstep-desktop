// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Hardened RSS 2.0 / RSS 1.0 (RDF) / Atom 1.0 XML Parser
#import "LRFeedParser.h"
#include <ctype.h>
#include <string.h>
#include <time.h>

static const NSUInteger kLRMaxXMLBytes = 4 * 1024 * 1024; // 4 MiB cap

@implementation LRParsedFeed
- (id)init {
    self = [super init];
    if (!self) return nil;
    articles = [[NSMutableArray alloc] init];
    return self;
}
- (void)dealloc {
    [title release];
    [subtitle release];
    [siteURL release];
    [formatName release];
    [articles release];
    [super dealloc];
}
- (NSString *)title { return title ?: @""; }
- (void)setTitle:(NSString *)t { [title release]; title = [t copy]; }
- (NSString *)subtitle { return subtitle ?: @""; }
- (void)setSubtitle:(NSString *)s { [subtitle release]; subtitle = [s copy]; }
- (NSString *)siteURL { return siteURL ?: @""; }
- (void)setSiteURL:(NSString *)u { [siteURL release]; siteURL = [u copy]; }
- (NSString *)formatName { return formatName ?: @"Unknown"; }
- (void)setFormatName:(NSString *)f { [formatName release]; formatName = [f copy]; }
- (NSMutableArray *)articles { return articles; }
@end

// Decode raw XML bytes to an uppercase ASCII-scanned string to inspect for DTD/ENTITY
static BOOL lrContainsForbiddenXMLDeclaration(NSData *data) {
    NSUInteger len = [data length];
    if (len == 0) return NO;
    const unsigned char *bytes = (const unsigned char *)[data bytes];

    // Convert UTF-16LE/BE or UTF-8 bytes into an ASCII-folded buffer of just ASCII letters & '<!'
    // Skipping any NUL bytes handles UTF-16 BOM tricks as well.
    NSMutableString *ascii = [NSMutableString stringWithCapacity:MIN(len, (NSUInteger)65536)];
    BOOL inCDATA = NO;
    // Scan entire payload for '<!DOCTYPE' or '<!ENTITY' outside CDATA sections
    // Using a lightweight byte-level state machine that handles NUL-padded UTF-16 too.
    unsigned char compact[16];
    NSUInteger compLen = 0;
    BOOL matchingBang = NO;
    for (NSUInteger i = 0; i < len; i++) {
        unsigned char b = bytes[i];
        if (b == 0) continue; // ignore NUL bytes from UTF-16 encodings
        if (inCDATA) {
            if (b == '>' && compLen >= 2 && compact[compLen - 1] == ']' && compact[compLen - 2] == ']') {
                inCDATA = NO;
                compLen = 0;
            } else {
                if (compLen < sizeof(compact)) compact[compLen++] = b;
                else {
                    memmove(compact, compact + 1, sizeof(compact) - 1);
                    compact[sizeof(compact) - 1] = b;
                }
            }
            continue;
        }
        if (b == '<') {
            matchingBang = YES;
            compLen = 1;
            compact[0] = '<';
            continue;
        }
        if (matchingBang) {
            if (compLen < sizeof(compact) - 1) {
                compact[compLen++] = (unsigned char)toupper(b);
                compact[compLen] = '\0';
            }
            if (compLen == 9 && strncmp((const char *)compact, "<![CDATA[", 9) == 0) {
                inCDATA = YES;
                matchingBang = NO;
                compLen = 0;
                continue;
            }
            if (compLen == 9 && strncmp((const char *)compact, "<!DOCTYPE", 9) == 0) {
                return YES;
            }
            if (compLen == 8 && strncmp((const char *)compact, "<!ENTITY", 8) == 0) {
                return YES;
            }
            if (compLen == 9 && strncmp((const char *)compact, "<!ELEMENT", 9) == 0) {
                return YES;
            }
            if (compLen == 9 && strncmp((const char *)compact, "<!ATTLIST", 9) == 0) {
                return YES;
            }
            if (compLen >= 10 || b == '>') {
                matchingBang = NO;
            }
        }
    }
    (void)ascii;
    return NO;
}

static NSString *lrResolveURL(NSString *raw, NSString *baseURL) {
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![trimmed length]) return @"";
    if ([LRStore isSafeWebURL:trimmed]) return trimmed;
    if ([baseURL length]) {
        NSURL *base = [NSURL URLWithString:baseURL];
        if (base) {
            NSURL *resolved = [NSURL URLWithString:trimmed relativeToURL:base];
            NSString *abs = [[resolved absoluteURL] absoluteString];
            if ([LRStore isSafeWebURL:abs]) return abs;
        }
    }
    return @"";
}

// ============================================================================
// Internal NSXMLParser Delegate
// ============================================================================

typedef enum {
    LRFormatUnknown = 0,
    LRFormatRSS2,
    LRFormatRDF,
    LRFormatAtom
} LRFeedFormat;

@interface LRFeedXMLDelegate : NSObject {
    LRParsedFeed *result;
    NSString *baseURL;
    NSString *feedId;
    LRFeedFormat format;
    BOOL inChannel;
    BOOL inItem;
    BOOL inAuthor;
    BOOL securityAborted;
    NSString *securityReason;
    NSString *parseError;

    NSMutableArray *elementStack;
    NSMutableString *currentText;

    // Current item fields
    NSMutableString *itemId;
    NSMutableString *itemTitle;
    NSMutableString *itemLink;
    NSMutableString *itemAuthor;
    NSMutableString *itemSummary;
    NSMutableString *itemContent;
    NSMutableString *itemDateStr;
    NSMutableArray *itemCategories;
    BOOL itemLinkIsAlternate;
}

- (id)initWithBaseURL:(NSString *)base feedId:(NSString *)fid;
- (LRParsedFeed *)result;
- (NSString *)errorMessage;

@end

@implementation LRFeedXMLDelegate

- (id)initWithBaseURL:(NSString *)base feedId:(NSString *)fid {
    self = [super init];
    if (!self) return nil;
    result = [[LRParsedFeed alloc] init];
    baseURL = [base copy];
    feedId = [fid copy];
    elementStack = [[NSMutableArray alloc] init];
    currentText = [[NSMutableString alloc] init];
    return self;
}

- (void)dealloc {
    [result release];
    [baseURL release];
    [feedId release];
    [securityReason release];
    [parseError release];
    [elementStack release];
    [currentText release];
    [itemId release];
    [itemTitle release];
    [itemLink release];
    [itemAuthor release];
    [itemSummary release];
    [itemContent release];
    [itemDateStr release];
    [itemCategories release];
    [super dealloc];
}

- (LRParsedFeed *)result { return result; }
- (NSString *)errorMessage {
    if (securityAborted) return securityReason ?: @"Blocked unsafe XML DTD/entity declaration";
    return parseError;
}

- (void)resetItemBuffers {
    [itemId release]; itemId = [[NSMutableString alloc] init];
    [itemTitle release]; itemTitle = [[NSMutableString alloc] init];
    [itemLink release]; itemLink = [[NSMutableString alloc] init];
    [itemAuthor release]; itemAuthor = [[NSMutableString alloc] init];
    [itemSummary release]; itemSummary = [[NSMutableString alloc] init];
    [itemContent release]; itemContent = [[NSMutableString alloc] init];
    [itemDateStr release]; itemDateStr = [[NSMutableString alloc] init];
    [itemCategories release]; itemCategories = [[NSMutableArray alloc] init];
    itemLinkIsAlternate = NO;
}

- (void)abortSecurity:(NSXMLParser *)parser reason:(NSString *)reason {
    securityAborted = YES;
    [securityReason release];
    securityReason = [reason copy];
    [parser abortParsing];
}

// Defense-in-depth NSXMLParser entity callbacks
- (void)parser:(NSXMLParser *)parser foundExternalEntityDeclarationWithName:(NSString *)name publicID:(NSString *)pub systemID:(NSString *)sys {
    (void)name; (void)pub; (void)sys;
    [self abortSecurity:parser reason:@"Blocked external XML entity declaration (XXE)"];
}

- (void)parser:(NSXMLParser *)parser foundInternalEntityDeclarationWithName:(NSString *)name value:(NSString *)val {
    (void)name; (void)val;
    [self abortSecurity:parser reason:@"Blocked internal XML entity declaration"];
}

- (NSData *)parser:(NSXMLParser *)parser resolveExternalEntityName:(NSString *)name systemID:(NSString *)sys {
    (void)name; (void)sys;
    [self abortSecurity:parser reason:@"Blocked external XML entity resolution (XXE)"];
    return nil;
}

- (void)parser:(NSXMLParser *)parser parseErrorOccurred:(NSError *)err {
    (void)parser;
    if (!securityAborted && !parseError) {
        parseError = [[err localizedDescription] copy] ?: [@"Malformed XML feed" copy];
    }
}

- (void)parser:(NSXMLParser *)parser
didStartElement:(NSString *)elementName
  namespaceURI:(NSString *)namespaceURI
 qualifiedName:(NSString *)qName
    attributes:(NSDictionary *)attributeDict {
    (void)parser;
    NSString *local = [elementName lowercaseString];
    NSString *qn = [qName length] ? [qName lowercaseString] : local;
    NSString *ns = [namespaceURI lowercaseString] ?: @"";

    if ([elementStack count] == 0) {
        if ([local isEqualToString:@"rss"]) {
            format = LRFormatRSS2;
            [result setFormatName:@"RSS 2.0"];
        } else if ([local isEqualToString:@"rdf"]) {
            format = LRFormatRDF;
            [result setFormatName:@"RSS 1.0 / RDF"];
        } else if ([local isEqualToString:@"feed"]) {
            format = LRFormatAtom;
            [result setFormatName:@"Atom 1.0"];
            inChannel = YES;
        }
    }

    [elementStack addObject:qn];
    [currentText setString:@""];

    if ((format == LRFormatRSS2 || format == LRFormatRDF) && [local isEqualToString:@"channel"]) {
        inChannel = YES;
    } else if ((format == LRFormatRSS2 || format == LRFormatRDF) && [local isEqualToString:@"item"]) {
        inItem = YES;
        [self resetItemBuffers];
    } else if (format == LRFormatAtom && [local isEqualToString:@"entry"]) {
        inItem = YES;
        [self resetItemBuffers];
    } else if (inItem && [local isEqualToString:@"author"]) {
        inAuthor = YES;
    }

    // Handle Atom <link href="..." rel="..." /> and <category term="..." />
    if (format == LRFormatAtom && [local isEqualToString:@"link"]) {
        NSString *href = [attributeDict objectForKey:@"href"];
        NSString *rel = [[attributeDict objectForKey:@"rel"] lowercaseString];
        BOOL isAlt = (![rel length] || [rel isEqualToString:@"alternate"]);
        if ([href length]) {
            if (inItem) {
                if (isAlt || (![itemLink length] && !itemLinkIsAlternate)) {
                    [itemLink setString:href];
                    if (isAlt) itemLinkIsAlternate = YES;
                }
            } else if (inChannel && isAlt && ![[result siteURL] length]) {
                [result setSiteURL:lrResolveURL(href, baseURL)];
            }
        }
    } else if (inItem && [local isEqualToString:@"category"]) {
        NSString *term = [attributeDict objectForKey:@"term"] ?: [attributeDict objectForKey:@"label"];
        if ([term length] && ![itemCategories containsObject:term]) {
            [itemCategories addObject:term];
        }
    }
    (void)ns;
}

- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)string {
    (void)parser;
    if ([string length]) [currentText appendString:string];
}

- (void)parser:(NSXMLParser *)parser foundCDATA:(NSData *)CDATABlock {
    (void)parser;
    if (![CDATABlock length]) return;
    NSString *s = [[[NSString alloc] initWithData:CDATABlock encoding:NSUTF8StringEncoding] autorelease];
    if (!s) s = [[[NSString alloc] initWithData:CDATABlock encoding:NSISOLatin1StringEncoding] autorelease];
    if (s) [currentText appendString:s];
}

- (void)parser:(NSXMLParser *)parser
 didEndElement:(NSString *)elementName
  namespaceURI:(NSString *)namespaceURI
 qualifiedName:(NSString *)qName {
    (void)parser;
    NSString *local = [elementName lowercaseString];
    NSString *qn = [qName length] ? [qName lowercaseString] : local;
    NSString *ns = [namespaceURI lowercaseString] ?: @"";
    NSString *text = [currentText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

    if (inItem) {
        if ((format == LRFormatAtom && [local isEqualToString:@"entry"]) ||
            ((format == LRFormatRSS2 || format == LRFormatRDF) && [local isEqualToString:@"item"])) {
            NSString *resolvedLink = lrResolveURL(itemLink, baseURL);
            NSDate *pubDate = [LRFeedParser parseDateString:itemDateStr];
            NSString *htmlBody = [itemContent length] ? itemContent : itemSummary;
            NSString *sumText = [itemSummary length] ? itemSummary : htmlBody;
            LRArticle *art = [[[LRArticle alloc] initWithId:itemId
                                                     feedId:feedId
                                                      title:itemTitle
                                                       link:resolvedLink
                                                     author:itemAuthor
                                                    summary:sumText
                                                contentHTML:htmlBody
                                                publishedAt:pubDate] autorelease];
            if ([itemCategories count] > 0) [art setCategories:itemCategories];
            if (art) [[result articles] addObject:art];
            inItem = NO;
            inAuthor = NO;
        } else if ([local isEqualToString:@"author"]) {
            if (!inAuthor || (![itemAuthor length] && [text length])) {
                if (![itemAuthor length] && [text length]) [itemAuthor setString:text];
            }
            inAuthor = NO;
        } else if (inAuthor && [local isEqualToString:@"name"]) {
            if ([text length]) [itemAuthor setString:text];
        } else if ([local isEqualToString:@"title"] && ![itemTitle length]) {
            [itemTitle setString:text];
        } else if ([local isEqualToString:@"link"] && format != LRFormatAtom) {
            if ([text length] && ![itemLink length]) [itemLink setString:text];
        } else if ([local isEqualToString:@"guid"] || [local isEqualToString:@"id"]) {
            if ([text length]) [itemId setString:text];
        } else if ([local isEqualToString:@"creator"] || [qn isEqualToString:@"dc:creator"]) {
            if ([text length] && ![itemAuthor length]) [itemAuthor setString:text];
        } else if ([local isEqualToString:@"encoded"] || [qn isEqualToString:@"content:encoded"] ||
                   ([local isEqualToString:@"content"] && format == LRFormatAtom)) {
            if ([text length]) [itemContent setString:text];
        } else if ([local isEqualToString:@"description"] || [local isEqualToString:@"summary"]) {
            if ([text length] && ![itemSummary length]) [itemSummary setString:text];
        } else if ([local isEqualToString:@"pubdate"] || [local isEqualToString:@"published"] ||
                   [local isEqualToString:@"updated"] || [local isEqualToString:@"date"] ||
                   [qn isEqualToString:@"dc:date"]) {
            if ([text length] && ![itemDateStr length]) [itemDateStr setString:text];
        } else if ([local isEqualToString:@"category"]) {
            if ([text length] && ![itemCategories containsObject:text]) [itemCategories addObject:text];
        }
    } else if (inChannel) {
        if ((format == LRFormatRSS2 || format == LRFormatRDF) && [local isEqualToString:@"channel"]) {
            inChannel = NO;
        } else if ([local isEqualToString:@"title"] && ![[result title] length]) {
            [result setTitle:text];
        } else if (([local isEqualToString:@"description"] || [local isEqualToString:@"subtitle"] || [local isEqualToString:@"tagline"]) &&
                   ![[result subtitle] length]) {
            [result setSubtitle:text];
        } else if ([local isEqualToString:@"link"] && format != LRFormatAtom && ![[result siteURL] length]) {
            [result setSiteURL:lrResolveURL(text, baseURL)];
        }
    }

    (void)ns;
    if ([elementStack count] > 0) [elementStack removeLastObject];
    [currentText setString:@""];
}

@end

// ============================================================================
// LRFeedParser
// ============================================================================

@implementation LRFeedParser

+ (BOOL)validateSafeXMLData:(NSData *)data error:(NSString **)errorOut {
    if (![data length]) {
        if (errorOut) *errorOut = @"Empty XML payload";
        return NO;
    }
    if ([data length] > kLRMaxXMLBytes) {
        if (errorOut) *errorOut = @"XML payload exceeds 4 MiB safety limit";
        return NO;
    }
    if (lrContainsForbiddenXMLDeclaration(data)) {
        if (errorOut) *errorOut = @"Rejected XML containing DOCTYPE or ENTITY declaration (XXE protection)";
        return NO;
    }
    return YES;
}

static int lrMonthFromAbbrev(const char *m) {
    static const char *months[] = {
        "JAN","FEB","MAR","APR","MAY","JUN",
        "JUL","AUG","SEP","OCT","NOV","DEC"
    };
    char up[4] = {0};
    for (int i = 0; i < 3 && m[i]; i++) up[i] = (char)toupper((unsigned char)m[i]);
    for (int i = 0; i < 12; i++) {
        if (strcmp(up, months[i]) == 0) return i + 1;
    }
    return 0;
}

+ (NSDate *)parseDateString:(NSString *)raw {
    NSString *s = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![s length]) return [NSDate date];
    const char *cs = [s UTF8String];
    if (!cs) return [NSDate date];

    // 1. ISO-8601 / RFC-3339: YYYY-MM-DD[T| ]HH:MM[:SS][.fff][Z|+HH:MM|-HH:MM]
    int Y = 0, M = 0, D = 0, h = 0, m = 0, sec = 0;
    int matched = sscanf(cs, "%4d-%2d-%2d%*1[Tt ]%2d:%2d:%2d", &Y, &M, &D, &h, &m, &sec);
    if (matched >= 3 && Y >= 1970 && Y <= 2100 && M >= 1 && M <= 12 && D >= 1 && D <= 31) {
        struct tm tmv;
        memset(&tmv, 0, sizeof(tmv));
        tmv.tm_year = Y - 1900;
        tmv.tm_mon = M - 1;
        tmv.tm_mday = D;
        tmv.tm_hour = h;
        tmv.tm_min = m;
        tmv.tm_sec = sec;
        time_t epoch = timegm(&tmv);
        // Check timezone offset after time part
        const char *tz = strpbrk(cs + 10, "+-Zz");
        if (tz && (*tz == '+' || *tz == '-')) {
            int tzh = 0, tzm = 0;
            if (sscanf(tz + 1, "%2d:%2d", &tzh, &tzm) >= 1 || sscanf(tz + 1, "%2d%2d", &tzh, &tzm) >= 1) {
                int offsetSec = (tzh * 3600) + (tzm * 60);
                if (*tz == '+') epoch -= offsetSec;
                else epoch += offsetSec;
            }
        }
        if (epoch > 0) return [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)epoch];
    }

    // 2. RFC-822 / RFC-2822: [Mon, ]14 Dec 2026 18:30:00 +0000
    const char *p = strchr(cs, ',');
    p = p ? (p + 1) : cs;
    while (*p && isspace((unsigned char)*p)) p++;
    char monStr[16] = {0};
    char tzStr[16] = {0};
    int r = sscanf(p, "%d %15s %d %d:%d:%d %15s", &D, monStr, &Y, &h, &m, &sec, tzStr);
    if (r >= 3) {
        int mo = lrMonthFromAbbrev(monStr);
        if (Y < 100) Y += (Y >= 70 ? 1900 : 2000);
        if (mo >= 1 && mo <= 12 && Y >= 1970 && Y <= 2100 && D >= 1 && D <= 31) {
            struct tm tmv;
            memset(&tmv, 0, sizeof(tmv));
            tmv.tm_year = Y - 1900;
            tmv.tm_mon = mo - 1;
            tmv.tm_mday = D;
            tmv.tm_hour = (r >= 4) ? h : 0;
            tmv.tm_min = (r >= 5) ? m : 0;
            tmv.tm_sec = (r >= 6) ? sec : 0;
            time_t epoch = timegm(&tmv);
            if (r >= 7 && (tzStr[0] == '+' || tzStr[0] == '-')) {
                int tzh = 0, tzm = 0;
                if (sscanf(tzStr + 1, "%2d%2d", &tzh, &tzm) >= 1) {
                    int offsetSec = (tzh * 3600) + (tzm * 60);
                    if (tzStr[0] == '+') epoch -= offsetSec;
                    else epoch += offsetSec;
                }
            }
            if (epoch > 0) return [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)epoch];
        }
    }

    return [NSDate date];
}

+ (LRParsedFeed *)parseData:(NSData *)data
                    baseURL:(NSString *)baseURL
                     feedId:(NSString *)feedId
                      error:(NSString **)errorOut {
    if (![self validateSafeXMLData:data error:errorOut]) {
        return nil;
    }

    NSXMLParser *parser = [[[NSXMLParser alloc] initWithData:data] autorelease];
    [parser setShouldProcessNamespaces:YES];
    [parser setShouldReportNamespacePrefixes:YES];
    [parser setShouldResolveExternalEntities:NO];

    LRFeedXMLDelegate *delegate = [[[LRFeedXMLDelegate alloc] initWithBaseURL:baseURL feedId:feedId] autorelease];
    [parser setDelegate:(id<NSXMLParserDelegate>)delegate];

    BOOL ok = [parser parse];
    if (!ok || [delegate errorMessage]) {
        if (errorOut) *errorOut = [delegate errorMessage] ?: @"Failed to parse RSS/Atom XML";
        return nil;
    }

    LRParsedFeed *parsed = [delegate result];
    if ([[parsed formatName] isEqualToString:@"Unknown"]) {
        if (errorOut) *errorOut = @"Unrecognized feed format (expected RSS 2.0, RSS 1.0/RDF, or Atom 1.0)";
        return nil;
    }
    return parsed;
}

@end
