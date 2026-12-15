// SPDX-License-Identifier: GPL-2.0-or-later
// Rich attributed formatter & clickable cross-reference builder for Lumen Dictionary.
#pragma once
#import <AppKit/AppKit.h>
#import "../kit/LumenKit.h"
#import "DefinitionWriter.h"
#import "LMDictStore.h"

@interface LMDictFormatter : NSObject <DefinitionWriter> {
    NSMutableAttributedString *buffer;
    CGFloat baseFontSize;
}

- (id)initWithBaseFontSize:(CGFloat)size;
- (NSAttributedString *)attributedString;

+ (NSAttributedString *)formatDefinitions:(NSArray *)definitions
                                  forWord:(NSString *)word
                             baseFontSize:(CGFloat)fontSize
                        usingFallbackOnly:(BOOL)fallbackOnly;

+ (NSAttributedString *)formatWelcomeWithFeatured:(NSArray *)words
                                        dictCount:(NSUInteger)dictCount
                                       entryCount:(NSUInteger)entryCount
                                     baseFontSize:(CGFloat)fontSize
                                usingFallbackOnly:(BOOL)fallbackOnly;

+ (NSString *)plainTextForDefinitions:(NSArray *)definitions word:(NSString *)word;

@end
