// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"

@class LMExpressionView;
@protocol LMExpressionCommands <NSObject>
// Return YES after synchronously publishing the accepted edit to the view.
// Rejecting an edit leaves the old text and selection intact.
- (BOOL)expressionView:(LMExpressionView *)view replaceRange:(NSRange)range withString:(NSString *)text;
- (void)keyDown:(NSEvent *)event;
- (BOOL)canUndo;
- (BOOL)canRedo;
- (void)undo:(id)sender;
- (void)redo:(id)sender;
- (void)cut:(id)sender;
- (void)copy:(id)sender;
- (void)paste:(id)sender;
@end

// Use as the document view of a plain NSScrollView. The view owns the
// current selection. The command target owns the expression and its history.
@interface LMExpressionView : NSTextView {
    id<LMExpressionCommands> commandTarget;
    NSRange errorRange;
}
- (void)setCommandTarget:(id)target; // Non-owning. Clear before releasing the target.
- (void)setExpression:(NSString *)text selection:(NSRange)range;
- (void)setExpressionFont:(NSFont *)font color:(NSColor *)ink;
- (void)setErrorRange:(NSRange)error; // NSNotFound clears the underline.
- (NSString *)accessibilityLabel;
@end
