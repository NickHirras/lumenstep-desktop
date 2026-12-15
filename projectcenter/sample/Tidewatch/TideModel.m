// SPDX-License-Identifier: GPL-2.0-or-later
#import "TideModel.h"
#include <math.h>

@implementation TideStation

// Illustrative constants, not data for navigation.
+ (NSArray *)sampleStations
{
    static const struct {
        const char *name, *region;
        double mean;
        TideHarmonic parts[4];
    } table[] = {
        {"Harbor Point", "North shore", 2.9,
            {{1.72, 28.984, 104}, {.52, 30.0, 148}, {.31, 15.041, 62}, {.22, 13.943, 18}}},
        {"Gull Rock", "Outer banks", 1.8,
            {{.94, 28.984, 36}, {.28, 30.0, 70}, {.42, 15.041, 121}, {.27, 13.943, 88}}},
        {"Saltmarsh Inlet", "Estuary", 1.2,
            {{.58, 28.984, 168}, {.16, 30.0, 201}, {.12, 15.041, 95}, {.09, 13.943, 52}}},
    };
    NSMutableArray *stations = [NSMutableArray array];
    for (int i = 0; i < 3; i++) {
        TideStation *station = [[[self alloc] init] autorelease];
        station->name = [[NSString alloc] initWithUTF8String:table[i].name];
        station->region = [[NSString alloc] initWithUTF8String:table[i].region];
        station->meanLevel = table[i].mean;
        for (int j = 0; j < 4; j++)
            station->harmonics[j] = table[i].parts[j];
        [stations addObject:station];
    }
    return stations;
}

- (void)dealloc
{
    [name release];
    [region release];
    [super dealloc];
}

- (NSString *)name { return name; }
- (NSString *)region { return region; }

- (double)levelAtHour:(double)hour day:(NSInteger)day
{
    double t = day * 24 + hour, level = meanLevel;
    for (int i = 0; i < 4; i++)
        level += harmonics[i].amplitude *
            cos((harmonics[i].speed * t - harmonics[i].phase) * M_PI / 180);
    return level;
}

- (NSArray *)turnsForDay:(NSInteger)day
{
    NSMutableArray *turns = [NSMutableArray array];
    const double step = 1 / 60.;
    double before = [self levelAtHour:-step day:day];
    double here = [self levelAtHour:0 day:day];
    for (double hour = 0; hour < 24; hour += step) {
        double next = [self levelAtHour:hour + step day:day];
        BOOL high = here > before && here >= next;
        if (high || (here < before && here <= next))
            [turns addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithDouble:hour], @"Hour",
                [NSNumber numberWithDouble:here], @"Level",
                [NSNumber numberWithBool:high], @"High", nil]];
        before = here;
        here = next;
    }
    return turns;
}

@end
