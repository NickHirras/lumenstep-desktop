// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>

@class LMBarButton, LNConnectionMap;

// The owner supplies an LNConnections snapshot and handles navigation. It
// removes this view on followConnection: (nil means return to the same note).
@interface LNConnectionsView : NSView {
    id owner;
    LMBarButton *back, *place;
    LNConnectionMap *map;
    NSRect heading;
    CGFloat scale;
}
+ (instancetype)showIn:(NSView *)parent title:(NSString *)title
           connections:(NSDictionary *)connections owner:(id)owner;
@end
