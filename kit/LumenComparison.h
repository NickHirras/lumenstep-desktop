// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenBar.h"
#import "LumenScroll.h"

// The controller owns the comparison and the snapshot store. A missing
// snapshot returns nil. The empty string is a valid, restorable document.
@protocol LMComparisonTarget <NSObject>
- (NSString *)comparisonText:(NSString *)identifier;
- (void)comparisonCommand:(NSString *)command version:(NSString *)identifier;
@end

@class LMVersionList, LMRevisionText;
@interface LMComparison : NSView {
    id<LMComparisonTarget> target;
    NSString *documentTitle, *identifier;
    NSArray *versions;
    LMVersionList *list;
    LMScrollView *history, *panes[2];
    LMRevisionText *texts[2];
    LMBarButton *modes[2], *done, *copyButton, *save, *restore, *clear;
    LMBarMark *mark;
    NSInteger index;
    BOOL compact, rowsHidden, current, available, identical, exact, rtl;
    NSString *scope;
}
// Supply newest-first dictionaries with id, date (NSDate), reason and
// optional author. Reconfiguration preserves selection by id if possible.
- (void)configureTitle:(NSString *)title current:(NSString *)text versions:(NSArray *)entries target:(id)controller;
- (BOOL)handleKey:(NSEvent *)event;
- (void)focusSelection;
- (void)refreshAppearance;
// Show a review or copy result in the existing subtitle without shifting the panes.
- (void)setStatus:(NSString *)message;
@end
