// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Hardened RSS 2.0 / RSS 1.0 (RDF) / Atom 1.0 XML Parser
#import "LRFeedParser.h"
#import "LRHTMLRenderer.h"
#include <ctype.h>
#include <string.h>
#include <time.h>

static const NSUInteger kLRMaxXMLBytes = 16 * 1024 * 1024; // 16 MiB cap

static NSString *const kLRUnsafeFeed = @"This feed asks for something Reader does not do for safety, so it was not loaded. Look for another feed on the site.";
static NSString *const kLRDamagedFeed = @"This feed is damaged and could not be read. Try again later.";
static NSString *const kLRNoFeed = @"This address is not a feed. Look for “RSS” or “Atom” on the site and copy that address.";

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

static NSString *lrEscape(NSString *text) {
    text = [text stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"];
    text = [text stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"];
    text = [text stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"];
    return [text stringByReplacingOccurrencesOfString:@"\"" withString:@"&quot;"];
}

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
    // While the text of an article is read, elements inside it are its markup.
    NSUInteger bodyLevel, sourceLevel;
    BOOL bodyIsTitle, bodyIsXHTML;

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
- (BOOL)isUnsafe;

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
- (BOOL)isUnsafe { return securityAborted; }
- (NSString *)errorMessage {
    if (securityAborted) return securityReason ?: kLRUnsafeFeed;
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
    [self abortSecurity:parser reason:kLRUnsafeFeed];
}

- (void)parser:(NSXMLParser *)parser foundInternalEntityDeclarationWithName:(NSString *)name value:(NSString *)val {
    (void)name; (void)val;
    [self abortSecurity:parser reason:kLRUnsafeFeed];
}

- (NSData *)parser:(NSXMLParser *)parser resolveExternalEntityName:(NSString *)name systemID:(NSString *)sys {
    (void)name; (void)sys;
    [self abortSecurity:parser reason:kLRUnsafeFeed];
    return nil;
}

- (void)parser:(NSXMLParser *)parser parseErrorOccurred:(NSError *)err {
    (void)parser;
    if (!securityAborted && !parseError) {
        (void)err;
        parseError = [kLRDamagedFeed copy];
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

    if (sourceLevel) { [elementStack addObject:qn]; return; }
    if (bodyLevel) {
        [elementStack addObject:qn];
        if (bodyIsTitle) return;
        [currentText appendFormat:@"<%@", local];
        for (NSString *name in [NSArray arrayWithObjects:@"href", @"alt", nil]) {
            NSString *value = [attributeDict objectForKey:name];
            if (value) [currentText appendFormat:@" %@=\"%@\"", name, lrEscape(value)];
        }
        [currentText appendString:@">"];
        return;
    }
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
    // An entry taken from another feed carries that feed's own name and number.
    if (inItem && [local isEqualToString:@"source"]) { sourceLevel = [elementStack count]; return; }
    bodyIsTitle = [local isEqualToString:@"title"];
    if (inItem && ![qn hasPrefix:@"media:"] && (bodyIsTitle || [local isEqualToString:@"content"] ||
        [local isEqualToString:@"encoded"] || [local isEqualToString:@"summary"] || [local isEqualToString:@"description"])) {
        bodyLevel = [elementStack count];
        bodyIsXHTML = [[[attributeDict objectForKey:@"type"] lowercaseString] isEqualToString:@"xhtml"];
    }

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
}

- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)string {
    (void)parser;
    if (![string length] || sourceLevel) return;
    [currentText appendString:bodyLevel && bodyIsXHTML && !bodyIsTitle ? lrEscape(string) : string];
}

- (void)parser:(NSXMLParser *)parser foundCDATA:(NSData *)CDATABlock {
    (void)parser;
    if (![CDATABlock length] || sourceLevel) return;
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
    NSUInteger level = [elementStack count];
    if (sourceLevel || (bodyLevel && level > bodyLevel)) {
        if (bodyLevel && !bodyIsTitle) [currentText appendFormat:@"</%@>", local];
        if (level) [elementStack removeLastObject];
        if (sourceLevel == level) { sourceLevel = 0; [currentText setString:@""]; }
        return;
    }
    bodyLevel = 0;
    NSString *text = [currentText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

    if (inItem) {
        if ((format == LRFormatAtom && [local isEqualToString:@"entry"]) ||
            ((format == LRFormatRSS2 || format == LRFormatRDF) && [local isEqualToString:@"item"])) {
            NSString *resolvedLink = lrResolveURL(itemLink, baseURL);
            NSDate *pubDate = [LRFeedParser dateFromString:itemDateStr];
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
        if (errorOut) *errorOut = kLRNoFeed;
        return NO;
    }
    if ([data length] > kLRMaxXMLBytes) {
        if (errorOut) *errorOut = @"This feed is too large for Reader.";
        return NO;
    }
    if (lrContainsForbiddenXMLDeclaration(data)) {
        if (errorOut) *errorOut = kLRUnsafeFeed;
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

// "+05:30", "+0530", "-08", "Z", "GMT" or "PDT", in seconds east.
static int lrZoneOffset(const char *zone) {
    while (*zone == ' ') zone++;
    if (*zone == '+' || *zone == '-') {
        int digits[4] = {0}, count = 0;
        for (const char *p = zone + 1; *p && count < 4; p++) {
            if (*p == ':') continue;
            if (!isdigit((unsigned char)*p)) break;
            digits[count++] = *p - '0';
        }
        if (count < 2) return 0;
        int seconds = (digits[0] * 10 + digits[1]) * 3600 + (count == 4 ? (digits[2] * 10 + digits[3]) * 60 : 0);
        return *zone == '-' ? -seconds : seconds;
    }
    static const struct { const char *name; int hours; } zones[] = {
        {"EST",-5},{"EDT",-4},{"CST",-6},{"CDT",-5},{"MST",-7},{"MDT",-6},{"PST",-8},{"PDT",-7},{"BST",1},{"CET",1},{"CEST",2}};
    for (size_t i = 0; i < sizeof(zones) / sizeof(*zones); i++)
        if (!strncasecmp(zone, zones[i].name, strlen(zones[i].name))) return zones[i].hours * 3600;
    return 0;
}

static NSDate *lrDate(int Y, int M, int D, int h, int m, int s, int offset) {
    if (Y < 1970 || Y > 2100 || M < 1 || M > 12 || D < 1 || D > 31 ||
        h < 0 || h > 24 || m < 0 || m > 59 || s < 0 || s > 60) return nil;
    struct tm date = { .tm_year = Y - 1900, .tm_mon = M - 1, .tm_mday = D, .tm_hour = h, .tm_min = m, .tm_sec = s };
    time_t when = timegm(&date) - offset;
    return when > 0 ? [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)when] : nil;
}

// nil when the feed gives no date that can be read.
+ (NSDate *)dateFromString:(NSString *)raw {
    const char *text = [[raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] UTF8String];
    if (!text || !*text) return nil;
    int Y = 0, M = 0, D = 0, h = 0, m = 0, s = 0, used = 0;

    // 2026-12-14T18:30:00.5+01:00
    if (sscanf(text, "%4d-%2d-%2d%n", &Y, &M, &D, &used) == 3 && used) {
        const char *p = text + used;
        if (*p == 'T' || *p == 't' || *p == ' ') {
            used = 0;
            if (sscanf(p + 1, "%2d:%2d%n", &h, &m, &used) == 2 && used) {
                p += 1 + used;
                if (*p == ':' && sscanf(p, ":%2d%n", &s, &used) == 1) p += used;
                if (*p == '.') for (p++; isdigit((unsigned char)*p); p++) {}
            }
        }
        return lrDate(Y, M, D, h, m, s, lrZoneOffset(p));
    }

    // Mon, 14 Dec 2026 18:30:00 +0000
    const char *p = strchr(text, ',');
    p = p ? p + 1 : text;
    char month[16] = {0};
    used = 0;
    if (sscanf(p, " %2d%*1[ -]%15[A-Za-z]%*1[ -]%4d%n", &D, month, &Y, &used) != 3 || !used) {
        // Mon Dec 14 18:30:00 2026
        if (sscanf(text, "%*3s %15[A-Za-z] %2d %2d:%2d:%2d %4d", month, &D, &h, &m, &s, &Y) != 6) return nil;
        return lrDate(Y, lrMonthFromAbbrev(month), D, h, m, s, 0);
    }
    if (Y < 100) Y += Y >= 70 ? 1900 : 2000;
    p += used;
    used = 0;
    if (sscanf(p, " %2d:%2d%n", &h, &m, &used) == 2 && used) {
        p += used;
        if (*p == ':' && sscanf(p, ":%2d%n", &s, &used) == 1) p += used;
    }
    return lrDate(Y, lrMonthFromAbbrev(month), D, h, m, s, lrZoneOffset(p));
}

+ (NSDate *)parseDateString:(NSString *)raw {
    return [self dateFromString:raw] ?: [NSDate date];
}

+ (LRFeedXMLDelegate *)readData:(NSData *)data baseURL:(NSString *)baseURL feedId:(NSString *)feedId {
    NSXMLParser *parser = [[[NSXMLParser alloc] initWithData:data] autorelease];
    [parser setShouldProcessNamespaces:YES];
    [parser setShouldReportNamespacePrefixes:YES];
    [parser setShouldResolveExternalEntities:NO];
    LRFeedXMLDelegate *delegate = [[[LRFeedXMLDelegate alloc] initWithBaseURL:baseURL feedId:feedId] autorelease];
    [parser setDelegate:(id<NSXMLParserDelegate>)delegate];
    if (![parser parse] && ![delegate errorMessage]) [delegate parser:parser parseErrorOccurred:nil];
    return delegate;
}

// The mistakes that feeds make most: letters that are not in the encoding they
// name, control characters, a blank line in front, and "&" or "&nbsp;" as in HTML.
// nil when there is nothing to put right.
+ (NSData *)repairedData:(NSData *)data {
    if ([data length] < 2) return nil;
    const unsigned char *bytes = [data bytes];
    if (!bytes[0] || !bytes[1] || bytes[0] >= 0xFE) return nil; // UTF-16
    NSString *text = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    if (!text) {
        NSString *head = [[[NSString alloc] initWithBytes:bytes length:MIN([data length], (NSUInteger)200)
                                                 encoding:NSISOLatin1StringEncoding] autorelease];
        NSRange named = [head rangeOfString:@"encoding=" options:NSCaseInsensitiveSearch];
        if (named.location != NSNotFound &&
            [head rangeOfString:@"utf-8" options:NSCaseInsensitiveSearch].location == NSNotFound) return nil;
        text = [[[NSString alloc] initWithData:data encoding:NSWindowsCP1252StringEncoding] autorelease]
            ?: [[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] autorelease];
    }
    NSMutableString *fixed = [NSMutableString stringWithCapacity:[text length] + 64];
    NSUInteger length = [text length], at = 0;
    while (at < length && [text characterAtIndex:at] != '<') at++;
    NSMutableCharacterSet *stops = [[[NSMutableCharacterSet alloc] init] autorelease];
    [stops addCharactersInString:@"&"];
    [stops addCharactersInRange:NSMakeRange(0, 9)];
    [stops addCharactersInRange:NSMakeRange(11, 2)];
    [stops addCharactersInRange:NSMakeRange(14, 18)];
    static NSString *const plain[] = { @"&amp;", @"&lt;", @"&gt;", @"&quot;", @"&apos;", @"&#" };
    while (at < length) {
        NSRange stop = [text rangeOfCharacterFromSet:stops options:NSLiteralSearch range:NSMakeRange(at, length - at)];
        NSUInteger end = stop.location == NSNotFound ? length : stop.location;
        [fixed appendString:[text substringWithRange:NSMakeRange(at, end - at)]];
        at = end;
        if (at == length) break;
        if ([text characterAtIndex:at] != '&') { at++; continue; }
        NSString *next = [text substringWithRange:NSMakeRange(at, MIN((NSUInteger)12, length - at))];
        BOOL fine = NO;
        for (size_t i = 0; i < sizeof(plain) / sizeof(*plain); i++) fine |= [next hasPrefix:plain[i]];
        NSRange semi = [next rangeOfString:@";"];
        NSString *name = !fine && semi.location != NSNotFound ? [next substringToIndex:NSMaxRange(semi)] : nil;
        NSString *letter = name ? [LRHTMLRenderer decodeEntities:name] : nil;
        if (letter && ![letter isEqualToString:name]) {
            [fixed appendString:lrEscape(letter)];
            at += [name length];
        } else {
            [fixed appendString:fine ? @"&" : @"&amp;"];
            at++;
        }
    }
    NSData *result = [fixed dataUsingEncoding:NSUTF8StringEncoding];
    return [result isEqualToData:data] ? nil : result;
}

+ (LRParsedFeed *)parseData:(NSData *)data
                    baseURL:(NSString *)baseURL
                     feedId:(NSString *)feedId
                      error:(NSString **)errorOut {
    if (![self validateSafeXMLData:data error:errorOut]) return nil;
    LRFeedXMLDelegate *read = [self readData:data baseURL:baseURL feedId:feedId];
    if ([read errorMessage] && ![read isUnsafe]) {
        NSData *repaired = [self repairedData:data];
        LRFeedXMLDelegate *again = repaired && [self validateSafeXMLData:repaired error:NULL]
            ? [self readData:repaired baseURL:baseURL feedId:feedId] : nil;
        if (again && ![again isUnsafe] && (![again errorMessage] ||
            [[[again result] articles] count] > [[[read result] articles] count])) read = again;
    }
    LRParsedFeed *parsed = [read result];
    BOOL known = ![[parsed formatName] isEqualToString:@"Unknown"];
    // Articles before the damaged place are whole, and better than none.
    if ([read isUnsafe] || !known || ([read errorMessage] && ![[parsed articles] count])) {
        if (errorOut) *errorOut = [read isUnsafe] ? [read errorMessage] : known ? kLRDamagedFeed : kLRNoFeed;
        return nil;
    }
    return parsed;
}

@end
