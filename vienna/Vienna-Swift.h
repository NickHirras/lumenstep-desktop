// SPDX-License-Identifier: GPL-2.0-or-later
#import "FeedItem.h"

// Objective-C storage for the Swift model consumed by the XML parsers.
@interface VNAXMLFeedItem : NSObject <VNAFeedItem> {
    NSString *_guid;
    NSString *_title;
    NSString *_authors;
    NSString *_content;
    NSDate *_publicationDate;
    NSDate *_modificationDate;
    NSString *_url;
    NSString *_enclosure;
}
@end
