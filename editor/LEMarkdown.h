// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "../kit/LumenKit.h"

BOOL LELooksLikeMarkdown(NSString *text);

// One bounded page. Each displayed UTF-16 unit points back to a source unit.
// Gaps are syntax. Never serialize the attributed string back to Markdown.
@interface LEMarkdown : NSObject {
    NSString *source;
    NSMutableAttributedString *output;
    NSUInteger *offsets;
    NSMutableArray *spans;
    NSUInteger *cellEnds;
    LMPalette palette;
}
- (id)initWithPage:(NSString *)page zoom:(NSInteger)zoom palette:(LMPalette)colors;
- (NSAttributedString *)display;
- (NSRange)displayRange:(NSRange)range;
- (NSRange)sourceRange:(NSRange)range;
- (NSRange)editRange:(NSRange)range replacement:(NSString **)value;
@end
