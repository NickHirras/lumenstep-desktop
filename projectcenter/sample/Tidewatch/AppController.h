// SPDX-License-Identifier: GPL-2.0-or-later
#import <AppKit/AppKit.h>
#import "ChartView.h"

@interface AppController : NSObject {
    NSWindow *window;
    ChartView *chart;
    NSSegmentedControl *picker;
    NSTextField *heading, *detail;
    NSArray *stations;
    NSInteger day;
}
- (void)stationChanged:(id)sender;
- (void)previousDay:(id)sender;
- (void)nextDay:(id)sender;
@end
