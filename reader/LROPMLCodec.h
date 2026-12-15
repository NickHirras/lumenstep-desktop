// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Hardened OPML 1.0 / 2.0 Importer & Exporter
#pragma once
#import <Foundation/Foundation.h>
#import "LRModels.h"

@interface LROPMLSubscription : NSObject {
    NSString *title;
    NSString *feedURL;
    NSString *siteURL;
    NSString *folderName;
}
- (id)initWithTitle:(NSString *)t feedURL:(NSString *)furl siteURL:(NSString *)surl folder:(NSString *)folder;
- (NSString *)title;
- (NSString *)feedURL;
- (NSString *)siteURL;
- (NSString *)folderName;
@end

@interface LROPMLCodec : NSObject

// Parses OPML 1.0/2.0 safely (blocks DTD/XXE and non-http(s) xmlUrl values).
+ (NSArray *)parseOPMLData:(NSData *)data error:(NSString **)errorOut;

// Serializes the store's subscriptions grouped by folder into valid OPML 2.0 UTF-8 XML.
+ (NSData *)exportOPMLDataForStore:(LRStore *)store title:(NSString *)docTitle;

@end
