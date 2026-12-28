// SPDX-License-Identifier: GPL-3.0-or-later
// Lumen Reader — Safe non-executing HTML-to-NSAttributedString renderer
// Evolved from GNUstep Grr's NSString+TolerantHTML & HTML-Entities.plist
#pragma once
#import <AppKit/AppKit.h>
#import "LRModels.h"

// Resolved RGB values. Draw them with LMRawColor, never LMColor or LMFill: those
// remap for the desktop appearance, which a manual reading theme overrides.
typedef struct {
    unsigned int paper, outer, hair, ink, muted, quote, link, codeBg;
} LRReaderPalette;

@interface LRHTMLRenderer : NSObject

// Auto becomes Light or Dark from the current desktop appearance.
+ (LRReaderTheme)resolvedTheme:(LRReaderTheme)theme;
+ (LRReaderPalette)paletteForTheme:(LRReaderTheme)theme;

// Decodes named (Grr HTML-Entities.plist) and numeric HTML character entities.
+ (NSString *)decodeEntities:(NSString *)input;

// Extracts sanitized plain text with dangerous tags (<script>, <style>, etc.) stripped.
+ (NSString *)plainTextFromHTML:(NSString *)html;

// Renders untrusted HTML into a safe, non-executing NSAttributedString with editorial typography.
+ (NSAttributedString *)attributedStringFromHTML:(NSString *)html
                                        fontSize:(CGFloat)fontSize
                                        useSerif:(BOOL)useSerif
                                           theme:(LRReaderTheme)theme;

// The value of an attribute in the inside of a tag, decoded, or nil.
+ (NSString *)attribute:(NSString *)name in:(NSString *)tag;

// Returns YES only for safe clickable schemes (http, https, mailto).
+ (BOOL)isSafeLinkURL:(NSString *)href;

// Allows unit tests to point at reader/Resources/HTML-Entities.plist when not bundled.
+ (void)setEntityPlistPath:(NSString *)path;

@end
