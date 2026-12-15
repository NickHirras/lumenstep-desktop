// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Safe non-executing HTML-to-NSAttributedString renderer
// Evolved from GNUstep Grr's NSString+TolerantHTML & HTML-Entities.plist
#pragma once
#import <AppKit/AppKit.h>
#import "LRModels.h"

@interface LRHTMLRenderer : NSObject

// Decodes named (Grr HTML-Entities.plist) and numeric HTML character entities.
+ (NSString *)decodeEntities:(NSString *)input;

// Extracts sanitized plain text with dangerous tags (<script>, <style>, etc.) stripped.
+ (NSString *)plainTextFromHTML:(NSString *)html;

// Renders untrusted HTML into a safe, non-executing NSAttributedString with editorial typography.
+ (NSAttributedString *)attributedStringFromHTML:(NSString *)html
                                        fontSize:(CGFloat)fontSize
                                        useSerif:(BOOL)useSerif
                                           theme:(LRReaderTheme)theme;

// Returns YES only for safe clickable schemes (http, https, mailto).
+ (BOOL)isSafeLinkURL:(NSString *)href;

// Allows unit tests to point at reader/Resources/HTML-Entities.plist when not bundled.
+ (void)setEntityPlistPath:(NSString *)path;

@end
