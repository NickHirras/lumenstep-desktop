// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Hardened RSS 2.0 / RSS 1.0 (RDF) / Atom 1.0 XML Parser
#pragma once
#import <Foundation/Foundation.h>
#import "LRModels.h"

@interface LRParsedFeed : NSObject {
    NSString *title;
    NSString *subtitle;
    NSString *siteURL;
    NSString *formatName;
    NSMutableArray *articles;
}

- (NSString *)title;
- (void)setTitle:(NSString *)t;
- (NSString *)subtitle;
- (void)setSubtitle:(NSString *)s;
- (NSString *)siteURL;
- (void)setSiteURL:(NSString *)u;
- (NSString *)formatName;
- (void)setFormatName:(NSString *)f;
- (NSMutableArray *)articles;

@end

@interface LRFeedParser : NSObject

// Rejects oversized XML and any DTD/ENTITY declarations (blocks XXE & Billion Laughs).
+ (BOOL)validateSafeXMLData:(NSData *)data error:(NSString **)errorOut;

// Parses RFC-822/2822 and ISO-8601/RFC-3339 timestamps commonly found in RSS/Atom feeds.
+ (NSDate *)parseDateString:(NSString *)raw; // now when it cannot be read
+ (NSDate *)dateFromString:(NSString *)raw;  // nil when it cannot be read

// Parses RSS 2.0, RSS 1.0/RDF, or Atom 1.0/0.3 data safely without resolving external entities.
+ (LRParsedFeed *)parseData:(NSData *)data
                    baseURL:(NSString *)baseURL
                     feedId:(NSString *)feedId
                      error:(NSString **)errorOut;

@end
