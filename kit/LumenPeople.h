// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"

// Presentation only. Never use the rendered name or a normalized address as an ID.
static inline NSString *LMPersonDescription(NSString *name, NSString *address, NSString *account) {
    NSString *values[] = {name, address, account};
    NSMutableArray *parts = [NSMutableArray array];
    for (NSUInteger i = 0; i < 3; i++) {
        NSString *value = [values[i] stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([value length]) [parts addObject:value];
    }
    return [parts count] ? [parts componentsJoinedByString:@" · "] : NSLocalizedString(@"Unnamed contact", nil);
}

static inline NSString *LMPersonInitials(NSString *name) {
    // For a bare address, use only the local part. Never turn a domain
    // into a surname or alter the address used for delivery.
    name = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSRange at = [name rangeOfString:@"@"];
    if (at.location != NSNotFound && at.location > 0 &&
        [name rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location == NSNotFound) {
        NSCharacterSet *separators = [NSCharacterSet characterSetWithCharactersInString:@"._-"];
        name = [[[name substringToIndex:at.location] componentsSeparatedByCharactersInSet:separators]
            componentsJoinedByString:@" "];
    }
    NSString *first = nil, *last = nil;
    for (NSString *word in [name componentsSeparatedByCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]]) {
        if (![word length]) continue;
        NSString *letter = [word substringWithRange:[word rangeOfComposedCharacterSequenceAtIndex:0]];
        if (!first) first = letter;
        else last = letter;
    }
    return first ? [[first stringByAppendingString:last ?: @""] uppercaseString] : @"?";
}

// Center-crop the original, preserving its aspect ratio in a flipped view.
static inline void LMDrawPersonAvatar(NSString *name, NSImage *photo, NSRect rect) {
    CGFloat d = MIN(NSWidth(rect), NSHeight(rect));
    if (d <= 0) return;
    NSRect frame = NSMakeRect(NSMidX(rect)-d/2,NSMidY(rect)-d/2,d,d);
    NSBezierPath *clip = [NSBezierPath bezierPathWithOvalInRect:frame];
    NSSize size = [photo size];
    CGFloat side = MIN(size.width, size.height);
    LMPalette p = LMPaletteCurrent();
    [NSGraphicsContext saveGraphicsState];
    [clip addClip];
    if (photo && side > 0) {
        NSRect crop = NSMakeRect((size.width-side)/2, (size.height-side)/2, side, side);
        [photo drawInRect:frame fromRect:crop operation:NSCompositeSourceOver
            fraction:1 respectFlipped:YES hints:nil];
    } else {
        [LMRawColor(p.accentSoft) setFill];
        [clip fill];
        NSString *initials = LMPersonInitials(name);
        CGFloat fontSize = d * .34;
        CGFloat width = [LMFont(fontSize, YES) widthOfString:initials];
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(fontSize*MIN(1,d*.82/MAX(1,width)), YES), NSFontAttributeName,
            LMRawColor(p.accentText), NSForegroundColorAttributeName, nil];
        NSSize text = [initials sizeWithAttributes:attrs];
        [initials drawAtPoint:NSMakePoint(NSMidX(rect)-text.width/2,NSMidY(rect)-text.height/2)
               withAttributes:attrs];
    }
    [NSGraphicsContext restoreGraphicsState];
}

// Use the same ordinal in the visible label, review and accessible name.
static inline NSString *LMPersonFieldLabel(NSString *label, NSUInteger index) {
    return index ? [NSString stringWithFormat:NSLocalizedString(@"%@ %lu",nil),
        label, (unsigned long)index+1] : label;
}
