// SPDX-License-Identifier: LGPL-2.1-or-later
// The name of a file from somewhere else. Marks that show as nothing can turn
// the text around, so that "invoice\u202efdp.exe" reads as a PDF. Mail and Files
// take them out of what they show.
#pragma once
#import <Foundation/Foundation.h>

static inline BOOL LMNameMarkHides(unichar c) {
    return c == 0x061c || c == 0x200b || c == 0x200e || c == 0x200f || (c >= 0x2028 && c <= 0x202e) ||
        (c >= 0x2060 && c <= 0x2069) || c == 0xfeff;
}

// The name without them: the same object when it has none.
static inline NSString *LMNameWithoutMarks(NSString *name) {
    NSMutableString *plain = nil;
    NSUInteger length = [name length];
    for (NSUInteger i = 0; i < length; i++) {
        unichar c = [name characterAtIndex:i];
        BOOL hides = LMNameMarkHides(c);
        if (hides && !plain) plain = [NSMutableString stringWithString:[name substringToIndex:i]];
        else if (!hides && plain) [plain appendFormat:@"%C", c];
    }
    return plain ?: name;
}
