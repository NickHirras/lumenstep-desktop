// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
// Private handoff between native apps and Notes. No access to the source is
// needed to create a reference, even if the file lives on a slow volume.
#import <Foundation/Foundation.h>

static inline NSDictionary *LMNotesReference(NSString *title, NSString *source, NSString *uri) {
    if (![uri length] || [uri length] > 8192) return nil;
    if ([title length] > 200) {
        NSRange last = [title rangeOfComposedCharacterSequenceAtIndex:200];
        title = [title substringToIndex:last.location];
    }
    if (![[title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length])
        title = source;
    return [NSDictionary dictionaryWithObjectsAndKeys:@"capture", @"action", @"reference", @"kind",
        title, @"title", source, @"source", uri, @"uri", nil];
}

static inline NSString *LMNotesEscape(NSString *value, BOOL path) {
    NSMutableCharacterSet *allowed = [NSMutableCharacterSet characterSetWithRange:NSMakeRange('a', 26)];
    [allowed addCharactersInRange:NSMakeRange('A', 26)];
    [allowed addCharactersInRange:NSMakeRange('0', 10)];
    [allowed addCharactersInString:path ? @"-._~/" : @"-._~"];
    return [value stringByAddingPercentEncodingWithAllowedCharacters:allowed];
}

static inline NSDictionary *LMNotesFileReference(NSString *path) {
    if (![path isKindOfClass:[NSString class]] || ![path hasPrefix:@"/"] || [path hasPrefix:@"//"] ||
        [path length] > 8192 || [path rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].length)
        return nil;
    NSString *escaped = LMNotesEscape(path, YES);
    if (![escaped length]) return nil;
    return LMNotesReference([path lastPathComponent], @"Files", [@"file://" stringByAppendingString:escaped]);
}
