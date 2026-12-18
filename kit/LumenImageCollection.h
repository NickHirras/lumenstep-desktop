// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenAccessibleCollection.h"
#import "LumenSelection.h"

// One document view for a contact sheet and its horizontal filmstrip.
// The owner publishes the same LMSelection in both presentations.
@interface LMImageCollection : NSView <LMAccessibleCollection> {
    LMSelection *selection;
    LMCollectionLayout layout;
    BOOL strip;
}
- (void)useSelection:(LMSelection *)model;
- (void)layoutInViewport:(NSSize)viewport filmstrip:(BOOL)horizontal
                minWidth:(CGFloat)minimum captionHeight:(CGFloat)caption;
- (void)revealFocus;
- (void)selectionChanged;
// Override these hooks. Read content from the published snapshot.
- (NSString *)accessibilityLabel;
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)index;
- (BOOL)openImageAtIndex:(NSUInteger)index;
- (void)drawImageAtIndex:(NSUInteger)index inRect:(NSRect)rect selected:(BOOL)selected;
@end
