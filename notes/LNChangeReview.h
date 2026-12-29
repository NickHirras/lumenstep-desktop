// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "../kit/LumenKit.h"

@interface LNChangeReview : NSObject {
    id owner;
}
// The owner receives reviewIncludedChanges: after dismissal. Indexes refer to
// the supplied order, even for identical labels. An empty set means None,
// whereas nil means the previous preview should be kept.
+ (BOOL)presentIn:(NSWindow *)window title:(NSString *)title changes:(NSArray *)changes
         included:(NSSet *)indexes owner:(id)delegate;
+ (BOOL)activeIn:(NSWindow *)window;
@end
