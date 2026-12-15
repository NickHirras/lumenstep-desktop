// SPDX-License-Identifier: GPL-2.0-or-later
#import <Foundation/Foundation.h>

// One harmonic constituent: amplitude in metres, speed in degrees per hour.
typedef struct {
    double amplitude, speed, phase;
} TideHarmonic;

@interface TideStation : NSObject {
    NSString *name, *region;
    double meanLevel;
    TideHarmonic harmonics[4];
}
+ (NSArray *)sampleStations;
- (NSString *)name;
- (NSString *)region;
// Water level in metres above chart datum, at hours after midnight.
- (double)levelAtHour:(double)hour day:(NSInteger)day;
// Dictionaries with "Hour", "Level" and "High", ordered by time.
- (NSArray *)turnsForDay:(NSInteger)day;
@end
