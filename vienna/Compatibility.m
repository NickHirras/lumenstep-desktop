// SPDX-License-Identifier: GPL-2.0-or-later
#import "Compatibility.h"
#import "Vienna-Swift.h"

@implementation VNAXMLFeedItem
@synthesize guid = _guid, title = _title, authors = _authors, content = _content;
@synthesize publicationDate = _publicationDate, modificationDate = _modificationDate;
@synthesize url = _url, enclosure = _enclosure;

- (instancetype)init
{
    self = [super init];
    if (self) {
        self.guid = @"";
        self.content = @"";
    }
    return self;
}
@end

NSURL *urlFromUserString(NSString *urlString)
{
    return [NSURLComponents componentsWithString:urlString].URL;
}
