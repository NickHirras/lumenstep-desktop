// SPDX-License-Identifier: GPL-2.0-or-later
#import "FeedItem.h"
#import "XMLFeed.h"
#import "XMLFeedParser.h"

static void require(BOOL condition, NSString *description)
{
    if (!condition) {
        fprintf(stderr, "FAIL %s\n", description.UTF8String);
        exit(EXIT_FAILURE);
    }
}

static VNAXMLFeed *loadFeed(NSString *fixtures, NSString *filename)
{
    NSData *data = [NSData dataWithContentsOfFile:[fixtures stringByAppendingPathComponent:filename]];
    require(data != nil, filename);
    NSError *error = nil;
    VNAXMLFeed *feed = [[VNAXMLFeedParser new] feedWithXMLData:data error:&error];
    require(feed != nil, [NSString stringWithFormat:@"%@: %@", filename, error]);
    return feed;
}

int main(int argc, const char *argv[])
{
    if (argc != 2) return EXIT_FAILURE;
    @autoreleasepool {
        NSString *fixtures = [NSString stringWithUTF8String:argv[1]];
        NSArray *names = @[@"RSSFeedWithItemElementUnderRSSElement.rss",
                           @"RSSFeedWithItemElementUnderRSSAndChannelElement.rss"];
        NSArray *ids = @[@"itemGUID", @"channelItemGUID"];
        for (NSUInteger index = 0; index < names.count; ++index) {
            NSString *filename = [names objectAtIndex:index];
            VNAXMLFeed *feed = loadFeed(fixtures, filename);
            require(feed.items.count == 1 && [feed.items.firstObject.guid isEqualToString:[ids objectAtIndex:index]], filename);
            printf("PASS %s\n", filename.UTF8String);
        }

        NSString *filename = @"RSSFeedWithContentElements.rss";
        VNAXMLFeed *feed = loadFeed(fixtures, filename);
        NSDictionary *expected = @{@"nonEmptyContent1": @"Item content",
                                   @"nonEmptyContent2": @"Item content",
                                   @"emptyContent1": @"Item description",
                                   @"emptyContent2": @"Item description",
                                   @"emptyContent3": @"Item description"};
        require(feed.items.count == expected.count, filename);
        NSMutableSet *seen = [NSMutableSet set];
        for (id<VNAFeedItem> item in feed.items) {
            require([item.content isEqualToString:[expected objectForKey:item.guid]], item.guid);
            [seen addObject:item.guid];
        }
        require(seen.count == expected.count, filename);
        printf("PASS %s\n", filename.UTF8String);

        NSString *atom = @"<feed xmlns=\"http://www.w3.org/2005/Atom\">"
                         @"<title>Atom demo</title><entry><id>urn:example:item</id>"
                         @"<title>Example</title><content type=\"html\">Example body</content>"
                         @"<updated>2025-01-02T03:04:05Z</updated></entry></feed>";
        NSError *error = nil;
        VNAXMLFeed *atomFeed = [[VNAXMLFeedParser new]
            feedWithXMLData:[atom dataUsingEncoding:NSUTF8StringEncoding] error:&error];
        require([atomFeed.title isEqualToString:@"Atom demo"] && atomFeed.items.count == 1,
                [NSString stringWithFormat:@"Atom feed: %@", error]);
        id<VNAFeedItem> atomItem = atomFeed.items.firstObject;
        require([atomItem.guid isEqualToString:@"urn:example:item"] &&
                [atomItem.content isEqualToString:@"Example body"] &&
                atomItem.modificationDate != nil, @"Atom item");
        puts("PASS Atom title, ID, content and timestamp");
    }
    return EXIT_SUCCESS;
}
