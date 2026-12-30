// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Automated Unit, Security, OPML, Persistence & Async Fetch Test Suite
#import <AppKit/AppKit.h>
#import "LRModels.h"
#import "LRFeedParser.h"
#import "LRHTMLRenderer.h"
#import "LROPMLCodec.h"
#import "LRFeedFetcher.h"
#import "LRDiscovery.h"
#include <stdio.h>
#include <stdlib.h>

static int gPassed = 0;
static int gFailed = 0;

static void check(BOOL cond, NSString *name) {
    if (cond) {
        gPassed++;
        printf("PASS %s\n", [name UTF8String]);
    } else {
        gFailed++;
        fprintf(stderr, "FAIL %s\n", [name UTF8String]);
    }
}

// The first of these faces that is installed.
static NSString *firstFace(NSString *first, NSString *second, NSString *last) {
    if ([NSFont fontWithName:first size:15]) return first;
    return second && [NSFont fontWithName:second size:15] ? second : last;
}

static LRParsedFeed *parsed(NSString *xml, NSStringEncoding encoding, NSString **error) {
    return [LRFeedParser parseData:[xml dataUsingEncoding:encoding] baseURL:@"https://example.org/" feedId:@"f" error:error];
}
static double epoch(NSString *date) { return [[LRFeedParser dateFromString:date] timeIntervalSince1970]; }

// What people and programs really write. None of it may lose the text after it.
static void checkBrokenFeeds(void) {
    NSString *shown = nil;
    NSArray *kept = [NSArray arrayWithObjects:
        @"if a < b then REST", @"5 <6 and more REST", @"a <- b REST", @"I <3 this. REST", @"<p title=\"open>text</p>REST",
        @"<!-- never closed <p>REST</p>", @"<input type=\"checkbox\"> done REST", @"<embed src=\"x\">REST",
        @"<form><p>REST", @"<svg><p>REST", @"<script>if (a < b) x = '</p>';</script>REST", @"x <y REST", @"<p>REST<a hr", nil];
    for (NSString *html in kept) {
        shown = [[LRHTMLRenderer attributedStringFromHTML:html fontSize:14 useSerif:NO theme:LRThemeLight] string];
        check([shown rangeOfString:@"REST"].location != NSNotFound && [[LRHTMLRenderer plainTextFromHTML:html] rangeOfString:@"REST"].location != NSNotFound,
              [@"Text after a mistake is shown: " stringByAppendingString:html]);
    }
    check([[LRHTMLRenderer plainTextFromHTML:@"if a < b &amp; c"] isEqual:@"if a < b & c"], @"A less-than sign is shown as one");
    shown = [[LRHTMLRenderer attributedStringFromHTML:@"<table><tr><td>A</td><td>1</td></tr><tr><td>B</td></tr></table>" fontSize:14 useSerif:NO theme:LRThemeLight] string];
    check([shown isEqual:@"A   1\nB"], @"Table cells do not run together");
    check([[LRHTMLRenderer plainTextFromHTML:@"\u0120abc \u2028x<p>\u4e20</p>"] rangeOfString:@"\u0120"].location == 0, @"Letters are not taken for spaces");

    NSMutableString *hostile = [NSMutableString string];
    for (int i = 0; i < 40000; i++) [hostile appendString:@"<a \"<!--<form><b x='"];
    NSDate *start = [NSDate date];
    [LRHTMLRenderer plainTextFromHTML:hostile];
    [LRHTMLRenderer attributedStringFromHTML:hostile fontSize:14 useSerif:NO theme:LRThemeLight];
    double took = -[start timeIntervalSinceNow];
    printf("Hostile markup of %lu letters: %.0f ms\n", (unsigned long)[hostile length], took * 1000);
    check(took < 2, @"Hostile markup is read in time");

    LRParsedFeed *feed = parsed(@"<feed xmlns='http://www.w3.org/2005/Atom'><title>P</title>"
        "<entry><id>one</id><title type='xhtml'><div xmlns='http://www.w3.org/1999/xhtml'>Hello <b>you</b></div></title>"
        "<content type='xhtml'><div xmlns='http://www.w3.org/1999/xhtml'><p>First &lt;b&gt;</p><p>See <a href='https://example.org/x?a=1&amp;b=2'>this</a></p></div></content>"
        "<source><id>planet</id><title>Elsewhere</title><updated>2001-01-01T00:00:00Z</updated></source></entry>"
        "<entry><id>two</id><title>Second</title><source><id>planet</id></source></entry></feed>", NSUTF8StringEncoding, NULL);
    LRArticle *first = [[feed articles] firstObject], *second = [[feed articles] lastObject];
    check([[feed articles] count] == 2 && [[first articleId] isEqual:@"one"] && [[second articleId] isEqual:@"two"], @"Entries of a planet feed stay apart");
    check([[first title] isEqual:@"Hello you"] && [[first plainText] isEqual:@"First <b> See this"], @"Atom XHTML content is kept");
    check([[first contentHTML] rangeOfString:@"href=\"https://example.org/x?a=1&amp;b=2\""].location != NSNotFound, @"Atom XHTML links are kept");

    NSString *head = @"<rss version='2.0'><channel><title>T</title>", *foot = @"</channel></rss>";
    feed = parsed([NSString stringWithFormat:@"\n %@<item><title>A &nbsp;&amp; B & C</title><guid>1</guid></item>\v<item><title>Caf\u00e9 \u201cx\u201d</title><guid>2</guid></item>%@", head, foot], NSWindowsCP1252StringEncoding, NULL);
    check([[feed articles] count] == 2 && [[[[feed articles] lastObject] title] isEqual:@"Caf\u00e9 \u201cx\u201d"] &&
          [[[[feed articles] firstObject] title] isEqual:@"A \u00a0& B & C"], @"Usual mistakes in a feed are put right");
    feed = parsed([NSString stringWithFormat:@"%@<item><title>Whole</title><guid>1</guid></item><item><title>Cut", head], NSUTF8StringEncoding, NULL);
    check([[feed articles] count] == 1, @"Articles before the damaged place are kept");
    NSString *error = nil;
    check(!parsed(@"<opml/>", NSUTF8StringEncoding, &error) && [error rangeOfString:@"copy that address"].location != NSNotFound, @"Something else than a feed says what to do");

    LRFeed *undated = [[[LRFeed alloc] initWithId:@"f" title:@"T" feedURL:@"https://example.org/f" folderName:nil] autorelease];
    NSString *plain = [NSString stringWithFormat:@"%@<item><title>No date</title><guid>1</guid></item>%@", head, foot];
    [undated mergeArticles:[parsed(plain, NSUTF8StringEncoding, NULL) articles]];
    NSDate *seen = [[[[[undated articles] firstObject] publishedAt] retain] autorelease];
    [NSThread sleepForTimeInterval:.02];
    [undated mergeArticles:[parsed(plain, NSUTF8StringEncoding, NULL) articles]];
    check([[undated articles] count] == 1 && [[[[undated articles] firstObject] publishedAt] isEqual:seen], @"An article without a date keeps the day it was first seen");

    check(epoch(@"2026-12-14T18:30:00.25+0530") == epoch(@"2026-12-14T13:00:00Z") && epoch(@"2026-12-14T13:00:00Z") == 1797253200, @"ISO dates");
    check(epoch(@"Mon, 14 Dec 2026 08:00 EST") == 1797253200 && epoch(@"14 Dec 26 13:00:00 GMT") == 1797253200, @"Mail dates and named zones");
    check(epoch(@"2026-1-2") == 1767312000 && ![LRFeedParser dateFromString:@"soon"] && ![LRFeedParser dateFromString:@"2026-99-99"], @"Short and wrong dates");

    check([[LRStore webURLFromTyped:@" example.org/feed "] isEqual:@"https://example.org/feed"] &&
          [[LRStore webURLFromTyped:@"feed://example.org/x"] isEqual:@"https://example.org/x"] &&
          [[LRStore webURLFromTyped:@"feed:http://example.org/x"] isEqual:@"http://example.org/x"], @"Addresses are taken as people type them");
    for (NSString *no in [NSArray arrayWithObjects:@"bad", @"file:///etc/passwd", @"javascript:alert(1)", @"file:/a.b", @"", @"a b.c", @"user:pw@example.org", nil])
        check(![LRStore webURLFromTyped:no], [@"Not a web address: " stringByAppendingString:no]);
}

@interface LRTestAsyncCollector : NSObject <LRFeedFetcherDelegate> {
    NSMutableArray *results;
}
- (NSArray *)results;
@end

#import "workflow-tests.inc"
#import "summary-tests.inc"

@interface LRTestDiscoveryCollector : NSObject <LRDiscoveryServiceDelegate> {
    NSMutableArray *events;
}
- (NSArray *)events;
@end

@implementation LRTestDiscoveryCollector
- (id)init {
    self = [super init];
    if (self) events = [[NSMutableArray alloc] init];
    return self;
}
- (void)dealloc { [events release]; [super dealloc]; }
- (NSArray *)events { return events; }
- (void)discoveryService:(LRDiscoveryService *)service
         didFinishSearch:(NSUInteger)token
                   query:(NSString *)query
                 results:(NSArray *)results
              statusNote:(NSString *)note
                 isError:(BOOL)isError {
    (void)service;
    [events addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithUnsignedInteger:token], @"token",
        query ?: @"", @"query",
        results ?: [NSArray array], @"results",
        note ?: @"", @"note",
        [NSNumber numberWithBool:isError], @"isError",
        nil]];
}
@end

static void checkDiscoveryAndCatalog(NSString *httpBase) {
    // 1. Curated catalog integrity & offline search
    [LRStarterCatalog setCatalogPathOverride:@"reader/Resources/StarterCatalog.json"];
    LRStarterCatalog *cat = [LRStarterCatalog sharedCatalog];
    check([[cat categories] count] >= 12, @"StarterCatalog has 12+ curated categories");
    check([[cat allFeeds] count] >= 40, @"StarterCatalog has 40+ curated feeds");
    check([[cat essentialFeeds] count] == 8, @"StarterCatalog has 8 essential starter feeds");
    NSMutableSet *seenIds = [NSMutableSet set];
    NSMutableSet *seenURLs = [NSMutableSet set];
    BOOL allSafe = YES, allUnique = YES;
    for (LRDiscoveredFeed *df in [cat allFeeds]) {
        if (![LRStore isSafeWebURL:[df feedURL]]) allSafe = NO;
        if ([df siteURL] && ![LRStore isSafeWebURL:[df siteURL]]) allSafe = NO;
        if ([seenURLs containsObject:[df feedURL]]) allUnique = NO;
        [seenURLs addObject:[df feedURL]];
        if ([df feedId]) {
            if ([seenIds containsObject:[df feedId]]) allUnique = NO;
            [seenIds addObject:[df feedId]];
        }
    }
    check(allSafe && allUnique, @"StarterCatalog URLs are all safe HTTPS and unique");
    NSArray *linuxHits = [cat searchLocalFeeds:@"kernel"];
    check([linuxHits count] >= 1, @"StarterCatalog local search finds Linux kernel feeds offline");

    // 2. RFC 3986 encoding
    check([LRPercentEncodeQueryComponent(@"C++ & Wayland #1") isEqualToString:@"C%2B%2B%20%26%20Wayland%20%231"],
          @"RFC 3986 query encoder escapes reserved characters cleanly");

    // 3. Platform URL candidate resolution
    NSArray *sub = [LRFeedFetcher platformCandidateURLsForURL:@"https://example.substack.com"];
    check([sub count] == 1 && [[sub objectAtIndex:0] isEqualToString:@"https://example.substack.com/feed"],
          @"Substack platform resolver appends /feed");
    NSArray *yt = [LRFeedFetcher platformCandidateURLsForURL:@"https://www.youtube.com/channel/UC1234567890abcdef"];
    check([yt count] == 1 && [[yt objectAtIndex:0] isEqualToString:@"https://www.youtube.com/feeds/videos.xml?channel_id=UC1234567890abcdef"],
          @"YouTube channel resolver builds videos.xml feed URL");
    NSArray *bsky = [LRFeedFetcher platformCandidateURLsForURL:@"https://bsky.app/profile/lumenstep.org"];
    check([bsky count] == 1 && [[bsky objectAtIndex:0] isEqualToString:@"https://bsky.app/profile/lumenstep.org/rss"],
          @"Bluesky profile resolver appends /rss");
    NSArray *masto = [LRFeedFetcher platformCandidateURLsForURL:@"https://mastodon.social/@gargron"];
    check([masto count] == 1 && [[masto objectAtIndex:0] isEqualToString:@"https://mastodon.social/@gargron.rss"],
          @"Mastodon resolver appends .rss");
    NSArray *gh = [LRFeedFetcher platformCandidateURLsForURL:@"https://github.com/gnustep/libs-gui"];
    check([gh count] == 2 && [[gh objectAtIndex:0] isEqualToString:@"https://github.com/gnustep/libs-gui/releases.atom"] &&
          [[gh objectAtIndex:1] isEqualToString:@"https://github.com/gnustep/libs-gui/commits.atom"],
          @"GitHub repo resolver proposes releases and commits Atom feeds");
    NSArray *ghReserved = [LRFeedFetcher platformCandidateURLsForURL:@"https://github.com/settings/profile"];
    check([ghReserved count] == 0, @"GitHub reserved paths do not generate fake repo feeds");

    // 4. Feedly JSON sanitization and sorting
    NSString *sampleJSON = @"{\"results\":["
        "{\"feedId\":\"feed/https://dormant.example.org/rss\",\"title\":\"Dormant\",\"subscribers\":90000,\"velocity\":0},"
        "{\"feedId\":\"feed/https://active.example.org/rss\",\"title\":\"Active\",\"subscribers\":500,\"velocity\":2.5},"
        "{\"feedId\":\"feed/javascript:alert(1)\",\"title\":\"XSS\",\"subscribers\":999999,\"velocity\":9},"
        "{\"feedId\":\"feed/file:///etc/passwd\",\"title\":\"File\",\"subscribers\":999999,\"velocity\":9},"
        "{\"feedId\":\"feed/https://u:p@cred.example.org/rss\",\"title\":\"Creds\",\"subscribers\":999999,\"velocity\":9}"
        "]}";
    NSArray *parsed = [LRDiscoveryService parseFeedlyJSONData:[sampleJSON dataUsingEncoding:NSUTF8StringEncoding]];
    check([parsed count] == 2 && [[[parsed objectAtIndex:0] title] isEqualToString:@"Active"] &&
          [[[parsed objectAtIndex:1] title] isEqualToString:@"Dormant"],
          @"Feedly parser strips unsafe URLs and ranks active feeds ahead of dormant ones");
    check([LRDiscoveryService parseFeedlyJSONData:[@"{broken" dataUsingEncoding:NSUTF8StringEncoding]].count == 0,
          @"Malformed Feedly JSON fails safely with empty results");

    // 5. YouTube HTML channelId detection
    NSData *ytHTML = [@"<html><script>{\"channelId\":\"UC_TEST_12345\"}</script></html>" dataUsingEncoding:NSUTF8StringEncoding];
    NSArray *ytFound = [LRFeedFetcher feedsInHTMLData:ytHTML baseURL:@"https://www.youtube.com/@test"];
    check([ytFound count] == 1 &&
          [[[ytFound objectAtIndex:0] feedURL] isEqualToString:@"https://www.youtube.com/feeds/videos.xml?channel_id=UC_TEST_12345"],
          @"YouTube HTML channelId metadata resolves to channel Atom feed");

    if (![httpBase length]) return;

    // 6. Multi-feed HTML discovery & fallback path probing on loopback
    NSString *err = nil;
    NSArray *multi = [LRFeedFetcher discoverFeedsAtURL:[httpBase stringByAppendingString:@"/multi-site"]
                                           offlineMode:NO cancelRequest:nil error:&err];
    check([multi count] == 2 &&
          [[[multi objectAtIndex:0] title] isEqualToString:@"Main Feed"] &&
          [[[multi objectAtIndex:1] title] isEqualToString:@"Design Dispatch"],
          @"Multi-feed site exposes both titled feeds deduplicated");

    NSArray *fallback = [LRFeedFetcher discoverFeedsAtURL:[httpBase stringByAppendingString:@"/blog-no-link/"]
                                              offlineMode:NO cancelRequest:nil error:&err];
    check([fallback count] == 1 &&
          [[[fallback objectAtIndex:0] feedURL] isEqualToString:[httpBase stringByAppendingString:@"/blog-no-link/feed"]],
          @"Fallback path probe discovers /blog-no-link/feed when HTML has no link tag");

    NSArray *ytSite = [LRFeedFetcher discoverFeedsAtURL:[httpBase stringByAppendingString:@"/yt-handle"]
                                            offlineMode:NO cancelRequest:nil error:&err];
    check([ytSite count] == 1 &&
          [[[ytSite objectAtIndex:0] feedURL] isEqualToString:@"https://www.youtube.com/feeds/videos.xml?channel_id=UC_TEST_12345"],
          @"Loopback YouTube handle HTML discovers channel feed URL");

    // 7. LRDiscoveryService loopback search (Feedly + Feedle + 429 fallback + offline + cancel)
    setenv("LUMEN_READER_DIRECTORY_URL", [[httpBase stringByAppendingString:@"/api/feedly"] UTF8String], 1);
    setenv("LUMEN_READER_FEEDLE_URL", [[httpBase stringByAppendingString:@"/feedle"] UTF8String], 1);
    LRTestDiscoveryCollector *collector = [[[LRTestDiscoveryCollector alloc] init] autorelease];
    LRDiscoveryService *svc = [[[LRDiscoveryService alloc] initWithDelegate:collector] autorelease];

    [svc searchOnlineForQuery:@"C++ & Wayland" offlineMode:YES];
    check([[collector events] count] == 1 &&
          [[[[collector events] lastObject] objectForKey:@"note"] rangeOfString:@"offline"].location != NSNotFound,
          @"Discovery service respects offline mode without network calls");

    [svc searchOnlineForQuery:@"C++ & Wayland" offlineMode:NO];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:6];
    while ([[collector events] count] < 2 && [deadline timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
    check([[collector events] count] == 2, @"Loopback Feedly + Feedle search completed");
    NSArray *results = [[[collector events] lastObject] objectForKey:@"results"];
    BOOL sawFeedly = NO, sawFeedle = NO;
    for (LRDiscoveredFeed *df in results) {
        if ([[df source] isEqualToString:@"Feedly"] && [[df title] rangeOfString:@"C++ & Wayland"].location != NSNotFound) sawFeedly = YES;
        if ([[df source] isEqualToString:@"Feedle"] && [[df feedURL] rangeOfString:@"C%2B%2B%20%26%20Wayland"].location != NSNotFound) sawFeedle = YES;
    }
    check(sawFeedly && sawFeedle, @"Discovery search merges encoded Feedly matches and Feedle topic feed");

    // 429 fallback
    setenv("LUMEN_READER_DIRECTORY_URL", [[httpBase stringByAppendingString:@"/api/feedly-fail"] UTF8String], 1);
    [svc searchOnlineForQuery:@"kernel" offlineMode:NO];
    deadline = [NSDate dateWithTimeIntervalSinceNow:6];
    while ([[collector events] count] < 3 && [deadline timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
    NSDictionary *failEvt = [[collector events] lastObject];
    BOOL hasLocal = NO, hasTopic = NO;
    for (LRDiscoveredFeed *df in [failEvt objectForKey:@"results"]) {
        if ([[df source] isEqualToString:@"Curated"]) hasLocal = YES;
        if ([[df source] isEqualToString:@"Feedle"]) hasTopic = YES;
    }
    check([[failEvt objectForKey:@"note"] rangeOfString:@"unavailable"].location != NSNotFound && hasLocal && hasTopic,
          @"Feedly 429 degrades gracefully to curated matches and Feedle topic feed");

    // Cancellation discards slow response
    setenv("LUMEN_READER_DIRECTORY_URL", [[httpBase stringByAppendingString:@"/api/feedly-slow"] UTF8String], 1);
    [svc searchOnlineForQuery:@"slowquery" offlineMode:NO];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.15]];
    [svc cancel];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.35]];
    check([[collector events] count] == 3, @"Canceling discovery search drops in-flight response");

    setenv("LUMEN_READER_DIRECTORY_URL", [[httpBase stringByAppendingString:@"/api/feedly"] UTF8String], 1);
}

@implementation LRTestAsyncCollector
- (id)init {
    self = [super init];
    if (!self) return nil;
    results = [[NSMutableArray alloc] init];
    return self;
}
- (void)dealloc { [results release]; [super dealloc]; }
- (NSArray *)results { return results; }
- (void)feedFetcherDidFinish:(LRFetchResult *)result {
    [results addObject:result];
}
@end

// A pin goes out from a worker, and the main loop queues what nobody took.
static NSData *queuedPin(NSString *queue) {
    NSData *line = nil;
    for (int i = 0; i < 250 && ![line length]; i++) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
        line = [NSData dataWithContentsOfFile:queue];
    }
    return line;
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [NSApplication sharedApplication];

    NSString *fixtureDir = @"reader/fixtures";
    if (argc > 1 && argv[1][0]) fixtureDir = [NSString stringWithUTF8String:argv[1]];
    [LRHTMLRenderer setEntityPlistPath:@"reader/Resources/HTML-Entities.plist"];

    checkBrokenFeeds();
    checkDiscoveryAndCatalog(getenv("LUMEN_READER_TEST_HTTP") ? [NSString stringWithUTF8String:getenv("LUMEN_READER_TEST_HTTP")] : nil);

    // 1. RSS 2.0 parsing (content:encoded, dc:creator, relative link, RFC-822 date, categories)
    {
        NSData *d = [NSData dataWithContentsOfFile:[fixtureDir stringByAppendingPathComponent:@"sample-rss20.xml"]];
        NSString *err = nil;
        LRParsedFeed *pf = [LRFeedParser parseData:d baseURL:@"https://engineering.lumenstep.example.org/rss.xml"
                                            feedId:@"f-rss2" error:&err];
        check(pf != nil && err == nil, @"RSS 2.0 parses cleanly");
        check([[pf title] isEqualToString:@"Lumen Engineering Feed"], @"RSS 2.0 channel title extracted");
        check([[pf formatName] isEqualToString:@"RSS 2.0"], @"RSS 2.0 format detected");
        check([[pf articles] count] == 2, @"RSS 2.0 parsed 2 items");
        LRArticle *a1 = [[pf articles] objectAtIndex:0];
        LRArticle *a2 = [[pf articles] objectAtIndex:1];
        check([[a1 author] isEqualToString:@"Ada Lind"], @"RSS 2.0 dc:creator extracted");
        check([[a1 contentHTML] rangeOfString:@"Wayland"].location != NSNotFound, @"RSS 2.0 content:encoded preserved");
        check([[a1 categories] count] == 2, @"RSS 2.0 categories extracted");
        check([[a2 link] isEqualToString:@"https://engineering.lumenstep.example.org/posts/offline-plist"],
              @"RSS 2.0 relative link resolved safely");
    }

    // 2. Atom 1.0 parsing
    {
        NSData *d = [NSData dataWithContentsOfFile:[fixtureDir stringByAppendingPathComponent:@"sample-atom10.xml"]];
        NSString *err = nil;
        LRParsedFeed *pf = [LRFeedParser parseData:d baseURL:@"https://design.example.org/atom.xml"
                                            feedId:@"f-atom" error:&err];
        check(pf != nil && err == nil, @"Atom 1.0 parses cleanly");
        check([[pf title] isEqualToString:@"Atom Design Dispatch"], @"Atom 1.0 feed title extracted");
        check([[pf articles] count] == 1, @"Atom 1.0 parsed 1 entry");
        LRArticle *e1 = [[pf articles] objectAtIndex:0];
        check([[e1 link] isEqualToString:@"https://design.example.org/measures"], @"Atom 1.0 alternate link chosen over replies");
        check([[e1 author] isEqualToString:@"Clara Osei"], @"Atom 1.0 author/name extracted");
        check([[e1 plainText] rangeOfString:@"clear hierarchy"].location != NSNotFound, @"Atom 1.0 HTML content decoded");
    }

    // 3. RSS 1.0 / RDF parsing
    {
        NSData *d = [NSData dataWithContentsOfFile:[fixtureDir stringByAppendingPathComponent:@"sample-rdf10.xml"]];
        NSString *err = nil;
        LRParsedFeed *pf = [LRFeedParser parseData:d baseURL:@"https://classic.example.org/rdf.xml"
                                            feedId:@"f-rdf" error:&err];
        check(pf != nil && [[pf formatName] isEqualToString:@"RSS 1.0 / RDF"], @"RSS 1.0 / RDF parses cleanly");
        check([[pf articles] count] == 1, @"RSS 1.0 / RDF parsed 1 item");
    }

    // 4. Security: XXE & Billion Laughs hard rejection
    {
        NSData *xxe = [NSData dataWithContentsOfFile:[fixtureDir stringByAppendingPathComponent:@"malicious-xxe.xml"]];
        NSString *err = nil;
        LRParsedFeed *pf = [LRFeedParser parseData:xxe baseURL:@"https://evil.example.org/xxe.xml"
                                            feedId:@"f-xxe" error:&err];
        check(pf == nil && err != nil && [err rangeOfString:@"for safety"].location != NSNotFound,
              @"XXE feed payload hard-rejected before XML entity expansion");

        NSData *lol = [NSData dataWithContentsOfFile:[fixtureDir stringByAppendingPathComponent:@"malicious-billion-laughs.xml"]];
        err = nil;
        pf = [LRFeedParser parseData:lol baseURL:@"https://evil.example.org/lol.xml" feedId:@"f-lol" error:&err];
        check(pf == nil && err != nil, @"Billion Laughs entity bomb hard-rejected");

        NSData *opmlXxe = [NSData dataWithContentsOfFile:[fixtureDir stringByAppendingPathComponent:@"malicious-opml-xxe.opml"]];
        err = nil;
        NSArray *subs = [LROPMLCodec parseOPMLData:opmlXxe error:&err];
        check(subs == nil && err != nil, @"OPML XXE payload hard-rejected");
    }

    // 5. Security: Untrusted HTML sanitization + Grr HTML-Entities.plist decoding
    {
        NSData *d = [NSData dataWithContentsOfFile:[fixtureDir stringByAppendingPathComponent:@"malicious-html.xml"]];
        NSString *err = nil;
        LRParsedFeed *pf = [LRFeedParser parseData:d baseURL:@"https://untrusted.example.org/rss.xml"
                                            feedId:@"f-html" error:&err];
        check(pf != nil && [[pf articles] count] == 1, @"Untrusted HTML feed parsed structurally");
        LRArticle *a = [[pf articles] objectAtIndex:0];
        check([[a link] isEqualToString:@""], @"Malicious javascript: article link stripped");

        NSString *pt = [a plainText];
        check([pt rangeOfString:@"XSS_PAYLOAD"].location == NSNotFound, @"<script> payload stripped from plainText");
        check([pt rangeOfString:@"CSS_LEAK"].location == NSNotFound, @"<style> payload stripped from plainText");
        check([pt rangeOfString:@"IFRAME_LEAK"].location == NSNotFound, @"<iframe> payload stripped from plainText");
        check([pt rangeOfString:@"SVG_LEAK"].location == NSNotFound, @"<svg> payload stripped from plainText");
        check([pt rangeOfString:@"—"].location != NSNotFound &&
              [pt rangeOfString:@"“clean text”"].location != NSNotFound &&
              [pt rangeOfString:@"©"].location != NSNotFound,
              @"Upstream Grr HTML-Entities.plist decoded typographic entities");

        NSAttributedString *as = [LRHTMLRenderer attributedStringFromHTML:[a contentHTML]
                                                                 fontSize:15.0
                                                                 useSerif:YES
                                                                    theme:LRThemeSepia];
        NSString *rendered = [as string];
        check([rendered rangeOfString:@"XSS_PAYLOAD"].location == NSNotFound &&
              [rendered rangeOfString:@"IFRAME_LEAK"].location == NSNotFound,
              @"NSAttributedString omits all dangerous markup subtrees");

        // Verify javascript:/data: links carry NO NSLinkAttributeName while https:// link DOES
        NSRange jsRange = [rendered rangeOfString:@"Dangerous JS Link"];
        NSRange dataRange = [rendered rangeOfString:@"Dangerous Data Link"];
        NSRange safeRange = [rendered rangeOfString:@"Verified Safe Link"];
        check(jsRange.location != NSNotFound && [as attribute:NSLinkAttributeName atIndex:jsRange.location effectiveRange:NULL] == nil,
              @"javascript: href stripped from NSAttributedString");
        check(dataRange.location != NSNotFound && [as attribute:NSLinkAttributeName atIndex:dataRange.location effectiveRange:NULL] == nil,
              @"data: href stripped from NSAttributedString");
        NSURL *safeURL = (safeRange.location != NSNotFound)
            ? [as attribute:NSLinkAttributeName atIndex:safeRange.location effectiveRange:NULL]
            : nil;
        check([[safeURL absoluteString] isEqualToString:@"https://safe.example.org/doc"],
              @"https: safe href preserved in NSAttributedString");
    }

    // Body, emphasis and inline code follow the shared roles. Serif remains a reading choice.
    // A computer without LumenStep's faces shows the next ones LumenKit names, so the expected
    // face is the first of each role that is installed here, and never read back from LumenKit.
    NSString *body = firstFace(@"GoogleSansFlex-Regular", @"Inter-Regular", [[NSFont systemFontOfSize:15] fontName]);
    NSString *italic = firstFace(@"GoogleSansFlex-Italic", @"Inter-Italic", body);
    NSString *code = firstFace(@"GeistMono-Regular", nil, [[NSFont userFixedPitchFontOfSize:15] fontName]);
    printf("  interface %s, italic %s, code %s\n", [body UTF8String], [italic UTF8String], [code UTF8String]);
    for (int serif = 0; serif <= 1; serif++) {
        NSAttributedString *sample = [LRHTMLRenderer attributedStringFromHTML:
            @"body <em>emphasis</em> <code>example</code>" fontSize:15 useSerif:serif theme:LRThemeSepia];
        NSArray *words = [NSArray arrayWithObjects:@"body", @"emphasis", @"example", nil];
        NSArray *faces = [NSArray arrayWithObjects:serif ? firstFace(@"DejaVuSerif", nil, body) : body,
                          serif ? firstFace(@"DejaVuSerif-Italic", @"LiberationSerif-Italic", italic) : italic, code, nil];
        for (NSUInteger i = 0; i < [words count]; i++) {
            NSString *word = [words objectAtIndex:i];
            NSUInteger pos = [[sample string] rangeOfString:word].location;
            NSFont *font = pos == NSNotFound ? nil : [sample attribute:NSFontAttributeName atIndex:pos effectiveRange:NULL];
            check([[font fontName] isEqual:[faces objectAtIndex:i]] && [font pointSize] > 0,
                  [NSString stringWithFormat:@"Reader %@ %@ font", serif ? @"serif" : @"sans", word]);
        }
    }
    // The drawing backend does not mark a face as fixed-width, so its letters are measured.
    NSDictionary *inCode = [NSDictionary dictionaryWithObject:[NSFont fontWithName:code size:15] forKey:NSFontAttributeName];
    check(fabs([@"iiiiiiii" sizeWithAttributes:inCode].width - [@"MMMMMMMM" sizeWithAttributes:inCode].width) < 0.5 &&
          ![body isEqual:code],
          @"Reader code has its own fixed-width face");
    check([NSFont fontWithName:@"DejaVuSerif" size:15] && ![body isEqual:@"DejaVuSerif"],
          @"Reader serif is another face than the interface's");

    // 6. OPML import + unsafe URL drop + OPML 2.0 export round-trip
    {
        NSData *opml = [NSData dataWithContentsOfFile:[fixtureDir stringByAppendingPathComponent:@"sample-opml.opml"]];
        NSString *err = nil;
        NSArray *subs = [LROPMLCodec parseOPMLData:opml error:&err];
        check(subs != nil && [subs count] == 2, @"OPML imported 2 safe feeds and dropped file:// and javascript: entries");

        NSString *tmpStore = [NSTemporaryDirectory() stringByAppendingPathComponent:@"lumen-reader-test-opml.plist"];
        [[NSFileManager defaultManager] removeItemAtPath:tmpStore error:NULL];
        LRStore *st = [[[LRStore alloc] initWithStoragePath:tmpStore] autorelease];
        for (LROPMLSubscription *s in subs) {
            [st addFeedWithURL:[s feedURL] title:[s title] folder:[s folderName]];
        }
        NSData *exported = [LROPMLCodec exportOPMLDataForStore:st title:@"Round Trip"];
        NSArray *reimported = [LROPMLCodec parseOPMLData:exported error:&err];
        check(reimported != nil && [reimported count] == 2, @"OPML 2.0 export round-trips cleanly");
        check([[[reimported objectAtIndex:0] folderName] isEqualToString:@"Open Source"], @"OPML round-trip preserves folder names");
        [[NSFileManager defaultManager] removeItemAtPath:tmpStore error:NULL];
    }

    // 7. Offline persistence, read/favorite preservation on refresh, search, unread badges & legacy Grr import
    {
        NSString *tmpPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"lumen-reader-test-lib.plist"];
        [[NSFileManager defaultManager] removeItemAtPath:tmpPath error:NULL];

        LRStore *st = [[[LRStore alloc] initWithStoragePath:tmpPath] autorelease];
        [st seedDemoLibrary];
        NSString *fresh = [tmpPath stringByAppendingString:@".personal"];
        [[NSFileManager defaultManager] removeItemAtPath:fresh error:NULL];
        setenv("LUMEN_PERSONAL", "1", 1);
        LRStore *personal = [[[LRStore alloc] initWithStoragePath:fresh] autorelease];
        [personal loadOrSeedDemo];
        check([[personal feeds] count] == 0, @"Personal library starts empty");
        unsetenv("LUMEN_PERSONAL");
        NSData *broken = [@"not a library" dataUsingEncoding:NSUTF8StringEncoding];
        [broken writeToFile:fresh atomically:YES];
        LRStore *bad = [[[LRStore alloc] initWithStoragePath:fresh] autorelease];
        [bad loadOrSeedDemo];
        check(![bad saveToDisk:NULL] && [broken isEqual:[NSData dataWithContentsOfFile:fresh]], @"Preserve unreadable library");
        [[NSFileManager defaultManager] removeItemAtPath:fresh error:NULL];
        NSUInteger initialUnread = [st totalUnreadCount];
        NSUInteger initialFav = [st totalFavoriteCount];
        check(initialUnread > 0 && initialFav > 0, @"Demo seed populates unread & favorite articles");

        // Search
        NSArray *hits = [st articlesForFeedId:nil filter:LRFilterAll searchQuery:@"XXE"];
        check([hits count] >= 1, @"Full-text search locates matching articles");

        // Mark an article read & favorite, persist, reload in fresh LRStore
        LRArticle *first = [[st articlesForFeedId:nil filter:LRFilterUnread searchQuery:nil] objectAtIndex:0];
        NSString *firstId = [first articleId];
        NSString *firstFeedId = [first feedId];
        [first setRead:YES];
        [first setFavorite:YES];
        NSString *saveErr = nil;
        check([st saveToDisk:&saveErr], @"Offline library saved atomically to plist");

        LRStore *reloaded = [[[LRStore alloc] initWithStoragePath:tmpPath] autorelease];
        check([reloaded loadOrSeedDemo] == YES, @"Fresh LRStore reloaded persisted library from disk");
        check([reloaded totalUnreadCount] == initialUnread - 1, @"Reloaded unread badge count reflects persisted state");

        // Verify user state preserved when feed merges refreshed copy of the same article
        LRFeed *rf = [reloaded feedWithId:firstFeedId];
        LRArticle *refreshedCopy = [[[LRArticle alloc] initWithId:firstId feedId:firstFeedId
                                                            title:[first title] link:[first link]
                                                           author:[first author] summary:[first summary]
                                                      contentHTML:[first contentHTML] publishedAt:[first publishedAt]] autorelease];
        [rf mergeArticles:[NSArray arrayWithObject:refreshedCopy]];
        LRArticle *afterMerge = nil;
        for (LRArticle *cand in [rf articles]) {
            if ([[cand articleId] isEqualToString:firstId]) { afterMerge = cand; break; }
        }
        check(afterMerge != nil && [afterMerge isRead] && [afterMerge isFavorite],
              @"Feed refresh merge preserves user read & favorite flags");

        // Legacy Grr plist import
        NSString *grrPath = [fixtureDir stringByAppendingPathComponent:@"legacy-grr-database.plist"];
        NSString *grrErr = nil;
        NSUInteger imported = [reloaded importLegacyGrrPlistAtPath:grrPath error:&grrErr];
        check(imported == 1, @"Legacy Grr Database.plist migration imported feed");
        LRFeed *grrFeed = [reloaded feedWithURL:@"https://gap.nongnu.org/rss.xml"];
        check(grrFeed != nil && [[grrFeed articles] count] == 1 &&
              [[[grrFeed articles] objectAtIndex:0] isRead] &&
              [[[grrFeed articles] objectAtIndex:0] isFavorite],
              @"Legacy Grr article preserved Read flag and converted Rating 5 to Favorite");

        [[NSFileManager defaultManager] removeItemAtPath:tmpPath error:NULL];
    }

    // 7b. CLI `-SelectArticle` & Desktop MCP (`org.lumenstep.MCP`) JSON Handlers + Token Privacy + Undoable Markers
    {
        NSString *mcpStorePath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"lumen-reader-test-mcp.plist"];
        [[NSFileManager defaultManager] removeItemAtPath:mcpStorePath error:NULL];
        LRStore *mcpStore = [[[LRStore alloc] initWithStoragePath:mcpStorePath] autorelease];
        [mcpStore seedDemoLibrary];
        LRFeed *secretFeed = [mcpStore addFeedWithURL:@"https://vip.example.org/rss.xml?token=SUPER_SECRET_FEED_TOKEN_42"
                                                title:@"VIP Research"
                                               folder:@"Private Folder"];
        LRArticle *vipArt = [[[LRArticle alloc] initWithId:@"vip-art-99"
                                                    feedId:[secretFeed feedId]
                                                     title:@"Quantum Photometer Notes"
                                                      link:@"https://vip.example.org/articles/photometer"
                                                    author:@"Dr. Mei Lin"
                                                   summary:@"Summary"
                                               contentHTML:@"<p>Calibrated low-noise avalanche photodiodes at 77K.</p><script>LEAK()</script>"
                                               publishedAt:[NSDate date]] autorelease];
        [secretFeed mergeArticles:[NSArray arrayWithObject:vipArt]];

        LRReaderController *mcpReader = [[[LRReaderController alloc] initWithHeadlessStore:mcpStore] autorelease];
        check([mcpReader selectArticleMatching:@"Winter Solstice Twilight"],
              @"-SelectArticle matches article by title query");
        check([[[mcpReader selectedArticle] articleId] isEqualToString:@"demo-fn-1"],
              @"-SelectArticle selects demo-fn-1");

        // Select feed with secret token URL and verify GetContext NEVER exposes raw feedURL
        NSDictionary *openVip = [mcpReader lumenMCPPerform:@"open_article"
            arguments:[NSDictionary dictionaryWithObject:@"vip-art-99" forKey:@"article_id"]];
        check([[openVip objectForKey:@"ok"] boolValue] == YES, @"MCP open_article by article_id succeeds");

        NSDictionary *ctx = [mcpReader lumenMCPContext];
        NSData *ctxData = [NSJSONSerialization dataWithJSONObject:ctx options:0 error:NULL];
        NSString *ctxJSONStr = ctxData ? [[[NSString alloc] initWithData:ctxData encoding:NSUTF8StringEncoding] autorelease] : @"";
        check([ctxJSONStr length] > 0 && [ctxJSONStr rangeOfString:@"SUPER_SECRET_FEED_TOKEN_42"].location == NSNotFound,
              @"Reader GetContext serializes cleanly and NEVER exposes secret feed query tokens");
        NSDictionary *selDict = [ctx objectForKey:@"selected_article"];
        check([[selDict objectForKey:@"article_id"] isEqualToString:@"vip-art-99"] &&
              [[selDict objectForKey:@"feed_title"] isEqualToString:@"VIP Research"] &&
              [[selDict objectForKey:@"excerpt"] rangeOfString:@"photodiodes"].location != NSNotFound &&
              [[selDict objectForKey:@"excerpt"] rangeOfString:@"LEAK"].location == NSNotFound,
              @"Reader GetContext selected_article exposes sanitized plain-text excerpt");

        // Undoable set_marker via MCP + Ctrl+Z undo verification
        check(![vipArt isFavorite], @"Article starts unstarred");
        NSDictionary *markRes = [mcpReader lumenMCPPerform:@"set_marker"
            arguments:[NSDictionary dictionaryWithObjectsAndKeys:
                @"vip-art-99", @"article_id",
                [NSNumber numberWithBool:NO], @"read",
                [NSNumber numberWithBool:YES], @"starred",
                nil]];
        check([[markRes objectForKey:@"ok"] boolValue] == YES && ![vipArt isRead] && [vipArt isFavorite],
              @"MCP set_marker updates read and starred flags");
        [mcpReader undo:nil];
        check([vipArt isRead] && ![vipArt isFavorite],
              @"Single undo reverts combined MCP set_marker toggle");

        // Keep on Desktop queues the feed that the selected article came from.
        {
            char run[] = "/tmp/lumen-reader-pin.XXXXXX";
            check(mkdtemp(run) != NULL, @"Private runtime directory for Keep on Desktop");
            NSString *before = LMWidgetEnvironment("LUMEN_RUN");
            setenv("LUMEN_RUN", run, 1);
            setenv("LUMEN_WIDGETS_LAUNCHER", "/nonexistent", 1);
            NSMenuItem *keep = [[[NSMenuItem alloc] initWithTitle:@"Keep on Desktop"
                action:@selector(keepOnDesktop:) keyEquivalent:@""] autorelease];
            check([(id)mcpReader validateMenuItem:keep], @"Keep on Desktop is available for a selected article");
            [mcpReader keepOnDesktop:nil];
            NSString *queue = [[NSString stringWithUTF8String:run] stringByAppendingPathComponent:@"lumen-widgets-pending.jsonl"];
            NSData *line = queuedPin(queue);
            NSDictionary *pin = line ? [NSJSONSerialization JSONObjectWithData:line options:0 error:NULL] : nil;
            check([[pin objectForKey:@"op"] isEqual:@"pin_object"] && [[pin objectForKey:@"kind"] isEqual:@"feed"] &&
                  [[pin objectForKey:@"title"] isEqual:@"VIP Research"] &&
                  [[pin objectForKey:@"feed_id"] isEqual:[secretFeed feedId]] &&
                  [[pin objectForKey:@"store_path"] isEqual:mcpStorePath] &&
                  [[pin objectForKey:@"unread_count"] unsignedIntegerValue] == [secretFeed unreadCount] &&
                  [[pin objectForKey:@"latest_title"] isEqual:@"Quantum Photometer Notes"],
                  @"Keep on Desktop sends the subscription and its newest title");
            LRStore *emptyStore = [[[LRStore alloc] initWithStoragePath:
                [[NSString stringWithUTF8String:run] stringByAppendingPathComponent:@"Empty.plist"]] autorelease];
            LRReaderController *emptyReader = [[[LRReaderController alloc] initWithHeadlessStore:emptyStore] autorelease];
            check(![(id)emptyReader validateMenuItem:keep], @"Keep on Desktop needs a subscription");
            [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:run] error:NULL];
            if (before) setenv("LUMEN_RUN", [before UTF8String], 1); else unsetenv("LUMEN_RUN");
            unsetenv("LUMEN_WIDGETS_LAUNCHER");
        }

        // set_scope via MCP
        NSDictionary *scopeRes = [mcpReader lumenMCPPerform:@"set_scope"
            arguments:[NSDictionary dictionaryWithObjectsAndKeys:
                @"favorites", @"scope",
                @"Solstice", @"search",
                nil]];
        check([[scopeRes objectForKey:@"ok"] boolValue] == YES &&
              [[scopeRes objectForKey:@"scope"] isEqualToString:@"favorites"] &&
              [[scopeRes objectForKey:@"visible_count"] unsignedIntegerValue] == 1,
              @"MCP set_scope switches to favorites and filters by search query");

        [[NSFileManager defaultManager] removeItemAtPath:mcpStorePath error:NULL];
    }

    // 8. Real safe async HTTP feed updates (optional local test server passed via env LUMEN_READER_TEST_HTTP)
    {
        // Always test unsafe scheme rejection and offline mode
        LRFetchResult *badScheme = [LRFeedFetcher fetchSynchronouslyForFeedId:@"f1"
                                                                          url:@"file:///etc/passwd"
                                                                         etag:nil lastModified:nil offlineMode:NO];
        check(![badScheme isSuccess] && [[badScheme errorMessage] rangeOfString:@"not a web address"].location != NSNotFound,
              @"Fetcher blocks file:// URL scheme");

        LRFetchResult *offRes = [LRFeedFetcher fetchSynchronouslyForFeedId:@"f1"
                                                                       url:@"https://example.org/feed.xml"
                                                                      etag:nil lastModified:nil offlineMode:YES];
        check(![offRes isSuccess] && [[offRes errorMessage] rangeOfString:@"offline"].location != NSNotFound,
              @"Fetcher respects offline mode cleanly");

        const char *httpBase = getenv("LUMEN_READER_TEST_HTTP");
        if (httpBase && httpBase[0]) {
            NSString *base = [NSString stringWithUTF8String:httpBase];
            LRTestAsyncCollector *collector = [[[LRTestAsyncCollector alloc] init] autorelease];
            LRFeedFetcher *asyncFetcher = [[[LRFeedFetcher alloc] initWithDelegate:collector] autorelease];
            [asyncFetcher setOfflineMode:NO];

            LRFeed *rssFeed = [[[LRFeed alloc] initWithId:@"live-rss" title:@"Live RSS"
                                                  feedURL:[base stringByAppendingString:@"/sample-rss20.xml"]
                                               folderName:@"Live"] autorelease];
            LRFeed *atomFeed = [[[LRFeed alloc] initWithId:@"live-atom" title:@"Live Atom"
                                                   feedURL:[base stringByAppendingString:@"/sample-atom10.xml"]
                                                folderName:@"Live"] autorelease];
            LRFeed *xxeFeed = [[[LRFeed alloc] initWithId:@"live-xxe" title:@"Live XXE"
                                                  feedURL:[base stringByAppendingString:@"/malicious-xxe.xml"]
                                               folderName:@"Live"] autorelease];
            [asyncFetcher fetchFeed:rssFeed];
            [asyncFetcher fetchFeed:atomFeed];
            [asyncFetcher fetchFeed:xxeFeed];

            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:12.0];
            while ([[collector results] count] < 3 && [deadline timeIntervalSinceNow] > 0) {
                [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
            }
            check([[collector results] count] == 3, @"Async fetcher completed all 3 queued HTTP updates without blocking");

            BOOL rssOk = NO, atomOk = NO, xxeBlocked = NO;
            NSString *rssEtag = nil;
            for (LRFetchResult *r in [collector results]) {
                if ([[r feedId] isEqualToString:@"live-rss"] && [r isSuccess] && [[r parsedFeed] articles].count == 2) {
                    rssOk = YES;
                    rssEtag = [r etag];
                }
                if ([[r feedId] isEqualToString:@"live-atom"] && [r isSuccess] && [[r parsedFeed] articles].count == 1) {
                    atomOk = YES;
                }
                if ([[r feedId] isEqualToString:@"live-xxe"] && ![r isSuccess] &&
                    [[r errorMessage] rangeOfString:@"for safety"].location != NSNotFound) {
                    xxeBlocked = YES;
                }
            }
            check(rssOk, @"Live async HTTP RSS 2.0 fetch succeeded");
            check(atomOk, @"Live async HTTP Atom 1.0 fetch succeeded");
            check(xxeBlocked, @"Live async HTTP XXE feed blocked");

            // The address of a site, a page without a feed, and an answer that unpacks to far more than it is.
            #define FETCH(path) [LRFeedFetcher fetchSynchronouslyForFeedId:@"w" url:[base stringByAppendingString:path] etag:nil lastModified:nil offlineMode:NO]
            LRFetchResult *page = FETCH(@"/site");
            check([page isSuccess] && [[page foundURL] isEqual:[base stringByAppendingString:@"/sample-rss20.xml"]] &&
                  [[[page parsedFeed] articles] count] == 2, @"The feed of a site is found from its page");
            page = FETCH(@"/plain-site");
            check(![page isSuccess] && [[page errorMessage] rangeOfString:@"without a feed"].location != NSNotFound, @"A page without a feed says so");
            page = FETCH(@"/loop");
            check(![page isSuccess] && [[page errorMessage] rangeOfString:@"without a feed"].location != NSNotFound, @"A page that names itself ends");
            page = FETCH(@"/bomb");
            check(![page isSuccess] && [[page errorMessage] rangeOfString:@"too large"].location != NSNotFound, @"A small answer that unpacks to a huge one is stopped");
            page = FETCH(@"/nothing-here");
            check(![page isSuccess] && [[page errorMessage] rangeOfString:@"new address"].location != NSNotFound, @"A feed that is gone says so");
            page = [LRFeedFetcher fetchSynchronouslyForFeedId:@"w" url:@"http://127.0.0.1:9/" etag:nil lastModified:nil offlineMode:NO];
            check([[page errorMessage] rangeOfString:@"not answering"].location != NSNotFound, @"A site that is down says so");

            // Conditional ETag 304 Not Modified check
            LRFetchResult *cond = [LRFeedFetcher fetchSynchronouslyForFeedId:@"live-rss"
                                                                         url:[base stringByAppendingString:@"/sample-rss20.xml"]
                                                                        etag:rssEtag ?: @"\"v1\""
                                                                lastModified:nil
                                                                 offlineMode:NO];
            check([cond isSuccess] && [cond isNotModified] && [cond httpStatus] == 304,
                  @"Conditional ETag request handled HTTP 304 Not Modified");
            NSString *profile = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
            setenv("LUMEN_READER_DATA_DIR",[profile fileSystemRepresentation],1);
            LRReaderController *reader = [LRReaderController new];
            [reader exercise:base];
            [reader exerciseSummaries];
            [LRReaderController exerciseLargeLibrary];
            [[NSFileManager defaultManager] removeItemAtPath:profile error:NULL];
        }
    }

    printf("\nSummary: %d passed, %d failed\n", gPassed, gFailed);
    [pool drain];
    return gFailed == 0 ? 0 : 1;
}
