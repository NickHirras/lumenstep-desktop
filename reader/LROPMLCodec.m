// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Hardened OPML 1.0 / 2.0 Importer & Exporter
#import "LROPMLCodec.h"
#import "LRFeedParser.h"

@implementation LROPMLSubscription
- (id)initWithTitle:(NSString *)t feedURL:(NSString *)furl siteURL:(NSString *)surl folder:(NSString *)folder {
    self = [super init];
    if (!self) return nil;
    title = [t copy];
    feedURL = [furl copy];
    siteURL = [surl copy];
    folderName = [folder copy];
    return self;
}
- (void)dealloc {
    [title release];
    [feedURL release];
    [siteURL release];
    [folderName release];
    [super dealloc];
}
- (NSString *)title { return title ?: @""; }
- (NSString *)feedURL { return feedURL ?: @""; }
- (NSString *)siteURL { return siteURL ?: @""; }
- (NSString *)folderName { return folderName ?: @"Subscriptions"; }
@end

@interface LROPMLXMLDelegate : NSObject {
    NSMutableArray *subscriptions;
    NSMutableArray *folderStack;
    BOOL sawOpmlRoot;
    BOOL securityAborted;
    NSString *errorMessage;
}
- (NSArray *)subscriptions;
- (BOOL)sawOpmlRoot;
- (NSString *)errorMessage;
@end

@implementation LROPMLXMLDelegate

- (id)init {
    self = [super init];
    if (!self) return nil;
    subscriptions = [[NSMutableArray alloc] init];
    folderStack = [[NSMutableArray alloc] init];
    return self;
}

- (void)dealloc {
    [subscriptions release];
    [folderStack release];
    [errorMessage release];
    [super dealloc];
}

- (NSArray *)subscriptions { return subscriptions; }
- (BOOL)sawOpmlRoot { return sawOpmlRoot; }
- (NSString *)errorMessage { return errorMessage; }

- (void)abortSecurity:(NSXMLParser *)parser reason:(NSString *)reason {
    securityAborted = YES;
    [errorMessage release];
    errorMessage = [reason copy];
    [parser abortParsing];
}

- (void)parser:(NSXMLParser *)parser foundExternalEntityDeclarationWithName:(NSString *)n publicID:(NSString *)p systemID:(NSString *)s {
    (void)n; (void)p; (void)s;
    [self abortSecurity:parser reason:@"Blocked external XML entity in OPML (XXE)"];
}

- (void)parser:(NSXMLParser *)parser foundInternalEntityDeclarationWithName:(NSString *)n value:(NSString *)v {
    (void)n; (void)v;
    [self abortSecurity:parser reason:@"Blocked internal XML entity in OPML"];
}

- (NSData *)parser:(NSXMLParser *)parser resolveExternalEntityName:(NSString *)n systemID:(NSString *)s {
    (void)n; (void)s;
    [self abortSecurity:parser reason:@"Blocked external XML entity resolution in OPML"];
    return nil;
}

- (void)parser:(NSXMLParser *)parser parseErrorOccurred:(NSError *)err {
    (void)parser;
    if (!securityAborted && !errorMessage) {
        errorMessage = [[err localizedDescription] copy] ?: [@"Malformed OPML XML" copy];
    }
}

static NSString *lrAttrCI(NSDictionary *dict, NSString *key) {
    NSString *direct = [dict objectForKey:key];
    if (direct) return direct;
    NSString *low = [key lowercaseString];
    for (NSString *k in dict) {
        if ([[k lowercaseString] isEqualToString:low]) {
            return [dict objectForKey:k];
        }
    }
    return nil;
}

- (void)parser:(NSXMLParser *)parser
didStartElement:(NSString *)elementName
  namespaceURI:(NSString *)namespaceURI
 qualifiedName:(NSString *)qName
    attributes:(NSDictionary *)attributeDict {
    (void)parser; (void)namespaceURI; (void)qName;
    NSString *local = [elementName lowercaseString];
    if ([local isEqualToString:@"opml"]) {
        sawOpmlRoot = YES;
        return;
    }
    if (![local isEqualToString:@"outline"]) return;

    NSString *xmlUrl = [lrAttrCI(attributeDict, @"xmlUrl")
                        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *htmlUrl = [lrAttrCI(attributeDict, @"htmlUrl")
                         stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *title = [lrAttrCI(attributeDict, @"title")
                       stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![title length]) {
        title = [lrAttrCI(attributeDict, @"text")
                 stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    }

    if ([xmlUrl length] > 0) {
        if ([LRStore isSafeWebURL:xmlUrl]) {
            NSString *folder = [folderStack lastObject] ?: @"Imported";
            NSString *safeHtml = [LRStore isSafeWebURL:htmlUrl] ? htmlUrl : @"";
            LROPMLSubscription *sub = [[[LROPMLSubscription alloc] initWithTitle:title
                                                                         feedURL:xmlUrl
                                                                         siteURL:safeHtml
                                                                          folder:folder] autorelease];
            [subscriptions addObject:sub];
        }
        // Push sentinel so didEndElement pops cleanly
        [folderStack addObject:[NSNull null]];
    } else {
        NSString *folderName = [title length] ? title : ([folderStack lastObject] ?: @"Imported");
        if ((id)folderName == [NSNull null]) folderName = @"Imported";
        [folderStack addObject:folderName];
    }
}

- (void)parser:(NSXMLParser *)parser
 didEndElement:(NSString *)elementName
  namespaceURI:(NSString *)namespaceURI
 qualifiedName:(NSString *)qName {
    (void)parser; (void)namespaceURI; (void)qName;
    if ([[elementName lowercaseString] isEqualToString:@"outline"] && [folderStack count] > 0) {
        [folderStack removeLastObject];
    }
}

@end

static NSString *lrXMLEscape(NSString *s) {
    if (![s length]) return @"";
    NSMutableString *out = [NSMutableString stringWithCapacity:[s length] + 16];
    NSUInteger len = [s length];
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = [s characterAtIndex:i];
        switch (c) {
            case '&':  [out appendString:@"&amp;"]; break;
            case '<':  [out appendString:@"&lt;"]; break;
            case '>':  [out appendString:@"&gt;"]; break;
            case '"':  [out appendString:@"&quot;"]; break;
            case '\'': [out appendString:@"&apos;"]; break;
            default:
                if (c >= 0x20 || c == '\t' || c == '\n' || c == '\r') {
                    [out appendFormat:@"%C", c];
                }
                break;
        }
    }
    return out;
}

@implementation LROPMLCodec

+ (NSArray *)parseOPMLData:(NSData *)data error:(NSString **)errorOut {
    if (![LRFeedParser validateSafeXMLData:data error:errorOut]) {
        return nil;
    }

    NSXMLParser *parser = [[[NSXMLParser alloc] initWithData:data] autorelease];
    [parser setShouldProcessNamespaces:NO];
    [parser setShouldResolveExternalEntities:NO];

    LROPMLXMLDelegate *delegate = [[[LROPMLXMLDelegate alloc] init] autorelease];
    [parser setDelegate:(id<NSXMLParserDelegate>)delegate];

    BOOL ok = [parser parse];
    if (!ok || [delegate errorMessage]) {
        if (errorOut) *errorOut = [delegate errorMessage] ?: @"Failed to parse OPML document";
        return nil;
    }
    if (![delegate sawOpmlRoot]) {
        if (errorOut) *errorOut = @"Document is not a valid OPML file";
        return nil;
    }
    return [delegate subscriptions];
}

+ (NSData *)exportOPMLDataForStore:(LRStore *)store title:(NSString *)docTitle {
    NSMutableString *xml = [NSMutableString string];
    [xml appendString:@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"];
    [xml appendString:@"<opml version=\"2.0\">\n"];
    [xml appendString:@"  <head>\n"];
    [xml appendFormat:@"    <title>%@</title>\n", lrXMLEscape([docTitle length] ? docTitle : @"Lumen Reader Subscriptions")];
    [xml appendString:@"  </head>\n"];
    [xml appendString:@"  <body>\n"];

    for (NSString *folder in [store folderNames]) {
        NSArray *folderFeeds = [store feedsInFolder:folder];
        if ([folderFeeds count] == 0) continue;
        NSString *ef = lrXMLEscape(folder);
        [xml appendFormat:@"    <outline text=\"%@\" title=\"%@\">\n", ef, ef];
        for (LRFeed *feed in folderFeeds) {
            NSString *et = lrXMLEscape([feed title]);
            NSString *eu = lrXMLEscape([feed feedURL]);
            NSString *es = lrXMLEscape([feed siteURL]);
            if ([es length] > 0) {
                [xml appendFormat:@"      <outline type=\"rss\" text=\"%@\" title=\"%@\" xmlUrl=\"%@\" htmlUrl=\"%@\"/>\n",
                    et, et, eu, es];
            } else {
                [xml appendFormat:@"      <outline type=\"rss\" text=\"%@\" title=\"%@\" xmlUrl=\"%@\"/>\n",
                    et, et, eu];
            }
        }
        [xml appendString:@"    </outline>\n"];
    }

    [xml appendString:@"  </body>\n"];
    [xml appendString:@"</opml>\n"];
    return [xml dataUsingEncoding:NSUTF8StringEncoding];
}

@end
