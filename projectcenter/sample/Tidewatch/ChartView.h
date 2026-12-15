// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>
#import "TideModel.h"

// Draws one day of water levels. Move the pointer to read a time.
@interface ChartView : NSView {
    TideStation *station;
    NSInteger day;
    double probe;
}
- (void)setStation:(TideStation *)value day:(NSInteger)number;
@end
